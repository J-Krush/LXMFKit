// SPDX-License-Identifier: MIT
// MsgpackBytes.swift -- Manual msgpack value-span computation and writers.
//
// LXMF fields hold heterogeneous msgpack values (bin, str, int, array, map, ...).
// The Codable msgpack library cannot decode polymorphic field values, so we slice
// each field value out of the wire bytes verbatim and let typed parsers in
// LXMFFieldParser decode the structure on demand.
//
// This file provides:
//   * `LXMFMsgpack.valueSpan(bytes:offset:)` - returns the byte range of the
//     next msgpack value, walking nested arrays/maps recursively. All reads are
//     bounds-checked. Returns nil on truncated or malformed input.
//   * Encoder helpers that wrap typed Swift values into raw msgpack-encoded
//     bytes for use as LXMF field values.

import Foundation

/// Stateless helpers for measuring and producing raw msgpack-encoded byte spans.
public enum LXMFMsgpack {

    // MARK: - Value Span

    /// Compute the byte range of the next msgpack value starting at `offset`.
    ///
    /// Walks the type tag and recursively measures nested array/map containers.
    /// Returns nil if `bytes` is truncated or contains an unrecognised tag.
    ///
    /// - Parameters:
    ///   - bytes: The full byte buffer.
    ///   - offset: Position of the first byte of the value.
    /// - Returns: A half-open `start..<end` range covering the entire encoded value, or nil.
    public static func valueSpan(bytes: [UInt8], offset: Int) -> Range<Int>? {
        guard let end = nextValueEnd(bytes: bytes, offset: offset) else { return nil }
        return offset..<end
    }

    /// Same as `valueSpan` but returns just the end offset (exclusive).
    public static func nextValueEnd(bytes: [UInt8], offset: Int) -> Int? {
        guard offset < bytes.count else { return nil }
        let tag = bytes[offset]
        let pos = offset + 1

        // positive fixint  0x00-0x7F  (1 byte)
        if tag & 0x80 == 0x00 { return pos }
        // negative fixint  0xE0-0xFF  (1 byte)
        if tag & 0xE0 == 0xE0 { return pos }
        // fixstr           0xA0-0xBF  (1 + N)
        if tag & 0xE0 == 0xA0 {
            let len = Int(tag & 0x1F)
            return advance(pos, by: len, max: bytes.count)
        }
        // fixarray         0x90-0x9F  (header + N values)
        if tag & 0xF0 == 0x90 {
            let count = Int(tag & 0x0F)
            return walkContainer(bytes: bytes, offset: pos, valuesPerEntry: 1, count: count)
        }
        // fixmap           0x80-0x8F  (header + N key/value pairs)
        if tag & 0xF0 == 0x80 {
            let count = Int(tag & 0x0F)
            return walkContainer(bytes: bytes, offset: pos, valuesPerEntry: 2, count: count)
        }

        switch tag {
        // nil, false, true
        case 0xC0, 0xC2, 0xC3:
            return pos
        // bin 8 / 16 / 32
        case 0xC4:
            guard let len = readUInt(bytes: bytes, offset: pos, width: 1) else { return nil }
            return advance(pos + 1, by: len, max: bytes.count)
        case 0xC5:
            guard let len = readUInt(bytes: bytes, offset: pos, width: 2) else { return nil }
            return advance(pos + 2, by: len, max: bytes.count)
        case 0xC6:
            guard let len = readUInt(bytes: bytes, offset: pos, width: 4) else { return nil }
            return advance(pos + 4, by: len, max: bytes.count)
        // ext 8 / 16 / 32
        case 0xC7:
            guard let len = readUInt(bytes: bytes, offset: pos, width: 1) else { return nil }
            return advance(pos + 1 + 1, by: len, max: bytes.count) // +1 for type byte
        case 0xC8:
            guard let len = readUInt(bytes: bytes, offset: pos, width: 2) else { return nil }
            return advance(pos + 2 + 1, by: len, max: bytes.count)
        case 0xC9:
            guard let len = readUInt(bytes: bytes, offset: pos, width: 4) else { return nil }
            return advance(pos + 4 + 1, by: len, max: bytes.count)
        // float 32 / 64
        case 0xCA: return advance(pos, by: 4, max: bytes.count)
        case 0xCB: return advance(pos, by: 8, max: bytes.count)
        // uint 8/16/32/64
        case 0xCC: return advance(pos, by: 1, max: bytes.count)
        case 0xCD: return advance(pos, by: 2, max: bytes.count)
        case 0xCE: return advance(pos, by: 4, max: bytes.count)
        case 0xCF: return advance(pos, by: 8, max: bytes.count)
        // int 8/16/32/64
        case 0xD0: return advance(pos, by: 1, max: bytes.count)
        case 0xD1: return advance(pos, by: 2, max: bytes.count)
        case 0xD2: return advance(pos, by: 4, max: bytes.count)
        case 0xD3: return advance(pos, by: 8, max: bytes.count)
        // fixext 1/2/4/8/16  (1 type byte + N data bytes)
        case 0xD4: return advance(pos, by: 1 + 1, max: bytes.count)
        case 0xD5: return advance(pos, by: 1 + 2, max: bytes.count)
        case 0xD6: return advance(pos, by: 1 + 4, max: bytes.count)
        case 0xD7: return advance(pos, by: 1 + 8, max: bytes.count)
        case 0xD8: return advance(pos, by: 1 + 16, max: bytes.count)
        // str 8/16/32
        case 0xD9:
            guard let len = readUInt(bytes: bytes, offset: pos, width: 1) else { return nil }
            return advance(pos + 1, by: len, max: bytes.count)
        case 0xDA:
            guard let len = readUInt(bytes: bytes, offset: pos, width: 2) else { return nil }
            return advance(pos + 2, by: len, max: bytes.count)
        case 0xDB:
            guard let len = readUInt(bytes: bytes, offset: pos, width: 4) else { return nil }
            return advance(pos + 4, by: len, max: bytes.count)
        // array 16/32
        case 0xDC:
            guard let count = readUInt(bytes: bytes, offset: pos, width: 2) else { return nil }
            return walkContainer(bytes: bytes, offset: pos + 2, valuesPerEntry: 1, count: count)
        case 0xDD:
            guard let count = readUInt(bytes: bytes, offset: pos, width: 4) else { return nil }
            return walkContainer(bytes: bytes, offset: pos + 4, valuesPerEntry: 1, count: count)
        // map 16/32
        case 0xDE:
            guard let count = readUInt(bytes: bytes, offset: pos, width: 2) else { return nil }
            return walkContainer(bytes: bytes, offset: pos + 2, valuesPerEntry: 2, count: count)
        case 0xDF:
            guard let count = readUInt(bytes: bytes, offset: pos, width: 4) else { return nil }
            return walkContainer(bytes: bytes, offset: pos + 4, valuesPerEntry: 2, count: count)
        default:
            return nil
        }
    }

