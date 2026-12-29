//===----------------------------------------------------------------------===//
// Copyright (c) 2026 ReticulumSwift contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import Network
import XCTest

@testable import ReticulumSwift

/// The interface types that need a transport factory, built from config.
///
/// `ConfigTemplateRoundTripTests` checks the source text. These tests run `synthesizeInterfaces`
/// with stub transport factories, so they cover both the constructed and the unavailable path on
/// any platform.
final class InterfaceConstructionTests: XCTestCase {

  // MARK: - Stubs

  private final class StubSerialPort: SerialPortTransport {
    var onTransportError: (@Sendable (Error) -> Void)?
    var isOpen = false
    func open(
      port: String, baudRate: Int, dataBits: Int,
      parity: SerialParity, stopBits: Int
    ) throws { isOpen = true }
    func close() { isOpen = false }
    @discardableResult func write(_ data: Data) throws -> Int { data.count }
    func setReadCallback(_ callback: @escaping (Data) -> Void) {}
  }

  private final class StubRNodeTransport: RNodeTransport {
    var onTransportError: (@Sendable (Error) -> Void)?
    var byteHandler: (@Sendable (Data) -> Void)?
    private(set) var opened = false
    func open() throws { opened = true }
    func close() { opened = false }
    func write(_ data: Data) throws {
      // Behave like firmware, which `start()`'s bring-up gate now requires: answer a
      // detect request, and echo every configuration command back verbatim, which is
      // what real RNode firmware sends as each parameter is applied.
      let bytes = [UInt8](data)
      if bytes.count > 1, bytes[1] == KISS.cmdDetect {
        byteHandler?(Data([KISS.fend, KISS.cmdDetect, KISS.detectResp, KISS.fend]))
      } else {
        byteHandler?(data)
      }
    }
  }

  private final class StubI2PDaemon: I2PDaemonProtocol {
    let samPort = 7656
    func start(dataDirectory: URL) throws {}
    func stop() {}
  }

  // MARK: - Registry save/restore

  /// The registry is process-global by design (an application registers once); a test that
  /// leaves stubs behind poisons every later test in the process.
  private var savedSerial: (@Sendable (String) throws -> SerialPortTransport)?
  private var savedRNode: (@Sendable (String) throws -> RNodeTransport)?
  private var savedI2P: (@Sendable () throws -> I2PDaemonProtocol)?
  private var tempDir: URL!

