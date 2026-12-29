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

#if canImport(Darwin)
import Darwin

/// Automatic LAN/WLAN peer discovery using IPv6 multicast.
///
/// Wire-compatible with `RNS.Interfaces.AutoInterface` (Python):
/// - Sends a 32-byte discovery beacon (`sha256(groupID + linkLocalAddr)`) to
///   the IPv6 multicast address every `announceInterval` seconds.
/// - Verifies received beacons and spawns one `AutoInterfacePeer` per link-local address.
/// - Beacons each peer directly on `discoveryPort + 1` every `reversePeeringInterval`, for a
///   network that carries multicast one way only.
/// - Exchanges raw Reticulum packet bytes with peers via unicast UDP on
///   `dataPort`. No HDLC framing. Each datagram is one packet.
///
/// Default group: "reticulum" (matches Python default).
/// Default ports: discovery=29716, data=42671.
/// Default multicast address: ff12:0:xxxx:xxxx:xxxx:xxxx:xxxx:xxxx
///   where the x-groups are derived from sha256("reticulum"), `1` is the address type and `2`
///   the scope.
///
/// `@unchecked Sendable`: `peersLock` guards the peer and address tables and the timers, and
/// `@Locked` the sockets and settings.
public final class AutoInterface: Interface, @unchecked Sendable {
  /// Mode, announce rate control and the other settable configuration; see ``InterfaceState``.
  public let interfaceState = InterfaceState()

  // MARK: - Protocol constants

  /// Default peering group identifier.
  public static let defaultGroupID = Data("reticulum".utf8)
  /// Default UDP port peers announce themselves on.
  public static let defaultDiscoveryPort = UInt16(29716)
  /// Default UDP port carrying packet data.
  public static let defaultDataPort = UInt16(42671)
  /// Seconds between peer announces.
  public static let announceInterval = TimeInterval(1.6)
  /// Seconds of silence after which a peer is dropped.
  public static let peeringTimeout = TimeInterval(22.0)
  /// Seconds between runs of the peer maintenance job.
  public static let peerJobInterval = TimeInterval(4.0)
  /// Seconds between beacons sent directly to one peer (`AutoInterface.py:165`).
  static let reversePeeringInterval = announceInterval * 3.25
  /// How many recent datagrams are compared, and for how many seconds, to drop one that also
  /// arrived over another network interface (`AutoInterface.py:75-76`).
  private static let duplicateLimit = 48
  private static let duplicateWindow = TimeInterval(0.75)

  /// How far the discovery multicast travels: the scope digit of its address.
  public enum DiscoveryScope: String, Sendable {
    case link = "2"
    case admin = "4"
    case site = "5"
    case organisation = "8"
    case global = "e"

    /// Reads the `discovery_scope` key without regard to case (`AutoInterface.py:201-212`).
    init?(configName: String) {
      switch configName.lowercased() {
      case "link": self = .link
      case "admin": self = .admin
      case "site": self = .site
      case "organisation": self = .organisation
      case "global": self = .global
      default: return nil
      }
    }
  }

  /// Interfaces ignored on macOS (matching Python DARWIN_IGNORE_IFS).
  private static let darwinIgnoredIfs: Set<String> = ["awdl0", "llw0", "lo0", "en5"]

  // MARK: - Public interface conformance

  /// Interface name as it appears in configuration and status output.
  public let name: String
  /// Nominal interface bitrate in bits per second.
  @Locked public var bitrate: Int = 10_000_000
  private let onlineFlag = LockedFlag(false)
  /// Whether the interface is up and able to carry traffic.
  public private(set) var isOnline: Bool {
    get { onlineFlag.value }
    set { onlineFlag.value = newValue }
  }

  // Python AutoInterface: HW_MTU = 1196, FIXED_MTU = True
  /// Hardware maximum transmission unit in bytes, or `nil` when unconstrained.
  public let hwMtu: Int? = 1_196
  /// Whether the hardware maximum transmission unit is fixed and cannot be negotiated.
  public let fixedMtu: Bool = true

