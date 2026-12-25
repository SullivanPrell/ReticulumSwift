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

// MARK: - Mock BLE mesh transport

/// In-memory stand-in for a CoreBluetooth-backed `BLEMeshTransport`.
///
/// Lets tests simulate peer connect/disconnect and byte arrival without
/// any live radio hardware—exactly the role `MockRNodeTransport` plays
/// for `RNodeInterfaceTests`.
private final class MockBLEMeshTransport: BLEMeshTransport {
  var peerConnected: (@Sendable (BLEMeshPeerID) -> Void)?
  var peerDisconnected: (@Sendable (BLEMeshPeerID) -> Void)?
  var peerDataHandler: (@Sendable (BLEMeshPeerID, Data) -> Void)?

  private(set) var connectedPeers: [BLEMeshPeerID] = []
  private(set) var startCalled = false
  private(set) var stopCalled = false

  /// Records every `send(_:to:)` call as (peer, bytes) for assertions.
  private(set) var sent: [(peer: BLEMeshPeerID, data: Data)] = []

  var sendError: Error?
  var payloadLength = 185

  func start() throws { startCalled = true }
  func stop() {
    stopCalled = true
    connectedPeers.removeAll()
  }

  func maximumPayloadLength(for peer: BLEMeshPeerID) -> Int { payloadLength }

  func send(_ data: Data, to peer: BLEMeshPeerID) throws {
    if let sendError { throw sendError }
    sent.append((peer, data))
  }

  // MARK: - Test helpers (simulate radio events)

  func simulateConnect(_ peer: BLEMeshPeerID) {
    connectedPeers.append(peer)
    peerConnected?(peer)
  }

  func simulateDisconnect(_ peer: BLEMeshPeerID) {
    connectedPeers.removeAll { $0 == peer }
    peerDisconnected?(peer)
  }

  /// Simulates one GATT write or notification arriving from `peer` per fragment.
  func simulateReceive(from peer: BLEMeshPeerID, fragments: [Data]) {
    for fragment in fragments {
      peerDataHandler?(peer, fragment)
    }
  }
}

private enum MockTransportError: Error { case boom }

// MARK: - BLEMeshInterfaceTests

final class BLEMeshInterfaceTests: XCTestCase {

  private func makePacket(payload: String = "hello mesh") -> Packet {
    Packet(
      destinationType: .single,
      packetType: .data,
      destinationHash: Data(repeating: 0xCD, count: Constants.truncatedHashLength),
      data: Data(payload.utf8)
    )
  }

  private func startedMesh(
    peers: [BLEMeshPeerID]
  ) throws -> (MockBLEMeshTransport, BLEMeshInterface) {
    let transport = MockBLEMeshTransport()
    let iface = BLEMeshInterface(name: "ble0", transport: transport)
    try iface.start()
    for peer in peers { transport.simulateConnect(peer) }
    return (transport, iface)
  }

  // MARK: - Initial state

  func testInitialState() {
    let transport = MockBLEMeshTransport()
    let iface = BLEMeshInterface(name: "ble0", transport: transport)

    XCTAssertEqual(iface.name, "ble0")
    XCTAssertFalse(iface.isOnline)
    XCTAssertEqual(iface.peerCount, 0)
    XCTAssertEqual(iface.connectedPeerIDs, [])
    XCTAssertEqual(iface.rxBytes, 0)
    XCTAssertEqual(iface.txBytes, 0)
    XCTAssertEqual(iface.rxPackets, 0)
    XCTAssertEqual(iface.txPackets, 0)
  }

  func testDisplayNameMatchesTypeQualifiedConvention() {
    let iface = BLEMeshInterface(name: "phone-mesh", transport: MockBLEMeshTransport())
    XCTAssertEqual(iface.displayName, "BLEMeshInterface[phone-mesh]")
    // hash / getHash() must agree, be a well-formed SHA-256 digest, and—mirroring
    // Python's `get_hash()` = `full_hash(str(self).encode())`—be
    // derived from the type-qualified `displayName`, not the bare `name`.
    XCTAssertEqual(iface.hash, iface.getHash())
    XCTAssertEqual(iface.hash.count, 32)
    XCTAssertEqual(iface.hash, Hashes.fullHash(Data(iface.displayName.utf8)))
  }

  func testDeclaresFixedHardwareMtuAtPacketCeiling() {
    let iface = BLEMeshInterface(name: "ble0", transport: MockBLEMeshTransport())
    XCTAssertEqual(iface.hwMtu, Constants.mtu)
    XCTAssertTrue(iface.fixedMtu)
  }

