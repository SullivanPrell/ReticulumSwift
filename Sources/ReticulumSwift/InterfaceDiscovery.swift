//===----------------------------------------------------------------------===//
// Copyright (c) 2026 ReticulumSwift contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import Foundation

// MARK: - Constants

/// Msgpack key byte values for discovery announce payloads.
///
/// Matches Python's `RNS/Discovery.py` module-level constants.
enum DiscoveryFieldKey: UInt64 {
  case interfaceType = 0x00
  case transport = 0x01
  case reachableOn = 0x02
  case latitude = 0x03
  case longitude = 0x04
  case height = 0x05
  case port = 0x06
  case ifacNetname = 0x07
  case ifacNetkey = 0x08
  case frequency = 0x09
  case bandwidth = 0x0A
  case spreadingFactor = 0x0B
  case codingRate = 0x0C
  case modulation = 0x0D
  case channel = 0x0E
  case name = 0xFF
  case transportID = 0xFE

  // Added in RNS 1.5.0. `TRANSPORT_IMPL`/`TRANSPORT_VERS` name the announcing
  // implementation and its build, read back since 1.5.5 (`Discovery.py:348-349`) for
  // display and the auto-connect criteria. `OP_ADDR` carries the operator's LXMF address
  // (`Discovery.py:461-464`).
  case transportImpl = 0xFD
  case transportVers = 0xFC
  // Added in RNS 1.6.0: the interface's quantized destination and path-request stamp costs
  // (`Discovery.py:171-172`).
  case dstCost = 0xFB
  case prCost = 0xFA
  case operatorAddress = 0xF0
}

/// String keys used when persisting `DiscoveredInterfaceInfo` as a msgpack map.
///
/// Matches the Python dict key names so files are cross-compatible.
private enum PersistKey {
  static let type = "type"
  static let transport = "transport"
  static let name = "name"
  static let received = "received"
  static let stamp = "stamp"
  static let value = "value"
  static let transportID = "transport_id"
  static let networkID = "network_id"
  static let dstCost = "dst_cost"
  static let prCost = "pr_cost"
  static let hops = "hops"
  static let latitude = "latitude"
  static let longitude = "longitude"
  static let height = "height"
  static let ifacNetname = "ifac_netname"
  static let ifacNetkey = "ifac_netkey"
  static let reachableOn = "reachable_on"
  static let port = "port"
  static let frequency = "frequency"
  static let bandwidth = "bandwidth"
  static let sf = "sf"
  static let cr = "cr"
  static let modulation = "modulation"
  static let channel = "channel"
  static let configEntry = "config_entry"
  static let discoveryHash = "discovery_hash"
  static let discovered = "discovered"
  static let lastHeard = "last_heard"
  static let heardCount = "heard_count"
  static let operatorLxmfAddress = "operator_lxmf_address"
  static let implName = "impl_name"
  static let version = "version"
}

extension DiscoveredInterfaceInfo {

  /// The entry as Python persists it, in the order its `info` dict gains the keys.
  ///
  /// `received_announce` builds `type` through `height`, then adds the IFAC values, the
  /// per-type fields, `config_entry`, `discovery_hash` and `operator_lxmf_address`
  /// (`Discovery.py:363-463`). `interface_discovered` appends `discovered`, `last_heard` and
  /// `heard_count` (`Discovery.py:606-608`). Python's `rnstatus -d -j` prints a file in that
  /// order, so the order is part of what a file written here looks like to it.
  ///
  /// `impl_name` and `version` are always present and nil when absent, as Python writes them
  /// (`Discovery.py:364-365`). A whole-number frequency or bandwidth is written as an integer,
  /// since the announce carries one and Python persists what it decoded.
  func persistedPairs() -> [(MsgPack.Value, MsgPack.Value)] {
    var pairs: [(MsgPack.Value, MsgPack.Value)] = [
      (.string(PersistKey.type), .string(type)),
      (.string(PersistKey.implName), implName.map { .string($0) } ?? .nil),
      (.string(PersistKey.version), version.map { .string($0) } ?? .nil),
      (.string(PersistKey.transport), .bool(transport)),
      (.string(PersistKey.name), .string(name)),
      (.string(PersistKey.received), .double(received)),
      (.string(PersistKey.stamp), .bytes(stamp)),
      (.string(PersistKey.value), .double(value)),
      (.string(PersistKey.transportID), .string(transportID)),
      (.string(PersistKey.networkID), .string(networkID)),
    ]
    // A file from before 1.6.0 has neither key, and round-trips without them.
    if hasCostInfo {
      pairs.append((.string(PersistKey.dstCost), dstCost.map { .double($0) } ?? .nil))
      pairs.append((.string(PersistKey.prCost), prCost.map { .double($0) } ?? .nil))
    }
    pairs += [
      (.string(PersistKey.hops), .int(Int64(hops))),
      (.string(PersistKey.latitude), latitude.map { .double($0) } ?? .nil),
      (.string(PersistKey.longitude), longitude.map { .double($0) } ?? .nil),
      (.string(PersistKey.height), height.map { .double($0) } ?? .nil),
    ]
    func add(_ key: String, _ value: MsgPack.Value?) {
      if let value { pairs.append((.string(key), value)) }
    }
    add(PersistKey.ifacNetname, ifacNetname.map { .string($0) })
    add(PersistKey.ifacNetkey, ifacNetkey.map { .string($0) })
    add(PersistKey.reachableOn, reachableOn.map { .string($0) })
    add(PersistKey.port, port.map { .int(Int64($0)) })
    add(PersistKey.frequency, frequency.map(Self.wholeNumber))
    add(PersistKey.bandwidth, bandwidth.map(Self.wholeNumber))
    add(PersistKey.sf, sf.map { .int(Int64($0)) })
    add(PersistKey.cr, cr.map { .int(Int64($0)) })
    add(PersistKey.channel, channel.map { .int(Int64($0)) })
    add(PersistKey.modulation, modulation.map { .string($0) })
    add(PersistKey.configEntry, configEntry.map { .string($0) })
    add(PersistKey.discoveryHash, discoveryHash.map { .bytes($0) })
    add(PersistKey.operatorLxmfAddress, operatorLxmfAddress.map { .string($0) })
    pairs.append((.string(PersistKey.discovered), .double(discovered)))
    pairs.append((.string(PersistKey.lastHeard), .double(lastHeard)))
    pairs.append((.string(PersistKey.heardCount), .int(Int64(heardCount))))
    return pairs
  }

  /// An integer when `value` is a whole number in range, else a float.
  private static func wholeNumber(_ value: Double) -> MsgPack.Value {
    (value == value.rounded() && abs(value) < 9.2e18) ? .int(Int64(value)) : .double(value)
  }
}

// MARK: - DiscoveryStampValidator

/// Protocol for validating proof-of-work stamps on discovery announces.
///
/// ``DiscoveryStamper`` is the production conformance. In tests, use a passthrough
/// implementation that always accepts any stamp.
public protocol DiscoveryStampValidator {
  /// Number of bytes in a valid stamp (typically 32).
  var stampSize: Int { get }
  /// Build the work block from `material` using `expandRounds` HKDF rounds.
  func stampWorkblock(material: Data, expandRounds: Int) -> Data
  /// The stamp's value: its leading zero bits of SHA256(workblock + stamp), on RNS 1.6.0's
  /// 1/256 grid. Higher = stronger proof.
  func stampValue(workblock: Data, stamp: Data) -> Double
  /// Return true if SHA256(workblock + stamp) meets `targetCost`.
  func stampValid(stamp: Data, targetCost: Double, workblock: Data) -> Bool
}

/// RNS 1.6.0's discovery stamper, `RNS.Stamps` (`Discovery.py:52`, `264`).
///
/// Before 1.6.0 Python imported `LXMF.LXStamper`, so this port took the stamper by injection.
/// The stamps are still 32 bytes and an integer cost sets the same target, so a 1.5.x peer
/// accepts what this produces.
public struct DiscoveryStamper: DiscoveryStampValidator, DiscoveryStampGenerator {
  /// Creates a stamper.
  public init() {}
  /// `STAMP_SIZE`.
  public var stampSize: Int { Stamps.stampSize }
  /// `stamp_workblock`.
  public func stampWorkblock(material: Data, expandRounds: Int) -> Data {
    Stamps.stampWorkblock(material, expandRounds: expandRounds)
  }
  /// `stamp_value`.
  public func stampValue(workblock: Data, stamp: Data) -> Double {
    Stamps.stampValue(workblock: workblock, stamp: stamp)
  }
  /// `stamp_valid`.
  public func stampValid(stamp: Data, targetCost: Double, workblock: Data) -> Bool {
    Stamps.stampValid(stamp: stamp, targetCost: targetCost, workblock: workblock)
  }
  /// `generate_stamp`.
  public func generateStamp(material: Data, targetCost: Double, expandRounds: Int) -> Data? {
    Stamps.generateStamp(material, stampCost: targetCost, expandRounds: expandRounds)?.stamp
  }
}