  /// Called with each packet decoded from an inbound frame.
  @Locked public var inboundHandler: (@Sendable (Packet, any Interface) -> Void)?
  /// Called with each inbound frame, before packet decoding.
  @Locked public var rawInboundHandler: (@Sendable (Data, any Interface) -> Void)?

  /// Transport sends and receives through the peers instead (`AutoInterface.py:611`).
  public var isRoutingEndpoint: Bool { false }

  /// Called with each peer discovered.
  ///
  /// `Transport.register(interface:)` sets it, so register the interface before starting it.
  @Locked public var onPeerConnected: (@Sendable (any Interface) -> Void)?
  /// Called with each peer that stopped beaconing.
  @Locked public var onPeerDisconnected: (@Sendable (any Interface) -> Void)?

  /// Bytes of every peer, which the peers count too.
  let counters = InterfaceCounters()
  /// Total bytes received on this interface.
  public var rxBytes: Int { counters.rxBytes }
  /// Total bytes transmitted on this interface.
  public var txBytes: Int { counters.txBytes }
  /// Identity authenticating this interface under IFAC, or `nil` when IFAC is off.
  @Locked public var ifacIdentity: Identity?
  /// Derived IFAC key used to sign and verify frames.
  @Locked public var ifacKey: Data?
  /// IFAC authentication field size in bytes.
  @Locked public var ifacSize: Int = Constants.defaultIfacSize

  // MARK: - Configuration

  /// Peering group this interface joins.
  public let groupID: Data
  /// UDP port peers announce themselves on.
  public let discoveryPort: UInt16
  /// UDP port carrying packet data.
  public let dataPort: UInt16
  private let allowedInterfaces: Set<String>
  private let ignoredInterfaces: Set<String>

  // MARK: - State

  /// IPv6 link-local address per interface name.
  ///
  /// Guarded by `peersLock`; internal for tests.
  var adoptedInterfaces: [String: String] = [:]
  /// All of this host's link-local addresses, to ignore its own beacons.
  ///
  /// Guarded by `peersLock`; internal for tests.
  var ownLinkLocalAddresses: Set<String> = []
  /// Peer table by link-local address.
  private var peers:
    [String: (ifname: String, lastHeard: Date, lastOutbound: Date, interface: AutoInterfacePeer)] =
      [:]
  /// Hashes of the latest datagrams, oldest first.
  private var recentData: [(hash: Data, at: Date)] = []
  let peersLock = NSLock()

  /// How many peers this interface holds.
  ///
  /// `get_interface_stats` publishes `len(interface.peers)` for every interface that has a
  /// `peers` attribute (`Reticulum.py:1501-1503`). The table itself stays private because it
  /// is lock-guarded and mutable; only the count crosses the boundary.
  public var peerCount: Int {
    peersLock.lock()
    defer { peersLock.unlock() }
    return peers.count
  }

  /// The interfaces of the peers this interface holds.
  public var peerInterfaces: [AutoInterfacePeer] {
    peersLock.withLock { peers.values.map(\.interface) }
  }

  // Locked: the receive loops read these on their own threads while `stop()` closes them.
  @Locked private var discoverySocket: Int32 = -1
  @Locked private var unicastDiscoverySocket: Int32 = -1
  @Locked private var dataSocket: Int32 = -1
  /// Which set of sockets is current: a closed descriptor's number gets reused, so the
  /// number can't tell a receive loop that its socket is gone.
  @Locked private var socketGeneration = 0
  /// The generation a receive loop gave up on, for `peerJob` to bind again.
  @Locked private var failedGeneration: Int?
  /// Held while `start()`, `stop()` and the peer job open or close the sockets.
  private let lifecycleLock = NSLock()
  private let queue = DispatchQueue(label: "AutoInterface", attributes: .concurrent)
  /// Guarded by `peersLock`.
  private var announceTimers: [DispatchSourceTimer] = []
  private var peerJobTimer: DispatchSourceTimer?

