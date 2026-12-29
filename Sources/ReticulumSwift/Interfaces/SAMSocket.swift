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

// MARK: - SAMSocket errors

/// A failure raised by a SAM bridge socket.
public enum SAMSocketError: Error, Equatable {
  case connectFailed(String)
  case timeout
  case closed
  /// A SAM command was answered with RESULT != OK.
  case samFailure(String)
}

// MARK: - SAMSocket protocol

/// One TCP connection to the SAM bridge of a running i2pd daemon.
///
/// SAM connections have two phases:
///  1. **Handshake**: line-oriented request/reply (`HELLO`, `SESSION CREATE`,
///     `NAMING LOOKUP`, `STREAM CONNECT`), driven by `write` + `readLine`.
///  2. **Data**: after `STREAM CONNECT` succeeds the same TCP connection
///     becomes the raw byte pipe to the remote I2P destination; entered with
///     `startStreaming`.
///
/// Follows the `RNodeTransport` pattern: `I2PInterfacePeer` speaks this
/// protocol, production uses `NWSAMSocket`, tests inject scripted sockets.
public protocol SAMSocket: AnyObject, Sendable {
  /// Open the TCP connection to the SAM bridge. Blocks the calling thread
  /// until connected or throws. Never call from the socket's own queue.
  func connect(timeout: TimeInterval) throws

  /// Send raw bytes (SAM command lines during handshake, stream data after).
  func write(_ data: Data)

  /// Read one LF-terminated reply line (without the newline). Blocks the
  /// calling thread up to `timeout`.
  func readLine(timeout: TimeInterval) throws -> String

  /// Switch to the data phase: every received byte from now on, including any
  /// bytes that arrived after the last reply line, is passed to `handler`.
  /// `onClose` fires once when the connection dies remotely or errors (not on
  /// local `close()`).
  func startStreaming(
    _ handler: @escaping @Sendable (Data) -> Void,
    onClose: @escaping @Sendable () -> Void)

  /// Close the connection. Suppresses `onClose`.
  func close()
}

// MARK: - NWSAMSocket (production implementation)

/// `SAMSocket` over `NWConnection`, always to the local SAM bridge
/// (`127.0.0.1:<samPort>`).
///
/// The blocking handshake calls are intended to run
/// on a peer's dedicated dial queue, mirroring Python's thread-per-peer
/// `tunnel_job` model, while NWConnection callbacks run on an internal queue.
///
/// `@unchecked Sendable`: `cond` guards the connection and stream state.
public final class NWSAMSocket: SAMSocket, @unchecked Sendable {

  private let host: String
  private let port: UInt16
  private let i2pTunneled: Bool
  private let queue: DispatchQueue

  private let cond = NSCondition()
  // `cond` guards all state below.
  private var conn: NWConnection?
  private var buffer = Data()
  private var ready = false
  private var failed = false
  private var closed = false
  private var locallyClosed = false
  private var streamHandler: (@Sendable (Data) -> Void)?
  private var closeHandler: (@Sendable () -> Void)?

  /// The exact `NWProtocolTCP.Options` instance the last connect handed to Network.framework,
  /// recorded because it's the only thing assertable; see ``RNSSocketOptions``.
  @Locked private(set) var handedOverTCPOptionsForTesting: NWProtocolTCP.Options?

  /// Creates a socket addressed at the SAM bridge.
  public convenience init(host: String = "127.0.0.1", port: UInt16) {
    self.init(host: host, port: port, i2pTunneled: true)
  }

  /// Creates a socket to any host. `i2pTunneled` selects the slower keepalive timers for I2P.
  init(host: String, port: UInt16, i2pTunneled: Bool) {
    self.host = host
    self.port = port
    self.i2pTunneled = i2pTunneled
    self.queue = DispatchQueue(label: "ReticulumSwift.NWSAMSocket.\(port)")
  }