  func testDefaultBitrateGuess() {
    let iface = BLEMeshInterface(name: "ble0", transport: MockBLEMeshTransport())
    XCTAssertEqual(iface.bitrate, BLEMeshInterface.bitrateGuess)

    let custom = BLEMeshInterface(name: "ble1", transport: MockBLEMeshTransport(), bitrate: 250_000)
    XCTAssertEqual(custom.bitrate, 250_000)
  }

  // MARK: - Lifecycle

  func testStartWiresTransportAndGoesOnline() throws {
    let transport = MockBLEMeshTransport()
    let iface = BLEMeshInterface(name: "ble0", transport: transport)

    XCTAssertNil(transport.peerConnected)
    try iface.start()

    XCTAssertTrue(transport.startCalled)
    XCTAssertTrue(iface.isOnline)
    // The interface must have installed its callbacks before starting
    // the radio, or early peer events would be dropped.
    XCTAssertNotNil(transport.peerConnected)
    XCTAssertNotNil(transport.peerDisconnected)
    XCTAssertNotNil(transport.peerDataHandler)
  }

  func testStopTearsDownTransportAndClearsPeers() throws {
    let transport = MockBLEMeshTransport()
    let iface = BLEMeshInterface(name: "ble0", transport: transport)
    try iface.start()
    transport.simulateConnect("peer-a")
    XCTAssertEqual(iface.peerCount, 1)

    iface.stop()

    XCTAssertFalse(iface.isOnline)
    XCTAssertTrue(transport.stopCalled)
    XCTAssertEqual(iface.peerCount, 0)
  }

  func testSendIsNoOpWhileOffline() throws {
    let transport = MockBLEMeshTransport()
    let iface = BLEMeshInterface(name: "ble0", transport: transport)
    // Never started—interface is offline.
    try iface.send(makePacket())
    XCTAssertEqual(transport.sent.count, 0)
    XCTAssertEqual(iface.txBytes, 0)
    XCTAssertEqual(iface.txPackets, 0)
  }

  // MARK: - Peer tracking

  func testPeerConnectAndDisconnectUpdatesTable() throws {
    let transport = MockBLEMeshTransport()
    let iface = BLEMeshInterface(name: "ble0", transport: transport)
    try iface.start()

    transport.simulateConnect("peer-a")
    transport.simulateConnect("peer-b")
    XCTAssertEqual(iface.peerCount, 2)
    XCTAssertEqual(Set(iface.connectedPeerIDs), Set(["peer-a", "peer-b"]))

    transport.simulateDisconnect("peer-a")
    XCTAssertEqual(iface.peerCount, 1)
    XCTAssertEqual(iface.connectedPeerIDs, ["peer-b"])
  }

  func testStopDetachesEveryPeer() throws {
    let (transport, iface) = try startedMesh(peers: ["peer-a", "peer-b"])
    let detached = Locked<[String]>(wrappedValue: [])
    iface.onPeerDisconnected = { peer in detached.wrappedValue.append(peer.name) }
    let peers = iface.peerInterfaces

    iface.stop()

    XCTAssertEqual(Set(detached.wrappedValue), ["ble0 peer-a", "ble0 peer-b"])
    XCTAssertFalse(peers.contains { $0.isOnline })
    // A callback already queued by the radio can't bring a peer back.
    transport.simulateConnect("peer-c")
    XCTAssertEqual(iface.peerCount, 0)
  }

  // MARK: - Outbound

  func testPeerSendsFragmentsToItselfOnly() throws {
    let (transport, iface) = try startedMesh(peers: ["peer-a", "peer-b"])
    transport.payloadLength = 20
    let packet = makePacket()
    let raw = try packet.pack()

    let peer = try XCTUnwrap(iface.peerInterfaces.first { $0.name == "ble0 peer-a" })
    try peer.send(packet)

    XCTAssertEqual(
      transport.sent.map(\.data), BLEFragmenter.fragments(of: raw, capacity: 20))
    XCTAssertGreaterThan(transport.sent.count, 1)
    XCTAssertEqual(Set(transport.sent.map(\.peer)), ["peer-a"])
    // Python convention: unframed payload bytes, counted on the peer and its parent.
    XCTAssertEqual(peer.txBytes, raw.count)
    XCTAssertEqual(iface.txBytes, raw.count)
    XCTAssertEqual(iface.txPackets, 1)
  }

  func testParentSendReachesEveryPeerDespiteFailures() throws {
    let (transport, iface) = try startedMesh(peers: ["peer-a", "peer-b"])
    try iface.send(makePacket())
    XCTAssertEqual(Set(transport.sent.map(\.peer)), ["peer-a", "peer-b"])

    transport.sendError = MockTransportError.boom
    XCTAssertNoThrow(try iface.send(makePacket()))
  }

