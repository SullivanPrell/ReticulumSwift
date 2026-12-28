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

// MARK: - RNodeSubInterface

/// Per-channel radio configuration for one physical radio channel on a multi-interface RNode.
///
/// Corresponds to Python `RNodeSubInterface`.
///
/// This is a class (not a struct) so it can conform to `Interface` (which requires `AnyObject`)
/// and be passed directly as `any Interface` to inbound handlers, enabling callers to downcast
/// back to `RNodeSubInterface` for channel identification.
///
/// `@unchecked Sendable`: `@Locked` guards the settings and radio state.
public final class RNodeSubInterface: Interface, SpawnedInterface, @unchecked Sendable {
  /// Mode, announce rate control and the other settable configuration; see ``InterfaceState``.
  public let interfaceState = InterfaceState()

  // MARK: - Identity

  /// Configured name of this sub-interface.
  public let name: String
  /// Zero-based vport index the device addresses this radio by.
  public let index: Int  // vport index (0-based)
  /// Radio chipset this sub-interface drives.
  ///
  /// `"SX127X"`, `"SX126X"` or `"SX128X"`. The device names it at detect.
  @Locked public internal(set) var interfaceType: String

  /// The `RNodeMultiInterface` this sub-channel belongs to.
  ///
  /// Python's
  /// `RNodeSubInterface.__init__` takes `parent_interface` as an argument
  /// (`RNodeMultiInterface.py:939`, stored at `:997`); Swift builds the subs before the
  /// parent exists, so `RNodeMultiInterface.init` assigns this after adopting them. Weak: the
  /// parent owns the subs.
  public weak var parentInterface: RNodeMultiInterface?
  /// Multi-interface that spawned this sub-interface.
  public var spawningInterface: (any Interface)? { parentInterface }

  /// Python `RNodeSubInterface.__str__` (`RNodeMultiInterface.py:1152-1153`):
  /// `self.parent_interface.name+"["+self.name+"]"`, with the parent's name instead of this
  /// class's. `Interface.hash` depends on it.
  ///
  /// A sub without a parent uses the class-qualified form. Python would raise on `None.name`, but
  /// such a sub carries no traffic, and a status call shouldn't crash.
  public var displayName: String {
    guard let parentName = parentInterface?.name else { return "RNodeSubInterface[\(name)]" }
    return "\(parentName)[\(name)]"
  }

  // MARK: - Desired radio parameters (the requested values)

  /// Requested center frequency in Hz.
  public let frequency: UInt32
  /// Requested bandwidth in Hz.
  public let bandwidth: UInt32
  /// Requested transmit power in dBm.
  public let txPower: Int
  /// Requested spreading factor.
  public let sf: Int
  /// Requested coding rate.
  public let cr: Int
  /// Whether to wait for the device to ask for each packet (`flow_control`).
  @Locked public var flowControl: Bool = false
  /// Whether broadcast traffic goes out on this radio (`outgoing`).
  @Locked public var outgoing: Bool = true
  /// Requested short-term airtime limit, as a fraction.
  @Locked public var stAlock: Double? = nil
  /// Requested long-term airtime limit, as a fraction.
  @Locked public var ltAlock: Double? = nil

  // MARK: - Reported (echoed) parameters (what the hardware says it set)

  /// Center frequency in Hz the device reports.
  @Locked public var rFrequency: UInt32? = nil
  /// Bandwidth in Hz the device reports.
  @Locked public var rBandwidth: UInt32? = nil
  /// Transmit power in dBm the device reports.
  @Locked public var rTxPower: Int? = nil
  /// Spreading factor the device reports.
  @Locked public var rSf: Int? = nil
  /// Coding rate the device reports.
  @Locked public var rCr: Int? = nil
  /// Radio state the device reports.
  @Locked public var rState: UInt8? = nil
  /// Airtime lock state the device reports.
  @Locked public var rLock: UInt8? = nil
  /// Short-term airtime limit the device reports.
  @Locked public var rStAlock: Double? = nil
  /// Long-term airtime limit the device reports.
  @Locked public var rLtAlock: Double? = nil

  // MARK: - State

  /// Requested radio state.
  @Locked public var state: UInt8 = KISS.radioStateOff
  /// Whether the device is ready for the next packet on this radio.
  @Locked private(set) var interfaceReady = false
  /// Packets waiting for the device to be ready.
  @Locked private(set) var packetQueue: [Data] = []

  // MARK: - Telemetry

  /// RSSI in dBm for the last packet received on this radio.
  @Locked public var rStatRssi: Int? = nil
  /// SNR in dB for the last packet received on this radio.
  @Locked public var rStatSnr: Float? = nil
  /// Link quality for the last packet received on this radio, as a percentage.
  @Locked public var rStatQ: Double? = nil
  /// ``rStatRssi`` as ``Transport`` and ``Link`` read it.
  public var rssi: Float? { rStatRssi.map { Float($0) } }
  /// ``rStatSnr`` as ``Transport`` and ``Link`` read it.
  public var snr: Float? { rStatSnr }
  /// ``rStatQ`` as ``Transport`` and ``Link`` read it.
  public var quality: Float? { rStatQ.map { Float($0) } }
  /// Random byte the device last supplied for this radio.
  @Locked public var rRandom: UInt8? = nil

