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

/// A generator that returns a fixed stamp, so a test never pays for proof-of-work.
///
/// It records the material and cost it was asked for, which is how the announce-data tests
/// check that the stamp is taken over the packed info rather than over something else.
private final class FixedStampGenerator: DiscoveryStampGenerator {
  private(set) var lastMaterial: Data?
  private(set) var lastTargetCost: Double?
  private(set) var lastExpandRounds: Int?
  var stamp: Data? = Data(repeating: 0xAB, count: 32)
  private(set) var callCount = 0

  func generateStamp(material: Data, targetCost: Double, expandRounds: Int) -> Data? {
    lastMaterial = material
    lastTargetCost = targetCost
    lastExpandRounds = expandRounds
    callCount += 1
    return stamp
  }
}

/// Accepts whatever it's given, so a round-trip test measures the payload rather than the
/// proof-of-work. `stampValue` reports well above any required value.
private final class AcceptAnyStamp: DiscoveryStampValidator {
  let stampSize: Int = 32
  func stampWorkblock(material: Data, expandRounds: Int) -> Data { material }
  func stampValue(workblock: Data, stamp: Data) -> Double { 99 }
  func stampValid(stamp: Data, targetCost: Double, workblock: Data) -> Bool { true }
}

/// The interface-discovery publish side: Python's `Discovery.InterfaceAnnouncer`.
///
/// The strongest assertion available is the round trip: `InterfaceAnnounceHandler`, which reads
/// Python announces, must decode a payload this class builds.
final class InterfaceAnnouncerTests: XCTestCase {

  private var transport: Transport!
  private var generator: FixedStampGenerator!

  override func setUp() {
    super.setUp()
    transport = Transport()
    transport.transportIdentity = Identity()
    generator = FixedStampGenerator()
  }

  private func announcer() throws -> InterfaceAnnouncer {
    try XCTUnwrap(InterfaceAnnouncer(transport: transport, stampGenerator: generator))
  }

  /// A discoverable TCP listener, configured the way the config path would leave it.
  private func discoverableServer(
    name: String = "hub",
    reachableOn: String? = "hub.example.net"
  ) -> TCPServerInterface {
    let server = TCPServerInterface(name: name, port: 4965)
    server.discoverable = true
    server.discoveryAnnounceInterval = 21_600
    server.discoveryName = "Example hub"
    server.reachableOn = reachableOn
    return server
  }

  /// Decode an announce payload back into its msgpack fields, dropping the flags byte and
  /// the trailing stamp the way the receive side does.
  private func fields(
    _ appData: Data,
    stampSize: Int = 32
  ) throws -> [UInt64: MsgPack.Value] {
    let payload = appData.dropFirst()
    let packed = Data(payload.dropLast(stampSize))
    guard case .map(let entries) = try MsgPack.decode(packed) else {
      XCTFail("announce payload is not a msgpack map")
      return [:]
    }
    var out: [UInt64: MsgPack.Value] = [:]
    for (k, v) in entries
    where {
      guard case .uint = k else { return false }
      return true
    }() {
      if case .uint(let n) = k { out[n] = v }
    }
    return out
  }

  // MARK: - Destination

  /// `Destination(identity, IN, SINGLE, APP_NAME, "discovery", "interface")`
  /// (`Discovery.py:66-67`), which is the aspect the receive side filters on.
  func testTheDestinationMatchesTheReferenceAspects() throws {
    let a = try announcer()
    XCTAssertTrue(
      a.discoveryDestination.getName().hasPrefix("rnstransport.discovery.interface"),
      a.discoveryDestination.getName())
    XCTAssertEqual(a.discoveryDestination.getType(), .single)
  }

  /// Python announces from the network identity when one is configured, so a segmented
  /// network's discovery announces are attributable to the segment (`Discovery.py:64-65`).
  func testTheNetworkIdentityOwnsTheDestinationWhenConfigured() throws {
    let network = Identity()
    transport.setNetworkIdentity(network)

    let a = try announcer()
    XCTAssertTrue(
      a.discoveryDestination.getName().hasSuffix(network.hash.hexString),
      "the destination must belong to the network identity")
  }

