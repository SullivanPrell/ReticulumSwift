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

// MARK: - The transport factory registry (`swift_devel/bugs/031`, design D6)

/// Resolves the device strings in a config file to the transports interface construction needs.
///
/// `RNodeInterface`, `KISSInterface`, `AX25KISSInterface` and `I2PInterface` all take an injected
/// transport by design—radio I/O is decoupled from BLE/USB, and serial ports exist on macOS
/// while BLE exists on iOS. That availability split lives *here*, as which factories are
/// registered, so `synthesizeInterfaces` contains no platform conditionals: it asks the registry
/// and either gets a transport or a thrown error naming what's missing.
///
/// The alternative—`#if os(iOS)` inside the construction switch—was rejected because the iOS
/// branch could never be exercised from a host-platform test run and would ship unobserved. With
/// a registry, a test registers a stub factory and drives both the constructed and the
/// unavailable path on any platform.
///
/// An application substitutes its own factory to extend a family—for example, RetiOS registering a
/// CoreBluetooth-backed `rnode` factory for `ble://` device strings. Registration is
/// whole-closure replacement; a custom factory that wants the platform default for other device
/// strings calls `defaultRNodeFactory` from its own closure.
public enum InterfaceTransportFactories {

  /// Serial families (`KISSInterface`, `AX25KISSInterface`): a device path such as
  /// `/dev/ttyUSB0` becomes an unopened serial transport.
  ///
  /// Opening happens in the interface's
  /// own `start()`, so constructing an interface never touches hardware—absent hardware
  /// fails at bring-up with the cause, exactly as the reference's open failure does, while
  /// invalid *configuration* fails at construction (`RNodeInterface.py:346` vs `:354-360`).
  public static var serial: (@Sendable (_ device: String) throws -> SerialPortTransport)? {
    get { serialStorage.wrappedValue }
    set { serialStorage.wrappedValue = newValue }
  }
  private static let serialStorage = Locked<
    (@Sendable (_ device: String) throws -> SerialPortTransport)?
  >(
    wrappedValue: defaultSerialFactory)

  /// `RNodeInterface`: `/dev/tty…` resolves through the serial factory; `ble://…` needs a
  /// BLE-backed factory the application registers (CoreBluetooth is an app-side concern).
  public static var rnode: (@Sendable (_ device: String) throws -> RNodeTransport)? {
    get { rnodeStorage.wrappedValue }
    set { rnodeStorage.wrappedValue = newValue }
  }
  private static let rnodeStorage = Locked<
    (@Sendable (_ device: String) throws -> RNodeTransport)?
  >(
    wrappedValue: defaultRNodeFactory)

  /// `I2PInterface`: the embedded i2pd daemon.
  ///
  /// Available on every Apple platform, because the
  /// CI2PD xcframework ships in this package.
  public static var i2pDaemon: (@Sendable () throws -> I2PDaemonProtocol)? {
    get { i2pDaemonStorage.wrappedValue }
    set { i2pDaemonStorage.wrappedValue = newValue }
  }
  private static let i2pDaemonStorage = Locked<(@Sendable () throws -> I2PDaemonProtocol)?>(
    wrappedValue: {
      I2PDaemon()
    })

  /// `PipeInterface`: the child process its block's `command` starts.
  ///
  /// macOS only, because `Process` doesn't exist on iOS, tvOS or watchOS.
  public static var pipe: (@Sendable () throws -> PipeProcessTransport)? {
    get { pipeStorage.wrappedValue }
    set { pipeStorage.wrappedValue = newValue }
  }
  private static let pipeStorage = Locked<(@Sendable () throws -> PipeProcessTransport)?>(
    wrappedValue: defaultPipeFactory)

  /// What construction throws when a family has no registered factory, or the registered one
  /// can't serve the device string.
  ///
  /// Deliberately loud: the defect class this closes is a
  /// daemon that starts, reports healthy, and silently doesn't have the radio the operator
  /// enabled.
  public enum FactoryError: Error, LocalizedError, Equatable {
    case unavailable(family: String, device: String, hint: String)

    /// Human-readable description of the factory failure.
    public var errorDescription: String? {
      switch self {
      case .unavailable(let family, let device, let hint):
        return "no \(family) transport is available for device '\(device)' — \(hint)"
      }
    }
  }

  // MARK: Platform defaults

  /// POSIX serial on macOS; nothing elsewhere—iOS and its relatives have no serial devices,
  /// and the honest answer there is a thrown error, not a stub that opens nothing.
  static var defaultSerialFactory: (@Sendable (String) throws -> SerialPortTransport)? {
    #if os(macOS)
    return { _ in POSIXSerialPort() }
    #else
    return nil
    #endif
  }

