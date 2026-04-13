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

    /// Maximum total delivery size (1000 KB)
    public static let deliveryLimit = 1000 * 1024

    /// Maximum number of tracked peers
    public static let maxPeers = 128

    /// Peering timeout in seconds (matching Python AutoInterface default)
    public static let peeringTimeout: TimeInterval = 22.0

    /// Maximum propagation transfer size (256 KB)
    public static let propagationTransferLimit = 256 * 1024
}
