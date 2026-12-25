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

/// Checks the fragment format against ble-reticulum 0.2.3's `BLEFragmentation.py`.
///
/// The vectors are `BLEFragmenter(mtu).fragment_packet(bytes(range(45)))`.
final class BLEFragmentationTests: XCTestCase {
  private let packet = Data(0..<45)
  private let pythonFragments: [Int: [String]] = [
    20: [
      "0100000003000102030405060708090a0b0c0d0e",
      "02000100030f101112131415161718191a1b1c1d",
      "03000200031e1f202122232425262728292a2b2c",
    ],
    185: [
      "0100000001000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f2021222324"
        + "25262728292a2b2c"
    ],
  ]

  private func reassemble(_ fragments: [Data]) -> [Data] {
    var reassembler = BLEReassembler()
    return fragments.compactMap { reassembler.receive($0) }
  }

  func testFragmentsMatchPython() {
    for (capacity, expected) in pythonFragments {
      XCTAssertEqual(
        BLEFragmenter.fragments(of: packet, capacity: capacity).map(\.hexString), expected)
    }
  }

  func testReassemblesPythonFragments() throws {
    for fragments in pythonFragments.values {
      let bytes = try fragments.map { try XCTUnwrap(Data(hex: $0)) }
      XCTAssertEqual(reassemble(bytes), [packet])
    }
  }

  /// Python consumes any 16-byte write as an identity handshake (`BLEInterface.py:1198`).
  func testNoFragmentLooksLikeAHandshake() {
    for capacity in [20, 23, 27, 182, 185, 244, 514] {
      for size in 1...(Constants.mtu + 64) {
        let packet = Data(repeating: 0xA5, count: size)
        let fragments = BLEFragmenter.fragments(of: packet, capacity: capacity)
        XCTAssertFalse(fragments.contains { $0.count == 16 }, "\(size) bytes at \(capacity)")
        XCTAssertLessThanOrEqual(fragments.map(\.count).max() ?? 0, capacity)
        XCTAssertEqual(reassemble(fragments), [packet], "\(size) bytes at \(capacity)")
      }
    }
  }

  func testNewPacketReplacesAnUnfinishedOne() {
    let fragments = BLEFragmenter.fragments(of: packet, capacity: 20)
    XCTAssertEqual(reassemble(Array(fragments.dropLast()) + fragments), [packet])
  }

  func testDropsAPacketWithAMissingFragment() {
    let fragments = BLEFragmenter.fragments(of: packet, capacity: 20)
    XCTAssertEqual(reassemble([fragments[0], fragments[2]]), [])
    XCTAssertEqual(reassemble([fragments[1], fragments[2]]), [])
    XCTAssertEqual(reassemble([fragments[0], fragments[2], fragments[1]]), [])
  }

  func testIgnoresMalformedFragments() {
    let malformed = [
      Data(), Data([0x00]),  // Android's keepalive (`BLEInterface.py:2021`)
      Data([0x01, 0, 0, 0]),  // short header
      Data([0x04, 0, 0, 0, 1, 0xAA]),  // unknown type
      Data([0x01, 0, 0, 0, 0, 0xAA]),  // no fragments in total
      Data([0x01, 0, 1, 0, 1, 0xAA]),  // sequence past the total
    ]
    XCTAssertEqual(reassemble(malformed), [])
  }

  /// A peer can claim 65,535 fragments, so the buffer stops at the longest packet.
  func testDropsAPacketLongerThanTheMtu() {
    let oversized = Data(repeating: 1, count: Constants.mtu + 65)
    XCTAssertEqual(reassemble(BLEFragmenter.fragments(of: oversized, capacity: 185)), [])
  }
}
