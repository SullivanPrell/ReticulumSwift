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

/// `onEstablished` fires once per link, even when it is set while the link is going active.
///
/// The initiator marks the link active, sends the LRRTT, then fires the callback. Setting the
/// callback in that window replayed it from the setter and fired it again from `validateProof`.
final class LinkEstablishedOnceTests: XCTestCase {

  private final class CaptureInterface: Interface, @unchecked Sendable {
    var name: String
    var bitrate: Int = 0
    var isOnline: Bool = true
    var inboundHandler: (@Sendable (Packet, any Interface) -> Void)?
    let sent = Locked<[Packet]>(wrappedValue: [])
    let onSend = Locked<(@Sendable (Packet) -> Void)?>(wrappedValue: nil)
    init(name: String) { self.name = name }
    func start() throws {}
    func stop() {}
    func send(_ packet: Packet) throws {
      let copy = try Packet.unpack(try packet.pack())
      sent.withLock { $0.append(copy) }
      onSend.wrappedValue?(copy)
    }
  }

  func testACallbackSetWhileTheLinkGoesActiveFiresOnce() throws {
    let responderIdentity = Identity()
    let destination = try Destination(
      identity: responderIdentity, direction: .in, kind: .single, appName: "once")
    let responderTransport = Transport.unenforced()
    responderTransport.ownerIdentity = responderIdentity
    responderTransport.register(destination: destination)
    let responderInterface = CaptureInterface(name: "R")
    responderTransport.register(interface: responderInterface)

    let initiatorTransport = Transport.unenforced()
    let initiatorInterface = CaptureInterface(name: "I")
    initiatorTransport.register(interface: initiatorInterface)

    let link = try Link.initiate(destination: destination, transport: initiatorTransport)
    let request = try XCTUnwrap(initiatorInterface.sent.wrappedValue.first)
    responderInterface.inboundHandler?(request, responderInterface)
    let proof = try XCTUnwrap(
      responderInterface.sent.wrappedValue.first { $0.context == .lrproof })

    let fired = Locked(wrappedValue: 0)
    initiatorInterface.onSend.wrappedValue = { packet in
      guard packet.context == .lrrtt else { return }
      link.onEstablished = { _ in fired.withLock { $0 += 1 } }
    }
    initiatorInterface.inboundHandler?(proof, initiatorInterface)

    XCTAssertEqual(link.status, .active)
    XCTAssertEqual(fired.wrappedValue, 1)
  }

  func testACallbackSetAfterTheLinkIsActiveReplays() throws {
    let responderIdentity = Identity()
    let destination = try Destination(
      identity: responderIdentity, direction: .in, kind: .single, appName: "once")
    let responderTransport = Transport.unenforced()
    responderTransport.ownerIdentity = responderIdentity
    responderTransport.register(destination: destination)
    let responderInterface = CaptureInterface(name: "R")
    responderTransport.register(interface: responderInterface)
    let initiatorTransport = Transport.unenforced()
    let initiatorInterface = CaptureInterface(name: "I")
    initiatorTransport.register(interface: initiatorInterface)

    let link = try Link.initiate(destination: destination, transport: initiatorTransport)
    let request = try XCTUnwrap(initiatorInterface.sent.wrappedValue.first)
    responderInterface.inboundHandler?(request, responderInterface)
    let proof = try XCTUnwrap(
      responderInterface.sent.wrappedValue.first { $0.context == .lrproof })
    initiatorInterface.inboundHandler?(proof, initiatorInterface)
    XCTAssertEqual(link.status, .active)

    let fired = Locked(wrappedValue: 0)
    link.onEstablished = { _ in fired.withLock { $0 += 1 } }
    XCTAssertEqual(fired.wrappedValue, 1)
  }
}
