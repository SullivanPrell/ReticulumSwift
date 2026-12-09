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

/// Registering and removing request handlers from several threads at once.
///
/// An app registers handlers from whatever thread it is on while a link thread looks them
/// up, so `Destination.requestHandlers` needs a lock around its read-modify-write. Run
/// under ThreadSanitizer.
final class RequestHandlerConcurrencyTests: XCTestCase {

  func testConcurrentRegistrationsKeepEveryHandler() throws {
    let dest = try Destination(
      identity: Identity(), direction: .in, kind: .single,
      appName: "test", aspects: ["concurrent"])
    let workers = 8
    let perWorker = 200
    DispatchQueue.concurrentPerform(iterations: workers) { w in
      for i in 0..<perWorker {
        dest.registerRequestHandler(path: "/w\(w)/\(i)", allow: .all) { _, _, _, _, _ in nil }
        dest.registerNativeRequestHandler(path: "/tmp/\(w)/\(i)") { _, _, _, _, _ in .nil }
        dest.deregisterRequestHandler(path: "/tmp/\(w)/\(i)")
        _ = dest.requestHandlers[Hashes.truncatedHash(Data("/w0/0".utf8))]
      }
    }
    XCTAssertEqual(dest.requestHandlers.count, workers * perWorker)
  }
}
