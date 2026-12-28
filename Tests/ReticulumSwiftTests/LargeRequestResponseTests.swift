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

/// A request response larger than the link MDU must arrive.
///
/// A response that exceeds the MDU travels as a Resource (`Link.py:848-852`), which is how NomadNet
/// serves a large page. `handleRequest` sends it with `try?`, so a failure there looks like a
/// request that's logged and never answered.
final class LargeRequestResponseTests: XCTestCase {

  private final class LoopbackPairInterface: Interface, @unchecked Sendable {
    var name: String
    var bitrate: Int = 1_000_000
    var isOnline: Bool = true
    weak var paired: LoopbackPairInterface?
    var inboundHandler: (@Sendable (Packet, any Interface) -> Void)?
    init(name: String) { self.name = name }
    func start() throws { isOnline = true }
    func stop() { isOnline = false }
    func send(_ packet: Packet) throws {
      // `pack()`, because every real interface uses it. `packedBytes()` skips the MTU check, so the
      // stub would accept packets that no shipped interface can send.
      let raw = try packet.pack()
      let copy = try Packet.unpack(raw)
      paired?.inboundHandler?(copy, paired!)
    }
  }

  /// Returns deterministic bytes that the compressor can't shrink, so compression can't defeat a
  /// size assertion.
  private func incompressible(_ count: Int) -> Data {
    var out = Data()
    var block = Data("bugs-033".utf8)
    while out.count < count {
      block = Hashes.fullHash(block)
      out.append(block)
    }
    return out.prefix(count)
  }

  private func establishedPair(aspect: String) throws -> (Link, Destination, Transport, Transport) {
    let aT = Transport.unenforced()
    let bT = Transport.unenforced()
    let bID = Identity()
    let bDest = try Destination(
      identity: bID, direction: .in, kind: .single,
      appName: "test", aspects: [aspect])
    bT.ownerIdentity = bID
    bT.register(destination: bDest)

    let aI = LoopbackPairInterface(name: "A")
    let bI = LoopbackPairInterface(name: "B")
    aI.paired = bI
    bI.paired = aI
    aT.register(interface: aI)
    bT.register(interface: bI)

    // Wait for BOTH sides: the responder must have its Link before a request arrives,
    // or the request lands on a half-built session and no response is ever produced.
    let aUp = expectation(description: "initiator link established")
    let bUp = expectation(description: "responder link established")
    aT.onLinkEstablished = { _ in aUp.fulfill() }
    bT.onLinkEstablished = { _ in bUp.fulfill() }
    let link = try Link.initiate(destination: bDest, transport: aT)
    wait(for: [aUp, bUp], timeout: 2.0)
    XCTAssertEqual(link.status, .active)
    return (link, bDest, aT, bT)
  }

  /// The direct analogue of fetching a NomadNet page bigger than one part.
  func testAResponseLargerThanTheMDUIsDelivered() throws {
    // Both transports must stay alive for the whole test: `Link.transport` is a weak
    // reference, so discarding them here makes every send throw `invalidState`.
    let (link, bDest, aT, bT) = try establishedPair(aspect: "large-response")
    defer { withExtendedLifetime((aT, bT)) {} }

    // Comfortably over the base MDU, and over one resource part, so the response has to
    // travel as a multi-part resource.
    let page = incompressible(64 * 1024)
    // `allow: .all`: the default is `.none`, which refuses every request.
    bDest.registerRequestHandler(path: "/page/large.mu", allow: .all) { _, _, _, _, _ in page }

    let got = expectation(description: "response received")
    let received = Locked<Data?>(wrappedValue: nil)
    let receipt = try link.request(
      path: "/page/large.mu", data: nil,
      responseCallback: { response, _ in
        received.wrappedValue = response
        got.fulfill()
      })
    _ = receipt

    wait(for: [got], timeout: 20.0)
    XCTAssertEqual(
      received.wrappedValue?.count, page.count,
      "the response arrived truncated or empty")
    XCTAssertEqual(
      received.wrappedValue, page,
      "the response arrived but its bytes differ from what was served")
  }

  /// The same over a link whose MTU was raised.
  ///
  /// Resource parts are sized from the negotiated per-link MTU, so the response splits differently:
  /// 5 parts at an 8120-byte sdu instead of about 142 at 464.
  func testAResponseLargerThanTheMDUIsDeliveredOverAnUpgradedLink() throws {
    let (link, bDest, aT, bT) = try establishedPair(aspect: "large-response-high-mtu")
    defer { withExtendedLifetime((aT, bT)) {} }

    // Raise the MTU on both ends, because it's a property of the link.
    let responderLink = try XCTUnwrap(bT.links[link.linkID!])
    link.establishedMtu = 8192
    responderLink.establishedMtu = 8192

    let page = incompressible(64 * 1024)
    bDest.registerRequestHandler(path: "/page/large.mu", allow: .all) { _, _, _, _, _ in page }

    let got = expectation(description: "response received")
    let received = Locked<Data?>(wrappedValue: nil)
    _ = try link.request(
      path: "/page/large.mu", data: nil,
      responseCallback: { response, _ in
        received.wrappedValue = response
        got.fulfill()
      })

    wait(for: [got], timeout: 20.0)
    XCTAssertEqual(
      received.wrappedValue?.count, page.count,
      "the response never arrived over an upgraded link, though the same "
        + "response arrives over a base-MTU link")
    XCTAssertEqual(received.wrappedValue, page)
  }

  /// The control: the same path with a response that fits in one packet.
  ///
  /// If this fails too, the problem isn't the size.
  func testASmallResponseIsDelivered() throws {
    let (link, bDest, aT, bT) = try establishedPair(aspect: "small-response")
    defer { withExtendedLifetime((aT, bT)) {} }

    let page = Data("# index\nsmall enough for one packet".utf8)
    bDest.registerRequestHandler(path: "/page/index.mu", allow: .all) { _, _, _, _, _ in page }

    let got = expectation(description: "response received")
    let received = Locked<Data?>(wrappedValue: nil)
    _ = try link.request(
      path: "/page/index.mu", data: nil,
      responseCallback: { response, _ in
        received.wrappedValue = response
        got.fulfill()
      })
    wait(for: [got], timeout: 10.0)
    XCTAssertEqual(received.wrappedValue, page)
  }
}
