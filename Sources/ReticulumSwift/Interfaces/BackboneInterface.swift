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
import Network

/// High-bandwidth TCP backbone interface with HDLC framing and auto-reconnect.
///
/// Wire-compatible with Python's `RNS.Interfaces.BackboneInterface.BackboneClientInterface`.
/// Key differences from `TCPClientInterface`:
///   - `HW_MTU = 1_048_576` (1 MB vs 262 KB for TCP)
///   - `BITRATE_GUESS = 100_000_000` (100 Mbps)
///   - Automatic reconnection after disconnect
///
/// `@unchecked Sendable`: `stateLock` guards the connection state and `@Locked` the settings.
public final class BackboneInterface: Interface, MtuAutoconfiguringInterface, @unchecked Sendable {
  /// Per-interface mutable configuration (mode, announce rate control, ingress/egress
  /// control, the `ic_*` tunables).
  ///
  /// One stored property satisfies the whole settable set;
  /// see `InterfaceState` and `swift_devel/bugs/025-*.md`.
  public let interfaceState = InterfaceState()

  /// Python marks this type discoverable (`BackboneInterface.py:154`).
  ///
  /// The announcer
  /// still needs `discoverable` set from config before it announces anything.
  public let supportsDiscovery = true

  // MARK: - Constants (mirrors Python BackboneClientInterface)

  /// Maximum hardware MTU in bytes.
  ///
  /// Python: `BackboneClientInterface.HW_MTU = BackboneInterface.HW_MTU = 1_048_576`.
  public static let hwMtuConstant: Int = 1_048_576

  /// Default bitrate estimate in bits per second.
  ///
  /// Python: `BackboneClientInterface.BITRATE_GUESS = 100_000_000`.
  public static let bitrateGuess: Int = 100_000_000

  /// Seconds `start()` waits for the initial connect.
  ///
  /// Python: `BackboneClientInterface.INITIAL_CONNECT_TIMEOUT = 5`.
  public static let initialConnectTimeout: TimeInterval = 5

  /// Time in seconds to wait between reconnect attempts.
  ///
  /// Python: `BackboneClientInterface.RECONNECT_WAIT = 5`.
  public static let defaultReconnectWait: TimeInterval = 5.0

  /// Maximum number of reconnect attempts (nil = infinite).
  ///
  /// Python: `BackboneClientInterface.RECONNECT_MAX_TRIES = None`.
  public static let defaultMaxReconnectTries: Int? = nil

  // MARK: - Interface protocol properties

  /// Interface name as it appears in configuration and status output.
  public let name: String
  /// Host the interface connects to.
  public let host: String
  /// TCP port the interface connects to.
  public let port: UInt16

  /// Python `BackboneClientInterface.__str__` (`BackboneInterface.py:870-873`):
  /// `"BackboneInterface["+name+"/"+ip_str+":"+str(target_port)+"]"`, with an IPv6 literal
  /// bracketed.
  ///
  /// That connecting form is the one that applies: this class dials a host, and
  /// Python's listening `BackboneInterface.__str__` (`:561-564`) uses `bind_ip`/`bind_port`,
  /// which this port has no separate object for.
  ///
  /// Overridden rather than left to the protocol's class-qualified default because the peer
  /// address is part of the reference string—the default would publish
  /// `BackboneInterface[<name>]` and so a different `Interface.hash` than the Python node
  /// beside it (`bugs/022`).
  public var displayName: String {
    let ipString = host.contains(":") ? "[\(host)]" : host
    return "BackboneInterface[\(name)/\(ipString):\(port)]"
  }

  /// The stats `type` field is `type(interface).__name__` (`Reticulum.py:1472`), and a dialing
  /// backbone config constructs `BackboneClientInterface` on Python (`Reticulum.py:994-1000`)—the
  /// class named `BackboneInterface` (`BackboneInterface.py:51`) is the listener.
  ///
  /// The Swift
  /// class name would report the listener's name for a client, so consumers keying on
  /// `ifstats["type"]` mis-classify it. the preceding `displayName` stays on the client `__str__` form;
  /// the two are different contracts.
  public var statsTypeName: String { "BackboneClientInterface" }

