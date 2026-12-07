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

/// A spawned interface is registered before its first read.
///
/// Python appends a spawned interface to `Transport.interfaces` before its read loop runs
/// (`TCPInterface.py:665-669`). A frame read ahead of registration finds no handler and is
/// dropped, and the handler assignment races the delivery thread.
final class SpawnedInterfaceRegistrationTests: XCTestCase {

  /// The client's first frame reaches a handler that registration installs slowly.
  func testTCPServerClientFrameSentOnConnectIsDelivered() throws {
    let port = try freeLoopbackPort()
    let server = TCPServerInterface(name: "spawn-order", port: port, bindIP: "127.0.0.1")
    let client = TCPClientInterface(name: "spawn-order-client", host: "127.0.0.1", port: port)

    let received = expectation(description: "first frame delivered")
    let spawned = Locked<(any Interface)?>(wrappedValue: nil)
    server.onClientConnected = { iface in
      spawned.wrappedValue = iface
      // Registration that takes a while: a read started before it has no handler.
      Thread.sleep(forTimeInterval: 0.3)
      iface.inboundHandler = { _, _ in received.fulfill() }
    }

    try server.start()
    try client.start()
    defer {
      client.stop()
      server.stop()
    }
    let deadline = Date().addingTimeInterval(3)
    while !client.isOnline, Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
    try XCTSkipUnless(client.isOnline, "no loopback TCP connection")

    try client.send(
      Packet(
        destinationType: .plain, packetType: .data,
        destinationHash: Data(repeating: 0x42, count: 16), data: Data("first".utf8)))

    wait(for: [received], timeout: 2)
    XCTAssertNotNil(spawned.wrappedValue)
  }
}
