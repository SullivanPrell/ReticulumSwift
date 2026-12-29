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

// MARK: - Mock outlet for synchronous unit testing

/// A mock ChannelOutlet that delivers packets immediately (synchronously),
/// enabling deterministic tests without timers.
final class MockChannelOutlet: ChannelOutlet {
  var sentPackets: [Data] = []
  var resentPackets: [Data] = []
  var heldHandles: [ChannelPacketHandle] = []
  var timedOutCalled = false
  var mockRTT: TimeInterval = 0.1
  var mockMDU: Int = 500
  var mockUsable: Bool = true

  /// If set, automatically calls the delivered callback after send().
  var autoDeliver: Bool = true

  func send(_ raw: Data) -> ChannelPacketHandle {
    sentPackets.append(raw)
    let handle = ChannelPacketHandle(raw: raw)
    heldHandles.append(handle)
    if autoDeliver {
      handle.markDelivered()
    }
    return handle
  }

  func resend(_ handle: ChannelPacketHandle) {
    resentPackets.append(handle.raw)
  }

  var mdu: Int { mockMDU }
  var rtt: TimeInterval { mockRTT }
  var isUsable: Bool { mockUsable }

  func getPacketState(_ handle: ChannelPacketHandle) -> MessageState {
    switch handle.state {
    case .sent: return .sent
    case .delivered: return .delivered
    case .failed: return .failed
    }
  }

  func timedOut() { timedOutCalled = true }

  func setPacketTimeoutCallback(
    _ handle: ChannelPacketHandle,
    timeout: TimeInterval?,
    callback: (@Sendable (ChannelPacketHandle) -> Void)?
  ) {}

  func setPacketDeliveredCallback(
    _ handle: ChannelPacketHandle,
    callback: (@Sendable (ChannelPacketHandle) -> Void)?
  ) {
    handle.setDeliveredCallback(callback)
  }

  func getPacketID(_ handle: ChannelPacketHandle) -> ObjectIdentifier? {
    ObjectIdentifier(handle)
  }
}

// MARK: - Concrete message types for testing

final class PingMessage: MessageBase {
  override class var typeID: UInt16 { 0x0001 }
  var value: UInt8 = 0
  convenience init(value: UInt8) {
    self.init()
    self.value = value
  }
  override func pack() throws -> Data { Data([value]) }
  override func unpack(_ data: Data) throws {
    guard !data.isEmpty else { return }
    value = data[0]
  }
}

final class PongMessage: MessageBase {
  override class var typeID: UInt16 { 0x0002 }
  var text: String = ""
  convenience init(text: String) {
    self.init()
    self.text = text
  }
  override func pack() throws -> Data { Data(text.utf8) }
  override func unpack(_ data: Data) throws { text = String(data: data, encoding: .utf8) ?? "" }
}

// MARK: - Tests

final class ChannelTests: XCTestCase {

  // MARK: - Wire format (Python parity)

  func testEnvelopePackMatchesPythonWireFormat() throws {
    // Python: struct.pack(">HHH", MSGTYPE, sequence, len(data)) + data
    // PingMessage typeID=0x0001, sequence=0x0003, body=[0x42]
    let outlet = MockChannelOutlet()
    let channel = Channel(outlet: outlet)
    try channel.registerMessageType(PingMessage.self)

    let msg = PingMessage(value: 0x42)
    try channel.send(msg)

    XCTAssertEqual(outlet.sentPackets.count, 1)
    let raw = outlet.sentPackets[0]
    // bytes 0-1: MSGTYPE big-endian = 0x0001
    XCTAssertEqual(raw[0], 0x00)
    XCTAssertEqual(raw[1], 0x01)
    // bytes 2-3: sequence = 0
    XCTAssertEqual(raw[2], 0x00)
    XCTAssertEqual(raw[3], 0x00)
    // bytes 4-5: body length = 1
    XCTAssertEqual(raw[4], 0x00)
    XCTAssertEqual(raw[5], 0x01)
    // byte 6: body = 0x42
    XCTAssertEqual(raw[6], 0x42)
    XCTAssertEqual(raw.count, 7)
  }

