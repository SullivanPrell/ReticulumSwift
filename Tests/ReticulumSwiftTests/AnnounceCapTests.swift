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

/// Tests verifying announce bandwidth cap behavior.
///
/// Python: Transport uses ANNOUNCE_CAP = 2% of interface bandwidth for announces.
final class AnnounceCapTests: XCTestCase {

  // MARK: - AnnounceQueue cap behavior

  func testFastInterfaceTransmitsImmediately() {
    let queue = AnnounceQueue()
    let highBitrate = 1_000_000  // 1 Mbps
    let now = 0.0

    let packet = makeAnnounce(hops: 0, dest: 0xAA)
    let result = queue.shouldTransmit(
      packet: packet, now: now, bitrate: highBitrate, announceCap: AnnounceQueue.announceCap,
      emitted: 0)
    XCTAssertTrue(result, "high-bitrate interface should transmit immediately")
    XCTAssertTrue(queue.isEmpty, "queue should be empty after immediate transmit")
  }

  func testSecondAnnounceQueued_WhenBandwidthUsed() {
    let queue = AnnounceQueue()
    let bitrate = 9600  // 9600 bps (low rate)
    let now = 0.0

    let p1 = makeAnnounce(hops: 0, dest: 0xAA)
    let p2 = makeAnnounce(hops: 0, dest: 0xBB)

    let r1 = queue.shouldTransmit(
      packet: p1, now: now, bitrate: bitrate, announceCap: AnnounceQueue.announceCap, emitted: 0)
    let r2 = queue.shouldTransmit(
      packet: p2, now: now, bitrate: bitrate, announceCap: AnnounceQueue.announceCap, emitted: 0)

    XCTAssertTrue(r1, "first packet should transmit immediately")
    XCTAssertFalse(r2, "second packet should be queued when bandwidth used")
    XCTAssertEqual(queue.count, 1)
  }

  func testAnnouncesTransmitAfterBandwidthWindow() {
    let queue = AnnounceQueue()
    let bitrate = 9600
    let now = 0.0

    let p1 = makeAnnounce(hops: 0, dest: 0xAA)
    let p2 = makeAnnounce(hops: 0, dest: 0xBB)

    _ = queue.shouldTransmit(
      packet: p1, now: now, bitrate: bitrate, announceCap: AnnounceQueue.announceCap, emitted: 0)
    _ = queue.shouldTransmit(
      packet: p2, now: now, bitrate: bitrate, announceCap: AnnounceQueue.announceCap, emitted: 0)

    // After sufficient time, drain should release queued packet.
    let drained = queue.drain(
      now: now + 1000, bitrate: bitrate, announceCap: AnnounceQueue.announceCap)
    XCTAssertGreaterThan(drained.count, 0, "queued announce should drain after window")
  }

  // MARK: - Bandwidth cap formula verification

  func testAnnounceCap2Percent() {
    // The cap is 2% of interface bandwidth for announces
    XCTAssertEqual(AnnounceQueue.announceCap, 0.02, accuracy: 0.001)
    XCTAssertEqual(Transport.announceCap, 2)  // in percent
  }

  // MARK: - Rate window

  /// Python adds no random delay on either path (`Transport.py:1827-1830`, `Interface.py:480-484`).
  func testAllowedAtIsExactlyOneWindowAhead() {
    let queue = AnnounceQueue()
    let bitrate = 9600
    let now = 1000.0
    let first = makeAnnounce(hops: 0, dest: 0xCC)
    let window = Double(first.rawByteCount) * 8.0 / Double(bitrate) / AnnounceQueue.announceCap

    _ = queue.shouldTransmit(
      packet: first, now: now, bitrate: bitrate, announceCap: AnnounceQueue.announceCap, emitted: 0)
    XCTAssertEqual(queue.allowedAt, now + window, accuracy: 0.001)

    _ = queue.shouldTransmit(
      packet: makeAnnounce(hops: 0, dest: 0xDD), now: now, bitrate: bitrate,
      announceCap: AnnounceQueue.announceCap, emitted: 0)
    let later = now + 100
    XCTAssertEqual(
      queue.drain(now: later, bitrate: bitrate, announceCap: AnnounceQueue.announceCap).count, 1)
    XCTAssertEqual(queue.allowedAt, later + window, accuracy: 0.001)
  }

  // MARK: - Queue limits

  /// Python: `MAX_QUEUED_ANNOUNCES = 4096` (`Reticulum.py:112`, `Transport.py:1834`).
  func testQueueTakes4096AnnouncesAndRefusesTheNext() {
    let queue = AnnounceQueue()
    // The first announce transmits, and the rest queue behind its window.
    for dest in 0...UInt16(4096) {
      _ = queue.shouldTransmit(
        packet: makeAnnounce(hops: 0, dest: dest), now: 0, bitrate: 9600,
        announceCap: AnnounceQueue.announceCap, emitted: 0)
    }
    XCTAssertEqual(queue.count, 4096)

    _ = queue.shouldTransmit(
      packet: makeAnnounce(hops: 0, dest: 4097), now: 0, bitrate: 9600,
      announceCap: AnnounceQueue.announceCap, emitted: 0)
    XCTAssertEqual(queue.count, 4096)
  }

  /// Python: `QUEUED_ANNOUNCE_LIFE = 60*60*3` (`Reticulum.py:113`, `Interface.py:464-472`).
  func testDrainDropsAnnouncesQueuedOverThreeHoursAgo() {
    let queue = AnnounceQueue()
    let life = 3.0 * 60 * 60
    func offer(_ dest: UInt16, at time: TimeInterval) {
      _ = queue.shouldTransmit(
        packet: makeAnnounce(hops: 0, dest: dest), now: time, bitrate: 9600,
        announceCap: AnnounceQueue.announceCap, emitted: 0)
    }
    offer(1, at: 0)  // Transmits and opens the window.
    offer(2, at: 0)
    offer(3, at: 60)
    XCTAssertEqual(queue.count, 2)

    let sent = queue.drain(now: life + 1, bitrate: 9600, announceCap: AnnounceQueue.announceCap)
    XCTAssertEqual(sent.map(\.destinationHash), [makeAnnounce(hops: 0, dest: 3).destinationHash])
    XCTAssertTrue(queue.isEmpty)

    offer(2, at: life + 1)
    XCTAssertEqual(queue.count, 1, "an expired destination can queue again")
  }

  /// Python drops an entry only when `now > time + QUEUED_ANNOUNCE_LIFE` (`Interface.py:467`).
  func testDrainKeepsAnAnnounceQueuedExactlyThreeHoursAgo() {
    let queue = AnnounceQueue()
    for dest in 1...UInt16(2) {
      _ = queue.shouldTransmit(
        packet: makeAnnounce(hops: 0, dest: dest), now: 0, bitrate: 9600,
        announceCap: AnnounceQueue.announceCap, emitted: 0)
    }
    let sent = queue.drain(
      now: 3 * 60 * 60, bitrate: 9600, announceCap: AnnounceQueue.announceCap)
    XCTAssertEqual(sent.count, 1)
  }

  // MARK: - Helpers

  private func makeAnnounce(hops: UInt8, dest: UInt16) -> Packet {
    Packet(
      headerType: .type1, contextFlag: .unset, transportType: .broadcast,
      destinationType: .single, packetType: .announce, hops: hops,
      destinationHash: Data(
        [UInt8(dest >> 8), UInt8(dest & 0xFF)] + [UInt8](repeating: 0, count: 14)),
      context: .none, data: Data(count: 50)
    )
  }
}