  // MARK: - The type gate

  /// `DISCOVERABLE_INTERFACE_TYPES` (`Discovery.py:47-48`) gates the whole builder, and it
  /// holds the *published* type name, so a spawned TCP client is judged as the
  /// `TCPClientInterface` it presents as.
  func testAnUndiscoverableTypeProducesNothing() throws {
    let udp = UDPInterface(name: "udp", listenPort: 4244)
    udp.discoverable = true
    XCTAssertNil(try announcer().announceData(for: udp))
  }

  /// A TCP client is announced only when it reaches a software TNC, and then as the
  /// `KISSInterface` a listener would configure (`Discovery.py:226-228`, `:276-280`).
  func testATCPClientAnnouncesOnlyWithKISSFraming() throws {
    let tnc = TCPClientInterface(name: "tnc", host: "localhost", port: 8001, kissFraming: true)
    tnc.discoveryFrequency = 144_800_000
    let sent = try fields(try XCTUnwrap(try announcer().announceData(for: tnc)))
    XCTAssertEqual(sent[0x00], .string("KISSInterface"))
    XCTAssertEqual(sent[0x09], .uint(144_800_000))

    let hdlc = TCPClientInterface(name: "hdlc", host: "localhost", port: 8001)
    XCTAssertNil(try announcer().announceData(for: hdlc))
  }

  // MARK: - Payload contents

  /// RNS 1.5.0 added `TRANSPORT_IMPL` and `TRANSPORT_VERS` so a discovering node can tell
  /// which implementation is behind an endpoint (`Discovery.py:143-144`).
  ///
  /// This port names
  /// itself, rather than claiming to be the Python one.
  func testTheAnnounceNamesTheImplementationAndItsVersion() throws {
    let data = try XCTUnwrap(try announcer().announceData(for: discoverableServer()))
    let f = try fields(data)

    XCTAssertEqual(f[0xFD], .string(InterfaceDiscoveryHelpers.implementationName))
    XCTAssertEqual(f[0xFC], .string(InterfaceDiscoveryHelpers.implementationVersion))
    XCTAssertEqual(
      f[0xFE], .bytes(try XCTUnwrap(transport.transportIdentity).hash),
      "TRANSPORT_ID is the transport identity's hash")
    XCTAssertEqual(f[0x01], .bool(Reticulum.transportEnabled()), "TRANSPORT")
    XCTAssertEqual(f[0x00], .string("TCPServerInterface"), "INTERFACE_TYPE")
    XCTAssertEqual(f[0xFF], .string("Example hub"), "NAME")
  }

  /// `OP_ADDR` carries the operator's LXMF address and is present only when one is
  /// configured (`Discovery.py:147`): an absent key, not a nil value, so the payload of
  /// an operator who hasn't published an address is byte-identical to the pre-1.5.0
  /// shape.
  func testTheOperatorAddressAppearsOnlyWhenConfigured() throws {
    let plain = try XCTUnwrap(try announcer().announceData(for: discoverableServer()))
    XCTAssertNil(try fields(plain)[0xF0])

    let server = discoverableServer()
    server.discoveryLxmfAddress = Data(repeating: 0x5A, count: 16)
    let withAddress = try XCTUnwrap(try announcer().announceData(for: server))
    XCTAssertEqual(
      try fields(withAddress)[0xF0],
      .bytes(Data(repeating: 0x5A, count: 16)))
  }

  /// A listener is only reachable at an address its peers can dial, so an unset
  /// `reachable_on` aborts the announce rather than publishing an endpoint nobody can use
  /// (`Discovery.py:151-152`).
  func testAListenerWithNoReachableAddressDoesNotAnnounce() throws {
    XCTAssertNil(try announcer().announceData(for: discoverableServer(reachableOn: nil)))
  }

  /// The same guard rejects a value that's neither an IP address nor a hostname
  /// (`Discovery.py:177-180`).
  func testAMalformedReachableAddressDoesNotAnnounce() throws {
    XCTAssertNil(
      try announcer().announceData(
        for: discoverableServer(reachableOn: "not a hostname!")))
  }

