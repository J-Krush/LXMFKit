// SPDX-License-Identifier: MIT
// LXMessage+Stamp.swift — Stamp repack, propagation wire bytes, ticket stamp (Python LXMessage.pack)

import Foundation
import CryptoKit
import ReticulumKit

public extension LXMessage {

    /// Payload bytes used for message-id and signature (stamp excluded), matching Python unpack.
    var hashedPayloadForSigning: Data {
        encodePayload(
            timestamp: timestamp,
            title: title,
            content: content,
            fields: fields,
            stamp: nil
        )
    }

    /// Re-sign with replaced fields and optional stamp.
    func repacked(fields: [Int: Data], stamp: Data?, sourceIdentity: Identity) throws -> LXMessage {
        let payload = encodePayload(
            timestamp: timestamp,
            title: title,
            content: content,
            fields: fields,
            stamp: stamp
        )
        let hashedPart = destination.data + source.data + payload
        let messageId = Data(SHA256.hash(data: hashedPart))
        let signedData = hashedPart + messageId
        let signature = try sourceIdentity.sign(signedData)
        return LXMessage(
            destination: destination,
            source: source,
            timestamp: timestamp,
            title: title,
            content: content,
            fields: fields,
            signature: signature,
            messageId: messageId,
            packedPayload: payload,
            stamp: stamp,
            state: state,
            method: method
        )
    }

    /// Re-sign the message, optionally appending a stamp as payload element 5.
    func repacked(withStamp stamp: Data?, sourceIdentity: Identity) throws -> LXMessage {
        let payload = encodePayload(
            timestamp: timestamp,
            title: title,
            content: content,
            fields: fields,
            stamp: stamp
        )
        let hashedPart = destination.data + source.data + payload
        let messageId = Data(SHA256.hash(data: hashedPart))
        let signedData = hashedPart + messageId
        let signature = try sourceIdentity.sign(signedData)
        return LXMessage(
            destination: destination,
            source: source,
            timestamp: timestamp,
            title: title,
            content: content,
            fields: fields,
            signature: signature,
            messageId: messageId,
            packedPayload: payload,
            stamp: stamp,
            state: state,
            method: method
        )
    }

    /// Python ticket stamp: truncated_hash(ticket + message_id).
    static func ticketStamp(ticket: Data, messageId: Data) -> Data {
        Data(SHA256.hash(data: ticket + messageId).prefix(ReticulumConstants.truncatedHashLength))
    }

    /// Build propagation submit bytes: `dest(16) + encrypt(wire\\dest) + propagation_stamp?`
    func propagationSubmitBytes(
        propagationNodeIdentity: Identity,
        sourceIdentity: Identity,
        propagationStamp: Data? = nil
    ) throws -> Data {
        let wire = pack()
        guard wire.count > LXMFConstants.destinationLength else {
            throw LXMFError.invalidPayload("Packed message too short")
        }
        let encryptedBody = try sourceIdentity.encrypt(
            plaintext: Data(wire.dropFirst(LXMFConstants.destinationLength)),
            for: propagationNodeIdentity,
            ratchetPublicKey: nil
        )
        var lxmfData = destination.data + encryptedBody
        if let propagationStamp, !propagationStamp.isEmpty {
            lxmfData.append(propagationStamp)
        }
        return lxmfData
    }

    /// Pack `[timestamp, [lxmf_data]]` for PN transfer (packet or Resource body).
    func propagationEnvelope(lxmfData: Data) -> Data {
        var out = Data()
        out.append(0x92)
        out.append(LXMFMsgpack.float64(timestamp))
        out.append(0x91)
        out.append(LXMFMsgpack.bin(lxmfData))
        return out
    }
}
