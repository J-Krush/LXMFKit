// SPDX-License-Identifier: MIT
// LXMFAnnounce.swift -- Parsing helpers for LXMF announce app_data.
//
// LXMF announces carry the sender's display name in the announce packet's
// `app_data`. The canonical form is raw UTF-8 bytes (just the display name).
// Some clients add a stamp-cost signal by wrapping the data as a 2-element
// msgpack array: `[display_name_bytes, stamp_cost_uint]`. We accept either.

import Foundation

/// Parsed view of an LXMF announce's app_data payload.
public struct LXMFAnnounceAppData: Sendable, Equatable {
    /// Display name bytes (UTF-8). Decode with `String(data:encoding:.utf8)`.
    public let displayName: Data
    /// Sender's advertised stamp cost (proof-of-work bits required for messages
    /// to this destination), if signalled. `nil` for clients that send only a
    /// raw display name.
    public let stampCost: Int?

    public init(displayName: Data, stampCost: Int?) {
        self.displayName = displayName
        self.stampCost = stampCost
    }
}

public enum LXMFAnnounce {

    /// Parse an LXMF destination announce's `app_data`.
    ///
    /// First attempts the msgpack `[display_name, stamp_cost]` form (used by
    /// clients that signal a stamp cost). On any structural mismatch, falls
    /// back to treating the bytes as a raw UTF-8 display name.
    ///
    /// Returns `nil` only if `appData` is empty.
    ///
    /// - Parameter appData: Raw bytes from the announce packet's app_data field.
    /// - Returns: A parsed view, or `nil` if `appData` is empty.
    public static func parseAppData(_ appData: Data) -> LXMFAnnounceAppData? {
        guard !appData.isEmpty else { return nil }

        let bytes = Array(appData)

        // Try msgpack array form: [display_name_bytes, stamp_cost_uint, ...]
        if let (count, afterHeader) = LXMFMsgpack.readArrayHeader(bytes: bytes, offset: 0),
           count >= 2,
           let (nameData, afterName) = LXMFMsgpack.readBinOrStr(bytes: bytes, offset: afterHeader),
           let (cost, _) = LXMFMsgpack.readUnsignedInt(bytes: bytes, offset: afterName),
           cost <= 254 {
            return LXMFAnnounceAppData(displayName: nameData, stampCost: Int(cost))
        }

        // Fall back to raw UTF-8 display name.
        return LXMFAnnounceAppData(displayName: appData, stampCost: nil)
    }
}