  func testAListenerPublishesItsAddressAndPort() throws {
    let data = try XCTUnwrap(try announcer().announceData(for: discoverableServer()))
    let f = try fields(data)
    XCTAssertEqual(f[0x02], .string("hub.example.net"), "REACHABLE_ON")
    XCTAssertEqual(f[0x06], .uint(4965), "PORT")
  }

  /// Whitespace and newlines are stripped from every published string, so a stray newline in
  /// a config value can't split a rendered config entry on the receiving node
  /// (`Discovery.py:99-104`).
  func testPublishedStringsAreSanitized() throws {
    let server = discoverableServer(reachableOn: "  hub.example.net\n")
    server.discoveryName = "Example hub\r\n"
    let f = try fields(try XCTUnwrap(try announcer().announceData(for: server)))
    XCTAssertEqual(f[0x02], .string("hub.example.net"))
    XCTAssertEqual(f[0xFF], .string("Example hub"))
  }

  func testAnRNodePublishesItsRadioParameters() throws {
    let rnode = RNodeInterface(name: "lora", transport: MockRNodeTransport())
    rnode.discoverable = true
    rnode.frequency = 867_200_000
    rnode.bandwidth = 125_000
    rnode.sf = 8
    rnode.cr = 5

    let f = try fields(try XCTUnwrap(try announcer().announceData(for: rnode)))
    XCTAssertEqual(f[0x09], .uint(867_200_000), "FREQUENCY")
    XCTAssertEqual(f[0x0A], .uint(125_000), "BANDWIDTH")
    XCTAssertEqual(f[0x0B], .uint(8), "SPREADINGFACTOR")
    XCTAssertEqual(f[0x0C], .uint(5), "CODINGRATE")
  }

  /// `publish_ifac` puts the segment's name and passphrase in the announce so a peer can
  /// generate a config entry that joins it (`Discovery.py:203-205`).
  ///
  /// Off by default,
  /// because the passphrase is the segment's shared secret.
  func testPublishIfacCarriesTheSegmentNameAndKey() throws {
    let server = discoverableServer()
    Reticulum.applyIfacConfiguration(
      to: server,
      from: .init(
        name: "hub", type: "TCPServerInterface",
        enabled: true,
        parameters: [
          "network_name": "segment",
          "passphrase": "hunter2",
        ]))

    XCTAssertNil(
      try fields(try XCTUnwrap(try announcer().announceData(for: server)))[0x07],
      "IFAC_NETNAME must stay off the wire until publish_ifac is set")

    server.discoveryPublishIfac = true
    let f = try fields(try XCTUnwrap(try announcer().announceData(for: server)))
    XCTAssertEqual(f[0x07], .string("segment"), "IFAC_NETNAME")
    XCTAssertEqual(f[0x08], .string("hunter2"), "IFAC_NETKEY")
  }

  // MARK: - Stamp

  /// The stamp is taken over the hash of the *packed* info, at this interface's configured
  /// cost, over the discovery expand rounds (`Discovery.py:207-212`).
  ///
  /// Measuring it over
  /// anything else makes every announce fail validation at the far end.
  func testTheStampCoversThePackedInfoAtTheConfiguredCost() throws {
    let server = discoverableServer()
    server.discoveryStampValue = 18

    let data = try XCTUnwrap(try announcer().announceData(for: server))
    let packed = Data(data.dropFirst().dropLast(32))

    XCTAssertEqual(generator.lastMaterial, Hashes.fullHash(packed))
    XCTAssertEqual(generator.lastTargetCost, 18)
    XCTAssertEqual(generator.lastExpandRounds, InterfaceAnnouncer.workblockExpandRounds)
    XCTAssertEqual(Data(data.suffix(32)), Data(repeating: 0xAB, count: 32))
  }

  /// An unconfigured cost falls back to `DEFAULT_STAMP_VALUE` (`Discovery.py:108`), which
  /// RNS 1.5.0 moved from 14 to 16.
  func testAnUnconfiguredCostUsesTheDefault() throws {
    _ = try announcer().announceData(for: discoverableServer())
    XCTAssertEqual(generator.lastTargetCost, Double(InterfaceAnnouncer.defaultStampValue))
    XCTAssertEqual(InterfaceAnnouncer.defaultStampValue, 16)
  }

