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

/// A Reticulum Destination.
///
/// Naming convention (matches Python):
///   * Full name string is `app_name(.aspect)*(.identity_hex_hash)?`
///   * Name hash:        `SHA256(name_without_identity)[:10]` (80 bits)
///   * Destination hash: `SHA256(name_hash || identity_hash)[:16]` (128 bits)
///     For PLAIN destinations, only the name hash is used.
public final class Destination: @unchecked Sendable {
  /// Destination type, which decides how packets to it are addressed and encrypted.
  public enum Kind: UInt8, Sendable {
    case single = 0x00
    case group = 0x01
    case plain = 0x02
    case link = 0x03
  }
  /// Whether the destination receives or sends.
  public enum Direction: UInt8, Sendable {
    case `in` = 0x11
    case out = 0x12
  }

  // MARK: - Class-level constants (mirrors Python Destination class attributes)

  /// Time window in seconds for path-request tag deduplication.
  ///
  /// Python: `Destination.PR_TAG_WINDOW = 30`.
  public static let prTagWindow: TimeInterval = 30

  /// Default number of ratchet keys a destination retains.
  ///
  /// Mirrors Python `Destination.RATCHET_COUNT = 512`.
  public static let ratchetCount: Int = 512

  /// Minimum interval between ratchet key rotations in seconds.
  ///
  /// Mirrors Python `Destination.RATCHET_INTERVAL = 30*60 = 1800`.
  public static let ratchetInterval: TimeInterval = 1800

  /// Proof strategy constants (mirrors Python's PROVE_NONE/PROVE_ALL/PROVE_APP).
  public static let proveNone: ProofStrategy = .proveNone
  /// Proves every packet received on the destination.
  public static let proveAll: ProofStrategy = .proveAll
  /// Leaves the proof decision to the application.
  public static let proveApp: ProofStrategy = .proveApp

  /// Allow policy constants (mirrors Python's ALLOW_NONE/ALLOW_ALL/ALLOW_LIST).
  public static let allowNone: AllowPolicy = .none
  /// Serves requests from any identity.
  public static let allowAll: AllowPolicy = .all
  /// Serves requests only from identities on the allowed list.
  public static let allowList: AllowPolicy = .list

  /// Identity the destination belongs to, or `nil` for a plain destination.
  public let identity: Identity?
  /// Whether the destination receives or sends.
  public let direction: Direction
  /// Destination type.
  public let kind: Kind
  /// Application name the destination is registered under.
  public let appName: String
  /// Aspect names qualifying the destination within its application.
  public let aspects: [String]

  /// Truncated hash of the application name and aspects.
  public let nameHash: Data  // 10 bytes
  /// Destination address.
  public let hash: Data  // 16 bytes
  /// Dotted application name, aspects and identity hash.
  public let fullName: String

  /// Optional default app data attached to outgoing announces.
  ///
  /// When set, overrides any `appData` passed to `Transport.announce`.
  @Locked public var defaultAppData: Data?

  /// Callable that produces app data for each announce (mirrors Python's
  /// `Destination.set_default_app_data` with a callable argument).
  @Locked public var defaultAppDataProvider: (@Sendable () -> Data?)?

  /// Returns the effective app data for an outgoing announce:
  /// `defaultAppDataProvider()` if set, otherwise `defaultAppData`.
  public var effectiveAppData: Data? {
    defaultAppDataProvider?() ?? defaultAppData
  }

  /// Whether this destination accepts incoming link requests.
  ///
  /// Mirrors Python's `Destination.accepts_links()`.
  @Locked public var acceptsLinks: Bool = true

  /// Getter/setter for `acceptsLinks`.
  ///
  /// Mirrors Python's `Destination.accepts_links(accepts)`.
  public func getAcceptsLinks() -> Bool { acceptsLinks }
  /// Sets whether the destination accepts inbound link requests.
  public func setAcceptsLinks(_ accepts: Bool) { acceptsLinks = accepts }

  // MARK: - Ratchets (Python-parity API)
  //
  // Ratchet privates live on the underlying Identity (one identity
  // can back several Destinations). Destination is the Python-style
  // entry point: `enableRatchets(path:)`, `enforceRatchets()`,
  // `setRatchetInterval`, `setRetainedRatchets`, `latestRatchetID`.

  /// True after `enableRatchets(path:)`.
  ///
  /// While set, `Announce.make`
  /// lazily calls `identity.rotateRatchetIfNeeded()` and embeds
  /// the active ratchet pub in outgoing announces.
  @Locked public private(set) var ratchetsEnabled: Bool = false

  /// Path to the destination-scoped ratchet sidecar file.
  ///
  /// The actual
  /// file (`Identity` ratchet privates); Identity writes that one, and this
  /// is just where it lives for *this* destination.
  @Locked public private(set) var ratchetsPath: URL?

