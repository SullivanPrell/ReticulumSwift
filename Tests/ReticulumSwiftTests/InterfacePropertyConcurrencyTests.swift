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

/// `Transport` and apps set an interface's handlers and IFAC settings while its reader thread
/// delivers frames.
///
/// Run under `--sanitize=thread`: an unguarded property reports a data race.
final class InterfacePropertyConcurrencyTests: XCTestCase {

  func testHandlerReplacedWhileFramesArrive() throws {
    let port = try freeLoopbackPort()
    let server = TCPServerInterface(name: "props", port: port, bindIP: "127.0.0.1")
    let client = TCPClientInterface(name: "props-client", host: "127.0.0.1", port: port)
    let connected = expectation(description: "client spawned")
    var spawned: (any Interface)?
    server.onClientConnected = { iface in
      spawned = iface
      iface.inboundHandler = { _, _ in }
      connected.fulfill()
    }
    try server.start()
    try client.start()
    defer {
      client.stop()
      server.stop()
    }
    wait(for: [connected], timeout: 3)
    let peer = try XCTUnwrap(spawned)

    let packet = Packet(
      destinationType: .plain, packetType: .data,
      destinationHash: Data(repeating: 0x42, count: 16), data: Data("frame".utf8))
    let delivered = expectation(description: "a frame reached the last handler")
    delivered.assertForOverFulfill = false
    // Both sides run for the same window, so frames are delivered while the setter runs.
    let until = Date().addingTimeInterval(0.5)
    DispatchQueue.concurrentPerform(iterations: 2) { worker in
      while Date() < until {
        if worker == 0 {
          try? client.send(packet)
          usleep(500)
        } else {
          peer.inboundHandler = { _, _ in }
          _ = (peer.bitrate, peer.ifacKey, peer.ifacSize)
        }
      }
    }
    peer.inboundHandler = { _, _ in delivered.fulfill() }
    try client.send(packet)
    wait(for: [delivered], timeout: 3)
  }
}
