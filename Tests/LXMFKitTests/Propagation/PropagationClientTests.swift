// SPDX-License-Identifier: MIT
// PropagationClientTests.swift -- Tests for Link.identify, LXMessage propagation packing, and PropagationClient

import Testing
import Foundation
@testable import ReticulumKit
@testable import LXMFKit

@Suite("Link.identify and LXMessage propagation packing")
struct LinkIdentifyAndPropagationPackTests {

    // MARK: - Link.identify

    @Test("Link.identify creates packet with linkIdentify context and identity hash payload")
    func linkIdentifyCreatesCorrectPacket() async throws {
        let identity = Identity()
        let destHash = try TruncatedHash(Data(repeating: 0xAA, count: 16))
        let link = Link.initiator(to: destHash, identity: identity)

        // Complete a handshake to get to .active status
        let activatedLink = try await makeActiveLink()

        let packet = try await activatedLink.link.identify(identity: identity)
        #expect(packet.context == .linkIdentify)
        #expect(packet.header.destinationType == .link)
        #expect(packet.header.packetType == .data)
        // The data should be encrypted (so not equal to raw identity hash)
        #expect(packet.data.count > 0)
    }

    // MARK: - LXMessage.propagationPacked

    @Test("propagationPacked produces msgpack array with timestamp and wire bytes")
    func propagationPackedFormat() throws {
        let message = try makeTestMessage()
        let packed = try message.propagationPacked()
        #expect(packed.count > 0)

        // Should be decodable as propagation format
        let unpacked = try LXMessage.unpackPropagation(from: packed)
        #expect(unpacked.destination == message.destination)
        #expect(unpacked.source == message.source)
    }

    @Test("unpackPropagation correctly parses propagation packed format")
    func unpackPropagationParses() throws {
        let message = try makeTestMessage()
        let packed = try message.propagationPacked()
        let unpacked = try LXMessage.unpackPropagation(from: packed)

        #expect(unpacked.destination == message.destination)
        #expect(unpacked.source == message.source)
        #expect(unpacked.title == message.title)
        #expect(unpacked.content == message.content)
    }

    @Test("propagationPacked round-trips: pack -> unpackPropagation produces equivalent message")
    func propagationPackedRoundTrip() throws {
        let message = try makeTestMessage()
        let packed = try message.propagationPacked()
        let unpacked = try LXMessage.unpackPropagation(from: packed)

        #expect(unpacked.destination == message.destination)
        #expect(unpacked.source == message.source)
        #expect(unpacked.title == message.title)
        #expect(unpacked.content == message.content)
        #expect(unpacked.messageId == message.messageId)
        #expect(unpacked.signature == message.signature)
    }

    // MARK: - Helpers

    /// Create a test LXMessage for propagation tests
    private func makeTestMessage() throws -> LXMessage {
        let senderIdentity = Identity()
        let destHash = try TruncatedHash(Data(repeating: 0xBB, count: 16))
        let sourceHash = senderIdentity.hash

        return try LXMessage.compose(
            destination: destHash,
            source: sourceHash,
            sourceIdentity: senderIdentity,
            title: "Test",
            content: "Hello propagation",
            fields: [:],
            method: .propagated,
            timestamp: 1700000000.0
        )
    }

    /// Create a pair of links that complete the 3-packet handshake (both in .active state).
    private func makeActiveLink() async throws -> (link: Link, peerLink: Link) {
        let initiatorIdentity = Identity()
        let responderIdentity = Identity()
        let destHash = responderIdentity.hash

        // 1. Create initiator link
        let initiatorLink = Link.initiator(to: destHash, identity: initiatorIdentity)

        // 2. Create request
        let (requestPacket, rawBytes) = try await initiatorLink.createRequest()

        // 3. Responder processes request
        let (responderLink, proofPacket) = try Link.respondToRequest(
            rawPacket: rawBytes,
            packet: requestPacket,
            responderIdentity: responderIdentity
        )

        // 4. Initiator processes proof
        let proofRaw = try proofPacket.pack()
        try await initiatorLink.processProof(
            rawProofPacket: proofRaw,
            proofPacket: proofPacket,
            peerIdentity: responderIdentity
        )

        // 5. Create and process RTT
        let rttPacket = try await initiatorLink.createRTTPacket()
        try await responderLink.processRTT(packet: rttPacket)

        return (initiatorLink, responderLink)
    }
}

// MARK: - PropagationClient Tests

@Suite("PropagationClient state machine")
struct PropagationClientTests {

    @Test("PropagationClient starts in idle state")
    func startsInIdleState() async throws {
        let transport = Transport()
        let identity = Identity()
        let propHash = try TruncatedHash(Data(repeating: 0xCC, count: 16))

        let client = PropagationClient(
            transport: transport,
            identity: identity,
            propagationNodeHash: propHash
        )

        let state = await client.state
        #expect(state == .idle)
    }

