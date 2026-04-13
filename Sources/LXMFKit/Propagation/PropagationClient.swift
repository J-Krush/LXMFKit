// SPDX-License-Identifier: MIT
// PropagationClient.swift -- Propagation node sync state machine for LXMF store-and-forward
//
// The PropagationClient connects to a propagation node via Link, identifies itself,
// requests the message list, filters for wanted messages, and receives them.
//
// Source: https://github.com/markqvist/LXMF/blob/master/LXMF/LXMRouter.py

import Foundation
import Logging
import MessagePack
import ReticulumKit

/// Client actor for syncing messages from an LXMF propagation node.
///
/// Manages the full sync lifecycle: connect, identify, request message list,
/// filter wanted messages, receive and deliver them via callback.
public actor PropagationClient {

    // MARK: - Types

    /// A message entry from the propagation node's message list.
    public struct MessageEntry: Sendable {
        /// The 32-byte message ID
        public let messageId: Data
        /// Unix timestamp of the message
        public let timestamp: TimeInterval
        /// Size of the message in bytes
        public let size: Int

        public init(messageId: Data, timestamp: TimeInterval, size: Int) {
            self.messageId = messageId
            self.timestamp = timestamp
            self.size = size
        }
    }

    /// Codable wrapper for a message list entry [messageId, timestamp, size].
    /// Used internally to decode the propagation node's msgpack response.
    private struct MessageListEntry: Codable {
        let messageId: Data
        let timestamp: Double
        let size: Int

        init(from decoder: Decoder) throws {
            var container = try decoder.unkeyedContainer()
            self.messageId = try container.decode(Data.self)
            self.timestamp = try container.decode(Double.self)
            self.size = try container.decode(Int.self)
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.unkeyedContainer()
            try container.encode(messageId)
            try container.encode(timestamp)
            try container.encode(size)
        }
    }

    // MARK: - Properties

    /// Current sync state.
    public private(set) var state: PropagationState = .idle

    /// The underlying Reticulum transport layer.
    private let transport: Transport

    /// This client's identity.
    private let identity: Identity

    /// Destination hash of the propagation node.
    private let destinationHash: TruncatedHash

    /// Active link to the propagation node.
    private var link: Link?

    /// Callback invoked for each received message.
    private var messageCallback: (@Sendable (LXMessage) async -> Void)?

    /// Set of already-seen message IDs for deduplication.
    private var seenMessageIds: Set<Data> = []

    /// Logger for propagation events.
    private let logger = Logger(label: "lxmfkit.propagation")

    // MARK: - Initialization

    /// Create a PropagationClient for syncing with a propagation node.
    ///
    /// - Parameters:
    ///   - transport: The Reticulum transport to use for link establishment.
    ///   - identity: This client's identity (used for identification and decryption).
    ///   - propagationNodeHash: The destination hash of the propagation node.
    public init(transport: Transport, identity: Identity, propagationNodeHash: TruncatedHash) {
        self.transport = transport
        self.identity = identity
        self.destinationHash = propagationNodeHash
    }

    // MARK: - Callback Registration

    /// Register a callback for messages received from the propagation node.
    ///
    /// - Parameter callback: Invoked with each successfully unpacked message.
    public func onMessage(_ callback: @escaping @Sendable (LXMessage) async -> Void) {
        messageCallback = callback
    }

    // MARK: - Sync

    /// Perform a full sync with the propagation node.
    ///
    /// Establishes a link, identifies this client, and requests the message list.
    /// Messages are received and delivered via the registered callback.
    ///
    /// - Throws: If link establishment or communication fails.
    public func sync() async throws {
        do {
            // Step 1: Establish link
            state = .linkEstablishing
            logger.info("Establishing link to propagation node \(destinationHash.data.prefix(4).hexString)")

            let establishedLink: Link
            do {
                establishedLink = try await transport.establishLink(to: destinationHash, identity: identity)
            } catch {
                state = .linkFailed
                logger.warning("Link establishment failed: \(error)")
                throw error
            }

            self.link = establishedLink
            state = .linkEstablished
            logger.info("Link established to propagation node")

            // Step 2: Identify
            let identifyPacket = try await establishedLink.identify(identity: identity)
            try await transport.sendPacket(identifyPacket)

            // Step 3: Request message list
            state = .requestSent
            logger.info("Identify sent, requesting message list")

            // Construct message list request: msgpack-encoded array of seen message IDs (as Data blobs)
            let seenIds = Array(seenMessageIds)
            let encoder = MessagePackEncoder()
            let requestPayload = try encoder.encode(seenIds)

            // Encrypt the request via the link and send as link data
            let encryptedRequest = try await establishedLink.encrypt(requestPayload)
            let linkId = await establishedLink.linkId
            let requestPacket = Packet(
                header: PacketHeader(
                    headerType: .type1,
                    propagationType: .broadcast,
                    destinationType: .link,
                    packetType: .data
                ),
                destinationHash: linkId,
                context: .request,
                data: encryptedRequest
            )
            try await transport.sendPacket(requestPacket)

            // Step 4: Wait for and process response via link data callback
            state = .receiving

            // Register link data handler for propagation responses
            await transport.onLinkData { [weak self] packet, link in
                guard let self = self else { return }
                await self.handleLinkData(packet: packet, link: link)
            }

        } catch {
            if state != .linkFailed {
                state = .failed
            }
            cleanupLink()
            throw error
        }
    }

    // MARK: - Message List Processing

    /// Filter a list of message entries to only those we want (not already seen).
    ///
    /// Enforces the propagation transfer size limit (T-06-09, T-06-12).
    ///
    /// - Parameter messageEntries: The message entries from the propagation node.
    /// - Returns: Filtered entries for messages we want to receive.
    public func filterWantedMessages(messageEntries: [MessageEntry]) -> [MessageEntry] {
        var wanted: [MessageEntry] = []
        var totalSize = 0

        for entry in messageEntries {
            // Skip already-seen messages
            guard !seenMessageIds.contains(entry.messageId) else {
                continue
            }

            // Skip individual messages exceeding propagation limit (T-06-09)
            guard entry.size <= PropagationConstants.propagationLimit else {
                logger.warning("Message \(entry.messageId.prefix(4).hexString) exceeds propagation limit (\(entry.size) bytes)")
                continue
            }

            // Enforce total transfer size limit (T-06-12)
            if totalSize + entry.size > PropagationConstants.propagationTransferLimit {
                logger.info("Propagation transfer limit reached, stopping at \(wanted.count) messages")
                break
            }

            wanted.append(entry)
            totalSize += entry.size
        }

        return wanted
    }

    // MARK: - Message Reception

    /// Handle a received propagation-packed message blob.
    ///
    /// Unpacks the propagation format and delivers via the message callback.
    /// Validates message structure (T-06-10: signature verification deferred to LXMRouter).
    ///
    /// - Parameter data: The propagation-packed message data.
    public func handleReceivedPropagationMessage(_ data: Data) async {
        do {
            let message = try LXMessage.unpackPropagation(from: data)

            // Mark as seen to prevent re-requesting
            seenMessageIds.insert(message.messageId)

            // Deliver to callback
            if let callback = messageCallback {
                await callback(message)
            }

            logger.info("Received propagation message \(message.messageId.prefix(4).hexString)")
        } catch {
            logger.warning("Failed to unpack propagation message: \(error)")
        }
    }

    // MARK: - Seen Message Tracking

    /// Mark a message ID as already seen (for deduplication).
    ///
    /// - Parameter messageId: The 32-byte message ID to mark.
    public func markMessageSeen(_ messageId: Data) {
        seenMessageIds.insert(messageId)
    }

    // MARK: - State Management

    /// Reset the client state to idle for a new sync attempt.
    public func reset() {
        state = .idle
        cleanupLink()
    }

    // MARK: - Link Data Handling

    /// Handle incoming link data from the propagation node.
    ///
    /// Processes two response types:
    /// 1. Message list response (when state == .receiving): array of [messageId, timestamp, size]
    /// 2. Individual message data (when state == .responseReceived): propagation-packed message
    private func handleLinkData(packet: Packet, link: Link) async {
        guard let activeLink = self.link else { return }

        // Only process data from our propagation link
        let activeLinkId = await activeLink.linkId
        let incomingLinkId = await link.linkId
        guard activeLinkId == incomingLinkId else { return }

        do {
            // Decrypt the link data
            let plaintext = try await link.decrypt(packet.data)

            if state == .receiving {
                // Parse message list response: msgpack array of [messageId(bin), timestamp(float), size(int)]
                let decoder = MessagePackDecoder()
                let entries = try decoder.decode([MessageListEntry].self, from: plaintext)

                let messageEntries = entries.map {
                    MessageEntry(messageId: $0.messageId, timestamp: $0.timestamp, size: $0.size)
                }

                logger.info("Received message list with \(messageEntries.count) entries")

                // Filter to wanted messages
                let wanted = filterWantedMessages(messageEntries: messageEntries)

                if wanted.isEmpty {
                    state = .complete
                    logger.info("No new messages from propagation node")
                    cleanupLink()
                    return
                }

                // Send wanted list back: msgpack array of message IDs
                let wantedIds = wanted.map { $0.messageId }
                let encoder = MessagePackEncoder()
                let wantedPayload = try encoder.encode(wantedIds)
                let encryptedWanted = try await activeLink.encrypt(wantedPayload)
                let wantedPacket = Packet(
                    header: PacketHeader(
                        headerType: .type1,
                        propagationType: .broadcast,
                        destinationType: .link,
                        packetType: .data
                    ),
                    destinationHash: activeLinkId,
                    context: .response,
                    data: encryptedWanted
                )
                try await transport.sendPacket(wantedPacket)

                state = .responseReceived
                logger.info("Requested \(wanted.count) messages from propagation node")

            } else if state == .responseReceived {
                // Individual message data — process propagation-packed message
                await handleReceivedPropagationMessage(plaintext)
            }
        } catch {
            logger.warning("Failed to process propagation link data: \(error)")
            state = .transferFailed
            cleanupLink()
        }
    }

    // MARK: - Private Helpers

    /// Clean up the active link on failure or completion.
    private func cleanupLink() {
        if let link = link {
            Task {
                _ = await link.close(reason: .initiatorClosed)
            }
        }
        link = nil
    }
}

// MARK: - Data Hex String Helper

extension Data {
    /// Short hex string for logging (first N bytes).
    var hexString: String {
        map { String(format: "%02x", $0) }.joined()
    }
}
