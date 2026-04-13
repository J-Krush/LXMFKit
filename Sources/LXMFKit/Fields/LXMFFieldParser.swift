// SPDX-License-Identifier: MIT
// LXMFFieldParser.swift -- Manual msgpack parser for LXMF field sub-structures
//
// LXMF fields use heterogeneous msgpack arrays that the Codable msgpack library
// cannot decode. This parser reads raw bytes manually, following the same pattern
// established in Phase 06 for propagation format parsing.
//
// Source: https://github.com/markqvist/LXMF/blob/master/LXMF/LXMessage.py

import Foundation

/// Stateless namespace for parsing LXMF field sub-structures from raw msgpack bytes.
///
/// Follows the stateless enum namespace pattern established by Announce and PathRequest.
public enum LXMFFieldParser {

    // MARK: - Image Parsing

    /// Parse an LXMF FIELD_IMAGE value from raw msgpack bytes.
    ///
    /// LXMF FIELD_IMAGE is a 2-element msgpack array: `[format_string, image_bytes]`.
    /// Returns nil on any parse failure (empty data, truncated, wrong structure).
    ///
    /// Supports:
    /// - fixstr (0xa0-0xbf) and str8 (0xd9) for the format string
    /// - bin8 (0xc4), bin16 (0xc5), and bin32 (0xc6) for image data
    ///
    /// - Parameter data: Raw msgpack bytes from LXMessage.fields[LXFieldType.image.rawValue].
    /// - Returns: Parsed image field, or nil if data is malformed.
    public static func parseImage(from data: Data) -> LXMFImageField? {
        let bytes = Array(data)
        var offset = 0

        // T-07-05: Bounds-check every byte offset before reading
        guard offset < bytes.count else { return nil }

        // Read array header -- expect fixarray of exactly 2 elements (0x92)
        let arrayByte = bytes[offset]
        guard arrayByte & 0xF0 == 0x90 else { return nil }
        let arrayLen = Int(arrayByte & 0x0F)
        guard arrayLen == 2 else { return nil }
        offset += 1

        // Read format string (fixstr 0xa0-0xbf or str8 0xd9)
        guard let (formatString, newOffset1) = readString(bytes: bytes, offset: offset) else {
            return nil
        }
        offset = newOffset1

        // Read image binary data (bin8 0xc4, bin16 0xc5, bin32 0xc6)
        guard let (imageData, _) = readBin(bytes: bytes, offset: offset) else {
            return nil
        }

        return LXMFImageField(format: formatString, imageData: imageData)
    }

    // MARK: - File Attachment Parsing

    /// Parse LXMF FIELD_FILE_ATTACHMENTS from raw msgpack bytes.
    ///
    /// LXMF FIELD_FILE_ATTACHMENTS is a msgpack array of 2-element arrays:
    /// `[[filename_string, file_bytes], ...]`.
    /// Malformed entries are skipped rather than failing the entire parse.
    ///
    /// - Parameter data: Raw msgpack bytes from LXMessage.fields[LXFieldType.fileAttachments.rawValue].
    /// - Returns: Array of parsed file attachments (empty if data is malformed).
    public static func parseFileAttachments(from data: Data) -> [LXMFFileAttachment] {
        let bytes = Array(data)
        var offset = 0

        // Read outer array header
        guard offset < bytes.count else { return [] }
        guard let outerLen = readArrayLength(bytes: bytes, offset: &offset) else {
            return []
        }

        var attachments: [LXMFFileAttachment] = []

        for _ in 0..<outerLen {
            // Each entry should be a 2-element array [filename, filedata]
            guard offset < bytes.count else { break }

            let innerByte = bytes[offset]
            // Must be a fixarray of 2
            guard innerByte & 0xF0 == 0x90 else {
                // Malformed entry -- skip this byte and try to continue
                // In practice, we can't reliably skip unknown msgpack values
                // so we stop parsing here
                break
            }
            let innerLen = Int(innerByte & 0x0F)
            guard innerLen == 2 else { break }
            offset += 1

            // Read filename string
            guard let (fileName, newOffset1) = readString(bytes: bytes, offset: offset) else {
                break
            }
            offset = newOffset1

            // Read file data binary
            guard let (fileData, newOffset2) = readBin(bytes: bytes, offset: offset) else {
                break
            }
            offset = newOffset2

            attachments.append(LXMFFileAttachment(fileName: fileName, fileData: fileData))
        }

        return attachments
    }

