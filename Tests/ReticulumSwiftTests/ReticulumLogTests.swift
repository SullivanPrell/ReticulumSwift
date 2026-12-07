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

/// Tests for `Reticulum.log()` and log-level constants.
///
/// Python reference:
///   RNS.LOG_CRITICAL = 0
///   RNS.LOG_ERROR    = 1
///   RNS.LOG_WARNING  = 2
///   RNS.LOG_NOTICE   = 3
///   RNS.LOG_INFO     = 4
///   RNS.LOG_VERBOSE  = 5
///   RNS.LOG_DEBUG    = 6
///   RNS.LOG_EXTREME  = 7
///   RNS.log(msg, level=RNS.LOG_NOTICE)
final class ReticulumLogTests: XCTestCase {

  override func setUp() {
    super.setUp()
    // Reset to defaults before each test.
    Reticulum.globalLogLevel = .notice
    Reticulum.logHandler = nil
  }

  override func tearDown() {
    Reticulum.globalLogLevel = .notice
    Reticulum.logHandler = nil
    super.tearDown()
  }

  // MARK: - Log-level integer values

  func testLogCriticalRawValue() {
    XCTAssertEqual(Reticulum.logCritical.rawValue, 0)
  }
  func testLogErrorRawValue() {
    XCTAssertEqual(Reticulum.logError.rawValue, 1)
  }
  func testLogWarningRawValue() {
    XCTAssertEqual(Reticulum.logWarning.rawValue, 2)
  }
  func testLogNoticeRawValue() {
    XCTAssertEqual(Reticulum.logNotice.rawValue, 3)
  }
  func testLogInfoRawValue() {
    XCTAssertEqual(Reticulum.logInfo.rawValue, 4)
  }
  func testLogVerboseRawValue() {
    XCTAssertEqual(Reticulum.logVerbose.rawValue, 5)
  }
  func testLogDebugRawValue() {
    XCTAssertEqual(Reticulum.logDebug.rawValue, 6)
  }
  func testLogPathingRawValue() {
    // Python: RNS.LOG_PATHING = 7 (inserted between DEBUG and EXTREME)
    XCTAssertEqual(Reticulum.logPathing.rawValue, 7)
  }
  func testLogExtremeRawValue() {
    // Python: RNS.LOG_EXTREME = 8 (shifted from 7 when LOG_PATHING was added)
    XCTAssertEqual(Reticulum.logExtreme.rawValue, 8)
  }

  // MARK: - Routing through logHandler

  func testLogHandlerReceivesMessage() {
    let received = Locked<(String, Reticulum.LogLevel)?>(wrappedValue: nil)
    Reticulum.globalLogLevel = .extreme  // allow all
    Reticulum.logHandler = { msg, lvl in received.wrappedValue = (msg, lvl) }

    Reticulum.log("hello", level: .notice)

    XCTAssertEqual(received.wrappedValue?.0, "hello")
    XCTAssertEqual(received.wrappedValue?.1, .notice)
  }

  func testLogHandlerNotCalledWhenLevelBelowThreshold() {
    let called = Locked(wrappedValue: false)
    Reticulum.globalLogLevel = .error  // only critical and error pass
    Reticulum.logHandler = { _, _ in called.wrappedValue = true }

    Reticulum.log("suppressed", level: .info)

    XCTAssertFalse(called.wrappedValue, "message below threshold must not reach the handler")
  }

  func testLogHandlerCalledForCritical() {
    let called = Locked(wrappedValue: false)
    Reticulum.globalLogLevel = .notice
    Reticulum.logHandler = { _, _ in called.wrappedValue = true }

    Reticulum.log("critical!", level: .critical)

    XCTAssertTrue(called.wrappedValue, "CRITICAL is always above any notice-or-lower threshold")
  }

  func testDefaultLevelIsNotice() {
    // The default level used when no level is supplied must be .notice
    let received = Locked<Reticulum.LogLevel?>(wrappedValue: nil)
    Reticulum.globalLogLevel = .extreme
    Reticulum.logHandler = { _, lvl in received.wrappedValue = lvl }

    Reticulum.log("no level specified")

    XCTAssertEqual(
      received.wrappedValue, .notice,
      "default log level must be .notice (mirrors Python LOG_NOTICE)")
  }

  // MARK: - Ordering

  func testLogLevelOrdering() {
    XCTAssertLessThan(Reticulum.logCritical, Reticulum.logError)
    XCTAssertLessThan(Reticulum.logError, Reticulum.logWarning)
    XCTAssertLessThan(Reticulum.logWarning, Reticulum.logNotice)
    XCTAssertLessThan(Reticulum.logNotice, Reticulum.logInfo)
    XCTAssertLessThan(Reticulum.logInfo, Reticulum.logVerbose)
    XCTAssertLessThan(Reticulum.logVerbose, Reticulum.logDebug)
    XCTAssertLessThan(Reticulum.logDebug, Reticulum.logPathing)
    XCTAssertLessThan(Reticulum.logPathing, Reticulum.logExtreme)
  }
}

// MARK: - logtimestamps

final class ReticulumLogTimestampsTests: XCTestCase {

  override func setUp() {
    super.setUp()
    Reticulum.logTimestamps = true
  }

  override func tearDown() {
    Reticulum.logTimestamps = true
    super.tearDown()
  }

  func testDefaultLogTimestampsIsTrue() {
    XCTAssertTrue(
      Reticulum.logTimestamps,
      "Python: RNS.logtimestamps = True by default")
  }

  func testConfigDefaultLogTimestampsIsTrue() {
    let cfg = ReticulumConfig.parse("")
    XCTAssertTrue(cfg.logging.logTimestamps)
  }

  func testConfigParsesLogTimestampsNo() {
    let cfg = ReticulumConfig.parse("[logging]\nlogtimestamps = No\n")
    XCTAssertFalse(cfg.logging.logTimestamps)
  }

  func testConfigParsesLogTimestampsFalse() {
    let cfg = ReticulumConfig.parse("[logging]\nlogtimestamps = False\n")
    XCTAssertFalse(cfg.logging.logTimestamps)
  }

  func testConfigParsesLogTimestampsYes() {
    let cfg = ReticulumConfig.parse("[logging]\nlogtimestamps = Yes\n")
    XCTAssertTrue(cfg.logging.logTimestamps)
  }

  func testLogTimestampsFlagCanBeSetFalse() {
    Reticulum.logTimestamps = false
    XCTAssertFalse(Reticulum.logTimestamps)
  }

  func testLogHandlerNotAffectedByTimestampFlag() {
    Reticulum.logTimestamps = false
    Reticulum.globalLogLevel = .extreme
    let received = Locked<String?>(wrappedValue: nil)
    Reticulum.logHandler = { msg, _ in received.wrappedValue = msg }
    Reticulum.log("test message", level: .notice)
    XCTAssertEqual(
      received.wrappedValue, "test message",
      "logHandler receives raw message regardless of logTimestamps")
  }
}
