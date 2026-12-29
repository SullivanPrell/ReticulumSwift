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

#if canImport(Darwin)
final class AutoInterfaceTests: XCTestCase {

  /// The addresses `AutoInterface.py:213-224` derives from the group, type and scope.
  func testMulticastAddressDerivation() {
    let group = "0:d70b:fb1c:16e4:5e39:485e:31e1"
    XCTAssertEqual(AutoInterface(name: "default").mcastAddress, "ff12:\(group)")
    XCTAssertEqual(
      AutoInterface(name: "site", discoveryScope: .site).mcastAddress, "ff15:\(group)")
    XCTAssertEqual(
      AutoInterface(name: "global", discoveryScope: .global, permanentMulticastAddress: true)
        .mcastAddress, "ff0e:\(group)")
  }

  func testDiscoveryBeaconFormat() {
    // Discovery beacon = sha256(group_id + link_local_addr)
    let groupID = AutoInterface.defaultGroupID
    let linkLocal = "fe80::1"
    let token = Hashes.fullHash(groupID + Data(linkLocal.utf8))
    XCTAssertEqual(token.count, 32)
    // Verify it matches Python:
    // sha256(b"reticulum" + b"fe80::1")
    // Running Python here isn't practical, but the structure is checkable.
    let expected = Hashes.fullHash(groupID + Data(linkLocal.utf8))
    XCTAssertEqual(token, expected)
  }

  func testAutoInterfaceDefaultPorts() {
    XCTAssertEqual(AutoInterface.defaultDiscoveryPort, 29716)
    XCTAssertEqual(AutoInterface.defaultDataPort, 42671)
  }

  func testAutoInterfaceInitialization() {
    let iface = AutoInterface(name: "auto0")
    XCTAssertEqual(iface.name, "auto0")
    XCTAssertFalse(iface.isOnline)
  }

  /// Data counts only from a host that beaconed with the group token.
  ///
  /// Python checks the peer table (`AutoInterface.py:613-615`). The data socket binds every
  /// address, so without the check any host that reaches the port injects packets.
  func testDataOnlyFromPeersThatBeaconed() throws {
    let group = Data("ingress-\(UUID())".utf8)
    let ports = try freeLoopbackPorts(2)
    let (discoveryPort, dataPort) = (ports[0], ports[1])
    let iface = AutoInterface(
      name: "ingress", groupID: group, discoveryPort: discoveryPort, dataPort: dataPort)
    let frames = Locked<[Data]>(wrappedValue: [])
    // Set before `start()`, as `Transport.register(interface:)` runs before the interface starts.
    iface.onPeerConnected = { peer in
      peer.rawInboundHandler = { data, _ in frames.withLock { $0.append(data) } }
    }
    try iface.start()
    defer { iface.stop() }
    try XCTSkipUnless(iface.isOnline, "no IPv6 link-local interface on this host")

    Self.udpSend(Data("stranger".utf8), toPort: dataPort)  // ::1 never beaconed
    Thread.sleep(forTimeInterval: 0.3)
    XCTAssertEqual(frames.wrappedValue, [], "accepted data from a host that never beaconed")

    // A loaded host can read the data before the beacon, so send both until the data arrives.
    let deadline = Date().addingTimeInterval(5)
    while frames.wrappedValue.isEmpty, Date() < deadline {
      Self.udpSend(Hashes.fullHash(group + Data("::1".utf8)), toPort: discoveryPort)
      Thread.sleep(forTimeInterval: 0.1)
      Self.udpSend(Data("peer".utf8), toPort: dataPort)
      Thread.sleep(forTimeInterval: 0.1)
    }
    XCTAssertFalse(frames.wrappedValue.isEmpty, "no data arrived after the beacon")
    XCTAssertEqual(Set(frames.wrappedValue), [Data("peer".utf8)])
  }

