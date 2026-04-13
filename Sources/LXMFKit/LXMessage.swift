// SPDX-License-Identifier: MIT
// LXMessage.swift -- LXMF message composition, packing, unpacking, signing, verification
//
// Wire format: dest(16) + source(16) + signature(64) + msgpack([timestamp, title, content, fields])
// Message ID: SHA-256(dest + source + msgpack(payload)) -- full 32 bytes
// Signed data: hashed_part + SHA-256(hashed_part) where hashed_part = dest + source + msgpack(payload)
//
// Source: https://github.com/markqvist/LXMF/blob/master/LXMF/LXMessage.py

import Foundation
import CryptoKit
import ReticulumKit
import MessagePack

// MARK: - Error Type

/// Errors specific to LXMF message operations.
public enum LXMFError: Error, Sendable {
    case messageTooShort(Int)
    case invalidPayload(String)
    case signingFailed(String)
}

// MARK: - LXMessage

/// An LXMF message that can be composed, packed, unpacked, signed, and verified.
///
/// LXMessage is a value type (struct) holding all message fields plus the packed payload
/// bytes needed for signature verification without re-encoding.
public struct LXMessage: Sendable {
    /// Destination identity hash (16 bytes)
    public let destination: TruncatedHash

    /// Source identity hash (16 bytes)
    public let source: TruncatedHash

    /// Unix epoch timestamp (seconds, Double)
    public let timestamp: TimeInterval

    /// Title encoded as UTF-8 bytes (msgpack binary, NOT string)
    public let title: Data

    /// Content encoded as UTF-8 bytes (msgpack binary, NOT string)
    public let content: Data

    /// Integer-keyed fields dictionary
    public let fields: [Int: Data]

    /// Ed25519 signature (64 bytes)
    public let signature: Data

    /// Message ID: full 32-byte SHA-256(dest + source + packedPayload)
    public let messageId: Data

    /// Original msgpack-encoded payload bytes (preserved for exact signature verification)
    public let packedPayload: Data

    /// Delivery state (mutable for lifecycle tracking)
    public var state: LXMessageState

    /// Delivery method
    public var method: LXDeliveryMethod

    // MARK: - Compose

    /// Compose a new LXMF message, sign it, and derive the message ID.
    ///
    /// - Parameters:
    ///   - destination: Recipient destination hash (16 bytes)
    ///   - source: Sender destination hash (16 bytes)
    ///   - sourceIdentity: Sender identity (used for signing)
    ///   - title: Message title (will be UTF-8 encoded as msgpack binary)
    ///   - content: Message content (will be UTF-8 encoded as msgpack binary)
    ///   - fields: Integer-keyed fields dictionary
    ///   - method: Delivery method
    ///   - timestamp: Unix epoch timestamp (defaults to current time)
    /// - Returns: A fully composed and signed LXMessage
    /// - Throws: `LXMFError.signingFailed` if signing fails
    public static func compose(
        destination: TruncatedHash,
        source: TruncatedHash,
        sourceIdentity: Identity,
        title: String,
        content: String,
        fields: [Int: Data],
        method: LXDeliveryMethod,
        timestamp: TimeInterval? = nil
    ) throws -> LXMessage {
        let ts = timestamp ?? Date().timeIntervalSince1970
        let titleData = Data(title.utf8)
        let contentData = Data(content.utf8)

        // Step 1: Encode payload as msgpack array [timestamp, title, content, fields]
        let payload = LXMFPayload(
            timestamp: ts,
            title: titleData,
            content: contentData,
            fields: fields
        )
        let encoder = MessagePackEncoder()
        let packedPayload = try encoder.encode(payload)

        // Step 2: Compute message ID (full 32-byte SHA-256)
        let hashedPart = destination.data + source.data + packedPayload
        let messageId = Data(SHA256.hash(data: hashedPart))

        // Step 3: Sign (hashed_part + message_hash)
        let signedData = hashedPart + messageId
        let signature: Data
        do {
            signature = try sourceIdentity.sign(signedData)
        } catch {
            throw LXMFError.signingFailed("\(error)")
        }

        return LXMessage(
            destination: destination,
            source: source,
            timestamp: ts,
            title: titleData,
            content: contentData,
            fields: fields,
            signature: signature,
            messageId: messageId,
            packedPayload: packedPayload,
            state: .new,
            method: method
        )
    }

    // MARK: - Pack

    /// Pack the message into wire format: dest(16) + source(16) + signature(64) + msgpack(payload)
    public func pack() -> Data {
        var packed = Data()
        packed.append(destination.data)   // 16 bytes
        packed.append(source.data)        // 16 bytes
        packed.append(signature)          // 64 bytes
        packed.append(packedPayload)      // variable
        return packed
    }

