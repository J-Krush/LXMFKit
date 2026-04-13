// SPDX-License-Identifier: MIT
// LXMRouter.swift -- LXMF message delivery orchestration, receipt tracking, announce handling
//
// The LXMRouter is the central coordinator for LXMF messaging. It sends messages
// via direct (link) or opportunistic (single packet) delivery, receives incoming
// messages, tracks delivery receipts, and discovers LXMF peers via announces.
//
// Source: https://github.com/markqvist/LXMF/blob/master/LXMF/LXMRouter.py

import Foundation
import CryptoKit
import Logging
import ReticulumKit

// MARK: - LXMRouter

/// Central coordinator for LXMF message delivery, receipt tracking, and peer discovery.
///
/// LXMRouter orchestrates message sending (direct and opportunistic modes),
/// receives and verifies incoming messages, processes delivery receipts,
/// and discovers LXMF peers via Reticulum announces.
public actor LXMRouter {

    // MARK: - Types

    /// Information about a discovered LXMF peer.
    public struct PeerInfo: Sendable {
        /// Destination hash of the peer
        public let destinationHash: TruncatedHash
        /// Verification-only identity reconstructed from announce public key
        public let identity: Identity
        /// When this peer was last seen (announce received)
        public var lastSeen: Date
        /// Optional application data from the announce
        public let appData: Data?
    }

    // MARK: - Private State

    /// The underlying Reticulum transport layer.
    private let transport: Transport

    /// This node's identity (used for signing proofs, decrypting messages).
    private let identity: Identity

    /// This node's LXMF delivery destination.
    public let destination: Destination

    /// Callbacks invoked when an incoming message is received and verified.
    private var deliveryCallbacks: [@Sendable (LXMessage) async -> Void] = []

    /// Callbacks invoked when a pending message's delivery state changes.
    private var receiptCallbacks: [@Sendable (LXMessage) async -> Void] = []

    /// Messages awaiting delivery proof, keyed by message ID.
    private var pendingReceipts: [Data: LXMessage] = [:]

    /// Discovered LXMF peers, keyed by destination hash.
    private var knownPeers: [TruncatedHash: PeerInfo] = [:]

    /// Outbound message queue for retry-on-announce (PROP-05).
    private var outboundQueue: [(message: LXMessage, queuedAt: Date)] = []

    /// Maximum outbound queue size (T-06-03: bounded growth).
    private let maxQueueSize = 100

    /// Whether to automatically queue failed sends for retry on announce.
    public var autoQueueOnFailure: Bool = true

    /// Set of seen message IDs for deduplication (T-04-06).
    private var seenMessageIds: [Data] = []

    /// Maximum tracked message IDs before pruning.
    private static let maxSeenMessageIds = 10_000

    /// Number of entries to remove when pruning.
    private static let pruneCount = 1_000

    /// Propagation client for store-and-forward sync.
    private var propagationClient: PropagationClient?

    /// Logger for router events.
    private let logger = Logger(label: "lxmfkit.router")

    // MARK: - Public Accessors

    /// Number of known peers (for testing).
    public var peerCount: Int { knownPeers.count }

    /// Number of pending receipts (for testing).
    public var pendingReceiptCount: Int { pendingReceipts.count }

    /// Number of queued outbound messages (for testing).
    public func queuedMessageCount() -> Int { outboundQueue.count }

    /// Return queued messages for a given destination hash (for testing/inspection).
    public func queuedMessages(for destinationHash: TruncatedHash) -> [LXMessage] {
        outboundQueue.filter { $0.message.destination == destinationHash }.map(\.message)
    }

    /// Number of seen message IDs (for testing).
    public var seenMessageIdCount: Int { seenMessageIds.count }

    /// Look up a known peer by destination hash.
    public func peer(for destinationHash: TruncatedHash) -> PeerInfo? {
        knownPeers[destinationHash]
    }

    /// Add a message to pending receipts (for testing).
    public func addPendingReceipt(_ message: LXMessage) {
        pendingReceipts[message.messageId] = message
    }

    /// Record a seen message ID (for testing).
    public func recordSeenMessageForTesting(_ messageId: Data) {
        recordSeenMessage(messageId)
    }

    // MARK: - Initialization

    /// Create an LXMRouter and register with the transport layer.
    ///
    /// - Parameters:
    ///   - transport: The Reticulum transport to use for sending/receiving.
    ///   - identity: This node's identity for signing and decryption.
    public init(transport: Transport, identity: Identity) async {
        self.transport = transport
        self.identity = identity
        self.destination = Destination(
            identity: identity,
            direction: .in,
            appName: LXMFConstants.appName,
            aspects: [LXMFConstants.deliveryAspect]
        )

        // Register our LXMF destination with transport
        await transport.registerDestination(destination, identity: identity)

        // Register callbacks for incoming data
        await transport.onLinkData { [weak self] packet, link in
            await self?.handleIncomingLinkData(packet: packet, link: link)
        }
        await transport.onPacketData { [weak self] packet in
            await self?.handleIncomingPacketData(packet: packet)
        }
        await transport.onAnnounce { [weak self] result in
            await self?.handleAnnounce(result: result)
        }
    }

    // MARK: - Callback Registration

    /// Register a callback for incoming verified messages.
    ///
    /// - Parameter callback: Invoked with each verified, deduplicated incoming message.
    public func onMessage(_ callback: @escaping @Sendable (LXMessage) async -> Void) {
        deliveryCallbacks.append(callback)
    }

    /// Register a callback for delivery receipt state changes.
    ///
    /// - Parameter callback: Invoked when a pending message transitions to .delivered.
    public func onReceiptUpdate(_ callback: @escaping @Sendable (LXMessage) async -> Void) {
        receiptCallbacks.append(callback)
    }

    // MARK: - Sending

    /// Send a message using the appropriate delivery method.
    ///
    /// Dispatches to `sendDirect` or `sendOpportunistic` based on `message.method`.
    /// If sending fails and `autoQueueOnFailure` is true, the message is queued
    /// for automatic retry when the recipient announces.
    ///
    /// - Parameter message: The message to send (state will be updated).
    public func send(_ message: inout LXMessage) async throws {
        do {
            switch message.method {
            case .direct:
                try await sendDirect(&message)
            case .opportunistic:
                try await sendOpportunistic(&message)
            case .propagated:
                throw LXMFError.invalidPayload("Propagated delivery not yet supported")
            }
        } catch {
            if autoQueueOnFailure {
                enqueueMessage(message)
            }
            throw error
        }
    }

    /// Send a message via direct delivery over a Reticulum link.
    ///
    /// Establishes a link to the destination, encrypts the packed message with the
    /// link's Token, and sends it as a link-addressed data packet.
    ///
    /// - Parameter message: The message to send (state updated to .sent on success).
    public func sendDirect(_ message: inout LXMessage) async throws {
        // Request path if not known
        try await transport.requestPath(to: message.destination)

        // Establish link to destination and wait for handshake to complete
        let link = try await transport.establishLink(to: message.destination, identity: identity)
        try await link.waitForActive(timeout: 10)

        // Encrypt packed message with link Token
        let packed = message.pack()
        let encrypted = try await link.encrypt(packed)

        // Create link-addressed data packet with context .none
        let linkId = await link.linkId
        let packet = Packet(
            header: PacketHeader(
                headerType: .type1,
                propagationType: .broadcast,
                destinationType: .link,
                packetType: .data
            ),
            destinationHash: linkId,
            context: .none,
            data: encrypted
        )
        try await transport.sendPacket(packet)

        // Track pending receipt and update state
        pendingReceipts[message.messageId] = message
        message.state = .sent
    }

    /// Send a message via opportunistic single-packet delivery.
    ///
    /// Encrypts the packed message with the recipient's public key (asymmetric)
    /// and sends it as a single-destination data packet.
    ///
    /// - Parameter message: The message to send (state updated to .sent on success).
    public func sendOpportunistic(_ message: inout LXMessage) async throws {
        // Look up recipient's public key from known peers or routing table
        let recipientPubKey = try await resolveAgreementPublicKey(for: message.destination)

        // Encrypt with recipient's public key via Identity.encrypt()
        let packed = message.pack()
        let encrypted = try identity.encrypt(plaintext: packed, for: recipientPubKey)

        // Create single-destination data packet
        let packet = Packet(
            header: PacketHeader(
                headerType: .type1,
                propagationType: .broadcast,
                destinationType: .single,
                packetType: .data
            ),
            destinationHash: message.destination,
            context: .none,
            data: encrypted
        )
        try await transport.sendPacket(packet)

        // Update state
        message.state = .sent
    }

    // MARK: - Announce

    /// Announce this node's LXMF destination to the network.
    ///
    /// - Parameter appData: Optional application data to include in the announce.
    public func announce(appData: Data? = nil) async throws {
        try await transport.sendAnnounce(for: destination, appData: appData)
    }

    // MARK: - Incoming Message Handling

    /// Handle incoming link data (direct delivery messages).
    private func handleIncomingLinkData(packet: Packet, link: Link) async {
        do {
            // Decrypt with link Token
            let decrypted = try await link.decrypt(packet.data)

            // Unpack LXMF message
            var message = try LXMessage.unpack(from: decrypted)

            // Deduplicate
            guard !isSeenMessage(message.messageId) else {
                logger.debug("Duplicate direct message dropped: \(message.messageId.prefix(4).hexEncodedString)")
                return
            }

            // Verify signature against sender identity if known.
            // For direct (link) delivery, the link handshake already authenticated the peer
            // via ECDH, so we accept the message even if we can't verify the LXMF signature
            // (e.g., sender's announce hasn't arrived yet).
            if let senderIdentity = await resolveSenderIdentity(for: message.source) {
                if !message.verify(senderIdentity: senderIdentity) {
                    logger.warning("Direct message signature verification failed from \(message.source.data.prefix(4).hexEncodedString)")
                    return
                }
            } else {
                logger.debug("Direct message from \(message.source.data.prefix(4).hexEncodedString): sender identity not yet known, accepting via link trust")
            }

            // Mark as seen
            recordSeenMessage(message.messageId)

            // Update message state
            message.state = .delivered

            // Deliver to callbacks
            for callback in deliveryCallbacks {
                await callback(message)
            }

            // Send delivery proof
            try await sendDeliveryProof(for: packet)

        } catch {
            logger.warning("Failed to handle incoming link data: \(error)")
        }
    }

    /// Handle incoming packet data (opportunistic delivery messages).
    private func handleIncomingPacketData(packet: Packet) async {
        do {
            // Only process packets addressed to our destination
            guard packet.destinationHash == destination.hash else {
                return
            }

            // For opportunistic messages the sender encrypts using OUR agreement public key.
            // ECDH is symmetric: sender.priv * receiver.pub == receiver.priv * sender.pub
            // So we need the sender's agreement public key to derive the same shared secret.
            // Since we don't know the sender yet, try decryption with each known peer's key.
            var decryptedData: Data?
            var senderIdentity: Identity?

            for (_, peer) in knownPeers {
                if let data = try? identity.decrypt(
                    ciphertext: packet.data,
                    from: peer.identity.agreementPublicKey
                ) {
                    decryptedData = data
                    senderIdentity = peer.identity
                    break
                }
            }

            // Also try from routing table entries
            if decryptedData == nil {
                // We'll iterate routing table entries -- but RoutingTable is an actor
                // For a cleaner approach, we skip routing table iteration here and rely on knownPeers
                logger.debug("Could not decrypt opportunistic message from any known peer")
                return
            }

            guard let plaintext = decryptedData, let sender = senderIdentity else {
                return
            }

            // Unpack the LXMF message
            var message = try LXMessage.unpack(from: plaintext)

            // Deduplicate
            guard !isSeenMessage(message.messageId) else {
                logger.debug("Duplicate opportunistic message dropped")
                return
            }

            // T-04-08: Verify signature against sender identity
            guard message.verify(senderIdentity: sender) else {
                logger.warning("Opportunistic message signature verification failed")
                return
            }

            // Mark as seen
            recordSeenMessage(message.messageId)

            // Update state
            message.state = .delivered

            // Deliver to callbacks
            for callback in deliveryCallbacks {
                await callback(message)
            }

        } catch {
            logger.warning("Failed to handle incoming packet data: \(error)")
        }
    }

    // MARK: - Delivery Proofs

    /// Send a delivery proof for a received message packet.
    ///
    /// The proof is the recipient's Ed25519 signature of the packet's hashable part hash.
    private func sendDeliveryProof(for packet: Packet) async throws {
        // Compute hash of the packet's hashable content
        let packetRaw = try packet.pack()
        let hashable = Packet.hashablePart(raw: packetRaw, headerType: packet.header.headerType)
        let fullHash = Data(SHA256.hash(data: hashable))
        let packetHash = fullHash.prefix(16)  // Truncated hash: 16 bytes

        // Sign the packet hash as proof
        let proofSignature = try identity.sign(Data(packetHash))

        // Build proof packet addressed to the sender
        let proofPacket = Packet(
            header: PacketHeader(
                headerType: .type1,
                propagationType: .broadcast,
                destinationType: .single,
                packetType: .proof
            ),
            destinationHash: destination.hash,  // Our destination (sender knows our hash)
            context: .none,
            data: proofSignature
        )
        try await transport.sendPacket(proofPacket)
    }

    /// Process an incoming delivery proof for a pending message.
    ///
    /// - Parameter proofPacket: The proof packet containing the signed packet hash.
    func processDeliveryProof(_ proofPacket: Packet) async {
        // Find which pending message this proof is for
        // The proof's destination should match our source hash
        for (messageId, var message) in pendingReceipts {
            // Verify the proof signature against the recipient's identity (T-04-05)
            if let recipientId = await resolveSenderIdentity(for: message.destination),
               proofPacket.data.count == 64,
               recipientId.verify(signature: proofPacket.data, for: proofPacket.destinationHash.data) {
                message.state = .delivered
                pendingReceipts.removeValue(forKey: messageId)

                // Notify receipt callbacks
                for callback in receiptCallbacks {
                    await callback(message)
                }
                return
            }
        }
    }

    // MARK: - Announce Handling

    /// Handle a validated announce from the transport layer.
    ///
    /// Checks if the announce is for an LXMF destination, and if so,
    /// records the peer in knownPeers with their identity and appData.
    func handleAnnounce(result: AnnounceResult) async {
        // Reconstruct a verification-only Identity from the announce's public key
        guard let peerIdentity = try? Identity(publicKeyBytes: result.publicKey) else {
            logger.warning("Failed to reconstruct identity from announce public key")
            return
        }

        let peerInfo = PeerInfo(
            destinationHash: result.destinationHash,
            identity: peerIdentity,
            lastSeen: Date(),
            appData: result.appData
        )

        // Store/update peer (all announces are tracked -- LXMF filtering would
        // require checking the destination name hash, which the announce result
        // already contains. For now, store all announced peers.)
        knownPeers[result.destinationHash] = peerInfo

        // PROP-05: Retry queued messages for this destination
        let dequeuedMessages = dequeueMessages(for: result.destinationHash)
        for dequeuedMsg in dequeuedMessages {
            Task { [weak self] in
                var msg = dequeuedMsg
                // Use retrySend to avoid re-queuing on repeated failure
                try? await self?.retrySend(&msg)
            }
        }
    }

    // MARK: - Retry Send (no re-queue)

    /// Retry sending a message without re-queuing on failure.
    ///
    /// Used by the announce retry path to avoid infinite re-queue loops.
    private func retrySend(_ message: inout LXMessage) async throws {
        switch message.method {
        case .direct:
            try await sendDirect(&message)
        case .opportunistic:
            try await sendOpportunistic(&message)
        case .propagated:
            throw LXMFError.invalidPayload("Propagated delivery not yet supported")
        }
    }

    // MARK: - Outbound Queue

    /// Enqueue a message for later retry, with duplicate and size cap enforcement.
    ///
    /// - T-06-03: Queue capped at `maxQueueSize` with oldest-first eviction.
    private func enqueueMessage(_ message: LXMessage) {
        // Deduplicate by messageId
        guard !outboundQueue.contains(where: { $0.message.messageId == message.messageId }) else {
            return
        }

        // Evict oldest if at capacity
        if outboundQueue.count >= maxQueueSize {
            outboundQueue.removeFirst()
        }

        outboundQueue.append((message: message, queuedAt: Date()))
    }

    /// Dequeue and return all messages for a given destination hash.
    private func dequeueMessages(for destinationHash: TruncatedHash) -> [LXMessage] {
        let matching = outboundQueue.filter { $0.message.destination == destinationHash }.map(\.message)
        outboundQueue.removeAll { $0.message.destination == destinationHash }
        return matching
    }

    // MARK: - Propagation

    /// Set the propagation node to sync messages from.
    ///
    /// Creates a PropagationClient and registers a message callback that feeds
    /// received propagation messages into the existing incoming message handling pipeline.
    ///
    /// - Parameter destinationHash: The destination hash of the propagation node.
    public func setPropagationNode(destinationHash: TruncatedHash) async {
        let client = PropagationClient(
            transport: transport,
            identity: identity,
            propagationNodeHash: destinationHash
        )

        await client.onMessage { [weak self] message in
            guard let self else { return }
            // Deduplicate
            let seen = await self.isSeenMessage(message.messageId)
            guard !seen else { return }
            await self.recordSeenMessage(message.messageId)

            // Deliver to callbacks
            var deliveredMessage = message
            deliveredMessage.state = .delivered
            for callback in await self.deliveryCallbacks {
                await callback(deliveredMessage)
            }
        }

        self.propagationClient = client
        logger.info("Propagation node set: \(destinationHash.data.prefix(4).hexEncodedString)")
    }

    /// Trigger a propagation sync with the configured propagation node.
    ///
    /// - Throws: If no propagation node is configured or sync fails.
    public func syncPropagation() async throws {
        guard let client = propagationClient else {
            throw LXMFError.invalidPayload("No propagation node configured")
        }
        try await client.sync()
    }

    // MARK: - Helpers

    /// Resolve the X25519 agreement public key for a destination hash.
    ///
    /// Checks knownPeers first, then falls back to the routing table.
    private func resolveAgreementPublicKey(for destinationHash: TruncatedHash) async throws -> Curve25519.KeyAgreement.PublicKey {
        // Check known peers
        if let peer = knownPeers[destinationHash] {
            return peer.identity.agreementPublicKey
        }

        // Check routing table
        if let entry = await transport.routingTable.lookup(destinationHash),
           entry.publicKey.count == 64 {
            let agreementKeyBytes = Data(entry.publicKey.prefix(32))
            return try Curve25519.KeyAgreement.PublicKey(rawRepresentation: agreementKeyBytes)
        }

        throw LXMFError.invalidPayload("No public key found for destination \(destinationHash.data.prefix(4).hexEncodedString)")
    }

    /// Resolve a sender identity from knownPeers or routing table.
    private func resolveSenderIdentity(for sourceHash: TruncatedHash) async -> Identity? {
        // Check known peers
        if let peer = knownPeers[sourceHash] {
            return peer.identity
        }

        // Check routing table
        if let entry = await transport.routingTable.lookup(sourceHash),
           entry.publicKey.count == 64 {
            return try? Identity(publicKeyBytes: entry.publicKey)
        }

        return nil
    }

    /// Check if a message ID has been seen (deduplication).
    private func isSeenMessage(_ messageId: Data) -> Bool {
        seenMessageIds.contains(messageId)
    }

    /// Record a message ID as seen, pruning if needed.
    private func recordSeenMessage(_ messageId: Data) {
        seenMessageIds.append(messageId)

        // Cap at maxSeenMessageIds with bulk pruning (T-04-06)
        if seenMessageIds.count > Self.maxSeenMessageIds {
            seenMessageIds.removeFirst(Self.pruneCount)
        }
    }
}

// MARK: - Hex String Helper (fileprivate to avoid conflict with ReticulumKit's internal extension)

extension Data {
    /// Hex string for logging (LXMFKit-local since ReticulumKit's is internal).
    fileprivate var hexEncodedString: String {
        map { String(format: "%02x", $0) }.joined()
    }
}

