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

/// On-disk snapshot of Transport's path table—`storage/destination_table`.
///
/// The format is the reference's, byte for byte: `umsgpack.packb` of a list of 9-element entries
/// (`Transport.py:3390-3407` writing, `:307-360` reading). A config directory is a shared surface
/// the moment `rnsd` can be either implementation, so this file has to be one either can read.
///
/// **The shape is the reference's too, not just the encoding** (`bugs/029`, design D2). The port
/// used to inline the destination's public key and ratchet into each entry; the reference stores
/// neither, and instead carries a *reference* to an announce packet held in
/// `storage/cache/announces/`, resolving the identity through `known_destinations`
/// (`Identity.py:220`) and the ratchet through `storage/ratchets/`. Re-encoding the old shape as
/// msgpack under the reference's name would have produced a file with the right name that Python
/// still can't read—the worst of the available outcomes, because it reads as correct in a
/// directory listing.
///
/// That announce reference is also why the announce cache had to be brought to parity *first*: an
/// entry whose announce can't be loaded is discarded whole (`Transport.py:334-345`), so a correct
/// `destination_table` beside a JSON announce cache restores nothing at all.
public struct PathStore {

  /// One serialised path—the reference's 9-element entry, in its order.
  ///
  /// Field order is load-bearing: Python indexes positionally (`Transport.py:317-327`), so a
  /// field in the wrong slot is a silently wrong path rather than a parse failure.
  public struct Entry {
    /// 0—the 16-byte destination hash.
    ///
    /// Python drops any entry of a different length
    /// (`Transport.py:319`).
    public var destinationHash: Data
    /// 1—`IDX_PT_TIMESTAMP`, when the path was last heard, as unix seconds.
    public var timestamp: TimeInterval
    /// 2—`received_from`: the next hop's transport ID, inserted verbatim as the HEADER_2
    /// transport field when forwarding (`Transport.py:1158`).
    ///
    /// The reference falls back to the
    /// destination hash for an announce that arrived without one (`:1798`), and this mirrors
    /// that, so `nil` in memory and the fallback on disk stay the same value.
    public var receivedFrom: Data
    /// 3—hop count as Python counts it, `IDX_PT_HOPS` (`Transport.py:3838`).
    public var hops: UInt8
    /// 4—wall-clock expiry, unix seconds.
    public var expires: TimeInterval
    /// 5—recently heard announce random blobs, newest last.
    ///
    /// Replay protection and the
    /// path-freshness timebase both come from these, so they have to survive a restart.
    public var randomBlobs: [Data]
    /// 6—`interface.get_hash()` (`Transport.py:3388`), resolved back through
    /// ``Transport/findInterface(fromHash:)`` on load (`:326`).
    ///
    /// The hash rather than the name, because names are deliberately not unique: every
    /// connection accepted by one listening interface is `"Client on <server name>"`
    /// (`TCPInterface.py:590`), so resolving a route by name sends traffic to whichever peer
    /// registered first, whatever the announce said (`bugs/027`).
    ///
    /// Optional because a tunnel path takes its tunnel's interface hash, and the reference
    /// writes `None` there for a tunnel whose interface has gone (`Transport.py:3456-3457`).
    /// A destination-table entry always has one—the reference skips any whose interface is
    /// no longer active before serialising it (`:3374`).
    public var interfaceHash: Data?
    /// 7—the full hash of the announce packet that established this path, under which
    /// `storage/cache/announces/` holds it.
    public var announceHash: Data
    /// 8—`IDX_PT_USED`, when the path last carried traffic as unix seconds, `0` if never.
    ///
    /// RNS 1.6.0 added it; an older 8-element entry loads as used now (`Transport.py:557`).
    public var used: TimeInterval

    /// Creates a path table entry.
    public init(
      destinationHash: Data,
      timestamp: TimeInterval,
      receivedFrom: Data,
      hops: UInt8,
      expires: TimeInterval,
      randomBlobs: [Data],
      interfaceHash: Data?,
      announceHash: Data,
      used: TimeInterval = 0
    ) {
      self.used = used
      self.destinationHash = destinationHash
      self.timestamp = timestamp
      self.receivedFrom = receivedFrom
      self.hops = hops
      self.expires = expires
      self.randomBlobs = randomBlobs
      self.interfaceHash = interfaceHash
      self.announceHash = announceHash
    }

    // MARK: - The shared 9-element codec