  /// Nominal interface bitrate in bits per second.
  @Locked public var bitrate: Int = BackboneInterface.bitrateGuess
  private let onlineFlag = LockedFlag(false)
  /// Whether the interface is up and able to carry traffic.
  public private(set) var isOnline: Bool {
    get { onlineFlag.value }
    set { onlineFlag.value = newValue }
  }

  /// Python: `HW_MTU = 1_048_576`.
  @Locked public var hwMtu: Int? = BackboneInterface.hwMtuConstant

  /// Python: `AUTOCONFIGURE_MTU = True`.
  public let autoconfigureMtu: Bool = true

  /// Called with each packet decoded from an inbound frame.
  @Locked public var inboundHandler: (@Sendable (Packet, any Interface) -> Void)?
  /// Called with each inbound frame, before packet decoding.
  @Locked public var rawInboundHandler: (@Sendable (Data, any Interface) -> Void)?

  // MARK: - IFAC (Interface Access Code)
  //
  // Real stored properties—the `Interface` protocol's default
  // implementations are no-op storage, so without these `configureIfac`
  // would silently discard the key and every outbound frame would go out
  // un-masked (dropped by IFAC-protected Python peers).
  /// Identity authenticating this interface under IFAC, or `nil` when IFAC is off.
  @Locked public var ifacIdentity: Identity?
  /// Derived IFAC key used to sign and verify frames.
  @Locked public var ifacKey: Data?
  /// IFAC authentication field size in bytes.
  @Locked public var ifacSize: Int = Constants.defaultIfacSize

  /// Lock-guarded—written from this interface's I/O queue while the UI
  /// and status reporting read from another thread.
  ///
  /// See `InterfaceCounters`.
  private let counters = InterfaceCounters()
  /// Total bytes received on this interface.
  public var rxBytes: Int { counters.rxBytes }
  /// Total bytes transmitted on this interface.
  public var txBytes: Int { counters.txBytes }

  // MARK: - Reconnect configuration

  /// Seconds to wait between reconnect attempts.
  ///
  /// Python: `RECONNECT_WAIT = 5`.
  public let reconnectWait: TimeInterval

  /// Maximum reconnect attempts (nil = infinite).
  ///
  /// Python: `RECONNECT_MAX_TRIES = None`.
  public let maxReconnectTries: Int?

  // MARK: - Private state

  private var connection: NWConnection?
  private let queue: DispatchQueue
  /// The current connection's frame decoder, replaced with it under `stateLock`.
  private var decoder = HDLC.FrameDecoder()
  private var reconnectAttempts: Int = 0
  /// True between scheduling a reconnect and it firing, so overlapping failure
  /// signals collapse to a single reconnect loop.
  ///
  /// Guarded by `stateLock`.
  private var reconnectPending: Bool = false

  /// Guards `unsafeIsStopped`, `connection`, `reconnectAttempts`, and `reconnectPending`, which are
  /// touched from the caller thread (start/stop/send) and the interface's
  /// serial queue (openConnection/stateUpdate/scheduleReconnect/receive).
  ///
  /// See
  /// the LocalInterface note: without it a queued reconnect can assign
  /// `connection` right after stop() cleared it, leaking a live socket.
  private let stateLock = NSLock()
  private var unsafeIsStopped: Bool = false
  private var isStopped: Bool {
    get {
      stateLock.lock()
      defer { stateLock.unlock() }
      return unsafeIsStopped
    }
    set {
      stateLock.lock()
      unsafeIsStopped = newValue
      stateLock.unlock()
    }
  }

  // MARK: - Init

  /// Creates a backbone interface connecting to a TCP host and port.
  public init(
    name: String,
    host: String,
    port: UInt16,
    reconnectWait: TimeInterval = BackboneInterface.defaultReconnectWait,
    maxReconnectTries: Int? = BackboneInterface.defaultMaxReconnectTries
  ) {
    self.name = name
    self.host = host
    self.port = port
    self.reconnectWait = reconnectWait
    self.maxReconnectTries = maxReconnectTries
    self.queue = DispatchQueue(label: "ReticulumSwift.BackboneInterface.\(name)")
  }

  // MARK: - Interface lifecycle