  /// Symbol time in milliseconds for the current radio parameters.
  @Locked public var rSymbolTimeMs: Double? = nil
  /// Symbol rate in symbols per second.
  @Locked public var rSymbolRate: Int? = nil
  /// Preamble length in symbols.
  @Locked public var rPreambleSymbols: Int? = nil
  /// Preamble duration in milliseconds.
  @Locked public var rPreambleTimeMs: Int? = nil
  /// CSMA slot time in milliseconds.
  @Locked public var rCsmaSlotTimeMs: Int? = nil

  // MARK: - Statistics (override Interface default extensions that return 0)

  /// Lock-guarded: the parent counts traffic on this sub-channel from the RNode
  /// read thread while the UI reads it.
  ///
  /// See `InterfaceCounters`.
  private let counters = InterfaceCounters()
  /// Total bytes received on this sub-channel.
  public var rxBytes: Int { counters.rxBytes }
  /// Total bytes transmitted on this sub-channel.
  public var txBytes: Int { counters.txBytes }

  /// Counted by the parent `RNodeMultiInterface`, which owns the shared
  /// serial link that every sub-channel multiplexes over.
  internal func noteRx(bytes: Int) { counters.addRx(bytes: bytes) }
  internal func noteTx(bytes: Int) { counters.addTx(bytes: bytes) }

  // MARK: - Interface protocol requirements

  private let onlineFlag = LockedFlag(false)
  /// Whether this radio echoed its configuration and is carrying traffic.
  public var isOnline: Bool {
    get { onlineFlag.value }
    set { onlineFlag.value = newValue }
  }
  /// Sub-interface bitrate in bits per second.
  @Locked public var bitrate: Int = 0

  /// Called with each packet decoded from this radio.
  @Locked public var inboundHandler: (@Sendable (Packet, any Interface) -> Void)? = nil
  /// Raw inbound handler, not used on sub-interfaces (parent multi handles raw
  /// delivery).
  @Locked public var rawInboundHandler: (@Sendable (Data, any Interface) -> Void)? = nil
  /// Identity deriving the IFAC key, when IFAC is configured.
  @Locked public var ifacIdentity: Identity? = nil
  /// IFAC key, when a network name or passphrase is configured.
  @Locked public var ifacKey: Data? = nil
  /// IFAC token size in bytes when a network name or passphrase is configured without an explicit
  /// `ifac_size`.
  ///
  /// See ``RNodeInterface/defaultIfacSize``.
  public static let defaultIfacSize: Int = 8

  /// IFAC token size in bytes.
  @Locked public var ifacSize: Int = RNodeSubInterface.defaultIfacSize

  /// Sends are routed through the parent `RNodeMultiInterface`, which owns the single
  /// physical transport all sub-interfaces share.
  ///
  /// A sub with no parent, which only a
  /// hand-built test object can be, has nowhere to send, and says so rather
  /// than silently discarding the packet.
  public func send(_ packet: Packet) throws {
    guard let parent = parentInterface else {
      throw RNodeMultiInterface.MultiInterfaceError.noParentInterface
    }
    try processOutgoing(parent.wrapIfac(try packet.pack()))
  }

  /// Transmits `data` on this radio, or queues it until the device is ready for it
  /// (`RNodeMultiInterface.py:1135-1153`).
  func processOutgoing(_ data: Data) throws {
    guard let parent = parentInterface, isOnline else { return }
    let sends = $packetQueue.withLock { queue in
      guard interfaceReady else {
        queue.append(data)
        return false
      }
      if flowControl { interfaceReady = false }
      return true
    }
    guard sends else { return }
    parent.noteTransmission(of: data)
    try parent.processOutgoing(data, subInterface: self)
  }

  /// Marks the device ready and transmits the next queued packet.
  func processQueue() throws {
    let next = $packetQueue.withLock { queue in
      interfaceReady = true
      return queue.isEmpty ? nil : queue.removeFirst()
    }
    if let next { try processOutgoing(next) }
  }

  // MARK: - Radio state

  /// Brings the radio online once the device has echoed its configuration.
  func bringOnline() {
    interfaceReady = true
    isOnline = true
  }

  /// Takes the radio offline and forgets what the device reported about it.
  func takeOffline() {
    isOnline = false
    interfaceReady = false
    rFrequency = nil
    rBandwidth = nil
    rTxPower = nil
    rSf = nil
    rCr = nil
    rState = nil
    rLock = nil
  }

  /// Reports whether the device echoed every requested parameter
  /// (`RNodeMultiInterface.py:1096-1121`).
  public func validateRadioState() -> Bool {
    if let rFrequency, abs(Int(frequency) - Int(rFrequency)) > 100 { return false }
    return rBandwidth == bandwidth && rTxPower == txPower && rSf == sf && rState == state
  }

  /// Whether this radio's chip can tune to the requested frequency
  /// (`RNodeMultiInterface.py:1022-1033`).
  var isFrequencySupported: Bool {
    interfaceType == "SX128X"
      ? (2_200_000_000...2_600_000_000).contains(frequency)
      : (137_000_000...1_000_000_000).contains(frequency)
  }

  /// Recomputes `bitrate` from the parameters the device reports.
  func updateBitrate() {
    bitrate = RNodeInterface.onAirBitrate(sf: rSf, bandwidth: rBandwidth, cr: rCr)
  }
  /// No-op: the parent multi-interface owns the device connection.
  public func start() throws {}
  /// No-op: the parent multi-interface owns the device connection.
  public func stop() {}

  // MARK: - Init

