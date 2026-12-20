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

/// The initiator half of rnsh: opens a link to a listener and runs one command over it.
///
/// Python reference: `RNS/Utilities/rnsh/initiator.py`. The listener (`rnsh -l`) isn't ported.
public enum RNSHClient {
  /// Where ``connect(transport:identity:destinationHash:command:clientVersion:timeout:onStage:onEvent:)`` is.
  public enum Stage: Equatable, Sendable {
    case requestingPath
    case establishingLink
    case identifying
  }

  /// Why a connection didn't open.
  public enum ConnectError: Error, Equatable {
    case pathNotFound
    case identityUnknown
    case linkTimedOut
    case failed(String)
  }

  /// Opens a link to `destinationHash`, identifies as `identity` and starts `command`.
  ///
  /// Blocks until the link is up, so call it off the main thread. The session reports
  /// ``RNSHClientSession/Event/closed`` when the link goes down; tear it down with
  /// ``RNSHClientSession/disconnect()``.
  public static func connect(
    transport: Transport,
    identity: Identity,
    destinationHash: Data,
    command: RNSHClientSession.Command,
    clientVersion: String = Reticulum.version,
    timeout: TimeInterval = Transport.pathRequestTimeout,
    onStage: ((Stage) -> Void)? = nil,
    onEvent: @escaping @Sendable (RNSHClientSession.Event) -> Void
  ) -> Result<RNSHClientSession, ConnectError> {
    let opener = RNCopyLinkOpener(
      transport: transport, destinationHash: destinationHash, timeout: timeout,
      appName: RNSHProtocol.appName, aspects: [])
    let link: Link
    switch opener.open(
      onStage: { stage in
        if case .requestingPath = stage { onStage?(.requestingPath) }
        if case .establishingLink = stage { onStage?(.establishingLink) }
      }, onTick: nil)
    {
    case .pathNotFound: return .failure(.pathNotFound)
    case .identityUnknown: return .failure(.identityUnknown)
    case .failed(let message): return .failure(.failed(message))
    case .opened(let opened, _, _):
      guard opened.status == .active else {
        try? opened.teardown()
        return .failure(.linkTimedOut)
      }
      link = opened
    }

    onStage?(.identifying)
    // Python waits for the listener to enter WAIT_IDENT before identifying (`initiator.py:186-190`).
    let rtt = link.rtt ?? 0
    Thread.sleep(forTimeInterval: min(1, rtt * 1.1 + 0.05))
    do {
      try link.identify(as: identity)
      let session = try RNSHClientSession(
        channel: link.getChannel(), command: command, clientVersion: clientVersion,
        onEvent: onEvent)
      session.link = link
      link.onClosed = { [weak session] _ in session?.linkClosed() }
      // Python allows the version reply `max(rtt * 20, 5)` seconds (`initiator.py:226`).
      try session.start(versionTimeout: max(rtt * 20, 5))
      if link.status == .closed { session.linkClosed() }
      return .success(session)
    } catch {
      try? link.teardown()
      return .failure(.failed("\(error)"))
    }
  }
}

/// One rnsh command running over a channel: the version exchange, then input, output and resizes.
public final class RNSHClientSession: @unchecked Sendable {
  /// What the server sent, in arrival order.
  public enum Event: Equatable, Sendable {
    /// The server answered the version exchange and the command went out.
    case connected(serverVersion: String)
    /// Bytes the command wrote to stdout or stderr.
    case output(Data)
    /// The command finished with this return code.
    case exited(Int?)
    /// The server refused or failed; Python's initiator hangs up on any error (`initiator.py:192-197`).
    case error(String, fatal: Bool)
    /// The link went down.
    case closed
  }

  /// The command to run and the terminal it gets.
  ///
  /// The command always runs on a pseudo-terminal: on macOS, Python's server never reported
  /// output or an exit for an all-pipes command when this was ported.
  public struct Command: Equatable, Sendable {
    /// The argument vector, or `nil` for the server's default shell.
    public var cmdline: [String]?
    /// The `TERM` the remote process sees.
    public var term: String?
    /// Terminal height in rows.
    public var rows: Int?
    /// Terminal width in columns.
    public var cols: Int?

    /// Creates a command.
    public init(cmdline: [String]?, term: String?, rows: Int?, cols: Int?) {
      self.cmdline = cmdline
      self.term = term
      self.rows = rows
      self.cols = cols
    }
  }

  private let channel: Channel
  private let command: Command
  private let clientVersion: String
  private let onEvent: @Sendable (Event) -> Void
  fileprivate weak var link: Link?

  private let lock = NSLock()
  private var outbox: [MessageBase] = []
  private var connected = false
  private var finished = false
  private var flushing = false
  private var retryScheduled = false

