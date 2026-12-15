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
/// - Verifies received beacons and tracks peers by their link-local address.
/// - Exchanges raw Reticulum packet bytes with peers via unicast UDP on
///   `dataPort`. No HDLC framing—each datagram is one packet.
///
/// Default group: "reticulum" (matches Python default).
/// Default ports: discovery=29716, data=42671.
/// Default multicast address: ff12:0:xxxx:xxxx:xxxx:xxxx:xxxx:xxxx
///   where the x-groups are derived from sha256("reticulum").
///
/// `@unchecked Sendable`: `peersLock` guards the peer and address tables and the timers, and
/// `@Locked` the sockets and settings.
public final class AutoInterface: Interface, @unchecked Sendable {
  /// Per-interface mutable configuration (mode, announce rate control, ingress/egress
  /// control, the `ic_*` tunables).
  ///
  /// One stored property satisfies the whole settable set;
  /// see `InterfaceState` and `swift_devel/bugs/025-*.md`.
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

  /// Lock-guarded—written from this interface's I/O queue while the UI
  /// and status reporting read from another thread.
  ///
  /// See `InterfaceCounters`.
  private let counters = InterfaceCounters()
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
  /// Peer table: link-local addr → (ifname, lastHeard, lastOutbound).
  private var peers: [String: (ifname: String, lastHeard: Date, lastOutbound: Date)] = [:]
  private let peersLock = NSLock()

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

  // Locked: the receive loops read these on their own threads while `stop()` closes them.
  @Locked private var discoverySocket: Int32 = -1
  @Locked private var dataSocket: Int32 = -1
  /// Which pair of sockets is current: a closed descriptor's number gets reused, so the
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

  /// IPv6 multicast address derived from groupID.
  private let mcastAddress: String

  // MARK: - Init

  // `displayName` isn't declared here: Python's `AutoInterface[<name>]`
  // (`AutoInterface.py:609`) is exactly the protocol's class-qualified default, and one
  // shared composition is the point of `bugs/022`—see `Interface.displayName`.

