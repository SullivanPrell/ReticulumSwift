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

/// Python mutates interface attributes at runtime, so every concrete interface here must accept and
/// keep the same writes.
///
/// Python assigns them per interface at `RNS/Reticulum.py:900-941` (the `__apply_config` interface
/// branch) and `:1092-1130` (`_add_interface`).
///
/// The suite runs over `InterfaceConformers.everyConcreteInterface()`, not a test double, because a
/// double can store what a real type drops.
final class InterfaceMutabilityTests: XCTestCase {

  /// Python: `interface.mode = …` (`Reticulum.py:910`).
  ///
  /// Every mode alias in
  /// `Reticulum.py:737-769` must be reachable on every interface type.
  func testModeIsSettableOnEveryInterface() throws {
    for iface in try InterfaceConformers.everyConcreteInterface() {
      let type = String(describing: type(of: iface))
      XCTAssertEqual(iface.mode, .full, "\(type): default mode should be .full")

      iface.mode = .gateway
      XCTAssertEqual(
        iface.mode, .gateway,
        "\(type): mode must be settable — a config value with nowhere to go is "
          + "indistinguishable from a config key that is never read")

      iface.mode = .accessPoint
      XCTAssertEqual(iface.mode, .accessPoint, "\(type): mode must stay settable")
    }
  }

  /// Python: `interface.announce_rate_target / _grace / _penalty` (`Reticulum.py:900-941`).
  ///
  /// Without these, Transport's announce rate-limiting code is dead on every real interface.
  func testAnnounceRateControlIsSettableOnEveryInterface() throws {
    for iface in try InterfaceConformers.everyConcreteInterface() {
      let type = String(describing: type(of: iface))
      XCTAssertNil(iface.announceRateTarget, "\(type): default target should be nil")

      iface.announceRateTarget = 3600
      iface.announceRateGrace = 3
      iface.announceRatePenalty = 7200

      XCTAssertEqual(iface.announceRateTarget, 3600, "\(type): announceRateTarget")
      XCTAssertEqual(iface.announceRateGrace, 3, "\(type): announceRateGrace")
      XCTAssertEqual(iface.announceRatePenalty, 7200, "\(type): announceRatePenalty")
    }
  }

  /// Python: `interface.ingress_control` / `egress_control` / `EC_PR_FREQ`.
  func testIngressAndEgressControlAreSettableOnEveryInterface() throws {
    for iface in try InterfaceConformers.everyConcreteInterface() {
      let type = String(describing: type(of: iface))
      XCTAssertTrue(iface.ingressControl, "\(type): ingress control defaults on, per Python")
      XCTAssertFalse(iface.egressControl, "\(type): egress control defaults off, per Python")

      iface.ingressControl = false
      iface.egressControl = true
      iface.ecPrFreq = 12.5

      XCTAssertFalse(iface.ingressControl, "\(type): ingressControl must be settable")
      XCTAssertTrue(iface.egressControl, "\(type): egressControl must be settable")
      XCTAssertEqual(iface.ecPrFreq, 12.5, "\(type): ecPrFreq must be settable")
    }
  }

  /// Python: `interface.bitrate = …` (`Reticulum.py:1092-1130`), and it's copied onto every
  /// spawned sub-interface (`TCPInterface.py:594-641`).
  func testBitrateIsSettableOnEveryInterface() throws {
    for iface in try InterfaceConformers.everyConcreteInterface() {
      let type = String(describing: type(of: iface))
      iface.bitrate = 1_234_567
      XCTAssertEqual(iface.bitrate, 1_234_567, "\(type): bitrate must be settable")
    }
  }

  /// A `{ get set }` requirement with an empty `set` in the extension compiles and drops every
  /// write, so check that each type stores the value.
  func testDeclaredSettablePropertiesActuallyStoreTheirValue() throws {
    for iface in try InterfaceConformers.everyConcreteInterface() {
      let type = String(describing: type(of: iface))

      iface.bootstrapOnly = true
      XCTAssertTrue(
        iface.bootstrapOnly,
        "\(type): bootstrapOnly is declared settable — a no-op setter that "
          + "silently discards the value is worse than a get-only property, "
          + "because it compiles")

      iface.recursivePrs = true
      XCTAssertTrue(iface.recursivePrs, "\(type): recursivePrs must store its value")

      iface.announcesFromInternal = false
      XCTAssertFalse(
        iface.announcesFromInternal,
        "\(type): announcesFromInternal must store its value")

      iface.announcesToInternal = true
      XCTAssertEqual(
        iface.announcesToInternal, true,
        "\(type): announcesToInternal must store its value")

      iface.gravity = 42
      XCTAssertEqual(iface.gravity, 42, "\(type): gravity must store its value")

      iface.wantsTunnel = true
      XCTAssertTrue(iface.wantsTunnel, "\(type): wantsTunnel must store its value")
    }
  }

  /// Python's IFAC defaults are per interface class, not one global value: the radio and serial
  /// classes declare 8 (`RNodeInterface.py:110`, `RNodeMultiInterface.py:137`,
  /// `SerialInterface.py:53`, `KISSInterface.py:63`, `AX25KISSInterface.py:70`,
  /// `PipeInterface.py:57`) where
  /// TCP/UDP/Auto/Backbone/I2P/Weave declare 16.
  ///
  /// Applied at `Reticulum.py:918` / `:1110`.
  ///
  /// If wrong, IFAC-protected LoRa/serial links between Swift and Python drop 100% of traffic
  /// while reporting Up.
  ///
  /// `BLEMeshInterface` follows ble-reticulum's 16 (`BLEInterface.py:239`).
  func testDefaultIfacSizeIsPerInterfaceClass() throws {
    let expectEight: Set<String> = [
      "RNodeInterface", "RNodeMultiInterface", "RNodeSubInterface",
      "SerialInterface", "KISSInterface", "AX25KISSInterface", "PipeInterface",
    ]

    for iface in try InterfaceConformers.everyConcreteInterface() {
      let type = String(describing: type(of: iface))
      let expected = expectEight.contains(type) ? 8 : 16
      XCTAssertEqual(
        iface.ifacSize, expected,
        "\(type): default IFAC size must match the Python class default "
          + "(\(expected)), not one global constant")
    }
  }
}