  // MARK: - Derived

  /// IPv6 multicast address derived from groupID, internal for tests.
  let mcastAddress: String

  // MARK: - Init

  // `displayName` isn't declared here: Python's `AutoInterface[<name>]` (`AutoInterface.py:609`) is
  // the protocol's default. See `Interface.displayName`.

  /// Creates an interface that discovers peers on the local network.
  public init(
    name: String,
    groupID: Data = AutoInterface.defaultGroupID,
    discoveryPort: UInt16 = AutoInterface.defaultDiscoveryPort,
    dataPort: UInt16 = AutoInterface.defaultDataPort,
    allowedInterfaces: [String] = [],
    ignoredInterfaces: [String] = [],
    discoveryScope: DiscoveryScope = .link,
    permanentMulticastAddress: Bool = false
  ) {
    self.name = name
    self.groupID = groupID
    self.discoveryPort = discoveryPort
    self.dataPort = dataPort
    self.allowedInterfaces = Set(allowedInterfaces)
    self.ignoredInterfaces = Set(ignoredInterfaces)

    // Derive multicast address: ff<type><scope>:0:xxxx:xxxx:xxxx:xxxx:xxxx:xxxx
    let h = Hashes.fullHash(groupID)
    let g = Array(h)
    func pair(_ lo: Int, _ hi: Int) -> String {
      unsafe String(format: "%04x", Int(g[lo]) + (Int(g[hi]) << 8))
    }
    let gt = "0:\(pair(3,2)):\(pair(5,4)):\(pair(7,6)):\(pair(9,8)):\(pair(11,10)):\(pair(13,12))"
    self.mcastAddress = "ff\(permanentMulticastAddress ? "0" : "1")\(discoveryScope.rawValue):\(gt)"
  }

  // MARK: - Lifecycle

  /// Brings the interface online.
  public func start() throws {
    lifecycleLock.lock()
    defer { lifecycleLock.unlock() }
    let scanned = scanLinkLocalAddresses()
    peersLock.lock()
    for (ifname, addr) in scanned {
      adoptedInterfaces[ifname] = addr
      ownLinkLocalAddresses.insert(addr)
    }
    let ifnames = Array(adoptedInterfaces.keys)
    peersLock.unlock()
    guard !ifnames.isEmpty else {
      return  // No suitable IPv6 interfaces: stay offline but don't throw
    }
    try setupDataSocket()
    try setupDiscoverySockets(joining: ifnames)
    // Before the loops: a receive loop that reads `false` exits and never restarts.
    isOnline = true
    startBeaconLoops(for: ifnames)
    startPeerJobLoop()
    startReceiveLoops()
  }

  /// Takes the interface offline and releases its resources.
  public func stop() {
    lifecycleLock.lock()
    defer { lifecycleLock.unlock() }
    isOnline = false
    peersLock.lock()
    let timers = announceTimers + [peerJobTimer].compactMap { $0 }
    announceTimers.removeAll()
    peerJobTimer = nil
    let stopped = peers.values.map(\.interface)
    peers.removeAll()
    peersLock.unlock()
    for timer in timers { timer.cancel() }
    closeSockets()
    for peer in stopped { disconnect(peer) }
  }

  private func closeSockets() {
    _socketGeneration.withLock { $0 += 1 }
    if discoverySocket >= 0 {
      Darwin.close(discoverySocket)
      discoverySocket = -1
    }
    if unicastDiscoverySocket >= 0 {
      Darwin.close(unicastDiscoverySocket)
      unicastDiscoverySocket = -1
    }
    if dataSocket >= 0 {
      Darwin.close(dataSocket)
      dataSocket = -1
    }
  }

  /// Transmits `packet` to every peer.
  ///
  /// Transport sends through the peers instead.
  public func send(_ packet: Packet) throws {
    for peer in peerInterfaces { try? peer.send(packet) }
  }

  // MARK: - Interface discovery

