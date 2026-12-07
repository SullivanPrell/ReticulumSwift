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

/// Regression coverage for the shared-instance "forward every announce to
/// connected local clients immediately, regardless of transportEnabled" path.
///
/// Bug: rnsd-swift only relayed announces to other interfaces from inside the
/// `transportEnabled` mesh-relay block. Most single-user rnsd instances run
/// with `enable_transport = No` (client-only), so apps sharing the daemon's
/// connection over the shared-instance socket (nomadnet, rnstatus, MeshChatX)
/// never received any announces the daemon overheard—even though the
/// daemon's own path table updated fine. Python avoids this because its
/// "if (len(Transport.local_client_interfaces)): ... send()" block is
/// unconditional, separate from the transport_enabled-gated retransmit block.
final class LocalClientAnnounceForwardingTests: XCTestCase {

  /// A loopback interface that records every outbound packet, paired with
  /// another instance to simulate real inbound delivery (see AnnounceForwardingTests).
  final class RecordingInterface: Interface, @unchecked Sendable {
    var name: String
    var bitrate: Int = 0
    var isOnline: Bool = true
    weak var paired: RecordingInterface?
    var inboundHandler: (@Sendable (Packet, any Interface) -> Void)?
    private(set) var sent: [Packet] = []

    init(name: String) { self.name = name }
    func start() throws { isOnline = true }
    func stop() { isOnline = false }
    func send(_ packet: Packet) throws {
      sent.append(packet)
      let raw = try packet.pack()
      let copy = try Packet.unpack(raw)
      paired?.inboundHandler?(copy, paired!)
    }
  }

  /// Stands in for `LocalServerClientInterface`: the shared instance's interface for one
  /// locally connected client.
  final class RecordingLocalClientInterface: Interface, LocalClientServingInterface,
    @unchecked Sendable
  {
    var name: String
    var bitrate: Int = 0
    var isOnline: Bool = true
    var clientCount: Int = 1
    var inboundHandler: (@Sendable (Packet, any Interface) -> Void)?
    private(set) var sent: [Packet] = []

    init(name: String) { self.name = name }
    func start() throws { isOnline = true }
    func stop() { isOnline = false }
    func send(_ packet: Packet) throws { sent.append(packet) }
  }

  func testAnnounceForwardedToLocalClientEvenWhenTransportDisabled() throws {
    let transport = Transport.unenforced()
    transport.transportEnabled = false

    let ifaceFromA = RecordingInterface(name: "fromA")
    let upstream = RecordingInterface(name: "upstream")
    ifaceFromA.paired = upstream
    upstream.paired = ifaceFromA
    let localClient = RecordingLocalClientInterface(name: "Shared Instance[37428]")

    transport.register(interface: ifaceFromA)
    transport.register(interface: localClient)

    let identity = Identity()
    let destination = try Destination(
      identity: identity, direction: .in, kind: .single, appName: "x"
    )
    let announce = try Announce.make(for: destination, appData: Data("hi".utf8))
    try upstream.send(announce)

    XCTAssertEqual(
      localClient.sent.count, 1, "announce must reach the local shared-instance client")
    XCTAssertEqual(localClient.sent.first?.packetType, .announce)
    XCTAssertEqual(
      localClient.sent.first?.hops, 1,
      "`new_announce.hops = packet.hops` (Transport.py:2428), incremented on arrival (:1800)")
    XCTAssertEqual(localClient.sent.first?.headerType, .type2)
  }

  func testAnnounceNotEchoedBackToSourceLocalClient() throws {
    let transport = Transport.unenforced()
    transport.transportEnabled = false

    let localClient = RecordingLocalClientInterface(name: "Shared Instance[37428]")
    transport.register(interface: localClient)

    let identity = Identity()
    let destination = try Destination(
      identity: identity, direction: .in, kind: .single, appName: "x"
    )
    let announce = try Announce.make(for: destination)

    // Simulate the announce itself arriving FROM the local client
    // (for example, a local app originating it)—it must not be echoed back.
    localClient.inboundHandler?(announce, localClient)

    XCTAssertEqual(localClient.sent.count, 0)
  }