  /// Python treats a cost of 0 as unset (`Discovery.py:135`), so it stamps at the default.
  func testAZeroCostUsesTheDefault() throws {
    let server = discoverableServer()
    server.discoveryStampValue = 0
    _ = try announcer().announceData(for: server)
    XCTAssertEqual(generator.lastTargetCost, Double(InterfaceAnnouncer.defaultStampValue))
  }

  /// A fractional cost is stamped as configured.
  func testAFractionalCostIsStampedAsConfigured() throws {
    let server = discoverableServer()
    server.discoveryStampValue = 18.5
    _ = try announcer().announceData(for: server)
    XCTAssertEqual(generator.lastTargetCost, 18.5)
  }

  /// Identical info hashes to the same material, so the second announce reuses the first
  /// stamp instead of paying for the work again (`Discovery.py:210-212`).
  func testAnUnchangedAnnounceReusesItsStamp() throws {
    let a = try announcer()
    let server = discoverableServer()
    _ = try a.announceData(for: server)
    _ = try a.announceData(for: server)
    XCTAssertEqual(generator.callCount, 1)
  }

  /// A generator that can't find a stamp aborts the announce (`Discovery.py:211`).
  func testAnUnfoundStampAbortsTheAnnounce() throws {
    generator.stamp = nil
    XCTAssertNil(try announcer().announceData(for: discoverableServer()))
  }

  // MARK: - Encryption

  /// `discovery_encrypt` seals the payload to the network identity, so only nodes holding it
  /// can read the endpoint (`Discovery.py:214-222`).
  func testEncryptionSetsTheFlagAndSealsThePayload() throws {
    let network = Identity()
    transport.setNetworkIdentity(network)

    let server = discoverableServer()
    server.discoveryEncrypt = true

    let data = try XCTUnwrap(try announcer().announceData(for: server))
    XCTAssertEqual(
      data[data.startIndex] & InterfaceAnnounceHandler.flagEncrypted,
      InterfaceAnnounceHandler.flagEncrypted)

    let decrypted = try network.decrypt(Data(data.dropFirst()))
    let packed = Data(decrypted.dropLast(32))
    guard case .map = try MsgPack.decode(packed) else {
      return XCTFail("the sealed payload must be the packed info plus the stamp")
    }
  }

  /// Encryption without a network identity aborts rather than falling back to plaintext,
  /// which would publish an endpoint the operator asked to keep inside the segment
  /// (`Discovery.py:218-220`).
  func testEncryptionWithoutANetworkIdentityAbortsTheAnnounce() throws {
    let server = discoverableServer()
    server.discoveryEncrypt = true
    XCTAssertNil(try announcer().announceData(for: server))
  }

  /// A node holding the network identity reads an encrypted announce.
  ///
  /// Python decrypts it with `Transport.network_identity` (`Discovery.py:314-316`).
  func testAnEncryptedAnnounceDecodesWithTheNetworkIdentity() throws {
    let network = Identity()
    transport.setNetworkIdentity(network)
    let server = discoverableServer()
    server.discoveryEncrypt = true
    let data = try XCTUnwrap(try announcer().announceData(for: server))

    func receive(holding identity: Identity?) -> DiscoveredInterfaceInfo? {
      let received = Locked<DiscoveredInterfaceInfo?>(wrappedValue: nil)
      let handler = InterfaceAnnounceHandler(
        requiredValue: 16, stampValidator: AcceptAnyStamp(), hopsTo: { _ in 1 },
        networkIdentity: { identity },
        callback: { received.wrappedValue = $0 })
      handler.receivedAnnounce(
        destinationHash: Data(repeating: 0x01, count: 16), identity: Identity(), appData: data,
        announcePacketHash: Data(repeating: 0x02, count: 32), isPathResponse: false)
      return received.wrappedValue
    }

    XCTAssertEqual(receive(holding: network)?.name, "Example hub")
    XCTAssertNil(receive(holding: nil), "decoded without the network identity")
    XCTAssertNil(receive(holding: Identity()), "decoded with another identity")
  }