    // MARK: - Unpack

    /// Unpack an LXMF message from wire bytes.
    ///
    /// - Parameter bytes: Raw wire bytes (minimum 96 bytes)
    /// - Returns: An unpacked LXMessage with `.new` state
    /// - Throws: `LXMFError.messageTooShort` or `LXMFError.invalidPayload`
    public static func unpack(from bytes: Data) throws -> LXMessage {
        guard bytes.count >= LXMFConstants.messageOverhead else {
            throw LXMFError.messageTooShort(bytes.count)
        }

        // Slice at fixed offsets
        let destData = Data(bytes[bytes.startIndex..<bytes.startIndex + 16])
        let srcData = Data(bytes[bytes.startIndex + 16..<bytes.startIndex + 32])
        let sig = Data(bytes[bytes.startIndex + 32..<bytes.startIndex + 96])
        let packedPayload = Data(bytes[(bytes.startIndex + 96)...])

        let dest = try TruncatedHash(destData)
        let src = try TruncatedHash(srcData)

        // Decode msgpack payload
        let decoder = MessagePackDecoder()
        let payload: LXMFPayload
        do {
            payload = try decoder.decode(LXMFPayload.self, from: packedPayload)
        } catch {
            throw LXMFError.invalidPayload("Failed to decode msgpack payload: \(error)")
        }

        // Compute message ID
        let hashedPart = destData + srcData + packedPayload
        let messageId = Data(SHA256.hash(data: hashedPart))

        return LXMessage(
            destination: dest,
            source: src,
            timestamp: payload.timestamp,
            title: payload.title,
            content: payload.content,
            fields: payload.fields,
            signature: sig,
            messageId: messageId,
            packedPayload: packedPayload,
            state: .new,
            method: .direct // Unknown until delivery context is established
        )
    }

    // MARK: - Verify

    /// Verify the message signature against a sender identity.
    ///
    /// - Parameter senderIdentity: The identity to verify the signature against
    /// - Returns: `true` if the signature is valid
    public func verify(senderIdentity: Identity) -> Bool {
        let hashedPart = destination.data + source.data + packedPayload
        let messageHash = Data(SHA256.hash(data: hashedPart))
        let signedData = hashedPart + messageHash
        return senderIdentity.verify(signature: signature, for: signedData)
    }

    // MARK: - Propagation Packing

    /// Pack the message into propagation format: msgpack [timestamp, [lxmf_wire_bytes]]
    ///
    /// This format is used when storing/transferring messages via propagation nodes.
    /// The outer array contains the timestamp and a nested array with the full wire bytes.
    ///
    /// - Returns: Msgpack-encoded propagation packed data.
    /// - Throws: If msgpack encoding fails.
    public func propagationPacked() throws -> Data {
        let wireBytes = pack()
        // Manual msgpack encoding: [timestamp(float64), [wireBytes(bin)]]
        // This avoids Codable issues with heterogeneous arrays
        var result = Data()

        // fixarray of 2 elements: 0x92
        result.append(0x92)

        // float64 timestamp: 0xcb + 8 bytes big-endian
        result.append(0xCB)
        var bits = timestamp.bitPattern.bigEndian
        withUnsafeBytes(of: &bits) { result.append(contentsOf: $0) }

        // nested fixarray of 1 element: 0x91
        result.append(0x91)

        // bin format for wire bytes
        if wireBytes.count <= 0xFF {
            result.append(0xC4) // bin 8
            result.append(UInt8(wireBytes.count))
        } else if wireBytes.count <= 0xFFFF {
            result.append(0xC5) // bin 16
            result.append(UInt8((wireBytes.count >> 8) & 0xFF))
            result.append(UInt8(wireBytes.count & 0xFF))
        } else {
            result.append(0xC6) // bin 32
            result.append(UInt8((wireBytes.count >> 24) & 0xFF))
            result.append(UInt8((wireBytes.count >> 16) & 0xFF))
            result.append(UInt8((wireBytes.count >> 8) & 0xFF))
            result.append(UInt8(wireBytes.count & 0xFF))
        }
        result.append(wireBytes)

        return result
    }

