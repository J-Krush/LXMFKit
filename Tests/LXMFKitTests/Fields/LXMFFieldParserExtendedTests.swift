// SPDX-License-Identifier: MIT
// LXMFFieldParserExtendedTests.swift -- Tests for the additional typed
// LXMF field parsers: icon appearance, thread, renderer, group, ticket, audio.

import Testing
import Foundation
@testable import LXMFKit

// MARK: - Icon Appearance

@Test("parseIconAppearance accepts Sideband-style [name, fg_color, bg_color]")
func testParseIconAppearanceValid() {
    // fixarray(3) + fixstr(7)"account" + bin8(3)RGB + bin8(3)RGB
    var data = Data([
        0x93,                                                        // fixarray(3)
        0xA7, 0x61, 0x63, 0x63, 0x6F, 0x75, 0x6E, 0x74,              // fixstr(7) "account"
        0xC4, 0x03, 0xFF, 0x00, 0x00,                                // bin8(3) red
        0xC4, 0x03                                                   // bin8(3)
    ])
    data.append(contentsOf: [0x00, 0xFF, 0x00])                      // green
    let result = LXMFFieldParser.parseIconAppearance(from: data)
    #expect(result?.name == "account")
    #expect(result?.fgColor == Data([0xFF, 0x00, 0x00]))
    #expect(result?.bgColor == Data([0x00, 0xFF, 0x00]))
}

@Test("parseIconAppearance rejects wrong arity")
func testParseIconAppearanceWrongArity() {
    // fixarray(2) instead of fixarray(3)
    let data = Data([
        0x92,
        0xA7, 0x61, 0x63, 0x63, 0x6F, 0x75, 0x6E, 0x74,
        0xC4, 0x03, 0xFF, 0x00, 0x00
    ])
    #expect(LXMFFieldParser.parseIconAppearance(from: data) == nil)
}

// MARK: - Thread

@Test("parseThread reads fixstr identifier")
func testParseThreadFixstr() {
    // fixstr(11) "thread-abc1"
    let data = Data([0xAB, 0x74, 0x68, 0x72, 0x65, 0x61, 0x64, 0x2D, 0x61, 0x62, 0x63, 0x31])
    #expect(LXMFFieldParser.parseThread(from: data) == "thread-abc1")
}

@Test("parseThread returns nil for non-string value")
func testParseThreadRejectsNonString() {
    // bin8(4) is not a string
    let data = Data([0xC4, 0x04, 0x01, 0x02, 0x03, 0x04])
    #expect(LXMFFieldParser.parseThread(from: data) == nil)
}

// MARK: - Renderer

@Test("parseRenderer reads markdown mode")
func testParseRendererMarkdown() {
    // positive fixint 0x02 = markdown
    #expect(LXMFFieldParser.parseRenderer(from: Data([0x02])) == .markdown)
}

@Test("parseRenderer accepts uint8 wrapping")
func testParseRendererUint8() {
    // 0xCC = uint8 tag, 0x01 = micron
    #expect(LXMFFieldParser.parseRenderer(from: Data([0xCC, 0x01])) == .micron)
}

@Test("parseRenderer returns nil for unknown mode")
func testParseRendererUnknown() {
    #expect(LXMFFieldParser.parseRenderer(from: Data([0x42])) == nil)
}

// MARK: - Group / Ticket

@Test("parseGroup reads 16-byte bin")
func testParseGroupValid() {
    var data = Data([0xC4, 0x10])
    let groupHash = Data((0..<16).map { UInt8($0) })
    data.append(groupHash)
    #expect(LXMFFieldParser.parseGroup(from: data) == groupHash)
}

@Test("parseGroup rejects wrong length")
func testParseGroupWrongLength() {
    let data = Data([0xC4, 0x08, 1, 2, 3, 4, 5, 6, 7, 8])
    #expect(LXMFFieldParser.parseGroup(from: data) == nil)
}

@Test("parseTicket reads 32-byte bin")
func testParseTicketValid() {
    var data = Data([0xC4, 0x20])
    let ticket = Data((0..<32).map { UInt8($0) })
    data.append(ticket)
    #expect(LXMFFieldParser.parseTicket(from: data) == ticket)
}

// MARK: - Audio

@Test("parseAudio reads [codec_mode, audio_bin]")
func testParseAudioValid() {
    // fixarray(2) + fixint 4 (Codec2 1300) + bin8(3)
    let data = Data([
        0x92,
        0x04,
        0xC4, 0x03, 0x10, 0x20, 0x30
    ])
    let result = LXMFFieldParser.parseAudio(from: data)
    #expect(result?.codecMode == 0x04)
    #expect(result?.audioData == Data([0x10, 0x20, 0x30]))
}

@Test("parseAudio rejects malformed structure")
func testParseAudioMalformed() {
    // Single fixint, no array
    #expect(LXMFFieldParser.parseAudio(from: Data([0x04])) == nil)
}