  func testNoLocalClientsConnectedDoesNotCrashOrForward() throws {
    let transport = Transport.unenforced()
    transport.transportEnabled = false

    let ifaceFromA = RecordingInterface(name: "fromA")
    let upstream = RecordingInterface(name: "upstream")
    ifaceFromA.paired = upstream
    upstream.paired = ifaceFromA
    let localClient = RecordingLocalClientInterface(name: "Shared Instance[37428]")
    localClient.clientCount = 0  // server up, but nobody connected yet

    transport.register(interface: ifaceFromA)
    transport.register(interface: localClient)

    let identity = Identity()
    let destination = try Destination(
      identity: identity, direction: .in, kind: .single, appName: "x"
    )
    try upstream.send(try Announce.make(for: destination))

    XCTAssertEqual(localClient.sent.count, 0)
  }

  // MARK: - Cluster A1: local client's announce must reach the MESH

  /// A non-transport shared instance (enable_transport = No) must still
  /// propagate an announce originated by one of its connected clients out to
  /// the wider mesh—otherwise no peer ever learns the client's destination.
  ///
  /// Mirrors Python `if (transport_enabled or is_from_local_client) and
  /// context != PATH_RESPONSE:` (Transport.py:2351) with immediate retransmit
  /// for local-client announces (retries = PATHFINDER_R).
  func testLocalClientAnnounceForwardedToMeshWhenTransportDisabled() throws {
    let transport = Transport.unenforced()
    transport.transportEnabled = false

    let mesh = RecordingInterface(name: "mesh")  // isRoutingEndpoint = true (default)
    let serving = RecordingLocalClientInterface(name: "Shared Instance[37428]")
    transport.register(interface: mesh)
    transport.register(interface: serving)

    let identity = Identity()
    let destination = try Destination(
      identity: identity, direction: .in, kind: .single, appName: "x"
    )
    let announce = try Announce.make(for: destination, appData: Data("hi".utf8))

    // The announce arrives FROM the local client on the serving interface.
    serving.inboundHandler?(announce, serving)

    XCTAssertEqual(
      mesh.sent.count, 1,
      "local client's announce must be propagated to the mesh even with transport disabled")
    XCTAssertEqual(mesh.sent.first?.packetType, .announce)
    XCTAssertEqual(
      mesh.sent.first?.hops, 0,
      "`announce_hops = packet.hops` (Transport.py:2333), the wire value here (:1937-1940)")
    XCTAssertEqual(mesh.sent.first?.headerType, .type2)
    XCTAssertEqual(mesh.sent.first?.transportID, transport.transportInstanceID)
  }

  /// Guard: a plain MESH announce (not from a local client) must NOT be
  /// relayed by a non-transport node—only transport nodes relay mesh
  /// announces.
  ///
  /// This is the boundary the local-client OR-clause must not cross.
  func testMeshAnnounceNotForwardedByNonTransportNode() throws {
    let transport = Transport.unenforced()
    transport.transportEnabled = false

    let meshA = RecordingInterface(name: "meshA")
    let meshB = RecordingInterface(name: "meshB")
    transport.register(interface: meshA)
    transport.register(interface: meshB)

    let identity = Identity()
    let destination = try Destination(
      identity: identity, direction: .in, kind: .single, appName: "x"
    )
    let announce = try Announce.make(for: destination)

    // Arrives on a mesh interface (not a local client).
    meshA.inboundHandler?(announce, meshA)

    XCTAssertEqual(
      meshB.sent.count, 0,
      "a non-transport node must not relay mesh announces")
  }

  func testAnnounceStillForwardedToLocalClientWhenTransportEnabled() throws {
    // Regression guard: enabling transport must not disturb the
    // separate, unconditional local-client forward. The relay reaches the local client
    // too, as Python's announce-table retransmission does through `Transport.outbound`
    // (`Transport.py:1449`), after the immediate copy.
    let transport = Transport.unenforced()
    transport.transportEnabled = true

    let ifaceFromA = RecordingInterface(name: "fromA")
    let upstream = RecordingInterface(name: "upstream")
    ifaceFromA.paired = upstream
    upstream.paired = ifaceFromA
    let localClient = RecordingLocalClientInterface(name: "Shared Instance[37428]")

    transport.register(interface: ifaceFromA)
    transport.register(interface: localClient)

    let identity = Identity()
    let destination = try Destination(
      identity: identity, direction: .in, kind: .single, appName: "x"
    )
    try upstream.send(try Announce.make(for: destination))

    XCTAssertEqual(
      localClient.sent.map(\.hops), [1, 1],
      """
      the immediate copy, then the relay, both at `packet.hops` after the arrival increment \
      (Transport.py:2428, :808, :1800)
      """)
  }
}
