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
import XCTest

@testable import ReticulumSwift

#if os(macOS)
  final class RNGitProcessRunnerTests: XCTestCase {

    /// `subprocess.run(…, timeout=GIT_COMMAND_TIMEOUT)`: a command that overruns is killed.
    func testACommandThatOverrunsIsKilled() {
      let started = Date()
      let runner = RNGitProcessRunner(timeout: 0.3)
      XCTAssertNil(runner.run("sleep", arguments: ["4"], in: nil))
      XCTAssertNil(runner.run(bytes: "sleep", arguments: ["4"], in: nil))
      XCTAssertLessThan(Date().timeIntervalSince(started), 3)
    }

    func testACommandInsideItsLimitAnswers() {
      let output = RNGitProcessRunner(timeout: 10).run("echo", arguments: ["done"], in: nil)
      XCTAssertEqual(output?.standardOutput, "done\n")
    }

    /// A pipe holds 64 KiB, so a command writing more than that to standard error waits until
    /// something reads it.
    func testACommandThatFloodsStandardErrorFinishes() {
      let finished = expectation(description: "the command finished")
      let answer = Locked<RNGitCommandOutput?>(wrappedValue: nil)
      DispatchQueue.global().async {
        answer.wrappedValue = RNGitProcessRunner().run(
          "sh", arguments: ["-c", "head -c 200000 /dev/zero | tr '\\0' x >&2; echo done"], in: nil)
        finished.fulfill()
      }
      wait(for: [finished], timeout: 5)
      XCTAssertEqual(answer.wrappedValue?.standardOutput, "done\n")
      XCTAssertEqual(answer.wrappedValue?.standardError.count, 200_000)
    }
  }
#endif
