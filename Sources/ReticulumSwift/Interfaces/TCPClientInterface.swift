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

/// Connects to a remote Reticulum node over TCP and exchanges HDLC-framed packet bytes, or
/// KISS-framed ones with a software TNC.
///
/// `@unchecked Sendable`: `stateLock` guards the connection state and `@Locked` the settings.
public final class TCPClientInterface: Interface, MtuAutoconfiguringInterface, @unchecked Sendable {
  /// Mode, announce rate control and the other settable configuration; see ``InterfaceState``.
  public let interfaceState = InterfaceState()

  /// Python marks this type discoverable (`TCPInterface.py:134`).
  ///
  /// The announcer
  /// still needs `discoverable` set from config before it announces anything.
  public let supportsDiscovery = true
  /// Interface name as it appears in configuration and status output.
  public let name: String
  /// Host the client connects to.
  public let host: String
  /// TCP port the client connects to.
  public let port: UInt16
  /// Nominal interface bitrate in bits per second.
  @Locked public var bitrate: Int = 10_000_000
  private let onlineFlag = LockedFlag(false)
  /// Whether the interface is up and able to carry traffic.
  public private(set) var isOnline: Bool {
    get { onlineFlag.value }
    set { onlineFlag.value = newValue }
  }

  // Python TCPClientInterface: HW_MTU = 262144, AUTOCONFIGURE_MTU = True
  /// Hardware maximum transmission unit in bytes.
  @Locked public var hwMtu: Int? = 262_144
  /// Whether the link maximum transmission unit is negotiated with the peer.
  public var autoconfigureMtu: Bool { !fixedMtu }
  /// Whether `hwMtu` is the configured `fixed_mtu`.
  public let fixedMtu: Bool
  let kissFraming: Bool
  private let i2pTunneled: Bool

  /// Called with each packet decoded from an inbound frame.
  @Locked public var inboundHandler: (@Sendable (Packet, any Interface) -> Void)?
  /// Called with each inbound frame, before packet decoding.
  @Locked public var rawInboundHandler: (@Sendable (Data, any Interface) -> Void)?
  /// Identity authenticating this interface under IFAC, or `nil` when IFAC is off.
  @Locked public var ifacIdentity: Identity?
  /// Derived IFAC key used to sign and verify frames.
  @Locked public var ifacKey: Data?
  /// IFAC authentication field size in bytes.
  @Locked public var ifacSize: Int = Constants.defaultIfacSize

  /// Seconds `start()` waits for the initial connect.
  ///
  /// Python: `TCPClientInterface.INITIAL_CONNECT_TIMEOUT = 5`.
  public static let initialConnectTimeout: TimeInterval = 5

  /// Seconds between reconnection attempts.
  ///
  /// Python: `TCPClientInterface.RECONNECT_WAIT = 5`.
  @Locked public var reconnectWait: TimeInterval = 5
  /// Maximum reconnect attempts. nil = unlimited, matching Python's
  /// `RECONNECT_MAX_TRIES = None`.
  ///
  /// Config key: `max_reconnect_tries`.
  @Locked public var maxReconnectTries: Int?

  /// Lock-guarded: written from this interface's I/O queue while the UI and
  /// status reporting read from another thread.
  ///
  /// See `InterfaceCounters`.
  private let counters = InterfaceCounters()
  /// Total bytes received on this interface.
  public var rxBytes: Int { counters.rxBytes }
  /// Total bytes transmitted on this interface.
  public var txBytes: Int { counters.txBytes }

  private var connection: NWConnection?
  private let queue: DispatchQueue
  private var reconnectTimer: DispatchSourceTimer?
  private var reconnectCount: Int = 0
  private var everConnected = false
  private var stopped = false
  private var dials = 0
  /// Guards `connection`, `reconnectTimer`, `reconnectCount`, `stopped`,
  /// `everConnected` and `dials`, which are touched both from the caller thread (start/stop/send)
  /// and from this interface's serial queue (connect/stateUpdate/receive).
  ///
  /// Mirrors the
  /// same lock in ``LocalInterface``; without it a reconnect firing from the timer can
  /// assign `connection` just after `stop()` nil'd it, leaving a connection that keeps
  /// redialing after teardown.
  private let stateLock = NSLock()

