// SPDX-License-Identifier: MIT
// PropagationConstants.swift -- Propagation state machine states and protocol limits
//
// Source: https://github.com/markqvist/LXMF/blob/master/LXMF/LXMRouter.py

import Foundation

/// Propagation sync state machine states.
///
/// These states track the lifecycle of a propagation node connection,
/// from idle through link establishment, request/response, to completion or failure.
public enum PropagationState: UInt8, Sendable {
    case idle              = 0x00
    case pathRequested     = 0x01
    case linkEstablishing  = 0x02
    case linkEstablished   = 0x03
    case requestSent       = 0x04
    case receiving         = 0x05
    case responseReceived  = 0x06
    case complete          = 0x07
    case noPath            = 0xF0
    case linkFailed        = 0xF1
    case transferFailed    = 0xF2
    case noAccess          = 0xF3
    case failed            = 0xFF
}

/// Protocol constants for propagation node interaction.
///
/// Source: LXMF/LXMF.py and LXMF/LXMRouter.py
public enum PropagationConstants: Sendable {
    /// Maximum message size accepted by propagation nodes (256 KB)
    public static let propagationLimit = 256 * 1024

    /// Maximum total delivery size (1000 KB) — Python default before PN override.
    public static let deliveryLimit = 1000 * 1024

    /// Python LXMF common default `delivery_per_transfer_limit` (10 MB, counted as kilobytes × 1000).
    public static let defaultDeliveryPerTransferKB = 10_000

    /// LXMPeer mailbox request path (Python `LXMPeer.MESSAGE_GET_PATH`).
    public static let messageGetPath = "/get"

    /// Propagation peer error codes (Python `LXMPeer`).
    public static let errorNoIdentity: UInt8 = 0xF0
    public static let errorNoAccess: UInt8 = 0xF1
    public static let errorInvalidStamp: UInt8 = 0xF2

    /// Sync all messages (`PR_ALL_MESSAGES`).
    public static let syncAllMessages = Int.max

    /// Maximum number of tracked peers
    public static let maxPeers = 128

    /// Peering timeout in seconds (matching Python AutoInterface default)
    public static let peeringTimeout: TimeInterval = 22.0

    /// Maximum propagation transfer size (256 KB)
    public static let propagationTransferLimit = 256 * 1024
}