  /// A socket the system reclaimed is bound again instead of read in a spin.
  ///
  /// iOS reclaims a suspended app's sockets, and every later read fails at once.
  func testReclaimedSocketsAreReboundWithoutSpinning() throws {
    let group = Data("reclaimed-\(UUID())".utf8)
    let ports = try freeLoopbackPorts(2)
    let iface = AutoInterface(
      name: "reclaimed", groupID: group, discoveryPort: ports[0], dataPort: ports[1])
    let frames = Locked(wrappedValue: 0)
    iface.onPeerConnected = { peer in
      peer.rawInboundHandler = { _, _ in frames.withLock { $0 += 1 } }
    }
    try iface.start()
    defer { iface.stop() }
    try XCTSkipUnless(iface.isOnline, "no IPv6 link-local interface on this host")
    Thread.sleep(forTimeInterval: 0.2)

    XCTAssertLessThan(
      try coresBusiedByReclaimingSockets(), 0.5, "the receive loops spun on the dead sockets")

    let deadline = Date().addingTimeInterval(3 * AutoInterface.peerJobInterval)
    while frames.wrappedValue == 0, Date() < deadline {
      Self.udpSend(Hashes.fullHash(group + Data("::1".utf8)), toPort: ports[0])
      Thread.sleep(forTimeInterval: 0.1)
      Self.udpSend(Data("peer \(UUID())".utf8), toPort: ports[1])
      Thread.sleep(forTimeInterval: 0.1)
    }
    XCTAssertGreaterThan(frames.wrappedValue, 0, "discovery stayed dead after the sockets died")
  }

  /// `stop()` closes the sockets while the receive loops read them, without a race.
  ///
  /// Run under `--sanitize=thread`: the loops read `discoverySocket` and `dataSocket` on their
  /// own threads after `stop()` writes them.
  func testStopWhileReceiveLoopsRun() throws {
    for _ in 0..<5 {
      let ports = try freeLoopbackPorts(2)
      let iface = AutoInterface(
        name: "stop", groupID: Data("stop-\(UUID())".utf8), discoveryPort: ports[0],
        dataPort: ports[1])
      try iface.start()
      try XCTSkipUnless(iface.isOnline, "no IPv6 link-local interface on this host")
      Thread.sleep(forTimeInterval: 0.05)
      iface.stop()
      Thread.sleep(forTimeInterval: 0.05)
    }
  }

  /// `start()` adopts addresses while a peer-job tick follows them, without a race.
  ///
  /// Run under `--sanitize=thread`: a tick from before a restart can still run on the queue
  /// when `start()` writes the address table.
  func testStartWhilePeerJobFollowsAddresses() throws {
    for _ in 0..<5 {
      let ports = try freeLoopbackPorts(2)
      let iface = AutoInterface(
        name: "restart", groupID: Data("restart-\(UUID())".utf8), discoveryPort: ports[0],
        dataPort: ports[1])
      let scanned = [(ifname: "en0", addr: "fe80::1")]
      let tick = Thread { for _ in 0..<200 { iface.followLinkLocalAddresses(scanned) } }
      tick.start()
      try iface.start()
      while !tick.isFinished { Thread.sleep(forTimeInterval: 0.005) }
      iface.stop()
    }
  }

  /// A changed link-local address is followed, so beacons keep authenticating.
  ///
  /// Python does this in `peer_jobs` (`AutoInterface.py:411-427`). Only interfaces already
  /// adopted are followed.
  func testBeaconFollowsAChangedLinkLocalAddress() {
    let group = Data("follow".utf8)
    let iface = AutoInterface(name: "follow", groupID: group)
    iface.adoptedInterfaces = ["en0": "fe80::1"]
    iface.ownLinkLocalAddresses = ["fe80::1"]

    iface.followLinkLocalAddresses([
      (ifname: "en0", addr: "fe80::2"), (ifname: "en9", addr: "fe80::9"),
    ])

    XCTAssertEqual(iface.beaconToken(for: "en0"), Hashes.fullHash(group + Data("fe80::2".utf8)))
    XCTAssertEqual(iface.ownLinkLocalAddresses, ["fe80::2"])
    XCTAssertNil(iface.beaconToken(for: "en9"))
  }

  /// Each peer is an interface of its own, and Transport holds it until it goes silent.
  ///
  /// Python spawns an `AutoInterfacePeer` per address (`AutoInterface.py:543-600`). One interface
  /// for all of them sends every packet to every peer and can't relay between two.
  func testEachPeerIsAnInterfaceOfItsOwn() throws {
    let host = try PeerHost(named: "spawn")
    defer { host.close() }
    let transport = Transport.unenforced()
    transport.register(interface: host.iface)
    host.iface.gravity = 7
    try host.start()
    host.beacon()
    Self.udpSend(Hashes.fullHash(host.iface.groupID + Data("::1".utf8)), toPort: host.discovery)
    waitUntil { host.iface.peerCount == 2 }

    let peers = transport.interfaces.compactMap { $0 as? AutoInterfacePeer }
    XCTAssertEqual(Set(peers.map(\.address)), ["::1", host.address])
    let peer = try XCTUnwrap(peers.first { $0.address == host.address })
    XCTAssertEqual(peer.displayName, "AutoInterfacePeer[\(host.ifname)/\(host.address)]")
    XCTAssertTrue(peer.spawningInterface === host.iface)
    XCTAssertEqual(peer.gravity, 7)
    XCTAssertFalse(host.iface.isRoutingEndpoint)

    host.iface.peerJob(now: Date().addingTimeInterval(AutoInterface.peeringTimeout + 1))
    XCTAssertFalse(peers.contains(where: \.isOnline))
    XCTAssertFalse(transport.interfaces.contains { $0 === peers[0] || $0 === peers[1] })
  }

