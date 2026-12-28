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

// MARK: - AX25

/// AX.25 frame constants.
///
/// Mirrors the `AX25` class in Python `AX25KISSInterface.py`.
public struct AX25 {
  /// No-layer-3 protocol identifier. Python: `PID_NOLAYER3 = 0xF0`
  public static let pidNoLayer3: UInt8 = 0xF0

  /// Unnumbered Information control field. Python: `CTRL_UI = 0x03`
  public static let ctrlUI: UInt8 = 0x03

  /// AX.25 frame-check-sequence bytes (reference only; not validated here).
  /// Python: `CRC_CORRECT = bytes([0xF0])+bytes([0xB8])`
  public static let crcCorrect: Data = Data([0xF0, 0xB8])

  /// Size of the AX.25 header prepended to every packet:
  /// 7 (dst addr+ssid) + 7 (src addr+ssid) + 1 (CTRL_UI) + 1 (PID) = 16.
  /// Python: `HEADER_SIZE = 16`
  public static let headerSize: Int = 16

  /// Destination callsign used for all Reticulum-over-AX25 frames.
  /// Python: `self.dst_call = "APZRNS".encode("ascii")`
  public static let dstCallsign: String = "APZRNS"

  /// Encode a 6-character (padded) AX.25 callsign + SSID into 7 bytes.
  ///
  /// Each character is left-shifted 1 bit. Padding is ASCII space (0x20)
  /// left-shifted (0x40).  The SSID byte is `0x60 | (ssid << 1)`,
  /// plus `0x01` (end-of-address bit) when `endOfAddress = true`.
  public static func encodeAddress(
    callsign: String,
    ssid: Int,
    endOfAddress: Bool
  ) -> Data {
    var out = Data(capacity: 7)
    let bytes = Array(callsign.utf8)
    for i in 0..<6 {
      let b: UInt8 = i < bytes.count ? bytes[i] : 0x20  // pad with space
      out.append(b << 1)
    }
    var ssidByte: UInt8 = 0x60 | UInt8(ssid << 1)
    if endOfAddress { ssidByte |= 0x01 }
    out.append(ssidByte)
    return out
  }
}

// MARK: - Errors

/// Failures raised while configuring an AX.25 KISS port.
public enum AX25KISSInterfaceError: Error {
  case invalidCallsign(String)
  case invalidSSID(Int)
}

// MARK: - AX25KISSInterface

/// AX.25 KISS interface: wraps every Reticulum packet in an AX.25 UI frame
/// before KISS-framing and sending over a serial port.
///
/// Wire-compatible with Python `RNS/Interfaces/AX25KISSInterface.py`.
///
/// `@unchecked Sendable`: `@Locked` guards the settings, and `lock` the flow-control queue.
public final class AX25KISSInterface: Interface, @unchecked Sendable {
  /// Mode, announce rate control and the other settable configuration; see ``InterfaceState``.
  public let interfaceState = InterfaceState()

  // MARK: - Class constants

  /// Assumed link bitrate in bits per second, since a TNC reports none.
  ///
  /// Python: `BITRATE_GUESS = 1200`
  public static let bitrateGuess: Int = 1_200

  /// IFAC token size in bytes when none is configured.
  ///
  /// Python: `DEFAULT_IFAC_SIZE = 8`
  public static let defaultIfacSize: Int = 8

  /// Largest AX.25 UI frame payload in bytes.
  ///
  /// Python: `self.HW_MTU = 564`
  public static let hwMtuConstant: Int = 564

  /// Seconds the TNC has to ask for the next frame before one is sent anyway.
  ///
  /// Python: `self.flow_control_timeout = 5`
  public static let flowControlTimeout: TimeInterval = 5

  // MARK: - Interface protocol properties

  /// Configured interface name.
  public let name: String
  /// Interface bitrate in bits per second.
  @Locked public var bitrate: Int = AX25KISSInterface.bitrateGuess
  private let onlineFlag = LockedFlag(false)
  /// Whether the serial port is open and the TNC is configured.
  public private(set) var isOnline: Bool {
    get { onlineFlag.value }
    set { onlineFlag.value = newValue }
  }

  /// Lock-guarded: written from this interface's I/O queue while the UI and
  /// status reporting read from another thread.
  ///
  /// See `InterfaceCounters`.
  private let counters = InterfaceCounters()
  /// Bytes received since the interface came up.
  public var rxBytes: Int { counters.rxBytes }
  /// Bytes sent since the interface came up.
  public var txBytes: Int { counters.txBytes }
  /// Packets received since the interface came up.
  public var rxPackets: Int { counters.rxPackets }
  /// Packets sent since the interface came up.
  public var txPackets: Int { counters.txPackets }

