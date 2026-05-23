// SPDX-License-Identifier: MIT
// LXMFIconAppearance.swift -- Typed value for LXMF FIELD_ICON_APPEARANCE (0x04)

import Foundation

/// Represents a parsed LXMF icon-appearance field value.
///
/// Sideband encodes FIELD_ICON_APPEARANCE as a 3-element msgpack array:
/// `[icon_name_string, fg_color_bin(3), bg_color_bin(3)]` where the icon name
/// is typically an SF Symbol identifier (e.g., "account", "person.crop.circle")
/// and the color bytes are 3-byte RGB triples.
public struct LXMFIconAppearance: Sendable, Equatable {
    /// Icon identifier (typically an SF Symbol name).
    public let name: String
    /// Foreground color as a 3-byte RGB triple.
    public let fgColor: Data
    /// Background color as a 3-byte RGB triple.
    public let bgColor: Data

    public init(name: String, fgColor: Data, bgColor: Data) {
        self.name = name
        self.fgColor = fgColor
        self.bgColor = bgColor
    }
}
