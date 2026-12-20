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

/// Tests for ``InstanceConnection``—the shared-instance attach logic every `rn*`
/// utility starts with.
///
/// Python reference: `RNS/Reticulum.py`—config-directory resolution in `__init__`
/// and the become-shared-instance / connect-as-client branch in `__start_local_interface`.
final class InstanceConnectionTests: XCTestCase {

  private var temporaryDirectories: [URL] = []
  private var connections: [InstanceConnection] = []

  override func tearDown() {
    for connection in connections { connection.stop() }
    connections = []
    for directory in temporaryDirectories { try? FileManager.default.removeItem(at: directory) }
    temporaryDirectories = []
    super.tearDown()
  }

  /// Create a throwaway config directory containing a config file that pins the
  /// shared-instance and control ports well away from the real 37428/37429.
  private func makeConfigDirectory(
    shareInstance: Bool, sharedPort: UInt16, controlPort: UInt16, interfaces: String = "",
    extra: String = ""
  ) throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("instconn-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    temporaryDirectories.append(directory)

    let text = """
      [reticulum]
      enable_transport = False
      share_instance = \(shareInstance ? "Yes" : "No")
      shared_instance_port = \(sharedPort)
      instance_control_port = \(controlPort)
      \(extra)

      [logging]
      loglevel = 1

      [interfaces]
      \(interfaces)
      """
    try text.write(
      to: directory.appendingPathComponent("config"), atomically: true, encoding: .utf8)
    return directory
  }

  private func freePortPair() throws -> (UInt16, UInt16) {
    let ports = try freeLoopbackPorts(2)
    return (ports[0], ports[1])
  }

  private func attach(
    _ directory: URL,
    requireSharedInstance: Bool = false,
    synthesizeInterfaces: Bool = false
  ) throws -> InstanceConnection {
    let connection = try InstanceConnection.attach(
      configDirectory: directory,
      requireSharedInstance: requireSharedInstance,
      synthesizeInterfaces: synthesizeInterfaces)
    connections.append(connection)
    return connection
  }

  // MARK: - Config directory resolution

  func testResolveConfigDirectory_explicitWins() {
    let explicit = URL(fileURLWithPath: "/tmp/some-reticulum-dir")
    XCTAssertEqual(InstanceConnection.resolveConfigDirectory(explicit), explicit)
  }

