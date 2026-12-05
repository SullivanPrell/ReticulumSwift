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

/// The single declaration of every path this implementation reads or writes inside a Reticulum
/// configuration directory.
///
/// Persisted state is an interop surface. A configuration directory becomes shared the moment
/// `rnsd` can be either implementation—which is what the RetiOS macOS daemon probe and the
/// interop suite already assume—so a file whose name or encoding differs from the reference's is
/// a compatibility defect, not a local detail.
///
/// This type exists because `bugs/029` couldn't have been found any other way. Four files
/// diverged from the reference in both name and encoding for the whole life of the port, under a
/// full unit suite and a green three-implementation interop suite, because each name was a string
/// literal at its own call site and nothing held the claim "this is the set of files this stack persists."
/// `StorageInventoryTests` compares this declaration against the sources, and the round-trip cells
/// in `tri-test` compare it against what a live Python daemon writes.
public enum StorageInventory {

  /// Whether the entry names a file or a directory.
  ///
  /// Both matter: the reference creates
  /// `storage/blackhole` with `os.makedirs` (`Reticulum.py:324`), so getting the kind wrong is
  /// as incompatible as getting the name wrong.
  public enum Kind: Sendable {
    case file
    case directory
  }

  /// Why a name is correct.
  ///
  /// Typed rather than a free-text note, so a test can ask which entries the reference backs
  /// and which belong to this port. `bugs/029`'s conclusion is that the one indefensible position is a
  /// divergence nobody wrote down—and a divergence recorded in prose nothing can read is
  /// barely better.
  public enum Authority: Sendable {
    /// The Python `file:line` this name and encoding mirror.
    case reference(String)
    /// A path the reference has no counterpart for, and why it exists anyway.
    case portOnly(reason: String)

    /// The reference citation, or the stated reason the path is port-only.
    public var citation: String {
      switch self {
      case .reference(let cite): return cite
      case .portOnly(let reason): return "port-only: \(reason)"
      }
    }

    /// Returns whether the path has no reference counterpart.
    public var isPortOnly: Bool {
      if case .portOnly = self { return true }
      return false
    }
  }

  /// One file or directory the stack persists.
  public struct Entry: Sendable {
    /// Path components relative to the configuration directory.
    public let components: [String]
    /// Whether the entry is a file or a directory.
    public let kind: Kind
    /// Why this name is correct: the Python `file:line` it mirrors, or an explicit statement
    /// that it's port-only and the reason.
    public let authority: Authority

    /// The path of the entry relative to the configuration directory.
    public var relativePath: String { components.joined(separator: "/") }

    /// The entry's own name—the last path component.
    ///
    /// Callers that build a URL from a parent directory they already hold need this
    /// rather than ``relativePath``; the initializer rejects an empty `components`, so
    /// the fallback is unreachable.
    public var fileName: String { components.last ?? "" }

    /// Creates an inventory entry.
    public init(_ components: [String], _ kind: Kind, authority: Authority) {
      precondition(!components.isEmpty, "a storage entry needs at least one path component")
      self.components = components
      self.kind = kind
      self.authority = authority
    }
  }

  /// Names the port used before `bugs/029` brought these files to the reference's.
  ///
  /// They're orphans: not read, not written, not deleted. A daemon upgrading past `029` leaves
  /// them on disk and starts these three structures empty, which is exactly what the reference
  /// does when it doesn't find its own files (`Identity.py:238-240`, `Transport.py:243`). They
  /// are listed here so the guard can assert they're never created again, and so the CHANGELOG
  /// and the operator have one place naming what's safe to delete.
  public static let preParityOrphans = [
    "paths.json",
    "known_destinations.json",
    "packet_hashlist",
  ]

  /// Resolve an entry against a configuration directory.
  public static func url(_ entry: Entry, in configDirectory: URL) -> URL {
    entry.components.reduce(configDirectory) { $0.appendingPathComponent($1) }
  }