// MARK: - DiscoveredInterfaceInfo

/// Decoded information about a remotely discovered interface.
///
/// Mirrors the `info` dict Python's `InterfaceAnnounceHandler.received_announce` builds.
public struct DiscoveredInterfaceInfo: Sendable {
  /// Interface type the announcing node published.
  public var type: String
  /// Whether the announcing node runs as a transport node.
  public var transport: Bool
  /// Interface name the announcing node published.
  public var name: String
  /// Timestamp the announce carrying this entry was received.
  public var received: TimeInterval
  /// Discovery stamp the announce carried.
  public var stamp: Data
  /// Proof-of-work value of `stamp`, fractional since RNS 1.6.0.
  public var value: Double
  /// Announcing transport identity as undelimited hex.
  public var transportID: String  // hex, no delimiters
  /// Network identity the interface belongs to, as undelimited hex.
  public var networkID: String  // hex, no delimiters
  /// Hop count to the announcing node.
  public var hops: Int
  /// Announced latitude in degrees, when published.
  public var latitude: Double?
  /// Announced longitude in degrees, when published.
  public var longitude: Double?
  /// Announced height above sea level in metres, when published.
  public var height: Double?
  /// IFAC network name the interface expects, when published.
  public var ifacNetname: String?
  /// IFAC passphrase the interface expects, when published.
  public var ifacNetkey: String?
  /// Hostname or address the interface accepts connections on, when published.
  public var reachableOn: String?
  /// TCP port the interface listens on, when published.
  public var port: Int?
  /// Announced center frequency in Hz, for radio interfaces.
  public var frequency: Double?
  /// Announced bandwidth in Hz, for radio interfaces.
  public var bandwidth: Double?
  /// Announced spreading factor, for radio interfaces.
  public var sf: Int?
  /// Announced coding rate, for radio interfaces.
  public var cr: Int?
  /// Announced modulation, for radio interfaces.
  public var modulation: String?
  /// Announced channel number, for radio interfaces.
  public var channel: Int?
  /// Ready-made config block for connecting to this interface, when published.
  public var configEntry: String?
  /// Hash this entry is stored and deduplicated under.
  public var discoveryHash: Data?
  /// The announcing operator's LXMF address as undelimited hex, when they published one.
  /// `info["operator_lxmf_address"]` (`Discovery.py:430`), added in RNS 1.5.0—optional, so
  /// every pre-1.5.0 announce and every 1.5.x node that hasn't configured one leaves it nil.
  public var operatorLxmfAddress: String? = nil
  /// The announcing implementation's name, from `TRANSPORT_IMPL`, when it published one.
  ///
  /// `info["impl_name"]` (`Discovery.py:348`, `364`), read since RNS 1.5.5. Auto-connect
  /// requires it (`autoconnect_qualified`, `Discovery.py:782-790`).
  public var implName: String? = nil
  /// The announcing implementation's version, from `TRANSPORT_VERS`, when it published one.
  ///
  /// `info["version"]` (`Discovery.py:349`, `365`).
  public var version: String? = nil
  /// The interface's quantized destination stamp cost, from `DST_COST` (RNS 1.6.0,
  /// `Discovery.py:345`, `369`).
  ///
  /// Nil from a peer that didn't publish one.
  public var dstCost: Double? = nil
  /// The interface's quantized path-request stamp cost, from `PR_COST` (`Discovery.py:346`).
  public var prCost: Double? = nil
  /// Whether the entry carries `dst_cost` and `pr_cost` keys, as every entry a 1.6.0 receiver
  /// builds does, possibly None (`Discovery.py:368-369`; `rnstatus.py:265`).
  public var hasCostInfo: Bool = false

  // Persistence fields (written/read by InterfaceDiscovery)
  /// Timestamp this interface was first heard.
  public var discovered: TimeInterval
  /// Timestamp this interface was last heard.
  public var lastHeard: TimeInterval
  /// Number of announces heard from this interface.
  public var heardCount: Int
  /// Availability status, one of `available`, `unknown` or `stale`.
  public var status: String?
  /// Numeric form of `status`, used for sorting.
  public var statusCode: Int?
}

// MARK: - InterfaceDiscoveryHelpers

/// Pure helper functions used by the interface discovery subsystem.
public enum InterfaceDiscoveryHelpers {

  /// Short identifier for this implementation, published as `TRANSPORT_IMPL` (0xFD).
  ///
  /// Python hardcodes `IMPLEMENTATION_NAME = "RNS"`. The field exists precisely so a
  /// discovery consumer can tell one stack from another, so this port announces its own name
  /// rather than impersonating the reference.
  public static let implementationName = "RNSwift"

  /// Build tag published as `TRANSPORT_VERS` (0xFC).
  ///
  /// This is ``Reticulum/version``—the port's own release line—not
  /// ``Reticulum/rnsProtocolVersion``. The field identifies *a build of an implementation*,
  /// which is what a consumer needs to attribute a behaviour or a bug; the protocol level it
  /// matches is a separate, coarser fact.
  public static let implementationVersion = Reticulum.version

  /// The leading digits of each dot-separated component of `version`.
  ///
  /// Stops at the first component that doesn't start with a digit, and returns `nil` when
  /// there are none. Mirrors Python `version_tuple(version_string)` (`Discovery.py:995-1005`).
  public static func versionTuple(_ version: String) -> [Int]? {
    var components: [Int] = []
    let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
    for part in trimmed.split(separator: ".", omittingEmptySubsequences: false) {
      let digits = part.prefix { ("0"..."9").contains($0) }
      guard !digits.isEmpty, let n = Int(digits) else { break }
      components.append(n)
    }
    return components.isEmpty ? nil : components
  }

  /// Whether `version` is at least `minimum`, compared as Python compares tuples.
  static func versionAtLeast(_ version: [Int], _ minimum: [Int]) -> Bool {
    for (a, b) in zip(version, minimum) where a != b { return a > b }
    return version.count >= minimum.count
  }

  /// Return true if `address` is a valid IPv4 or IPv6 address string.
  ///
  /// Mirrors Python `is_ip_address(address_string)` which uses `ipaddress.ip_address`.
  public static func isIPAddress(_ address: String) -> Bool {
    guard !address.isEmpty else { return false }
    var buf4 = in_addr()
    var buf6 = in6_addr()
    return unsafe address.withCString { p in
      unsafe inet_pton(AF_INET, p, &buf4) == 1 || inet_pton(AF_INET6, p, &buf6) == 1
    }
  }

  /// Return true if `address` falls in `200::/7`, the Yggdrasil address range.
  ///
  /// Mirrors Python `is_ygg_ipv6(address_string)` (`Discovery.py:877-879`).
  ///
  /// An address in this range is only reachable through a running Yggdrasil node, and nothing
  /// here can tell whether one is running—which is why autoconnect skips these rather than
  /// dialling and failing.
  public static func isYggIPv6(_ address: String) -> Bool {
    var buf6 = in6_addr()
    guard unsafe address.withCString({ unsafe inet_pton(AF_INET6, $0, &buf6) == 1 }) else {
      return false
    }
    // `200::/7` fixes the top seven bits, so the first byte is 0x02 or 0x03.
    let firstByte = unsafe withUnsafeBytes(of: &buf6) { unsafe $0[0] }
    return firstByte & 0xFE == 0x02
  }

  /// Return true if `address` is a Tor onion address.
  ///
  /// Mirrors Python `is_onion_address(address_string)` (`Discovery.py:881-883`)—a
  /// case-insensitive suffix match, not a validity check.
  public static func isOnionAddress(_ address: String) -> Bool {
    address.lowercased().hasSuffix(".onion")
  }

  /// Addresses that never name a reachable peer, because they name this node.
  ///
  /// Mirrors Python `INVALID_IP_ADDRESSES` (`Discovery.py:885`)—an exact two-entry deny
  /// list, so `127.0.0.2` is not on it.
  public static let invalidIPAddresses: Set<String> = ["127.0.0.1", "0.0.0.0"]

  /// Mirrors Python `is_invalid_ip_address(address_string)` (`Discovery.py:886-888`).
  public static func isInvalidIPAddress(_ address: String) -> Bool {
    invalidIPAddresses.contains(address)
  }

