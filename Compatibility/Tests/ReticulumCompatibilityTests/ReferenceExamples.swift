//===----------------------------------------------------------------------===//
// Copyright (c) 2026 ReticulumSwift contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import Foundation
import Testing

/// Every example in the reference implementation, run unmodified against ReticulumSwift.
@Suite("Reference examples", .serialized, .timeLimit(.minutes(3)))
struct ReferenceExamples {

  @Test("Every example in the reference has a test")
  func coverage() throws {
    let scripts = try FileManager.default.contentsOfDirectory(
      atPath: PythonExample.examples.path)
    #expect(
      Set(scripts.filter { $0.hasSuffix(".py") }) == [
        "Announce.py", "Broadcast.py", "Buffer.py", "Channel.py", "Echo.py",
        "ExampleInterface.py", "Filetransfer.py", "Identify.py", "Link.py", "Minimal.py",
        "Ratchets.py", "Request.py", "Resource.py", "Speedtest.py",
      ])
  }
}

/// Returns the first value `read` produces, reading until the test's time limit.
func eventually<Value>(_ read: () throws -> Value?) async throws -> Value {
  while true {
    if let value = try read() { return value }
    try await Task.sleep(for: .milliseconds(50))
  }
}
