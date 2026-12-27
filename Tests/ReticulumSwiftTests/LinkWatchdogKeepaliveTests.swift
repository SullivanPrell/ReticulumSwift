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

/// An idle but healthy link must keep itself alive.
///
/// Python clamps every watchdog sleep to WATCHDOG_MAX_SLEEP = 5 s (RNS/Link.py:776, constant at
/// :108). So after establishment the initiator checks the link at least every 5 s, and sends a
/// keepalive once it has been idle for the RTT-scaled keepalive interval (:749-751, with a 5 s
/// floor at :795-797).
final class LinkWatchdogKeepaliveTests: XCTestCase {

  /// Loopback that delivers each packet asynchronously after `delay`, so
  /// link establishment completes AFTER the watchdog's first 0.1 s tick
  /// (as on any real network) instead of synchronously inside initiate().
  final class DelayedLoopbackInterface: Interface, @unchecked Sendable {
    var name: String
    var bitrate: Int = 0
    var isOnline: Bool = true
    weak var paired: DelayedLoopbackInterface?
    var inboundHandler: (@Sendable (Packet, any Interface) -> Void)?
    let delay: TimeInterval
    init(name: String, delay: TimeInterval) {
      self.name = name
      self.delay = delay
    }
    func start() throws { isOnline = true }
    func stop() { isOnline = false }
    func send(_ packet: Packet) throws {
      let raw = try packet.pack()
      let target = paired
      DispatchQueue.global().asyncAfter(deadline: .now() + delay) {
        guard let copy = try? Packet.unpack(raw), let t = target else { return }
        t.inboundHandler?(copy, t)
      }
    }
  }

  func testInitiatorKeepsIdleLinkAliveWithinStaleWindow() throws {
    let aT = Transport.unenforced()
    let bT = Transport.unenforced()
    let bId = Identity()
    let bDest = try Destination(
      identity: bId, direction: .in, kind: .single,
      appName: "test", aspects: ["watchdog"])
    bT.ownerIdentity = bId
    bT.register(destination: bDest)
    let aI = DelayedLoopbackInterface(name: "A", delay: 0.25)
    let bI = DelayedLoopbackInterface(name: "B", delay: 0.25)
    aI.paired = bI
    bI.paired = aI
    aT.register(interface: aI)
    bT.register(interface: bI)

    let established = expectation(description: "established")
    aT.onLinkEstablished = { _ in established.fulfill() }

    let aLink = try Link.initiate(destination: bDest, transport: aT)
    // A slow first hop puts the establishment deadline far out. The watchdog's next tick must still
    // come within 5 s.
    aLink.establishmentTimeout = 60

    wait(for: [established], timeout: 5.0)
    let bLink = try XCTUnwrap(bT.links[aLink.linkID!])

    // Low-RTT link: keepalive floors at 5 s, stale time at 10 s
    // (RNS/Link.py:795-797). Set both sides so the responder's 0xFE echo
    // rate limit (keepalive interval) matches the initiator's cadence,
    // exactly as both sides measure on a local link.
    aLink.testSetRtt(0.001)
    bLink.testSetRtt(0.001)

    // Idle past the keepalive interval but inside the stale window.
    Thread.sleep(forTimeInterval: 7.5)

    XCTAssertNotNil(
      aLink.lastKeepalive,
      "initiator sent no keepalive within 7.5 s of an idle active link "
        + "(keepalive interval floors at 5 s; the watchdog slept until the "
        + "establishment deadline instead of Python's 5 s WATCHDOG_MAX_SLEEP cap)")
    XCTAssertEqual(
      aLink.status, .active,
      "idle healthy link did not stay active (torn down as stale without "
        + "a keepalive ever being sent)")
  }
}