  /// Resolve an entry against a storage directory.
  ///
  /// ``Reticulum/Configuration/storagePath`` is settable independently of the configuration
  /// directory—tests point it at a temporary directory, and platforms where two instances
  /// can't share a config directory rely on it—so a caller holding only the storage path
  /// can't re-derive the configuration directory from it. Traps for an entry that doesn't
  /// live under `storage/`: that's a programming error at the call site, not a runtime
  /// condition.
  public static func url(_ entry: Entry, storage storagePath: URL) -> URL {
    precondition(
      entry.components.first == Entry.storage.relativePath,
      "\(entry.relativePath) does not live under storage/; "
        + "resolve it with url(_:in:) against the config directory")
    return entry.components.dropFirst().reduce(storagePath) { $0.appendingPathComponent($1) }
  }

  /// Every distinct path component named by the inventory, for the source guard.
  public static var declaredComponents: Set<String> {
    Set(Entry.all.flatMap(\.components))
  }

}

// MARK: - The inventory

extension StorageInventory.Entry {

  // The configuration directory itself.

  /// `<configdir>/config`—the INI configuration file.
  ///
  /// Python: `Reticulum.py:245`.
  public static let config = StorageInventory.Entry(
    ["config"], .file,
    authority: .reference("Reticulum.py:245")
  )

  /// `<configdir>/storage`.
  ///
  /// Python: `Reticulum.py:246`.
  public static let storage = StorageInventory.Entry(
    ["storage"], .directory,
    authority: .reference("Reticulum.py:246")
  )

  /// `<configdir>/interfaces`—external interface modules.
  ///
  /// Python: `Reticulum.py:252`.
  public static let interfaceModules = StorageInventory.Entry(
    ["interfaces"], .directory,
    authority: .reference("Reticulum.py:252")
  )

  // Identity material.

  /// `storage/identity`—this node's primary identity.
  ///
  /// Python: `Identity.to_file` /
  /// `Reticulum.py` identity handling.
  public static let identity = StorageInventory.Entry(
    ["storage", "identity"], .file,
    authority: .reference("Identity.py:to_file / from_file")
  )

  /// `storage/transport_identity`—the transport identity, loaded at `Transport.start` and
  /// created if absent.
  ///
  /// Python: `Transport.py:223-231`.
  public static let transportIdentity = StorageInventory.Entry(
    ["storage", "transport_identity"], .file,
    authority: .reference("Transport.py:223-231")
  )

  /// `storage/ratchets`—per-destination ratchet files.
  ///
  /// Python: `Identity.py:293,426,453,487`.
  public static let ratchets = StorageInventory.Entry(
    ["storage", "ratchets"], .directory,
    authority: .reference("Identity.py:293,426,453,487")
  )

  /// `storage/identity.ratchets`—this node's *own* ratchet privates.
  ///
  /// Port-only, and the audit (task 3.1) confirmed it's a divergence RNS can't have: the
  /// reference has no location for this at all. `storage/ratchets/` holds ratchets *learned
  /// from peers*, keyed by their destination hash; a destination's own ratchets are written
  /// wherever the application says, through `Destination.enable_ratchets(path)`
  /// (`Destination.py:207-221,477`)—LXMF, for instance, puts them at
  /// `<lxmf-storage>/ratchets/<desthash>.ratchets`. ReticulumSwift keeps the stack usable
  /// without an application choosing a path, so it picks one.
  ///
  /// Harmless for interop in both directions: no Python code reads this name, so a Python
  /// daemon on the same directory ignores it rather than mis-parsing or deleting it. The cost
  /// of a switch is that the node's own ratchet history doesn't carry over, and peers relearn
  /// the current one from the next announce.
  ///
  /// The *format* also differs from the reference's own-ratchet format
  /// (`umsgpack.packb(self.ratchets)`, a list of raw privates newest-first)—but since the
  /// path belongs to this port alone, nothing on the other side ever reads it.
  public static let identityRatchets = StorageInventory.Entry(
    ["storage", "identity.ratchets"], .file,
    authority: .portOnly(
      reason: "the local identity's own ratchets; the reference has no "
        + "config-directory location for these — see Destination.enable_ratchets")
  )

  // Routing state. These four are `bugs/029`: the reference's names and encodings.

