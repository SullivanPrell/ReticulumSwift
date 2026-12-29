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

/// A path request forwarded for another node shares the outgoing interface's announce cap
/// (`Transport.py:3944-3957`).
final class ForwardedPathRequestCapTests: XCTestCase {

  private final class RelayInterface: Interface, @unchecked Sendable {
    let name: String
    /// Slow enough that the window a packet closes outlasts the test.
    var bitrate = 1000
    var isOnline = true
    var inboundHandler: (@Sendable (Packet, any Interface) -> Void)?
    var sent: [Packet] = []
    init(name: String) { self.name = name }
    func start() throws {}
    func stop() {}
    func send(_ packet: Packet) throws { sent.append(packet) }

    var sentPathRequests: Int {
      sent.filter { $0.destinationHash == Transport.pathRequestDestinationHash }.count
    }
  }

  private let hub = Transport.unstamped()
  private let input = RelayInterface(name: "in")
  private let output = RelayInterface(name: "out")

  override func setUp() {
    hub.transportEnabled = true
    input.recursivePrs = true
    // A new interface holds a burst of announces, which would hide the queue.
    input.ingressControl = false
    hub.register(interface: input)
    hub.register(interface: output)
  }

  private func hash(_ byte: UInt8) -> Data { Data(repeating: byte, count: 16) }

  private func receivePathRequest(for target: Data) {
    let request = Packet(
      destinationType: .plain, packetType: .data,
      destinationHash: Transport.pathRequestDestinationHash,
      data: target + hash(0xEE) + target)
    input.inboundHandler?(request, input)
  }

  private func announce(_ aspect: String) throws -> Packet {
    try Announce.make(
      for: Destination(
        identity: Identity(), direction: .in, kind: .single, appName: "cap", aspects: [aspect]))
  }

  func testAForwardedRequestClosesTheWindow() throws {
    receivePathRequest(for: hash(1))
    XCTAssertEqual(output.sentPathRequests, 1)

    receivePathRequest(for: hash(2))
    XCTAssertEqual(output.sentPathRequests, 1)

    input.inboundHandler?(try announce("late"), input)
    XCTAssertEqual(hub.announceQueueCount(for: output), 1)
  }

  func testAnAnnounceHoldsBackForwardedRequests() throws {
    input.inboundHandler?(try announce("first"), input)
    XCTAssertEqual(output.sent.map(\.packetType), [.announce])

    receivePathRequest(for: hash(1))
    XCTAssertEqual(output.sentPathRequests, 0)
    XCTAssertNil(hub.pathRequestTimestamp(for: hash(1)))
  }

  /// A queued announce goes first, even when the window is open.
  func testAQueuedAnnounceHoldsBackForwardedRequests() throws {
    let queue = AnnounceQueue()
    for aspect in ["sent", "queued"] {
      queue.shouldTransmit(
        packet: try announce(aspect), now: 0, bitrate: 1000, announceCap: 0.02, emitted: 0)
    }
    func claim(at now: TimeInterval) -> Bool {
      queue.claimWindow(size: 67, now: now, bitrate: 1000, announceCap: 0.02)
    }
    let later = queue.allowedAt + 1
    XCTAssertFalse(claim(at: later))

    XCTAssertEqual(queue.drain(now: later, bitrate: 1000, announceCap: 0.02).count, 1)
    XCTAssertFalse(claim(at: later))
    XCTAssertTrue(claim(at: queue.allowedAt))
  }

  /// Python applies the cap only to a `recursive` request.
  func testTheNodesOwnRequestIgnoresTheWindow() throws {
    receivePathRequest(for: hash(1))
    try hub.requestPath(for: hash(2), onInterface: output)
    XCTAssertEqual(output.sentPathRequests, 2)
  }
}
