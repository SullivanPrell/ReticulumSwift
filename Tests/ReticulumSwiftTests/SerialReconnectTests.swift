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

/// Python detects device loss from its blocking read loop raising, then redials forever at 5 s:
/// `SerialInterface.py:196-221`, `KISSInterface.py:365-380`, `AX25KISSInterface.py:378-393`,
/// `RNodeInterface.py:1155-1187`—and an RNode even retries a failed *initial* open in a
/// daemon thread (`:354-361`). The port had no equivalent at any layer: the transport seams had
/// no error surface, `POSIXSerialPort` silently discarded device-gone reads and never checked
/// `write()`'s -1, no serial-family interface ever went offline except explicit `stop()`, and
/// the `reconnectWait` constants were dead code pinned by constant-value tests. After a USB
/// flap the interface stayed Up with growing TX counters while every packet went into a dead
/// fd—where a Python node resumes within ~5 s.
final class SerialReconnectTests: XCTestCase {

  private struct DeviceGone: Error {}

  private final class FlappableSerialPort: SerialPortTransport {
    var isOpen = false
    var onTransportError: (@Sendable (Error) -> Void)?
    var failWrites = false
    var failNextOpens = 0
    private(set) var openCount = 0
    private(set) var readCallback: ((Data) -> Void)?

    func open(
      port: String, baudRate: Int, dataBits: Int,
      parity: SerialParity, stopBits: Int
    ) throws {
      openCount += 1
      if failNextOpens > 0 {
        failNextOpens -= 1
        throw DeviceGone()
      }
      isOpen = true
    }
    func close() { isOpen = false }
    @discardableResult func write(_ data: Data) throws -> Int {
      if failWrites {
        let error = DeviceGone()
        onTransportError?(error)
        throw error
      }
      return data.count
    }
    func setReadCallback(_ callback: @escaping (Data) -> Void) { readCallback = callback }

    /// The USB cable is yanked: the read side reports the device gone.
    func flap() {
      isOpen = false
      onTransportError?(DeviceGone())
    }
  }

  private func makePacket() -> Packet {
    Packet(
      destinationType: .single, packetType: .data,
      destinationHash: Data(repeating: 0x0A, count: 16),
      context: .none, data: Data(repeating: 0xFF, count: 8))
  }

  // MARK: - Loss is noticed

  func testDeviceLossTakesASerialInterfaceOffline() throws {
    let port = FlappableSerialPort()
    let iface = SerialInterface(name: "ser", port: "/dev/test", transport: port)
    try iface.start()
    XCTAssertTrue(iface.isOnline)

    port.flap()
    XCTAssertFalse(
      iface.isOnline,
      """
      the interface stayed Up after its device vanished — Python's read loop \
      raises and sets online = False (SerialInterface.py:196-200); an Up \
      interface with a dead fd silently blackholes everything Transport \
      routes to it, while rnstatus shows healthy growing counters
      """)
  }

  func testDeviceLossTakesAKISSInterfaceOffline() throws {
    let port = FlappableSerialPort()
    let iface = KISSInterface(name: "kiss", port: "/dev/test", transport: port)
    try iface.start()
    XCTAssertTrue(iface.isOnline)
    port.flap()
    XCTAssertFalse(iface.isOnline, "KISSInterface.py:365-369 — same loop, same teardown")
  }

  func testDeviceLossTakesAnAX25InterfaceOffline() throws {
    let port = FlappableSerialPort()
    let iface = try AX25KISSInterface(
      name: "ax25", port: "/dev/test",
      callsign: "NO1CLL", ssid: 0, transport: port)
    try iface.start()
    XCTAssertTrue(iface.isOnline)
    port.flap()
    XCTAssertFalse(iface.isOnline, "AX25KISSInterface.py:378-382 — same loop, same teardown")
  }

  // MARK: - Loss is recovered from

  func testASerialInterfaceRedialsAfterLoss() throws {
    let port = FlappableSerialPort()
    let iface = SerialInterface(name: "ser", port: "/dev/test", transport: port)
    iface.reconnectWait = 0.05
    try iface.start()
    port.flap()

    let deadline = Date().addingTimeInterval(2.0)
    while !iface.isOnline && Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
    XCTAssertTrue(
      iface.isOnline,
      "no redial ever happened — Python's reconnect_port loop retries every "
        + "5 s until the device answers (SerialInterface.py:203-221)")
    XCTAssertGreaterThanOrEqual(port.openCount, 2, "recovery requires a fresh open")
    iface.stop()
  }