  /// A `Foundation.Process` child on macOS; nothing elsewhere.
  static var defaultPipeFactory: (@Sendable () throws -> PipeProcessTransport)? {
    #if os(macOS)
    return { ProcessPipeTransport() }
    #else
    return nil
    #endif
  }

  /// `/dev/…` → the serial factory wrapped in the KISS-framing adapter an RNode speaks.
  /// `ble://…` is refused with the registration hint, on every platform—BLE lives in the
  /// application layer.
  static var defaultRNodeFactory: (@Sendable (String) throws -> RNodeTransport)? {
    { device in
      if device.hasPrefix("ble://") {
        throw FactoryError.unavailable(
          family: "RNode BLE", device: device,
          hint: "register a BLE-backed factory on "
            + "InterfaceTransportFactories.rnode from the application")
      }
      guard let serialFactory = serial else {
        throw FactoryError.unavailable(
          family: "serial", device: device,
          hint: "this platform has no serial devices; use ble:// with an "
            + "application-registered BLE factory")
      }
      return SerialRNodeTransport(device: device, serial: try serialFactory(device))
    }
  }
}

// MARK: - Named-device address resolution (`device = en0`)

/// Resolves the `device` interface-block key the way the reference does: to the named network
/// device's own addresses, so a listener binds to that device rather than the wildcard
/// (`UDPInterface.get_broadcast_for_if`, `TCPServerInterface.get_address_for_if`).
enum NetworkDeviceAddress {

  /// The device's IPv4 address, or nil if the device has none.
  static func address(for device: String) -> String? {
    firstIPv4(for: device, wantBroadcast: false)
  }

  /// The device's IPv4 broadcast address, or nil.
  static func broadcast(for device: String) -> String? {
    firstIPv4(for: device, wantBroadcast: true)
  }

  private static func firstIPv4(for device: String, wantBroadcast: Bool) -> String? {
    var list: UnsafeMutablePointer<ifaddrs>? = nil
    guard unsafe getifaddrs(&list) == 0, let first = unsafe list else { return nil }
    defer { unsafe freeifaddrs(list) }

    var cursor: UnsafeMutablePointer<ifaddrs>? = unsafe first
    while let entry = unsafe cursor {
      defer { unsafe cursor = unsafe entry.pointee.ifa_next }
      guard unsafe String(cString: entry.pointee.ifa_name) == device else { continue }
      let target = unsafe wantBroadcast ? entry.pointee.ifa_dstaddr : entry.pointee.ifa_addr
      guard let sockaddrPtr = unsafe target,
        unsafe sockaddrPtr.pointee.sa_family == sa_family_t(AF_INET)
      else { continue }
      var addr = sockaddr_in()
      unsafe memcpy(&addr, sockaddrPtr, MemoryLayout<sockaddr_in>.size)
      var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
      guard unsafe inet_ntop(AF_INET, &addr.sin_addr, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil
      else { continue }
      return String(cChars: buffer)
    }
    return nil
  }
}

// MARK: - Construction errors

/// A config block that names an interface but can't produce it.
///
/// Thrown from
/// `synthesizeInterfaces`, whose callers propagate—taking the daemon down with the cause,
/// which is the reference's own behaviour for a failed interface construction
/// (`Reticulum.py:1087-1090` logs and calls `RNS.panic()`).
public enum InterfaceConstructionError: Error, LocalizedError, Equatable {
  case missingKey(interface: String, key: String)
  case invalidValue(interface: String, key: String, value: String)
  /// The interface type can't run on this platform, for the reason Python gives.
  case unsupportedPlatform(interface: String, reason: String)

  /// Human-readable description of the construction failure.
  public var errorDescription: String? {
    switch self {
    case .missingKey(let interface, let key):
      return "interface '\(interface)' is missing required key '\(key)'"
    case .invalidValue(let interface, let key, let value):
      return "interface '\(interface)' has an invalid value '\(value)' for '\(key)'"
    case .unsupportedPlatform(_, let reason):
      return reason
    }
  }
}

// MARK: - Serial-backed RNode transport

/// An `RNodeTransport` over a plain serial port—the USB half of the BLE/USB split.
///
/// RNode framing (KISS escaping and command bytes) is the interface's business; this adapter
/// only moves bytes, matching what the reference's `self.serial` does for its
/// `RNodeInterface`.
public final class SerialRNodeTransport: RNodeTransport, @unchecked Sendable {
  /// Serial device path the RNode is attached to.
  public let device: String
  private let serial: SerialPortTransport
  /// RNode serial runs at 115200 8N1 (`RNodeInterface.py:139`: `speed = 115200`).
  @Locked public var baudRate: Int = 115_200

  /// Called with each batch of bytes read from the device.
  @Locked public var byteHandler: (@Sendable (Data) -> Void)?