  private var isStopped: Bool {
    stateLock.lock()
    defer { stateLock.unlock() }
    return stopped
  }

  /// Python `TCPClientInterface.__str__` (`TCPInterface.py:456-462`):
  /// `"TCPInterface["+str(self.name)+"/"+ip_str+":"+str(self.target_port)+"]"`. `target_ip` is the
  /// configured `target_host` unchanged, and an IPv6 literal is in brackets.
  ///
  /// Only a server-spawned client uses the `"Client on …"` form, because Python names it `"Client
  /// on "+servername` (`TCPInterface.py:590`) and `rnstatus` hides every interface that starts with
  /// `TCPInterface[Client` (`rnstatus.py:397`).
  public var displayName: String {
    let ipString = host.contains(":") ? "[\(host)]" : host
    return "TCPInterface[\(name)/\(ipString):\(port)]"
  }

  /// The live connection, for tests that need to assert on its state.
  var currentConnectionForTesting: NWConnection? {
    stateLock.lock()
    defer { stateLock.unlock() }
    return connection
  }
  /// How many times a connection has been dialed, initial attempt included.
  var dialCountForTesting: Int {
    stateLock.lock()
    defer { stateLock.unlock() }
    return dials
  }

  /// Creates a client interface connecting to a TCP host and port.
  ///
  /// `kissFraming` is for a software TNC, `i2pTunneled` selects Python's slower keepalive timers,
  /// and `fixedMtu` replaces the MTU the bitrate gives (`TCPInterface.py:103-117`).
  public init(
    name: String, host: String, port: UInt16, kissFraming: Bool = false, i2pTunneled: Bool = false,
    fixedMtu: Int? = nil
  ) {
    self.name = name
    self.host = host
    self.port = port
    self.kissFraming = kissFraming
    self.i2pTunneled = i2pTunneled
    self.fixedMtu = fixedMtu != nil
    if let fixedMtu { self.hwMtu = fixedMtu }
    self.queue = DispatchQueue(label: "ReticulumSwift.TCPClientInterface.\(name)")
  }

  /// Python's `__init__` runs `initial_connect()` inline (`SYNCHRONOUS_START = True`,
  /// `TCPInterface.py:162-165`) and, if that fails, starts the `reconnect()` thread rather
  /// than raising: a configured interface whose peer is down comes up unconnected and
  /// keeps trying.
  ///
  /// This waits the same way, up to ``initialConnectTimeout``, for the initial dial to
  /// connect or fail. `send()` drops packets while offline, so an announce or path request
  /// on the line after `start()` would otherwise never reach the wire. It never throws.
  /// Don't call it from the main thread: a peer that never answers holds it for the full
  /// timeout, as in Python.
  public func start() throws {
    stateLock.lock()
    stopped = false
    reconnectCount = 0
    stateLock.unlock()
    let outcome = DispatchSemaphore(value: 0)
    connect(signalling: outcome)
    _ = outcome.wait(timeout: .now() + Self.initialConnectTimeout)
  }

  /// Takes the interface offline and releases its resources.
  public func stop() {
    stateLock.lock()
    stopped = true
    let timer = reconnectTimer
    reconnectTimer = nil
    let conn = connection
    connection = nil
    stateLock.unlock()
    timer?.cancel()
    conn?.cancel()
    isOnline = false
  }

  /// Transmits `packet` on the interface.
  public func send(_ packet: Packet) throws {
    stateLock.lock()
    let conn = connection
    stateLock.unlock()
    guard let conn, isOnline else { return }
    let raw = try packet.pack()
    let framed = kissFraming ? KISS.frame(wrapIfac(raw)) : HDLC.frame(wrapIfac(raw))
    counters.addTx(bytes: framed.count)
    conn.send(content: framed, completion: .contentProcessed { _ in })
  }