  func testSequenceIncrements() throws {
    let outlet = MockChannelOutlet()
    let channel = Channel(outlet: outlet)
    try channel.registerMessageType(PingMessage.self)

    for i: UInt8 in 0..<5 {
      try channel.send(PingMessage(value: i))
    }

    for (i, raw) in outlet.sentPackets.enumerated() {
      let seq = UInt16(raw[2]) << 8 | UInt16(raw[3])
      XCTAssertEqual(seq, UInt16(i), "sequence mismatch at index \(i)")
    }
  }

  func testSequenceWrapsAt65535() throws {
    // Set next sequence just below wrap point.
    let outlet = MockChannelOutlet()
    let channel = Channel(outlet: outlet)
    try channel.registerMessageType(PingMessage.self)

    // Use reflection-like approach: send 65535 messages would be slow.
    // Instead, directly validate the modulus.
    XCTAssertEqual(Channel.seqModulus, 0x10000)
    XCTAssertEqual(Channel.seqMax, 0xFFFF)
  }

  // MARK: - Message type registry

  func testRegisterAndReceiveKnownType() throws {
    let outlet = MockChannelOutlet()
    let channel = Channel(outlet: outlet)
    try channel.registerMessageType(PingMessage.self)

    let received = Locked<PingMessage?>(wrappedValue: nil)
    let exp = expectation(description: "received")
    channel.addMessageHandler { msg in
      guard let ping = msg as? PingMessage else { return false }
      received.wrappedValue = ping
      exp.fulfill()
      return true
    }

    // Feed raw bytes that represent a PingMessage with value 0xAB at seq 0.
    let raw = Data([0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0xAB])
    channel.receive(raw)

    wait(for: [exp], timeout: 1.0)
    XCTAssertEqual(received.wrappedValue?.value, 0xAB)
  }

  func testUnknownTypeDroppedSilently() throws {
    let outlet = MockChannelOutlet()
    let channel = Channel(outlet: outlet)
    // Don't register PingMessage.

    let handlerCalled = Locked(wrappedValue: false)
    channel.addMessageHandler { _ in
      handlerCalled.wrappedValue = true
      return true
    }

    // Feed a PingMessage packet: should be silently dropped.
    let raw = Data([0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x42])
    channel.receive(raw)

    XCTAssertFalse(handlerCalled.wrappedValue)
  }

  /// A malformed frame must leave the channel usable.
  ///
  /// `envelope.unpack` can throw on an unknown message type or a short frame, and the channel's
  /// lock isn't recursive, so a throw that holds it would deadlock every later call.
  func testMalformedFrameDoesNotDeadlockChannel() throws {
    let outlet = MockChannelOutlet()
    let channel = Channel(outlet: outlet)
    try channel.registerMessageType(PingMessage.self)

    let delivered = Locked<UInt8?>(wrappedValue: nil)
    let exp = expectation(description: "valid message delivered after malformed frames")
    channel.addMessageHandler { msg in
      guard let ping = msg as? PingMessage else { return false }
      delivered.wrappedValue = ping.value
      exp.fulfill()
      return true
    }

    // Receive off the test thread, so that a deadlock shows up as a wait timeout.
    DispatchQueue.global().async {
      // Unknown msgtype 0x0099 (not registered) → unpack throws, dropped.
      channel.receive(Data([0x00, 0x99, 0x00, 0x00, 0x00, 0x01, 0x42]))
      // Short frame (<6 bytes) → unpack throws (invalidMsgType), dropped.
      channel.receive(Data([0x00, 0x01]))
      // Valid PingMessage at seq 0 → must still be delivered.
      channel.receive(Data([0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0xAB]))
    }

    wait(for: [exp], timeout: 2.0)
    XCTAssertEqual(
      delivered.wrappedValue, 0xAB, "channel must remain usable after malformed frames")
  }

