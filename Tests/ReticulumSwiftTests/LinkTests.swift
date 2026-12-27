//===----------------------------------------------------------------------===//
// Copyright (c) 2026 ReticulumSwift contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import CryptoKit
import XCTest

@testable import ReticulumSwift

/// In-memory loopback interface: `send` on one side delivers straight to the
/// inbound handler of the paired interface, on the same Transport.
final class LoopbackInterface: Interface, @unchecked Sendable {
  var name: String
  var bitrate: Int = 0
  var isOnline: Bool = true
  weak var paired: LoopbackInterface?
  var inboundHandler: (@Sendable (Packet, any Interface) -> Void)?

  init(name: String) { self.name = name }

  func start() throws { isOnline = true }
  func stop() { isOnline = false }

  func send(_ packet: Packet) throws {
    let raw = try packet.pack()
    let copy = try Packet.unpack(raw)
    paired?.inboundHandler?(copy, paired!)
  }
}

final class LinkTests: XCTestCase {

  func testThreePacketHandshakeOverLoopback() throws {
    // Responder side: a Transport that owns a destination.
    let responderIdentity = Identity()
    let responderDestination = try Destination(
      identity: responderIdentity,
      direction: .in,
      kind: .single,
      appName: "lxmf",
      aspects: ["delivery"]
    )

    let responderTransport = Transport.unenforced()
    responderTransport.ownerIdentity = responderIdentity
    responderTransport.register(destination: responderDestination)

    // Initiator side: empty Transport that knows the responder via the
    // destination object directly (no announce machinery here).
    let initiatorTransport = Transport.unenforced()

    let ifaceA = LoopbackInterface(name: "A")
    let ifaceB = LoopbackInterface(name: "B")
    ifaceA.paired = ifaceB
    ifaceB.paired = ifaceA
    initiatorTransport.register(interface: ifaceA)
    responderTransport.register(interface: ifaceB)

    let initiatorEstablished = expectation(description: "initiator established")
    let responderEstablished = expectation(description: "responder established")

    initiatorTransport.onLinkEstablished = { _ in initiatorEstablished.fulfill() }
    responderTransport.onLinkEstablished = { _ in responderEstablished.fulfill() }

    let link = try Link.initiate(destination: responderDestination, transport: initiatorTransport)
    XCTAssertEqual(link.role, .initiator)

    wait(for: [initiatorEstablished, responderEstablished], timeout: 1.0)

    XCTAssertEqual(link.status, .active)
    XCTAssertEqual(link.linkID?.count, Constants.truncatedHashLength)

    // Both sides must agree on the link id and shared key.
    let responderLink = responderTransport.links[link.linkID!]
    XCTAssertNotNil(responderLink)
    XCTAssertEqual(responderLink?.derivedKey, link.derivedKey)
    XCTAssertEqual(responderLink?.linkID, link.linkID)

    // Encrypted data round-trips.
    let plaintext = Data("ping".utf8)
    let ciphertext = try link.encrypt(plaintext)
    XCTAssertEqual(try responderLink?.decrypt(ciphertext), plaintext)
  }

  /// Python sets the initiator's remote identity to the destination's when the proof validates
  /// (`Link.py:507`), and calls `remote_identified` only for an identify packet (`:1077-1078`).
  func testInitiatorKnowsRemoteIdentityAfterProof() throws {
    let pair = try makeEstablishedLinkPair()
    let expected = try XCTUnwrap(pair.responderTransport.ownerIdentity)
    XCTAssertEqual(pair.initiator.remoteIdentity?.hash, expected.hash)
    XCTAssertEqual(pair.initiator.getRemoteIdentity()?.hash, expected.hash)

    let identified = Locked(wrappedValue: false)
    pair.initiator.onRemoteIdentified = { _, _ in identified.wrappedValue = true }
    XCTAssertFalse(identified.wrappedValue)
  }

  func testValidateProofRejectsBadSignature() throws {
    let identity = Identity()
    let destination = try Destination(
      identity: identity, direction: .in, kind: .single, appName: "x"
    )
    let transport = Transport.unenforced()
    let link = try Link.initiate(destination: destination, transport: transport)

    // Forge a proof packet with a random, valid-length signature.
    let badSig = Data(repeating: 0xAB, count: Constants.signatureLength)
    let randomPub = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation
    let proof = Packet(
      destinationType: .link,
      packetType: .proof,
      destinationHash: link.linkID!,
      context: .lrproof,
      data: badSig + randomPub
    )

    XCTAssertThrowsError(try link.validateProof(proof)) { error in
      XCTAssertEqual(error as? Link.LinkError, .invalidSignature)
    }
  }

  func testDataRoundTripOverEstablishedLink() throws {
    let pair = try makeEstablishedLinkPair()
    let received = expectation(description: "responder received data")
    let got = Locked<Data?>(wrappedValue: nil)
    pair.responderLink.onDataReceived = { data, _ in
      got.wrappedValue = data
      received.fulfill()
    }
    try pair.initiator.send(Data("hello world".utf8))
    wait(for: [received], timeout: 1.0)
    XCTAssertEqual(got.wrappedValue, Data("hello world".utf8))
  }

  func testTeardownClosesBothSides() throws {
    let pair = try makeEstablishedLinkPair()
    let closed = expectation(description: "responder side closed")
    pair.responderLink.onClosed = { _ in closed.fulfill() }

    try pair.initiator.teardown()
    wait(for: [closed], timeout: 1.0)

    XCTAssertEqual(pair.initiator.status, .closed)
    XCTAssertEqual(pair.responderLink.status, .closed)
    XCTAssertNil(pair.responderTransport.links[pair.initiator.linkID!])
  }

  // MARK: - Helpers

  struct LinkPair {
    let initiator: Link
    let responderLink: Link
    let initiatorTransport: Transport
    let responderTransport: Transport
  }

  func makeEstablishedLinkPair() throws -> LinkPair {
    let responderIdentity = Identity()
    let responderDestination = try Destination(
      identity: responderIdentity, direction: .in, kind: .single,
      appName: "lxmf", aspects: ["delivery"]
    )
    let responderTransport = Transport.unenforced()
    responderTransport.ownerIdentity = responderIdentity
    responderTransport.register(destination: responderDestination)

    let initiatorTransport = Transport.unenforced()
    let ifaceA = LoopbackInterface(name: "A")
    let ifaceB = LoopbackInterface(name: "B")
    ifaceA.paired = ifaceB
    ifaceB.paired = ifaceA
    initiatorTransport.register(interface: ifaceA)
    responderTransport.register(interface: ifaceB)

    let link = try Link.initiate(destination: responderDestination, transport: initiatorTransport)
    let responderLink = try XCTUnwrap(responderTransport.links[link.linkID!])
    XCTAssertEqual(link.status, .active)
    XCTAssertEqual(responderLink.status, .active)
    return LinkPair(
      initiator: link,
      responderLink: responderLink,
      initiatorTransport: initiatorTransport,
      responderTransport: responderTransport
    )
  }

  func testMsgPackFloatRoundTrip() throws {
    let original = 0.12345
    let encoded = MsgPack.encodeDouble(original)
    XCTAssertEqual(encoded.count, 9)
    XCTAssertEqual(encoded[0], 0xCB)
    XCTAssertEqual(try MsgPack.decodeDouble(encoded), original)
  }
}