  /// When true, `decrypt(_:)` refuses to fall back to the static
  /// identity key, matching `Destination.enforce_ratchets()` in
  /// Python.
  @Locked public private(set) var ratchetsEnforced: Bool = false

  /// 10-byte ID (`SHA256(ratchet_pub)[:10]`) of the most recent
  /// ratchet that successfully decrypted an inbound packet on this
  /// destination—or nil if the static identity key did.
  ///
  /// Mirrors
  /// Python's `Destination.latest_ratchet_id`.
  @Locked public private(set) var latestRatchetID: Data?

  /// Mirrors Python's `Destination.set_ratchet_interval`.
  ///
  /// Forwarded
  /// to the underlying Identity.
  public func setRatchetInterval(_ interval: TimeInterval) {
    identity?.ratchetInterval = interval
  }

  /// Mirrors Python's `Destination.set_retained_ratchets`: `count` is the total number of
  /// ratchets kept for decryption, the active one included—`self.ratchets[:n]`, where
  /// `ratchets[0]` is the ratchet currently being announced (`Destination.py:209`, `:287`).
  ///
  /// This port stores the active ratchet outside the history, so the total sits one above
  /// ``Identity/ratchetHistoryDepth``. The conversion belongs here, at the boundary with
  /// Python's counting, rather than in each caller.
  public func setRetainedRatchets(_ count: Int) {
    guard count > 0 else { return }
    identity?.ratchetHistoryDepth = count - 1
    identity?.sweepExpiredRatchets()
  }

  /// Enable ratchets on this destination, persisting their privates
  /// to `path`.
  ///
  /// If the file exists, ratchet privates are loaded;
  /// otherwise the file is written when ratchets rotate. Mirrors
  /// `Destination.enable_ratchets(ratchets_path)`.
  @discardableResult
  public func enableRatchets(path: URL) throws -> Bool {
    guard let identity else { return false }
    ratchetsPath = path
    if FileManager.default.fileExists(atPath: path.path) {
      try? identity.loadRatchets(fromFile: path)
    }
    ratchetsEnabled = true
    return true
  }

  /// Mirrors `Destination.enforce_ratchets()`.
  ///
  /// Returns true if
  /// ratchets are enabled and enforcement was applied.
  @discardableResult
  public func enforceRatchets() -> Bool {
    guard ratchetsEnabled else { return false }
    ratchetsEnforced = true
    return true
  }

  /// Persist the underlying identity's ratchet privates to the
  /// destination's configured path, if any.
  ///
  /// Called automatically
  /// after rotation in `Announce.make`.
  public func persistRatchets() {
    guard let identity, let url = ratchetsPath else { return }
    try? identity.writeRatchets(toFile: url)
  }

  /// Force a ratchet rotation for this destination if the ratchet interval has elapsed.
  ///
  /// Mirrors Python's `Destination.rotate_ratchets()`.
  /// Returns `true` whether or not a rotation was needed (ratchets are healthy).
  /// Throws `DestinationError.ratchetsNotEnabled` if ratchets haven't been enabled.
  @discardableResult
  public func rotateRatchets() throws -> Bool {
    guard ratchetsEnabled, let identity else {
      throw DestinationError.ratchetsNotEnabled
    }
    // If no ratchet exists yet, seed the first one unconditionally
    // (mirrors Python where latest_ratchet_time starts at 0, so the
    // very first call always generates a ratchet).
    if identity.activeRatchetPrivateKey == nil {
      identity.rotateRatchet()
    } else {
      identity.rotateRatchetIfNeeded()
    }
    persistRatchets()
    return true
  }

  // MARK: - Application callbacks

  /// Called when a Link is established to this destination.
  ///
  /// Mirrors Python's `Destination.set_link_established_callback`.
  @Locked public var onLinkEstablished: (@Sendable (Link) -> Void)?

  /// Called when a DATA packet is delivered to this destination (no link).
  ///
  /// Mirrors Python's `Destination.set_packet_callback`.
  @Locked public var onPacketReceived: (@Sendable (Data, Packet) -> Void)?

  /// Called when this destination is asked to generate a proof.
  ///
  /// Return `true` to allow the proof, `false` to refuse.
  /// Mirrors Python's `set_proof_strategy` / `PROVE_APP`.
  @Locked public var onProofRequested: (@Sendable (Packet) -> Bool)?

  // MARK: - Proof strategy

  /// Policy deciding which received packets are proved.
  public enum ProofStrategy: Sendable { case proveNone, proveAll, proveApp }

  /// Proof strategy for inbound DATA packets.
  ///
  /// Default is `.proveNone`, matching Python's `PROVE_NONE` default.
  @Locked public var proofStrategy: ProofStrategy = .proveNone

