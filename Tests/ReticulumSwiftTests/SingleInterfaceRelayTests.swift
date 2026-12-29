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

/// A transport node with one interface relays between the neighbors it hears there.
///
/// Two radios out of each other's range meet through a third in the middle, which hears both on
/// its only interface. Python never compares the outbound interface with the receiving one
/// (`Transport.py:1741-1752`, `:2439-2491`), and repeats link traffic when both sides share an
/// interface (`:2515-2520`).
final class SingleInterfaceRelayTests: XCTestCase {

  private final class Port: Interface, @unchecked Sendable {
    let name: String
    var bitrate: Int
    var isOnline = true
    let sharedMedium: Bool
    var inboundHandler: (@Sendable (Packet, any Interface) -> Void)?
    private(set) var sent: [Packet] = []
    init(_ name: String, bitrate: Int = 0, sharedMedium: Bool = false) {
      self.name = name
      self.bitrate = bitrate
      self.sharedMedium = sharedMedium
    }
    func start() throws {}
    func stop() {}
    func send(_ packet: Packet) throws { sent.append(packet) }
    func take() -> [Packet] {
      defer { sent = [] }
      return sent
    }
  }

  private let relay = Transport.unstamped()
  private let radio = Port("radio", sharedMedium: true)

  override func setUp() {
    relay.transportEnabled = true
  }

  private func destination() throws -> Destination {
    try Destination(
      identity: Identity(), direction: .in, kind: .single, appName: "relay", aspects: ["one"])
  }

  func testAnAnnounceIsRepeatedOnTheInterfaceItArrivedOn() throws {
    relay.register(interface: radio)
    let announce = try Announce.make(for: destination())
    radio.inboundHandler?(announce, radio)

    // After the random window (`Transport.py:2712`), and once more after the grace time
    // (`:978-980`).
    let now = Date().timeIntervalSince1970
    relay.processAnnounceRetries(now: now + Transport.pathfinderRW)
    let first = radio.take()
    XCTAssertEqual(first.map(\.destinationHash), [announce.destinationHash])
    XCTAssertEqual(first.first?.hops, 1)
    XCTAssertEqual(first.first?.transportID, relay.transportInstanceID)
    relay.processAnnounceRetries(now: now + 60)
    XCTAssertEqual(radio.take().count, 1)
    relay.processAnnounceRetries(now: now + 120)
    relay.processAnnounceRetries(now: now + 180)
    XCTAssertEqual(radio.take().count, 0)
  }

  func testDataIsRelayedOnTheInterfaceItArrivedOn() throws {
    relay.register(interface: radio)
    let destination = try destination()
    radio.inboundHandler?(try Announce.make(for: destination), radio)
    _ = radio.take()

    let packet = Packet(
      headerType: .type2, transportType: .transport, destinationType: .single, packetType: .data,
      transportID: relay.transportInstanceID, destinationHash: destination.hash,
      data: try destination.encrypt(Data("across the hill".utf8)))
    radio.inboundHandler?(packet, radio)

    let sent = radio.take()
    XCTAssertEqual(sent.map(\.data), [packet.data])
    XCTAssertEqual(sent.first?.headerType, .type1)
  }

  func testALinkIsRelayedOnTheInterfaceItsRequestArrivedOn() throws {
    relay.register(interface: radio)
    let destination = try destination()
    destination.acceptsLinks = true
    let responder = Transport.unenforced()
    let far = Port("far")
    responder.register(interface: far)
    responder.register(destination: destination)
    let announce = try Announce.make(for: destination)
    radio.inboundHandler?(announce, radio)

    let initiator = Transport.unenforced()
    let near = Port("near")
    initiator.register(interface: near)
    relay.processAnnounceRetries(now: Date().timeIntervalSince1970 + Transport.pathfinderRW)
    for packet in radio.take() { near.inboundHandler?(packet, near) }
    let peer = try Destination(
      identity: XCTUnwrap(initiator.recall(identity: destination.hash)), direction: .out,
      kind: .single, appName: "relay", aspects: ["one"])
    let link = try Link.initiate(destination: peer, transport: initiator)

    // Both ends hear only the relay, and the relay hears both on its one radio.
    for _ in 0..<4 {
      for packet in near.take() + far.take() { radio.inboundHandler?(packet, radio) }
      for packet in radio.take() {
        far.inboundHandler?(packet, far)
        near.inboundHandler?(packet, near)
      }
    }
    XCTAssertEqual(link.status, .active)
  }

  /// Every client of one TCP server has the server's name (`TCPInterface.py:590`), and Python
  /// keeps its announce state on each interface object.
  func testInterfacesThatShareANameHaveTheirOwnAnnounceState() throws {
    let clients = (0..<3).map { _ in Port("Client on hub", bitrate: 100_000) }
    for client in clients { relay.register(interface: client) }
    clients[0].inboundHandler?(try Announce.make(for: destination()), clients[0])
    XCTAssertEqual(clients.map(\.sent.count), [0, 1, 1])

    let now = Date().timeIntervalSince1970
    relay.processAnnounceRetries(now: now + 60)
    relay.processAnnounceRetries(now: now + 120)
    XCTAssertEqual(clients.map(\.sent.count), [2, 2, 2])
  }
}
