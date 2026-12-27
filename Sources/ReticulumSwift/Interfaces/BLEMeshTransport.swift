//===----------------------------------------------------------------------===//
// Copyright (c) 2026 ReticulumSwift contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import Foundation

/// The 16-byte ID a peer sends in its handshake, as hex.
///
/// A peer keeps its ID when its Bluetooth address rotates.
public typealias BLEMeshPeerID = String

/// The radio behind a `BLEMeshInterface`, supplied by the host app.
///
/// A conformer advertises and scans at once, because a BLE central can only discover
/// peripherals. It runs ble-reticulum's GATT service and identity handshake
/// (`BLE_PROTOCOL_v2.2.md`), and reports a peer only once the handshake completes.
public protocol BLEMeshTransport: AnyObject {
  /// Invoked when a peer completes the handshake, once however many connections it has.
  var peerConnected: (@Sendable (BLEMeshPeerID) -> Void)? { get set }
  /// Invoked when a peer's last connection closes.
  var peerDisconnected: (@Sendable (BLEMeshPeerID) -> Void)? { get set }
  /// Invoked with each GATT write or notification from a peer, in order.
  ///
  /// The handshake isn't included.
  var peerDataHandler: (@Sendable (BLEMeshPeerID, Data) -> Void)? { get set }

  /// Peers reachable for sending.
  var connectedPeers: [BLEMeshPeerID] { get }

  /// Begin advertising the mesh GATT service (peripheral role) and
  /// scanning for other mesh devices (central role).
  func start() throws

  /// Stop all radio activity: advertising, scanning, and any open peer
  /// connections.
  func stop()

  /// The most bytes one GATT write or notification to `peer` carries.
  func maximumPayloadLength(for peer: BLEMeshPeerID) -> Int

  /// Sends `data` to `peer` in one GATT write or notification, in call order.
  func send(_ data: Data, to peer: BLEMeshPeerID) throws
}
