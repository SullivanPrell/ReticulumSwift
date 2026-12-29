//===----------------------------------------------------------------------===//
// Copyright (c) 2026 ReticulumSwift contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import XCTest

@testable import ReticulumSwift

/// Pins the interface attributes that Python writes at runtime.
///
/// `Reticulum` writes config, `Transport` writes routing and rate state, and the interfaces write
/// their own connection state. For each attribute, a Swift interface must be able to be written and
/// read back. The deliberate omissions carry their reason in one place.
final class RuntimeAttributeParityTests: XCTestCase {

  /// Every attribute with a counterpart here must round-trip through a live interface.
  ///
  /// Write through the protocol and read back from the concrete type. Reading back through the
  /// protocol would miss a concrete type that shadows an attribute with a get-only property.
  func testEveryRuntimeWrittenAttributeIsWritable() throws {
    let concrete = TCPClientInterface(name: "probe", host: "127.0.0.1", port: 4965)
    let iface: any Interface = concrete  // what `Reticulum.applyInterfaceConfiguration` holds

    // Reticulum.__apply_config / interface_post_init (`Reticulum.py:905-975`)
    iface.mode = .accessPoint
    XCTAssertEqual(concrete.mode, .accessPoint)
    iface.gravity = 7
    XCTAssertEqual(concrete.gravity, 7)
    iface.announceCap = 0.25
    XCTAssertEqual(concrete.announceCap, 0.25)
    iface.bootstrapOnly = true
    XCTAssertTrue(concrete.bootstrapOnly)
    iface.bitrate = 3_000_000
    XCTAssertEqual(concrete.bitrate, 3_000_000)
    iface.ifacSize = 8
    XCTAssertEqual(concrete.ifacSize, 8)
    iface.announceRateTarget = 30
    XCTAssertEqual(concrete.announceRateTarget, 30)
    iface.announceRateGrace = 3
    XCTAssertEqual(concrete.announceRateGrace, 3)
    iface.announceRatePenalty = 60
    XCTAssertEqual(concrete.announceRatePenalty, 60)
    iface.ingressControl = false
    XCTAssertFalse(concrete.ingressControl)
    iface.egressControl = false
    XCTAssertFalse(concrete.egressControl)
    iface.ecPrFreq = 2.5
    XCTAssertEqual(concrete.ecPrFreq, 2.5)
    iface.announcesFromInternal = false
    XCTAssertFalse(concrete.announcesFromInternal)
    iface.announcesToInternal = true
    XCTAssertEqual(concrete.announcesToInternal, true)
    iface.recursivePrs = true
    XCTAssertTrue(concrete.recursivePrs)

    // Ingress control tunables (`Reticulum.py:942-953` → `InterfaceState`)
    let state = concrete.interfaceState
    state.outgoing = false
    XCTAssertFalse(state.outgoing)
    state.icMaxHeldAnnounces = 42
    XCTAssertEqual(state.icMaxHeldAnnounces, 42)
    state.icBurstHold = 1.5
    XCTAssertEqual(state.icBurstHold, 1.5)
    state.icBurstFreqNew = 3.5
    XCTAssertEqual(state.icBurstFreqNew, 3.5)
    state.icBurstFreq = 12
    XCTAssertEqual(state.icBurstFreq, 12)
    state.icPrBurstFreqNew = 0.5
    XCTAssertEqual(state.icPrBurstFreqNew, 0.5)
    state.icPrBurstFreq = 0.75
    XCTAssertEqual(state.icPrBurstFreq, 0.75)
    state.icNewTime = 600
    XCTAssertEqual(state.icNewTime, 600)
    state.icBurstPenalty = 5
    XCTAssertEqual(state.icBurstPenalty, 5)
    state.icHeldReleaseInterval = 30
    XCTAssertEqual(state.icHeldReleaseInterval, 30)

    // Transport-written routing and tunnel state
    iface.wantsTunnel = true
    XCTAssertTrue(concrete.wantsTunnel)
    iface.tunnelID = Data(repeating: 0x5A, count: 32)
    XCTAssertEqual(concrete.tunnelID?.count, 32)

    // IFAC, written by `Reticulum.__apply_config` after key derivation
    // (`Reticulum.py:955-973`)
    let identity = Identity()
    iface.ifacIdentity = identity
    XCTAssertNotNil(concrete.ifacIdentity)
    iface.ifacKey = Data(repeating: 0x01, count: 64)
    XCTAssertEqual(concrete.ifacKey?.count, 64)

    // MTU, written by `optimise_mtu` (`Interface.py:205-217`)
    let mtuCapable = try XCTUnwrap(
      iface as? MtuAutoconfiguringInterface,
      "an AUTOCONFIGURE_MTU interface must have a settable "
        + "hwMtu — see OptimiseMtuTests")
    mtuCapable.hwMtu = 4_096
    XCTAssertEqual(concrete.hwMtu, 4_096)
  }

  /// The attributes Python writes that have no counterpart here, each tied to a subsystem that
  /// isn't implemented.
  ///
  /// When a subsystem is implemented, its entry here fails and must be updated.
  func testTheKnownGapsAreStillTheKnownGaps() {
    // Interface discovery, publish side: see `DiscoveryPublishAttributeTests` for the attributes
    // and `InterfaceAnnouncerTests` for the announce.
    XCTAssertTrue(Reticulum.publishesInterfaceDiscovery)

    // Autoconnect: `DiscoveryAutoconnectTests` covers its three attributes and the policy keys.
    XCTAssertTrue(Reticulum.autoconnectsDiscoveredInterfaces)
    XCTAssertFalse(
      Reticulum.shouldAutoconnectDiscoveredInterfaces(),
      "and it stays opt-in: an unconfigured stack dials nobody")

    // `_force_bitrate`: Python's shared-instance startup applies
    // `force_shared_instance_bitrate` to the local interface and marks it forced
    // (`Reticulum.py:397-401`, `:424-428`), which `LocalInterface.py:234` then uses to
    // simulate latency. Here the value is only reported.
    XCTAssertNil(
      Reticulum.forceSharedInstanceBitrate(),
      "an unconfigured stack must report no forced bitrate")
  }
}
