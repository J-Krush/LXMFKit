// SPDX-License-Identifier: MIT
// LXStamper.swift -- Hashcash proof-of-work stamp generation and validation
//
// Generates hashcash-style stamps for LXMF propagation node submission.
// A stamp is an 8-byte big-endian nonce such that SHA-256(workblock + nonce)
// has at least `cost` leading zero bits.
//
// Source: https://github.com/markqvist/LXMF/blob/master/LXMF/LXStamper.py

import Foundation
import CryptoKit

/// Hashcash proof-of-work stamp generation and validation for LXMF propagation.
///
/// Stamps prevent spam on propagation nodes. The stamp cost (number of leading
/// zero bits required) is advertised in the propagation node's announce app_data.
public enum LXStamper: Sendable {

    /// Maximum valid stamp cost per LXMF specification (0-254 inclusive).
    private static let maxStampCost = 254

    // MARK: - Workblock

    /// Compute the stamp workblock from a message ID.
    ///
    /// The workblock is SHA-256(messageId), matching Python LXStamper's derivation.
    ///
    /// - Parameter messageId: The 32-byte message ID
    /// - Returns: 32-byte SHA-256 hash of the message ID
    public static func stampWorkblock(messageId: Data) -> Data {
        Data(SHA256.hash(data: messageId))
    }

    // MARK: - Generation

    /// Generate a hashcash stamp for a message.
    ///
    /// Finds a nonce such that SHA-256(workblock + nonce) has at least `cost` leading
    /// zero bits. Yields cooperatively every 10,000 iterations and checks for cancellation.
    ///
    /// - Parameters:
    ///   - messageId: The 32-byte message ID
    ///   - cost: Number of leading zero bits required (0 = no work needed)
    /// - Returns: 8-byte big-endian nonce, or empty Data if cancelled
    public static func generateStamp(messageId: Data, cost: Int) async -> Data {
        guard cost > 0 else {
            // Cost 0: no work required, return 8 zero bytes
            return Data(repeating: 0, count: 8)
        }

        let workblock = stampWorkblock(messageId: messageId)
        let fullBytes = cost / 8
        let remainderBits = cost % 8
        let partialMask: UInt8 = remainderBits > 0 ? UInt8(0xFF << (8 - remainderBits)) : 0

        var nonce: UInt64 = 0
        while !Task.isCancelled {
            // Build attempt: workblock + nonce (big-endian)
            var attempt = workblock
            withUnsafeBytes(of: nonce.bigEndian) { attempt.append(contentsOf: $0) }

            let hash = SHA256.hash(data: attempt)
            let hashBytes = Array(hash)

            if hasLeadingZeroBits(hashBytes, fullBytes: fullBytes, partialMask: partialMask) {
                var nonceData = Data(count: 8)
                nonceData.withUnsafeMutableBytes { ptr in
                    ptr.storeBytes(of: nonce.bigEndian, as: UInt64.self)
                }
                return nonceData
            }

            nonce += 1

            // Cooperative yield every 10,000 iterations
            if nonce % 10_000 == 0 {
                await Task.yield()
            }
        }

        return Data() // Cancelled
    }

    // MARK: - Validation

    /// Validate a hashcash stamp against a message ID and cost.
    ///
    /// - Parameters:
    ///   - messageId: The 32-byte message ID
    ///   - stamp: The 8-byte nonce to validate
    ///   - cost: Number of leading zero bits required
    /// - Returns: `true` if the stamp satisfies the cost requirement
    public static func validateStamp(messageId: Data, stamp: Data, cost: Int) -> Bool {
        guard cost >= 0 else { return false }
        guard cost == 0 || stamp.count == 8 else { return false }
        if cost == 0 { return true }

        let workblock = stampWorkblock(messageId: messageId)
        let attempt = workblock + stamp
        let hash = SHA256.hash(data: attempt)
        let hashBytes = Array(hash)

        let fullBytes = cost / 8
        let remainderBits = cost % 8
        let partialMask: UInt8 = remainderBits > 0 ? UInt8(0xFF << (8 - remainderBits)) : 0

        return hasLeadingZeroBits(hashBytes, fullBytes: fullBytes, partialMask: partialMask)
    }

    // MARK: - Stamp Cost Parsing

    /// Parse stamp cost from a regular peer's announce app_data.
    ///
    /// Expected format: msgpack array [display_name_bytes, stamp_cost]
    /// where stamp_cost is an integer in range 0-254.
    ///
    /// - Parameter appData: Raw msgpack bytes from announce app_data
    /// - Returns: The stamp cost, or nil if malformed or out of range
    public static func parseStampCost(from appData: Data) -> Int? {
        guard !appData.isEmpty else { return nil }
        return parseMsgpackPeerStampCost(appData)
    }