  // MARK: - Socket options

  /// The exact `NWProtocolTCP.Options` instance the last dial handed to Network.framework,
  /// recorded because it's the only thing assertable; see ``RNSSocketOptions``.
  @Locked private(set) var handedOverTCPOptionsForTesting: NWProtocolTCP.Options?

  // MARK: - Connect / reconnect

  private func connect(signalling outcome: DispatchSemaphore? = nil) {
    let endpoint = NWEndpoint.hostPort(
      host: NWEndpoint.Host(host),
      port: .orAny(port)
    )
    // Re-check `stopped` and publish the new connection atomically, so a concurrent
    // stop() either wins (this path bails) or cancels the connection just assigned.
    stateLock.lock()
    guard !stopped else {
      stateLock.unlock()
      return
    }
    let socketOptions = RNSSocketOptions.tcpParameters(
      connectTimeout: Self.initialConnectTimeout, i2pTunneled: i2pTunneled)
    handedOverTCPOptionsForTesting = socketOptions.options
    let conn = NWConnection(to: endpoint, using: socketOptions.parameters)
    // Cancel whatever is being replaced. A reconnect fires from a timer, not from
    // stop(), so the predecessor is still live here, and a peer that sent FIN
    // leaves it in CLOSE_WAIT until something closes this half.
    let superseded = connection
    connection = conn
    dials += 1
    stateLock.unlock()
    superseded?.cancel()

    conn.stateUpdateHandler = { [weak self] state in
      guard let self else { return }
      // After a redial this handler still fires for the superseded connection.
      // Its `.cancelled` arrives once the replacement is already live. Acting on
      // it would take the healthy connection offline and schedule a redial that
      // abandons it uncancelled. Python guards the same window with `if not
      // self.reconnecting`.
      let isCurrent: Bool = {
        self.stateLock.lock()
        defer { self.stateLock.unlock() }
        return self.connection === conn
      }()
      guard isCurrent else { return }

      switch state {
      case .ready:
        self.stateLock.lock()
        self.reconnectCount = 0
        let reconnected = self.everConnected
        self.everConnected = true
        self.stateLock.unlock()
        self.isOnline = true
        // A software TNC has no tunnel to synthesize (`TCPInterface.py:260`).
        if !self.kissFraming { self.noteConnected() }
        if reconnected {
          // Python: `RNS.log("Reconnected socket for "+str(self)+".", LOG_INFO)`
          Reticulum.log("Reconnected socket for \(self.displayName).", level: .info)
        } else {
          Reticulum.log("Interface \(self.name) is up", level: .verbose)
        }
        self.beginReceiveLoop()
        outcome?.signal()

      case .waiting(let err):
        // A refused or unreachable peer surfaces as .waiting, not .failed, and
        // NWConnection keeps retrying underneath on its own schedule. Take it
        // over: cancel and redial on Python's clock, so the retry is visible in
        // the log and honours `max_reconnect_tries`.
        Reticulum.log(
          "Connection attempt for \(self.displayName) failed: \(err)",
          level: .debug)
        self.isOnline = false
        self.dropAndScheduleReconnect(conn)
        outcome?.signal()

      case .failed(let err):
        Reticulum.log("Connection for \(self.displayName) failed: \(err)", level: .debug)
        self.isOnline = false
        self.dropAndScheduleReconnect(conn)
        outcome?.signal()

      case .cancelled:
        self.isOnline = false

      default:
        break
      }
    }
    conn.start(queue: queue)
  }

  /// Close the dead connection and arm the retry timer.
  ///
  /// Cancelling matters as much as retrying: without it the socket sits in `CLOSE_WAIT`
  /// for the life of the process once the peer has sent FIN.
  private func dropAndScheduleReconnect(_ conn: NWConnection) {
    conn.cancel()
    stateLock.lock()
    let stopped = self.stopped
    let count = reconnectCount
    stateLock.unlock()
    guard !stopped else { return }
    if let max = maxReconnectTries, count >= max {
      // Python: "Max reconnection attempts reached for …" then teardown.
      Reticulum.log("Max reconnection attempts reached for \(displayName)", level: .error)
      Reticulum.interfaceFailed(
        "The interface \(displayName) experienced an unrecoverable error and is being torn down. "
          + "Restart Reticulum to attempt to open this interface again.")
      return
    }
    scheduleReconnect()
  }

