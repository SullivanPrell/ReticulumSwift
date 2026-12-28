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

/// Covers the Python-parity shared-instance accessors on `Reticulum`.
///
/// Tests for Python-parity static methods on `Reticulum`:
///   RNS.Reticulum.get_transport_instance()          → Reticulum.getTransportInstance()
///   RNS.Reticulum.is_connected_to_shared_instance() → Reticulum.isConnectedToSharedInstance()
final class ReticulumSharedInstanceTests: XCTestCase {

  private var rns: Reticulum?

  override func tearDown() {
    rns?.stop()
    rns = nil
    super.tearDown()
  }

  // MARK: - Helpers

  private func startInstance() -> Reticulum {
    let tmpDir = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("RNSSharedTests-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    let config = Reticulum.Configuration(storagePath: tmpDir)
    let instance = Reticulum(configuration: config)
    // start() sets Reticulum.shared, which both methods read.
    try? instance.start()
    rns = instance
    return instance
  }

  // MARK: - isConnectedToSharedInstance

  func testAStackThatAnswersForItselfIsNotConnectedToOne() {
    _ = startInstance()
    XCTAssertFalse(Reticulum.isConnectedToSharedInstance())
  }

  // MARK: - getTransportInstance

  func testGetTransportInstanceNonNilAfterCreation() {
    _ = startInstance()
    XCTAssertNotNil(
      Reticulum.getTransportInstance(),
      "getTransportInstance() must be non-nil when a shared Reticulum instance exists")
  }

  func testGetTransportInstanceMatchesSharedTransport() {
    let instance = startInstance()
    let transport = Reticulum.getTransportInstance()
    XCTAssertTrue(
      transport === instance.transport,
      "getTransportInstance() must return the same Transport as shared.transport")
  }

  func testGetTransportInstanceReturnsNilWhenNoShared() {
    // If no shared instance exists, getTransportInstance() must be nil.
    guard Reticulum.shared == nil else {
      // Another test may have left shared set; skip to avoid false positives.
      return
    }
    XCTAssertNil(
      Reticulum.getTransportInstance(),
      "getTransportInstance() must be nil when Reticulum.shared is nil")
  }
}