  /// Return true if `hostname` is a syntactically valid DNS hostname.
  ///
  /// Mirrors Python `is_hostname(hostname)`.
  public static func isHostname(_ hostname: String) -> Bool {
    var h = hostname
    if h.hasSuffix(".") { h = String(h.dropLast()) }
    guard h.count <= 253 else { return false }
    let components = h.split(separator: ".", omittingEmptySubsequences: false)
    guard let tld = components.last else { return false }
    // TLD must not be all digits
    if tld.allSatisfy({ $0.isNumber }) { return false }
    // Each label: 1-63 chars, alphanumeric and hyphen, not start/end with hyphen
    guard
      let labelPattern = try? NSRegularExpression(
        pattern: "^(?!-)[a-zA-Z0-9-]{1,63}(?<!-)$")
    else { return false }
    for label in components {
      let s = String(label)
      let range = NSRange(s.startIndex..., in: s)
      if labelPattern.firstMatch(in: s, range: range) == nil { return false }
    }
    return true
  }
}

// MARK: - InterfaceAnnounceHandler

/// Receives discovery announces emitted by remote `InterfaceAnnouncer` nodes and
/// decodes them into `DiscoveredInterfaceInfo` values.
///
/// Mirrors Python `RNS.Discovery.InterfaceAnnounceHandler`.
/// Use together with `InterfaceDiscovery` to build a list of reachable interfaces.
public final class InterfaceAnnounceHandler: AnnounceHandler {

  // MARK: - Constants

  /// Announce payload flag: stamp has been signed with a Reticulum identity.
  public static let flagSigned: UInt8 = 0b00000001
  /// Announce payload flag: payload is encrypted with the network identity.
  public static let flagEncrypted: UInt8 = 0b00000010
  /// PoW workblock expansion rounds for interface discovery stamps.
  ///
  /// Python: `InterfaceAnnouncer.WORKBLOCK_EXPAND_ROUNDS_LEGACY`, the rounds a pre-1.6.2 stamp
  /// was made over. Python drops it in 1.6.3 (`Discovery.py:79`).
  public static let workblockExpandRoundsLegacy: Int = 20
  /// Default minimum stamp value required to accept a discovery announce.
  ///
  /// Mirrors Python `InterfaceAnnouncer.DEFAULT_STAMP_VALUE` (bumped 14 → 16 in
  /// RNS 1.4.0, commit be36abd8).
  public static let defaultRequiredValue: Double = 16

  private static let discoverableTypes: Set<String> = [
    "BackboneInterface", "TCPServerInterface", "TCPClientInterface",
    "RNodeInterface", "WeaveInterface", "I2PInterface", "KISSInterface",
  ]

  // MARK: - AnnounceHandler conformance

  /// Aspect this handler listens for.
  public let aspectFilter: String? = "rnstransport.discovery.interface"
  /// Whether the handler is also given path responses.
  public let receivePathResponses: Bool = false

  // MARK: - State

  /// Minimum stamp value an announce must carry to be accepted.
  public let requiredValue: Double
  private let stampValidator: DiscoveryStampValidator
  /// Hop count to a destination, as `RNS.Transport.hops_to` returns it.
  private let hopsTo: @Sendable (Data) -> Int
  /// The network identity, as `RNS.Transport.network_identity` gives it.
  private let networkIdentity: @Sendable () -> Identity?
  /// Called with each accepted interface announce.
  public var callback: (@Sendable (DiscoveredInterfaceInfo) -> Void)?

  // MARK: - Init

  /// Creates a handler validating stamps with `stampValidator`.
  ///
  /// `hopsTo` gives the hop count an accepted announce reports (`Discovery.py:373`). The
  /// default is `Transport.PATHFINDER_M`, the count `hops_to` returns for a destination
  /// with no path (`Transport.py:3141-3142`). `networkIdentity` decrypts encrypted
  /// announces (`Discovery.py:314-316`).
  public init(
    requiredValue: Double = defaultRequiredValue,
    stampValidator: DiscoveryStampValidator,
    hopsTo: @escaping @Sendable (Data) -> Int = { _ in Transport.pathfinderM },
    networkIdentity: @escaping @Sendable () -> Identity? = { nil },
    callback: (@Sendable (DiscoveredInterfaceInfo) -> Void)? = nil
  ) {
    self.requiredValue = requiredValue
    self.stampValidator = stampValidator
    self.hopsTo = hopsTo
    self.networkIdentity = networkIdentity
    self.callback = callback
  }

  // MARK: - AnnounceHandler

  /// Decodes an interface announce and reports it through `callback`.
  public func receivedAnnounce(
    destinationHash: Data, identity: Identity, appData: Data?,
    announcePacketHash: Data, isPathResponse: Bool
  ) {
    // `interface_discovery_sources` is an allowlist of announcing identities.
    // Python rejects at reception, before any of the work below
    // (Discovery.py:248-251)—enforcing it only when pruning stored records,
    // as this used to, means a non-authorised peer is still dialled for the
    // whole interval between its announce and the next prune.
    let discoverySources = Reticulum.interfaceDiscoverySources()
    if !discoverySources.isEmpty, !discoverySources.contains(identity.hash) {
      Reticulum.log(
        "Interface discovered from non-authorized network identity \(identity.hash.hexString), ignoring",
        level: .debug)
      return
    }
    guard let appData, appData.count > stampValidator.stampSize + 1 else { return }
    let flags = appData[0]
    var payload = Data(appData.dropFirst())
    // An announce from beyond the path finder's reach is ignored (`Discovery.py:292-296`).
    let hops = hopsTo(destinationHash)
    guard hops <= Transport.pathfinderM - 1 else { return }

    let encrypted = (flags & Self.flagEncrypted) != 0
    if encrypted {
      // Python skips the announce without a network identity, or when it doesn't decrypt.
      guard let network = networkIdentity(), let plain = try? network.decrypt(payload),
        !plain.isEmpty
      else { return }
      payload = plain
    }

    guard payload.count > stampValidator.stampSize else { return }
    let stamp = Data(payload.suffix(stampValidator.stampSize))
    let packed = Data(payload.dropLast(stampValidator.stampSize))

    let infohash = Hashes.fullHash(packed)
    // RNS 1.6.1 checks the non-expanded workblock first (`Discovery.py:321-331`).
    var workblock = stampValidator.stampWorkblock(material: infohash, expandRounds: 0)
    if !stampValidator.stampValid(stamp: stamp, targetCost: requiredValue, workblock: workblock) {
      workblock = stampValidator.stampWorkblock(
        material: infohash, expandRounds: Self.workblockExpandRoundsLegacy)
      guard
        stampValidator.stampValid(stamp: stamp, targetCost: requiredValue, workblock: workblock)
      else { return }
    }
    let value = stampValidator.stampValue(workblock: workblock, stamp: stamp)

    guard case .map(let map) = (try? MsgPack.decode(packed)) else { return }
    guard
      let info = buildInfo(
        map: map, identity: identity, hops: hops,
        stamp: stamp, value: value)
    else { return }
    callback?(info)
  }

  // MARK: - Payload building