  /// Brings the interface online, waiting up to ``initialConnectTimeout`` for the initial
  /// dial to connect or fail.
  ///
  /// Python's `__init__` runs `initial_connect()` inline (`SYNCHRONOUS_START = True`,
  /// `BackboneInterface.py:909-912`), and `send()` drops packets while offline, so an
  /// announce on the line after `start()` must find the connection up. It never throws.
  /// Don't call it from the main thread: a peer that never answers holds it for the full
  /// timeout, as in Python.
  public func start() throws {
    stateLock.lock()
    unsafeIsStopped = false
    reconnectAttempts = 0
    stateLock.unlock()
    let outcome = DispatchSemaphore(value: 0)
    openConnection(signalling: outcome)
    _ = outcome.wait(timeout: .now() + Self.initialConnectTimeout)
  }

  /// Takes the interface offline and releases its resources.
  public func stop() {
    stateLock.lock()
    unsafeIsStopped = true
    let conn = connection
    connection = nil
    stateLock.unlock()
    isOnline = false
    conn?.cancel()
  }

  // MARK: - Packet send

  /// Transmits `packet` on the interface.
  public func send(_ packet: Packet) throws {
    stateLock.lock()
    let conn = connection
    stateLock.unlock()
    guard let conn, isOnline else { return }
    let raw = try packet.pack()
    let framed = framePacketBytes(raw)
    counters.addTx(bytes: raw.count)
    conn.send(content: framed, completion: .contentProcessed { _ in })
  }

  /// Produce the on-wire bytes for an outbound packet: apply the IFAC mask
  /// (when configured) then HDLC-frame.
  ///
  /// Mirrors the central IFAC application
  /// in Python `Transport.transmit`, matching how `TCPClientInterface.send`
  /// frames its bytes. Factored out of `send(_:)` so the IFAC/framing path is
  /// unit-testable without a live `NWConnection`.
  func framePacketBytes(_ raw: Data) -> Data {
    HDLC.frame(wrapIfac(raw))
  }

  // MARK: - Connection management

  /// The same socket options the TCP client dials with—Python configures both identically
  /// (`BackboneInterface.py:655-660`), and both take them from ``RNSSocketOptions``.

  /// The exact `NWProtocolTCP.Options` instance the last dial handed to Network.framework,
  /// recorded because it's the only thing assertable—see ``RNSSocketOptions``.
  @Locked private(set) var handedOverTCPOptionsForTesting: NWProtocolTCP.Options?

  /// The connection currently in use, for tests that check the dropped one is cancelled.
  var currentConnectionForTesting: NWConnection? {
    stateLock.lock()
    defer { stateLock.unlock() }
    return connection
  }

  private func openConnection(signalling outcome: DispatchSemaphore? = nil) {
    let endpoint = NWEndpoint.hostPort(
      host: NWEndpoint.Host(host),
      port: .orAny(port)
    )
    // Python: `set_timeouts_linux()` + `TCP_NODELAY` on every backbone socket
    // (BackboneInterface.py:626-627, :655-660)—the same options the TCP client uses,
    // for the same reason: without keepalive a peer that vanished without sending FIN
    // leaves this connection `.ready` forever and the reconnect below never fires.
    let socketOptions = RNSSocketOptions.tcpParameters(connectTimeout: Self.initialConnectTimeout)
    handedOverTCPOptionsForTesting = socketOptions.options
    let conn = NWConnection(to: endpoint, using: socketOptions.parameters)
    // Re-check stopped and publish the connection atomically (see LocalInterface).
    stateLock.lock()
    guard !unsafeIsStopped else {
      stateLock.unlock()
      return
    }
    let superseded = connection
    connection = conn
    decoder = HDLC.FrameDecoder()
    stateLock.unlock()
    // A peer that sent FIN leaves the replaced connection in CLOSE_WAIT until it's cancelled.
    superseded?.cancel()

    conn.stateUpdateHandler = { [weak self] state in
      guard let self, !self.isStopped, self.isCurrent(conn) else { return }
      switch state {
      case .ready:
        self.isOnline = true
        self.noteConnected()
        self.stateLock.lock()
        self.reconnectAttempts = 0
        self.stateLock.unlock()
        self.beginReceiveLoop()
        outcome?.signal()
        Reticulum.log(
          "BackboneInterface \(self.name) connected to \(self.host):\(self.port)",
          level: .debug)

      case .failed(let error):
        Reticulum.log(
          "BackboneInterface \(self.name) connection failed: \(error)",
          level: .warning)
        self.isOnline = false
        conn.cancel()
        self.scheduleReconnect()
        outcome?.signal()

      case .waiting(let error):
        // A refused or unreachable peer. Network.framework retries it only when the network
        // path changes, so cancel and redial on Python's clock (`BackboneInterface.py:1004-1031`).
        Reticulum.log(
          "BackboneInterface \(self.name) connection attempt failed: \(error)",
          level: .debug)
        self.isOnline = false
        conn.cancel()
        self.scheduleReconnect()
        outcome?.signal()

      case .cancelled:
        self.isOnline = false

      default:
        break
      }
    }

    conn.start(queue: queue)
  }