  func testTheRedialLoopSurvivesFailedAttempts() throws {
    let port = FlappableSerialPort()
    let iface = SerialInterface(name: "ser", port: "/dev/test", transport: port)
    iface.reconnectWait = 0.05
    try iface.start()
    port.failNextOpens = 2
    port.flap()

    let deadline = Date().addingTimeInterval(2.0)
    while !iface.isOnline && Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
    XCTAssertTrue(
      iface.isOnline,
      "a failed redial attempt must not end the loop — Python retries forever")
    XCTAssertGreaterThanOrEqual(port.openCount, 3)
    iface.stop()
  }

  func testStopEndsTheRedialLoop() throws {
    let port = FlappableSerialPort()
    let iface = SerialInterface(name: "ser", port: "/dev/test", transport: port)
    iface.reconnectWait = 0.05
    try iface.start()
    port.failNextOpens = Int.max  // nothing to come back to
    port.flap()
    iface.stop()
    let settledCount = port.openCount
    Thread.sleep(forTimeInterval: 0.3)
    XCTAssertEqual(
      port.openCount, settledCount,
      "stop() must cancel the redial loop, not leave a zombie dialer")
    XCTAssertFalse(iface.isOnline)
  }

  // MARK: - A failed first open is retried (RNS 1.5.5)

  /// The three serial-family interfaces, each over a port of its own, redialling every 50 ms.
  private func serialFamily() throws -> [(Interface, FlappableSerialPort)] {
    let ports = [FlappableSerialPort(), FlappableSerialPort(), FlappableSerialPort()]
    let serial = SerialInterface(name: "ser", port: "/dev/test", transport: ports[0])
    serial.reconnectWait = 0.05
    let kiss = KISSInterface(name: "kiss", port: "/dev/test", transport: ports[1])
    kiss.reconnectWait = 0.05
    let ax25 = try AX25KISSInterface(
      name: "ax25", port: "/dev/test", callsign: "NO1CLL", ssid: 0, transport: ports[2])
    ax25.reconnectWait = 0.05
    return [(serial, ports[0]), (kiss, ports[1]), (ax25, ports[2])]
  }

  /// A port that won't open at start is redialled, not thrown.
  ///
  /// RNS 1.5.5 logs it and redials every 5 s in a daemon thread (`SerialInterface.py:108-120`,
  /// `KISSInterface.py:142-154`, `AX25KISSInterface.py:154-166`). Through 1.5.4 the
  /// constructor raised and the interface never came up.
  func testAFailedFirstOpenIsRedialledInsteadOfThrown() throws {
    for (iface, port) in try serialFamily() {
      port.failNextOpens = 2
      XCTAssertNoThrow(try iface.start(), iface.name)
      XCTAssertFalse(iface.isOnline, iface.name)

      let deadline = Date().addingTimeInterval(2.0)
      while !iface.isOnline && Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
      XCTAssertTrue(iface.isOnline, "\(iface.name): the failed first open was never retried")
      XCTAssertGreaterThanOrEqual(port.openCount, 3, iface.name)
      iface.stop()
    }
  }

  /// A detach ends the redial loop a failed first open started, as `detached` ends Python's
  /// `reconnect_port` loop (`SerialInterface.py:217-229`).
  func testStopEndsTheRedialLoopOfAFailedFirstOpen() throws {
    for (iface, port) in try serialFamily() {
      port.failNextOpens = Int.max
      try iface.start()
      iface.stop()
      let settledCount = port.openCount
      Thread.sleep(forTimeInterval: 0.3)
      XCTAssertEqual(port.openCount, settledCount, "\(iface.name): the redial loop outlived stop()")
      XCTAssertFalse(iface.isOnline, iface.name)
    }
  }

  // MARK: - Failed writes aren't traffic

  func testAFailedWriteIsNotCountedAsTransmittedBytes() throws {
    let port = FlappableSerialPort()
    let iface = SerialInterface(name: "ser", port: "/dev/test", transport: port)
    try iface.start()
    port.failWrites = true
    try? iface.send(makePacket())
    XCTAssertEqual(
      iface.txBytes, 0,
      "a write that failed was counted as transmitted — rnstatus then shows "
        + "growing TX counters on an interface whose device is gone, which is "
        + "how the flap stayed invisible in bugs/034-adjacent reports")
    iface.stop()
  }

  // MARK: - RNode: recovery re-runs the whole bring-up

  private final class FlappableRNodeTransport: RNodeTransport {
    var byteHandler: (@Sendable (Data) -> Void)?
    var onTransportError: (@Sendable (Error) -> Void)?
    private(set) var openCount = 0
    private(set) var detectResponses = 0
    weak var echoSource: RNodeInterface?

