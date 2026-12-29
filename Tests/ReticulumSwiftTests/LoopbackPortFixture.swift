//===----------------------------------------------------------------------===//
// Copyright (c) 2026 ReticulumSwift contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import Darwin
import Foundation
import Network
import ReticulumSwift
import XCTest

/// What a connect attempt to a loopback port found waiting there.
enum LoopbackPortState: Equatable {
  /// Nothing is bound to the port, so the kernel answers the connect with a reset.
  case refused
  /// Something is listening and took the connection.
  case accepting
  /// The connect drew no answer inside the probe window.
  ///
  /// A socket bound to the port without listening produces this: macOS drops the
  /// incoming segment instead of resetting it, so a client hangs until its own
  /// timeout rather than failing fast.
  case unanswered
}

/// Reports what a connect to `port` on 127.0.0.1 meets, without leaving a connection open.
///
/// A probe that can't be set up reports ``LoopbackPortState/unanswered``, because every
/// caller treats anything other than ``LoopbackPortState/refused`` as unusable.
func loopbackPortState(_ port: UInt16, timeout: TimeInterval = 0.25) -> LoopbackPortState {
  let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
  guard fd >= 0 else { return .unanswered }
  defer { Darwin.close(fd) }

  let flags = Darwin.fcntl(fd, F_GETFL, 0)
  guard flags >= 0, Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK) >= 0 else {
    return .unanswered
  }

  var addr = sockaddr_in()
  addr.sin_family = sa_family_t(AF_INET)
  addr.sin_port = port.bigEndian
  Darwin.inet_aton("127.0.0.1", &addr.sin_addr)
  let connected = withUnsafePointer(to: &addr) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
      Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
    }
  }
  if connected == 0 { return .accepting }
  let immediate = Darwin.errno
  if immediate == ECONNREFUSED { return .refused }
  guard immediate == EINPROGRESS else { return .unanswered }

  var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
  let milliseconds = Int32((timeout * 1000).rounded())
  guard Darwin.poll(&descriptor, 1, max(1, milliseconds)) > 0 else { return .unanswered }

  var pending: Int32 = 0
  var size = socklen_t(MemoryLayout<Int32>.size)
  guard Darwin.getsockopt(fd, SOL_SOCKET, SO_ERROR, &pending, &size) == 0 else {
    return .unanswered
  }
  switch pending {
  case 0: return .accepting
  case ECONNREFUSED: return .refused
  default: return .unanswered
  }
}

/// Asks the kernel for a loopback port that was free at the moment it answered.
///
/// Binding to port 0 makes the kernel pick from the ephemeral range and hand back a port
/// nothing else holds. Closing the socket releases it again: an unaccepted listener leaves
/// no `TIME_WAIT` behind, so the port is immediately bindable and connects to it are refused.
func kernelAssignedLoopbackPort() -> UInt16? {
  let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
  guard fd >= 0 else { return nil }
  defer { Darwin.close(fd) }

  var addr = sockaddr_in()
  addr.sin_family = sa_family_t(AF_INET)
  addr.sin_port = 0
  Darwin.inet_aton("127.0.0.1", &addr.sin_addr)
  let bound = withUnsafePointer(to: &addr) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
      Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
    }
  }
  guard bound == 0 else { return nil }

  var assigned = sockaddr_in()
  var size = socklen_t(MemoryLayout<sockaddr_in>.size)
  let named = withUnsafeMutablePointer(to: &assigned) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
      Darwin.getsockname(fd, $0, &size)
    }
  }
  guard named == 0 else { return nil }
  return UInt16(bigEndian: assigned.sin_port)
}

/// Returns a loopback port that refuses a connection.
///
/// A port picked at random could belong to a listener, and then a test that expects a refusal would
/// fail. Each candidate is checked with ``loopbackPortState(_:timeout:)`` and discarded unless the
/// answer is a reset. An outbound connection can still take the port before the caller uses it, so
/// a caller that binds it keeps its own retry.
///
/// - Parameters:
///   - attempts: How many candidates to check before giving up.
///   - nextCandidate: Source of candidate ports. Tests override it to feed a known port.
///   - file: File reported when no port is free.
///   - line: Line reported when no port is free.
/// - Returns: A loopback port that refused a connection a moment ago.
/// - Throws: `XCTSkip` when all `attempts` candidates are unusable.
func freeLoopbackPort(
  attempts: Int = 8,
  nextCandidate: () -> UInt16? = kernelAssignedLoopbackPort,
  file: StaticString = #filePath,
  line: UInt = #line
) throws -> UInt16 {
  for _ in 0..<attempts {
    guard let candidate = nextCandidate() else { continue }
    if loopbackPortState(candidate) == .refused { return candidate }
  }
  throw XCTSkip(
    "no loopback port could be proven free in \(attempts) attempts", file: file, line: line)
}