  private func scheduleReconnect() {
    let timer = DispatchSource.makeTimerSource(queue: queue)
    timer.schedule(deadline: .now() + reconnectWait)
    timer.setEventHandler { [weak self] in
      guard let self, !self.isStopped else { return }
      self.connect()
    }
    // Publish before resuming, and under the same lock that `stop()` takes. Resuming
    // first leaves a window in which a concurrent `stop()` cancels the *previous* timer
    // and never observes this one, leaving an interface that keeps dialing after
    // teardown.
    stateLock.lock()
    // `cancelUnstarted()`, not `cancel()`: this timer hasn't been resumed, and releasing a
    // suspended dispatch source traps in libdispatch.
    guard !stopped else {
      stateLock.unlock()
      timer.cancelUnstarted()
      return
    }
    reconnectCount += 1
    reconnectTimer?.cancel()
    reconnectTimer = timer
    stateLock.unlock()
    timer.resume()
  }

  private func beginReceiveLoop() {
    stateLock.lock()
    let current = connection
    stateLock.unlock()
    guard let current else { return }
    // Each connection gets a fresh frame decoder; carrying a half-decoded frame
    // across a reconnect would corrupt the first packet of the new session.
    if kissFraming {
      let decoder = KISS.FrameDecoder()
      // The high nibble is a TNC port, which Python strips (`TCPInterface.py:384-388`).
      receive(on: current) { data, _, _ in
        decoder.feed(data).filter { $0.command & 0x0F == KISS.cmdData }.map(\.data)
      }
    } else {
      let decoder = HDLC.FrameDecoder()
      receive(on: current) { decoder.feed($0, hwMtu: $1, ifacSize: $2) }
    }
  }

  /// Reads `current` until it ends.
  ///
  /// The loop keeps its own connection and decoder, so a superseded connection
  /// never feeds the live one's decoder or starts a second receive on it.
  private func receive(
    on current: NWConnection, decode: @escaping (Data, _ hwMtu: Int?, _ ifacSize: Int) -> [Data]
  ) {
    // Only this connection's receive chain feeds the decoder, one callback at a time.
    nonisolated(unsafe) let decode = decode
    current.receive(minimumIncompleteLength: 1, maximumLength: 4096) {
      [weak self] data, _, isComplete, error in
      guard let self else { return }
      if let data, !data.isEmpty {
        let frames = unsafe decode(data, self.hwMtu, self.ifacSize)
        for frame in frames {
          self.counters.addRx(bytes: frame.count)  // Python counts unframed payload bytes
          if let h = self.rawInboundHandler {
            h(frame, self)
          } else if let packet = try? Packet.unpack(frame) {
            self.inboundHandler?(packet, self)
          }
        }
      }
      if error != nil || isComplete {
        // A receive that completes on a superseded connection must not touch the
        // live one: it would take a healthy interface offline and start a second
        // retry loop.
        self.stateLock.lock()
        let isCurrent = self.connection === current
        self.stateLock.unlock()
        guard isCurrent else { return }
        // The peer hung up or the link broke. Python drops out of `read_loop` into `teardown()` and
        // `reconnect()`.
        Reticulum.log(
          "Interface \(self.name) lost its connection to \(self.host):\(self.port)",
          level: .verbose)
        self.isOnline = false
        self.dropAndScheduleReconnect(current)
        return
      }
      unsafe self.receive(on: current, decode: decode)
    }
  }
}

extension TCPClientInterface {
  /// `tunnels_allowed = True` (`TCPInterface.py:129`).
  public var tunnelsAllowed: Bool { true }
}
