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

/// An inbound link packet larger than the base MTU (500 B) must be hashed, filtered and counted.
///
/// Links negotiate their MTU upward (a TCP link commonly reaches 8192), so a peer can send large
/// single link packets, such as a NomadNet page. Packet identity and byte accounting don't depend
/// on the transmit MTU: Python's `get_hashable_part()` slices the packed bytes, and only `pack()`
/// enforces `self.MTU`.
final class PacketOversizeMTUTests: XCTestCase {

  /// A link data packet whose wire size exceeds the base MTU (mirrors a large
  /// NomadNet page RESPONSE sent over a link with a negotiated MTU > 500).
  private func oversizeLinkPacket(byte: UInt8 = 0x11) -> Packet {
    // data alone is well over Constants.mtu (500) so the packed packet is oversize.
    Packet(
      destinationType: .link,
      packetType: .data,
      destinationHash: Data(repeating: byte, count: Constants.truncatedHashLength),
      context: .response,
      data: Data(repeating: 0xAB, count: 2000)
    )
  }

  // MARK: - Packet level

  func testPackedBytesReturnsFullOversizePacket() throws {
    let pkt = oversizeLinkPacket()
    let raw = try pkt.packedBytes()
    XCTAssertGreaterThan(
      raw.count, Constants.mtu,
      "packedBytes() must return the full wire bytes even when they exceed the base MTU")
  }

  func testHashablePartDoesNotThrowForOversizePacket() throws {
    let pkt = oversizeLinkPacket()
    XCTAssertNoThrow(try pkt.hashablePart())
    XCTAssertNoThrow(try pkt.packetHash())
    XCTAssertNoThrow(try pkt.truncatedPacketHash())
    XCTAssertEqual(try pkt.truncatedPacketHash().count, Constants.truncatedHashLength)
  }

  func testHashablePartMatchesManualSliceForOversizePacket() throws {
    // Hash is computed over the same bytes packedBytes() produces (type1: drop
    // the 2-byte header prefix, keep the flags-nibble + dest + context + data).
    let pkt = oversizeLinkPacket()
    let raw = try pkt.packedBytes()
    var expected = Data()
    expected.append(raw[raw.startIndex] & 0b0000_1111)
    expected.append(raw.suffix(from: raw.startIndex + 2))
    XCTAssertEqual(try pkt.hashablePart(), expected)
  }

  func testPackStillEnforcesTransmitMTU() {
    // The outbound transmit guard is intentionally preserved: pack() must still
    // reject oversize packets so the base-MTU send path is unchanged.
    let pkt = oversizeLinkPacket()
    XCTAssertThrowsError(try pkt.pack()) { error in
      guard case Packet.PackError.exceedsMTU = error else {
        return XCTFail("expected exceedsMTU, got \(error)")
      }
    }
  }

  // MARK: - Transport inbound dedup

  func testOversizeLinkPacketSurvivesFilterAndRecord() {
    let transport = Transport()
    let pkt = oversizeLinkPacket(byte: 0x22)
    XCTAssertTrue(
      transport.filterAndRecord(packet: pkt),
      "an oversize inbound link packet must pass the dedup filter, not be silently dropped")
  }

  func testOversizeLinkPacketStillDedupsOnReplay() {
    let transport = Transport()
    let pkt = oversizeLinkPacket(byte: 0x33)
    XCTAssertTrue(transport.filterAndRecord(packet: pkt), "first sighting passes")
    XCTAssertFalse(
      transport.filterAndRecord(packet: pkt),
      "a replay of the same oversize packet must still be deduplicated")
  }
}
