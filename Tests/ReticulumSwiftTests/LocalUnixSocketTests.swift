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
import XCTest

@testable import ReticulumSwift

/// The shared instance over a Unix stream socket at a filesystem path.
///
/// Python runs its shared instance over `AF_UNIX` on Linux and Android, in the abstract
/// namespace (`Reticulum.py:874-885`, `LocalInterface.py:134-136`, `:374-381`). Apple has no
/// abstract namespace, so the Swift path is a file; the HDLC framing is the same. An iOS packet
/// tunnel can't host a network listener (TN3120), so this is how an app reaches an instance
/// running in its network extension, through the App Group container.
final class LocalUnixSocketTests: XCTestCase {

  private var paths: [String] = []
  private var servers: [PosixTCPServer] = []
  private var clients: [LocalInterface] = []
  private var connections: [InstanceConnection] = []
  private var directories: [URL] = []

  override func tearDown() {
    for connection in connections { connection.stop() }
    for client in clients { client.stop() }
    for server in servers { server.stop() }
    for path in paths {
      unlink(path)
      unlink(path + ".rpc")
    }
    for directory in directories { try? FileManager.default.removeItem(at: directory) }
    super.tearDown()
  }

  private func makePath() -> String {
    let path = FileManager.default.temporaryDirectory
      .appendingPathComponent("rs-\(UUID().uuidString.prefix(8)).sock").path
    paths.append(path)
    return path
  }

  private func startServer(at path: String) throws -> PosixTCPServer {
    let server = PosixTCPServer(name: "Shared Instance", socketPath: path)
    servers.append(server)
    try server.start()
    return server
  }

  private func makeClient(at path: String) -> LocalInterface {
    let client = LocalInterface(socketPath: path)
    clients.append(client)
    return client
  }

  private func packet(_ text: String) -> Packet {
    Packet(
      destinationType: .plain, packetType: .data,
      destinationHash: Data(repeating: 0xAB, count: 16), data: Data(text.utf8))
  }

  // MARK: - Frames

  func testClientAndServerExchangeFramesOverAPath() throws {
    let path = makePath()
    let server = try startServer(at: path)
    let atServer = expectation(description: "server received the client's frame")
    let spawnedBox = LockedBox<(any Interface)?>(nil)
    server.onClientConnected = { connection in
      spawnedBox.value = connection
      connection.rawInboundHandler = { frame, _ in
        if (try? Packet.unpack(frame))?.data == Data("up".utf8) { atServer.fulfill() }
      }
    }

    let client = makeClient(at: path)
    let atClient = expectation(description: "client received the server's frame")
    client.rawInboundHandler = { frame, _ in
      if (try? Packet.unpack(frame))?.data == Data("down".utf8) { atClient.fulfill() }
    }
    try client.start()
    XCTAssertTrue(client.isOnline)

    try client.send(packet("up"))
    wait(for: [atServer], timeout: 5)
    try XCTUnwrap(spawnedBox.value).send(packet("down"))
    wait(for: [atClient], timeout: 5)
  }

  /// A client whose instance restarts comes back once the new one listens.
  ///
  /// A packet tunnel restarts its instance on its own schedule, and its app's redial can land
  /// before the new instance binds. Network.framework parks a refused dial in `.waiting` and
  /// retries it only on a network path change, which a socket file never has.
  func testAClientRedialsAnInstanceThatRestartsLate() throws {
    let path = makePath()
    let first = try startServer(at: path)
    let client = makeClient(at: path)
    client.reconnectWait = 0.2
    try client.start()
    XCTAssertTrue(client.isOnline)

    first.stop()
    let deadline = Date().addingTimeInterval(5)
    while client.isOnline, Date() < deadline { usleep(20_000) }
    XCTAssertFalse(client.isOnline)
    // Several redials find nothing listening.
    usleep(1_000_000)

    _ = try startServer(at: path)
    let back = Date().addingTimeInterval(5)
    while !client.isOnline, Date() < back { usleep(20_000) }
    XCTAssertTrue(client.isOnline, "the client never redialed the restarted instance")
  }

