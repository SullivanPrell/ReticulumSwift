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

/// Tests for proof forwarding through relay/transport nodes.
///
/// In Python, Transport maintains a `reverse_table` so that when a DATA packet
/// is forwarded through a relay, the resulting proof travels back the same path.
///
/// Topology: Sender (A) <-> Relay (R) <-> Destination (B)
final class ProofForwardingTests: XCTestCase {

  final class LoopbackInterface: Interface, @unchecked Sendable {
    var name: String
    var bitrate: Int = 0
    var isOnline: Bool = true
    weak var paired: LoopbackInterface?
    var inboundHandler: (@Sendable (Packet, any Interface) -> Void)?
    private(set) var sentPackets: [Packet] = []

    init(name: String) { self.name = name }
    func start() throws { isOnline = true }
    func stop() { isOnline = false }
    func send(_ packet: Packet) throws {
      sentPackets.append(packet)
      let raw = try packet.pack()
      let copy = try Packet.unpack(raw)
      paired?.inboundHandler?(copy, paired!)
    }
  }

  /// Tests that a proof sent from B propagates back through relay R to A,
  /// where it can validate an outstanding PacketReceipt.
  func testProofForwardedThroughRelay() throws {
    // Topology: A <-> R <-> B
    // A sends DATA to B via R; B generates proof; R forwards proof back to A.

    let aT = Transport()
    let rT = Transport()
    let bT = Transport()

    rT.transportEnabled = true  // R is a transport node

    let bId = Identity()
    let bDest = try Destination(
      identity: bId, direction: .in, kind: .single,
      appName: "test", aspects: ["relay"])
    bT.register(destination: bDest)
    bDest.proofStrategy = .proveAll

    // Wire: A <-> R (interfaces A→R and R←A)
    let aToR = LoopbackInterface(name: "A→R")
    let rFromA = LoopbackInterface(name: "R←A")
    aToR.paired = rFromA
    rFromA.paired = aToR
    aT.register(interface: aToR)
    rT.register(interface: rFromA)

    // Wire: R <-> B (interfaces R→B and B←R)
    let rToB = LoopbackInterface(name: "R→B")
    let bFromR = LoopbackInterface(name: "B←R")
    rToB.paired = bFromR
    bFromR.paired = rToB
    rT.register(interface: rToB)
    bT.register(interface: bFromR)

    // Seed R's path table. B is directly reachable on the R→B interface,
    // so hops = 0 (Python remaining_hops == 1). Per the relay rules this
    // means R must strip the transport header and deliver to B as HEADER_1:
    // B filters on transport_id, so a HEADER_2 packet bearing R's id would
    // (correctly) be dropped.
    rT.restore(
      path: Transport.PathEntry(
        destinationHash: bDest.hash,
        nextHopInterface: rToB,
        hops: 0,
        lastHeard: Date(),
        identityHash: bId.hash
      ),
      forDestination: bDest.hash
    )

    // A's path runs through R, so A sends in transport to R (`Transport.py:1396`).
    aT.restore(
      path: Transport.PathEntry(
        destinationHash: bDest.hash,
        nextHopInterface: aToR,
        hops: 1,
        lastHeard: Date(),
        identityHash: bId.hash,
        nextHopTransportID: rT.transportInstanceID
      ),
      forDestination: bDest.hash
    )

    // A needs B's identity to encrypt
    aT.restore(identity: bId, forDestination: bDest.hash)

    // Send DATA from A to B; R must forward the packet.
    let packet = Packet(
      destinationType: .single, packetType: .data,
      destinationHash: bDest.hash,
      data: try bId.encrypt(Data("multi-hop proof test".utf8))
    )

    let delivered = expectation(description: "proof delivered back to A")
    let receipt = try aT.send(packet)
    receipt?.onDelivery = { _ in delivered.fulfill() }

    wait(for: [delivered], timeout: 2.0)
    XCTAssertEqual(receipt?.status, .delivered)
    XCTAssertTrue(receipt?.proved ?? false)
  }

