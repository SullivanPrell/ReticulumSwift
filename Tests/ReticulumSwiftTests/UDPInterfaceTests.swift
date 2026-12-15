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

final class UDPInterfaceTests: XCTestCase {

  func testDatagramRoundTripBetweenTwoUDPInterfaces() throws {
    let ports = try freeLoopbackPorts(2)
    let (portA, portB) = (ports[0], ports[1])

    let a = UDPInterface(
      name: "A",
      listenPort: portA,
      forwardHost: "127.0.0.1",
      forwardPort: portB
    )
    let b = UDPInterface(
      name: "B",
      listenPort: portB,
      forwardHost: "127.0.0.1",
      forwardPort: portA
    )

    let received = expectation(description: "B receives")
    let got = Locked<Packet?>(wrappedValue: nil)
    b.inboundHandler = { pkt, _ in
      got.wrappedValue = pkt
      received.fulfill()
    }

    try a.start()
    try b.start()
    defer {
      a.stop()
      b.stop()
    }

    // Give the sockets a moment to actually bind before the send fires.
    Thread.sleep(forTimeInterval: 0.05)

    let pkt = Packet(
      destinationType: .single,
      packetType: .data,
      destinationHash: Data(repeating: 0xCC, count: Constants.truncatedHashLength),
      data: Data("udp-hello".utf8)
    )
    try a.send(pkt)

    wait(for: [received], timeout: 2.0)
    XCTAssertEqual(got.wrappedValue?.data, Data("udp-hello".utf8))
    XCTAssertEqual(got.wrappedValue?.destinationHash, pkt.destinationHash)
  }

  /// A socket the system reclaimed is bound again instead of firing its read source forever.
  func testReclaimedSocketIsReboundWithoutSpinning() throws {
    let port = try freeLoopbackPorts(1)[0]
    let listener = UDPInterface(name: "L", listenPort: port)
    let sender = UDPInterface(name: "S", forwardHost: "127.0.0.1", forwardPort: port)
    let received = expectation(description: "the listener hears a packet again")
    received.assertForOverFulfill = false
    listener.rawInboundHandler = { _, _ in received.fulfill() }
    try listener.start()
    defer { listener.stop() }

    try reclaimThisProcessesSockets()
    let before = clock()
    Thread.sleep(forTimeInterval: 1)
    let busy = Double(clock() - before) / Double(CLOCKS_PER_SEC)
    XCTAssertLessThan(busy, 0.5, "the read source fired on the dead socket")

    try sender.start()
    defer { sender.stop() }
    try sender.send(
      Packet(
        destinationType: .plain, packetType: .data,
        destinationHash: Data(repeating: 0xBB, count: Constants.truncatedHashLength),
        data: Data("again".utf8)))
    wait(for: [received], timeout: 2)
  }

  /// Transport sends while the owner restarts the interface.
  ///
  /// Run under ThreadSanitizer.
  func testSendWhileStartAndStopRun() throws {
    let port = try freeLoopbackPorts(1)[0]
    let udp = UDPInterface(name: "U", forwardHost: "127.0.0.1", forwardPort: port)
    let pkt = Packet(
      destinationType: .single, packetType: .data,
      destinationHash: Data(repeating: 0xCC, count: Constants.truncatedHashLength),
      data: Data("x".utf8))
    let stopped = LockedFlag(false)
    let done = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
      while !stopped.value { try? udp.send(pkt) }
      done.signal()
    }
    for _ in 0..<300 {
      try udp.start()
      udp.stop()
    }
    stopped.value = true
    XCTAssertEqual(done.wait(timeout: .now() + 10), .success)
  }

  /// The manual's `forward_ip = 255.255.255.255` block.
  ///
  /// Python sends with `SO_BROADCAST` (`UDPInterface.py:121`); a socket without it gets
  /// `EACCES` and the packet is lost.
  func testBroadcastForwardReachesAListener() throws {
    let ports = try freeLoopbackPorts(2)
    let port = ports[0]
    try XCTSkipUnless(Self.hostCanBroadcast(toPort: ports[1]), "no IPv4 broadcast route")

    let listener = UDPInterface(name: "L", listenPort: port)
    let sender = UDPInterface(name: "S", forwardHost: "255.255.255.255", forwardPort: port)
    let received = expectation(description: "broadcast received")
    received.assertForOverFulfill = false
    listener.inboundHandler = { pkt, _ in
      if pkt.data == Data("udp-broadcast".utf8) { received.fulfill() }
    }
    try listener.start()
    try sender.start()
    defer {
      listener.stop()
      sender.stop()
    }
    Thread.sleep(forTimeInterval: 0.05)
    try sender.send(
      Packet(
        destinationType: .plain, packetType: .data,
        destinationHash: Data(repeating: 0xBB, count: Constants.truncatedHashLength),
        data: Data("udp-broadcast".utf8)))
    wait(for: [received], timeout: 2.0)
  }

  /// Whether a plain `SO_BROADCAST` socket can send to 255.255.255.255 here, so a host
  /// with no IPv4 network skips instead of failing.
  private static func hostCanBroadcast(toPort port: UInt16) -> Bool {
    let s = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
    defer { close(s) }
    var on: Int32 = 1
    setsockopt(s, SOL_SOCKET, SO_BROADCAST, &on, socklen_t(MemoryLayout<Int32>.size))
    var dst = sockaddr_in()
    dst.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    dst.sin_family = sa_family_t(AF_INET)
    dst.sin_port = port.bigEndian
    dst.sin_addr.s_addr = INADDR_BROADCAST
    let byte: UInt8 = 0
    return withUnsafePointer(to: &dst) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
        withUnsafePointer(to: byte) { b in
          sendto(s, b, 1, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size)) == 1
        }
      }
    }
  }
}