  /// Hardware MTU in bytes.
  public var hwMtu: Int? { AX25KISSInterface.hwMtuConstant }

  /// Called with each packet decoded from the port.
  @Locked public var inboundHandler: (@Sendable (Packet, any Interface) -> Void)? = nil
  /// Called with each frame received before packet decoding.
  @Locked public var rawInboundHandler: (@Sendable (Data, any Interface) -> Void)? = nil

  /// Identity deriving the IFAC key, when IFAC is configured.
  @Locked public var ifacIdentity: Identity? = nil
  /// IFAC key, when a network name or passphrase is configured.
  @Locked public var ifacKey: Data? = nil
  /// IFAC token size in bytes.
  @Locked public var ifacSize: Int = AX25KISSInterface.defaultIfacSize

  /// Whether this interface asks Transport to synthesize a tunnel.
  @Locked public var wantsTunnel: Bool = false
  /// Tunnel this interface is an endpoint of, once one is synthesized.
  @Locked public var tunnelID: Data? = nil

  // MARK: - AX.25 configuration

  /// Source callsign (uppercased, 3 to 6 characters).
  public let srcCallsign: String

  /// Source SSID (0 to 15).
  public let srcSSID: Int

  // MARK: - Serial / KISS configuration

  /// Serial device path.
  public let port: String
  /// Serial line speed in baud.
  public let speed: Int
  /// Serial data bits.
  public let dataBits: Int
  /// Serial parity.
  public let parity: SerialParity
  /// Serial stop bits.
  public let stopBits: Int

  /// Transmitter preamble in milliseconds.
  @Locked public var preamble: Int = 350
  /// Transmitter tail in milliseconds.
  @Locked public var txtail: Int = 20
  /// Persistence parameter for the TNC CSMA algorithm.
  @Locked public var persistence: Int = 64
  /// Slot time in milliseconds for the TNC CSMA algorithm.
  @Locked public var slottime: Int = 20
  /// Whether the TNC asserts flow control.
  @Locked public var flowControl: Bool = false

  // MARK: - Flow control state

  /// Whether the TNC has been configured and is ready to carry traffic.
  @Locked public private(set) var interfaceReady: Bool = false
  private var packetQueue: [Data] = []
  /// When flow control last cleared `interfaceReady`.
  private var flowControlLocked = Date()
  private let lock = NSLock()

  // MARK: - Private

  private let transport: SerialPortTransport
  private let decoder = KISS.FrameDecoder()

  // MARK: - Init

  /// - Throws: `AX25KISSInterfaceError.invalidCallsign` if `callsign` isn't 3 to 6
  ///           characters. `AX25KISSInterfaceError.invalidSSID` if `ssid` isn't 0 to 15.
  public init(
    name: String,
    port: String,
    speed: Int = 9600,
    dataBits: Int = 8,
    parity: SerialParity = .none,
    stopBits: Int = 1,
    callsign: String,
    ssid: Int,
    preamble: Int = 350,
    txtail: Int = 20,
    persistence: Int = 64,
    slottime: Int = 20,
    flowControl: Bool = false,
    transport: SerialPortTransport
  ) throws {
    guard callsign.count >= 3 && callsign.count <= 6 else {
      throw AX25KISSInterfaceError.invalidCallsign(callsign)
    }
    guard ssid >= 0 && ssid <= 15 else {
      throw AX25KISSInterfaceError.invalidSSID(ssid)
    }
    self.name = name
    self.port = port
    self.speed = speed
    self.dataBits = dataBits
    self.parity = parity
    self.stopBits = stopBits
    self.srcCallsign = callsign.uppercased()
    self.srcSSID = ssid
    self.preamble = preamble
    self.txtail = txtail
    self.persistence = persistence
    self.slottime = slottime
    self.flowControl = flowControl
    self.transport = transport
  }

  /// Convenience init with string parity (INI config: "N", "E", "O").
  public convenience init(
    name: String,
    port: String,
    speed: Int = 9600,
    dataBits: Int = 8,
    parityString: String,
    stopBits: Int = 1,
    callsign: String,
    ssid: Int,
    preamble: Int = 350,
    txtail: Int = 20,
    persistence: Int = 64,
    slottime: Int = 20,
    flowControl: Bool = false,
    transport: SerialPortTransport
  ) throws {
    try self.init(
      name: name, port: port,
      speed: speed, dataBits: dataBits,
      parity: SerialParity(string: parityString), stopBits: stopBits,
      callsign: callsign, ssid: ssid,
      preamble: preamble, txtail: txtail,
      persistence: persistence, slottime: slottime,
      flowControl: flowControl, transport: transport)
  }

