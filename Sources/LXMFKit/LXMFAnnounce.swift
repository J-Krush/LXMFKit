// SPDX-License-Identifier: MIT
// LXMFAnnounce.swift -- Python 0.5.0+ announce app_data pack/parse (Python LXMF / Python LXMF peers)
//
// Canonical peer announce: msgpack `[display_name_utf8, stamp_cost_or_nil, [SF_COMPRESSION]]`.
// Legacy clients send raw UTF-8 display name only.

import Foundation

/// Parsed view of an LXMF destination announce's `app_data`.
public struct LXMFAnnounceAppData: Sendable, Equatable {
    /// Display name bytes (UTF-8). Decode with `String(data:encoding:.utf8)`.
    public let displayName: Data
    /// Advertised inbound stamp cost (0–254), if present.
    public let stampCost: Int?
    /// Whether the peer advertises bz2 Resource compression (`SF_COMPRESSION`).
    public let supportsCompression: Bool

    public init(displayName: Data, stampCost: Int?, supportsCompression: Bool) {
        self.displayName = displayName
        self.stampCost = stampCost
        self.supportsCompression = supportsCompression
    }
}

/// Parsed Python LXMF propagation-node announce (7-element msgpack array).
public struct LXMFPropagationNodeAnnounce: Sendable, Equatable {
    public let legacyFlag: Bool
    public let timebase: Int
    public let enabled: Bool
    /// Per-transfer limit in kilobytes (Python PN app_data index 3).
    public let transferLimitKB: Int
    public let syncLimit: Int
    public let stampCosts: [Int]
    public let metadata: Data?

    public var stampCost: Int? { stampCosts.first }
}

public enum LXMFAnnounce {

    /// Pack Python `get_announce_app_data`: `[name, stamp_cost, [SF_COMPRESSION]]`.
    public static func packAppData(displayName: String, stampCost: Int? = nil) -> Data {
        var out = LXMFMsgpack.arrayHeader(count: 3)
        out.append(LXMFMsgpack.bin(Data(displayName.utf8)))
        if let stampCost, stampCost > 0, stampCost < 255 {
            out.append(LXMFMsgpack.uint(UInt64(stampCost)))
        } else {
            out.append(LXMFMsgpack.nullValue())
        }
        out.append(LXMFMsgpack.arrayHeader(count: 1))
        out.append(LXMFMsgpack.uint(UInt64(LXMFConstants.sfCompression)))
        return out
    }

    /// Parse regular LXMF delivery announce `app_data`.
    public static func parseAppData(_ appData: Data) -> LXMFAnnounceAppData? {
        guard !appData.isEmpty else { return nil }
        let bytes = Array(appData)

        if let parsed = parseMsgpackPeerAnnounce(bytes) {
            return parsed
        }
        return LXMFAnnounceAppData(
            displayName: appData,
            stampCost: nil,
            supportsCompression: true
        )
    }

    /// Display name helper matching Python `display_name_from_app_data`.
    public static func displayName(from appData: Data) -> String? {
        guard let parsed = parseAppData(appData) else { return nil }
        return String(data: parsed.displayName, encoding: .utf8)?
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty
    }

    /// Stamp cost helper matching Python `stamp_cost_from_app_data`.
    public static func stampCost(from appData: Data) -> Int? {
        parseAppData(appData)?.stampCost
    }

    /// Compression helper matching Python `compression_support_from_app_data`.
    public static func compressionSupported(from appData: Data) -> Bool {
        parseAppData(appData)?.supportsCompression ?? true
    }