  /// Creates an interface that discovers peers on the local network.
  public init(
    name: String,
    groupID: Data = AutoInterface.defaultGroupID,
    discoveryPort: UInt16 = AutoInterface.defaultDiscoveryPort,
    dataPort: UInt16 = AutoInterface.defaultDataPort,
    allowedInterfaces: [String] = [],
    ignoredInterfaces: [String] = []
  ) {
    self.name = name
    self.groupID = groupID
    self.discoveryPort = discoveryPort
    self.dataPort = dataPort
    self.allowedInterfaces = Set(allowedInterfaces)
    self.ignoredInterfaces = Set(ignoredInterfaces)

    // Derive multicast address: ff12:0:xxxx:xxxx:xxxx:xxxx:xxxx:xxxx
    let h = Hashes.fullHash(groupID)
    let g = Array(h)
    func pair(_ lo: Int, _ hi: Int) -> String {
      unsafe String(format: "%04x", Int(g[lo]) + (Int(g[hi]) << 8))
    }
    let gt = "0:\(pair(3,2)):\(pair(5,4)):\(pair(7,6)):\(pair(9,8)):\(pair(11,10)):\(pair(13,12))"
    self.mcastAddress = "ff12:\(gt)"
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
      return  // No suitable IPv6 interfaces—stay offline but don't throw
    }
    try setupDataSocket()
    try setupDiscoverySocket(joining: ifnames)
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
    peersLock.unlock()
    for timer in timers { timer.cancel() }
    closeSockets()
  }

  private func closeSockets() {
    _socketGeneration.withLock { $0 += 1 }
    if discoverySocket >= 0 {
      Darwin.close(discoverySocket)
      discoverySocket = -1
    }
    if dataSocket >= 0 {
      Darwin.close(dataSocket)
      dataSocket = -1
    }
  }

  /// Transmits `packet` on the interface.
  public func send(_ packet: Packet) throws {
    guard isOnline else { return }
    let raw = wrapIfac(try packet.pack())
    counters.addTx(bytes: raw.count)
    peersLock.lock()
    let currentPeers = peers
    peersLock.unlock()
    for (addr, info) in currentPeers {
      sendDataToPeer(addr: addr, ifname: info.ifname, data: raw)
    }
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

  private func setupDataSocket() throws {
    let s = socket(AF_INET6, SOCK_DGRAM, IPPROTO_UDP)
    guard s >= 0 else { throw AutoInterfaceError.socketError("data socket") }
    var reuseVal: Int32 = 1
    unsafe setsockopt(
      s, SOL_SOCKET, SO_REUSEADDR, &reuseVal, socklen_t(MemoryLayout.size(ofValue: reuseVal)))
    unsafe setsockopt(
      s, SOL_SOCKET, SO_REUSEPORT, &reuseVal, socklen_t(MemoryLayout.size(ofValue: reuseVal)))
    var addr = sockaddr_in6()
    addr.sin6_family = UInt8(AF_INET6)
    addr.sin6_port = dataPort.bigEndian
    addr.sin6_addr = in6addr_any
    let bound = unsafe withUnsafePointer(to: &addr) {
      unsafe $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
        unsafe bind(s, sa, socklen_t(MemoryLayout<sockaddr_in6>.size))
      }
    }
    guard bound == 0 else {
      Darwin.close(s)
      throw AutoInterfaceError.socketError("bind data")
    }
    dataSocket = s
  }

  private func setupDiscoverySocket(joining ifnames: [String]) throws {
    let s = socket(AF_INET6, SOCK_DGRAM, IPPROTO_UDP)
    guard s >= 0 else { throw AutoInterfaceError.socketError("discovery socket") }
    var reuseVal: Int32 = 1
    unsafe setsockopt(
      s, SOL_SOCKET, SO_REUSEADDR, &reuseVal, socklen_t(MemoryLayout.size(ofValue: reuseVal)))
    unsafe setsockopt(
      s, SOL_SOCKET, SO_REUSEPORT, &reuseVal, socklen_t(MemoryLayout.size(ofValue: reuseVal)))

    var addr6 = sockaddr_in6()
    addr6.sin6_family = UInt8(AF_INET6)
    addr6.sin6_port = discoveryPort.bigEndian
    addr6.sin6_addr = in6addr_any
    let bound = unsafe withUnsafePointer(to: &addr6) {
      unsafe $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
        unsafe bind(s, sa, socklen_t(MemoryLayout<sockaddr_in6>.size))
      }
    }
    guard bound == 0 else {
      Darwin.close(s)
      throw AutoInterfaceError.socketError("bind discovery")
    }

    // Join multicast group on each adopted interface.
    for ifname in ifnames {
      joinMulticast(socket: s, mcastAddr: mcastAddress, ifname: ifname)
    }
    discoverySocket = s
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

    unsafe token.withUnsafeBytes { ptr in
      _ = unsafe withUnsafePointer(to: &dst) {
        unsafe $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
          unsafe sendto(
            s, ptr.baseAddress, ptr.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in6>.size))
        }
      }
    }
  }

  // MARK: - Receive loops

  private func startReceiveLoops() {
    let generation = socketGeneration
    let (discovery, data) = (discoverySocket, dataSocket)
    // Discovery socket—receive peer beacons.
    queue.async { [weak self] in
      self?.discoveryReceiveLoop(on: discovery, generation: generation)
    }
    // Data socket—receive packet datagrams.
    queue.async { [weak self] in
      self?.dataReceiveLoop(on: data, generation: generation)
    }
  }

  /// Binds both sockets again after a receive loop gave up on one.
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
      try setupDiscoverySocket(joining: ifnames)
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
      guard n == 32 else { continue }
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
      guard refreshPeer(Self.descopedAddress(of: &src, length: srcLen)) else { continue }
      let raw = Data(buf[0..<n])
      counters.addRx(bytes: raw.count)
      if let h = rawInboundHandler {
        h(raw, self)
      } else if let packet = try? Packet.unpack(raw) {
        inboundHandler?(packet, self)
      }
    }
  }

  // MARK: - Peer management

  private func addPeer(addr: String, ifname: String?) {
    peersLock.lock()
    defer { peersLock.unlock() }
    // Don't add ourselves.
    if ownLinkLocalAddresses.contains(addr) { return }
    let ifname = ifname ?? adoptedInterfaces.keys.first ?? ""
    if let existing = peers[addr] {
      peers[addr] = (
        ifname: existing.ifname, lastHeard: Date(), lastOutbound: existing.lastOutbound
      )
    } else {
      peers[addr] = (ifname: ifname, lastHeard: Date(), lastOutbound: Date())
    }
  }

  /// Python's `refresh_peer`; false for an address that never beaconed.
  private func refreshPeer(_ addr: String) -> Bool {
    peersLock.lock()
    defer { peersLock.unlock() }
    guard let peer = peers[addr] else { return false }
    peers[addr] = (ifname: peer.ifname, lastHeard: Date(), lastOutbound: peer.lastOutbound)
    return true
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

  private func peerJob() {
    rebindFailedSockets()
    followLinkLocalAddresses(scanLinkLocalAddresses())
    let now = Date()
    peersLock.lock()
    peers = peers.filter {
      now.timeIntervalSince($0.value.lastHeard) < AutoInterface.peeringTimeout
    }
    peersLock.unlock()
  }

  private func sendDataToPeer(addr: String, ifname: String, data: Data) {
    guard dataSocket >= 0 else { return }
    let scopedAddr = "\(addr)%\(ifname)"
    var hints = unsafe addrinfo()
    unsafe hints.ai_family = AF_INET6
    unsafe hints.ai_socktype = SOCK_DGRAM
    var res: UnsafeMutablePointer<addrinfo>? = nil
    let portStr = String(dataPort)
    guard unsafe getaddrinfo(scopedAddr, portStr, &hints, &res) == 0, let first = unsafe res else {
      return
    }
    defer { unsafe freeaddrinfo(first) }
    unsafe data.withUnsafeBytes { ptr in
      _ = unsafe sendto(
        dataSocket, ptr.baseAddress, ptr.count, 0,
        first.pointee.ai_addr, first.pointee.ai_addrlen)
    }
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
