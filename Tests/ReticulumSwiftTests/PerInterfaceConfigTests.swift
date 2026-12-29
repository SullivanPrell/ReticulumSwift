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

/// A configured per-interface attribute must take effect.
///
/// Every assertion starts from a config string and ends at the interface that the config path
/// produced. No test sets an attribute directly, because that would skip the parser.
final class PerInterfaceConfigTests: XCTestCase {

  private var tmpDirs: [URL] = []

  override func tearDown() {
    for dir in tmpDirs { try? FileManager.default.removeItem(at: dir) }
    tmpDirs = []
    super.tearDown()
  }

  /// One interface synthesised from a config block, through the real path.
  private func synthesise(_ body: String) throws -> any Interface {
    let tmp = FileManager.default.temporaryDirectory
      .appendingPathComponent("per-iface-\(UUID().uuidString)")
    tmpDirs.append(tmp)
    let reticulum = Reticulum(
      configuration: .init(
        storagePath: tmp.appendingPathComponent("storage")))
    try reticulum.synthesizeInterfaces(
      from: ReticulumConfig.parse(
        """
        [interfaces]
          [[Configured Interface]]
            type = UDPInterface
            interface_enabled = True
        \(body)
        """))
    return try XCTUnwrap(
      reticulum.transport.interfaces.first,
      "no interface synthesised from the config")
  }

  // MARK: - Mode

  /// `Reticulum.py:737-769` accepts every alias.
  func testInterfaceModeIsHonoured() throws {
    for (configured, expected): (String, InterfaceMode) in [
      ("full", .full),
      ("access_point", .accessPoint), ("accesspoint", .accessPoint), ("ap", .accessPoint),
      ("pointtopoint", .pointToPoint), ("ptp", .pointToPoint),
      ("roaming", .roaming),
      ("boundary", .boundary),
      ("gateway", .gateway), ("gw", .gateway),
      ("internal", .internal),
    ] {
      let iface = try synthesise("    interface_mode = \(configured)")
      XCTAssertEqual(
        iface.mode, expected,
        """
        interface_mode = \(configured) did not take effect — the interface \
        reports \(iface.mode). Transport's announce and propagation rules \
        branch on mode, so the whole block is inert.
        """)
    }
  }

  /// Python accepts `mode` as well as `interface_mode` (`Reticulum.py:753-768`).
  func testModeAliasIsHonoured() throws {
    XCTAssertEqual(try synthesise("    mode = gateway").mode, .gateway)
  }

  /// Case-insensitive: Python lowercases the value before comparing (`Reticulum.py:737`).
  func testModeIsCaseInsensitive() throws {
    XCTAssertEqual(try synthesise("    interface_mode = Access_Point").mode, .accessPoint)
  }

  /// An unrecognized value leaves the default in place rather than throwing.
  ///
  /// Python's if/elif chain falls through with `interface_mode` still `MODE_FULL`.
  func testUnrecognisedModeLeavesTheDefault() throws {
    XCTAssertEqual(try synthesise("    interface_mode = nonsense").mode, .full)
  }

  // MARK: - Announce rate control

  func testAnnounceRateValuesAreHonoured() throws {
    let iface = try synthesise(
      """
          announce_rate_target = 3600
          announce_rate_grace = 3
          announce_rate_penalty = 7200
      """)
    XCTAssertEqual(iface.announceRateTarget, 3600)
    XCTAssertEqual(iface.announceRateGrace, 3)
    XCTAssertEqual(iface.announceRatePenalty, 7200)
  }

  /// `announce_rate_target` must be `> 0` to be accepted; grace and penalty `>= 0`
  /// (`Reticulum.py:820-829`).
  func testOutOfRangeAnnounceRateValuesAreIgnored() throws {
    let iface = try synthesise(
      """
          announce_rate_target = 0
          announce_rate_grace = -1
          announce_rate_penalty = -5
      """)
    XCTAssertNil(iface.announceRateTarget, "a target of 0 is rejected, leaving rate control off")
    XCTAssertEqual(iface.announceRateGrace, 0)
    XCTAssertEqual(iface.announceRatePenalty, 0)
  }

  /// A target with no grace or penalty gets both defaulted to 0 (`Reticulum.py:831-832`), so a
  /// config that sets only the target is complete rather than half-configured.
  func testATargetAloneDefaultsGraceAndPenaltyToZero() throws {
    let iface = try synthesise("    announce_rate_target = 1800")
    XCTAssertEqual(iface.announceRateTarget, 1800)
    XCTAssertEqual(iface.announceRateGrace, 0)
    XCTAssertEqual(iface.announceRatePenalty, 0)
  }

