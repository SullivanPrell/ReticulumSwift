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

/// IFAC on the outbound path of each interface.
///
/// Python applies IFAC centrally in `Transport.transmit`. Here each interface wraps inside
/// `send()`, so an interface that skips it makes a one-way link: the Python peer drops every frame
/// ("IFAC flag not set but should be"). These tests drive each interface's real `send()` and check
/// that the bytes on the wire are IFAC-flagged and unwrap to the original packet.
final class IFACSendPathTests: XCTestCase {

  private let netname = "ifac-send-path"

  private func makePacket() -> Packet {
    Packet(
      destinationType: .single,
      packetType: .data,
      destinationHash: Data(repeating: 0xAB, count: Constants.truncatedHashLength),
      data: Data("hello IFAC send".utf8)
    )
  }

  /// Assert `wrapped` carries the IFAC flag and unwraps (via `iface`) to `raw`.
  private func assertIfacWrapped(
    _ wrapped: Data,
    unwrapsTo raw: Data,
    via iface: any Interface,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    let w = Data(wrapped)  // rebase indices; unwrapIfac indexes absolutely
    XCTAssertEqual(
      w[0] & 0x80, 0x80,
      "IFAC flag must be set on the framed packet", file: file, line: line)
    XCTAssertNotEqual(
      w, raw,
      "framed bytes must differ from the un-wrapped packet", file: file, line: line)
    XCTAssertEqual(
      w.count, raw.count + iface.ifacSize,
      "IFAC code bytes must be inserted", file: file, line: line)
    XCTAssertEqual(
      iface.unwrapIfac(w), raw,
      "framed bytes must unwrap to the original packet", file: file, line: line)
  }

  // MARK: - SerialInterface

  func testSerialSendAppliesIfac() throws {
    let mock = MockSerialPort()
    let iface = SerialInterface(name: "S0", port: "/dev/null", transport: mock)
    configureIfacFromConfigBlock(on: iface, netname: netname)
    try iface.start()

    let raw = try makePacket().pack()
    try iface.send(makePacket())

    let framed = try XCTUnwrap(mock.writtenData.last, "send must write to the serial port")
    let wrapped = try XCTUnwrap(
      HDLC.FrameDecoder().feed(framed).first,
      "written bytes must form a complete HDLC frame")
    assertIfacWrapped(wrapped, unwrapsTo: raw, via: iface)
  }

  func testSerialSendWithoutIfacIsUnflagged() throws {
    let mock = MockSerialPort()
    let iface = SerialInterface(name: "S0", port: "/dev/null", transport: mock)
    try iface.start()  // no IFAC configured

    let raw = try makePacket().pack()
    try iface.send(makePacket())

    let framed = try XCTUnwrap(mock.writtenData.last)
    let onWire = try XCTUnwrap(HDLC.FrameDecoder().feed(framed).first)
    XCTAssertEqual(
      Data(onWire), raw,
      "without IFAC, framing must be identity (no flag, no mask)")
  }

  // MARK: - PipeInterface

  func testPipeSendAppliesIfac() throws {
    let child = PipeInterfaceTests.FakeChild()
    let iface = PipeInterface(name: "P0", command: "cat", transport: child)
    configureIfacFromConfigBlock(on: iface, netname: netname)
    try iface.start()
    defer { iface.stop() }

    let raw = try makePacket().pack()
    try iface.send(makePacket())

    let wrapped = try XCTUnwrap(
      HDLC.FrameDecoder().feed(child.written).first,
      "send must write a complete HDLC frame to the child")
    assertIfacWrapped(wrapped, unwrapsTo: raw, via: iface)
  }

  // MARK: - KISSInterface