  /// Whether the proof strategy proves `packet`: always for `.proveAll`, and for `.proveApp`
  /// when ``onProofRequested`` returns `true` (`Transport.py:2600-2605`, `Link.py:961-967`).
  func shouldProve(_ packet: Packet) -> Bool {
    switch proofStrategy {
    case .proveAll: return true
    case .proveApp: return onProofRequested?(packet) == true
    case .proveNone: return false
    }
  }

  // MARK: - Request handlers

  /// Controls which remote peers are allowed to invoke a request handler.
  ///
  /// Mirrors Python's `Destination.ALLOW_NONE / ALLOW_ALL / ALLOW_LIST`.
  public enum AllowPolicy: Sendable {
    case none  // never answer (default—must opt in explicitly)
    case all  // answer requests from any peer
    case list  // answer only from identities in allowedList
  }

  /// Synchronous request handler.
  ///
  /// Returns the response bytes, or nil
  /// to send no response. `requestData` may be nil if the request
  /// carried no payload.
  public typealias RequestHandler =
    @Sendable (
      _ pathHash: Data,
      _ requestData: Data?,
      _ requestID: Data,
      _ link: Link,
      _ requestedAt: Double
    ) -> Data?

  /// Native-value request handler.
  ///
  /// Returns a MsgPack value embedded directly
  /// in the response array (Python-wire-compatible). Use for handlers that serve
  /// Python clients (for example, LXMF propagation node). `requestData` is the raw
  /// MsgPack.Value from the incoming request—no double-encoding round-trip.
  public typealias NativeRequestHandler =
    @Sendable (
      _ pathHash: Data,
      _ requestData: MsgPack.Value,
      _ requestID: Data,
      _ link: Link,
      _ requestedAt: Double
    ) -> MsgPack.Value?

  /// What a response generator answers a request with.
  ///
  /// Python's response generator is polymorphic in its return: `bytes` and native values
  /// go back in the `[request_id, response]` envelope, while a `(file_handle, metadata)`
  /// tuple is sent as a resource whose payload is the file itself
  /// (`Link.py:836-846`).
  public enum RequestResponse {
    /// A value, sent in the response envelope.
    case value(MsgPack.Value)
    /// A file, sent as a resource response, with optional metadata alongside it.
    ///
    /// The file is read segment by segment as it is sent.
    case file(URL, metadata: MsgPack.Value? = nil)
  }

  /// Request handler that may answer with a file.
  ///
  /// Python names this a response generator (`Destination.py:381`). It receives the
  /// request's native value, as ``NativeRequestHandler`` does.
  public typealias ResponseGenerator =
    @Sendable (
      _ pathHash: Data,
      _ requestData: MsgPack.Value,
      _ requestID: Data,
      _ link: Link,
      _ requestedAt: Double
    ) -> RequestResponse?

  /// A registered request handler together with its allow policy.
  public struct RequestHandlerEntry {
    /// Request path the handler is registered for.
    public let path: String
    let handler: RequestHandler
    /// Non-nil for Python-compatible native-value handlers registered via
    /// `registerNativeRequestHandler`.
    ///
    /// When set, `handler` is a no-op stub.
    let nativeHandler: NativeRequestHandler?
    /// Non-nil for handlers registered via `registerResponseGenerator`, the only ones
    /// that can answer with a file.
    ///
    /// When set, `handler` is a no-op stub.
    let responseGenerator: ResponseGenerator?
    /// Access policy applied to requesters.
    public let allow: AllowPolicy
    /// Identity hashes (16 bytes each) that are explicitly allowed when
    /// `allow == .list`.
    let allowedHashes: Set<Data>
    /// Whether Resource responses should be auto-compressed.
    ///
    /// Mirrors Python's `auto_compress` parameter (default `True`).
    public let autoCompress: Resource.AutoCompress
  }

  /// Path-hash → handler entry.
  ///
  /// Path hash is `truncatedHash(path.utf8)`. Registration can run on any thread while a
  /// link thread looks handlers up, so changes go through `$requestHandlers.withLock`.
  @Locked public var requestHandlers: [Data: RequestHandlerEntry] = [:]

  /// Maximum accepted size, in bytes, of an inbound request served by this
  /// destination's registered request handlers. `nil` (the default) means
  /// unlimited.
  ///
  /// Set it via `setMaxRequestSize(_:)`.
  /// Mirrors Python's RNS 1.4.1 `Destination.max_request_size`.
  @Locked public private(set) var maxRequestSize: Int?