  // MARK: - Announce cap

  /// The config value is a percentage in `(0, 100]` and is divided by 100
  /// (`Reticulum.py:834-837`).
  func testAnnounceCapIsReadAsAPercentage() throws {
    XCTAssertEqual(try synthesise("    announce_cap = 5").announceCap, 0.05, accuracy: 1e-9)
  }

  func testOutOfRangeAnnounceCapIsIgnored() throws {
    let expected = Double(Reticulum.announceCap) / 100.0
    XCTAssertEqual(try synthesise("    announce_cap = 0").announceCap, expected, accuracy: 1e-9)
    XCTAssertEqual(try synthesise("    announce_cap = 101").announceCap, expected, accuracy: 1e-9)
  }

  // MARK: - Bitrate

  /// A configured bitrate replaces the class guess, if it's at least `MINIMUM_BITRATE`
  /// (`Reticulum.py:815-816`).
  ///
  /// It matters beyond reporting: announce capacity and resource
  /// timings are derived from it.
  func testConfiguredBitrateIsHonoured() throws {
    XCTAssertEqual(try synthesise("    bitrate = 4242000").bitrate, 4_242_000)
  }

  func testBitrateBelowTheMinimumIsIgnored() throws {
    let iface = try synthesise("    bitrate = 1")
    XCTAssertNotEqual(
      iface.bitrate, 1,
      "below MINIMUM_BITRATE (\(Reticulum.minimumBitrate)), Python leaves the "
        + "class guess in place")
  }

  // MARK: - Ingress / egress control

  func testIngressControlCanBeDisabled() throws {
    XCTAssertFalse(try synthesise("    ingress_control = False").ingressControl)
    XCTAssertTrue(try synthesise("    ingress_control = True").ingressControl)
    XCTAssertTrue(
      try synthesise("    listen_port = 4970").ingressControl,
      "Python's default is True (Reticulum.py:789)")
  }

  func testEgressControlAndFrequencyAreHonoured() throws {
    let iface = try synthesise(
      """
          egress_control = True
          ec_pr_freq = 9.5
      """)
    XCTAssertTrue(iface.egressControl)
    XCTAssertEqual(iface.ecPrFreq, 9.5, accuracy: 1e-9)
  }

  /// Each of the nine `ic_*` tunables Python reads per interface (`Reticulum.py:791-813`).
  func testEveryIngressControlTunableIsHonoured() throws {
    let iface = try synthesise(
      """
          ic_max_held_announces = 42
          ic_burst_hold = 11.5
          ic_burst_freq_new = 1.25
          ic_burst_freq = 2.5
          ic_pr_burst_freq_new = 3.75
          ic_pr_burst_freq = 4.25
          ic_new_time = 60.5
          ic_burst_penalty = 90.25
          ic_held_release_interval = 7.75
      """)
    XCTAssertEqual(iface.interfaceState.icMaxHeldAnnounces, 42)
    XCTAssertEqual(iface.interfaceState.icBurstHold, 11.5, accuracy: 1e-9)
    XCTAssertEqual(iface.interfaceState.icBurstFreqNew, 1.25, accuracy: 1e-9)
    XCTAssertEqual(iface.interfaceState.icBurstFreq, 2.5, accuracy: 1e-9)
    XCTAssertEqual(iface.interfaceState.icPrBurstFreqNew, 3.75, accuracy: 1e-9)
    XCTAssertEqual(iface.interfaceState.icPrBurstFreq, 4.25, accuracy: 1e-9)
    XCTAssertEqual(iface.interfaceState.icNewTime, 60.5, accuracy: 1e-9)
    XCTAssertEqual(iface.interfaceState.icBurstPenalty, 90.25, accuracy: 1e-9)
    XCTAssertEqual(iface.interfaceState.icHeldReleaseInterval, 7.75, accuracy: 1e-9)
  }

