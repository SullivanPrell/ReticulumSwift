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

/// When a running transport sends the announces that an interface's cap held back.
///
/// Python gives each queue a timer for the time left in its window, and another after each send
/// (`Transport.py:1864-1867`, `Interface.py:492-494`).
final class AnnounceQueueDrainTests: XCTestCase {

  private final class RelayInterface: Interface, @unchecked Sendable {
    let name: String
    var bitrate = 200_000
    @Locked var isOnline = true
    var inboundHandler: (@Sendable (Packet, any Interface) -> Void)?
    @Locked var sent: [(size: Int, at: Date)] = []
    init(name: String) { self.name = name }
    func start() throws {}
    func stop() {}
    func send(_ packet: Packet) throws {
      guard packet.packetType == .announce else { return }
      _sent.withLock { $0.append((packet.rawByteCount, Date())) }
    }
  }

  private var hub: Transport!
  private var input: RelayInterface!
  private var output: RelayInterface!

  override func setUpWithError() throws {
    hub = Transport.unenforced()
    hub.transportEnabled = true
    hub.usesInboundQueue = false
    input = RelayInterface(name: "in")
    output = RelayInterface(name: "out")
    hub.register(interface: input)
    hub.register(interface: output)
    // A new interface holds a burst of announces, which would hide the queue.
    input.ingressControl = false
    try hub.start()
  }

  override func tearDown() {
    hub.stop()
  }

  /// Offers `count` announces at once.
  ///
  /// The first leaves, and the rest queue on `output`.
  private func offerAnnounces(_ count: Int) throws {
    let announces = try (0..<count).map { index in
      try Announce.make(
        for: Destination(
          identity: Identity(), direction: .in, kind: .single, appName: "drain",
          aspects: ["\(index)"]))
    }
    for announce in announces { input.inboundHandler?(announce, input) }
    XCTAssertEqual(output.sent.count, 1)
    XCTAssertEqual(hub.announceQueueCount(for: output), count - 1)
  }

  private func waitForSends(_ count: Int, within timeout: TimeInterval) {
    let deadline = Date().addingTimeInterval(timeout)
    while output.sent.count < count && Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
  }

  /// The first jobs pass comes `Transport.jobInterval` after the start, past this deadline.
  func testQueuedAnnouncesLeaveOneWindowApart() throws {
    try offerAnnounces(4)
    waitForSends(4, within: Transport.jobInterval - 1)

    let sent = output.sent
    XCTAssertEqual(sent.count, 4)
    let first = try XCTUnwrap(sent.first)
    let last = try XCTUnwrap(sent.last)
    let window = Double(first.size) * 8 / Double(output.bitrate) / output.announceCap
    XCTAssertGreaterThan(last.at.timeIntervalSince(first.at), window * 3 * 0.95)
  }

  /// Python's timer finds an empty queue after `drop_announce_queues` (`Transport.py:4437`).
  func testDroppedAnnouncesNeverLeave() throws {
    try offerAnnounces(3)
    hub.dropAnnounceQueues()
    Thread.sleep(forTimeInterval: 1)
    XCTAssertEqual(output.sent.count, 1)
  }

  func testAStoppedTransportSendsNoQueuedAnnounce() throws {
    try offerAnnounces(3)
    hub.stop()
    Thread.sleep(forTimeInterval: 1)
    XCTAssertEqual(output.sent.count, 1)
  }

  /// A window that opens while the interface is down leaves the queue to the next jobs pass.
  func testAnInterfaceThatComesBackDrainsItsQueue() throws {
    try offerAnnounces(4)
    output.isOnline = false
    Thread.sleep(forTimeInterval: 0.5)
    XCTAssertEqual(output.sent.count, 1)

    output.isOnline = true
    hub.runJobs()
    waitForSends(4, within: 2)
    XCTAssertEqual(output.sent.count, 4)
  }

  /// A timer for each queued announce would leave thousands of them on a full queue.
  func testAQueueHasOneTimerAtATime() throws {
    let queue = AnnounceQueue()
    XCTAssertNil(queue.claimDrainTimer(now: 0))
    for index in 0..<2 {
      let announce = try Announce.make(
        for: Destination(
          identity: Identity(), direction: .in, kind: .single, appName: "drain",
          aspects: ["\(index)"]))
      queue.shouldTransmit(packet: announce, now: 0, bitrate: 1000, announceCap: 0.02, emitted: 0)
    }
    XCTAssertEqual(queue.claimDrainTimer(now: 0), queue.allowedAt)
    XCTAssertNil(queue.claimDrainTimer(now: 0))
    queue.releaseDrainTimer()
    XCTAssertEqual(queue.claimDrainTimer(now: 0), queue.allowedAt)
  }

  /// The RPC server drops the queues while other threads relay announces.
  func testDroppingQueuesWhileOthersAreAdded() {
    let transport = Transport.unenforced()
    let fake = TCPClientInterface(name: "if1", host: "127.0.0.1", port: 1)
    transport.register(interface: fake)
    DispatchQueue.concurrentPerform(iterations: 2000) { index in
      if index.isMultiple(of: 2) {
        transport.dropAnnounceQueues()
      } else {
        transport.testInjectAnnounceQueue(for: fake)
      }
    }
    transport.dropAnnounceQueues()
    XCTAssertFalse(transport.hasAnnounceQueue(for: "if1"))
  }
}
