// SPDX-License-Identifier: MIT
// LXMFImageField.swift -- Typed value for LXMF FIELD_IMAGE (0x06)

import Foundation

/// Represents a parsed LXMF image field value.
///
/// LXMF FIELD_IMAGE is a msgpack 2-element array: [format_string, image_bytes].
/// The format string indicates the image type (e.g., "png", "jpg", "webp").
public struct LXMFImageField: Sendable {
    /// Image format string (e.g., "png", "jpg", "webp").
    public let format: String
    /// Raw image data bytes.
    public let imageData: Data

    public init(format: String, imageData: Data) {
        self.format = format
        self.imageData = imageData
    }
}
