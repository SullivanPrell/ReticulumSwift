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

/// Tests for link establishment rate, destination deregistration, and request
/// handler deregistration, parity with Python Link/Transport/Destination.
final class LinkEstablishmentRateTests: XCTestCase {

  final class Loopback: Interface, @unchecked Sendable {
    var name: String
    var bitrate: Int = 0
    var isOnline: Bool = true
    var hwMtu: Int? = 500  // keeps the request's MTU signalling (`Transport.py:2952`)
    weak var paired: Loopback?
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

  func makeEstablishedLink() throws -> (initiator: Link, responder: Link) {
    let aT = Transport.unenforced()
    let bT = Transport.unenforced()
    let bId = Identity()
    let bDest = try Destination(identity: bId, direction: .in, kind: .single, appName: "test")
    bT.ownerIdentity = bId
    bT.register(destination: bDest)

    let a = Loopback(name: "a")
    let b = Loopback(name: "b")
    a.paired = b
    b.paired = a
    aT.register(interface: a)
    bT.register(interface: b)

    let aE = expectation(description: "a")
    let bE = expectation(description: "b")
    aT.onLinkEstablished = { _ in aE.fulfill() }
    bT.onLinkEstablished = { _ in bE.fulfill() }

    let aLink = try Link.initiate(destination: bDest, transport: aT)
    wait(for: [aE, bE], timeout: 1.0)
    let bLink = try XCTUnwrap(bT.links[aLink.linkID!])
    return (aLink, bLink)
  }

  // MARK: - establishmentRate

  func testEstablishmentRateSetAfterLinkActive() throws {
    let (aLink, _) = try makeEstablishedLink()
    XCTAssertEqual(aLink.status, .active)
    XCTAssertNotNil(aLink.establishmentRate, "establishment rate must be set once link is active")
    XCTAssertGreaterThan(aLink.establishmentRate!, 0)
  }

  /// Python adds `len(packet.raw)` of the link request and the proof on each side
  /// (`Link.py:215`, `:402`, `:460`, `:497`): an 86-byte request (19-byte header, two
  /// 32-byte keys, 3 signalling bytes) and a 118-byte proof (19-byte header, 64-byte
  /// signature, 32-byte key, 3 signalling bytes).
  func testEstablishmentCostIsTheRequestAndProofBytesOnBothSides() throws {
    let (aLink, bLink) = try makeEstablishedLink()
    XCTAssertEqual(aLink.establishmentCost, 86 + 118)
    XCTAssertEqual(bLink.establishmentCost, 86 + 118)
  }

  func testEstablishmentRateEqualsEstablishmentCostDividedByRTT() throws {
    let (aLink, _) = try makeEstablishedLink()
    guard let rate = aLink.establishmentRate, let rtt = aLink.rtt, rtt > 0 else {
      XCTFail("establishment rate and rtt must be set")
      return
    }
    let expected = Double(aLink.establishmentCost) / rtt
    XCTAssertEqual(rate, expected, accuracy: 1e-6)
  }

  // MARK: - Destination.deregisterRequestHandler

  func testDeregisterRequestHandlerRemovesHandler() throws {
    let id = Identity()
    let dest = try Destination(identity: id, direction: .in, kind: .single, appName: "rh")
    dest.registerRequestHandler(path: "/ping", allow: .all) { _, _, _, _, _ in Data("pong".utf8) }

    let key = Hashes.truncatedHash(Data("/ping".utf8))
    XCTAssertNotNil(dest.requestHandlers[key])

    dest.deregisterRequestHandler(path: "/ping")
    XCTAssertNil(dest.requestHandlers[key])
  }

  func testDeregisterRequestHandlerUnknownPathIsNoop() throws {
    let id = Identity()
    let dest = try Destination(identity: id, direction: .in, kind: .single, appName: "rh")
    dest.registerRequestHandler(path: "/ping", allow: .all) { _, _, _, _, _ in nil }

    // Deregistering a non-existent path must not throw or remove other handlers.
    dest.deregisterRequestHandler(path: "/nonexistent")
    let key = Hashes.truncatedHash(Data("/ping".utf8))
    XCTAssertNotNil(dest.requestHandlers[key])
  }

  // MARK: - Transport.deregister(destination:)

  func testDeregisterDestinationRemovesFromTransport() throws {
    let transport = Transport.unenforced()
    let id = Identity()
    let dest = try Destination(identity: id, direction: .in, kind: .single, appName: "dereg")
    transport.register(destination: dest)
    XCTAssertNotNil(transport.registeredDestinations[dest.hash])

    transport.deregister(destination: dest)
    XCTAssertNil(transport.registeredDestinations[dest.hash])
  }

  func testDeregisterDestinationMakesItIgnoreLinkRequests() throws {
    let aT = Transport.unenforced()
    let bT = Transport.unenforced()
    let bId = Identity()
    let bDest = try Destination(identity: bId, direction: .in, kind: .single, appName: "dereg2")
    bT.ownerIdentity = bId
    bT.register(destination: bDest)

    let a = Loopback(name: "a2")
    let b = Loopback(name: "b2")
    a.paired = b
    b.paired = a
    aT.register(interface: a)
    bT.register(interface: b)

    // Deregister before initiating: link shouldn't be answered.
    bT.deregister(destination: bDest)

    let established = expectation(description: "established")
    established.isInverted = true
    bT.onLinkEstablished = { _ in established.fulfill() }

    _ = try Link.initiate(destination: bDest, transport: aT)
    wait(for: [established], timeout: 0.2)
  }
}
