// SPDX-License-Identifier: MIT
// LXMFConstantsTests.swift -- Tests for LXMFKit constants and enums

import Testing
@testable import LXMFKit

@Test func testAppNameIsLxmf() {
    #expect(LXMFConstants.appName == "lxmf")
}

@Test func testDeliveryAspect() {
    #expect(LXMFConstants.deliveryAspect == "delivery")
}

@Test func testMessageOverhead() {
    // dest(16) + source(16) + signature(64) = 96
    #expect(LXMFConstants.messageOverhead == 96)
}

@Test func testOpportunisticMaxContent() {
    #expect(LXMFConstants.opportunisticMaxContent == 295)
}

@Test func testFieldTypeRawValues() {
    #expect(LXFieldType.fileAttachments.rawValue == 0x01)
    #expect(LXFieldType.telemetry.rawValue == 0x02)
    #expect(LXFieldType.commands.rawValue == 0x04)
    #expect(LXFieldType.results.rawValue == 0x05)
    #expect(LXFieldType.image.rawValue == 0x06)
    #expect(LXFieldType.audio.rawValue == 0x07)
    #expect(LXFieldType.icons.rawValue == 0x08)
}

@Test func testDeliveryMethodRawValues() {
    #expect(LXDeliveryMethod.opportunistic.rawValue == 0x01)
    #expect(LXDeliveryMethod.direct.rawValue == 0x02)
    #expect(LXDeliveryMethod.propagated.rawValue == 0x03)
}

@Test func testMessageStateRawValues() {
    #expect(LXMessageState.new.rawValue == 0x00)
    #expect(LXMessageState.generating.rawValue == 0x01)
    #expect(LXMessageState.outbound.rawValue == 0x02)
    #expect(LXMessageState.sending.rawValue == 0x03)
    #expect(LXMessageState.sent.rawValue == 0x04)
    #expect(LXMessageState.delivered.rawValue == 0x05)
    #expect(LXMessageState.failed.rawValue == 0xFF)
}
