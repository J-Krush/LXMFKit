// SPDX-License-Identifier: MIT
// AnnounceAppDataTests.swift — LXMF announce app_data pack/parse (0.5.0+)

import Testing
import Foundation
@testable import LXMFKit

@Suite("Announce app_data 0.5.0+")
struct AnnounceAppDataTests {

    @Test("Announce app_data packs display name, nil stamp, SF_COMPRESSION")
    func announcePackParseRoundTrip() {
        let packed = LXMFAnnounce.packAppData(displayName: "Traveler", stampCost: nil)
        let parsed = LXMFAnnounce.parseAppData(packed)
        #expect(parsed != nil)
        #expect(LXMFAnnounce.displayName(from: packed) == "Traveler")
        #expect(LXMFAnnounce.stampCost(from: packed) == nil)
        #expect(LXMFAnnounce.compressionSupported(from: packed) == true)
    }

    @Test("Legacy UTF-8 announce still yields display name and default compression")
    func legacyUTF8Announce() {
        let raw = Data("Alice".utf8)
        #expect(LXMFAnnounce.displayName(from: raw) == "Alice")
        #expect(LXMFAnnounce.compressionSupported(from: raw) == true)
        #expect(LXMFAnnounce.stampCost(from: raw) == nil)
    }

    @Test("Stamp cost encoded in announce app_data")
    func announceStampCost() {
        let packed = LXMFAnnounce.packAppData(displayName: "Bob", stampCost: 16)
        #expect(LXMFAnnounce.stampCost(from: packed) == 16)
        #expect(LXMFAnnounce.displayName(from: packed) == "Bob")
        #expect(LXMFAnnounce.compressionSupported(from: packed) == true)
    }

    @Test("Legacy two-element stamp array still parses")
    func legacyTwoElementStampArray() {
        var data = LXMFMsgpack.arrayHeader(count: 2)
        data.append(LXMFMsgpack.bin(Data("Alice".utf8)))
        data.append(LXMFMsgpack.uint(12))
        #expect(LXMFAnnounce.displayName(from: data) == "Alice")
        #expect(LXMFAnnounce.stampCost(from: data) == 12)
    }
}
