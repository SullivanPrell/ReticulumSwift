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

  private func heap() -> malloc_statistics_t {
    var stats = malloc_statistics_t()
    malloc_zone_statistics(nil, &stats)
    return stats
  }

  private func packet(_ index: Int) -> Packet {
    Packet(
      destinationType: .single, packetType: .data,
      destinationHash: Data(repeating: 0xAB, count: 16),
      data: Data("\(index)".utf8) + Data(repeating: 0x55, count: 56))
  }

  /// A server, its side of one client, and that client's socket, which gives up a read after 2 s.
  private func connectedClient() throws -> (PosixTCPServer, any Interface, Int32) {
    let port = try freeLoopbackPort()
    let server = PosixTCPServer(name: "Shared Instance", port: port)
    let connected = expectation(description: "client connected")
    let spawned = Locked<(any Interface)?>(wrappedValue: nil)
    server.onClientConnected = {
      spawned.wrappedValue = $0
      connected.fulfill()
    }
    try server.start()
    let fd = try PosixTCPServerStopTests.connect(to: port)
    var timeout = timeval(tv_sec: 2, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    wait(for: [connected], timeout: 5)
    return (server, try XCTUnwrap(spawned.wrappedValue), fd)
  }

  /// Cleaning a folder of saved announces costs a batch of names, however many files it holds.
  func testCleaningALargeAnnounceCacheStaysSmall() throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let folder = base.appendingPathComponent("announces")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: base) }
    for index in 0..<20_000 {
      let path = folder.path + "/" + String(format: "%064x", index)
      Darwin.close(Darwin.open(path, O_CREAT | O_WRONLY, 0o600))
    }
    let transport = Transport.unenforced()
    transport.cacheDirectory = base
    let kept = Data(repeating: 0, count: 31) + [7]
    transport.restore(
      path: Transport.PathEntry(
        destinationHash: Data(repeating: 1, count: 16), nextHopInterfaceName: "eth0", hops: 1,
        lastHeard: Date(), identityHash: Data(repeating: 2, count: 16), cachedAnnounceHash: kept),
      forDestination: Data(repeating: 1, count: 16))

    let before = heap().size_in_use
    let peak = Locked<Int>(wrappedValue: Int(before))
    let sampled = expectation(description: "sampler stopped")
    let cleaning = Locked<Bool>(wrappedValue: true)
    Thread.detachNewThread {
      while cleaning.wrappedValue {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        peak.wrappedValue = max(peak.wrappedValue, Int(stats.size_in_use))
        usleep(500)
      }
      sampled.fulfill()
    }
    try transport.cleanAnnounceCache()
    cleaning.wrappedValue = false
    wait(for: [sampled], timeout: 5)

    let grown = peak.wrappedValue - Int(before)
    XCTAssertLessThan(grown, 1_000_000, "\(grown) bytes to clean 20,000 files")
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: folder.path), [kept.hexString])
  }

  /// Frames waiting for a suspended app cost their own bytes, not an operation each.
  ///
  /// They arrive in order once it reads its socket again.
  func testFramesWaitingForAClientThatStoppedReadingStaySmall() throws {
    let (server, client, fd) = try connectedClient()
    defer {
      Darwin.close(fd)
      server.stop()
    }

    let count = 20_000
    let before = heap().size_in_use
    for index in 0..<count { try client.send(packet(index)) }
    let grown = heap().size_in_use - before
    XCTAssertLessThan(grown, 6_000_000, "\(grown / count) bytes a frame for 80-byte frames")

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

  /// A client that wakes to a full queue gets new frames again as soon as it has read some of it.
  func testAFullQueueTakesNewFramesWhileTheClientCatchesUp() throws {
    let (server, client, fd) = try connectedClient()
    defer {
      Darwin.close(fd)
      server.stop()
    }
    // About 5 MB, more than the 4 MiB limit and the socket buffers hold together.
    for index in 0..<60_000 { try? client.send(packet(index)) }

    let decoder = HDLC.FrameDecoder()
    var buffer = [UInt8](repeating: 0, count: 65_536)
    var bytes = 0
    var lastFrame = Data()
    func readOnce() -> Bool {
      let read = Darwin.read(fd, &buffer, buffer.count)
      guard read > 0 else { return false }
      bytes += read
      lastFrame = decoder.feed(Data(buffer[..<read])).last ?? lastFrame
      return true
    }
    while bytes < 1_500_000, readOnce() {}
    usleep(200_000)
    // About 0.8 MB, less than the client has read.
    for index in 100_000..<110_000 { try? client.send(packet(index)) }
    while readOnce() {}
    XCTAssertEqual(
      try Packet.unpack(lastFrame).data, packet(109_999).data,
      "a frame sent while the client was catching up was dropped")
  }

  /// Frames a client has read leave nothing behind, however many pass.
  func testFramesTheClientReadAreFreed() throws {
    let (server, client, fd) = try connectedClient()
    defer {
      Darwin.close(fd)
      server.stop()
    }
    var buffer = [UInt8](repeating: 0, count: 65_536)
    let decoder = HDLC.FrameDecoder()
    let before = heap().size_in_use
    // About 8 MB, read in batches so that none of it waits long.
    for batch in 0..<100 {
      for index in 0..<1_000 { try client.send(packet(index)) }
      var received = 0
      while received < 1_000 {
        let read = Darwin.read(fd, &buffer, buffer.count)
        guard read > 0 else { return XCTFail("batch \(batch) stopped at frame \(received)") }
        received += decoder.feed(Data(buffer[..<read])).count
      }
    }
    XCTAssertLessThan(Int(heap().size_in_use) - Int(before), 3_000_000, "bytes kept after 8 MB")
  }

  /// The packet filter remembers up to a million hashes; Python packs them at 32 bytes each.
  ///
  /// Counts allocations, since the size of the set's one block varies with what ran before.
  func testRememberedPacketHashesArePacked() {
    let transport = Transport()
    let count = 50_000
    let before = Int(heap().blocks_in_use)
    for index in 0..<count { _ = transport.filterAndRecord(packet: packet(index)) }
    let grown = Int(heap().blocks_in_use) - before
    XCTAssertLessThan(grown, count / 10, "allocations for \(count) remembered hashes")
    XCTAssertFalse(transport.filterAndRecord(packet: packet(0)), "a repeat is still dropped")
  }
}
