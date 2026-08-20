// SPDX-License-Identifier: MIT
// LXMFConstants.swift -- LXMF protocol constants (single source of truth)
//
// Source: https://github.com/markqvist/LXMF/blob/master/LXMF/LXMF.py

import Foundation

/// Core LXMF protocol constants.
public enum LXMFConstants: Sendable {
    /// LXMF application name used in Reticulum destination hashing
    public static let appName = "lxmf"

    /// Delivery aspect for LXMF destinations
    public static let deliveryAspect = "delivery"

    /// Length of a destination/source hash in the LXMF wire format (bytes).
    /// Reticulum truncated hash = 16 bytes (NAME_HASH_LENGTH//8 in Python RNS).
    public static let destinationLength = 16

    /// Length of an LXMF Ed25519 signature (bytes).
    public static let signatureLength = 64

    /// Message overhead: dest(16) + source(16) + signature(64) = 96 bytes
    public static let messageOverhead = 96

    /// Maximum content size for opportunistic (single-packet) delivery.
    /// MTU(500) - headerMax(35) - messageOverhead(96) = 369 raw,
    /// but encrypted adds overhead. Practical limit ~295 bytes content.
    public static let opportunisticMaxContent = 295

    /// Python `RNS.Link.MDU` for LXMF direct payloads (bytes).
    public static let linkPacketMdu = 431

    /// SF_COMPRESSION feature id in announce app_data feature list.
    public static let sfCompression: UInt8 = 0x00

    /// Propagation aspect for propagation node announce discovery
    public static let propagationAspect = "propagation"
}

/// LXMF field type constants for the fields dictionary.
///
/// Source: https://github.com/markqvist/LXMF/blob/master/LXMF/LXMF.py and the
/// LXMF protocol specification at
/// https://github.com/markqvist/Reticulum/wiki/LXMF-Fields
///
/// Field values in the wire format are heterogeneous (Binary, String, UInt8,
/// Array, Map) depending on the field key. See the typed parsers in
/// `LXMFFieldParser` for per-field decoding.
public enum LXFieldType: UInt8, Sendable {
    /// Embedded LXMF messages (Array of messages)
    case embeddedLxms       = 0x01
    /// Sensor/status data (Array `[sensor_type, [readings...]]`)
    case telemetry          = 0x02
    /// Continuous telemetry stream (Array)
    case telemetryStream    = 0x03
    /// Icon/avatar appearance (Array `[icon_name, fg_color_bin, bg_color_bin]`)
    case iconAppearance     = 0x04
    /// File attachments (Array of `[filename, file_bytes]` pairs)
    case fileAttachments    = 0x05
    /// Inline image (Array `[format_string, image_bytes]`)
    case image              = 0x06
    /// Audio (Array `[codec_mode, audio_bytes]`)
    case audio              = 0x07
    /// Conversation/thread identifier (String)
    case thread             = 0x08
    /// Command list for remote execution (Array)
    case commands           = 0x09
    /// Command execution results (Array)
    case results            = 0x0A
    /// Group destination hash (Binary, 16 bytes)
    case group              = 0x0B
    /// Reply ticket for stamp-free responses (Binary, 32 bytes)
    case ticket             = 0x0C
    /// Event notification/bulletin (Map)
    case event              = 0x0D
    /// Reticulum Network Resource references (Array)
    case rnrRefs            = 0x0E
    /// Content rendering hint (UInt8, see `LXMFRendererMode`)
    case renderer           = 0x0F

    // Custom/extension range (0xFB-0xFF)
    case customType         = 0xFB
    case customData         = 0xFC
    case customMeta         = 0xFD
    case nonSpecific        = 0xFE
    case debug              = 0xFF
}

/// Renderer mode hints for `LXFieldType.renderer` (FIELD_RENDERER, 0x0F).
public enum LXMFRendererMode: UInt8, Sendable {
    case plain    = 0x00
    case micron   = 0x01
    case markdown = 0x02
    case bbcode   = 0x03
}

/// LXMF delivery methods.
/// Source: LXMF/LXMF.py
public enum LXDeliveryMethod: UInt8, Sendable {
    /// Single encrypted packet (no link required)
    case opportunistic = 0x01
    /// Over established Reticulum link
    case direct        = 0x02
    /// Via propagation node (store-and-forward)
    case propagated    = 0x03
}

/// LXMF message lifecycle states.
/// Source: LXMF/LXMF.py
public enum LXMessageState: UInt8, Sendable {
    case new        = 0x00
    case generating = 0x01
    case outbound   = 0x02
    case sending    = 0x03
    case sent       = 0x04
    case delivered  = 0x05
    case failed     = 0xFF
}

/// Outbound retry policy matching Python `LXMRouter` (`LXMF/LXMRouter.py`).
public struct LXMFDeliveryPolicy: Sendable {
    /// Python `MAX_DELIVERY_ATTEMPTS`.
    public var maxDeliveryAttempts: Int
    /// Python `DELIVERY_RETRY_WAIT` (seconds).
    public var deliveryRetryWait: TimeInterval
    /// Python `PROCESSING_INTERVAL` (seconds).
    public var processingInterval: TimeInterval
    /// Python `PATH_REQUEST_WAIT` (seconds).
    public var pathRequestWait: TimeInterval
    /// Python `MAX_PATHLESS_TRIES`.
    public var maxPathlessTries: Int

    public init(
        maxDeliveryAttempts: Int = 5,
        deliveryRetryWait: TimeInterval = 10,
        processingInterval: TimeInterval = 4,
        pathRequestWait: TimeInterval = 7,
        maxPathlessTries: Int = 1
    ) {
        self.maxDeliveryAttempts = maxDeliveryAttempts
        self.deliveryRetryWait = deliveryRetryWait
        self.processingInterval = processingInterval
        self.pathRequestWait = pathRequestWait
        self.maxPathlessTries = maxPathlessTries
    }

    /// Defaults from Python LXMF.
    public static let pythonRNS = LXMFDeliveryPolicy()
}