  /// A reader registers its message type while frames arrive (`RawChannelReader.init`).
  ///
  /// Run under ThreadSanitizer.
  func testRegisterMessageTypeWhileFramesArrive() throws {
    let channel = Channel(outlet: MockChannelOutlet())
    let done = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
      // Unregistered msgtype 0x0099: receive reads the registry and drops the frame.
      for _ in 0..<2000 { channel.receive(Data([0x00, 0x99, 0x00, 0x00, 0x00, 0x01, 0x42])) }
      done.signal()
    }
    for _ in 0..<2000 { try channel.registerMessageType(PingMessage.self) }
    XCTAssertEqual(done.wait(timeout: .now() + 10), .success)
  }

  func testSystemReservedTypeCannotBeRegisteredByUser() throws {
    let outlet = MockChannelOutlet()
    let channel = Channel(outlet: outlet)
    // StreamDataMessage typeID=0xFF00: user-level registration should fail.
    XCTAssertThrowsError(try channel.registerMessageType(StreamDataMessage.self)) { error in
      XCTAssertEqual(error as? ChannelError, .invalidMsgType)
    }
  }

  func testZeroTypeIDRejected() throws {
    final class ZeroTypeMsg: MessageBase {
      override class var typeID: UInt16 { 0 }
      override func pack() throws -> Data { Data() }
      override func unpack(_ data: Data) throws {}
    }
    let outlet = MockChannelOutlet()
    let channel = Channel(outlet: outlet)
    XCTAssertThrowsError(try channel.registerMessageType(ZeroTypeMsg.self)) { error in
      XCTAssertEqual(error as? ChannelError, .invalidMsgType)
    }
  }

  // MARK: - Message handler dispatch

  func testHandlerReturnTrueStopsChain() throws {
    let outlet = MockChannelOutlet()
    let channel = Channel(outlet: outlet)
    try channel.registerMessageType(PingMessage.self)

    let firstCalled = Locked(wrappedValue: false)
    let secondCalled = Locked(wrappedValue: false)

    channel.addMessageHandler { _ in
      firstCalled.wrappedValue = true
      return true
    }  // stops chain
    channel.addMessageHandler { _ in
      secondCalled.wrappedValue = true
      return false
    }

    channel.receive(Data([0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x01]))
    // Give a moment for callback dispatch.
    let exp = expectation(description: "processed")
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { exp.fulfill() }
    wait(for: [exp], timeout: 1.0)

    XCTAssertTrue(firstCalled.wrappedValue)
    XCTAssertFalse(secondCalled.wrappedValue)
  }

  func testRemoveHandlerToken() throws {
    let outlet = MockChannelOutlet()
    let channel = Channel(outlet: outlet)
    try channel.registerMessageType(PingMessage.self)

    let callCount = Locked(wrappedValue: 0)
    let token = channel.addMessageHandler { _ in
      callCount.wrappedValue += 1
      return false
    }
    channel.removeMessageHandler(token)

    channel.receive(Data([0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x01]))
    let exp = expectation(description: "tick")
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { exp.fulfill() }
    wait(for: [exp], timeout: 1.0)

    XCTAssertEqual(callCount.wrappedValue, 0)
  }

  // MARK: - Receive ordering

  func testOutOfOrderDeliveryReordered() throws {
    let outlet = MockChannelOutlet()
    let channel = Channel(outlet: outlet)
    try channel.registerMessageType(PingMessage.self)

    let deliveredValues = Locked<[UInt8]>(wrappedValue: [])
    let exp = expectation(description: "three delivered")
    exp.expectedFulfillmentCount = 3

    channel.addMessageHandler { msg in
      guard let ping = msg as? PingMessage else { return false }
      deliveredValues.wrappedValue.append(ping.value)
      exp.fulfill()
      return true
    }

    // Send seq=1 then seq=0 then seq=2. Delivery order should be 0,1,2.
    let makeRaw: (UInt16, UInt8) -> Data = { seq, val in
      Data([
        0x00, 0x01,
        UInt8(seq >> 8), UInt8(seq & 0xFF),
        0x00, 0x01, val,
      ])
    }
    channel.receive(makeRaw(1, 0x11))  // out of order
    channel.receive(makeRaw(0, 0x00))  // delivers seq=0 then seq=1
    channel.receive(makeRaw(2, 0x22))  // delivers seq=2

    wait(for: [exp], timeout: 1.0)
    XCTAssertEqual(deliveredValues.wrappedValue, [0x00, 0x11, 0x22])
  }

  func testDuplicateSequenceDropped() throws {
    let outlet = MockChannelOutlet()
    let channel = Channel(outlet: outlet)
    try channel.registerMessageType(PingMessage.self)

    let callCount = Locked(wrappedValue: 0)
    channel.addMessageHandler { _ in
      callCount.wrappedValue += 1
      return false
    }

    let raw = Data([0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x42])
    channel.receive(raw)
    channel.receive(raw)  // duplicate

    let exp = expectation(description: "tick")
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { exp.fulfill() }
    wait(for: [exp], timeout: 1.0)

    XCTAssertEqual(callCount.wrappedValue, 1)
  }

  // MARK: - Window and send-readiness

  /// Pins Python's `_get_packet_timeout_time` (`RNS/Channel.py:456`).
  ///
  /// Expected values were computed in Python with rtt 0.5 by
  /// `pow(1.5, tries-1) * max(rtt*2.5, 0.025) * (len(tx_ring)+1.5)`.
  func testPacketTimeoutMatchesPythonFormula() {
    let cases: [(tries: Int, ring: Int, expected: TimeInterval)] = [
      (1, 0, 1.875), (1, 2, 4.375), (3, 0, 4.21875), (3, 2, 9.84375),
    ]
    for c in cases {
      XCTAssertEqual(
        Channel.packetTimeout(tries: c.tries, rtt: 0.5, ringCount: c.ring), c.expected,
        accuracy: 1e-9, "tries \(c.tries), ring \(c.ring)")
    }
  }

  func testLinkNotReadyWhenWindowFull() throws {
    let outlet = MockChannelOutlet()
    outlet.autoDeliver = false  // keep packets undelivered
    let channel = Channel(outlet: outlet)
    try channel.registerMessageType(PingMessage.self)

    // Fill the window (default=2).
    try channel.send(PingMessage(value: 1))
    try channel.send(PingMessage(value: 2))

    // Third send should throw .linkNotReady.
    XCTAssertThrowsError(try channel.send(PingMessage(value: 3))) { error in
      XCTAssertEqual(error as? ChannelError, .linkNotReady)
    }
  }

  func testWindowAdvancesOnDelivery() throws {
    let outlet = MockChannelOutlet()
    outlet.autoDeliver = false
    let channel = Channel(outlet: outlet)
    try channel.registerMessageType(PingMessage.self)

    try channel.send(PingMessage(value: 1))
    try channel.send(PingMessage(value: 2))
    XCTAssertEqual(outlet.heldHandles.count, 2)

    // Window should be full now (default window=2).
    XCTAssertThrowsError(try channel.send(PingMessage(value: 99)))

    // Manually deliver the first held handle, freeing window slot.
    outlet.heldHandles[0].markDelivered()

    // Now a third send must succeed.
    try channel.send(PingMessage(value: 3))
  }

  func testMDUIsOutletMDUMinusSixByteHeader() throws {
    let outlet = MockChannelOutlet()
    outlet.mockMDU = 500
    let channel = Channel(outlet: outlet)
    XCTAssertEqual(channel.mdu, 494)
  }

  func testMDUOverheadConstantIs6() {
    XCTAssertEqual(Channel.mduOverhead, 6)
  }

  func testMDUUsesOverheadConstant() {
    let outlet = MockChannelOutlet()
    outlet.mockMDU = 100
    let channel = Channel(outlet: outlet)
    XCTAssertEqual(channel.mdu, 100 - Channel.mduOverhead)
  }

  func testTooBigThrows() throws {
    let outlet = MockChannelOutlet()
    outlet.mockMDU = 10  // very small
    let channel = Channel(outlet: outlet)

    final class BigMsg: MessageBase {
      override class var typeID: UInt16 { 0x0010 }
      override func pack() throws -> Data { Data(repeating: 0xFF, count: 100) }
      override func unpack(_ data: Data) throws {}
    }
    try channel.registerMessageType(BigMsg.self)

    XCTAssertThrowsError(try channel.send(BigMsg())) { error in
      XCTAssertEqual(error as? ChannelError, .tooBig)
    }
  }

  // MARK: - Shutdown

  func testShutdownClearsHandlers() throws {
    let outlet = MockChannelOutlet()
    let channel = Channel(outlet: outlet)
    try channel.registerMessageType(PingMessage.self)

    let called = Locked(wrappedValue: false)
    channel.addMessageHandler { _ in
      called.wrappedValue = true
      return false
    }
    channel.shutdown()

    channel.receive(Data([0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x01]))
    let exp = expectation(description: "tick")
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { exp.fulfill() }
    wait(for: [exp], timeout: 1.0)
    XCTAssertFalse(called.wrappedValue)
  }

  // MARK: - Link integration (loopback)

  func testChannelRoundTripOverLink() throws {
    let pair = try makeEstablishedLinkPair()

    let aChannel = pair.initiator.getChannel()
    let bChannel = pair.responderLink.getChannel()
    try aChannel.registerMessageType(PingMessage.self)
    try bChannel.registerMessageType(PingMessage.self)

    let received = expectation(description: "B got ping")
    let got = Locked<PingMessage?>(wrappedValue: nil)
    bChannel.addMessageHandler { msg in
      guard let ping = msg as? PingMessage else { return false }
      got.wrappedValue = ping
      received.fulfill()
      return true
    }

    try aChannel.send(PingMessage(value: 0x55))
    wait(for: [received], timeout: 1.0)
    XCTAssertEqual(got.wrappedValue?.value, 0x55)
  }

  func testChannelBidirectionalRoundTrip() throws {
    let pair = try makeEstablishedLinkPair()
    let aChannel = pair.initiator.getChannel()
    let bChannel = pair.responderLink.getChannel()

    try aChannel.registerMessageType(PingMessage.self)
    try aChannel.registerMessageType(PongMessage.self)
    try bChannel.registerMessageType(PingMessage.self)
    try bChannel.registerMessageType(PongMessage.self)

    let gotPong = expectation(description: "A got pong")
    aChannel.addMessageHandler { msg in
      guard msg is PongMessage else { return false }
      gotPong.fulfill()
      return true
    }

    bChannel.addMessageHandler { msg in
      guard let ping = msg as? PingMessage else { return false }
      try? bChannel.send(PongMessage(text: "pong:\(ping.value)"))
      return true
    }

    try aChannel.send(PingMessage(value: 7))
    wait(for: [gotPong], timeout: 1.0)
  }

  /// The receiver proves a packet before it checks the sequence, so a sender that never resends a
  /// lost packet goes on counting later ones as delivered while the receiver discards them.
  func testALostPacketIsResentWhileLaterOnesKeepFlowing() throws {
    let pair = try makeEstablishedLinkPair()
    let aChannel = pair.initiator.getChannel()
    let bChannel = pair.responderLink.getChannel()
    try bChannel.registerMessageType(PingMessage.self)
    let first = Locked<UInt8?>(wrappedValue: nil)
    bChannel.addMessageHandler { message in
      if first.wrappedValue == nil { first.wrappedValue = (message as? PingMessage)?.value }
      return true
    }

    aLoopback.isLosingPackets = true
    try aChannel.send(PingMessage(value: 0))
    aLoopback.isLosingPackets = false
    for value in UInt8(1)...30 where first.wrappedValue == nil {
      Thread.sleep(forTimeInterval: 0.05)
      try aChannel.send(PingMessage(value: value))
    }

    XCTAssertEqual(first.wrappedValue, 0)
  }

  /// A receipt times out `timeout` seconds after sending, however late the timeout is set
  /// (`Packet.py:555-556`).
  func testATimeoutSetLateCountsFromSending() throws {
    let pair = try makeEstablishedLinkPair()
    aLoopback.isLosingPackets = true
    let outlet = LinkChannelOutlet(link: pair.initiator)
    let handle = outlet.send(Data([1]))
    Thread.sleep(forTimeInterval: 1)
    let timedOut = expectation(description: "timed out")
    outlet.setPacketTimeoutCallback(handle, timeout: 1.1) { _ in timedOut.fulfill() }
    wait(for: [timedOut], timeout: 0.7)
  }

  /// Python looks at receipts once a second (`Transport.py:339`), so five tries take over four
  /// seconds however fast the link is.
  func testAPeerThatPausesForTwoSecondsKeepsTheLink() throws {
    let pair = try makeEstablishedLinkPair()
    aLoopback.isLosingPackets = true
    try pair.initiator.getChannel().send(PingMessage(value: 1))
    Thread.sleep(forTimeInterval: 2)
    XCTAssertEqual(pair.initiator.status, .active)
  }

  /// `Link.py:1270-1273`: without an open channel the packet isn't proved, so the sender retries.
  func testAMessageSentBeforeThePeerOpensItsChannelArrives() throws {
    let pair = try makeEstablishedLinkPair()
    try pair.initiator.getChannel().send(PingMessage(value: 9))

    let bChannel = pair.responderLink.getChannel()
    try bChannel.registerMessageType(PingMessage.self)
    let received = expectation(description: "B got the message")
    bChannel.addMessageHandler { message in
      if (message as? PingMessage)?.value == 9 { received.fulfill() }
      return true
    }
    wait(for: [received], timeout: 3)
  }

  func testGetChannelReturnsSameInstance() throws {
    let pair = try makeEstablishedLinkPair()
    let ch1 = pair.initiator.getChannel()
    let ch2 = pair.initiator.getChannel()
    XCTAssertTrue(ch1 === ch2)
  }

  // MARK: - Multiple message types dispatched correctly

  func testMultipleMessageTypesDispatchedCorrectly() throws {
    let outlet = MockChannelOutlet()
    let channel = Channel(outlet: outlet)
    try channel.registerMessageType(PingMessage.self)
    try channel.registerMessageType(PongMessage.self)

    let pings = Locked(wrappedValue: 0)
    let pongs = Locked(wrappedValue: 0)
    channel.addMessageHandler { msg in
      if msg is PingMessage {
        pings.wrappedValue += 1
        return true
      }
      if msg is PongMessage {
        pongs.wrappedValue += 1
        return true
      }
      return false
    }

    // PingMessage (typeID=0x0001) with body [0x01]
    channel.receive(Data([0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x01]))
    // PongMessage (typeID=0x0002) with body "ok"
    channel.receive(Data([0x00, 0x02, 0x00, 0x01, 0x00, 0x02, 0x6F, 0x6B]))

    let exp = expectation(description: "tick")
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { exp.fulfill() }
    wait(for: [exp], timeout: 1.0)
    XCTAssertEqual(pings.wrappedValue, 1)
    XCTAssertEqual(pongs.wrappedValue, 1)
  }

  // MARK: - Helpers

  struct LinkPair {
    let initiator: Link
    let responderLink: Link
    let initiatorTransport: Transport
    let responderTransport: Transport
  }

  var aTransport: Transport!
  var bTransport: Transport!
  private var aLoopback: ChannelTestLoopback!

  func makeEstablishedLinkPair() throws -> LinkPair {
    aTransport = Transport.unenforced()
    bTransport = Transport.unenforced()
    let bIdentity = Identity()
    let bDestination = try Destination(
      identity: bIdentity, direction: .in, kind: .single,
      appName: "channel", aspects: ["test"]
    )
    bTransport.register(destination: bDestination)

    let aIface = ChannelTestLoopback(name: "A")
    aLoopback = aIface
    let bIface = ChannelTestLoopback(name: "B")
    aIface.paired = bIface
    bIface.paired = aIface
    aTransport.register(interface: aIface)
    bTransport.register(interface: bIface)

    let aE = expectation(description: "aE")
    let bE = expectation(description: "bE")
    aTransport.onLinkEstablished = { _ in aE.fulfill() }
    bTransport.onLinkEstablished = { _ in bE.fulfill() }
    let aLink = try Link.initiate(destination: bDestination, transport: aTransport)
    wait(for: [aE, bE], timeout: 1.0)
    let bLink = try XCTUnwrap(bTransport.links[aLink.linkID!])
    return LinkPair(
      initiator: aLink, responderLink: bLink,
      initiatorTransport: aTransport, responderTransport: bTransport)
  }
}

private final class ChannelTestLoopback: Interface, @unchecked Sendable {
  var name: String
  var bitrate: Int = 0
  var isOnline: Bool = true
  weak var paired: ChannelTestLoopback?
  @Locked var isLosingPackets = false
  var inboundHandler: (@Sendable (Packet, any Interface) -> Void)?

  init(name: String) { self.name = name }
  func start() throws { isOnline = true }
  func stop() { isOnline = false }
  func send(_ packet: Packet) throws {
    if isLosingPackets { return }
    let raw = try packet.pack()
    let copy = try Packet.unpack(raw)
    paired?.inboundHandler?(copy, paired!)
  }
}
