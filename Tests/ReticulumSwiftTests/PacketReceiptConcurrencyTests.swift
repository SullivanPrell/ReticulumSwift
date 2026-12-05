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

/// App threads read and set a receipt's state while the `Transport` jobs loop checks it.
///
/// Run under `--sanitize=thread`: an unguarded property reports a data race.
final class PacketReceiptConcurrencyTests: XCTestCase {

  func testSetTimeoutWhileTheJobsLoopChecksIt() {
    let receipt = PacketReceipt(testHash: Data(repeating: 0x01, count: 32))
    DispatchQueue.concurrentPerform(iterations: 2) { worker in
      for round in 0..<2_000 {
        if worker == 0 {
          receipt.setTimeout(TimeInterval(60 + round))
        } else {
          receipt.checkTimeout()
        }
      }
    }
    XCTAssertEqual(receipt.getStatus(), .sent)
  }

  func testStatusReadWhileTheReceiptConcludes() {
    let receipt = PacketReceipt(testHash: Data(repeating: 0x02, count: 32))
    DispatchQueue.concurrentPerform(iterations: 2) { worker in
      if worker == 0 {
        for _ in 0..<2_000 {
          _ = (receipt.status, receipt.concludedAt, receipt.proved, receipt.rtt)
        }
      } else {
        receipt.cull()
      }
    }
    XCTAssertEqual(receipt.status, .culled)
  }
}