  override func setUp() {
    super.setUp()
    savedSerial = InterfaceTransportFactories.serial
    savedRNode = InterfaceTransportFactories.rnode
    savedI2P = InterfaceTransportFactories.i2pDaemon
    tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("rns_ifconstruct_\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
  }

  override func tearDown() {
    InterfaceTransportFactories.serial = savedSerial
    InterfaceTransportFactories.rnode = savedRNode
    InterfaceTransportFactories.i2pDaemon = savedI2P
    try? FileManager.default.removeItem(at: tempDir)
    super.tearDown()
  }

  private func registerStubs() {
    InterfaceTransportFactories.serial = { _ in StubSerialPort() }
    InterfaceTransportFactories.rnode = { _ in StubRNodeTransport() }
    InterfaceTransportFactories.i2pDaemon = { StubI2PDaemon() }
  }

  private func makeStack() -> Reticulum {
    Reticulum(configuration: .init(storagePath: tempDir))
  }

  private func parse(_ blocks: String) -> ReticulumConfig {
    ReticulumConfig.parse(
      """
      [reticulum]
        enable_transport = no
        share_instance = no

      [interfaces]
      \(blocks)
      """)
  }

  // MARK: - the four types construct

  func testEachTypeIsConstructedFromItsConfigBlock() throws {
    registerStubs()
    let stack = makeStack()
    let cfg = parse(
      """
        [[LoRa]]
          type = RNodeInterface
          enabled = yes
          port = /dev/cu.usbserial-test
          frequency = 867200000
          bandwidth = 125000
          txpower = 7
          spreadingfactor = 8
          codingrate = 5

        [[Packet Radio KISS]]
          type = KISSInterface
          enabled = yes
          port = /dev/cu.usbserial-kiss
          speed = 115200

        [[Packet Radio AX25]]
          type = AX25KISSInterface
          enabled = yes
          port = /dev/cu.usbserial-ax25
          callsign = NO1CLL
          ssid = 0

        [[I2P]]
          type = I2PInterface
          enabled = yes
          peers = base32one.b32.i2p, base32two.b32.i2p
      """)

    try stack.synthesizeInterfaces(from: cfg)

    let byName = Dictionary(
      uniqueKeysWithValues:
        stack.transport.interfaces.map { ($0.name, $0) })

    let rnode = try XCTUnwrap(
      byName["LoRa"] as? RNodeInterface,
      "the RNode block fell through the switch")
    XCTAssertEqual(rnode.frequency, 867_200_000)
    XCTAssertEqual(rnode.bandwidth, 125_000)
    XCTAssertEqual(rnode.txPower, 7)
    XCTAssertEqual(rnode.sf, 8)
    XCTAssertEqual(rnode.cr, 5)

    let kiss = try XCTUnwrap(byName["Packet Radio KISS"] as? KISSInterface)
    XCTAssertEqual(kiss.speed, 115_200)

    let ax25 = try XCTUnwrap(byName["Packet Radio AX25"] as? AX25KISSInterface)
    XCTAssertEqual(ax25.srcCallsign, "NO1CLL")

    let i2p = try XCTUnwrap(byName["I2P"] as? I2PInterface)
    XCTAssertEqual(
      i2p.peers, ["base32one.b32.i2p", "base32two.b32.i2p"],
      "`peers` is a comma list, as Python's `c.as_list` reads it")
  }

  /// The station-ID pair rides the same block (`RNodeInterface.py:333-343`): both halves
  /// arm it, and an over-long callsign fails construction as `validcfg` does.
  func testRNodeStationIdentificationConfigures() throws {
    registerStubs()
    let stack = makeStack()
    try stack.synthesizeInterfaces(
      from: parse(
        """
          [[LoRa]]
            type = RNodeInterface
            enabled = yes
            port = /dev/cu.usbserial-test
            frequency = 867200000
            bandwidth = 125000
            txpower = 7
            spreadingfactor = 8
            codingrate = 5
            id_callsign = MYCALL-15
            id_interval = 600
        """))
    let rnode = try XCTUnwrap(stack.transport.interfaces.first as? RNodeInterface)
    XCTAssertEqual(rnode.idCallsign, Data("MYCALL-15".utf8))
    XCTAssertEqual(rnode.idInterval, 600)
  }

  // MARK: - an unknown type is loud, and takes nothing else down

  /// The current reference routes an unknown type through the external-interface-module
  /// lookup and logs an ERROR when no module exists (`Reticulum.py:1055-1061`).
  ///
  /// It doesn't raise, and the other interfaces still come up.
  ///
  /// This port loads no external modules, so
  /// the observable is the same: named error, everything else constructed.
  func testUnknownTypeIsSkippedLoudlyWhileOthersConstruct() throws {
    registerStubs()
    let stack = makeStack()
    try stack.synthesizeInterfaces(
      from: parse(
        """
          [[Mystery]]
            type = HyperspaceInterface
            enabled = yes

          [[Real]]
            type = KISSInterface
            enabled = yes
            port = /dev/cu.usbserial-kiss
        """))
    XCTAssertNil(
      stack.transport.interfaces.first { $0.name == "Mystery" },
      "an unknown type must not produce an interface")
    XCTAssertNotNil(
      stack.transport.interfaces.first { $0.name == "Real" },
      "one bad block must not take the good ones with it — the reference "
        + "logs and continues for an unknown type")
  }

  // MARK: - Construction failures carry the cause (the reference panics; this throws)

  func testAnOutOfRangeRadioParameterFailsConstruction() {
    registerStubs()
    let stack = makeStack()
    XCTAssertThrowsError(
      try stack.synthesizeInterfaces(
        from: parse(
          """
            [[LoRa]]
              type = RNodeInterface
              enabled = yes
              port = /dev/cu.usbserial-test
              frequency = 12345
              bandwidth = 125000
              txpower = 7
              spreadingfactor = 8
              codingrate = 5
          """))
    ) { error in
      XCTAssertEqual(
        error as? InterfaceConstructionError,
        .invalidValue(interface: "LoRa", key: "frequency", value: "12345"),
        "the reference's `validcfg` gate raises on this "
          + "(`RNodeInterface.py:305-307`) and `RNS.panic()`s the daemon; "
          + "the throw is this port's equivalent, and it must name the key")
    }
  }

  func testAMissingRequiredKeyFailsConstruction() {
    registerStubs()
    let stack = makeStack()
    XCTAssertThrowsError(
      try stack.synthesizeInterfaces(
        from: parse(
          """
            [[NoCallsign]]
              type = AX25KISSInterface
              enabled = yes
              port = /dev/cu.usbserial-ax25
          """))
    ) { error in
      XCTAssertEqual(
        error as? InterfaceConstructionError,
        .missingKey(interface: "NoCallsign", key: "callsign"))
    }
  }

  // MARK: - the unavailable path is as loud as the constructed one

  func testAnUnregisteredFamilyFailsWithTheCause() {
    registerStubs()
    InterfaceTransportFactories.serial = nil
    let stack = makeStack()
    XCTAssertThrowsError(
      try stack.synthesizeInterfaces(
        from: parse(
          """
            [[Radio]]
              type = KISSInterface
              enabled = yes
              port = /dev/cu.usbserial-kiss
          """))
    ) { error in
      guard
        case .unavailable(let family, let device, _)? =
          error as? InterfaceTransportFactories.FactoryError
      else {
        return XCTFail("expected FactoryError.unavailable, got \(error)")
      }
      XCTAssertEqual(family, "serial")
      XCTAssertEqual(
        device, "/dev/cu.usbserial-kiss",
        "the error must name the device the operator configured — a bare "
          + "'unavailable' is the silent skip with punctuation")
    }
  }

  /// BLE is an application concern (CoreBluetooth), so the *default* RNode factory refuses
  /// `ble://` with the registration hint, on every platform.
  func testBLEDeviceStringWithoutAnAppFactoryNamesTheRegistration() {
    registerStubs()
    InterfaceTransportFactories.rnode = InterfaceTransportFactories.defaultRNodeFactory
    let stack = makeStack()
    XCTAssertThrowsError(
      try stack.synthesizeInterfaces(
        from: parse(
          """
            [[BLE RNode]]
              type = RNodeInterface
              enabled = yes
              port = ble://RNode 3B87
              frequency = 867200000
              bandwidth = 125000
              txpower = 7
              spreadingfactor = 8
              codingrate = 5
          """))
    ) { error in
      guard
        case .unavailable(_, let device, let hint)? =
          error as? InterfaceTransportFactories.FactoryError
      else {
        return XCTFail("expected FactoryError.unavailable, got \(error)")
      }
      XCTAssertEqual(device, "ble://RNode 3B87")
      XCTAssertTrue(
        hint.contains("InterfaceTransportFactories.rnode"),
        "the hint must say where the application registers BLE support")
    }
  }

  /// A factory-created transport has no owner but the interface: `RNodeInterface.transport`
  /// is `weak` (applications own their BLE controllers), so without an owning reference the
  /// transport deallocates before `start()` and the radio is gone.
  func testTheConstructedRNodeKeepsItsFactoryTransportAlive() throws {
    registerStubs()
    let stack = makeStack()
    try stack.synthesizeInterfaces(
      from: parse(
        """
          [[LoRa]]
            type = RNodeInterface
            enabled = yes
            port = /dev/cu.usbserial-test
            frequency = 867200000
            bandwidth = 125000
            txpower = 7
            spreadingfactor = 8
            codingrate = 5
        """))
    let rnode = try XCTUnwrap(stack.transport.interfaces.first as? RNodeInterface)
    XCTAssertNotNil(
      rnode.transport,
      "the weak transport reference is already gone — nothing owns the "
        + "factory-created transport")
  }

  // MARK: - what discovery writes, a restart constructs

  /// Discovery suggests config entries for discovered RNode, KISS and I2P peers, in the shapes of
  /// Python's `config_entry` (`Discovery.py:348`, `:360`, `:378`, `:408`), and the config path must
  /// be able to construct them.
  ///
  /// The radio shapes leave `port = ` empty for the operator's device. This test fills it in, and
  /// leaves everything else as discovery wrote it, including the empty `txpower = ` line that
  /// Python also writes.
  func testTheEntriesDiscoveryEmitsConstructOnRestart() throws {
    registerStubs()
    let stack = makeStack()
    try stack.synthesizeInterfaces(
      from: parse(
        """
          [[Discovered RNode]]
            type = RNodeInterface
            enabled = yes
            port = /dev/cu.usbserial-0001
            frequency = 867200000
            bandwidth = 125000
            spreadingfactor = 8
            codingrate = 5
            txpower =

          [[Discovered KISS]]
            type = KISSInterface
            enabled = yes
            port = /dev/cu.usbserial-0002

          [[Discovered I2P]]
            type = I2PInterface
            enabled = yes
            peers = discoveredpeer.b32.i2p
        """))
    let names = Set(stack.transport.interfaces.map(\.name))
    XCTAssertEqual(
      names, ["Discovered RNode", "Discovered KISS", "Discovered I2P"],
      "an entry discovery wrote must be an entry the config path constructs")
  }

  /// The reference constructs an RNode whose port isn't yet usable and brings it up later
  /// (`open_port` failure → log + periodic reconnect, `RNodeInterface.py:354-360`); an
  /// unfilled discovery suggestion must therefore construct rather than throw: the
  /// failure belongs to `start()`, where the cause is a real open error.
  func testAnUnfilledDiscoveryPortStillConstructs() throws {
    registerStubs()
    let stack = makeStack()
    try stack.synthesizeInterfaces(
      from: parse(
        """
          [[Unfilled RNode]]
            type = RNodeInterface
            enabled = yes
            port =
            frequency = 867200000
            bandwidth = 125000
            spreadingfactor = 8
            codingrate = 5
            txpower =
        """))
    XCTAssertNotNil(stack.transport.interfaces.first { $0.name == "Unfilled RNode" })
  }

  // MARK: - device = <name>

  func testDeviceKeyBindsTheNamedDevicesAddressOnTCPServer() throws {
    let stack = makeStack()
    // `lo0` exists on every Darwin machine and its IPv4 address is stable.
    try stack.synthesizeInterfaces(
      from: parse(
        """
          [[Bound Server]]
            type = TCPServerInterface
            enabled = yes
            device = lo0
            listen_port = 0
        """))
    let server = try XCTUnwrap(stack.transport.interfaces.first as? TCPServerInterface)
    XCTAssertEqual(
      server.bindIP, "127.0.0.1",
      "`device` names a network device whose address replaces the wildcard "
        + "(`TCPInterface.py:517,548`); it was read by nothing")
  }

  private func server(_ keys: String) throws -> TCPServerInterface {
    let stack = makeStack()
    try stack.synthesizeInterfaces(
      from: parse(
        """
          [[Server]]
            type = TCPServerInterface
            enabled = yes
            \(keys.replacingOccurrences(of: "\n", with: "\n        "))
        """))
    let server = try XCTUnwrap(stack.transport.interfaces.first as? TCPServerInterface)
    server.stop()
    return server
  }

  /// `port` wins over `listen_port`, and `device` over `listen_ip` (`TCPInterface.py:531-532`,
  /// `:560-566`).
  func testTCPServerKeyPrecedence() throws {
    let ports = try freeLoopbackPorts(2)
    let server = try server(
      "listen_port = \(ports[0])\nport = \(ports[1])\nlisten_ip = 0.0.0.0\ndevice = lo0")
    XCTAssertEqual(server.port, ports[1])
    XCTAssertEqual(server.bindIP, "127.0.0.1")
  }

  /// A device with only IPv6 addresses, such as Yggdrasil's, and `prefer_ipv6` bind IPv6
  /// (`TCPInterface.py:478-505`).
  func testTCPServerBindsIPv6() throws {
    XCTAssertEqual(try server("listen_port = 0\ndevice = lo0\nprefer_ipv6 = yes").bindIP, "::1")

    let port = try freeLoopbackPort()
    let stack = makeStack()
    try stack.synthesizeInterfaces(
      from: parse(
        """
          [[Server]]
            type = TCPServerInterface
            enabled = yes
            listen_ip = localhost
            listen_port = \(port)
            prefer_ipv6 = yes
        """))
    let named = try XCTUnwrap(stack.transport.interfaces.first as? TCPServerInterface)
    defer { named.stop() }
    XCTAssertEqual(named.displayName, "TCPServerInterface[Server/localhost:\(port)]")
    let client = TCPClientInterface(name: "six", host: "::1", port: port)
    defer { client.stop() }
    try client.start()
    XCTAssertTrue(client.isOnline)
  }

  /// A device that is absent fails (`TCPInterface.py:475`, `UDPInterface.py:52`).
  ///
  /// Listening on every address in its place would open the port to networks the operator
  /// didn't name.
  func testAnAbsentDeviceIsAnErrorAndNotEveryAddress() {
    XCTAssertThrowsError(try server("listen_port = 0\ndevice = nosuch0"))
    XCTAssertThrowsError(
      try makeStack().synthesizeInterfaces(
        from: parse(
          """
            [[Segment]]
              type = UDPInterface
              enabled = yes
              device = nosuch0
              port = 0
          """)))
  }

  // MARK: - TCP client keys

  private func client(_ keys: String, port: UInt16) throws -> TCPClientInterface {
    let stack = makeStack()
    try stack.synthesizeInterfaces(
      from: parse(
        """
          [[Client]]
            type = TCPClientInterface
            enabled = yes
            target_host = 127.0.0.1
            target_port = \(port)
            \(keys.replacingOccurrences(of: "\n", with: "\n        "))
        """))
    return try XCTUnwrap(stack.transport.interfaces.first as? TCPClientInterface)
  }

  /// `kiss_framing` talks to a software TNC: KISS frames both ways, the port nibble ignored, and
  /// no tunnel (`TCPInterface.py:260`, `:333-334`, `:371-401`).
  func testTCPClientKISSFraming() throws {
    let received = Locked(wrappedValue: Data())
    let accepted = Locked<NWConnection?>(wrappedValue: nil)
    let (listener, port) = try readyLoopbackListener { connection in
      accepted.wrappedValue = connection
      connection.start(queue: .global())
      connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, _ in
        received.wrappedValue = data ?? Data()
      }
    }
    defer { listener.cancel() }
    let client = try client("kiss_framing = yes\nfixed_mtu = 500", port: port)
    defer { client.stop() }
    XCTAssertFalse(client.wantsTunnel)
    XCTAssertEqual(client.hwMtu, 500)
    XCTAssertTrue(client.fixedMtu)
    XCTAssertFalse(client.autoconfigureMtu)

    let packet = Packet(
      destinationType: .plain, packetType: .data, destinationHash: Data(repeating: 0xC0, count: 16),
      data: Data([0xDB, 0x7E, 0x7D]))
    try client.send(packet)
    let raw = try packet.pack()
    for _ in 0..<100 where received.wrappedValue.isEmpty { usleep(20_000) }
    XCTAssertEqual(received.wrappedValue, KISS.frame(raw))
    XCTAssertEqual(client.txBytes, KISS.frame(raw).count)

    let inbound = expectation(description: "a frame from TNC port 1")
    client.rawInboundHandler = { frame, _ in
      XCTAssertEqual(frame, raw)
      inbound.fulfill()
    }
    accepted.wrappedValue?.send(
      content: KISS.frameData(Data([1]), command: 0x06) + KISS.frameData(raw, command: 0x10),
      completion: .idempotent)
    wait(for: [inbound], timeout: 5)
  }

