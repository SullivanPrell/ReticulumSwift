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

/// The public filter and the production recorder must agree on the key.
///
/// Python keys `packet_filter` on `packet.packet_hash`, the full 32-byte hash (`Transport.py:1417`,
/// `Packet.py:342-344`), and every insertion stores the same (`Transport.py:1344`, `:1545`,
/// `:1733`, `:2314`).
///
/// Every "seen" state below comes from the production recording path, and no test computes a
/// hashlist key itself.
final class PacketFilterTests: XCTestCase {

  private func makeDataPacket(fill: UInt8 = 0x01) -> Packet {
    Packet(
      destinationType: .single,
      packetType: .data,
      destinationHash: Data(repeating: fill, count: 16),
      context: .none,
      data: Data(repeating: 0xFF, count: 4)
    )
  }

  private func makeAnnouncePacket() -> Packet {
    Packet(
      destinationType: .single,
      packetType: .announce,
      destinationHash: Data(repeating: 0x02, count: 16),
      context: .none,
      data: Data(repeating: 0xAA, count: 4)
    )
  }

  func testPacketFilterTrueForUnseen() {
    let transport = Transport()
    XCTAssertTrue(transport.packetFilter(makeDataPacket()))
  }

  func testPacketFilterFalseForAPacketTheStackRecorded() {
    let transport = Transport()
    let packet = makeDataPacket()
    XCTAssertTrue(
      transport.filterAndRecord(packet: packet),
      "first sight must record and pass")
    XCTAssertFalse(
      transport.packetFilter(packet),
      """
      the public filter missed a packet the production path recorded — it is \
      keying on a different hash width than the hashlist stores (Python \
      keys packet_filter on the full packet_hash, Transport.py:1417)
      """)
  }

  func testPacketFilterPassesASeenSingleAnnounce() {
    let transport = Transport()
    let announce = makeAnnouncePacket()
    _ = transport.filterAndRecord(packet: announce)
    _ = transport.filterAndRecord(packet: announce)
    XCTAssertTrue(
      transport.packetFilter(announce),
      "a SINGLE announce passes even when seen, so path tables can update "
        + "via multiple routes (Python parity)")
  }

  func testPacketFilterTrueForADifferentPacket() {
    let transport = Transport()
    _ = transport.filterAndRecord(packet: makeDataPacket(fill: 0x01))
    XCTAssertTrue(transport.packetFilter(makeDataPacket(fill: 0x03)))
  }
}