    /// Parse stamp cost from a propagation node's announce app_data.
    ///
    /// Expected format: msgpack array where index [5] is a sub-array
    /// and index [5][0] is the stamp cost integer.
    ///
    /// - Parameter appData: Raw msgpack bytes from announce app_data
    /// - Returns: The stamp cost, or nil if malformed or out of range
    public static func parsePropagationNodeStampCost(from appData: Data) -> Int? {
        guard !appData.isEmpty else { return nil }
        return parseMsgpackPropNodeStampCost(appData)
    }

    // MARK: - Private Helpers

    /// Check if hash bytes have at least the required leading zero bits.
    private static func hasLeadingZeroBits(
        _ hashBytes: [UInt8],
        fullBytes: Int,
        partialMask: UInt8
    ) -> Bool {
        // Check full zero bytes
        for i in 0..<fullBytes {
            guard i < hashBytes.count else { return false }
            if hashBytes[i] != 0 { return false }
        }
        // Check partial byte
        if partialMask != 0 && fullBytes < hashBytes.count {
            if (hashBytes[fullBytes] & partialMask) != 0 { return false }
        }
        return true
    }

    // MARK: - Manual Msgpack Parsing

    // The fumoboy007/msgpack-swift library uses Codable, which cannot easily
    // decode heterogeneous arrays (e.g., [Data, Int]). We parse the minimal
    // msgpack structures manually since the stamp cost format is simple.

    /// Parse stamp cost from peer announce app_data (index 1 of array).
    private static func parseMsgpackPeerStampCost(_ data: Data) -> Int? {
        var offset = 0
        let bytes = Array(data)

        // Read array header
        guard let arrayLen = readArrayHeader(bytes, offset: &offset) else { return nil }
        guard arrayLen >= 2 else { return nil }

        // Skip element 0 (display name)
        guard skipMsgpackValue(bytes, offset: &offset) else { return nil }

        // Read element 1 (stamp cost)
        guard let cost = readMsgpackInt(bytes, offset: &offset) else { return nil }

        // T-06-01: Bounds-check cost 0-254
        guard cost >= 0 && cost <= maxStampCost else { return nil }
        return cost
    }

    /// Parse stamp cost from propagation node app_data (index [5][0]).
    private static func parseMsgpackPropNodeStampCost(_ data: Data) -> Int? {
        var offset = 0
        let bytes = Array(data)

        // Read outer array header
        guard let outerLen = readArrayHeader(bytes, offset: &offset) else { return nil }
        guard outerLen >= 6 else { return nil }

        // Skip elements 0-4
        for _ in 0..<5 {
            guard skipMsgpackValue(bytes, offset: &offset) else { return nil }
        }

        // Element 5 must be an array
        guard let innerLen = readArrayHeader(bytes, offset: &offset) else { return nil }
        guard innerLen >= 1 else { return nil }

        // Read inner element 0 (stamp cost)
        guard let cost = readMsgpackInt(bytes, offset: &offset) else { return nil }

        // T-06-01: Bounds-check cost 0-254
        guard cost >= 0 && cost <= maxStampCost else { return nil }
        return cost
    }

    // MARK: - Msgpack Primitives