  private func buildInfo(
    map: [(MsgPack.Value, MsgPack.Value)],
    identity: Identity,
    hops: Int,
    stamp: Data, value: Double
  ) -> DiscoveredInterfaceInfo? {
    // Build lookup dict from int key to value
    var d: [UInt64: MsgPack.Value] = [:]
    for (k, v) in map {
      if case .uint(let n) = k { d[n] = v }
    }

    guard let itV = d[DiscoveryFieldKey.interfaceType.rawValue],
      case .string(let interfaceType) = itV
    else { return nil }
    guard Self.discoverableTypes.contains(interfaceType) else { return nil }

    guard let transportV = d[DiscoveryFieldKey.transport.rawValue],
      case .bool(let transport) = transportV
    else { return nil }

    guard let tidV = d[DiscoveryFieldKey.transportID.rawValue],
      case .bytes(let tidBytes) = tidV,
      tidBytes.count == 16
    else { return nil }

    // Latitude / longitude / height may be nil or double
    let latitude = extractOptionalDouble(d[DiscoveryFieldKey.latitude.rawValue])
    let longitude = extractOptionalDouble(d[DiscoveryFieldKey.longitude.rawValue])
    let height = extractOptionalDouble(d[DiscoveryFieldKey.height.rawValue])

    let rawName = extractOptionalString(d[DiscoveryFieldKey.name.rawValue])
    let transportIDHex = RNSUtilities.hexrep(tidBytes, delimit: false)
    let networkIDHex = RNSUtilities.hexrep(identity.hash, delimit: false)

    let sanitized = Self.sanitizeName(rawName)
    let name = sanitized ?? "Discovered \(interfaceType)"

    let now = Date().timeIntervalSince1970
    var info = DiscoveredInterfaceInfo(
      type: interfaceType, transport: transport, name: name,
      received: now, stamp: stamp, value: value,
      transportID: transportIDHex, networkID: networkIDHex,
      hops: hops,
      latitude: latitude, longitude: longitude, height: height,
      ifacNetname: nil, ifacNetkey: nil,
      reachableOn: nil, port: nil,
      frequency: nil, bandwidth: nil, sf: nil, cr: nil,
      modulation: nil, channel: nil,
      configEntry: nil, discoveryHash: nil,
      discovered: now, lastHeard: now, heardCount: 0
    )

    // Read whatever the announce carries, without a type check (`Discovery.py:348-349`).
    // Only strings are kept here: every consumer, the auto-connect criteria included, reads
    // them as strings.
    info.implName = extractOptionalString(d[DiscoveryFieldKey.transportImpl.rawValue])
    info.version = extractOptionalString(d[DiscoveryFieldKey.transportVers.rawValue])
    info.dstCost = extractOptionalDouble(d[DiscoveryFieldKey.dstCost.rawValue])
      .map(Stamps.quantizeCost)
    info.prCost = extractOptionalDouble(d[DiscoveryFieldKey.prCost.rawValue])
      .map(Stamps.quantizeCost)
    info.hasCostInfo = true

    // IFAC values count only as non-empty strings (RNS 1.5.5, `Discovery.py:378-379`).
    if let nn = extractOptionalString(d[DiscoveryFieldKey.ifacNetname.rawValue]), !nn.isEmpty {
      info.ifacNetname = nn
    }
    if let nk = extractOptionalString(d[DiscoveryFieldKey.ifacNetkey.rawValue]), !nk.isEmpty {
      info.ifacNetkey = nk
    }

    // Interface-type-specific fields
    switch interfaceType {

    case "BackboneInterface", "TCPServerInterface":
      guard let ron = extractOptionalString(d[DiscoveryFieldKey.reachableOn.rawValue]),
        InterfaceDiscoveryHelpers.isIPAddress(ron) || InterfaceDiscoveryHelpers.isHostname(ron)
      else { return nil }
      guard let portNum = d[DiscoveryFieldKey.port.rawValue]?.asInt else { return nil }
      info.reachableOn = ron
      info.port = portNum
      info.configEntry = buildBackboneConfigEntry(
        name: name, host: ron, port: portNum,
        transportID: transportIDHex,
        netname: info.ifacNetname, netkey: info.ifacNetkey,
        interfaceType: interfaceType)

    case "I2PInterface":
      if let ron = extractOptionalString(d[DiscoveryFieldKey.reachableOn.rawValue]) {
        info.reachableOn = ron
        info.configEntry = buildI2PConfigEntry(
          name: name, b32: ron,
          transportID: transportIDHex,
          netname: info.ifacNetname, netkey: info.ifacNetkey)
      }

    case "RNodeInterface":
      let freq = extractOptionalDouble(d[DiscoveryFieldKey.frequency.rawValue])
      let bw = extractOptionalDouble(d[DiscoveryFieldKey.bandwidth.rawValue])
      let sf = extractOptionalInt(d[DiscoveryFieldKey.spreadingFactor.rawValue])
      let cr = extractOptionalInt(d[DiscoveryFieldKey.codingRate.rawValue])
      info.frequency = freq
      info.bandwidth = bw
      info.sf = sf
      info.cr = cr
      info.configEntry = buildRNodeConfigEntry(
        name: name, freq: freq, bw: bw, sf: sf, cr: cr,
        netname: info.ifacNetname, netkey: info.ifacNetkey)

    case "WeaveInterface":
      info.frequency = extractOptionalDouble(d[DiscoveryFieldKey.frequency.rawValue])
      info.bandwidth = extractOptionalDouble(d[DiscoveryFieldKey.bandwidth.rawValue])
      info.channel = extractOptionalInt(d[DiscoveryFieldKey.channel.rawValue])
      info.modulation = extractOptionalString(d[DiscoveryFieldKey.modulation.rawValue])
      info.configEntry = buildWeaveConfigEntry(
        name: name, netname: info.ifacNetname, netkey: info.ifacNetkey)

    case "KISSInterface":
      info.frequency = extractOptionalDouble(d[DiscoveryFieldKey.frequency.rawValue])
      info.bandwidth = extractOptionalDouble(d[DiscoveryFieldKey.bandwidth.rawValue])
      info.modulation = extractOptionalString(d[DiscoveryFieldKey.modulation.rawValue])
      info.configEntry = buildKISSConfigEntry(
        name: name,
        freq: info.frequency, bw: info.bandwidth,
        mod: info.modulation,
        transportID: transportIDHex,
        netname: info.ifacNetname, netkey: info.ifacNetkey)

    default:
      break
    }

    // discovery_hash = SHA256(transportID_hex + name)
    let hashMaterial = (transportIDHex + name).data(using: .utf8) ?? Data()
    info.discoveryHash = Hashes.fullHash(hashMaterial)

    // `if info and OP_ADDR in unpacked` (`Discovery.py:427-430`). Two different failure
    // modes, deliberately: a *type* violation raises inside Python's try and abandons the
    // whole announce, while a merely wrong-*length* value just fails the `==` test and is
    // dropped on its own. The asymmetry matters—a bad optional field must not be able to
    // blackhole an otherwise reachable node, but a field of the wrong type means the sender
    // and this parser disagree about the payload's shape, which isn't recoverable.
    if let opAddr = d[DiscoveryFieldKey.operatorAddress.rawValue] {
      switch opAddr {
      case .nil:
        break
      case .bytes(let addr):
        if !addr.isEmpty, addr.count == Constants.truncatedHashLength {
          info.operatorLxmfAddress = RNSUtilities.hexrep(addr, delimit: false)
        }
      default:
        return nil
      }
    }

    return info
  }

  // MARK: - Config entry builders

  private func buildBackboneConfigEntry(
    name: String, host: String, port: Int,
    transportID: String,
    netname: String?, netkey: String?,
    interfaceType: String
  ) -> String {
    // RNS 1.4.1 (commit c25b56db) excludes Darwin from backbone support when
    // connecting to a discovered BackboneInterface/TCPServerInterface:
    //
    //     backbone_support = not is_windows() and not is_darwin()
    //     connection_interface = "BackboneInterface" if backbone_support else "TCPClientInterface"
    //
    // BackboneInterface's client side relies on epoll/kqueue semantics that
    // don't hold on Darwin, so a discovered peer must be dialled as a plain
    // TCPClientInterface instead. This is the whole platform ReticulumSwift
    // targets, so every discovered peer takes the TCP path here—and the
    // key changes with it: TCPClientInterface reads `target_host`, whereas
    // BackboneInterface reads `remote`.
    #if canImport(Darwin)
    let connType = "TCPClientInterface"
    let remoteKey = "target_host"
    #else
    let connType = "BackboneInterface"
    let remoteKey = "remote"
    #endif
    let idStr = "\n  transport_identity = \(transportID)"
    let nnStr = netname.map { "\n  network_name = \($0)" } ?? ""
    let nkStr = netkey.map { "\n  passphrase = \($0)" } ?? ""
    return
      "[[\(name)]]\n  type = \(connType)\n  enabled = yes\n  \(remoteKey) = \(host)\n  target_port = \(port)\(idStr)\(nnStr)\(nkStr)"
  }

  /// `reachable_on` carries the bare base-32 address, and the config entry names it with its
  /// `.b32.i2p` suffix (RNS 1.5.5, `Discovery.py:408`).
  private func buildI2PConfigEntry(
    name: String, b32: String,
    transportID: String,
    netname: String?, netkey: String?
  ) -> String {
    let idStr = "\n  transport_identity = \(transportID)"
    let nnStr = netname.map { "\n  network_name = \($0)" } ?? ""
    let nkStr = netkey.map { "\n  passphrase = \($0)" } ?? ""
    return
      "[[\(name)]]\n  type = I2PInterface\n  enabled = yes\n  peers = \(b32).b32.i2p\(idStr)\(nnStr)\(nkStr)"
  }