/// Whether no UDP socket holds `port`, on IPv4 or IPv6.
private func udpPortIsFree(_ port: UInt16) -> Bool {
  let fd = Darwin.socket(AF_INET6, SOCK_DGRAM, 0)
  guard fd >= 0 else { return false }
  defer { Darwin.close(fd) }
  var addr = sockaddr_in6()
  addr.sin6_family = sa_family_t(AF_INET6)
  addr.sin6_port = port.bigEndian
  return withUnsafePointer(to: &addr) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
      Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
    }
  } == 0
}

/// Returns `count` loopback ports, free for TCP and UDP.
///
/// Each comes from ``freeLoopbackPort(attempts:nextCandidate:file:line:)``. The port after it is
/// free for UDP and isn't returned, because an `AutoInterface` binds the one after its discovery
/// port.
func freeLoopbackPorts(
  _ count: Int, file: StaticString = #filePath, line: UInt = #line,
  nextCandidate: () -> UInt16? = kernelAssignedLoopbackPort
) throws -> [UInt16] {
  var ports: [UInt16] = []
  for _ in 0..<(count * 4) where ports.count < count {
    let port = try freeLoopbackPort(nextCandidate: nextCandidate, file: file, line: line)
    let isApart = ports.allSatisfy { abs(Int($0) - Int(port)) > 1 }
    if isApart, udpPortIsFree(port), udpPortIsFree(port &+ 1) { ports.append(port) }
  }
  guard ports.count == count else {
    throw XCTSkip(
      "no \(count) distinct loopback ports could be proven free", file: file, line: line)
  }
  return ports
}

/// Starts a TCP listener on a free loopback port and returns it once it reports `.ready`.
///
/// `NWListener(using:on:)` doesn't bind. `start(queue:)` does, and reports a held port as
/// `.failed` through the state handler, so the retry has to wait for the state.
func readyLoopbackListener(
  using parameters: NWParameters = .tcp,
  attempts: Int = 8,
  onConnection: @escaping @Sendable (NWConnection) -> Void,
  file: StaticString = #filePath,
  line: UInt = #line
) throws -> (listener: NWListener, port: UInt16) {
  for _ in 0..<attempts {
    let port = try freeLoopbackPort(file: file, line: line)
    guard let nwPort = NWEndpoint.Port(rawValue: port),
      let listener = try? NWListener(using: parameters, on: nwPort)
    else { continue }
    let settled = DispatchSemaphore(value: 0)
    let ready = Locked(wrappedValue: false)
    listener.stateUpdateHandler = { state in
      switch state {
      case .ready:
        ready.wrappedValue = true
        settled.signal()
      case .failed, .waiting: settled.signal()
      default: break
      }
    }
    listener.newConnectionHandler = onConnection
    listener.start(queue: .global())
    _ = settled.wait(timeout: .now() + 2)
    if ready.wrappedValue { return (listener, port) }
    listener.cancel()
  }
  throw XCTSkip(
    "no loopback listener reached ready in \(attempts) attempts", file: file, line: line)
}

/// Reclaims every socket this process has open, as iOS does to an app it suspends.
///
/// - Returns: How many more cores the process keeps busy afterwards, about 1 for a loop spinning on
///   a dead socket. An earlier test's stamp search can outlast it, so the total says nothing.
func coresBusiedByReclaimingSockets() throws -> Double {
  func busyCores() -> Double {
    let before = clock()
    Thread.sleep(forTimeInterval: 1)
    return Double(clock() - before) / Double(CLOCKS_PER_SEC)
  }
  let earlier = busyCores()
  let everyLibrary = UnsafeMutableRawPointer(bitPattern: -2)  // RTLD_DEFAULT
  let symbol = dlsym(everyLibrary, "pid_shutdown_sockets")
  let shutdownSockets = try XCTUnwrap(symbol, "this system can't reclaim sockets")
  let call = unsafeBitCast(
    shutdownSockets, to: (@convention(c) (Int32, Int32) -> Int32).self)
  // 2 is `SHUTDOWN_SOCKET_LEVEL_DISCONNECT_ALL` (XNU `bsd/sys/socketvar.h`).
  XCTAssertEqual(call(getpid(), 2), 0)
  return busyCores() - earlier
}