    // MARK: - Header Readers

    /// Read a msgpack array header (fixarray, array16, array32) and return
    /// (element_count, position_after_header). Returns nil if not an array tag.
    public static func readArrayHeader(bytes: [UInt8], offset: Int) -> (count: Int, next: Int)? {
        guard offset < bytes.count else { return nil }
        let tag = bytes[offset]
        if tag & 0xF0 == 0x90 { return (Int(tag & 0x0F), offset + 1) }
        switch tag {
        case 0xDC:
            guard let n = readUInt(bytes: bytes, offset: offset + 1, width: 2) else { return nil }
            return (n, offset + 3)
        case 0xDD:
            guard let n = readUInt(bytes: bytes, offset: offset + 1, width: 4) else { return nil }
            return (n, offset + 5)
        default:
            return nil
        }
    }

    /// Read a msgpack map header (fixmap, map16, map32) and return
    /// (entry_count, position_after_header). Returns nil if not a map tag.
    public static func readMapHeader(bytes: [UInt8], offset: Int) -> (count: Int, next: Int)? {
        guard offset < bytes.count else { return nil }
        let tag = bytes[offset]
        if tag & 0xF0 == 0x80 { return (Int(tag & 0x0F), offset + 1) }
        switch tag {
        case 0xDE:
            guard let n = readUInt(bytes: bytes, offset: offset + 1, width: 2) else { return nil }
            return (n, offset + 3)
        case 0xDF:
            guard let n = readUInt(bytes: bytes, offset: offset + 1, width: 4) else { return nil }
            return (n, offset + 5)
        default:
            return nil
        }
    }

