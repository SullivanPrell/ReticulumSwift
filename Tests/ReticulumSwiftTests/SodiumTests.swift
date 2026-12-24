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

final class SodiumTests: XCTestCase {
  // Signature from RNS 1.6.2's `Identity.sign`, with the private key bytes 0 through 63.
  func testIdentitySignsPythonsBytes() throws {
    let identity = try Identity(privateKeyBytes: Data(0..<64))
    XCTAssertEqual(
      try identity.sign(Data("libsodium".utf8)).hexString,
      "d9713638fb368918a66e9fd3470e7e0a9618ef44ed30ee6855da2d10fead8f32"
        + "6d9054bad7166abe425f21125a5d16edb9c6384a55e6390990d6cccaf4b2ff02")
  }

  // A C function reads a fixed length, so a short input must stop before it gets there.
  func testWrongLengthInputsAreRejected() throws {
    let identity = Identity()
    let message = Data("message".utf8)
    let signature = try identity.sign(message)
    XCTAssertTrue(identity.validate(signature: signature, for: message))
    XCTAssertTrue(
      identity.validate(signature: (Data([0]) + signature).dropFirst(), for: message), "a slice")
    for bad in [Data(), signature.dropLast(), signature + Data([0])] {
      XCTAssertFalse(identity.validate(signature: bad, for: message), "\(bad.count) bytes")
    }
    for count in [0, 31, 33] {
      XCTAssertThrowsError(
        try identity.encrypt(message, ratchetPublicKey: Data(repeating: 9, count: count)))
    }
  }

  // Python's `exchange` raises on a low-order key, whose shared secret is all zeros.
  func testLowOrderPeerKeysAreRejected() throws {
    let identity = Identity()
    for peer in [Data(count: 32), Data([1]) + Data(count: 31)] {
      XCTAssertThrowsError(try identity.encrypt(Data("message".utf8), ratchetPublicKey: peer))
      XCTAssertThrowsError(try identity.decrypt(peer + Data(count: 64)))
    }
  }
}
