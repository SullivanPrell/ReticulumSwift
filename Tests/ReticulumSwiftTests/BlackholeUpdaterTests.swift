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

final class BlackholeUpdaterTests: XCTestCase {

  func testInitialStateIsStopped() {
    let updater = BlackholeUpdater()
    XCTAssertFalse(updater.isRunning)
  }

  func testUpdateIntervalConstant() {
    XCTAssertEqual(BlackholeUpdater.updateInterval, 3600, accuracy: 0.01)
  }

  func testJobIntervalConstant() {
    XCTAssertEqual(BlackholeUpdater.jobInterval, 60, accuracy: 0.01)
  }

  func testInitialWaitConstant() {
    XCTAssertEqual(BlackholeUpdater.initialWait, 20, accuracy: 0.01)
  }

  func testStartSetsIsRunning() {
    let updater = BlackholeUpdater()
    updater.start()
    XCTAssertTrue(updater.isRunning)
    updater.stop()
  }

  func testStopClearsIsRunning() {
    let updater = BlackholeUpdater()
    updater.start()
    updater.stop()
    XCTAssertFalse(updater.isRunning)
  }

  func testStartIdempotent() {
    let updater = BlackholeUpdater()
    updater.start()
    updater.start()  // second start is a no-op
    XCTAssertTrue(updater.isRunning)
    updater.stop()
  }

  func testTickDoesNothingWithNoSources() {
    // When blackholeSources() returns [] tick() must not crash.
    // Reticulum.storedBlackholeSources defaults to [] so no mutation needed.
    let updater = BlackholeUpdater()
    updater.tick()  // must not crash
  }

  func testTickIsIdempotentWithNoTransport() {
    // Calling tick() multiple times without a transport reference must not crash.
    let updater = BlackholeUpdater(transport: nil)
    updater.tick()
    updater.tick()
  }

  private final class Wire: Interface, @unchecked Sendable {
    let name: String
    var bitrate = 1_000_000_000
    var isOnline = true
    var inboundHandler: (@Sendable (Packet, any Interface) -> Void)?
    weak var peer: Wire?
    init(name: String) { self.name = name }
    func start() throws {}
    func stop() {}
    func send(_ packet: Packet) throws {
      if let peer { peer.inboundHandler?(try Packet.unpack(packet.pack()), peer) }
    }
  }

  /// `BlackholeUpdater.job` and `update_link_established` (`Discovery.py:932-993`): the list comes
  /// from the source's `rnstransport.info.blackhole` destination, its entries are kept as sent,
  /// and the source's list is saved under the source's hash.
  func testTickFetchesTheListOfASource() throws {
    let publishing = Reticulum.storedPublishBlackholeEnabled
    let sources = Reticulum.storedBlackholeSources
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "blackhole-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let source = Transport.unstamped()
    let node = Transport.unstamped()
    defer {
      Reticulum.storedPublishBlackholeEnabled = publishing
      Reticulum.storedBlackholeSources = sources
      source.stop()
      node.stop()
      try? FileManager.default.removeItem(at: directory)
    }
    let (near, far) = (Wire(name: "near"), Wire(name: "far"))
    (near.peer, far.peer) = (far, near)
    let sourceIdentity = Identity()
    source.transportIdentity = sourceIdentity
    node.transportIdentity = Identity()
    node.blackholeDirectory = directory
    source.register(interface: far)
    node.register(interface: near)
    Reticulum.storedPublishBlackholeEnabled = true
    try source.start()
    Reticulum.storedPublishBlackholeEnabled = false
    try node.start()

    let banned = Data(repeating: 0xB1, count: 16)
    source.blackholeIdentity(banned, until: 4_000_000_000, reason: "spam")
    let list = try XCTUnwrap(source.blackholeDestination)
    try source.announce(destination: list)
    let heard = expectation(
      for: NSPredicate { _, _ in node.hasPath(to: list.hash) }, evaluatedWith: nil)
    wait(for: [heard], timeout: 5)

    Reticulum.storedBlackholeSources = [sourceIdentity.hash]
    let updater = BlackholeUpdater(transport: node)
    updater.tick()
    let fetched = expectation(
      for: NSPredicate { _, _ in node.isBlackholed(banned) }, evaluatedWith: nil)
    wait(for: [fetched], timeout: 10)

    let entry = node.blackholedIdentities[banned]
    XCTAssertEqual(entry?.source, sourceIdentity.hash)
    XCTAssertEqual(entry?.until, 4_000_000_000)
    XCTAssertEqual(entry?.reason, "spam")

    let restarted = Transport()
    try restarted.reloadBlacklist(
      fromDirectory: directory, allowedSources: [sourceIdentity.hash])
    XCTAssertTrue(restarted.isBlackholed(banned))
  }
}