  /// This host's link-local addresses on the interfaces the filters allow, descoped.
  private func scanLinkLocalAddresses() -> [(ifname: String, addr: String)] {
    var found: [(ifname: String, addr: String)] = []
    var ifap: UnsafeMutablePointer<ifaddrs>? = nil
    guard unsafe getifaddrs(&ifap) == 0, let first = unsafe ifap else { return found }
    defer { unsafe freeifaddrs(first) }

    var ifa = unsafe Optional(first)
    while let current = unsafe ifa {
      defer { unsafe ifa = unsafe current.pointee.ifa_next }
      let ifname = unsafe String(cString: current.pointee.ifa_name)
      guard unsafe current.pointee.ifa_addr != nil else { continue }
      let family = unsafe Int32(current.pointee.ifa_addr.pointee.sa_family)
      guard family == AF_INET6 else { continue }

      // Apply filter rules.
      if ifname == "lo0" { continue }  // Even when allowed (`AutoInterface.py:238`).
      if Self.darwinIgnoredIfs.contains(ifname) && !allowedInterfaces.contains(ifname) { continue }
      if ignoredInterfaces.contains(ifname) { continue }
      if !allowedInterfaces.isEmpty && !allowedInterfaces.contains(ifname) { continue }

      // Extract the IPv6 address.
      var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
      unsafe current.pointee.ifa_addr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
        _ = unsafe getnameinfo(
          sa, socklen_t(MemoryLayout<sockaddr_in6>.size),
          &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
      }
      var addr = String(cChars: host)

      // Only link-local addresses (fe80::) are wanted.
      guard addr.lowercased().hasPrefix("fe80:") else { continue }

      // Strip the scope suffix (for example, %en0) for storage.
      if let pct = addr.firstIndex(of: "%") {
        addr = String(addr[..<pct])
      }

      found.append((ifname: ifname, addr: addr))
    }
    return found
  }

  /// Follows a changed link-local address on an adopted interface.
  ///
  /// Python's `peer_jobs` does the same (`AutoInterface.py:411-427`), so beacons keep matching
  /// the source address peers see. The data socket binds every address, so no listener
  /// restarts.
  func followLinkLocalAddresses(_ scanned: [(ifname: String, addr: String)]) {
    peersLock.lock()
    defer { peersLock.unlock() }
    for (ifname, addr) in scanned {
      guard let old = adoptedInterfaces[ifname], old != addr else { continue }
      adoptedInterfaces[ifname] = addr
      ownLinkLocalAddresses.remove(old)
      ownLinkLocalAddresses.insert(addr)
    }
  }

  /// `sha256(group_id + link_local_address)` for the interface's current address.
  func beaconToken(for ifname: String) -> Data? {
    peersLock.lock()
    let addr = adoptedInterfaces[ifname]
    peersLock.unlock()
    return addr.map { Hashes.fullHash(groupID + Data($0.utf8)) }
  }

  // MARK: - Socket setup

