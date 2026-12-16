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

/// The shared-instance port is free again when `PosixTCPServer.stop()` returns.
///
/// Python's `LocalServerInterface` leaves the release to process exit, so this is a Swift-only
/// concern: a shared instance stopped and attached again in one process binds the port a
/// second time (`InstanceConnection.attach`) and attaches as a client of its own old socket if
/// the first descriptor is still open.
final class PosixTCPServerStopTests: XCTestCase {

  /// A connect after `stop()` is refused.
  ///
  /// The accept source's cancel handler closes the descriptor on the source's queue, after
  /// `cancel()` has returned. On an idle machine the handler usually wins, so the rounds run
  /// beside busy threads that delay it.
  func testStopClosesTheSocketBeforeItReturns() throws {
    let port = try freeLoopbackPort()
    let finished = LockedFlag(false)
    defer { finished.value = true }
    for _ in 0..<(ProcessInfo.processInfo.activeProcessorCount * 2) {
      Thread.detachNewThread { while !finished.value {} }
    }

    for round in 1...2_000 {
      let server = PosixTCPServer(name: "Shared Instance", port: port)
      do {
        try server.start()
      } catch {
        return XCTFail("round \(round): the previous server's socket was still open: \(error)")
      }
      server.stop()
      guard loopbackPortState(port) == .refused else {
        return XCTFail("round \(round): a connect after stop() was not refused")
      }
    }
  }

  /// A restarted shared instance binds over its previous run's connections.
  ///
  /// The side that closes first keeps the connection in `TIME_WAIT`, so a daemon stopped with a
  /// client attached leaves one on its port. Python's `ThreadingTCPServer` sets
  /// `allow_reuse_address` and binds over it; without `SO_REUSEADDR` the next daemon takes the
  /// port for someone else's and runs with no shared instance.
  func testBindsOverThePreviousRunsConnections() throws {
    let port = try freeLoopbackPort()
    let first = PosixTCPServer(name: "Shared Instance", port: port)
    let accepted = expectation(description: "client accepted")
    first.onClientConnected = { _ in accepted.fulfill() }
    try first.start()
    let client = try PosixTCPServerStopTests.connect(to: port)
    defer { Darwin.close(client) }
    wait(for: [accepted], timeout: 5)
    first.stop()

    let second = PosixTCPServer(name: "Shared Instance", port: port)
    defer { second.stop() }
    XCTAssertNoThrow(try second.bind())
  }

  /// `SO_REUSEADDR` doesn't let a second instance take a live one's port.
  ///
  /// `listeningSocket` binds as Python's `LocalServerInterface` does, so its failure is what
  /// sends a Python program to client mode.
  func testALiveInstanceKeepsItsPort() throws {
    let port = try freeLoopbackPort()
    let server = PosixTCPServer(name: "Shared Instance", port: port)
    try server.bind()
    defer { server.stop() }
    XCTAssertThrowsError(try RNSSocketOptions.listeningSocket(bindIP: "127.0.0.1", port: port))
    XCTAssertThrowsError(try PosixTCPServer(name: "Shared Instance", port: port).bind())
  }

  private static func connect(to port: UInt16) throws -> Int32 {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    var addr = sockaddr_in()
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = port.bigEndian
    addr.sin_addr.s_addr = inet_addr("127.0.0.1")
    let connected = withUnsafePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    guard connected == 0 else {
      let code = errno
      Darwin.close(fd)
      throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }
    return fd
  }
}
