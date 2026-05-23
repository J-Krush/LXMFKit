// SPDX-License-Identifier: MIT
// LXMessageHeterogeneousFieldsTests.swift -- Regression tests for the
// Sideband-interop decode failure (Path: [3][4][0] expected UInt8, got string
// "account") and forward-compat for stamp-bearing payloads.

import Testing
import Foundation
import CryptoKit
import ReticulumKit
@testable import LXMFKit

// MARK: - Helpers

private func composeMessage(
    sender: Identity,
    receiver: Identity,
    fields: [Int: Data] = [:]
) throws -> LXMessage {
    try LXMessage.compose(
        destination: receiver.hash,
        source: sender.hash,
        sourceIdentity: sender,
        title: "t",
        content: "body",
        fields: fields,
        method: .direct
    )
}

// MARK: - Sideband ICON_APPEARANCE Repro

@Test("Sideband-style ICON_APPEARANCE field decodes (regression: path [3][4][0] string \"account\")")
func testIconAppearanceFieldRoundTrip() throws {
    let sender = Identity()
    let receiver = Identity()

    // Build the icon-appearance value Sideband actually sends:
    // fixarray(3) + fixstr "account" + bin8(3) RGB fg + bin8(3) RGB bg
    var iconValue = Data()
    iconValue.append(LXMFMsgpack.arrayHeader(count: 3))
    iconValue.append(LXMFMsgpack.str("account"))
    iconValue.append(LXMFMsgpack.bin(Data([0x33, 0x66, 0x99])))
    iconValue.append(LXMFMsgpack.bin(Data([0xCC, 0xCC, 0xCC])))

    let fields: [Int: Data] = [
        Int(LXFieldType.iconAppearance.rawValue): iconValue,
    ]

    let message = try composeMessage(sender: sender, receiver: receiver, fields: fields)

    // Round-trip decode must succeed (this is what would have crashed before).
    let unpacked = try LXMessage.unpack(from: message.pack())
    #expect(unpacked.fields[Int(LXFieldType.iconAppearance.rawValue)] == iconValue)

    // Typed parser pulls out the SF Symbol identifier.
    let icon = LXMFFieldParser.parseIconAppearance(
        from: unpacked.fields[Int(LXFieldType.iconAppearance.rawValue)]!
    )
    #expect(icon?.name == "account")
    #expect(icon?.fgColor == Data([0x33, 0x66, 0x99]))
}

// MARK: - Mixed-Type Fields

@Test("Decoder accepts fields with heterogeneous value types (str/uint/array/bin)")
func testHeterogeneousFieldsDecode() throws {
    let sender = Identity()
    let receiver = Identity()

    let fields: [Int: Data] = [
        Int(LXFieldType.thread.rawValue): LXMFMsgpack.str("thread-1"),
        Int(LXFieldType.renderer.rawValue): LXMFMsgpack.uint(2), // markdown
        Int(LXFieldType.iconAppearance.rawValue):
            LXMFMsgpack.arrayHeader(count: 3)
            + LXMFMsgpack.str("person")
            + LXMFMsgpack.bin(Data([0xFF, 0x00, 0x00]))
            + LXMFMsgpack.bin(Data([0x00, 0xFF, 0x00])),
        Int(LXFieldType.group.rawValue): LXMFMsgpack.bin(Data(repeating: 0xAB, count: 16)),
        // An unknown extension field with a UTF-8 string value -- decoder must
        // preserve the bytes verbatim without rejecting the message.
        0x42: LXMFMsgpack.str("custom-extension-payload"),
    ]

    let message = try composeMessage(sender: sender, receiver: receiver, fields: fields)
    let unpacked = try LXMessage.unpack(from: message.pack())

    #expect(unpacked.fields.count == fields.count)
    for (k, v) in fields {
        #expect(unpacked.fields[k] == v, "field \(k) survived round-trip")
    }
    #expect(LXMFFieldParser.parseThread(
        from: unpacked.fields[Int(LXFieldType.thread.rawValue)]!) == "thread-1")
    #expect(LXMFFieldParser.parseRenderer(
        from: unpacked.fields[Int(LXFieldType.renderer.rawValue)]!) == .markdown)
    #expect(LXMFFieldParser.parseGroup(
        from: unpacked.fields[Int(LXFieldType.group.rawValue)]!)?.count == 16)
}

// MARK: - Signature Roundtrip Canary