  /// Sets the maximum accepted request size for registered request handlers.
  ///
  /// Oversized requests are dropped before the msgpack body is unpacked—for
  /// single-packet requests silently, and for requests advertised as a
  /// Resource by rejecting the advertisement so the sender stops immediately
  /// rather than transferring the whole payload first.
  ///
  /// Mirrors Python's `Destination.set_max_request_size`, including its
  /// validation: a non-integer value is a type error, a negative one a range
  /// error.
  /// - Throws: `DestinationError.invalidMaxRequestSize` when `size` is negative.
  public func setMaxRequestSize(_ size: Int) throws {
    guard size >= 0 else { throw DestinationError.invalidMaxRequestSize }
    maxRequestSize = size
  }

  /// Register a handler keyed by `path` (UTF-8 hashed to 16 bytes).
  ///
  /// - Parameters:
  ///   - path: Request path the handler answers.
  ///   - allow: Access policy. Defaults to `.none`, matching Python's `ALLOW_NONE`, so
  ///     serving requests is opt-in.
  ///   - allowedList: Identities permitted when `allow == .list`.
  ///   - autoCompress: Whether resource responses are compressed.
  ///   - handler: Called with each admitted request.
  public func registerRequestHandler(
    path: String,
    allow: AllowPolicy = .none,
    allowedList: [Identity] = [],
    autoCompress: Resource.AutoCompress = .enabled,
    handler: @escaping RequestHandler
  ) {
    let key = Hashes.truncatedHash(Data(path.utf8))
    let hashes = Set(allowedList.map { $0.hash })
    let entry = RequestHandlerEntry(
      path: path, handler: handler, nativeHandler: nil, responseGenerator: nil,
      allow: allow, allowedHashes: hashes,
      autoCompress: autoCompress
    )
    $requestHandlers.withLock { $0[key] = entry }
  }

  /// Register a Python-compatible native-value handler keyed by `path`.
  ///
  /// The handler receives the raw `MsgPack.Value` from the incoming request
  /// (not re-encoded bytes) and returns a `MsgPack.Value` embedded directly in
  /// the response envelope—matching Python's `packb([request_id, response])`.
  ///
  /// Use this for handlers that must interoperate with Python RNS clients
  /// (for example, LXMF propagation node `message_get_request`).
  public func registerNativeRequestHandler(
    path: String,
    allow: AllowPolicy = .none,
    allowedList: [Identity] = [],
    autoCompress: Resource.AutoCompress = .enabled,
    handler: @escaping NativeRequestHandler
  ) {
    let key = Hashes.truncatedHash(Data(path.utf8))
    let hashes = Set(allowedList.map { $0.hash })
    let entry = RequestHandlerEntry(
      path: path, handler: { _, _, _, _, _ in nil }, nativeHandler: handler,
      responseGenerator: nil,
      allow: allow, allowedHashes: hashes,
      autoCompress: autoCompress
    )
    $requestHandlers.withLock { $0[key] = entry }
  }

  /// Register a handler that may answer with a file as well as with a value.
  ///
  /// Python: a response generator returning `(file_handle, metadata)` is sent as a
  /// resource response carrying that metadata (`Link.py:836-846`). `rngit` serves a git
  /// bundle this way, with the result code in the metadata
  /// (`Utilities/rngit/server.py:3001`).
  public func registerResponseGenerator(
    path: String,
    allow: AllowPolicy = .none,
    allowedList: [Identity] = [],
    autoCompress: Resource.AutoCompress = .enabled,
    generator: @escaping ResponseGenerator
  ) {
    let key = Hashes.truncatedHash(Data(path.utf8))
    let hashes = Set(allowedList.map { $0.hash })
    let entry = RequestHandlerEntry(
      path: path, handler: { _, _, _, _, _ in nil }, nativeHandler: nil,
      responseGenerator: generator,
      allow: allow, allowedHashes: hashes,
      autoCompress: autoCompress
    )
    $requestHandlers.withLock { $0[key] = entry }
  }

  /// Remove the request handler registered for `path`, if any.
  ///
  /// Mirrors Python's `Destination.deregister_request_handler`.
  public func deregisterRequestHandler(path: String) {
    let key = Hashes.truncatedHash(Data(path.utf8))
    $requestHandlers.withLock { _ = $0.removeValue(forKey: key) }
  }