  /// Forwarded straight to the serial port—this adapter adds no failure modes of its own,
  /// so the interface hears exactly what the device layer reports.
  public var onTransportError: (@Sendable (Error) -> Void)? {
    get { serial.onTransportError }
    set { serial.onTransportError = newValue }
  }

  /// Creates a transport driving an RNode over a serial port.
  public init(device: String, serial: SerialPortTransport) {
    self.device = device
    self.serial = serial
  }

  /// Opens the serial port.
  public func open() throws {
    try serial.open(port: device, baudRate: baudRate, dataBits: 8, parity: .none, stopBits: 1)
    serial.setReadCallback { [weak self] data in self?.byteHandler?(data) }
  }

  /// Closes the serial port.
  public func close() { serial.close() }

  /// Writes `data` to the serial port.
  public func write(_ data: Data) throws { try serial.write(data) }
}

#if os(macOS)

// MARK: - POSIX serial port (macOS)

/// A real serial port over POSIX termios—the first concrete `SerialPortTransport` in the
/// package.
///
/// Until it existed, every serial-family interface could only ever be constructed with
/// a test mock, which is half of how `bugs/031` stayed invisible: there was nothing a real
/// config *could* construct.
public final class POSIXSerialPort: SerialPortTransport, @unchecked Sendable {

  /// Errors raised by the POSIX serial port.
  public enum SerialError: Error, LocalizedError {
    case openFailed(port: String, errno: Int32)
    case configurationFailed(port: String, errno: Int32)
    case unsupportedBaudRate(Int)
    case notOpen
    case deviceGone
    case readFailed(errno: Int32)
    case writeFailed(errno: Int32)

    /// Human-readable description of the serial failure.
    public var errorDescription: String? {
      switch self {
      case .openFailed(let port, let err):
        return unsafe "could not open \(port): \(String(cString: strerror(err)))"
      case .configurationFailed(let port, let err):
        return unsafe "could not configure \(port): \(String(cString: strerror(err)))"
      case .unsupportedBaudRate(let rate):
        return "unsupported baud rate \(rate)"
      case .notOpen:
        return "serial port is not open"
      case .deviceGone:
        return "serial device disappeared"
      case .readFailed(let err):
        return unsafe "serial read failed: \(String(cString: strerror(err)))"
      case .writeFailed(let err):
        return unsafe "serial write failed: \(String(cString: strerror(err)))"
      }
    }
  }

  private var fd: Int32 = -1
  private var readSource: DispatchSourceRead?
  private let queue = DispatchQueue(label: "rns.serial.read")
  private var readCallback: (@Sendable (Data) -> Void)?
  /// Bytes read before a callback was set, which Python leaves in the OS buffer.
  ///
  /// Guarded by `lock`.
  private var heldBytes = Data()
  private let lock = NSLock()
  private var errorCallback: (@Sendable (Error) -> Void)?

  /// Called when the port fails outside a read or write call.
  public var onTransportError: (@Sendable (Error) -> Void)? {
    get {
      lock.lock()
      defer { lock.unlock() }
      return errorCallback
    }
    set {
      lock.lock()
      errorCallback = newValue
      lock.unlock()
    }
  }

  /// Creates a closed serial port.
  public init() {}

  /// Whether the port is currently open.
  public var isOpen: Bool {
    lock.lock()
    defer { lock.unlock() }
    return fd >= 0
  }

