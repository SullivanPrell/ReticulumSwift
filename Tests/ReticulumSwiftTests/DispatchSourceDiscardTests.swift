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

/// Discarding an unstarted dispatch source must resume it, not only cancel it.
///
/// A source from `DispatchSource.make…Source` starts suspended, and releasing a suspended object
/// traps in libdispatch, which kills the process:
///
///     BUG IN CLIENT OF LIBDISPATCH: Release of a suspended object
///
/// XCTest can't report a trap. If the helper regresses to a bare `cancel()`, this test process
/// dies. The structural test below checks that every abandon path uses the helper.
final class DispatchSourceDiscardTests: XCTestCase {

  // MARK: - The lifecycle

  /// Executes the exact sequence that traps when done wrong: create, never resume, discard,
  /// release.
  ///
  /// Passing means the process survived.
  func testDiscardingAnUnstartedSourceIsSafe() {
    for _ in 0..<64 {
      let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
      timer.schedule(deadline: .now() + 3600, repeating: .never)
      timer.setEventHandler { XCTFail("an abandoned source must never fire") }
      timer.cancelUnstarted()
      // Last reference dropped at the end of this iteration.
    }
  }

  func testDiscardCancelsTheSource() {
    let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
    timer.schedule(deadline: .now() + 3600, repeating: .never)
    timer.setEventHandler {}
    timer.cancelUnstarted()
    XCTAssertTrue(
      timer.isCancelled,
      "a discarded source must be cancelled, so it can never fire")
  }

  /// A source that was already running goes through the ordinary `cancel()`.
  ///
  /// The stored timers' `stop…()` helpers do that, and `cancelUnstarted()` must not be
  /// required there.
  func testAStartedSourceIsSafeToCancelAndRelease() {
    for _ in 0..<64 {
      let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
      timer.schedule(deadline: .now() + 3600, repeating: .never)
      timer.setEventHandler {}
      timer.resume()
      timer.cancel()
    }
  }

  // MARK: - The structural guard

  /// Every abandon path in a source-owning file goes through `cancelUnstarted()`.
  ///
  /// The lifecycle test can't see a new site that calls `cancel(); return` on an unstarted source,
  /// so this checks the source text. It covers only files that create dispatch sources, because
  /// `NWConnection.cancel()` has the same spelling and no such requirement.
  func testEveryAbandonedSourceGoesThroughTheHelper() throws {
    let sourcesDir = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()  // ReticulumSwiftTests
      .deletingLastPathComponent()  // Tests
      .deletingLastPathComponent()  // package root
      .appendingPathComponent("Sources")

    var sourceOwningFiles = 0
    var offences: [String] = []

    let walker = FileManager.default.enumerator(at: sourcesDir, includingPropertiesForKeys: nil)
    while let url = walker?.nextObject() as? URL {
      guard url.pathExtension == "swift" else { continue }
      let src = try String(contentsOf: url, encoding: .utf8)
      // Only files that build dispatch sources can abandon one. The helper's own file is
      // where `cancel()` legitimately appears bare.
      guard src.contains("DispatchSource.make"),
        url.lastPathComponent != "DispatchSourceDiscard.swift"
      else { continue }
      sourceOwningFiles += 1

      for (index, line) in src.components(separatedBy: .newlines).enumerated() {
        let code = line.trimmingCharacters(in: .whitespaces)
        guard !code.hasPrefix("//"), !code.hasPrefix("///"), !code.hasPrefix("*") else {
          continue
        }
        // The abandon shape: cancel and bail out in the same breath.
        guard code.contains(".cancel()"), code.contains("return") else { continue }
        guard !code.contains("cancelUnstarted()") else { continue }
        offences.append("  \(url.lastPathComponent):\(index + 1) — \(code)")
      }
    }

    XCTAssertGreaterThan(
      sourceOwningFiles, 4,
      "the guard found only \(sourceOwningFiles) dispatch-source-owning "
        + "file(s) — it has stopped checking what it was written for")

    XCTAssertTrue(
      offences.isEmpty,
      """
      \(offences.count) site(s) cancel and abandon a dispatch source without \
      resuming it:
      \(offences.joined(separator: "\n"))
      A source from DispatchSource.make…Source starts suspended, and releasing a \
      suspended object traps in libdispatch — "Release of a suspended object" — \
      killing the process, not reporting a failure. Use `source.cancelUnstarted()`.
      """)
  }
}