  // MARK: - Inbound

  func testPeerDeliversReassembledPacket() throws {
    let (transport, iface) = try startedMesh(peers: ["peer-a"])
    let peer = try XCTUnwrap(iface.peerInterfaces.first)
    let packet = makePacket(payload: "split across several GATT writes")
    let raw = try packet.pack()

    let received = Locked<[(Data, String)]>(wrappedValue: [])
    let parsed = Locked<[Packet]>(wrappedValue: [])
    peer.rawInboundHandler = { data, ifc in received.wrappedValue.append((data, ifc.name)) }
    peer.inboundHandler = { pkt, _ in parsed.wrappedValue.append(pkt) }
    transport.simulateReceive(
      from: "peer-a", fragments: BLEFragmenter.fragments(of: raw, capacity: 20))

    XCTAssertEqual(received.wrappedValue.map(\.0), [raw])
    XCTAssertEqual(received.wrappedValue.map(\.1), ["ble0 peer-a"])
    XCTAssertTrue(parsed.wrappedValue.isEmpty, "rawInboundHandler replaces inboundHandler")
    XCTAssertEqual(peer.rxBytes, raw.count)
    XCTAssertEqual(iface.rxBytes, raw.count)
    XCTAssertEqual(iface.rxPackets, 1)
  }

  func testPeersReassembleIndependently() throws {
    let (transport, iface) = try startedMesh(peers: ["peer-a", "peer-b"])
    let received = Locked<[Data]>(wrappedValue: [])
    for peer in iface.peerInterfaces {
      peer.rawInboundHandler = { data, _ in received.wrappedValue.append(data) }
    }
    let rawA = try makePacket(payload: "from peer A").pack()
    let rawB = try makePacket(payload: "from peer B").pack()
    let a = BLEFragmenter.fragments(of: rawA, capacity: 20)
    let b = BLEFragmenter.fragments(of: rawB, capacity: 20)

    for (fragmentA, fragmentB) in zip(a, b) {
      transport.simulateReceive(from: "peer-a", fragments: [fragmentA])
      transport.simulateReceive(from: "peer-b", fragments: [fragmentB])
    }

    XCTAssertEqual(received.wrappedValue, [rawA, rawB])
  }

  func testReconnectedPeerStartsClean() throws {
    let (transport, iface) = try startedMesh(peers: ["peer-a"])
    let fragments = BLEFragmenter.fragments(of: try makePacket().pack(), capacity: 20)
    transport.simulateReceive(from: "peer-a", fragments: [fragments[0]])
    transport.simulateDisconnect("peer-a")
    transport.simulateConnect("peer-a")

    let received = Locked<[Data]>(wrappedValue: [])
    iface.peerInterfaces.first?.rawInboundHandler = { data, _ in
      received.wrappedValue.append(data)
    }
    transport.simulateReceive(from: "peer-a", fragments: Array(fragments.dropFirst()))
    XCTAssertEqual(received.wrappedValue, [])
  }

  // MARK: - Transport

  /// Transport's loop guards compare interfaces, so two peers behind one interface couldn't
  /// open a link to each other.
  func testLinkRequestCrossesBetweenTwoPeers() throws {
    let mock = MockBLEMeshTransport()
    let iface = BLEMeshInterface(name: "ble0", transport: mock)
    let relay = Transport.unenforced()
    relay.transportEnabled = true
    relay.register(interface: iface)
    try iface.start()
    mock.simulateConnect("peer-a")
    mock.simulateConnect("peer-b")
    XCTAssertEqual(relay.interfaces.count, 3)

    var request = makePacket(payload: String(repeating: "x", count: 64))
    request.packetType = .linkRequest
    request.headerType = .type2
    request.transportType = .transport
    request.transportID = relay.transportInstanceID
    relay.injectPath(
      request.destinationHash, nextHop: Data(repeating: 0xBB, count: 16),
      receivedOn: try XCTUnwrap(iface.peerInterfaces.first { $0.name == "ble0 peer-b" }),
      hops: 1, announcePacketHash: nil)
    mock.simulateReceive(
      from: "peer-a", fragments: BLEFragmenter.fragments(of: try request.pack(), capacity: 185))

    var reassembler = BLEReassembler()
    let relayed = try mock.sent.filter { $0.peer == "peer-b" }
      .compactMap { reassembler.receive($0.data) }.map { try Packet.unpack($0) }
    XCTAssertEqual(relayed.map(\.packetType), [.linkRequest])

    mock.simulateDisconnect("peer-a")
    XCTAssertEqual(relay.interfaces.count, 2)
  }
}
