// SPDX-License-Identifier: MIT
// LXMFAnnounce.swift -- Parsing helpers for LXMF announce app_data.
//
// Python LXMF 0.5.0+ packs peer announce app_data as msgpack
// `[display_name_utf8, stamp_cost_or_nil, [SF_COMPRESSION]]`.
// Legacy clients send raw UTF-8 display name only; some wrap a 2-element
// msgpack array `[display_name_bytes, stamp_cost_uint]`. We accept all forms.

import Foundation

/// Parsed view of an LXMF announce's app_data payload.
public struct LXMFAnnounceAppData: Sendable, Equatable {
    /// Display name bytes (UTF-8). Decode with `String(data:encoding:.utf8)`.
    public let displayName: Data
    /// Sender's advertised stamp cost (proof-of-work bits required for messages
    /// to this destination), if signalled. `nil` when absent or legacy-only.
    public let stampCost: Int?
    /// Whether the peer advertises bz2 Resource compression (`SF_COMPRESSION`).
    public let supportsCompression: Bool

    public init(displayName: Data, stampCost: Int?, supportsCompression: Bool = true) {
        self.displayName = displayName
        self.stampCost = stampCost
        self.supportsCompression = supportsCompression
    }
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

    /// Parse an LXMF destination announce's `app_data`.
    ///
    /// Prefers the 0.5.0+ msgpack form; falls back to legacy 2-element stamp
    /// arrays and finally raw UTF-8 display name.
    ///
    /// Returns `nil` only if `appData` is empty.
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
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
