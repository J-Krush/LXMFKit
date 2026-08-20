// SPDX-License-Identifier: MIT
// PropagationNodeStoreTests.swift — Hosted PN message store

import Testing
import Foundation
@testable import LXMFKit

@Suite("Propagation node store")
struct PropagationNodeStoreTests {
    @Test("store put/list/read/purge")
    func putGetPurge() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = try PropagationNodeStore.open(rootURL: dir)
        try await store.loadIndex()
        let dest = Data(repeating: 0xAA, count: 16)
        var blob = dest
        blob.append(Data(repeating: 0xBB, count: 32))
        let id = try await store.store(lxmfData: blob, forDestination: dest)
        #expect(await store.count == 1)
        let ids = await store.transientIds(forDestination: dest)
        #expect(ids == [id])
        let read = await store.readMessages(wanted: [id], ownedBy: dest, transferLimitBytes: nil)
        #expect(read.count == 1)
        await store.purge(transientIds: [id], ownedBy: dest)
        #expect(await store.count == 0)
    }

    @Test("PN announce app_data validates 7-element layout")
    func pnAppData() {
        var out = Data([0x97, 0xC2])
        out.append(LXMFMsgpack.float64(1_700_000_000))
        out.append(0xC3)
        out.append(LXMFMsgpack.uint(10_000))
        out.append(LXMFMsgpack.uint(256))
        out.append(LXMFMsgpack.arrayHeader(count: 3))
        out.append(LXMFMsgpack.uint(16))
        out.append(LXMFMsgpack.uint(3))
        out.append(LXMFMsgpack.uint(18))
        out.append(0x80)
        #expect(LXMFAnnounce.propagationNodeAppDataIsValid(out))
        let parsed = LXMFAnnounce.parsePropagationNodeAppData(out)
        #expect(parsed?.transferLimitKB == 10_000)
        #expect(parsed?.stampCost == 16)
    }
}