  func testResolveConfigDirectory_fallsBackToDotReticulum() {
    // Python's final fallback is ~/.reticulum. The two earlier branches
    // (/etc/reticulum, ~/.config/reticulum) only apply when a *config file*
    // exists there, so on a machine without them this is the result.
    let resolved = InstanceConnection.resolveConfigDirectory(nil)
    let candidates = [
      URL(fileURLWithPath: "/etc/reticulum"),
      FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/reticulum"),
      FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".reticulum"),
    ]
    XCTAssertTrue(candidates.contains(resolved), "unexpected config dir \(resolved)")
  }

  func testStoragePathLayout() {
    // Python: storagepath = configdir+"/storage"
    let directory = URL(fileURLWithPath: "/tmp/rns")
    XCTAssertEqual(InstanceConnection.storagePath(for: directory).path, "/tmp/rns/storage")
    XCTAssertEqual(InstanceConnection.configPath(for: directory).path, "/tmp/rns/config")
  }

  // MARK: - Standalone

  func testAttach_shareInstanceDisabled_isStandalone() throws {
    let (shared, control) = try freePortPair()
    let directory = try makeConfigDirectory(
      shareInstance: false, sharedPort: shared, controlPort: control)
    let connection = try attach(directory)
    XCTAssertEqual(connection.role, .standalone)
    XCTAssertFalse(connection.isConnectedToSharedInstance)
    XCTAssertNil(connection.rpc)
  }

  func testAttach_shareInstanceDisabled_requireShared_throws() throws {
    let (shared, control) = try freePortPair()
    let directory = try makeConfigDirectory(
      shareInstance: false, sharedPort: shared, controlPort: control)
    XCTAssertThrowsError(try attach(directory, requireSharedInstance: true)) { error in
      guard case InstanceConnection.InstanceError.noSharedInstance = error else {
        return XCTFail("expected noSharedInstance, got \(error)")
      }
    }
  }

  // MARK: - Falling back to standalone

  /// A config whose shared instance can be neither bound nor reached, with one interface.
  ///
  /// Port 1 gets there at once: a non-root process can't bind it on 127.0.0.1, and nothing
  /// listens on it, so the connect is refused.
  private func unreachableSharedInstanceConfig() throws -> URL {
    let probe = PosixTCPServer(name: "port 1 probe", port: 1)
    let bound = (try? probe.bind()) != nil
    probe.stop()
    try XCTSkipIf(bound, "this process can bind 127.0.0.1:1")
    try XCTSkipUnless(loopbackPortState(1) == .refused, "something listens on port 1")
    return try makeConfigDirectory(
      shareInstance: true, sharedPort: 1, controlPort: try freeLoopbackPort(),
      interfaces: """
          [[Fallback TCP Server]]
            type = TCPServerInterface
            interface_enabled = True
            listen_ip = 127.0.0.1
            listen_port = \(try freeLoopbackPort())
        """)
  }

  private func attachLogging(_ body: () throws -> InstanceConnection) rethrows
    -> (InstanceConnection, [String])
  {
    let lock = NSLock()
    let lines = Locked<[String]>(wrappedValue: [])
    let saved = Reticulum.logHandler
    Reticulum.logHandler = { message, level in
      guard level == .error else { return }
      lock.withLock { lines.wrappedValue.append(message) }
    }
    defer { Reticulum.logHandler = saved }
    let connection = try body()
    return (connection, lock.withLock { lines.wrappedValue })
  }

  /// Python's third branch: the bind fails, so does the connect, and the stack runs
  /// standalone with the config's interfaces (`Reticulum.py:445-450`, `:756`).
  func testAttach_unreachableSharedInstance_fallsBackToStandalone() throws {
    let directory = try unreachableSharedInstanceConfig()
    let (connection, errors) = try attachLogging {
      try attach(directory, synthesizeInterfaces: true)
    }
    XCTAssertEqual(connection.role, .standalone)
    XCTAssertFalse(connection.reticulum.transport.isConnectedToSharedInstance)
    XCTAssertTrue(
      connection.reticulum.transport.interfaces.contains {
        $0.name.contains("Fallback TCP Server")
      },
      "\(connection.reticulum.transport.interfaces.map(\.name))")
    XCTAssertEqual(
      errors.first, "Local shared instance appears to be running, but it could not be connected")
    XCTAssertEqual(
      errors.dropFirst().first?.hasPrefix("The contained exception was: "), true, "\(errors)")
  }

  /// Python raises only when this process became the shared instance (`Reticulum.py:452-453`),
  /// so a caller that requires one still gets a standalone stack here.
  func testAttach_unreachableSharedInstance_requireShared_isStandaloneToo() throws {
    let directory = try unreachableSharedInstanceConfig()
    let connection = try attach(directory, requireSharedInstance: true)
    XCTAssertEqual(connection.role, .standalone)
    XCTAssertNil(connection.rpc)
  }

  // MARK: - Becoming the shared instance

  func testAttach_firstProcess_becomesSharedInstance() throws {
    let (shared, control) = try freePortPair()
    let directory = try makeConfigDirectory(
      shareInstance: true, sharedPort: shared, controlPort: control)
    let connection = try attach(directory)
    XCTAssertEqual(connection.role, .sharedInstance)
    XCTAssertFalse(connection.isConnectedToSharedInstance)
  }

  func testAttach_requireShared_whenNoneRunning_throws() throws {
    // Python: "Existing shared instance required, but this instance started as
    // shared instance. Aborting startup."
    let (shared, control) = try freePortPair()
    let directory = try makeConfigDirectory(
      shareInstance: true, sharedPort: shared, controlPort: control)
    XCTAssertThrowsError(try attach(directory, requireSharedInstance: true)) { error in
      guard case InstanceConnection.InstanceError.noSharedInstance = error else {
        return XCTFail("expected noSharedInstance, got \(error)")
      }
    }
  }

  func testAttach_requireShared_releasesThePortItBrieflyBound() throws {
    // The failed require-shared attach must not leave the port held, or the
    // next attach would wrongly see a "running instance".
    let (shared, control) = try freePortPair()
    let directory = try makeConfigDirectory(
      shareInstance: true, sharedPort: shared, controlPort: control)
    XCTAssertThrowsError(try attach(directory, requireSharedInstance: true))

    let connection = try attach(directory)
    XCTAssertEqual(
      connection.role, .sharedInstance,
      "port should have been released by the aborted attach")
  }

  /// A shared instance that can't bind its control port fails to start, as Python's does.
  ///
  /// Python constructs the control `Listener` unguarded (`Reticulum.py:366`), so the bind's
  /// `OSError` propagates out of `Reticulum.__init__`. The aborted attach must release the
  /// shared-instance port, or the next one finds an instance that isn't there.
  func testAttach_controlPortHeld_throwsAndReleasesTheSharedPort() throws {
    let shared = try XCTUnwrap(kernelAssignedLoopbackPort())
    let control = try XCTUnwrap(kernelAssignedLoopbackPort())
    let directory = try makeConfigDirectory(
      shareInstance: true, sharedPort: shared, controlPort: control)

    let holder = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    var addr = sockaddr_in()
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = control.bigEndian
    Darwin.inet_aton("127.0.0.1", &addr.sin_addr)
    let held = withUnsafePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(holder, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    XCTAssertEqual(held, 0, "could not hold 127.0.0.1:\(control), errno \(errno)")
    Darwin.listen(holder, 1)

    XCTAssertThrowsError(try attach(directory)) { error in
      guard case RPCServer.RPCError.listenerFailed = error else {
        return XCTFail("expected the control socket's bind failure, got \(error)")
      }
    }
    Darwin.close(holder)

    let connection = try attach(directory)
    XCTAssertEqual(
      connection.role, .sharedInstance,
      "the aborted attach left the shared-instance port held")
  }

  // MARK: - Attaching to an existing shared instance

  func testAttach_secondProcess_becomesLocalClient() throws {
    let (shared, control) = try freePortPair()
    let directory = try makeConfigDirectory(
      shareInstance: true, sharedPort: shared, controlPort: control)

    let first = try attach(directory)
    XCTAssertEqual(first.role, .sharedInstance)

    let second = try attach(directory)
    XCTAssertEqual(second.role, .localClient)
    XCTAssertTrue(second.isConnectedToSharedInstance)
  }

  func testAttach_localClient_disablesTransport() throws {
    // Python: `Reticulum.__transport_enabled = False` on the client side.
    let (shared, control) = try freePortPair()
    let directory = try makeConfigDirectory(
      shareInstance: true, sharedPort: shared, controlPort: control)
    _ = try attach(directory)
    let client = try attach(directory)
    XCTAssertEqual(client.role, .localClient)
    XCTAssertFalse(client.reticulum.transport.transportEnabled)
  }

  func testAttach_localClient_marksTransportAsBehindASharedInstance() throws {
    // Python: `Reticulum.is_connected_to_shared_instance = True`, which Transport reads
    // back through `Transport.owner.is_connected_to_shared_instance`.
    //
    // Three behaviours hang off this flag and all of them are wrong while it's false:
    //   - filterAndRecord re-runs the HEADER_2 transport_id filter that the shared
    //     instance has already applied, dropping packets that were forwarded *to this node*;
    //   - shouldApplyDelta applies the local hops delta a second time;
    //   - rnprobe takes the standalone branch and never reports RSSI/SNR/Link Quality.
    let (shared, control) = try freePortPair()
    let directory = try makeConfigDirectory(
      shareInstance: true, sharedPort: shared, controlPort: control)

    let instance = try attach(directory)
    XCTAssertEqual(instance.role, .sharedInstance)
    XCTAssertFalse(
      instance.reticulum.transport.isConnectedToSharedInstance,
      "the shared instance itself is not behind one")

    let client = try attach(directory)
    XCTAssertEqual(client.role, .localClient)
    XCTAssertTrue(client.reticulum.transport.isConnectedToSharedInstance)
  }

  func testAttach_standalone_isNotBehindASharedInstance() throws {
    let (shared, control) = try freePortPair()
    let directory = try makeConfigDirectory(
      shareInstance: false, sharedPort: shared, controlPort: control)
    let connection = try attach(directory)
    XCTAssertEqual(connection.role, InstanceConnection.Role.standalone)
    XCTAssertFalse(connection.reticulum.transport.isConnectedToSharedInstance)
  }

  func testAttach_localClient_getsWorkingRPCChannel() throws {
    let (shared, control) = try freePortPair()
    let directory = try makeConfigDirectory(
      shareInstance: true, sharedPort: shared, controlPort: control)

    _ = try attach(directory)
    let client = try attach(directory)

    let rpc = try XCTUnwrap(client.rpc, "local client should hold an RPC channel")
    let stats = try rpc.interfaceStats()
    XCTAssertNotNil(
      stats.asDictionary?["interfaces"],
      "RPC channel should reach the shared instance we just started")
  }

  /// A configured `rpc_key` replaces the key derived from the identity (`Reticulum.py:616-622`).
  ///
  /// It exists for a program that can't read the instance's config directory, so the client here
  /// has its own directory and therefore its own identity.
  func testAttach_localClient_usesTheConfiguredRPCKey() throws {
    let previous = Reticulum.rpcKey
    defer { Reticulum.rpcKey = previous }
    let (shared, control) = try freePortPair()
    let key = "rpc_key = e5c032d3ec4e64a6aca9927ba8ab73336780f6d71790"
    _ = try attach(
      makeConfigDirectory(
        shareInstance: true, sharedPort: shared, controlPort: control, extra: key))
    let client = try attach(
      makeConfigDirectory(
        shareInstance: true, sharedPort: shared, controlPort: control, extra: key))

    XCTAssertEqual(client.role, .localClient)
    let rpc = try XCTUnwrap(client.rpc, "local client should hold an RPC channel")
    XCTAssertNotNil(try rpc.interfaceStats().asDictionary?["interfaces"])
  }

  func testAttach_requireShared_succeedsAgainstRunningInstance() throws {
    let (shared, control) = try freePortPair()
    let directory = try makeConfigDirectory(
      shareInstance: true, sharedPort: shared, controlPort: control)

    _ = try attach(directory)
    let client = try attach(directory, requireSharedInstance: true)
    XCTAssertEqual(client.role, .localClient)
  }

  // MARK: - Stopping a shared instance

  /// Stopping a shared instance closes its control socket.
  ///
  /// Python never closes the `Listener` (`Reticulum.py:366` is the only constructor, and
  /// `exit_handler` at `:182-195` doesn't touch it); the process exit that follows releases the
  /// socket. A Swift process outlives its stack, so `stop()` has to release it.
  func testStop_closesTheControlSocket() throws {
    let shared = try freeLoopbackPort()
    let control = try freeLoopbackPort()
    let directory = try makeConfigDirectory(
      shareInstance: true, sharedPort: shared, controlPort: control)

    let instance = try attach(directory)
    XCTAssertEqual(instance.role, .sharedInstance)
    XCTAssertEqual(
      loopbackPortState(control), .accepting, "the shared instance must serve its control socket")

    instance.stop()

    XCTAssertEqual(
      loopbackPortState(control), .refused,
      "a stopped shared instance left its control socket listening")
  }

  /// A shared instance stopped and attached again in one process becomes the shared instance
  /// again, and its control socket answers.
  ///
  /// The second `attach` binds the control port a second time. Before `Reticulum.stop()` stopped
  /// the control server, that bind found the first server still listening and `attach` threw.
  func testAttach_afterStop_becomesTheSharedInstanceAgain() throws {
    let shared = try freeLoopbackPort()
    let control = try freeLoopbackPort()
    let directory = try makeConfigDirectory(
      shareInstance: true, sharedPort: shared, controlPort: control)

    let first = try attach(directory)
    XCTAssertEqual(first.role, .sharedInstance)
    first.stop()

    let second = try attach(directory)
    XCTAssertEqual(second.role, .sharedInstance)

    let rpc = try RPCClient.forInstance(
      storagePath: InstanceConnection.storagePath(for: directory), port: control)
    XCTAssertNotNil(
      try rpc.interfaceStats().asDictionary?["interfaces"],
      "the restarted shared instance's control socket must answer")
  }

  // MARK: - Config keys

  func testConfigParsesInstancePorts() throws {
    // These two keys were previously ignored, so a utility couldn't find an
    // instance running on non-default ports.
    let config = ReticulumConfig.parse(
      """
      [reticulum]
      shared_instance_port = 47428
      instance_control_port = 47429
      """)
    XCTAssertEqual(config.reticulum.sharedInstancePort, 47428)
    XCTAssertEqual(config.reticulum.instanceControlPort, 47429)
  }

  func testConfigInstancePortDefaults() {
    let config = ReticulumConfig.parse("[reticulum]")
    XCTAssertEqual(config.reticulum.sharedInstancePort, 37428)
    XCTAssertEqual(config.reticulum.instanceControlPort, 37429)
  }
}
