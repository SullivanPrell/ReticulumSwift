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

/// A connection accepted while `stop()` is running is closed by it too.
///
/// `stop()` took its list of clients, then waited for the accept source to cancel. An accept
/// already under way added its client after the list was taken, and that client outlived the
/// server.
final class TCPServerStopRaceTests: XCTestCase {

  /// Opens a loopback connection to `port` and returns its descriptor.
  private func dial(_ port: UInt16) throws -> Int32 {
    let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    address.sin_port = port.bigEndian
    let result = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    guard result == 0 else {
      close(fd)
      throw XCTSkip("could not dial the server")
    }
    return fd
  }

  /// Stops `stop` from inside the accept hook, and lets the accept finish once `stop` is waiting.
  private func stopDuringAccept(_ stop: @escaping @Sendable () -> Void) -> (
    hook: @Sendable (Int32) -> Void, stopped: XCTestExpectation
  ) {
    let stopped = expectation(description: "stop returned")
    let hook: @Sendable (Int32) -> Void = { _ in
      DispatchQueue.global().async {
        stop()
        stopped.fulfill()
      }
      Thread.sleep(forTimeInterval: 0.3)  // stop() has taken its list and is waiting
    }
    return (hook, stopped)
  }

  func testTCPServerInterfaceClosesAClientAcceptedDuringStop() throws {
    let port = try freeLoopbackPort()
    let server = TCPServerInterface(name: "stoprace", port: port, bindIP: "127.0.0.1")
    let (hook, stopped) = stopDuringAccept { server.stop() }
    server.acceptedDescriptorHandlerForTesting = hook
    try server.start()
    let client = try dial(port)
    defer { close(client) }

    wait(for: [stopped], timeout: 5)
    XCTAssertEqual(server.clientCount, 0, "a client outlived stop()")
  }

  func testPosixTCPServerClosesAClientAcceptedDuringStop() throws {
    let port = try freeLoopbackPort()
    let server = PosixTCPServer(name: "Shared Instance", port: port)
    let (hook, stopped) = stopDuringAccept { server.stop() }
    server.acceptedDescriptorHandlerForTesting = hook
    try server.start()
    let client = try dial(port)
    defer { close(client) }

    wait(for: [stopped], timeout: 5)
    XCTAssertEqual(server.clientCount, 0, "a client outlived stop()")
  }
}
