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

/// Tests for Identity.validate_announce() static method.
///
/// Mirrors Python's `RNS.Identity.validate_announce(packet)`.
final class IdentityValidateAnnounceTests: XCTestCase {

  func testValidateAnnounceTrueForValidPacket() throws {
    let id = Identity()
    let dest = try Destination(
      identity: id, direction: .in, kind: .single,
      appName: "test", aspects: ["valid"])
    let packet = try Announce.make(for: dest)

    // Python: Identity.validate_announce(packet) → True if valid
    let result =
      (Identity.validateAnnounce(packet, stamps: .unenforced, isBlackholed: { _ in false })
        == .valid)
    XCTAssertTrue(result, "valid announce should pass validation")
  }

  func testValidateAnnounceReturnsFalseForInvalidPacket() throws {
    let id = Identity()
    let dest = try Destination(
      identity: id, direction: .in, kind: .single,
      appName: "test", aspects: ["invalid"])
    var packet = try Announce.make(for: dest)
    // Corrupt the signature
    packet.data[packet.data.index(before: packet.data.endIndex)] ^= 0xFF
    let result =
      (Identity.validateAnnounce(packet, stamps: .unenforced, isBlackholed: { _ in false })
        == .valid)
    XCTAssertFalse(result, "corrupted announce should fail validation")
  }

  func testValidateAnnounceReturnsFalseForNonAnnounce() {
    let packet = Packet(
      destinationType: .single,
      packetType: .data,
      destinationHash: Data(repeating: 0xAA, count: 16),
      data: Data("not an announce".utf8)
    )
    let result =
      (Identity.validateAnnounce(packet, stamps: .unenforced, isBlackholed: { _ in false })
        == .valid)
    XCTAssertFalse(result, "non-announce packet should fail validation")
  }

  /// Only an ANNOUNCE packet can validate as an announce.
  ///
  /// Python's `validate_announce` does everything under `if packet.packet_type ==
  /// RNS.Packet.ANNOUNCE` (`Identity.py:512`) and returns False for anything else.
  func testSignatureOnlyValidationRejectsANonAnnouncePacketType() throws {
    let id = Identity()
    let dest = try Destination(
      identity: id, direction: .in, kind: .single,
      appName: "test", aspects: ["typegate"])
    var packet = try Announce.make(for: dest)
    packet.packetType = .data

    XCTAssertFalse(
      (Identity.validateAnnounce(
        packet, onlyValidateSignature: true, stamps: .unenforced, isBlackholed: { _ in false })
        == .valid),
      "a DATA packet is not an announce, however announce-shaped its payload"
    )
  }

  /// The signature-only path and `Announce.validate` read the ratchet field the same way.
  ///
  /// An announce carries a ratchet exactly when it sets the context flag (`Identity.py:522-527`),
  /// with no length test of its own.
  func testSignatureOnlyValidationAcceptsAnAnnounceCarryingARatchet() throws {
    let id = Identity()
    let dest = try Destination(
      identity: id, direction: .in, kind: .single,
      appName: "test", aspects: ["ratchet"])
    let packet = try Announce.make(for: dest, ratchet: Data(repeating: 0x5A, count: 32))
    XCTAssertEqual(packet.contextFlag, .set, "fixture must actually carry a ratchet")

    XCTAssertTrue(
      (Identity.validateAnnounce(
        packet, onlyValidateSignature: true, stamps: .unenforced, isBlackholed: { _ in false })
        == .valid))
  }

  func testValidateAnnounceOnlyValidateSignature() throws {
    let id = Identity()
    let dest = try Destination(
      identity: id, direction: .in, kind: .single,
      appName: "test", aspects: ["sigonly"])
    let packet = try Announce.make(for: dest)

    // only_validate_signature=True: skip destination hash check
    let result =
      (Identity.validateAnnounce(
        packet, onlyValidateSignature: true, stamps: .unenforced, isBlackholed: { _ in false })
        == .valid)
    XCTAssertTrue(result)
  }
}
