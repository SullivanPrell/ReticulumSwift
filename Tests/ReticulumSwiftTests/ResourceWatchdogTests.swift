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

/// The per-state watchdog timing of `Resource.__watchdog_job` (`Resource.py:577-687`) and the
/// receiver's window adaptation in `receive_part` (`Resource.py:846-945`).
///
/// Each transfer under test reads a ``FakeClock``; its real watchdog is stopped and each test
/// drives one loop iteration at a time through `watchdogStep()`, which returns Python's
/// `sleep_time` (negative once a deadline has passed and the iteration acted).
final class ResourceWatchdogTests: XCTestCase {

  typealias Loopback = ResourceProofCacheTests.LoopbackInterface

  final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSinceReferenceDate: 0)
    var now: Date {
      lock.lock()
      defer { lock.unlock() }
      return current
    }
    func advance(_ seconds: TimeInterval) {
      lock.lock()
      current += seconds
      lock.unlock()
    }
  }

  private var transports: [Transport] = []

  override func tearDown() {
    transports.removeAll()
    super.tearDown()
  }

  private func establishLink() throws -> (aLink: Link, bLink: Link, aI: Loopback, bI: Loopback) {
    let aT = Transport.unenforced()
    let bT = Transport.unenforced()
    transports = [aT, bT]
    aT.transportEnabled = false
    bT.transportEnabled = false
    let bId = Identity()
    let bDest = try Destination(
      identity: bId, direction: .in, kind: .single, appName: "test", aspects: ["watchdog"])
    bT.ownerIdentity = bId
    bT.register(destination: bDest)
    let aI = Loopback(name: "A")
    let bI = Loopback(name: "B")
    aI.paired = bI
    bI.paired = aI
    aT.register(interface: aI)
    bT.register(interface: bI)
    let aE = expectation(description: "a")
    let bE = expectation(description: "b")
    aT.onLinkEstablished = { _ in aE.fulfill() }
    bT.onLinkEstablished = { _ in bE.fulfill() }
    let aLink = try Link.initiate(destination: bDest, transport: aT)
    wait(for: [aE, bE], timeout: 2.0)
    let bLink = try XCTUnwrap(bT.links[aLink.linkID!])
    return (aLink, bLink, aI, bI)
  }

  private static func random(_ count: Int) -> Data {
    Data((0..<count).map { _ in UInt8.random(in: 0...255) })
  }

  private static func count(_ packets: [Packet], _ context: Packet.Context) -> Int {
    packets.filter { $0.context == context }.count
  }

  private func step(_ rt: ResourceTransfer) throws -> TimeInterval {
    try XCTUnwrap(rt.watchdogStep())
  }

  // MARK: - ADVERTISED

  /// `adv_sent + timeout + PROCESSING_GRACE`, `timeout = link.rtt * traffic_timeout_factor`
  /// (`Resource.py:386-387`, `:590`); `MAX_ADV_RETRIES` resends, then cancel (`:592-605`).
  func testAdvertisementIsRetriedAtRttTimesTrafficFactorPlusProcessingGrace() throws {
    let env = try establishLink()
    env.aI.drops = { $0.context == .resourceAdvertisement }
    env.aLink.testSetRtt(0.5)
    let clock = FakeClock()
    let sender = ResourceTransfer(link: env.aLink)
    sender.clock = { clock.now }
    try sender.send(payload: Data(repeating: 0x41, count: 100))
    sender.stopWatchdog()

    XCTAssertEqual(sender.timeout, 3.0, accuracy: 1e-9)
    let deadline = 0.5 * 6 + 1.0
    clock.advance(deadline - 0.01)
    XCTAssertEqual(try step(sender), 0.01, accuracy: 1e-6)
    XCTAssertEqual(Self.count(env.aI.dropped, .resourceAdvertisement), 1)

    clock.advance(0.02)
    XCTAssertLessThan(try step(sender), 0)
    XCTAssertEqual(Self.count(env.aI.dropped, .resourceAdvertisement), 2, "retried")
    XCTAssertEqual(sender.status, .advertised)
    XCTAssertEqual(try step(sender), deadline, accuracy: 1e-6, "the retry restarts adv_sent")

    for _ in 0..<3 {
      clock.advance(deadline + 0.01)
      _ = try step(sender)
    }
    XCTAssertEqual(Self.count(env.aI.dropped, .resourceAdvertisement), 5, "MAX_ADV_RETRIES = 4")
    XCTAssertEqual(sender.status, .advertised)

    clock.advance(deadline + 0.01)
    _ = try step(sender)
    guard case .failed = sender.status else {
      return XCTFail("cancelled once the retries run out, got \(sender.status)")
    }
  }

  /// A request too large for a packet goes as a Resource given the request's timeout,
  /// `rtt * traffic_timeout_factor + RESPONSE_MAX_GRACE_TIME * 1.125` unless the caller set one
  /// (`Link.py:577-578`, `:593`), which replaces `rtt * traffic_timeout_factor` (`Resource.py:386`).
  func testARequestSentAsAResourceWaitsTheRequestTimeoutForItsAdvertisement() throws {
    for (requested, expected) in [(nil, 0.5 * 6 + 10 * 1.125), (40, 40)] as [(TimeInterval?, _)] {
      let env = try establishLink()
      env.aI.drops = { $0.context == .resourceAdvertisement }
      env.aLink.testSetRtt(0.5)
      let body = Data(repeating: 0x42, count: env.aLink.mdu * 2)

      _ = try env.aLink.request(path: "/big", data: body, timeout: requested)

      let resource = try XCTUnwrap(env.aLink.outgoingResources.first)
      resource.stopWatchdog()
      XCTAssertEqual(resource.timeout, expected)
    }
  }

  /// Python's watchdog loop exits on a stale job id and never touches a newer loop
  /// (`Resource.py:582-584`); a stale timer here must not cancel the one installed after it.
  func testAStaleWatchdogTickLeavesTheCurrentTimerRunning() throws {
    let env = try establishLink()
    env.aI.drops = { $0.context == .resourceAdvertisement }
    let sender = ResourceTransfer(link: env.aLink)
    try sender.send(payload: Data(repeating: 0x41, count: 100))
    let stale = DispatchSource.makeTimerSource()
    stale.resume()  // a source freed while still inactive traps

    sender.stopWatchdog(only: stale)

    XCTAssertNotNil(sender.watchdogTimer)
    XCTAssertTrue(stale.isCancelled)
    sender.stopWatchdog()
  }

  // MARK: - TRANSFERRING, receiver

  /// A receiver retries at the part timeout and shrinks its window.
  ///
  /// Before any part arrives `req_resp_rtt_rate` is 0, so the wait is
  /// `last_activity + PART_TIMEOUT_FACTOR * (3*sdu)/eifr + RETRY_GRACE_TIME + extra_wait`
  /// with `eifr = establishment_cost*8 / link.rtt` (`Resource.py:566-575`, `:612-623`).
  /// A timeout shrinks the window and requests again (`:628-643`).
  func testReceiverRetriesAtThePartTimeoutAndShrinksItsWindow() throws {
    let env = try establishLink()
    env.bI.drops = { $0.context == .resource }
    env.aLink.testSetRtt(0.1)
    let clock = FakeClock()
    let receiver = ResourceTransfer(link: env.aLink)
    receiver.clock = { clock.now }
    receiver.bindAsReceiver()
    let sender = ResourceTransfer(link: env.bLink)
    try sender.send(payload: Self.random(3000))
    receiver.stopWatchdog()
    XCTAssertEqual(receiver.status, .transferring)
    XCTAssertEqual(Self.count(env.aI.sent, .resourceRequest), 1)

    let sdu = Double(Resource.segmentSize(for: env.aLink))
    let eifr = Double(env.aLink.establishmentCost) * 8 / 0.1
    let wait = 4 * (3 * sdu) / eifr + 0.25
    clock.advance(wait - 0.001)
    XCTAssertEqual(try step(receiver), 0.001, accuracy: 1e-6)
    XCTAssertEqual(Self.count(env.aI.sent, .resourceRequest), 1)

    clock.advance(0.002)
    XCTAssertLessThan(try step(receiver), 0)
    XCTAssertEqual(Self.count(env.aI.sent, .resourceRequest), 2, "requested again")
    XCTAssertEqual(receiver.window, 3)
    XCTAssertEqual(receiver.windowMax, 8, "10 - 1, then - 1 more past the flexibility")
    XCTAssertEqual(receiver.retriesLeft, 15)

    // One retry used adds PER_RETRY_DELAY.
    clock.advance(wait + 0.5 - 0.001)
    XCTAssertGreaterThan(try step(receiver), 0)
    clock.advance(0.002)
    XCTAssertLessThan(try step(receiver), 0)
    XCTAssertEqual(Self.count(env.aI.sent, .resourceRequest), 3)
    XCTAssertEqual(receiver.window, 2)
    XCTAssertEqual(receiver.windowMax, 6)
    sender.cancel()
  }

  /// After the first part the wait is the outstanding parts' time in flight, not three SDUs:
  /// `part_timeout_factor * outstanding*sdu*8/eifr + hmu_wait`, with the factor down to
  /// `PART_TIMEOUT_FACTOR_AFTER_RTT` (`Resource.py:612-623`, `:854-861`).
  func testReceiverWaitsForTheOutstandingPartsOnceOneHasArrived() throws {
    let env = try establishLink()
    env.aLink.testSetRtt(0.1)
    let clock = FakeClock()
    let lock = NSLock()
    var partsSent = 0
    env.bI.drops = { packet in
      guard packet.context == .resource else { return false }
      lock.lock()
      defer { lock.unlock() }
      partsSent += 1
      if partsSent == 1 { clock.advance(0.05) }
      return partsSent > 1
    }
    let receiver = ResourceTransfer(link: env.aLink)
    receiver.clock = { clock.now }
    receiver.bindAsReceiver()
    let sender = ResourceTransfer(link: env.bLink)
    try sender.send(payload: Self.random(8 * Resource.segmentSize(for: env.bLink)))
    XCTAssertTrue(waitUntil { lock.withLock { partsSent } == 4 })
    receiver.stopWatchdog()
    XCTAssertGreaterThan(receiver.reqRespRttRate, 0)
    XCTAssertEqual(receiver.partTimeoutFactor, 2)

    let sleep = try step(receiver)
    let sdu = Double(Resource.segmentSize(for: env.aLink))
    let eifr = try XCTUnwrap(receiver.eifr)
    XCTAssertEqual(sleep, 2 * (3 * sdu * 8) / eifr + 0.25, accuracy: 1e-6)
    sender.cancel()
  }

  /// A retry while an HMU is outstanding asks for it again: the watchdog clears
  /// `waiting_for_hmu` before `request_next` (`Resource.py:642`).
  func testReceiverReRequestsAMissingHashmapUpdate() throws {
    let env = try establishLink()
    env.bI.drops = { $0.context == .resourceHashmapUpdate }
    let clock = FakeClock()
    let receiver = ResourceTransfer(link: env.aLink)
    receiver.clock = { clock.now }
    receiver.bindAsReceiver()
    let sender = ResourceTransfer(link: env.bLink)
    // More parts than one advertisement's hashmap carries.
    let parts = ResourceAdvertisement.hashmapMaxLength + 5
    try sender.send(payload: Self.random(parts * Resource.segmentSize(for: env.bLink)))
    XCTAssertTrue(waitUntil { Self.count(env.bI.dropped, .resourceHashmapUpdate) == 1 })
    receiver.stopWatchdog()
    let requests = Self.count(env.aI.sent, .resourceRequest)

    clock.advance(60)
    XCTAssertLessThan(try step(receiver), 0)
    XCTAssertEqual(Self.count(env.aI.sent, .resourceRequest), requests + 1)
    sender.cancel()
  }

  /// An awaited HMU restores the retries before its hashes are read (`Resource.py:491-495`).
  ///
  /// The HMU also restarts the activity clock, but the request it triggers writes the same
  /// instant (`ResourceTransfer.sendRequest`), so that half is not pinned on its own.
  func testAHashmapUpdateRestoresTheRetriesAndTheActivityClock() throws {
    let env = try establishLink()
    env.bI.drops = { $0.context == .resourceHashmapUpdate }
    let clock = FakeClock()
    let receiver = ResourceTransfer(link: env.aLink)
    receiver.clock = { clock.now }
    receiver.bindAsReceiver()
    let sender = ResourceTransfer(link: env.bLink)
    let parts = ResourceAdvertisement.hashmapMaxLength + 5
    try sender.send(payload: Self.random(parts * Resource.segmentSize(for: env.bLink)))
    XCTAssertTrue(waitUntil { Self.count(env.bI.dropped, .resourceHashmapUpdate) == 1 })
    receiver.stopWatchdog()

    // The retry's HMU arrives; the parts it then asks for are lost, so only the HMU resets.
    env.bI.drops = { $0.context == .resource }
    clock.advance(60)
    XCTAssertLessThan(try step(receiver), 0)
    XCTAssertTrue(waitUntil { Self.count(env.bI.sent, .resourceHashmapUpdate) == 1 })
    XCTAssertEqual(receiver.retriesLeft, receiver.maxRetries)
    XCTAssertEqual(receiver.lastActivity, clock.now)
    sender.cancel()
  }

  /// A retry asks only for the missing parts in `parts[cch+1 : cch+1+window]`, the range
  /// `receive_part` accepts (`Resource.py:966-979`, `:883`).
  func testARetryRequestsOnlyTheMissingPartsInsideTheWindow() throws {
    let env = try establishLink()
    let lock = NSLock()
    var partsSent = 0
    // Lose the second part of the first round, and every part after it.
    env.bI.drops = { packet in
      guard packet.context == .resource else { return false }
      lock.lock()
      defer { lock.unlock() }
      partsSent += 1
      return partsSent == 2 || partsSent > 4
    }
    let clock = FakeClock()
    let receiver = ResourceTransfer(link: env.aLink)
    receiver.clock = { clock.now }
    receiver.bindAsReceiver()
    let sender = ResourceTransfer(link: env.bLink)
    try sender.send(payload: Self.random(12 * Resource.segmentSize(for: env.bLink)))
    XCTAssertTrue(
      waitUntil {
        Self.count(env.aI.sent, .resourceRequest) == 1 && lock.withLock { partsSent } == 4
      })
    receiver.stopWatchdog()
    XCTAssertEqual(receiver.window, 4)

    clock.advance(60)
    XCTAssertLessThan(try step(receiver), 0)
    XCTAssertEqual(receiver.window, 3)
    // parts[1:4] holds one missing part; parts 4 and 5 lie outside it.
    XCTAssertTrue(waitUntil { lock.withLock { partsSent } >= 5 })
    usleep(100_000)
    XCTAssertEqual(lock.withLock { partsSent }, 5)
    sender.cancel()
  }

  /// A fast link raises the window ceiling to `WINDOW_MAX_FAST`.
  ///
  /// The first part sets the receiver's `rtt` to the link's and drops
  /// `part_timeout_factor` to `PART_TIMEOUT_FACTOR_AFTER_RTT` (`Resource.py:854-861`).
  /// On a fast link `fast_rate_rounds` reaches `FAST_RATE_THRESHOLD` and `window_max` rises
  /// to `WINDOW_MAX_FAST` (`:871-875`, `:930-934`), so the window grows past 10.
  func testAFastLinkRaisesTheWindowCeilingToWindowMaxFast() throws {
    let env = try establishLink()
    // A clock that moves only with the parts, so no stall on a busy host times a round out.
    let clock = FakeClock()
    env.bI.drops = { packet in
      if packet.context == .resource { clock.advance(0.001) }
      return false
    }
    let receiver = ResourceTransfer(link: env.aLink)
    receiver.clock = { clock.now }
    receiver.bindAsReceiver()
    let done = expectation(description: "received")
    receiver.onComplete = { _ in done.fulfill() }
    let sender = ResourceTransfer(link: env.bLink)
    try sender.send(payload: Self.random(200 * Resource.segmentSize(for: env.bLink)))
    wait(for: [done], timeout: 20)

    XCTAssertEqual(receiver.partTimeoutFactor, 2)
    XCTAssertNotNil(receiver.rtt)
    XCTAssertEqual(receiver.fastRateRounds, 4)
    XCTAssertEqual(receiver.windowMax, 75)
    let window = try XCTUnwrap(env.aLink.getLastResourceWindow(), "Link.py:1349")
    XCTAssertGreaterThan(window, 10)
    XCTAssertEqual(env.aLink.getLastResourceEifr(), receiver.eifr)
    // Each step past WINDOW_FLEXIBILITY raises window_min with the window (`Resource.py:916-918`).
    XCTAssertEqual(receiver.windowMin, receiver.window - ResourceTransfer.windowFlexibility + 1)

    // The next resource on the link starts from that window (`Resource.py:216-221`).
    env.bI.drops = { $0.context == .resource }
    let next = ResourceTransfer(link: env.aLink)
    next.bindAsReceiver()
    try ResourceTransfer(link: env.bLink).send(payload: Self.random(3000))
    XCTAssertEqual(next.window, window)
    // Its rate before a round completes is the last one's (`Resource.py:222-225`, `:570-571`).
    next.stopWatchdog()
    _ = try step(next)
    XCTAssertEqual(next.eifr, env.aLink.getLastResourceEifr())
    next.cancel()
  }

  /// Below `RATE_VERY_SLOW` for `VERY_SLOW_RATE_THRESHOLD` rounds, with no fast round,
  /// `window_max` falls to `WINDOW_MAX_VERY_SLOW` (`Resource.py:936-940`).
  func testAVerySlowLinkLowersTheWindowCeilingToWindowMaxVerySlow() throws {
    let env = try establishLink()
    // Keeps the pre-first-part wait (`3*sdu/eifr`) well past a part's 10 s.
    env.aLink.testSetRtt(20)
    let clock = FakeClock()
    env.bI.drops = { packet in
      if packet.context == .resource { clock.advance(10) }  // 464 B per 10 s
      return false
    }
    let receiver = ResourceTransfer(link: env.aLink)
    receiver.clock = { clock.now }
    receiver.bindAsReceiver()
    let done = expectation(description: "received")
    receiver.onComplete = { _ in done.fulfill() }
    let sender = ResourceTransfer(link: env.bLink)
    try sender.send(payload: Self.random(20 * Resource.segmentSize(for: env.bLink)))
    wait(for: [done], timeout: 20)

    XCTAssertEqual(receiver.fastRateRounds, 0)
    XCTAssertEqual(receiver.verySlowRateRounds, 2)
    XCTAssertEqual(receiver.windowMax, 4)
  }

  // MARK: - TRANSFERRING, sender

  /// A sender never requests parts.
  ///
  /// It cancels after
  /// `rtt*timeout_factor*max_retries + SENDER_GRACE_TIME + sum((r+1)*PER_RETRY_DELAY)`
  /// without a request (`Resource.py:646-653`), its `rtt` taken from the first request
  /// (`:1011-1013`).
  func testASenderWaitsMaxWaitForRequestsThenCancels() throws {
    let env = try establishLink()
    let clock = FakeClock()
    env.aI.drops = { $0.context == .resource }
    let requests = NSLock()
    var seen = 0
    env.bI.drops = { packet in
      guard packet.context == .resourceRequest else { return false }
      requests.lock()
      defer { requests.unlock() }
      seen += 1
      clock.advance(0.2)
      return seen > 1
    }
    let receiver = ResourceTransfer(link: env.bLink)
    receiver.bindAsReceiver()
    let sender = ResourceTransfer(link: env.aLink)
    sender.clock = { clock.now }
    try sender.send(payload: Self.random(10 * Resource.segmentSize(for: env.aLink)))
    receiver.stopWatchdog()
    sender.stopWatchdog()
    XCTAssertEqual(sender.status, .transferring)
    XCTAssertEqual(try XCTUnwrap(sender.rtt), 0.2, accuracy: 1e-9)

    let maxWait = 0.2 * 6 * 16 + 10 + 68
    let elapsed = clock.now.timeIntervalSince(sender.lastActivity)
    clock.advance(31 - elapsed)
    _ = try step(sender)
    clock.advance(maxWait - 31 - 0.01)
    XCTAssertEqual(try step(sender), 0.01, accuracy: 1e-6)
    XCTAssertEqual(sender.status, .transferring)
    XCTAssertEqual(Self.count(env.aI.sent, .resourceRequest), 0, "a sender sends no RESOURCE_REQ")

    clock.advance(0.02)
    XCTAssertLessThan(try step(sender), 0)
    guard case .failed = sender.status else {
      // Not `rejected`: the receiver's RCL answering the ICL must not overwrite it.
      return XCTFail("cancelled after max_wait, got \(sender.status)")
    }
  }

  // MARK: - AWAITING_PROOF

  /// `last_part_sent + rtt*PROOF_TIMEOUT_FACTOR + sender_grace_time`, three cache requests
  /// (`retries_left = 3`, `Resource.py:1104-1106`), then cancel (`:655-675`).
  func testASenderAwaitingProofQueriesTheCacheThreeTimesThenCancels() throws {
    let env = try establishLink()
    let clock = FakeClock()
    env.bI.drops = { packet in
      if packet.context == .resourceRequest { clock.advance(0.2) }
      return packet.packetType == .proof && packet.context == .resourceProof
    }
    let receiver = ResourceTransfer(link: env.bLink)
    receiver.bindAsReceiver()
    let sender = ResourceTransfer(link: env.aLink)
    sender.clock = { clock.now }
    try sender.send(payload: Data(repeating: 0x42, count: 100))
    sender.stopWatchdog()
    XCTAssertEqual(sender.status, .awaitingProof)
    XCTAssertEqual(sender.retriesLeft, 3)

    let wait = 0.2 * 3 + 10
    clock.advance(wait - 0.01)
    XCTAssertEqual(try step(sender), 0.01, accuracy: 1e-6)
    XCTAssertEqual(sender.timeoutFactor, 3)
    XCTAssertEqual(Self.count(env.aI.sent, .cacheRequest), 0)

    for sent in 1...3 {
      clock.advance(wait + 0.01)
      XCTAssertLessThan(try step(sender), 0)
      XCTAssertEqual(Self.count(env.aI.sent, .cacheRequest), sent)
      XCTAssertEqual(sender.status, .awaitingProof)
      XCTAssertEqual(try step(sender), wait, accuracy: 1e-6, "the retry restarts last_part_sent")
    }
    clock.advance(wait + 0.01)
    _ = try step(sender)
    guard case .failed = sender.status else {
      return XCTFail("cancelled once the retries run out, got \(sender.status)")
    }
  }

  /// A sender restarts its activity clock only after it sends a part or an HMU
  /// (`Resource.py:1054-1055`, `:1093`), so a request matching no part leaves it alone.
  func testARequestMatchingNoPartLeavesTheSendersActivityClock() throws {
    let env = try establishLink()
    env.aI.drops = { $0.context == .resourceAdvertisement }
    let clock = FakeClock()
    let sender = ResourceTransfer(link: env.aLink)
    sender.clock = { clock.now }
    try sender.send(payload: Data(repeating: 0x41, count: 100))
    sender.stopWatchdog()
    let before = sender.lastActivity

    clock.advance(5)
    sender.handleRequest(
      Data([ResourceTransfer.hashmapIsNotExhausted]) + sender.hash + Data([1, 2, 3, 4]))
    XCTAssertEqual(sender.status, .transferring)
    XCTAssertEqual(sender.lastActivity, before)
  }

  private func waitUntil(timeout: TimeInterval = 3, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if condition() { return true }
      RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    return condition()
  }
}