  private func buildRNodeConfigEntry(
    name: String,
    freq: Double?, bw: Double?, sf: Int?, cr: Int?,
    netname: String?, netkey: String?
  ) -> String {
    let freqStr = freq.map { "\(Int($0))" } ?? ""
    let bwStr = bw.map { "\(Int($0))" } ?? ""
    let sfStr = sf.map { "\($0)" } ?? ""
    let crStr = cr.map { "\($0)" } ?? ""
    let nnStr = netname.map { "\n  network_name = \($0)" } ?? ""
    let nkStr = netkey.map { "\n  passphrase = \($0)" } ?? ""
    return
      "[[\(name)]]\n  type = RNodeInterface\n  enabled = yes\n  port = \n  frequency = \(freqStr)\n  bandwidth = \(bwStr)\n  spreadingfactor = \(sfStr)\n  codingrate = \(crStr)\n  txpower = \(nnStr)\(nkStr)"
  }

  private func buildWeaveConfigEntry(name: String, netname: String?, netkey: String?) -> String {
    let nnStr = netname.map { "\n  network_name = \($0)" } ?? ""
    let nkStr = netkey.map { "\n  passphrase = \($0)" } ?? ""
    return "[[\(name)]]\n  type = WeaveInterface\n  enabled = yes\n  port = \(nnStr)\(nkStr)"
  }

  private func buildKISSConfigEntry(
    name: String,
    freq: Double?, bw: Double?, mod: String?,
    transportID: String,
    netname: String?, netkey: String?
  ) -> String {
    let freqStr = freq.map { "\(Int($0))" } ?? ""
    let bwStr = bw.map { "\(Int($0))" } ?? ""
    let modStr = mod ?? ""
    let idStr = "\n  transport_identity = \(transportID)"
    let nnStr = netname.map { "\n  network_name = \($0)" } ?? ""
    let nkStr = netkey.map { "\n  passphrase = \($0)" } ?? ""
    return
      "[[\(name)]]\n  type = KISSInterface\n  enabled = yes\n  port = \n  # Frequency: \(freqStr)\n  # Bandwidth: \(bwStr)\n  # Modulation: \(modStr)\(idStr)\(nnStr)\(nkStr)"
  }

  // MARK: - Sanitize name (interface names)

  /// Strip a discovery interface name to ASCII, collapse spaces, and require start/end
  /// chars to be in the alphanumeric set (uppercase + digits) or ")" for the tail.
  ///
  /// Mirrors Python `InterfaceAnnounceHandler.sanitize_name(name)`.
  public static func sanitizeName(_ name: String?) -> String? {
    guard let name else { return nil }
    // ASCII-only: filter out all non-ASCII scalars (mirrors Python encode("ascii","ignore"))
    var s = String(name.unicodeScalars.filter { $0.value < 128 }.map(Character.init))
    s = s.trimmingCharacters(in: .whitespaces)
    // Collapse 5 → 3 → 2 spaces down to 1 (Python does this in order 5, 3, 2)
    for count in [5, 3, 2] {
      s = s.replacingOccurrences(of: String(repeating: " ", count: count), with: " ")
    }
    // Python builds san_map from three ASCII ranges: 48-57, 65-90 and 97-122
    // (`Discovery.py:898-901`), so digits, uppercase *and* lowercase all survive. Omitting
    // the lowercase range truncated every ordinary name to its first character:
    // "Example hub" arrived as "E".
    let sanSet = CharacterSet(
      charactersIn:
        "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
    // Strip leading chars not in san_map
    while !s.isEmpty, let first = s.unicodeScalars.first, !sanSet.contains(first) {
      s.removeFirst()
    }
    // Strip trailing chars not in san_map + ")"
    let sanTailSet = sanSet.union(CharacterSet(charactersIn: ")"))
    while !s.isEmpty, let last = s.unicodeScalars.last, !sanTailSet.contains(last) {
      s.removeLast()
    }
    return s
  }

  // MARK: - Value extraction helpers

  private func extractOptionalString(_ v: MsgPack.Value?) -> String? {
    guard let v else { return nil }
    if case .string(let s) = v { return s }
    return nil
  }

  private func extractOptionalDouble(_ v: MsgPack.Value?) -> Double? {
    guard let v else { return nil }
    switch v {
    case .double(let d): return d
    case .int(let n): return Double(n)
    case .uint(let n): return Double(n)
    default: return nil
    }
  }

  private func extractOptionalInt(_ v: MsgPack.Value?) -> Int? {
    v?.asInt
  }
}

// MARK: - InterfaceDiscovery

/// Manages a persistent list of interfaces discovered via `InterfaceAnnounceHandler`.
///
/// Stores each discovered interface as a msgpack file (keyed by discovery_hash)
/// in `storagePath/discovery/interfaces/`.
/// Mirrors Python `RNS.Discovery.InterfaceDiscovery`.
public final class InterfaceDiscovery: @unchecked Sendable {

  // MARK: - Constants

  /// Seconds of silence after which a discovered interface is marked unknown.
  public static let thresholdUnknown: TimeInterval = 24 * 60 * 60  // 1 day
  /// Seconds of silence after which a discovered interface is marked stale.
  public static let thresholdStale: TimeInterval = 3 * 24 * 60 * 60  // 3 days
  /// Seconds of silence after which a discovered interface is dropped.
  public static let thresholdRemove: TimeInterval = 7 * 24 * 60 * 60  // 7 days

  /// Python: `InterfaceDiscovery.MONITOR_INTERVAL`—how often the autoconnect monitor wakes.
  public static let monitorInterval: TimeInterval = 5

  /// Python: `InterfaceDiscovery.DETACH_THRESHOLD`—seconds an auto-connected interface may
  /// stay down before it's torn down and its slot freed.
  public static let detachThreshold: TimeInterval = 12

  /// The types autoconnect dials, matched against the announced type.
  ///
  /// Python: `InterfaceDiscovery.AUTOCONNECT_TYPES` (`Discovery.py:483`). RNS 1.5.5 dropped
  /// `TCPServerInterface`.
  public static let autoconnectTypes: Set<String> = ["BackboneInterface"]

  /// Implementations autoconnect dials without `autoconnect_unverified_implementations`.
  ///
  /// Python: `InterfaceDiscovery.AUTOCONNECT_IMPLS` (`Discovery.py:486`).
  public static let autoconnectImpls: Set<String> = ["RNS"]

  /// The lowest announced version autoconnect dials.
  ///
  /// Python: `InterfaceDiscovery.AUTOCONNECT_MIN_V` (`Discovery.py:487`).
  public static let autoconnectMinVersion = "1.6.1"

  /// The mode a transport node adopts a discovered peer under.
  ///
  /// Python: `InterfaceDiscovery.AC_TRANSPORT_MODE` (`Discovery.py:452`).
  public static let acTransportMode: InterfaceMode = .gateway

  /// Python: `InterfaceDiscovery.AC_GRAVITY` (`Discovery.py:453`)—zero, so an auto-connected
  /// peer never outranks a configured one in path selection.
  public static let acGravity = 0

  /// Status of an interface heard from recently.
  public static let statusAvailable = "available"
  /// Status of an interface not heard from for `thresholdUnknown`.
  public static let statusUnknown = "unknown"
  /// Status of an interface not heard from for `thresholdStale`.
  public static let statusStale = "stale"

  /// Numeric form of `statusAvailable`.
  public static let statusCodeAvailable = 1000
  /// Numeric form of `statusUnknown`.
  public static let statusCodeUnknown = 100
  /// Numeric form of `statusStale`.
  public static let statusCodeStale = 0

  private static let discoverableTypes: Set<String> = [
    "BackboneInterface", "TCPServerInterface", "I2PInterface",
    "RNodeInterface", "WeaveInterface", "KISSInterface",
  ]

  // MARK: - State

  private let storagePath: URL
  private let lock = NSLock()

  /// Predicate used to drop persisted discoveries belonging to blackholed
  /// identities.
  ///
  /// Python reaches its `Reticulum` singleton
  /// (`self.rns_instance.is_blackholed(...)`); Swift has no such singleton, so
  /// the owner injects the check. Left `nil` the blackhole clauses are skipped,
  /// which is the pre-1.4.1 behaviour.
  ///
  /// Hold this weakly at the call site—`Transport.isBlackholed` is the
  /// intended implementation and `Transport` may outlive nothing here.
  public var isBlackholed: (@Sendable (Data) -> Bool)?

  // MARK: - Autoconnect collaborators

  /// The transport autoconnect attaches to and reads the interface list from.
  ///
  /// Python reaches
  /// the `RNS.Transport` global; here the owner sets it, so a test can drive autoconnect
  /// against a bare transport.
  ///
  /// Weak: `Transport` owns this object through `discoveryHandler`.
  public weak var transport: Transport?

