// SPDX-License-Identifier: MIT
// LXMFFieldEncoderTests.swift — File / audio / icon encoders and Sideband command parsing

import Testing
import Foundation
@testable import LXMFKit

@Test("encodeFileAttachments round-trips through parseFileAttachments")
func encodeFileAttachmentsRoundTrip() {
    let encoded = LXMFFieldParser.encodeFileAttachments([
        LXMFFileAttachment(fileName: "doc.txt", fileData: Data("hello".utf8))
    ])
    let parsed = LXMFFieldParser.parseFileAttachments(from: encoded)
    #expect(parsed.count == 1)
    #expect(parsed[0].fileName == "doc.txt")
    #expect(parsed[0].fileData == Data("hello".utf8))
}

@Test("encodeAudio round-trips through parseAudio")
func encodeAudioRoundTrip() {
    let field = LXMFAudioField(codecMode: 0x04, audioData: Data([0x10, 0x20, 0x30]))
    let encoded = LXMFFieldParser.encodeAudio(field)
    let parsed = LXMFFieldParser.parseAudio(from: encoded)
    #expect(parsed == field)
}

@Test("encodeIconAppearance round-trips through parseIconAppearance")
func encodeIconAppearanceRoundTrip() {
    let field = LXMFIconAppearance(
        name: "account",
        fgColor: Data([0xFF, 0x00, 0x00]),
        bgColor: Data([0x00, 0xFF, 0x00])
    )
    let encoded = LXMFFieldParser.encodeIconAppearance(field)
    let parsed = LXMFFieldParser.parseIconAppearance(from: encoded)
    #expect(parsed == field)
}

@Test("containsSidebandTelemetryRequest detects Sideband telemetry command")
func sidebandTelemetryCommandDetected() {
    var commandMap = LXMFMsgpack.mapHeader(count: 1)
    commandMap.append(LXMFMsgpack.uint(UInt64(LXMFConstants.sidebandTelemetryRequest)))
    commandMap.append(LXMFMsgpack.bin(Data([0x00])))
    let encoded = LXMFFieldParser.encodeCommands([commandMap])
    #expect(LXMFFieldParser.containsSidebandTelemetryRequest(in: encoded))
}

@Test("containsSidebandTelemetryRequest is false for empty commands")
func sidebandTelemetryAbsent() {
    let encoded = LXMFFieldParser.encodeCommands([])
    #expect(!LXMFFieldParser.containsSidebandTelemetryRequest(in: encoded))
}
