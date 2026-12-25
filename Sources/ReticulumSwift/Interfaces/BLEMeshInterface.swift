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

/// Meshes over the device's own Bluetooth Low Energy radio, wire-compatible with ble-reticulum.
///
/// Speaks protocol v2.2 of <https://github.com/torlando-tech/ble-reticulum>, which Columba also
/// uses. Reticulum itself has no BLE mesh interface.
///
/// The host app supplies the radio as a `BLEMeshTransport`, because CoreBluetooth needs hardware
/// and entitlements that `swift test` can't provide. Each connected peer is a
/// `BLEMeshPeerInterface` registered with Transport, and Transport routes through the peers.
public final class BLEMeshInterface: Interface, @unchecked Sendable {
  /// Per-interface mutable configuration (mode, announce rate control, ingress/egress
  /// control, the `ic_*` tunables).
  ///
  /// One stored property satisfies the whole settable set;
  /// see `InterfaceState` and `swift_devel/bugs/025-*.md`.
  public let interfaceState = InterfaceState()

  // MARK: - Tunable defaults

  /// Conservative throughput estimate for a BLE 5 GATT link.
  ///
  /// Mirrors the `bitrateGuess` convention
  /// used by `I2PInterface`/`AX25KISSInterface`—a configurable estimate
  /// for link-quality heuristics, not a measured value.
  public static let bitrateGuess: Int = 1_000_000

  /// Default IFAC size in bytes.
  ///
  /// `DEFAULT_IFAC_SIZE = 16` (`BLEInterface.py:239`).
  public static let defaultIfacSize: Int = 16

  // MARK: - Interface conformance

  /// Interface name as it appears in configuration and status output.
  public let name: String
  /// Nominal interface bitrate in bits per second.
  @Locked public var bitrate: Int
  private let onlineFlag = LockedFlag(false)
  /// Whether the interface is up and able to carry traffic.
  public private(set) var isOnline: Bool {
    get { onlineFlag.value }
    set { onlineFlag.value = newValue }
  }

  /// Hardware maximum transmission unit in bytes.
  ///
  /// `HW_MTU = 500` (`BLEInterface.py:237`).
  public let hwMtu: Int? = Constants.mtu
  /// Whether the hardware maximum transmission unit is fixed and cannot be negotiated.
  public let fixedMtu: Bool = true

  /// Called with each packet decoded from an inbound frame.
  @Locked public var inboundHandler: (@Sendable (Packet, any Interface) -> Void)?
  /// Called with each inbound frame, before packet decoding.
  @Locked public var rawInboundHandler: (@Sendable (Data, any Interface) -> Void)?

  /// Totals across every peer, including those that have left.
  let counters = InterfaceCounters()
  /// Total bytes received on this interface.
  public var rxBytes: Int { counters.rxBytes }
  /// Total bytes transmitted on this interface.
  public var txBytes: Int { counters.txBytes }
  /// Total packets received on this interface.
  public var rxPackets: Int { counters.rxPackets }
  /// Total packets transmitted on this interface.
  public var txPackets: Int { counters.txPackets }

  /// Identity authenticating this interface under IFAC, or `nil` when IFAC is off.
  @Locked public var ifacIdentity: Identity?
  /// Derived IFAC key used to sign and verify frames.
  @Locked public var ifacKey: Data?
  /// IFAC authentication field size in bytes.
  @Locked public var ifacSize: Int = BLEMeshInterface.defaultIfacSize

  /// Always `false`: the peers are the routing endpoints.
  public var isRoutingEndpoint: Bool { false }

  /// Called with each peer that connects.
  ///
  /// `Transport.register(interface:)` sets it, so register the mesh before starting it.
  @Locked public var onPeerConnected: (@Sendable (any Interface) -> Void)?
  /// Called with each peer that disconnects.
  @Locked public var onPeerDisconnected: (@Sendable (any Interface) -> Void)?

  // MARK: - State

  let transport: BLEMeshTransport

  private var peers: [BLEMeshPeerID: BLEMeshPeerInterface] = [:]
  private let peersLock = NSLock()

  /// Connected peers.
  public var peerInterfaces: [BLEMeshPeerInterface] { peersLock.withLock { Array(peers.values) } }

  /// IDs of the connected peers.
  public var connectedPeerIDs: [BLEMeshPeerID] { peersLock.withLock { Array(peers.keys) } }

  /// Number of connected peers.
  public var peerCount: Int { peersLock.withLock { peers.count } }

  // MARK: - Init

  /// - Parameters:
  ///   - name: Interface name, as configured by the user.
  ///   - transport: Platform-concrete BLE radio adapter (for example, a
  ///     CoreBluetooth implementation supplied by the host app—see
  ///     `BLEMeshTransport` for why this is injected rather than owned).
  ///   - bitrate: Optional override of `bitrateGuess`.
  public init(
    name: String, transport: BLEMeshTransport, bitrate: Int = BLEMeshInterface.bitrateGuess
  ) {
    self.name = name
    self.transport = transport
    self.bitrate = bitrate
  }

  // MARK: - Lifecycle

  /// Brings the interface online.
  public func start() throws {
    transport.peerConnected = { [weak self] peer in self?.handlePeerConnected(peer) }
    transport.peerDisconnected = { [weak self] peer in self?.handlePeerDisconnected(peer) }
    transport.peerDataHandler = { [weak self] peer, data in
      guard let self else { return }
      self.peersLock.withLock { self.peers[peer] }?.receive(data)
    }
    isOnline = true
    do {
      try transport.start()
    } catch {
      isOnline = false
      throw error
    }
  }

  /// Takes the interface and its peers offline.
  public func stop() {
    isOnline = false
    transport.stop()
    for peer in connectedPeerIDs { handlePeerDisconnected(peer) }
  }

  // MARK: - Peers

  /// Transmits `packet` to every peer.
  ///
  /// Transport sends through the peers instead.
  public func send(_ packet: Packet) throws {
    for peer in peerInterfaces { try? peer.send(packet) }
  }

  private func handlePeerConnected(_ peerID: BLEMeshPeerID) {
    let peer = BLEMeshPeerInterface(peerID: peerID, parentInterface: self)
    let added = peersLock.withLock {
      guard isOnline, peers[peerID] == nil else { return false }
      peers[peerID] = peer
      return true
    }
    guard added else { return }
    onPeerConnected?(peer)
    // `stop()` on another thread can run before the callback registers the peer.
    if !peer.isOnline { onPeerDisconnected?(peer) }
  }

  private func handlePeerDisconnected(_ peerID: BLEMeshPeerID) {
    guard let peer = peersLock.withLock({ peers.removeValue(forKey: peerID) }) else { return }
    peer.stop()
    onPeerDisconnected?(peer)
  }
}
