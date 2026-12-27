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

/// One peer on a `BLEMeshInterface`.
///
/// ble-reticulum gives each peer its own interface (`BLEPeerInterface`, `BLEInterface.py`), so
/// Transport can relay between two of them.
///
/// `@unchecked Sendable`: `sendLock` and `receiveLock` guard the fragment state, and `@Locked`
/// the settings.
public final class BLEMeshPeerInterface: Interface, SpawnedInterface, @unchecked Sendable {
  /// Per-interface mutable configuration, inherited from the parent.
  public let interfaceState = InterfaceState()

  /// Parent name and the start of the peer's ID.
  public let name: String
  /// ID the peer sent in its handshake.
  public let peerID: BLEMeshPeerID
  /// Nominal interface bitrate in bits per second.
  @Locked public var bitrate: Int
  private let onlineFlag = LockedFlag(true)
  /// Whether the peer is connected.
  public var isOnline: Bool { onlineFlag.value }

  /// Hardware maximum transmission unit in bytes.
  public let hwMtu: Int? = Constants.mtu
  /// Whether the hardware maximum transmission unit is fixed and cannot be negotiated.
  public let fixedMtu: Bool = true

  /// Called with each packet decoded from an inbound frame.
  @Locked public var inboundHandler: (@Sendable (Packet, any Interface) -> Void)?
  /// Called with each inbound frame, before packet decoding.
  @Locked public var rawInboundHandler: (@Sendable (Data, any Interface) -> Void)?

  private let counters = InterfaceCounters()
  /// Total bytes received from this peer.
  public var rxBytes: Int { counters.rxBytes }
  /// Total bytes transmitted to this peer.
  public var txBytes: Int { counters.txBytes }
  /// Total packets received from this peer.
  public var rxPackets: Int { counters.rxPackets }
  /// Total packets transmitted to this peer.
  public var txPackets: Int { counters.txPackets }

  /// Identity authenticating this interface under IFAC, or `nil` when IFAC is off.
  @Locked public var ifacIdentity: Identity?
  /// Derived IFAC key used to sign and verify frames.
  @Locked public var ifacKey: Data?
  /// IFAC authentication field size in bytes.
  @Locked public var ifacSize: Int

  /// The mesh this peer belongs to.
  public weak var parentInterface: BLEMeshInterface?
  /// Interface that spawned this one, or `nil` once it goes away.
  public var spawningInterface: (any Interface)? { parentInterface }

  private let sendLock = NSLock()
  private let receiveLock = NSLock()
  private var reassembler = BLEReassembler()

  init(peerID: BLEMeshPeerID, parentInterface: BLEMeshInterface) {
    self.peerID = peerID
    self.parentInterface = parentInterface
    self.name = "\(parentInterface.name) \(peerID.prefix(8))"
    self.bitrate = parentInterface.bitrate
    self.ifacIdentity = parentInterface.ifacIdentity
    self.ifacKey = parentInterface.ifacKey
    self.ifacSize = parentInterface.ifacSize
    self.interfaceState.inherit(from: parentInterface.interfaceState)
  }

  /// Does nothing: a peer is online from its handshake.
  public func start() throws {}

  /// Takes the peer offline.
  public func stop() { onlineFlag.value = false }

  /// Transmits `packet` to this peer.
  public func send(_ packet: Packet) throws {
    guard isOnline, let mesh = parentInterface else { return }
    let raw = try packet.pack()
    // Another packet's fragments in between would make the peer drop both.
    try sendLock.withLock {
      let capacity = mesh.transport.maximumPayloadLength(for: peerID)
      for fragment in BLEFragmenter.fragments(of: wrapIfac(raw), capacity: capacity) {
        try mesh.transport.send(fragment, to: peerID)
      }
    }
    counters.addTx(bytes: raw.count)  // Python convention: unframed payload bytes
    mesh.counters.addTx(bytes: raw.count)
  }

  /// Takes one GATT write or notification from the peer.
  func receive(_ fragment: Data) {
    guard isOnline, let raw = receiveLock.withLock({ reassembler.receive(fragment) }) else {
      return
    }
    counters.addRx(bytes: raw.count)
    parentInterface?.counters.addRx(bytes: raw.count)
    if let handler = rawInboundHandler {
      handler(raw, self)
    } else if let packet = try? Packet.unpack(raw) {
      inboundHandler?(packet, self)
    }
  }
}