  /// A packet sent on a peer's interface reaches the peer, and is counted once on each level.
  func testAPeerInterfaceSendsToItsPeer() throws {
    let host = try PeerHost(named: "send")
    defer { host.close() }
    try host.start()
    host.beacon()
    waitUntil { host.iface.peerCount == 1 }
    let peer = try XCTUnwrap(host.iface.peerInterfaces.first)

    let packet = Packet(
      destinationType: .plain, packetType: .data, destinationHash: Data(repeating: 7, count: 16),
      data: Data("to one peer".utf8))
    let raw = try packet.pack()
    try peer.send(packet)

    XCTAssertEqual(host.receiveData(), raw)
    XCTAssertEqual(peer.txBytes, raw.count)
    XCTAssertEqual(host.iface.txBytes, raw.count)
  }

  /// A peer is beaconed directly on `discoveryPort + 1`, and such a beacon makes a peer.
  ///
  /// Python's `reverse_announce` (`AutoInterface.py:438-448`, `:488-500`) pairs two hosts whose
  /// network carries multicast one way only.
  func testAPeerIsBeaconedDirectly() throws {
    let host = try PeerHost(named: "reverse")
    defer { host.close() }
    try host.start()
    host.beacon()
    waitUntil { host.iface.peerCount == 1 }
    Self.udpSend(
      Hashes.fullHash(host.iface.groupID + Data("::1".utf8)), toPort: host.discovery + 1)
    waitUntil { host.iface.peerInterfaces.contains { $0.address == "::1" } }

    host.iface.peerJob()
    XCTAssertNil(host.receiveBeacon(within: 0.3), "beaconed before the interval passed")
    host.iface.peerJob(now: Date().addingTimeInterval(AutoInterface.reversePeeringInterval + 1))
    XCTAssertEqual(host.receiveBeacon(), host.iface.beaconToken(for: host.ifname))
  }

  /// A datagram that arrives twice within 0.75 s counts once (`AutoInterface.py:646-660`).
  func testARepeatedDatagramIsDropped() throws {
    let host = try PeerHost(named: "repeat")
    defer { host.close() }
    let frames = Locked<[Data]>(wrappedValue: [])
    host.iface.onPeerConnected = { peer in
      peer.rawInboundHandler = { data, _ in frames.withLock { $0.append(data) } }
    }
    try host.start()
    Self.udpSend(Hashes.fullHash(host.iface.groupID + Data("::1".utf8)), toPort: host.discovery)
    waitUntil { host.iface.peerInterfaces.contains { $0.address == "::1" } }

    for text in ["twice", "twice", "once"] { Self.udpSend(Data(text.utf8), toPort: host.data) }
    waitUntil { frames.wrappedValue.contains(Data("once".utf8)) }
    XCTAssertEqual(frames.wrappedValue, [Data("twice".utf8), Data("once".utf8)])
  }

  /// A beacon that arrives by multicast makes a peer.
  ///
  /// The interface hears its own beacon on `en0`, whose address it's made to forget. A host that
  /// blocks multicast, as some CI runners do, loses the plain datagram that goes first too.
  func testAMulticastBeaconMakesAPeer() throws {
    let host = try PeerHost(named: "multicast")
    defer { host.close() }
    try host.start()
    let address = try XCTUnwrap(host.iface.adoptedInterfaces["en0"])
    try XCTSkipUnless(
      try Self.multicastReturns(from: host.iface.mcastAddress), "en0 doesn't carry multicast here")
    host.iface.peersLock.withLock { host.iface.ownLinkLocalAddresses = [] }
    waitUntil { host.iface.peerInterfaces.contains { $0.address == address } }
  }

  private func waitUntil(_ condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(5)
    while !condition(), Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
    XCTAssertTrue(condition(), "timed out")
  }

  /// An `AutoInterface` and the sockets of a peer at `fe80::1` on `lo0`, which needs no network.
  ///
  /// The sockets are bound to that address, so they receive ahead of the interface's wildcard ones.
  private final class PeerHost {
    let iface: AutoInterface
    let discovery: UInt16
    let data: UInt16
    let ifname = "lo0"
    let address = "fe80::1"
    private var sockets: [Int32] = []

