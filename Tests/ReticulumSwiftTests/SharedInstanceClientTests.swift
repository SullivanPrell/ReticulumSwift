//===----------------------------------------------------------------------===//
// Copyright (c) 2026 ReticulumSwift contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import Foundation
import XCTest

@testable import ReticulumSwift

/// A client of a shared instance has one loopback interface, so everything that depends on the
/// real network comes from the instance over RPC (`Reticulum.py:2030-2400`).
final class SharedInstanceClientTests: XCTestCase {

  /// A radio, or one end of an in-memory wire when `peer` is set.
  private final class TestInterface: Interface, @unchecked Sendable {
    let name: String
    var bitrate: Int
    var isOnline = true
    var inboundHandler: (@Sendable (Packet, any Interface) -> Void)?
    var peer: TestInterface?
    /// Sees each packet before `peer` does.
    var onSend: ((Packet) -> Void)?

    init(name: String, bitrate: Int) {
      self.name = name
      self.bitrate = bitrate
    }

    func start() throws {}
    func stop() {}
    func send(_ packet: Packet) throws {
      let copy = try Packet.unpack(packet.pack())
      onSend?(copy)
      if let peer { peer.inboundHandler?(copy, peer) }
    }
  }

  private var directory: URL!
  private var socketPath = ""
  private var instance: Reticulum!
  private var client: Reticulum!
  /// 1200 bit/s, so its timeouts can't be confused with the client's own.
  private let radio = TestInterface(name: "radio", bitrate: 1200)
  private let loopback = TestInterface(name: "loopback", bitrate: 1_000_000_000)

  override func setUpWithError() throws {
    let short = UUID().uuidString.prefix(8)
    directory = FileManager.default.temporaryDirectory.appendingPathComponent("ric-\(short)")
    socketPath =
      FileManager.default.temporaryDirectory.appendingPathComponent("ric-\(short).sock").path

    instance = makeStack()
    try instance.start()
    try instance.startRPC(port: 0)
    instance.transport.register(interface: radio)
    instance.transport.prioritizeInterfaces()

    client = makeStack()
    client.transport.isConnectedToSharedInstance = true
    try client.start()
    client.transport.register(interface: loopback)
    client.transport.prioritizeInterfaces()
  }

  override func tearDown() {
    client.stop()
    instance.stop()
    unlink(socketPath + ".rpc")
    try? FileManager.default.removeItem(at: directory)
  }

  private func makeStack() -> Reticulum {
    var configuration = Reticulum.Configuration(
      storagePath: directory.appendingPathComponent("storage"))
    configuration.localSocketPath = socketPath
    let stack = Reticulum(configuration: configuration)
    stack.transport.stamps = Transport.unenforced().stamps
    return stack
  }

  private func makeDestination() throws -> Destination {
    try Destination(
      identity: Identity(), direction: .in, kind: .single, appName: "shared", aspects: ["client"])
  }

  /// A destination both stacks heard an announce from.
  private func announcedDestination() throws -> Destination {
    let destination = try makeDestination()
    let announce = try Announce.make(for: destination)
    radio.inboundHandler?(announce, radio)
    loopback.inboundHandler?(announce, loopback)
    waitUntil("the announce wasn't learned") {
      instance.transport.hasPath(to: destination.hash)
        && client.transport.hasPath(to: destination.hash)
    }
    return destination
  }

  private func waitUntil(_ what: String, _ condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(5)
    while !condition(), Date() < deadline { usleep(5_000) }
    XCTAssertTrue(condition(), what)
  }

  // MARK: - Timeouts

  func testTimeoutsComeFromTheInstancesRadio() throws {
    let destination = try announcedDestination()
    let firstHop = instance.transport.firstHopTimeout(for: destination.hash)
    XCTAssertGreaterThan(firstHop, Constants.defaultPerHopTimeout + 3, "500 bytes at 1200 bit/s")

    XCTAssertEqual(client.getFirstHopTimeout(for: destination.hash), firstHop)
    XCTAssertEqual(client.transport.firstHopTimeout(for: destination.hash), firstHop)
    XCTAssertEqual(client.getMediumPathTimeout(), instance.getMediumPathTimeout())
    XCTAssertEqual(client.transport.mediumPathTimeout(), instance.getMediumPathTimeout())
    XCTAssertEqual(client.getLowestInterfaceBitrate(), 1200)
    XCTAssertEqual(client.getNextHopIfName(for: destination.hash), radio.displayName)
    XCTAssertNil(client.getNextHopIfName(for: Data(count: 16)))
    XCTAssertEqual(
      client.getNextHop(for: destination.hash), instance.getNextHop(for: destination.hash))
  }