  /// A client of a restarted instance forgets what the old one routed, then announces its own
  /// destinations to the new one: Python's `shared_connection_disappeared()` and
  /// `shared_connection_reappeared()` (`Transport.py:4404-4423`), called from
  /// `LocalInterface.py:180,258`.
  func testARestartedInstanceLearnsTheClientsDestinationsAgain() throws {
    let path = makePath()
    let first = try startServer(at: path)
    let transport = Transport.unenforced()
    transport.isConnectedToSharedInstance = true
    transport.stamps.stampDestinations = false
    let client = makeClient(at: path)
    client.reconnectWait = 0.2
    transport.register(interface: client)
    try client.start()
    let destination = try Destination(
      identity: Identity(), direction: .in, kind: .single, appName: "test", aspects: ["back"])
    transport.register(destination: destination)
    var route = Transport.LinkRoute(
      linkID: Data(repeating: 1, count: 16), initiatorSideInterface: client,
      responderSideInterface: client, initiatorSideInterfaceName: client.name,
      responderSideInterfaceName: client.name, destinationHash: Data(repeating: 2, count: 16),
      lastHeard: Date(), remainingHops: 1)
    route.validated = true
    transport.restore(linkRoute: route)

    first.stop()
    let gone = Date().addingTimeInterval(5)
    while transport.linkRoute(for: route.linkID) != nil, Date() < gone { usleep(20_000) }
    XCTAssertNil(transport.linkRoute(for: route.linkID), "the old instance's routes survived")

    // The handler goes on before the bind: the client redials every 0.2 s.
    let second = PosixTCPServer(name: "Shared Instance", socketPath: path)
    servers.append(second)
    let announced = expectation(description: "the new instance heard the client's announce")
    announced.assertForOverFulfill = false
    second.onClientConnected = { connection in
      connection.rawInboundHandler = { frame, _ in
        if let packet = try? Packet.unpack(frame), packet.packetType == .announce,
          packet.destinationHash == destination.hash
        {
          announced.fulfill()
        }
      }
    }
    try second.start()
    // Python waits RECONNECT_WAIT + 2 s after the reconnect.
    wait(for: [announced], timeout: 8)
  }

  // MARK: - Who owns the path

  /// A live instance keeps its path, and a second bind fails.
  ///
  /// `attach` reads the failure as "someone else is the shared instance". Unlinking a live
  /// socket would orphan its clients.
  func testBindFailsWhileAnotherServerListensOnThePath() throws {
    let path = makePath()
    _ = try startServer(at: path)
    let second = PosixTCPServer(name: "Shared Instance", socketPath: path)
    servers.append(second)
    XCTAssertThrowsError(try second.bind())

    let client = makeClient(at: path)
    XCTAssertNoThrow(try client.start(), "the first server must still own the path")
  }

  /// A socket file left by an instance that died is replaced, because nothing answers on it.
  func testBindReplacesAStaleSocketFile() throws {
    let path = makePath()
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    _ = withUnsafeMutableBytes(of: &addr.sun_path) { buf in
      path.utf8CString.withUnsafeBytes { buf.copyMemory(from: $0) }
    }
    let rc = withUnsafePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    XCTAssertEqual(rc, 0)
    close(fd)
    XCTAssertTrue(FileManager.default.fileExists(atPath: path), "stale file should remain")

    _ = try startServer(at: path)
    XCTAssertNoThrow(try makeClient(at: path).start())
  }

  func testStopRemovesTheSocketFile() throws {
    let path = makePath()
    let server = try startServer(at: path)
    XCTAssertTrue(FileManager.default.fileExists(atPath: path))
    server.stop()
    XCTAssertFalse(FileManager.default.fileExists(atPath: path))
  }

  func testPathLongerThanSunPathIsRejected() {
    let path = "/tmp/" + String(repeating: "x", count: 120)
    XCTAssertThrowsError(try PosixTCPServer(name: "Shared Instance", socketPath: path).bind())
    XCTAssertThrowsError(try LocalInterface(socketPath: path).start())
  }

  func testClientStartFailsFastWithNoServer() {
    let client = makeClient(at: makePath())
    let began = Date()
    XCTAssertThrowsError(try client.start()) { error in
      XCTAssertTrue("\(error)".contains("rs-"), "the error names the path: \(error)")
    }
    XCTAssertLessThan(Date().timeIntervalSince(began), 2, "start() waited out its timeout")
    XCTAssertFalse(client.isOnline)
  }

  // MARK: - Names Python prints