  /// `fixed_mtu` below the protocol's MTU raises (`TCPInterface.py:112`).
  func testTCPClientFixedMTUBelowTheProtocolsIsAnError() throws {
    let port = try freeLoopbackPort()
    XCTAssertThrowsError(try client("fixed_mtu = 499", port: port))
  }

  /// `i2p_tunneled` selects the slower keepalive timers, on both sides (`TCPInterface.py:182-206`,
  /// `:592`).
  func testI2PTunneledSelectsTheSlowerKeepalive() throws {
    let port = try freeLoopbackPort()
    let stack = makeStack()
    try stack.synthesizeInterfaces(
      from: parse(
        """
          [[Server]]
            type = TCPServerInterface
            enabled = yes
            listen_ip = 127.0.0.1
            listen_port = \(port)
            i2p_tunneled = yes
        """))
    let server = try XCTUnwrap(stack.transport.interfaces.first as? TCPServerInterface)
    defer { server.stop() }
    let idle = Locked<Int32>(wrappedValue: 0)
    let accepted = expectation(description: "accepted")
    server.acceptedDescriptorHandlerForTesting = { fd in
      var value: Int32 = 0
      var length = socklen_t(MemoryLayout<Int32>.size)
      getsockopt(fd, Int32(IPPROTO_TCP), TCP_KEEPALIVE, &value, &length)
      idle.wrappedValue = value
      accepted.fulfill()
    }
    let client = try client("i2p_tunneled = yes", port: port)
    defer { client.stop() }
    wait(for: [accepted], timeout: 5)
    XCTAssertEqual(client.handedOverTCPOptionsForTesting?.keepaliveIdle, 10)
    XCTAssertEqual(idle.wrappedValue, 10)
  }