  func testKISSSendAppliesIfac() throws {
    let mock = MockSerialPort()
    let iface = KISSInterface(name: "K0", port: "/dev/null", transport: mock)
    configureIfacFromConfigBlock(on: iface, netname: netname)
    try iface.start()

    let raw = try makePacket().pack()
    try iface.send(makePacket())

    // start() writes KISS config commands first; the data frame is last.
    let framed = try XCTUnwrap(mock.writtenData.last, "send must write to the TNC")
    let frame = try XCTUnwrap(
      KISS.FrameDecoder().feed(framed).first,
      "written bytes must form a complete KISS frame")
    XCTAssertEqual(frame.command, KISS.cmdData, "data must be sent as a CMD_DATA frame")
    assertIfacWrapped(frame.data, unwrapsTo: raw, via: iface)
  }

  // MARK: - AX25KISSInterface

  func testAX25KISSSendAppliesIfac() throws {
    let mock = MockSerialPort()
    let iface = try AX25KISSInterface(
      name: "AX0", port: "/dev/null",
      callsign: "NOCALL", ssid: 0, transport: mock)
    configureIfacFromConfigBlock(on: iface, netname: netname)
    try iface.start()

    let raw = try makePacket().pack()
    try iface.send(makePacket())

    let framed = try XCTUnwrap(mock.writtenData.last, "send must write to the TNC")
    let frame = try XCTUnwrap(
      KISS.FrameDecoder().feed(framed).first,
      "written bytes must form a complete KISS frame")
    XCTAssertEqual(frame.command, KISS.cmdData)
    // The AX.25 UI-frame header precedes the IFAC-wrapped packet (Python
    // wraps IFAC before prepending the AX.25 header).
    XCTAssertGreaterThan(frame.data.count, AX25.headerSize)
    let wrapped = Data(frame.data.dropFirst(AX25.headerSize))
    assertIfacWrapped(wrapped, unwrapsTo: raw, via: iface)
  }

  // MARK: - BackboneInterface

  func testBackboneConfigureIfacStoresKey() {
    // An interface with no stored IFAC properties would fall back to the protocol's no-op setter,
    // which discards the key.
    let iface = BackboneInterface(name: "B0", host: "127.0.0.1", port: 4242)
    XCTAssertNil(iface.ifacKey, "no IFAC before configuration")
    configureIfacFromConfigBlock(on: iface, netname: netname)
    XCTAssertNotNil(iface.ifacKey, "configureIfac must persist the key on BackboneInterface")
  }

  func testBackboneSendPathAppliesIfac() throws {
    let iface = BackboneInterface(name: "B0", host: "127.0.0.1", port: 4242)
    configureIfacFromConfigBlock(on: iface, netname: netname)

    let raw = try makePacket().pack()
    // `framePacketBytes` is the transformation `send(_:)` applies to the
    // on-wire bytes (IFAC-wrap then HDLC-frame), factored out so it's testable
    // without a live NWConnection.
    let framed = iface.framePacketBytes(raw)
    let wrapped = try XCTUnwrap(HDLC.FrameDecoder().feed(framed).first)
    assertIfacWrapped(wrapped, unwrapsTo: raw, via: iface)
  }

  func testBackboneFramePacketBytesWithoutIfacIsUnflagged() throws {
    let iface = BackboneInterface(name: "B0", host: "127.0.0.1", port: 4242)
    let raw = try makePacket().pack()
    let framed = iface.framePacketBytes(raw)
    let onWire = try XCTUnwrap(HDLC.FrameDecoder().feed(framed).first)
    XCTAssertEqual(Data(onWire), raw, "without IFAC, framing must be identity")
  }

  // MARK: - Cross-interface interop (wrap on KISS, unwrap on TCP)