    /// The reference serialises a destination-table entry and a tunnel path with the *same*
    /// nine fields in the same order (`Transport.py:3390-3397` and `:3470-3479`), and reads
    /// them back with the same positional indexing (`:317-327` and `:379-386`).
    ///
    /// One codec, so
    /// the two files can't drift into disagreeing about a field's meaning.
    public var msgpackValue: MsgPack.Value {
      .array([
        .bytes(destinationHash),
        .double(timestamp),
        .bytes(receivedFrom),
        .uint(UInt64(hops)),
        .double(expires),
        .array(randomBlobs.map { .bytes($0) }),
        interfaceHash.map(MsgPack.Value.bytes) ?? .nil,
        .bytes(announceHash),
        used == 0 ? .uint(0) : .double(used),
      ])
    }

    /// Returns `nil` for anything that isn't the reference's 9-element entry, or the
    /// 8-element one RNS before 1.6.0 wrote.
    ///
    /// The caller
    /// skips it rather than aborting the file, as the reference's per-entry `try` does.
    public static func decode(_ value: MsgPack.Value) -> Entry? {
      guard case .array(let f) = value, f.count >= 8,
        case .bytes(let destinationHash) = f[0],
        let timestamp = f[1].asDouble,
        case .bytes(let receivedFrom) = f[2],
        let hops = f[3].asDouble,
        let expires = f[4].asDouble,
        case .array(let blobs) = f[5],
        case .bytes(let announceHash) = f[7]
      else { return nil }
      var interfaceHash: Data?
      if case .bytes(let hash) = f[6] { interfaceHash = hash }
      return Entry(
        destinationHash: destinationHash,
        timestamp: timestamp,
        receivedFrom: receivedFrom,
        hops: UInt8(clamping: Int(hops)),
        expires: expires,
        randomBlobs: blobs.compactMap(\.asData),
        interfaceHash: interfaceHash,
        announceHash: announceHash,
        used: f.count > 8 ? f[8].asDouble ?? 0 : Date().timeIntervalSince1970
      )
    }

    /// Serialise a live path entry of `transport`. `interfaceHash` is passed in rather than
    /// read off the path, because a tunnel path carries its *tunnel's* interface hash
    /// (`Transport.py:3476`), not its own.
    public init(
      _ path: Transport.PathEntry,
      of transport: Transport,
      destinationHash: Data,
      interfaceHash: Data?,
      announceHash: Data
    ) {
      self.init(
        destinationHash: destinationHash,
        timestamp: path.lastHeard.timeIntervalSince1970,
        receivedFrom: path.nextHopTransportID ?? destinationHash,
        hops: UInt8(clamping: transport.pythonHops(of: path)),
        expires: path.expires.timeIntervalSince1970,
        randomBlobs: Array(path.randomBlobs.suffix(Transport.persistRandomBlobs)),
        interfaceHash: interfaceHash,
        announceHash: announceHash,
        used: path.used?.timeIntervalSince1970 ?? 0
      )
    }

    /// Rebuild the in-memory path for `transport`, with the interface already resolved by the
    /// caller—the destination table drops an entry whose interface is gone
    /// (`Transport.py:334`) while a tunnel path keeps it (`:398`), so who may be `nil` is the
    /// caller's decision.
    public func pathEntry(
      interface: (any Interface)?,
      identityHash: Data,
      in transport: Transport
    ) -> Transport.PathEntry {
      let wireHops = transport.wireHops(fromPythonHops: Int(hops), on: interface)
      var path: Transport.PathEntry
      if let interface {
        path = Transport.PathEntry(
          destinationHash: destinationHash,
          nextHopInterface: interface,
          hops: wireHops,
          lastHeard: Date(timeIntervalSince1970: timestamp),
          identityHash: identityHash,
          expires: Date(timeIntervalSince1970: expires),
          nextHopTransportID: receivedFrom == destinationHash ? nil : receivedFrom,
          cachedAnnounceHash: announceHash,
          randomBlobs: randomBlobs
        )
      } else {
        path = Transport.PathEntry(
          unattachedPathTo: destinationHash,
          hops: wireHops,
          lastHeard: Date(timeIntervalSince1970: timestamp),
          identityHash: identityHash,
          expires: Date(timeIntervalSince1970: expires),
          nextHopTransportID: receivedFrom == destinationHash ? nil : receivedFrom,
          cachedAnnounceHash: announceHash,
          randomBlobs: randomBlobs
        )
      }
      path.announceEmittedAt = Transport.timebaseFromRandomBlobs(randomBlobs)
      path.used = used == 0 ? nil : Date(timeIntervalSince1970: used)
      return path
    }
  }

  /// The stored path table entries.
  public var entries: [Entry]

  /// Creates a store holding `entries`.
  public init(entries: [Entry] = []) { self.entries = entries }

  // MARK: - Snapshot

