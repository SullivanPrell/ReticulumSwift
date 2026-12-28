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

/// Answers KISS commands as RNode firmware does, and records the packets written to each radio.
private final class FirmwareTransport: RNodeTransport, @unchecked Sendable {
  var onTransportError: (@Sendable (Error) -> Void)?
  var byteHandler: (@Sendable (Data) -> Void)?
  @Locked private(set) var opens = 0
  @Locked private(set) var closes = 0
  @Locked private(set) var sent: [Sent] = []
  /// Chip on each vport.
  let radios: [(vport: UInt8, chip: UInt8)]
  /// Vports that ignore the bandwidth command.
  var stubborn: Set<UInt8> = []
  var platform = KISS.platformESP32
  private let decoder = KISS.FrameDecoder()
  private var selected: UInt8 = 0

  struct Sent: Equatable {
    var vport: UInt8
    var data: Data
  }

  init(radios: [(vport: UInt8, chip: UInt8)] = [(0, KISS.sx1262)]) { self.radios = radios }

  func open() throws { $opens.withLock { $0 += 1 } }
  func close() { $closes.withLock { $0 += 1 } }

  func write(_ data: Data) throws {
    for (command, payload) in decoder.feed(data) {
      switch command {
      case KISS.cmdDetect: reply(KISS.cmdDetect, Data([KISS.detectResp]))
      case KISS.cmdPlatform: reply(KISS.cmdPlatform, Data([platform]))
      case KISS.cmdInterfaces:
        for radio in radios { reply(KISS.cmdInterfaces, Data([radio.vport, radio.chip])) }
      case KISS.cmdSelInt:
        selected = payload[payload.startIndex]
        reply(KISS.cmdSelInt, payload)
      case KISS.cmdBandwidth where stubborn.contains(selected): break
      case KISS.cmdFrequency, KISS.cmdBandwidth, KISS.cmdTxpower, KISS.cmdSf, KISS.cmdCr,
        KISS.cmdRadioState:
        reply(command, payload)
      case KISS.cmdData: $sent.withLock { $0.append(Sent(vport: selected, data: payload)) }
      default: break
      }
    }
  }

  func reply(_ command: UInt8, _ payload: Data) {
    byteHandler?(KISS.frameData(payload, command: command))
  }
}

/// Flow control, station ID, hardware failures and per-radio state on RNodes
/// (`RNodeInterface.py:711-745`, `:1077-1102`; `RNodeMultiInterface.py:334-387`, `:855-868`,
/// `:1062-1153`).
final class RNodeRadioTests: XCTestCase {
  private var savedFactory: (@Sendable (String) throws -> RNodeTransport)?

  override func setUp() {
    super.setUp()
    savedFactory = InterfaceTransportFactories.rnode
  }

  override func tearDown() {
    InterfaceTransportFactories.rnode = savedFactory
    super.tearDown()
  }

  private func rnode(
    _ device: FirmwareTransport, configure: (RNodeInterface) -> Void = { _ in }
  ) throws -> RNodeInterface {
    let iface = RNodeInterface(name: "LoRa", transport: device)
    iface.frequency = 868_000_000
    iface.bandwidth = 125_000
    iface.txPower = 14
    iface.sf = 7
    iface.cr = 5
    iface.reconnectWaitOverride = 0.05
    configure(iface)
    try iface.start()
    XCTAssertTrue(iface.waitUntilOnline(timeout: 5))
    return iface
  }

  private func radio(
    _ vport: Int, frequency: UInt32 = 868_000_000, txPower: Int = 14, flowControl: Bool = false
  ) -> RNodeSubInterface {
    RNodeSubInterface(
      name: "vport \(vport)", index: vport, interfaceType: "", frequency: frequency,
      bandwidth: 125_000, txPower: txPower, sf: 7, cr: 5, flowControl: flowControl)
  }