  /// Re-create the interfaces marked `bootstrap_only`, called when every auto-connected peer
  /// has gone and none is left to find new ones (`Discovery.py:650-654`).
  ///
  /// Injected because it needs the parsed config, which lives on `Reticulum` rather than on
  /// `Transport`. Left nil the re-enable clause is skipped—a node that never configured a
  /// bootstrap interface has nothing to bring back.
  @Locked public var reenableBootstrapInterfaces: (@Sendable () -> Void)?

  /// Interfaces this object dialled and is watching.
  ///
  /// Python: `monitored_interfaces`.
  private var monitoredInterfaces: [any Interface] = []
  /// Serialises the existence check and the dial.
  ///
  /// Two announces for one endpoint can't both dial it. Python: `autoconnect_lock`
  /// (`Discovery.py:493`).
  private let autoconnectLock = NSLock()
  private var monitoringAutoconnects = false
  private var monitorGeneration = 0

  /// Whether the startup reconnect pass has run.
  ///
  /// The opportunistic top-up in the monitor job
  /// waits for it, so a node doesn't dial a random discovered peer before it has tried the
  /// ones it already knew about (`Discovery.py:655`).
  @Locked public private(set) var initialAutoconnectRan = false

  // MARK: - Init

  /// - Parameter storagePath: Directory URL used for persistence.
  ///   Files are stored directly in this directory (one per interface, named by discovery_hash hex).
  public init(storagePath: String) {
    self.storagePath = URL(fileURLWithPath: storagePath)
    try? FileManager.default.createDirectory(
      at: self.storagePath, withIntermediateDirectories: true)
  }

  // MARK: - Public API

  /// Record a newly discovered interface.
  ///
  /// Persists to disk.
  /// Matches Python `InterfaceDiscovery.interface_discovered(info)`.
  public func interfaceDiscovered(_ info: DiscoveredInterfaceInfo) {
    guard let discoveryHash = info.discoveryHash else { return }
    guard InterfaceDiscovery.discoverableTypes.contains(info.type) else { return }
    // Python: `Discovery.py:594-600`.
    let versionStr =
      RNStatusRenderer.implementation(info).map { " (\($0))" } ?? " (unknown implementation)"
    Reticulum.log(
      "Discovered \(info.type)\(versionStr) \(info.hops) hop\(info.hops == 1 ? "" : "s") away "
        + "with stamp value \(RNSUtilities.prettycost(info.value)): \(info.name)", level: .debug)
    let filename = RNSUtilities.hexrep(discoveryHash, delimit: false)
    let filepath = storagePath.appendingPathComponent(filename)

    lock.lock()
    defer { lock.unlock() }

    var persistedInfo = info
    if FileManager.default.fileExists(atPath: filepath.path) {
      // Update existing entry—preserve discovered timestamp, increment heard_count
      if let existing = loadFile(at: filepath) {
        persistedInfo.discovered = existing.discovered
        persistedInfo.heardCount = (existing.heardCount) + 1
      }
    }
    persistedInfo.lastHeard = info.received
    writeFile(persistedInfo, to: filepath)
  }

  /// List all valid discovered interfaces, applying age-based status and filtering.
  ///
  /// Matches Python `InterfaceDiscovery.list_discovered_interfaces(only_available:only_transport:)`.
  public func listDiscoveredInterfaces(
    onlyAvailable: Bool = false,
    onlyTransport: Bool = false
  ) -> [DiscoveredInterfaceInfo] {
    let now = Date().timeIntervalSince1970
    var result: [DiscoveredInterfaceInfo] = []

    lock.lock()
    let files = (try? FileManager.default.contentsOfDirectory(atPath: storagePath.path)) ?? []
    lock.unlock()

    for filename in files {
      let filepath = storagePath.appendingPathComponent(filename)
      lock.lock()
      let info = loadFile(at: filepath)
      lock.unlock()

      guard var entry = info else { continue }

      // Nodes that published an unset IFAC value sent the string "None", and it was persisted
      // as one. Python drops it from the listing (`Discovery.py:540-547`).
      if entry.ifacNetname == "None" { entry.ifacNetname = nil }
      if entry.ifacNetkey == "None" { entry.ifacNetkey = nil }

      // Age filtering, plus the RNS 1.4.1 hygiene clauses (commit e29b8394).
      // Order follows Python's elif chain exactly.
      let heardDelta = now - entry.lastHeard
      let discoverySources = Reticulum.interfaceDiscoverySources()
      let shouldRemove: Bool = {
        if heardDelta > Self.thresholdRemove { return true }
        // A record without a transport or network identity can never be
        // matched against the discovery-source allowlist or the blackhole
        // list, so it's unusable rather than merely unverified.
        if entry.transportID.isEmpty { return true }
        if entry.networkID.isEmpty { return true }
        guard let networkIDData = Data(hex: entry.networkID) else { return true }
        if !discoverySources.isEmpty, !discoverySources.contains(networkIDData) { return true }
        if !Self.discoverableTypes.contains(entry.type) { return true }
        // Historical discoveries must be re-checked against the blackhole
        // list: an identity blackholed after its record was written would
        // otherwise stay connectable forever.
        if let isBlackholed {
          if isBlackholed(networkIDData) { return true }
          if let transportIDData = Data(hex: entry.transportID),
            isBlackholed(transportIDData)
          {
            return true
          }
        }
        return false
      }()

      if shouldRemove {
        try? FileManager.default.removeItem(at: filepath)
        continue
      }

      // Assign status
      let status: String
      if heardDelta > Self.thresholdStale {
        status = Self.statusStale
      } else if heardDelta > Self.thresholdUnknown {
        status = Self.statusUnknown
      } else {
        status = Self.statusAvailable
      }

      entry.status = status
      entry.statusCode = statusCode(for: status)

      // Apply filters
      if onlyAvailable && status != Self.statusAvailable { continue }
      if onlyTransport && !entry.transport { continue }

      result.append(entry)
    }

    // Sort: status_code desc, value desc, last_heard desc (mirrors Python sort)
    result.sort {
      if $0.statusCode != $1.statusCode { return ($0.statusCode ?? 0) > ($1.statusCode ?? 0) }
      if $0.value != $1.value { return $0.value > $1.value }
      return $0.lastHeard > $1.lastHeard
    }
    return result
  }

  // MARK: - Autoconnect