  /// An announce Python 1.6.2 sealed to its network identity decodes here, stamp and all.
  ///
  /// Printed by `scripts/capture-encrypted-discovery-vectors.py`.
  func testAPythonEncryptedAnnounceDecodes() throws {
    let networkKey: String =
      "909425674b1f5ed14d822f02490e23a87e340df53afd72f6efb459c105e9b8b2"
      + "4a0e2253bfdf874966ce793ebe7dbef57ff0fba11b80644d4b0948e63b7e3ef3"
    let sealed: [String] = [
      "024b08510789cf62264b41233120784069f76e66744c921a6255b115bf2e99d000bc1801a7aaf8d2",
      "fe10a8d3269ddab17c1e8639de62ddb52811dad68c7961ff9f6695cdf902503e15514aa230176fc5",
      "8c9b630100543a8267b8b63dad5f551c0f76f1c7dc0f095372fa94dda87edee9f628ae72716850b4",
      "7493b55685b6960ebc177980eae1bcc02ff2ef046671031485b8670d4991e8ed64ec13bb9d9144ed",
      "67a5b75a50f1d3555638b4d65c04785848ef448466cbe356bd7e03069b0d61d0bbb4b7060a8a6206",
      "1bc0481f4bb216a6a5615df4dc3975003c35dd0aea5d89ce4aad6e847c44ac3b17d73914dcaa31b902",
    ]
    let network = try Identity(privateKeyBytes: try XCTUnwrap(Data(hex: networkKey)))
    let announce = try XCTUnwrap(Data(hex: sealed.joined()))
    let received = Locked<DiscoveredInterfaceInfo?>(wrappedValue: nil)
    let handler = InterfaceAnnounceHandler(
      requiredValue: 2, stampValidator: DiscoveryStamper(), hopsTo: { _ in 1 },
      networkIdentity: { network },
      callback: { received.wrappedValue = $0 })
    handler.receivedAnnounce(
      destinationHash: Data(repeating: 0x01, count: 16), identity: Identity(),
      appData: announce, announcePacketHash: Data(repeating: 0x02, count: 32),
      isPathResponse: false)

    let info = try XCTUnwrap(received.wrappedValue, "rejected Python's encrypted announce")
    XCTAssertEqual(info.name, "Python hub")
    XCTAssertEqual(info.reachableOn, "python.example.net")
    XCTAssertEqual(info.port, 4242)
    XCTAssertEqual(info.transportID, "71433084c66b895397cd67b3f9b40bba")
  }

  // MARK: - The job

  /// The job takes the single most-overdue interface per pass and stamps it, so a node with
  /// several discoverable interfaces spreads their announces out (`Discovery.py:82-90`).
  func testTheJobAnnouncesTheMostOverdueInterface() throws {
    let now = Date().timeIntervalSince1970

    let recent = discoverableServer(name: "recent")
    recent.lastDiscoveryAnnounce = now - 21_601

    let overdue = discoverableServer(name: "overdue")
    overdue.lastDiscoveryAnnounce = now - 90_000

    transport.register(interface: recent)
    transport.register(interface: overdue)

    try announcer().tick()

    XCTAssertGreaterThan(
      overdue.lastDiscoveryAnnounce, now,
      "the most overdue interface announces")
    XCTAssertLessThan(
      recent.lastDiscoveryAnnounce, now,
      "and the others wait for a later pass")
  }

  /// Three independent gates, each of which alone keeps an interface quiet: the type
  /// capability, the operator's choice, and the interval (`Discovery.py:82`).
  func testTheJobSkipsInterfacesThatAreNotDue() throws {
    let now = Date().timeIntervalSince1970

    let notDiscoverable = discoverableServer()
    notDiscoverable.discoverable = false
    notDiscoverable.lastDiscoveryAnnounce = now - 90_000

    let unsupported = UDPInterface(name: "udp", listenPort: 4246)
    unsupported.discoverable = true
    unsupported.discoveryAnnounceInterval = 21_600
    unsupported.lastDiscoveryAnnounce = now - 90_000

    let notYetDue = discoverableServer()
    notYetDue.lastDiscoveryAnnounce = now - 60

    for iface in [notDiscoverable, unsupported, notYetDue] as [any Interface] {
      transport.register(interface: iface)
    }

    try announcer().tick()

    for iface in [notDiscoverable, unsupported, notYetDue] as [any Interface] {
      XCTAssertLessThan(iface.lastDiscoveryAnnounce, now, iface.name)
    }
  }