  /// Creates a destination for an application name and its aspects.
  public init(
    identity: Identity?,
    direction: Direction,
    kind: Kind,
    appName: String,
    aspects: [String] = []
  ) throws {
    if appName.contains(".") { throw DestinationError.dotsForbidden }
    for aspect in aspects where aspect.contains(".") {
      throw DestinationError.dotsForbidden
    }
    // GROUP destinations don't need an identity (they use symmetric keys).
    // SINGLE destinations require an identity for outbound (to encrypt to).
    if identity == nil && direction == .out && kind == .single {
      throw DestinationError.outboundRequiresIdentity
    }
    if identity != nil && kind == .plain {
      throw DestinationError.plainCannotHoldIdentity
    }
    if identity != nil && kind == .group {
      // GROUP destinations use symmetric keys, not asymmetric identity keys.
      // Passing an identity alongside a group destination is unusual; ignore it.
    }

    self.identity = identity
    self.direction = direction
    self.kind = kind
    self.appName = appName
    self.aspects = aspects

    self.fullName = Destination.expandName(identity: identity, appName: appName, aspects: aspects)
    self.nameHash = Destination.computeNameHash(appName: appName, aspects: aspects)
    self.hash = Destination.computeHash(identity: identity, nameHash: self.nameHash, kind: kind)
  }

  /// Errors raised when constructing or using a destination.
  public enum DestinationError: Error {
    case dotsForbidden
    case outboundRequiresIdentity
    case plainCannotHoldIdentity
    case missingIdentity
    case ratchetsNotEnabled
    /// A negative value was passed to `setMaxRequestSize(_:)`.
    /// Mirrors the `ValueError` Python raises for the same input.
    case invalidMaxRequestSize
  }

  // MARK: - Static helpers

  /// Returns the dotted full name for an application, its aspects and an identity.
  public static func expandName(identity: Identity?, appName: String, aspects: [String]) -> String {
    var name = appName
    for aspect in aspects { name += "." + aspect }
    if let identity { name += "." + identity.hexHash }
    return name
  }

  /// Returns the truncated name hash for an application and its aspects.
  public static func computeNameHash(appName: String, aspects: [String]) -> Data {
    var name = appName
    for aspect in aspects { name += "." + aspect }
    let bytes = Data(name.utf8)
    return Hashes.fullHash(bytes).prefix(Constants.nameHashLength)
  }

  /// Returns the destination address for an identity and name hash.
  public static func computeHash(identity: Identity?, nameHash: Data, kind: Kind) -> Data {
    var material = Data()
    material.append(nameHash)
    if let identity, kind != .plain {
      material.append(identity.hash)
    }
    return Hashes.truncatedHash(material)
  }

  /// Hexadecimal rendering of the destination hash.
  public var hexHash: String { hash.map { unsafe String(format: "%02x", $0) }.joined() }

  // MARK: - Stamps (RNS 1.6.0, `Destination.py:263-417`)

  /// The stamp this destination's announces carry, once loaded or generated.
  ///
  /// Mirrors Python's `Destination.stamp`.
  @Locked public var stamp: Data?
  /// Value of `stamp`.
  ///
  /// Mirrors Python's `Destination.stamp_value`.
  @Locked public var stampValue: Double?
  /// Python: `_target_value`, nil until `setValue(_:)`.
  @Locked private var targetValueSetting: Double?
  /// Python: `_link_cost`, nil until `setLinkCost(_:)`.
  @Locked private var linkCostSetting: Double?
  /// Python: `stamp_generation_lock`.
  let stampLock = NSLock()
  /// Emission second of the last announce built.
  ///
  /// Python: `announce_timebase`. Guarded by Transport's `timebaseLock`.
  var announceTimebase = 0
  /// Whether a same-second announce is already waiting to go out.
  ///
  /// Python: `timebase_deferred_waiting`. Guarded by Transport's `timebaseLock`.
  var timebaseDeferredWaiting = false

  /// `destination_hash + public_key + name_hash`, what this destination's stamp is over.
  ///
  /// Mirrors Python's `Destination.stamp_material()`.
  public var stampMaterial: Data { hash + (identity?.publicKeyBytes ?? Data()) + nameHash }

  /// Sets the value this destination's announces are stamped to.
  ///
  /// Mirrors Python's `Destination.set_value(value)`.
  public func setValue(_ value: Double) {
    targetValueSetting = min(Double(Transport.stampCostCap), value)
  }

  /// The value announces are stamped to, never below `stamps.destinationValue`.
  ///
  /// Mirrors Python's `Destination.target_value`.
  public func targetValue(_ stamps: StampSettings) -> Double {
    let value = targetValueSetting ?? stamps.destinationValue
    return min(Double(Transport.stampCostCap), max(value, stamps.destinationValue))
  }

  /// Sets the link-request cost this destination announces. 0 asks for unstamped requests.
  ///
  /// Mirrors Python's `Destination.set_link_cost(cost)`.
  public func setLinkCost(_ cost: Double) {
    linkCostSetting = max(0, min(cost, Double(Transport.linkCostCap)))
  }

  /// The link-request cost this destination announces, `stamps.lrCost` when none was set.
  ///
  /// Mirrors Python's `Destination.get_link_cost()`.
  public func getLinkCost(_ stamps: StampSettings) -> Double {
    max(0, min(linkCostSetting ?? stamps.lrCost, Double(Transport.stampCostCap)))
  }

