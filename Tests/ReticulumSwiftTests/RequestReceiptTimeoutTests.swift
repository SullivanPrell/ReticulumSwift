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

/// A request's fixed timeout stops applying once its response starts arriving.
///
/// A page can take longer to transfer than the request timeout. Python disarms the timeout when the
/// response enters RECEIVING, and the Resource's own watchdog finishes the transfer (RNS/Link.py
/// `RequestReceipt.response_resource_progress`).
final class RequestReceiptTimeoutTests: XCTestCase {

  private func makeReceipt(timeout: TimeInterval) -> RequestReceipt {
    RequestReceipt(
      requestID: Data([0xAB, 0xCD]), path: "/page/index.mu",
      requestSize: 8, timeout: timeout)
  }

  /// With no response at all, the fixed timeout fires.
  func testTimeoutFiresWhenNoResponseArrives() {
    let receipt = makeReceipt(timeout: 0.2)
    let failed = expectation(description: "timeout fired")
    receipt.onFailed = { reason, _ in
      XCTAssertEqual(reason, "timeout")
      failed.fulfill()
    }
    wait(for: [failed], timeout: 2.0)
    XCTAssertTrue(receipt.isFailed)
  }

  /// Once the response begins arriving as a Resource, the request timeout is disarmed.
  ///
  /// It doesn't fire even well past the original deadline, because the Resource watchdog
  /// governs the transfer from here.
  func testResponseResourceStartDisarmsRequestTimeout() {
    let receipt = makeReceipt(timeout: 0.2)
    let failReason = Locked<String?>(wrappedValue: nil)
    receipt.onFailed = { reason, _ in failReason.wrappedValue = reason }

    // Response Resource begins arriving before the 0.2 s deadline.
    receipt.beginReceivingResponse()

    // Wait well past the original timeout.
    let waited = expectation(description: "waited past timeout")
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.6) { waited.fulfill() }
    wait(for: [waited], timeout: 2.0)

    XCTAssertNil(
      failReason.wrappedValue,
      "request timeout must not fire once the response Resource has started")
    XCTAssertFalse(receipt.isFailed)

    // The (arbitrarily long) transfer then completes normally.
    let ready = expectation(description: "response delivered")
    receipt.onResponse = { data, _ in
      XCTAssertEqual(data, Data("big page".utf8))
      ready.fulfill()
    }
    receipt.deliverReady(Data("big page".utf8))
    wait(for: [ready], timeout: 1.0)
    XCTAssertTrue(receipt.isReady)
  }

  /// A response Resource that stalls after it started must conclude the receipt as failed.
  ///
  /// The request timeout is disarmed by then, so Link wires the resource's onFailed to `fail`.
  func testFailAfterReceivingStartConcludesReceipt() {
    let receipt = makeReceipt(timeout: 30)  // long, not the trigger here
    receipt.beginReceivingResponse()
    let failed = expectation(description: "explicit fail concludes receipt")
    receipt.onFailed = { _, _ in failed.fulfill() }
    receipt.fail("response resource transfer failed (failed)")
    wait(for: [failed], timeout: 1.0)
    XCTAssertTrue(receipt.isFailed)
  }
}
