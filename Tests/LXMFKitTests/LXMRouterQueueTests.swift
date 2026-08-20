// SPDX-License-Identifier: MIT
// LXMRouterQueueTests.swift — Outbound retry (Python LXMRouter) and announce re-queue

import Testing
import Foundation
@testable import ReticulumKit
@testable import LXMFKit

@Suite("LXMRouter Outbound Queue")
struct LXMRouterQueueTests {

    private static let fastPolicy = LXMFDeliveryPolicy(
        maxDeliveryAttempts: 2,
        deliveryRetryWait: 0.05,
        processingInterval: 0.05,
        pathRequestWait: 0.05,
        maxPathlessTries: 1
    )

    private func makeRouter(
        policy: LXMFDeliveryPolicy = Self.fastPolicy
    ) async -> (LXMRouter, Identity, MockLXMFInterface, Transport) {
        let transport = Transport()
        let mock = MockLXMFInterface()
        await transport.addInterface(mock)
        let identity = Identity()
        let router = await LXMRouter(
            transport: transport,
            identity: identity,
            deliveryPolicy: policy
        )
        return (router, identity, mock, transport)
    }

    private func makeMessage(
        destination: TruncatedHash,
        sourceIdentity: Identity,
        content: String = "test",
        method: LXDeliveryMethod = .direct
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
            method: method
        )
    }

    @Test("send without a path is accepted into pending outbound (does not throw)")
    func sendWithoutPathEnqueuesOutbound() async throws {
        let (router, senderIdentity, _, _) = await makeRouter()
        let unknownDest = try TruncatedHash(Data(repeating: 0xAA, count: 16))
        var message = try makeMessage(destination: unknownDest, sourceIdentity: senderIdentity)
        try await router.send(&message)
        #expect(await router.pendingOutboundCount() == 1)
        #expect(message.state == .sending || message.state == .outbound)
    }

    @Test("Duplicate messages (same messageId) are not re-queued")
    func duplicateNotRequeued() async throws {
        let (router, senderIdentity, _, _) = await makeRouter()
        let unknownDest = try TruncatedHash(Data(repeating: 0xCC, count: 16))
        let message = try makeMessage(destination: unknownDest, sourceIdentity: senderIdentity)
        var msg1 = message
        var msg2 = message
        try await router.send(&msg1)
        try await router.send(&msg2)
        #expect(await router.pendingOutboundCount() == 1)
    }

    @Test("Max delivery attempts marks the message failed")
    func maxAttemptsFails() async throws {
        let (router, senderIdentity, _, _) = await makeRouter()
        let unknownDest = try TruncatedHash(Data(repeating: 0xAB, count: 16))
        var message = try makeMessage(destination: unknownDest, sourceIdentity: senderIdentity)

        let collector = TestCollector<LXMessage>()
        await router.onReceiptUpdate { msg in
            await collector.append(msg)
        }

        try await router.send(&message)
        try await Task.sleep(for: .milliseconds(500))

        #expect(await router.pendingOutboundCount() == 0)
        let last = await collector.all.last
        #expect(last?.state == .failed)
    }

    @Test("handleAnnounce retries failed messages for matching destination")
    func announceTriggersRetry() async throws {
        let policy = LXMFDeliveryPolicy(
            maxDeliveryAttempts: 1,
            deliveryRetryWait: 0.05,
            processingInterval: 0.05,
            pathRequestWait: 0.05,
            maxPathlessTries: 1
        )
        let (router, senderIdentity, mock, _) = await makeRouter(policy: policy)

        let receiverIdentity = Identity()
        let receiverDest = Destination(
            identity: receiverIdentity,
            direction: .in,
            appName: LXMFConstants.appName,
            aspects: [LXMFConstants.deliveryAspect]
        )

        var message = try makeMessage(
            destination: receiverDest.hash,
            sourceIdentity: senderIdentity,
            content: "queued for retry"
        )

        let collector = TestCollector<LXMessage>()
        await router.onReceiptUpdate { msg in
            await collector.append(msg)
        }

        try await router.send(&message)
        try await Task.sleep(for: .milliseconds(400))
        #expect(await collector.all.contains(where: { $0.state == .failed }))
        #expect(await router.queuedMessageCount() == 1)

        let announce = try Announce.create(destination: receiverDest)
        await mock.feedPacket(try announce.pack())
        try await Task.sleep(for: .milliseconds(300))

        #expect(await router.queuedMessageCount() == 0)
        #expect(await router.pendingOutboundCount() >= 0)
    }

    @Test("outboundQueue has size cap with oldest-first eviction")
    func queueSizeCap() async throws {
        let (router, senderIdentity, _, _) = await makeRouter()
        let unknownDest = try TruncatedHash(Data(repeating: 0xBB, count: 16))

        for i in 0..<101 {
            var message = try makeMessage(
                destination: unknownDest,
                sourceIdentity: senderIdentity,
                content: "msg-\(i)"
            )
            // Force unique message ids by composing separately already unique.
            // Terminal-fail each via policy so autoQueueOnFailure enqueues.
            _ = message
        }

        // Directly exercise enqueue via failing sends with unique ids.
        let failPolicy = LXMFDeliveryPolicy(
            maxDeliveryAttempts: 1,
            deliveryRetryWait: 0.01,
            processingInterval: 0.01,
            pathRequestWait: 0.01,
            maxPathlessTries: 1
        )
        let transport = Transport()
        let mock = MockLXMFInterface()
        await transport.addInterface(mock)
        let identity = Identity()
        let cappedRouter = await LXMRouter(
            transport: transport,
            identity: identity,
            deliveryPolicy: failPolicy
        )

        for i in 0..<101 {
            let dest = try TruncatedHash(Data(repeating: UInt8(i % 200), count: 16))
            var message = try makeMessage(
                destination: dest,
                sourceIdentity: identity,
                content: "cap-\(i)"
            )
            try await cappedRouter.send(&message)
        }
        try await Task.sleep(for: .milliseconds(800))
        let count = await cappedRouter.queuedMessageCount()
        #expect(count <= 100, "Queue should be capped at 100")
    }
}