  /// Makes sure a stamp meeting the target value is held, loading one persisted in
  /// `directory` or generating one.
  ///
  /// Mirrors Python's `Destination._await_stamp()`.
  ///
  /// - Returns: Whether a stamp is held.
  @discardableResult
  public func awaitStamp(_ stamps: StampSettings, directory: URL?) -> Bool {
    stampLock.lock()
    defer { stampLock.unlock() }
    let target = targetValue(stamps)
    if stamp == nil || (stampValue ?? 0) < Stamps.quantizeCost(target) {
      if let directory,
        let stored = Stamps.loadDestinationStamp(
          hash, material: stampMaterial, requiredValue: target, in: directory)
      {
        stamp = stored.stamp
        stampValue = stored.value
      } else {
        guard
          let found = Stamps.generateStamp(
            stampMaterial, stampCost: target, expandRounds: 0, size: Identity.stampLength)
        else { return false }
        stamp = found.stamp
        stampValue = found.value
        if let directory {
          Stamps.storeDestinationStamp(hash, stamp: found.stamp, value: found.value, in: directory)
        }
      }
    }
    return stamp != nil
  }

  /// The 18-byte trailer an announce appends to its app data: marker, flags, stamp, then the
  /// link cost's fraction and integer bytes (`Destination.py:354-357`).
  ///
  /// - Returns: `nil` until a stamp is held.
  public func stampTrailer(_ stamps: StampSettings) -> Data? {
    guard let stamp else { return nil }
    let cost = Stamps.costToBytes(getLinkCost(stamps))
    return Data([Identity.extPayloadMarker, 0x00]) + stamp + Data([cost[1], cost[0]])
  }

  /// Compute destination hash for an identity, app name, and aspects.
  ///
  /// Mirrors Python's `Destination.hash(identity, app_name, *aspects)`.
  public static func hash(identity: Identity?, appName: String, aspects: [String] = []) -> Data {
    let nameHash = computeNameHash(appName: appName, aspects: aspects)
    return computeHash(
      identity: identity, nameHash: nameHash, kind: identity == nil ? .plain : .single)
  }

  /// Compute destination hash from a full dotted name string and identity.
  ///
  /// Mirrors Python's `Destination.hash_from_name_and_identity(full_name, identity)`.
  public static func hash(fromFullName fullName: String, identity: Identity?) -> Data {
    let (appName, aspects) = appAndAspects(fromFullName: fullName)
    return hash(identity: identity, appName: appName, aspects: aspects)
  }

  /// Split a full dotted destination name into app name and aspects.
  ///
  /// Mirrors Python's `Destination.app_and_aspects_from_name(full_name)`.
  public static func appAndAspects(fromFullName fullName: String) -> (
    appName: String, aspects: [String]
  ) {
    let components = fullName.split(separator: ".").map(String.init)
    guard !components.isEmpty else { return ("", []) }
    return (components[0], Array(components.dropFirst()))
  }

  // MARK: - App data management (mirrors Python Destination.set_default_app_data / clear_default_app_data)

  /// Set default app data as bytes or clear it.
  ///
  /// Mirrors Python's `Destination.set_default_app_data(app_data)` when passed bytes.
  public func setDefaultAppData(_ data: Data?) {
    defaultAppData = data
    defaultAppDataProvider = nil
  }

  /// Set a callable that produces app data for each announce.
  ///
  /// Mirrors Python's `Destination.set_default_app_data(app_data)` when passed a callable.
  public func setDefaultAppData(provider: @escaping @Sendable () -> Data?) {
    defaultAppData = nil
    defaultAppDataProvider = provider
  }

  /// Clear the default app data and any callable provider.
  ///
  /// Mirrors Python's `Destination.clear_default_app_data()`.
  public func clearDefaultAppData() {
    defaultAppData = nil
    defaultAppDataProvider = nil
  }

  // MARK: - Proof strategy setter (mirrors Python Destination.set_proof_strategy)

  /// Set the proof strategy.
  ///
  /// Mirrors Python's `Destination.set_proof_strategy(proof_strategy)`.
  public func setProofStrategy(_ strategy: ProofStrategy) {
    proofStrategy = strategy
  }

  // MARK: - Manual proof (mirrors Python Destination.prove_for_packet)

  /// Generate and send a delivery proof for a received packet.
  ///
  /// Intended for use in conjunction with the `.proveApp` proof strategy,
  /// where the application decides on a per-packet basis whether to prove.
  /// Call this from the packet callback (or later, as long as
  /// `packet.receivingInterface` is still set).
  ///
  /// Mirrors Python's `Destination.prove_for_packet(packet)`.
  public func proveForPacket(_ packet: Packet) {
    packet.prove(destination: self)
  }