  /// `preprocess_inbound` calls `Transport.medium_path_timeout()` (`Transport.py:2253`).
  ///
  /// That reads the node's own interfaces. Only `Reticulum.get_medium_path_timeout()` asks the
  /// instance.
  func testAnIncomingPathRequestDoesNotAskTheInstance() throws {
    radio.bitrate = 400
    instance.transport.prioritizeInterfaces()
    XCTAssertGreaterThan(
      client.transport.mediumPathTimeout(), Transport.pathRequestTimeout + 5,
      "the control: the instance's answer is longer than the client's own wait")

    let target = Data(repeating: 0x77, count: 16)
    for tag in [UInt8(1), 2] {
      loopback.inboundHandler?(
        Packet(
          destinationType: .plain, packetType: .data,
          destinationHash: Transport.pathRequestDestinationHash,
          data: target + Data(count: 16) + Data(repeating: tag, count: 16)),
        loopback)
    }

    let entry = try XCTUnwrap(client.transport.discoveryPathRequest(for: target))
    XCTAssertEqual(
      entry.timeout - Date().timeIntervalSince1970, Transport.pathRequestTimeout, accuracy: 2)
  }

  /// `Link.py:317` and `Packet.py:440` both add `get_first_hop_timeout` to a per-hop wait.
  func testLinksAndReceiptsWaitForTheInstancesRadio() throws {
    let destination = try announcedDestination()
    let hops = TimeInterval(client.transport.hopsToOrUnknown(destination.hash))
    let firstHop = instance.transport.firstHopTimeout(for: destination.hash)

    let link = try Link.initiate(destination: destination, transport: client.transport)
    XCTAssertEqual(
      link.establishmentTimeout, firstHop + Link.establishmentTimeoutPerHop * max(1, hops))

    let receipt = try client.transport.send(
      Packet(
        destinationType: .single, packetType: .data, destinationHash: destination.hash,
        data: Data([1])))
    XCTAssertEqual(
      try XCTUnwrap(receipt).timeout, firstHop + Constants.defaultPerHopTimeout * hops)
  }

  // MARK: - Management

  func testTablesComeFromTheInstance() throws {
    let destination = try announcedDestination()
    client.transport.dropAllPaths(via: destination.hash)

    let path = try XCTUnwrap(client.getPathTable().first)
    XCTAssertEqual(path.destinationHash, destination.hash)
    XCTAssertEqual(path.interfaceName, radio.displayName)
    XCTAssertEqual(path.via, instance.getPathTable().first?.via)
    XCTAssertTrue(client.getPathTable(maxHops: 0).isEmpty)

    let stats = try XCTUnwrap(client.getInterfaceStats().first { $0.name == "radio" })
    XCTAssertEqual(stats.bitrate, 1200)
    XCTAssertTrue(stats.isOnline)

    radio.announceRateTarget = 60
    _ = instance.transport.isAnnounceRateBlocked(
      destinationHash: destination.hash, interface: radio)
    XCTAssertEqual(client.getRateTable().map(\.destinationHash), [destination.hash])

    XCTAssertEqual(client.getLinkCount(), 0)
    XCTAssertEqual(client.getActiveLinkCount(), 0)
  }

  func testManagementCallsActOnTheInstance() throws {
    let destination = try announcedDestination()
    XCTAssertTrue(client.dropPath(for: destination.hash))
    XCTAssertFalse(instance.transport.hasPath(to: destination.hash))
    XCTAssertFalse(client.transport.hasPath(to: destination.hash), "or the caller reuses it")
    XCTAssertFalse(client.dropPath(for: destination.hash), "the instance had nothing to drop")

    let relayed = try announcedDestination()
    XCTAssertEqual(client.dropAllVia(transportHash: relayed.hash), 1)
    XCTAssertFalse(instance.transport.hasPath(to: relayed.hash))
    XCTAssertTrue(client.dropAnnounceQueues())

    let bad = Identity().hash
    XCTAssertEqual(client.blackholeIdentity(bad, reason: "spam"), true)
    XCTAssertTrue(instance.transport.isBlackholed(bad))
    XCTAssertNil(client.blackholeIdentity(bad), "already blackholed")
    XCTAssertEqual(client.getBlackholedIdentities()[bad]?.reason, "spam")
    XCTAssertEqual(client.unblackholeIdentity(bad), true)
    XCTAssertFalse(instance.transport.isBlackholed(bad))
    XCTAssertNil(client.unblackholeIdentity(bad), "not blackholed")
  }

  func testInterfaceManagementActsOnTheInstance() {
    XCTAssertEqual(client.detachInterface(named: "radio"), true)
    XCTAssertTrue(instance.transport.interfaces.isEmpty)
    XCTAssertEqual(client.transport.interfaces.count, 1)
    XCTAssertNil(client.reloadInterface(named: "radio"))
    XCTAssertNil(client.attachInterface(named: "radio"), "no config entry by that name")
  }

  // MARK: - Destination data

  func testRetentionReachesTheInstance() throws {
    let destination = try announcedDestination()
    XCTAssertTrue(client.retainDestinationData(destination.hash))
    XCTAssertTrue(instance.transport.retainedDestinations.contains(destination.hash))
    XCTAssertTrue(client.unretainDestinationData(destination.hash))
    XCTAssertFalse(instance.transport.retainedDestinations.contains(destination.hash))
    XCTAssertTrue(client.retainIdentity(try XCTUnwrap(destination.identity).hash))
    XCTAssertTrue(instance.transport.retainedDestinations.contains(destination.hash))
    XCTAssertFalse(client.retainDestinationData(Data(count: 16)), "unknown to the instance")
  }