  /// Registers the rnsh message types on `channel` and listens for the server.
  public init(
    channel: Channel, command: Command, clientVersion: String,
    onEvent: @escaping @Sendable (Event) -> Void
  ) throws {
    self.channel = channel
    self.command = command
    self.clientVersion = clientVersion
    self.onEvent = onEvent
    try RNSHProtocol.registerMessageTypes(channel: channel)
    channel.addMessageHandler { [weak self] message in self?.handle(message) ?? false }
  }

  /// Sends the version; the command follows the server's answer.
  ///
  /// Reports ``Event/error(_:fatal:)`` if no answer comes within `versionTimeout`.
  public func start(versionTimeout: TimeInterval = 5) throws {
    let version = RNSHVersionInfoMessage()
    version.swVersion = clientVersion
    try channel.send(version)
    DispatchQueue.global().asyncAfter(deadline: .now() + versionTimeout) { [weak self] in
      guard let self else { return }
      let silent = self.lock.withLock { !self.connected && !self.finished }
      if silent { self.onEvent(.error("The server didn't answer.", fatal: true)) }
    }
  }

  /// Sends keystrokes or other input to the command's stdin.
  public func send(_ data: Data) {
    let chunkLength = max(1, channel.mdu - StreamDataMessage.headerLength)
    var offset = 0
    lock.withLock {
      while offset < data.count {
        let message = RNSHStreamDataMessage()
        message.streamID = RNSHProtocol.streamIDStdin
        message.data = Data(
          data[data.index(data.startIndex, offsetBy: offset)...].prefix(chunkLength))
        outbox.append(message)
        offset += chunkLength
      }
    }
    flush()
  }

  /// Tells the server the terminal changed size.
  public func resize(rows: Int, cols: Int) {
    let message = RNSHWindowSizeMessage()
    message.rows = rows
    message.cols = cols
    message.hpix = 0
    message.vpix = 0
    lock.withLock { outbox.append(message) }
    flush()
  }

  /// Hangs up.
  public func disconnect() {
    try? link?.teardown()
    linkClosed()
  }

  fileprivate func linkClosed() {
    let first = lock.withLock {
      defer {
        finished = true
        outbox.removeAll()
      }
      return !finished
    }
    if first { onEvent(.closed) }
  }

  private func handle(_ message: MessageBase) -> Bool {
    switch message {
    case let version as RNSHVersionInfoMessage:
      let first = lock.withLock {
        guard !connected else { return false }
        connected = true
        outbox.insert(executeMessage(), at: 0)
        return true
      }
      if first {
        flush()
        onEvent(.connected(serverVersion: version.swVersion))
      }
    case let stream as RNSHStreamDataMessage:
      if !stream.data.isEmpty { onEvent(.output(stream.data)) }
    case let exited as RNSHCommandExitedMessage:
      onEvent(.exited(exited.returnCode))
    case let error as RNSHErrorMessage:
      onEvent(.error(error.msg ?? "", fatal: error.fatal))
    default:
      return false
    }
    return true
  }

  private func executeMessage() -> MessageBase {
    let execute = RNSHExecuteCommandMessage()
    execute.cmdline = command.cmdline
    execute.term = command.term
    execute.rows = command.rows
    execute.cols = command.cols
    // The server packs all four sizes with `struct.pack("HHHH")`; `None` skips the resize.
    execute.hpix = 0
    execute.vpix = 0
    return execute
  }

  /// Sends queued messages in order while the channel window has room.
  ///
  /// Sends outside the lock: a local peer's reply can re-enter `handle` before `send` returns.
  private func flush() {
    let claimed = lock.withLock {
      guard connected, !flushing else { return false }
      flushing = true
      return true
    }
    guard claimed else { return }
    while true {
      let next: MessageBase? = lock.withLock {
        guard !finished, let first = outbox.first, channel.isReadyToSend() else {
          flushing = false
          return nil
        }
        outbox.removeFirst()
        return first
      }
      guard let next else { break }
      do {
        try channel.send(next)
      } catch {
        lock.withLock {
          outbox.insert(next, at: 0)
          flushing = false
        }
        break
      }
    }
    scheduleRetry()
  }

  private func scheduleRetry() {
    let schedule = lock.withLock {
      guard !finished, !outbox.isEmpty, !retryScheduled else { return false }
      retryScheduled = true
      return true
    }
    guard schedule else { return }
    // Python's initiator polls the window every 10 ms (`initiator.py:357`).
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.02) { [weak self] in
      guard let self else { return }
      self.lock.withLock { self.retryScheduled = false }
      self.flush()
    }
  }
}