  // MARK: - Callback setters (mirrors Python Destination.set_*_callback)

  /// Mirrors Python's `Destination.set_link_established_callback(callback)`.
  public func setLinkEstablishedCallback(_ callback: @escaping @Sendable (Link) -> Void) {
    onLinkEstablished = callback
  }

  /// Mirrors Python's `Destination.set_packet_callback(callback)`.
  public func setPacketCallback(_ callback: @escaping @Sendable (Data, Packet) -> Void) {
    onPacketReceived = callback
  }

  /// Mirrors Python's `Destination.set_proof_requested_callback(callback)`.
  public func setProofRequestedCallback(_ callback: @escaping @Sendable (Packet) -> Bool) {
    onProofRequested = callback
  }

  // MARK: - Announce convenience (mirrors Python Destination.announce)

  /// Broadcast an announce for this destination using the shared Reticulum transport.
  ///
  /// This is a convenience wrapper around `transport.announce(destination:appData:ratchet:)`.
  /// It requires `Reticulum.shared` to be set (that is, `Reticulum.start()` must have been called).
  ///
  /// For more control (for example, specifying a specific transport), use `Transport.announce(destination:appData:)` directly.
  ///
  /// Mirrors Python's `Destination.announce(app_data=None)`.
  @discardableResult
  /// Block until a path to this destination is known or `timeout` elapses.
  /// Mirrors Python's `Transport.await_path(destination_hash, timeout)`.
  ///
  /// - Returns: `true` if a path is available, `false` if timeout elapsed first.
  public func awaitPath(
    using transport: Transport,
    timeout: TimeInterval = Transport.pathRequestTimeout
  ) -> Bool {
    transport.awaitPath(to: hash, timeout: timeout)
  }

  /// Announce this destination on the shared Reticulum transport.
  ///
  /// - Parameters:
  ///   - appData: Optional app data to attach to the announce.
  ///   - attachedInterface: If specified, the announce is sent only on this
  ///     interface. Mirrors Python's `Destination.announce(attached_interface=...)`.
  ///   - isPathResponse: If `true`, the announce is tagged as a path response
  ///     and won't be re-forwarded by other transport nodes.
  ///     Mirrors Python's `Destination.announce(path_response=True)`.
  /// - Returns: A `PacketReceipt` if the announce was sent via the full
  ///   transport broadcast, or `nil` when sent on a specific interface.
  /// - Throws: Any error raised while packing or transmitting the announce.
  @discardableResult
  public func announce(
    appData: Data? = nil,
    attachedInterface: (any Interface)? = nil,
    isPathResponse: Bool = false
  ) throws -> PacketReceipt? {
    guard let transport = Reticulum.shared?.transport else { return nil }
    return try transport.announce(
      destination: self,
      appData: appData,
      isPathResponse: isPathResponse,
      onInterface: attachedInterface
    )
  }

  // MARK: - GROUP symmetric key management

  /// Symmetric key bytes for GROUP destinations.
  ///
  /// Nil until `createKeys()` or
  /// `loadGroupKey(_:)` is called.
  @Locked public private(set) var groupKeyBytes: Data?

  // MARK: - Python-compatible attribute getters

  /// Returns the 16-byte destination hash.
  ///
  /// Mirrors Python's `Destination.hash` (direct attribute access via `get_hash()`).
  public func getHash() -> Data { hash }

  /// Returns the full expanded destination name (for example, `"appName.aspect.identity_hexhash"`).
  ///
  /// Mirrors Python's `Destination.name` direct attribute.
  public func getName() -> String { fullName }

  /// Returns the destination type (`.single`, `.group`, `.plain`, `.link`).
  ///
  /// Mirrors Python's `Destination.type` direct attribute.
  public func getType() -> Kind { kind }

  /// Returns the destination direction (`.in` or `.out`).
  ///
  /// Mirrors Python's `Destination.direction` direct attribute.
  public func getDirection() -> Direction { direction }

  /// Returns the destination's identity, or nil for PLAIN/GROUP destinations without one.
  ///
  /// Mirrors Python's `Destination.identity` direct attribute.
  public func getIdentity() -> Identity? { identity }

  /// Returns the current symmetric key for GROUP destinations, or nil.
  ///
  /// Mirrors Python's `Destination.get_private_key()` for GROUP type.
  public func getGroupKey() -> Data? {
    guard kind == .group else { return nil }
    return groupKeyBytes
  }