    /// Read a msgpack array header and return the array length.
    private static func readArrayHeader(_ bytes: [UInt8], offset: inout Int) -> Int? {
        guard offset < bytes.count else { return nil }
        let b = bytes[offset]

        // fixarray: 0x90-0x9f
        if b & 0xF0 == 0x90 {
            offset += 1
            return Int(b & 0x0F)
        }
        // array 16: 0xdc
        if b == 0xDC && offset + 2 < bytes.count {
            offset += 1
            let len = Int(bytes[offset]) << 8 | Int(bytes[offset + 1])
            offset += 2
            return len
        }
        // array 32: 0xdd
        if b == 0xDD && offset + 4 < bytes.count {
            offset += 1
            let len = Int(bytes[offset]) << 24 | Int(bytes[offset + 1]) << 16 |
                      Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])
            offset += 4
            return len
        }
        return nil
    }

    /// Read a msgpack integer value.
    private static func readMsgpackInt(_ bytes: [UInt8], offset: inout Int) -> Int? {
        guard offset < bytes.count else { return nil }
        let b = bytes[offset]

        // positive fixint: 0x00-0x7f
        if b & 0x80 == 0 {
            offset += 1
            return Int(b)
        }
        // negative fixint: 0xe0-0xff
        if b & 0xE0 == 0xE0 {
            offset += 1
            return Int(Int8(bitPattern: b))
        }
        // uint 8: 0xcc
        if b == 0xCC && offset + 1 < bytes.count {
            offset += 2
            return Int(bytes[offset - 1])
        }
        // uint 16: 0xcd
        if b == 0xCD && offset + 2 < bytes.count {
            offset += 3
            return Int(bytes[offset - 2]) << 8 | Int(bytes[offset - 1])
        }
        // int 8: 0xd0
        if b == 0xD0 && offset + 1 < bytes.count {
            offset += 2
            return Int(Int8(bitPattern: bytes[offset - 1]))
        }
        // int 16: 0xd1
        if b == 0xD1 && offset + 2 < bytes.count {
            offset += 3
            let val = Int16(bytes[offset - 2]) << 8 | Int16(bytes[offset - 1])
            return Int(val)
        }
        return nil
    }

    /// Skip a single msgpack value at the current offset.
    private static func skipMsgpackValue(_ bytes: [UInt8], offset: inout Int) -> Bool {
        guard offset < bytes.count else { return false }
        let b = bytes[offset]

        // positive fixint
        if b & 0x80 == 0 { offset += 1; return true }
        // negative fixint
        if b & 0xE0 == 0xE0 { offset += 1; return true }
        // fixstr
        if b & 0xE0 == 0xA0 { let len = Int(b & 0x1F); offset += 1 + len; return offset <= bytes.count }
        // fixmap
        if b & 0xF0 == 0x80 {
            let count = Int(b & 0x0F)
            offset += 1
            for _ in 0..<(count * 2) {
                guard skipMsgpackValue(bytes, offset: &offset) else { return false }
            }
            return true
        }
        // fixarray
        if b & 0xF0 == 0x90 {
            let count = Int(b & 0x0F)
            offset += 1
            for _ in 0..<count {
                guard skipMsgpackValue(bytes, offset: &offset) else { return false }
            }
            return true
        }
        // nil, false, true
        if b == 0xC0 || b == 0xC2 || b == 0xC3 { offset += 1; return true }
        // bin 8
        if b == 0xC4 && offset + 1 < bytes.count {
            offset += 1
            let len = Int(bytes[offset])
            offset += 1 + len
            return offset <= bytes.count
        }
        // bin 16
        if b == 0xC5 && offset + 2 < bytes.count {
            offset += 1
            let len = Int(bytes[offset]) << 8 | Int(bytes[offset + 1])
            offset += 2 + len
            return offset <= bytes.count
        }
        // str 8
        if b == 0xD9 && offset + 1 < bytes.count {
            offset += 1
            let len = Int(bytes[offset])
            offset += 1 + len
            return offset <= bytes.count
        }
        // str 16
        if b == 0xDA && offset + 2 < bytes.count {
            offset += 1
            let len = Int(bytes[offset]) << 8 | Int(bytes[offset + 1])
            offset += 2 + len
            return offset <= bytes.count
        }
        // float 32
        if b == 0xCA { offset += 5; return offset <= bytes.count }
        // float 64
        if b == 0xCB { offset += 9; return offset <= bytes.count }
        // uint 8, int 8
        if b == 0xCC || b == 0xD0 { offset += 2; return offset <= bytes.count }
        // uint 16, int 16
        if b == 0xCD || b == 0xD1 { offset += 3; return offset <= bytes.count }
        // uint 32, int 32
        if b == 0xCE || b == 0xD2 { offset += 5; return offset <= bytes.count }
        // uint 64, int 64
        if b == 0xCF || b == 0xD3 { offset += 9; return offset <= bytes.count }
        // array 16
        if b == 0xDC && offset + 2 < bytes.count {
            offset += 1
            let count = Int(bytes[offset]) << 8 | Int(bytes[offset + 1])
            offset += 2
            for _ in 0..<count {
                guard skipMsgpackValue(bytes, offset: &offset) else { return false }
            }
            return true
        }
        // map 16
        if b == 0xDE && offset + 2 < bytes.count {
            offset += 1
            let count = Int(bytes[offset]) << 8 | Int(bytes[offset + 1])
            offset += 2
            for _ in 0..<(count * 2) {
                guard skipMsgpackValue(bytes, offset: &offset) else { return false }
            }
            return true
        }

        // Unknown type -- cannot skip
        return false
    }
}