  // MARK: - Interface lifecycle

  /// Seconds between redial attempts after device loss.
  ///
  /// Python's reconnect loop hardcodes
  /// `time.sleep(5)` (`AX25KISSInterface.py:386`).
  @Locked public var reconnectWait: TimeInterval = 5.0
  private let reconnector = TransportReconnector()
  @Locked private var deadlineTimer: (any DispatchSourceTimer)?

  /// Opens the serial port and configures the TNC.
  ///
  /// A port that won't open leaves the interface offline and redialling every
  /// `reconnectWait` seconds, as RNS 1.5.5 does (`AX25KISSInterface.py:154-166`), so `start()` doesn't
  /// throw for it.
  public func start() throws {
    transport.onTransportError = { [weak self] error in self?.handleTransportLoss(error) }
    do {
      try openPort()
    } catch {
      Reticulum.log("Could not open serial port for \(displayName)", level: .error)
      Reticulum.log("The contained exception was: \(error)", level: .error)
      Reticulum.log(
        "Reticulum will attempt to bring up this interface periodically", level: .error)
      redial()
    }
  }

  /// Opens the port and brings the interface online.
  private func openPort() throws {
    try transport.open(
      port: port, baudRate: speed,
      dataBits: dataBits, parity: parity, stopBits: stopBits)
    transport.setReadCallback { [weak self] data in
      self?.feedBytes(data)
    }
    do {
      try sendKISSConfig()
    } catch {
      transport.close()
      throw error
    }
    lock.lock()
    isOnline = true
    interfaceReady = true
    lock.unlock()
    deadlineTimer?.cancel()
    deadlineTimer = makeDeadlineTimer { [weak self] in self?.checkDeadlines() }
  }

  /// Closes the serial port.
  public func stop() {
    reconnector.cancel()
    deadlineTimer?.cancel()
    deadlineTimer = nil
    transport.onTransportError = nil
    lock.lock()
    isOnline = false
    interfaceReady = false
    lock.unlock()
    transport.close()
  }

  /// Device loss → offline → redial, re-running `start()` so the TNC is reconfigured
  /// (`AX25KISSInterface.py:378-393`).
  private func handleTransportLoss(_ error: Error) {
    Reticulum.log(
      "\(displayName) lost its serial device (\(error)) — reconnecting",
      level: .error)
    Reticulum.interfaceFailed(
      "The interface \(displayName) experienced an unrecoverable error and is now offline.")
    lock.lock()
    isOnline = false
    interfaceReady = false
    lock.unlock()
    redial()
  }

  /// Redials the port every `reconnectWait` seconds until it opens or `stop()` is called.
  private func redial() {
    reconnector.begin(wait: reconnectWait) { [weak self] in
      guard let self else { return true }  // interface gone: end the loop
      try? self.openPort()
      return self.isOnline
    }
  }

  // MARK: - KISS TNC configuration (same as KISSInterface)

  private func sendKISSConfig() throws {
    try setPreamble(preamble)
    try setTxTail(txtail)
    try setPersistence(persistence)
    try setSlotTime(slottime)
    try setFlowControl(flowControl)
  }

  /// Sets the transmitter preamble to `p` milliseconds.
  public func setPreamble(_ p: Int) throws {
    let v = max(0, min(255, p / 10))
    try transport.write(Data([KISS.fend, KISS.cmdTxDelay, UInt8(v), KISS.fend]))
  }
  /// Sets the transmitter tail to `t` milliseconds.
  public func setTxTail(_ t: Int) throws {
    let v = max(0, min(255, t / 10))
    try transport.write(Data([KISS.fend, KISS.cmdTxTail, UInt8(v), KISS.fend]))
  }
  /// Sets the CSMA persistence parameter to `p`.
  public func setPersistence(_ p: Int) throws {
    let v = UInt8(max(0, min(255, p)))
    try transport.write(Data([KISS.fend, KISS.cmdP, v, KISS.fend]))
  }
  /// Sets the CSMA slot time to `s` milliseconds.
  public func setSlotTime(_ s: Int) throws {
    let v = max(0, min(255, s / 10))
    try transport.write(Data([KISS.fend, KISS.cmdSlotTime, UInt8(v), KISS.fend]))
  }
  /// Turns TNC flow control on or off.
  public func setFlowControl(_ enabled: Bool) throws {
    try transport.write(Data([KISS.fend, KISS.cmdReady, 0x01, KISS.fend]))
  }

  // MARK: - Outgoing