  /// `"Shared Instance["+socket_path+"]"`, `"LocalInterface["+socket_path+"]"` and the
  /// accepted connection's `f"{clients}@{socket_path}"` (`LocalInterface.py:349`, `:419`, `:483`).
  func testDisplayNamesUseThePathAsPythonDoes() throws {
    let path = makePath()
    let server = try startServer(at: path)
    XCTAssertEqual(server.displayName, "Shared Instance[\(path)]")
    let connected = expectation(description: "accepted")
    let spawnedBox = LockedBox<(any Interface)?>(nil)
    server.onClientConnected = {
      spawnedBox.value = $0
      connected.fulfill()
    }

    let client = makeClient(at: path)
    XCTAssertEqual(client.displayName, "LocalInterface[\(path)]")
    try client.start()
    wait(for: [connected], timeout: 5)
    let spawned = try XCTUnwrap(spawnedBox.value)
    XCTAssertEqual(spawned.name, "0@\(path)")
    // Every Unix client takes the server's path, as Python's `__str__` reads `socket_path`
    // (`LocalInterface.py:349`, set at `:436`).
    XCTAssertEqual(spawned.displayName, "LocalInterface[\(path)]")
  }

  // MARK: - attach

  /// Two attaches on one path: the first becomes the shared instance, the second its client,
  /// and neither touches the TCP shared-instance port.
  func testAttachWithASocketPathSharesOverThePath() throws {
    let ports = try freeLoopbackPorts(2)
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("unixattach-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    directories.append(directory)
    try """
    [reticulum]
    enable_transport = False
    share_instance = Yes
    shared_instance_port = \(ports[0])
    instance_control_port = \(ports[1])

    [logging]
    loglevel = 1

    [interfaces]
    """.write(to: directory.appendingPathComponent("config"), atomically: true, encoding: .utf8)
    let path = makePath()

    let first = try InstanceConnection.attach(
      configDirectory: directory, synthesizeInterfaces: false, localSocketPath: path)
    connections.append(first)
    XCTAssertEqual(first.role, .sharedInstance)
    XCTAssertTrue(FileManager.default.fileExists(atPath: path))

    let second = try InstanceConnection.attach(
      configDirectory: directory, synthesizeInterfaces: false, localSocketPath: path)
    connections.append(second)
    XCTAssertEqual(second.role, .localClient)

    // The control channel is a file beside the shared socket, and the client's calls reach it:
    // with nothing on the TCP control port, a call there would answer false.
    XCTAssertTrue(FileManager.default.fileExists(atPath: path + ".rpc"))
    XCTAssertNotNil(second.rpc)
    XCTAssertNoThrow(try second.rpc?.interfaceStats())
    XCTAssertTrue(
      second.reticulum.wantsDestinationType(
        "unixattach.wanted", requester: Data(repeating: 1, count: 16)))

    // Neither TCP port was bound: binding each here succeeds.
    for port in ports {
      let probe = PosixTCPServer(name: "probe", port: port)
      XCTAssertNoThrow(try probe.bind())
      probe.stop()
    }
  }

  // MARK: - Control channel

  /// One RPC call over a path: the handshake, the request and the answer.
  func testRPCCallTravelsOverAPath() throws {
    let path = makePath()
    let key = Data(repeating: 7, count: 32)
    let server = RPCServer(port: 0, authkey: key, socketPath: path)
    server.transport = Transport()
    try server.start()
    defer { server.stop() }

    let client = RPCClient(authkey: key, socketPath: path)
    XCTAssertEqual(try client.get("active_link_count").asInt, 0)
  }

  func testRPCStopRemovesTheSocketFile() throws {
    let path = makePath()
    let server = RPCServer(port: 0, authkey: Data(repeating: 7, count: 32), socketPath: path)
    try server.start()
    XCTAssertTrue(FileManager.default.fileExists(atPath: path))
    server.stop()
    XCTAssertFalse(FileManager.default.fileExists(atPath: path))
  }

  func testRPCClientReportsTheMissingPath() {
    let path = makePath()
    let client = RPCClient(authkey: Data(repeating: 7, count: 32), socketPath: path)
    XCTAssertThrowsError(try client.get("active_link_count")) { error in
      XCTAssertTrue("\(error)".contains(path), "\(error)")
    }
  }
}

/// A value a test's callbacks set from another queue.
private final class LockedBox<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: Value
  init(_ value: Value) { stored = value }
  var value: Value {
    get { lock.withLock { stored } }
    set { lock.withLock { stored = newValue } }
  }
}
