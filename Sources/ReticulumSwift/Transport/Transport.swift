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

/// The Transport system.
///
/// Owns interfaces, registered destinations, and a
/// path table populated from received announces. Announces are validated
/// and forwarded; non-announce packets are delivered to any local
/// destination matching the destination hash.
public final class Transport: @unchecked Sendable {

  // MARK: - Constants (mirrors Python Transport class attributes)

  /// Maximum percentage of interface bandwidth used for announce propagation.
  ///
  /// Mirrors Python's `Reticulum.ANNOUNCE_CAP = 2`.
  public static let announceCap: Int = 2

  /// Maximum number of queued announces across all interfaces.
  ///
  /// Mirrors Python's `Reticulum.MAX_QUEUED_ANNOUNCES = 16384`.
  public static let maxQueuedAnnounces: Int = 16384

  /// Lifetime of a queued announce in seconds.
  ///
  /// Mirrors Python's `Reticulum.QUEUED_ANNOUNCE_LIFE = 86400`.
  public static let queuedAnnounceLife: TimeInterval = 86400

  /// Grace period before persist at shutdown (seconds).
  ///
  /// Mirrors Python's `Reticulum.GRACIOUS_PERSIST_INTERVAL = 300`.
  public static let graciousPersistInterval: TimeInterval = 300

  /// Minimum bitrate (bits/second) required for Reticulum to function.
  ///
  /// Mirrors Python's `Reticulum.MINIMUM_BITRATE = 5`.
  public static let minimumBitrate: Int = 5

  /// Resource cache lifetime in seconds.
  ///
  /// Mirrors Python's `Reticulum.RESOURCE_CACHE = 24*60*60`.
  public static let resourceCacheTimeout: TimeInterval = 86400

  /// Background maintenance job interval in seconds.
  ///
  /// Python's global `Reticulum.JOB_INTERVAL = 5*60 = 300`, but Swift's
  /// jobs loop runs every 5 seconds for more responsive sweeps.
  public static let cleanInterval: TimeInterval = 900  // Python: 15*60

  /// Interval between persistent data saves in seconds.
  ///
  /// Mirrors Python's `Reticulum.PERSIST_INTERVAL = 60*60*12`.
  public static let persistInterval: TimeInterval = 43200

  /// Default path expiry: 7 days.
  ///
  /// Python: `Transport.PATHFINDER_E = 60*60*24*7`.
  public static let pathExpiry: TimeInterval = 60 * 60 * 24 * 7
  /// Roaming-mode path expiry: 6 hours.
  ///
  /// Python: `Transport.ROAMING_PATH_TIME = 60*60*6`.
  public static let roamingPathExpiry: TimeInterval = 60 * 60 * 6
  /// Access-point path expiry: 1 day.
  ///
  /// Python: `Transport.AP_PATH_TIME = 60*60*24`.
  public static let apPathExpiry: TimeInterval = 60 * 60 * 24

  /// `path_timeout_from_interface` (`Transport.py:3617-3621`).
  static func pathTimeout(for interface: (any Interface)?) -> TimeInterval {
    switch interface?.mode {
    case .roaming: return roamingPathExpiry
    case .accessPoint: return apPathExpiry
    default: return pathExpiry
    }
  }

  /// How long a never-used path lingers on a transport node.
  ///
  /// Python: `UNUSED_PATH_LINGER`.
  public static let unusedPathLinger: TimeInterval = 60 * 60 * 1.75
  /// How long a never-used path lingers on a leaf node.
  ///
  /// Python: `UNUSED_PATH_LINGER_LEAF`.
  public static let unusedPathLingerLeaf: TimeInterval = 60 * 12
  /// The never-used pool target while used paths stay under ``pathPoolUsedTarget``.
  ///
  /// Python: `PATH_POOL_UNUSED_MAX`.
  public static let pathPoolUnusedMax = 1536
  /// The never-used pool target never drops below this.
  ///
  /// Python: `PATH_POOL_UNUSED_MIN`.
  public static let pathPoolUnusedMin = 512
  /// Each used path past this many lowers the never-used pool target by one.
  ///
  /// Python: `PATH_POOL_USED_TARGET`.
  public static let pathPoolUsedTarget = 2048
  /// Below this bitrate an interface is slow.
  ///
  /// Python: `PATH_SLOW_BITRATE`.
  public static let pathSlowBitrate = 25000
  /// A slow interface's never-used paths linger this many times longer.
  ///
  /// Python: `PATH_SLOW_LINGER_FACTOR`.
  public static let pathSlowLingerFactor: Double = 10
  /// How often the never-used pool is counted.
  ///
  /// Python: `pool_size_check_interval`.
  public static let poolSizeCheckInterval: TimeInterval = 5 * 60
  /// How often the jobs loop runs (seconds).
  public static let jobInterval: TimeInterval = 5
  /// How often the jobs loop invokes `cleanKnownDestinations`.
  ///
  /// Mirrors Python's periodic clean-jobs scheduler in `Reticulum.__clean_caches`
  /// (RNS commit b408699e). Defaults to 1 hour to amortise the table walk.
  public static let knownDestinationsCleanInterval: TimeInterval = 60 * 60
  /// Python's `kd_flush_interval` (`Transport.py:351`).
  public static let knownDestinationsFlushInterval: TimeInterval = 10
  /// Python's `mgmt_announce_interval` (`Transport.py:266`).
  public static let managementAnnounceInterval: TimeInterval = 2 * 60 * 60
  /// Maximum receipts tracked simultaneously.
  public static let maxReceipts: Int = 1024
  /// Maximum number of hops Reticulum transports a packet.
  ///
  /// Python: `Transport.PATHFINDER_M = 128`.
  public static let pathfinderM: Int = 128
  /// Announce retransmit retries.
  ///
  /// Python: `Transport.PATHFINDER_R = 1`.
  public static let pathRequestRetries: Int = 1
  /// Retry grace period in seconds.
  ///
  /// Python: `Transport.PATHFINDER_G = 5`.
  public static let pathfinderG: TimeInterval = 5
  /// Random window for announce rebroadcast jitter.
  ///
  /// Python: `Transport.PATHFINDER_RW = 0.5`.
  public static let pathfinderRW: TimeInterval = 0.5
  /// Timeout for `awaitPath` (seconds).
  ///
  /// Python: `Transport.PATH_REQUEST_TIMEOUT = 15`.
  public static let pathRequestTimeout: TimeInterval = 15
  /// Grace time before a path announcement is made, allows directly reachable
  /// peers to respond first.
  ///
  /// Python: `Transport.PATH_REQUEST_GRACE = 0.4`.
  public static let pathRequestGrace: TimeInterval = 0.4
  /// Extra grace time for roaming-mode interfaces.
  ///
  /// Python: `Transport.PATH_REQUEST_RG = 1.5`.
  public static let pathRequestRG: TimeInterval = 1.5
  /// Gate control timeout for path requests.
  ///
  /// Python: `Transport.PATH_REQUEST_GATE_TIMEOUT = 45`
  ///—RNS 1.5.0 cut it from 120, so a gated client clears in well under half the time.
  public static let pathRequestGateTimeout: TimeInterval = 45
  /// Minimum interval between automated path requests.
  ///
  /// Python: `Transport.PATH_REQUEST_MI = 20`. The jobs loop's link rediscovery doesn't ask for
  /// a path it asked for this recently (`Transport.py:716`, `:894`).
  public static let pathRequestMinInterval: TimeInterval = 20
  /// The most discovery path requests the jobs loop keeps waiting to go out.
  ///
  /// Python: `Transport.max_queued_discovery_prs = 32` (`Transport.py:196`).
  public static let maxQueuedDiscoveryPathRequests = 32
  /// Maximum local rebroadcasts of an announce.
  ///
  /// Python: `Transport.LOCAL_REBROADCASTS_MAX = 2`.
  public static let localRebroadcastsMax: Int = 2

  /// Stale threshold for known destinations already in use (7 days).
  ///
  /// Mirrors Python's `Transport.DESTINATION_TIMEOUT`.
  public static let destinationTimeout: TimeInterval = 60 * 60 * 24 * 7
  /// Linger time for never-used, pathless known destinations (6 minutes).
  ///
  /// Mirrors Python's `Transport.UNUSED_DESTINATION_LINGER`.
  public static let unusedDestinationLinger: TimeInterval = 6 * 60

  /// Hard cap on any stamp cost, keeping 14-byte stamps searchable.
  ///
  /// Python: `Transport.STAMP_COST_CAP = 100` (RNS 1.6.0).
  public static let stampCostCap: Int = 100

  /// Hard cap on a link-request cost.
  ///
  /// Python: `Transport.LINK_COST_CAP = 40`.
  public static let linkCostCap: Int = 40

  // Path responsiveness state values.
  /// Responsiveness of a path that has not been probed yet.
  public static let stateUnknown: UInt8 = 0x00
  /// Responsiveness of a path whose probes went unanswered.
  public static let stateUnresponsive: UInt8 = 0x01
  /// Responsiveness of a path that answered its last probe.
  public static let stateResponsive: UInt8 = 0x02

  /// One route to a destination: next hop, hop count and the announce it was learned from.
  public struct PathEntry: Equatable {
    /// Destination this route leads to.
    public let destinationHash: Data

    /// The interface this route leads through—the value routing resolves.
    ///
    /// The reference stores the interface **object** here (`Transport.py:1639`) and
    /// transmits through it (`:1693`). Names are deliberately not unique: every connection
    /// accepted by one listening interface is named `"Client on <server name>"`
    /// (`TCPInterface.py:590`), so resolving a route by name sends traffic to whichever
    /// peer registered first, whatever the announce said (`bugs/027`).
    ///
    /// **Weak**, so a path can't keep a deregistered interface alive and a route through a
    /// vanished peer stops resolving rather than falling back to a same-named sibling.
    /// Persistence therefore can't store this; it stores `Interface.hash` and resolves it
    /// back through ``Transport/findInterface(fromHash:)`` on load, which is what the
    /// reference does (`:3387-3395`, `:326`).
    public weak var nextHopInterface: (any Interface)?

    /// The interface name captured when this node learned the path, for display only.
    ///
    /// Mirrors the reference's use of the stored object: it's stringified for the path
    /// listing (`Reticulum.py:1532`) and for nothing else. Never resolve a route from this
    ///—that's the preceding defect.
    public let nextHopInterfaceName: String
    /// Hop count of the announce that established this path, as it arrived on the wire.
    ///
    /// Python's path table holds that count plus one, except on a local client's interface
    /// or the interface to a shared instance (`Transport.py:1800`, `:1937-1940`). Report it
    /// through ``Transport/hopsTo(_:)`` or ``Transport/getPathTable(maxHops:)``; routing
    /// compares `pythonHops(of:)`.
    public var hops: UInt8
    /// Wall-clock time the announce backing this route was last heard.
    public var lastHeard: Date
    /// Hash of the identity that signed the announce backing this route.
    public let identityHash: Data
    /// Wall-clock time this path expires.
    ///
    /// Paths older than this are
    /// dropped by `sweepExpiredPaths()`. Matches Python's per-entry
    /// `expires` field (`PATHFINDER_E` = 7 days from announce time).
    public var expires: Date
    /// Transport ID of the next hop along this path.
    ///
    /// Learned from
    /// HEADER_2 announces; used to address forwarded outbound
    /// traffic. `nil` means "use this node's own transport ID".
    public var nextHopTransportID: Data?
    /// Unix timestamp (seconds) extracted from the announce's random hash.
    ///
    /// Used to determine if a newer announce should override a worse-hop path.
    /// Mirrors Python's timebase logic in Transport.announce_emitted().
    public var announceEmittedAt: TimeInterval = 0
    /// Full 32-byte SHA-256 hash of the announce packet that established this path.
    ///
    /// Used to retrieve the cached announce from disk when restoring the path table.
    /// Mirrors Python's `path_table[dst][IDX_PT_PACKET]` = packet_hash field.
    public var cachedAnnounceHash: Data?
    /// Recently heard 10-byte announce random blobs for this destination,
    /// newest last and capped at `Transport.maxRandomBlobs`.
    ///
    /// Mirrors Python's
    /// `path_table[dst][IDX_PT_RANDBLOBS]`. An announce whose random blob is
    /// already present is a replay and is rejected (prevents path forging /
    /// network loops via captured announces).
    public var randomBlobs: [Data] = []
    /// When this path last carried traffic, `nil` if it never has: Python's `IDX_PT_USED`,
    /// where `0` means never (`Transport.py:1618`, `2387`, `2440`).
    ///
    /// A never-used path is culled after ``Transport/unusedPathLinger`` (`:1145`).
    public var used: Date?

    /// A routable path through `nextHopInterface`.
    ///
    /// The display name derives from it, so
    /// the two can never disagree.
    ///
    /// This is the initializer production code uses. There is no name-only production path:
    /// see the guard in `PathTableInterfaceIdentityTests`.
    public init(
      destinationHash: Data,
      nextHopInterface: any Interface,
      hops: UInt8,
      lastHeard: Date,
      identityHash: Data,
      expires: Date? = nil,
      nextHopTransportID: Data? = nil,
      announceEmittedAt: TimeInterval = 0,
      cachedAnnounceHash: Data? = nil,
      randomBlobs: [Data] = []
    ) {
      self.init(
        destinationHash: destinationHash,
        nextHopInterfaceName: nextHopInterface.name,
        hops: hops, lastHeard: lastHeard, identityHash: identityHash,
        expires: expires, nextHopTransportID: nextHopTransportID,
        announceEmittedAt: announceEmittedAt,
        cachedAnnounceHash: cachedAnnounceHash, randomBlobs: randomBlobs)
      self.nextHopInterface = nextHopInterface
    }

    /// A path with a recorded interface *name* and no live interface—**deliberately not
    /// routable**, because routing resolves `nextHopInterface` and there is no name fallback
    /// (`bugs/027`).
    ///
    /// Two legitimate uses: a test that only exercises table bookkeeping (hops, expiry,
    /// responsiveness), and the moment before persistence resolves a stored interface hash
    /// back to an object. Production routing code must use the preceding initializer.
    public init(
      destinationHash: Data,
      nextHopInterfaceName: String,
      hops: UInt8,
      lastHeard: Date,
      identityHash: Data,
      expires: Date? = nil,
      nextHopTransportID: Data? = nil,
      announceEmittedAt: TimeInterval = 0,
      cachedAnnounceHash: Data? = nil,
      randomBlobs: [Data] = []
    ) {
      self.destinationHash = destinationHash
      self.nextHopInterfaceName = nextHopInterfaceName
      self.hops = hops
      self.lastHeard = lastHeard
      self.identityHash = identityHash
      self.expires = expires ?? lastHeard.addingTimeInterval(Transport.pathExpiry)
      self.nextHopTransportID = nextHopTransportID
      self.announceEmittedAt = announceEmittedAt
      self.cachedAnnounceHash = cachedAnnounceHash
      self.randomBlobs = randomBlobs
    }

    /// A path with **no** interface and no name—the state a restored tunnel path is in
    /// until its endpoint reappears.
    ///
    /// Deliberately distinct from the preceding name-only initializer, which records a name that
    /// couldn't be resolved. This one records that there is nothing to resolve *yet*: the
    /// reference restores a tunnel path even when `find_interface_from_hash` finds no interface
    /// (`Transport.py:483`, `:498`) and `handle_tunnel` restores the tunnel's paths onto the
    /// interface the endpoint comes back on (`:2839-2867`). Dropping such paths
    /// instead would make the tunnel table useless in exactly the case it exists for.
    ///
    /// Not routable until attached—same as there, and the same reason
    /// `PathTableInterfaceIdentityTests` forbids production code building a path from a name:
    /// an unroutable path must be visibly unroutable, not one wearing a name that resolves to
    /// somebody else's interface.
    public init(
      unattachedPathTo destinationHash: Data,
      hops: UInt8,
      lastHeard: Date,
      identityHash: Data,
      expires: Date? = nil,
      nextHopTransportID: Data? = nil,
      announceEmittedAt: TimeInterval = 0,
      cachedAnnounceHash: Data? = nil,
      randomBlobs: [Data] = []
    ) {
      self.destinationHash = destinationHash
      self.nextHopInterfaceName = ""
      self.hops = hops
      self.lastHeard = lastHeard
      self.identityHash = identityHash
      self.expires = expires ?? lastHeard.addingTimeInterval(Transport.pathExpiry)
      self.nextHopTransportID = nextHopTransportID
      self.announceEmittedAt = announceEmittedAt
      self.cachedAnnounceHash = cachedAnnounceHash
      self.randomBlobs = randomBlobs
    }

    /// Whether the path has passed its expiry time.
    public var isExpired: Bool { Date() >= expires }

    /// Hand-written because `nextHopInterface` is an existential, which the compiler can't synthesise.
    ///
    /// Interfaces compare by **identity**, which is the whole point of `bugs/027`: two
    /// clients of one server are equal by name and aren't the same route.
    public static func == (lhs: PathEntry, rhs: PathEntry) -> Bool {
      lhs.destinationHash == rhs.destinationHash
        && lhs.nextHopInterface === rhs.nextHopInterface
        && lhs.nextHopInterfaceName == rhs.nextHopInterfaceName
        && lhs.hops == rhs.hops
        && lhs.lastHeard == rhs.lastHeard
        && lhs.identityHash == rhs.identityHash
        && lhs.expires == rhs.expires
        && lhs.nextHopTransportID == rhs.nextHopTransportID
        && lhs.announceEmittedAt == rhs.announceEmittedAt
        && lhs.cachedAnnounceHash == rhs.cachedAnnounceHash
        && lhs.randomBlobs == rhs.randomBlobs
        && lhs.used == rhs.used
    }
  }

  /// Learned routing for an in-flight or active multi-hop link.
  ///
  /// The relay
  /// records which interface saw the LRR (initiator side) and which it
  /// forwarded the LRR onto (responder side); subsequent traffic for the
  /// link is forwarded through whichever interface didn't deliver it.
  public struct LinkRoute: Equatable {
    /// Link this route carries traffic for.
    public let linkID: Data

    /// The two interfaces this relayed link runs between—the values routing resolves.
    ///
    /// The same requirement as `PathEntry.nextHopInterface`, in the link table
    /// (`bugs/027`). Storing names here is the identical defect: two clients accepted by
    /// one `TCPServerInterface` share the name `"Client on <server>"`, so a hairpin relay
    /// between them resolved both sides to whichever registered first—the source—and
    /// `forwardLinkTraffic`'s "which side didn't deliver it" test compared two equal
    /// strings and steered every packet back where it came from.
    ///
    /// Link *establishment* still worked, because the LINKREQUEST is routed through the
    /// path table; only the traffic afterwards was misrouted. That split is why the
    /// failure looked like a resource bug: the link came up, then the transfer stalled.
    ///
    /// Weak, for the same reason as the path table—a route must not keep a
    /// deregistered interface alive, and a vanished peer must stop resolving rather than
    /// falling back to a same-named sibling.
    public weak var initiatorSideInterface: (any Interface)?
    /// Interface the relay forwarded the link request onto.
    public weak var responderSideInterface: (any Interface)?

    /// Display only, never used to resolve a route.
    public let initiatorSideInterfaceName: String
    /// Name of the responder-side interface, for display only.
    public let responderSideInterfaceName: String
    /// Original destination hash from the LINKREQUEST packet.
    ///
    /// Mirrors Python's `link_table[link_id][IDX_LT_DSTHASH]`.
    /// Used by `handleLinkRequestProof` to call `markDestinationUsed`
    /// after a relay node successfully forwards the LRPROOF.
    public let destinationHash: Data
    /// Wall-clock time traffic for this link was last seen.
    public var lastHeard: Date

    /// The path's hop count toward the responder, as Python counts it.
    ///
    /// Python's `link_table[link_id][IDX_LT_REM_HOPS]`: the path's `IDX_PT_HOPS` when the
    /// relay forwarded the request (`Transport.py:2024`, `:2093`), re-balanced from the proof
    /// (`:2632`). A proof or responder-side link packet travels only over this count
    /// (`:2145`, `:2641`).
    public var remainingHops: Int

    /// The link request's hop count on arrival, as Python counts it.
    ///
    /// Python's `link_table[link_id][IDX_LT_HOPS]`: `packet.hops` after the inbound
    /// increment (`Transport.py:1800`, `:2096`). Zero means a local client sent the request,
    /// and one means the initiator is adjacent.
    public var takenHops: Int = 0

    /// When the relay stops waiting for the link request's proof.
    ///
    /// Python's `link_table[link_id][IDX_LT_PROOF_TMO]` (`Transport.py:2061-2062`). An entry
    /// whose proof hasn't validated leaves the table at this time, not at the link timeout
    /// (`Transport.py:884`).
    public var proofTimeout: Date = .distantFuture

    /// Whether a link-request proof for this route has passed signature validation.
    ///
    /// Mirrors Python's `link_table[link_id][IDX_LT_VALIDATED]`, which starts false and is
    /// set at the single point where the relay verifies a proof against the responder's
    /// recalled identity (`Transport.py:2661`). Nothing else may set it: the flag has to
    /// mean "a proof verified", not "a proof arrived", or anything counting validated
    /// routes ends up counting forgeries.
    public var validated: Bool = false

    /// Bytes relayed over this link, Python's `link_table[link_id][IDX_LT_TRXB]`
    /// (`Transport.py:2548`).
    public var traffic: Int = 0

    /// Hand-written because the interface fields are existentials.
    ///
    /// They compare by
    /// **identity**—two clients of one server are equal by name and aren't the same
    /// route, which is the whole point.
    public static func == (lhs: LinkRoute, rhs: LinkRoute) -> Bool {
      lhs.linkID == rhs.linkID
        && lhs.initiatorSideInterface === rhs.initiatorSideInterface
        && lhs.responderSideInterface === rhs.responderSideInterface
        && lhs.initiatorSideInterfaceName == rhs.initiatorSideInterfaceName
        && lhs.responderSideInterfaceName == rhs.responderSideInterfaceName
        && lhs.destinationHash == rhs.destinationHash
        && lhs.lastHeard == rhs.lastHeard
        && lhs.remainingHops == rhs.remainingHops
        && lhs.takenHops == rhs.takenHops
        && lhs.proofTimeout == rhs.proofTimeout
        && lhs.validated == rhs.validated
        && lhs.traffic == rhs.traffic
    }
  }

  /// A tunnel entry: tracks an interface synthesized as a tunnel endpoint
  /// and the paths learned through it.
  ///
  /// Mirrors Python's `Transport.tunnels` table entries.
  public struct TunnelEntry {
    /// Tunnel identifier, the hash of the peer's public key and interface hash.
    public let tunnelID: Data
    /// Interface synthesized as the tunnel endpoint.
    public weak var iface: (any Interface)?
    /// Paths learned through this tunnel, keyed by destination hash.
    public var paths: [Data: PathEntry]
    /// Wall-clock time this tunnel entry expires.
    public var expires: Date
  }

  /// Timeout for tunnel table entries.
  ///
  /// Matches Python `TUNNEL_TIMEOUT` (8 hours).
  public static let tunnelTimeout: TimeInterval = 60 * 60 * 8
  /// How long a tunnel whose interface went away waits for it to reappear.
  ///
  /// Python: `TUNNEL_RECONNECT_WINDOW`.
  public static let tunnelReconnectWindow: TimeInterval = 60 * 10

  /// Per-destination entry in the announce rate table.
  ///
  /// Mirrors Python's rate_entry dict in `Transport.announce_rate_table`.
  struct AnnounceRateEntry {
    var last: TimeInterval  // timestamp of last accepted announce
    var violations: Int  // cumulative violation count
    var blockedUntil: TimeInterval  // if > now, this entry blocks announces
    var timestamps: [TimeInterval]  // recent announce timestamps (capped at MAX_RATE_TIMESTAMPS)
  }

  /// Snapshot of an interface's byte counts used for speed computation.
  ///
  /// Mirrors Python's `transport_traffic_counter` dict on each interface.
  struct SpeedSample {
    var rxBytes: Int
    var txBytes: Int
    /// Announce and path-request byte totals at the same instant.
    ///
    /// Python keeps all six
    /// in the one `transport_traffic_counter` dict (`Transport.py:645-648`) so every
    /// gauge divides by the same interval; splitting them into separate snapshots would
    /// let two rates describe two slightly different windows.
    var announceRxBytes: Int = 0
    var announceTxBytes: Int = 0
    var pathRequestRxBytes: Int = 0
    var pathRequestTxBytes: Int = 0
    var filteredRxBytes: Int = 0
    var timestamp: TimeInterval
  }

  /// The four announce and path-request rates `rnstatus` reads as `arxs`, `atxs`, `prxs`
  /// and `ptxs`, in bits per second.
  public struct AnnounceSpeeds: Sendable, Equatable {
    /// Incoming announce rate in bits per second.
    public var announceRx: Double = 0
    /// Outgoing announce rate in bits per second.
    public var announceTx: Double = 0
    /// Incoming path-request rate in bits per second.
    public var pathRequestRx: Double = 0
    /// Outgoing path-request rate in bits per second.
    public var pathRequestTx: Double = 0
    /// Filtered inbound rate in bits per second, `current_frx_speed`.
    public var filteredRx: Double = 0
    /// Filtered outbound rate in bits per second, `current_ftx_speed`.
    public var filteredTx: Double = 0
  }

  /// Interfaces registered with this transport, in registration order.
  ///
  /// A snapshot: register and deregister change the list on network-callback threads.
  public var interfaces: [Interface] { interfacesLock.withLock { registeredInterfaces } }
  /// Written under both `lock` and `interfacesLock`, and read only through ``interfaces``.
  private var registeredInterfaces: [Interface] = []
  /// Guards `registeredInterfaces`, and is the innermost lock: its holder takes no other.
  ///
  /// Mirrors Python's `Transport.interfaces_lock` (`Transport.py:200`), which `add_interface`,
  /// `remove_interface` and `prioritize_interfaces` take (`:543`, `:549`, `:565`).
  private let interfacesLock = NSLock()

  /// Lowest bitrate (bits/s) among online interfaces, or `nil` before the first successful
  /// computation. `Transport.lowest_interface_bitrate` (`Transport.py:294`), refreshed by
  /// ``prioritizeInterfaces()``.
  ///
  /// Recorded unclamped; ``mediumPathTimeout()`` applies ``minimumBitrate`` at the point of
  /// use, as Python does.
  @Locked public private(set) var lowestInterfaceBitrate: Int?
  /// Destinations registered on this node, keyed by destination hash.
  public private(set) var registeredDestinations: [Data: Destination] = [:]
  /// Known routes, keyed by destination hash.
  public internal(set) var paths: [Data: PathEntry] = [:]
  /// Identities recalled for known destinations, keyed by destination hash.
  public private(set) var knownIdentities: [Data: Identity] = [:]  // by destination hash
  /// When each known identity was last announced.
  ///
  /// Used by `cleanKnownDestinations()`.
  /// Mirrors Python's `Identity.known_destinations[hash][0]` (last_announce field).
  var knownDestinationAnnouncedAt: [Data: Date] = [:]
  /// When each known identity was last used (recalled for outbound). nil = never used.
  ///
  /// Mirrors Python's `Identity.known_destinations[hash][4]` (last_use field, 0 = never).
  var knownDestinationLastUsed: [Data: Date] = [:]
  /// Full hash of the announce packet that taught each identity—`Identity.remember(packet.get_hash(),
  /// …)` (`Identity.py:577`), field 1 of the entry
  /// (`:107`).
  ///
  /// The reference writes this field and never reads it back: every access to a
  /// `known_destinations` entry indexes 0, 2, 3 or 4. It's carried anyway because the entry is
  /// a positional list—a missing field 1 shifts the public key into the slot the reader takes
  /// as app data.
  var knownDestinationPacketHash: [Data: Data] = [:]
  /// Fields 5-7 of a known-destinations entry (RNS 1.6.0, `Identity.py:114`): the announce's
  /// stamp and its value, valid or not, and the link-request cost it announced when valid.
  var knownDestinationStamps: [Data: (stamp: Data?, value: Double?, lrCost: Double?)] = [:]
  /// Destinations explicitly marked as retained—never swept by `cleanKnownDestinations`.
  ///
  /// Mirrors Python's last_use == -1 sentinel.
  var retainedDestinations: Set<Data> = []

  /// Most recent ratchet public key learned per destination, from
  /// announces. 32 bytes each.
  ///
  /// Used so outbound encryption can target
  /// the destination's freshest ratchet (forward secrecy).
  public private(set) var knownRatchets: [Data: Data] = [:]

  /// Wall-clock receive time per learned ratchet.
  ///
  /// Aged out per
  /// `ratchetExpiry`—matches Python's `Identity._remember_ratchet`
  /// / `Identity.get_ratchet` (which discard entries older than
  /// `RATCHET_EXPIRY`).
  public private(set) var knownRatchetTimes: [Data: Date] = [:]

  /// Expiry window for learned ratchets.
  ///
  /// Defaults to 30 days,
  /// matching `Identity.RATCHET_EXPIRY`.
  @Locked public var ratchetExpiry: TimeInterval = 60 * 60 * 24 * 30

  /// Stamping switches and costs, Python's `Transport` class attributes (RNS 1.6.0).
  @Locked public var stamps = StampSettings()

  /// Where this node's own destination stamps persist, Python's `<storagepath>/stamps`.
  ///
  /// Nil keeps stamps in memory only.
  public var stampsDirectory: URL?

  /// Python's stamper thread: one serial queue, so stamp work never runs on a caller's thread.
  private let stampQueue = DispatchQueue(label: "ReticulumSwift.Transport.stamper", qos: .utility)
  /// Guards each destination's `announceTimebase` and `timebaseDeferredWaiting`.
  let timebaseLock = NSLock()

  /// The stamp value an announce received on `interface` needs: the interface's
  /// `destination_cost`, else the transport's (`Interface.py:350-353`).
  func destinationCost(for interface: Interface?) -> Double {
    interface?.destinationCost ?? stamps.destinationCost
  }

  /// The stamp value a path request received on `interface` needs (`Interface.py:355-358`).
  func prCost(for interface: Interface?) -> Double {
    interface?.prCost ?? stamps.prCost
  }

  /// Python's `pr_stamp_cache`: path-request stamps keyed on `dst+tag`, at most 256
  /// (`Transport.py:216-217`).
  private var prStampCache: [Data: Data] = [:]

  /// `PR_LEGACY_LENGTH`, `PR_LENGTH` and `PR_STAMPED_LENGTH` (`Transport.py:3974-3980`).
  static let pathRequestLengths: Set<Int> = [32, 48, 64]

  /// The extension a stamping node adds when it relays an unstamped request
  /// (`Transport.py:3935-3936`).
  static let lenientPathRequestExtension =
    Data([Identity.extPayloadMarker, 0xFF]) + Data(count: Identity.stampLength)

  /// Optional directory where learned ratchets are persisted, one
  /// file per destination (`<dir>/<desthex>`), matching Python's
  /// `<storagepath>/ratchets/<hex>` layout.
  ///
  /// Set by `Reticulum.start`.
  @Locked public var ratchetsDirectory: URL?
  /// RNS 1.6.0's known-destinations database, Python's `Identity.known_destinations_store`.
  ///
  /// `Reticulum.start` opens it for a shared or standalone instance. Nil keeps the legacy
  /// `known_destinations` file and per-destination ratchet files.
  @Locked public var knownDestinationsStore: KnownDestinationsStore?
  /// The shared instance's database, where a local client looks up a ratchet it doesn't
  /// hold (`Identity.py:636-648`).
  @Locked public var sharedKnownDestinationsDatabase: URL?
  /// Established links this node owns, keyed by link ID.
  public private(set) var links: [Data: Link] = [:]  // by link id
  /// Relayed link routes this node forwards, keyed by link ID.
  public private(set) var linkRoutes: [Data: LinkRoute] = [:]  // by link id
  /// Active tunnel entries keyed by tunnel ID (SHA-256 of pubkey+ifaceHash).
  ///
  /// Mirrors Python's `Transport.tunnels` dict.
  public var tunnels: [Data: TunnelEntry] = [:]
  /// Whether `start()` has run and `stop()` has not.
  @Locked public private(set) var isRunning: Bool = false

  /// Unix timestamp of the `start()` call.
  ///
  /// Used to compute transport uptime.
  /// Mirrors Python's `Transport.start_time`.
  /// `start()` is the only production writer; the setter is module-internal so the
  /// traffic sampler can be driven at fixed timestamps without running a jobs loop.
  @Locked public internal(set) var startTime: TimeInterval = 0

  /// An identity the host can attach to its transport.
  ///
  /// Transport reads nothing from it: Python's blackhole source and tunnel signer are
  /// `Transport.identity` (`Transport.py:2767`, `:3995`), ported as `transportIdentity`.
  public var ownerIdentity: Identity?

  /// Optional network identity, used for remote management and interface discovery.
  ///
  /// Once set, nothing can change it (mirrors Python's Transport.network_identity,
  /// which accepts a value only while still unset).
  @Locked public private(set) var networkIdentity: Identity?

  /// Returns whether this node holds a network identity.
  ///
  /// Mirrors Python's `Transport.has_network_identity()`.
  public var hasNetworkIdentity: Bool { networkIdentity != nil }

  /// Set the network identity.
  ///
  /// Only takes effect if not already set.
  /// Mirrors Python's `Transport.set_network_identity(identity)`.
  public func setNetworkIdentity(_ identity: Identity) {
    guard networkIdentity == nil else { return }
    networkIdentity = identity
  }

  /// When `true`, this node relays announces it receives to its other
  /// interfaces (a transport-enabled mesh node).
  ///
  /// When `false`, the node
  /// only originates and consumes announces (an edge node).
  @Locked public var transportEnabled: Bool = true

  /// When `true`, this node attaches as a *client* to an external shared
  /// instance (for example, an `rnsd` daemon over a `LocalInterface`), and that
  /// instance performs all packet filtering/routing on this node's behalf.
  ///
  /// In that
  /// case `filterAndRecord` must not re-filter (mirrors Python's
  /// `if Transport.owner.is_connected_to_shared_instance: return True`).
  /// Defaults to `false` for standalone / embedded transport nodes.
  ///
  /// A local client also reads none of the transport tables and writes none of the state files
  /// in the shared storage directory, which belong to the shared instance. Set it before
  /// `Reticulum.start()`, which reads it.
  @Locked public var isConnectedToSharedInstance: Bool = false

  /// Whether start-up restores the path, tunnel and packet-hashlist tables.
  ///
  /// `Transport.py:340` and `:404-408`.
  var restoresTransportTables: Bool { transportEnabled && !isConnectedToSharedInstance }

  /// Per-instance propagation limit; defaults to `pathfinderM`.
  @Locked public var propagationLimit: UInt8 = UInt8(Transport.pathfinderM)

  /// Python's `HOP_LIMITER`: a packet arriving with this many hops or more is dropped before
  /// the packet filter (`Transport.py:207`, `2022`). `[filter] hop_limiter` sets it.
  public var hopLimiter = Transport.pathfinderM

  /// Python's `required_destinations_only`: announce ingress admits only allowed and
  /// client-wanted destination types (`Transport.py:272`, `2036-2042`).
  public var requiredDestinationsOnly = false

  /// Python's `application_identity`, the requester this application registers its wanted
  /// destination types as (`Transport.py:449`).
  public let applicationIdentity = Identity()

  /// Python's `destination_filters_lock` and the three type tables it guards, keyed by name
  /// hash (`Transport.py:4615-4620`).
  ///
  /// A client type maps to the requesters that want it.
  let destinationFiltersLock = NSLock()
  var blockedDestinationTypes: Set<Data> = []
  var allowedDestinationTypes: Set<Data> = []
  var clientDestinationTypes: [Data: Set<Data>] = [:]

  /// Whether a link-request proof arriving with an unexpected hop count may
  /// correct the path table (after its signature validates).
  ///
  /// RNS 1.4.1's
  /// headline path-convergence feature. Mirrors Python's
  /// `Transport.ALLOW_LINK_PATH_REBALANCE = True`.
  public static var allowLinkPathRebalance: Bool {
    get { allowLinkPathRebalanceStorage.wrappedValue }
    set { allowLinkPathRebalanceStorage.wrappedValue = newValue }
  }
  private static let allowLinkPathRebalanceStorage = Locked<Bool>(wrappedValue: true)

  /// Per-session hop-count obfuscation delta.
  ///
  /// When non-zero, packets that
  /// originate locally (`hops == 0`)—this node's own traffic and traffic relayed for
  /// directly connected local clients—have their hop count rewritten to this
  /// value when injected into the wider network, hiding that they came from
  /// here. `0` disables the feature (the default). Set to a random value in
  /// 2...7 at startup when the `local_hops_delta` config option is enabled.
  /// Mirrors Python's `Transport.local_hops_delta`.
  @Locked public var localHopsDelta: UInt8 = 0

  /// 16-byte random instance id.
  ///
  /// Generated on first access, but can be
  /// overridden before `start()` to restore a persisted identity across
  /// restarts. Matches `Transport.identity.hash` semantics in Python.
  public var transportInstanceID: Data = {
    SecureRandom.bytes(Constants.truncatedHashLength)
  }()

  /// Most-recent validated announce packet keyed by destination hash.
  ///
  /// Used to answer path requests on behalf of remote destinations this
  /// node has a path to. Filled only without a `cacheDirectory`: with one, the packet is on
  /// disk and is read back when a request needs it, as Python does (`Transport.py:4026`).
  public private(set) var cachedAnnounces: [Data: Packet] = [:]

  /// Path responsiveness state per destination hash.
  ///
  /// Mirrors Python's `Transport.path_states` dict.
  private var pathStates: [Data: UInt8] = [:]
  private let pathStatesLock = NSLock()
  /// The first pool count waits a check interval after start (`Transport.py:259-260`).
  private var poolSizeLastChecked = Date()

  /// Reverse lookup table for multi-hop proof forwarding.
  ///
  /// Maps truncated packet hash (16 bytes) → (receiveInterface, outboundInterface).
  /// When Transport forwards a DATA packet, it stores the entry so the resulting
  /// proof can travel back to the originating interface.
  /// Mirrors Python's `Transport.reverse_table`.
  private var reverseTable: [Data: (receiveIface: any Interface, outboundIface: any Interface)] =
    [:]
  private let reverseTableLock = NSLock()

  /// Dedup keys (destination hash + tag) of path requests already processed, in two
  /// generations: Python's `discovery_pr_tags` and `discovery_pr_tags_prev`
  /// (`Transport.py:193-194`). ``rotatePathRequestTags()`` ages them.
  private var pathRequestTags: Set<Data> = []
  private var pathRequestTagsPrev: Set<Data> = []
  /// Size past which the jobs loop starts a new generation: Python's `max_pr_tags`
  /// (`Transport.py:195`).
  public var pathRequestCacheCap: Int = 16000

  /// A destination this node searches for on a peer's behalf, and the peers waiting on that
  /// search.
  ///
  /// Python's `discovery_path_requests` entry (`Transport.py:1879-1881`). `engaged` separates
  /// the two ways an entry comes into being: `true` means this node fanned a request out and
  /// is waiting for an answer, `false` means the entry only records requestors that arrived
  /// while some earlier search was already in flight.
  struct DiscoveryPathRequest {
    let destinationHash: Data
    var timeout: TimeInterval
    var requestingInterfaces: [any Interface]
    var engaged: Bool
  }

  /// Destinations with a search in progress, keyed to when the search started.
  ///
  /// `Transport.inflight_path_requests` (`Transport.py:188`). Registered before the search
  /// starts and cleared the moment this node answers the request, so its only job is to
  /// collapse requests that arrive *during* a search into that one search.
  private var inflightPathRequests: [Data: TimeInterval] = [:]

  /// The peers waiting on each in-progress search.
  ///
  /// `Transport.discovery_path_requests` (`Transport.py:192`). Read by the announce handler,
  /// which replays a matching announce to every recorded interface as a path response.
  private var discoveryPathRequests: [Data: DiscoveryPathRequest] = [:]

  /// When this node last sent a path request for each destination.
  ///
  /// `Transport.path_requests` (`Transport.py:187`). `requestPath` records every request it
  /// sends, including those it forwards for peers, and the jobs loop culls an entry after
  /// ``pathRequestGateTimeout``.
  private var pathRequests: [Data: TimeInterval] = [:]

  /// A path request the jobs loop's link rediscovery waits to send.
  ///
  /// One entry of Python's `Transport.pending_discovery_prs` (`Transport.py:1245`).
  struct QueuedDiscoveryPathRequest {
    /// The destination to ask for.
    let destinationHash: Data
    /// The interface the request skips, or nil to ask on every interface.
    ///
    /// Python's `blocked_if`: the interface a relayed link request arrived on, when the
    /// destination or the initiator was one hop away (`Transport.py:918`, `:940`).
    weak var blockedInterface: (any Interface)?
  }

  /// `Transport.pending_discovery_prs` (`Transport.py:1245`), sent one per
  /// ``discoveryPathRequestTxThrottle``.
  private var pendingDiscoveryPathRequests: [QueuedDiscoveryPathRequest] = []

  /// True while the next send of ``pendingDiscoveryPathRequests`` waits on its throttle.
  ///
  /// Python's `discovery_pr_handle_lock`: one handler drains the queue at a time
  /// (`Transport.py:1248`).
  private var discoveryPathRequestsDraining = false

  /// How long the handler waits before each queued discovery path request.
  ///
  /// Python's `Transport.discovery_pr_tx_throttle = 0.5` (`Transport.py:1242`). Internal and
  /// settable so a test can shorten it.
  var discoveryPathRequestTxThrottle: TimeInterval = 0.5

  /// Destinations of initiator links that closed before activating and that
  /// `unregister(link:)` has already removed.
  ///
  /// Python finds those links still in `pending_links` on its next pass (`Transport.py:699`).
  /// The watchdog's establishment timeout leaves its link registered, so the jobs pass finds
  /// that one in `links`.
  private var closedPendingLinkDestinations: [Data] = []

  /// `Transport.pending_local_path_requests` (`Transport.py:243`): the interface that asked
  /// for a destination on one of this shared instance's local clients.
  ///
  /// `handlePathRequest` records it (`Transport.py:3438-3448`), and the client's path
  /// response goes back to that interface (`Transport.py:2375-2395`).
  private var pendingLocalPathRequests: [Data: WeakInterfaceReference] = [:]

  /// Holds an interface without keeping it alive.
  struct WeakInterfaceReference {
    weak var interface: (any Interface)?
  }

  /// Dedup keys for announces already seen—`destinationHash + randomHash`.
  ///
  /// Bounded to `announceCacheCap` entries (FIFO).
  private var announceCache: [Data] = []
  private var announceCacheSet: Set<Data> = []
  /// Maximum number of announce dedup keys retained.
  public var announceCacheCap: Int = 4096

  /// A forwarded announce pending a single retransmission.
  ///
  /// Mirrors Python's `Transport.announce_table` 9-tuple (`IDX_AT_*`). Swift makes the first
  /// send when it inserts the entry, so an entry holds what Python's holds after its first
  /// jobs-loop send (`Transport.py:778-781`).
  struct AnnounceTableEntry {
    var timestamp: TimeInterval  // IDX_AT_TIMESTAMP—when forwarded
    var retransmitTimeout: TimeInterval  // IDX_AT_RTRNS_TMO—next retry time
    var retries: Int  // IDX_AT_RETRIES
    var hops: Int  // IDX_AT_HOPS—`inboundHops(of:on:)` at receipt
    var packet: Packet  // IDX_AT_PACKET—the received announce
    var localRebroadcasts: Int  // IDX_AT_LCL_RBRD—sibling rebroadcasts heard
    var blockRebroadcasts: Bool  // IDX_AT_BLCK_RBRD—emit as PATH_RESPONSE
    var attachedInterfaceName: String?  // IDX_AT_ATTCHD_IF—restrict retransmit to one iface
    var receivingInterfaceName: String  // iface the announce arrived on (never echoed back)
    var dedupInterfaceNames: Set<String> = []  // IDX_AT_DEDUP_IFS—delivered it again, skipped
  }
  /// Pending announce retransmissions keyed by destination hash.
  ///
  /// Guarded by `lock`.
  private var announceTable: [Data: AnnounceTableEntry] = [:]

  /// Per-interface announce and path-request frequency tracker.
  /// Mirrors Python's Interface.ia_freq_deque and so on
  private var ifaceFreqTrackers: [ObjectIdentifier: InterfaceFreqTracker] = [:]
  /// Guards the `ifaceFreqTrackers` dictionary (not the trackers themselves—each
  /// `InterfaceFreqTracker` is internally synchronized).
  ///
  /// Held alone; a
  /// holder snapshots the tracker reference and releases before calling into it.
  private let trackersLock = NSLock()

  /// Per-interface ingress burst control state.
  /// Mirrors Python's per-interface ic_burst_active, held_announces, and so on
  private var ingressStates: [ObjectIdentifier: IngressControlState] = [:]
  /// Guards `ingressStates`.
  ///
  /// A leaf lock: `processHeldAnnounces` re-enters
  /// `inbound` (which takes `lock`), so a holder must snapshot/select
  /// under this lock, release it, then make the reentrant call—never held
  /// across a callout, and never acquires `lock` while held.
  private let ingressLock = NSLock()

  /// Root directory for the on-disk packet cache (announce sub-cache).
  ///
  /// Mirrors Python's `RNS.Reticulum.cachepath`.
  /// Set by `Reticulum.start()`.
  public var cacheDirectory: URL?

  /// Blackholed identities: identity hash → BlackholeEntry.
  ///
  /// Mirrors Python's `Transport.blackholed_identities` dict.
  public var blackholedIdentities: [Data: BlackholeEntry] = [:]
  /// Guards `blackholedIdentities`.
  ///
  /// Leaf lock—held alone, never across a
  /// callout, never acquires `lock` while held (when both a paths read and a
  /// blackhole read are needed, `lock` is taken and released first).
  let blackholeLock = NSLock()

  /// Guards the pure-metrics bookkeeping that's touched from inbound/outbound
  /// threads and the jobs timer with no relation to routing decisions:
  /// `trafficRxBytes`, `trafficTxBytes`, the packet PHY caches, the per-interface
  /// speed sample/current maps, the aggregate `speedRx`/`speedTx`, and the
  /// announce rate table.
  ///
  /// Leaf lock: never held across a callout, and no holder
  /// acquires `lock`. If both are ever needed, `lock` is the outer lock.
  let metricsLock = NSLock()

  /// Cumulative bytes received across all interfaces (inbound).
  ///
  /// Mirrors Python's `Transport.traffic_rxb`.
  public private(set) var trafficRxBytes: Int = 0
  /// Cumulative bytes transmitted across all interfaces (outbound).
  ///
  /// Mirrors Python's `Transport.traffic_txb`.
  public private(set) var trafficTxBytes: Int = 0
  /// Filtered inbound bytes, Python's `filtered_rxb` (`Transport.py:383-386`).
  public private(set) var filteredRxBytes: Int = 0
  /// Python's `filtered_txb`, which nothing increments (`Transport.py:383-386`).
  public private(set) var filteredTxBytes: Int = 0
  /// Aggregate filtered inbound speed in bits per second, `filtered_speed_rx`.
  public private(set) var filteredSpeedRx: Double = 0
  /// Aggregate filtered outbound speed in bits per second, `filtered_speed_tx`.
  public private(set) var filteredSpeedTx: Double = 0
  /// Received link bytes, `link_rxb` (`Transport.py:2509`).
  public private(set) var linkRxBytes: Int = 0
  /// Transmitted link bytes, `link_txb` (`Transport.py:2545`).
  public private(set) var linkTxBytes: Int = 0
  /// `link_speed_rx` in bits per second over the sampling interval.
  public private(set) var linkSpeedRx: Double = 0
  /// `link_speed_tx` in bits per second over the sampling interval.
  public private(set) var linkSpeedTx: Double = 0

  /// Per-destination announce rate tracking.
  ///
  /// Mirrors Python's `Transport.announce_rate_table`.
  var announceRateTable: [Data: AnnounceRateEntry] = [:]
  /// Maximum announce timestamps kept per destination.
  ///
  /// Mirrors Python's `Transport.MAX_RATE_TIMESTAMPS = 16`.
  public static let maxRateTimestamps: Int = 16
  /// Grace wait before announcing connectivity readiness (seconds).
  ///
  /// Python: `Transport.READY_WAIT = 60`.
  public static let readyWait: TimeInterval = 60
  /// Reverse path table entry lifetime (seconds).
  ///
  /// Python: `Transport.REVERSE_TIMEOUT = 3*60`.
  public static let reverseTimeout: TimeInterval = 3 * 60
  /// Timeout for tunnel-sourced path entries.
  ///
  /// Python: `Transport.TUNNEL_PATH_TIMEOUT = 60*60*8`.
  public static let tunnelPathTimeout: TimeInterval = 60 * 60 * 8
  /// Maximum random blobs kept in memory.
  ///
  /// Python: `Transport.MAX_RANDOM_BLOBS = 64`.
  public static let maxRandomBlobs: Int = 64
  /// Number of random blobs persisted to disk.
  ///
  /// Python: `Transport.PERSIST_RANDOM_BLOBS = 32`.
  public static let persistRandomBlobs: Int = 32

  /// Per-interface last-sampled byte counts and timestamp for speed computation.
  private var ifaceSpeedSamples: [ObjectIdentifier: SpeedSample] = [:]
  /// Per-interface current RX speed (bits/sec).
  ///
  /// Mirrors Python `Interface.current_rx_speed`.
  private var ifaceCurrentRxSpeed: [ObjectIdentifier: Double] = [:]
  /// Per-interface current TX speed (bits/sec).
  ///
  /// Mirrors Python `Interface.current_tx_speed`.
  private var ifaceCurrentTxSpeed: [ObjectIdentifier: Double] = [:]

  /// Per-interface announce and path-request rates, filled by ``sampleInterfaceSpeeds(now:)``.
  ///
  /// Guarded by `metricsLock`, like the two tables above.
  private var ifaceAnnounceSpeeds: [ObjectIdentifier: AnnounceSpeeds] = [:]
  private var lastSampledLinkRxBytes = 0, lastSampledLinkTxBytes = 0
  /// Aggregate RX speed across all interfaces (bits/sec).
  ///
  /// Mirrors Python `Transport.speed_rx`.
  public private(set) var speedRx: Double = 0
  /// Aggregate TX speed across all interfaces (bits/sec).
  ///
  /// Mirrors Python `Transport.speed_tx`.
  public private(set) var speedTx: Double = 0

  // MARK: - Transport-level announce and path-request aggregates
  //
  // Python derives all fourteen in the same pass of `count_traffic_loop` that produces
  // `speedRx`/`speedTx` (`Transport.py:645-671`), which is why they live beside those two
  // and are updated in ``sampleInterfaceSpeeds(now:)`` rather than at each recording site.
  //
  // The byte totals accumulate (`+=`) and the speeds and frequencies are reassigned every
  // pass. Mixing the two up is invisible on a busy node and obvious on an idle one: an
  // accumulating speed keeps climbing after the traffic stops.

  /// Cumulative announce bytes received.
  ///
  /// Mirrors Python `Transport.announce_rxb`.
  public private(set) var announceRxBytes: Int = 0
  /// Cumulative announce bytes transmitted.
  ///
  /// Mirrors Python `Transport.announce_txb`.
  public private(set) var announceTxBytes: Int = 0
  /// Aggregate announce RX speed (bits/sec).
  ///
  /// Python `Transport.announce_speed_rx`.
  public private(set) var announceSpeedRx: Double = 0
  /// Aggregate announce TX speed (bits/sec).
  ///
  /// Python `Transport.announce_speed_tx`.
  public private(set) var announceSpeedTx: Double = 0
  /// Summed incoming announce frequency (Hz).
  ///
  /// Python `Transport.announce_freq_rx`.
  public private(set) var announceFreqRx: Double = 0
  /// Summed outgoing announce frequency (Hz).
  ///
  /// Python `Transport.announce_freq_tx`.
  public private(set) var announceFreqTx: Double = 0
  /// Cumulative path-request bytes received.
  ///
  /// Mirrors Python `Transport.pr_rxb`.
  public private(set) var prRxBytes: Int = 0
  /// Cumulative path-request bytes transmitted.
  ///
  /// Mirrors Python `Transport.pr_txb`.
  public private(set) var prTxBytes: Int = 0
  /// Aggregate path-request RX speed (bits/sec).
  ///
  /// Python `Transport.pr_speed_rx`.
  public private(set) var prSpeedRx: Double = 0
  /// Aggregate path-request TX speed (bits/sec).
  ///
  /// Python `Transport.pr_speed_tx`.
  public private(set) var prSpeedTx: Double = 0
  /// Summed incoming path-request frequency (Hz).
  ///
  /// Python `Transport.pr_freq_rx`.
  public private(set) var prFreqRx: Double = 0
  /// Summed outgoing path-request frequency (Hz).
  ///
  /// Python `Transport.pr_freq_tx`.
  public private(set) var prFreqTx: Double = 0

  /// Packets admitted inbound.
  ///
  /// Mirrors Python `Transport.rx_packets` (`Transport.py:1798`).
  public private(set) var rxPackets: Int = 0
  /// Packets handed to an interface.
  ///
  /// Mirrors Python `Transport.tx_packets`
  /// (`Transport.py:1329`).
  public private(set) var txPackets: Int = 0
  /// Announces received, sent, and path requests received and sent: Python's
  /// `announce_rxc`, `announce_txc`, `pr_rxc` and `pr_txc` (RNS 1.6.0, `Transport.py:379-384`).
  public private(set) var announceRxCount: Int = 0
  /// Announces sent (`Transport.py:1827`).
  public private(set) var announceTxCount: Int = 0
  /// Announces filtered on any interface: Python's `filtered_arxc` (RNS 1.6.1,
  /// `Transport.py:387`).
  public private(set) var filteredAnnounceRxCount: Int = 0
  /// Path requests received (`Transport.py:2132`).
  public private(set) var prRxCount: Int = 0
  /// Path requests sent (`Transport.py:1828`).
  public private(set) var prTxCount: Int = 0
  /// Inbound packets per second over the last sampling interval.
  ///
  /// Python `Transport.rx_pps`.
  public private(set) var rxPPS: Int = 0
  /// Outbound packets per second over the last sampling interval.
  ///
  /// Python `Transport.tx_pps`.
  public private(set) var txPPS: Int = 0

  /// Timestamp of the last packets-per-second sample, or nil before the first one.
  ///
  /// Python keeps this as the loop-local `cts`, initially unset so the first interval is
  /// measured from `Transport.start_time` (`Transport.py:649-650`).
  private var lastPPSSampleTime: TimeInterval? = nil
  private var lastSampledRxPackets: Int = 0
  private var lastSampledTxPackets: Int = 0

  // MARK: - Packet PHY stats cache
  // Mirrors Python's Transport.local_client_rssi_cache / snr_cache / q_cache.
  // Capped at LOCAL_CLIENT_CACHE_MAXSIZE = 512 entries.
  /// Maximum number of entries in each per-packet PHY statistics cache.
  public static let localClientCacheMaxSize: Int = 512
  private var packetRssiCache: [(hash: Data, rssi: Float)] = []
  private var packetSnrCache: [(hash: Data, snr: Float)] = []
  private var packetQCache: [(hash: Data, quality: Float)] = []

  // MARK: - Interface discovery integration
  // Mirrors Python's Transport.interface_announcer / discovery_handler / blackhole_updater.

  /// Active interface-discovery listener.
  ///
  /// Created by `discoverInterfaces(storagePath:...)`.
  /// Mirrors Python `Transport.discovery_handler`.
  public var discoveryHandler: InterfaceDiscovery?

  /// Active interface-discovery announcer, the publish side.
  ///
  /// Created by
  /// `enableDiscovery(stampGenerator:)`. Mirrors Python `Transport.interface_announcer`.
  public var interfaceAnnouncer: InterfaceAnnouncer?

  /// The `AnnounceHandler` registered with this transport for interface discovery.
  ///
  /// Kept so `stopDiscoverInterfaces()` can deregister it.
  public var discoveryAnnounceHandler: InterfaceAnnounceHandler?

  /// Active blackhole-list updater.
  ///
  /// Created by `enableBlackholeUpdater()`.
  /// Mirrors Python `Transport.blackhole_updater`.
  public var blackholeUpdater: BlackholeUpdater?

  // MARK: - Transport identity
  // The transport's own Identity, used for SINGLE management/probe destinations
  // and as the transport instance ID on the wire. Mirrors Python's
  // `Transport.identity`. For a non-transport node (unless
  // `static_transport_identity` is set) this is a fresh ephemeral identity
  // generated at startup—see `internalIdentity` for the persistent one.
  /// Identity this transport signs and announces as.
  @Locked public var transportIdentity: Identity?

  // The persistent on-disk transport identity. Equals `transportIdentity`
  // except when an ephemeral transport identity is in use, in which case this
  // retains the stable identity (used for example, to derive the RPC auth key so it
  // stays constant across runs). Mirrors Python's `Transport._identity` /
  // `Transport.internal_identity()`.
  /// Persistent on-disk transport identity, which survives an ephemeral one.
  public var internalIdentity: Identity?

  // MARK: - Management destinations
  /// Probe destination, present only while probes are enabled.
  @Locked public private(set) var probeDestination: Destination?
  /// Remote management destination, present only while remote management is enabled.
  @Locked public private(set) var remoteManagementDestination: Destination?
  /// Python's `Transport.blackhole_destination`, present only while `publish_blackhole` is on.
  @Locked public private(set) var blackholeDestination: Destination?
  /// Identities permitted to reach the remote management destination.
  @Locked public var remoteManagementAllowed: [Identity] = []

  /// Called for every valid announce this node receives.
  @Locked public var onAnnounceReceived: (@Sendable (Announce.Decoded, any Interface) -> Void)?
  /// Called when a packet is delivered to a locally registered destination.
  @Locked public var onPacketDelivered: (@Sendable (Packet, Destination, any Interface) -> Void)?
  /// Called when a link to a local destination reaches the established state.
  @Locked public var onLinkEstablished: (@Sendable (Link) -> Void)?
  /// Called with the destination hash and link ID of each link request no local destination
  /// answers, before it's relayed or dropped.
  ///
  /// Python has no counterpart. A host relaying for a suspended shared-instance client uses it
  /// to see a call that client can't answer, and ``linkRoute(for:)`` to see whether it was.
  @Locked public var onLinkRequest: (@Sendable (Data, Data) -> Void)?

  /// Fires when a path request lands on a locally registered
  /// destination.
  ///
  /// The host should respond by emitting a fresh signed
  /// announce for that destination on the supplied interface (Transport
  /// doesn't own destination identities, so it can't sign on its own).
  public var onPathRequested: (@Sendable (Data, any Interface) -> Void)?

  /// Externally registered announce handlers (mirrors Python's
  /// `Transport.announce_handlers`).
  ///
  /// Use `register(announceHandler:)`.
  private var announceHandlers: [any AnnounceHandler] = []
  private let announceHandlerLock = NSLock()

  /// Outstanding packet receipts.
  ///
  /// Bounded to `maxReceipts`, swept by the
  /// jobs loop every second. Matches Python's `Transport.receipts`.
  private var receipts: [PacketReceipt] = []
  private let receiptsLock = NSLock()

  /// Per-interface announce queues.
  ///
  /// Keyed by interface name.
  private var announceQueues: [String: AnnounceQueue] = [:]
  private let queueLock = NSLock()

  /// Packet hashlist for replay/loop prevention.
  ///
  /// Two-generation rolling
  /// set—mirrors Python's `packet_hashlist` / `packet_hashlist_prev`. The hashes sit inline in
  /// the set, as Python packs them in byte arrays: each `Data` took about 150 bytes.
  private var packetHashlist: Set<SIMD4<UInt64>> = []
  private var packetHashlistPrev: Set<SIMD4<UInt64>> = []
  private let hashlistLock = NSLock()
  /// Rotate the current hashlist into the previous slot when it reaches
  /// this size.
  ///
  /// Half of Python's 1M default.
  public var hashlistMaxSize: Int = 500_000

  let lock = NSLock()

  // Background jobs timer—nil until `start()`.
  @Locked private var jobsTimer: DispatchSourceTimer?
  /// Last time the jobs loop invoked `cleanKnownDestinations`.
  ///
  /// Used to amortise the sweep at `knownDestinationsCleanInterval` cadence.
  private var lastKnownDestinationsClean: Date = .distantPast
  /// Python's `kd_last_flush` (`Transport.py:356`).
  var lastKnownDestinationsFlush: Date = .distantPast
  /// Python's `last_mgmt_announce` (`Transport.py:265`).
  @Locked var lastManagementAnnounce: TimeInterval = 0
  /// Python's `mgmt_destinations`, in its order (`Transport.py:371`, `:383-384`, `:515`).
  @Locked private(set) var managementDestinations: [Destination] = []
  /// When the jobs loop last culled the packet cache.
  ///
  /// Python's `last_cache_clean` starts at 0.
  private var lastPacketCacheClean: Date = .distantPast

  /// A packet waiting for the drain worker, with the class it queued under.
  struct InboundPacket {
    let packet: Packet
    let interface: any Interface
    let trafficClass: TrafficClass
  }

  /// Whether `start()` brings up the inbound drain worker (`USE_INBOUND_QUEUE`,
  /// `Transport.py:141`).
  ///
  /// Read at `start()`. With no worker running, inbound runs to completion on the receiving
  /// thread, as it does in Python with `USE_INBOUND_QUEUE = False`.
  @Locked public var usesInboundQueue = Transport.useInboundQueue

  /// The queues the drain worker reads, or `nil` while no worker runs.
  private var inboundQueues: InboundQueues<InboundPacket>?
  /// Capacities of `inboundQueues`, per `TrafficClass.rawValue`.
  private var runningInboundQueueLengths: [Int] = []
  private let inboundQueueLock = NSLock()

  /// Creates an unstarted transport with no interfaces or destinations.
  public init() {}

  deinit { inboundQueues?.close() }

  // MARK: - Announce handlers

  /// Register a handler that's called whenever a matching announce arrives.
  ///
  /// Matches Python's `Transport.register_announce_handler`.
  public func register(announceHandler: any AnnounceHandler) {
    announceHandlerLock.lock()
    defer { announceHandlerLock.unlock() }
    announceHandlers.append(announceHandler)
  }

  /// Remove a previously registered announce handler.
  public func deregister(announceHandler: any AnnounceHandler) {
    announceHandlerLock.lock()
    defer { announceHandlerLock.unlock() }
    announceHandlers.removeAll { $0 === announceHandler }
  }

  // MARK: - Path queries

  /// True if this Transport has a known path to `destinationHash`.
  ///
  /// Mirrors Python's `Transport.has_path(destination_hash)`.
  public func hasPath(to destinationHash: Data) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return paths[destinationHash] != nil
  }

  /// Hop count to `destinationHash` as Python counts it, or nil when no path exists.
  ///
  /// Mirrors Python's `Transport.hops_to(destination_hash)`, which returns `IDX_PT_HOPS`
  /// (`Transport.py:3141`): ``pythonHops(of:)``.
  public func hopsTo(_ destinationHash: Data) -> UInt8? {
    lock.lock()
    defer { lock.unlock() }
    return paths[destinationHash].map { UInt8(clamping: pythonHops(of: $0)) }
  }

  /// Python's `Transport.hops_to` in full: the hop count, or ``pathfinderM`` when no path is
  /// known (`Transport.py:3141-3143`).
  ///
  /// Every timeout that scales by hops reads this.
  public func hopsToOrUnknown(_ destinationHash: Data) -> Int {
    hopsTo(destinationHash).map(Int.init) ?? Transport.pathfinderM
  }

  /// The next-hop destination hash (transport ID) for a known path, or nil.
  ///
  /// Mirrors Python's `Transport.next_hop(destination_hash)`.
  public func nextHop(to destinationHash: Data) -> Data? {
    lock.lock()
    defer { lock.unlock() }
    return paths[destinationHash]?.nextHopTransportID
  }

  /// The interface name the next hop is reachable on, or nil if unknown.
  ///
  /// Mirrors Python's `Transport.next_hop_interface(destination_hash)`.
  public func nextHopInterfaceName(for destinationHash: Data) -> String? {
    lock.lock()
    defer { lock.unlock() }
    return paths[destinationHash]?.nextHopInterfaceName
  }

  /// The live `Interface` object for the next hop, or nil.
  ///
  /// Reads the stored object rather than re-resolving a name, matching the reference
  /// (`Transport.py:1639`). Nil once that interface is gone—a route through a vanished peer
  /// must stop resolving, not fall back to a same-named sibling (`bugs/027`).
  public func nextHopInterface(for destinationHash: Data) -> (any Interface)? {
    lock.lock()
    defer { lock.unlock() }
    return paths[destinationHash]?.nextHopInterface
  }

  /// The registered interface whose `Interface.hash` matches, or nil.
  ///
  /// Mirrors Python's `Transport.find_interface_from_hash` (`Transport.py:2580-2585`), used to
  /// resolve a persisted path entry back to a live interface on load.
  public func findInterface(fromHash hash: Data) -> (any Interface)? {
    lock.lock()
    defer { lock.unlock() }
    return interfaces.first { $0.hash == hash }
  }

  /// The `Interface.hash` of every registered interface.
  ///
  /// Mirrors Python's `Transport.interface_hashes()` (`Transport.py:2577`).
  func interfaceHashes() -> Set<Data> {
    lock.lock()
    defer { lock.unlock() }
    return Set(interfaces.map { $0.hash })
  }

  /// Gravity of the interface the current path for `destinationHash` was heard
  /// on, or `nil` when there is no path or the interface is no longer
  /// registered.
  ///
  /// Python reads `Transport.path_table[dst][IDX_PT_RVCD_IF].gravity` off a
  /// stored interface object, so it keeps answering after the interface is
  /// detached. Swift stores the interface *name* in the path entry and
  /// re-resolves it here, which matches Python for every registered interface
  /// and diverges once the interface is gone: Python compares against the dead
  /// interface's gravity, Swift returns `nil` and the caller declines the
  /// takeover. That's the fail-closed direction (a path is never pulled onto
  /// another interface on the strength of a stale gravity reading), and it
  /// follows the same resolve-by-name convention as `nextHopInterface(for:)`.
  ///
  /// **Caller must already hold `lock`.** Python's `announce_gravity == None
  /// or current_gravity == None → should_add = False` maps onto this
  /// returning `nil`.
  private func currentPathGravityLocked(_ destinationHash: Data) -> Int? {
    guard let path = paths[destinationHash] else { return nil }
    return path.nextHopInterface?.gravity
  }

  // MARK: - Interface management

  /// Bring an interface offline.
  ///
  /// The interface stays registered but no longer forwards packets. Python has no counterpart:
  /// its `halt_interface` was a no-op until RNS 1.5.5 removed it.
  /// `Reticulum.detachInterface(named:)` stops and removes an interface as Python does.
  public func halt(interfaceName: String) {
    lock.lock()
    let iface = interfaces.first { $0.name == interfaceName }
    lock.unlock()
    iface?.stop()
  }

  /// Bring a previously halted interface back online.
  ///
  /// Python has no counterpart: its `resume_interface` was a no-op until RNS 1.5.5 removed it.
  public func resume(interfaceName: String) {
    lock.lock()
    let iface = interfaces.first { $0.name == interfaceName }
    lock.unlock()
    try? iface?.start()
  }

  /// Drop all paths that route through `transportHash`.
  ///
  /// Returns count of dropped paths.
  /// Mirrors Python `Reticulum.drop_all_via(transport_hash)`.
  @discardableResult
  public func dropAllPaths(via transportHash: Data) -> Int {
    lock.lock()
    let toRemove = Array(paths.filter { $0.value.nextHopTransportID == transportHash }.keys)
    for k in toRemove { paths.removeValue(forKey: k) }
    lock.unlock()
    return toRemove.count
  }

  /// Drop all queued announce packets from all interface queues.
  ///
  /// Mirrors Python `Transport.drop_announce_queues()`.
  /// Sort registered interfaces by bitrate (descending) so that higher-bandwidth
  /// interfaces are preferred for outbound traffic.
  /// Mirrors Python's `Transport.prioritize_interfaces()`.
  public func prioritizeInterfaces() {
    lock.lock()
    // Python sorts with `list.sort`, which is stable, so interfaces sharing a bitrate keep
    // registration order. Swift's `sort(by:)` isn't stable and this now runs on every jobs
    // pass, so the index is folded into the comparator: without it, same-bitrate interfaces
    // would be reshuffled every five seconds and announce emission order with them.
    let sorted = interfaces.enumerated()
      .sorted { l, r in
        l.element.bitrate == r.element.bitrate
          ? l.offset < r.offset
          : l.element.bitrate > r.element.bitrate
      }
      .map(\.element)
    interfacesLock.withLock { registeredInterfaces = sorted }
    // `if interface.online and interface.bitrate` (`Transport.py:568`)—Python's `bitrate`
    // is falsy for both `None` and `0`, so an interface that hasn't reported one isn't a
    // candidate for "slowest".
    let candidates = sorted.filter { $0.isOnline && $0.bitrate > 0 }.map(\.bitrate)
    // Python's `min()` over an empty generator raises and the `except` leaves the previous
    // value standing (`:569`). Mirrored: a node with nothing online has no paths to resolve
    // either, so clearing it would only make the utilities give up sooner on a dead network.
    if let lowest = candidates.min() { lowestInterfaceBitrate = lowest }
    lock.unlock()
  }

  /// A full round trip for one MTU on the slowest online interface, plus one hop's grace.
  /// `Transport.medium_path_timeout()` (`Transport.py:3205`), new in RNS 1.5.x.
  ///
  /// Returns `0`—not ``Constants/defaultPerHopTimeout``—while no bitrate is known. Every
  /// caller wraps this in `max(timeout, …)`, so zero contributes nothing rather than timing
  /// out immediately.
  public func mediumPathTimeout() -> TimeInterval {
    guard let lowest = lowestInterfaceBitrate else { return 0 }
    let bitrate = Double(max(lowest, Transport.minimumBitrate))
    return 2 * (Double(Constants.mtu) * 8 / bitrate) + Constants.defaultPerHopTimeout
  }

  // MARK: - Path request batching (`inflight_path_requests` / `discovery_path_requests`)

  /// How long this node waits for an answer to a search it started on a peer's behalf.
  ///
  /// `discovery_timeout = max(PATH_REQUEST_TIMEOUT, medium_path_timeout())`
  /// (`Transport.py:3556`). The fixed floor covers an ordinary network; the medium term
  /// stretches the wait to a real round trip when the slowest link is slow enough that 15
  /// seconds would expire before the answer could physically arrive.
  func discoveryPathRequestTimeout() -> TimeInterval {
    max(Transport.pathRequestTimeout, mediumPathTimeout())
  }

  /// Claim `destinationHash` as under search, and report whether the claim is new.
  ///
  /// `if not path_request_inflight: Transport.inflight_path_requests[destination_hash] =
  /// time.time()` (`Transport.py:1867-1868`). Registered eagerly—Python's own comment calls
  /// it "early registration to immediately batch duplicates"—so that a duplicate arriving
  /// while the search runs finds the marker rather than starting a second identical fan-out.
  @discardableResult
  func registerInflightPathRequest(
    _ destinationHash: Data,
    at now: TimeInterval = Date().timeIntervalSince1970
  ) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    if inflightPathRequests[destinationHash] != nil { return false }
    inflightPathRequests[destinationHash] = now
    return true
  }

  /// Release the search claim on `destinationHash`.
  ///
  /// Called from both places Python clears the table: `if answered:` at the tail of
  /// `path_request_handler` (`Transport.py:3595-3599`), and the arrival of a matching announce
  /// (`Transport.py:2478-2481`). Either way the search is over, so the next request for this
  /// destination must be free to start its own.
  func resolveInflightPathRequest(_ destinationHash: Data) {
    lock.lock()
    defer { lock.unlock() }
    inflightPathRequests.removeValue(forKey: destinationHash)
  }

  func inflightPathRequestTimestamp(for destinationHash: Data) -> TimeInterval? {
    lock.lock()
    defer { lock.unlock() }
    return inflightPathRequests[destinationHash]
  }

  func pathRequestTimestamp(for destinationHash: Data) -> TimeInterval? {
    lock.lock()
    defer { lock.unlock() }
    return pathRequests[destinationHash]
  }

  func discoveryPathRequest(for destinationHash: Data) -> DiscoveryPathRequest? {
    lock.lock()
    defer { lock.unlock() }
    return discoveryPathRequests[destinationHash]
  }

  /// Record `interface` as waiting on the search already running for `destinationHash`.
  ///
  /// `Transport.py:1872-1882`. This creates the entry when none exists yet, because an
  /// earlier request may have started the search that set the in-flight marker, and that
  /// request's own entry has since timed out—the two tables have different lifetimes.
  func batchDiscoveryPathRequest(_ destinationHash: Data, on interface: any Interface) {
    lock.lock()
    defer { lock.unlock() }
    if var entry = discoveryPathRequests[destinationHash] {
      // `if not packet.receiving_interface in ...["requesting_interfaces"]`
      // (`Transport.py:1874`). A peer that keeps asking must not multiply the replay it
      // eventually gets.
      guard !entry.requestingInterfaces.contains(where: { $0 === interface }) else { return }
      entry.requestingInterfaces.append(interface)
      discoveryPathRequests[destinationHash] = entry
    } else {
      discoveryPathRequests[destinationHash] = DiscoveryPathRequest(
        destinationHash: destinationHash,
        timeout: Date().timeIntervalSince1970 + discoveryPathRequestTimeout(),
        requestingInterfaces: [interface],
        engaged: false
      )
    }
  }

  /// Claims an active search for `destinationHash` on behalf of `interface`.
  ///
  /// Reports whether some earlier search already holds that claim.
  ///
  /// `Transport.py:3533-3572`. Returning `true` is Python's "There is already a waiting path
  /// request … on behalf of path request" branch: the caller logs and returns rather than
  /// fanning out a second time. Peers batched onto the entry before it became engaged keep
  /// their claim on the answer (`existing_requesting_interfaces`, `:3565-3571`).
  func engageDiscoveryPathRequest(_ destinationHash: Data, on interface: any Interface) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    if discoveryPathRequests[destinationHash]?.engaged == true { return true }
    var requestors = discoveryPathRequests[destinationHash]?.requestingInterfaces ?? []
    if !requestors.contains(where: { $0 === interface }) { requestors.append(interface) }
    discoveryPathRequests[destinationHash] = DiscoveryPathRequest(
      destinationHash: destinationHash,
      timeout: Date().timeIntervalSince1970 + discoveryPathRequestTimeout(),
      requestingInterfaces: requestors,
      engaged: true
    )
    return false
  }

  /// Remove and return the waiting entry for `destinationHash`.
  ///
  /// `discovery_path_requests.pop(packet.destination_hash)` (`Transport.py:2436`)—pop, not
  /// read: the replay answers the entry, so a later announce for the same destination must
  /// not produce a second one.
  func takeDiscoveryPathRequest(_ destinationHash: Data) -> DiscoveryPathRequest? {
    lock.lock()
    defer { lock.unlock() }
    return discoveryPathRequests.removeValue(forKey: destinationHash)
  }

  /// Expire the three path request tables.
  ///
  /// `Transport.py:981-1011` collects the stale keys and `:1097-1120` removes them. The
  /// sent requests and the in-flight markers age on the fixed ``pathRequestGateTimeout``,
  /// each waiting entry on its own deadline, so on a slow network an entry outlives the
  /// marker that created it. A search that nothing ever answers would otherwise block every
  /// later request for that destination for as long as the process runs.
  func sweepPathRequestTables(now: TimeInterval = Date().timeIntervalSince1970) {
    lock.lock()
    defer { lock.unlock() }
    pathRequests = pathRequests.filter { now <= $0.value + Transport.pathRequestGateTimeout }
    inflightPathRequests = inflightPathRequests.filter {
      now <= $0.value + Transport.pathRequestGateTimeout
    }
    discoveryPathRequests = discoveryPathRequests.filter { now <= $0.value.timeout }
  }

  /// The interface waiting for a local client's path response for `destinationHash`.
  func pendingLocalPathRequest(for destinationHash: Data) -> (any Interface)? {
    lock.lock()
    defer { lock.unlock() }
    return pendingLocalPathRequests[destinationHash]?.interface
  }

  /// Whether a request for `destinationHash` waits for a local client's path response.
  func hasPendingLocalPathRequest(for destinationHash: Data) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return pendingLocalPathRequests[destinationHash] != nil
  }

  /// Removes the request waiting for a local client's path response for `destinationHash`,
  /// and returns whether there was one.
  ///
  /// `Transport.pending_local_path_requests.pop(packet.destination_hash)` (`Transport.py:2381`).
  private func takePendingLocalPathRequest(for destinationHash: Data) -> (any Interface)? {
    lock.lock()
    defer { lock.unlock() }
    return pendingLocalPathRequests.removeValue(forKey: destinationHash)?.interface
  }

  /// Drops each waiting local path request whose interface has left.
  ///
  /// `Transport.py:836-847`.
  func sweepPendingLocalPathRequests() {
    lock.lock()
    defer { lock.unlock() }
    let registered = interfaces
    pendingLocalPathRequests = pendingLocalPathRequests.filter { entry in
      guard let iface = entry.value.interface else { return false }
      return registered.contains { $0 === iface }
    }
  }

  /// Starts a new generation of path-request tags once the current one passes the cap
  /// (`Transport.py:849-853`).
  func rotatePathRequestTags() {
    lock.lock()
    defer { lock.unlock() }
    guard pathRequestTags.count > pathRequestCacheCap else { return }
    pathRequestTagsPrev = pathRequestTags
    pathRequestTags = []
  }

  /// Discards every queued announce without sending it.
  public func dropAnnounceQueues() {
    lock.lock()
    announceQueues.removeAll()
    lock.unlock()
  }

  /// Extract the announce emission timestamp from a random blob (bytes 5..9, big-endian).
  ///
  /// Mirrors Python `Transport.timebase_from_random_blob(random_blob)`.
  public static func timebaseFromRandomBlob(_ blob: Data) -> TimeInterval {
    guard blob.count >= 10 else { return 0 }
    var ts: UInt64 = 0
    for i in 5..<10 { ts = (ts << 8) | UInt64(blob[i]) }
    return TimeInterval(ts)
  }

  /// Returns the maximum emission timestamp across multiple random blobs.
  ///
  /// Mirrors Python `Transport.timebase_from_random_blobs(random_blobs)`.
  public static func timebaseFromRandomBlobs(_ blobs: [Data]) -> TimeInterval {
    blobs.reduce(0) { max($0, timebaseFromRandomBlob($1)) }
  }

  /// Returns true if the interface is a local-client interface.
  ///
  /// Mirrors Python `Transport.from_local_client(packet)`—in Swift, callers supply the interface directly.
  public func fromLocalClient(interface iface: any Interface) -> Bool {
    isLocalClientInterface(iface)
  }

  /// Returns true if the interface is one that serves a locally connected
  /// shared-instance client—the SERVER side.
  ///
  /// Mirrors Python
  /// `Transport.is_local_client_interface(interface)`, which is true only for a
  /// per-client connection whose `parent_interface.is_local_shared_instance`
  /// (`Transport.py:3608-3611`). That connection is a `LocalServerClientInterface`, which
  /// conforms to `LocalClientServingInterface`; the listening `PosixTCPServer` doesn't, as
  /// Python's server has no parent.
  ///
  /// NOTE: this is the opposite end from `LocalInterface`. A `LocalInterface` is
  /// *this* node's connection *to* a shared instance (the client side) and is
  /// therefore NOT a local-client interface—see `interfaceToSharedInstance`.
  public func isLocalClientInterface(_ interface: any Interface) -> Bool {
    `interface` is any LocalClientServingInterface
  }

  /// Returns true if the interface is this node's own connection *to* a shared
  /// instance (the client side).
  ///
  /// Mirrors Python
  /// `Transport.interface_to_shared_instance(interface)` (true when the interface
  /// has `is_connected_to_shared_instance`): a ``SharedInstanceClientInterface``.
  public func interfaceToSharedInstance(_ interface: any Interface) -> Bool {
    `interface` is any SharedInstanceClientInterface
  }

  /// Interfaces serving one or more locally connected shared-instance
  /// clients, excluding `excluded` (typically the interface the triggering
  /// packet arrived on).
  ///
  /// Mirrors a non-empty Python `Transport.local_client_interfaces`.
  private func localClientServingInterfaces(excluding excluded: (any Interface)?) -> [any Interface]
  {
    interfaces.filter { iface in
      guard let serving = iface as? any LocalClientServingInterface, serving.clientCount > 0 else {
        return false
      }
      return iface !== excluded
    }
  }

  /// Whether the local hop-count obfuscation delta should be applied when
  /// transmitting `packet` out over `interface`.
  ///
  /// True only for this node's own freshly
  /// originated packets (`hops == 0`) that are addressed to real (single/link)
  /// destinations and leave over a non-local, non-shared-instance interface,
  /// while the feature is enabled and this node isn't behind a shared instance.
  /// Mirrors Python `Transport.should_apply_delta(packet, interface)`.
  func shouldApplyDelta(_ packet: Packet, interface: any Interface) -> Bool {
    !isConnectedToSharedInstance
      && packet.hops == 0
      && localHopsDelta != 0
      && packet.destinationType != .plain
      && packet.destinationType != .group
      && !isLocalClientInterface(interface)
      && !interfaceToSharedInstance(interface)
  }

  /// Return a copy of `packet` with its hop count rewritten to `hops`.
  ///
  /// When
  /// `transportInsert` is true, also promote it to a HEADER_2 transport packet
  /// carrying this instance's transport id (used when obfuscating a locally
  /// originated HEADER_1 announce as it's injected into transport).
  /// Mirrors Python `Transport.mangle_hops(raw, hops, transport_insert)`.
  func mangleHops(_ packet: Packet, hops: UInt8, transportInsert: Bool = false) -> Packet {
    var p = packet
    p.hops = hops
    if transportInsert {
      p.headerType = .type2
      p.transportType = .transport
      p.transportID = transportInstanceID
    }
    return p
  }

  /// `packet.hops` as Python's `inbound` leaves it, the hop count every relay sends.
  ///
  /// See ``pythonInboundHops(_:on:transport:)``.
  func inboundHops(of packet: Packet, on interface: any Interface) -> UInt8 {
    UInt8(
      truncatingIfNeeded: Transport.pythonInboundHops(packet.hops, on: interface, transport: self))
  }

  /// `packet` as Python's `inbound` hands it to a link, a destination or a receipt.
  ///
  /// Python rewrites `packet.hops` on arrival (`Transport.py:1800`, `:1937-1940`), so
  /// `Link.py:204` and `:525` read that count. This port routes on the wire value, so every
  /// packet Transport hands upward passes through here.
  func received(_ packet: Packet, on interface: any Interface) -> Packet {
    var inbound = packet
    inbound.hops = inboundHops(of: packet, on: interface)
    inbound.receivingInterface = interface
    return inbound
  }

  /// Hop count to stamp when relaying `packet` (received on `sourceInterface`)
  /// onward.
  ///
  /// ``inboundHops(of:on:)``, obfuscated to a nonzero `localHopsDelta` when the packet came
  /// from a directly connected local client and isn't staying within the local-client domain.
  /// `staysLocal` is the site-specific "don't obfuscate" condition
  /// (`instance_local_link` for link traffic, `proof_for_local_client` for proofs,
  /// `to_local_client` for data). Mirrors the `packet.hops if not from_local_client or
  /// <staysLocal> or local_hops_delta == 0 else local_hops_delta` idiom in Python
  /// `Transport.inbound()`.
  func relayHops(_ packet: Packet, from sourceInterface: any Interface, staysLocal: Bool) -> UInt8 {
    if localHopsDelta != 0, isLocalClientInterface(sourceInterface), !staysLocal {
      return localHopsDelta
    }
    return inboundHops(of: packet, on: sourceInterface)
  }

  /// Clear transient in-memory queues (held announces, receipts, reverse table).
  ///
  /// Mirrors Python `Transport.void_queues()`.
  public func voidQueues() {
    ingressLock.lock()
    for key in ingressStates.keys { ingressStates[key]?.heldAnnounces.removeAll() }
    ingressLock.unlock()
    receiptsLock.lock()
    receipts.removeAll()
    receiptsLock.unlock()
    reverseTableLock.lock()
    reverseTable.removeAll()
    reverseTableLock.unlock()
  }

  /// Tears down every link and forgets what the shared instance routed, once its connection
  /// closes.
  ///
  /// Mirrors Python's `Transport.shared_connection_disappeared()` (`Transport.py:4404-4417`).
  /// Python's `held_announces` has no counterpart here.
  public func sharedConnectionDisappeared() {
    lock.lock()
    let allLinks = Array(links.values)
    lock.unlock()
    for link in allLinks { try? link.teardown() }
    lock.lock()
    announceTable.removeAll()
    paths.removeAll()
    linkRoutes.removeAll()
    tunnels.removeAll()
    lock.unlock()
    reverseTableLock.lock()
    reverseTable.removeAll()
    reverseTableLock.unlock()
  }

  /// Announces every SINGLE destination, as a path response, to a shared instance the client
  /// reconnected to.
  ///
  /// Mirrors Python's `Transport.shared_connection_reappeared()` (`Transport.py:4419-4423`).
  public func sharedConnectionReappeared() {
    guard isConnectedToSharedInstance else { return }
    lock.lock()
    let destinations = Array(registeredDestinations.values)
    lock.unlock()
    for destination in destinations where destination.kind == .single {
      _ = try? announce(destination: destination, isPathResponse: true)
    }
  }

  /// Tear down all active and pending links, then stop all interfaces.
  ///
  /// Mirrors Python `Transport.detach_interfaces()`. After tearing down
  /// any links, waits 150 ms so the teardown packets can leave the local
  /// transport before the interfaces stop. Mirrors RNS commit 695d4d86.
  public func detachInterfaces() {
    lock.lock()
    let allLinks = links.values.map { $0 }
    lock.unlock()
    var closedLinks = 0
    for link in allLinks {
      do {
        try link.teardown()
        closedLinks += 1
      } catch { /* log and continue */  }
    }
    if closedLinks > 0 { Thread.sleep(forTimeInterval: 0.15) }
    for iface in interfaces { iface.stop() }
  }

  /// Interface statistics snapshot.
  ///
  /// Mirrors the structure returned by
  /// Python's `Reticulum.get_interface_stats()`.
  public struct InterfaceStats {
    /// Interface's configured name.
    public let name: String
    /// Whether the interface is currently online.
    public let isOnline: Bool
    /// Interface bitrate in bits per second.
    public let bitrate: Int
    /// Bytes received since the interface came up.
    public let rxBytes: Int
    /// Bytes sent since the interface came up.
    public let txBytes: Int
    /// Packets received since the interface came up.
    public let rxPackets: Int
    /// Packets sent since the interface came up.
    public let txPackets: Int
    /// Hardware MTU in bytes, or `nil` for interfaces that don't report one.
    public let hwMtu: Int?
    /// Incoming announce frequency in Hz. Mirrors Python `Interface.incoming_announce_frequency()`.
    public let incomingAnnounceFrequency: Double
    /// Outgoing announce frequency in Hz. Mirrors Python `Interface.outgoing_announce_frequency()`.
    public let outgoingAnnounceFrequency: Double
    /// Incoming path-request frequency in Hz. Mirrors Python `Interface.incoming_pr_frequency()`.
    public let incomingPrFrequency: Double
    /// Outgoing path-request frequency in Hz. Mirrors Python `Interface.outgoing_pr_frequency()`.
    public let outgoingPrFrequency: Double
    /// Current RX throughput in bits/sec.
    ///
    /// Mirrors Python `Interface.current_rx_speed`.
    public let currentRxSpeed: Double
    /// Current TX throughput in bits/sec.
    ///
    /// Mirrors Python `Interface.current_tx_speed`.
    public let currentTxSpeed: Double
  }

  /// Aggregate transport-level traffic statistics.
  ///
  /// Mirrors the top-level `rxb`/`txb`/`rxs`/`txs` fields in Python's `Reticulum.get_interface_stats()`.
  public struct TransportStats {
    /// Total bytes received across all interfaces.
    public let trafficRxBytes: Int
    /// Total bytes sent across all interfaces.
    public let trafficTxBytes: Int
    /// Aggregate RX speed (bits/sec).
    ///
    /// Mirrors Python `Transport.speed_rx`.
    public let speedRx: Double
    /// Aggregate TX speed (bits/sec).
    ///
    /// Mirrors Python `Transport.speed_tx`.
    public let speedTx: Double
    /// Announce byte, speed and frequency totals: Python's `arxb`, `atxb`, `arxs`,
    /// `atxs`, `arxf` and `atxf` (`Reticulum.py:1583-1588`).
    public let announceRxBytes: Int
    /// Announce bytes sent.
    public let announceTxBytes: Int
    /// Incoming announce rate in bits per second.
    public let announceSpeedRx: Double
    /// Outgoing announce rate in bits per second.
    public let announceSpeedTx: Double
    /// Incoming announce frequency in Hz.
    public let announceFreqRx: Double
    /// Outgoing announce frequency in Hz.
    public let announceFreqTx: Double
    /// Path-request totals: `prxb`, `ptxb`, `prxs`, `ptxs`, `prxf`, `ptxf`.
    public let prRxBytes: Int
    /// Path-request bytes sent.
    public let prTxBytes: Int
    /// Incoming path-request rate in bits per second.
    public let prSpeedRx: Double
    /// Outgoing path-request rate in bits per second.
    public let prSpeedTx: Double
    /// Incoming path-request frequency in Hz.
    public let prFreqRx: Double
    /// Outgoing path-request frequency in Hz.
    public let prFreqTx: Double
    /// Packets per second over the last sampling interval: `rxpps` and `txpps`.
    public let rxPPS: Int
    /// Packets sent per second over the last sampling interval.
    public let txPPS: Int
    /// `rxpkts`, `txpkts`, `arxpkts`, `atxpkts`, `prxpkts` and `ptxpkts` (RNS 1.6.0,
    /// `Reticulum.py:1823-1828`).
    public let rxPackets: Int
    /// Packets sent.
    public let txPackets: Int
    /// Announces received.
    public let announceRxCount: Int
    /// Announces sent.
    public let announceTxCount: Int
    /// Path requests received.
    public let prRxCount: Int
    /// Path requests sent.
    public let prTxCount: Int
    /// `lrxb`, `ltxb`, `lrxs`, `ltxs`, `frxb`, `ftxb`, `frxs`, `ftxs` (RNS 1.6.1,
    /// `Reticulum.py:1959-1966`).
    public var linkRxBytes = 0, linkTxBytes = 0
    public var linkSpeedRx: Double = 0, linkSpeedTx: Double = 0
    public var filteredRxBytes = 0, filteredTxBytes = 0
    public var filteredSpeedRx: Double = 0, filteredSpeedTx: Double = 0
  }

  /// Returns aggregate transport-level traffic statistics.
  public func getTransportStats() -> TransportStats {
    metricsLock.lock()
    defer { metricsLock.unlock() }
    var stats = TransportStats(
      trafficRxBytes: trafficRxBytes,
      trafficTxBytes: trafficTxBytes,
      speedRx: speedRx,
      speedTx: speedTx,
      announceRxBytes: announceRxBytes,
      announceTxBytes: announceTxBytes,
      announceSpeedRx: announceSpeedRx,
      announceSpeedTx: announceSpeedTx,
      announceFreqRx: announceFreqRx,
      announceFreqTx: announceFreqTx,
      prRxBytes: prRxBytes,
      prTxBytes: prTxBytes,
      prSpeedRx: prSpeedRx,
      prSpeedTx: prSpeedTx,
      prFreqRx: prFreqRx,
      prFreqTx: prFreqTx,
      rxPPS: rxPPS,
      txPPS: txPPS,
      rxPackets: rxPackets,
      txPackets: txPackets,
      announceRxCount: announceRxCount,
      announceTxCount: announceTxCount,
      prRxCount: prRxCount,
      prTxCount: prTxCount
    )
    stats.linkRxBytes = linkRxBytes
    stats.linkTxBytes = linkTxBytes
    stats.linkSpeedRx = linkSpeedRx
    stats.linkSpeedTx = linkSpeedTx
    stats.filteredRxBytes = filteredRxBytes
    stats.filteredTxBytes = filteredTxBytes
    stats.filteredSpeedRx = filteredSpeedRx
    stats.filteredSpeedTx = filteredSpeedTx
    return stats
  }

  /// Returns statistics for all registered interfaces.
  ///
  /// Mirrors Python's `Reticulum.get_interface_stats()`.
  public func getInterfaceStats() -> [InterfaceStats] {
    lock.lock()
    let snapshot = interfaces
    lock.unlock()
    trackersLock.lock()
    let trackers = ifaceFreqTrackers
    trackersLock.unlock()
    return snapshot.map { iface in
      let tracker = trackers[ObjectIdentifier(iface)]
      return InterfaceStats(
        name: iface.name,
        isOnline: iface.isOnline,
        bitrate: iface.bitrate,
        rxBytes: tracker?.counts().rxBytes ?? 0,
        txBytes: iface.txBytes,
        rxPackets: iface.rxPackets,
        txPackets: iface.txPackets,
        hwMtu: iface.hwMtu,
        incomingAnnounceFrequency: tracker?.incomingAnnounceFrequency() ?? 0,
        outgoingAnnounceFrequency: tracker?.outgoingAnnounceFrequency() ?? 0,
        incomingPrFrequency: tracker?.incomingPathRequestFrequency() ?? 0,
        outgoingPrFrequency: tracker?.outgoingPathRequestFrequency() ?? 0,
        currentRxSpeed: currentRxSpeed(for: iface),
        currentTxSpeed: currentTxSpeed(for: iface)
      )
    }
  }

  // MARK: - Announce rate table (mirrors Python Transport.announce_rate_table)

  /// Check whether an announce from `destinationHash` on `interface` warrants blocking
  /// by the per-destination rate limiter.
  ///
  /// Updates the rate table as a side effect.
  /// Returns `false` (not blocked) when `interface.announceRateTarget == nil`.
  /// Mirrors Python's rate_blocked logic in `Transport.inbound` announce handling.
  public func isAnnounceRateBlocked(
    destinationHash: Data,
    interface: any Interface,
    now: TimeInterval = Date().timeIntervalSince1970
  ) -> Bool {
    guard let target = interface.announceRateTarget else { return false }
    metricsLock.lock()
    defer { metricsLock.unlock() }

    guard var entry = announceRateTable[destinationHash] else {
      // First announce—seed the entry, never blocked.
      announceRateTable[destinationHash] = AnnounceRateEntry(
        last: now, violations: 0, blockedUntil: 0, timestamps: [now]
      )
      return false
    }
    entry.timestamps.append(now)
    while entry.timestamps.count > Transport.maxRateTimestamps {
      entry.timestamps.removeFirst()
    }

    let currentRate = now - entry.last

    guard now > entry.blockedUntil else {
      announceRateTable[destinationHash] = entry
      return true  // still within block window
    }
    if currentRate < target {
      entry.violations += 1
    } else {
      entry.violations = max(0, entry.violations - 1)
    }

    guard entry.violations > interface.announceRateGrace else {
      entry.last = now
      announceRateTable[destinationHash] = entry
      return false
    }
    // Block for rateTarget + ratePenalty seconds from the last recorded time.
    entry.blockedUntil = entry.last + target + interface.announceRatePenalty
    announceRateTable[destinationHash] = entry
    return true
  }

  /// Test helper: number of timestamps stored for `destinationHash` in the rate table.
  public func announceRateTimestampCount(for destinationHash: Data) -> Int {
    metricsLock.lock()
    defer { metricsLock.unlock() }
    return announceRateTable[destinationHash]?.timestamps.count ?? 0
  }

  /// Snapshot of a rate table entry for external consumption.
  ///
  /// Mirrors the dict fields returned by Python's `Reticulum.get_rate_table()`.
  public struct RateTableEntry {
    /// Destination the rate entry tracks.
    public var destinationHash: Data
    /// Timestamp of the most recent announce from the destination.
    public var last: TimeInterval
    /// Number of times the destination has exceeded its announce rate.
    public var rateViolations: Int
    /// Timestamp until which announces from the destination are dropped.
    public var blockedUntil: TimeInterval
    /// Timestamps retained for the rate window.
    public var timestamps: [TimeInterval]
  }

  /// Returns a snapshot of the current announce rate table.
  ///
  /// Mirrors Python's `Reticulum.get_rate_table()`.
  public func getRateTable() -> [RateTableEntry] {
    metricsLock.lock()
    defer { metricsLock.unlock() }
    return announceRateTable.map { (hash, entry) in
      RateTableEntry(
        destinationHash: hash,
        last: entry.last,
        rateViolations: entry.violations,
        blockedUntil: entry.blockedUntil,
        timestamps: entry.timestamps
      )
    }
  }

  /// Test helper: directly insert a rate table entry for testing getRateTable().
  func testInjectReceipt(_ receipt: PacketReceipt) {
    receiptsLock.lock()
    defer { receiptsLock.unlock() }
    receipts.append(receipt)
  }

  /// Test helper: number of packet receipts currently tracked.
  func testReceiptCount() -> Int {
    receiptsLock.lock()
    defer { receiptsLock.unlock() }
    return receipts.count
  }

  /// Test helper: seeds the rate table with a single announce at `last`.
  func testInjectRateEntry(for destinationHash: Data, last: TimeInterval) {
    metricsLock.lock()
    defer { metricsLock.unlock() }
    announceRateTable[destinationHash] = AnnounceRateEntry(
      last: last, violations: 0, blockedUntil: 0, timestamps: [last]
    )
  }

  /// Seed a named announce queue so tests can verify `dropAnnounceQueues()` clears it.
  func testInjectAnnounceQueue(interfaceName: String) {
    queueLock.lock()
    defer { queueLock.unlock() }
    if announceQueues[interfaceName] == nil {
      announceQueues[interfaceName] = AnnounceQueue()
    }
  }

  /// Returns `true` if a queue entry exists for the given interface name.
  public func hasAnnounceQueue(for interfaceName: String) -> Bool {
    queueLock.lock()
    defer { queueLock.unlock() }
    return announceQueues[interfaceName] != nil
  }

  // MARK: - Ingress burst control (mirrors Python Interface.should_ingress_limit / hold_announce / process_held_announces)

  /// Checks whether inbound announces on `interface` warrant holding for burst flooding.
  ///
  /// Updates internal burst-active state as a side effect.
  /// Returns `false` when `interface.ingressControl == false`.
  ///
  /// Mirrors Python's `Interface.should_ingress_limit()`.
  public func shouldIngressLimit(
    on interface: any Interface,
    now: TimeInterval = Date().timeIntervalSince1970
  ) -> Bool {
    guard interface.ingressControl else { return false }
    let key = ObjectIdentifier(interface)
    // Lock order: ingressLock > trackersLock > tracker's own lock. The
    // ingressLock covers the read-modify-write on `state` throughout.
    ingressLock.lock()
    defer { ingressLock.unlock() }
    guard var state = ingressStates[key],
      let tracker = tracker(for: interface)
    else { return false }

    let age = now - interface.createdAt.timeIntervalSince1970
    let threshold =
      age < interface.interfaceState.icNewTime
      ? interface.interfaceState.icBurstFreqNew
      : interface.interfaceState.icBurstFreq
    let freq = tracker.incomingAnnounceFrequency(now: now)

    guard state.burstActive else {
      if freq > threshold {
        state.burstActive = true
        state.burstActivated = now
        state.burstSustained = now
        state.heldRelease = now + interface.interfaceState.icBurstPenalty
        ingressStates[key] = state
        return true
      }
      return false
    }
    // Deactivate when frequency drops below threshold AND hold period has elapsed.
    //
    // The deactivating call still returns `true`: in Python the
    // `return True` sits *outside* the deactivation branch, so the call
    // that clears the flag is itself still limited and only the next one
    // passes. Returning false here would let one extra announce through
    // a burst that's only just subsiding.
    //
    // The sample-count gate is `IC_DEQUE_MIN_SAMPLE` (2), not
    // `IC_BURST_MIN_SAMPLES` (6)—that's RNS 1.4.1 commit 48388756,
    // which fixed the burst flag deadlocking on indefinitely: with a 6
    // sample requirement against a deque that a subsiding burst never
    // refills, the flag could only ever clear if *new* announces arrived,
    // which is precisely what it was suppressing.
    //
    // RNS 1.5.1 added the second window, `ic_burst_sustained` (`Interface.py:194`).
    // With only `burstActivated`, a flood that ran for minutes cleared its own flag
    // fifteen seconds after it *started*—the timer measured the leading edge of the
    // event, so the longer the flood, the less of it was actually suppressed.
    // Refreshing `burstSustained` on every above-threshold look moves the window onto
    // the trailing edge: the burst now expires fifteen seconds after the flood stops.
    if freq < threshold
      && now > state.burstActivated + interface.interfaceState.icBurstHold
      && now > state.burstSustained + interface.interfaceState.icBurstHold
    {
      if tracker.incomingAnnounceSampleCount >= InterfaceFreqTracker.minSamples {
        state.burstActive = false
        ingressStates[key] = state
      }
    } else if freq >= threshold {
      // `>=`, where activation below uses `>`. The asymmetry is deliberate upstream:
      // a stream sitting exactly on the threshold isn't enough to *start* a burst
      // but is enough to keep one alive.
      state.burstSustained = now
      ingressStates[key] = state
    }
    return true
  }

  /// Checks whether inbound path requests on `interface` warrant suppression
  /// due to a path-request burst.
  ///
  /// Mirrors Python's `Interface.should_ingress_limit_pr()`.
  public func shouldIngressLimitPR(
    on interface: any Interface,
    now: TimeInterval = Date().timeIntervalSince1970
  ) -> Bool {
    guard interface.ingressControl else { return false }
    let key = ObjectIdentifier(interface)
    ingressLock.lock()
    defer { ingressLock.unlock() }
    guard var state = ingressStates[key],
      let tracker = tracker(for: interface)
    else { return false }

    let age = now - interface.createdAt.timeIntervalSince1970
    let threshold =
      age < interface.interfaceState.icNewTime
      ? interface.interfaceState.icPrBurstFreqNew
      : interface.interfaceState.icPrBurstFreq
    let freq = tracker.incomingPathRequestFrequency(now: now)

    guard state.prBurstActive else {
      if freq > threshold {
        state.prBurstActive = true
        state.prBurstActivated = now
        state.prBurstSustained = now
        state.prBurstCooldown = IngressControlState.icPrBurstCooldown
        ingressStates[key] = state
        return true
      }
      return false
    }
    // As in `shouldIngressLimit`, the deactivating call itself still
    // returns `true`—Python's `return True` is outside this branch.
    //
    // RNS 1.5.1 gave path-request bursts the same trailing-edge hold window as
    // announce bursts (`ic_pr_burst_sustained`) and, on top of it, a cooldown counter
    // (`Interface.py:216-224`). Even once both windows have elapsed and the frequency
    // has fallen, three further quiet evaluations must follow. Unlike the windows the
    // cooldown counts *looks*, not seconds, and any single busy evaluation refills it,
    // so it demands an unbroken run of quiet rather than merely a quiet instant.
    //
    // Note there is no sample-count gate on this side; the announce branch above has
    // one and this never has.
    if freq < threshold
      && now > state.prBurstActivated + interface.interfaceState.icBurstHold
      && now > state.prBurstSustained + interface.interfaceState.icBurstHold
    {
      if state.prBurstCooldown <= 0 {
        state.prBurstActive = false
      } else {
        state.prBurstCooldown -= 1
      }
      ingressStates[key] = state
    } else {
      // The refill is unconditional; only the sustained stamp checks the threshold.
      state.prBurstCooldown = IngressControlState.icPrBurstCooldown
      if freq >= threshold { state.prBurstSustained = now }
      ingressStates[key] = state
    }
    return true
  }

  /// Checks whether outbound path requests on `interface` warrant suppression
  /// due to outgoing frequency exceeding `ecPrFreq`.
  ///
  /// Mirrors Python's
  /// `Interface.should_egress_limit_pr()`.
  public func shouldEgressLimitPR(
    on interface: any Interface,
    now: TimeInterval = Date().timeIntervalSince1970
  ) -> Bool {
    guard interface.egressControl else { return false }
    guard let tracker = tracker(for: interface) else { return false }
    // `preemptive: true` (`Interface.py:243`) counts the request this call is about to
    // authorise, so a stream sitting exactly on the threshold is stopped rather than
    // allowed to cross it.
    let freq = tracker.outgoingPathRequestFrequency(preemptive: true, now: now)
    if freq > interface.ecPrFreq {
      // The floor is `EC_BURST_MIN_SAMPLES` (`Interface.py:246`), which RNS 1.5.1 renamed
      // from `IC_BURST_MIN_SAMPLES` and dropped from 6 to 2. It happens to equal the
      // 2-sample minimum that makes a frequency computable at all, but remains a separate
      // knob—see `IngressControlState.ecBurstMinSamples`.
      return tracker.outgoingPathRequestSampleCount >= IngressControlState.ecBurstMinSamples
    }
    return false
  }

  /// Hold `packet` on `interface` for deferred replay when burst ends.
  ///
  /// Newer packets for the same destination overwrite older ones.
  /// Capped at `interface.interfaceState.icMaxHeldAnnounces`.
  ///
  /// Mirrors Python's `Interface.hold_announce(packet)`.
  public func holdAnnounce(_ packet: Packet, destinationHash: Data, on interface: any Interface) {
    // Don't hold announces that are already at (or one below) the maximum
    // propagation distance—replaying them later would push them past the
    // hop limit, so they'd drop anyway. Python (RNS 1.3.8):
    //   if announce_packet.hops >= RNS.Transport.PATHFINDER_M-1: return
    // Every outcome but a new entry counts as filtered (`Interface.py:297-306`).
    guard Int(packet.hops) < Transport.pathfinderM - 1 else {
      notifyFilteredAnnounce(on: interface)
      return
    }
    let key = ObjectIdentifier(interface)
    ingressLock.lock()
    guard var state = ingressStates[key] else {
      ingressLock.unlock()
      return
    }
    var held = false
    if let index = state.heldAnnounces.firstIndex(where: { $0.destinationHash == destinationHash })
    {
      // The most recent copy replaces the held one and keeps its place.
      state.heldAnnounces[index].packet = packet
    } else if state.heldAnnounces.count < interface.interfaceState.icMaxHeldAnnounces {
      state.heldAnnounces.append((destinationHash, packet))
      held = true
    }
    ingressStates[key] = state
    ingressLock.unlock()
    if !held { notifyFilteredAnnounce(on: interface) }
  }

  /// Release the lowest-hop held announce on `interface` if the release timer has elapsed
  /// and the interface is no longer in burst mode.
  ///
  /// Returns the released packet or nil.
  ///
  /// Mirrors Python's `Interface.process_held_announces()`.
  @discardableResult
  public func processHeldAnnounces(
    for interface: any Interface,
    now: TimeInterval = Date().timeIntervalSince1970
  ) -> Packet? {
    let key = ObjectIdentifier(interface)
    // A held announce that can no longer update its path is culled (`Interface.py:316-336`).
    // The prefilter reads the path table, so the candidates are found outside ingressLock.
    ingressLock.lock()
    let heldSnapshot = ingressStates[key]?.heldAnnounces ?? []
    ingressLock.unlock()
    var cull: [Data] = []
    for held in heldSnapshot {
      lock.lock()
      let pathEntry = paths[held.destinationHash]
      lock.unlock()
      if let pathEntry, !announcePrefilter(held.packet, on: interface, pathEntry: pathEntry) {
        cull.append(held.destinationHash)
      }
    }
    // Do the whole select-and-remove under ingressLock, then RELEASE it before
    // re-injecting: inbound re-enters the transport (and takes `lock` /
    // ingressLock again), so holding ingressLock across it would deadlock.
    var released: Packet? = nil
    ingressLock.lock()
    if var state = ingressStates[key],
      !state.heldAnnounces.isEmpty, now > state.heldRelease
    {
      // Check current frequency is below threshold before releasing.
      let age = now - interface.createdAt.timeIntervalSince1970
      let threshold =
        age < interface.interfaceState.icNewTime
        ? interface.interfaceState.icBurstFreqNew
        : interface.interfaceState.icBurstFreq
      let freq = tracker(for: interface)?.incomingAnnounceFrequency(now: now) ?? 0
      if freq < threshold {
        state.heldAnnounces.removeAll { cull.contains($0.destinationHash) }
        ingressStates[key] = state
        // The first held of the fewest-hop announces (`Interface.py:331-333`).
        var selected: Int? = nil
        var minHops = Transport.pathfinderM
        for (index, held) in state.heldAnnounces.enumerated()
        where Int(held.packet.hops) < minHops {
          minHops = Int(held.packet.hops)
          selected = index
        }
        if let selected {
          released = state.heldAnnounces.remove(at: selected).packet
          state.heldRelease = now + interface.interfaceState.icHeldReleaseInterval
          ingressStates[key] = state
        }
      }
    }
    ingressLock.unlock()

    // Re-inject the packet into the transport pipeline (outside ingressLock), as
    // `TC_INGRESS_LIMITED` (`Interface.py:296`).
    if let released {
      // `Interface.py:341` passes no `no_accounting`, so the release is counted again.
      let accepted = inbound(released, from: interface, trafficClass: .ingressLimited)
      accountInbound((try? released.packedBytes())?.count ?? 0, on: interface, accepted: accepted)
    }
    return released
  }

  /// Number of held announces on `interface`.
  ///
  /// Test helper.
  public func heldAnnounceCount(for interface: any Interface) -> Int {
    ingressLock.lock()
    defer { ingressLock.unlock() }
    return ingressStates[ObjectIdentifier(interface)]?.heldAnnounces.count ?? 0
  }

  /// Returns the ingress control state for `interface`, or nil if not yet created.
  ///
  /// Mirrors Python's per-interface `ic_burst_active` and so on fields.
  public func ingressState(for interface: any Interface) -> IngressControlState? {
    ingressLock.lock()
    defer { ingressLock.unlock() }
    return ingressStates[ObjectIdentifier(interface)]
  }

  /// Returns the number of queued announces for `interface`, or nil if no queue exists.
  ///
  /// Mirrors Python's `len(interface.announce_queue)`.
  public func announceQueueCount(for interface: any Interface) -> Int? {
    queueLock.lock()
    defer { queueLock.unlock() }
    return announceQueues[interface.name]?.count
  }

  /// Force-set the `heldRelease` timestamp for `interface`.
  ///
  /// Test helper.
  public func forceHeldRelease(for interface: any Interface, to timestamp: TimeInterval) {
    let key = ObjectIdentifier(interface)
    ingressLock.lock()
    defer { ingressLock.unlock() }
    guard var state = ingressStates[key] else { return }
    state.heldRelease = timestamp
    ingressStates[key] = state
  }

  // MARK: - Per-interface speed tracking (mirrors Python count_traffic_loop)

  /// Sample current byte counts for all interfaces and compute per-interface and
  /// aggregate RX/TX speeds (bits/sec).
  ///
  /// Call this from the jobs loop or a dedicated
  /// periodic job. Mirrors Python's `Transport.count_traffic_loop`.
  ///
  /// - Parameter now: Injection point for testing; defaults to `Date().timeIntervalSince1970`.
  public func sampleInterfaceSpeeds(now: TimeInterval = Date().timeIntervalSince1970) {
    // Snapshot the interface list under `lock`, then mutate all speed/traffic
    // metrics under `metricsLock` (never both held at once).
    lock.lock()
    let snapshot = interfaces
    lock.unlock()
    // Read the announce and path-request totals before taking `metricsLock`: `counts()`
    // acquires `trackersLock` and then the tracker's own lock, and the sampling pass is
    // the only place that would otherwise nest the three.
    // The four frequency queries prune their deque, so they mutate the tracker and take
    // the same lock `counts()` does. Read them here, in the same pass, so the aggregate
    // frequencies describe the same instant as the byte counters beside them.
    let counters = snapshot.map {
      iface -> (any Interface, InterfaceFreqTracker.Counts?, (Double, Double, Double, Double)) in
      let tr = tracker(for: iface)
      let freqs = (
        tr?.incomingAnnounceFrequency(now: now) ?? 0,
        tr?.outgoingAnnounceFrequency(now: now) ?? 0,
        tr?.incomingPathRequestFrequency(now: now) ?? 0,
        tr?.outgoingPathRequestFrequency(now: now) ?? 0
      )
      return (iface, tr?.counts(), freqs)
    }
    metricsLock.lock()
    defer { metricsLock.unlock() }
    var totalRxSpeed: Double = 0
    var totalTxSpeed: Double = 0
    // Python's `arxs`/`atxs`/`prxs`/`ptxs` and `iafreq`/`oafreq`/`ipfreq`/`opfreq`
    // accumulators, reset at the top of every pass (`Transport.py:598-600`).
    var totalAnnounceRxSpeed: Double = 0
    var totalAnnounceTxSpeed: Double = 0
    var totalPrRxSpeed: Double = 0
    var totalPrTxSpeed: Double = 0
    var totalAnnounceRxFreq: Double = 0
    var totalAnnounceTxFreq: Double = 0
    var totalPrRxFreq: Double = 0
    var totalPrTxFreq: Double = 0
    var totalFilteredRxSpeed: Double = 0
    for (iface, counts, freqs) in counters {
      // `if interface.parent_interface == None: if interface.is_local_shared_instance:
      // continue` (`Transport.py:780-781`): a spawned interface's bytes reach its parent.
      if (iface as? any SpawnedInterface)?.spawningInterface != nil
        || iface is any LocalClientServingInterface
      {
        continue
      }
      totalAnnounceRxFreq += freqs.0
      totalAnnounceTxFreq += freqs.1
      totalPrRxFreq += freqs.2
      totalPrTxFreq += freqs.3
      let key = ObjectIdentifier(iface)
      let currentRx = counts?.rxBytes ?? 0
      let currentTx = iface.txBytes
      let sample = SpeedSample(
        rxBytes: currentRx, txBytes: currentTx,
        announceRxBytes: counts?.announceRxBytes ?? 0,
        announceTxBytes: counts?.announceTxBytes ?? 0,
        pathRequestRxBytes: counts?.pathRequestRxBytes ?? 0,
        pathRequestTxBytes: counts?.pathRequestTxBytes ?? 0,
        filteredRxBytes: counts?.filteredRxBytes ?? 0,
        timestamp: now)
      if let prior = ifaceSpeedSamples[key] {
        let tsDiff = now - prior.timestamp
        guard tsDiff > 0 else { continue }
        let rxDiff = currentRx - prior.rxBytes
        let txDiff = currentTx - prior.txBytes
        let rxSpeed = Double(rxDiff) * 8.0 / tsDiff  // bits/sec
        let txSpeed = Double(txDiff) * 8.0 / tsDiff
        ifaceCurrentRxSpeed[key] = rxSpeed
        ifaceCurrentTxSpeed[key] = txSpeed
        // Same interval, same bytes*8/seconds—Python computes all six together
        // (`Transport.py:618-623`). Assigned every pass, including a quiet one, so
        // an idle interface reads zero instead of holding its last rate.
        func rate(_ current: Int, _ previous: Int) -> Double {
          Double(current - previous) * 8.0 / tsDiff
        }
        let speeds = AnnounceSpeeds(
          announceRx: rate(sample.announceRxBytes, prior.announceRxBytes),
          announceTx: rate(sample.announceTxBytes, prior.announceTxBytes),
          pathRequestRx: rate(sample.pathRequestRxBytes, prior.pathRequestRxBytes),
          pathRequestTx: rate(sample.pathRequestTxBytes, prior.pathRequestTxBytes),
          filteredRx: rate(sample.filteredRxBytes, prior.filteredRxBytes))
        ifaceAnnounceSpeeds[key] = speeds
        totalRxSpeed += rxSpeed
        totalTxSpeed += txSpeed
        totalAnnounceRxSpeed += speeds.announceRx
        totalAnnounceTxSpeed += speeds.announceTx
        totalPrRxSpeed += speeds.pathRequestRx
        totalPrTxSpeed += speeds.pathRequestTx
        // The byte totals take the same interval diffs the speeds are derived from,
        // so `arxb` and `arxs` can never describe different traffic.
        announceRxBytes += sample.announceRxBytes - prior.announceRxBytes
        announceTxBytes += sample.announceTxBytes - prior.announceTxBytes
        prRxBytes += sample.pathRequestRxBytes - prior.pathRequestRxBytes
        prTxBytes += sample.pathRequestTxBytes - prior.pathRequestTxBytes
        totalFilteredRxSpeed += speeds.filteredRx
        filteredRxBytes += sample.filteredRxBytes - prior.filteredRxBytes
        // `traffic_rxb += rxb`, `traffic_txb += txb` (`Transport.py:847-848`).
        trafficRxBytes += rxDiff
        trafficTxBytes += txDiff
      }
      ifaceSpeedSamples[key] = sample
    }
    speedRx = totalRxSpeed
    speedTx = totalTxSpeed
    announceSpeedRx = totalAnnounceRxSpeed
    announceSpeedTx = totalAnnounceTxSpeed
    prSpeedRx = totalPrRxSpeed
    prSpeedTx = totalPrTxSpeed
    announceFreqRx = totalAnnounceRxFreq
    announceFreqTx = totalAnnounceTxFreq
    prFreqRx = totalPrRxFreq
    prFreqTx = totalPrTxFreq
    filteredSpeedRx = totalFilteredRxSpeed
    filteredSpeedTx = 0
    samplePacketRates(now: now)
  }

  /// Recompute ``rxPPS``/``txPPS`` from the packet counters.
  ///
  /// Mirrors `Transport.py:647-658`. The first interval runs from `start_time`, every later
  /// one from the previous sample, so the reading always describes the interval just ended
  /// rather than the node's lifetime average.
  ///
  /// Callers must hold `metricsLock`.
  private func samplePacketRates(now: TimeInterval) {
    // `if not Transport.start_time: rpps = 0; tpps = 0`—with no start time there is no
    // interval to divide by, and no baseline is recorded either.
    guard startTime > 0 else {
      rxPPS = 0
      txPPS = 0
      linkSpeedRx = 0
      linkSpeedTx = 0
      return
    }
    let since = lastPPSSampleTime ?? startTime
    let elapsed = now - since
    guard elapsed > 0 else { return }
    // Python's `int(round(x))` is round-half-to-even; Swift's `rounded()` rounds half
    // away from zero, which disagrees on every exact .5 a two-second sample can produce.
    rxPPS = Int((Double(rxPackets - lastSampledRxPackets) / elapsed).rounded(.toNearestOrEven))
    txPPS = Int((Double(txPackets - lastSampledTxPackets) / elapsed).rounded(.toNearestOrEven))
    lastPPSSampleTime = now
    lastSampledRxPackets = rxPackets
    lastSampledTxPackets = txPackets
    // `lrxs = (Transport.link_rxb - lrxb)*8 / td` (`Transport.py:840-843`).
    linkSpeedRx = Double(linkRxBytes - lastSampledLinkRxBytes) * 8 / elapsed
    linkSpeedTx = Double(linkTxBytes - lastSampledLinkTxBytes) * 8 / elapsed
    lastSampledLinkRxBytes = linkRxBytes
    lastSampledLinkTxBytes = linkTxBytes
  }

  /// Current RX speed for `interface` in bits/sec.
  ///
  /// Mirrors Python's `Interface.current_rx_speed`.
  public func currentRxSpeed(for interface: any Interface) -> Double {
    metricsLock.lock()
    defer { metricsLock.unlock() }
    return ifaceCurrentRxSpeed[ObjectIdentifier(interface)] ?? 0
  }

  /// Current TX speed for `interface` in bits/sec.
  ///
  /// Mirrors Python's `Interface.current_tx_speed`.
  public func currentTxSpeed(for interface: any Interface) -> Double {
    metricsLock.lock()
    defer { metricsLock.unlock() }
    return ifaceCurrentTxSpeed[ObjectIdentifier(interface)] ?? 0
  }

  /// Current announce RX rate for `interface` in bits/sec.
  ///
  /// Mirrors Python's `Interface.current_arx_speed`.
  public func currentAnnounceRxSpeed(for interface: any Interface) -> Double {
    announceSpeeds(for: interface).announceRx
  }

  /// Current announce TX rate for `interface` in bits/sec.
  ///
  /// Mirrors Python's `Interface.current_atx_speed`.
  public func currentAnnounceTxSpeed(for interface: any Interface) -> Double {
    announceSpeeds(for: interface).announceTx
  }

  /// Current path-request RX rate for `interface` in bits/sec.
  ///
  /// Mirrors Python's `Interface.current_prx_speed`.
  public func currentPathRequestRxSpeed(for interface: any Interface) -> Double {
    announceSpeeds(for: interface).pathRequestRx
  }

  /// Current path-request TX rate for `interface` in bits/sec.
  ///
  /// Mirrors Python's `Interface.current_ptx_speed`.
  public func currentPathRequestTxSpeed(for interface: any Interface) -> Double {
    announceSpeeds(for: interface).pathRequestTx
  }

  /// All four rates under one lock acquisition, so a caller reporting them together
  /// describes a single sampling interval.
  public func announceSpeeds(for interface: any Interface) -> AnnounceSpeeds {
    metricsLock.lock()
    defer { metricsLock.unlock() }
    return ifaceAnnounceSpeeds[ObjectIdentifier(interface)] ?? AnnounceSpeeds()
  }

  // MARK: - Interface frequency notifications (mirrors Python Interface.received_announce / sent_announce and so on)

  /// Notify that `interface` received an announce.
  ///
  /// Mirrors Python's `interface.received_announce()` call in `Transport.inbound`.
  public func notifyIncomingAnnounce(on interface: any Interface, size: Int = 0) {
    tracker(for: interface)?.recordIncomingAnnounce(size: size)
    metricsLock.lock()
    announceRxCount += 1
    metricsLock.unlock()
  }

  /// Notify that `interface` filtered an announce, Python's `Interface.filtered_announce`
  /// (`Interface.py:359-363`).
  public func notifyFilteredAnnounce(on interface: any Interface) {
    tracker(for: interface)?.recordFilteredAnnounce()
    metricsLock.lock()
    filteredAnnounceRxCount += 1
    metricsLock.unlock()
  }

  /// Overload accepting an explicit timestamp—used by tests and internally.
  public func notifyIncomingAnnounce(
    on interface: any Interface, at t: TimeInterval,
    size: Int = 0
  ) {
    tracker(for: interface)?.recordIncomingAnnounce(size: size, at: t)
  }

  /// Notify that `interface` sent an announce.
  ///
  /// Mirrors Python's `interface.sent_announce()` call in `Transport.outbound`.
  public func notifyOutgoingAnnounce(on interface: any Interface, size: Int = 0) {
    tracker(for: interface)?.recordOutgoingAnnounce(size: size)
    metricsLock.lock()
    announceTxCount += 1
    metricsLock.unlock()
  }

  /// Notifies that `interface` sent an announce at `t`.
  public func notifyOutgoingAnnounce(
    on interface: any Interface, at t: TimeInterval,
    size: Int = 0
  ) {
    tracker(for: interface)?.recordOutgoingAnnounce(size: size, at: t)
  }

  /// Notify that `interface` received a path request.
  ///
  /// Mirrors Python's `interface.received_path_request()` call.
  public func notifyIncomingPathRequest(on interface: any Interface, size: Int = 0) {
    tracker(for: interface)?.recordIncomingPathRequest(size: size)
    metricsLock.lock()
    prRxCount += 1
    metricsLock.unlock()
  }

  /// Notifies that `interface` received a path request at `t`.
  public func notifyIncomingPathRequest(
    on interface: any Interface, at t: TimeInterval,
    size: Int = 0
  ) {
    tracker(for: interface)?.recordIncomingPathRequest(size: size, at: t)
  }

  /// Notify that `interface` sent a path request.
  ///
  /// Mirrors Python's `interface.sent_path_request()` call.
  public func notifyOutgoingPathRequest(on interface: any Interface, size: Int = 0) {
    tracker(for: interface)?.recordOutgoingPathRequest(size: size)
    metricsLock.lock()
    prTxCount += 1
    metricsLock.unlock()
  }

  /// Notifies that `interface` sent a path request at `t`.
  public func notifyOutgoingPathRequest(
    on interface: any Interface, at t: TimeInterval,
    size: Int = 0
  ) {
    tracker(for: interface)?.recordOutgoingPathRequest(size: size, at: t)
  }

  /// Mirrors Python's `interface.protocol_violation()` (`Transport.py:1646` and eight
  /// further call sites).
  ///
  /// Python's helper also logs at `LOG_DEBUG` and returns `None` so
  /// the caller can `return interface.protocol_violation(...)`; here the callers already
  /// return on their own, so this only counts.
  public func notifyProtocolViolation(on interface: any Interface) {
    tracker(for: interface)?.recordProtocolViolation()
  }

  /// Mirrors Python's `interface.ifac_violation()` (`Transport.py:1715` and four others).
  public func notifyIfacViolation(on interface: any Interface) {
    tracker(for: interface)?.recordIfacViolation()
  }

  /// Mirrors Python's `interface.packet_filter_hit()` (`Transport.py:1795`).
  public func notifyPacketFilterHit(on interface: any Interface) {
    tracker(for: interface)?.recordPacketFilterHit()
  }

  /// The announce, path-request and violation counters for `interface`, or all zeroes
  /// when it is not registered.
  ///
  /// Read by `InterfaceStatsPayload`.
  public func interfaceCounts(for interface: any Interface) -> InterfaceFreqTracker.Counts {
    tracker(for: interface)?.counts()
      ?? InterfaceFreqTracker.Counts(
        announceRxBytes: 0, announceTxBytes: 0,
        announceRxCount: 0, announceTxCount: 0,
        pathRequestRxBytes: 0, pathRequestTxBytes: 0,
        pathRequestRxCount: 0, pathRequestTxCount: 0,
        protocolViolations: 0, ifacViolations: 0,
        packetFilterHits: 0, filteredAnnounceRxCount: 0)
  }

  /// Incoming announce frequency (Hz) for the given interface.
  public func incomingAnnounceFrequency(for interface: any Interface) -> Double {
    tracker(for: interface)?.incomingAnnounceFrequency() ?? 0
  }

  /// Outgoing announce frequency (Hz) for the given interface.
  public func outgoingAnnounceFrequency(for interface: any Interface) -> Double {
    tracker(for: interface)?.outgoingAnnounceFrequency() ?? 0
  }

  /// Incoming path-request frequency (Hz) for the given interface.
  public func incomingPathRequestFrequency(for interface: any Interface) -> Double {
    tracker(for: interface)?.incomingPathRequestFrequency() ?? 0
  }

  /// Outgoing path-request frequency (Hz) for the given interface.
  ///
  /// `preemptive` counts the request the caller is about to send; see
  /// ``InterfaceFreqTracker/outgoingPathRequestFrequency(preemptive:now:)``. It defaults to
  /// `false` so reporting paths (ifstats) keep quoting the frequency actually observed—only
  /// the egress limiter asks the forward-looking question.
  public func outgoingPathRequestFrequency(
    for interface: any Interface,
    preemptive: Bool = false,
    now: TimeInterval = Date().timeIntervalSince1970
  ) -> Double {
    tracker(for: interface)?.outgoingPathRequestFrequency(preemptive: preemptive, now: now) ?? 0
  }

  /// Look up the frequency tracker for `interface` under `trackersLock`, then
  /// release the lock before the caller touches the (internally synchronized)
  /// tracker—so `trackersLock` is never held across a callout.
  private func tracker(for interface: any Interface) -> InterfaceFreqTracker? {
    trackersLock.lock()
    defer { trackersLock.unlock() }
    return ifaceFreqTrackers[ObjectIdentifier(interface)]
  }

  // MARK: - Management utilities

  /// Returns a snapshot of the path table for display/export.
  ///
  /// Mirrors Python's `Reticulum.get_path_table(max_hops:)`.
  public struct PathTableEntry {
    /// Destination this path leads to.
    public let destinationHash: Data
    /// Python's `path_table[dst][1]` (`received_from`), which is **never None**:
    /// Transport.py:1772-1796 stores `packet.transport_id` when the announce carried
    /// one and `packet.destination_hash` when it didn't. `rnpath -t` calls
    /// `prettyhexrep(path["via"])` unguarded, so a null here is a TypeError in the
    /// Python client, not an empty column—hence non-optional.
    public let via: Data
    /// Hop count from this node to the destination as Python counts it, `IDX_PT_HOPS`.
    public let hops: UInt8
    /// Name of the interface the path was learned on.
    public let interfaceName: String
    /// Wall-clock time the path was last heard.
    public let lastHeard: Date
    /// Wall-clock time the path expires.
    public let expires: Date
    /// The destination's last announce stamp value, `known_destinations[dst][6]`: 0 when it
    /// carried none, nil for a destination with no known identity (`Reticulum.py:1881-1888`).
    public var value: Double? = nil
    /// When the path last carried traffic, `path_table[dst][7]`; nil when never used.
    public var used: Date? = nil
    /// The link-request cost the destination announced, `known_destinations[dst][7]`.
    public var lrCost: Double? = nil
    /// `interface.get_hash()` (RNS 1.6.1, `Reticulum.py:2050`).
    public var interfaceHash: Data? = nil
    /// `get_path_state` (RNS 1.6.1, `Reticulum.py:2051`).
    public var state: UInt8? = nil
  }

  /// Returns the path table, optionally limited to routes within `maxHops`.
  ///
  /// Hop counts, and the `maxHops` filter, are Python's (`Reticulum.py:1737-1740`):
  /// ``pythonHops(of:)``.
  public func getPathTable(maxHops: UInt8? = nil) -> [PathTableEntry] {
    pathStatesLock.lock()
    let states = pathStates
    pathStatesLock.unlock()
    lock.lock()
    defer { lock.unlock() }
    // Python publishes `str(receiving_interface)`—the display name, "LocalInterface
    // [56156]"—where a path entry stores only the interface's short config name here.
    // Resolving at the producer means every consumer of the table (the RPC path_table,
    // the /path request handler, and rnpath running in-process) reports the same string
    // Python would.
    let displayNames = Dictionary(
      interfaces.map { ($0.name, $0.displayName) },
      uniquingKeysWith: { first, _ in first })
    return paths.values.compactMap { path in
      let hops = UInt8(clamping: pythonHops(of: path))
      guard hops <= (maxHops ?? .max) else { return nil }
      let interfaceName = displayNames[path.nextHopInterfaceName] ?? path.nextHopInterfaceName
      var entry = PathTableEntry(
        destinationHash: path.destinationHash,
        // `nextHopTransportID` is nil exactly when the announce carried no
        // transport id, which is the case where Python falls back to the
        // destination's own hash.
        via: path.nextHopTransportID ?? path.destinationHash,
        hops: hops,
        // Fall back to the stored short name when nothing holds that name—a
        // path restored from disk can outlive the interface that heard it.
        interfaceName: interfaceName,
        lastHeard: path.lastHeard,
        expires: path.expires,
        value: knownIdentities[path.destinationHash] == nil
          ? nil : knownDestinationStamps[path.destinationHash]?.value ?? 0,
        used: path.used,
        lrCost: knownDestinationStamps[path.destinationHash]?.lrCost ?? nil
      )
      entry.interfaceHash = Hashes.fullHash(Data(interfaceName.utf8))
      entry.state = states[path.destinationHash] ?? Transport.stateUnknown
      return entry
    }
  }

  /// The path table's size and how many of its paths never carried traffic, Python's
  /// `Transport.path_pool_counts()` (RNS 1.6.0, `Transport.py:3565-3569`).
  public func pathPoolCounts() -> (total: Int, unused: Int) {
    lock.lock()
    defer { lock.unlock() }
    return (paths.count, paths.values.filter { $0.used == nil }.count)
  }

  /// Returns the number of entries in the link table.
  ///
  /// Mirrors Python's `Transport.link_count()`, which is `len(Transport.link_table)`
  /// (`Transport.py:3211`). The link table holds one entry per link this node *relays*, so
  /// the count measures transit load. A link this node terminates never enters it—those live
  /// in `links`, and `activeLinks` reports them.
  ///
  /// This used to return `links.values.filter { $0.status == .active }.count`, which is a
  /// different quantity and, on a transport node carrying traffic for others, an unrelated
  /// one. `rnstatus` prints the value as "N entries in link table"
  /// (`rnstatus.py:711`), so a two-node setup that relayed nothing still claimed one entry.
  public func getLinkCount() -> Int {
    lock.lock()
    defer { lock.unlock() }
    return linkRoutes.count
  }

  /// Returns the number of link-table entries whose link-request proof this node validated.
  ///
  /// The quantity Python's `Transport.active_link_count()` (`Transport.py:3215`) means to
  /// report. Its own expression doesn't:
  /// `sum(1 for e in (True for entry in Transport.link_table if entry[IDX_LT_VALIDATED]))`
  /// iterates a dict, so `entry` is a link ID and `entry[7]` is that ID's eighth byte rather
  /// than the validated flag. It reports roughly 255 of every 256 entries as active however
  /// many the relay verified, which makes reproducing it worse than useless—`rnstatus` shows
  /// the number to an operator, and a number that tracks nothing is worse than no number.
  ///
  /// `validated` is set at exactly one place, where `handleLinkRequestProof` checks the
  /// signature, so this counts verified proofs rather than arrived ones.
  public func getActiveLinkCount() -> Int {
    lock.lock()
    defer { lock.unlock() }
    return linkRoutes.values.filter { $0.validated }.count
  }

  /// Returns all active links as an array.
  ///
  /// Mirrors Python's `Transport.active_links` list.
  public var activeLinks: [Link] {
    lock.lock()
    defer { lock.unlock() }
    return links.values.filter { $0.status == .active }
  }

  // MARK: - Packet PHY stats cache

  /// Accept either hash width for a PHY-cache lookup.
  ///
  /// The caches are keyed by the *truncated* 16-byte packet hash, but Python keys its
  /// equivalents by the full 32-byte `packet.packet_hash` (Transport.py:1500/1507/1514)
  /// and a Python `rnprobe` therefore asks a Swift daemon over RPC with 32 bytes. Since
  /// the truncated hash is by definition the first 16 bytes of the full one, narrowing
  /// the key here makes both spellings resolve without changing what's stored.
  private static func phyCacheKey(_ packetHash: Data) -> Data {
    packetHash.count > Constants.truncatedHashLength
      ? packetHash.prefix(Constants.truncatedHashLength)
      : packetHash
  }

  /// Returns the cached RSSI for a packet hash, or nil if not in cache.
  ///
  /// Mirrors Python's `Reticulum.get_packet_rssi(packet_hash)`.
  public func getPacketRssi(packetHash: Data) -> Float? {
    let key = Transport.phyCacheKey(packetHash)
    metricsLock.lock()
    defer { metricsLock.unlock() }
    return packetRssiCache.last(where: { $0.hash == key })?.rssi
  }

  /// Returns the cached SNR for a packet hash, or nil if not in cache.
  ///
  /// Mirrors Python's `Reticulum.get_packet_snr(packet_hash)`.
  public func getPacketSnr(packetHash: Data) -> Float? {
    let key = Transport.phyCacheKey(packetHash)
    metricsLock.lock()
    defer { metricsLock.unlock() }
    return packetSnrCache.last(where: { $0.hash == key })?.snr
  }

  /// Returns the cached quality for a packet hash, or nil if not in cache.
  ///
  /// Mirrors Python's `Reticulum.get_packet_q(packet_hash)`.
  public func getPacketQ(packetHash: Data) -> Float? {
    let key = Transport.phyCacheKey(packetHash)
    metricsLock.lock()
    defer { metricsLock.unlock() }
    return packetQCache.last(where: { $0.hash == key })?.quality
  }

  // MARK: - Path responsiveness

  /// Mark a known path as unresponsive.
  ///
  /// Returns true if the path exists.
  /// Mirrors Python's `Transport.mark_path_unresponsive`.
  @discardableResult
  public func markPathUnresponsive(for destinationHash: Data) -> Bool {
    lock.lock()
    let exists = paths[destinationHash] != nil
    lock.unlock()
    guard exists else { return false }
    pathStatesLock.lock()
    pathStates[destinationHash] = Transport.stateUnresponsive
    pathStatesLock.unlock()
    return true
  }

  /// Mark a known path as responsive, refreshing its timestamp, expiry and use time.
  ///
  /// Returns true if the path exists. Only an event that proves the destination live
  /// should call this (`Transport.py:3632-3646`).
  @discardableResult
  public func markPathResponsive(for destinationHash: Data) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return markPathResponsiveLocked(destinationHash)
  }

  /// ``markPathResponsive(for:)`` for a caller holding `lock`.
  private func markPathResponsiveLocked(_ destinationHash: Data) -> Bool {
    guard var entry = paths[destinationHash] else { return false }
    let now = Date()
    entry.lastHeard = now
    entry.expires = now.addingTimeInterval(Transport.pathTimeout(for: entry.nextHopInterface))
    entry.used = now
    paths[destinationHash] = entry
    pathStatesLock.lock()
    pathStates[destinationHash] = Transport.stateResponsive
    pathStatesLock.unlock()
    return true
  }

  private func markPathUsed(_ destinationHash: Data) {
    lock.lock()
    paths[destinationHash]?.used = Date()
    lock.unlock()
  }

  /// Reset responsiveness state to unknown.
  ///
  /// Mirrors Python's `Transport.mark_path_unknown_state`.
  @discardableResult
  public func markPathUnknownState(for destinationHash: Data) -> Bool {
    lock.lock()
    let exists = paths[destinationHash] != nil
    lock.unlock()
    guard exists else { return false }
    pathStatesLock.lock()
    pathStates[destinationHash] = Transport.stateUnknown
    pathStatesLock.unlock()
    return true
  }

  /// Returns true if the path is explicitly marked as unresponsive.
  ///
  /// Mirrors Python's `Transport.path_is_unresponsive`.
  public func pathIsUnresponsive(to destinationHash: Data) -> Bool {
    pathStatesLock.lock()
    defer { pathStatesLock.unlock() }
    return pathStates[destinationHash] == Transport.stateUnresponsive
  }

  /// The path's responsiveness state, ``stateUnknown`` when none is recorded.
  ///
  /// Mirrors Python's `Transport.get_path_state` (`Transport.py:3884-3885`).
  public func pathState(for destinationHash: Data) -> UInt8 {
    pathStatesLock.lock()
    defer { pathStatesLock.unlock() }
    return pathStates[destinationHash] ?? Transport.stateUnknown
  }

  /// Block until a path to `destinationHash` exists, or the timeout
  /// expires.
  ///
  /// Sends a path request when no path exists.
  /// Mirrors Python's `Transport.await_path`.
  ///
  /// - Parameters:
  ///   - destinationHash: 16-byte destination hash to resolve.
  ///   - timeout: Seconds to wait before giving up. Defaults to `pathRequestTimeout`.
  ///   - onInterface: Optional interface to send the path request on.
  /// - Returns: `true` when a path turns up, `false` when the timeout expires.
  public func awaitPath(
    to destinationHash: Data,
    timeout: TimeInterval = Transport.pathRequestTimeout,
    onInterface: (any Interface)? = nil
  ) -> Bool {
    if hasPath(to: destinationHash) { return true }
    try? requestPath(for: destinationHash, onInterface: onInterface)
    let deadline = Date().addingTimeInterval(timeout)
    while !hasPath(to: destinationHash), Date() < deadline {
      Thread.sleep(forTimeInterval: 0.05)
    }
    return hasPath(to: destinationHash)
  }

  // MARK: - Path / latency utilities

  /// Returns the bitrate of the outgoing interface for the next hop to
  /// `destinationHash`, or nil when no path exists.
  ///
  /// Mirrors Python's `Transport.next_hop_interface_bitrate`.
  public func nextHopInterfaceBitrate(for destinationHash: Data) -> Int? {
    guard let iface = nextHopInterface(for: destinationHash) else { return nil }
    return iface.bitrate > 0 ? iface.bitrate : nil
  }

  /// Returns the per-bit transmission latency (seconds/bit) for the next-hop interface.
  ///
  /// Mirrors Python's `Transport.next_hop_per_bit_latency(destination_hash)`.
  public func nextHopPerBitLatency(for destinationHash: Data) -> Double? {
    guard let bitrate = nextHopInterfaceBitrate(for: destinationHash), bitrate > 0 else {
      return nil
    }
    return 1.0 / Double(bitrate)
  }

  /// Returns the per-byte transmission latency (seconds/byte) for the next-hop interface.
  ///
  /// Mirrors Python's `Transport.next_hop_per_byte_latency(destination_hash)`.
  public func nextHopPerByteLatency(for destinationHash: Data) -> Double? {
    guard let perBit = nextHopPerBitLatency(for: destinationHash) else { return nil }
    return perBit * 8
  }

  /// Returns the hardware MTU for the next-hop interface if the interface
  /// supports MTU auto-configuration or has a fixed MTU, otherwise nil.
  ///
  /// Mirrors Python's `Transport.next_hop_interface_hw_mtu`.
  public func nextHopInterfaceHwMtu(for destinationHash: Data) -> Int? {
    guard let iface = nextHopInterface(for: destinationHash) else { return nil }
    guard iface.autoconfigureMtu || iface.fixedMtu else { return nil }
    return iface.hwMtu
  }

  /// Returns the estimated first-hop timeout for a path to `destinationHash`.
  ///
  /// Falls back to `Constants.defaultPerHopTimeout` when no bitrate is available.
  /// Mirrors Python's `Transport.first_hop_timeout`.
  public func firstHopTimeout(for destinationHash: Data) -> TimeInterval {
    guard let bitrate = nextHopInterfaceBitrate(for: destinationHash), bitrate > 0 else {
      return Constants.defaultPerHopTimeout
    }
    let perByteLatency = 8.0 / Double(bitrate)
    return Double(Constants.mtu) * perByteLatency + Constants.defaultPerHopTimeout
  }

  /// Returns the extra proof timeout added to a forwarded link request based on
  /// the receiving interface's bitrate.
  ///
  /// Returns 0 when interface is nil or bitrate is 0.
  /// Mirrors Python's `Transport.extra_link_proof_timeout`.
  public static func extraLinkProofTimeout(for interface: (any Interface)?) -> TimeInterval {
    guard let iface = interface, iface.bitrate > 0 else { return 0.0 }
    return (8.0 / Double(iface.bitrate)) * Double(Constants.mtu)
  }

  // MARK: - Identity recall

  /// Return the Identity associated with `destinationHash`, if a previous
  /// announce carried it.
  ///
  /// Mirrors Python's `Identity.recall`.
  public func recall(identity destinationHash: Data) -> Identity? {
    lock.lock()
    defer { lock.unlock() }
    return knownIdentities[destinationHash]
  }

  /// Return the app data from the most recent announce for `destinationHash`,
  /// if any.
  ///
  /// Mirrors Python's `Identity.recall_app_data`.
  public func recallAppData(forDestination destinationHash: Data) -> Data? {
    lock.lock()
    defer { lock.unlock() }
    return knownIdentities[destinationHash]?.appData
  }

  /// The stamp value of the last announce heard for `destinationHash`, 0 when it carried no
  /// stamp, or `nil` for an unknown destination.
  ///
  /// Mirrors Python's `Identity.recall_stamp_value` (RNS 1.6.0).
  public func recallStampValue(forDestination destinationHash: Data) -> Double? {
    lock.lock()
    defer { lock.unlock() }
    guard knownIdentities[destinationHash] != nil else { return nil }
    return knownDestinationStamps[destinationHash]?.value ?? 0
  }

  /// The link-request cost `destinationHash` announced with a valid stamp, or `nil` when it
  /// announced none or is unknown.
  ///
  /// Mirrors Python's `Identity.recall_link_cost` (RNS 1.6.0).
  public func recallLinkCost(forDestination destinationHash: Data) -> Double? {
    lock.lock()
    defer { lock.unlock() }
    return knownDestinationStamps[destinationHash]?.lrCost ?? nil
  }

  /// Get the 10-byte ratchet ID of the known ratchet for a destination.
  ///
  /// Returns nil when no ratchet exists. Mirrors Python's `Identity.current_ratchet_id()`.
  public func currentRatchetID(forDestination destinationHash: Data) -> Data? {
    ratchet(forDestination: destinationHash).map(Identity.ratchetID(forPublicKey:))
  }

  /// The 32-byte ratchet PUBLIC key known for a destination, or nil.
  ///
  /// Mirrors Python's `Identity.get_ratchet(destination_hash)`, which is what
  /// `Destination.encrypt` feeds to `identity.encrypt(plaintext, ratchet=…)`
  /// (Destination.py:594-600). Distinct from ``currentRatchetID(forDestination:)``,
  /// which returns the 10-byte *identifier* derived from this key and can't be used
  /// as an encryption target.
  public func currentRatchetKey(forDestination destinationHash: Data) -> Data? {
    ratchet(forDestination: destinationHash)
  }

  /// `Identity.get_ratchet` (`Identity.py:618-650`): the ratchet in memory, else, for a local
  /// client, the one the shared instance's database holds and hasn't expired.
  ///
  /// A shared or standalone instance loads every stored ratchet at start, so its memory miss
  /// is a database miss too.
  private func ratchet(forDestination destinationHash: Data) -> Data? {
    lock.lock()
    let held = knownRatchets[destinationHash]
    lock.unlock()
    guard held == nil, isConnectedToSharedInstance, let database = sharedKnownDestinationsDatabase
    else { return held }
    do {
      // Opened per miss, as Python does, so a ratchet the instance stored since is found.
      guard
        let stored = try KnownDestinationsStore(path: database, readOnly: true)
          .fetchRatchet(destinationHash),
        Date().timeIntervalSince1970 < stored.received + ratchetExpiry
      else { return nil }
      restore(
        ratchet: stored.ratchet, forDestination: destinationHash,
        receivedAt: Date(timeIntervalSince1970: stored.received))
      return stored.ratchet
    } catch {
      Reticulum.log(
        "Could not fetch ratchet for \(RNSUtilities.prettyhexrep(destinationHash)) from shared "
          + "instance database. The contained exception was: \(error)", level: .error)
      return nil
    }
  }

  // MARK: - Lifecycle

  /// Adds `interface` to the transport and starts carrying traffic over it.
  public func register(interface: Interface) {
    // register()/deregister() run on network-callback threads (TCP-server
    // accept, I2P peer up/down) and—under stress—can target the SAME
    // interface concurrently. Everything that mutates Transport-owned state
    // OR the interface's Transport-owned callbacks happens under `lock` so
    // two register()s (or a register racing a deregister) can't interleave.
    // Without this, the `inboundHandler`/`rawInboundHandler` closure pointers
    // are torn by concurrent writes (an ARC refcount race that corrupts the
    // heap and surfaces as unrelated "Duplicate keys" dictionary traps), and
    // the per-interface bookkeeping dicts can end up with orphaned entries.
    //
    // `lock` is the outer lock; the per-interface leaf locks are acquired
    // nested inside it (global order: lock > ingressLock > trackersLock,
    // lock > metricsLock, any > interfacesLock). No leaf-lock holder ever acquires
    // `lock`, so this introduces no cycle. `synthesizeTunnel` is the one callout—snapshot
    // its trigger under `lock`, then run it after releasing (act-outside).
    let key = ObjectIdentifier(interface)
    lock.lock()
    // Raw-bytes handler used by real interfaces—verifies IFAC, parses packet.
    interface.rawInboundHandler = { @Sendable [weak self] rawBytes, sourceInterface in
      guard let self else { return }
      self.accountInbound(
        rawBytes.count, on: sourceInterface,
        accepted: self.preprocessRaw(rawBytes, from: sourceInterface))
    }
    // Packet handler kept for test-stub loopback interfaces that deliver
    // pre-parsed packets directly (they don't use rawInboundHandler).
    interface.inboundHandler = { [weak self] packet, sourceInterface in
      self?.inbound(packet, from: sourceInterface)
    }
    // A shared-instance client forgets the instance's routes when it goes, and announces its
    // own destinations when it's back (`LocalInterface.py:180,258`).
    if let local = interface as? LocalInterface {
      // Python gates this on the interface being the shared-instance connection
      // (`LocalInterface.py:256`); a config-built `LocalInterface` isn't one.
      local.onSharedConnectionDisappeared = { [weak self] in
        guard let self, self.isConnectedToSharedInstance else { return }
        self.sharedConnectionDisappeared()
      }
      local.onSharedConnectionReappeared = { [weak self] in self?.sharedConnectionReappeared() }
    }
    // TCPServerInterface spawns per-client sub-interfaces (mirrors Python's
    // TCPServerInterfaceClient model). Wire up the client connect/disconnect
    // callbacks so each accepted connection becomes a routing endpoint.
    if let tcpServer = interface as? TCPServerInterface {
      tcpServer.onClientConnected = { [weak self] clientIface in
        self?.register(interface: clientIface)
      }
      tcpServer.onClientDisconnected = { [weak self] clientIface in
        self?.deregister(interface: clientIface)
      }
    }
    // The shared-instance server spawns one interface per accepted connection, which
    // `incoming_connection` adds to `Transport.interfaces` and `local_client_interfaces`
    // (`LocalInterface.py:457-458`), and `teardown` removes (`LocalInterface.py:329-332`).
    if let sharedInstance = interface as? PosixTCPServer {
      sharedInstance.onClientConnected = { [weak self] clientIface in
        self?.register(interface: clientIface)
      }
      sharedInstance.onClientDisconnected = { [weak self] clientIface in
        self?.deregister(interface: clientIface)
      }
    }
    // I2PInterface dials one I2PInterfacePeer per configured destination, and Python adds
    // each to `Transport.interfaces` (`I2PInterface.py:820`). A dialed peer registers when its
    // SAM tunnel first comes up and stays registered while it redials, as Python's does
    // (`I2PInterface.py:678-680`). Python removes only an accepted peer at teardown (`:712`),
    // and this port removes a dialed one when `stop()` detaches it.
    if let i2p = interface as? I2PInterface {
      i2p.onPeerConnected = { [weak self] peerIface in
        self?.i2pPeerConnected(peerIface)
      }
      i2p.onPeerDisconnected = { [weak self] peerIface in
        if let peer = peerIface as? I2PInterfacePeer, peer.initiator, !peer.isDetached { return }
        self?.deregister(interface: peerIface)
      }
    }
    // ble-reticulum adds one interface per peer (`BLEInterface.py:1998`).
    if let mesh = interface as? BLEMeshInterface {
      mesh.onPeerConnected = { [weak self] peer in self?.register(interface: peer) }
      mesh.onPeerDisconnected = { [weak self] peer in self?.deregister(interface: peer) }
    }
    interfacesLock.withLock { registeredInterfaces.append(interface) }
    // Create a frequency tracker for this interface.
    trackersLock.lock()
    ifaceFreqTrackers[key] = InterfaceFreqTracker()
    trackersLock.unlock()
    // Create ingress burst control state for this interface.
    ingressLock.lock()
    ingressStates[key] = IngressControlState()
    ingressLock.unlock()
    let wantsTunnel = interface.wantsTunnel
    lock.unlock()
    // A restored path or tunnel waiting for this interface can go in now.
    // Outside the lock: the installers take it themselves.
    drainPendingRestores()
    // Synthesize a tunnel for interfaces that request it (outside all locks).
    if wantsTunnel {
      synthesizeTunnel(interface)
    }
  }

  /// Registers an I2P peer whose tunnel came up, or synthesizes the tunnel again for a
  /// registered peer that reconnected (`I2PInterface.py:533`).
  private func i2pPeerConnected(_ peer: any Interface) {
    lock.lock()
    let registered = interfaces.contains { $0 === peer }
    lock.unlock()
    guard registered else {
      register(interface: peer)
      return
    }
    if peer.wantsTunnel { synthesizeTunnel(peer) }
  }

  // MARK: - Deferred restore

  /// Entries read from `destination_table` that couldn't be installed yet because the
  /// interface they name wasn't registered at the time.
  ///
  /// Only the path table needs this. A tunnel path doesn't depend on an interface being
  /// present—the reference restores it even when no interface matches its hash
  /// (`Transport.py:483`)—so `TunnelStore` resolves every entry on the spot.
  ///
  /// **This exists because of an ordering difference from the reference, not as an
  /// optimisation.** Python builds every configured interface in `__apply_config()` and only
  /// then calls `Transport.start()`, which restores the tables (`Reticulum.py:340,346`)—so
  /// by the time it resolves `find_interface_from_hash`, every interface exists. In this port
  /// `rnsd` itself synthesises the daemon's interfaces *after* `Reticulum.start()`,
  /// so the restore ran against an empty interface set and **dropped every entry, always**.
  /// The path table has never survived a restart in a real daemon, whatever its on-disk format
  /// (`bugs/041`).
  ///
  /// Holding the entries and installing them as their interfaces appear fixes that without
  /// making any caller responsible for an ordering. The alternative—moving the restore to
  /// after interface synthesis—would be a correction at whichever call site happened to be
  /// looked at, and there are three that register interfaces.
  ///
  /// Bounded: `sweepPendingRestores()` discards whatever is still pending after
  /// ``pendingRestoreWindow``, so this can't install a path minutes later when a discovered
  /// interface appears—which would be a real divergence, since the reference drops such an
  /// entry permanently.
  var pendingPathRestores: [PathStore.Entry] = []
  /// When the pending entries were read, so they can expire.
  var pendingRestoresReadAt: Date?

  /// How long a restored entry waits for its interface.
  ///
  /// Startup, plus slack for an interface
  /// whose construction is slow (a serial port opening, an I2P tunnel building).
  public static let pendingRestoreWindow: TimeInterval = 30

  /// Install any pending entries whose interface is now registered.
  func drainPendingRestores() {
    lock.lock()
    let paths = pendingPathRestores
    lock.unlock()
    guard !paths.isEmpty else { return }

    let installed = PathStore(entries: paths).install(into: self)
    guard !installed.isEmpty else { return }

    lock.lock()
    pendingPathRestores.removeAll { installed.contains($0.destinationHash) }
    lock.unlock()
  }

  /// Give up on entries whose interface never arrived, matching the reference's outcome for
  /// an interface that isn't there when the tables load (`Transport.py:334,348`).
  func sweepPendingRestores(now: Date = Date()) {
    lock.lock()
    defer { lock.unlock() }
    guard let readAt = pendingRestoresReadAt,
      now.timeIntervalSince(readAt) > Transport.pendingRestoreWindow
    else { return }
    if !pendingPathRestores.isEmpty {
      Reticulum.log(
        "Giving up on \(pendingPathRestores.count) restored path table "
          + "entr(ies) whose interface never registered", level: .debug)
    }
    pendingPathRestores = []
    pendingRestoresReadAt = nil
  }

  /// Stop an interface and every interface it spawned, and remove them all.
  ///
  /// The body of `Reticulum._detach_interface` (RNS 1.5.5, `Reticulum.py:812-822`), which
  /// discovery's `teardown_interface` also goes through (`Discovery.py:721-724`). Python calls
  /// `detach()` and then `teardown()` on each spawned interface, and `stop()` covers both
  /// here.
  public func detach(interface iface: any Interface) {
    let spawned = interfaces.filter {
      ($0 as? any SpawnedInterface)?.spawningInterface === iface
    }
    for child in spawned {
      child.stop()
      deregister(interface: child)
    }
    iface.stop()
    deregister(interface: iface)
  }

  /// Detaches `interface` unless it's an I2P, local or shared-instance interface, as
  /// `Reticulum._detach_interface(..., internal_forced=True)` does (`Reticulum.py:995-1011`).
  @discardableResult
  func detachUnlessExempt(_ interface: any Interface) -> Bool {
    if interface is I2PInterface || interface is LocalInterface
      || interface is any LocalClientServingInterface || interface is PosixTCPServer
    {
      return false
    }
    detach(interface: interface)
    return true
  }

  /// Remove an interface from the transport.
  ///
  /// Cleans up all per-interface state.
  /// Mirrors Python `Transport.remove_interface()` added in e7a317f0.
  public func deregister(interface iface: any Interface) {
    // Held under `lock` for the whole body so it's atomic with respect to a
    // concurrent register() of the same interface (see register() for the
    // lock-hierarchy rationale). The per-interface leaf locks are acquired
    // nested inside `lock`.
    let key = ObjectIdentifier(iface)
    lock.lock()
    interfacesLock.withLock { registeredInterfaces.removeAll { $0 === iface } }
    trackersLock.lock()
    ifaceFreqTrackers.removeValue(forKey: key)
    trackersLock.unlock()
    ingressLock.lock()
    ingressStates.removeValue(forKey: key)
    ingressLock.unlock()
    metricsLock.lock()
    ifaceSpeedSamples.removeValue(forKey: key)
    ifaceCurrentRxSpeed.removeValue(forKey: key)
    ifaceCurrentTxSpeed.removeValue(forKey: key)
    ifaceAnnounceSpeeds.removeValue(forKey: key)
    metricsLock.unlock()
    lock.unlock()
  }

  /// Derive IFAC credentials from a network name and/or access key and attach
  /// them to `interface`.
  ///
  /// Mirrors Python `Reticulum._add_interface` IFAC setup.
  ///
  /// - Parameters:
  ///   - interface: The interface to configure.
  ///   - netname: Human-readable network name (for example, `"mynet"`).
  ///   - netkey:  Pre-shared access key string (for example, `"s3cr3t"`).
  ///   - size:    IFAC signature-tail bytes (1–32, default 16).
  public static func configureIfac(
    on interface: any Interface,
    netname: String? = nil,
    netkey: String? = nil,
    size: Int = Constants.defaultIfacSize
  ) {
    var origin = Data()
    if let n = netname { origin += Hashes.fullHash(Data(n.utf8)) }
    if let k = netkey { origin += Hashes.fullHash(Data(k.utf8)) }
    let originHash = Hashes.fullHash(origin)
    let key = HKDF.derive(
      length: Constants.keySize, derivedFrom: originHash, salt: Constants.ifacSalt)

    interface.ifacKey = key
    interface.ifacSize = size
    // Python derives the IFAC identity from the key and signs `full_hash(key)` with it
    // (`Reticulum.py:972-973`). `rnstatus` prints the last bytes of that signature as the
    // segment's "Access" fingerprint, so an interface holding a key but no identity reports
    // no access code where a Python node on the same segment reports one—the stats payload
    // emits `ifac_signature` nil (`InterfaceStatsPayload.swift:98-107`). Derived, never
    // random: two nodes on one segment must produce the same signature.
    interface.ifacIdentity = try? Identity(privateKeyBytes: key)
  }

  /// Makes `destination` reachable on this node.
  public func register(destination: Destination) {
    lock.lock()
    defer { lock.unlock() }
    registeredDestinations[destination.hash] = destination
  }

  /// Remove a previously registered destination.
  ///
  /// Mirrors Python's `Transport.deregister_destination`.
  public func deregister(destination: Destination) {
    lock.lock()
    defer { lock.unlock() }
    registeredDestinations.removeValue(forKey: destination.hash)
  }

  /// Tracks `link` so inbound traffic for it is delivered.
  public func register(link: Link) {
    guard let id = link.linkID else { return }
    lock.lock()
    defer { lock.unlock() }
    links[id] = link
  }

  /// Bulk-load a path entry—used by `PathStore.apply` to rehydrate
  /// state from disk on stack startup.
  ///
  /// No validation here: the caller is
  /// expected to have produced these entries from a previous live state.
  public func restore(path: PathEntry, forDestination destinationHash: Data) {
    lock.lock()
    defer { lock.unlock() }
    paths[destinationHash] = path
  }

  /// Bulk-load a tunnel entry—used by `TunnelStore.apply` to rehydrate `storage/tunnels` at
  /// start (`Transport.py:498`).
  public func restore(tunnel: TunnelEntry) {
    lock.lock()
    defer { lock.unlock() }
    tunnels[tunnel.tunnelID] = tunnel
  }

  /// Directly insert a relayed-link route, so a test can drive a hairpin relay without
  /// standing up two peers and driving a full link handshake through them.
  public func restore(linkRoute: LinkRoute) {
    lock.lock()
    defer { lock.unlock() }
    linkRoutes[linkRoute.linkID] = linkRoute
  }

  /// The link-table entry for `linkID`.
  public func linkRoute(for linkID: Data) -> LinkRoute? {
    lock.lock()
    defer { lock.unlock() }
    return linkRoutes[linkID]
  }

  /// One destination's row in `linkDistribution()`.
  public struct LinkDistributionEntry: Equatable {
    public var active = 0, pending = 0, traffic = 0
    /// `get_hash()` of each interface a link request arrived on, in first-seen order.
    public var fromInterfaces: [Data] = []
  }

  /// Relayed links grouped by destination, `Transport.link_distribution` (`Transport.py:3786-3815`).
  public func linkDistribution() -> [Data: LinkDistributionEntry] {
    lock.lock()
    let routes = Array(linkRoutes.values)
    lock.unlock()
    var result: [Data: LinkDistributionEntry] = [:]
    for route in routes {
      // `from_interface.get_hash()` raises on a vanished interface, which empties the result.
      guard let from = route.initiatorSideInterface else { return [:] }
      let ifhash = Hashes.fullHash(Data(from.displayName.utf8))
      var entry = result[route.destinationHash] ?? LinkDistributionEntry()
      entry.traffic += route.traffic
      if !entry.fromInterfaces.contains(ifhash) { entry.fromInterfaces.append(ifhash) }
      if route.validated { entry.active += 1 } else { entry.pending += 1 }
      result[route.destinationHash] = entry
    }
    return result
  }

  /// Credits `link_rxb` and `link_txb` (`Link.py:1034`, `Packet.py:312`).
  func addLinkTraffic(rx: Int = 0, tx: Int = 0) {
    metricsLock.lock()
    linkRxBytes += rx
    linkTxBytes += tx
    metricsLock.unlock()
  }

  /// Directly insert an announce packet into the announce cache for testing.
  ///
  /// Mirrors the side-effect of processing a real announce packet.
  public func cacheAnnounce(_ packet: Packet, forDestination hash: Data) {
    lock.lock()
    defer { lock.unlock() }
    cachedAnnounces[hash] = packet
  }

  /// Inject a synthetic path table entry for testing.
  ///
  /// Sets `nextHopTransportID` to `nextHop` so a test can drive requestor-ID suppression.
  public func injectPath(
    _ destinationHash: Data,
    nextHop: Data,
    receivedOn interface: any Interface,
    hops: UInt8,
    announcePacketHash: Data?
  ) {
    let entry = PathEntry(
      destinationHash: destinationHash,
      nextHopInterface: interface,
      hops: hops,
      lastHeard: Date(),
      identityHash: Data(count: 16),
      nextHopTransportID: nextHop,
      cachedAnnounceHash: announcePacketHash
    )
    restore(path: entry, forDestination: destinationHash)
  }

  /// Recalls `identity` for `destinationHash` as if an announce had carried it.
  public func restore(
    identity: Identity, forDestination destinationHash: Data, announcedAt: Date = Date()
  ) {
    lock.lock()
    defer { lock.unlock() }
    knownIdentities[destinationHash] = identity
    if knownDestinationAnnouncedAt[destinationHash] == nil {
      knownDestinationAnnouncedAt[destinationHash] = announcedAt
    }
  }

  /// Restores a persisted ratchet for `destinationHash`.
  public func restore(ratchet: Data, forDestination destinationHash: Data) {
    restore(ratchet: ratchet, forDestination: destinationHash, receivedAt: Date())
  }

  /// Restores a persisted ratchet for `destinationHash`, received at `receivedAt`.
  public func restore(ratchet: Data, forDestination destinationHash: Data, receivedAt: Date) {
    lock.lock()
    defer { lock.unlock() }
    knownRatchets[destinationHash] = ratchet
    knownRatchetTimes[destinationHash] = receivedAt
  }

  /// Drop learned ratchets whose `received` time is older than
  /// `ratchetExpiry`.
  ///
  /// Mirrors Python's `Identity._clean_ratchets`, which a local client doesn't run
  /// (`Reticulum.py:352`): a client drops the ratchet and leaves the file.
  public func sweepKnownRatchets(now: Date = Date()) {
    lock.lock()
    defer { lock.unlock() }
    for (hash, received) in knownRatchetTimes where now.timeIntervalSince(received) > ratchetExpiry
    {
      knownRatchets.removeValue(forKey: hash)
      knownRatchetTimes.removeValue(forKey: hash)
      if !isConnectedToSharedInstance, let dir = ratchetsDirectory {
        try? FileManager.default.removeItem(
          at: dir.appendingPathComponent(hash.hexString)
        )
      }
    }
  }

  /// Persist a learned ratchet to `<ratchetsDirectory>/<desthex>`.
  ///
  /// `umsgpack.packb({"ratchet": ratchet, "received": time.time()})`—`Identity.py:424,434`,
  /// read straight back with `umsgpack.unpackb` at `:493`. The raw key and a float timestamp:
  /// the reference gates on `len(ratchet_data["ratchet"]) == RATCHETSIZE//8` and does
  /// arithmetic on `received` (`:494`), so a hex string and an ISO-8601 date—which is what
  /// the port wrote—fail both.
  ///
  /// `bugs/029`'s fifth divergence, and the one that cost the most: this path carries matching
  /// directory *and* filenames on both sides, so it read as correct in a listing, and both
  /// implementations *delete* what they can't parse here (`Identity._clean_ratchets`,
  /// `:459-462,476`, and `loadKnownRatchets` below). Each side silently destroyed the other's
  /// forward-secrecy state on the first start after a switch.
  private func persistKnownRatchet(_ ratchet: Data, forDestination hash: Data, receivedAt: Date) {
    // `Identity.py:420`: a local client remembers the ratchet without writing it, and with a
    // database the next flush writes it (`:540-546`).
    guard !isConnectedToSharedInstance, knownDestinationsStore == nil, let dir = ratchetsDirectory
    else { return }
    try? FileManager.default.createDirectory(
      at: dir, withIntermediateDirectories: true
    )
    let payload = MsgPack.Value.map([
      (.string("ratchet"), .bytes(ratchet)),
      (.string("received"), .double(receivedAt.timeIntervalSince1970)),
    ])
    try? MsgPack.encode(payload).write(
      to: dir.appendingPathComponent(hash.hexString),
      options: .atomic)
  }

  /// Bulk-load all learned ratchets from `ratchetsDirectory`,
  /// dropping any whose `received` is older than `ratchetExpiry`.
  ///
  /// Mirrors `Identity.get_ratchet` (`:487-497`) for the read and `_clean_ratchets`
  /// (`:452-482`) for the removal of expired and corrupt files. A local client reads but
  /// removes nothing, since it doesn't run `_clean_ratchets` (`Reticulum.py:352`).
  public func loadKnownRatchets() {
    guard let dir = ratchetsDirectory,
      let entries = try? FileManager.default.contentsOfDirectory(atPath: dir.path)
    else { return }
    let removesFiles = !isConnectedToSharedInstance
    let now = Date()
    lock.lock()
    defer { lock.unlock() }
    for filename in entries {
      guard let destHash = Data(hex: filename) else { continue }
      let url = dir.appendingPathComponent(filename)
      guard let raw = try? Data(contentsOf: url),
        case .map(let pairs)? = try? MsgPack.decode(raw)
      else {
        // "Corrupted ratchet data while reading …, removing file" (`Identity.py:459-462`,
        // unlinked at `:476`). This is also what retires the port's own JSON ratchets on
        // the first start after `bugs/029`: unlike `paths.json` and its siblings, these
        // sit at a name the reference *does* use, so leaving them in place would only
        // leave a file a Python daemon deletes anyway.
        if removesFiles { try? FileManager.default.removeItem(at: url) }
        continue
      }
      var fields: [String: MsgPack.Value] = [:]
      for (key, value) in pairs {
        if case .string(let name) = key { fields[name] = value }
      }
      guard case .bytes(let ratchet)? = fields["ratchet"],
        ratchet.count == Constants.ratchetSize,
        let receivedAt = fields["received"]?.asDouble
      else {
        if removesFiles { try? FileManager.default.removeItem(at: url) }
        continue
      }
      let received = Date(timeIntervalSince1970: receivedAt)
      if now.timeIntervalSince(received) > ratchetExpiry {
        if removesFiles { try? FileManager.default.removeItem(at: url) }
        continue
      }
      knownRatchets[destHash] = ratchet
      knownRatchetTimes[destHash] = received
    }
  }

  /// Encrypt `plaintext` for `destinationHash` using the freshest
  /// ratchet known for that destination, falling back to the
  /// destination identity's static X25519 key when no ratchet has
  /// been seen.
  public func encrypt(_ plaintext: Data, forDestination destinationHash: Data) throws -> Data {
    lock.lock()
    let identity = knownIdentities[destinationHash]
    lock.unlock()
    guard let identity else { throw TransportError.unknownDestination }
    return try identity.encrypt(
      plaintext, ratchetPublicKey: ratchet(forDestination: destinationHash))
  }

  /// Errors thrown by transport operations.
  public enum TransportError: Swift.Error { case unknownDestination }

  // MARK: - Known destinations persistence
  // Mirrors Python's Identity.save_known_destinations() / load_known_destinations().

  /// The entry's `last_use` slot, as the reference types it.
  ///
  /// Not one type: `remember` seeds it with the integer `0` (`Identity.py:107`), retention
  /// writes the integer `-1` (`:255`), and use writes `time.time()`, a float (`:246`). msgpack
  /// preserves that distinction—a fixint versus a float64—so writing everything as a double
  /// would produce a file the reference never would, even though its own reader is arithmetic
  /// and would not notice.
  private static func lastUseValue(retained: Bool, lastUsed: Date?) -> MsgPack.Value {
    if retained { return .int(-1) }
    guard let lastUsed else { return .uint(0) }
    return .double(lastUsed.timeIntervalSince1970)
  }

  /// Persist `knownIdentities` to `url` in the reference's format.
  ///
  /// `umsgpack.dump(Identity.known_destinations)` (`Identity.py:198`): a map keyed by the raw
  /// destination hash whose values are `[last_announce, packet_hash, public_key, app_data,
  /// last_use]` (`:107`). Positional—the reader indexes 0, 2, 3 and 4 directly (`:146-149`,
  /// `:314-324`)—so field 1 stays on the wire even though nothing reads it.
  ///
  /// Written atomically, as `Identity.py:196-200` does with an explicit temp file and
  /// `os.replace`. `Data.write(options: .atomic)` is that same write-then-rename, so a torn
  /// file isn't observable on either side.
  public func saveKnownDestinations(to url: URL) throws {
    // `Identity.py:216`: the shared instance owns the file.
    guard !isConnectedToSharedInstance else { return }
    // `Identity.py:218`: with a database, saving is flushing it, and `url` goes unused.
    if knownDestinationsStore != nil {
      flushKnownDestinations()
      return
    }
    lock.lock()
    let snapshot = knownIdentities
    let announcedAt = knownDestinationAnnouncedAt
    let lastUsed = knownDestinationLastUsed
    let retained = retainedDestinations
    let packetHashes = knownDestinationPacketHash
    let stampFields = knownDestinationStamps
    lock.unlock()

    let pairs: [(MsgPack.Value, MsgPack.Value)] = snapshot.map { destHash, identity in
      let lastUse = Transport.lastUseValue(
        retained: retained.contains(destHash),
        lastUsed: lastUsed[destHash])
      return (
        .bytes(destHash),
        .array([
          .double(
            announcedAt[destHash]?.timeIntervalSince1970
              ?? Date().timeIntervalSince1970),
          .bytes(packetHashes[destHash] ?? Data()),
          .bytes(identity.publicKeyBytes),
          identity.appData.map(MsgPack.Value.bytes) ?? .nil,
          lastUse,
          stampFields[destHash]?.stamp.map(MsgPack.Value.bytes) ?? .nil,
          stampFields[destHash]?.value.map(MsgPack.Value.double) ?? .int(0),
          stampFields[destHash]?.lrCost.map(MsgPack.Value.double) ?? .nil,
        ])
      )
    }
    try MsgPack.encode(.map(pairs)).write(to: url, options: .atomic)
  }

  /// `Identity.flush_known_destinations` (`Identity.py:951-960`): writes what changed in the
  /// known-destinations and ratchet tables to ``knownDestinationsStore``.
  @discardableResult
  func flushKnownDestinations() -> Bool {
    guard let store = knownDestinationsStore, !isConnectedToSharedInstance else { return false }
    let now = Date().timeIntervalSince1970
    lock.lock()
    let rows = knownDestinationRowsLocked(now: now)
    var ratchets: [Data: KnownDestinationsStore.Ratchet] = [:]
    for (hash, ratchet) in knownRatchets {
      ratchets[hash] = KnownDestinationsStore.Ratchet(
        ratchet: ratchet, received: knownRatchetTimes[hash]?.timeIntervalSince1970 ?? now)
    }
    lock.unlock()
    do {
      try store.flush(rows, ratchets: ratchets)
      return true
    } catch {
      Reticulum.log(
        "Could not flush known destinations to storage. The contained exception was: \(error)",
        level: .error)
      return false
    }
  }

  /// `Identity.known_destinations`, one row per known destination.
  public func knownDestinationRows() -> [Data: KnownDestinationsStore.Row] {
    lock.lock()
    defer { lock.unlock() }
    return knownDestinationRowsLocked(now: Date().timeIntervalSince1970)
  }

  /// The caller holds `lock`.
  private func knownDestinationRowsLocked(now: TimeInterval) -> [Data: KnownDestinationsStore.Row] {
    var rows: [Data: KnownDestinationsStore.Row] = [:]
    for (hash, identity) in knownIdentities {
      let stampFields = knownDestinationStamps[hash]
      rows[hash] = KnownDestinationsStore.Row(
        lastHeard: knownDestinationAnnouncedAt[hash]?.timeIntervalSince1970 ?? now,
        packetHash: knownDestinationPacketHash[hash], publicKey: identity.publicKeyBytes,
        appData: identity.appData,
        used: retainedDestinations.contains(hash)
          ? -1 : knownDestinationLastUsed[hash]?.timeIntervalSince1970 ?? 0,
        stamp: stampFields?.stamp, stampValue: stampFields?.value ?? 0,
        lrCost: stampFields?.lrCost)
    }
    return rows
  }

  /// Restores rows read from a known-destinations database.
  public func restore(knownDestinations rows: [Data: KnownDestinationsStore.Row]) {
    lock.lock()
    defer { lock.unlock() }
    for (hash, row) in rows { restoreKnownDestinationLocked(hash, row) }
  }

  /// Restores one known destination, from the database or the legacy file.
  ///
  /// The caller holds `lock`.
  private func restoreKnownDestinationLocked(_ hash: Data, _ row: KnownDestinationsStore.Row) {
    guard hash.count == Constants.truncatedHashLength, knownIdentities[hash] == nil,
      row.publicKey.count == Constants.keySize,
      let identity = try? Identity(publicKeyBytes: row.publicKey)
    else { return }
    identity.appData = row.appData
    knownIdentities[hash] = identity
    knownDestinationAnnouncedAt[hash] = Date(timeIntervalSince1970: row.lastHeard)
    if let packetHash = row.packetHash { knownDestinationPacketHash[hash] = packetHash }
    knownDestinationStamps[hash] = (row.stamp, row.stampValue, row.lrCost)
    // 0 is "never used", a negative value is the retention sentinel, and anything else is
    // a use time (`Identity.py:314-324`). Reading it back is what keeps a pinned
    // destination pinned across a restart.
    if row.used < 0 {
      retainedDestinations.insert(hash)
    } else if row.used > 0 {
      knownDestinationLastUsed[hash] = Date(timeIntervalSince1970: row.used)
    }
  }

  /// Load previously persisted `knownIdentities` from `url`.
  ///
  /// Mirrors Python's `Identity.load_known_destinations()` (`Identity.py:216-240`).
  public func loadKnownDestinations(from url: URL) throws {
    guard case .map(let pairs) = try MsgPack.decode(Data(contentsOf: url)) else {
      throw MsgPack.Error.typeMismatch
    }
    lock.lock()
    defer { lock.unlock() }
    for (key, value) in pairs {
      // `if len(known_destination) == RNS.Reticulum.TRUNCATED_HASHLENGTH//8` (:225)—a key
      // that isn't a destination hash is skipped, and doesn't abort the load.
      guard case .bytes(let destHash) = key,
        destHash.count == Constants.truncatedHashLength,
        case .array(var fields) = value
      else { continue }
      // `[e[0], e[1], e[2], e[3], 0]` (:226-229)—an entry written by an older reference
      // has four fields and is backfilled with a zero `last_use`, not discarded. RNS 1.6.0
      // pads anything short of eight with `None, 0, None` (`Identity.py:332-339`).
      if fields.count == 4 { fields.append(.double(0)) }
      guard let row = KnownDestinationsStore.Row(entry: fields) else { continue }
      restoreKnownDestinationLocked(destHash, row)
    }
  }

  // MARK: - Known destination lifecycle

  /// Mark that a destination was used (for example, recalled for outbound encryption).
  /// Mirrors Python's `Identity._used_destination_data()` which:
  ///   - returns False if the destination isn't in known_destinations
  ///   - returns False (and skips update) if the destination is retained (slot[4] < 0)
  ///   - otherwise sets the last-used timestamp and returns True
  @discardableResult
  public func markDestinationUsed(_ destinationHash: Data, at date: Date = Date()) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard knownIdentities[destinationHash] != nil else { return false }
    guard !retainedDestinations.contains(destinationHash) else { return false }
    knownDestinationLastUsed[destinationHash] = date
    return true
  }

  /// Remove stale known-identity entries that no longer have an active path and
  /// haven't been heard from / used recently.
  ///
  /// Mirrors Python's `Identity.clean_known_destinations()`.
  ///
  /// Stale conditions (matching Python logic):
  ///   - no active path AND never used AND last_announce > UNUSED_DESTINATION_LINGER ago → remove
  ///   - no active path AND was used BUT unused_for > DESTINATION_TIMEOUT * 1.25 → remove
  ///   - retained destinations are never removed
  public func cleanKnownDestinations(now: Date = Date()) {
    lock.lock()
    let snapshot = knownIdentities
    lock.unlock()

    var toRemove: [Data] = []
    for destHash in snapshot.keys {
      lock.lock()
      let isRetained = retainedDestinations.contains(destHash)
      let hasPath = paths[destHash].map { !$0.isExpired } ?? false
      let announcedAt = knownDestinationAnnouncedAt[destHash] ?? now
      let lastUsed = knownDestinationLastUsed[destHash]
      lock.unlock()

      guard !isRetained, !hasPath else { continue }

      if let lastUsed {
        let unusedFor = now.timeIntervalSince(lastUsed)
        if unusedFor > Transport.destinationTimeout * 1.25 { toRemove.append(destHash) }
      } else {
        let lingerExpiry = announcedAt.addingTimeInterval(Transport.unusedDestinationLinger)
        if now >= lingerExpiry { toRemove.append(destHash) }
      }
    }

    lock.lock()
    let ratchetsDir = ratchetsDirectory
    for h in toRemove {
      knownIdentities.removeValue(forKey: h)
      knownDestinationAnnouncedAt.removeValue(forKey: h)
      knownDestinationLastUsed.removeValue(forKey: h)
      knownDestinationStamps.removeValue(forKey: h)
      knownDestinationPacketHash.removeValue(forKey: h)
      // `Identity.py:455`.
      knownRatchets.removeValue(forKey: h)
      knownRatchetTimes.removeValue(forKey: h)
    }
    lock.unlock()

    // Mirrors Python 1.3.4 Identity.clean_known_destinations: also delete
    // the on-disk ratchet file so stale ratchets don't accumulate.
    if let dir = ratchetsDir {
      for h in toRemove {
        let url = dir.appendingPathComponent(h.hexString)
        if FileManager.default.fileExists(atPath: url.path) {
          try? FileManager.default.removeItem(at: url)
        }
      }
    }
  }

  /// Pin a destination so it's never removed by `cleanKnownDestinations`.
  ///
  /// Mirrors Python `Identity._retain_destination_data(destination_hash)`.
  @discardableResult
  public func retainDestinationData(_ destinationHash: Data) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard knownIdentities[destinationHash] != nil else { return false }
    retainedDestinations.insert(destinationHash)
    return true
  }

  /// Unpin a previously retained destination so it becomes eligible for cleanup.
  ///
  /// Mirrors Python `Identity._unretain_destination_data(destination_hash)`.
  @discardableResult
  public func unretainDestinationData(_ destinationHash: Data) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard knownIdentities[destinationHash] != nil else { return false }
    retainedDestinations.remove(destinationHash)
    return true
  }

  /// Pin all destinations associated with the given identity hash.
  ///
  /// Mirrors Python `Identity._retain_identity(identity_hash)`.
  @discardableResult
  public func retainIdentity(_ identityHash: Data) -> Bool {
    lock.lock()
    let matching = knownIdentities.keys.filter { destHash in
      guard let id = knownIdentities[destHash] else { return false }
      return id.hash == identityHash
    }
    for destHash in matching { retainedDestinations.insert(destHash) }
    lock.unlock()
    return !matching.isEmpty
  }

  /// Stops tracking `link` and releases its routing state.
  ///
  /// An initiator link that closed before it activated stays for the next jobs pass, which
  /// rediscovers its destination's path (`Transport.py:697-724`).
  public func unregister(link: Link) {
    guard let id = link.linkID else { return }
    lock.lock()
    defer { lock.unlock() }
    guard links.removeValue(forKey: id) != nil else { return }
    if Transport.closedBeforeActivating(link) {
      closedPendingLinkDestinations.append(link.destination.hash)
    }
  }

  /// Whether `link` is one this node initiated that closed before it activated.
  ///
  /// Python's `pending_links` holds an initiator's link until `activate_link` moves it to
  /// `active_links`, and the jobs pass acts on the ones whose status is `CLOSED`
  /// (`Transport.py:699-700`).
  static func closedBeforeActivating(_ link: Link) -> Bool {
    link.role == .initiator && link.establishedAt == nil
      && (link.status == .closed || link.status == .failed)
  }

  /// Starts the transport: interfaces, jobs loop and management destinations.
  public func start() throws {
    startTime = Date().timeIntervalSince1970
    // Python spawns the workers at the end of `start` and holds early frames until `ready`
    // (`Transport.py:526-531`, `:1753-1759`). Starting the worker before the interfaces
    // queues those frames instead.
    if usesInboundQueue { startInboundWorker() }
    for interface in interfaces { try interface.start() }
    // `Transport.prioritize_interfaces()` (`Transport.py:524`)—after the interfaces are
    // up, so `isOnline` is meaningful when the lowest bitrate is taken.
    prioritizeInterfaces()
    setupManagementDestinations()
    // The first management round goes 15 s in (`Transport.py:397`).
    lastManagementAnnounce = startTime - Transport.managementAnnounceInterval + 15
    isRunning = true
    startJobsLoop()
  }

  /// Create management/probe/network destinations based on the current config.
  ///
  /// Mirrors Python's Transport.start() destination setup block.
  private func setupManagementDestinations() {
    // A shared-instance client leaves all of these to its instance (`Transport.py:367`,
    // `:375`, `:382`).
    guard !isConnectedToSharedInstance, let identity = transportIdentity else { return }

    // Probe destination: responds to PROVE_ALL, no links. Python builds it only with
    // transport on (`Transport.py:404`, `:511`).
    if transportEnabled, Reticulum.probeDestinationEnabled() {
      if let probe = try? Destination(
        identity: identity, direction: .in, kind: .single,
        appName: "rnstransport", aspects: ["probe"])
      {
        probe.acceptsLinks = false
        probe.setProofStrategy(.proveAll)
        probeDestination = probe
        register(destination: probe)
      }
    }

    // Remote management destination: /status and /path handlers.
    if Reticulum.remoteManagementEnabled() {
      if let mgmt = try? Destination(
        identity: identity, direction: .in, kind: .single,
        appName: "rnstransport", aspects: ["remote", "management"])
      {
        let allowed = remoteManagementAllowed
        // Registered as a NATIVE handler, not a bytes one: Python's rnstatus does
        // `isinstance(request_receipt.response, list)` on the decoded value
        // (rnstatus.py:112). A bytes handler makes `dispatchRequest` wrap the
        // reply as `[request_id, BIN(<msgpack>)]`, Python receives `bytes`, the
        // isinstance test fails and rnstatus reports "Couldn't get RNS status
        // from remote transport instance". A Swift client would NOT catch this—`handleIncomingResponse`
        // unwraps a .bytes payload transparently.
        mgmt.registerNativeRequestHandler(path: "/status", allow: .list, allowedList: allowed) {
          [weak self] _, data, _, _, _ -> MsgPack.Value? in
          guard let self else { return nil }
          // Python also guards on `remote_identity != None` (Transport.py:2851);
          // here the `.list` allow policy in `Link.dispatchRequest` already
          // requires an identified peer whose hash is in `allowed`, so reaching
          // this closure implies it.
          guard case .array(let arr) = data, let first = arr.first else { return nil }
          // Python: response = [Transport.owner.get_interface_stats()], plus the
          // link count when data[0] is True (Transport.py:2855-2856). rnstatus then
          // reads the returned dict's "interfaces", "rxb", "txs", "transport_id"…
          // keys, so this must be the full stats payload, not a summary of it.
          var response: [MsgPack.Value] = [InterfaceStatsPayload.build(self)]
          if case .bool(true) = first {
            response.append(.int(Int64(self.getLinkCount())))
          }
          return .array(response)
        }
        mgmt.registerRequestHandler(path: "/path", allow: .list, allowedList: allowed) {
          [weak self] _, data, _, _, _ -> Data? in
          guard let self else { return nil }
          guard let data, case .array(let arr) = (try? MsgPack.decode(data)) ?? .nil,
            !arr.isEmpty, case .string(let command) = arr[0]
          else { return nil }
          // Python: data = [command, destination_hash, max_hops]
          let filterHash: Data? = {
            guard arr.count > 1, case .bytes(let b) = arr[1] else { return nil }
            return b
          }()
          let maxHops: UInt8? = {
            guard arr.count > 2, let hops = arr[2].asInt, hops >= 0 else { return nil }
            return UInt8(min(hops, 255))
          }()
          switch command {
          case "table":
            // The entries must carry every key `get_path_table()` produces—rnpath
            // renders `path["interface"]` and `path["expires"]` directly,
            // so an abridged entry raises a KeyError on the Python side.
            let table = self.getPathTable(maxHops: maxHops)
            let filtered =
              filterHash == nil ? table : table.filter { $0.destinationHash == filterHash }
            return MsgPack.encode(
              .array(filtered.map { RNPathTableEntry($0, resolvingNamesWith: nil).msgpackValue() }))
          case "rates":
            // Likewise: rnpath computes an announce rate from
            // `entry["timestamps"]` and reads `entry["blocked_until"]`.
            let rates = self.getRateTable()
            let filtered =
              filterHash == nil ? rates : rates.filter { $0.destinationHash == filterHash }
            let entries = filtered.map { r -> MsgPack.Value in
              .map([
                (.string("hash"), .bytes(r.destinationHash)),
                (.string("last"), .double(r.last)),
                (.string("rate_violations"), .int(Int64(r.rateViolations))),
                (.string("blocked_until"), .double(r.blockedUntil)),
                (.string("timestamps"), .array(r.timestamps.map { .double($0) })),
              ])
            }
            return MsgPack.encode(.array(entries))
          default: return nil
          }
        }
        remoteManagementDestination = mgmt
        register(destination: mgmt)
      }
    }

    // Blackhole list publisher for anyone (`Transport.py:375-380`). Native, so rnpath gets
    // the dict it checks for (`rnpath.py:161`).
    if Reticulum.publishBlackholeEnabled(),
      let blackhole = try? Destination(
        identity: identity, direction: .in, kind: .single,
        appName: "rnstransport", aspects: ["info", "blackhole"])
    {
      blackhole.setLinkCost(5.25)  // `Transport.py:517`
      blackhole.registerNativeRequestHandler(path: "/list", allow: .all) {
        [weak self] _, _, _, _, _ in self?.blackholeListValue()
      }
      blackholeDestination = blackhole
      register(destination: blackhole)
      Reticulum.log(
        "Enabled blackhole list publishing for transport identity "
          + RNSUtilities.prettyhexrep(identity.hash), level: .notice)
    }

    // Network/instance destinations when networkIdentity is set.
    managementDestinations =
      [remoteManagementDestination, blackholeDestination].compactMap { $0 }
      + setupNetworkDestinations()
      + [probeDestination].compactMap { $0 }
  }

  /// Creates `rnstransport.network` and `rnstransport.network.instance.<hex>` destinations.
  ///
  /// Mirrors Python's `Transport.instance_destination` and `Transport.network_destination` setup.
  ///
  /// - Returns: The destinations built, instance first.
  @discardableResult
  public func setupNetworkDestinations() -> [Destination] {
    guard let netIdentity = networkIdentity else { return [] }
    var built: [Destination] = []
    let hexHash = netIdentity.hash.hexString
    if let instanceDest = try? Destination(
      identity: netIdentity, direction: .in, kind: .single,
      appName: "rnstransport",
      aspects: ["network", "instance", hexHash])
    {
      register(destination: instanceDest)
      built.append(instanceDest)
    }
    if let netDest = try? Destination(
      identity: netIdentity, direction: .in, kind: .single,
      appName: "rnstransport", aspects: ["network"])
    {
      register(destination: netDest)
      built.append(netDest)
    }
    return built
  }

  /// Announces every management destination once `managementAnnounceInterval` has passed
  /// since the last round (`Transport.py:1178-1187`).
  func announceManagementDestinations(now: TimeInterval = Date().timeIntervalSince1970) {
    guard now > lastManagementAnnounce + Transport.managementAnnounceInterval else { return }
    lastManagementAnnounce = now
    for destination in managementDestinations {
      do { try announce(destination: destination) } catch {
        Reticulum.log("Error while sending management announces: \(error)", level: .error)
      }
    }
  }

  /// Stops the jobs loop and every registered interface.
  public func stop() {
    jobsTimer?.cancel()
    jobsTimer = nil
    // Python's daemon threads die with the process; a Swift stack can be restarted in one.
    disableDiscovery()
    disableBlackholeUpdater()
    for interface in interfaces { interface.stop() }
    stopInboundWorker()
    isRunning = false
  }

  // MARK: - Jobs loop

  private func startJobsLoop() {
    let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
    timer.schedule(
      deadline: .now() + Transport.jobInterval,
      repeating: Transport.jobInterval)
    timer.setEventHandler { [weak self] in self?.runJobs() }
    timer.resume()
    jobsTimer = timer
  }

  /// Internal rather than private so a test can drive one pass directly: the defect this
  /// visibility exists for is a job that stops being *called*, which no test of the job
  /// itself can see.
  func runJobs() {
    // `Transport.prioritize_interfaces()` in the interface-jobs block (`Transport.py:1151`).
    // Refreshes both the bitrate ordering and `lowestInterfaceBitrate`.
    prioritizeInterfaces()
    sweepPendingRestores()
    sweepExpiredPaths()
    sweepPathRequestTables()
    sweepTunnels()
    sweepExpiredReceipts()
    sweepKnownRatchets()
    sweepReverseTable()
    runLinkJobs()
    sweepPendingLocalPathRequests()
    rotatePathRequestTags()
    processAnnounceRetries()
    drainAnnounceQueues()
    sampleInterfaceSpeeds()
    sweepExpiredBlackholes()
    synthesizePendingTunnels()
    runInterfaceJobs()
    // Periodically clean known destinations (mirrors Python commit b408699e:
    // periodically clean known destinations based on local relevance).
    // Throttled to once per `knownDestinationsCleanInterval` because the
    // sweep walks every known identity and inspects its path/use state.
    let now = Date()
    if now.timeIntervalSince(lastKnownDestinationsClean) >= Transport.knownDestinationsCleanInterval
    {
      cleanKnownDestinations(now: now)
      lastKnownDestinationsClean = now
    }
    if knownDestinationsStore != nil,
      now.timeIntervalSince(lastKnownDestinationsFlush) > Transport.knownDestinationsFlushInterval
    {
      lastKnownDestinationsFlush = now
      flushKnownDestinations()
    }
    announceManagementDestinations()
    // `Reticulum.__jobs` culls the packet cache every `CLEAN_INTERVAL` (`Reticulum.py:388-392`).
    if now.timeIntervalSince(lastPacketCacheClean) > Transport.cleanInterval {
      cleanPacketCache(now: now)
      lastPacketCacheClean = now
    }
  }

  /// Runs the per-interface step of the interface-jobs pass (`Transport.py:1150-1158`).
  ///
  /// Each pass looks at both bursts before releasing a held announce, as Python does. The
  /// look lets a burst that has subsided clear, so the released announce passes admission
  /// instead of making the clearing call itself, which still limits. It also spends the
  /// path-request cooldown, which counts looks rather than seconds.
  ///
  /// Tests pass `now` to step the clock.
  func runInterfaceJobs(now: TimeInterval = Date().timeIntervalSince1970) {
    // Snapshot under `lock`: register and deregister mutate `interfaces` on network-callback
    // threads while the jobs loop runs.
    lock.lock()
    let snapshot = interfaces
    lock.unlock()
    for iface in snapshot {
      _ = shouldIngressLimit(on: iface, now: now)
      _ = shouldIngressLimitPR(on: iface, now: now)
      processHeldAnnounces(for: iface, now: now)
    }
  }

  // MARK: - Announce retransmission (announce_table)

  /// Process pending announce retransmissions.
  ///
  /// Mirrors the announce_table
  /// loop in Python's `Transport.jobs()`: an entry whose grace window has
  /// elapsed is retransmitted once more (`PATHFINDER_R = 1`) and then
  /// completed. Driven by the jobs timer in production; tests pass an
  /// explicit `now` to step the clock deterministically.
  func processAnnounceRetries(now: TimeInterval = Date().timeIntervalSince1970) {
    lock.lock()
    var completed: [Data] = []
    var toTransmit: [AnnounceTableEntry] = []
    for (destinationHash, stored) in announceTable {
      var entry = stored
      // These two completion guards are a faithful mirror of Python's
      // `if/elif` pair (Transport.jobs); at the default constants
      // (localRebroadcastsMax=2, pathRequestRetries=1) they both trip at
      // retries==2, that is, after exactly one retransmission.
      if entry.retries > 0 && entry.retries >= Transport.localRebroadcastsMax {
        // Enough local rebroadcasts / retries—done.
        completed.append(destinationHash)
      } else if entry.retries > Transport.pathRequestRetries {
        // Retry limit (PATHFINDER_R) reached.
        completed.append(destinationHash)
      } else if now > entry.retransmitTimeout {
        entry.retransmitTimeout =
          now + Transport.pathfinderG
          + Double.random(in: 0..<Transport.pathfinderRW)
        entry.retries += 1
        announceTable[destinationHash] = entry
        toTransmit.append(entry)
      }
    }
    for destinationHash in completed { announceTable.removeValue(forKey: destinationHash) }
    let snapshot = interfaces
    lock.unlock()

    for entry in toTransmit { retransmitAnnounce(entry, interfaces: snapshot, now: now) }
  }

  /// Re-emit a held announce on every eligible interface, reusing the same
  /// announce-propagation filter and per-interface rate queue as the
  /// immediate forward in `handleAnnounce`. `now` flows from the jobs clock so
  /// the rate queue and the retry schedule share one timebase (tests inject it).
  private func retransmitAnnounce(
    _ entry: AnnounceTableEntry, interfaces snapshot: [any Interface],
    now: TimeInterval
  ) {
    var forwarded = entry.packet
    // `new_packet.hops = announce_entry[4]` (`Transport.py:808`).
    forwarded.hops = UInt8(truncatingIfNeeded: entry.hops)
    forwarded.headerType = .type2
    forwarded.transportID = transportInstanceID
    // A blocked rebroadcast goes out as a path response (Python sets
    // `announce_context = PATH_RESPONSE` when `block_rebroadcasts`).
    if entry.blockRebroadcasts { forwarded.context = .pathResponse }
    let emitted = announceEmitted(forwarded)
    for iface in snapshot
    where iface.isOnline && iface.isRoutingEndpoint
      && iface.name != entry.receivingInterfaceName
      && !entry.dedupInterfaceNames.contains(iface.name)
    {
      if let restrict = entry.attachedInterfaceName, iface.name != restrict { continue }
      emitRelayedAnnounce(forwarded, on: iface, emitted: emitted, now: now)
    }
  }

  /// Marks an interface that delivered the announce waiting for rebroadcast.
  ///
  /// The rebroadcast then skips it, unless it's a shared medium (`Transport.py:2692-2696`).
  /// Called with `lock` held.
  private func noteRedeliveredAnnounceLocked(_ packet: Packet, on interface: any Interface) {
    guard !interface.sharedMedium, var entry = announceTable[packet.destinationHash],
      let waiting = try? entry.packet.packetHash(), waiting == (try? packet.packetHash())
    else { return }
    entry.dedupInterfaceNames.insert(interface.name)
    announceTable[packet.destinationHash] = entry
  }

  /// Receive-side cancel for a pending announce retransmission.
  ///
  /// Called when a forwarded (HEADER_2) announce arrives for a destination this node is about
  /// to retransmit. `incomingHops` is ``inboundHops(of:on:)``. Mirrors Python's
  /// `Transport.inbound()` announce_table block (`Transport.py:2186-2200`):
  ///   - hops - 1 == stored → a sibling at this node's distance rebroadcast it;
  ///     once `LOCAL_REBROADCASTS_MAX` are heard the retry is dropped.
  ///   - hops - 1 == stored + 1 → a downstream node passed this rebroadcast on;
  ///     if it happened before the retry timer, no further tries are needed.
  private func noteAnnounceRebroadcastHeard(destinationHash: Data, incomingHops: Int) {
    lock.lock()
    defer { lock.unlock() }
    guard var entry = announceTable[destinationHash] else { return }
    if incomingHops - 1 == entry.hops {
      entry.localRebroadcasts += 1
      if entry.retries > 0 && entry.localRebroadcasts >= Transport.localRebroadcastsMax {
        announceTable.removeValue(forKey: destinationHash)
        return
      }
      announceTable[destinationHash] = entry
    } else if incomingHops - 1 == entry.hops + 1 && entry.retries > 0 {
      if Date().timeIntervalSince1970 < entry.retransmitTimeout {
        announceTable.removeValue(forKey: destinationHash)
      }
    }
  }

  /// Remove stale reverse-table entries.
  ///
  /// Proofs that never arrive within
  /// a reasonable window are dropped to prevent unbounded memory growth.
  private func sweepReverseTable(maxAge: TimeInterval = 600) {
    // The reverse table stores entries for proof forwarding. If a proof
    // hasn't arrived within maxAge seconds, the entry is stale.
    // In Python, the reverse table entries are removed when proofs arrive;
    // a sweep handles the case where proofs never arrive.
    // Simple approach: limit size (entries are at most a few hundred bytes each)
    reverseTableLock.lock()
    if reverseTable.count > 4096 {
      // Drop oldest half when table grows too large
      let keysToRemove = Array(reverseTable.keys.prefix(reverseTable.count / 2))
      for key in keysToRemove { reverseTable.removeValue(forKey: key) }
    }
    reverseTableLock.unlock()
  }

  /// The jobs loop's link checks and link-table cull, and the path requests they queue.
  ///
  /// Python checks the pending and active links (`Transport.py:694-745`), culls the link
  /// table (`Transport.py:873-955`), and queues the path requests both ask for once the pass
  /// ends (`Transport.py:1226-1236`). Tests pass `now` to step the clock.
  func runLinkJobs(now: Date = Date()) {
    var requests: [QueuedDiscoveryPathRequest] = []
    checkLinks(now: now, requesting: &requests)
    sweepLinkRoutes(now: now, requesting: &requests)
    queueDiscoveryPathRequests(requests)
  }

  /// Drops closed links, and rediscovers the path of each initiator link that closed before
  /// it activated.
  ///
  /// `Transport.py:697-724`. On a non-transport node the path expires, so a newly adjacent
  /// transport instance's announce or a path with more hops can replace it. Unless a shared
  /// instance asks on this node's behalf, the node asks for the path again, at most once per
  /// ``pathRequestMinInterval``.
  private func checkLinks(now: Date, requesting requests: inout [QueuedDiscoveryPathRequest]) {
    lock.lock()
    let closed = links.filter { $0.value.status == .closed || $0.value.status == .failed }
    for id in closed.keys { links.removeValue(forKey: id) }
    let unregistered = closedPendingLinkDestinations
    closedPendingLinkDestinations = []
    lock.unlock()

    let pending =
      closed.values.filter { Transport.closedBeforeActivating($0) }.map(\.destination.hash)
      + unregistered
    for destinationHash in pending where !transportEnabled {
      // A path to a local client stays (`Transport.py:902-904`).
      lock.lock()
      let localDestination = forLocalClient(paths[destinationHash])
      lock.unlock()
      if localDestination { continue }
      expirePath(for: destinationHash)
      guard !isConnectedToSharedInstance else { continue }
      let lastRequest = pathRequestTimestamp(for: destinationHash) ?? 0
      guard now.timeIntervalSince1970 - lastRequest > Transport.pathRequestMinInterval else {
        continue
      }
      Transport.request(destinationHash, blocking: nil, in: &requests)
    }
  }

  /// Culls the link table, and rediscovers the path of a link request nobody proved.
  ///
  /// Python's link-table cull (`Transport.py:873-955`, `LINK_TIMEOUT = STALE_TIME * 1.25`).
  /// A validated entry leaves when its link goes quiet for the link timeout, or when either
  /// of its interfaces leaves. Every forwarded link packet refreshes `lastHeard`, keepalives
  /// included, so a live relayed link stays. An entry still waiting for its proof
  /// leaves at its proof timeout, and asks for the destination's path again if
  /// `rediscoveryForUnprovenLink` finds a reason to.
  private func sweepLinkRoutes(
    now: Date, requesting requests: inout [QueuedDiscoveryPathRequest]
  ) {
    let linkTimeout = Link.staleTime * 1.25
    lock.lock()
    let registered = interfaces
    let isRegistered = { (iface: (any Interface)?) -> Bool in
      guard let iface else { return false }
      return registered.contains { $0 === iface }
    }
    var unproven: [LinkRoute] = []
    for (linkID, route) in linkRoutes {
      let stale: Bool
      if route.validated {
        stale =
          now.timeIntervalSince(route.lastHeard) > linkTimeout
          || !isRegistered(route.responderSideInterface)
          || !isRegistered(route.initiatorSideInterface)
      } else {
        stale = now > route.proofTimeout
        if stale { unproven.append(route) }
      }
      if stale { linkRoutes.removeValue(forKey: linkID) }
    }
    lock.unlock()

    for route in unproven { rediscoverPath(forUnproven: route, now: now, requesting: &requests) }
  }

  /// Asks for the path of a relayed link request's destination again, when Python would.
  ///
  /// `Transport.py:887-955`. Python asks when:
  ///
  /// - the path has gone since the request passed through;
  /// - a local client sent the request;
  /// - the destination is one hop away, so it was probably local to an interface here and has
  ///   roamed; or
  /// - the initiator is one hop away, so the topology has probably changed.
  ///
  /// The last three wait ``pathRequestMinInterval`` after this node's previous request. The
  /// two one-hop cases skip the interface the request arrived on, and a transport node marks
  /// the path unresponsive unless that interface is in boundary mode. A non-transport node
  /// expires the path, so a newly adjacent transport instance's announce can replace it.
  private func rediscoverPath(
    forUnproven route: LinkRoute, now: Date,
    requesting requests: inout [QueuedDiscoveryPathRequest]
  ) {
    let destinationHash = route.destinationHash
    let lastRequest = pathRequestTimestamp(for: destinationHash) ?? 0
    let throttled = now.timeIntervalSince1970 - lastRequest < Transport.pathRequestMinInterval
    lock.lock()
    let path = paths[destinationHash]
    lock.unlock()

    var blocked: (any Interface)?
    if let path {
      guard !throttled else { return }
      if route.takenHops == 0 {
        // Nor is a local client's path rediscovered for another local client (`:1127`).
        guard pythonHops(of: path) != 0 else { return }
        blocked = nil
      } else if pythonHops(of: path) == 1 || route.takenHops == 1 {
        blocked = route.initiatorSideInterface
        if transportEnabled, route.initiatorSideInterface?.mode != .boundary {
          markPathUnresponsive(for: destinationHash)
        }
      } else {
        return
      }
    }
    Transport.request(destinationHash, blocking: blocked, in: &requests)
    if !transportEnabled { expirePath(for: destinationHash) }
  }

  /// Adds a request for `destinationHash` to the pass's batch, unless the batch has one.
  ///
  /// Python's local `path_requests` dict keeps the first request for a destination
  /// (`Transport.py:719`, `:948`).
  private static func request(
    _ destinationHash: Data, blocking blocked: (any Interface)?,
    in requests: inout [QueuedDiscoveryPathRequest]
  ) {
    guard !requests.contains(where: { $0.destinationHash == destinationHash }) else { return }
    requests.append(
      QueuedDiscoveryPathRequest(destinationHash: destinationHash, blockedInterface: blocked))
  }

  /// The path's hop count as Python counts it, `IDX_PT_HOPS`.
  ///
  /// This port stores the wire value. Python adds one on receipt (`Transport.py:1800`) and
  /// takes it back on a local client's interface or the interface to a shared instance
  /// (`Transport.py:1937-1940`). Every surface that reports a path's hop count, and every
  /// routing branch on it, reads it here.
  func pythonHops(of path: PathEntry) -> Int {
    guard let iface = path.nextHopInterface else { return Int(path.hops) + 1 }
    return Transport.pythonInboundHops(path.hops, on: iface, transport: self)
  }

  /// Whether `path` leads to a local client: Python's `for_local_client`, a path of 0 hops
  /// (`Transport.py:1968`).
  func forLocalClient(_ path: PathEntry?) -> Bool {
    path.map { pythonHops(of: $0) == 0 } ?? false
  }

  /// Whether this node relays `packet` along `path`: Python's transport block
  /// (`Transport.py:1997-2019`).
  ///
  /// A transport node, or a shared instance on behalf of a local client, relays only a packet
  /// in transport to it, one whose `transport_id` is this node's. Python stamps that itself on
  /// a packet for a local client (`:2006-2007`). A HEADER_1 packet for anyone else isn't
  /// relayed, whichever interface it arrived on.
  func relays(_ packet: Packet, from interface: any Interface, along path: PathEntry) -> Bool {
    let forLocal = forLocalClient(path)
    guard transportEnabled || fromLocalClient(interface: interface) || forLocal else {
      return false
    }
    return (packet.transportID ?? (forLocal ? transportInstanceID : nil)) == transportInstanceID
  }

  /// Whether `packet` enters Python's transport block (`Transport.py:1997`): on a transport
  /// node, from a local client, or, for anything but an announce, toward one by path or by link
  /// (`:1967-1975`).
  func entersTransportBlock(_ packet: Packet, from interface: any Interface) -> Bool {
    if transportEnabled || fromLocalClient(interface: interface) { return true }
    guard packet.packetType != .announce else { return false }
    lock.lock()
    let path = paths[packet.destinationHash]
    let route = linkRoutes[packet.destinationHash]
    lock.unlock()
    let linkTouchesLocalClient = [route?.initiatorSideInterface, route?.responderSideInterface]
      .contains { $0.map(isLocalClientInterface) ?? false }
    return forLocalClient(path) || linkTouchesLocalClient
  }

  /// Addresses a packet this node carries toward `path`, by the hops that remain.
  ///
  /// Python's `remaining_hops` branches, which data and link requests share
  /// (`Transport.py:2024-2054`): more than one re-addresses the packet to the next transport
  /// node, one strips the transport header, and zero, a local client, leaves the header as it
  /// arrived unless hop obfuscation is on.
  func addressRelayed(_ packet: inout Packet, toward path: PathEntry) {
    let remaining = pythonHops(of: path)
    if remaining > 1 {
      packet.headerType = .type2
      packet.transportID = path.nextHopTransportID ?? transportInstanceID
    } else if remaining == 1 || (localHopsDelta != 0 && packet.headerType == .type2) {
      packet.headerType = .type1
      packet.transportType = .broadcast
      packet.transportID = nil
    }
  }

  /// The wire value this port stores for a path on `interface` that Python counts as `hops`.
  ///
  /// The inverse of ``pythonHops(of:)``, for a hop count read from the destination table
  /// or taken from a link-request proof.
  func wireHops(fromPythonHops hops: Int, on interface: (any Interface)?) -> UInt8 {
    let arrivalHop =
      interface.map { Transport.pythonInboundHops(0, on: $0, transport: self) } ?? 1
    return UInt8(clamping: hops - arrivalHop)
  }

  /// A packet's hop count as Python's `inbound` leaves it, from the wire value.
  ///
  /// `Transport.py:1800` and `:1937-1940`.
  static func pythonInboundHops(
    _ wireHops: UInt8, on interface: any Interface, transport: Transport
  ) -> Int {
    let local =
      transport.isLocalClientInterface(interface) || transport.interfaceToSharedInstance(interface)
    return Int(wireHops) + (local ? 0 : 1)
  }

  // MARK: - Discovery path requests

  /// The discovery path requests waiting to go out, oldest first.
  var queuedDiscoveryPathRequests: [QueuedDiscoveryPathRequest] {
    lock.lock()
    defer { lock.unlock() }
    return pendingDiscoveryPathRequests
  }

  /// Queues the path requests a jobs pass asks for, and starts sending them.
  ///
  /// `Transport.py:1226-1236`: a destination already waiting isn't queued twice, and the queue
  /// holds at most ``maxQueuedDiscoveryPathRequests``.
  func queueDiscoveryPathRequests(_ requests: [QueuedDiscoveryPathRequest]) {
    lock.lock()
    for request in requests
    where !pendingDiscoveryPathRequests.contains(where: {
      $0.destinationHash == request.destinationHash
    }) {
      guard pendingDiscoveryPathRequests.count < Transport.maxQueuedDiscoveryPathRequests else {
        break
      }
      pendingDiscoveryPathRequests.append(request)
    }
    let start = !pendingDiscoveryPathRequests.isEmpty && !discoveryPathRequestsDraining
    if start { discoveryPathRequestsDraining = true }
    let throttle = discoveryPathRequestTxThrottle
    lock.unlock()
    if start { scheduleDiscoveryPathRequest(after: throttle) }
  }

  private func scheduleDiscoveryPathRequest(after delay: TimeInterval) {
    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay) { [weak self] in
      self?.sendNextDiscoveryPathRequest()
    }
  }

  /// Sends the oldest queued discovery path request, then waits a throttle for the next.
  ///
  /// Python's `handle_disovery_path_requests` (`Transport.py:4051-4075`). A request with no
  /// blocked interface goes out on every interface. Otherwise each other interface gets one.
  private func sendNextDiscoveryPathRequest() {
    lock.lock()
    guard !pendingDiscoveryPathRequests.isEmpty else {
      discoveryPathRequestsDraining = false
      lock.unlock()
      return
    }
    let next = pendingDiscoveryPathRequests.removeFirst()
    let snapshot = interfaces
    let throttle = discoveryPathRequestTxThrottle
    lock.unlock()

    if let blocked = next.blockedInterface {
      // One tag on every interface, stamped once under `STAMP_PRS` (`Transport.py:4062-4075`).
      let tag = SecureRandom.bytes(Constants.truncatedHashLength)
      let ext = stamps.stampPRs ? pathRequestStamp(next.destinationHash, tag: tag) : nil
      if !stamps.stampPRs || ext != nil {
        for iface in snapshot where iface !== blocked && iface.isOnline && iface.isRoutingEndpoint {
          try? requestPath(for: next.destinationHash, onInterface: iface, tag: tag, extPayload: ext)
        }
      }
    } else {
      try? requestPath(for: next.destinationHash)
    }
    scheduleDiscoveryPathRequest(after: throttle)
  }

  // MARK: - Path expiry

  /// Remove paths that have expired, whose interface is no longer attached, or that were
  /// never used.
  ///
  /// The path table cull in Python's `Transport.jobs()` (`Transport.py:1181-1229`). A path
  /// through an interface that was deregistered, or that no longer exists, goes on the next
  /// pass. A path with 0 hops neither expires nor lingers out. A never-used path goes after
  /// ``unusedPathLinger`` (×10 on a slow interface), a path over ``hopLimiter`` goes, and every
  /// ``poolSizeCheckInterval`` the never-used pool is cut to ``pathPoolUnusedMax``, less each
  /// used path past ``pathPoolUsedTarget`` and no lower than ``pathPoolUnusedMin``.
  /// Entries parked for a deferred restore and the tunnel table's paths are held
  /// elsewhere, and this leaves them alone, as Python does (`:1015-1060`).
  public func sweepExpiredPaths(now: Date = Date()) {
    lock.lock()
    defer { lock.unlock() }
    let attached = attachedInterfaceIDs()
    // `unused_path_linger` (`Transport.py:451-454`).
    let linger =
      transportEnabled && !isConnectedToSharedInstance
      ? Transport.unusedPathLinger : Transport.unusedPathLingerLeaf
    let checkUnused = now > poolSizeLastChecked.addingTimeInterval(Transport.poolSizeCheckInterval)
    var unused: [(slow: Int, expires: Date, destinationHash: Data)] = []
    var expired: [Data] = []
    var usedCount = 0
    for (destinationHash, path) in paths {
      let bitrate = path.nextHopInterface?.bitrate ?? 0
      let slow = 0 < bitrate && bitrate < Transport.pathSlowBitrate
      if path.used != nil { usedCount += 1 }
      if checkUnused && path.used == nil {
        unused.append((slow ? 1 : 0, path.expires, destinationHash))
      }
      let pathHops = pythonHops(of: path)
      if now > path.expires && pathHops != 0 {
        expired.append(destinationHash)
      } else if path.nextHopInterface.map({ !attached.contains(ObjectIdentifier($0)) }) ?? true {
        expired.append(destinationHash)
        Reticulum.log(
          "Path to \(RNSUtilities.prettyhexrep(destinationHash)) was removed since the "
            + "attached interface no longer exists", level: .pathing)
      } else if pathHops != 0, path.used == nil,
        now
          > path.lastHeard.addingTimeInterval(linger * (slow ? Transport.pathSlowLingerFactor : 1))
      {
        expired.append(destinationHash)
        Reticulum.log(
          "Removing never used path to \(RNSUtilities.prettyhexrep(destinationHash))",
          level: .pathing)
      } else if pathHops > hopLimiter {
        expired.append(destinationHash)
        Reticulum.log(
          "Removing excessive hops path to \(RNSUtilities.prettyhexrep(destinationHash))",
          level: .pathing)
      }
    }
    // `Transport.py:1221-1222`.
    let unusedTrim = max(0, usedCount - Transport.pathPoolUsedTarget)
    let unusedTarget = max(Transport.pathPoolUnusedMin, Transport.pathPoolUnusedMax - unusedTrim)
    if unused.count > unusedTarget {
      // Python sorts `(slow, expiry, destination_hash)` tuples.
      unused.sort { a, b in
        if a.slow != b.slow { return a.slow < b.slow }
        if a.expires != b.expires { return a.expires < b.expires }
        return a.destinationHash.lexicographicallyPrecedes(b.destinationHash)
      }
      expired += unused.prefix(unused.count - unusedTarget).map(\.destinationHash)
    }
    if checkUnused { poolSizeLastChecked = now }
    for dh in expired {
      paths.removeValue(forKey: dh)
      // Drop the parallel cached announce so it can't outlive its path.
      // (An orphaned cachedAnnounce is never served—handlePathRequest
      // requires a live path entry—so dropping it's wire-neutral, and it
      // stops cachedAnnounces from growing unbounded alongside path expiry.)
      cachedAnnounces.removeValue(forKey: dh)
    }
    // Drop the parallel responsiveness state for expired paths too (under its
    // own lock; order is lock > pathStatesLock). Otherwise pathStates grows
    // unbounded alongside path churn.
    if !expired.isEmpty {
      pathStatesLock.lock()
      for dh in expired { pathStates.removeValue(forKey: dh) }
      pathStatesLock.unlock()
    }
  }

  /// Culls the tunnel table, as Python's jobs loop does (`Transport.py:1015-1064`,
  /// `:1127-1131`).
  ///
  /// A tunnel goes when it has expired or expires more than twice ``tunnelTimeout`` ahead. A
  /// live tunnel forgets an interface that's no longer attached, and drops each path older
  /// than ``tunnelPathTimeout`` or superseded by a later announce in the path table. A tunnel
  /// left with no paths stays, as Python's does.
  func sweepTunnels(now: Date = Date()) {
    var removed: [String] = []
    lock.lock()
    let attached = attachedInterfaceIDs()
    for (tunnelID, var tunnel) in tunnels {
      let hex = RNSUtilities.prettyhexrep(tunnelID)
      if tunnel.expires > now.addingTimeInterval(Transport.tunnelTimeout * 2) {
        tunnels.removeValue(forKey: tunnelID)
        removed.append("Tunnel \(hex) with excessive expiry was removed")
        continue
      }
      if now > tunnel.expires {
        tunnels.removeValue(forKey: tunnelID)
        removed.append("Tunnel \(hex) timed out and was removed")
        continue
      }
      if let iface = tunnel.iface, !attached.contains(ObjectIdentifier(iface)) {
        removed.append("Removing non-existent tunnel interface \(iface.name)")
        tunnel.expires = now.addingTimeInterval(Transport.tunnelReconnectWindow)  // `:1287`
        tunnel.iface = nil
      }
      for (destinationHash, path) in tunnel.paths {
        let pathHex = RNSUtilities.prettyhexrep(destinationHash)
        if now > path.lastHeard.addingTimeInterval(Transport.tunnelPathTimeout) {
          tunnel.paths.removeValue(forKey: destinationHash)
          removed.append("Tunnel path to \(pathHex) timed out and was removed")
        } else if let active = paths[destinationHash],
          Transport.timebaseFromRandomBlobs(active.randomBlobs)
            > Transport.timebaseFromRandomBlobs(path.randomBlobs)
        {
          tunnel.paths.removeValue(forKey: destinationHash)
          removed.append("Tunnel path to \(pathHex) was removed due to more recent active path")
        }
      }
      tunnels[tunnelID] = tunnel
    }
    lock.unlock()
    for line in removed { Reticulum.log(line, level: .extreme) }
  }

  /// The interfaces Python would hold in `Transport.interfaces`.
  ///
  /// The registered interfaces, and the spawned interfaces that a registered
  /// ``DemultiplexingInterface`` delivers on. The caller holds `lock`.
  private func attachedInterfaceIDs() -> Set<ObjectIdentifier> {
    var attached = Set<ObjectIdentifier>()
    for iface in interfaces {
      attached.insert(ObjectIdentifier(iface))
      for child in (iface as? any DemultiplexingInterface)?.demultiplexedInterfaces ?? [] {
        attached.insert(ObjectIdentifier(child))
      }
    }
    return attached
  }

  /// Expire the path for a specific destination immediately.
  ///
  /// Mirrors Python's `Transport.expire_path(destination_hash)`.
  @discardableResult
  public func expirePath(for destinationHash: Data) -> Bool {
    lock.lock()
    let existed = paths[destinationHash] != nil
    paths.removeValue(forKey: destinationHash)
    cachedAnnounces.removeValue(forKey: destinationHash)
    lock.unlock()
    return existed
  }

  /// Drop a known path (alias for `expirePath`, matches Python's
  /// `Reticulum.drop_path` / `Transport.expire_path` usage in LXMF).
  @discardableResult
  public func dropPath(for destinationHash: Data) -> Bool {
    expirePath(for: destinationHash)
  }

  // MARK: - Receipt management

  func trackReceipt(_ receipt: PacketReceipt) {
    receiptsLock.lock()
    // Enforce cap by culling the oldest entry first.
    while receipts.count >= Transport.maxReceipts {
      let oldest = receipts.removeFirst()
      oldest.cull()
    }
    receipts.append(receipt)
    receiptsLock.unlock()
  }

  private func sweepExpiredReceipts() {
    receiptsLock.lock()
    for receipt in receipts { receipt.checkTimeout() }
    receipts.removeAll { $0.status != .sent }
    receiptsLock.unlock()
  }

  /// Conclude the receipt for a link data packet whose proof a `Link` has already validated.
  ///
  /// Separate from ``deliverProof(packetHash:proof:)`` because the signature over a link data
  /// packet is made with the link's own signing key, which no receipt can verify—see
  /// `Link.handleDataProof` (`bugs/014`).
  func concludeLinkReceipt(packetHash: Data, proofPacket: Packet?) {
    receiptsLock.lock()
    let match = receipts.first { $0.packetHash == packetHash }
    receiptsLock.unlock()
    match?.markDeliveredByLinkProof(proofPacket)
  }

  /// Look up a receipt by packet hash and mark it delivered via
  /// explicit proof (hash + Ed25519 signature).
  ///
  /// Mirrors Python's
  /// `PacketReceipt.validate_proof`.
  func deliverProof(packetHash: Data, proof: Data) {
    receiptsLock.lock()
    let match = receipts.first { $0.packetHash == packetHash }
    receiptsLock.unlock()
    match?.validateExplicitProof(proof)
  }

  // MARK: - Outbound

  /// Whether `packet` is one the reference would generate a delivery receipt for.
  ///
  /// Python's predicate, verbatim (`Transport.py:1113-1124`): a DATA packet to a non-PLAIN
  /// destination whose context is outside the link-control range (`KEEPALIVE`…`LRPROOF`) and
  /// outside the resource range (`RESOURCE`…`RESOURCE_RCL`).
  ///
  /// This port gated on `destinationType == .single` instead, which excluded **every link
  /// packet**—so a message sent over a link got no receipt, nothing could ever prove it, and
  /// LXMF had no choice but to call `send()` returning "delivered" (`bugs/014`). The reference
  /// has no such restriction; a LINK destination is simply not PLAIN.
  static func shouldGenerateReceipt(for packet: Packet) -> Bool {
    guard packet.packetType == .data else { return false }
    guard packet.destinationType != .plain else { return false }
    let context = packet.context.rawValue
    // Link control: KEEPALIVE (0xFA) … LRPROOF (0xFF).
    if context >= Packet.Context.keepalive.rawValue { return false }
    // Resource transfer: RESOURCE (0x01) … RESOURCE_RCL (0x07). Resources carry their own
    // proof mechanism, so a per-part receipt would be duplicated bookkeeping.
    if context >= Packet.Context.resource.rawValue,
      context <= Packet.Context.resourceReceiverCancel.rawValue
    {
      return false
    }
    return true
  }

  /// Send a packet and optionally generate a delivery receipt.
  ///
  /// A `PacketReceipt` is created for any packet ``shouldGenerateReceipt(for:)`` accepts,
  /// matching Python's `Transport.outbound`. The receipt is returned so the caller can attach
  /// callbacks.
  @discardableResult
  public func send(_ packet: Packet, generateReceipt: Bool = true) throws -> PacketReceipt? {
    // `if self.hops >= RNS.Transport.PATHFINDER_M: return False` (`Packet.py:292`, added in
    // RNS 1.5.0), which `Transport._outbound` restates as `hops > PATHFINDER_M-1`. This is
    // the single funnel every outbound packet passes through, so the gate lives here rather
    // than at each construction site.
    //
    // `Packet.unpack` already refuses to *parse* a packet at or past the limit, so a peer
    // discards this frame the moment it arrives. Emitting it's pure waste, and on a
    // transport-mode node it's an amplification path. Returning nil rather than throwing
    // mirrors Python's `return False`: a refused send isn't an error condition.
    guard Int(packet.hops) < Transport.pathfinderM else { return nil }

    var packet = packet
    // Give the packet the transmit cap of the link it belongs to, mirroring Python's
    // `self.MTU = destination.mtu` for LINK-typed packets (`Packet.py:153-154`). Done here
    // because this is the single funnel every link packet passes through—the alternative
    // is stamping it at the ten `destinationType: .link` construction sites in `Link`, which
    // is the shape that let `bugs/013` come back three times.
    //
    // Without it, `pack()` caps every packet at the base 500 bytes, so once MTU discovery
    // raises a link the resource parts `bugs/016` sizes from that MTU, and every
    // interface and the transfer dies silently (`bugs/033`).
    var link: Link?
    if packet.destinationType == .link {
      lock.lock()
      link = links[packet.destinationHash]
      lock.unlock()
      if let link { packet.mtu = max(packet.mtu, link.establishedMtu) }
    }
    var receipt: PacketReceipt? = nil

    if generateReceipt, Transport.shouldGenerateReceipt(for: packet) {
      if let hashable = try? packet.hashablePart() {
        let hash = Hashes.fullHash(hashable)
        // Use the remote peer's identity (public key) for proof validation.
        // Look up from knownIdentities first (outbound to remote peer);
        // fall back to the local registered destination's identity if
        // this is a loopback packet addressed to a local destination.
        //
        // A LINK packet has neither: its destination hash is a link ID, and its proof is
        // signed with the link's own signing key, which only the `Link` holds. Those
        // `Link.receive` concludes receipts after validating the signature
        // against `peerSigPub`—see `PacketReceipt.markDeliveredByLinkProof`.
        lock.lock()
        let peerIdentity =
          knownIdentities[packet.destinationHash]
          ?? registeredDestinations[packet.destinationHash]?.identity
        lock.unlock()
        let timeout = defaultTimeout(for: packet.destinationHash)
        let r = PacketReceipt(packetHash: hash, peerIdentity: peerIdentity, timeout: timeout)
        trackReceipt(r)
        receipt = r
      }
    }

    // Check for local delivery: if the destination is registered on this transport,
    // deliver directly without sending over any interface.
    // Mirrors Python's shared-instance local client delivery mechanism.
    lock.lock()
    let localDest =
      packet.destinationType == .single ? registeredDestinations[packet.destinationHash] : nil
    let path = paths[packet.destinationHash]
    lock.unlock()

    if let localDest, packet.packetType == .data {
      // Deliver locally. For self-addressed packets, bypass the interface layer.
      if let plaintext = try? localDest.decrypt(packet.data) {
        localDest.onPacketReceived?(plaintext, packet)
        // For proof-generating strategies, deliver the proof directly to the receipt.
        if localDest.shouldProve(packet), let r = receipt,
          let identity = localDest.identity, identity.hasPrivateKey,
          let hashable = try? packet.hashablePart()
        {
          let fullHash = Hashes.fullHash(hashable)
          if let sig = try? identity.sign(fullHash) {
            let proofData = Reticulum.shouldUseImplicitProof() ? sig : fullHash + sig
            if proofData.count == PacketReceipt.implicitProofLength {
              _ = r.validateImplicitProof(proofData)
            } else {
              _ = r.validateExplicitProof(proofData)
            }
          }
        }
      }
      return receipt
    }

    // Route via known path if available; otherwise broadcast.
    // Only SINGLE destinations are routed via the path table.
    // PLAIN and GROUP destinations are broadcast directly (Python: excluded from path routing).
    if let path, packet.packetType != .announce,
      packet.destinationType == .single
    {
      guard let outbound = path.nextHopInterface, outbound.isOnline else {
        // Path exists but interface is offline—broadcast as fallback.
        for iface in interfaces where iface.isOnline && iface.isRoutingEndpoint {
          try? transmit(deltaMangled(packet, for: iface), on: iface)
        }
        return receipt
      }
      var routed = packet
      // A transport header goes in above one hop, or at one hop behind a shared instance,
      // which must carry the packet onto the network (`Transport.py:1396`, `:1416`). A sibling
      // client's destination is 0 hops away and goes out unchanged.
      let remaining = pythonHops(of: path)
      if let nhID = path.nextHopTransportID,
        remaining > 1 || (remaining == 1 && isConnectedToSharedInstance)
      {
        routed.headerType = .type2
        routed.transportID = nhID
      }
      // Local hop-count obfuscation: hide that this packet originated here.
      if shouldApplyDelta(packet, interface: outbound) { routed.hops = localHopsDelta }
      try transmit(routed, on: outbound)
      // `path_entry[IDX_PT_USED] = outbound_time` (`Transport.py:1618`). Since 1.6.0 only
      // proven liveness refreshes the timestamp.
      lock.lock()
      paths[packet.destinationHash]?.used = Date()
      lock.unlock()
    } else {
      for iface in interfaces where iface.isOnline && iface.isRoutingEndpoint {
        // A link's packets leave only on its attached interface (`Transport.py:1757`).
        if packet.destinationType == .link, iface !== link?.attachedInterface { continue }
        try? transmit(deltaMangled(packet, for: iface), on: iface)
      }
    }
    return receipt
  }

  /// If local hop-count obfuscation applies to `packet` on `iface`, return an
  /// obfuscated copy (hops → `localHopsDelta`, with transport-header insertion
  /// for HEADER_1 announces); otherwise return `packet` unchanged. Mirrors the
  /// per-interface `should_apply_delta` / `mangle_hops` branch in Python
  /// `Transport.outbound()`'s broadcast loop.
  private func deltaMangled(_ packet: Packet, for iface: any Interface) -> Packet {
    guard shouldApplyDelta(packet, interface: iface) else { return packet }
    let insert = packet.packetType == .announce && packet.headerType == .type1
    return mangleHops(packet, hops: localHopsDelta, transportInsert: insert)
  }

  /// Hand `packet` to `interface` and count it.
  ///
  /// Mirrors Python's `Transport.transmit(interface, raw)` (`Transport.py:1325-1330`),
  /// which every outbound path funnels through and which increments `tx_packets` once the
  /// interface has accepted the frame. Eighteen sites in this file route through here.
  /// A counter maintained at each of those sites instead would only ever be as complete
  /// as the last one someone remembered to update.
  func transmit(_ packet: Packet, on interface: any Interface) throws {
    try interface.send(packet)
    metricsLock.lock()
    txPackets += 1
    metricsLock.unlock()
  }

  /// Broadcast on every online routing-endpoint interface *except* the one specified.
  ///
  /// Used when relaying an announce so it doesn't go back where it
  /// came from.
  public func send(_ packet: Packet, exceptInterface excluded: Interface) {
    for interface in interfaces
    where interface.isOnline && interface.isRoutingEndpoint && interface !== excluded {
      try? transmit(packet, on: interface)
      // Mirrors Python: `interface.sent_announce()` when relaying an announce.
      if packet.packetType == .announce {
        notifyOutgoingAnnounce(on: interface, size: packet.rawByteCount)
      }
    }
  }

  /// Convenience—announce an inbound destination on all interfaces.
  @discardableResult
  /// Announce a destination on all interfaces, or a specific interface.
  /// - Parameter onInterface: If specified, the announce is only sent on this interface.
  ///   Mirrors Python's `Destination.announce(attached_interface=...)`.
  /// - Parameter isPathResponse: If true, the announce is sent as a path response (not re-forwarded).
  ///   Mirrors Python's `Destination.announce(path_response=True)`.
  public func announce(
    destination: Destination,
    appData: Data? = nil,
    ratchet: Data? = nil,
    isPathResponse: Bool = false,
    onInterface: (any Interface)? = nil
  ) throws -> PacketReceipt? {
    // An announce carrying the last one's emission second is dropped by every peer holding a
    // path (`Transport.py:2631-2638`), so it waits 2.5 s once and a further one is dropped
    // (`Destination.py:299-311`, RNS master bd1024ff).
    if !isPathResponse {
      timebaseLock.lock()
      let sameSecond = Int(Date().timeIntervalSince1970) <= destination.announceTimebase
      let alreadyWaiting = destination.timebaseDeferredWaiting
      if sameSecond && !alreadyWaiting { destination.timebaseDeferredWaiting = true }
      timebaseLock.unlock()
      if sameSecond {
        if alreadyWaiting {
          Reticulum.log(
            "Timebase-equivalent announce emission with already deferred announce attempted on "
              + destination.hexHash + ", dropping", level: .warning)
          return nil
        }
        Reticulum.log(
          "Timebase-equivalent announce emission attempted on \(destination.hexHash), deferring",
          level: .debug)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2.5) { [weak self] in
          do {
            _ = try self?.announce(
              destination: destination, appData: appData, ratchet: ratchet,
              isPathResponse: isPathResponse, onInterface: onInterface)
          } catch {
            Reticulum.log(
              "Error while processing timebase-deferred announce: \(error)", level: .error)
          }
          self?.timebaseLock.lock()
          destination.timebaseDeferredWaiting = false
          self?.timebaseLock.unlock()
        }
        return nil
      }
    }
    // Python grinds a missing stamp on its stamper thread and announces once it's ready
    // (`Destination.py:313-316`). A persisted stamp loads on that thread too, so the first
    // announce after a start is asynchronous here even when no work is needed.
    if stamps.stampDestinations && destination.stamp == nil {
      enqueueStampedAnnounce(
        destination, appData: appData, ratchet: ratchet, isPathResponse: isPathResponse,
        onInterface: onInterface)
      return nil
    }
    return try emitAnnounce(
      destination, appData: appData, ratchet: ratchet, isPathResponse: isPathResponse,
      onInterface: onInterface)
  }

  /// Announces queued for a stamp, by destination.
  ///
  /// A later one replaces one still queued (`Transport.py:111-115`, `:1529-1531`). Guarded by
  /// `timebaseLock`.
  var stampedAnnounces: [Data: (appData: Data?, ratchet: Data?, onInterface: (any Interface)?)] =
    [:]

  /// Python's `enqueue_stamped_announce` and `stamper_job` (`Transport.py:1529-1561`).
  ///
  /// The job emits through `_announce`, past the timebase check. Path responses aren't keyed.
  private func enqueueStampedAnnounce(
    _ destination: Destination, appData: Data?, ratchet: Data?, isPathResponse: Bool,
    onInterface: (any Interface)?
  ) {
    if !isPathResponse {
      timebaseLock.lock()
      let queued = stampedAnnounces[destination.hash] != nil
      stampedAnnounces[destination.hash] = (appData, ratchet, onInterface)
      timebaseLock.unlock()
      if queued { return }
    }
    let (settings, directory) = (stamps, stampsDirectory)
    stampQueue.async { [weak self] in
      guard let self else { return }
      var job = (appData: appData, ratchet: ratchet, onInterface: onInterface)
      if !isPathResponse {
        self.timebaseLock.lock()
        job = self.stampedAnnounces.removeValue(forKey: destination.hash) ?? job
        self.timebaseLock.unlock()
      }
      guard destination.awaitStamp(settings, directory: directory) else {
        Reticulum.log(
          "Could not generate destination stamp for \(destination.hexHash), announce "
            + "emission cancelled", level: .warning)
        return
      }
      _ = try? self.emitAnnounce(
        destination, appData: job.appData, ratchet: job.ratchet, isPathResponse: isPathResponse,
        onInterface: job.onInterface)
    }
  }

  /// Builds and sends the announce, Python's `Destination._announce`.
  private func emitAnnounce(
    _ destination: Destination, appData: Data?, ratchet: Data?, isPathResponse: Bool,
    onInterface: (any Interface)?
  ) throws -> PacketReceipt? {
    var trailer: Data?
    if stamps.stampDestinations {
      guard destination.awaitStamp(stamps, directory: stampsDirectory) else { return nil }
      trailer = destination.stampTrailer(stamps)
    }
    let now = Date().timeIntervalSince1970
    let packet = try Announce.make(
      for: destination, appData: appData, ratchet: ratchet, timestamp: now,
      isPathResponse: isPathResponse, stampTrailer: trailer)
    timebaseLock.lock()
    destination.announceTimebase = Int(now)
    timebaseLock.unlock()
    if let iface = onInterface {
      try transmit(packet, on: iface)
      return nil
    }
    return try send(packet, generateReceipt: false)
  }

  /// Default receipt timeout for a destination: `get_first_hop_timeout + TIMEOUT_PER_HOP *
  /// hops_to` (`Packet.py:432-433`).
  private func defaultTimeout(for destinationHash: Data) -> TimeInterval {
    firstHopTimeout(for: destinationHash) + Constants.defaultPerHopTimeout
      * TimeInterval(hopsToOrUnknown(destinationHash))
  }

  // MARK: - Inbound

  /// Wire-format hash of the well-known path-request destination, plain
  /// kind, name "rnstransport.path.request"—matches the Python
  /// reference `Transport.path_request_destination`.
  public static let pathRequestDestinationHash: Data = {
    let nameHash = Destination.computeNameHash(
      appName: "rnstransport",
      aspects: ["path", "request"]
    )
    return Destination.computeHash(identity: nil, nameHash: nameHash, kind: .plain)
  }()

  /// Wire-format hash of the well-known tunnel synthesize destination, plain
  /// kind, name "rnstransport.tunnel.synthesize"—matches Python
  /// `Transport.tunnel_synthesize_destination`.
  public static let tunnelSynthesizeHash: Data = {
    let nameHash = Destination.computeNameHash(
      appName: "rnstransport",
      aspects: ["tunnel", "synthesize"]
    )
    return Destination.computeHash(identity: nil, nameHash: nameHash, kind: .plain)
  }()

  /// Python's `Transport.control_hashes`: the path-request and tunnel-synthesize
  /// destinations (`Transport.py:359`, `:365`).
  static let controlHashes: Set<Data> = [pathRequestDestinationHash, tunnelSynthesizeHash]

  // MARK: - Inbound pipeline

  /// The raw half of `Transport.inbound`: IFAC, frame size and unpacking, then `inbound`.
  ///
  /// Returns `preprocess_inbound`'s verdict (`Transport.py:1987-1995`).
  private func preprocessRaw(_ rawBytes: Data, from sourceInterface: any Interface) -> Bool {
    guard let verified = sourceInterface.unwrapIfac(rawBytes) else {
      // Python counts every one of these through `interface.ifac_violation()`
      // (`Transport.py:1715`, `:1749`, `:1773`, `:1777`, `:1784`). This port
      // decides all five inside `unwrapIfac`, so one call covers them.
      self.notifyIfacViolation(on: sourceInterface)
      return false
    }
    // `if interface and len(raw) > interface.HW_MTU + (interface.ifac_size or 0):
    //      return interface.protocol_violation(...)` (`Transport.py:1789`, RNS 1.5.0).
    //
    // A frame past the medium's own hardware MTU can't have a legitimate origin
    // by a peer on that medium. This port bounded frame size only inside the HDLC
    // deframer, which leaves UDP, RNode/KISS, AutoInterface, Weave and the KISS-framed
    // I2P path with no inbound bound at all. Here—the one funnel every interface's
    // raw bytes pass through—covers all of them, which is the same reason Python
    // moved the check to `preprocess_inbound` rather than into each interface.
    //
    // Python compares against `HW_MTU`, which its base class leaves as `None`; the
    // resulting `None + int` would raise, and `inbound`'s blanket `except`
    // (`Transport.py:1683`) would turn that into a logged drop of every packet on such
    // an interface. Every shipped interface sets one, so that branch is unreachable
    // upstream—skipping the check when `hwMtu` is nil keeps the reachable behaviour
    // and declines to reproduce the unreachable bug.
    //
    // The comparison is against the *post-IFAC* bytes on both sides: Python runs
    // `handle_ifac` first (`:1766`) and still adds `ifac_size` back into the
    // allowance, so a frame that filled the medium before the tag was stripped is
    // still accepted.
    if let hwMtu = sourceInterface.hwMtu,
      verified.count > hwMtu + sourceInterface.ifacSize
    {
      self.notifyProtocolViolation(on: sourceInterface)
      return false
    }
    guard let packet = try? Packet.unpack(verified) else {
      // `protocol_violation(f"Malformed packet ({len(raw)} bytes)")`
      // (`Transport.py:1794`).
      self.notifyProtocolViolation(on: sourceInterface)
      return false
    }
    // `if len(raw) > RNS.Reticulum.MTU: return ... protocol_violation("Excessive
    // announce packet frame size ...")` (`Transport.py:1804`).
    //
    // Announces are the one packet type every transport node floods onward, so an
    // unbounded one is an amplification path rather than merely a large frame. The
    // ceiling is the protocol MTU, not the interface's—a legitimate announce fits in
    // 500 bytes on every medium, so a larger one is malformed no matter how wide the
    // link that carried it.
    if packet.packetType == .announce, verified.count > Constants.mtu {
      self.notifyProtocolViolation(on: sourceInterface)
      return false
    }
    return self.inbound(packet, from: sourceInterface)
  }

  /// `accepted_inbound` and `filtered_inbound`, crediting a spawned interface's parent too
  /// (`Transport.py:1973-1985`).
  func accountInbound(_ bytes: Int, on interface: any Interface, accepted: Bool) {
    tracker(for: interface)?.recordInbound(bytes: bytes, accepted: accepted)
    if let parent = (interface as? any SpawnedInterface)?.spawningInterface {
      tracker(for: parent)?.recordInbound(bytes: bytes, accepted: accepted)
    }
  }

  /// Python's `Transport.inbound` for an unpacked packet (`Transport.py:1682-1897`).
  ///
  /// Runs `preprocess_inbound` on the calling thread. A packet that survives it queues under
  /// its traffic class for the drain worker, or runs to completion here when no worker runs.
  /// Returns `preprocess_inbound`'s verdict, which decides `rxb` or `frxb` (`Transport.py:1990`).
  @discardableResult
  func inbound(_ packet: Packet, from interface: Interface, trafficClass: TrafficClass = .data)
    -> Bool
  {
    var batched = false
    guard
      let trafficClass = preprocessInbound(
        packet, from: interface, trafficClass: trafficClass, batched: &batched)
    else { return batched }
    let item = InboundPacket(packet: packet, interface: interface, trafficClass: trafficClass)
    guard let queues = currentInboundQueues() else {
      processInbound(item)
      return true
    }
    if !queues.put(item, trafficClass: trafficClass) {
      Reticulum.log(
        "Dropping inbound packet, queue is full (tc=\(trafficClass.rawValue))", level: .extreme)
    }
    return true
  }

  /// Runs the whole inbound path on the calling thread, bypassing the queues.
  func handleIncoming(packet: Packet, from interface: Interface) {
    var batched = false
    guard
      let trafficClass = preprocessInbound(
        packet, from: interface, trafficClass: .data, batched: &batched)
    else { return }
    processInbound(InboundPacket(packet: packet, interface: interface, trafficClass: trafficClass))
  }

  /// Heights and drop counts of the inbound queues, or `nil` while no drain worker runs.
  public func inboundQueueSnapshot() -> InboundQueueSnapshot? {
    currentInboundQueues()?.snapshot()
  }

  /// Capacities of the running inbound queues, per `TrafficClass.rawValue`, or empty while
  /// no drain worker runs.
  public var inboundQueueLengths: [Int] {
    inboundQueueLock.lock()
    defer { inboundQueueLock.unlock() }
    return runningInboundQueueLengths
  }

  private func currentInboundQueues() -> InboundQueues<InboundPacket>? {
    inboundQueueLock.lock()
    defer { inboundQueueLock.unlock() }
    return inboundQueues
  }

  /// Builds the queues from the configured capacities and spawns the drain worker
  /// (`Transport.py:310-317`, `:526-529`).
  private func startInboundWorker() {
    let lengths = [
      Reticulum.defaultDataQueueLength(), Reticulum.defaultAnnounceQueueLength(),
      Reticulum.defaultPrQueueLength(), Reticulum.defaultIlQueueLength(),
    ]
    let queues = InboundQueues<InboundPacket>(
      dataLength: lengths[0], announceLength: lengths[1], pathRequestLength: lengths[2],
      ingressLimitedLength: lengths[3])
    inboundQueueLock.lock()
    let previous = inboundQueues
    inboundQueues = queues
    runningInboundQueueLengths = lengths
    inboundQueueLock.unlock()
    previous?.close()

    // `Transport.inbound_job` (`Transport.py:1899-1912`). The worker holds the transport
    // weakly: `deinit` closes the queues, which ends the loop.
    let worker = Thread { [weak self] in
      while let item = queues.get() {
        guard let self else { return }
        self.drainInbound(item)
      }
    }
    worker.name = Transport.inboundWorkerName
    worker.qualityOfService = .userInitiated
    worker.start()
  }

  /// Closes the queues, which discards what they hold and ends the drain worker.
  private func stopInboundWorker() {
    inboundQueueLock.lock()
    let queues = inboundQueues
    inboundQueues = nil
    runningInboundQueueLengths = []
    inboundQueueLock.unlock()
    queues?.close()
  }

  /// Hands one queued packet to `_inbound`.
  private func drainInbound(_ item: InboundPacket) {
    // `if not packet.receiving_interface.online: return` (`Transport.py:1916`). Only a queued
    // packet can outlive its interface; one handled inline comes straight from the reader.
    guard item.interface.isOnline else { return }
    processInbound(item)
  }

  /// `preprocess_inbound` from the packet filter on (`Transport.py:1795-1888`).
  ///
  /// Returns the class the packet queues under, or `nil` when it stops here. `batched` is set
  /// for a path request joined to one in flight, which Python counts as accepted
  /// (`Transport.py:2258`).
  private func preprocessInbound(
    _ packet: Packet, from interface: Interface, trafficClass: TrafficClass, batched: inout Bool
  ) -> TrafficClass? {
    // Cache packet PHY stats under `metricsLock`: Python's local_client_rssi/snr/q caches
    // (LOCAL_CLIENT_CACHE_MAXSIZE = 512). Preprocessing runs concurrently across interfaces,
    // so the hash is computed outside the lock.
    if packet.rssi != nil || packet.snr != nil || packet.quality != nil,
      let pktHash = try? packet.truncatedPacketHash()
    {
      metricsLock.lock()
      if let rssi = packet.rssi {
        packetRssiCache.append((hash: pktHash, rssi: rssi))
        if packetRssiCache.count > Transport.localClientCacheMaxSize {
          packetRssiCache.removeFirst()
        }
      }
      if let snr = packet.snr {
        packetSnrCache.append((hash: pktHash, snr: snr))
        if packetSnrCache.count > Transport.localClientCacheMaxSize { packetSnrCache.removeFirst() }
      }
      if let quality = packet.quality {
        packetQCache.append((hash: pktHash, quality: quality))
        if packetQCache.count > Transport.localClientCacheMaxSize { packetQCache.removeFirst() }
      }
      metricsLock.unlock()
    }

    // `if interface.hop_limiter and not packet.hops < interface.hop_limiter` and
    // `if not packet.hops < Transport.HOP_LIMITER` (`Transport.py:2108-2109`).
    if let limit = interface.interfaceState.hopLimiter, limit != 0, Int(packet.hops) >= limit {
      return nil
    }
    guard Int(packet.hops) < hopLimiter else { return nil }

    // `if not Transport.packet_filter(packet): return interface.packet_filter_hit()`
    // (`Transport.py:1795`). The verdict only: `_inbound` records the hash
    // (`Transport.py:1957-1960`), which `processInbound` does.
    guard packetFilter(packet) else {
      notifyPacketFilterHit(on: interface)
      return nil
    }

    // `Transport.rx_packets += 1` (`Transport.py:1798`)—after the packet filter and
    // before the hop increment, so a frame the filter rejected is never counted as
    // received traffic. `rnstatus -p` divides this into the sampling interval.
    metricsLock.lock()
    rxPackets += 1
    metricsLock.unlock()

    if packet.packetType == .announce {
      return admitAnnounce(packet, from: interface, trafficClass: max(trafficClass, .announce))
    }
    if isPathRequest(packet) {
      guard let admitted = admitPathRequest(packet, from: interface, batched: &batched) else {
        return nil
      }
      return max(trafficClass, admitted)
    }
    return trafficClass
  }

  /// Python's `_inbound` (`Transport.py:1914`) from the hashlist on.
  private func processInbound(_ item: InboundPacket) {
    let packet = item.packet
    let interface = item.interface

    // Drops a copy that queued behind an identical packet, where Python handles both: its
    // preprocessing checks the hashlist, and only `_inbound` records the hash.
    guard filterAndRecord(packet: packet) else { return }

    relayPlainBroadcast(packet, from: interface)

    // `if packet.context == CACHE_REQUEST: if cache_request_packet(packet): return`, inside the
    // transport block (`Transport.py:1997`, `:2012-2013`). Outside it, a link's request reaches
    // `handleLinkData`, which answers on the link.
    if packet.context == .cacheRequest, entersTransportBlock(packet, from: interface),
      cacheRequestPacket(packet)
    {
      return
    }

    if isPathRequest(packet) {
      handlePathRequest(
        packet, from: interface, ingressLimited: item.trafficClass == .ingressLimited)
      return
    }

    if packet.packetType == .data,
      packet.destinationType == .plain,
      packet.destinationHash == Transport.tunnelSynthesizeHash
    {
      handleTunnelSynthesizePacket(data: packet.data, from: interface)
      return
    }

    // A local link takes DATA and resource proofs only from its attached interface
    // (`Transport.py:2974`, `Link.py:1027`); packet proofs are signature-checked from anywhere
    // (`Transport.py:3124-3131`). A DATA copy from elsewhere leaves the hashlist, so the
    // genuine one still gets through (`Transport.py:2993`).
    if packet.destinationType == .link,
      packet.packetType == .data || packet.context == .resourceProof,
      let link = lookupLink(packet.destinationHash), link.attachedInterface !== interface
    {
      if packet.packetType == .data { discardPacketHash(packet) }
      return
    }

    switch packet.packetType {
    case .announce:
      handleAnnounce(packet, from: interface)
    case .linkRequest:
      handleLinkRequest(packet, from: interface)
    case .proof where packet.context == .lrproof:
      handleLinkRequestProof(packet, from: interface)
    case .data where packet.destinationType == .link && packet.context == .lrrtt:
      handleLinkRTT(packet, from: interface)
    case .data where packet.destinationType == .link && packet.context == .linkClose:
      handleLinkClose(packet, from: interface)
    case .data where packet.destinationType == .link:
      handleLinkData(packet, from: interface)
    case .proof where packet.destinationType == .link:
      // Non-LRPROOF proofs over a link (for example, RESOURCE_PRF) are
      // encrypted with the link key—let Link.receive decrypt them.
      handleLinkData(packet, from: interface)
    case .proof where packet.destinationType != .link:
      // Explicit proof for a sent DATA packet. Try to match it to an
      // outstanding receipt before handing off to general delivery.
      handleProofDelivery(packet, from: interface)
    case .data, .proof:
      handleDelivery(packet, from: interface)
    }
  }

  private func handleLinkRequest(_ packet: Packet, from interface: Interface) {
    lock.lock()
    let destination = registeredDestinations[packet.destinationHash]
    let path = paths[packet.destinationHash]
    lock.unlock()

    // Use the destination's own identity to answer the link request.
    // This is correct: each registered destination carries its private
    // identity, so no transport-wide identity is needed here.
    //
    // A local destination answers only a request carrying no transport ID or this node's
    // (`Transport.py:2541`), and whose header names the destination's type (`:2543`). A
    // shared-instance client's filter passes one in transport to its instance (`:1627`).
    if let destination, let owner = destination.identity, destination.acceptsLinks,
      destination.kind.rawValue == packet.destinationType.rawValue,
      packet.transportID == nil || packet.transportID == transportInstanceID
    {
      var request = received(packet, on: interface)
      clampLocalLinkRequestMtu(&request, on: interface)
      do {
        let link = try Link.answer(
          request: request,
          destination: destination,
          owner: owner,
          transport: self
        )
        link.onEstablished = { [weak self] l in
          self?.onLinkEstablished?(l)
          destination.onLinkEstablished?(l)
        }
        link.startWatchdog()
        try link.sendProof()
      } catch {
        // Malformed request—drop silently.
      }
      return
    }

    // link_id derives from the LRR packet's hashable part with signalling bytes
    // stripped—mirrors Python's Link.link_id_from_lr_packet so all nodes
    // (initiator, relay, responder) agree on the same link_id value.
    guard let linkIDHashable = try? Link.linkIDHashable(for: packet, dataLength: packet.data.count)
    else {
      return
    }
    let linkID = Hashes.truncatedHash(linkIDHashable)
    onLinkRequest?(packet.destinationHash, linkID)

    // Not for this node—forward toward the responder if a path is known, and
    // remember the link's two-sided routing so the proof/RTT/close
    // packets that come back addressed to link_id can be steered.
    guard let path, relays(packet, from: interface, along: path) else { return }
    guard packet.hops < propagationLimit else { return }
    guard let outbound = path.nextHopInterface, outbound.isOnline else { return }
    guard outbound !== interface else { return }
    let now = Date()
    // `proof_timeout = extra_link_proof_timeout(outbound_interface) + now +
    // ESTABLISHMENT_TIMEOUT_PER_HOP * max(1, remaining_hops)` (`Transport.py:2061-2062`).
    let remainingHops = pythonHops(of: path)
    let proofTimeout = now.addingTimeInterval(
      Transport.extraLinkProofTimeout(for: outbound)
        + Link.establishmentTimeoutPerHop * TimeInterval(max(1, remainingHops)))
    let route = LinkRoute(
      linkID: linkID,
      initiatorSideInterface: interface,
      responderSideInterface: outbound,
      initiatorSideInterfaceName: interface.name,
      responderSideInterfaceName: outbound.name,
      destinationHash: packet.destinationHash,
      lastHeard: now,
      remainingHops: remainingHops,
      takenHops: Transport.pythonInboundHops(packet.hops, on: interface, transport: self),
      proofTimeout: proofTimeout
    )
    lock.lock()
    linkRoutes[linkID] = route
    lock.unlock()

    var forwarded = packet
    // instance_local_link: a link whose both ends are local clients of this
    // instance stays local, so keep real hops; otherwise obfuscate a link
    // request relayed on behalf of a local client. Python inbound() line 1731.
    let instanceLocalLink = isLocalClientInterface(interface) && isLocalClientInterface(outbound)
    forwarded.hops = relayHops(packet, from: interface, staysLocal: instanceLocalLink)

    // A link request takes the data branches (`Transport.py:2024-2054`). A responder accepts
    // one addressed to it or to nobody (`:2540`).
    addressRelayed(&forwarded, toward: path)

    // Clamp/strip the link-request MTU signalling for the next hop (mirrors
    // Python's link-MTU handling in `Transport.inbound()`). This is safe for
    // routing because the link_id is hashed with signalling bytes removed.
    clampRelayedLinkRequestMtu(&forwarded, prevHop: interface, nextHop: outbound)

    try? transmit(forwarded, on: outbound)
    markPathUsed(packet.destinationHash)
  }

  /// Clamp or strip the 3-byte MTU signalling tail of a relayed LINKREQUEST so
  /// the link isn't negotiated above what a relay hop can carry. Mirrors
  /// Python `Transport.inbound()` (lines ~1604-1626):
  ///   - next hop declares no HW MTU, or can't autoconfigure/fixed MTU →
  ///     disable the upgrade and drop the signalling bytes;
  ///   - otherwise, if the next- or prev-hop HW MTU is below the requested
  ///     path MTU, clamp the signalling to the smallest HW MTU on the path.
  /// With Swift's production interfaces (all `hwMtu == nil`) only the strip
  /// branch fires today; tests with an
  /// interface that declares HW MTU, ready for when real interfaces do.
  private func clampRelayedLinkRequestMtu(
    _ packet: inout Packet,
    prevHop: any Interface, nextHop: any Interface
  ) {
    let base = Constants.keySize
    guard packet.data.count == base + 3,
      let pathMtu = Link.mtuFromSignalling(Data(packet.data.suffix(3)))
    else { return }  // no MTU signalling present
    let nhMtu = nextHop.hwMtu
    let phMtu = prevHop.hwMtu
    if nhMtu == nil || (!nextHop.autoconfigureMtu && !nextHop.fixedMtu) {
      // Next hop can't carry an upgraded MTU—disable the upgrade.
      packet.data = Data(packet.data.prefix(base))
    } else if let nh = nhMtu, nh < pathMtu || (phMtu.map { $0 < pathMtu } ?? false) {
      // Clamp to the smallest HW MTU on the path. INTENTIONAL DIVERGENCE
      // from Python: when the next hop reports an MTU below the path MTU
      // but the prev hop reports no HW MTU, Python computes `min(nh, None)`,
      // raises TypeError, and *drops* the link request. This port instead clamps to
      // the next-hop MTU (the binding constraint when the prev hop is
      // unknown) and forward, so a recoverable link still establishes—strictly
      // better than dropping it on a Python `min(None)` crash.
      let clamped = min(nh, phMtu ?? nh)
      packet.data = Data(packet.data.prefix(base)) + Link.mtuSignallingBytes(mtu: clamped)
    }
  }

  /// A local destination's link can't negotiate above what the receiving interface carries
  /// (`Transport.py:2944-2962`): no HW MTU drops the signalling, and an interface that can't
  /// autoconfigure or fix its MTU caps the link at the base 500.
  private func clampLocalLinkRequestMtu(_ packet: inout Packet, on interface: any Interface) {
    let base = Constants.keySize
    guard packet.data.count == base + 3,
      let pathMtu = Link.mtuFromSignalling(Data(packet.data.suffix(3))), pathMtu > 0
    else { return }
    guard let hwMtu = interface.hwMtu else {
      packet.data = Data(packet.data.prefix(base))
      return
    }
    let nhMtu = interface.autoconfigureMtu || interface.fixedMtu ? hwMtu : Constants.mtu
    if nhMtu < pathMtu {
      packet.data = Data(packet.data.prefix(base)) + Link.mtuSignallingBytes(mtu: nhMtu)
    }
  }

  private func handleLinkRequestProof(_ packet: Packet, from interface: Interface) {
    if let link = lookupLink(packet.destinationHash) {
      // `packet.hops` as `inbound` leaves it, the count `link.expected_hops` holds
      // (`Link.py:281`).
      let proof = received(packet, on: interface)
      let proofHops = Int(proof.hops)
      // Python's `hops_to` returns PATHFINDER_M for an unknown path, never
      // None, so `link.expected_hops` is always an int and a pathless link
      // compares against a sentinel that can never equal a real hop count—that is,
      // it ALWAYS disagrees and always re-balances. Swift models the
      // unknown case as nil, so map it onto the same sentinel; treating nil
      // as "agrees" would skip re-balancing for exactly the pathless links
      // that most need it.
      if (link.expectedHops ?? Transport.pathfinderM) != proofHops {
        // RNS 1.4.1 path re-balancing at the link terminus. Python
        // re-balances *before* validating the proof, and then accepts the
        // proof only if the hop counts agree (Transport.py:2276-2317):
        // re-balancing sets `expected_hops = packet.hops`, so a successful
        // re-balance is what makes them agree. Ordering matters twice
        // over—the path table and `expectedHops` must be corrected
        // before the link goes active, or every `onEstablished` observer
        // reads the stale hop count.
        //
        // Re-balancing verifies the signature itself rather than relying
        // on `validateProof`, which hasn't run yet; a forged proof
        // therefore still can't move a path.
        if Transport.allowLinkPathRebalance, link.status == .pending,
          link.proofSignatureIsValid(proof)
        {
          rebalancePath(for: link, toHops: proofHops)
        }
        // Still disagreeing means the re-balance didn't happen—disabled,
        // already latched for this link, or a bad signature. In
        // every one of those cases Python never reaches `validate_proof`
        // and the link simply stays pending until it times out.
        guard (link.expectedHops ?? Transport.pathfinderM) == proofHops else { return }
      }
      // A proof over the expected hops for a link in Python's `pending_links_map` enters the
      // list (`Transport.py:2713-2717`).
      if link.role == .initiator, link.status == .pending { addPacketHash(packet) }
      do {
        try link.validateProof(proof)
        markPathResponsive(for: link.destination.hash)  // `Link.py:513`
        // Fire the transport-level callback for the initiator side.
        // The destination's onLinkEstablished is intentionally NOT
        // fired here—it belongs to the responder side and is wired
        // in handleLinkRequest.
        onLinkEstablished?(link)
      } catch {
        // Bad proof—drop.
      }
      return
    }
    // Relay path (`Transport.py:2612-2672`). The relay forwards a proof only over the remaining
    // hops it expects, and only once the signature checks out. This is the one place the relay
    // can examine a proof, so every condition lives here rather than inside
    // `forwardLinkTraffic`, which carries ordinary link traffic that has no signature to check.
    lock.lock()
    let stored = linkRoutes[packet.destinationHash]
    lock.unlock()
    guard var route = stored else { return }
    let proofHops = Int(inboundHops(of: packet, on: interface))

    // The signature's verdict, or nil when Python reaches none. A proof travels
    // responder→initiator, so it must arrive on the side facing the responder:
    // `packet.receiving_interface == link_entry[IDX_LT_NH_IF]` (`:2615`, `:2642`). Without
    // this, anyone on the initiator side can replay a genuine proof back at the responder.
    // Then the length (`:2617`, `:2644`). Then `RNS.Identity.recall`, whose `None` dies on
    // `.get_public_key()` inside `except Exception` (`:2639`, `:2670`): logged, not
    // transmitted, and no protocol violation, because the proof may be genuine and this node
    // can't tell.
    let proofLength = Constants.signatureLength + Constants.halfKeySize
    let verdict: Bool? = {
      guard interface === route.responderSideInterface,
        packet.data.count == proofLength || packet.data.count == proofLength + 3,
        let responderIdentity = recall(identity: route.destinationHash)
      else { return nil }
      return Link.proofSignatureIsValid(packet, responderIdentity: responderIdentity)
    }()

    if proofHops != route.remainingHops, Transport.allowLinkPathRebalance, verdict == true {
      route = rebalanceRelayedPath(packet.destinationHash, toHops: proofHops) ?? route
    }
    // `Received link request proof with hop mismatch ... not transporting it` (`:2672`).
    guard proofHops == route.remainingHops, let verdict else { return }
    guard verdict else {
      notifyProtocolViolation(on: interface)
      return
    }

    // `link_table[…][IDX_LT_VALIDATED] = True` (Transport.py:2661). Set only here, after
    // the signature verified, so the flag records verification rather than arrival.
    //
    // Python sets it one line below its transmit, this port one line ahead. The
    // verification that the flag records has already happened either way—the signature
    // guard sits directly ahead of it—but the transmit isn't a boundary here.
    // Python's goes out through a socket, so the initiator's reply arrives on a later
    // pass, while an in-process interface calls straight through: the initiator receives
    // the proof and answers with a link RTT packet *inside* `forwardLinkTraffic`, and that
    // reply reaches the validation gate before this line would otherwise run.
    lock.lock()
    linkRoutes[packet.destinationHash]?.validated = true
    lock.unlock()

    forwardLinkTraffic(packet, from: interface)

    // Mirrors Python Transport.py line 2199:
    //   RNS.Identity._used_destination_data(link_entry[IDX_LT_DSTHASH])
    // Mark the destination as recently used so cleanKnownDestinations doesn't
    // evict it while the link is active. Only fires when the destination hash
    // is already known (markDestinationUsed returns false otherwise).
    markDestinationUsed(route.destinationHash)
    if !isConnectedToSharedInstance { markPathResponsive(for: route.destinationHash) }  // `:2938`
  }

  /// Moves a relayed link's remaining hops, and the path behind it, to a verified proof's
  /// count (`Transport.py:2630-2634`).
  ///
  /// A route whose proof already validated keeps its count. Returns the route as it stands.
  private func rebalanceRelayedPath(_ linkID: Data, toHops hops: Int) -> LinkRoute? {
    lock.lock()
    defer { lock.unlock() }
    guard var route = linkRoutes[linkID], !route.validated else { return linkRoutes[linkID] }
    route.remainingHops = hops
    linkRoutes[linkID] = route
    if var entry = paths[route.destinationHash] {
      entry.hops = wireHops(fromPythonHops: hops, on: entry.nextHopInterface)
      paths[route.destinationHash] = entry
    }
    _ = markPathResponsiveLocked(route.destinationHash)  // `Transport.py:2907`
    return route
  }

  /// Correct this link's hop expectation, and the path table entry behind it,
  /// from a link-request proof that arrived over a different number of hops
  /// than the path table predicted.
  ///
  /// This is RNS 1.4.1's dynamic path re-balancing at the link terminus
  /// (Python `Transport.inbound`, the `for link in Transport.pending_links`
  /// block). A link request is the first real round-trip to a destination, so
  /// its proof is the earliest trustworthy measurement of the true hop count
  ///—announces may have arrived over a longer route, or the topology may
  /// have shortened since. Correcting the path table here makes every
  /// subsequent packet to that destination use the right hop expectation
  /// instead of waiting for the next announce.
  ///
  /// Latched by `link.rebalanced` so each link re-balances at most once,
  /// matching Python's `if not link.rebalanced:` guard.
  ///
  /// `hops` is Python's count, which `path_entry[IDX_PT_HOPS] = packet.hops` stores
  /// (`Transport.py:2707`).
  private func rebalancePath(for link: Link, toHops hops: Int) {
    // Claim the latch on the link first, under the link's own lock and
    // *before* taking `lock`: a read-then-write across two threads could
    // otherwise let two proofs both pass the guard, and taking `lock` while
    // holding a link lock would invert the established order.
    guard link.claimRebalance(toHops: hops) else { return }
    lock.lock()
    defer { lock.unlock() }
    let destinationHash = link.destination.hash
    if var entry = paths[destinationHash], pythonHops(of: entry) != hops {
      entry.hops = wireHops(fromPythonHops: hops, on: entry.nextHopInterface)
      paths[destinationHash] = entry
    }
    _ = markPathResponsiveLocked(destinationHash)  // `Transport.py:2983`
  }

  private func handleLinkRTT(_ packet: Packet, from interface: Interface) {
    if let link = lookupLink(packet.destinationHash) {
      try? link.receiveRTT(received(packet, on: interface))
      return
    }
    forwardLinkTraffic(packet, from: interface)
  }

  private func handleLinkData(_ packet: Packet, from interface: Interface) {
    if let link = lookupLink(packet.destinationHash) {
      // A link's CACHE_REQUEST is a plaintext packet hash, answered from the packet cache on
      // the link (`Transport.py:2575-2581`).
      if packet.packetType == .data, packet.context == .cacheRequest {
        if let cached = getCachedPacket(hash: packet.data) {
          _ = try? send(
            Packet(
              destinationType: .link, packetType: cached.packetType,
              destinationHash: packet.destinationHash, context: cached.context, data: cached.data),
            generateReceipt: false)
        }
        return
      }
      try? link.receive(received(packet, on: interface), from: interface)
      return
    }
    forwardLinkTraffic(packet, from: interface)
  }

  private func handleLinkClose(_ packet: Packet, from interface: Interface) {
    if let link = lookupLink(packet.destinationHash) {
      link.receiveTeardown(received(packet, on: interface))
      return
    }
    forwardLinkTraffic(packet, from: interface)
  }

  func lookupLink(_ linkID: Data) -> Link? {
    lock.lock()
    defer { lock.unlock() }
    return links[linkID]
  }

  private func forwardLinkTraffic(_ packet: Packet, from sourceInterface: Interface) {
    guard packet.hops < propagationLimit else { return }
    lock.lock()
    let stored = linkRoutes[packet.destinationHash]
    lock.unlock()
    guard var route = stored else { return }
    // `if not link_entry[IDX_LT_VALIDATED]: ... protocol_violation("Link packet received
    // before link validation")` (`Transport.py:2124-2128`). A link-table entry appears when
    // a transport node relays a link request, and turns valid only once that node verifies the
    // responder's proof. Carrying traffic before that means forwarding packets for a link
    // that may never complete, and anyone can arrange it by pushing a link request through
    // the node.
    //
    // Upstream's condition excludes ANNOUNCE, LINKREQUEST and LRPROOF (`:2123`), and only
    // the last can reach this function. A proof relayed from `handleLinkRequestProof`
    // arrives with the flag already up, so the exemption changes nothing on that path—but
    // it's upstream's condition, and it keeps a proof arriving by any other route (a
    // duplicate, or one for a torn-down link) from charging the sender.
    if packet.context != .lrproof, !route.validated {
      notifyProtocolViolation(on: sourceInterface)
      return
    }
    let initIface = route.initiatorSideInterface
    let respIface = route.responderSideInterface
    // A non-transport shared instance still relays link traffic when either
    // side of the link is a directly connected local client (Python's
    // for_local_client_link, Transport.py:1573).
    let touchesLocalClient =
      (initIface.map(isLocalClientInterface) ?? false)
      || (respIface.map(isLocalClientInterface) ?? false)
    guard transportEnabled || touchesLocalClient else { return }
    let rawCount = (try? packet.packedBytes())?.count ?? 0
    // `if not Transport.is_local_client_interface(packet.receiving_interface):
    // Transport.link_rxb += len(packet.raw)` (`Transport.py:2509-2510`).
    if packet.context != .lrproof, !isLocalClientInterface(sourceInterface) {
      addLinkTraffic(rx: rawCount)
    }
    // Steer to the side that didn't deliver the packet—compared by identity, not by
    // name. With names, a hairpin between two clients of one listening interface compares
    // two equal strings, matches the first branch, and sends the packet back out the
    // interface it arrived on (`bugs/027`).
    //
    // Each direction travels only over its own count (`Transport.py:2133-2150`):
    // `IDX_LT_REM_HOPS` from the responder's side, `IDX_LT_HOPS` from the initiator's, and
    // either when one interface serves both sides. Python's block exempts a proof (`:2123`),
    // whose count `handleLinkRequestProof` already checked (`:2641`).
    let hops = Int(inboundHops(of: packet, on: sourceInterface))
    let linkTableTraffic = packet.context != .lrproof
    let outboundCandidate: (any Interface)?
    if let initIface, initIface === respIface {
      guard !linkTableTraffic || hops == route.remainingHops || hops == route.takenHops else {
        return
      }
      outboundCandidate = initIface
    } else if sourceInterface === respIface {
      guard !linkTableTraffic || hops == route.remainingHops else { return }
      outboundCandidate = initIface
    } else if sourceInterface === initIface {
      guard !linkTableTraffic || hops == route.takenHops else { return }
      outboundCandidate = respIface
    } else {
      return
    }
    guard let outbound = outboundCandidate else { return }
    // The hash enters the list once the packet is this node's turn (`Transport.py:2152-2156`).
    // The proof relay records nothing (`:2641-2669`).
    if linkTableTraffic { addPacketHash(packet) }
    guard outbound.isOnline else { return }
    var forwarded = packet
    // instance_local_link: both sides of this link are local clients, so the
    // traffic never leaves the local-client domain and must keep its real
    // hop count even under local hop-count obfuscation.
    let instanceLocalLink =
      (initIface.map(isLocalClientInterface) ?? false)
      && (respIface.map(isLocalClientInterface) ?? false)
    forwarded.hops = relayHops(packet, from: sourceInterface, staysLocal: instanceLocalLink)
    try? transmit(forwarded, on: outbound)
    route.lastHeard = Date()
    if linkTableTraffic {
      // `Transport.py:2547-2548`.
      if !isLocalClientInterface(outbound) { addLinkTraffic(tx: rawCount) }
      route.traffic += rawCount
    }
    lock.lock()
    linkRoutes[packet.destinationHash] = route
    paths[route.destinationHash]?.used = route.lastHeard  // `Transport.py:2437-2440`
    lock.unlock()
  }

  private func handleProofDelivery(_ packet: Packet, from interface: Interface) {
    let proofData = packet.data
    // packet.destinationHash is the truncated hash of the original DATA packet.
    let proofKey = packet.destinationHash

    // Multi-hop: check if this proof needs to be forwarded back via the reverse table.
    // Mirrors Python: if packet.destination_hash in Transport.reverse_table: forward it.
    reverseTableLock.lock()
    let reverseEntry = reverseTable.removeValue(forKey: proofKey)
    reverseTableLock.unlock()
    if let (receiveIface, outboundIface) = reverseEntry {
      // Only forward if the proof arrived on the outbound interface (it
      // came from the direction of the destination, not the source).
      if (interface as AnyObject) === (outboundIface as AnyObject) {
        var forwarded = packet
        // proof_for_local_client: the proof is headed back to a local
        // client, so it stays in the local domain—keep its real hops.
        let proofForLocalClient = isLocalClientInterface(receiveIface)
        forwarded.hops = relayHops(packet, from: interface, staysLocal: proofForLocalClient)
        try? transmit(forwarded, on: receiveIface)
      }
      // Don't stop here—also try to match against local receipts below
      // in case this relay is also the originator (uncommon but valid).
    }

    if proofData.count == PacketReceipt.explicitProofLength {
      // Explicit proof: [32-byte hash][64-byte sig]. Pre-filter by hash.
      let proofHash = proofData.prefix(Constants.fullHashLength)
      receiptsLock.lock()
      let match = receipts.first { $0.packetHash == proofHash }
      receiptsLock.unlock()
      if let match {
        // Hand the inbound packet to the receipt as well: it carries the PHY
        // metadata (rssi/snr/quality) the interface stamped on it, which is what
        // Python's `receipt.proof_packet` exposes. Mirrors Python's
        // `receipt.validate_proof_packet(packet)` (Transport.py:2302).
        match.validateExplicitProof(proofData, packet: received(packet, on: interface))
        return
      }
    } else if proofData.count == PacketReceipt.implicitProofLength {
      // Implicit proof: 64-byte signature only. Must try every receipt
      // (matches Python: "check every single outstanding receipt").
      receiptsLock.lock()
      let snapshot = receipts
      receiptsLock.unlock()
      let inbound = received(packet, on: interface)
      for receipt in snapshot where receipt.validateImplicitProof(proofData, packet: inbound) {
        receiptsLock.lock()
        receipts.removeAll { $0 === receipt }
        receiptsLock.unlock()
        return
      }
    }

    handleDelivery(packet, from: interface)
  }

  /// Relays a plain broadcast between the local clients and every other interface
  /// (`Transport.py:1977-1991`).
  ///
  /// From a local client, it goes out on every other interface; from anywhere else, to every
  /// local client. Python does this before, and independently of, the rest of its inbound
  /// handling, with transport on or off. Control traffic stays with its own
  /// handlers. Python transmits on every interface; this port skips the listeners, whose
  /// `send` would repeat the copy each of their connections already gets.
  private func relayPlainBroadcast(_ packet: Packet, from interface: any Interface) {
    guard packet.destinationType == .plain, packet.transportType == .broadcast,
      !Transport.controlHashes.contains(packet.destinationHash)
    else { return }
    let targets: [any Interface]
    if fromLocalClient(interface: interface) {
      targets = interfaces.filter { $0 !== interface && $0.isOnline && $0.isRoutingEndpoint }
    } else {
      targets = localClientServingInterfaces(excluding: nil)
    }
    for target in targets { try? transmit(packet, on: target) }
  }

  /// Whether `packet` is a path request: a `.data` packet for the `.plain`
  /// `rnstransport.path.request` destination.
  ///
  /// Python's `preprocess_inbound` admits any packet other than an announce for that hash
  /// (`Transport.py:1827`), but only a data packet reaches `path_request_handler`. Admitting
  /// the rest would let a packet that nothing answers spend a tag and hold its target's
  /// in-flight gate until `PATH_REQUEST_GATE_TIMEOUT` (`Transport.py:997`), batching genuine
  /// requests for that target behind it.
  private func isPathRequest(_ packet: Packet) -> Bool {
    packet.packetType == .data && packet.destinationType == .plain
      && packet.destinationHash == Transport.pathRequestDestinationHash
  }

  /// The announce half of `preprocess_inbound` (`Transport.py:1803-1825`): the signature
  /// gate, the announce counter, and the ingress hold for unknown destinations.
  ///
  /// Returns `trafficClass`, or `nil` when the announce stops here.
  private func admitAnnounce(
    _ packet: Packet, from interface: Interface, trafficClass: TrafficClass
  ) -> TrafficClass? {
    // Frame and payload sizes (`Transport.py:2116-2118`).
    let rawCount = packet.rawByteCount
    let minimumPayload = Constants.keySize + Constants.nameHashLength + 10
    if rawCount > Constants.mtu
      || (packet.headerType == .type1
        && Constants.mtu - rawCount < Constants.truncatedHashLength)
      || packet.data.count < minimumPayload
    {
      notifyProtocolViolation(on: interface)
      return nil
    }

    guard admitsDestinationType(of: packet, from: interface) else { return nil }

    // The prefilter drops an announce that can't update a known path (`Transport.py:2131-2143`).
    lock.lock()
    let pathEntry = paths[packet.destinationHash]
    let awaited =
      pathRequests[packet.destinationHash] != nil
      || discoveryPathRequests[packet.destinationHash] != nil
    let inAnnounceTable = announceTable[packet.destinationHash] != nil
    // A deliberate difference: this node's own destinations count as known for the hold
    // below. `_inbound` ignores an announce for one, so holding it only spends a release
    // interval, and a transport node's echo of a node's own announce can otherwise start a
    // burst in its first seconds.
    let isKnownDestination =
      pathEntry != nil || registeredDestinations[packet.destinationHash] != nil
    lock.unlock()
    if let pathEntry, packet.context != .pathResponse, !awaited, !inAnnounceTable,
      !announcePrefilter(packet, on: interface, pathEntry: pathEntry)
    {
      notifyIncomingAnnounce(on: interface, size: 0)
      notifyFilteredAnnounce(on: interface)
      return nil
    }

    // A blackholed announcer is checked before the signature (`Identity.py:551-556`), so it
    // never costs a verification. An enforced stamp shortfall is filtered like it
    // (`Transport.py:2147-2149`); a bad signature is a protocol violation.
    switch Identity.validateAnnounce(
      packet, onlyValidateSignature: true, stamps: stamps,
      requiredValue: destinationCost(for: interface), isBlackholed: { self.isBlackholed($0) }
    ) {
    case .blackholed, .noStamp, .invalidStamp:
      notifyFilteredAnnounce(on: interface)
      return nil
    case .invalid:
      notifyProtocolViolation(on: interface)
      return nil
    case .valid:
      break
    }

    // An unknown destination's announce is held while the interface is in a burst, unless
    // this node asked for that destination (`Transport.py:2154-2163`).
    if !isKnownDestination && !awaited && shouldIngressLimit(on: interface) {
      holdAnnounce(packet, destinationHash: packet.destinationHash, on: interface)
      notifyIncomingAnnounce(on: interface, size: 0)
      return nil
    }

    notifyIncomingAnnounce(on: interface, size: rawCount)
    return trafficClass
  }

  /// Whether an announce for a known destination could still update its path:
  /// `Transport.announce_prefilter` (`Transport.py:4462-4480`).
  ///
  /// It can when it was emitted after the path's newest random blob, or at the same time on an
  /// interface with more gravity, or while the path is unresponsive.
  func announcePrefilter(
    _ packet: Packet, on interface: any Interface, pathEntry: PathEntry
  ) -> Bool {
    guard let pathInterface = pathEntry.nextHopInterface else { return true }
    let announceEmitted = announceEmitted(packet)
    let pathTimebase = Transport.timebaseFromRandomBlobs(pathEntry.randomBlobs)
    if announceEmitted > pathTimebase { return true }
    if announceEmitted < pathTimebase { return false }
    if interface.gravity > pathInterface.gravity { return true }
    return pathIsUnresponsive(to: packet.destinationHash)
  }

  private func handleAnnounce(_ packet: Packet, from interface: Interface) {
    // An announce for a destination this node owns is dropped here and goes no further.
    //
    // Python computes `local_destination` from `destinations_map` and hangs the ENTIRE
    // announce block off it being nil (`Transport.py:1767-1772`)—path table, identity
    // caching, announce handlers and relay are all inside that one `if`. It then repeats the
    // ownership test at the path-table admission check (`:1806-1807`), which is a fair signal
    // of how load-bearing it is.
    //
    // This isn't a rare case. A transport-enabled neighbour reflects announces back to their
    // originator by design: `Transport.outbound`'s broadcast loop (`:1197`) has no
    // receiving-interface exclusion, and the PATHFINDER_R retransmission re-sends with
    // `attached_interface = None` (`:604-637`). Every node hears its own announces come back,
    // and every node is expected to ignore them.
    //
    // Without this, a node learns a path to itself, re-caches its own identity from the wire,
    // hands its own announce to every registered handler, and may relay it onward. The symptom
    // that surfaced it (`swift_devel/bugs/047`): a lone LXMF propagation node, on a mesh with
    // nobody else on it, peered with itself.
    lock.lock()
    let isOwnDestination = registeredDestinations[packet.destinationHash] != nil
    lock.unlock()
    if isOwnDestination { return }

    do {
      // `admitAnnounce` already verified this signature over these same bytes, so skip the
      // second verification the way Python's `announce_signature_validated` does
      // (`Identity.py:559`).
      let decoded = try Announce.validate(
        packet, signatureVerified: true, stamps: stamps,
        requiredValue: destinationCost(for: interface))
      // `announce_hops = packet.hops` (`Transport.py:2333`): the hop count every copy, relay
      // and answer of this announce carries.
      let announceHops = inboundHops(of: packet, on: interface)

      // Announce-retry cancel (mirrors Python `Transport.inbound()`'s
      // announce_table handling): if a retransmission is pending for
      // this destination and another transport node carries it on
      // (a forwarded HEADER_2 announce), cancel or de-prioritise the
      // retry. Runs before the duplicate filter, since a neighbour's
      // rebroadcast is itself a duplicate that would otherwise be dropped.
      if transportEnabled, packet.headerType == .type2, packet.transportID != nil {
        noteAnnounceRebroadcastHeard(
          destinationHash: decoded.destinationHash,
          incomingHops: Int(announceHops))
      }

      // Dedup: same announce instance heard from any interface is
      // processed once and re-relayed at most once.
      let dedupKey = decoded.destinationHash + decoded.randomHash
      lock.lock()
      let alreadySeen = announceCacheSet.contains(dedupKey)
      if !alreadySeen {
        announceCacheSet.insert(dedupKey)
        announceCache.append(dedupKey)
        while announceCache.count > announceCacheCap {
          let evicted = announceCache.removeFirst()
          announceCacheSet.remove(evicted)
        }
      }
      // Mirrors Python: SINGLE announces are allowed through the duplicate filter
      // multiple times, so that the same announce received via different paths
      // can update the path table with the better (fewer hops) path.
      if alreadySeen {
        // Only re-process if the incoming path is strictly better (fewer
        // hops) than the stored one—OR the current path has been marked
        // unresponsive, in which case Python allows the SAME announce
        // (same random blob) arriving via an alternate, longer route to
        // revive the path (D2; handled by the more-hops/equal-emission
        // branch in the freshness ladder below, which intentionally skips
        // the blob check). Without this unresponsive exception the
        // early return would swallow the reviving announce before the
        // ladder ever runs.
        // Both counts as Python's `inbound` leaves them, the ladder's comparison (`:2236`).
        let existingHops = paths[decoded.destinationHash].map(pythonHops(of:)) ?? Int.max
        // pathStatesLock guards pathStates everywhere (mark*/
        // pathIsUnresponsive); read it under that lock even while holding
        // `lock` (order: lock > pathStatesLock, a pure leaf).
        pathStatesLock.lock()
        let unresponsive = pathStates[decoded.destinationHash] == Transport.stateUnresponsive
        pathStatesLock.unlock()
        // RNS 1.4.1 gravity: the *same* announce re-arriving on a
        // strictly higher-gravity interface is exactly how a path is
        // pulled onto a preferred interface, and it arrives with equal
        // hops—so it must not be swallowed here either.
        //
        // Python has no hop-based early return at all: `packet_filter`
        // returns True unconditionally for a duplicate SINGLE announce
        // (Transport.py:1417-1425), and every duplicate reaches the
        // `should_add` ladder. This early return is a Swift-only
        // optimisation, so every ladder branch that a duplicate can
        // still satisfy needs a matching exemption here.
        //
        // Which branches those are: the ladder's remaining accept
        // branches all require `!blobSeen`, and a duplicate that already
        // updated the path recorded its blob on the first pass—so for a
        // duplicate only the two exempted below (gravity takeover, and
        // reviving an unresponsive path, both of which turn on equal
        // emission rather than an unheard blob) can fire. A rate-blocked
        // announce records its blob too: it updates an existing path's
        // routing fields, and with no path `existingHops` lets every copy through.
        let higherGravity =
          currentPathGravityLocked(decoded.destinationHash)
          .map { interface.gravity > $0 } ?? false
        if Int(announceHops) >= existingHops, !unresponsive, !higherGravity {
          noteRedeliveredAnnounceLocked(packet, on: interface)
          lock.unlock()
          return  // Already seen, not a better path, and path is responsive
        }
        // Better path, reviving an unresponsive one, or a gravity
        // takeover—fall through.
      }
      lock.unlock()

      let emittedAt = announceEmitted(packet)
      let randomBlob = announceRandomBlob(packet)
      let now = Date()
      let pathLifetime = Transport.pathTimeout(for: interface)
      var entry = PathEntry(
        destinationHash: decoded.destinationHash,
        nextHopInterface: interface,
        hops: packet.hops,
        lastHeard: now,
        identityHash: decoded.identity.hash,
        expires: now.addingTimeInterval(pathLifetime),
        // If the announce came in as HEADER_2, the upstream
        // transport's ID is in `transportID`. Future outbound
        // traffic toward this destination should be addressed
        // there so that node can forward it on.
        nextHopTransportID: packet.transportID,
        announceEmittedAt: emittedAt
      )
      lock.lock()
      // Remember the identity before the path can appear, as Python's `validate_announce`
      // does before `_inbound` writes the path table (`Identity.py:577`, `Transport.py:2458`).
      // The path store releases `lock` to write the announce cache, so a caller that waits
      // for the path and then recalls the identity would otherwise find none.
      //
      // Attach app_data to the identity so callers can retrieve it via
      // Identity.recallAppData / Transport.recallAppData. Python stores this in
      // Identity.known_destination_hashes[hash]["app_data"].
      if let ad = decoded.appData { decoded.identity.appData = ad }
      knownIdentities[decoded.destinationHash] = decoded.identity
      knownDestinationAnnouncedAt[decoded.destinationHash] = Date()
      // `Identity.remember(packet.get_hash(), …)`—Identity.py:577, stored at field 1 of
      // the known-destinations entry (`:107`).
      let announceHash = (try? packet.packetHash()) ?? Data()
      knownDestinationPacketHash[decoded.destinationHash] = announceHash
      knownDestinationStamps[decoded.destinationHash] = (
        decoded.stamp, decoded.stampValue, decoded.lrCost
      )
      if cacheDirectory == nil { cachedAnnounces[decoded.destinationHash] = packet }
      // `Identity.py:538`: an identical ratchet keeps its received time.
      if let ratchet = decoded.ratchet, knownRatchets[decoded.destinationHash] != ratchet {
        let now = Date()
        knownRatchets[decoded.destinationHash] = ratchet
        knownRatchetTimes[decoded.destinationHash] = now
        persistKnownRatchet(ratchet, forDestination: decoded.destinationHash, receivedAt: now)
      }
      // Path update logic (mirrors Python's Transport.announce_handler):
      // 1. Always update if no path is known yet.
      // 2. Update if new path has fewer hops.
      // 3. Update if same hops (newer announce).
      // 4. Update if more hops but the announce was emitted MORE RECENTLY
      //    (the existing path's source may have moved or the old path is stale).
      // 5. Update if the existing path is expired.
      let shouldUpdate: Bool
      // Python's `table_insertion_only`: reviving an unresponsive path writes the table but
      // queues no rebroadcast (`Transport.py:2611`, `:2689`, `:2744`).
      var tableInsertionOnly = false
      pathStatesLock.lock()
      let isUnresponsive = pathStates[decoded.destinationHash] == Transport.stateUnresponsive
      pathStatesLock.unlock()
      let existingBlobs = paths[decoded.destinationHash]?.randomBlobs ?? []
      // A replacing announce keeps `path_used` (`Transport.py:2510`, `2726`).
      entry.used = paths[decoded.destinationHash]?.used
      if let existing = paths[decoded.destinationHash] {
        // Path-table freshness gate—a faithful port of Python's
        // `should_add` ladder (Transport.inbound, Transport.py:1801-1875).
        //
        // The critical invariant the previous "fewer hops always wins"
        // logic violated: an announce may only replace an existing path
        // when it's genuinely NEWER—its emission timestamp must exceed
        // `path_timebase`, the MAX emission across every random blob
        // recorded for that path—or it's the same announce arriving to
        // revive a path previously marked unresponsive. Emission
        // timestamps are second-resolution (5-byte unix seconds in the
        // announce's random hash), so two announces made in the same second
        // tie and neither displaces the other; path convergence to a
        // shorter route therefore happens across successive (later)
        // announces, not within a single announce flood. Accepting a
        // stale/replayed/reordered announce here—which the old ladder did
        //—degrades paths network-wide and enables path forgery once the
        // 64-blob replay window rolls over.
        //
        // Python's `path_announce_emitted` loop (1834-1838) takes the max
        // over blobs with an early break; that yields the same >/==/<
        // ordering against `announce_emitted` as the full max, so the
        // existing `timebaseFromRandomBlobs` helper is exact here.
        let pathTimebase = Transport.timebaseFromRandomBlobs(existing.randomBlobs)
        let blobSeen = randomBlob.map { existing.randomBlobs.contains($0) } ?? false
        if Int(announceHops) <= pythonHops(of: existing) {
          // Fewer-or-equal hops (Python 1820-1844): accept a fresh,
          // previously unheard announce that's more recently emitted…
          if !blobSeen && emittedAt > pathTimebase {
            shouldUpdate = true
          } else if emittedAt != pathTimebase {
            // …otherwise it's only a gravity takeover candidate when
            // the emission timebase matches exactly, that is, it's
            // literally the same announce reaching this node again by
            // another route (Python: `if announce_emitted !=
            // path_timebase: should_add = False`).
            shouldUpdate = false
          } else if let currentGravity = currentPathGravityLocked(decoded.destinationHash) {
            // RNS 1.4.1: the same announce arriving on an interface
            // with strictly higher gravity pulls the path onto that
            // interface.
            shouldUpdate = interface.gravity > currentGravity
          } else {
            // Python: `announce_gravity == None or current_gravity
            // == None → should_add = False`.
            shouldUpdate = false
          }
        } else if existing.isExpired {
          // More hops, but the path has expired (Python 1842-1853):
          // accept any announce not already heard.
          shouldUpdate = !blobSeen
        } else if emittedAt > pathTimebase {
          // More hops, not expired, but more recently emitted
          // (Python 1858-1864): accept if unheard.
          shouldUpdate = !blobSeen
        } else if emittedAt == pathTimebase {
          // More hops, same emission (Python 1870-1875): only replace to
          // revive an unresponsive path. No blob check here—Python
          // deliberately allows the SAME announce (same blob, arriving via
          // an alternate longer route) to take over when the shorter path
          // has gone dead. Pairs with the unresponsive exception in the
          // duplicate early return above (D2).
          shouldUpdate = isUnresponsive
          tableInsertionOnly = isUnresponsive
        } else {
          // More hops and strictly older emission: ignore (Python's
          // implicit else—should_add stays False).
          shouldUpdate = false
        }
      } else {
        shouldUpdate = true  // no existing path (Python 1877-1880)
      }
      var requestedPathWritten = false
      var rateBlocked = false
      if shouldUpdate {
        // Python checks the rate only once `should_add` holds, and never for a path response
        // (`Transport.py:2584`).
        rateBlocked =
          !decoded.isPathResponse
          && isAnnounceRateBlocked(destinationHash: decoded.destinationHash, interface: interface)
        // Cache the announce packet to disk so the path table survives restarts.
        // Mirrors Python: `Transport.cache(packet, force_cache=True, packet_type="announce")`
        var updatedEntry = entry
        updatedEntry.cachedAnnounceHash = announceHash
        // Record this announce's random blob (newest last, capped) so future
        // replays of it are rejected. Mirrors Python's
        // `random_blobs.append(random_blob); random_blobs[-MAX_RANDOM_BLOBS:]`.
        if let randomBlob {
          var blobs = existingBlobs
          if !blobs.contains(randomBlob) { blobs.append(randomBlob) }
          if blobs.count > Transport.maxRandomBlobs {
            blobs.removeFirst(blobs.count - Transport.maxRandomBlobs)
          }
          updatedEntry.randomBlobs = blobs
        }
        if !rateBlocked {
          paths[decoded.destinationHash] = updatedEntry
        } else if let existing = paths[decoded.destinationHash] {
          // A rate-blocked announce moves an existing path's routing fields but never its
          // liveness, and creates no path (`Transport.py:2714-2724`).
          updatedEntry.lastHeard = existing.lastHeard
          updatedEntry.expires = existing.expires
          paths[decoded.destinationHash] = updatedEntry
        }
        lock.unlock()
        // `Transport.py:2457`: the shared instance owns the announce cache.
        if !isConnectedToSharedInstance {
          try? cacheAnnounce(packet, receivingInterfaceName: interface.name)
        }
        lock.lock()
        // Reset responsiveness state whenever the path table is updated.
        //
        // Python calls `mark_path_unknown_state` UNCONDITIONALLY inside
        // `if should_add:` (Transport.py:2053), immediately after the
        // path_table assignment—so every accepted announce resets the
        // state, gravity takeover included. The per-branch inline
        // `mark_path_unknown_state` calls higher up the ladder are
        // redundant with it, and three branches omit them (the
        // unknown-destination, gravity and unresponsive-revive
        // branches); none of those escapes this tail call.
        //
        // Don't be tempted to preserve the old state on a gravity
        // takeover: a latched `stateUnresponsive` would immediately let
        // the `emittedAt == pathTimebase → shouldUpdate = isUnresponsive`
        // branch below hand the path to any longer, lower-gravity route
        // that repeats the same announce, silently undoing the takeover.
        // A local client's announce marks its path responsive instead (`Transport.py:2854-2855`).
        if self.fromLocalClient(interface: interface) {
          _ = markPathResponsiveLocked(decoded.destinationHash)
        } else {
          pathStatesLock.lock()
          pathStates[decoded.destinationHash] = Transport.stateUnknown
          pathStatesLock.unlock()
        }
        requestedPathWritten = pathRequests[decoded.destinationHash] != nil
        // The tunnel keeps the path it wrote, random blobs and announce hash included, for
        // `handle_tunnel` to restore (`Transport.py:2465-2475`).
        if !rateBlocked, let tunnelID = interface.tunnelID, tunnels[tunnelID] != nil {
          tunnels[tunnelID]?.paths[decoded.destinationHash] = updatedEntry
          tunnels[tunnelID]?.expires = Date().addingTimeInterval(Transport.tunnelTimeout)
        }
      } else {
        noteRedeliveredAnnounceLocked(packet, on: interface)
      }
      lock.unlock()

      // `if packet.destination_hash in Transport.path_requests: _used_destination_data(...)`
      // (`Transport.py:2462-2463`), inside `if should_add:`. A shared-instance client's call
      // goes to the instance over RPC (`Reticulum.py:1436-1441`) and leaves the client's own
      // table alone. This port doesn't send that RPC.
      if requestedPathWritten && !isConnectedToSharedInstance {
        markDestinationUsed(decoded.destinationHash)
      }

      onAnnounceReceived?(decoded, interface)
      // Python calls the handlers inside `if should_add:` (`Transport.py:2758`).
      if shouldUpdate { dispatchAnnounceHandlers(decoded) }

      // If this instance serves any local shared-instance clients, retransmit
      // the announce to them immediately—independent of `transportEnabled`
      // and regardless of path-response context. Mirrors Python's
      // "if (len(Transport.local_client_interfaces)): ... new_announce.send()"
      // block: apps sharing this daemon's connection (nomadnet, rnstatus,
      // MeshChatX, …) must see every announce the daemon overhears, even
      // when this instance isn't itself acting as a mesh transport/relay
      // node. `new_announce.hops = packet.hops` (`Transport.py:2417`, `:2428`). It goes out
      // before the relay, which Python sends from the jobs loop.
      let localTargets = localClientServingInterfaces(excluding: interface)
      if shouldUpdate, !localTargets.isEmpty {
        var localForward = packet
        localForward.hops = announceHops
        localForward.headerType = .type2
        localForward.transportID = transportInstanceID
        for iface in localTargets {
          try? transmit(localForward, on: iface)
        }
      }

      // Relay onto other interfaces if this node is transport-enabled OR
      // a directly connected local client originated the announce.
      // The local-client alternative mirrors Python's
      // `if (transport_enabled or is_from_local_client) and context !=
      // PATH_RESPONSE:` (Transport.py:1935): a shared instance running with
      // enable_transport = No must still propagate its own clients'
      // announces to the mesh, otherwise no peer ever learns the client's
      // destination.
      //
      // Forward ONLY when the announce also updated the path table—this
      // mirrors Python, where the announce-table insert (and thus the
      // rebroadcast) lives inside `if should_add:`. Because SINGLE
      // announces bypass the packet-hash dedup filter, forwarding every
      // arrival would re-broadcast duplicates/replays endlessly (an
      // announce storm); gating on `shouldUpdate` (which includes the
      // random-blob replay guard) forwards each distinct announce once.
      // Path-response announces aren't forwarded (mirrors Python:
      // "if context != PATH_RESPONSE: forward to other interfaces").
      // Each outbound interface is rate-limited; announces that exceed
      // the cap are queued for deferred transmission.
      let fromLocalClient = fromLocalClient(interface: interface)
      // A rate-blocked announce is never rebroadcast (`Transport.py:2606`).
      if shouldUpdate, !rateBlocked, !tableInsertionOnly,
        transportEnabled || fromLocalClient,
        !decoded.isPathResponse,
        packet.hops < propagationLimit,
        interfaces.contains(where: { $0.isRoutingEndpoint })
      {
        var forwarded = packet
        forwarded.hops = announceHops
        forwarded.headerType = .type2
        forwarded.transportID = transportInstanceID
        let now = Date().timeIntervalSince1970
        relayAnnounce(forwarded, receivedOn: interface, now: now)

        // The announce_table insert inside Python's `if should_add:` block, as it stands after
        // the first jobs-loop send, which just went out: retries one past the initial count.
        // That count is `PATHFINDER_R` for a local client (`Transport.py:2356-2360`), whose
        // entry is then complete, and 0 otherwise, which leaves one retransmission after the
        // grace window unless neighbours carry it on (`:778-781`).
        let initialRetries = fromLocalClient ? Transport.pathRequestRetries : 0
        lock.lock()
        announceTable[decoded.destinationHash] = AnnounceTableEntry(
          timestamp: now,
          retransmitTimeout: now + Transport.pathfinderG
            + Double.random(in: 0..<Transport.pathfinderRW),
          retries: initialRetries + 1,
          hops: Int(announceHops),
          packet: packet,
          localRebroadcasts: 0,
          blockRebroadcasts: false,
          attachedInterfaceName: nil,
          receivingInterfaceName: interface.name
        )
        lock.unlock()
      }

      // A local client's path response, when a path request for its destination reached it
      // through this shared instance, goes back to the interface that asked
      // (`Transport.py:2750-2772`). Python queues it in the announce table, attached to that
      // interface with rebroadcasts blocked, for one send on the next jobs pass, which gives
      // it context `PATH_RESPONSE` and skips the mode filters and announce caps
      // (`:983-1007`, `:1760-1761`). Its hop count is `announce_hops`. This port sends it at
      // once, as it does the relay of a local client's own announce.
      if shouldUpdate, fromLocalClient, decoded.isPathResponse,
        let desiring = takePendingLocalPathRequest(for: decoded.destinationHash)
      {
        var answer = packet
        answer.hops = announceHops
        answer.context = .pathResponse
        answer.headerType = .type2
        answer.transportType = .transport
        answer.transportID = transportInstanceID
        try? transmit(deltaMangled(answer, for: desiring), on: desiring)
      }

      // Answer the peers waiting on a search for this destination
      // (`Transport.py:2433-2455`). This replay is what pays for the batching in
      // `handlePathRequest`: the gate there drops those duplicate requests without an
      // answer of their own, so the announce that resolves the search has to reach every
      // one of them. It goes out as a path response addressed from this instance, because
      // this is the node that now knows the route.
      //
      // Gated on `shouldUpdate` the way upstream nests it inside `if should_add:`—an
      // announce this node declined to learn from isn't an answer it can stand behind.
      // This deliberately keeps path responses, unlike the mesh relay preceding it: the
      // answer to a recursive request usually arrives as one.
      if shouldUpdate, let waiting = takeDiscoveryPathRequest(decoded.destinationHash) {
        var replay = packet
        replay.context = .pathResponse
        replay.headerType = .type2
        replay.transportType = .transport
        replay.transportID = transportInstanceID
        // `new_announce.hops = packet.hops` (`:2454`).
        replay.hops = announceHops
        // Upstream replays to every requesting interface (`:2439`); this port skips the
        // one the announce arrived on. Every other replay here excludes its source—the
        // mesh relay's `iface !== interface`, the local-client replay's
        // `localClientServingInterfaces(excluding:)`—and so does upstream's own
        // local-client replay. The skipped frame can only be redundant: the peer on that
        // interface is the one that just sent this announce.
        //
        // `new_announce.send()` (`:2455`) leaves through `Transport.outbound`, which applies
        // `local_hops_delta` (`:1594-1597`).
        for target in waiting.requestingInterfaces where target !== interface {
          try? transmit(deltaMangled(replay, for: target), on: target)
        }
      }
      // `# Resolve potential in-flight path requests` (`Transport.py:2478-2481`). The
      // search is over whether or not anyone was waiting on it—but only an announce this
      // node actually learned from ends one, which is why upstream nests this inside `if
      // should_add:` alongside the replay. Releasing the marker for an announce the path
      // table declined would let the next duplicate request start a second fan-out while
      // the first search is still outstanding.
      if shouldUpdate { resolveInflightPathRequest(decoded.destinationHash) }
    } catch {
      // Malformed or unsigned announce—drop silently as RNS does.
    }
  }

  private func handleDelivery(_ packet: Packet, from interface: Interface) {
    lock.lock()
    let destination = registeredDestinations[packet.destinationHash]
    let path = paths[packet.destinationHash]
    lock.unlock()

    if let destination {
      // Stamp the receiving interface on the packet so the app can call
      // packet.prove(destination:) in its callback. Mirrors Python's
      // `packet.receiving_interface = receiving_interface`.
      var deliveredPacket = received(packet, on: interface)
      deliveredPacket.receivingInterface = interface

      onPacketDelivered?(deliveredPacket, destination, interface)
      // Destination.py:419-429 and Transport.py:2599-2600: a packet that doesn't decrypt is
      // neither delivered nor proven.
      guard let plaintext = try? destination.decrypt(deliveredPacket.data) else { return }
      destination.onPacketReceived?(plaintext, deliveredPacket)
      if packet.packetType == .data, destination.shouldProve(packet) {
        sendProof(for: packet, from: interface, destination: destination)
      }
      return
    }

    // No local destination—relay a packet in transport to this node. This path forwards
    // packets for single destinations only. `relayPlainBroadcast` carries plain broadcasts
    // (Transport.py:1977-1991), and link packets have their own dispatchers.
    guard packet.destinationType == .single, let path,
      relays(packet, from: interface, along: path)
    else { return }
    forward(packet, from: interface, path: path)
  }

  // MARK: - Path requests

  /// Broadcast a path request for `destinationHash`.
  ///
  /// Any node within
  /// reach that already knows a path replies by re-broadcasting the
  /// cached announce.
  ///
  /// For ``pathRequestGateTimeout`` after the request, the ingress hold lets an announce for
  /// `destinationHash` through, and a path it installs marks the destination used.
  ///
  /// - Parameters:
  ///   - destinationHash: 16-byte truncated hash of the destination.
  ///   - onInterface: Limit the request to a single interface, or nil to broadcast on all.
  ///   - tag: Optional 16-byte dedup tag. A random tag is generated when nil.
  ///     Mirrors Python's `Transport.request_path(tag=None)`.
  ///   - recursive: When true the request is also forwarded by transport nodes.
  ///     Mirrors Python's `Transport.request_path(recursive=False)`.
  ///     Reserved for future use (Python's recursive handling is
  ///     performed by the receiving transport, not the sender).
  ///   - extPayload: A stamp extension to carry, as a relay forwards it. Without one,
  ///     `stamps.stampPRs` grinds a stamp first and sends once it's ready.
  /// - Throws: An error raised by the interface the request is sent on.
  public func requestPath(
    for destinationHash: Data,
    onInterface: (any Interface)? = nil,
    tag: Data? = nil,
    recursive: Bool = false,
    extPayload: Data? = nil
  ) throws {
    guard destinationHash.count == Constants.truncatedHashLength else { return }
    let tag = Data(
      (tag ?? SecureRandom.bytes(Constants.truncatedHashLength)).prefix(
        Constants.truncatedHashLength))
    _ = recursive  // the receiving transport node handles forwarded recursion
    // "From version 1.6.0, path requests always carry transport ID" (`Transport.py:3700-3703`).
    var body = destinationHash + transportInstanceID + tag
    if let extPayload {
      body += extPayload
    } else if stamps.stampPRs {
      // Send at once with a cached stamp, otherwise grind on the stamper
      // (`Transport.py:3705-3719`).
      lock.lock()
      let cached = prStampCache[destinationHash + tag]
      if cached == nil { pathRequests[destinationHash] = Date().timeIntervalSince1970 }
      lock.unlock()
      guard let cached else {
        // shortcut: one serial stamper with no PR priority lane or queue cap, as Python's
        // STAMPER_*_QUEUE_LENGTH has; add them if announce grinding is seen delaying requests.
        stampQueue.async { [weak self] in
          guard let self, let ext = self.pathRequestStamp(destinationHash, tag: tag) else { return }
          try? self.requestPath(
            for: destinationHash, onInterface: onInterface, tag: tag, recursive: recursive,
            extPayload: ext)
        }
        return
      }
      body += Data([Identity.extPayloadMarker, 0x00]) + cached
    }

    // Pre-seed the local dedup entry so this node never re-processes its own
    // request when it bounces back from an interface's local echo.
    let dedupKey = destinationHash + tag
    lock.lock()
    pathRequestTags.insert(dedupKey)
    // `Transport.path_requests[destination_hash] = time.time()` (`Transport.py:3321`).
    pathRequests[destinationHash] = Date().timeIntervalSince1970
    lock.unlock()

    let packet = Packet(
      destinationType: .plain,
      packetType: .data,
      destinationHash: Transport.pathRequestDestinationHash,
      data: body
    )
    if let iface = onInterface {
      try transmit(packet, on: iface)
      // Mirrors Python: `interface.sent_path_request(size=len(raw))` after sending
      // (`Transport.py:1601`).
      notifyOutgoingPathRequest(on: iface, size: packet.rawByteCount)
    } else {
      try send(packet)
      for iface in interfaces where iface.isOnline {
        notifyOutgoingPathRequest(on: iface, size: packet.rawByteCount)
      }
    }
  }

  /// `stamp_path_request` (`Transport.py:4020-4049`): the `0xC1 0x00` extension for a stamp
  /// over `dst+tag` at `PR_VALUE`, from the cache or ground within `PR_STAMP_TIMEOUT`.
  func pathRequestStamp(_ destinationHash: Data, tag: Data) -> Data? {
    let material = destinationHash + tag
    lock.lock()
    var stamp = prStampCache[material]
    lock.unlock()
    if stamp == nil {
      let deadline = Date().addingTimeInterval(stamps.prStampTimeout)
      stamp =
        Stamps.generateStamp(
          material, stampCost: stamps.prValue, expandRounds: 0, size: Identity.stampLength,
          isCancelled: { Date() > deadline })?.stamp
    }
    guard let stamp else {
      Reticulum.log(
        "Could not generate path request stamp for \(destinationHash.hexString), path request "
          + "emission cancelled", level: .warning)
      return nil
    }
    lock.lock()
    prStampCache[material] = stamp
    // shortcut: evicts an arbitrary entry where Python evicts the oldest; a cache miss only
    // costs a re-grind.
    if prStampCache.count > 256 { prStampCache.remove(at: prStampCache.startIndex) }
    lock.unlock()
    return Data([Identity.extPayloadMarker, 0x00]) + stamp
  }

  /// The path-request half of `preprocess_inbound` (`Transport.py:1827-1886`).
  ///
  /// Returns `.ingressLimited` when the receiving interface's path-request limiter is
  /// active, `.pathRequest` otherwise, or `nil` when the request stops here.
  private func admitPathRequest(
    _ packet: Packet, from interface: Interface, batched: inout Bool
  ) -> TrafficClass? {
    let length = packet.data.count
    // `if not len(packet.data) >= TRUNCATED_HASHLENGTH//8: return` (`Transport.py:2072`).
    // Too short to name a destination, so upstream returns before it looks for a tag and
    // charges nothing.
    guard length >= Constants.truncatedHashLength else { return nil }
    // "Excessive path request size" past 64 bytes (`Transport.py:2074`), "Tagless path
    // request" (`:2077`), and "Invalid path request size" for anything but 32, 48 or 64 bytes
    // (`:2084-2086`). A tag is what makes a request distinguishable from a replay of itself,
    // and a fixed length keeps a sender from defeating deduplication with a tail nothing reads.
    guard let fields = pathRequestFields(packet.data), Self.pathRequestLengths.contains(length)
    else {
      notifyProtocolViolation(on: interface)
      return nil
    }
    let target = fields.target
    let dedupKey = target + fields.tag

    lock.lock()
    // `if not unique_tag in discovery_pr_tags and not unique_tag in discovery_pr_tags_prev`
    // (`Transport.py:1850`).
    let alreadySeen =
      pathRequestTags.contains(dedupKey) || pathRequestTagsPrev.contains(dedupKey)
    if !alreadySeen { pathRequestTags.insert(dedupKey) }
    lock.unlock()
    if alreadySeen { return nil }

    // `if not stamp_ok: if Transport.STAMPS_ENFORCED: return` (`Transport.py:2097-2131`).
    // Unenforced, upstream only logs the stamp's value.
    if stamps.enabled, stamps.enforced, !pathRequestStampValid(fields, on: interface) {
      return nil
    }

    // `interface.received_path_request(size=len(raw))` (`Transport.py:1857`). Upstream
    // counts here, below the length guard, both tag checks and the duplicate check, so the
    // column describes path requests this node acted on. Counting on arrival instead makes
    // it describe path-request-shaped frames, which is a different number on any interface
    // carrying replays.
    notifyIncomingPathRequest(on: interface, size: packet.rawByteCount)

    // `if interface.should_ingress_limit_pr(): traffic_class = TC_INGRESS_LIMITED`
    // (`Transport.py:1859-1860`). Evaluated for every request that reaches this point,
    // because the call advances the burst state machine (it refreshes the sustained stamp
    // and spends cooldown): evaluating it only on some branches would make the limiter
    // observe only the traffic it's already suppressing.
    let ingressLimited = shouldIngressLimitPR(on: interface)

    // Batch onto a search already running for this destination
    // (`Transport.py:1862-1886`). One inbound request becomes one outbound request per
    // other interface, so a destination that several peers ask for at once would otherwise
    // draw several identical searches. The claim lands before any branch runs, and
    // `answered` releases it again further down—so it only ever collapses requests that
    // arrive while a search is genuinely outstanding.
    if !registerInflightPathRequest(target) {
      // `if not traffic_class == Transport.TC_INGRESS_LIMITED` (`Transport.py:1870`). A
      // flooding peer's duplicates drop outright rather than enrolling for a replay
      // each—enrolling them would turn the flood into an amplifier again, one announce
      // copy per duplicate, which is the shape the batching exists to prevent.
      if !ingressLimited { batchDiscoveryPathRequest(target, on: interface) }
      batched = true
      return nil
    }
    return ingressLimited ? .ingressLimited : .pathRequest
  }

  /// `parse_path_request` (`Transport.py:3982-4005`): the target, the requesting transport
  /// instance, the tag (at most 16 bytes) and the stamp extension of a 64-byte request.
  ///
  /// Returns `nil` for a body with no tag.
  private func pathRequestFields(_ body: Data) -> (
    target: Data, requestorTransportID: Data?, tag: Data, ext: Data?
  )? {
    let n = Constants.truncatedHashLength
    let bytes = [UInt8](body)
    guard bytes.count > n else { return nil }
    let target = Data(bytes[..<n])
    if bytes.count == 64 {
      return (target, Data(bytes[n..<2 * n]), Data(bytes[2 * n..<3 * n]), Data(bytes[(3 * n)...]))
    }
    if bytes.count > 2 * n {
      return (target, Data(bytes[n..<2 * n]), Data(bytes[(2 * n)...].prefix(n)), nil)
    }
    return (target, nil, Data(bytes[n...]), nil)
  }

  /// `validate_pr_stamp` against the receiving interface's `pr_cost`
  /// (`Transport.py:2099-2104`, `4011-4016`).
  private func pathRequestStampValid(
    _ fields: (target: Data, requestorTransportID: Data?, tag: Data, ext: Data?),
    on interface: Interface
  ) -> Bool {
    guard let ext = fields.ext, ext.first == Identity.extPayloadMarker else { return false }
    return Stamps.stampValid(
      stamp: Data(ext.dropFirst(2)), targetCost: prCost(for: interface),
      workblock: fields.target + fields.tag)
  }

  /// `path_request_handler` and `path_request` (`Transport.py:3380-3599`), for a request
  /// `admitPathRequest` let through.
  private func handlePathRequest(
    _ packet: Packet, from interface: Interface, ingressLimited admittedAsLimited: Bool
  ) {
    guard let fields = pathRequestFields(packet.data) else { return }
    let target = fields.target
    let requestorTransportID = fields.requestorTransportID
    let tag = fields.tag
    let ext = fields.ext
    // `should_ingress_limit = ingress_limited or attached_interface.should_ingress_limit_pr()`
    // (`Transport.py:3427`). For a queued request the second call reads the limiter as it
    // stands when the worker reaches the request, not as it stood on arrival.
    let ingressLimited = admittedAsLimited || shouldIngressLimitPR(on: interface)

    lock.lock()
    let announceInMemory = cachedAnnounces[target]
    let isLocal = registeredDestinations[target] != nil
    let pathEntry = paths[target]
    lock.unlock()

    // `if answered: ... inflight_path_requests.pop(destination_hash)`
    // (`Transport.py:3595-3599`). Upstream reaches its tail with a flag because its branches
    // fall through; these return, so the release rides on the return itself. Both answering
    // branches set it before they can bail on a cache miss, matching `answered = True` at
    // `:3455` and `:3463`.
    var answered = false
    defer { if answered { resolveInflightPathRequest(target) } }

    // A destination on one of this shared instance's local clients: remember who asked, so
    // the client's path response goes back there (`Transport.py:3438-3448`).
    if let nextHop = pathEntry?.nextHopInterface, isLocalClientInterface(nextHop) {
      lock.lock()
      pendingLocalPathRequests[target] = WeakInterfaceReference(interface: interface)
      lock.unlock()
      markDestinationUsed(target)
    }

    if isLocal {
      answered = true
      lock.lock()
      let localDest = registeredDestinations[target]
      lock.unlock()
      if let dest = localDest, dest.identity?.hasPrivateKey == true {
        _ = try? announce(destination: dest, isPathResponse: true, onInterface: interface)
      }
      onPathRequested?(target, interface)
      return
    }

    let fromLocal = fromLocalClient(interface: interface)

    // Branch 2 (Python Transport.py:2969): answer from a KNOWN PATH—but only
    // if this node is a transport node OR the request came from a local client. A
    // plain non-transport endpoint must NOT answer path requests naming itself
    // as the relay, or peers route traffic to a node that just drops it.
    // Key off the path table (a real known route), mirroring Python's
    // `destination_hash in path_table`, not merely an overheard cached announce.
    if transportEnabled || fromLocal, let entry = pathEntry {
      answered = true
      // A known path to the destination exists—this is the branch Python
      // selects on `destination_hash in path_table` (Transport.py:2969). If
      // the cached announce packet has since been evicted, Python logs and
      // simply doesn't answer (get_cached_packet == None, 2974-2975); it
      // doesn't fall through to the forward branches. Mirror that: return
      // without answering rather than dropping into recursive discovery.
      guard
        let cached = announceInMemory
          ?? entry.cachedAnnounceHash.flatMap({ try? getCachedAnnounce(hash: $0) })
      else { return }
      // "Not answering path request on roaming-mode interface, since next hop is on same
      // roaming-mode interface" (`Transport.py:3468-3469`).
      if interface.mode == .roaming, entry.nextHopInterface === interface { return }
      // Suppress answer when the next hop along the path IS the requestor
      // (would create a routing loop). Mirrors Python's requestor_transport_id check.
      if let rID = requestorTransportID,
        let nhID = entry.nextHopTransportID,
        nhID == rID
      {
        return
      }
      var response = cached
      response.context = .pathResponse
      // `packet.hops = Transport.path_table[destination_hash][IDX_PT_HOPS]`
      // (`Transport.py:3473`).
      response.hops = UInt8(truncatingIfNeeded: pythonHops(of: entry))
      // Path responses are always HEADER_2 carrying this instance's transport_id
      // so the requester stores received_from = this node and addresses traffic here.
      response.headerType = .type2
      response.transportType = .transport
      response.transportID = transportInstanceID
      // Python's answer leaves through `Transport.outbound` (`:808-813`), which applies
      // `local_hops_delta` (`:1594-1597`).
      try? transmit(deltaMangled(response, for: interface), on: interface)
      // `if not Transport.owner.is_connected_to_shared_instance:
      // RNS.Identity._used_destination_data(packet.destination_hash)` (`Transport.py:3521`).
      if !isConnectedToSharedInstance { markDestinationUsed(target) }
      return
    }

    // Branch 3 (Python Transport.py:3871-3878): the request is from a local client
    // and this node couldn't answer it—forward it to the mesh on every
    // other interface, under the client's own tag and extension, so an upstream transport can
    // resolve it. Runs regardless of transportEnabled: carrying its clients'
    // path requests onto the network is the whole point of a shared instance.
    if fromLocal {
      for iface in interfaces where iface !== interface && iface.isOnline {
        try? requestPath(for: target, onInterface: iface, tag: tag, extPayload: ext)
      }
      return
    }

    // Branch 4 (Python Transport.py:3041): transport-enabled recursive
    // discovery for an unknown destination. The incoming tag is reused on the
    // forwarded requests so cross-hop dedup / loop prevention works.
    // For non-discovering interface modes the request is silently ignored.
    // RNS 1.3.6: `recursive_prs` forces discovery regardless of interface mode.
    //
    // RNS 1.4.1 additionally lets BOUNDARY-mode interfaces trigger discovery,
    // but restricts which interfaces the recursive request may go out on:
    // only boundary and gateway peers (`BOUNDARY_SEARCH_MODES`). Python:
    //
    //     elif attached_interface.mode == MODE_BOUNDARY:
    //         should_search_for_unknown = True
    //         search_mode_filter        = BOUNDARY_SEARCH_MODES
    //     ...
    //     if search_mode_filter and not interface.mode in search_mode_filter: continue
    //
    // The precedence matters: `recursive_prs` and `DISCOVER_PATHS_FOR` are
    // checked first, so a boundary interface that also sets recursive_prs
    // searches unfiltered.
    var searchModeFilter: Set<InterfaceMode>? = nil
    var shouldDiscover = false
    if transportEnabled {
      if interface.recursivePrs || InterfaceMode.discoverPathsFor.contains(interface.mode) {
        shouldDiscover = true
      } else if interface.mode == .boundary {
        shouldDiscover = true
        searchModeFilter = InterfaceMode.boundarySearchModes
      }
    }
    if shouldDiscover {
      // "Sentinel check for potential enforcement logic leaks" (`Transport.py:3895-3900`):
      // reachable only with stamps disabled but enforced, which skips the ingress check.
      if ext == nil && stamps.enforced { return }

      // "Abort recursive path request if receiving interface has PR burst active, or
      // should otherwise ingress limit path requests" (`Transport.py:3543-3550`).
      //
      // The gate is on amplification, not on usefulness: the preceding branches still answer
      // from a local destination or a known path while limited. It's only the fan-out—one
      // inbound request becoming one outbound request per interface—that a flooding
      // peer must not get.
      if ingressLimited { return }

      // "There is already a waiting path request … on behalf of path request"
      // (`Transport.py:3541-3542`). The preceding in-flight marker collapses requests
      // that arrive *during* a search; this collapses the case it can't see. The two tables
      // age on different clocks, so on a slow network—where the waiting entry's timeout
      // is a round trip on the slowest link and the marker's is a flat 45 seconds—the
      // marker expires first and a fresh request reaches this branch while the original
      // search is still outstanding. Engaging the entry claims the search; finding it
      // already engaged means someone else is running it.
      if engageDiscoveryPathRequest(target, on: interface) { return }

      // A stamping node marks an unstamped request it relays (`Transport.py:3930-3936`).
      let forwardExt = ext ?? (stamps.stampPRs ? Self.lenientPathRequestExtension : nil)
      let now = Date().timeIntervalSince1970
      for iface in interfaces where iface !== interface && iface.isOnline && iface.isRoutingEndpoint
      {
        if let filter = searchModeFilter, !filter.contains(iface.mode) { continue }
        if shouldEgressLimitPR(on: iface, now: now) { continue }
        try? requestPath(
          for: target, onInterface: iface, tag: tag, recursive: true, extPayload: forwardExt)
      }
      return
    }

    // Branch 5 (Python Transport.py:3950-3963): this node isn't the client's origin, but
    // this node serves local clients—forward the request down to them, under its own tag and
    // extension, so a connected client that owns the destination can answer.
    let forwardExt = ext ?? (stamps.stampPRs ? Self.lenientPathRequestExtension : nil)
    for iface in localClientServingInterfaces(excluding: interface) {
      try? requestPath(for: target, onInterface: iface, tag: tag, extPayload: forwardExt)
    }
  }

  // MARK: - Packet hashlist (replay/loop prevention)

  /// The six contexts Python answers `True` for before it ever reads the hashlist
  /// (`Transport.py:1635-1640`).
  ///
  /// Every one of them repeats legitimately on the wire—a keepalive repeats until the peer
  /// answers, a resource part repeats when its window times out, a channel message repeats
  /// until the far side acknowledges it. The hashable part of a packet excludes the hop
  /// count, so a retransmission hashes identically to the frame it retransmits; without
  /// this exemption the first copy would filter every copy after it.
  private static let filterExemptContexts: Set<Packet.Context> = [
    .keepalive, .resourceRequest, .resourceProof, .resource, .cacheRequest, .channel,
  ]

  /// The stack's live filter: Python's `Transport.packet_filter` and the
  /// `add_packet_hash` its caller reaches afterwards, merged into one call.
  ///
  /// Returns `false` for a packet the stack should drop—a duplicate, or one of the shapes
  /// `applyFilter` rejects outright. `processInbound` calls it after `preprocessInbound` has
  /// counted a `packetFilter` rejection as a packet filter hit (`Transport.py:1795`), so a
  /// `false` there is a duplicate that queued behind its first copy, and it isn't counted
  /// again.
  func filterAndRecord(packet: Packet) -> Bool {
    applyFilter(to: packet, recording: true)
  }

  /// Python's `Transport.packet_filter(packet)` verbatim: the same verdict `filterAndRecord`
  /// reaches, without recording the packet.
  ///
  /// Both spellings run this one implementation, so the public filter can't answer
  /// differently from the filter the stack actually applies.
  public func packetFilter(_ packet: Packet) -> Bool {
    applyFilter(to: packet, recording: false)
  }

  /// `Transport.packet_filter` (`Transport.py:1623-1680`), in Python's order.
  ///
  /// The order carries meaning: the context exemptions precede the PLAIN and GROUP
  /// ceilings, and both of those return before the duplicate check, so the filter never
  /// deduplicates a PLAIN or a GROUP packet.
  ///
  /// Python counts a protocol violation at five points in this function, and all five are
  /// unreachable: an `if packet.receiving_interface` guards each one, `Packet.__init__`
  /// leaves that `None` (`Packet.py:166`), `unpack()` never sets it, and the single caller
  /// assigns it only after the filter returns (`Transport.py:1795-1799`). Counting them
  /// here would make this port's `Violatns.` column disagree with the daemon it mirrors,
  /// so it deliberately doesn't—see `RNStatusRenderer`.
  private func applyFilter(to packet: Packet, recording: Bool) -> Bool {
    // A shared instance filters on behalf of the clients attached to it, so a client
    // repeating that work only drops packets the instance already vetted. Python's
    // `add_packet_hash` is likewise a no-op on a client (`Transport.py:1619-1621`),
    // which is why this path records nothing either.
    if isConnectedToSharedInstance { return true }

    // Filter packets explicitly addressed to a *different* transport instance.
    // A HEADER_2 packet carries the next-hop transport_id; if that names another node
    // (and it isn't a flooded announce), that node owns the packet—dropping it
    // here prevents duplicate forwarding and routing loops on shared media with ≥2
    // transport nodes.
    if packet.packetType != .announce,
      let tid = packet.transportID,
      tid != transportInstanceID
    {
      return false
    }

    if Self.filterExemptContexts.contains(packet.context) {
      if recording { rememberPacketHash(packet) }
      return true
    }

    // An announce only means anything for a SINGLE destination, so a PLAIN or GROUP one
    // is a malformed frame at any hop count and the following ceiling never applies.
    if packet.destinationType == .plain || packet.destinationType == .group {
      if packet.packetType == .announce { return false }
      // Allows hops=0 (direct) and hops=1 (one relay hop, for example, path requests).
      if packet.hops > 1 { return false }
      if recording { rememberPacketHash(packet) }
      return true
    }

    guard let hash = Self.packetHashlistKey(packet) else { return false }
    // Resolved before this path takes `hashlistLock`, because it reads `linkRoutes`
    // under `lock`; the two are only ever acquired in that order.
    let remembers = recording && shouldRememberHash(of: packet)
    hashlistLock.lock()
    defer { hashlistLock.unlock() }
    // Two-generation dedup: drop if seen in current or previous window.
    if packetHashlist.contains(hash) || packetHashlistPrev.contains(hash) {
      // The filter passes SINGLE announces more than once, so that path tables can
      // update via multiple paths. Anything else reaching here with a seen hash is an
      // announce for a LINK destination, which is a malformed frame.
      if packet.packetType == .announce && packet.destinationType == .single {
        return true
      }
      return false
    }
    if remembers { insertPacketHashLocked(hash) }
    return true
  }

  /// Whether this packet is one the hashlist keeps.
  ///
  /// Python's `preprocess_inbound` clears `remember_packet_hash` in two cases
  /// (`Transport.py:1942-1957`), and both are here:
  ///
  /// - The destination is a link this node carries for someone else. On shared media such
  ///   a packet can arrive before this node's turn to route it comes around; storing the
  ///   hash then would filter the copy it must forward, and link transport through this
  ///   node would stall.
  /// - The packet is a link-request proof, which stays out of the list until this node is
  ///   sure the proof isn't destined for somewhere else in the routing chain.
  ///
  /// This port also excludes the link *request*, which Python doesn't; an LRR carries an
  /// ephemeral public key per attempt, so no repeat ever reaches upstream's filter.
  ///
  /// Takes `lock` to read `linkRoutes`, so callers must not already hold `hashlistLock`.
  private func shouldRememberHash(of packet: Packet) -> Bool {
    guard packet.packetType != .linkRequest, packet.context != .lrproof else { return false }
    lock.lock()
    defer { lock.unlock() }
    return linkRoutes[packet.destinationHash] == nil
  }

  /// Records a packet that returned early, before the duplicate check.
  ///
  /// Python reaches its `add_packet_hash` for these too—the call sits in `preprocess_inbound`,
  /// past the filter (`Transport.py:1959-1961`), so the list holds an exempt or PLAIN packet
  /// even though the filter never consults the entry. Callers must not hold `hashlistLock`.
  private func rememberPacketHash(_ packet: Packet) {
    guard shouldRememberHash(of: packet) else { return }
    addPacketHash(packet)
  }

  /// Python's `Transport.add_packet_hash` (`Transport.py:1619-1621`).
  ///
  /// A no-op on a shared instance's client. Callers must not hold `hashlistLock`.
  private func addPacketHash(_ packet: Packet) {
    guard !isConnectedToSharedInstance, let hash = Self.packetHashlistKey(packet) else { return }
    hashlistLock.lock()
    defer { hashlistLock.unlock() }
    insertPacketHashLocked(hash)
  }

  /// Python's `packet_hashlist.discard(packet.packet_hash)` (`Transport.py:2993`).
  private func discardPacketHash(_ packet: Packet) {
    guard let hash = Self.packetHashlistKey(packet) else { return }
    hashlistLock.lock()
    defer { hashlistLock.unlock() }
    packetHashlist.remove(hash)
  }

  /// Adds `hash` to the current generation, rotating when it fills.
  ///
  /// Caller holds the lock.
  private func insertPacketHashLocked(_ hash: SIMD4<UInt64>) {
    packetHashlist.insert(hash)
    if packetHashlist.count >= hashlistMaxSize {
      packetHashlistPrev = packetHashlist
      packetHashlist = []
    }
  }

  // MARK: - Path and tunnel table persistence

  /// Writes the path table to `url`, as `Transport.save_path_table` does.
  ///
  /// A local client writes nothing (`Transport.py:3789`).
  public func savePathTable(to url: URL) throws {
    guard !isConnectedToSharedInstance else { return }
    try PathStore.snapshot(of: self).write(to: url)
  }

  /// Writes the tunnel table to `url`, as `Transport.save_tunnel_table` does.
  ///
  /// A local client writes nothing (`Transport.py:3880`).
  public func saveTunnelTable(to url: URL) throws {
    guard !isConnectedToSharedInstance else { return }
    try TunnelStore.snapshot(of: self).write(to: url)
  }

  // MARK: - Packet hashlist persistence

  /// Persist the current packet hashlist to `storage/packet_hashlist.raw`.
  ///
  /// `for packet_hash in Transport.packet_hashlist.copy(): file.write(packet_hash)`—`Transport.py:3315-3323`.
  /// The hashes themselves, concatenated: no delimiters, no length
  /// prefix, no encoding. The reader recovers records by fixed width, so the framing *is* the
  /// hash length.
  public func savePacketHashlist(to url: URL) throws {
    // `Transport.py:3746-3747`.
    guard !isConnectedToSharedInstance, transportEnabled else { return }
    hashlistLock.lock()
    let snapshot = packetHashlist.union(packetHashlistPrev)
    hashlistLock.unlock()
    var raw = Data()
    raw.reserveCapacity(snapshot.count * Constants.fullHashLength)
    for hash in snapshot { unsafe withUnsafeBytes(of: hash) { unsafe raw.append(contentsOf: $0) } }
    try raw.write(to: url, options: .atomic)
  }

  /// Load a previously persisted packet hashlist and merge into the current set.
  ///
  /// `packet_hash = file.read(hashlen); if len(packet_hash) == hashlen: add … else: done`
  /// (`Transport.py:246-250`)—fixed-width records until a short read ends the file, so a
  /// torn write gives up its trailing partial record and keeps everything before it. A missing
  /// file is silently ignored, as `:244`'s `isfile` gate does.
  public func loadPacketHashlist(from url: URL) throws {
    guard FileManager.default.fileExists(atPath: url.path) else { return }
    let raw = try Data(contentsOf: url)
    hashlistLock.lock()
    defer { hashlistLock.unlock() }
    var cursor = raw.startIndex
    while raw.distance(from: cursor, to: raw.endIndex) >= Constants.fullHashLength {
      let next = raw.index(cursor, offsetBy: Constants.fullHashLength)
      if let hash = Self.packedHash(raw[cursor..<next]) { packetHashlist.insert(hash) }
      cursor = next
    }
  }

  /// The one key the hashlist is keyed on: the **full** 32-byte hash of the packet's hashable
  /// part, as Python stores `packet.packet_hash` (`Packet.py:342-344`) and `packet_filter`
  /// compares it (`Transport.py:1417`).
  ///
  /// Every reader and writer of the hashlist must go
  /// through this—`bugs/038` was the public filter computing the 16-byte truncated hash
  /// against a list of 32-byte entries, so "seen" was always false.
  private static func packetHashlistKey(_ packet: Packet) -> SIMD4<UInt64>? {
    guard let hashable = try? packet.hashablePart() else { return nil }
    return packedHash(Hashes.fullHash(hashable))
  }

  /// A full hash as the hashlist stores it, or nil for any other length.
  private static func packedHash(_ hash: Data) -> SIMD4<UInt64>? {
    guard hash.count == Constants.fullHashLength else { return nil }
    return unsafe hash.withUnsafeBytes { unsafe $0.loadUnaligned(as: SIMD4<UInt64>.self) }
  }

  /// Test helper: directly insert a hash into the packet hashlist.
  func testInsertPacketHash(_ hash: Data) {
    hashlistLock.lock()
    if let hash = Self.packedHash(hash) { packetHashlist.insert(hash) }
    hashlistLock.unlock()
  }

  /// Test helper: check if a hash is in the packet hashlist (current or previous).
  func testContainsPacketHash(_ hash: Data) -> Bool {
    guard let hash = Self.packedHash(hash) else { return false }
    hashlistLock.lock()
    defer { hashlistLock.unlock() }
    return packetHashlist.contains(hash) || packetHashlistPrev.contains(hash)
  }

  // MARK: - Proof generation

  /// Public entry point for `Packet.prove(destination:)`.
  ///
  /// Mirrors Python's `Transport.packet_prove(packet, destination)`.
  public func provePacket(
    _ packet: Packet, from sourceInterface: any Interface, destination: Destination
  ) {
    sendProof(for: packet, from: sourceInterface, destination: destination)
  }

  /// Send an explicit delivery proof for `packet` back on the interface it
  /// arrived on.
  ///
  /// Wire format: `[32-byte full hash][64-byte Ed25519 sig]`.
  ///
  /// The proof is sent as a PROOF packet whose `destinationHash` is the
  /// truncated hash of the original packet (so the sender can match it to
  /// an outstanding `PacketReceipt`). Mirrors Python's `Identity.prove`.
  private func sendProof(
    for packet: Packet, from sourceInterface: Interface, destination: Destination
  ) {
    guard let identity = destination.identity,
      identity.hasPrivateKey,
      let hashable = try? packet.hashablePart()
    else { return }
    let fullHash = Hashes.fullHash(hashable)
    guard let sig = try? identity.sign(fullHash) else { return }

    // Python: if should_use_implicit_proof(): proof_data = signature
    //         else: proof_data = packet_hash + signature
    let proofData: Data =
      Reticulum.shouldUseImplicitProof()
      ? sig  // implicit: signature only (64 bytes)
      : fullHash + sig  // explicit: hash + signature (96 bytes)

    let truncHash = Data(fullHash.prefix(Constants.truncatedHashLength))
    let proof = Packet(
      destinationType: .single,
      packetType: .proof,
      destinationHash: truncHash,
      context: .none,
      data: proofData
    )
    // Send on the same interface the data packet arrived on, so
    // the proof travels back toward the sender.
    try? transmit(proof, on: sourceInterface)
  }

  // MARK: - Announce queue helpers

  /// Decide whether a relayed announce should be transmitted on an outbound interface.
  ///
  /// Mirrors Python `Transport.outbound()` announce-mode filtering as reworked
  /// in RNS 1.3.7 (the `if packet.attached_interface == None:` block for
  /// ANNOUNCE packets).
  ///
  /// Parameters:
  /// - `outboundMode`: mode of the interface being considered for transmission.
  /// - `nextHopMode`: mode of the next-hop interface toward the announce's
  ///   source (the interface it arrived on). `nil` means Python's
  ///   `from_interface == None`—no known next hop.
  /// - `localDestination`: true when the announce's destination is registered
  ///   locally (Python's `destinations_map` lookup). Instance-local
  ///   destinations bypass the roaming/boundary/internal mode blocks.
  /// - `announcesFromInternal`: the outbound interface's
  ///   `announces_from_internal` setting.
  ///
  /// Rules (checked on the **outbound** interface, not the receiving interface):
  ///
  /// - **No next hop** (and not local): block—nowhere to attribute the announce.
  /// - **`announces_from_internal == false` + internal next hop** (and not
  ///   local): block relaying announces that came in from an internal interface.
  /// - **AP outbound**: always block—AP-mode interfaces are "last-mile".
  /// - **INTERNAL outbound** (not local): block when the next hop is BOUNDARY.
  ///   (RNS 1.3.7 no longer blocks a roaming next hop here.)
  /// - **ROAMING outbound**: allow if local; else block when the next hop is
  ///   ROAMING or BOUNDARY.
  /// - **BOUNDARY outbound**: allow if local; else block when the next hop is ROAMING.
  /// - **All other outbound modes** (FULL, GATEWAY, POINT_TO_POINT): allow.
  public static func shouldForwardAnnounce(
    outboundMode: InterfaceMode,
    nextHopMode: InterfaceMode?,
    localDestination: Bool = false,
    announcesFromInternal: Bool = true,
    nextHopAnnouncesToInternal: Bool? = nil
  ) -> Bool {
    // Top-level guards—only apply when the destination isn't instance-local.
    if !localDestination && nextHopMode == nil { return false }
    if !localDestination && !announcesFromInternal && nextHopMode == .internal { return false }

    switch outboundMode {
    case .accessPoint:
      // AP outbound is never used for relayed announces.
      return false
    case .internal:
      // RNS 1.3.7 MODE_INTERNAL: for non-local destinations, block only
      // when the next-hop interface toward the source is boundary.
      if !localDestination {
        guard let nhm = nextHopMode else { return false }
        // RNS 1.4.1 `announces_to_internal`: read off the *next-hop*
        // (source-side) interface, this opts that interface's announces
        // into internal-mode interfaces and short-circuits the
        // boundary block below. Python: `if
        // from_interface.announces_to_internal == True: pass`, so only
        // an explicit true counts—nil/false fall through.
        if nextHopAnnouncesToInternal == true { return true }
        if nhm == .boundary { return false }
      }
      return true
    case .roaming:
      // Instance-local destinations always allowed.
      if localDestination { return true }
      guard let nhm = nextHopMode else { return false }
      // Block if next-hop came from another roaming or boundary segment.
      return nhm != .roaming && nhm != .boundary
    case .boundary:
      if localDestination { return true }
      guard let nhm = nextHopMode else { return false }
      // Block only if next-hop is roaming (boundary-to-boundary is fine).
      return nhm != .roaming
    default:
      // FULL, GATEWAY, POINT_TO_POINT—forward freely.
      return true
    }
  }

  /// Sends a relayed announce on every interface but `interface`, under Python's announce mode
  /// filters and each interface's announce cap (`Transport.py:1440-1530`).
  private func relayAnnounce(
    _ forwarded: Packet, receivedOn interface: any Interface, now: TimeInterval
  ) {
    let emitted = announceEmitted(forwarded)
    for iface in interfaces
    where iface.isOnline && iface.isRoutingEndpoint && iface !== interface {
      emitRelayedAnnounce(forwarded, on: iface, emitted: emitted, now: now)
    }
  }

  /// Sends a relayed announce on `iface`, as `Transport.outbound` sends one announce on one
  /// interface: the mode filter, the announce cap, then `local_hops_delta`
  /// (`Transport.py:1440-1597`).
  ///
  /// The next hop is read from the path table at send time, as `from_interface =
  /// Transport.next_hop_interface(packet.destination_hash)` is (`Transport.py:1764`). A
  /// retry that outlives its path, as after a detach and the cull, finds none and is blocked.
  private func emitRelayedAnnounce(
    _ packet: Packet, on iface: any Interface, emitted: TimeInterval, now: TimeInterval
  ) {
    let nextHop = nextHopInterface(for: packet.destinationHash)
    // Interface-mode-based forwarding filter (mirrors Python Transport.outbound):
    // - Announces received from ACCESS_POINT interfaces (clients talking "up")
    //   must not be re-broadcast to other AP or BOUNDARY interfaces—AP
    //   clients must not be able to reach each other via the AP.
    // - Announces received from BOUNDARY interfaces must not be re-broadcast
    //   to other BOUNDARY or ACCESS_POINT interfaces.
    // - Announces received on FULL/GATEWAY/ROAMING/POINT_TO_POINT interfaces
    //   are forwarded freely (including to AP and BOUNDARY interfaces).
    guard
      Transport.shouldForwardAnnounce(
        outboundMode: iface.mode,
        nextHopMode: nextHop?.mode,
        localDestination: false,
        announcesFromInternal: iface.announcesFromInternal,
        nextHopAnnouncesToInternal: nextHop?.announcesToInternal
      )
    else { return }
    queueLock.lock()
    let queue = announceQueues[iface.name, default: AnnounceQueue()]
    announceQueues[iface.name] = queue
    queueLock.unlock()
    let canSend = queue.shouldTransmit(
      packet: packet,
      now: now,
      bitrate: iface.bitrate,
      announceCap: iface.announceCap,
      emitted: emitted
    )
    // The queue keeps the unmangled packet: Python queues `packet.raw` (`:1554`, `:1561`)
    // and applies the delta only to what it transmits at once (`:1594-1597`).
    if canSend { try? transmit(deltaMangled(packet, for: iface), on: iface) }
  }

  /// Extract the emission timestamp from an announce's random hash
  /// (bytes [5..9] = 5-byte big-endian unix seconds).
  ///
  /// Matches Python's
  /// `Transport.announce_emitted(packet)`.
  private func announceEmitted(_ packet: Packet) -> TimeInterval {
    let body = packet.data
    let keysize = Constants.keySize
    let nameHashLen = Constants.nameHashLength
    // random_hash starts at offset keysize + nameHashLen
    let rStart = keysize + nameHashLen
    guard body.count > rStart + 9 else { return Date().timeIntervalSince1970 }
    var ts: UInt64 = 0
    for i in 5..<10 {
      ts = (ts << 8) | UInt64(body[rStart + i])
    }
    return TimeInterval(ts)
  }

  /// Extract the 10-byte announce random blob (the announce's random hash).
  ///
  /// Mirrors Python's `random_blob = packet.data[KEYSIZE+NAME_HASH : +10]`.
  /// Returns `nil` if the announce body is too short.
  private func announceRandomBlob(_ packet: Packet) -> Data? {
    let bytes = Array(packet.data)
    let start = Constants.keySize + Constants.nameHashLength
    guard bytes.count >= start + 10 else { return nil }
    return Data(bytes[start..<start + 10])
  }

  /// Drain any queued announces onto their respective interfaces.
  ///
  /// Called from the jobs loop every `jobInterval` seconds.
  private func drainAnnounceQueues() {
    let now = Date().timeIntervalSince1970
    queueLock.lock()
    let snapshot = announceQueues
    queueLock.unlock()
    lock.lock()
    let ifaceSnapshot = interfaces
    lock.unlock()
    for (name, queue) in snapshot {
      guard let iface = ifaceSnapshot.first(where: { $0.name == name && $0.isOnline }) else {
        continue
      }
      let packets = queue.drain(
        now: now, bitrate: iface.bitrate,
        announceCap: iface.announceCap)
      for pkt in packets { try? transmit(pkt, on: iface) }
    }
  }

  private func dispatchAnnounceHandlers(_ decoded: Announce.Decoded) {
    announceHandlerLock.lock()
    let handlers = announceHandlers
    announceHandlerLock.unlock()
    for handler in handlers {
      // Mirrors Python: skip path-response announces unless handler opted in.
      if decoded.isPathResponse && !handler.receivePathResponses { continue }
      if handler.paused { continue }  // `Transport.py:2769`

      guard let filter = handler.aspectFilter else {
        handler.receivedAnnounce(
          destinationHash: decoded.destinationHash,
          identity: decoded.identity,
          appData: decoded.appData,
          announcePacketHash: decoded.packetHash,
          isPathResponse: decoded.isPathResponse
        )
        continue
      }
      // Parse "appName.aspect1.aspect2..." and compute the expected hash
      // for this filter paired with the announcing identity.
      let parts = filter.split(separator: ".").map(String.init)
      let appName = parts.first ?? filter
      let aspects = Array(parts.dropFirst())
      let nameHash = Destination.computeNameHash(appName: appName, aspects: aspects)
      let expected = Destination.computeHash(
        identity: decoded.identity,
        nameHash: nameHash,
        kind: .single
      )
      if decoded.destinationHash == expected {
        handler.receivedAnnounce(
          destinationHash: decoded.destinationHash,
          identity: decoded.identity,
          appData: decoded.appData,
          announcePacketHash: decoded.packetHash,
          isPathResponse: decoded.isPathResponse
        )
      }
    }
  }

  private func forward(_ packet: Packet, from sourceInterface: Interface, path: PathEntry) {
    guard packet.hops < propagationLimit else { return }
    guard let outbound = path.nextHopInterface, outbound.isOnline else { return }
    guard outbound !== sourceInterface else { return }  // never bounce
    var forwarded = packet
    // `to_local_client` holds for a path Python counts as 0 hops (`Transport.py:1968`), which
    // a local client's destination is and a mesh neighbour isn't.
    // Python: `if local_hops_delta != 0 and from_local_client and not to_local_client`.
    forwarded.hops = relayHops(packet, from: sourceInterface, staysLocal: forLocalClient(path))
    addressRelayed(&forwarded, toward: path)

    // Store the reverse table entry BEFORE sending, so synchronous loopback
    // interfaces don't race: if the proof arrives in the same call stack (for example,
    // in-process loopback tests), the entry must already be present.
    // Mirrors Python: Transport.reverse_table[packet.getTruncatedHash()] = entry.
    if let key = try? Hashes.truncatedHash(packet.hashablePart()) {
      reverseTableLock.lock()
      reverseTable[key] = (receiveIface: sourceInterface, outboundIface: outbound)
      reverseTableLock.unlock()
    }

    try? transmit(forwarded, on: outbound)
    markPathUsed(packet.destinationHash)
  }

  // MARK: - Tunnel synthesis

  /// Serve every interface that has asked for a tunnel since the last sweep.
  ///
  /// Python synthesizes at two moments: a startup pass over every interface wanting one
  /// (`Transport.py:428-433`) and a direct call after each successful redial
  /// (`TCPInterface.py:298`, `I2PInterface.py:533`). This port's interfaces hold no back-
  /// reference to their transport and connect asynchronously *after* `register`—so the
  /// registration-time check saw nothing, and a per-connect direct call has nowhere to
  /// originate. The jobs loop sweeps instead, which covers startup, connect and reconnect
  /// with one trigger; `synthesizeTunnel` clears the flag (`Transport.py:2385`), so a served
  /// request isn't repeated and a fresh reconnect asks again.
  public func synthesizePendingTunnels() {
    lock.lock()
    let snapshot = interfaces
    lock.unlock()
    for iface in snapshot where iface.wantsTunnel {
      synthesizeTunnel(iface)
    }
  }

  /// Sends a tunnel synthesis on `interface` (`Transport.synthesize_tunnel`,
  /// `Transport.py:3170-3205`).
  ///
  /// The payload is `public_key(64) + interface_hash(32) + random(16) + signature(64) + ext`,
  /// signed over everything but the signature. The extension names this implementation, its
  /// version, whether it routes, and the interface's announce and path-request costs.
  ///
  /// A reverse synthesis answers the remote's and records no local tunnel. An offline
  /// interface keeps its request for the jobs loop (`:1413`); this port has no
  /// `early_synthesis`, so it sends once the interface is online.
  public func synthesizeTunnel(_ interface: any Interface, reverse: Bool = false) {
    guard let identity = transportIdentity, reverse || interface.wantsTunnel else { return }
    let ext = MsgPack.encode(
      .map([
        (
          .uint(DiscoveryFieldKey.transportImpl.rawValue),
          .string(InterfaceDiscoveryHelpers.implementationName)
        ),
        (
          .uint(DiscoveryFieldKey.transportVers.rawValue),
          .string(InterfaceDiscoveryHelpers.implementationVersion)
        ),
        (.uint(DiscoveryFieldKey.transport.rawValue), .bool(transportEnabled)),
        (.uint(DiscoveryFieldKey.dstCost.rawValue), .double(destinationCost(for: interface))),
        (.uint(DiscoveryFieldKey.prCost.rawValue), .double(prCost(for: interface))),
      ]))
    let tunnelIDData = identity.publicKeyBytes + Hashes.fullHash(Data(interface.name.utf8))
    let randomHash = Hashes.randomHash()
    guard let signature = try? identity.sign(tunnelIDData + randomHash + ext) else { return }
    let packet = Packet(
      destinationType: .plain,
      packetType: .data,
      destinationHash: Transport.tunnelSynthesizeHash,
      data: tunnelIDData + randomHash + signature + ext
    )
    interface.interfaceState.tunnelSynthesis.emitted = true
    guard interface.isOnline else { return }
    try? transmit(packet, on: interface)
    interface.wantsTunnel = false
    if !reverse {
      interface.interfaceState.tunnelSynthesis.localTunnelID = Hashes.fullHash(tunnelIDData)
    }
  }

  /// Handles a tunnel synthesis (`Transport.tunnel_synthesize_handler`,
  /// `Transport.py:3208-3298`).
  ///
  /// Only an interface with `tunnelsAllowed` accepts one, and only once per connection. A
  /// bad signature or a blackholed sender tears the interface down. The extension, when
  /// present, must carry all five fields with valid values, and is answered with a reverse
  /// synthesis if this side hasn't sent one. The side that synthesized first records the
  /// remote but no tunnel.
  private func handleTunnelSynthesizePacket(data: Data, from interface: any Interface) {
    guard interface.tunnelsAllowed else { return }
    var state = interface.interfaceState.tunnelSynthesis
    guard state.remoteTransportID == nil, !state.received else {
      return notifyProtocolViolation(on: interface)
    }
    interface.interfaceState.tunnelSynthesis.received = true

    let requiredLength = 64 + 32 + 16 + 64
    guard data.count <= Constants.mdu, data.count >= requiredLength else {
      return notifyProtocolViolation(on: interface)
    }
    let data = Data(data)
    let publicKey = data.subdata(in: 0..<64)
    let tunnelIDData = data.subdata(in: 0..<96)
    let tunnelID = Hashes.fullHash(tunnelIDData)
    let randomHash = data.subdata(in: 96..<112)
    let signature = data.subdata(in: 112..<176)
    let ext = data.subdata(in: requiredLength..<data.count)

    // Neither curve rejects 32 key bytes at construction, so this throws on no input that
    // reaches it, as `load_public_key` raises on none.
    guard let remote = try? Identity(publicKeyBytes: publicKey),
      remote.validate(signature: signature, for: tunnelIDData + randomHash + ext),
      !isBlackholed(remote.hash)
    else {
      detachUnlessExempt(interface)
      return
    }

    if !ext.isEmpty {
      guard let info = Transport.tunnelSynthesisExt(ext) else {
        return notifyProtocolViolation(on: interface)
      }
      state = interface.interfaceState.tunnelSynthesis
      state.remoteImpl = info.impl
      state.remoteVers = info.version
      state.remoteDstCost = Stamps.quantizeCost(info.dstCost)
      state.remotePrCost = Stamps.quantizeCost(info.prCost)
      state.remoteIsTN = info.transport
      interface.interfaceState.tunnelSynthesis = state
      if !state.emitted { synthesizeTunnel(interface, reverse: true) }
    }

    let initiated = interface.interfaceState.tunnelSynthesis.localTunnelID != nil
    if !initiated { interface.tunnelID = tunnelID }
    interface.interfaceState.tunnelSynthesis.remoteTransportID = remote.hash
    if !initiated { handleTunnel(tunnelID: tunnelID, interface: interface) }
  }

  /// The fields of a tunnel synthesis extension, or nil where Python counts a violation
  /// (`Transport.py:3256-3283`).
  static func tunnelSynthesisExt(
    _ ext: Data
  ) -> (impl: String, version: [Int], transport: Bool, dstCost: Double, prCost: Double)? {
    guard case .map(let pairs) = try? MsgPack.decode(ext) else { return nil }
    func field(_ key: DiscoveryFieldKey) -> MsgPack.Value? {
      pairs.first { $0.0 == .uint(key.rawValue) }?.1
    }
    guard case .string(let impl) = field(.transportImpl),
      case .string(let version) = field(.transportVers),
      case .bool(let transport) = field(.transport),
      case .double(let dstCost) = field(.dstCost),
      case .double(let prCost) = field(.prCost),
      let versionTuple = InterfaceDiscoveryHelpers.versionTuple(version),
      let sanitized = InterfaceAnnounceHandler.sanitizeName(impl), !sanitized.isEmpty,
      sanitized == impl
    else { return nil }
    return (impl, versionTuple, transport, dstCost, prCost)
  }

  /// Attach the tunnel to `interface`, and restore its paths through it when the tunnel is
  /// known—`Transport.handle_tunnel` (`Transport.py:2820-2874`).
  ///
  /// An unexpired tunnel path enters the path table when the table has no path to its
  /// destination. Over an existing path, it enters when it has no more hops or the existing
  /// path has expired, and its announce is no older. A path that doesn't enter leaves the
  /// tunnel. Hop counts compare, and carry onto `interface`, as Python counts them.
  private func handleTunnel(tunnelID: Data, interface: any Interface) {
    let expires = Date().addingTimeInterval(Transport.tunnelTimeout)
    lock.lock()
    defer { lock.unlock() }
    guard var tunnel = tunnels[tunnelID] else {
      tunnels[tunnelID] = TunnelEntry(
        tunnelID: tunnelID,
        iface: interface,
        paths: [:],
        expires: expires
      )
      return
    }
    tunnel.iface = interface
    tunnel.expires = expires
    let now = Date()
    for (destinationHash, path) in tunnel.paths {
      let hops = pythonHops(of: path)
      let shouldAdd: Bool
      if let current = paths[destinationHash] {
        shouldAdd =
          (hops <= pythonHops(of: current) || now > current.expires)
          && Transport.timebaseFromRandomBlobs(path.randomBlobs)
            >= Transport.timebaseFromRandomBlobs(current.randomBlobs)
      } else {
        shouldAdd = now < path.expires
      }
      guard shouldAdd else {
        tunnel.paths[destinationHash] = nil
        continue
      }
      // `list(set(path_entry[4]))` (`:2843`).
      var randomBlobs: [Data] = []
      for blob in path.randomBlobs where !randomBlobs.contains(blob) { randomBlobs.append(blob) }
      paths[destinationHash] = PathEntry(
        destinationHash: destinationHash,
        nextHopInterface: interface,
        hops: wireHops(fromPythonHops: hops, on: interface),
        lastHeard: now,
        identityHash: path.identityHash,
        expires: path.expires,
        nextHopTransportID: path.nextHopTransportID,
        announceEmittedAt: path.announceEmittedAt,
        cachedAnnounceHash: path.cachedAnnounceHash,
        randomBlobs: randomBlobs
      )
      paths[destinationHash]?.used = path.used  // `Transport.py:1273-1274`
    }
    tunnels[tunnelID] = tunnel
  }
}