    /// Read a msgpack non-negative integer (positive fixint or uint8/16/32/64).
    /// Returns (value, position_after_value) or nil for negative ints / non-int tags.
    public static func readUnsignedInt(bytes: [UInt8], offset: Int) -> (value: UInt64, next: Int)? {
        guard offset < bytes.count else { return nil }
        let tag = bytes[offset]
        if tag & 0x80 == 0x00 { return (UInt64(tag), offset + 1) } // positive fixint
        switch tag {
        case 0xCC:
            guard let v = readUInt(bytes: bytes, offset: offset + 1, width: 1) else { return nil }
            return (UInt64(v), offset + 2)
        case 0xCD:
            guard let v = readUInt(bytes: bytes, offset: offset + 1, width: 2) else { return nil }
            return (UInt64(v), offset + 3)
        case 0xCE:
            guard let v = readUInt(bytes: bytes, offset: offset + 1, width: 4) else { return nil }
            return (UInt64(v), offset + 5)
        case 0xCF:
            guard offset + 9 <= bytes.count else { return nil }
            var v: UInt64 = 0
            for i in 0..<8 { v = (v << 8) | UInt64(bytes[offset + 1 + i]) }
            return (v, offset + 9)
        default:
            return nil
        }
    }

    /// Read a msgpack float64 and return (value, position_after_value).
    public static func readFloat64(bytes: [UInt8], offset: Int) -> (value: Double, next: Int)? {
        guard offset + 9 <= bytes.count, bytes[offset] == 0xCB else { return nil }
        var v: UInt64 = 0
        for i in 0..<8 { v = (v << 8) | UInt64(bytes[offset + 1 + i]) }
        return (Double(bitPattern: v), offset + 9)
    }

    /// Read a msgpack `bin` or `str` value as raw bytes (the inner content, no header).
    /// Returns (data, position_after_value) or nil for other tags.
    public static func readBinOrStr(bytes: [UInt8], offset: Int) -> (data: Data, next: Int)? {
        guard offset < bytes.count else { return nil }
        let tag = bytes[offset]
        let len: Int
        let headerEnd: Int
        if tag & 0xE0 == 0xA0 { // fixstr
            len = Int(tag & 0x1F); headerEnd = offset + 1
        } else {
            switch tag {
            case 0xC4: // bin8
                guard let n = readUInt(bytes: bytes, offset: offset + 1, width: 1) else { return nil }
                len = n; headerEnd = offset + 2
            case 0xC5: // bin16
                guard let n = readUInt(bytes: bytes, offset: offset + 1, width: 2) else { return nil }
                len = n; headerEnd = offset + 3
            case 0xC6: // bin32
                guard let n = readUInt(bytes: bytes, offset: offset + 1, width: 4) else { return nil }
                len = n; headerEnd = offset + 5
            case 0xD9: // str8
                guard let n = readUInt(bytes: bytes, offset: offset + 1, width: 1) else { return nil }
                len = n; headerEnd = offset + 2
            case 0xDA: // str16
                guard let n = readUInt(bytes: bytes, offset: offset + 1, width: 2) else { return nil }
                len = n; headerEnd = offset + 3
            case 0xDB: // str32
                guard let n = readUInt(bytes: bytes, offset: offset + 1, width: 4) else { return nil }
                len = n; headerEnd = offset + 5
            default:
                return nil
            }
        }
        guard headerEnd + len <= bytes.count else { return nil }
        return (Data(bytes[headerEnd..<headerEnd + len]), headerEnd + len)
    }

    // MARK: - Encoder Helpers
    //
    // These produce raw msgpack-encoded byte sequences suitable for use as
    // LXMF field values (since `LXMessage.fields` stores raw msgpack bytes
    // per key for round-trip preservation).

    /// Wrap a `Data` value as a msgpack `bin` (bin8/bin16/bin32 by length).
    public static func bin(_ value: Data) -> Data {
        var out = Data(capacity: 5 + value.count)
        let n = value.count
        if n <= 0xFF {
            out.append(0xC4)
            out.append(UInt8(n))
        } else if n <= 0xFFFF {
            out.append(0xC5)
            out.append(UInt8((n >> 8) & 0xFF))
            out.append(UInt8(n & 0xFF))
        } else {
            out.append(0xC6)
            out.append(UInt8((n >> 24) & 0xFF))
            out.append(UInt8((n >> 16) & 0xFF))
            out.append(UInt8((n >> 8) & 0xFF))
            out.append(UInt8(n & 0xFF))
        }
        out.append(value)
        return out
    }

