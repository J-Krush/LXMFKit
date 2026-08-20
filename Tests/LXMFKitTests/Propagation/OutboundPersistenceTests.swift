// SPDX-License-Identifier: MIT
// OutboundPersistenceTests.swift — Round-trip helpers for pending outbound disk store

import Testing
import Foundation
@testable import LXMFKit

@Suite("Outbound persistence")
struct OutboundPersistenceTests {
    @Test("save/load/remove round-trip")
    func roundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = try OutboundPersistence(directory: dir)
        let messageId = Data(repeating: 0x11, count: 32)
        let packed = Data(repeating: 0x22, count: 64)
        let dest = Data(repeating: 0x33, count: 16)
        try store.save(messageId: messageId, packedWire: packed, method: 2, destinationHash: dest)
        let loaded = store.loadAll()
        #expect(loaded.count == 1)
        #expect(loaded[0].method == 2)
        #expect(loaded[0].messageIdHex.count == 64)
        store.remove(messageId: messageId)
        #expect(store.loadAll().isEmpty)
    }
}
