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

    /// Message overhead: dest(16) + source(16) + signature(64) = 96 bytes
    public static let messageOverhead = 96

    /// Maximum content size for opportunistic (single-packet) delivery.
    /// MTU(500) - headerMax(35) - messageOverhead(96) = 369 raw,
    /// but encrypted adds overhead. Practical limit ~295 bytes content.
    public static let opportunisticMaxContent = 295

    /// Propagation aspect for propagation node announce discovery
    public static let propagationAspect = "propagation"
}

/// LXMF field type constants for the fields dictionary.
/// Source: https://github.com/markqvist/Reticulum/wiki/LXMF-Fields
public enum LXFieldType: UInt8, Sendable {
    case fileAttachments = 0x01
    case telemetry       = 0x02
    case commands        = 0x04
    case results         = 0x05
    case image           = 0x06
    case audio           = 0x07
    case icons           = 0x08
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
