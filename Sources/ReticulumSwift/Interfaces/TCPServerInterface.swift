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

/// Listens for incoming TCP connections from other Reticulum nodes.
///
/// Wire-compatible with `RNS.Interfaces.TCPServerInterface` (Python).
///
/// Each accepted connection spawns a `TCPServerClientInterface` which is
/// registered with Transport as a distinct routing endpoint—matching Python's
/// per-connection `TCPServerInterfaceClient` model. The server itself isn't a
/// routing endpoint (`isRoutingEndpoint == false`); only the spawned clients are.
///
/// `@unchecked Sendable`: `lock` guards the listener and the client list, and `@Locked` the
/// settings.
public final class TCPServerInterface: Interface, MtuAutoconfiguringInterface,
  @unchecked Sendable
{
  /// Per-interface mutable configuration (mode, announce rate control, ingress/egress
  /// control, the `ic_*` tunables).
  ///
  /// One stored property satisfies the whole settable set;
  /// see `InterfaceState` and `swift_devel/bugs/025-*.md`.
  public let interfaceState = InterfaceState()

  /// Python marks this type discoverable (`TCPInterface.py:528`).
  ///
  /// The announcer
  /// still needs `discoverable` set from config before it announces anything.
  public let supportsDiscovery = true

  /// Python: `interface.bind_port`, published as `PORT` (`Discovery.py:183`).
  public var discoveryListenPort: Int? { Int(port) }
  /// Configured interface name.
  public let name: String
  /// TCP port the server listens on.
  public let port: UInt16
  /// The address the listener binds.
  ///
  /// Python resolves `listen_ip` into `self.bind_ip`, binds it, and prints it in `__str__`
  /// (`TCPInterface.py:551-555`, `:691-693`). The default, `0.0.0.0`, binds every IPv4 address,
  /// and `::` every address.
  public let bindIP: String
  /// Interface bitrate in bits per second.
  @Locked public var bitrate: Int = 10_000_000
  private let onlineFlag = LockedFlag(false)
  /// Whether the listening socket is open.
  public private(set) var isOnline: Bool {
    get { onlineFlag.value }
    set { onlineFlag.value = newValue }
  }

  // Python TCPServerInterface: HW_MTU = 262144, AUTOCONFIGURE_MTU = True
  /// Hardware MTU in bytes.
  @Locked public var hwMtu: Int? = 262_144
  /// Whether the MTU is negotiated with each peer.
  public let autoconfigureMtu: Bool = true

  // Not a routing endpoint—spawned clients are registered separately.
  /// Whether traffic may be routed to this interface directly.
  public var isRoutingEndpoint: Bool { false }

  // IFAC settings inherited by spawned clients.
  /// Identity deriving the IFAC key, when IFAC is configured.
  @Locked public var ifacIdentity: Identity?
  /// IFAC key, when a network name or passphrase is configured.
  @Locked public var ifacKey: Data?
  /// IFAC token size in bytes.
  @Locked public var ifacSize: Int = Constants.defaultIfacSize

  // Unused for the server itself (clients use their own handlers).
  /// Called with each packet decoded from a connected client.
  @Locked public var inboundHandler: (@Sendable (Packet, any Interface) -> Void)?
  /// Called with each frame received before packet decoding.
  @Locked public var rawInboundHandler: (@Sendable (Data, any Interface) -> Void)?

  /// Called by Transport when a new client connects.
  ///
  /// Transport registers the sub-interface.
  @Locked public var onClientConnected: (@Sendable (any Interface) -> Void)?
  /// Called by Transport when a client disconnects.
  ///
  /// Transport deregisters the sub-interface.
  @Locked public var onClientDisconnected: (@Sendable (any Interface) -> Void)?

  /// Lock-guarded—written from this interface's I/O queue while the UI
  /// and status reporting read from another thread.
  ///
  /// See `InterfaceCounters`.
  private let counters = InterfaceCounters()
  /// Bytes received since the interface came up.
  public var rxBytes: Int { counters.rxBytes }
  /// Bytes sent since the interface came up.
  public var txBytes: Int { counters.txBytes }

  /// Python `TCPServerInterface.__str__` (`TCPInterface.py:680-686`):
  /// `"TCPServerInterface["+self.name+"/"+ip_str+":"+str(self.bind_port)+"]"`, with an
  /// IPv6 literal bracketed.
  ///
  /// The old `"TCPInterface[Server on …]"` form matched no
  /// Python string at all, which put a different `Interface.hash`—it's
  /// `fullHash(displayName)`—on the wire than the Python listener beside it.
  public var displayName: String {
    let ipString = bindIP.contains(":") ? "[\(bindIP)]" : bindIP
    return "TCPServerInterface[\(name)/\(ipString):\(port)]"
  }

  /// Number of connected clients.
  ///
  /// Used by buildInterfaceStats for rnstatus.
  public var clientCount: Int {
    lock.lock()
    defer { lock.unlock() }
    return spawned.count
  }

  /// Guarded by `lock`.
  private var acceptSource: DispatchSourceRead?
  /// Guarded by `lock`.
  private var acceptClosed: DispatchSemaphore?

  /// Called with each accepted descriptor once its options are set, for tests to read back.
  @Locked var acceptedDescriptorHandlerForTesting: (@Sendable (Int32) -> Void)?
  private let queue: DispatchQueue
  /// Serial queue that all spawned clients' inbound deliveries funnel through,
  /// so multiple client connections never invoke the (non-thread-safe) inbound
  /// handler / Transport concurrently.
  private let deliveryQueue = DispatchQueue(label: "ReticulumSwift.TCPServerInterface.delivery")
  private let lock = NSLock()
  private var spawned: [SpawnedClient] = []
  private var clientCounter = 0

  /// Creates a server listening on `port` of `bindIP`.
  public init(name: String, port: UInt16, bindIP: String = "0.0.0.0") {
    self.name = name
    self.port = port
    self.bindIP = bindIP
    self.queue = DispatchQueue(
      label: "ReticulumSwift.TCPServerInterface.\(name)", attributes: .concurrent)
  }

  /// Binds `bindIP:port` and starts accepting clients.
  ///
  /// Python binds in the constructor and raises when the bind fails (`TCPInterface.py:567-573`).
  /// A BSD socket binds the one address: `NWListener` refuses a port any local address holds
  /// (`bugs/040`).
  ///
  /// - Throws: ``RNSSocketOptions/ListenError`` naming the address and port it couldn't bind.
  public func start() throws {
    lock.lock()
    defer { lock.unlock() }
    guard acceptSource == nil else { return }
    let fd = try RNSSocketOptions.listeningSocket(bindIP: bindIP, port: port)
    let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
    source.setEventHandler { [weak self] in self?.acceptOne(on: fd) }
    let closed = DispatchSemaphore(value: 0)
    source.setCancelHandler {
      Darwin.close(fd)
      closed.signal()
    }
    source.resume()
    acceptSource = source
    acceptClosed = closed
    isOnline = true
    Reticulum.log("Interface \(name) listening on port \(port)", level: .verbose)
  }

  /// Closes the listening socket and every accepted client.
  public func stop() {
    lock.lock()
    let source = acceptSource
    let closed = acceptClosed
    acceptSource = nil
    acceptClosed = nil
    lock.unlock()
    source?.cancel()
    closed?.wait()
    // Taken after the cancel, so a client an accept in flight added is closed too.
    lock.lock()
    let all = spawned
    spawned.removeAll()
    lock.unlock()
    for c in all { c.cancel() }
    isOnline = false
  }

  /// Broadcast to ALL connected clients.
  ///
  /// Used only when a send must reach every peer. Transport routing uses the per-client
  /// `TCPServerClientInterface.send()` instead.
  public func send(_ packet: Packet) throws {
    let raw = try packet.pack()
    let framed = HDLC.frame(wrapIfac(raw))
    if !raw.isEmpty { counters.addTx(bytes: raw.count) }
    lock.lock()
    let clients = spawned
    lock.unlock()
    for c in clients { c.send(framed) }
  }

  // MARK: - Connection acceptance

  private func acceptOne(on listenFD: Int32) {
    var address = sockaddr_storage()
    var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
    let fd = unsafe withUnsafeMutablePointer(to: &address) {
      unsafe $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        unsafe Darwin.accept(listenFD, $0, &length)
      }
    }
    guard fd >= 0 else { return }
    // Python configures an accepted socket as it does a dialled one (`TCPInterface.py:241`,
    // `:259-261`, reached from `:591`, `bugs/023`).
    RNSSocketOptions.applyTCPOptions(toFileDescriptor: fd)
    acceptedDescriptorHandlerForTesting?(fd)
    accept(fd, peer: Self.peerAddress(of: address))
  }

  private func accept(_ fd: Int32, peer: (host: String, port: UInt16)) {
    lock.lock()
    clientCounter += 1
    let clientIndex = clientCounter
    lock.unlock()

    // Python: `{"name": "Client on "+self.name, …}` (TCPInterface.py:590). Every
    // spawned client on one server shares this name; they're told apart by the peer
    // address in `displayName`, exactly as in Python.
    let clientName = "Client on \(name)"
    Reticulum.log("Accepted TCP connection \(clientIndex) on \(name)", level: .verbose)

    // Create a client interface before starting the connection so the
    // onFrame callback can reference it.
    let clientIface = TCPServerClientInterface(
      name: clientName,
      parentServer: self,
      peerHost: peer.host,
      peerPort: peer.port
    )

    let spawned = SpawnedClient(
      fd: fd,
      queue: DispatchQueue(
        label: "ReticulumSwift.TCPServerInterface.\(name).\(clientIndex)", target: queue),
      hwMtu: hwMtu, ifacSize: ifacSize,
      onFrame: { [weak self, weak clientIface] frame in
        guard let self, clientIface != nil else { return }
        // Serialize cross-client delivery so Transport is never entered
        // concurrently by two connections (order preserved per client).
        self.deliveryQueue.async { [weak clientIface] in
          guard let ci = clientIface else { return }
          ci.noteRx(bytes: frame.count)
          if let h = ci.rawInboundHandler {
            h(frame, ci)
          } else if let packet = try? Packet.unpack(frame) {
            ci.inboundHandler?(packet, ci)
          }
        }
      },
      onClose: { [weak self, weak clientIface] client in
        guard let self, let ci = clientIface else { return }
        Reticulum.log("TCP connection closed on \(self.name)", level: .verbose)
        ci.isOnline = false
        self.lock.lock()
        self.spawned.removeAll { $0 === client }
        self.lock.unlock()
        self.onClientDisconnected?(ci)
      }
    )

    clientIface.spawnedClient = spawned

    lock.lock()
    self.spawned.append(spawned)
    lock.unlock()

    // Registered before the first read, as Python adds the interface to Transport before
    // its read loop (`TCPInterface.py:665-669`), so no frame arrives ahead of its handler.
    onClientConnected?(clientIface)
    spawned.start()
  }

  /// The remote address of an accepted connection, for the spawned interface's name.
  ///
  /// Python reads it off `handler.client_address`.
  static func peerAddress(of address: sockaddr_storage) -> (host: String, port: UInt16) {
    var address = address
    let length = socklen_t(address.ss_len)
    var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
    var service = [CChar](repeating: 0, count: Int(NI_MAXSERV))
    let resolved = unsafe withUnsafePointer(to: &address) {
      unsafe $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        unsafe getnameinfo(
          $0, length, &host, socklen_t(host.count), &service,
          socklen_t(service.count), NI_NUMERICHOST | NI_NUMERICSERV)
      }
    }
    guard resolved == 0 else { return ("0.0.0.0", 0) }
    // Strip the scope suffix ("fe80::1%en0") Python's client_address doesn't carry.
    let name = String(cChars: host).components(separatedBy: "%")[0]
    return (name, UInt16(String(cChars: service)) ?? 0)
  }
}

