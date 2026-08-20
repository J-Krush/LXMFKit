// SPDX-License-Identifier: MIT
// PropagationNodeStore.swift — Python LXMF subset of Python `enable_propagation` messagestore
//
// Stores propagation-packed LXMF blobs on disk and serves `/get` list/want/have
// requests from syncing peers.

import Foundation
import CryptoKit

/// On-disk propagation message store for a hosted PN (not full lxmd peering mesh).
public actor PropagationNodeStore {
    public struct Entry: Sendable {
        public let transientId: Data
        public let destinationHash: Data
        public let fileURL: URL
        public let receivedAt: TimeInterval
        public let byteCount: Int
    }

    private let rootURL: URL
    private var entries: [Data: Entry] = [:]

    private init(rootURL: URL) {
        self.rootURL = rootURL
    }

    /// Open or create a store and load the on-disk index.
    public static func open(rootURL: URL) throws -> PropagationNodeStore {
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        let store = PropagationNodeStore(rootURL: rootURL)
        return store
    }

    /// Load persisted blobs into memory. Call once after `open`.
    public func loadIndex() throws {
        entries.removeAll()
        let files = try FileManager.default.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: nil)
        for fileURL in files where !fileURL.hasDirectoryPath {
            let name = fileURL.lastPathComponent
            let parts = name.split(separator: "_")
            guard parts.count >= 3,
                  let transientId = PropagationNodeStoreData.hexData(String(parts[0])),
                  transientId.count == 32 else { continue }
            let data = try Data(contentsOf: fileURL)
            guard data.count >= 16 else { continue }
            let destHash = Data(data.prefix(16))
            entries[transientId] = Entry(
                transientId: transientId,
                destinationHash: destHash,
                fileURL: fileURL,
                receivedAt: TimeInterval(parts[1]) ?? 0,
                byteCount: data.count
            )
        }
    }

    /// Insert a propagation submit blob for `destinationHash` (16 bytes).
    @discardableResult
    public func store(lxmfData: Data, forDestination destinationHash: Data) throws -> Data {
        let transientId = Data(SHA256.hash(data: lxmfData))
        let stampPlaceholder = 0
        let filename = "\(PropagationNodeStoreData.hexString(transientId))_\(Int(Date().timeIntervalSince1970))_\(stampPlaceholder)"
        let fileURL = rootURL.appendingPathComponent(filename)
        try lxmfData.write(to: fileURL, options: .atomic)
        let entry = Entry(
            transientId: transientId,
            destinationHash: destinationHash,
            fileURL: fileURL,
            receivedAt: Date().timeIntervalSince1970,
            byteCount: lxmfData.count
        )
        entries[transientId] = entry
        return transientId
    }

    /// List transient ids for a client destination (Python list branch).
    public func transientIds(forDestination destinationHash: Data) -> [Data] {
        entries.values
            .filter { $0.destinationHash == destinationHash }
            .sorted { $0.byteCount < $1.byteCount }
            .map(\.transientId)
    }

    /// Read stored lxmf_data bytes for wanted ids owned by `destinationHash`.
    public func readMessages(
        wanted: [Data],
        ownedBy destinationHash: Data,
        transferLimitBytes: Int?
    ) -> [Data] {
        var out: [Data] = []
        var total = 24
        let overhead = 16
        for id in wanted {
            guard let entry = entries[id], entry.destinationHash == destinationHash else { continue }
            guard let data = try? Data(contentsOf: entry.fileURL) else { continue }
            let next = total + data.count + overhead
            if let limit = transferLimitBytes, next > limit { break }
            out.append(data)
            total = next
        }
        return out
    }

    /// Purge haves reported by the client (Python `data[1]` branch).
    public func purge(transientIds: [Data], ownedBy destinationHash: Data) {
        for id in transientIds {
            guard let entry = entries[id], entry.destinationHash == destinationHash else { continue }
            try? FileManager.default.removeItem(at: entry.fileURL)
            entries.removeValue(forKey: id)
        }
    }

    public var count: Int { entries.count }
}

private enum PropagationNodeStoreData {
    static func hexString(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    static func hexData(_ hex: String) -> Data? {
        let trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count % 2 == 0 else { return nil }
        var out = Data()
        var index = trimmed.startIndex
        while index < trimmed.endIndex {
            let next = trimmed.index(index, offsetBy: 2)
            guard let byte = UInt8(trimmed[index..<next], radix: 16) else { return nil }
            out.append(byte)
            index = next
        }
        return out
    }
}