    // MARK: - Private Helpers

    /// Read a msgpack string value (fixstr or str8) at the given offset.
    ///
    /// - Parameters:
    ///   - bytes: The byte array to read from.
    ///   - offset: Current position in the byte array.
    /// - Returns: Tuple of (string value, new offset after reading), or nil on failure.
    private static func readString(bytes: [UInt8], offset: Int) -> (String, Int)? {
        guard offset < bytes.count else { return nil }
        let tag = bytes[offset]
        var pos = offset + 1

        let strLen: Int
        if tag & 0xE0 == 0xA0 {
            // fixstr: 0xa0-0xbf, length in lower 5 bits
            strLen = Int(tag & 0x1F)
        } else if tag == 0xD9 {
            // str8: next byte is length
            guard pos < bytes.count else { return nil }
            strLen = Int(bytes[pos])
            pos += 1
        } else {
            return nil
        }

        // T-07-05: Bounds-check before reading string bytes
        guard pos + strLen <= bytes.count else { return nil }
        let strData = Data(bytes[pos..<pos + strLen])
        guard let str = String(data: strData, encoding: .utf8) else { return nil }
        return (str, pos + strLen)
    }

    /// Read a msgpack binary value (bin8, bin16, or bin32) at the given offset.
    ///
    /// - Parameters:
    ///   - bytes: The byte array to read from.
    ///   - offset: Current position in the byte array.
    /// - Returns: Tuple of (binary data, new offset after reading), or nil on failure.
    private static func readBin(bytes: [UInt8], offset: Int) -> (Data, Int)? {
        guard offset < bytes.count else { return nil }
        let tag = bytes[offset]
        var pos = offset + 1

        let binLen: Int
        switch tag {
        case 0xC4: // bin8
            guard pos < bytes.count else { return nil }
            binLen = Int(bytes[pos])
            pos += 1
        case 0xC5: // bin16
            guard pos + 2 <= bytes.count else { return nil }
            binLen = Int(bytes[pos]) << 8 | Int(bytes[pos + 1])
            pos += 2
        case 0xC6: // bin32
            guard pos + 4 <= bytes.count else { return nil }
            binLen = Int(bytes[pos]) << 24 | Int(bytes[pos + 1]) << 16 |
                     Int(bytes[pos + 2]) << 8 | Int(bytes[pos + 3])
            pos += 4
        default:
            return nil
        }

        // T-07-05: Bounds-check before reading binary bytes
        guard pos + binLen <= bytes.count else { return nil }
        let binData = Data(bytes[pos..<pos + binLen])
        return (binData, pos + binLen)
    }

    /// Read a msgpack array length (fixarray or array16) and advance offset.
    ///
    /// - Parameters:
    ///   - bytes: The byte array to read from.
    ///   - offset: Current position, advanced past the header on success.
    /// - Returns: The array length, or nil on failure.
    private static func readArrayLength(bytes: [UInt8], offset: inout Int) -> Int? {
        guard offset < bytes.count else { return nil }
        let tag = bytes[offset]

        if tag & 0xF0 == 0x90 {
            // fixarray: 0x90-0x9f, length in lower 4 bits
            let len = Int(tag & 0x0F)
            offset += 1
            return len
        } else if tag == 0xDC {
            // array16: next 2 bytes are length
            guard offset + 3 <= bytes.count else { return nil }
            let len = Int(bytes[offset + 1]) << 8 | Int(bytes[offset + 2])
            offset += 3
            return len
        }
        return nil
    }
}
