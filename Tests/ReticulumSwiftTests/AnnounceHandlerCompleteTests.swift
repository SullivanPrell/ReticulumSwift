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

/// Comprehensive tests for AnnounceHandler protocol dispatch.
final class AnnounceHandlerCompleteTests: XCTestCase {

  final class LoopbackInterface: Interface, @unchecked Sendable {
    var name: String
    var bitrate: Int = 0
    var isOnline: Bool = true
    weak var paired: LoopbackInterface?
    var inboundHandler: (@Sendable (Packet, any Interface) -> Void)?
    init(name: String) { self.name = name }
    func start() throws { isOnline = true }
    func stop() { isOnline = false }
    func send(_ packet: Packet) throws {
      let raw = try packet.pack()
      let copy = try Packet.unpack(raw)
      paired?.inboundHandler?(copy, paired!)
    }
  }

  final class RecordingHandler: AnnounceHandler {
    var aspectFilter: String?
    var receivePathResponses: Bool = false
    var received:
      [(destinationHash: Data, identity: Identity, appData: Data?, isPathResponse: Bool)] = []

    func receivedAnnounce(
      destinationHash: Data, identity: Identity, appData: Data?,
      announcePacketHash: Data, isPathResponse: Bool
    ) {
      received.append((destinationHash, identity, appData, isPathResponse))
    }
  }

  final class ShortHandler: AnnounceHandler {
    let aspectFilter: String? = nil
    var received: [Data] = []

    func receivedAnnounce(destinationHash: Data, identity: Identity, appData: Data?) {
      received.append(destinationHash)
    }
  }

  final class PathResponseHandler: AnnounceHandler {
    let aspectFilter: String? = nil
    var received: [Data] = []

    func receivedAnnounce(
      destinationHash: Data, identity: Identity, appData: Data?, isPathResponse: Bool
    ) {
      received.append(destinationHash)
    }
  }

  // MARK: - Short callbacks

  /// Python calls a handler with as many arguments as its callback takes (`Transport.py:3434`).
  func testHandlerImplementingAShortCallbackReceivesAnnounces() throws {
    let (tA, tB, _, _) = makeTransports()
    let short = ShortHandler()
    let pathResponse = PathResponseHandler()
    tA.register(announceHandler: short)
    tA.register(announceHandler: pathResponse)
    let destination = try Destination(
      identity: Identity(), direction: .in, kind: .single, appName: "app", aspects: [])

    try tB.announce(destination: destination)

    XCTAssertEqual(short.received, [destination.hash])
    XCTAssertEqual(pathResponse.received, [destination.hash])
  }

  // MARK: - Filter by aspect

  func testHandlerWithNilFilterReceivesAllAnnounces() throws {
    let (tA, tB, _, _) = makeTransports()
    let handler = RecordingHandler()
    handler.aspectFilter = nil
    tA.register(announceHandler: handler)

    let bId = Identity()
    let bDest1 = try Destination(
      identity: bId, direction: .in, kind: .single,
      appName: "app1", aspects: [])
    let bDest2 = try Destination(
      identity: bId, direction: .in, kind: .single,
      appName: "app2", aspects: [])

    try tB.announce(destination: bDest1)
    try tB.announce(destination: bDest2)

    XCTAssertEqual(handler.received.count, 2, "nil filter should receive all announces")
    _ = (tA, tB)
  }

  func testHandlerWithAspectFilterOnlyReceivesMatching() throws {
    let (tA, tB, _, _) = makeTransports()
    let handler = RecordingHandler()
    handler.aspectFilter = "lxmf.delivery"
    tA.register(announceHandler: handler)

    let bId = Identity()
    let lxmfDest = try Destination(
      identity: bId, direction: .in, kind: .single,
      appName: "lxmf", aspects: ["delivery"])
    let otherDest = try Destination(
      identity: bId, direction: .in, kind: .single,
      appName: "other", aspects: ["service"])

    try tB.announce(destination: lxmfDest)
    try tB.announce(destination: otherDest)

    XCTAssertEqual(handler.received.count, 1, "filter should only pass matching destination")
    XCTAssertEqual(handler.received.first?.destinationHash, lxmfDest.hash)
    _ = (tA, tB)
  }

  // MARK: - receive_path_responses

