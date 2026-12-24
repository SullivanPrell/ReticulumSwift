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

/// A shared instance in an iOS network extension has about 50 MiB, so what grows with mesh
/// traffic has to cost about what Python's packed buffers do.
final class BackgroundMemoryTests: XCTestCase {

  private func heapInUse() -> Int {
    var stats = malloc_statistics_t()
    malloc_zone_statistics(nil, &stats)
    return stats.size_in_use
  }

  private func packet(_ index: Int) -> Packet {
    Packet(
      destinationType: .single, packetType: .data,
      destinationHash: Data(repeating: 0xAB, count: 16),
      data: Data("\(index)".utf8) + Data(repeating: 0x55, count: 56))
  }

  /// Frames waiting for a suspended app cost their own bytes, not an operation each.
  ///
  /// They arrive in order once it reads its socket again.
  func testFramesWaitingForAClientThatStoppedReadingStaySmall() throws {
    let port = try freeLoopbackPort()
    let server = PosixTCPServer(name: "Shared Instance", port: port)
    defer { server.stop() }
    let connected = expectation(description: "client connected")
    let spawned = Locked<(any Interface)?>(wrappedValue: nil)
    server.onClientConnected = {
      spawned.wrappedValue = $0
      connected.fulfill()
    }
    try server.start()
    let fd = try PosixTCPServerStopTests.connect(to: port)
    defer { Darwin.close(fd) }
    wait(for: [connected], timeout: 5)
    let client = try XCTUnwrap(spawned.wrappedValue)

    let count = 20_000
    let before = heapInUse()
    for index in 0..<count { try client.send(packet(index)) }
    let grown = heapInUse() - before
    XCTAssertLessThan(grown, 6_000_000, "\(grown / count) bytes a frame for 80-byte frames")

    var timeout = timeval(tv_sec: 5, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    let decoder = HDLC.FrameDecoder()
    var buffer = [UInt8](repeating: 0, count: 65_536)
    var received: [Data] = []
    while received.count < count {
      let read = Darwin.read(fd, &buffer, buffer.count)
      guard read > 0 else { break }
      received += decoder.feed(Data(buffer[..<read]))
    }
    XCTAssertEqual(received.count, count)
    let inOrder = received.enumerated().allSatisfy {
      (try? Packet.unpack($1))?.data == packet($0).data
    }
    XCTAssertTrue(inOrder, "the client got the frames out of order or damaged")
  }

  /// The packet filter remembers up to a million hashes; Python packs them at 32 bytes each.
  func testRememberedPacketHashesArePacked() {
    let transport = Transport()
    let count = 50_000
    let before = heapInUse()
    for index in 0..<count { _ = transport.filterAndRecord(packet: packet(index)) }
    let grown = heapInUse() - before
    XCTAssertLessThan(grown / count, 100, "bytes for each remembered hash")
    XCTAssertFalse(transport.filterAndRecord(packet: packet(0)), "a repeat is still dropped")
  }
}