    /// Parse propagation-node announce when `pn_announce_data_is_valid`.
    public static func parsePropagationNodeAppData(_ appData: Data) -> LXMFPropagationNodeAnnounce? {
        let bytes = Array(appData)
        guard let (count, afterHeader) = LXMFMsgpack.readArrayHeader(bytes: bytes, offset: 0),
              count >= 7 else { return nil }
        var pos = afterHeader

        let legacy: Bool
        switch bytes[pos] {
        case 0xC2: legacy = false; pos += 1
        case 0xC3: legacy = true; pos += 1
        default:
            guard let (legacyRaw, p1) = LXMFMsgpack.readUnsignedInt(bytes: bytes, offset: pos) else { return nil }
            legacy = legacyRaw != 0
            pos = p1
        }

        let timebase: Int
        if pos < bytes.count, bytes[pos] == 0xCB, pos + 9 <= bytes.count {
            var bits: UInt64 = 0
            for i in 0..<8 { bits = (bits << 8) | UInt64(bytes[pos + 1 + i]) }
            timebase = Int(Double(bitPattern: bits))
            pos += 9
        } else {
            guard let (tb, p2) = readSignedInt(bytes: bytes, offset: pos) else { return nil }
            timebase = tb
            pos = p2
        }

        guard pos < bytes.count else { return nil }
        let enabled: Bool
        switch bytes[pos] {
        case 0xC2: enabled = false; pos += 1
        case 0xC3: enabled = true; pos += 1
        default: return nil
        }

        guard let (transferLimit, p3) = readSignedInt(bytes: bytes, offset: pos) else { return nil }
        pos = p3
        guard let (syncLimit, p4) = readSignedInt(bytes: bytes, offset: pos) else { return nil }
        pos = p4

        guard let (stampArrayCount, p5) = LXMFMsgpack.readArrayHeader(bytes: bytes, offset: pos),
              stampArrayCount >= 1 else { return nil }
        pos = p5
        var stampCosts: [Int] = []
        for _ in 0..<stampArrayCount {
            guard let (value, pNext) = readSignedInt(bytes: bytes, offset: pos) else { return nil }
            stampCosts.append(value)
            pos = pNext
        }

        guard let (metaCount, p6) = LXMFMsgpack.readMapHeader(bytes: bytes, offset: pos) else { return nil }
        pos = p6
        for _ in 0..<metaCount {
            guard let (_, pKey) = LXMFMsgpack.readUnsignedInt(bytes: bytes, offset: pos) else { return nil }
            pos = pKey
            guard let valueEnd = LXMFMsgpack.nextValueEnd(bytes: bytes, offset: pos) else { return nil }
            pos = valueEnd
        }
        let metadata = Data(bytes[afterHeader..<pos])

        return LXMFPropagationNodeAnnounce(
            legacyFlag: legacy,
            timebase: timebase,
            enabled: enabled,
            transferLimitKB: transferLimit,
            syncLimit: syncLimit,
            stampCosts: stampCosts,
            metadata: metadata.isEmpty ? nil : metadata
        )
    }

    /// Python `pn_announce_data_is_valid` structural check.
    public static func propagationNodeAppDataIsValid(_ appData: Data) -> Bool {
        parsePropagationNodeAppData(appData) != nil
    }

    // MARK: - Private

    private static func parseMsgpackPeerAnnounce(_ bytes: [UInt8]) -> LXMFAnnounceAppData? {
        guard let (count, afterHeader) = LXMFMsgpack.readArrayHeader(bytes: bytes, offset: 0),
              count >= 1 else { return nil }
        guard let (nameData, afterName) = LXMFMsgpack.readBinOrStr(bytes: bytes, offset: afterHeader) else {
            return nil
        }
        var pos = afterName
        var stampCost: Int?
        if count >= 2 {
            if bytes[pos] == 0xC0 {
                pos += 1
            } else if let (cost, afterCost) = LXMFMsgpack.readUnsignedInt(bytes: bytes, offset: pos),
                      cost <= 254 {
                stampCost = Int(cost)
                pos = afterCost
            } else {
                return nil
            }
        }
        var supportsCompression = true
        if count >= 3 {
            guard let (featureCount, afterFeatures) = LXMFMsgpack.readArrayHeader(bytes: bytes, offset: pos) else {
                return nil
            }
            pos = afterFeatures
            var features: [UInt64] = []
            for _ in 0..<featureCount {
                guard let (feature, afterFeature) = LXMFMsgpack.readUnsignedInt(bytes: bytes, offset: pos) else {
                    return nil
                }
                features.append(feature)
                pos = afterFeature
            }
            supportsCompression = features.contains(UInt64(LXMFConstants.sfCompression))
        }
        return LXMFAnnounceAppData(
            displayName: nameData,
            stampCost: stampCost,
            supportsCompression: supportsCompression
        )
    }

    private static func readSignedInt(bytes: [UInt8], offset: Int) -> (Int, Int)? {
        guard offset < bytes.count else { return nil }
        let tag = bytes[offset]
        if tag & 0x80 == 0x00 { return (Int(tag), offset + 1) }
        if tag == 0xD0, offset + 2 <= bytes.count {
            return (Int(Int8(bitPattern: bytes[offset + 1])), offset + 2)
        }
        if tag == 0xD1, offset + 3 <= bytes.count {
            let v = Int16(bitPattern: UInt16(bytes[offset + 1]) << 8 | UInt16(bytes[offset + 2]))
            return (Int(v), offset + 3)
        }
        if tag == 0xD2, offset + 5 <= bytes.count {
            var v: Int32 = 0
            for i in 0..<4 { v = (v << 8) | Int32(bytes[offset + 1 + i]) }
            return (Int(v), offset + 5)
        }
        if let (u, next) = LXMFMsgpack.readUnsignedInt(bytes: bytes, offset: offset) {
            return (Int(u), next)
        }
        return nil
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