  /// Dial a discovered endpoint and attach it to the stack.
  ///
  /// Mirrors Python's `InterfaceDiscovery.autoconnect(info)` (`Discovery.py:714-781`). Silent
  /// on every declined path, because most arriving announces describe endpoints this node
  /// either already has, can't reach, or has no slot for—and the job runs on every announce.
  public func autoconnect(_ info: DiscoveredInterfaceInfo) {
    guard Reticulum.shouldAutoconnectDiscoveredInterfaces() else { return }
    guard autoconnectCount() < Reticulum.maxAutoconnectedInterfaces() else { return }
    guard Self.autoconnectTypes.contains(info.type) else { return }
    guard let transport else { return }
    guard autoconnectQualified(info) else {
      let impl =
        if let name = info.implName, !name.isEmpty, let version = info.version, !version.isEmpty {
          "\(name) \(version)"
        } else {
          "unknown implementation"
        }
      Reticulum.log(
        "Not auto-connecting discovered \(info.type) \(info.name) (\(impl)), "
          + "auto-connect criteria not satisfied", level: .debug)
      return
    }
    // An interface whose destinations or path requests cost more than this node values isn't
    // worth dialling; an unpublished cost counts as 0 (`Discovery.py:805-814`).
    let dstValue = Stamps.quantizeCost(transport.stamps.destinationValue)
    let prValue = Stamps.quantizeCost(transport.stamps.prValue)
    guard Stamps.quantizeCost(info.dstCost ?? 0) <= dstValue,
      Stamps.quantizeCost(info.prCost ?? 0) <= prValue
    else {
      Reticulum.log(
        "Discovered \(info.type) \(info.name) costs more than this node values, "
          + "not auto-connecting", level: .debug)
      return
    }

    guard !interfaceExists(info) else {
      Reticulum.log(
        "Discovered \(info.type) already exists, not auto-connecting",
        level: .debug)
      return
    }

    // Each of these needs a daemon or a route this node can't confirm from here, so Python
    // declines rather than dialling into a failure (`Discovery.py:738-747`).
    guard let reachableOn = info.reachableOn else { return }
    if InterfaceDiscoveryHelpers.isYggIPv6(reachableOn) { return }
    if InterfaceDiscoveryHelpers.isOnionAddress(reachableOn) { return }
    if InterfaceDiscoveryHelpers.isIPAddress(reachableOn),
      InterfaceDiscoveryHelpers.isInvalidIPAddress(reachableOn)
    {
      Reticulum.log(
        "Not auto-connecting discovered interface with invalid IP address: "
          + reachableOn, level: .debug)
      return
    }
    guard let port = info.port else { return }

    autoconnectLock.lock()
    defer { autoconnectLock.unlock() }
    if interfaceExists(info) { return }

    let name = autoconnectInterfaceName(info.name)
    if name != info.name {
      Reticulum.log(
        "Auto-connect name collision for \"\(info.name)\", connecting as \"\(name)\"",
        level: .notice)
    }

    // Where Backbone isn't supported, Darwin included, Python dials the endpoint as a
    // `TCPClientInterface` (RNS 1.5.5, `Discovery.py:827-842`).
    #if canImport(Darwin)
    Reticulum.log(
      "BackboneInterface is not yet supported on this operating system, auto-connecting "
        + "discovered \(info.type) \(name) using TCPClientInterface", level: .notice)
    let interface: any Interface = TCPClientInterface(
      name: name, host: reachableOn, port: UInt16(truncatingIfNeeded: port))
    #else
    let interface: any Interface = BackboneInterface(
      name: name, host: reachableOn, port: UInt16(truncatingIfNeeded: port))
    #endif

    Reticulum.log("Auto-connecting discovered \(info.type) \(name)", level: .notice)
    interface.autoconnectHash = endpointHash(info)
    interface.autoconnectSource = info.networkID

    // Python's `_add_interface` keyword arguments, applied here directly
    // (`Discovery.py:767-776`). A non-transport node leaves the mode at its default rather
    // than adopting the peer as a gateway.
    // The transport this object is attached to, rather than `Reticulum.transportEnabled()`:
    // the global reads through `Reticulum.shared`, and autoconnect answers to the stack that
    // owns it.
    let transportEnabled = transport.transportEnabled
    if let configured = Reticulum.autoconnectInterfaceMode() {
      interface.mode = configured
    } else if transportEnabled {
      interface.mode = Self.acTransportMode
    }
    interface.gravity = Reticulum.autoconnectInterfaceGravity() ?? Self.acGravity
    if Reticulum.autoconnectAnnouncesToInternal() == true {
      interface.announcesToInternal = true
    }
    interface.bitrate = 5_000_000
    if transportEnabled {
      if let target = Reticulum.defaultArTarget() {
        interface.announceRateTarget = TimeInterval(target)
      }
      interface.announceRatePenalty = TimeInterval(Reticulum.defaultArPenalty())
      interface.announceRateGrace = Reticulum.defaultArGrace()
    }

    // A discovered endpoint that published its segment credentials is joined on that
    // segment, which is the whole point of `publish_ifac` (`Discovery.py:753-754`). The same
    // derivation the config path uses, so a discovered peer and a configured one land on
    // identical keys.
    //
    // Nodes that published an unset value sent the string "None", which isn't a credential
    // (`Discovery.py:843-850`).
    let netname = info.ifacNetname.flatMap { $0.isEmpty || $0 == "None" ? nil : $0 }
    let netkey = info.ifacNetkey.flatMap { $0.isEmpty || $0 == "None" ? nil : $0 }
    if netname != nil || netkey != nil {
      interface.ifacNetname = netname
      interface.ifacNetkey = netkey
      Transport.configureIfac(
        on: interface, netname: netname, netkey: netkey, size: interface.ifacSize)
    }

    transport.register(interface: interface)
    try? interface.start()
    monitorInterface(interface)
  }

  /// Whether `info` meets the auto-connect criteria.
  ///
  /// Its announce comes from a transport instance and names an implementation in
  /// `autoconnectImpls` at `autoconnectMinVersion` or later, unless
  /// `autoconnect_unverified_implementations` is set. Mirrors Python
  /// `autoconnect_qualified(info)` (`Discovery.py:782-791`, RNS 1.5.6).
  public func autoconnectQualified(_ info: DiscoveredInterfaceInfo) -> Bool {
    guard info.transport else { return false }
    if Reticulum.shouldAutoconnectUnverifiedImplementations() { return true }
    guard let impl = info.implName, Self.autoconnectImpls.contains(impl) else { return false }
    guard let version = info.version, !version.isEmpty,
      let announced = InterfaceDiscoveryHelpers.versionTuple(version),
      let minimum = InterfaceDiscoveryHelpers.versionTuple(Self.autoconnectMinVersion)
    else { return false }
    return InterfaceDiscoveryHelpers.versionAtLeast(announced, minimum)
  }

  /// `name`, or `name (n)` with the lowest `n` from 2 that no attached interface uses.
  ///
  /// Mirrors Python `autoconnect_interface_name(name)` (`Discovery.py:772-780`).
  public func autoconnectInterfaceName(_ name: String) -> String {
    let names = Set(transport?.interfaces.map(\.name) ?? [])
    guard names.contains(name) else { return name }
    var n = 2
    while names.contains("\(name) (\(n))") { n += 1 }
    return "\(name) (\(n))"
  }

  /// Dial everything already persisted, so a restart doesn't have to re-hear every peer.
  ///
  /// Mirrors Python's `connect_discovered` (`Discovery.py:678-689`).
  public func connectDiscovered() {
    guard Reticulum.shouldAutoconnectDiscoveredInterfaces() else { return }
    for info in listDiscoveredInterfaces(onlyTransport: true) {
      if autoconnectCount() >= Reticulum.maxAutoconnectedInterfaces() { break }
      autoconnect(info)
    }
    initialAutoconnectRan = true
  }

  /// Whether any attached interface already reaches this endpoint.
  ///
  /// Mirrors `interface_exists` (`Discovery.py:700-712`): the autoconnect hash catches one this
  /// object dialled, and the host/port comparison catches one the operator configured by
  /// hand—which carries no hash.
  public func interfaceExists(_ info: DiscoveredInterfaceInfo) -> Bool {
    guard let transport else { return false }
    let hash = endpointHash(info)
    for interface in transport.interfaces {
      if let existing = interface.autoconnectHash, existing == hash { return true }

      guard let reachableOn = info.reachableOn else { continue }
      if let backbone = interface as? BackboneInterface {
        let hostMatch = backbone.host == reachableOn
        let portMatch = info.port == nil || Int(backbone.port) == info.port
        if hostMatch && portMatch { return true }
      }
      if let tcp = interface as? TCPClientInterface {
        let hostMatch = tcp.host == reachableOn
        let portMatch = info.port == nil || Int(tcp.port) == info.port
        if hostMatch && portMatch { return true }
      }
      if let i2p = interface as? I2PInterface, i2p.b32 == reachableOn { return true }
    }
    return false
  }

  /// How many attached interfaces this object dialled.
  ///
  /// Python: `autoconnect_count`.
  public func autoconnectCount() -> Int {
    transport?.interfaces.filter { $0.autoconnectHash != nil }.count ?? 0
  }

  /// How many attached interfaces exist only to bootstrap.
  ///
  /// Python: `bootstrap_interface_count`.
  public func bootstrapInterfaceCount() -> Int {
    transport?.interfaces.filter(\.bootstrapOnly).count ?? 0
  }

  // MARK: - Monitoring

  /// Start watching an auto-connected interface, starting the monitor job on the first one.
  ///
  /// Mirrors `monitor_interface` (`Discovery.py:602-609`).
  public func monitorInterface(_ interface: any Interface) {
    lock.lock()
    if !monitoredInterfaces.contains(where: { $0 === interface }) {
      monitoredInterfaces.append(interface)
    }
    let shouldStart = !monitoringAutoconnects
    if shouldStart {
      monitoringAutoconnects = true
      monitorGeneration &+= 1
    }
    let generation = monitorGeneration
    lock.unlock()

    guard shouldStart else { return }
    DispatchQueue.global(qos: .background).async { [weak self] in
      while true {
        Thread.sleep(forTimeInterval: Self.monitorInterval)
        guard let self else { return }
        self.lock.lock()
        let keepRunning = self.monitoringAutoconnects && self.monitorGeneration == generation
        self.lock.unlock()
        guard keepRunning else { return }
        self.monitorTick()
      }
    }
  }

  /// How many interfaces the monitor job is watching.
  var monitoredInterfaceCount: Int {
    lock.lock()
    defer { lock.unlock() }
    return monitoredInterfaces.count
  }

  /// Stop the monitor job and forget every watched interface.
  public func stopMonitoring() {
    lock.lock()
    monitoringAutoconnects = false
    monitoredInterfaces.removeAll()
    lock.unlock()
  }