  /// Connects to the bridge, waiting up to `timeout`.
  public func connect(timeout: TimeInterval) throws {
    guard let nwPort = NWEndpoint.Port(rawValue: port) else {
      throw SAMSocketError.connectFailed("invalid SAM port \(port)")
    }
    // To the bridge, this carries I2P-tunneled traffic, so it takes Python's I2P timing set: `I2PInterfacePeer`
    // and `I2PInterface` both set `i2p_tunneled = True` (`I2PInterface.py:356`, `:742`), which
    // selects `I2P_USER_TIMEOUT` and `I2P_PROBE_*` in `TCPClientInterface.set_timeouts_*`
    // (`TCPInterface.py:190-194`, `:204-207`). The direct-TCP timers would tear down a healthy
    // tunnel, because I2P round trips are long.
    let socketOptions = RNSSocketOptions.tcpParameters(i2pTunneled: i2pTunneled)
    handedOverTCPOptionsForTesting = socketOptions.options
    let connection = NWConnection(
      to: .hostPort(host: NWEndpoint.Host(host), port: nwPort),
      using: socketOptions.parameters
    )
    cond.lock()
    conn = connection
    cond.unlock()

    connection.stateUpdateHandler = { [weak self] state in
      guard let self else { return }
      switch state {
      case .ready:
        self.cond.lock()
        self.ready = true
        self.cond.broadcast()
        self.cond.unlock()
        self.receiveLoop(connection)
      case .failed, .cancelled:
        self.markClosed()
      case .waiting:
        // A refused bridge. Network.framework retries it only when the network path changes,
        // so the dial fails here, as Python's `open_connection` does (`i2plib/aiosam.py:26`).
        self.cond.lock()
        if !self.ready { self.failed = true }
        self.cond.broadcast()
        self.cond.unlock()
      default:
        break
      }
    }
    connection.start(queue: queue)

    let deadline = Date().addingTimeInterval(timeout)
    cond.lock()
    while !ready && !failed && !closed {
      if !cond.wait(until: deadline) { break }
    }
    let ok = ready
    cond.unlock()
    guard ok else {
      connection.cancel()
      throw SAMSocketError.connectFailed("\(host):\(port) unreachable")
    }
  }

  /// Sends `data` to the bridge.
  public func write(_ data: Data) {
    cond.lock()
    let conn = self.conn
    cond.unlock()
    conn?.send(
      content: data,
      completion: .contentProcessed { [weak self] error in
        if error != nil { self?.markClosed() }
      })
  }

  /// Reads one newline-terminated reply, waiting up to `timeout`.
  public func readLine(timeout: TimeInterval) throws -> String {
    let deadline = Date().addingTimeInterval(timeout)
    cond.lock()
    defer { cond.unlock() }
    while true {
      if let nl = buffer.firstIndex(of: 0x0A) {
        let lineData = buffer[buffer.startIndex..<nl]
        buffer.removeSubrange(buffer.startIndex...nl)
        return String(decoding: lineData, as: UTF8.self)
          .trimmingCharacters(in: .init(charactersIn: "\r"))
      }
      if closed { throw SAMSocketError.closed }
      if !cond.wait(until: deadline) { throw SAMSocketError.timeout }
    }
  }

  /// Switches the socket to streaming mode, delivering every inbound chunk to `handler`.
  public func startStreaming(
    _ handler: @escaping @Sendable (Data) -> Void,
    onClose: @escaping @Sendable () -> Void
  ) {
    // On the receive queue, so the bytes pipelined behind the STREAM STATUS line go out first
    // and no later chunk runs the handler alongside them.
    queue.async { [self] in
      cond.lock()
      streamHandler = handler
      closeHandler = onClose
      let leftover = buffer
      buffer.removeAll()
      let alreadyClosed = closed && !locallyClosed
      cond.unlock()

      if !leftover.isEmpty { handler(leftover) }
      if alreadyClosed { onClose() }
    }
  }

  /// Closes the socket.
  public func close() {
    cond.lock()
    locallyClosed = true
    closed = true
    let conn = self.conn
    self.conn = nil
    cond.broadcast()
    cond.unlock()
    conn?.cancel()
  }

  // MARK: - Internals

  private func receiveLoop(_ connection: NWConnection) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) {
      [weak self] data, _, isComplete, error in
      guard let self else { return }
      if let data, !data.isEmpty {
        self.cond.lock()
        let handler = self.streamHandler
        if handler == nil { self.buffer.append(data) }
        self.cond.broadcast()
        self.cond.unlock()
        handler?(data)
      }
      if error != nil || isComplete {
        self.markClosed()
        return
      }
      self.receiveLoop(connection)
    }
  }

  /// Mark the connection dead and fire `closeHandler` exactly once
  /// (unless the close was locally requested).
  private func markClosed() {
    cond.lock()
    let wasClosed = closed
    let local = locallyClosed
    closed = true
    if !ready { failed = true }
    let handler = closeHandler
    closeHandler = nil
    cond.broadcast()
    cond.unlock()
    if !wasClosed && !local { handler?() }
  }
}
