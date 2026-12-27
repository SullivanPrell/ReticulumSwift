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

/// Bringing up an RNode must not block the thread that the transport delivers bytes on.
///
/// An app can create its `CBCentralManager` with a serial queue and call `RNodeInterface.start()`
/// from a CoreBluetooth callback on that queue. The detect response arrives on the same queue, so a
/// `start()` that waited for it would always time out. The bring-up runs on a queue the interface
/// owns, and a caller that wants to wait asks for it.
final class RNodeBringUpThreadingTests: XCTestCase {

  /// A transport whose byte delivery is serialized on the **same** queue its caller uses—the
  /// CoreBluetooth shape. `write` hands the response to `deliveryQueue` rather than
  /// calling `byteHandler` inline, so a blocked delivery queue really does starve it.
  private final class QueueDeliveredTransport: RNodeTransport, @unchecked Sendable {
    var byteHandler: (@Sendable (Data) -> Void)?
    var onTransportError: (@Sendable (Error) -> Void)?
    let deliveryQueue: DispatchQueue
    weak var echoSource: RNodeInterface?

    init(deliveryQueue: DispatchQueue) { self.deliveryQueue = deliveryQueue }

    func open() throws {}
    func close() {}

    func write(_ data: Data) throws {
      let bytes = [UInt8](data)
      guard bytes.count > 1, bytes[1] == KISS.cmdDetect else { return }
      deliveryQueue.async { [weak self] in
        guard let self, let iface = self.echoSource else { return }
        var reply = Data([KISS.fend, KISS.cmdDetect, KISS.detectResp, KISS.fend])
        func frame(_ cmd: UInt8, _ payload: [UInt8]) {
          reply.append(KISS.fend)
          reply.append(cmd)
          reply.append(contentsOf: payload)
          reply.append(KISS.fend)
        }
        func be32(_ v: UInt32) -> [UInt8] {
          [
            UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF),
            UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF),
          ]
        }
        frame(KISS.cmdFrequency, be32(iface.frequency))
        frame(KISS.cmdBandwidth, be32(iface.bandwidth))
        frame(KISS.cmdTxpower, [UInt8(clamping: iface.txPower)])
        frame(KISS.cmdSf, [UInt8(clamping: iface.sf)])
        frame(KISS.cmdCr, [UInt8(clamping: iface.cr)])
        frame(KISS.cmdRadioState, [KISS.radioStateOn])
        self.byteHandler?(reply)
      }
    }
  }

  private func configured(_ iface: RNodeInterface) -> RNodeInterface {
    iface.frequency = 869_525_000
    iface.bandwidth = 125_000
    iface.txPower = 7
    iface.sf = 8
    iface.cr = 5
    return iface
  }

  func testStartDoesNotBlockTheThreadThatDeliversBytes() throws {
    let deliveryQueue = DispatchQueue(label: "test.ble.serial")
    let transport = QueueDeliveredTransport(deliveryQueue: deliveryQueue)
    let iface = configured(RNodeInterface(name: "BLE LoRa", transport: transport))
    transport.echoSource = iface

    // Exactly RetiOS's shape: start() is called *from* the delivery queue.
    let returned = expectation(description: "start() returned")
    deliveryQueue.async {
      try? iface.start()
      returned.fulfill()
    }
    wait(for: [returned], timeout: 2.0)

    // If start() blocked here, the detect response—which can only be delivered on this same
    // queue—couldn't arrive until after the wait had already given up.
    let deadline = Date().addingTimeInterval(3.0)
    while !iface.isOnline && Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
    XCTAssertTrue(
      iface.isOnline,
      """
      the interface never came online over a transport that delivers bytes on the \
      caller's own serial queue — the bring-up wait starved the very response it \
      was waiting for. This is RetiOS's real BLE path (RNodeScannerController \
      calls start() from onGATTReady, on the CBCentralManager queue).
      """)
    iface.stop()
  }

  /// A caller can wait for the bring-up where that's safe, such as `rnsd` starting an interface
  /// from its config file.
  func testACallerCanWaitForTheBringUpExplicitly() throws {
    let transport = QueueDeliveredTransport(
      deliveryQueue: DispatchQueue(label: "test.transport.delivery"))
    let iface = configured(RNodeInterface(name: "Serial LoRa", transport: transport))
    transport.echoSource = iface

    try iface.start()
    XCTAssertTrue(
      iface.waitUntilOnline(timeout: 3.0),
      "a caller that is not on the delivery thread must be able to block until "
        + "the interface is up, as the reference's constructor does")
    XCTAssertTrue(iface.isOnline)
    iface.stop()
  }

  func testWaitingReportsFailureRatherThanHangingWhenNoDeviceAnswers() throws {
    final class SilentTransport: RNodeTransport {
      var byteHandler: (@Sendable (Data) -> Void)?
      var onTransportError: (@Sendable (Error) -> Void)?
      private(set) var closed = false
      func open() throws {}
      func close() { closed = true }
      func write(_ data: Data) throws {}
    }
    let transport = SilentTransport()
    let iface = configured(RNodeInterface(name: "Absent", transport: transport))
    iface.detectTimeout = 0.1

    try iface.start()
    XCTAssertFalse(
      iface.waitUntilOnline(timeout: 2.0),
      "waiting on a device that never answers must return false, not hang")
    XCTAssertFalse(iface.isOnline)
    XCTAssertTrue(transport.closed, "a failed bring-up closes the transport")
  }
}
