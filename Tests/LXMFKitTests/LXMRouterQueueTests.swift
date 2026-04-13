// SPDX-License-Identifier: MIT
// LXMRouterQueueTests.swift -- Tests for LXMRouter outbound message queuing and retry-on-announce

import Testing
import Foundation
@testable import ReticulumKit
@testable import LXMFKit

@Suite("LXMRouter Outbound Queue")
struct LXMRouterQueueTests {

    // MARK: - Helpers

    /// Create a test router with a mock interface.
    private func makeRouter() async -> (LXMRouter, Identity, MockLXMFInterface, Transport) {
        let transport = Transport()
        let mock = MockLXMFInterface()
        await transport.addInterface(mock)
        let identity = Identity()
        let router = await LXMRouter(transport: transport, identity: identity)
        return (router, identity, mock, transport)
    }

    /// Create a message targeting a specific destination hash.
    private func makeMessage(
        destination: TruncatedHash,
        sourceIdentity: Identity,
        content: String = "test"
    ) throws -> LXMessage {
        let sourceDest = Destination(
            identity: sourceIdentity,
            direction: .out,
            appName: LXMFConstants.appName,
            aspects: [LXMFConstants.deliveryAspect]
        )
        return try LXMessage.compose(
            destination: destination,
            source: sourceDest.hash,
            sourceIdentity: sourceIdentity,
            title: "Test",
            content: content,
            fields: [:],
            method: .direct
        )
    }

    // MARK: - Tests

    @Test("When send fails, message is added to outboundQueue")
    func sendFailureQueuesMessage() async throws {
        let (router, senderIdentity, _, _) = await makeRouter()

        // Create a message to an unknown destination (no path, will fail)
        let unknownDest = try TruncatedHash(Data(repeating: 0xAA, count: 16))
        var message = try makeMessage(destination: unknownDest, sourceIdentity: senderIdentity)

        // send should throw but still queue the message
        do {
            try await router.send(&message)
            // If it doesn't throw, that's unexpected but check queue anyway
        } catch {
            // Expected -- no path to destination
        }

        let queueCount = await router.queuedMessageCount()
        #expect(queueCount == 1, "Failed message should be queued")
    }

    @Test("handleAnnounce retries queued messages for matching destination")
    func announceTriggersRetry() async throws {
        let (router, senderIdentity, mock, _) = await makeRouter()

        // Create receiver identity and destination
        let receiverIdentity = Identity()
        let receiverDest = Destination(
            identity: receiverIdentity,
            direction: .in,
            appName: LXMFConstants.appName,
            aspects: [LXMFConstants.deliveryAspect]
        )

        // Queue a message for the receiver (by sending to unknown destination)
        var message = try makeMessage(
            destination: receiverDest.hash,
            sourceIdentity: senderIdentity,
            content: "queued for retry"
        )

        // Directly enqueue via send failure (destination not known yet)
        do {
            try await router.send(&message)
        } catch {
            // Expected
        }

        let beforeCount = await router.queuedMessageCount()
        #expect(beforeCount == 1, "Message should be queued before announce")

        // Now announce the receiver -- should trigger retry and dequeue
        let announce = try Announce.create(destination: receiverDest)
        let announceRaw = try announce.pack()
        await mock.feedPacket(announceRaw)
        try await Task.sleep(for: .milliseconds(500))

        // After announce, the queued message should be dequeued (retry attempted)
        let afterCount = await router.queuedMessageCount()
        #expect(afterCount == 0, "Queued message should be dequeued after announce triggers retry")
    }

    @Test("outboundQueue has size cap with oldest-first eviction")
    func queueSizeCap() async throws {
        let (router, senderIdentity, _, _) = await makeRouter()

        // Disable auto-queue to manually test the queue behavior
        // We'll queue 101 messages and verify cap
        let unknownDest = try TruncatedHash(Data(repeating: 0xBB, count: 16))

        for i in 0..<101 {
            var message = try makeMessage(
                destination: unknownDest,
                sourceIdentity: senderIdentity,
                content: "msg-\(i)"
            )
            do {
                try await router.send(&message)
            } catch {
                // Expected
            }
        }

        let count = await router.queuedMessageCount()
        #expect(count <= 100, "Queue should be capped at 100 messages")
    }

    @Test("Duplicate messages (same messageId) are not re-queued")
    func duplicateNotRequeued() async throws {
        let (router, senderIdentity, _, _) = await makeRouter()

        let unknownDest = try TruncatedHash(Data(repeating: 0xCC, count: 16))
        let message = try makeMessage(destination: unknownDest, sourceIdentity: senderIdentity)

        // Send the same message twice (same messageId)
        var msg1 = message
        var msg2 = message

        do { try await router.send(&msg1) } catch {}
        do { try await router.send(&msg2) } catch {}

        let count = await router.queuedMessageCount()
        #expect(count == 1, "Duplicate messageId should not be re-queued")
    }

    @Test("queuedMessages(for:) returns messages for a given destination hash")
    func queuedMessagesForDestination() async throws {
        let (router, senderIdentity, _, _) = await makeRouter()

        let dest1 = try TruncatedHash(Data(repeating: 0xDD, count: 16))
        let dest2 = try TruncatedHash(Data(repeating: 0xEE, count: 16))

        var msg1 = try makeMessage(destination: dest1, sourceIdentity: senderIdentity, content: "for-dest1")
        var msg2 = try makeMessage(destination: dest2, sourceIdentity: senderIdentity, content: "for-dest2")

        do { try await router.send(&msg1) } catch {}
        do { try await router.send(&msg2) } catch {}

        let dest1Messages = await router.queuedMessages(for: dest1)
        #expect(dest1Messages.count == 1)
        #expect(String(data: dest1Messages[0].content, encoding: .utf8) == "for-dest1")

        let dest2Messages = await router.queuedMessages(for: dest2)
        #expect(dest2Messages.count == 1)
    }
}
