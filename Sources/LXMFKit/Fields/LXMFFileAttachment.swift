// SPDX-License-Identifier: MIT
// LXMFFileAttachment.swift -- Typed value for LXMF FIELD_FILE_ATTACHMENTS (0x01) entries

import Foundation

/// Represents a single file attachment from an LXMF message.
///
/// LXMF FIELD_FILE_ATTACHMENTS is a msgpack array of 2-element arrays: [[filename, data], ...].
public struct LXMFFileAttachment: Sendable {
    /// Original filename from the sender.
    public let fileName: String
    /// Raw file data bytes.
    public let fileData: Data

    public init(fileName: String, fileData: Data) {
        self.fileName = fileName
        self.fileData = fileData
    }
}