  /// `Identity.recall` calls `Reticulum._used_destination_data` (`Identity.py:158`), which a
  /// client sends to its instance.
  func testRecallTellsTheInstanceTheDestinationIsInUse() throws {
    let destination = try announcedDestination()
    XCTAssertNotNil(client.transport.recall(identity: destination.hash))
    client.transport.runJobs()
    waitUntil("the instance never learned of the use") {
      instance.transport.knownDestinationRows()[destination.hash]?.used ?? 0 > 0
    }
    XCTAssertNil(client.transport.knownDestinationLastUsed[destination.hash])
  }

  /// `Transport.py:2862-2863`.
  func testARequestedPathTellsTheInstanceTheDestinationIsInUse() throws {
    let destination = try makeDestination()
    try client.transport.requestPath(for: destination.hash)
    let announce = try Announce.make(for: destination)
    radio.inboundHandler?(announce, radio)
    // The instance ignores a use of a destination it doesn't know yet.
    waitUntil("the instance never learned the announce") {
      instance.transport.hasPath(to: destination.hash)
    }
    loopback.inboundHandler?(announce, loopback)
    waitUntil("the instance never learned of the use") {
      client.transport.runJobs()
      return instance.transport.knownDestinationRows()[destination.hash]?.used ?? 0 > 0
    }
  }

  // MARK: - Signal readings

  /// `Link.__update_phy_stats` asks the instance for a packet's readings by its hash
  /// (`Link.py:896-906`), because the loopback interface has none.
  func testALinkGetsItsSignalReadingsFromTheInstance() throws {
    let peer = Transport.unenforced()
    let destination = try makeDestination()
    peer.register(destination: destination)
    let remote = TestInterface(name: "remote", bitrate: 0)
    peer.register(interface: remote)
    loopback.peer = remote
    remote.peer = loopback
    defer {
      loopback.peer = nil
      remote.peer = nil
    }

    let established = expectation(description: "established")
    client.transport.onLinkEstablished = { _ in established.fulfill() }
    let link = try Link.initiate(destination: destination, transport: client.transport)
    wait(for: [established], timeout: 2)
    link.trackPhyStats = true

    // The instance hears the packet on its radio, then relays it to the client.
    remote.onSend = { [radio] packet in
      var heard = packet
      heard.rssi = -97
      heard.snr = 6.5
      heard.quality = 80
      radio.inboundHandler?(heard, radio)
    }
    let far = try XCTUnwrap(peer.links[try XCTUnwrap(link.linkID)])
    try far.send(Data("hello".utf8))

    waitUntil("the link never got the instance's readings") { link.getQ() != nil }
    XCTAssertEqual(link.getRssi(), -97)
    XCTAssertEqual(link.getSnr(), 6.5)
    XCTAssertEqual(link.getQ(), 80)
  }

  func testPacketReadingsComeFromTheInstance() throws {
    var packet = try Announce.make(for: makeDestination())
    packet.rssi = -80
    packet.snr = 3
    packet.quality = 55
    radio.inboundHandler?(packet, radio)
    let hash = try packet.packetHash()
    XCTAssertEqual(client.getPacketRssi(packetHash: hash), -80)
    XCTAssertEqual(client.getPacketSnr(packetHash: hash), 3)
    XCTAssertEqual(client.getPacketQ(packetHash: hash), 55)
  }

  // MARK: - Unreachable instance

  /// What Python's `except` branches return.
  func testAnUnreachableInstanceGivesPythonsFallbacks() throws {
    let destination = try announcedDestination()
    instance.stop()

    XCTAssertEqual(
      client.getFirstHopTimeout(for: destination.hash), Constants.defaultPerHopTimeout)
    XCTAssertEqual(client.getMediumPathTimeout(), 0)
    XCTAssertNil(client.getLowestInterfaceBitrate())
    XCTAssertTrue(client.getPathTable().isEmpty)
    XCTAssertTrue(client.getRateTable().isEmpty)
    XCTAssertTrue(client.getInterfaceStats().isEmpty)
    XCTAssertNil(client.getPacketRssi(packetHash: destination.hash))
    XCTAssertFalse(client.usedDestinationData(destination.hash))
    XCTAssertFalse(client.retainDestinationData(destination.hash))
    XCTAssertFalse(client.dropAnnounceQueues())
    XCTAssertEqual(client.blackholeIdentity(destination.hash), false)
  }

  // MARK: - isConnectedToSharedInstance

  func testOnlyAClientIsConnectedToASharedInstance() throws {
    XCTAssertTrue(Reticulum.isConnectedToSharedInstance(), "the client started last")
    let standalone = Reticulum(
      configuration: .init(storagePath: directory.appendingPathComponent("other/storage")))
    try standalone.start()
    defer { standalone.stop() }
    XCTAssertFalse(Reticulum.isConnectedToSharedInstance())
  }
}
