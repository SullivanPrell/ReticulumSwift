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

/// Empty frames on the shared-instance and TCP paths.
///
/// Python's `LocalClientInterface.send_keepalive` emits a bare `7E 7E`, an empty HDLC frame, and an
/// Android Python client on a Swift shared instance sends them. The deframer must drop them without
/// losing sync with the stream.
final class LocalInterfaceKeepaliveTests: XCTestCase {

  /// A minimal but structurally valid packet: HEADER_1, 16-byte destination, one context
  /// byte, a payload.
  ///
  /// Long enough that Python's own deframer (`frame_len > HEADER_MINSIZE`)
  /// would also pass it, so the fixtures below describe frames both stacks accept.
  private static var realPacket: Data {
    Data([0x00, 0x00]) + Data(repeating: 0xAB, count: Constants.truncatedHashLength)
      + Data([0x00]) + Data("hello".utf8)
  }

  private func decode(_ stream: Data) -> [Data] {
    HDLC.FrameDecoder().feed(stream)
  }

  // MARK: - The keepalive frame itself

  func testABareFlagPairYieldsNoFrame() {
    // `data = bytes([HDLC.FLAG])+bytes([HDLC.FLAG])` (`LocalInterface.py:198`). Python's deframer
    // discards it through `frame_len > HEADER_MINSIZE`. Here the accumulated buffer is empty, so
    // nothing reaches the transport core.
    XCTAssertEqual(
      decode(Data([HDLC.flag, HDLC.flag])), [],
      "the shared-instance keepalive is an empty frame and must be absorbed")
  }

  func testRepeatedKeepalivesYieldNoFrames() {
    XCTAssertEqual(
      decode(Data([HDLC.flag, HDLC.flag, HDLC.flag, HDLC.flag])), [],
      "keepalives arrive on a timer, so several can coalesce in one read")
  }

  func testAKeepaliveBetweenTwoRealFramesDisturbsNeither() {
    // The case that actually costs something if it's wrong. A stray flag pair mid-stream
    // must not shift the decoder's notion of where the next frame starts; if it did, every
    // subsequent packet from that peer would be garbage rather than just one.
    let stream =
      HDLC.frame(Self.realPacket)
      + Data([HDLC.flag, HDLC.flag])
      + HDLC.frame(Self.realPacket)

    XCTAssertEqual(
      decode(stream), [Self.realPacket, Self.realPacket],
      "both real frames must survive, byte-identical, either side of the "
        + "keepalive — a desync here corrupts the rest of the connection")
  }

  func testAKeepaliveSplitAcrossTwoReadsIsStillAbsorbed() {
    // `recv(4096)` boundaries fall wherever the kernel puts them, so the two flag bytes
    // routinely arrive in separate reads. The decoder is stateful precisely for this.
    let decoder = HDLC.FrameDecoder()
    XCTAssertEqual(decoder.feed(Data([HDLC.flag])), [])
    XCTAssertEqual(decoder.feed(Data([HDLC.flag])), [])
    XCTAssertEqual(
      decoder.feed(HDLC.frame(Self.realPacket)), [Self.realPacket],
      "the frame following a split keepalive must still decode")
  }

  // MARK: - Empty payloads below the deframer (`process_incoming`, 1.5.2)

  func testAnEmptyPayloadCannotBeParsedAsAPacket() {
    // `if not data: return` (`TCPInterface.py:305`, `I2PInterface.py:540`). This port has no
    // equivalent guard and needs none: the only consumer of raw interface bytes is
    // `Packet.unpack`, which rejects anything shorter than a complete header. Pinned here
    // so that the guard's absence stays justified rather than merely true.
    XCTAssertThrowsError(try Packet.unpack(Data()))
  }

  func testAFrameShorterThanAHeaderCannotBeParsedAsAPacket() {
    // Python's deframer drops these before `process_incoming` receives them (`frame_len >
    // HEADER_MINSIZE`). Here the deframer passes them on and `unpack` rejects them, so nothing
    // reaches the core either way.
    for length in 1...(Constants.headerMinSize - 1) {
      XCTAssertThrowsError(
        try Packet.unpack(Data(repeating: 0x00, count: length)),
        "a \(length)-byte frame is shorter than a header")
    }
  }

  // MARK: - `ifac_size` (`LocalInterface.py:64,364`)

  func testLocalInterfaceUsesTheSixteenByteDefaultIfacSize() {
    // Python sets `DEFAULT_IFAC_SIZE = 16` on the `Interface` base class, and both LocalInterface
    // halves use it. A Swift shared instance must agree on the IFAC field width.
    let iface = LocalInterface(name: "shared", port: 37428)
    XCTAssertEqual(
      iface.ifacSize, 16,
      "an IFAC-enabled shared instance and its clients must agree on the "
        + "code width or every frame between them fails verification")
    XCTAssertEqual(iface.ifacSize, Constants.defaultIfacSize)
  }
}
