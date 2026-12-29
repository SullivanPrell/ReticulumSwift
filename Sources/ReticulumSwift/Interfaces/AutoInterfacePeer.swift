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

#if canImport(Darwin)

/// One peer on an `AutoInterface`.
///
/// Python registers each peer with Transport (`AutoInterfacePeer`, `AutoInterface.py:630-700`),
/// so a packet for one peer goes only to that peer and Transport can relay between two of them.
///
/// `@unchecked Sendable`: `@Locked` guards the settings.
public final class AutoInterfacePeer: Interface, SpawnedInterface, @unchecked Sendable {
  /// Per-interface mutable configuration, inherited from the parent.
  public let interfaceState = InterfaceState()

  /// Network interface the peer is reached on and its link-local address, which
  /// `AutoInterfacePeer[<ifname>/<address>]` shows (`AutoInterface.py:649-650`).
  public let name: String
  /// Link-local address of the peer, without a scope.
  public let address: String
  /// Nominal interface bitrate in bits per second.
  @Locked public var bitrate: Int
  private let onlineFlag = LockedFlag(true)
  /// Whether the peer still beacons.
  public var isOnline: Bool { onlineFlag.value }

  /// Hardware maximum transmission unit in bytes.
  public let hwMtu: Int?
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

  /// Identity authenticating this interface under IFAC, or `nil` when IFAC is off.
  @Locked public var ifacIdentity: Identity?
  /// Derived IFAC key used to sign and verify frames.
  @Locked public var ifacKey: Data?
  /// IFAC authentication field size in bytes.
  @Locked public var ifacSize: Int

  /// The interface this peer was discovered on.
  public weak var parentInterface: AutoInterface?
  /// Interface that spawned this one, or `nil` once it goes away.
  public var spawningInterface: (any Interface)? { parentInterface }

  init(address: String, ifname: String, parentInterface: AutoInterface) {
    self.address = address
    self.parentInterface = parentInterface
    self.name = "\(ifname)/\(address)"
    self.bitrate = parentInterface.bitrate
    self.hwMtu = parentInterface.hwMtu
    self.ifacIdentity = parentInterface.ifacIdentity
    self.ifacKey = parentInterface.ifacKey
    self.ifacSize = parentInterface.ifacSize
    self.interfaceState.inherit(from: parentInterface.interfaceState)
  }

  /// Does nothing: a peer is online from its first beacon.
  public func start() throws {}

  /// Takes the peer offline.
  public func stop() { onlineFlag.value = false }

  /// Transmits `packet` to this peer.
  public func send(_ packet: Packet) throws {
    guard isOnline, let parent = parentInterface, parent.isOnline else { return }
    let raw = wrapIfac(try packet.pack())
    guard parent.sendData(raw, to: self) else { return }
    counters.addTx(bytes: raw.count)
    parent.counters.addTx(bytes: raw.count)
  }

  /// Takes one datagram from the peer.
  func receive(_ raw: Data) {
    guard isOnline else { return }
    counters.addRx(bytes: raw.count)
    parentInterface?.counters.addRx(bytes: raw.count)
    if let handler = rawInboundHandler {
      handler(raw, self)
    } else if let packet = try? Packet.unpack(raw) {
      inboundHandler?(packet, self)
    }
  }
}

#endif  // canImport(Darwin)
