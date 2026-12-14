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

/// `Transport.onLinkRequest` reports each link request no local destination answers, so a host
/// can tell that someone tried to reach a destination it relays for, such as a suspended
/// shared-instance client's.
final class LinkRequestHookTests: XCTestCase {

  private final class RecordingInterface: Interface, @unchecked Sendable {
    var name: String
    var bitrate: Int = 0
    var isOnline: Bool = true
    var inboundHandler: (@Sendable (Packet, any Interface) -> Void)?
    init(name: String) { self.name = name }
    func start() throws {}
    func stop() {}
    func send(_ packet: Packet) throws {}
  }

  private final class Seen: @unchecked Sendable {
    var requests: [(destination: Data, linkID: Data)] = []
  }

  private var transport: Transport!
  private var wire: RecordingInterface!

  override func setUp() {
    transport = Transport.unenforced()
    wire = RecordingInterface(name: "wire")
    transport.register(interface: wire)
  }

  override func tearDown() {
    transport = nil
    wire = nil
  }

  private func linkRequest(to destination: Data) throws -> Packet {
    let keys =
      Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation
      + Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
    return try Packet.unpack(
      Packet(
        destinationType: .single, packetType: .linkRequest, destinationHash: destination,
        data: keys
      ).pack())
  }

  func testARequestNobodyHereAnswersIsReportedWithItsLinkID() throws {
    let seen = Seen()
    transport.onLinkRequest = { seen.requests.append(($0, $1)) }
    let elsewhere = Data(repeating: 0xAB, count: 16)
    let request = try linkRequest(to: elsewhere)
    wire.inboundHandler?(request, wire)

    let expected = Hashes.truncatedHash(
      try Link.linkIDHashable(for: request, dataLength: request.data.count))
    XCTAssertEqual(seen.requests.map(\.destination), [elsewhere])
    XCTAssertEqual(seen.requests.map(\.linkID), [expected])
  }

  func testARequestALocalDestinationAnswersIsNotReported() throws {
    let seen = Seen()
    transport.onLinkRequest = { seen.requests.append(($0, $1)) }
    let local = try Destination(
      identity: Identity(), direction: .in, kind: .single, appName: "test", aspects: ["hook"])
    transport.register(destination: local)
    wire.inboundHandler?(try linkRequest(to: local.hash), wire)
    XCTAssertTrue(seen.requests.isEmpty)
  }
}