  /// A datagram socket on every address, sharing `port` with other processes.
  private func boundSocket(_ port: UInt16, _ purpose: String) throws -> Int32 {
    let s = socket(AF_INET6, SOCK_DGRAM, IPPROTO_UDP)
    guard s >= 0 else { throw AutoInterfaceError.socketError("\(purpose) socket") }
    var reuseVal: Int32 = 1
    unsafe setsockopt(
      s, SOL_SOCKET, SO_REUSEADDR, &reuseVal, socklen_t(MemoryLayout.size(ofValue: reuseVal)))
    unsafe setsockopt(
      s, SOL_SOCKET, SO_REUSEPORT, &reuseVal, socklen_t(MemoryLayout.size(ofValue: reuseVal)))
    var addr = sockaddr_in6()
    addr.sin6_family = UInt8(AF_INET6)
    addr.sin6_port = port.bigEndian
    addr.sin6_addr = in6addr_any
    let bound = unsafe withUnsafePointer(to: &addr) {
      unsafe $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
        unsafe bind(s, sa, socklen_t(MemoryLayout<sockaddr_in6>.size))
      }
    }
    guard bound == 0 else {
      Darwin.close(s)
      throw AutoInterfaceError.socketError("bind \(purpose)")
    }
    return s
  }

  private func setupDataSocket() throws {
    dataSocket = try boundSocket(dataPort, "data")
  }

  private func setupDiscoverySockets(joining ifnames: [String]) throws {
    discoverySocket = try boundSocket(discoveryPort, "discovery")
    for ifname in ifnames {
      joinMulticast(socket: discoverySocket, mcastAddr: mcastAddress, ifname: ifname)
    }
    unicastDiscoverySocket = try boundSocket(discoveryPort &+ 1, "unicast discovery")
  }

  private func joinMulticast(socket s: Int32, mcastAddr: String, ifname: String) {
    var mreq = ipv6_mreq()
    guard unsafe inet_pton(AF_INET6, mcastAddr, &mreq.ipv6mr_multiaddr) == 1 else { return }
    mreq.ipv6mr_interface = unsafe UInt32(if_nametoindex(ifname))
    unsafe setsockopt(
      s, IPPROTO_IPV6, IPV6_JOIN_GROUP, &mreq, socklen_t(MemoryLayout<ipv6_mreq>.size))
  }

  // MARK: - Beacon sending

  private func startBeaconLoops(for ifnames: [String]) {
    for ifname in ifnames {
      let timer = DispatchSource.makeTimerSource(queue: queue)
      timer.schedule(deadline: .now(), repeating: AutoInterface.announceInterval)
      timer.setEventHandler { [weak self] in
        self?.sendBeacon(ifname: ifname)
      }
      timer.resume()
      peersLock.lock()
      announceTimers.append(timer)
      peersLock.unlock()
    }
  }

  private func sendBeacon(ifname: String) {
    guard let token = beaconToken(for: ifname) else { return }
    let s = socket(AF_INET6, SOCK_DGRAM, IPPROTO_UDP)
    guard s >= 0 else { return }
    defer { Darwin.close(s) }

    var mcastIfIdx = unsafe UInt32(if_nametoindex(ifname))
    unsafe setsockopt(
      s, IPPROTO_IPV6, IPV6_MULTICAST_IF, &mcastIfIdx, socklen_t(MemoryLayout<UInt32>.size))

    var dst = sockaddr_in6()
    dst.sin6_family = UInt8(AF_INET6)
    dst.sin6_port = discoveryPort.bigEndian
    guard unsafe inet_pton(AF_INET6, mcastAddress, &dst.sin6_addr) == 1 else { return }

    _ = Self.sendDatagram(token, on: s, to: &dst)
  }

  /// Beacons one peer directly, in case it can't hear this host's multicast
  /// (`reverse_announce`, `AutoInterface.py:488-500`).
  private func sendReverseBeacon(ifname: String, address: String) {
    guard let token = beaconToken(for: ifname) else { return }
    let s = socket(AF_INET6, SOCK_DGRAM, IPPROTO_UDP)
    guard s >= 0 else { return }
    defer { Darwin.close(s) }
    guard var dst = Self.socketAddress(address, on: ifname, port: discoveryPort &+ 1) else {
      return
    }
    _ = Self.sendDatagram(token, on: s, to: &dst)
  }

  private static func sendDatagram(_ data: Data, on socket: Int32, to dst: inout sockaddr_in6)
    -> Bool
  {
    unsafe data.withUnsafeBytes { ptr in
      unsafe withUnsafePointer(to: &dst) {
        unsafe $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
          unsafe sendto(
            socket, ptr.baseAddress, ptr.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in6>.size))
        }
      }
    } == data.count
  }

  /// The address of `port` on a link-local host reached through `ifname`.
  private static func socketAddress(_ address: String, on ifname: String, port: UInt16)
    -> sockaddr_in6?
  {
    var dst = sockaddr_in6()
    dst.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
    dst.sin6_family = UInt8(AF_INET6)
    dst.sin6_port = port.bigEndian
    dst.sin6_scope_id = unsafe UInt32(if_nametoindex(ifname))
    return unsafe inet_pton(AF_INET6, address, &dst.sin6_addr) == 1 ? dst : nil
  }

  // MARK: - Receive loops

  private func startReceiveLoops() {
    let generation = socketGeneration
    let data = dataSocket
    // Discovery sockets: receive peer beacons.
    for discovery in [discoverySocket, unicastDiscoverySocket] {
      queue.async { [weak self] in
        self?.discoveryReceiveLoop(on: discovery, generation: generation)
      }
    }
    // Data socket: receive packet datagrams.
    queue.async { [weak self] in
      self?.dataReceiveLoop(on: data, generation: generation)
    }
  }

  /// Binds the sockets again after a receive loop gave up on one.
  ///
  /// iOS reclaims a suspended app's sockets, and every later read on them fails at once. Python
  /// has no counterpart: a desktop system doesn't do this.
  private func rebindFailedSockets() {
    lifecycleLock.lock()
    defer { lifecycleLock.unlock() }
    guard isOnline, failedGeneration == socketGeneration else { return }
    closeSockets()
    peersLock.lock()
    let ifnames = Array(adoptedInterfaces.keys)
    peersLock.unlock()
    do {
      try setupDataSocket()
      try setupDiscoverySockets(joining: ifnames)
      startReceiveLoops()
    } catch {
      failedGeneration = socketGeneration  // The next peer job tries again.
    }
  }

  private func discoveryReceiveLoop(on socket: Int32, generation: Int) {
    var buf = [UInt8](repeating: 0, count: 64)
    var src = sockaddr_in6()
    var srcLen = socklen_t(MemoryLayout<sockaddr_in6>.size)
    while isOnline, generation == socketGeneration {
      let n = unsafe withUnsafeMutablePointer(to: &src) {
        unsafe $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
          unsafe recvfrom(socket, &buf, buf.count, 0, sa, &srcLen)
        }
      }
      if n < 0, errno != EINTR {
        failedGeneration = generation
        return
      }
      // A longer beacon counts by its first 32 bytes (`AutoInterface.py:386`).
      guard n >= 32 else { continue }
      let addrStr = Self.descopedAddress(of: &src, length: srcLen)
      let receivedToken = Data(buf[0..<32])
      let expected = Hashes.fullHash(groupID + Data(addrStr.utf8))
      guard receivedToken == expected else { continue }

      // Find which local interface is on the same link.
      addPeer(addr: addrStr, ifname: findInterface(byIndex: src.sin6_scope_id))
    }
  }

  private func dataReceiveLoop(on socket: Int32, generation: Int) {
    var buf = [UInt8](repeating: 0, count: 65536)
    var src = sockaddr_in6()
    var srcLen = socklen_t(MemoryLayout<sockaddr_in6>.size)
    while isOnline, generation == socketGeneration {
      let n = unsafe withUnsafeMutablePointer(to: &src) {
        unsafe $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
          unsafe recvfrom(socket, &buf, buf.count, 0, sa, &srcLen)
        }
      }
      if n < 0, errno != EINTR {
        failedGeneration = generation
        return
      }
      guard n > 0 else { continue }
      // Data counts only from a peer that beaconed (`AutoInterface.py:613-615`); the socket
      // binds every address, so anything that reaches the port lands here.
      let raw = Data(buf[0..<n])
      peer(at: Self.descopedAddress(of: &src, length: srcLen), sent: raw)?.receive(raw)
    }
  }

  // MARK: - Peer management

  private func addPeer(addr: String, ifname: String?) {
    let added: AutoInterfacePeer? = peersLock.withLock {
      // Don't add ourselves.
      if ownLinkLocalAddresses.contains(addr) { return nil }
      guard peers[addr] == nil else {
        peers[addr]?.lastHeard = Date()
        return nil
      }
      guard isOnline else { return nil }
      let ifname = ifname ?? adoptedInterfaces.keys.first ?? ""
      let peer = AutoInterfacePeer(address: addr, ifname: ifname, parentInterface: self)
      peers[addr] = (ifname: ifname, lastHeard: Date(), lastOutbound: Date(), interface: peer)
      return peer
    }
    guard let added else { return }
    onPeerConnected?(added)
    // `stop()` on another thread can run before the callback registers the peer.
    if !added.isOnline { onPeerDisconnected?(added) }
  }

  /// The peer a datagram counts for, or `nil` for a sender that never beaconed and for a
  /// datagram that just arrived over another network interface (`AutoInterface.py:646-660`).
  private func peer(at addr: String, sent data: Data) -> AutoInterfacePeer? {
    let hash = Hashes.fullHash(data)
    let now = Date()
    return peersLock.withLock {
      guard let peer = peers[addr] else { return nil }
      let isDuplicate = recentData.contains {
        $0.hash == hash && now.timeIntervalSince($0.at) < Self.duplicateWindow
      }
      guard !isDuplicate else { return nil }
      peers[addr]?.lastHeard = now
      recentData.append((hash: hash, at: now))
      if recentData.count > Self.duplicateLimit { recentData.removeFirst() }
      return peer.interface
    }
  }

  private func disconnect(_ peer: AutoInterfacePeer) {
    peer.stop()
    onPeerDisconnected?(peer)
  }

  /// The numeric source address with its `%scope` suffix removed, the form peers are keyed by.
  private static func descopedAddress(of src: inout sockaddr_in6, length: socklen_t) -> String {
    var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
    unsafe withUnsafePointer(to: &src) {
      unsafe $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
        _ = unsafe getnameinfo(sa, length, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
      }
    }
    let addr = String(cChars: host)
    return addr.firstIndex(of: "%").map { String(addr[..<$0]) } ?? addr
  }

  private func startPeerJobLoop() {
    let timer = DispatchSource.makeTimerSource(queue: queue)
    timer.schedule(
      deadline: .now() + AutoInterface.peerJobInterval,
      repeating: AutoInterface.peerJobInterval)
    timer.setEventHandler { [weak self] in
      self?.peerJob()
    }
    timer.resume()
    peersLock.lock()
    peerJobTimer = timer
    peersLock.unlock()
  }

  /// Drops silent peers and beacons the others directly, internal for tests.
  func peerJob(now: Date = Date()) {
    rebindFailedSockets()
    followLinkLocalAddresses(scanLinkLocalAddresses())
    peersLock.lock()
    let timedOut = peers.filter {
      now.timeIntervalSince($0.value.lastHeard) >= AutoInterface.peeringTimeout
    }
    for addr in timedOut.keys { peers.removeValue(forKey: addr) }
    let due = peers.filter {
      now.timeIntervalSince($0.value.lastOutbound) > Self.reversePeeringInterval
    }
    for addr in due.keys { peers[addr]?.lastOutbound = now }
    peersLock.unlock()
    for peer in timedOut.values { disconnect(peer.interface) }
    for (addr, peer) in due { sendReverseBeacon(ifname: peer.ifname, address: addr) }
  }

  /// Sends `data` to `peer`, returning whether the system took it.
  func sendData(_ data: Data, to peer: AutoInterfacePeer) -> Bool {
    guard dataSocket >= 0,
      let ifname = peersLock.withLock({ peers[peer.address]?.ifname }),
      var dst = Self.socketAddress(peer.address, on: ifname, port: dataPort)
    else { return false }
    return Self.sendDatagram(data, on: dataSocket, to: &dst)
  }

  private func findInterface(byIndex idx: UInt32) -> String? {
    guard idx > 0 else { return nil }
    var buf = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
    guard unsafe if_indextoname(idx, &buf) != nil else { return nil }
    return String(cChars: buf)
  }
}

// MARK: - Error

/// Errors raised by the auto-discovery interface.
public enum AutoInterfaceError: Error {
  case socketError(String)
}

#endif  // canImport(Darwin)