  /// Two interfaces in one config with different `ic_*` values must not affect each other.
  func testTwoInterfacesInOneConfigKeepTheirOwnValues() throws {
    let tmp = FileManager.default.temporaryDirectory
      .appendingPathComponent("per-iface-pair-\(UUID().uuidString)")
    tmpDirs.append(tmp)
    let reticulum = Reticulum(
      configuration: .init(
        storagePath: tmp.appendingPathComponent("storage")))
    try reticulum.synthesizeInterfaces(
      from: ReticulumConfig.parse(
        """
        [interfaces]
          [[Strict]]
            type = UDPInterface
            interface_enabled = True
            interface_mode = access_point
            ingress_control = True
            ic_burst_freq = 1.5
            announce_cap = 2
          [[Loose]]
            type = UDPInterface
            interface_enabled = True
            interface_mode = gateway
            ingress_control = False
            ic_burst_freq = 9.5
            announce_cap = 20
        """))

    let byName = Dictionary(
      uniqueKeysWithValues:
        reticulum.transport.interfaces.map { ($0.name, $0) })
    let strict = try XCTUnwrap(byName["Strict"])
    let loose = try XCTUnwrap(byName["Loose"])

    XCTAssertEqual(strict.mode, .accessPoint)
    XCTAssertEqual(loose.mode, .gateway)
    XCTAssertTrue(strict.ingressControl)
    XCTAssertFalse(loose.ingressControl)
    XCTAssertEqual(strict.interfaceState.icBurstFreq, 1.5, accuracy: 1e-9)
    XCTAssertEqual(loose.interfaceState.icBurstFreq, 9.5, accuracy: 1e-9)
    XCTAssertEqual(strict.announceCap, 0.02, accuracy: 1e-9)
    XCTAssertEqual(loose.announceCap, 0.20, accuracy: 1e-9)
  }

  // MARK: - The values are read, not merely stored

  /// Two interfaces with different `ic_burst_freq`, fed the same announce stream, must reach
  /// different ingress-limiting decisions.
  ///
  /// Reading the value back from `InterfaceState` wouldn't show whether Transport uses it.
  func testConfiguredIngressThresholdChangesTheLimitingDecision() throws {
    let tmp = FileManager.default.temporaryDirectory
      .appendingPathComponent("per-iface-ic-\(UUID().uuidString)")
    tmpDirs.append(tmp)
    let reticulum = Reticulum(
      configuration: .init(
        storagePath: tmp.appendingPathComponent("storage")))
    // Both the new-interface and mature thresholds are set to the same value on each
    // interface, so the age branch can't decide the outcome. The synthesised interfaces'
    // `createdAt` is real wall-clock time while the announce timeline below is a synthetic
    // 1000, which makes `age` negative and selects the *new* threshold.
    try reticulum.synthesizeInterfaces(
      from: ReticulumConfig.parse(
        """
        [interfaces]
          [[Tolerant]]
            type = UDPInterface
            interface_enabled = True
            listen_port = 4980
            ic_burst_freq = 500
            ic_burst_freq_new = 500
          [[Twitchy]]
            type = UDPInterface
            interface_enabled = True
            listen_port = 4981
            ic_burst_freq = 2
            ic_burst_freq_new = 2
        """))

    let byName = Dictionary(
      uniqueKeysWithValues:
        reticulum.transport.interfaces.map { ($0.name, $0) })
    let tolerant = try XCTUnwrap(byName["Tolerant"])
    let twitchy = try XCTUnwrap(byName["Twitchy"])

    // The identical stream: 60 announces across one second, 60 Hz.
    let base: TimeInterval = 1000
    for iface in [tolerant, twitchy] {
      for i in 0..<60 {
        reticulum.transport.notifyIncomingAnnounce(on: iface, at: base + Double(i) * 0.016)
      }
    }

    XCTAssertFalse(
      reticulum.transport.shouldIngressLimit(on: tolerant, now: base + 1.0),
      """
      60 Hz did not stay under a configured burst frequency of 500, which means the \
      decision is not reading the interface's own value.
      """)
    XCTAssertTrue(
      reticulum.transport.shouldIngressLimit(on: twitchy, now: base + 1.0),
      "60 Hz must exceed a configured burst frequency of 2")
  }

  /// The same for the path-request threshold, which reads a different pair of tunables
  /// (`ic_pr_burst_freq_new` / `ic_pr_burst_freq`).
  func testConfiguredPathRequestThresholdChangesTheLimitingDecision() throws {
    let tmp = FileManager.default.temporaryDirectory
      .appendingPathComponent("per-iface-pr-\(UUID().uuidString)")
    tmpDirs.append(tmp)
    let reticulum = Reticulum(
      configuration: .init(
        storagePath: tmp.appendingPathComponent("storage")))
    try reticulum.synthesizeInterfaces(
      from: ReticulumConfig.parse(
        """
        [interfaces]
          [[TolerantPR]]
            type = UDPInterface
            interface_enabled = True
            listen_port = 4982
            ic_pr_burst_freq = 500
            ic_pr_burst_freq_new = 500
          [[TwitchyPR]]
            type = UDPInterface
            interface_enabled = True
            listen_port = 4983
            ic_pr_burst_freq = 2
            ic_pr_burst_freq_new = 2
        """))

    let byName = Dictionary(
      uniqueKeysWithValues:
        reticulum.transport.interfaces.map { ($0.name, $0) })
    let tolerant = try XCTUnwrap(byName["TolerantPR"])
    let twitchy = try XCTUnwrap(byName["TwitchyPR"])

    let base: TimeInterval = 1000
    for iface in [tolerant, twitchy] {
      for i in 0..<60 {
        reticulum.transport.notifyIncomingPathRequest(on: iface, at: base + Double(i) * 0.016)
      }
    }

    XCTAssertFalse(reticulum.transport.shouldIngressLimitPR(on: tolerant, now: base + 1.0))
    XCTAssertTrue(reticulum.transport.shouldIngressLimitPR(on: twitchy, now: base + 1.0))
  }

