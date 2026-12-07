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

/// Tests for Transport aggregate traffic byte counters.
///
/// Mirrors Python's `Transport.traffic_rxb` and `Transport.traffic_txb`.
final class TransportTrafficCounterTests: XCTestCase {

  // MARK: - Initial state

  func testInitialTrafficCountersAreZero() {
    let t = Transport()
    XCTAssertEqual(t.trafficRxBytes, 0)
    XCTAssertEqual(t.trafficTxBytes, 0)
  }

  // MARK: - Updated on inbound packets

  func testTrafficRxBytesIncrementedOnInbound() throws {
    let t = Transport()
    let identity = Identity()
    let dest = try Destination(
      identity: identity, direction: .in, kind: .single,
      appName: "test", aspects: ["traffic"])
    t.ownerIdentity = identity
    t.register(destination: dest)

    final class TestInterface: Interface, @unchecked Sendable {
      var name = "rx-test"
      var bitrate = 0
      var isOnline = true
      var inboundHandler: (@Sendable (Packet, any Interface) -> Void)?
      var rawInboundHandler: (@Sendable (Data, any Interface) -> Void)?
      func start() throws {}
      func stop() {}
      func send(_ packet: Packet) throws {}
    }
    let iface = TestInterface()
    t.register(interface: iface)

    // Build a minimal DATA packet via the low-level initializer used in other tests.
    let packet = Packet(
      destinationType: .single,
      packetType: .data,
      destinationHash: dest.hash,
      data: Data(repeating: 0xAA, count: 20)
    )
    let raw = try packet.pack()

    // RNS 1.6.1 sums accepted bytes into `traffic_rxb` in the count loop
    // (`Transport.py:799`), not on receipt.
    t.sampleInterfaceSpeeds(now: 0)
    let before = t.trafficRxBytes
    iface.rawInboundHandler?(raw, iface)
    t.sampleInterfaceSpeeds(now: 1)
    XCTAssertEqual(t.trafficRxBytes - before, raw.count)
  }

  // MARK: - InterfaceStats includes aggregate traffic

  func testGetInterfaceStatsIncludesAggregateBytes() throws {
    let t = Transport()
    final class TestInterface: Interface, @unchecked Sendable {
      var name = "stats-test"
      var bitrate = 0
      var isOnline = true
      var inboundHandler: (@Sendable (Packet, any Interface) -> Void)?
      func start() throws {}
      func stop() {}
      func send(_ packet: Packet) throws {}
    }
    let iface = TestInterface()
    t.register(interface: iface)

    let stats = t.getTransportStats()
    XCTAssertEqual(stats.trafficRxBytes, t.trafficRxBytes)
    XCTAssertEqual(stats.trafficTxBytes, t.trafficTxBytes)
  }

  // MARK: - InterfaceStats includes per-interface frequency

  func testInterfaceStatsIncludesAnnounceFrequency() throws {
    let t = Transport()
    final class TestInterface: Interface, @unchecked Sendable {
      var name = "freq-stats"
      var bitrate = 0
      var isOnline = true
      var inboundHandler: (@Sendable (Packet, any Interface) -> Void)?
      func start() throws {}
      func stop() {}
      func send(_ packet: Packet) throws {}
    }
    let iface = TestInterface()
    t.register(interface: iface)

    t.notifyIncomingAnnounce(on: iface)
    t.notifyIncomingAnnounce(on: iface)
    t.notifyIncomingAnnounce(on: iface)

    let ifaceStats = t.getInterfaceStats().first { $0.name == "freq-stats" }
    XCTAssertNotNil(ifaceStats)
    XCTAssertGreaterThan(
      ifaceStats!.incomingAnnounceFrequency, 0.0,
      "InterfaceStats.incomingAnnounceFrequency should reflect recorded announces")
  }
}

/// Aggregate stats returned by Transport.getTransportStats().
/// Mirrors the top-level stats dict from Python's Reticulum.get_interface_stats().
extension TransportTrafficCounterTests {
  func testTransportStatsAggregatesZeroInitially() {
    let t = Transport()
    let stats = t.getTransportStats()
    XCTAssertEqual(stats.trafficRxBytes, 0)
    XCTAssertEqual(stats.trafficTxBytes, 0)
  }
}