  /// Creates a sub-interface for one vport of a multi-radio RNode.
  public init(
    name: String,
    index: Int,
    interfaceType: String,
    frequency: UInt32,
    bandwidth: UInt32,
    txPower: Int,
    sf: Int,
    cr: Int,
    flowControl: Bool = false,
    stAlock: Double? = nil,
    ltAlock: Double? = nil
  ) {
    self.name = name
    self.index = index
    self.interfaceType = interfaceType
    self.frequency = frequency
    self.bandwidth = bandwidth
    self.txPower = txPower
    self.sf = sf
    self.cr = cr
    self.flowControl = flowControl
    self.stAlock = stAlock
    self.ltAlock = ltAlock
  }

  // MARK: - Description (Python: __str__)

  /// Interface name as shown in status output.
  public var description: String { "RNodeSubInterface[\(name)]" }
}

// MARK: - RNodeMultiInterface

/// Multi-channel RNode interface that manages N sub-interfaces over a single physical transport.
///
/// Corresponds to Python `RNodeMultiInterface`.
///
/// Multiplexing scheme (from Python):
/// - **Outgoing**: A `CMD_SEL_INT` frame precedes each packet and selects the sub-interface
///   by its vport index. Format: `[FEND CMD_SEL_INT index FEND FEND CMD_DATA escaped_payload FEND]`
/// - **Incoming data**: The command byte in the KISS frame indicates which channel the data is from.
///   `CMD_INT0_DATA(0x00)` = channel 0, `CMD_INT1_DATA(0x10)` = channel 1, and so on
///   Alternatively a `CMD_SEL_INT` frame updates `selectedIndex` and the next data frame is for
///   that channel.
/// - **Incoming telemetry**: `CMD_SEL_INT` updates `selectedIndex`; subsequent telemetry frames
///   (frequency, bandwidth, RSSI, SNR, and so on) belong to the sub-interface on that vport.
///
/// `@unchecked Sendable`: `@Locked` guards the settings and device state, and only the
/// transport's byte handler feeds the KISS decoder.
public final class RNodeMultiInterface: Interface, @unchecked Sendable {
  /// Mode, announce rate control and the other settable configuration; see ``InterfaceState``.
  public let interfaceState = InterfaceState()

  // MARK: - Class constants (Python: RNodeMultiInterface.XXXX)

  /// Largest number of sub-interfaces one device can expose.
  public static let maxSubInterfaces: Int = 11
  /// Hardware MTU in bytes for an RNode radio frame.
  public static let hwMtuValue: Int = 508
  /// Major firmware version this interface requires.
  public static let requiredFwVerMaj: UInt8 = 1
  /// Minor firmware version this interface requires.
  public static let requiredFwVerMin: UInt8 = 74
  /// Seconds to wait before reattempting a dropped device connection.
  public static let reconnectWait: Int = 5
  /// Offset added to the raw RSSI byte to recover dBm.
  public static let rssiOffset: Int = 157
  /// Lowest SNR in dB used when scaling link quality.
  public static let qSnrMinBase: Int = -9
  /// Highest SNR in dB used when scaling link quality.
  public static let qSnrMax: Int = 6
  /// SNR step in dB between link-quality levels.
  public static let qSnrStep: Int = 2

  // MARK: - Interface protocol

  /// Configured interface name.
  public let name: String
  /// Hardware MTU in bytes.
  public var hwMtu: Int? { Self.hwMtuValue }
  /// Combined bitrate in bits per second across the sub-interfaces.
  @Locked public var bitrate: Int = 0

  private let onlineFlag = LockedFlag(false)
  /// Whether the device connection is up.
  public var isOnline: Bool {
    get { onlineFlag.value }
    set { onlineFlag.value = newValue }
  }

  /// Called with each packet decoded from any sub-interface.
  @Locked public var inboundHandler: (@Sendable (Packet, any Interface) -> Void)?
  /// Called with each KISS payload before packet decoding.
  @Locked public var rawInboundHandler: (@Sendable (Data, any Interface) -> Void)?
  /// Identity deriving the IFAC key, when IFAC is configured.
  @Locked public var ifacIdentity: Identity?
  /// IFAC key, when a network name or passphrase is configured.
  @Locked public var ifacKey: Data?
  /// IFAC token size in bytes when a network name or passphrase is configured without an explicit
  /// `ifac_size`.
  ///
  /// See ``RNodeInterface/defaultIfacSize``.
  public static let defaultIfacSize: Int = 8

  /// IFAC token size in bytes.
  @Locked public var ifacSize: Int = RNodeMultiInterface.defaultIfacSize

  // MARK: - Sub-interfaces

  /// All configured sub-interfaces, in order of their vport index.
  public let subInterfaces: [RNodeSubInterface]

  /// Vport the device last selected with a CMD_SEL_INT frame.
  @Locked public private(set) var selectedIndex: Int = 0

  /// The sub-interface on the selected vport, or nil when none is configured there.
  private var selectedSubInterface: RNodeSubInterface? { subInterface(onVport: selectedIndex) }

  private func subInterface(onVport vport: Int) -> RNodeSubInterface? {
    subInterfaces.first { $0.index == vport }
  }

  // MARK: - Station identification (`id_callsign` / `id_interval`)