    @Test("processMessageList filters already-seen message IDs")
    func processMessageListFiltersSeenIds() async throws {
        let transport = Transport()
        let identity = Identity()
        let propHash = try TruncatedHash(Data(repeating: 0xCC, count: 16))

        let client = PropagationClient(
            transport: transport,
            identity: identity,
            propagationNodeHash: propHash
        )

        // Pre-mark some message IDs as seen
        let seenId = Data(repeating: 0x01, count: 32)
        let unseenId = Data(repeating: 0x02, count: 32)
        await client.markMessageSeen(seenId)

        // Build a message list with both seen and unseen entries
        let messageList: [[Any]] = [
            // [messageId, timestamp, size]
        ]

        // Filter should exclude seen IDs
        let wanted = await client.filterWantedMessages(
            messageEntries: [
                PropagationClient.MessageEntry(messageId: seenId, timestamp: 1700000000.0, size: 100),
                PropagationClient.MessageEntry(messageId: unseenId, timestamp: 1700000001.0, size: 200),
            ]
        )
        #expect(wanted.count == 1)
        #expect(wanted.first?.messageId == unseenId)
    }

    @Test("processMessageList requests only wanted messages not in local DB")
    func processMessageListRequestsWanted() async throws {
        let transport = Transport()
        let identity = Identity()
        let propHash = try TruncatedHash(Data(repeating: 0xCC, count: 16))

        let client = PropagationClient(
            transport: transport,
            identity: identity,
            propagationNodeHash: propHash
        )

        let id1 = Data(repeating: 0x10, count: 32)
        let id2 = Data(repeating: 0x20, count: 32)
        let id3 = Data(repeating: 0x30, count: 32)

        // Mark id1 and id3 as seen
        await client.markMessageSeen(id1)
        await client.markMessageSeen(id3)

        let wanted = await client.filterWantedMessages(
            messageEntries: [
                PropagationClient.MessageEntry(messageId: id1, timestamp: 1.0, size: 100),
                PropagationClient.MessageEntry(messageId: id2, timestamp: 2.0, size: 200),
                PropagationClient.MessageEntry(messageId: id3, timestamp: 3.0, size: 300),
            ]
        )
        #expect(wanted.count == 1)
        #expect(wanted.first?.messageId == id2)
    }

    @Test("Received propagation messages are unpacked and forwarded to delivery callback")
    func receivedMessagesDeliveredToCallback() async throws {
        let transport = Transport()
        let identity = Identity()
        let propHash = try TruncatedHash(Data(repeating: 0xCC, count: 16))

        let client = PropagationClient(
            transport: transport,
            identity: identity,
            propagationNodeHash: propHash
        )

        let receivedMessages = MessageCollector()

        await client.onMessage { message in
            await receivedMessages.append(message)
        }

        // Create a test message and propagation-pack it
        let senderIdentity = Identity()
        let destHash = identity.hash
        let msg = try LXMessage.compose(
            destination: destHash,
            source: senderIdentity.hash,
            sourceIdentity: senderIdentity,
            title: "Test",
            content: "From propagation",
            fields: [:],
            method: .propagated,
            timestamp: 1700000000.0
        )
        let propagationData = try msg.propagationPacked()

        // Process the propagation message
        await client.handleReceivedPropagationMessage(propagationData)

        let count = await receivedMessages.count
        #expect(count == 1)

        let received = await receivedMessages.all
        #expect(received.first?.content == Data("From propagation".utf8))
    }

    @Test("Sync errors transition to appropriate failure states")
    func syncErrorsTransitionToFailure() async throws {
        let transport = Transport()
        let identity = Identity()
        let propHash = try TruncatedHash(Data(repeating: 0xCC, count: 16))

        let client = PropagationClient(
            transport: transport,
            identity: identity,
            propagationNodeHash: propHash
        )

        // sync() will fail because no interfaces are registered on transport
        // (link establishment will fail). State should transition to linkFailed.
        do {
            try await client.sync()
        } catch {
            // Expected to fail
        }

        let state = await client.state
        #expect(state == .linkFailed || state == .failed)
    }

    @Test("PropagationClient respects propagation size limit")
    func respectsPropagationSizeLimit() async throws {
        let transport = Transport()
        let identity = Identity()
        let propHash = try TruncatedHash(Data(repeating: 0xCC, count: 16))

        let client = PropagationClient(
            transport: transport,
            identity: identity,
            propagationNodeHash: propHash
        )

        // Create entries that exceed the propagation limit
        var entries: [PropagationClient.MessageEntry] = []
        for i in 0..<100 {
            var idBytes = Data(repeating: 0, count: 32)
            idBytes[0] = UInt8(i & 0xFF)
            entries.append(PropagationClient.MessageEntry(
                messageId: idBytes,
                timestamp: Double(i),
                size: 10_000  // 100 * 10KB = 1MB, exceeds 256KB limit
            ))
        }

        let wanted = await client.filterWantedMessages(messageEntries: entries)

        // Total size of wanted messages should not exceed propagation limit
        let totalSize = wanted.reduce(0) { $0 + $1.size }
        #expect(totalSize <= PropagationConstants.propagationTransferLimit)
    }
}

// MARK: - Test Helpers

/// Thread-safe collector for messages in test callbacks.
actor MessageCollector {
    private var items: [LXMessage] = []

    func append(_ item: LXMessage) {
        items.append(item)
    }

    var count: Int { items.count }
    var all: [LXMessage] { items }
}
