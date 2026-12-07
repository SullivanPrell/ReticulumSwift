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

/// A second announce in the same second waits 2.5 s once, and a third is dropped
/// (`Destination.py:299-311`, RNS master bd1024ff).
///
/// Peers holding a path drop an announce whose emission second equals the stored one
/// (`Transport.py:2631-2638`), so sending it at once would lose its app data.
final class AnnounceTimebaseTests: XCTestCase {

  final class CapturingInterface: Interface, @unchecked Sendable {
    var name = "capture"
    var bitrate: Int = 0
    var isOnline: Bool = true
    var inboundHandler: (@Sendable (Packet, any Interface) -> Void)?
    private let lock = NSLock()
    private var packets: [Packet] = []
    var sent: [Packet] {
      lock.lock()
      defer { lock.unlock() }
      return packets.filter { $0.packetType == .announce }
    }
    func start() throws {}
    func stop() {}
    func send(_ packet: Packet) throws {
      lock.lock()
      packets.append(packet)
      lock.unlock()
    }
  }

  private var tmpDir: URL!
  private var rns: Reticulum?

  override func setUp() {
    super.setUp()
    tmpDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("rns-ann-timebase-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
  }

  override func tearDown() {
    rns?.stop()
    rns = nil
    try? FileManager.default.removeItem(at: tmpDir)
    super.tearDown()
  }

  private func setUpTransport() throws -> (Transport, CapturingInterface, Destination) {
    let r = Reticulum(
      configuration: Reticulum.Configuration(storagePath: tmpDir.appendingPathComponent("s")))
    try r.start()
    r.transport.stamps.stampDestinations = false
    rns = r
    let iface = CapturingInterface()
    r.transport.register(interface: iface)
    let dest = try Destination(
      identity: Identity(), direction: .in, kind: .single, appName: "timebase", aspects: ["t"])
    return (r.transport, iface, dest)
  }

  /// The emission second a sent announce carries in its random hash.
  private func emitted(_ packet: Packet) throws -> TimeInterval {
    Transport.timebaseFromRandomBlob(try Announce.parse(packet).randomHash)
  }

  func testSecondAnnounceInTheSameSecondIsDeferredAndAThirdIsDropped() throws {
    let (transport, iface, dest) = try setUpTransport()
    // Start early in a second, so all three fall in the same one.
    while Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1) > 0.5 { usleep(10_000) }

    let start = Date()
    try transport.announce(destination: dest, appData: Data("one".utf8))
    try transport.announce(destination: dest, appData: Data("two".utf8))
    try transport.announce(destination: dest, appData: Data("three".utf8))
    XCTAssertEqual(iface.sent.count, 1, "only the first goes out at once")

    // A third deferred too would be deferred again behind the second, so out at about 5 s.
    usleep(useconds_t(max(0, 5.8 - Date().timeIntervalSince(start)) * 1_000_000))
    let sent = iface.sent
    XCTAssertEqual(sent.count, 2, "the deferred one is sent once, the third is dropped")
    XCTAssertFalse(
      transport.timebaseLock.withLock { dest.timebaseDeferredWaiting },
      "the deferral clears once it has run")
    guard sent.count == 2 else { return }
    XCTAssertGreaterThanOrEqual(try emitted(sent[1]) - emitted(sent[0]), 2, "waited 2.5 s")
    XCTAssertEqual(try Announce.parse(sent[1]).appData, Data("two".utf8))
  }

  /// The stamper emits a queued announce without the timebase check, and a later announce
  /// for the same destination replaces one still queued (`Transport.py:1529-1561`, `:111-115`).
  func testAnnouncesWaitingForTheStampAreCollapsedAndNotDeferred() throws {
    let (transport, iface, dest) = try setUpTransport()
    transport.stamps.stampDestinations = true
    transport.stamps.destinationValue = 6
    while Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1) > 0.5 { usleep(10_000) }

    dest.stampLock.lock()  // the first job takes its announce, then waits for the stamp
    try transport.announce(destination: dest, appData: Data("one".utf8))
    XCTAssertTrue(
      waitUntil { transport.timebaseLock.withLock { transport.stampedAnnounces.isEmpty } })
    try transport.announce(destination: dest, appData: Data("two".utf8))
    try transport.announce(destination: dest, appData: Data("three".utf8))
    dest.stampLock.unlock()

    XCTAssertTrue(waitUntil { iface.sent.count == 2 })
    usleep(3_000_000)  // a deferred one goes out 2.5 s later
    let sent = iface.sent
    XCTAssertEqual(
      try sent.map { try Announce.validate($0, requiredValue: 6).appData },
      ["one", "three"].map { Data($0.utf8) })
    XCTAssertEqual(Set(try sent.map(emitted)).count, 1, "no announce waited for a later second")
  }

  private func waitUntil(timeout: TimeInterval = 3, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition(), Date() < deadline { usleep(10_000) }
    return condition()
  }

  func testPathResponseInTheSameSecondGoesOutAtOnce() throws {
    let (transport, iface, dest) = try setUpTransport()
    while Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1) > 0.5 { usleep(10_000) }

    try transport.announce(destination: dest)
    try transport.announce(destination: dest, isPathResponse: true)
    XCTAssertEqual(iface.sent.count, 2)
  }
}
