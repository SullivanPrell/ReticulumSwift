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

final class LinkIdentifyTests: XCTestCase {

  func testInitiatorCanIdentifyToResponder() throws {
    let srcIdentity = Identity()
    let dstIdentity = Identity()
    let dst = try Destination(
      identity: dstIdentity,
      direction: .in,
      kind: .single,
      appName: "test",
      aspects: []
    )

    let tA = Transport.unenforced()
    let tB = Transport.unenforced()
    let iA = LoopbackInterface(name: "A")
    let iB = LoopbackInterface(name: "B")
    iA.paired = iB
    iB.paired = iA
    tA.register(interface: iA)
    tB.register(interface: iB)
    tB.register(destination: dst)
    tB.ownerIdentity = dstIdentity

    let linkEstablished = expectation(description: "link established")
    let identified = expectation(description: "remote identified")
    let identifiedIdentity = Locked<Identity?>(wrappedValue: nil)

    // Must set destination callback BEFORE initiating, because loopback is
    // synchronous.
    dst.onLinkEstablished = { responderLink in
      responderLink.onRemoteIdentified = { _, identity in
        identifiedIdentity.wrappedValue = identity
        identified.fulfill()
      }
    }

    let link = try Link.initiate(destination: dst, transport: tA)
    link.onEstablished = { l in
      linkEstablished.fulfill()
      try? l.identify(as: srcIdentity)
    }

    wait(for: [linkEstablished, identified], timeout: 2)
    XCTAssertNotNil(identifiedIdentity.wrappedValue)
    XCTAssertEqual(identifiedIdentity.wrappedValue?.publicKeyBytes, srcIdentity.publicKeyBytes)
  }

  func testIdentifyOnlyWorksForInitiator() throws {
    let dstIdentity = Identity()
    let dst = try Destination(
      identity: dstIdentity,
      direction: .in,
      kind: .single,
      appName: "test",
      aspects: []
    )
    let tA = Transport.unenforced()
    let iA = LoopbackInterface(name: "A")
    let iB = LoopbackInterface(name: "B")
    iA.paired = iB
    iB.paired = iA
    let tB = Transport.unenforced()
    tA.register(interface: iA)
    tB.register(interface: iB)
    tB.register(destination: dst)
    tB.ownerIdentity = dstIdentity

    let responderLink = Locked<Link?>(wrappedValue: nil)
    dst.onLinkEstablished = { l in responderLink.wrappedValue = l }

    let link = try Link.initiate(destination: dst, transport: tA)
    let initiatorEstablished = Locked(wrappedValue: false)
    link.onEstablished = { _ in initiatorEstablished.wrappedValue = true }

    // Wait a tick for synchronous loopback to complete.
    XCTAssertTrue(initiatorEstablished.wrappedValue || link.status == .active)

    // Responder should throw if it tries to identify.
    if let rLink = responderLink.wrappedValue {
      XCTAssertThrowsError(try rLink.identify(as: dstIdentity))
    }
  }

  func testIdentifySignatureVerification() throws {
    // Tampered identify packet shouldn't set remoteIdentity.
    let srcIdentity = Identity()
    let dstIdentity = Identity()
    let dst = try Destination(
      identity: dstIdentity,
      direction: .in,
      kind: .single,
      appName: "test",
      aspects: []
    )
    let tA = Transport.unenforced()
    let tB = Transport.unenforced()
    let iA = LoopbackInterface(name: "A")
    let iB = LoopbackInterface(name: "B")
    iA.paired = iB
    iB.paired = iA
    tA.register(interface: iA)
    tB.register(interface: iB)
    tB.register(destination: dst)
    tB.ownerIdentity = dstIdentity

    let responderLink = Locked<Link?>(wrappedValue: nil)
    dst.onLinkEstablished = { l in responderLink.wrappedValue = l }

    let link = try Link.initiate(destination: dst, transport: tA)
    // With synchronous loopback, link is established immediately.

    // Manually send a tampered LINKIDENTIFY packet (wrong pubkey / invalid sig).
    guard let rLink = responderLink.wrappedValue else {
      XCTFail("no responder link")
      return
    }
    let tampered = srcIdentity.publicKeyBytes + Data(count: 64)  // zero signature
    try? link.send(tampered, context: .linkIdentify)

    // Give it a moment to process.
    Thread.sleep(forTimeInterval: 0.1)
    XCTAssertNil(rLink.remoteIdentity)
  }
}