// MARK: - TCPServerClientInterface

/// A single accepted connection on a `TCPServerInterface`.
///
/// Mirrors Python's per-connection `TCPServerInterfaceClient` which is registered
/// with Transport as an independent Interface.
///
/// `@unchecked Sendable`: `@Locked` guards the settings, and the server sets `spawnedClient`
/// before it registers the client.
public final class TCPServerClientInterface: Interface, MtuAutoconfiguringInterface,
  SpawnedInterface, @unchecked Sendable
{
  /// Per-interface mutable configuration (mode, announce rate control, ingress/egress
  /// control, the `ic_*` tunables).
  ///
  /// One stored property satisfies the whole settable set;
  /// see `InterfaceState` and `swift_devel/bugs/025-*.md`.
  public let interfaceState = InterfaceState()

  /// Python marks this type discoverable (`TCPInterface.py:134, the class a listener spawns per accepted connection`).
  ///
  /// The announcer
  /// still needs `discoverable` set from config before it announces anything.
  public let supportsDiscovery = true

  /// Name identifying this accepted client.
  public let name: String
  /// Interface bitrate in bits per second.
  @Locked public var bitrate: Int = 10_000_000
  private let onlineFlag = LockedFlag(true)
  /// Whether the client socket is still connected.
  public internal(set) var isOnline: Bool {
    get { onlineFlag.value }
    set { onlineFlag.value = newValue }
  }

  /// Hardware MTU in bytes.
  @Locked public var hwMtu: Int? = 262_144
  /// Whether the MTU is negotiated with the peer.
  public let autoconfigureMtu: Bool = true

  // Fully a routing endpoint.
  /// Whether traffic may be routed to this interface directly.
  public var isRoutingEndpoint: Bool { true }

  /// Called with each packet decoded from the client.
  @Locked public var inboundHandler: (@Sendable (Packet, any Interface) -> Void)?
  /// Called with each frame received before packet decoding.
  @Locked public var rawInboundHandler: (@Sendable (Data, any Interface) -> Void)?
  /// Identity deriving the IFAC key, inherited from the server.
  @Locked public var ifacIdentity: Identity?
  /// IFAC key, inherited from the server.
  @Locked public var ifacKey: Data?
  /// IFAC token size in bytes.
  @Locked public var ifacSize: Int

  /// Lock-guarded—inbound frames are counted from the parent server's
  /// delivery queue while `send` runs on the caller's thread and the UI
  /// reads from a third.
  ///
  /// See `InterfaceCounters`.
  private let counters = InterfaceCounters()
  /// Bytes received since the client connected.
  public var rxBytes: Int { counters.rxBytes }
  /// Bytes sent since the client connected.
  public var txBytes: Int { counters.txBytes }

  /// Counts an inbound frame on behalf of the parent server, which owns the
  /// receive path for every spawned client.
  fileprivate func noteRx(bytes: Int) { counters.addRx(bytes: bytes) }

  /// The connecting peer's address, as Python records it on the spawned interface
  /// (`spawned_interface.target_ip = handler.client_address[0]`, `TCPInterface.py:609`).
  public let peerHost: String
  /// TCP port the client connected from.
  public let peerPort: UInt16

  /// A spawned client shares the `TCPClientInterface.__str__` format, but its `name` is
  /// `"Client on "+servername` (`TCPInterface.py:590`)—which is exactly the prefix
  /// `rnstatus` hides (`rnstatus.py:397`), because these are per-connection
  /// sub-interfaces rather than anything an operator configured.
  ///
  /// Python distinguishes
  /// concurrent clients by the peer address in the tail, not by the name.
  public var displayName: String {
    let ipString = peerHost.contains(":") ? "[\(peerHost)]" : peerHost
    return "TCPInterface[\(name)/\(ipString):\(peerPort)]"
  }

  /// Python has no separate class for a spawned client: `TCPServerInterface` constructs a
  /// plain `TCPClientInterface` from the accepted socket (`TCPInterface.py:591`), so that
  /// is the class name `rnstatus` expects to see in the `type` field. `TCPServerClientInterface`
  /// is a Swift implementation detail and isn't an RNS interface class.
  public var statsTypeName: String { "TCPClientInterface" }

  // Back-reference to parent server (for IFAC inheritance).
  private weak var parentServer: TCPServerInterface?
  /// Server interface that accepted this client.
  public var spawningInterface: (any Interface)? { parentServer }
  // The underlying TCP connection.
  fileprivate weak var spawnedClient: SpawnedClient?

  init(name: String, parentServer: TCPServerInterface, peerHost: String, peerPort: UInt16) {
    self.name = name
    self.peerHost = peerHost
    self.peerPort = peerPort
    self.parentServer = parentServer

    // Inherit the parent's configuration. Python copies nineteen attributes onto each accepted
    // client (`TCPInterface.py:594-641`); a spawned client is the real routing endpoint on a
    // server-side interface, so anything that doesn't reach it's inert for every peer that
    // dials in. See `swift_devel/bugs/025-*.md`.
    //
    // `inherit(from:)` covers everything held in `InterfaceState`—mode, announce cap and
    // rate control, ingress/egress control, all nine `ic_*` tunables, gravity, and the
    // `recursive_prs` / `announces_*_internal` pair RNS 1.5.5 added (`TCPInterface.py:639-642`)—
    // and it's a copy, so reconfiguring the parent later doesn't retune connected clients.
    self.interfaceState.inherit(from: parentServer.interfaceState)

    // Attributes stored on the conformer rather than in the state box need their own copy.
    // `bitrate` because interfaces that derive one (RNode, from spreading factor/bandwidth/
    // coding rate) must keep that derivation as their starting value—Python copies it
    // explicitly too (`TCPInterface.py:611`). Previously this was a fresh hardcoded
    // 10_000_000, so a configured server bitrate never reached any client.
    self.bitrate = parentServer.bitrate

    // IFAC (`TCPInterface.py:615-617`).
    self.ifacIdentity = parentServer.ifacIdentity
    self.ifacKey = parentServer.ifacKey
    self.ifacSize = parentServer.ifacSize

    // After the bitrate copy, as Python does for every accepted client
    // (`TCPInterface.py:612-613`): the spawned interface is the routing endpoint, so its
    // MTU must follow the bitrate it inherited, not the 262144 class constant.
    optimiseMtu()
  }

  /// No-op: the parent server owns the socket.
  public func start() throws {}  // started by the parent server

  /// Closes the client socket.
  public func stop() {
    spawnedClient?.cancel()
    isOnline = false
  }

  /// Sends `packet` to the connected client.
  public func send(_ packet: Packet) throws {
    guard isOnline, let client = spawnedClient else { return }
    let raw = try packet.pack()
    let framed = HDLC.frame(wrapIfac(raw))
    if !raw.isEmpty { counters.addTx(bytes: raw.count) }
    client.send(framed)
  }
}