  // MARK: - Traffic

  /// `txb` is the bytes put on the medium, IFAC and framing included, and a server's client adds
  /// to the server too (`TCPInterface.py:342-344`, `UDPInterface.py:134`).
  func testTransmittedBytesCountTheFrameAndReachTheServer() throws {
    let port = try freeLoopbackPort()
    let server = TCPServerInterface(name: "hub", port: port, bindIP: "127.0.0.1")
    let udp = UDPInterface(name: "udp", forwardHost: "127.0.0.1", forwardPort: port)
    let client = TCPClientInterface(name: "tcp", host: "127.0.0.1", port: port)
    for iface: any Interface in [server, udp, client] {
      Reticulum.applyIfacConfiguration(
        to: iface, from: .init(name: "x", type: "x", enabled: true, parameters: ["passphrase": "p"])
      )
    }
    let spawned = Locked<(any Interface)?>(wrappedValue: nil)
    let connected = expectation(description: "connected")
    server.onClientConnected = {
      spawned.wrappedValue = $0
      connected.fulfill()
    }
    try server.start()
    defer { server.stop() }
    try client.start()
    defer { client.stop() }
    try udp.start()
    defer { udp.stop() }
    wait(for: [connected], timeout: 5)

    let packet = Packet(
      destinationType: .plain, packetType: .data, destinationHash: Data(repeating: 1, count: 16),
      data: Data(repeating: 0x7E, count: 40))
    let framed = HDLC.frame(client.wrapIfac(try packet.pack())).count
    try client.send(packet)
    XCTAssertEqual(client.txBytes, framed)
    let accepted = try XCTUnwrap(spawned.wrappedValue)
    try accepted.send(packet)
    XCTAssertEqual(accepted.txBytes, framed)
    XCTAssertEqual(server.txBytes, framed)
    try udp.send(packet)
    XCTAssertEqual(udp.txBytes, udp.wrapIfac(try packet.pack()).count)

    for _ in 0..<100 where accepted.rxBytes == 0 { usleep(20_000) }
    XCTAssertGreaterThan(accepted.rxBytes, 0)
    XCTAssertEqual(server.rxBytes, accepted.rxBytes)
  }