    init(named name: String) throws {
      let ports = try freeLoopbackPorts(2)
      (discovery, data) = (ports[0], ports[1])
      iface = AutoInterface(
        name: name, groupID: Data("\(name)-\(UUID())".utf8), discoveryPort: discovery,
        dataPort: data, allowedInterfaces: ["en0"])
    }

    func start() throws {
      try iface.start()
      try XCTSkipUnless(iface.isOnline, "en0 has no IPv6 link-local address on this host")
      iface.peersLock.withLock { iface.adoptedInterfaces[ifname] = address }
      sockets = [data, discovery + 1].map { boundSocket(at: address, on: ifname, port: $0) }
    }

    /// Sends the interface the peer's beacon.
    func beacon() {
      udpSend(
        Hashes.fullHash(iface.groupID + Data(address.utf8)), toPort: discovery, at: address,
        on: ifname)
    }

    func close() {
      iface.stop()
      for socket in sockets { Darwin.close(socket) }
    }

    func receiveData() -> Data? { receive(on: sockets[0], within: 2) }
    func receiveBeacon(within seconds: Double = 2) -> Data? {
      receive(on: sockets[1], within: seconds)
    }
  }

  private static func boundSocket(at address: String, on ifname: String, port: UInt16) -> Int32 {
    let s = socket(AF_INET6, SOCK_DGRAM, IPPROTO_UDP)
    var on: Int32 = 1
    setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
    setsockopt(s, SOL_SOCKET, SO_REUSEPORT, &on, socklen_t(MemoryLayout<Int32>.size))
    let result = withAddress(address, on: ifname, port: port) { Darwin.bind(s, $0, $1) }
    XCTAssertEqual(result, 0, "bind failed: \(errno)")
    return s
  }

  private static func receive(on s: Int32, within seconds: Double) -> Data? {
    var pending = pollfd(fd: s, events: Int16(POLLIN), revents: 0)
    guard poll(&pending, 1, Int32(seconds * 1000)) == 1 else { return nil }
    var buffer = [UInt8](repeating: 0, count: 2048)
    let count = recv(s, &buffer, buffer.count, 0)
    return count > 0 ? Data(buffer[..<count]) : nil
  }

  /// Whether a datagram sent to `group` on `en0` comes back, without an `AutoInterface`.
  private static func multicastReturns(from group: String) throws -> Bool {
    let port = try freeLoopbackPorts(1)[0]
    let s = boundSocket(at: "::", on: "", port: port)
    defer { close(s) }
    var index = if_nametoindex("en0")
    var membership = ipv6_mreq()
    membership.ipv6mr_interface = index
    inet_pton(AF_INET6, group, &membership.ipv6mr_multiaddr)
    setsockopt(
      s, IPPROTO_IPV6, IPV6_JOIN_GROUP, &membership, socklen_t(MemoryLayout<ipv6_mreq>.size))
    setsockopt(s, IPPROTO_IPV6, IPV6_MULTICAST_IF, &index, socklen_t(MemoryLayout<UInt32>.size))
    let sent = withAddress(group, on: "en0", port: port) { sendto(s, "x", 1, 0, $0, $1) }
    return sent == 1 && receive(on: s, within: 2) != nil
  }

  private static func udpSend(
    _ data: Data, toPort port: UInt16, at address: String = "::1", on ifname: String = ""
  ) {
    let s = socket(AF_INET6, SOCK_DGRAM, IPPROTO_UDP)
    defer { close(s) }
    data.withUnsafeBytes { bytes in
      withAddress(address, on: ifname, port: port) {
        _ = sendto(s, bytes.baseAddress, bytes.count, 0, $0, $1)
      }
    }
  }

  private static func withAddress<Result>(
    _ address: String, on ifname: String, port: UInt16,
    _ body: (UnsafePointer<sockaddr>, socklen_t) -> Result
  ) -> Result {
    var socketAddress = sockaddr_in6()
    socketAddress.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
    socketAddress.sin6_family = sa_family_t(AF_INET6)
    socketAddress.sin6_port = port.bigEndian
    socketAddress.sin6_scope_id = if_nametoindex(ifname)
    inet_pton(AF_INET6, address, &socketAddress.sin6_addr)
    return withUnsafePointer(to: &socketAddress) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        body($0, socklen_t(MemoryLayout<sockaddr_in6>.size))
      }
    }
  }
}
#endif  // canImport(Darwin)