  /// Whether `conn` is still the connection in use.
  ///
  /// A replaced connection's callbacks keep arriving, and acting on them would take the live
  /// one offline.
  private func isCurrent(_ conn: NWConnection) -> Bool {
    stateLock.lock()
    defer { stateLock.unlock() }
    return connection === conn
  }

  private func scheduleReconnect() {
    stateLock.lock()
    // A single disconnect can trigger both the .failed state handler and the
    // receive-error callback; `reconnectPending` collapses them so only ONE
    // reconnect loop is scheduled (was: two concurrent overlapping loops).
    if unsafeIsStopped || reconnectPending {
      stateLock.unlock()
      return
    }
    let attempts = reconnectAttempts
    if let maxTries = maxReconnectTries, attempts >= maxTries {
      stateLock.unlock()
      Reticulum.log(
        "BackboneInterface \(name) reached max reconnect tries (\(maxTries)), giving up.",
        level: .error)
      Reticulum.interfaceFailed(
        "The interface \(displayName) experienced an unrecoverable error and is being torn down. "
          + "Restart Reticulum to attempt to open this interface again.")
      return
    }
    reconnectAttempts = attempts + 1
    reconnectPending = true
    let attempt = reconnectAttempts
    stateLock.unlock()
    Reticulum.log(
      "BackboneInterface \(name) scheduling reconnect in \(reconnectWait)s (attempt \(attempt))",
      level: .verbose)

    queue.asyncAfter(deadline: .now() + reconnectWait) { [weak self] in
      guard let self else { return }
      self.stateLock.lock()
      self.reconnectPending = false
      let stopped = self.unsafeIsStopped
      self.stateLock.unlock()
      guard !stopped else { return }
      self.openConnection()
    }
  }

  private func beginReceiveLoop() {
    stateLock.lock()
    let conn = connection
    let decoder = self.decoder
    stateLock.unlock()
    guard let conn else { return }
    receive(on: conn, decoder: decoder)
  }

  /// Reads `conn` until it ends, with its own decoder, so a superseded connection never feeds
  /// the live one's decoder or starts a second receive on it.
  private func receive(on conn: NWConnection, decoder: HDLC.FrameDecoder) {
    // Only this connection's receive chain feeds the decoder, one callback at a time.
    nonisolated(unsafe) let decoder = decoder
    conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) {
      [weak self] data, _, isComplete, error in
      guard let self, !self.isStopped else { return }

      if let data, !data.isEmpty {
        let frames = unsafe decoder.feed(data, hwMtu: self.hwMtu, ifacSize: self.ifacSize)
        for frame in frames {
          self.counters.addRx(bytes: frame.count)
          if let h = self.rawInboundHandler {
            h(frame, self)
          } else if let packet = try? Packet.unpack(frame) {
            self.inboundHandler?(packet, self)
          }
        }
      }

      if error != nil || isComplete {
        // A receive that completes on a replaced connection must not touch the live one.
        guard self.isCurrent(conn) else { return }
        if let error {
          Reticulum.log("BackboneInterface \(self.name) receive error: \(error)", level: .warning)
        } else {
          Reticulum.log(
            "BackboneInterface \(self.name) connection closed by remote, reconnecting…",
            level: .warning)
        }
        self.isOnline = false
        conn.cancel()
        self.scheduleReconnect()
        return
      }

      unsafe self.receive(on: conn, decoder: decoder)
    }
  }
}

extension BackboneInterface {
  /// `tunnels_allowed = True` (`BackboneInterface.py:889`).
  public var tunnelsAllowed: Bool { true }
}
