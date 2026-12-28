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

/// The station ID, the flow-control time-out and failed TNC writes
/// (`KISSInterface.py:261-300`, `:334-360`; `AX25KISSInterface.py:270-325`, `:374-380`).
final class KISSDeadlineTests: XCTestCase {
  private func kiss(
    flowControl: Bool = false, beaconInterval: TimeInterval? = nil, beaconData: String = ""
  ) throws -> (KISSInterface, MockSerialPort) {
    let port = MockSerialPort()
    let iface = KISSInterface(
      name: "K", port: "/dev/x", flowControl: flowControl, beaconInterval: beaconInterval,
      beaconData: beaconData, transport: port)
    try iface.start()
    port.writtenData.removeAll()
    return (iface, port)
  }

  private func ax25() throws -> (AX25KISSInterface, MockSerialPort) {
    let port = MockSerialPort()
    let iface = try AX25KISSInterface(
      name: "A", port: "/dev/x", callsign: "N0CALL", ssid: 0, flowControl: true, transport: port)
    try iface.start()
    port.writtenData.removeAll()
    return (iface, port)
  }

  func testAMissedReadySignalReleasesTheQueueAfterFiveSeconds() throws {
    let (iface, port) = try kiss(flowControl: true)
    iface.processOutgoing(Data([1]))
    iface.processOutgoing(Data([2]))
    iface.checkDeadlines(now: Date(timeIntervalSinceNow: 4))
    XCTAssertEqual(port.writtenData, [KISS.frame(Data([1]))])
    iface.checkDeadlines(now: Date(timeIntervalSinceNow: 6))
    XCTAssertEqual(port.writtenData, [KISS.frame(Data([1])), KISS.frame(Data([2]))])
  }

  func testAnAX25InterfaceAlsoStopsWaitingAfterFiveSeconds() throws {
    let (iface, port) = try ax25()
    iface.processOutgoing(Data([1]))
    iface.processOutgoing(Data([2]))
    iface.checkDeadlines(now: Date(timeIntervalSinceNow: 4))
    XCTAssertEqual(port.writtenData.count, 1)
    iface.checkDeadlines(now: Date(timeIntervalSinceNow: 6))
    XCTAssertEqual(port.writtenData.count, 2)
    XCTAssertEqual(iface.queuedPacketCount, 0)
  }

  func testTheStationIDFollowsTheFirstTransmission() throws {
    let (iface, port) = try kiss(beaconInterval: 600, beaconData: "N0CALL")
    iface.checkDeadlines(now: Date(timeIntervalSinceNow: 601))
    XCTAssertEqual(port.writtenData, [], "nothing was sent, so there is nothing to identify")

    iface.processOutgoing(Data([1]))
    iface.checkDeadlines(now: Date(timeIntervalSinceNow: 599))
    XCTAssertEqual(port.writtenData.count, 1)
    iface.checkDeadlines(now: Date(timeIntervalSinceNow: 601))
    XCTAssertEqual(port.writtenData.count, 2)
    XCTAssertEqual(port.writtenData.last, KISS.frame(Data("N0CALL".utf8) + Data(count: 9)))
  }

  func testAFailedConfigurationWriteLeavesTheInterfaceOffline() throws {
    let port = MockSerialPort()
    port.shouldThrowOnWrite = true
    let iface = KISSInterface(name: "K", port: "/dev/x", transport: port)
    iface.reconnectWait = 0.05
    try iface.start()
    defer { iface.stop() }
    XCTAssertFalse(iface.isOnline)
    XCTAssertFalse(port.isOpen)

    port.shouldThrowOnWrite = false
    let online = expectation(
      for: NSPredicate { _, _ in iface.isOnline }, evaluatedWith: nil)
    wait(for: [online], timeout: 5)
  }

  func testAnAX25WriteFailureDoesNotHoldUpTheQueue() throws {
    let (iface, port) = try ax25()
    port.shouldThrowOnWrite = true
    iface.processOutgoing(Data([1]))
    XCTAssertTrue(iface.interfaceReady)
  }
}