  /// Captures the routing table of `transport`.
  public static func snapshot(of transport: Transport) -> PathStore {
    // Copy the routing table under Transport's lock, then build entries from the local
    // snapshot (the table is mutated on inbound/jobs threads).
    transport.lock.lock()
    let paths = transport.paths
    transport.lock.unlock()
    let liveInterfaceHashes = transport.interfaceHashes()

    var entries: [Entry] = []
    for (destHash, path) in paths {
      // Only persist an entry whose interface is still active, matching
      // `Transport.py:3374`. A path whose interface is gone can't be resolved back on
      // load, and writing it down would leave a route pointing at nothing.
      guard let interface = path.nextHopInterface,
        liveInterfaceHashes.contains(interface.hash)
      else {
        Reticulum.log(
          "Skipping persist for path table entry "
            + "\(destHash.hexString), interface "
            + "\(path.nextHopInterfaceName) no longer active", level: .debug)
        continue
      }
      // An entry with no announce reference is unrestorable by definition—the reference
      // discards exactly this case on load (`Transport.py:334`)—so it isn't written.
      guard let announceHash = path.cachedAnnounceHash else {
        Reticulum.log(
          "Skipping persist for path table entry "
            + "\(destHash.hexString), no cached announce", level: .debug)
        continue
      }
      entries.append(
        Entry(
          path,
          of: transport,
          destinationHash: destHash,
          interfaceHash: interface.hash,
          announceHash: announceHash))
    }
    return PathStore(entries: entries)
  }

  // MARK: - Restore

  /// Load the announce an entry names, as `Transport.py:334-343` does.
  ///
  /// Returns `nil` when the cache holds no packet for that hash or it won't unpack; the
  /// caller then drops the entry whole rather than installing a path with a synthesised
  /// announce. The returned packet has its hop count **incremented by one**, because reading a
  /// packet from cache is equivalent to receiving it again over an interface and it's cached
  /// with its non-increased hop count (`Transport.py:337-339`, and the comment at `:2640-2644`).
  /// The hop count isn't part of a packet's hashable part, so the increment doesn't move the
  /// announce hash.
  public static func restoredAnnounce(for entry: Entry, from transport: Transport) -> Packet? {
    guard
      var announce = (try? transport.getCachedAnnounce(hash: entry.announceHash))
        ?? nil
    else { return nil }
    announce.hops &+= 1
    return announce
  }

  /// Install every entry that can be installed *now*, and hold the rest.
  ///
  /// The reference resolves each entry's interface once, at `Transport.start()`, by which time
  /// every configured interface exists (`Reticulum.py:340` precedes `:346`). This port
  /// synthesises the daemon's interfaces *after* `Reticulum.start()`, so a single-shot resolve
  /// dropped every entry, every time (`bugs/041`). `apply(to:)` therefore parks what it can't
  /// resolve on the transport, and ``Transport/register(interface:)`` retries it as interfaces
  /// arrive; `Transport.sweepPendingRestores` gives up on the remainder after a bounded window,
  /// which is the reference's outcome for an interface that isn't there.
  public func apply(to transport: Transport) {
    let installed = install(into: transport)
    let pending = entries.filter { !installed.contains($0.destinationHash) }
    guard !pending.isEmpty else { return }
    transport.lock.lock()
    transport.pendingPathRestores = pending
    transport.pendingRestoresReadAt = Date()
    transport.lock.unlock()
  }

