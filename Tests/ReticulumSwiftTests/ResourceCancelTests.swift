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

/// Tests for Resource cancel behavior mirroring Python's Resource.cancel().
final class ResourceCancelTests: XCTestCase {

  var aT: Transport!
  var bT: Transport!

  final class LoopbackInterface: Interface, @unchecked Sendable {
    var name: String
    var bitrate: Int = 0
    var isOnline: Bool = true
    weak var paired: LoopbackInterface?
    @Locked var sentAdvertisements = 0
    @Locked var dropsAdvertisements = false
    var inboundHandler: (@Sendable (Packet, any Interface) -> Void)?
    init(name: String) { self.name = name }
    func start() throws { isOnline = true }
    func stop() { isOnline = false }
    func send(_ packet: Packet) throws {
      if packet.context == .resourceAdvertisement {
        $sentAdvertisements.withLock { $0 += 1 }
        if dropsAdvertisements { return }
      }
      let raw = try packet.pack()
      let copy = try Packet.unpack(raw)
      paired?.inboundHandler?(copy, paired!)
    }
  }

  private func establishLink() throws -> (Link, Link) {
    aT = Transport.unenforced()
    bT = Transport.unenforced()
    let bId = Identity()
    let bDest = try Destination(
      identity: bId, direction: .in, kind: .single,
      appName: "test", aspects: ["cancel"])
    bT.ownerIdentity = bId
    bT.register(destination: bDest)
    let aI = LoopbackInterface(name: "A")
    let bI = LoopbackInterface(name: "B")
    aI.paired = bI
    bI.paired = aI
    aT.register(interface: aI)
    bT.register(interface: bI)
    let aE = expectation(description: "a")
    let bE = expectation(description: "b")
    aT.onLinkEstablished = { _ in aE.fulfill() }
    bT.onLinkEstablished = { _ in bE.fulfill() }
    let aLink = try Link.initiate(destination: bDest, transport: aT)
    wait(for: [aE, bE], timeout: 1.0)
    let bLink = try XCTUnwrap(bT.links[aLink.linkID!])
    return (aLink, bLink)
  }

  func testSenderCanCancelResource() throws {
    let (aLink, bLink) = try establishLink()
    let payload = Data(repeating: 0xAA, count: 100)

    let failed = expectation(description: "failed")
    let sender = ResourceTransfer(link: aLink)
    sender.onFailed = { _, _ in failed.fulfill() }

    // Register a receiver that won't immediately complete
    let receiver = ResourceTransfer(link: bLink)
    receiver.bindAsReceiver()

    try sender.send(payload: payload)
    sender.cancel()
    wait(for: [failed], timeout: 1.0)

    XCTAssertTrue(sender.status.isTerminal, "sender should be in terminal state after cancel")
  }

  /// `Resource.py:541-545`: a link carries one outgoing transfer at a time, and the next one is
  /// advertised when it concludes.
  func testATransferWaitsForTheOneBeforeItOnTheLink() throws {
    let (aLink, _) = try establishLink()
    let interface = try XCTUnwrap(aT.interfaces.first as? LoopbackInterface)
    interface.dropsAdvertisements = true  // so a transfer stays advertised
    let transfers = (0..<3).map { _ in ResourceTransfer(link: aLink) }
    for transfer in transfers { try transfer.send(payload: Data(repeating: 0xCC, count: 100)) }

    XCTAssertEqual(interface.sentAdvertisements, 1)
    XCTAssertEqual(transfers.map(\.status), [.advertised, .idle, .idle])

    transfers[1].cancel()  // leaves the queue without being advertised
    transfers[0].cancel()
    let deadline = Date().addingTimeInterval(5)
    while interface.sentAdvertisements < 2, Date() < deadline { usleep(5_000) }

    XCTAssertEqual(transfers[2].status, .advertised)
    XCTAssertEqual(interface.sentAdvertisements, 2)
  }

  /// `Link.py:799-800`: a link that closes fails its transfers, the waiting ones included.
  func testClosingTheLinkFailsItsTransfers() throws {
    let (aLink, _) = try establishLink()
    let interface = try XCTUnwrap(aT.interfaces.first as? LoopbackInterface)
    interface.dropsAdvertisements = true
    let first = ResourceTransfer(link: aLink)
    let waiting = ResourceTransfer(link: aLink)
    try first.send(payload: Data(repeating: 0xDD, count: 100))
    try waiting.send(payload: Data(repeating: 0xDD, count: 100))

    try aLink.teardown()

    XCTAssertTrue(first.status.isTerminal)
    XCTAssertTrue(waiting.status.isTerminal)
  }

  func testCancelSetsFailedStatus() throws {
    let (aLink, _) = try establishLink()
    let payload = Data(repeating: 0xBB, count: 100)
    let sender = ResourceTransfer(link: aLink)
    try sender.send(payload: payload)
    sender.cancel()

    if case .failed = sender.status {
    } else {
      XCTFail("status should be .failed after cancel, got \(sender.status)")
    }
  }
}