    /// Unpack an LXMF message from propagation format: msgpack [timestamp, [lxmf_wire_bytes]]
    ///
    /// - Parameter data: Msgpack-encoded propagation packed data.
    /// - Returns: The unpacked LXMessage.
    /// - Throws: `LXMFError.invalidPayload` if format is invalid.
    public static func unpackPropagation(from data: Data) throws -> LXMessage {
        let bytes = Array(data)
        var offset = 0

        // Read outer array header (expect 2 elements)
        guard offset < bytes.count else {
            throw LXMFError.invalidPayload("Propagation data too short")
        }
        let outerByte = bytes[offset]
        guard outerByte & 0xF0 == 0x90 else {
            throw LXMFError.invalidPayload("Expected fixarray, got 0x\(String(format: "%02x", outerByte))")
        }
        let outerLen = Int(outerByte & 0x0F)
        guard outerLen >= 2 else {
            throw LXMFError.invalidPayload("Propagation array must have at least 2 elements, got \(outerLen)")
        }
        offset += 1

        // Read timestamp (float64: 0xCB + 8 bytes)
        guard offset < bytes.count, bytes[offset] == 0xCB, offset + 9 <= bytes.count else {
            throw LXMFError.invalidPayload("Expected float64 timestamp")
        }
        offset += 1
        var tsBits: UInt64 = 0
        for i in 0..<8 {
            tsBits = (tsBits << 8) | UInt64(bytes[offset + i])
        }
        _ = TimeInterval(bitPattern: tsBits) // timestamp available but not needed; LXMessage.unpack derives its own
        offset += 8

        // Read inner array (expect 1 element)
        guard offset < bytes.count else {
            throw LXMFError.invalidPayload("Propagation data truncated before inner array")
        }
        let innerByte = bytes[offset]
        guard innerByte & 0xF0 == 0x90 else {
            throw LXMFError.invalidPayload("Expected inner fixarray, got 0x\(String(format: "%02x", innerByte))")
        }
        let innerLen = Int(innerByte & 0x0F)
        guard innerLen >= 1 else {
            throw LXMFError.invalidPayload("Inner array must have at least 1 element")
        }
        offset += 1

        // Read wire bytes (bin 8, bin 16, or bin 32)
        guard offset < bytes.count else {
            throw LXMFError.invalidPayload("Propagation data truncated before wire bytes")
        }
        let binTag = bytes[offset]
        offset += 1
        let wireLen: Int
        switch binTag {
        case 0xC4: // bin 8
            guard offset < bytes.count else {
                throw LXMFError.invalidPayload("Truncated bin 8 length")
            }
            wireLen = Int(bytes[offset])
            offset += 1
        case 0xC5: // bin 16
            guard offset + 2 <= bytes.count else {
                throw LXMFError.invalidPayload("Truncated bin 16 length")
            }
            wireLen = Int(bytes[offset]) << 8 | Int(bytes[offset + 1])
            offset += 2
        case 0xC6: // bin 32
            guard offset + 4 <= bytes.count else {
                throw LXMFError.invalidPayload("Truncated bin 32 length")
            }
            wireLen = Int(bytes[offset]) << 24 | Int(bytes[offset + 1]) << 16 |
                      Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])
            offset += 4
        default:
            throw LXMFError.invalidPayload("Expected bin format for wire bytes, got 0x\(String(format: "%02x", binTag))")
        }

        guard offset + wireLen <= bytes.count else {
            throw LXMFError.invalidPayload("Wire bytes extend beyond data (need \(wireLen), have \(bytes.count - offset))")
        }
        let wireBytes = Data(bytes[offset..<offset + wireLen])

        // Unpack the LXMF message from wire bytes
        var message = try LXMessage.unpack(from: wireBytes)
        message.method = .propagated
        return message
    }
}

// MARK: - Payload Codable Wrapper

/// Internal wrapper that encodes/decodes the LXMF payload as a msgpack array.
/// The payload is a 4-element array: [timestamp(Double), title(Data), content(Data), fields([Int:Data])]
///
/// Uses an unkeyed container to produce a msgpack array (NOT a map with string keys).
internal struct LXMFPayload: Sendable, Codable {
    let timestamp: TimeInterval
    let title: Data
    let content: Data
    let fields: [Int: Data]

    func encode(to encoder: Encoder) throws {
        var container = encoder.unkeyedContainer()
        try container.encode(timestamp)     // Double -> msgpack float64
        try container.encode(title)         // Data -> msgpack binary
        try container.encode(content)       // Data -> msgpack binary
        try container.encode(fields)        // [Int: Data] -> msgpack map with int keys
    }

    init(timestamp: TimeInterval, title: Data, content: Data, fields: [Int: Data]) {
        self.timestamp = timestamp
        self.title = title
        self.content = content
        self.fields = fields
    }

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        self.timestamp = try container.decode(TimeInterval.self)
        self.title = try container.decode(Data.self)
        self.content = try container.decode(Data.self)
        self.fields = try container.decode([Int: Data].self)
    }
}
