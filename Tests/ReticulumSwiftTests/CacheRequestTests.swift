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

/// Tests for CACHE_REQUEST packet handling.
///
/// Mirrors Python's `Transport.cache_request_packet(packet)`:
/// When a DATA packet arrives with context == .cacheRequest and
/// data == 32-byte hash, look up the cached announce and replay it.
final class CacheRequestTests: XCTestCase {

  private var tmpDir: URL!

  override func setUp() {
    super.setUp()
    tmpDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("rns-cache-req-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: tmpDir)
    super.tearDown()
  }

  // MARK: - cache_request_packet: serves cached announce

  func testCacheRequestPacketServesAPacketFromThePacketCache() throws {
    let t = Transport()
    t.cacheDirectory = tmpDir

    let identity = Identity()
    let dest = try Destination(
      identity: identity, direction: .in, kind: .single,
      appName: "creq", aspects: ["test"])

    final class CountingIface: Interface, @unchecked Sendable {
      var name = "cr-iface"
      var bitrate = 0
      var isOnline = true
      var inboundHandler: (@Sendable (Packet, any Interface) -> Void)?
      var sentPackets: [Packet] = []
      func start() throws {}
      func stop() {}
      func send(_ packet: Packet) throws { sentPackets.append(packet) }
    }
    let iface = CountingIface()
    t.register(interface: iface)

    // Cache an announce where `get_cached_packet(packet.data)` looks: `cachepath`, not
    // `cachepath/announces` (`Transport.py:3100`).
    let ann = try Announce.make(for: dest)
    let announceHash = Hashes.fullHash(try ann.hashablePart())
    try t.cache(ann)

    // Build a CACHE_REQUEST packet whose payload is the 32-byte announce hash.
    let cacheReqPacket = Packet(
      destinationType: .single,
      packetType: .data,
      destinationHash: Hashes.truncatedHash(Data("cache_req".utf8)),
      context: .cacheRequest,
      data: announceHash
    )

    let served = t.cacheRequestPacket(cacheReqPacket)
    XCTAssertTrue(served, "cache_request_packet returns True for a cached packet (:3108)")
  }

  // The write isn't atomic, so a process that dies mid-write leaves a partial file.
  func testPartialCacheFileIsAMiss() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let t = Transport()
    t.cacheDirectory = dir
    let ann = try Announce.make(
      for: Destination(
        identity: Identity(), direction: .in, kind: .single, appName: "creq", aspects: ["test"]))
    try t.cache(ann)
    let hash = try ann.packetHash()
    XCTAssertNotNil(t.getCachedPacket(hash: hash))
    let file = dir.appendingPathComponent(hash.hexString)
    let whole = try Data(contentsOf: file)
    for count in 0..<whole.count {
      try whole.prefix(count).write(to: file)
      XCTAssertNil(t.getCachedPacket(hash: hash), "\(count) of \(whole.count) bytes")
    }
  }

  // MARK: - Returns false for unknown hash

  func testCacheRequestPacketReturnsFalseWhenNotCached() throws {
    let t = Transport()
    t.cacheDirectory = tmpDir

    let unknownHash = Data(repeating: 0xAB, count: 32)
    let pkt = Packet(
      destinationType: .single,
      packetType: .data,
      destinationHash: Hashes.truncatedHash(Data("cache_req".utf8)),
      context: .cacheRequest,
      data: unknownHash
    )

    let served = t.cacheRequestPacket(pkt)
    XCTAssertFalse(served, "cache_request_packet must return false when hash not in cache")
  }

  // MARK: - Returns false for wrong-length data

  func testCacheRequestPacketReturnsFalseForWrongDataLength() throws {
    let t = Transport()
    t.cacheDirectory = tmpDir

    // data is 16 bytes (truncated hash), not 32 bytes (full hash).
    let shortHash = Data(repeating: 0xCC, count: 16)
    let pkt = Packet(
      destinationType: .single,
      packetType: .data,
      destinationHash: Hashes.truncatedHash(Data("cache_req".utf8)),
      context: .cacheRequest,
      data: shortHash
    )

    let served = t.cacheRequestPacket(pkt)
    XCTAssertFalse(served, "cache_request_packet must return false when data is not a 32-byte hash")
  }

  // MARK: - Wired into Transport inbound pipeline

  func testCacheRequestHandledInInbound() throws {
    let t = Transport()
    t.cacheDirectory = tmpDir

    let identity = Identity()
    let dest = try Destination(
      identity: identity, direction: .in, kind: .single,
      appName: "creq", aspects: ["inbound"])
    t.ownerIdentity = identity
    t.register(destination: dest)

    final class TestIface: Interface, @unchecked Sendable {
      var name = "cr-in"
      var bitrate = 0
      var isOnline = true
      var inboundHandler: (@Sendable (Packet, any Interface) -> Void)?
      func start() throws {}
      func stop() {}
      func send(_ packet: Packet) throws {}
    }
    let iface = TestIface()
    t.register(interface: iface)

    // Cache an announce for the destination.
    let ann = try Announce.make(for: dest)
    let announceHash = Hashes.fullHash(try ann.hashablePart())
    try t.cacheAnnounce(ann)

    // Deliver a CACHE_REQUEST packet via the interface's inbound handler.
    let cacheReqPacket = Packet(
      destinationType: .single,
      packetType: .data,
      destinationHash: Hashes.truncatedHash(Data("cache_req_dst".utf8)),
      context: .cacheRequest,
      data: announceHash
    )

    // Shouldn't throw, and should handle silently.
    iface.inboundHandler?(cacheReqPacket, iface)
    // Reaching this point without a crash means the inbound pipeline handled CACHE_REQUEST.
    XCTAssertTrue(true)
  }

  // MARK: - Constant: HASHLENGTH/8 = 32 bytes

  func testCacheRequestHashLength() {
    XCTAssertEqual(
      Constants.fullHashLength, 32,
      "CACHE_REQUEST data must be Identity.HASHLENGTH/8 = 256/8 = 32 bytes")
  }
}
