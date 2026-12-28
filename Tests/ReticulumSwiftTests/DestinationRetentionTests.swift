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

final class DestinationRetentionTests: XCTestCase {

  // Inject a known identity into transport so retain/unretain have something to act on
  private func makeTransportWithDestination() throws -> (Transport, Data, Identity) {
    let transport = Transport()
    let identity = Identity()
    let dest = try Destination(
      identity: identity, direction: .in, kind: .single,
      appName: "test", aspects: ["retain"])
    transport.restore(identity: identity, forDestination: dest.hash)
    return (transport, dest.hash, identity)
  }

  // MARK: - retainDestinationData

  func testRetainDestinationDataReturnsTrueForKnown() throws {
    let (transport, destHash, _) = try makeTransportWithDestination()
    XCTAssertTrue(transport.retainDestinationData(destHash))
  }

  func testRetainDestinationDataReturnsFalseForUnknown() throws {
    let transport = Transport()
    let unknownHash = Data(repeating: 0xAA, count: 16)
    XCTAssertFalse(transport.retainDestinationData(unknownHash))
  }

  func testRetainedDestinationSurvivesClean() throws {
    let (transport, destHash, _) = try makeTransportWithDestination()
    transport.retainDestinationData(destHash)
    // Run clean with a far-future "now": retained destination must survive
    let farFuture = Date().addingTimeInterval(Transport.unusedDestinationLinger * 10)
    transport.cleanKnownDestinations(now: farFuture)
    XCTAssertNotNil(
      transport.recall(identity: destHash),
      "Retained destination should survive clean")
  }

  func testUnretainedDestinationRemovedByClean() throws {
    let (transport, destHash, _) = try makeTransportWithDestination()
    // Don't retain: should be removed when far-future clean runs (no path, never
    // used)
    let farFuture = Date().addingTimeInterval(Transport.unusedDestinationLinger * 10)
    transport.cleanKnownDestinations(now: farFuture)
    XCTAssertNil(
      transport.recall(identity: destHash),
      "Unretained unused destination should be cleaned up")
  }

  // MARK: - unretainDestinationData

  func testUnretainDestinationDataReturnsTrueForKnown() throws {
    let (transport, destHash, _) = try makeTransportWithDestination()
    transport.retainDestinationData(destHash)
    XCTAssertTrue(transport.unretainDestinationData(destHash))
  }

  func testUnretainDestinationDataReturnsFalseForUnknown() throws {
    let transport = Transport()
    let unknownHash = Data(repeating: 0xBB, count: 16)
    XCTAssertFalse(transport.unretainDestinationData(unknownHash))
  }

  func testUnretainedDestinationBecomesEligibleForClean() throws {
    let (transport, destHash, _) = try makeTransportWithDestination()
    transport.retainDestinationData(destHash)
    transport.unretainDestinationData(destHash)
    let farFuture = Date().addingTimeInterval(Transport.destinationTimeout * 1.25 + 60)
    transport.cleanKnownDestinations(now: farFuture)
    XCTAssertNil(
      transport.recall(identity: destHash),
      "Unretained destination should be cleaned up after unretain")
  }

  // MARK: - retainIdentity

  // MARK: - Use

  /// `Identity.recall` and `recall_app_data` mark what they find used (`Identity.py:158, 183`),
  /// so an app's contacts outlive the six minutes a destination without a path otherwise gets.
  func testRecallKeepsADestinationKnownAfterItsPathExpires() throws {
    for recall in [
      { (t: Transport, hash: Data) in _ = t.recall(identity: hash) },
      { (t: Transport, hash: Data) in _ = t.recallAppData(forDestination: hash) },
    ] {
      let (t, hash, _) = try makeTransportWithDestination()
      let afterLinger = Date().addingTimeInterval(Transport.unusedDestinationLinger + 60)
      recall(t, hash)
      t.cleanKnownDestinations(now: afterLinger)
      XCTAssertNotNil(t.knownIdentities[hash])
    }
  }

  /// `_no_use=True`.
  func testALookupOnAPeersBehalfIsNotAUse() throws {
    let (t, hash, _) = try makeTransportWithDestination()
    XCTAssertNotNil(t.recall(identity: hash, markingUsed: false))
    _ = t.recallAppData(forDestination: hash, markingUsed: false)
    t.cleanKnownDestinations(now: Date().addingTimeInterval(Transport.unusedDestinationLinger + 60))
    XCTAssertNil(t.knownIdentities[hash])
  }

  /// `Identity._unretain_destination_data` stamps the destination used now (`Identity.py:378`).
  func testAnUnretainedDestinationCountsAsJustUsed() throws {
    let (t, hash, _) = try makeTransportWithDestination()
    t.retainDestinationData(hash)
    t.unretainDestinationData(hash)
    t.cleanKnownDestinations(now: Date().addingTimeInterval(Transport.unusedDestinationLinger + 60))
    XCTAssertNotNil(t.knownIdentities[hash])
  }

  /// `Identity.recall` falls back to the destinations registered here (`Identity.py:166-172`).
  func testRecallFindsADestinationRegisteredOnThisNode() throws {
    let t = Transport.unenforced()
    let local = try Destination(
      identity: Identity(), direction: .in, kind: .single, appName: "retention",
      aspects: ["local"])
    t.register(destination: local)
    XCTAssertEqual(t.recall(identity: local.hash)?.hash, local.identity?.hash)
    XCTAssertNil(t.recallAppData(forDestination: local.hash))
  }

  func testRetainIdentityPinsAllMatchingDestinations() throws {
    let (transport, destHash, identity) = try makeTransportWithDestination()
    let retained = transport.retainIdentity(identity.hash)
    XCTAssertTrue(retained)
    // Destination associated with this identity must survive a far-future clean
    let farFuture = Date().addingTimeInterval(Transport.unusedDestinationLinger * 10)
    transport.cleanKnownDestinations(now: farFuture)
    XCTAssertNotNil(transport.recall(identity: destHash))
  }

  func testRetainIdentityReturnsFalseForUnknownIdentity() throws {
    let transport = Transport()
    let unknownIdentityHash = Data(repeating: 0xCC, count: 16)
    XCTAssertFalse(transport.retainIdentity(unknownIdentityHash))
  }
}