  /// Encoded callsign transmitted for station identification, or nil when not configured.
  @Locked public var idCallsign: Data? = nil
  /// Seconds after the first transmission at which the callsign goes out.
  ///
  /// Set together with ``idCallsign`` or not at all.
  @Locked public var idInterval: TimeInterval? = nil
  /// When the first transmission since the last station ID went out on any radio.
  @Locked private(set) var firstTx: TimeInterval? = nil
  @Locked private var idTimer: (any DispatchSourceTimer)?

  // MARK: - Transport & decoder

  /// Byte transport carrying KISS frames to the device.
  public weak var transport: RNodeTransport?

  /// Keeps a factory-created transport alive: `transport` is deliberately `weak` (an
  /// application owning its BLE/USB stack the interface must not retain it), so when the
  /// *config path* creates the transport, the interface is the only candidate owner.
  ///
  /// Same
  /// pattern as `RNodeInterface.ownedTransport`.
  @Locked internal var ownedTransport: AnyObject? = nil
  private let decoder = KISS.FrameDecoder()

  // MARK: - Hardware / firmware state (shared across all sub-interfaces)

  /// Major firmware version the device reports.
  @Locked public var majVersion: UInt8 = 0
  /// Minor firmware version the device reports.
  @Locked public var minVersion: UInt8 = 0
  /// Whether the reported firmware meets the required version.
  @Locked public var firmwareOk: Bool = false
  /// Whether the device answered the detect command.
  @Locked public var detected: Bool = false
  /// Hardware platform byte the device reports.
  @Locked public var platform: UInt8? = nil
  /// Microcontroller byte the device reports.
  @Locked public var mcu: UInt8? = nil

  /// Radio chip on each vport, from the device's CMD_INTERFACES frames.
  @Locked private var chipTypes: [UInt8: String] = [:]
  /// Radio chips the device reports, in vport order.
  public var subInterfaceTypes: [String] {
    chipTypes.sorted { $0.key < $1.key }.map(\.value)
  }

  // MARK: - Errors

  /// Errors raised while configuring or driving a multi-radio RNode.
  public enum MultiInterfaceError: Error {
    case noSubInterfaces
    case tooManySubInterfaces(Int)
    /// A sub-interface asked to transmit with no parent to transmit through.
    case noParentInterface
  }

  // MARK: - Init

  /// Creates a multi-interface driving `subInterfaces` over one device connection.
  public init(
    name: String,
    transport: RNodeTransport,
    subInterfaces: [RNodeSubInterface]
  ) throws {
    guard !subInterfaces.isEmpty else { throw MultiInterfaceError.noSubInterfaces }
    guard subInterfaces.count <= Self.maxSubInterfaces else {
      throw MultiInterfaceError.tooManySubInterfaces(subInterfaces.count)
    }
    self.name = name
    self.transport = transport
    self.subInterfaces = subInterfaces
    // Python passes `parent_interface` into `RNodeSubInterface.__init__`
    // (`RNodeMultiInterface.py:939`). Here the subs exist first, so link them now. The sub's
    // published name depends on it.
    for sub in subInterfaces { sub.parentInterface = self }
    transport.byteHandler = { [weak self] data in self?.handleIncoming(data) }
  }

  // MARK: - Interface lifecycle

  /// Bound on the wait for the device's detect response: same gate as
  /// `RNodeInterface.detectTimeout`.
  @Locked public var detectTimeout: TimeInterval = 5.0

  /// Bound on the wait for the echoed radio parameters: same gate as
  /// `RNodeInterface.validateTimeout`.
  @Locked public var validateTimeout: TimeInterval = 1.5

  /// Seconds between redial attempts after device loss; the class `reconnectWait` constant
  /// records the reference value, this carries the live one.
  @Locked public var reconnectWaitOverride: TimeInterval = TimeInterval(
    RNodeMultiInterface.reconnectWait)
  private let reconnector = TransportReconnector()

  /// Where the bring-up's bounded wait runs, never the caller's thread, for the reason
  /// spelled out on `RNodeInterface.bringUpQueue`: a transport may deliver its bytes on the
  /// very thread that called `start()`.
  private let bringUpQueue = DispatchQueue(label: "ReticulumSwift.RNodeMultiInterface.bringUp")
  private let bringUpSettled = DispatchSemaphore(value: 0)

  /// Set by ``stop()``, cleared by ``start()``: Python's `detached` gate on the retry
  /// loop.
  @Locked private var stopped = false

  /// Opens the device, detects it and brings every sub-interface radio up.
  public func start() throws {
    // The same gate as `RNodeInterface.start()`: detect, learn which radio is on which vport,
    // configure each radio, and only then report online (`RNodeMultiInterface.py:334-387`).
    stopped = false
    detected = false
    chipTypes = [:]
    takeSubInterfacesOffline()
    transport?.onTransportError = { [weak self] error in self?.handleTransportLoss(error) }
    try transport?.open()
    try detect()
    bringUpQueue.async { [weak self] in self?.completeBringUp() }
  }