  private func multi(
    _ device: FirmwareTransport, _ radios: [RNodeSubInterface]
  ) throws -> RNodeMultiInterface {
    let iface = try RNodeMultiInterface(name: "Multi", transport: device, subInterfaces: radios)
    iface.reconnectWaitOverride = 0.05
    iface.detectTimeout = 0.5
    iface.validateTimeout = 0.2
    return iface
  }

  private func waitUntil(_ message: String, _ condition: @escaping () -> Bool) {
    let met = expectation(for: NSPredicate { _, _ in condition() }, evaluatedWith: nil)
    XCTAssertEqual(XCTWaiter().wait(for: [met], timeout: 5), .completed, message)
  }

  private func plainPacket() -> Packet {
    Packet(
      destinationType: .plain, packetType: .data, destinationHash: Data(repeating: 7, count: 16),
      context: .none, data: Data("hello".utf8))
  }

  // MARK: - One radio

  func testFlowControlHoldsEachPacketUntilTheDeviceIsReady() throws {
    let device = FirmwareTransport()
    let iface = try rnode(device) { $0.flowControl = true }
    try iface.processOutgoing(Data([1]))
    try iface.processOutgoing(Data([2]))
    XCTAssertEqual(device.sent.map(\.data), [Data([1])])
    device.reply(KISS.cmdReady, Data([0]))
    XCTAssertEqual(device.sent.map(\.data), [Data([1]), Data([2])])
    XCTAssertFalse(iface.interfaceReady)
  }

  func testTrafficIsCounted() throws {
    let device = FirmwareTransport()
    let iface = try rnode(device)
    iface.rawInboundHandler = { _, _ in }
    try iface.send(plainPacket())
    device.reply(KISS.cmdData, Data([1, 2, 3]))
    XCTAssertEqual(iface.txBytes, device.sent.first?.data.count)
    XCTAssertEqual(iface.txPackets, 1)
    XCTAssertEqual(iface.rxBytes, 3)
    XCTAssertEqual(iface.rxPackets, 1)
  }

  func testAStationIDWaitingForTheDeviceIsQueuedOnce() throws {
    let device = FirmwareTransport()
    let callsign = Data("N0CALL".utf8)
    let iface = try rnode(device) {
      $0.flowControl = true
      $0.idCallsign = callsign
      $0.idInterval = 600
    }
    try iface.processOutgoing(Data([1]))
    let due = Date().timeIntervalSince1970 + 601
    iface.transmitIDIfDue(now: due - 60)
    XCTAssertEqual(iface.packetQueue, [])
    iface.transmitIDIfDue(now: due)
    iface.transmitIDIfDue(now: due)
    XCTAssertEqual(iface.packetQueue, [callsign])
    device.reply(KISS.cmdReady, Data([0]))
    XCTAssertEqual(device.sent.last?.data, callsign)
    XCTAssertNil(iface.firstTx)
  }

  func testAHardwareFailureRestartsTheInterface() throws {
    let device = FirmwareTransport()
    let iface = try rnode(device)
    device.reply(KISS.cmdError, Data([KISS.errorMemoryLow]))
    XCTAssertEqual(iface.hwErrors, [KISS.errorMemoryLow])
    device.reply(KISS.cmdError, Data([KISS.errorTxFailed]))
    waitUntil("the port is reopened") { device.opens == 2 && iface.isOnline }
    XCTAssertEqual(device.closes, 1, "running low on memory doesn't restart the interface")
    XCTAssertEqual(iface.hwErrors, [KISS.errorMemoryLow])
  }

  func testAnESP32RestartReconfiguresTheRadio() throws {
    let device = FirmwareTransport()
    let iface = try rnode(device)
    device.reply(KISS.cmdReset, Data([0xF8]))
    waitUntil("the port is reopened") { device.opens == 2 && iface.isOnline }
  }

  // MARK: - Several radios

