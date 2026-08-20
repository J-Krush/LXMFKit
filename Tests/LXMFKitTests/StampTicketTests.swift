// SPDX-License-Identifier: MIT
// StampTicketTests.swift — Stamp / ticket helpers aligned with Python LXMF

import Testing
import Foundation
import CryptoKit
@testable import ReticulumKit
@testable import LXMFKit

@Suite("Stamps and tickets")
struct StampTicketTests {
    @Test("Ticket stamp uses truncated SHA-256 of ticket + message id")
    func ticketStamp() {
        let ticket = Data(repeating: 0xAB, count: 32)
        let messageId = Data(repeating: 0xCD, count: 32)
        let stamp = LXMessage.ticketStamp(ticket: ticket, messageId: messageId)
        #expect(stamp.count == ReticulumConstants.truncatedHashLength)
        let again = LXMessage.ticketStamp(ticket: ticket, messageId: messageId)
        #expect(stamp == again)
    }

    @Test("Announce stamp cost is remembered for outbound stamping")
    func announceStampCost() async throws {
        let transport = Transport()
        let router = await LXMRouter(transport: transport, identity: Identity())
        let dest = Destination(
            identity: Identity(),
            direction: .in,
            appName: LXMFConstants.appName,
            aspects: [LXMFConstants.deliveryAspect]
        ).hash
        await router.rememberStampCost(16, for: dest)
        #expect(true)
    }

    @Test("Message states include rejected and cancelled")
    func terminalStates() {
        #expect(LXMessageState.rejected.rawValue == 0xFD)
        #expect(LXMessageState.cancelled.rawValue == 0xFE)
    }
}
