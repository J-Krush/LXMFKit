// SPDX-License-Identifier: MIT
// LXMFFieldParserTests.swift -- Tests for LXMF field parsing (image and file attachments)

import Testing
import Foundation
@testable import LXMFKit

// MARK: - Image Field Tests

@Test func testParseImageValidFixstr() {
    // fixarray(2) + fixstr(3)"png" + bin8(5)imageBytes
    // 0x92 = fixarray of 2
    // 0xa3 = fixstr of length 3
    // "png" = [0x70, 0x6e, 0x67]
    // 0xc4 = bin8, 0x05 = 5 bytes
    // image bytes: [0x89, 0x50, 0x4e, 0x47, 0x0d]
    let data = Data([
        0x92,                           // fixarray(2)
        0xa3, 0x70, 0x6e, 0x67,         // fixstr(3) "png"
        0xc4, 0x05,                     // bin8, length 5
        0x89, 0x50, 0x4e, 0x47, 0x0d   // image bytes (PNG header fragment)
    ])
    let result = LXMFFieldParser.parseImage(from: data)
    #expect(result != nil)
    #expect(result?.format == "png")
    #expect(result?.imageData.count == 5)
    #expect(result?.imageData == Data([0x89, 0x50, 0x4e, 0x47, 0x0d]))
}

@Test func testParseImageStr8Format() {
    // fixarray(2) + str8(4)"webp" + bin8(3)imageBytes
    // 0xd9 = str8, 0x04 = length 4
    let data = Data([
        0x92,                           // fixarray(2)
        0xd9, 0x04, 0x77, 0x65, 0x62, 0x70, // str8(4) "webp"
        0xc4, 0x03,                     // bin8, length 3
        0x01, 0x02, 0x03               // image bytes
    ])
    let result = LXMFFieldParser.parseImage(from: data)
    #expect(result != nil)
    #expect(result?.format == "webp")
    #expect(result?.imageData.count == 3)
}

@Test func testParseImageBin16() {
    // fixarray(2) + fixstr(3)"jpg" + bin16(256 bytes)
    var data = Data([
        0x92,                           // fixarray(2)
        0xa3, 0x6a, 0x70, 0x67,         // fixstr(3) "jpg"
        0xc5, 0x01, 0x00               // bin16, length 256
    ])
    data.append(Data(repeating: 0xFF, count: 256))
    let result = LXMFFieldParser.parseImage(from: data)
    #expect(result != nil)
    #expect(result?.format == "jpg")
    #expect(result?.imageData.count == 256)
}

@Test func testParseImageBin32() {
    // fixarray(2) + fixstr(3)"png" + bin32(4 bytes)
    let data = Data([
        0x92,                           // fixarray(2)
        0xa3, 0x70, 0x6e, 0x67,         // fixstr(3) "png"
        0xc6, 0x00, 0x00, 0x00, 0x04,  // bin32, length 4
        0x01, 0x02, 0x03, 0x04         // image bytes
    ])
    let result = LXMFFieldParser.parseImage(from: data)
    #expect(result != nil)
    #expect(result?.format == "png")
    #expect(result?.imageData.count == 4)
}

@Test func testParseImageEmptyData() {
    let result = LXMFFieldParser.parseImage(from: Data())
    #expect(result == nil)
}

@Test func testParseImageTruncatedData() {
    // Only array header, no elements
    let result = LXMFFieldParser.parseImage(from: Data([0x92]))
    #expect(result == nil)
}

@Test func testParseImageWrongArraySize() {
    // fixarray(1) instead of fixarray(2)
    let data = Data([0x91, 0xa3, 0x70, 0x6e, 0x67])
    let result = LXMFFieldParser.parseImage(from: data)
    #expect(result == nil)
}

@Test func testParseImageNotAnArray() {
    // 0xc0 = nil, not an array
    let data = Data([0xc0])
    let result = LXMFFieldParser.parseImage(from: data)
    #expect(result == nil)
}

@Test func testParseImageTruncatedBinData() {
    // Valid header but bin8 claims 10 bytes, only 3 provided
    let data = Data([
        0x92,
        0xa3, 0x70, 0x6e, 0x67,         // fixstr(3) "png"
        0xc4, 0x0a,                     // bin8, length 10
        0x01, 0x02, 0x03               // only 3 bytes
    ])
    let result = LXMFFieldParser.parseImage(from: data)
    #expect(result == nil)
}

// MARK: - File Attachment Tests

@Test func testParseFileAttachmentsSingleFile() {
    // fixarray(1) outer, each inner: fixarray(2) [fixstr, bin8]
    // File: "test.txt" (8 chars), 3 bytes content
    let data = Data([
        0x91,                                                       // fixarray(1) outer
        0x92,                                                       // fixarray(2) inner
        0xa8, 0x74, 0x65, 0x73, 0x74, 0x2e, 0x74, 0x78, 0x74,     // fixstr(8) "test.txt"
        0xc4, 0x03,                                                 // bin8, length 3
        0x48, 0x69, 0x21                                            // "Hi!"
    ])
    let result = LXMFFieldParser.parseFileAttachments(from: data)
    #expect(result.count == 1)
    #expect(result[0].fileName == "test.txt")
    #expect(result[0].fileData == Data([0x48, 0x69, 0x21]))
}

@Test func testParseFileAttachmentsMultipleFiles() {
    // fixarray(2) outer, two inner [fixstr, bin8] entries
    let data = Data([
        0x92,                                       // fixarray(2) outer
        0x92,                                       // fixarray(2) inner #1
        0xa5, 0x61, 0x2e, 0x74, 0x78, 0x74,         // fixstr(5) "a.txt"
        0xc4, 0x02, 0x41, 0x42,                     // bin8(2) "AB"
        0x92,                                       // fixarray(2) inner #2
        0xa5, 0x62, 0x2e, 0x74, 0x78, 0x74,         // fixstr(5) "b.txt"
        0xc4, 0x01, 0x43                            // bin8(1) "C"
    ])
    let result = LXMFFieldParser.parseFileAttachments(from: data)
    #expect(result.count == 2)
    #expect(result[0].fileName == "a.txt")
    #expect(result[1].fileName == "b.txt")
}

@Test func testParseFileAttachmentsEmptyData() {
    let result = LXMFFieldParser.parseFileAttachments(from: Data())
    #expect(result.isEmpty)
}

@Test func testParseFileAttachmentsMalformedSkipped() {
    // fixarray(2) outer with one valid and one malformed inner entry
    // Second entry is just nil (0xc0) instead of an array
    let data = Data([
        0x92,                                       // fixarray(2) outer
        0x92,                                       // fixarray(2) inner #1 (valid)
        0xa5, 0x61, 0x2e, 0x74, 0x78, 0x74,         // fixstr(5) "a.txt"
        0xc4, 0x02, 0x41, 0x42,                     // bin8(2) "AB"
        0xc0                                        // nil (malformed entry)
    ])
    let result = LXMFFieldParser.parseFileAttachments(from: data)
    #expect(result.count == 1)
    #expect(result[0].fileName == "a.txt")
}

@Test func testParseFileAttachmentsNotAnArray() {
    // Not an array at all
    let data = Data([0xc0])
    let result = LXMFFieldParser.parseFileAttachments(from: data)
    #expect(result.isEmpty)
}
