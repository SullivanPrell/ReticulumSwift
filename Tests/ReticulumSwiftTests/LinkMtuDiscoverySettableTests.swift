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

/// `Reticulum.linkMtuDiscoveryEnabled` is settable, because Python's `link_mtu_discovery` config
/// option (`Reticulum.py:537-539`) writes it.
final class LinkMtuDiscoverySettableTests: XCTestCase {

  override func tearDown() {
    Reticulum.linkMtuDiscoveryEnabled = true  // restore the Python default
    super.tearDown()
  }

  func testDefaultMatchesPython() {
    XCTAssertTrue(
      Reticulum.linkMtuDiscoveryEnabled,
      "Python's LINK_MTU_DISCOVERY defaults to True")
    XCTAssertTrue(Reticulum.linkMtuDiscovery())
  }

  /// The write is the point: a config value of `link_mtu_discovery = no` must be applicable.
  func testCanBeDisabled() {
    Reticulum.linkMtuDiscoveryEnabled = false
    XCTAssertFalse(
      Reticulum.linkMtuDiscoveryEnabled,
      "link_mtu_discovery must be settable — a config key with nowhere to be "
        + "written cannot be honoured")
    XCTAssertFalse(
      Reticulum.linkMtuDiscovery(),
      "the accessor Python calls must reflect the configured value")
  }
}