// MARK: - Error

private enum InterfaceError: Error {
  case invalidConfiguration(String)
}

// MARK: - SpawnedClient (shared between server and client interface)

/// `@unchecked Sendable`: `ioLock` guards the channel, and only the read handler feeds the
/// decoder.
final class SpawnedClient: @unchecked Sendable {
  private let fd: Int32
  private let queue: DispatchQueue
  private let onFrame: @Sendable (Data) -> Void
  private let onClose: @Sendable (SpawnedClient) -> Void
  private let decoder = HDLC.FrameDecoder()
  /// Received-frame length bounds (Python TCPInterface HW_MTU + ifac_size).
  private let hwMtu: Int?
  private let ifacSize: Int
  /// Written by the read handler and by `cancel()`, read by `send(_:)` on the sender's thread.
  private let ioLock = NSLock()
  private var channel: DispatchIO?

  init(
    fd: Int32, queue: DispatchQueue,
    hwMtu: Int? = 262_144, ifacSize: Int = 0,
    onFrame: @escaping @Sendable (Data) -> Void,
    onClose: @escaping @Sendable (SpawnedClient) -> Void
  ) {
    self.fd = fd
    self.queue = queue
    self.hwMtu = hwMtu
    self.ifacSize = ifacSize
    self.onFrame = onFrame
    self.onClose = onClose
  }