@Test("Decode + repack yields byte-identical wire bytes (signature still valid)")
func testRepackPreservesSignature() throws {
    let sender = Identity()
    let receiver = Identity()
    let original = try composeMessage(
        sender: sender,
        receiver: receiver,
        fields: [
            Int(LXFieldType.thread.rawValue): LXMFMsgpack.str("t1"),
            Int(LXFieldType.image.rawValue):
                LXMFMsgpack.arrayHeader(count: 2)
                + LXMFMsgpack.str("png")
                + LXMFMsgpack.bin(Data([0x89, 0x50, 0x4E, 0x47])),
        ]
    )
    let wire = original.pack()
    let unpacked = try LXMessage.unpack(from: wire)
    let repacked = unpacked.pack()
    #expect(repacked == wire, "repack must be byte-identical to preserve signature semantics")
    #expect(unpacked.verify(senderIdentity: sender))
}

// MARK: - 5-Element Payload (Stamp Present)

@Test("Decoder accepts 5-element payload with stamp and exposes raw bytes")
func testStampPayloadDecodes() throws {
    let sender = Identity()
    let receiver = Identity()

    // Manually build a wire message with a stamp appended.
    let timestamp = Date().timeIntervalSince1970
    let titleData = Data("t".utf8)
    let contentData = Data("c".utf8)
    let fields: [Int: Data] = [:]
    let stampInner = Data(repeating: 0xCD, count: 16)

    var payload = Data()
    payload.append(LXMFMsgpack.arrayHeader(count: 5))
    payload.append(LXMFMsgpack.float64(timestamp))
    payload.append(LXMFMsgpack.bin(titleData))
    payload.append(LXMFMsgpack.bin(contentData))
    payload.append(LXMFMsgpack.mapHeader(count: fields.count))
    payload.append(LXMFMsgpack.bin(stampInner))

    var wire = Data()
    wire.append(receiver.hash.data)
    wire.append(sender.hash.data)
    let hashedPart = receiver.hash.data + sender.hash.data + payload
    let messageId = Data(SHA256.hash(data: hashedPart))
    let signature = try sender.sign(hashedPart + messageId)
    wire.append(signature)
    wire.append(payload)

    let message = try LXMessage.unpack(from: wire)
    #expect(message.stamp == stampInner)
    #expect(message.fields.isEmpty)
    #expect(message.verify(senderIdentity: sender))
}

// MARK: - Announce App Data

@Test("LXMFAnnounce.parseAppData accepts raw UTF-8 display name")
func testAnnounceAppDataPlainUTF8() {
    let raw = Data("Alice".utf8)
    let parsed = LXMFAnnounce.parseAppData(raw)
    #expect(parsed?.displayName == raw)
    #expect(parsed?.stampCost == nil)
}

@Test("LXMFAnnounce.parseAppData accepts msgpack [display_name, stamp_cost]")
func testAnnounceAppDataMsgpackForm() {
    var data = Data()
    data.append(LXMFMsgpack.arrayHeader(count: 2))
    data.append(LXMFMsgpack.bin(Data("Alice".utf8)))
    data.append(LXMFMsgpack.uint(12))
    let parsed = LXMFAnnounce.parseAppData(data)
    #expect(parsed?.displayName == Data("Alice".utf8))
    #expect(parsed?.stampCost == 12)
}

@Test("LXMFAnnounce.parseAppData returns nil for empty input")
func testAnnounceAppDataEmpty() {
    #expect(LXMFAnnounce.parseAppData(Data()) == nil)
}

@Test("LXMFAnnounce.parseAppData falls back to UTF-8 when array is malformed")
func testAnnounceAppDataMalformedArrayFallsBack() {
    // Bytes that look like the start of a fixarray but truncate mid-name --
    // the parser should fall back to treating the whole thing as a name.
    let data = Data([0x92, 0xC4]) // fixarray(2) + bin8 with no length byte
    let parsed = LXMFAnnounce.parseAppData(data)
    #expect(parsed?.displayName == data)
    #expect(parsed?.stampCost == nil)
}

// MARK: - msgpack Value Span Helper

@Test("LXMFMsgpack.valueSpan walks nested containers")
func testValueSpanNested() {
    // fixarray(2) [ fixmap(1) {1: bin8(2)..}, fixstr "x" ]
    let bytes: [UInt8] = [
        0x92,                       // fixarray(2)
        0x81,                       // fixmap(1)
        0x01,                       // key 1
        0xC4, 0x02, 0x10, 0x20,     // bin8(2)
        0xA1, 0x78,                 // fixstr "x"
    ]
    let span = LXMFMsgpack.valueSpan(bytes: bytes, offset: 0)
    #expect(span == 0..<bytes.count)
}

@Test("LXMFMsgpack.valueSpan returns nil for truncated input")
func testValueSpanTruncated() {
    // bin8 claims 5 bytes but only 2 follow
    let bytes: [UInt8] = [0xC4, 0x05, 0x01, 0x02]
    #expect(LXMFMsgpack.valueSpan(bytes: bytes, offset: 0) == nil)
}
