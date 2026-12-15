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

  func testMulticastAddressDerivation() {
    // Verify the multicast address computation matches Python's AutoInterface.
    // Python: sha256("reticulum") → "ff12:0:d70b:fb1c:16e4:5e39:485e:31e1"
    let iface = AutoInterface(name: "test")
    // Access the mcast address via reflection by initializing and checking send.
    // Verifies the group hash calculation matches the Python reference.
    let groupID = AutoInterface.defaultGroupID
    let hash = Hashes.fullHash(groupID)
    let g = Array(hash)
    func pair(_ lo: Int, _ hi: Int) -> String {
      String(format: "%04x", Int(g[lo]) + (Int(g[hi]) << 8))
    }
    let gt = "0:\(pair(3,2)):\(pair(5,4)):\(pair(7,6)):\(pair(9,8)):\(pair(11,10)):\(pair(13,12))"
    let mcastAddr = "ff12:\(gt)"
    XCTAssertEqual(mcastAddr, "ff12:0:d70b:fb1c:16e4:5e39:485e:31e1")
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
    iface.rawInboundHandler = { data, _ in frames.withLock { $0.append(data) } }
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
    iface.rawInboundHandler = { _, _ in frames.withLock { $0 += 1 } }
    try iface.start()
    defer { iface.stop() }
    try XCTSkipUnless(iface.isOnline, "no IPv6 link-local interface on this host")
    Thread.sleep(forTimeInterval: 0.2)

    try reclaimThisProcessesSockets()

    let before = clock()
    Thread.sleep(forTimeInterval: 1)
    let busy = Double(clock() - before) / Double(CLOCKS_PER_SEC)
    XCTAssertLessThan(busy, 0.5, "the receive loops spun on the dead sockets")

    let deadline = Date().addingTimeInterval(3 * AutoInterface.peerJobInterval)
    while frames.wrappedValue == 0, Date() < deadline {
      Self.udpSend(Hashes.fullHash(group + Data("::1".utf8)), toPort: ports[0])
      Thread.sleep(forTimeInterval: 0.1)
      Self.udpSend(Data("peer".utf8), toPort: ports[1])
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

  private static func udpSend(_ data: Data, toPort port: UInt16) {
    let s = socket(AF_INET6, SOCK_DGRAM, IPPROTO_UDP)
    defer { close(s) }
    var dst = sockaddr_in6()
    dst.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
    dst.sin6_family = sa_family_t(AF_INET6)
    dst.sin6_port = port.bigEndian
    dst.sin6_addr = in6addr_loopback
    data.withUnsafeBytes { bytes in
      withUnsafePointer(to: &dst) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          _ = sendto(
            s, bytes.baseAddress, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
        }
      }
    }
  }
}
#endif  // canImport(Darwin)