  func start() {
    let fd = self.fd
    let io = DispatchIO(type: .stream, fileDescriptor: fd, queue: queue) { _ in
      Darwin.close(fd)
    }
    io.setLimit(lowWater: 1)
    ioLock.withLock { channel = io }
    // One read until end of file, as `PosixTCPServer`'s clients read (`LocalInterface.py:276-295`).
    io.read(offset: 0, length: Int(bitPattern: UInt(SIZE_MAX)), queue: queue) {
      [weak self] done, data, _ in
      guard let self else { return }
      if let data, !data.isEmpty {
        for frame in self.decoder.feed(Data(data), hwMtu: self.hwMtu, ifacSize: self.ifacSize) {
          self.onFrame(frame)
        }
      }
      if done {
        self.ioLock.withLock { self.channel = nil }
        self.onClose(self)
      }
    }
  }

  /// Hangs up. `.stop` cancels the outstanding read, so the socket closes now.
  func cancel() {
    let io = ioLock.withLock { () -> DispatchIO? in
      defer { channel = nil }
      return channel
    }
    io?.close(flags: .stop)
  }

  func send(_ framed: Data) {
    guard let io = ioLock.withLock({ channel }) else { return }
    let data = unsafe framed.withUnsafeBytes { unsafe DispatchData(bytes: $0) }
    io.write(offset: 0, data: data, queue: queue) { _, _, _ in }
  }
}

extension TCPServerInterface {
  /// `tunnels_allowed = True` (`TCPInterface.py:549`).
  public var tunnelsAllowed: Bool { true }
}

extension TCPServerClientInterface {
  /// A spawned client is a `TCPClientInterface` in Python (`TCPInterface.py:129`).
  public var tunnelsAllowed: Bool { true }
}
