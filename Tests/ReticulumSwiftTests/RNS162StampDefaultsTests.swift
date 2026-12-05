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

/// RNS 1.6.2's stamp changes: enforcement on, link requests always stamped, and workblocks no
/// longer expanded.
final class RNS162StampDefaultsTests: XCTestCase {

  /// `STAMPS_ENFORCED`, `LR_STAMPS_ENFORCED` and `ALWAYS_STAMP_LRS` default to `True`
  /// (`Transport.py:192-197`, upstream e2b846b6 and 38e36d44).
  func testEnforcementAndLinkRequestStampingAreOnByDefault() {
    let stamps = StampSettings()
    XCTAssertTrue(stamps.enforced)
    XCTAssertTrue(stamps.lrEnforced)
    XCTAssertTrue(stamps.alwaysStampLRs)
  }

  /// `enforce_stamps = no` can't turn enforcement off: Python's section only ever sets the
  /// switches (`Reticulum.py:535-539`).
  func testConfigCannotDisableEnforcement() {
    var stamps = StampSettings()
    ReticulumConfig.parse("[stamps]\nenforce_stamps = no\nalways_stamp_lrs = no").stamps
      .apply(to: &stamps)
    XCTAssertTrue(stamps.enforced)
    XCTAssertTrue(stamps.lrEnforced)
    XCTAssertTrue(stamps.alwaysStampLRs)
  }

  /// `WORKBLOCK_EXPAND_ROUNDS = 0`, so the default workblock is the material itself
  /// (`Stamps.py:46`, `tests/stamps.py` `test_02_default_expansion`, upstream 077f2eb1).
  func testDefaultWorkblockIsTheMaterial() {
    let material = Data((0..<32).map { UInt8($0) })
    XCTAssertEqual(Stamps.workblockExpandRounds, 0)
    XCTAssertEqual(Stamps.stampWorkblock(material), material)
  }

  /// A default-rounds stamp validates over the bare material.
  func testDefaultStampIsValidOverTheMaterial() throws {
    let material = Data(repeating: 0xA5, count: 32)
    let found = try XCTUnwrap(Stamps.generateStamp(material, stampCost: 4))
    XCTAssertTrue(Stamps.stampValid(stamp: found.stamp, targetCost: 4, workblock: material))
  }

  /// Interface discovery generates over the non-expanded workblock and keeps 20 rounds only to
  /// validate legacy stamps (`Discovery.py:78-79`, upstream bc848250).
  func testDiscoveryGeneratesNonExpandedAndValidatesLegacy() {
    XCTAssertEqual(InterfaceAnnouncer.workblockExpandRounds, 0)
    XCTAssertEqual(InterfaceAnnounceHandler.workblockExpandRoundsLegacy, 20)
  }

  /// Autoconnect needs RNS 1.6.1 or later (`Discovery.py:497`, upstream 5f8e3b3d).
  func testAutoconnectMinimumVersion() {
    XCTAssertEqual(InterfaceDiscovery.autoconnectMinVersion, "1.6.1")
  }

  /// The port claims RNS 1.6.2 parity.
  func testProtocolVersion() {
    XCTAssertEqual(Reticulum.rnsProtocolVersion, "1.6.2")
  }
}