  /// The IFAC key is the same for every interface with the same network name and passphrase, but
  /// its length depends on the interface class.
  ///
  /// Two classes verify each other's frames only when `ifac_size` is configured on both.
  ///
  /// Python assigns `interface.ifac_size = interface.DEFAULT_IFAC_SIZE` when the config omits the
  /// key (`Reticulum.py:917-918`): 8 for the radio family and 16 for TCP. The protocol doesn't need
  /// classes to match, because IFAC masks a frame on one interface's wire, and a relay masks it
  /// again on the next.
  func testCrossInterfaceUnwrapRequiresAMatchingConfiguredIFACSize() throws {
    // Without an explicit `ifac_size`, each class keeps its own default and the masks differ.
    let defaultsMock = MockSerialPort()
    let defaultKiss = KISSInterface(name: "K0", port: "/dev/null", transport: defaultsMock)
    configureIfacFromConfigBlock(on: defaultKiss, netname: "shared-mesh", netkey: "s3cr3t")
    try defaultKiss.start()
    let defaultTcp = TCPClientInterface(name: "T0", host: "127.0.0.1", port: 4242)
    configureIfacFromConfigBlock(on: defaultTcp, netname: "shared-mesh", netkey: "s3cr3t")

    XCTAssertEqual(defaultKiss.ifacSize, 8, "KISSInterface.py:63 — DEFAULT_IFAC_SIZE = 8")
    XCTAssertEqual(defaultTcp.ifacSize, 16, "TCPInterface.py:77 — DEFAULT_IFAC_SIZE = 16")
    XCTAssertNil(
      defaultTcp.unwrapIfac(try wrapOnKiss(defaultKiss, mock: defaultsMock)),
      "different mask lengths must not cross-verify, as in Python")

    // With `ifac_size` set on both, what an operator spanning a mixed segment must do,
    // the key derivation is identical and the frame crosses.
    let mock = MockSerialPort()
    let kiss = KISSInterface(name: "K1", port: "/dev/null", transport: mock)
    configureIfacFromConfigBlock(
      on: kiss, netname: "shared-mesh", netkey: "s3cr3t",
      sizeBits: 128)
    try kiss.start()
    let tcp = TCPClientInterface(name: "T1", host: "127.0.0.1", port: 4243)
    configureIfacFromConfigBlock(
      on: tcp, netname: "shared-mesh", netkey: "s3cr3t",
      sizeBits: 128)

    XCTAssertEqual(kiss.ifacSize, 16)
    XCTAssertEqual(tcp.ifacSize, 16)
    let raw = try makePacket().pack()
    XCTAssertEqual(
      tcp.unwrapIfac(try wrapOnKiss(kiss, mock: mock)), raw,
      "with a matching configured ifac_size the derivation is identical and the "
        + "frame unwraps")
  }

  /// Send a packet on a KISS interface and recover the IFAC-wrapped frame it put on the wire.
  private func wrapOnKiss(_ kiss: KISSInterface, mock: MockSerialPort) throws -> Data {
    try kiss.send(makePacket())
    let framed = try XCTUnwrap(mock.writtenData.last)
    return Data(try XCTUnwrap(KISS.FrameDecoder().feed(framed).first).data)
  }

  /// A wrong netkey is rejected. `ifac_size` is set explicitly on both sides so the *only*
  /// difference between them is the passphrase.
  ///
  /// Otherwise a mismatched mask length would reject the frame regardless and this would
  /// pass without testing the key at all.
  func testCrossInterfaceMismatchedNetkeyRejected() throws {
    let mock = MockSerialPort()
    let kiss = KISSInterface(name: "K0", port: "/dev/null", transport: mock)
    configureIfacFromConfigBlock(
      on: kiss, netname: "shared-mesh", netkey: "s3cr3t",
      sizeBits: 128)
    try kiss.start()

    let tcp = TCPClientInterface(name: "T0", host: "127.0.0.1", port: 4242)
    configureIfacFromConfigBlock(
      on: tcp, netname: "shared-mesh", netkey: "wrong-key",
      sizeBits: 128)
    XCTAssertEqual(kiss.ifacSize, tcp.ifacSize, "the netkey must be the only difference")

    XCTAssertNil(
      tcp.unwrapIfac(try wrapOnKiss(kiss, mock: mock)),
      "a frame wrapped with a different netkey must be rejected")
  }
}
