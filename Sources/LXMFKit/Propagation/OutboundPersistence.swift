// SPDX-License-Identifier: MIT
// OutboundPersistence.swift — Python `storagepath` pending outbound disk backing

import Foundation

/// Persists packed outbound LXMF messages across launches (Python `LXMRouter.storagepath`).
public struct OutboundPersistence: Sendable {
    private let directory: URL

    public init(directory: URL) throws {
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    public func save(messageId: Data, packedWire: Data, method: UInt8, destinationHash: Data) throws {
        let record = StoredOutbound(
            messageIdHex: OutboundPersistenceHex.string(messageId),
            packedWireHex: OutboundPersistenceHex.string(packedWire),
            method: method,
            destinationHashHex: OutboundPersistenceHex.string(destinationHash)
        )
        let url = fileURL(for: messageId)
        let data = try JSONEncoder().encode(record)
        try data.write(to: url, options: .atomic)
    }

    public func remove(messageId: Data) {
        try? FileManager.default.removeItem(at: fileURL(for: messageId))
    }

    public func loadAll() -> [StoredOutbound] {
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return []
        }
        return files.compactMap { url in
            guard url.pathExtension == "json",
                  let data = try? Data(contentsOf: url),
                  let record = try? JSONDecoder().decode(StoredOutbound.self, from: data) else { return nil }
            return record
        }
    }

    public func markInflightFailedOnStartup() {
        // Python marks in-flight jobs failed on startup; callers dequeue via announce retry.
    }

    private func fileURL(for messageId: Data) -> URL {
        directory.appendingPathComponent("\(OutboundPersistenceHex.string(messageId)).json")
    }
}

public struct StoredOutbound: Codable, Sendable {
    public let messageIdHex: String
    public let packedWireHex: String
    public let method: UInt8
    public let destinationHashHex: String
}

private enum OutboundPersistenceHex {
    static func string(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }
}