  /// An interface that has never announced has `last_discovery_announce == 0`, so it's
  /// overdue by the whole Unix epoch and goes out on the first pass.
  func testAnInterfaceThatHasNeverAnnouncedIsDueImmediately() throws {
    let server = discoverableServer()
    transport.register(interface: server)

    try announcer().tick()

    XCTAssertGreaterThan(server.lastDiscoveryAnnounce, 0)
  }

  // MARK: - Transport lifecycle

  /// Python: `Transport.enable_discovery()` (`Transport.py:574-577`): create the announcer
  /// once and start it.
  ///
  /// The second call is a no-op, so a stack that reloads its config doesn't end
  /// up with two announcers racing over `last_discovery_announce`.
  func testEnablingDiscoveryIsIdempotent() throws {
    transport.enableDiscovery(stampGenerator: generator)
    let first = try XCTUnwrap(transport.interfaceAnnouncer)

    transport.enableDiscovery(stampGenerator: generator)
    XCTAssertTrue(
      transport.interfaceAnnouncer === first,
      "a second enable must keep the running announcer")
  }

  /// A transport with no identity has nothing to announce from, so enabling discovery leaves
  /// the announcer unset rather than trapping. `Reticulum.start()` only reaches this after the
  /// transport identity is loaded, but the RPC and test paths can call it earlier.
  func testEnablingDiscoveryWithoutAnIdentityIsSafe() {
    let bare = Transport()
    bare.enableDiscovery(stampGenerator: generator)
    XCTAssertNil(bare.interfaceAnnouncer)
  }

  func testDisablingDiscoveryReleasesTheAnnouncer() {
    transport.enableDiscovery(stampGenerator: generator)
    XCTAssertNotNil(transport.interfaceAnnouncer)
    transport.disableDiscovery()
    XCTAssertNil(transport.interfaceAnnouncer)
  }

  // MARK: - Round trip

  /// A payload built by the publish side decodes through the receive side.
  ///
  /// A disagreement about key numbering, value types or the stamp's position fails here.
  func testTheEmittedPayloadDecodesThroughThisPortsReceiveSide() throws {
    let server = discoverableServer()
    server.discoveryLxmfAddress = Data(repeating: 0x5A, count: 16)
    server.discoveryLatitude = 55.6761
    server.discoveryLongitude = 12.5683
    server.discoveryHeight = 12

    let data = try XCTUnwrap(try announcer().announceData(for: server))

    let received = Locked<DiscoveredInterfaceInfo?>(wrappedValue: nil)
    let handler = InterfaceAnnounceHandler(
      requiredValue: 16,
      stampValidator: AcceptAnyStamp(),
      hopsTo: { _ in 1 },
      callback: { received.wrappedValue = $0 })
    let announcing = Identity()
    handler.receivedAnnounce(
      destinationHash: Data(repeating: 0x01, count: 16),
      identity: announcing, appData: data,
      announcePacketHash: Data(repeating: 0x02, count: 32),
      isPathResponse: false)

    let info = try XCTUnwrap(
      received.wrappedValue, "the receive side rejected this port's own announce")
    XCTAssertEqual(info.type, "TCPServerInterface")
    XCTAssertEqual(info.name, "Example hub")
    XCTAssertEqual(info.reachableOn, "hub.example.net")
    XCTAssertEqual(info.port, 4965)
    XCTAssertEqual(
      info.transportID,
      try XCTUnwrap(transport.transportIdentity).hash.hexString)
    XCTAssertEqual(info.operatorLxmfAddress, Data(repeating: 0x5A, count: 16).hexString)
    XCTAssertEqual(try XCTUnwrap(info.latitude), 55.6761, accuracy: 1e-9)
  }
}