  /// Send a Reticulum packet.
  ///
  /// Called by Transport.
  ///
  /// Applies the IFAC mask (when an IFAC key is configured) to the packet
  /// before the AX.25 header is prepended and the frame is KISS-escaped,
  /// mirroring Python `Transport.transmit` (IFAC is applied to the raw packet,
  /// then `process_outgoing` builds the AX.25 UI frame around the masked
  /// bytes). Without this, frames go out un-masked and IFAC-protected Python
  /// peers drop them.
  public func send(_ packet: Packet) throws {
    guard let raw = try? packet.pack() else { return }
    processOutgoing(wrapIfac(raw))
  }

  /// Prepend AX.25 header, KISS-frame, and write to the TNC.
  ///
  /// Python: `process_outgoing(data)`: builds AX.25 UI frame then KISS-escapes.
  public func processOutgoing(_ data: Data) {
    // Decide send-vs-enqueue atomically under `lock` (see KISSInterface):
    // `interfaceReady` and `packetQueue` are one flow-control state.
    lock.lock()
    guard isOnline else {
      lock.unlock()
      return
    }
    if interfaceReady {
      if flowControl {
        interfaceReady = false
        flowControlLocked = Date()
      }
      lock.unlock()

      // Build AX.25 address field
      let dstAddr = AX25.encodeAddress(
        callsign: AX25.dstCallsign,
        ssid: 0,
        endOfAddress: false)
      let srcAddr = AX25.encodeAddress(
        callsign: srcCallsign,
        ssid: srcSSID,
        endOfAddress: true)

      // AX.25 UI frame: addr + CTRL_UI + PID + data
      var ax25 = Data()
      ax25.append(dstAddr)
      ax25.append(srcAddr)
      ax25.append(AX25.ctrlUI)
      ax25.append(AX25.pidNoLayer3)
      ax25.append(data)

      let framed = KISS.frame(ax25)
      // Counted only on success: a failed write isn't traffic (the failure
      // reaches `handleTransportLoss` through the transport's error callback).
      guard (try? transport.write(framed)) != nil else {
        // The TNC never saw the frame, so it won't ask for the next (`AX25KISSInterface.py:310-313`).
        if flowControl { interfaceReady = true }
        return
      }
      counters.addTx(bytes: data.count)  // Python counts original payload
    } else {
      packetQueue.append(data)
      lock.unlock()
    }
  }

  /// Sends as much of the queued traffic as flow control allows.
  public func processQueue() {
    lock.lock()
    guard !packetQueue.isEmpty else {
      interfaceReady = true
      lock.unlock()
      return
    }
    let next = packetQueue.removeFirst()
    interfaceReady = true
    lock.unlock()
    processOutgoing(next)
  }

  /// Stops waiting for a ready signal that never came.
  ///
  /// A TNC that hasn't asked for the next frame within ``flowControlTimeout`` gets it anyway
  /// (`AX25KISSInterface.py:374-380`).
  func checkDeadlines(now: Date = Date()) {
    lock.lock()
    guard isOnline else {
      lock.unlock()
      return
    }
    let unlocks =
      flowControl && !interfaceReady
      && now.timeIntervalSince(flowControlLocked) > Self.flowControlTimeout
    lock.unlock()

    if unlocks {
      Reticulum.log(
        "\(displayName) is unlocking flow control due to time-out. This should not happen. Your "
          + "hardware might have missed a flow-control READY command, or maybe it does not support "
          + "flow-control.", level: .warning)
      processQueue()
    }
  }

  // MARK: - Incoming

  /// Feed raw bytes from the serial port.
  ///
  /// AX.25 header (first `AX25.headerSize` bytes) is stripped before
  /// delivering to the inbound handler.
  ///
  /// Python: `process_incoming` strips header and calls `owner.inbound`.
  public func feedBytes(_ data: Data) {
    let frames = decoder.feed(data)
    for (cmd, payload) in frames {
      if cmd == KISS.cmdData {
        guard payload.count > AX25.headerSize else { continue }
        let stripped = payload.dropFirst(AX25.headerSize)
        counters.addRx(bytes: payload.count)  // Python counts full payload incl. header
        rawInboundHandler?(Data(stripped), self)
      } else if cmd == KISS.cmdReady {
        processQueue()
      }
    }
  }

  // MARK: - Queue inspection (for tests)

  /// Number of frames waiting to be sent.
  public var queuedPacketCount: Int {
    lock.lock()
    defer { lock.unlock() }
    return packetQueue.count
  }
}

extension AX25KISSInterface {
  /// `AX25KISSInterface.py:131`.
  public var sharedMedium: Bool { true }
}