  func testRadiosAreAddressedByVport() throws {
    let device = FirmwareTransport(radios: [
      (0, KISS.sx1262), (1, KISS.sx1262), (2, KISS.sx1280), (3, KISS.sx1262),
    ])
    let radios = [radio(1), radio(3, txPower: -9)]
    let iface = try multi(device, radios)
    let received = Locked<[String]>(wrappedValue: [])
    iface.rawInboundHandler = { _, sub in received.withLock { $0.append(sub.name) } }
    try iface.start()
    XCTAssertTrue(iface.waitUntilOnline(timeout: 5))

    XCTAssertEqual(radios.map(\.isOnline), [true, true])
    XCTAssertEqual(radios.map(\.interfaceType), ["SX126X", "SX126X"])
    XCTAssertEqual(iface.subInterfaceTypes, ["SX126X", "SX126X", "SX128X", "SX126X"])
    XCTAssertEqual(radios.map(\.bitrate), [5468, 5468])

    try iface.send(plainPacket())
    XCTAssertEqual(device.sent.map(\.vport), [1, 3], "broadcast traffic goes out on every radio")
    XCTAssertEqual(radios.map(\.txBytes), device.sent.map(\.data.count))

    device.reply(KISS.cmdSelInt, Data([3]))
    device.reply(KISS.cmdStatRssi, Data([100]))
    device.reply(
      KISS.cmdStatPhyprm, Data([0x04, 0x00, 0x00, 0x7A, 0x00, 0x12, 0x00, 0x13, 0x00, 0x18]))
    device.reply(KISS.cmdData, Data([9, 9]))
    XCTAssertEqual(received.wrappedValue, ["vport 3"])
    XCTAssertEqual(radios.map(\.rStatRssi), [nil, -57])
    XCTAssertEqual(radios.map(\.rssi), [nil, -57], "Transport reads the reading by this name")
    XCTAssertEqual(radios[1].rSymbolTimeMs, 1.024)
    XCTAssertEqual(radios[1].rSymbolRate, 122)
    XCTAssertEqual(radios[1].rPreambleSymbols, 18)
    XCTAssertEqual(radios[1].rPreambleTimeMs, 19)
    XCTAssertEqual(radios[1].rCsmaSlotTimeMs, 24)
  }

  func testARadioThatRejectsItsConfigurationStaysOffline() throws {
    let device = FirmwareTransport(radios: [(0, KISS.sx1262), (1, KISS.sx1262)])
    device.stubborn = [0]
    let radios = [radio(0), radio(1)]
    let iface = try multi(device, radios)
    try iface.start()
    XCTAssertTrue(iface.waitUntilOnline(timeout: 5))
    XCTAssertEqual(radios.map(\.isOnline), [false, true])
    try iface.send(plainPacket())
    XCTAssertEqual(device.sent.map(\.vport), [1])
    iface.stop()
    XCTAssertEqual(radios.map(\.isOnline), [false, false])
  }

  func testARadioWithoutOutgoingTrafficIsSkippedByBroadcasts() throws {
    let device = FirmwareTransport(radios: [(0, KISS.sx1262), (1, KISS.sx1262)])
    let radios = [radio(0), radio(1)]
    radios[0].outgoing = false
    let iface = try multi(device, radios)
    try iface.start()
    XCTAssertTrue(iface.waitUntilOnline(timeout: 5))
    try iface.send(plainPacket())
    XCTAssertEqual(device.sent.map(\.vport), [1])
  }

  func testReadyReleasesEveryRadiosQueue() throws {
    let device = FirmwareTransport(radios: [(0, KISS.sx1262), (1, KISS.sx1262)])
    let iface = try multi(device, [radio(0, flowControl: true), radio(1, flowControl: true)])
    try iface.start()
    XCTAssertTrue(iface.waitUntilOnline(timeout: 5))
    try iface.send(plainPacket())
    try iface.send(plainPacket())
    XCTAssertEqual(device.sent.map(\.vport), [0, 1])
    device.reply(KISS.cmdReady, Data([0]))
    XCTAssertEqual(device.sent.map(\.vport), [0, 1, 0, 1])
  }