  /// Opens `port` with the given line settings.
  public func open(
    port: String, baudRate: Int, dataBits: Int,
    parity: SerialParity, stopBits: Int
  ) throws {
    lock.lock()
    defer { lock.unlock() }
    guard fd < 0 else { return }

    let descriptor = unsafe Darwin.open(port, O_RDWR | O_NOCTTY | O_NONBLOCK)
    guard descriptor >= 0 else { throw SerialError.openFailed(port: port, errno: errno) }

    var tty = termios()
    guard unsafe tcgetattr(descriptor, &tty) == 0 else {
      let err = errno
      Darwin.close(descriptor)
      throw SerialError.configurationFailed(port: port, errno: err)
    }

    unsafe cfmakeraw(&tty)
    guard let speed = POSIXSerialPort.speedConstant(for: baudRate) else {
      Darwin.close(descriptor)
      throw SerialError.unsupportedBaudRate(baudRate)
    }
    unsafe cfsetispeed(&tty, speed)
    unsafe cfsetospeed(&tty, speed)

    tty.c_cflag |= tcflag_t(CLOCAL | CREAD)
    tty.c_cflag &= ~tcflag_t(CSIZE)
    switch dataBits {
    case 5: tty.c_cflag |= tcflag_t(CS5)
    case 6: tty.c_cflag |= tcflag_t(CS6)
    case 7: tty.c_cflag |= tcflag_t(CS7)
    default: tty.c_cflag |= tcflag_t(CS8)
    }
    switch parity {
    case .none: tty.c_cflag &= ~tcflag_t(PARENB)
    case .even:
      tty.c_cflag |= tcflag_t(PARENB)
      tty.c_cflag &= ~tcflag_t(PARODD)
    case .odd:
      tty.c_cflag |= tcflag_t(PARENB)
      tty.c_cflag |= tcflag_t(PARODD)
    }
    if stopBits == 2 { tty.c_cflag |= tcflag_t(CSTOPB) } else { tty.c_cflag &= ~tcflag_t(CSTOPB) }

    // Non-blocking reads through the dispatch source; VMIN/VTIME zeroed accordingly.
    tty.c_cc.16 = 0  // VMIN
    tty.c_cc.17 = 0  // VTIME

    guard unsafe tcsetattr(descriptor, TCSANOW, &tty) == 0 else {
      let err = errno
      Darwin.close(descriptor)
      throw SerialError.configurationFailed(port: port, errno: err)
    }

    fd = descriptor
    heldBytes = Data()
    let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
    source.setEventHandler { [weak self] in
      guard let self else { return }
      var buffer = [UInt8](repeating: 0, count: 4096)
      let count = unsafe Darwin.read(descriptor, &buffer, buffer.count)
      guard count > 0 else {
        // 0 is EOF—the device side is gone; -1 with EAGAIN is a spurious wakeup on
        // this non-blocking descriptor and nothing else. Anything else is the device
        // failing underneath it. This `guard … return` used to swallow both cases,
        // which is why nothing above this layer could ever notice a USB flap: the
        // interface stayed Up writing into a dead descriptor.
        if count < 0 && errno == EAGAIN { return }
        let cause: Error =
          count == 0
          ? SerialError.deviceGone
          : SerialError.readFailed(errno: errno)
        self.reportLoss(cause)
        return
      }
      let data = Data(buffer[0..<count])
      self.lock.lock()
      let callback = self.readCallback
      // shortcut: past 64 KB with no reader the bytes are dropped; raise it if a slow
      // attach loses a device's startup output.
      if callback == nil && self.heldBytes.count < 65536 { self.heldBytes.append(data) }
      self.lock.unlock()
      callback?(data)
    }
    source.resume()
    readSource = source
  }

  /// Close the descriptor and surface the loss exactly once—the read source can fire
  /// repeatedly against a dead fd before the interface reacts.
  private func reportLoss(_ cause: Error) {
    lock.lock()
    let callback = errorCallback
    let wasOpen = fd >= 0
    readSource?.cancel()
    readSource = nil
    if fd >= 0 {
      Darwin.close(fd)
      fd = -1
    }
    lock.unlock()
    if wasOpen { callback?(cause) }
  }

  /// Closes the port and stops the read loop.
  public func close() {
    lock.lock()
    defer { lock.unlock() }
    readSource?.cancel()
    readSource = nil
    if fd >= 0 {
      Darwin.close(fd)
      fd = -1
    }
  }

  /// Writes `data` to the port and returns the number of bytes written.
  @discardableResult
  public func write(_ data: Data) throws -> Int {
    lock.lock()
    let descriptor = fd
    lock.unlock()
    guard descriptor >= 0 else { throw SerialError.notOpen }
    let written = unsafe data.withUnsafeBytes { raw -> Int in
      guard let base = raw.baseAddress else { return 0 }
      return unsafe Darwin.write(descriptor, base, raw.count)
    }
    // Python raises when written != len (its serial write checks); a -1 here was
    // previously returned to callers who discarded it via `try?`, so a dead device's
    // writes "succeeded" and were counted as traffic.
    guard written == data.count else {
      let cause = SerialError.writeFailed(errno: written < 0 ? errno : EIO)
      reportLoss(cause)
      throw cause
    }
    return written
  }

  /// Sets the callback invoked with each batch of bytes read.
  ///
  /// Bytes read before the first callback was set are delivered to it on the read queue.
  public func setReadCallback(_ callback: @escaping @Sendable (Data) -> Void) {
    lock.lock()
    readCallback = callback
    lock.unlock()
    queue.async { [weak self] in
      guard let self else { return }
      self.lock.lock()
      let held = self.heldBytes
      self.heldBytes = Data()
      let current = self.readCallback
      self.lock.unlock()
      if !held.isEmpty { current?(held) }
    }
  }

  private static func speedConstant(for baudRate: Int) -> speed_t? {
    switch baudRate {
    case 1200: return speed_t(B1200)
    case 2400: return speed_t(B2400)
    case 4800: return speed_t(B4800)
    case 9600: return speed_t(B9600)
    case 19200: return speed_t(B19200)
    case 38400: return speed_t(B38400)
    case 57600: return speed_t(B57600)
    case 115200: return speed_t(B115200)
    case 230400: return speed_t(B230400)
    default: return nil
    }
  }
}

#endif