  /// `storage/known_destinations`—umsgpack dict, hash → 5-element list.
  ///
  /// Python: `Identity.py:198` (write), `:220` (read).
  public static let knownDestinations = StorageInventory.Entry(
    ["storage", "known_destinations"], .file,
    authority: .reference("Identity.py:198,220")
  )

  /// `storage/known_destinations.db`—RNS 1.6.0's SQLite store of known destinations and
  /// their ratchets, which replaces the file above and the `ratchets` directory.
  ///
  /// Python: `Identity.py:261,278`.
  public static let knownDestinationsDatabase = StorageInventory.Entry(
    ["storage", "known_destinations.db"], .file,
    authority: .reference("Identity.py:261,278")
  )

  /// `storage/known_destinations.db-wal` and `-shm`, SQLite's write-ahead log and its index,
  /// present while the database is open in WAL mode.
  ///
  /// Python: `Storage.py:238`.
  public static let knownDestinationsDatabaseWAL = StorageInventory.Entry(
    ["storage", "known_destinations.db-wal"], .file,
    authority: .reference("Storage.py:238")
  )

  /// See ``knownDestinationsDatabaseWAL``.
  ///
  /// Python: `Storage.py:238`.
  public static let knownDestinationsDatabaseSHM = StorageInventory.Entry(
    ["storage", "known_destinations.db-shm"], .file,
    authority: .reference("Storage.py:238")
  )

  /// `storage/known_destinations.imported`—the legacy file, renamed once the database has
  /// imported it.
  ///
  /// Python: `Identity.py:290`.
  public static let knownDestinationsImported = StorageInventory.Entry(
    ["storage", "known_destinations.imported"], .file,
    authority: .reference("Identity.py:290")
  )

  /// `storage/destination_table`—umsgpack list of 8-element entries.
  ///
  /// Python: `Transport.py:3405-3408` (write), `:307-360` (read).
  public static let destinationTable = StorageInventory.Entry(
    ["storage", "destination_table"], .file,
    authority: .reference("Transport.py:3405-3408,307-360")
  )

  /// `storage/tunnels`—umsgpack list of 4-element entries.
  ///
  /// Python: `Transport.py:3490-3493` (write), `:368-405` (read).
  public static let tunnels = StorageInventory.Entry(
    ["storage", "tunnels"], .file,
    authority: .reference("Transport.py:3490-3493,368-405")
  )

  /// `storage/packet_hashlist.raw`—raw concatenated 32-byte hashes.
  ///
  /// Python: `Transport.py:3314-3316` (write), `:242-251` (read).
  public static let packetHashlist = StorageInventory.Entry(
    ["storage", "packet_hashlist.raw"], .file,
    authority: .reference("Transport.py:3314-3316,242-251")
  )

  /// `storage/announce_rate_table`—the `RNSART` columnar rate table.
  ///
  /// Python: `Transport.py:4701-4706` (write), `:466-473` (read), RNS 1.6.1.
  public static let announceRateTable = StorageInventory.Entry(
    ["storage", "announce_rate_table"], .file,
    authority: .reference("Transport.py:4701-4706,466-473")
  )

  // Caches.

  /// `storage/cache`.
  ///
  /// Python: `Reticulum.py:247`.
  public static let cache = StorageInventory.Entry(
    ["storage", "cache"], .directory,
    authority: .reference("Reticulum.py:247")
  )

  /// `storage/cache/announces`—one file per cached announce, keyed by full packet hash in
  /// lowercase hex, holding umsgpack `[raw, interface_name]`.
  ///
  /// Python: `Transport.py:2646-2657` (write), `:2663-2690` (read).
  ///
  /// Path-table restore depends on this: the reference discards any `destination_table` entry
  /// whose announce can't be loaded (`Transport.py:334-345`).
  public static let announceCache = StorageInventory.Entry(
    ["storage", "cache", "announces"], .directory,
    authority: .reference("Transport.py:2646-2657,2663-2690")
  )