  /// The single-shot half: returns the destination hashes actually installed.
  @discardableResult
  func install(into transport: Transport) -> Set<Data> {
    var installed: Set<Data> = []
    for entry in entries {
      // `len(destination_hash) == RNS.Reticulum.TRUNCATED_HASHLENGTH//8` (Transport.py:319).
      // Resolved-and-rejected rather than pending: a malformed hash never becomes valid.
      guard entry.destinationHash.count == Constants.truncatedHashLength else {
        installed.insert(entry.destinationHash)
        continue
      }
      // `if path_identity and path_identity.hash in Transport.blackholed_identities`
      // (`Transport.py:583-586`). Final, like a malformed hash.
      if let identityHash = transport.recall(identity: entry.destinationHash)?.hash,
        transport.isBlackholed(identityHash)
      {
        installed.insert(entry.destinationHash)
        continue
      }

      // Resolve the stored interface hash back to a live interface, and drop the entry if
      // nothing answers—the reference gates the restore on `receiving_interface != None`
      // (`Transport.py:326,334`). A route that can't name the interface it goes through is
      // not a route; falling back to a name is `bugs/027`. Interface identity is derived
      // from `displayName`, so a daemon upgrading across a release that changes any display
      // name drops those paths and relearns them from announces.
      guard let interfaceHash = entry.interfaceHash,
        let interface = transport.findInterface(fromHash: interfaceHash)
      else {
        // Deliberately *not* marked installed: this is the one failure the entry can
        // recover from, when the interface registers a moment later. Everything else
        // here is final.
        continue
      }
      // `announce_packet != None` (`Transport.py:334`). An entry whose announce is missing
      // is dropped, not half-restored.
      //
      // The packet itself is the gate and nothing more, which is also true of the
      // reference: it unpacks the announce, increments its hops, stores only
      // `announce_packet.packet_hash`—a value the increment can't change, since hops is
      // excluded from a packet's hashable part (`Packet.py:348-353`)—and drops the
      // object. So the increment at `Transport.py:337-339` has no consumer *there* either.
      // Ported anyway, because a restored announce that under-reports its hops would be
      // wrong the moment anything does read it, and asserted at this seam rather than
      // through a path entry that can't show it.
      guard let announce = PathStore.restoredAnnounce(for: entry, from: transport) else {
        Reticulum.log(
          "Could not reconstruct path table entry from storage for "
            + "\(entry.destinationHash.hexString): the announce packet could "
            + "not be loaded from cache", level: .debug)
        installed.insert(entry.destinationHash)
        continue
      }

      // `name_hash = announce_packet.data[KEYSIZE//8:KEYSIZE//8+NAME_HASH_LENGTH//8]`, then
      // the type filters (`Transport.py:595-599`).
      let nameStart = announce.data.startIndex + Constants.keySize
      if announce.data.count >= Constants.keySize + Constants.nameHashLength,
        !transport.restoresDestinationType(
          Data(announce.data[nameStart..<nameStart + Constants.nameHashLength]))
      {
        installed.insert(entry.destinationHash)
        continue
      }

      // The identity comes from `known_destinations`, exactly as `Identity.recall` does
      // there—which is why `Reticulum.start` loads that file before this one, mirroring
      // `Reticulum.py:344` preceding `:346`. An entry for a destination with no known key
      // still routes; it just can't be displayed with an identity hash, same as Python.
      let identityHash = transport.recall(identity: entry.destinationHash)?.hash ?? Data()
      let path = entry.pathEntry(interface: interface, identityHash: identityHash, in: transport)

      // Skip entries that are already expired. Counted as installed so they aren't held
      // pending: an expired path doesn't become restorable when its interface appears.
      guard !path.isExpired else {
        installed.insert(entry.destinationHash)
        continue
      }
      transport.restore(path: path, forDestination: entry.destinationHash)
      installed.insert(entry.destinationHash)
    }
    return installed
  }

  // MARK: - Codec

  /// `umsgpack.packb(serialised_destinations)`—`Transport.py:3407`.
  public func encoded() -> Data {
    MsgPack.encode(.array(entries.map(\.msgpackValue)))
  }

  /// `umsgpack.unpackb(file.read())`—`Transport.py:313`.
  ///
  /// A file that doesn't decode throws, so the caller starts with an empty table and logs it,
  /// as the reference does at `:357-359`. Individual entries that don't have the reference's
  /// arity are skipped rather than aborting the load.
  public static func decode(_ data: Data) throws -> PathStore {
    guard case .array(let serialised) = try MsgPack.decode(data) else {
      throw MsgPack.Error.typeMismatch
    }
    return PathStore(entries: serialised.compactMap(Entry.decode))
  }

  // MARK: - File I/O

  /// Writes the store to `url`.
  public func write(to url: URL) throws {
    try encoded().write(to: url, options: .atomic)
  }

  /// Reads a store from `url`.
  public static func read(from url: URL) throws -> PathStore {
    try decode(Data(contentsOf: url))
  }
}

// MARK: - Hex helpers

extension Data {
  /// The bytes as lowercase hexadecimal, two characters per byte.
  public var hexString: String {
    // A digit table: `String(format:)` per byte is about 50 times slower.
    let digits = Array("0123456789abcdef".utf8)
    var hex: [UInt8] = []
    hex.reserveCapacity(count * 2)
    for byte in self {
      hex.append(digits[Int(byte >> 4)])
      hex.append(digits[Int(byte & 0x0F)])
    }
    return String(decoding: hex, as: UTF8.self)
  }

  /// Creates a value from a hexadecimal string, or `nil` if the length is odd or a character
  /// is not a hexadecimal digit.
  ///
  /// - Parameter hex: An even number of hexadecimal digits, in either case.
  public init?(hex: String) {
    guard hex.count.isMultiple(of: 2) else { return nil }
    var data = Data()
    data.reserveCapacity(hex.count / 2)
    var index = hex.startIndex
    while index < hex.endIndex {
      let next = hex.index(index, offsetBy: 2)
      guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
      data.append(byte)
      index = next
    }
    self = data
  }
}