  /// A relay that has just forwarded one packet from `near` to `far`, and that packet's proof.
  private func relayHoldingAReverseEntry() throws -> (
    relay: Transport, near: LoopbackInterface, far: LoopbackInterface, proof: Packet
  ) {
    let relay = Transport()
    relay.transportEnabled = true
    let near = LoopbackInterface(name: "near")
    let far = LoopbackInterface(name: "far")
    relay.register(interface: near)
    relay.register(interface: far)
    let destination = Data(repeating: 0x11, count: 16)
    relay.restore(
      path: Transport.PathEntry(
        destinationHash: destination, nextHopInterface: far, hops: 1, lastHeard: Date(),
        identityHash: Data(count: 16)),
      forDestination: destination)
    let packet = Packet(
      headerType: .type2, transportType: .transport, destinationType: .single,
      packetType: .data, transportID: relay.transportInstanceID, destinationHash: destination,
      data: Data(repeating: 1, count: 64))
    near.inboundHandler?(packet, near)
    let sent = expectation(
      for: NSPredicate { _, _ in !far.sentPackets.isEmpty }, evaluatedWith: nil)
    wait(for: [sent], timeout: 5)
    let proof = Packet(
      destinationType: .single, packetType: .proof,
      destinationHash: try Hashes.truncatedHash(packet.hashablePart()),
      data: Data(repeating: 2, count: PacketReceipt.implicitProofLength))
    return (relay, near, far, proof)
  }

  /// `REVERSE_TIMEOUT` (`Transport.py:1087`): a proof is relayed for three minutes, then dropped.
  func testARelayForgetsAProofThatNeverCame() throws {
    for (age, relayed) in [
      (Transport.reverseTimeout - 5, true), (Transport.reverseTimeout + 5, false),
    ] {
      let (relay, near, far, proof) = try relayHoldingAReverseEntry()
      relay.sweepReverseTable(now: Date().addingTimeInterval(age))
      far.inboundHandler?(proof, far)
      RunLoop.current.run(until: Date().addingTimeInterval(0.3))
      XCTAssertEqual(
        near.sentPackets.contains { $0.packetType == .proof }, relayed, "after \(age) s")
    }
  }

  /// `Transport.py:1088-1089`: an entry leaves with either of its interfaces.
  func testARelayForgetsProofsForAnInterfaceThatLeft() throws {
    let (relay, near, far, proof) = try relayHoldingAReverseEntry()
    relay.deregister(interface: near)
    relay.sweepReverseTable()
    far.inboundHandler?(proof, far)
    RunLoop.current.run(until: Date().addingTimeInterval(0.3))
    XCTAssertFalse(near.sentPackets.contains { $0.packetType == .proof })
  }

  /// A multi-radio parent is the registered interface, and its sub-interfaces count as registered
  /// with it (`Transport.py:1088-1089`, `:1099-1100`).
  func testRelayStateOnASubInterfaceOfARegisteredMultiInterfaceStays() throws {
    let relay = Transport()
    relay.transportEnabled = true
    let sub = RNodeSubInterface(
      name: "sub0", index: 0, interfaceType: "SX127X",
      frequency: 867_200_000, bandwidth: 125_000, txPower: 0, sf: 8, cr: 5)
    let radio = MockRNodeTransport()
    let multi = try RNodeMultiInterface(name: "multi0", transport: radio, subInterfaces: [sub])
    sub.bringOnline()
    let far = LoopbackInterface(name: "far")
    relay.register(interface: multi)
    relay.register(interface: far)
    let destination = Data(repeating: 0x11, count: 16)
    relay.restore(
      path: Transport.PathEntry(
        destinationHash: destination, nextHopInterface: far, hops: 1, lastHeard: Date(),
        identityHash: Data(count: 16)),
      forDestination: destination)
    var route = Transport.LinkRoute(
      linkID: Data(repeating: 0x22, count: 16),
      initiatorSideInterface: sub, responderSideInterface: far,
      initiatorSideInterfaceName: sub.name, responderSideInterfaceName: far.name,
      destinationHash: destination, lastHeard: Date(), remainingHops: 1)
    route.validated = true
    relay.restore(linkRoute: route)
    let packet = Packet(
      headerType: .type2, transportType: .transport, destinationType: .single,
      packetType: .data, transportID: relay.transportInstanceID, destinationHash: destination,
      data: Data(repeating: 1, count: 64))
    multi.rawInboundHandler?(try packet.pack(), sub)
    let sent = expectation(
      for: NSPredicate { _, _ in !far.sentPackets.isEmpty }, evaluatedWith: nil)
    wait(for: [sent], timeout: 5)

    relay.runJobs()

    XCTAssertNotNil(relay.linkRoute(for: route.linkID))
    let proof = Packet(
      destinationType: .single, packetType: .proof,
      destinationHash: try Hashes.truncatedHash(packet.hashablePart()),
      data: Data(repeating: 2, count: PacketReceipt.implicitProofLength))
    far.inboundHandler?(proof, far)
    let relayed = expectation(
      for: NSPredicate { _, _ in !radio.writtenData.isEmpty }, evaluatedWith: nil)
    wait(for: [relayed], timeout: 5)

    relay.deregister(interface: multi)
    relay.runJobs()
    XCTAssertNil(relay.linkRoute(for: route.linkID), "the sub-interface leaves with its parent")
  }
}