  /// Block until the bring-up finishes, returning whether the interface came online.
  ///
  /// Must not
  /// be called from the transport's byte-delivery thread.
  @discardableResult
  public func waitUntilOnline(timeout: TimeInterval) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !isOnline && Date() < deadline {
      if bringUpSettled.wait(timeout: .now() + 0.05) == .success { break }
    }
    return isOnline
  }

  private func completeBringUp() {
    defer { bringUpSettled.signal() }

    let detectDeadline = Date().addingTimeInterval(detectTimeout)
    while !(detected && missingVport == nil) && Date() < detectDeadline {
      Thread.sleep(forTimeInterval: 0.01)
    }
    guard detected else {
      abortBringUp("Could not detect device for \(displayName)")
      return
    }
    if let missing = missingVport {
      abortBringUp(
        "Virtual port \(missing.index) for subinterface \(missing.name) does not exist on \(name)")
      return
    }
    for sub in subInterfaces {
      sub.interfaceType = chipTypes[UInt8(clamping: sub.index)] ?? ""
      // What a sub-interface takes from its parent when Python spawns it
      // (`RNodeMultiInterface.py:376-377`).
      sub.mode = mode
      sub.announceRateTarget = announceRateTarget
      guard sub.isFrequencySupported else {
        abortBringUp("Invalid frequency configured for \(sub.displayName)")
        return
      }
    }

    do { try initAllRadios() } catch {
      abortBringUp("Could not configure radios for \(displayName): \(error)")
      return
    }
    let validateDeadline = Date().addingTimeInterval(validateTimeout)
    while !subInterfaces.allSatisfy({ $0.validateRadioState() }) && Date() < validateDeadline {
      Thread.sleep(forTimeInterval: 0.01)
    }
    for sub in subInterfaces {
      // A radio that didn't take its configuration stays offline and the others carry on.
      if sub.validateRadioState() {
        sub.bringOnline()
        Reticulum.log("\(sub.displayName) is configured and powered up", level: .info)
      } else {
        Reticulum.log(
          "After configuring \(sub.displayName), the reported radio parameters did not match your "
            + "configuration. Make sure that your hardware supports them", level: .error)
      }
    }
    isOnline = true
    Reticulum.log("\(displayName) is configured and powered up", level: .info)

    if idCallsign != nil, idInterval != nil, idTimer == nil {
      idTimer = makeDeadlineTimer { [weak self] in self?.transmitIDIfDue() }
    }
  }

  /// The first configured sub-interface whose vport the device hasn't reported.
  private var missingVport: RNodeSubInterface? {
    let reported = chipTypes
    return subInterfaces.first { reported[UInt8(clamping: $0.index)] == nil }
  }

  private func takeSubInterfacesOffline() {
    for sub in subInterfaces { sub.takeOffline() }
  }

  /// Turns each radio off and closes the device.
  ///
  /// Mirrors `detach` (`RNodeMultiInterface.py:911-919`): the external framebuffer goes off where
  /// the device has a display, then each sub-interface's radio, then the host-left command goes
  /// out. Python lets a failed write propagate and leaves the port open. This logs it, ends the
  /// sequence, and closes the port either way.
  public func stop() {
    stopped = true
    reconnector.cancel()
    idTimer?.cancel()
    idTimer = nil
    transport?.onTransportError = nil
    do {
      if detected, platform == KISS.platformESP32 || platform == KISS.platformNRF52 {
        try transport?.write(Data([KISS.fend, KISS.cmdFbExt, 0x00, KISS.fend]))
      }
      for sub in subInterfaces { try setRadioState(KISS.radioStateOff, for: sub) }
      try transport?.write(Data([KISS.fend, KISS.cmdLeave, 0xFF, KISS.fend]))
    } catch {
      Reticulum.log("An error occurred while detaching \(displayName): \(error)", level: .error)
    }
    transport?.close()
    isOnline = false
    takeSubInterfacesOffline()
  }

  /// Device loss → offline → redial.
  private func handleTransportLoss(_ error: Error) {
    Reticulum.log("\(displayName) lost its device (\(error)) — reconnecting", level: .error)
    Reticulum.interfaceFailed(
      "The interface \(displayName) experienced an unrecoverable error and is now offline.")
    isOnline = false
    takeSubInterfacesOffline()
    beginRedial()
  }

  /// Ends a bring-up that cannot complete, and redials.
  ///
  /// The same contract as `RNodeInterface.abortBringUp`: Python closes the port on a failed
  /// `configure_device`, which ends the read loop and lands in `reconnect_port`
  /// (`RNodeMultiInterface.py:432-434`, `:1042-1057`).
  private func abortBringUp(_ reason: String) {
    Reticulum.log(reason, level: .error)
    isOnline = false
    takeSubInterfacesOffline()
    transport?.close()
    beginRedial()
  }

  /// Redial every ``reconnectWaitOverride`` seconds, re-running the whole `start()` gate so
  /// every sub-interface radio is reconfigured on the re-powered device.
  private func beginRedial() {
    guard !stopped else { return }
    reconnector.begin(wait: reconnectWaitOverride) { [weak self] in
      guard let self, !self.stopped else { return true }
      // See `RNodeInterface.beginRedial`: `start()` is asynchronous, so the outcome has to
      // be waited for rather than read off the next line.
      do { try self.start() } catch { return false }
      return self.waitUntilOnline(timeout: self.detectTimeout + self.validateTimeout + 1)
    }
  }

  /// Transmits `packet` on every radio that carries outgoing traffic.
  ///
  /// Python registers each sub-interface with Transport, which sends broadcast traffic on all of
  /// them (`RNodeMultiInterface.py:374-381`). This port registers the parent, so the parent does.
  /// Traffic for a known path goes through the sub-interface it was learned on.
  public func send(_ packet: Packet) throws {
    let data = wrapIfac(try packet.pack())
    for sub in subInterfaces where sub.outgoing { try sub.processOutgoing(data) }
  }

  /// Starts the station ID interval, or ends it when `data` is the callsign.
  fileprivate func noteTransmission(of data: Data) {
    if data == idCallsign {
      firstTx = nil
    } else if firstTx == nil {
      firstTx = Date().timeIntervalSince1970
    }
  }

  /// Sends the callsign on every online radio, `idInterval` after the first transmission since the
  /// last one (`RNodeMultiInterface.py:855-868`).
  func transmitIDIfDue(now: TimeInterval = Date().timeIntervalSince1970) {
    guard let idCallsign, let idInterval, let firstTx, now > firstTx + idInterval else { return }
    let online = subInterfaces.filter(\.isOnline)
    guard !online.isEmpty else { return }
    Reticulum.log(
      "Interface \(displayName) is transmitting beacon data on all subinterfaces: "
        + String(decoding: idCallsign, as: UTF8.self), level: .debug)
    self.firstTx = nil
    for sub in online { try? sub.processOutgoing(idCallsign) }
  }

  // MARK: - Radio configuration commands (Python: setFrequency/setBandwidth/and so on)
  //
  // A CMD_SEL_INT frame precedes every command frame and selects the target sub-interface.
  // Python: kiss_command = [FEND CMD_SEL_INT interface.index FEND FEND CMD_xxx data FEND]

  /// Sends the center frequency configured for `sub` to the device.
  ///
  /// Python: setFrequency(frequency, interface)
  public func setFrequency(for sub: RNodeSubInterface) throws {
    let data = uint32ToData(sub.frequency)
    try sendConfigCommand(KISS.cmdFrequency, data: data, subInterface: sub)
  }

  /// Sends the bandwidth configured for `sub` to the device.
  ///
  /// Python: setBandwidth(bandwidth, interface)
  public func setBandwidth(for sub: RNodeSubInterface) throws {
    let data = uint32ToData(sub.bandwidth)
    try sendConfigCommand(KISS.cmdBandwidth, data: data, subInterface: sub)
  }

  /// Sends the transmit power configured for `sub` to the device.
  ///
  /// Python: setTXPower(txpower, interface)
  public func setTxPower(for sub: RNodeSubInterface) throws {
    let power = UInt8(bitPattern: Int8(clamping: sub.txPower))
    try sendConfigCommand(KISS.cmdTxpower, data: Data([power]), subInterface: sub)
  }

  /// Sends the spreading factor configured for `sub` to the device.
  ///
  /// Python: setSpreadingFactor(sf, interface)
  public func setSpreadingFactor(for sub: RNodeSubInterface) throws {
    try sendConfigCommand(KISS.cmdSf, data: Data([UInt8(clamping: sub.sf)]), subInterface: sub)
  }

  /// Sends the coding rate configured for `sub` to the device.
  ///
  /// Python: setCodingRate(cr, interface)
  public func setCodingRate(for sub: RNodeSubInterface) throws {
    try sendConfigCommand(KISS.cmdCr, data: Data([UInt8(clamping: sub.cr)]), subInterface: sub)
  }

  /// Sends the short-term airtime limit configured for `sub` to the device.
  ///
  /// Python: setSTALock(st_alock, interface)
  public func setStAlock(for sub: RNodeSubInterface) throws {
    guard let at = sub.stAlock else { return }
    let v = Int(at * 100)
    let data = Data([UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)])
    try sendConfigCommand(KISS.cmdStAlock, data: data, subInterface: sub)
  }

  /// Sends the long-term airtime limit configured for `sub` to the device.
  ///
  /// Python: setLTALock(lt_alock, interface)
  public func setLtAlock(for sub: RNodeSubInterface) throws {
    guard let at = sub.ltAlock else { return }
    let v = Int(at * 100)
    let data = Data([UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)])
    try sendConfigCommand(KISS.cmdLtAlock, data: data, subInterface: sub)
  }

  /// Sets the radio behind `sub` to `state`.
  ///
  /// Python: setRadioState(state, interface)
  public func setRadioState(_ state: UInt8, for sub: RNodeSubInterface) throws {
    try sendConfigCommand(KISS.cmdRadioState, data: Data([state]), subInterface: sub)
  }

  // MARK: - initRadio per sub-interface (Python: RNodeSubInterface.initRadio)

  /// Configure one sub-interface: sends all parameters in order then turns radio ON.
  ///
  /// Mutates `sub.state` to `radioStateOn`.
  public func initRadio(for sub: RNodeSubInterface) throws {
    try setFrequency(for: sub)
    try setBandwidth(for: sub)
    try setTxPower(for: sub)
    try setSpreadingFactor(for: sub)
    try setCodingRate(for: sub)
    try setStAlock(for: sub)
    try setLtAlock(for: sub)
    try setRadioState(KISS.radioStateOn, for: sub)
    sub.state = KISS.radioStateOn
  }

  /// Configure all sub-interfaces.
  public func initAllRadios() throws {
    for sub in subInterfaces { try initRadio(for: sub) }
  }

  // MARK: - Outgoing data (Python: process_outgoing(data, interface))

  /// Send `data` on the specified sub-interface's channel.
  ///
  /// Format: `[FEND CMD_SEL_INT index FEND FEND CMD_DATA escaped_data FEND]`
  /// If `subInterface` is nil, does nothing (matches Python behaviour for direct calls on parent).
  public func processOutgoing(_ data: Data, subInterface: RNodeSubInterface?) throws {
    guard let sub = subInterface else { return }
    let escaped = KISS.escape(data)
    var frame = Data()
    frame.append(KISS.fend)
    frame.append(KISS.cmdSelInt)
    frame.append(UInt8(sub.index))
    frame.append(KISS.fend)
    frame.append(KISS.fend)
    frame.append(KISS.cmdData)
    frame.append(escaped)
    frame.append(KISS.fend)
    try transport?.write(frame)
    // Track TX bytes (unescaped original length)
    sub.noteTx(bytes: data.count)
  }

  // MARK: - detect() (Python: detect())

  /// Asks the device for its detect, firmware, platform, MCU and interface responses.
  ///
  /// Python: detect(): sends 5 KISS frames asking for detect / fw / platform / mcu /
  /// interfaces
  public func detect() throws {
    let cmd = Data([
      KISS.fend, KISS.cmdDetect, KISS.detectReq,
      KISS.fend, KISS.cmdFwVersion, 0x00,
      KISS.fend, KISS.cmdPlatform, 0x00,
      KISS.fend, KISS.cmdMcu, 0x00,
      KISS.fend, KISS.cmdInterfaces, 0x00,
      KISS.fend,
    ])
    try transport?.write(cmd)
  }

  // MARK: - Firmware validation (Python: validate_firmware)

  /// Checks the reported firmware against the required version.
  public func validateFirmware() {
    if majVersion > Self.requiredFwVerMaj {
      firmwareOk = true
      return
    }
    if majVersion == Self.requiredFwVerMaj && minVersion >= Self.requiredFwVerMin {
      firmwareOk = true
      return
    }
    firmwareOk = false
  }

  // MARK: - Description (Python: __str__)

  /// Interface name as shown in status output.
  public var description: String { "RNodeMultiInterface[\(name)]" }

  // MARK: - Incoming byte handler

  private func handleIncoming(_ data: Data) {
    let frames = decoder.feed(data)
    for (cmd, payload) in frames {
      processFrame(cmd: cmd, payload: payload)
    }
  }

  // MARK: - Frame dispatcher (Python: readLoop)

  private func processFrame(cmd: UInt8, payload: Data) {
    // ── CMD_SEL_INT: update selected sub-interface ──────────────────────────
    if cmd == KISS.cmdSelInt {
      if let b = payload.first { selectedIndex = Int(b) }
      return
    }

    // ── CMD_DATA (0x00 = CMD_INT0_DATA): route to selectedIndex ─────────────
    // Python: `if in_frame and byte == KISS.FEND and command == KISS.CMD_DATA:
    //              self.subinterfaces[self.selected_index].process_incoming(data_buffer)`
    // The CMD_SEL_INT frame preceding this one determined selectedIndex.
    if cmd == KISS.cmdData {
      dispatchInboundData(payload, vport: selectedIndex)
      return
    }

    // ── CMD_INTn_DATA (n > 0): index is encoded directly in the command byte ─
    // KISS.intDataCommands = [0x00, 0x10, 0x20, 0x70, 0x75, 0x90, 0xA0, 0xB0,
    //                         0xC0, 0xD0, 0xE0, 0xF0]
    // The position of cmd in that array IS the sub-interface index.
    // 0x10 → index 1, 0x20 → index 2, and so on
    //
    // CMD_ERROR shares 0x90 with vport 5. Python tests for the data commands first too, so a
    // multi-radio device's error reports are never seen (`RNodeMultiInterface.py:597-608`).
    if let idx = KISS.intDataCommands.firstIndex(of: cmd), idx > 0 {
      dispatchInboundData(payload, vport: idx)
      return
    }

    // ── All other commands are telemetry/status for selectedIndex ───────────
    processCommandFrame(cmd: cmd, payload: payload)
  }

  private func dispatchInboundData(_ payload: Data, vport: Int) {
    guard let sub = subInterface(onVport: vport) else { return }
    sub.noteRx(bytes: payload.count)
    // Pass the RNodeSubInterface instance directly. It conforms to Interface, so
    // callers can downcast `any Interface → RNodeSubInterface` for channel ID.
    if let h = rawInboundHandler {
      h(payload, sub)
    } else if let packet = try? Packet.unpack(payload) {
      inboundHandler?(packet, sub)
    }
  }

  // MARK: - Telemetry command dispatcher

  private func processCommandFrame(cmd: UInt8, payload: Data) {
    switch cmd {

    case KISS.cmdFrequency:
      if payload.count >= 4 {
        selectedSubInterface?.rFrequency = uint32BigEndian(payload)
        selectedSubInterface?.updateBitrate()
      }

    case KISS.cmdBandwidth:
      if payload.count >= 4 {
        selectedSubInterface?.rBandwidth = uint32BigEndian(payload)
        selectedSubInterface?.updateBitrate()
      }

    case KISS.cmdTxpower:
      if let b = payload.first { selectedSubInterface?.rTxPower = Int(Int8(bitPattern: b)) }

    case KISS.cmdSf:
      if let b = payload.first {
        selectedSubInterface?.rSf = Int(b)
        selectedSubInterface?.updateBitrate()
      }

    case KISS.cmdCr:
      if let b = payload.first {
        selectedSubInterface?.rCr = Int(b)
        selectedSubInterface?.updateBitrate()
      }

    case KISS.cmdRadioState:
      if let b = payload.first { selectedSubInterface?.rState = b }

    case KISS.cmdRadioLock:
      if let b = payload.first { selectedSubInterface?.rLock = b }

    case KISS.cmdStatRssi:
      if let b = payload.first {
        selectedSubInterface?.rStatRssi = Int(b) - Self.rssiOffset
      }

    case KISS.cmdStatSnr:
      if let b = payload.first {
        let signed = Int8(bitPattern: b)
        let snr = Float(signed) * 0.25
        selectedSubInterface?.rStatSnr = snr
        if let selectedSubInterface { computeSnrQuality(snr: snr, for: selectedSubInterface) }
      }

    case KISS.cmdStAlock:
      if payload.count >= 2 {
        let at = (Int(payload[payload.startIndex]) << 8) | Int(payload[payload.startIndex + 1])
        selectedSubInterface?.rStAlock = Double(at) / 100.0
      }

    case KISS.cmdLtAlock:
      if payload.count >= 2 {
        let at = (Int(payload[payload.startIndex]) << 8) | Int(payload[payload.startIndex + 1])
        selectedSubInterface?.rLtAlock = Double(at) / 100.0
      }

    case KISS.cmdStatPhyprm:
      if payload.count >= 10, let sub = selectedSubInterface {
        let values = stride(from: payload.startIndex, to: payload.startIndex + 10, by: 2).map {
          Int(payload[$0]) << 8 | Int(payload[$0 + 1])
        }
        sub.rSymbolTimeMs = Double(values[0]) / 1000.0
        sub.rSymbolRate = values[1]
        sub.rPreambleSymbols = values[2]
        sub.rPreambleTimeMs = values[3]
        sub.rCsmaSlotTimeMs = values[4]
      }

    // ── Multi-interface global state ──────────────────────────────────────
    case KISS.cmdReady:
      for sub in subInterfaces { try? sub.processQueue() }

    case KISS.cmdReset:
      // An ESP32 announces its own restart, which wipes the radio configuration
      // (`RNodeMultiInterface.py:827-832`). The report arrives on the transport's delivery thread,
      // which must not close its own transport.
      if payload.first == 0xF8, platform == KISS.platformESP32, isOnline {
        bringUpQueue.async { [weak self] in
          guard let self, !self.stopped else { return }
          self.transport?.close()
          self.handleTransportLoss(
            RNodeDeviceError(description: "the device restarted while online"))
        }
      }

    case KISS.cmdDetect:
      if let b = payload.first { detected = (b == KISS.detectResp) }

    case KISS.cmdPlatform:
      if let b = payload.first { platform = b }

    case KISS.cmdMcu:
      if let b = payload.first { mcu = b }

    case KISS.cmdFwVersion:
      if payload.count >= 2 {
        majVersion = payload[payload.startIndex]
        minVersion = payload[payload.startIndex + 1]
        validateFirmware()
      }

    case KISS.cmdInterfaces:
      // One [vport, type] pair per radio. The firmware sends each in its own frame.
      var i = payload.startIndex
      while i + 1 < payload.endIndex {
        chipTypes[payload[i]] = KISS.interfaceTypeToString(payload[i + 1])
        i += 2
      }

    case KISS.cmdRandom:
      if let b = payload.first { selectedSubInterface?.rRandom = b }

    default:
      break
    }
  }

  // MARK: - SNR quality (per sub-interface)

  private func computeSnrQuality(snr: Float, for sub: RNodeSubInterface) {
    guard let sf = sub.rSf else { return }
    let sfs = sf - 7
    let qSnrMin = Self.qSnrMinBase - sfs * Self.qSnrStep
    let qSnrMax = Self.qSnrMax
    let span = qSnrMax - qSnrMin
    guard span > 0 else {
      sub.rStatQ = 0.0
      return
    }
    var quality = (Double(snr) - Double(qSnrMin)) / Double(span) * 100.0
    quality = max(0.0, min(100.0, quality))
    sub.rStatQ = round(quality * 10.0) / 10.0
  }

  // MARK: - Private helpers

  /// Send a config command prefixed with CMD_SEL_INT for the given sub-interface.
  /// Python wire format: [FEND CMD_SEL_INT index FEND FEND cmd escaped_data FEND]
  private func sendConfigCommand(_ cmd: UInt8, data: Data, subInterface: RNodeSubInterface) throws {
    let escaped = KISS.escape(data)
    var frame = Data()
    frame.append(KISS.fend)
    frame.append(KISS.cmdSelInt)
    frame.append(UInt8(subInterface.index))
    frame.append(KISS.fend)
    frame.append(KISS.fend)
    frame.append(cmd)
    frame.append(escaped)
    frame.append(KISS.fend)
    try transport?.write(frame)
  }

  private func uint32ToData(_ value: UInt32) -> Data {
    Data([
      UInt8((value >> 24) & 0xFF),
      UInt8((value >> 16) & 0xFF),
      UInt8((value >> 8) & 0xFF),
      UInt8(value & 0xFF),
    ])
  }

  private func uint32BigEndian(_ data: Data) -> UInt32 {
    let i = data.startIndex
    return (UInt32(data[i]) << 24) | (UInt32(data[i + 1]) << 16) | (UInt32(data[i + 2]) << 8)
      | UInt32(data[i + 3])
  }
}

extension RNodeMultiInterface: DemultiplexingInterface {
  /// The sub-interfaces, which `dispatchInboundData` names as each frame's receiving interface.
  public var demultiplexedInterfaces: [any Interface] { subInterfaces }
}

extension RNodeSubInterface {
  /// `RNodeMultiInterface.py:1008`.
  public var sharedMedium: Bool { true }
}