  /// `storage/resources`—in-progress resource transfers.
  ///
  /// Python: `Reticulum.py:248`.
  public static let resources = StorageInventory.Entry(
    ["storage", "resources"], .directory,
    authority: .reference("Reticulum.py:248")
  )

  /// `storage/identities`—`Reticulum.identitypath`, the identity store the utilities
  /// (`rncp`, `rnx`) keep their keys in.
  public static let identities = StorageInventory.Entry(
    ["storage", "identities"], .directory,
    authority: .reference("Reticulum.py:249,320")
  )

  /// `storage/blackhole`—a *directory* in the reference, created with `os.makedirs`.
  ///
  /// Python: `Reticulum.py:250,324`.
  public static let blackhole = StorageInventory.Entry(
    ["storage", "blackhole"], .directory,
    authority: .reference("Reticulum.py:250,324")
  )

  /// `storage/blackhole/local`—this node's own blackhole entries, umsgpack.
  ///
  /// The rest of the
  /// directory is one file per remote source, named by its identity hash (`Discovery.py:794`,
  /// read at `Transport.py:3579-3589`).
  public static let blackholeLocal = StorageInventory.Entry(
    ["storage", "blackhole", "local"], .file,
    authority: .reference("Transport.py:3652-3657")
  )

  /// `storage/blackhole/local.tmp`—the write-then-rename temporary for the preceding entry.
  ///
  /// The
  /// reference's own name: `tmppath = f"{localpath}.tmp"`.
  public static let blackholeLocalTemp = StorageInventory.Entry(
    ["storage", "blackhole", "local.tmp"], .file,
    authority: .reference("Transport.py:3654-3657")
  )

  // Interface discovery.

  /// `storage/discovery`—the parent of the discovered-interface store below.
  ///
  /// Declared port-only pending audit while §1 was in flight; the audit (task 3.4) settled it
  /// the other way. `InterfaceDiscovery.__init__` composes
  /// `os.path.join(storagepath, "discovery", "interfaces")` and `makedirs` it, so the reference
  /// creates both levels.
  public static let discovery = StorageInventory.Entry(
    ["storage", "discovery"], .directory,
    authority: .reference("Discovery.py:451-452")
  )

  /// `storage/discovery/interfaces`—one msgpack record per discovered interface, named by
  /// `hexrep(discovery_hash, delimit=False)`, holding the announce's `info` dict plus
  /// `discovered`, `last_heard` and `heard_count`.
  ///
  /// Python: `Discovery.py:451-452` (path), `:510-560` (write), `:463-467` (read).
  public static let discoveredInterfaces = StorageInventory.Entry(
    ["storage", "discovery", "interfaces"], .directory,
    authority: .reference("Discovery.py:451-452,510-560")
  )

  /// `storage/i2p`—the I2P interface's own state.
  ///
  /// The reference composes
  /// `rns_storagepath + "/i2p"` and creates it on interface construction
  /// (`I2PInterface.py:90-91`); the port hands it to the embedded i2pd daemon as its data
  /// directory when a config block constructs the interface (`bugs/031`).
  public static let i2p = StorageInventory.Entry(
    ["storage", "i2p"], .directory,
    authority: .reference("I2PInterface.py:90-91")
  )

  /// `storage/stamps`—this node's own destination stamps, one `<hash>.dstamp` each.
  ///
  /// Python: `Stamps.py:872-886` (RNS 1.6.0).
  public static let stamps = StorageInventory.Entry(
    ["storage", "stamps"], .directory,
    authority: .reference("Stamps.py:872-886")
  )

  /// Every entry in the inventory, in the order a fresh storage tree is laid out.
  public static let all: [StorageInventory.Entry] = [
    config, storage, interfaceModules,
    identity, transportIdentity, ratchets, identityRatchets,
    knownDestinations, knownDestinationsDatabase, knownDestinationsDatabaseWAL,
    knownDestinationsDatabaseSHM, knownDestinationsImported,
    destinationTable, tunnels, packetHashlist, announceRateTable,
    cache, announceCache, resources, identities,
    blackhole, blackholeLocal, blackholeLocalTemp, i2p,
    discovery, discoveredInterfaces, stamps,
  ]
}