  // MARK: - The remaining boxed flags

  func testBootstrapOnlyAndRecursivePrsAreHonoured() throws {
    let iface = try synthesise(
      """
          bootstrap_only = True
          recursive_prs = True
      """)
    XCTAssertTrue(iface.bootstrapOnly)
    XCTAssertTrue(iface.recursivePrs)
  }

  func testAnnouncesFromInternalCanBeDisabled() throws {
    XCTAssertFalse(try synthesise("    announces_from_internal = False").announcesFromInternal)
    XCTAssertTrue(
      try synthesise("    listen_port = 4971").announcesFromInternal,
      "Python's default is True (Reticulum.py:851)")
  }

  // MARK: - Hop limiter

  /// `hop_limiter` clamps to `0...PATHFINDER_M`, and an absent key leaves `None`
  /// (`Reticulum.py:1074-1077`, `:1241`).
  func testHopLimiterIsClampedAndOptional() throws {
    XCTAssertNil(try synthesise("").interfaceState.hopLimiter)
    XCTAssertEqual(try synthesise("    hop_limiter = 3").interfaceState.hopLimiter, 3)
    XCTAssertEqual(try synthesise("    hop_limiter = -2").interfaceState.hopLimiter, 0)
    XCTAssertEqual(
      try synthesise("    hop_limiter = 500").interfaceState.hopLimiter, Transport.pathfinderM)
  }

  // MARK: - Outgoing

  private final class Port: Interface, @unchecked Sendable {
    let name: String
    var bitrate = 0
    var isOnline = true
    var inboundHandler: (@Sendable (Packet, any Interface) -> Void)?
    private(set) var sent: [Packet] = []
    init(_ name: String) { self.name = name }
    func start() throws {}
    func stop() {}
    func send(_ packet: Packet) throws { sent.append(packet) }
  }

  /// `outgoing = no` clears `interface.OUT` (`Reticulum.py:1242-1243`), which only the broadcast
  /// loop of `Transport.outbound` reads (`Transport.py:1752`): a known path still uses it.
  func testOutgoingNoHoldsBackEverythingButKnownPaths() throws {
    let config = try ReticulumConfig.parse(
      """
      [interfaces]
        [[Feed]]
          type = UDPInterface
          enabled = yes
          outgoing = no
      """)
    let feed = Port("feed")
    let open = Port("open")
    Reticulum.applyInterfaceConfiguration(to: feed, from: try XCTUnwrap(config.interfaces.first))
    let transport = Transport.unstamped()
    transport.transportEnabled = true
    transport.register(interface: feed)
    transport.register(interface: open)

    func destination() throws -> Destination {
      try Destination(
        identity: Identity(), direction: .in, kind: .single, appName: "feed", aspects: ["one"])
    }
    let local = try destination()
    transport.register(destination: local)
    try transport.announce(destination: local, isPathResponse: true)
    try transport.announce(destination: local, isPathResponse: true, onInterface: feed)
    try transport.requestPath(for: Data(repeating: 1, count: 16))
    try transport.requestPath(for: Data(repeating: 2, count: 16), onInterface: feed)
    open.inboundHandler?(try Announce.make(for: destination()), open)
    XCTAssertEqual(open.sent.count, 2, "an announce and a path request")

    let remote = try destination()
    feed.inboundHandler?(try Announce.make(for: remote), feed)
    transport.processAnnounceRetries(now: Date().timeIntervalSince1970 + 60)
    XCTAssertEqual(feed.sent.map(\.packetType), [])

    try transport.send(
      Packet(
        destinationType: .single, packetType: .data, destinationHash: remote.hash,
        data: remote.encrypt(Data("known".utf8))))
    XCTAssertEqual(feed.sent.map(\.destinationHash), [remote.hash])
  }
}
