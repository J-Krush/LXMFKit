// SPDX-License-Identifier: MIT
// LXMFAudioField.swift -- Typed value for LXMF FIELD_AUDIO (0x07)

import Foundation

/// Represents a parsed LXMF audio field value.
///
/// LXMF FIELD_AUDIO is a 2-element msgpack array: `[codec_mode_uint, audio_bytes]`.
/// The codec mode identifies the encoding (Codec2 variants for LoRa, Opus
/// variants for richer transports). See the `LXMFAudioCodecMode` constants in
/// `LXMFConstants.swift` for the canonical mode IDs.
public struct LXMFAudioField: Sendable, Equatable {
    /// Codec mode identifier (e.g., 0x04 = Codec2 1300, 0x13 = Opus standard).
    public let codecMode: UInt8
    /// Raw audio frame bytes for the indicated codec.
    public let audioData: Data

    public init(codecMode: UInt8, audioData: Data) {
        self.codecMode = codecMode
        self.audioData = audioData
    }
}