  /// Returns the private key material for this destination.
  ///
  /// For GROUP destinations: the symmetric 32-byte AES key (same as `getGroupKey()`).
  /// For SINGLE destinations: the 64-byte Ed25519+X25519 private key bytes,
  ///   or nil if the identity doesn't have a private key (outbound-only).
  /// For PLAIN/LINK: nil.
  ///
  /// Mirrors Python's `Destination.get_private_key()`.
  public func getPrivateKey() -> Data? {
    switch kind {
    case .group:
      return groupKeyBytes
    case .single:
      return identity?.privateKeyBytes
    default:
      return nil
    }
  }

  /// Load private key material into this destination.
  ///
  /// For GROUP destinations, loads a 32-byte symmetric key (same as `loadGroupKey(_:)`).
  /// For SINGLE destinations, loads Ed25519+X25519 private key bytes into the identity.
  ///
  /// Mirrors Python's `Destination.load_private_key(key)`.
  @discardableResult
  public func loadPrivateKey(_ key: Data) -> Bool {
    switch kind {
    case .group:
      groupKeyBytes = key
      return true
    case .single:
      guard let id = identity else { return false }
      return id.loadPrivateKey(key) != nil
    default:
      return false
    }
  }

  /// Load a public key into this destination.
  ///
  /// In Python, `Destination.load_public_key(key)` always raises `TypeError`:
  /// SINGLE destinations hold keys through an `Identity` instance, and PLAIN
  /// destinations hold no keys at all. For GROUP destinations it behaves the same
  /// as `loadGroupKey(_:)` (the symmetric key is the "public" key for Token).
  ///
  /// Swift mapping:
  ///   - `.single` / `.plain` / `.link` → returns `false` (no-op)
  ///   - `.group`                        → loads key bytes and returns `true`
  ///
  /// Mirrors Python's `Destination.load_public_key(key)`.
  @discardableResult
  public func loadPublicKey(_ key: Data) -> Bool {
    guard kind == .group else { return false }
    groupKeyBytes = key
    return true
  }

  /// Generate a new random symmetric key for this GROUP destination.
  ///
  /// Mirrors Python's `Destination.create_keys()`.
  /// Returns true on success, false if called on a non-GROUP destination.
  @discardableResult
  public func createKeys() -> Bool {
    guard kind == .group else { return false }
    groupKeyBytes = Token.generateKey()
    return true
  }

  /// Load a symmetric key into this GROUP destination.
  ///
  /// Mirrors Python's `Destination.load_private_key(key)` for GROUP type.
  public func loadGroupKey(_ key: Data) {
    guard kind == .group else { return }
    groupKeyBytes = key
  }

  // MARK: - Sign

  /// Sign a message using this destination's identity.
  ///
  /// Only works for `.single` destinations with a private key.
  /// Returns nil if the destination can't sign.
  /// Mirrors Python's `Destination.sign(message)`.
  public func sign(_ message: Data) -> Data? {
    guard kind == .single, let identity, identity.hasPrivateKey else { return nil }
    return try? identity.sign(message)
  }

  // MARK: - Encryption

  /// Errors raised by group-destination encryption.
  public enum EncryptionError: Error { case missingGroupKey }

  /// Encrypts `plaintext` for this destination.
  ///
  /// A `SINGLE` destination encrypts to the ratchet the shared instance recalls for its
  /// hash, when there is one, and records that ratchet's ID in ``latestRatchetID``
  /// (`Destination.py:606-610`).
  public func encrypt(_ plaintext: Data) throws -> Data {
    switch kind {
    case .plain:
      return plaintext
    case .group:
      // GROUP uses symmetric AES key
      guard let key = groupKeyBytes else { throw EncryptionError.missingGroupKey }
      let token = try Token(key: key)
      return try token.encrypt(plaintext)
    case .single:
      guard let identity else { throw DestinationError.missingIdentity }
      let ratchet = Reticulum.shared?.transport.currentRatchetKey(forDestination: hash)
      if let ratchet { latestRatchetID = Identity.ratchetID(forPublicKey: ratchet) }
      return try identity.encrypt(plaintext, ratchetPublicKey: ratchet)
    case .link:
      guard let identity else { throw DestinationError.missingIdentity }
      return try identity.encrypt(plaintext)
    }
  }

  /// Decrypts `ciphertext` addressed to this destination.
  public func decrypt(_ ciphertext: Data) throws -> Data {
    switch kind {
    case .plain:
      return ciphertext
    case .group:
      guard let key = groupKeyBytes else { throw EncryptionError.missingGroupKey }
      let token = try Token(key: key)
      return try token.decrypt(ciphertext)
    case .single, .link:
      guard let identity else { throw DestinationError.missingIdentity }
      let pool = ratchetsEnabled ? identity.ratchetPrivateKeyPool : []
      let result = try identity.decrypt(
        ciphertext,
        ratchetPrivateKeys: pool,
        enforceRatchets: ratchetsEnforced
      )
      latestRatchetID = result.ratchetID
      return result.plaintext
    }
  }
}