    /// Encode a UTF-8 string as msgpack `str` (fixstr/str8/str16/str32 by length).
    public static func str(_ value: String) -> Data {
        let utf8 = Array(value.utf8)
        let n = utf8.count
        var out = Data(capacity: 5 + n)
        if n <= 31 {
            out.append(0xA0 | UInt8(n))
        } else if n <= 0xFF {
            out.append(0xD9); out.append(UInt8(n))
        } else if n <= 0xFFFF {
            out.append(0xDA)
            out.append(UInt8((n >> 8) & 0xFF))
            out.append(UInt8(n & 0xFF))
        } else {
            out.append(0xDB)
            out.append(UInt8((n >> 24) & 0xFF))
            out.append(UInt8((n >> 16) & 0xFF))
            out.append(UInt8((n >> 8) & 0xFF))
            out.append(UInt8(n & 0xFF))
        }
        out.append(contentsOf: utf8)
        return out
    }

    /// Encode a non-negative integer as the smallest msgpack representation.
    public static func uint(_ value: UInt64) -> Data {
        if value <= 0x7F { return Data([UInt8(value)]) }
        if value <= 0xFF { return Data([0xCC, UInt8(value)]) }
        if value <= 0xFFFF {
            return Data([0xCD, UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)])
        }
        if value <= 0xFFFF_FFFF {
            return Data([
                0xCE,
                UInt8((value >> 24) & 0xFF), UInt8((value >> 16) & 0xFF),
                UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)
            ])
        }
        var out = Data([0xCF])
        for i in stride(from: 56, through: 0, by: -8) {
            out.append(UInt8((value >> i) & 0xFF))
        }
        return out
    }

    /// Encode a msgpack nil (`0xC0`).
    public static func nullValue() -> Data { Data([0xC0]) }

    /// Encode a `Double` as a msgpack `float64` (0xCB + 8 BE bytes).
    public static func float64(_ value: Double) -> Data {
        var bits = value.bitPattern.bigEndian
        var out = Data([0xCB])
        withUnsafeBytes(of: &bits) { out.append(contentsOf: $0) }
        return out
    }

    /// Build a msgpack array header for `count` elements.
    public static func arrayHeader(count: Int) -> Data {
        if count <= 15 { return Data([0x90 | UInt8(count)]) }
        if count <= 0xFFFF {
            return Data([0xDC, UInt8((count >> 8) & 0xFF), UInt8(count & 0xFF)])
        }
        return Data([
            0xDD,
            UInt8((count >> 24) & 0xFF), UInt8((count >> 16) & 0xFF),
            UInt8((count >> 8) & 0xFF), UInt8(count & 0xFF)
        ])
    }

    /// Build a msgpack map header for `count` key/value pairs.
    public static func mapHeader(count: Int) -> Data {
        if count <= 15 { return Data([0x80 | UInt8(count)]) }
        if count <= 0xFFFF {
            return Data([0xDE, UInt8((count >> 8) & 0xFF), UInt8(count & 0xFF)])
        }
        return Data([
            0xDF,
            UInt8((count >> 24) & 0xFF), UInt8((count >> 16) & 0xFF),
            UInt8((count >> 8) & 0xFF), UInt8(count & 0xFF)
        ])
    }

    // MARK: - Internal Helpers

    /// Read a big-endian unsigned integer of `width` bytes (1, 2, or 4) at `offset`.
    private static func readUInt(bytes: [UInt8], offset: Int, width: Int) -> Int? {
        guard offset + width <= bytes.count else { return nil }
        var v = 0
        for i in 0..<width { v = (v << 8) | Int(bytes[offset + i]) }
        return v
    }

    private static func advance(_ pos: Int, by len: Int, max: Int) -> Int? {
        let end = pos + len
        return end <= max ? end : nil
    }

    /// Walk `count` consecutive msgpack values (or `count` key/value pairs when
    /// `valuesPerEntry == 2`) and return the position after the last one.
    private static func walkContainer(bytes: [UInt8], offset: Int, valuesPerEntry: Int, count: Int) -> Int? {
        var pos = offset
        let total = count * valuesPerEntry
        for _ in 0..<total {
            guard let next = nextValueEnd(bytes: bytes, offset: pos) else { return nil }
            pos = next
        }
        return pos
    }
}