  func testTheStationIDGoesOutOnEveryRadio() throws {
    let device = FirmwareTransport(radios: [(0, KISS.sx1262), (1, KISS.sx1262)])
    let iface = try multi(device, [radio(0), radio(1)])
    let callsign = Data("N0CALL".utf8)
    iface.idCallsign = callsign
    iface.idInterval = 600
    try iface.start()
    XCTAssertTrue(iface.waitUntilOnline(timeout: 5))
    let due = Date().timeIntervalSince1970 + 602
    iface.transmitIDIfDue(now: due)
    XCTAssertEqual(device.sent, [], "nothing was sent, so there is nothing to identify")
    try iface.subInterfaces[1].processOutgoing(Data([1]))
    iface.transmitIDIfDue(now: due)
    XCTAssertEqual(
      device.sent.suffix(2), [.init(vport: 0, data: callsign), .init(vport: 1, data: callsign)])
    XCTAssertNil(iface.firstTx)
  }

  func testAMissingVportOrAnUnreachableFrequencyKeepsTheDeviceOffline() throws {
    for unusable in [radio(1), radio(0, frequency: 2_400_000_000)] {
      let device = FirmwareTransport()
      let iface = try multi(device, [unusable])
      iface.reconnectWaitOverride = 60
      try iface.start()
      XCTAssertFalse(iface.waitUntilOnline(timeout: 5), unusable.name)
      XCTAssertEqual(device.closes, 1, "the bring-up ends by closing the port")
      iface.stop()
    }
  }

  func testAMultiRadioRestartReconfiguresEveryRadio() throws {
    let device = FirmwareTransport(radios: [(0, KISS.sx1262)])
    let iface = try multi(device, [radio(0)])
    try iface.start()
    XCTAssertTrue(iface.waitUntilOnline(timeout: 5))
    device.reply(KISS.cmdReset, Data([0xF8]))
    waitUntil("the port is reopened") { device.opens == 2 && iface.isOnline }
    XCTAssertTrue(iface.subInterfaces[0].isOnline)
  }

  // MARK: - Configuration

  func testFlowControlStationIDAndPerRadioKeysAreRead() throws {
    InterfaceTransportFactories.rnode = { _ in FirmwareTransport() }
    let storage = FileManager.default.temporaryDirectory
      .appendingPathComponent("rnode-radio-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: storage) }
    let stack = Reticulum(configuration: .init(storagePath: storage))
    try stack.synthesizeInterfaces(
      from: ReticulumConfig.parse(
        """
        [reticulum]
          share_instance = no

        [interfaces]
          [[Single]]
            type = RNodeInterface
            enabled = yes
            port = /dev/x
            frequency = 868000000
            bandwidth = 125000
            txpower = 14
            spreadingfactor = 7
            codingrate = 5
            flow_control = yes
          [[Dual]]
            type = RNodeMultiInterface
            enabled = yes
            port = /dev/y
            id_callsign = N0CALL
            id_interval = 600
            [[[A]]]
              vport = 0
              frequency = 868000000
              bandwidth = 125000
              txpower = -9
              spreadingfactor = 7
              codingrate = 5
              outgoing = no
        """))
    defer { for iface in stack.transport.interfaces { iface.stop() } }
    let single = try XCTUnwrap(stack.transport.interfaces.first as? RNodeInterface)
    XCTAssertTrue(single.flowControl)
    let dual = try XCTUnwrap(stack.transport.interfaces.last as? RNodeMultiInterface)
    XCTAssertEqual(dual.idCallsign, Data("N0CALL".utf8))
    XCTAssertEqual(dual.idInterval, 600)
    XCTAssertEqual(dual.subInterfaces[0].txPower, -9)
    XCTAssertFalse(dual.subInterfaces[0].outgoing)
  }
}
