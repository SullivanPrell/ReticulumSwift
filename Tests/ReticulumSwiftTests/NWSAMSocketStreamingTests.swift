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

/// The bytes a bridge pipelines behind its STREAM STATUS line reach the stream handler before
/// anything read after `startStreaming`, and never alongside it.
///
/// Python reads the socket on one thread (`I2PInterface.py:933-936`), so its order is the wire
/// order.
final class NWSAMSocketStreamingTests: XCTestCase {

  func testPipelinedBytesArriveBeforeLaterOnesAndNeverConcurrently() throws {
    let listener = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    XCTAssertGreaterThanOrEqual(listener, 0)
    defer { close(listener) }
    var yes: Int32 = 1
    setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    address.sin_port = 0
    let bound = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    XCTAssertEqual(bound, 0)
    Darwin.listen(listener, 1)
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    _ = withUnsafeMutablePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        getsockname(listener, $0, &length)
      }
    }
    let port = UInt16(bigEndian: address.sin_port)

    let sendLater = DispatchSemaphore(value: 0)
    let server = Thread {
      let peer = Darwin.accept(listener, nil, nil)
      guard peer >= 0 else { return }
      let first = Array("STREAM STATUS RESULT=OK\nearly".utf8)
      _ = write(peer, first, first.count)
      sendLater.wait()
      let second = Array("late".utf8)
      _ = write(peer, second, second.count)
      Thread.sleep(forTimeInterval: 1)
      close(peer)
    }
    server.start()

    let socket = NWSAMSocket(port: port)
    defer { socket.close() }
    try socket.connect(timeout: 3)
    XCTAssertEqual(try socket.readLine(timeout: 3), "STREAM STATUS RESULT=OK")
    Thread.sleep(forTimeInterval: 0.2)  // "early" is in the buffer

    let chunks = Locked<[String]>(wrappedValue: [])
    let inside = Locked(wrappedValue: 0)
    let overlapped = Locked(wrappedValue: false)
    let both = expectation(description: "both chunks arrived")
    socket.startStreaming(
      { data in
        if inside.withLock({ value -> Int in
          value += 1
          return value
        }) > 1 {
          overlapped.wrappedValue = true
        }
        let text = String(decoding: data, as: UTF8.self)
        if text == "early" {
          sendLater.signal()
          Thread.sleep(forTimeInterval: 0.4)  // "late" arrives while this runs
        }
        let count = chunks.withLock { list -> Int in
          list.append(text)
          return list.count
        }
        inside.withLock { $0 -= 1 }
        if count == 2 { both.fulfill() }
      }, onClose: {})

    wait(for: [both], timeout: 3)
    XCTAssertEqual(chunks.wrappedValue, ["early", "late"])
    XCTAssertFalse(overlapped.wrappedValue, "the handler ran on two threads at once")
  }
}