  /// One pass of the monitor job: stamp what went down, clear what came back, tear down what
  /// stayed down, and keep the slot count where the operator asked for it.
  ///
  /// Mirrors the body of `__monitor_job` (`Discovery.py:611-668`). Split out from the loop so
  /// it can be driven directly—a job that only runs on a five-second timer is a job no test
  /// observes.
  public func monitorTick() {
    guard let transport else { return }

    lock.lock()
    let watched = monitoredInterfaces
    lock.unlock()

    var detached: [any Interface] = []
    var onlineInterfaces = 0
    let now = Date().timeIntervalSince1970

    let attached = transport.interfaces
    for interface in watched {
      // Detached by hand, with `rnstatus --detach` for instance (RNS 1.5.5,
      // `Discovery.py:668-670`).
      guard attached.contains(where: { $0 === interface }) else {
        Reticulum.log(
          "A monitored auto-connected interface was manually detached, removing from "
            + "monitoring", level: .debug)
        detached.append(interface)
        continue
      }
      if interface.isOnline {
        onlineInterfaces += 1
        if interface.autoconnectDown != nil {
          Reticulum.log(
            "Auto-discovered interface \(interface.name) reconnected",
            level: .notice)
          interface.autoconnectDown = nil
        }
      } else if let downSince = interface.autoconnectDown {
        if now - downSince >= Self.detachThreshold { detached.append(interface) }
      } else {
        Reticulum.log(
          "Auto-discovered interface \(interface.name) disconnected",
          level: .debug)
        interface.autoconnectDown = now
      }
    }

    let maxAutoconnected = Reticulum.maxAutoconnectedInterfaces()
    let freeSlots = max(0, maxAutoconnected - autoconnectCount())
    let reservedSlots = maxAutoconnected / 4

    // A bootstrap interface exists to get a node its first peers. Once it has them, it is
    // one more attached interface carrying the same traffic (`Discovery.py:643-648`).
    if onlineInterfaces >= maxAutoconnected {
      for interface in transport.interfaces where interface.bootstrapOnly {
        Reticulum.log(
          "Tearing down bootstrap-only \(interface.name) since target "
            + "connected auto-discovered interface count has been reached",
          level: .info)
        if !detached.contains(where: { $0 === interface }) { detached.append(interface) }
      }
    }

    // And back the other way: with no peers and no bootstrap interface, a node has no way
    // to find any (`Discovery.py:650-654`).
    if onlineInterfaces == 0, bootstrapInterfaceCount() == 0 {
      Reticulum.log(
        "No auto-discovered interfaces connected, re-enabling bootstrap "
          + "interfaces", level: .notice)
      reenableBootstrapInterfaces?()
    }

    // Top up toward the target, but leave a quarter of the slots free so a peer heard for
    // the first time still has somewhere to land (`Discovery.py:655-661`).
    if initialAutoconnectRan, freeSlots > reservedSlots {
      let candidates = listDiscoveredInterfaces(onlyAvailable: true, onlyTransport: true)
      if let selected = candidates.randomElement(), !interfaceExists(selected) {
        autoconnect(selected)
      }
    }

    for interface in detached { teardownInterface(interface) }
  }

  /// Detach an interface if it's still attached, and stop watching it.
  ///
  /// Mirrors `teardown_interface` (`Discovery.py:721-726`).
  public func teardownInterface(_ interface: any Interface) {
    if let transport, transport.interfaces.contains(where: { $0 === interface }) {
      transport.detach(interface: interface)
    }
    lock.lock()
    monitoredInterfaces.removeAll { $0 === interface }
    lock.unlock()
  }

  /// Compute a stable hash for the network endpoint described by `info`.
  ///
  /// Matches Python `InterfaceDiscovery.endpoint_hash(info)`.
  public func endpointHash(_ info: DiscoveredInterfaceInfo) -> Data {
    var specifier = ""
    if let ron = info.reachableOn { specifier += ron }
    if let port = info.port { specifier += ":\(port)" }
    return Hashes.fullHash(specifier.data(using: .utf8) ?? Data())
  }

  // MARK: - Helpers

  private func statusCode(for status: String) -> Int {
    switch status {
    case Self.statusAvailable: return Self.statusCodeAvailable
    case Self.statusUnknown: return Self.statusCodeUnknown
    default: return Self.statusCodeStale
    }
  }

  // MARK: - Persistence

  private func writeFile(_ info: DiscoveredInterfaceInfo, to url: URL) {
    let packed = MsgPack.encode(packInfo(info))
    try? packed.write(to: url, options: .atomic)
  }

  private func loadFile(at url: URL) -> DiscoveredInterfaceInfo? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    guard case .map(let map) = (try? MsgPack.decode(data)) else { return nil }
    return unpackInfo(map)
  }

  private func packInfo(_ info: DiscoveredInterfaceInfo) -> MsgPack.Value {
    .map(info.persistedPairs())
  }

  private func unpackInfo(_ map: [(MsgPack.Value, MsgPack.Value)]) -> DiscoveredInterfaceInfo? {
    var d: [String: MsgPack.Value] = [:]
    for (k, v) in map {
      if case .string(let key) = k { d[key] = v }
    }
    guard let type = stringVal(d[PersistKey.type]),
      let transport = boolVal(d[PersistKey.transport]),
      let name = stringVal(d[PersistKey.name]),
      let received = doubleVal(d[PersistKey.received]),
      let stamp = bytesVal(d[PersistKey.stamp]),
      let value = doubleVal(d[PersistKey.value]),
      let transportID = stringVal(d[PersistKey.transportID]),
      let networkID = stringVal(d[PersistKey.networkID]),
      let hops = intVal(d[PersistKey.hops]),
      let discovered = doubleVal(d[PersistKey.discovered]),
      let lastHeard = doubleVal(d[PersistKey.lastHeard]),
      let heardCount = intVal(d[PersistKey.heardCount])
    else { return nil }

    var info = DiscoveredInterfaceInfo(
      type: type, transport: transport, name: name,
      received: received, stamp: stamp, value: value,
      transportID: transportID, networkID: networkID, hops: hops,
      latitude: doubleValOpt(d[PersistKey.latitude]),
      longitude: doubleValOpt(d[PersistKey.longitude]),
      height: doubleValOpt(d[PersistKey.height]),
      ifacNetname: stringVal(d[PersistKey.ifacNetname]),
      ifacNetkey: stringVal(d[PersistKey.ifacNetkey]),
      reachableOn: stringVal(d[PersistKey.reachableOn]),
      port: intVal(d[PersistKey.port]),
      frequency: doubleValOpt(d[PersistKey.frequency]),
      bandwidth: doubleValOpt(d[PersistKey.bandwidth]),
      sf: intVal(d[PersistKey.sf]),
      cr: intVal(d[PersistKey.cr]),
      modulation: stringVal(d[PersistKey.modulation]),
      channel: intVal(d[PersistKey.channel]),
      configEntry: stringVal(d[PersistKey.configEntry]),
      discoveryHash: bytesVal(d[PersistKey.discoveryHash]),
      operatorLxmfAddress: stringVal(d[PersistKey.operatorLxmfAddress]),
      implName: stringVal(d[PersistKey.implName]),
      version: stringVal(d[PersistKey.version]),
      dstCost: doubleValOpt(d[PersistKey.dstCost]),
      prCost: doubleValOpt(d[PersistKey.prCost]),
      discovered: discovered, lastHeard: lastHeard, heardCount: heardCount
    )
    info.hasCostInfo = d[PersistKey.dstCost] != nil && d[PersistKey.prCost] != nil
    return info
  }

  // MARK: - Unpack helpers

  private func stringVal(_ v: MsgPack.Value?) -> String? {
    guard let v, case .string(let s) = v else { return nil }
    return s
  }
  private func boolVal(_ v: MsgPack.Value?) -> Bool? {
    guard let v, case .bool(let b) = v else { return nil }
    return b
  }
  private func doubleVal(_ v: MsgPack.Value?) -> TimeInterval? {
    guard let v else { return nil }
    switch v {
    case .double(let d): return d
    case .int(let n): return Double(n)
    case .uint(let n): return Double(n)
    default: return nil
    }
  }
  private func doubleValOpt(_ v: MsgPack.Value?) -> Double? {
    guard let v else { return nil }
    switch v {
    case .double(let d): return d
    case .int(let n): return Double(n)
    case .uint(let n): return Double(n)
    case .nil: return nil
    default: return nil
    }
  }
  private func intVal(_ v: MsgPack.Value?) -> Int? {
    v?.asInt
  }
  private func bytesVal(_ v: MsgPack.Value?) -> Data? {
    guard let v, case .bytes(let d) = v else { return nil }
    return d
  }
}