    func open() throws { openCount += 1 }
    func close() {}
    func write(_ data: Data) throws {
      let bytes = [UInt8](data)
      guard bytes.count > 1, bytes[1] == KISS.cmdDetect, let iface = echoSource
      else { return }
      detectResponses += 1
      var reply = Data([KISS.fend, KISS.cmdDetect, KISS.detectResp, KISS.fend])
      func frame(_ cmd: UInt8, _ payload: [UInt8]) {
        reply.append(KISS.fend)
        reply.append(cmd)
        reply.append(contentsOf: payload)
        reply.append(KISS.fend)
      }
      func be32(_ v: UInt32) -> [UInt8] {
        [
          UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF),
          UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF),
        ]
      }
      frame(KISS.cmdFrequency, be32(iface.frequency))
      frame(KISS.cmdBandwidth, be32(iface.bandwidth))
      frame(KISS.cmdTxpower, [UInt8(clamping: iface.txPower)])
      frame(KISS.cmdSf, [UInt8(clamping: iface.sf)])
      frame(KISS.cmdCr, [UInt8(clamping: iface.cr)])
      frame(KISS.cmdRadioState, [KISS.radioStateOn])
      byteHandler?(reply)
    }
    func flap() { onTransportError?(DeviceGone()) }
  }

  func testAnRNodeRedialsAndReconfiguresAfterLoss() throws {
    let transport = FlappableRNodeTransport()
    let iface = RNodeInterface(name: "lora", transport: transport)
    iface.frequency = 869_525_000
    iface.bandwidth = 125_000
    iface.txPower = 7
    iface.sf = 8
    iface.cr = 5
    iface.reconnectWaitOverride = 0.05
    transport.echoSource = iface
    try iface.start()
    XCTAssertTrue(iface.waitUntilOnline(timeout: 3.0))
    XCTAssertEqual(transport.detectResponses, 1)

    transport.flap()
    XCTAssertFalse(iface.isOnline, "loss must take the radio offline immediately")

    let deadline = Date().addingTimeInterval(2.0)
    while !iface.isOnline && Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
    XCTAssertTrue(iface.isOnline, "the RNode never came back — RNodeInterface.py:1155-1187")
    XCTAssertGreaterThanOrEqual(
      transport.detectResponses, 2,
      "recovery must re-run the whole bring-up gate (detect + "
        + "initRadio + validate), not merely reopen the port — the "
        + "modem lost its configuration with its power")
    iface.stop()
  }

  // MARK: - The POSIX layer actually reports loss

  #if os(macOS)
  /// The linchpin: `POSIXSerialPort` discarded device-gone reads (`guard count > 0 else
  /// { return }`), so nothing above it could ever notice a flap.
  ///
  /// A pty pair gives a real
  /// tty whose master side can vanish.
  func testPOSIXSerialPortSurfacesDeviceLoss() throws {
    let master = posix_openpt(O_RDWR | O_NOCTTY)
    try XCTSkipIf(master < 0, "no pty available")
    grantpt(master)
    unlockpt(master)
    guard let slavePath = ptsname(master).map({ String(cString: $0) }) else {
      close(master)
      throw XCTSkip("could not resolve pty slave path")
    }

    let port = POSIXSerialPort()
    let lost = expectation(description: "device loss surfaced")
    port.onTransportError = { _ in lost.fulfill() }
    try port.open(port: slavePath, baudRate: 9600, dataBits: 8, parity: .none, stopBits: 1)

    close(master)  // the "device" disappears
    wait(for: [lost], timeout: 3.0)
    XCTAssertFalse(port.isOpen, "a lost device must leave the port closed, ready to redial")
  }

  /// Bytes the device sends between `open` and `setReadCallback` reach the callback.
  ///
  /// `SerialInterface` opens the port and only then installs its reader. Python's read loop
  /// leaves unread bytes in the OS buffer, so none are lost there.
  func testBytesReadBeforeTheCallbackIsSetAreDelivered() throws {
    let master = posix_openpt(O_RDWR | O_NOCTTY)
    try XCTSkipIf(master < 0, "no pty available")
    defer { close(master) }
    grantpt(master)
    unlockpt(master)
    guard let slavePath = ptsname(master).map({ String(cString: $0) }) else {
      throw XCTSkip("could not resolve pty slave path")
    }

    let port = POSIXSerialPort()
    defer { port.close() }
    try port.open(port: slavePath, baudRate: 9600, dataBits: 8, parity: .none, stopBits: 1)
    let early: [UInt8] = [0xC0, 0x01, 0x02, 0xC0]
    _ = write(master, early, early.count)
    Thread.sleep(forTimeInterval: 0.3)

    let received = Locked(wrappedValue: Data())
    let all = expectation(description: "the early bytes arrived")
    port.setReadCallback { data in
      let total = received.withLock { buffer in
        buffer.append(data)
        return buffer
      }
      if total.count >= early.count { all.fulfill() }
    }
    wait(for: [all], timeout: 2)
    XCTAssertEqual(received.wrappedValue, Data(early))
  }
  #endif
}
