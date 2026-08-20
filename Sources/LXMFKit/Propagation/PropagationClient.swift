// SPDX-License-Identifier: MIT
// PropagationClient.swift -- Propagation node sync state machine for LXMF store-and-forward
//
// The PropagationClient connects to a propagation node via Link, identifies itself,
// requests the message list, filters for wanted messages, and receives them.
//
// Source: https://github.com/markqvist/LXMF/blob/master/LXMF/LXMRouter.py

import Foundation
import Logging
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

    /// Perform a full sync with the propagation node (Python `/get` list → want/have).
    ///
    /// - Parameter transferLimitKB: Per-transfer kilobyte cap (Python LXMF common default 10_000).
    /// - Throws: If link establishment or communication fails.
    public func sync(transferLimitKB: Int = PropagationConstants.defaultDeliveryPerTransferKB) async throws {
        state = .linkEstablishing
        logger.info("Establishing link to propagation node \(destinationHash.data.prefix(4).hexString)")

        do {
            try await transport.requestPath(to: destinationHash)
            let establishedLink = try await transport.establishLink(to: destinationHash, identity: identity)
            self.link = establishedLink
            try await establishedLink.waitForActive(timeout: 20)
            state = .linkEstablished

            let identifyPacket = try await establishedLink.identify(identity: identity)
            try await transport.sendPacket(identifyPacket)

            state = .requestSent
            let listPayload = Data([0x92, 0xC0, 0xC0])
            let listResponse = try await transport.linkRequest(
                on: establishedLink,
                path: PropagationConstants.messageGetPath,
                payload: listPayload
            )

            state = .receiving
            let ids = parseBinArray(listResponse)
            let wanted = ids.filter { !seenMessageIds.contains($0) }
            guard !wanted.isEmpty else {
                state = .complete
                cleanupLink()
                return
            }

            var getPayload = Data()
            getPayload.append(LXMFMsgpack.arrayHeader(count: 3))
            getPayload.append(encodeBinArray(wanted))
            getPayload.append(0xC0)
            getPayload.append(LXMFMsgpack.uint(UInt64(transferLimitKB)))

            let getResponse = try await transport.linkRequest(
                on: establishedLink,
                path: PropagationConstants.messageGetPath,
                payload: getPayload
            )

            state = .responseReceived
            for blob in parseBinArray(getResponse) {
                await handleReceivedPropagationMessage(blob)
            }
            state = .complete
            cleanupLink()
        } catch {
            if state != .linkFailed {
                state = .failed
            }
            cleanupLink()
            throw error
        }
    }

    private func parseBinArray(_ payload: Data) -> [Data] {
        let bytes = Array(payload)
        guard let (count, next) = LXMFMsgpack.readArrayHeader(bytes: bytes, offset: 0) else { return [] }
        var pos = next
        var values: [Data] = []
        for _ in 0..<count {
            guard let (bin, after) = LXMFMsgpack.readBinOrStr(bytes: bytes, offset: pos) else { break }
            values.append(bin)
            pos = after
        }
        return values
    }

    private func encodeBinArray(_ values: [Data]) -> Data {
        var out = LXMFMsgpack.arrayHeader(count: values.count)
        for value in values { out.append(LXMFMsgpack.bin(value)) }
        return out
    }

    // MARK: - Message List Processing (legacy filter helper)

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

    /// Legacy link-data demux retained for hosts that still feed PN blobs via DATA.
    /// Primary sync uses `Transport.linkRequest` (`/get`).
    private func handleLinkData(packet: Packet, link: Link) async {
        guard let activeLink = self.link else { return }
        let activeLinkId = await activeLink.linkId
        let incomingLinkId = await link.linkId
        guard activeLinkId == incomingLinkId else { return }
        do {
            let plaintext = try await link.decrypt(packet.data)
            await handleReceivedPropagationMessage(plaintext)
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
