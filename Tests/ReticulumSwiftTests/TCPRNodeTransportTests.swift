//===----------------------------------------------------------------------===//
// Copyright (c) 2026 ReticulumSwift contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import Darwin
import XCTest

@testable import ReticulumSwift

/// `port = tcp://<host>` reaches an RNode over Wi-Fi (`RNodeInterface.py:188-193`).
final class TCPRNodeTransportTests: XCTestCase {

  func testATCPPortSelectsTheWiFiTransport() throws {
    let factory = try XCTUnwrap(InterfaceTransportFactories.defaultRNodeFactory)
    XCTAssertEqual((try factory("TCP://10.0.0.1") as? TCPRNodeTransport)?.host, "10.0.0.1")
    XCTAssertEqual(TCPRNodeTransport.devicePort, 7633)
  }

  func testTheTransportCarriesBytesProbesAQuietDeviceAndReportsItsLoss() throws {
    let port = try XCTUnwrap(kernelAssignedLoopbackPort())
    let listener = try RNSSocketOptions.listeningSocket(bindIP: "127.0.0.1", port: port)
    defer { Darwin.close(listener) }

    let transport = TCPRNodeTransport(host: "127.0.0.1", port: port)
    defer { transport.close() }
    let arrived = expectation(description: "bytes from the device")
    let lost = expectation(description: "loss reported")
    transport.byteHandler = { if $0 == Data([1, 2, 3]) { arrived.fulfill() } }
    transport.onTransportError = { _ in lost.fulfill() }
    try transport.open()
    let device = Darwin.accept(listener, nil, nil)
    XCTAssertGreaterThanOrEqual(device, 0)
    func received(_ count: Int) -> [UInt8] {
      var bytes = [UInt8](repeating: 0, count: count)
      return Darwin.recv(device, &bytes, count, MSG_WAITALL) == count ? bytes : []
    }

    XCTAssertEqual(Darwin.write(device, [1, 2, 3] as [UInt8], 3), 3)
    wait(for: [arrived], timeout: 3)
    try transport.write(Data([9, 8]))
    XCTAssertEqual(received(2), [9, 8])

    transport.keepAlive(now: Date().addingTimeInterval(3))
    transport.keepAlive(now: Date().addingTimeInterval(4))
    XCTAssertEqual(received(4), [KISS.fend, KISS.cmdDetect, KISS.detectReq, KISS.fend])

    Darwin.close(device)
    wait(for: [lost], timeout: 3)
  }

  func testAnUnreachableDeviceIsAnError() throws {
    let port = try XCTUnwrap(kernelAssignedLoopbackPort())
    XCTAssertThrowsError(try TCPRNodeTransport(host: "127.0.0.1", port: port).open())
  }
}