  /// The manual's `device = eth0` / `port = 4242` block: `port` fills whichever of
  /// `listen_port` and `forward_port` is unset (`UDPInterface.py:68-72`).
  func testUDPPortKeyFillsListenAndForwardPorts() throws {
    let stack = makeStack()
    let port = Int(try freeLoopbackPort())
    try stack.synthesizeInterfaces(
      from: parse(
        """
          [[Segment]]
            type = UDPInterface
            enabled = yes
            listen_ip = 127.0.0.1
            port = \(port)
        """))
    let udp = try XCTUnwrap(stack.transport.interfaces.first as? UDPInterface)
    defer { udp.stop() }
    XCTAssertEqual(udp.listenPort, UInt16(port))
    XCTAssertEqual(udp.forwardPort, UInt16(port))
  }

  // MARK: - AutoInterface keys

  #if canImport(Darwin)
  private func autoInterface(_ keys: String) throws -> AutoInterface {
    let ports = try freeLoopbackPorts(2)
    let stack = makeStack()
    try stack.synthesizeInterfaces(
      from: parse(
        """
          [[Auto]]
            type = AutoInterface
            enabled = yes
            group_id = \(UUID())
            discovery_port = \(ports[0])
            data_port = \(ports[1])
            \(keys)
        """))
    let iface = try XCTUnwrap(stack.transport.interfaces.first as? AutoInterface)
    iface.stop()
    return iface
  }

  /// `devices` and `ignored_devices` choose the network interfaces (`AutoInterface.py:111-112`).
  func testAutoInterfaceReadsTheDeviceKeys() throws {
    XCTAssertTrue(try autoInterface("devices = \"nosuch0\", nosuch1").adoptedInterfaces.isEmpty)

    let all = try autoInterface("").adoptedInterfaces.keys
    try XCTSkipIf(all.isEmpty, "no IPv6 link-local interface on this host")
    XCTAssertTrue(
      try autoInterface("ignored_devices = \(all.joined(separator: ", "))")
        .adoptedInterfaces.isEmpty)
  }

  /// `discovery_scope` and `multicast_address_type` choose the group's address
  /// (`AutoInterface.py:177-212`).
  func testAutoInterfaceReadsTheMulticastKeys() throws {
    let iface = try autoInterface(
      "discovery_scope = Site\n        multicast_address_type = permanent")
    XCTAssertEqual(iface.mcastAddress.prefix(5), "ff05:")
    XCTAssertThrowsError(try autoInterface("discovery_scope = planet"))
  }
  #endif
}
