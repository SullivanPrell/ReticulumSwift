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

/// The rnsh client half, pinned against bytes Python's `RNS/Utilities/rnsh/protocol.py` encodes.
final class RNSHClientSessionTests: XCTestCase {
  // Python: StreamDataMessage(1, bz2.compress(b"total 0\n" * 12), False, True).pack()
  private let pyCompressedStdout = hex(
    "4001425a68393141592653597f87d09d00002fd98000104000400020048400200020a540d0860365d2e1"
      + "6178b458585f1772453850907f87d09d")
  // Python: StreamDataMessage(0, b"ls\r", False, False).pack()
  private let pyStdin = hex("00006c730d")
  // Python: ExecuteCommandMesssage(None, False, False, False, None, "xterm-256color", 24, 80, 0, 0)
  private let pyExecTTY = hex("9ac0c2c2c2c0ae787465726d2d323536636f6c6f7218500000")
  // Python: ExecuteCommandMesssage(["uname", "-a"], False, False, False, None, "dumb", 24, 80, 0, 0)
  private let pyExecCommand = hex("9a92a5756e616d65a22d61c2c2c2c0a464756d6218500000")
  // Python: VersionInfoMessage("0.1.7")
  private let pyVersion = hex("92a5302e312e3701")
  // Python: WindowSizeMessage(40, 120, 0, 0)
  private let pyWindowSize = hex("9428780000")
  // Python: ErrorMessage("Identity is not allowed.", True, None)
  private let pyError = hex("93b84964656e74697479206973206e6f7420616c6c6f7765642ec3c0")
  // Python: CommandExitedMessage(3)
  private let pyExited = hex("03")

  private var outlet: MockChannelOutlet!
  private var channel: Channel!
  private var box = EventBox()
  private var events: [RNSHClientSession.Event] { box.events }
  private var inboundSequence: UInt16 = 0

  override func setUp() {
    outlet = MockChannelOutlet()
    channel = Channel(outlet: outlet)
    box = EventBox()
    inboundSequence = 0
  }

  private func makeSession(_ command: RNSHClientSession.Command) throws -> RNSHClientSession {
    let box = box
    return try RNSHClientSession(channel: channel, command: command, clientVersion: "0.1.7") {
      box.append($0)
    }
  }

  private static let tty = RNSHClientSession.Command(
    cmdline: nil, term: "xterm-256color", rows: 24, cols: 80)

  /// Messages the session sent, as (type, payload).
  private var sent: [(UInt16, Data)] {
    outlet.sentPackets.map { raw in
      let bytes = [UInt8](raw)
      return (UInt16(bytes[0]) << 8 | UInt16(bytes[1]), Data(bytes.dropFirst(6)))
    }
  }

  /// Delivers a server message the way the link would.
  private func receive(_ type: Int, _ payload: Data) {
    var raw = Data()
    for value in [
      UInt16(RNSHProtocol.makeMessageType(type)), inboundSequence, UInt16(payload.count),
    ] {
      raw.append(contentsOf: [UInt8(value >> 8), UInt8(value & 0xFF)])
    }
    raw.append(payload)
    inboundSequence &+= 1
    channel.receive(raw)
  }

  func testStartSendsOnlyTheVersion() throws {
    let session = try makeSession(Self.tty)
    try session.start()
    XCTAssertEqual(sent.map(\.0), [RNSHProtocol.makeMessageType(5)])
    XCTAssertEqual(sent.first?.1, pyVersion)
  }

  /// The server ignores a command that arrives before the version exchange (`session.py:376-389`).
  func testCommandFollowsTheServerVersion() throws {
    let session = try makeSession(Self.tty)
    try session.start()
    receive(5, pyVersion)
    XCTAssertEqual(events, [.connected(serverVersion: "0.1.7")])
    XCTAssertEqual(sent.count, 2)
    XCTAssertEqual(sent[1].0, RNSHProtocol.makeMessageType(3))
    XCTAssertEqual(sent[1].1, pyExecTTY)
  }

  /// Pixel sizes go out as 0: the server packs all four with `struct.pack("HHHH")` and a
  /// `None` silently skips the resize (`process.py:194-205`, `session.py:351-356`).
  func testCommandRunsOnATerminalWithPixelSizes() throws {
    let session = try makeSession(
      .init(cmdline: ["uname", "-a"], term: "dumb", rows: 24, cols: 80))
    try session.start()
    receive(5, pyVersion)
    XCTAssertEqual(sent.dropFirst().map(\.1), [pyExecCommand])
  }

  /// Python's server bz2-compresses any output chunk that shrinks (`session.py:227-276`).
  func testCompressedOutputIsDecompressed() throws {
    let session = try makeSession(Self.tty)
    try session.start()
    receive(5, pyVersion)
    receive(4, pyCompressedStdout)
    XCTAssertEqual(events.last, .output(Data(String(repeating: "total 0\n", count: 12).utf8)))
  }

  func testInputMatchesPython() throws {
    let session = try makeSession(Self.tty)
    try session.start()
    receive(5, pyVersion)
    session.send(Data("ls\r".utf8))
    XCTAssertEqual(sent.last?.1, pyStdin)
  }

  func testLongInputIsSplitToFitTheChannel() throws {
    let session = try makeSession(Self.tty)
    try session.start()
    receive(5, pyVersion)
    let input = Data((0..<1500).map { UInt8($0 % 251) })
    session.send(input)
    let chunks = sent.dropFirst(2).map(\.1)
    XCTAssertGreaterThan(chunks.count, 1)
    XCTAssertTrue(chunks.allSatisfy { $0.count <= channel.mdu })
    XCTAssertEqual(Data(chunks.flatMap { $0.dropFirst(2) }), input)
  }

  func testResizeMatchesPython() throws {
    let session = try makeSession(Self.tty)
    try session.start()
    receive(5, pyVersion)
    session.resize(rows: 40, cols: 120)
    XCTAssertEqual(sent.last?.0, RNSHProtocol.makeMessageType(2))
    XCTAssertEqual(sent.last?.1, pyWindowSize)
  }

  func testExitAndErrorAreReported() throws {
    let session = try makeSession(Self.tty)
    try session.start()
    receive(6, pyError)
    receive(7, pyExited)
    XCTAssertEqual(
      events, [.error("Identity is not allowed.", fatal: true), .exited(3)])
  }

  /// A server that never identifies us drops the version silently (`session.py:369-373`).
  func testNoServerVersionTimesOut() throws {
    let timedOut = expectation(description: "timeout")
    let box = EventBox()
    let watched = try RNSHClientSession(
      channel: Channel(outlet: MockChannelOutlet()), command: Self.tty, clientVersion: "0.1.7"
    ) {
      box.append($0)
      timedOut.fulfill()
    }
    try watched.start(versionTimeout: 0.05)
    wait(for: [timedOut], timeout: 2)
    XCTAssertEqual(box.events, [.error("The server didn't answer.", fatal: true)])
  }
}

private final class EventBox: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: [RNSHClientSession.Event] = []
  var events: [RNSHClientSession.Event] { lock.withLock { stored } }
  func append(_ event: RNSHClientSession.Event) { lock.withLock { stored.append(event) } }
}

private func hex(_ string: String) -> Data {
  var data = Data()
  var index = string.startIndex
  while index < string.endIndex {
    let next = string.index(index, offsetBy: 2)
    data.append(UInt8(string[index..<next], radix: 16)!)
    index = next
  }
  return data
}
