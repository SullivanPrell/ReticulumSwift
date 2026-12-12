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
    let spawned = Locked<(any Interface)?>(wrappedValue: nil)
    server.onClientConnected = { iface in
      spawned.wrappedValue = iface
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
    let peer = try XCTUnwrap(spawned.wrappedValue)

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
          // Transport reads the IFAC settings on the receive thread (`preprocessRaw`).
          peer.rawInboundHandler = { _, iface in _ = (iface.bitrate, iface.ifacKey, iface.ifacSize)
          }
          peer.ifacKey = Data(repeating: 0x01, count: 32)
          peer.ifacSize = 8
        }
      }
    }
    peer.rawInboundHandler = nil
    peer.inboundHandler = { _, _ in delivered.fulfill() }
    try client.send(packet)
    wait(for: [delivered], timeout: 3)
  }
}

/// A restarted client interface dials a new connection while the superseded one can still
/// deliver bytes.
///
/// Run under `--sanitize=thread`: a decoder shared between connections reports a data race.
final class ClientRestartConcurrencyTests: XCTestCase {

  func testTCPClientRestartWhileTheServerStreams() throws {
    try restartWhileTheServerStreams {
      TCPClientInterface(name: "restart", host: "127.0.0.1", port: $0)
    }
  }

  func testLocalClientRestartWhileTheServerStreams() throws {
    try restartWhileTheServerStreams {
      LocalInterface(name: "restart", host: "127.0.0.1", port: $0)
    }
  }

  func testBackboneClientRestartWhileTheServerStreams() throws {
    try restartWhileTheServerStreams {
      BackboneInterface(name: "restart", host: "127.0.0.1", port: $0)
    }
  }

  private func restartWhileTheServerStreams(_ makeClient: (UInt16) -> any Interface) throws {
    let port = try freeLoopbackPort()
    let server = TCPServerInterface(name: "restart-server", port: port, bindIP: "127.0.0.1")
    var client = makeClient(port)
    client.inboundHandler = { _, _ in }
    try server.start()
    defer { server.stop() }
    let packet = Packet(
      destinationType: .plain, packetType: .data,
      destinationHash: Data(repeating: 0x42, count: 16), data: Data(repeating: 0x7E, count: 300))
    let streaming = LockedFlag(true)
    let streamer = Thread {
      while streaming.value {
        try? server.send(packet)
        usleep(200)
      }
    }
    streamer.start()
    defer { streaming.value = false }

    for _ in 0..<5 {
      try client.start()
      usleep(50_000)
      client.stop()
    }
    try client.start()
    defer { client.stop() }
    let received = expectation(description: "frames still decode after the restarts")
    received.assertForOverFulfill = false
    client.inboundHandler = { _, _ in received.fulfill() }
    wait(for: [received], timeout: 3)
  }

  /// A TCP server starts and stops on different threads without a race.
  ///
  /// Two unguarded stops waited on one cancel semaphore that signals once.
  func testTCPServerStartAndStopOnDifferentThreads() throws {
    let port = try freeLoopbackPort()
    let server = TCPServerInterface(name: "lifecycle", port: port, bindIP: "127.0.0.1")
    let stopper = Thread { for _ in 0..<50 { server.stop() } }
    stopper.start()
    for _ in 0..<50 { try? server.start() }
    while !stopper.isFinished { Thread.sleep(forTimeInterval: 0.005) }
    server.stop()
  }

  /// The shared-instance server binds, starts and stops on different threads without a race.
  func testPosixServerStartAndStopOnDifferentThreads() throws {
    let port = try freeLoopbackPort()
    let server = PosixTCPServer(name: "lifecycle", port: port)
    let stopper = Thread { for _ in 0..<50 { server.stop() } }
    stopper.start()
    for _ in 0..<50 { try? server.start() }
    while !stopper.isFinished { Thread.sleep(forTimeInterval: 0.005) }
    server.stop()
  }
}