  func testPathResponsesBlockedByDefault() throws {
    let (tA, tB, aIface, _) = makeTransports()
    let handler = RecordingHandler()
    handler.aspectFilter = nil
    handler.receivePathResponses = false
    tA.register(announceHandler: handler)

    let bId = Identity()
    let bDest = try Destination(
      identity: bId, direction: .in, kind: .single,
      appName: "test", aspects: [])

    // Inject a path-response announce directly on A's interface
    var packet = try Announce.make(for: bDest)
    packet = Packet(
      headerType: packet.headerType, contextFlag: packet.contextFlag,
      transportType: packet.transportType, destinationType: packet.destinationType,
      packetType: packet.packetType, hops: packet.hops,
      destinationHash: packet.destinationHash,
      context: .pathResponse, data: packet.data)

    aIface.inboundHandler?(packet, aIface)

    XCTAssertEqual(handler.received.count, 0, "path responses should be blocked by default")
    _ = (tA, tB)
  }

  func testPathResponsesAllowedWhenOptedIn() throws {
    let (tA, tB, aIface, _) = makeTransports()
    let handler = RecordingHandler()
    handler.aspectFilter = nil
    handler.receivePathResponses = true
    tA.register(announceHandler: handler)

    let bId = Identity()
    let bDest = try Destination(
      identity: bId, direction: .in, kind: .single,
      appName: "test", aspects: ["pr"])

    // Inject a path-response announce directly
    var packet = try Announce.make(for: bDest)
    packet = Packet(
      headerType: packet.headerType, contextFlag: packet.contextFlag,
      transportType: packet.transportType, destinationType: packet.destinationType,
      packetType: packet.packetType, hops: packet.hops,
      destinationHash: packet.destinationHash,
      context: .pathResponse, data: packet.data)

    aIface.inboundHandler?(packet, aIface)

    XCTAssertEqual(handler.received.count, 1, "opted-in handler should receive path responses")
    XCTAssertTrue(handler.received.first?.isPathResponse ?? false)
    _ = (tA, tB)
  }

  // MARK: - Deregister

  func testDeregisterStopsDispatching() throws {
    let (tA, tB, _, _) = makeTransports()
    let handler = RecordingHandler()
    tA.register(announceHandler: handler)
    tA.deregister(announceHandler: handler)

    let bId = Identity()
    let bDest = try Destination(
      identity: bId, direction: .in, kind: .single,
      appName: "test", aspects: ["dereg"])
    try tB.announce(destination: bDest)

    XCTAssertEqual(handler.received.count, 0, "deregistered handler should not receive")
    _ = (tA, tB)
  }

  // MARK: - Helpers

  struct Transports {
    let a: Transport
    let b: Transport
    let aIface: LoopbackInterface
    let bIface: LoopbackInterface
  }

  private func makeTransports() -> (Transport, Transport, LoopbackInterface, LoopbackInterface) {
    let a = Transport.unstamped()
    let b = Transport.unstamped()
    let aI = LoopbackInterface(name: "A")
    let bI = LoopbackInterface(name: "B")
    aI.paired = bI
    bI.paired = aI
    a.register(interface: aI)
    b.register(interface: bI)
    return (a, b, aI, bI)
  }

  // MARK: - Only an accepted announce reaches the handlers

  /// Only an announce the path table accepts reaches the handlers.
  ///
  /// Python calls them inside `if should_add:` (RNS 1.6.0 `Transport.py:2579`, `:2758`).
  /// An unheard announce emitted before the path's newest one fails the ladder (`:2551-2558`),
  /// so the handlers don't hear it.
  func testAnnounceThePathTableRejectsSkipsHandlers() throws {
    let t = Transport.unstamped()
    let iface = LoopbackInterface(name: "in")
    t.register(interface: iface)
    let handler = RecordingHandler()
    t.register(announceHandler: handler)
    let dest = try Destination(
      identity: Identity(), direction: .in, kind: .single, appName: "gate", aspects: ["older"])
    let now = Date().timeIntervalSince1970

    let newer = try Packet.unpack(try Announce.make(for: dest, timestamp: now).pack())
    iface.inboundHandler?(newer, iface)
    let path = try XCTUnwrap(t.paths[dest.hash])
    let older = try Packet.unpack(try Announce.make(for: dest, timestamp: now - 100).pack())
    iface.inboundHandler?(older, iface)

    XCTAssertEqual(handler.received.count, 1, "the older announce isn't dispatched")
    XCTAssertEqual(t.paths[dest.hash]?.randomBlobs, path.randomBlobs, "nor accepted")
  }
}
