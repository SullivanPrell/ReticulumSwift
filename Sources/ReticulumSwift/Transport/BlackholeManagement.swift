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

/// Blackhole identity management for Transport.
///
/// Mirrors Python's `Transport.blackhole_identity()`, `unblackhole_identity()`,
/// `remove_blackholed_paths()`, and the jobs-loop expiry sweep.
extension Transport {

  // MARK: - Stored state (backed by Transport properties added below)

  /// Per-identity blackhole entry.
  public struct BlackholeEntry {
    /// Identity hash of whoever issued the blackhole.
    public var source: Data?
    /// Expiry timestamp, or `nil` when the entry is permanent.
    public var until: TimeInterval?
    /// Why the identity was blackholed.
    public var reason: String?

    /// The entry dict Python stores (`Transport.py:3995`).
    var msgPackValue: MsgPack.Value {
      .map([
        (.string("source"), source.map { .bytes($0) } ?? .nil),
        (.string("until"), until.map { .double($0) } ?? .nil),
        (.string("reason"), reason.map { .string($0) } ?? .nil),
      ])
    }
  }

  /// Python's `blackholed_identities`, as `rnpath -b` reads it from the RPC or `/list`.
  func blackholeListValue() -> MsgPack.Value {
    blackholeLock.lock()
    let entries = blackholedIdentities
    blackholeLock.unlock()
    return .map(entries.map { (.bytes($0.key), $0.value.msgPackValue) })
  }

  // MARK: - Public API (mirrors Python Transport.blackhole_identity / unblackhole_identity)

  /// Add `identityHash` to the blackhole table.
  ///
  /// Returns `true` on success, `nil` if already blackholed, `false` on error.
  /// Mirrors Python's `Transport.blackhole_identity(identity_hash, until, reason)`.
  @discardableResult
  public func blackholeIdentity(
    _ identityHash: Data,
    until: TimeInterval? = nil,
    reason: String? = nil
  ) -> Bool? {
    // Insert under blackholeLock, RELEASE it, then removeBlackholedPaths()
    // (which re-acquires blackholeLock via its own check). The leaf lock is
    // non-recursive, so it must not be held across that call.
    blackholeLock.lock()
    guard !blackholedIdentities.keys.contains(identityHash) else {
      blackholeLock.unlock()
      return nil
    }
    blackholedIdentities[identityHash] = BlackholeEntry(
      source: transportIdentity?.hash,
      until: until,
      reason: reason
    )
    blackholeLock.unlock()
    saveOwnBlacklist()
    removeBlackholedPaths()
    return true
  }

  /// Remove `identityHash` from the blackhole table.
  ///
  /// Returns `true` on success, `nil` if not blackholed.
  /// Mirrors Python's `Transport.unblackhole_identity(identity_hash)`.
  @discardableResult
  public func unblackholeIdentity(_ identityHash: Data) -> Bool? {
    blackholeLock.lock()
    let removed = blackholedIdentities.removeValue(forKey: identityHash)
    blackholeLock.unlock()
    guard removed != nil else { return nil }
    saveOwnBlacklist()
    return true
  }

  /// Saves this node's own entries to ``blackholeDirectory``, if it has one.
  private func saveOwnBlacklist() {
    guard let blackholeDirectory else { return }
    do { try persistBlacklist(toDirectory: blackholeDirectory) } catch {
      Reticulum.log("Error while persisting blackhole list: \(error)", level: .error)
    }
  }

  /// Adds the entries of a list that `source` published, then saves the list.
  ///
  /// `BlackholeUpdater.update_link_established` (`Discovery.py:932-962`). An identity that's
  /// blackholed already keeps its entry.
  func mergeBlacklist(_ list: Data, from source: Data) {
    guard case .map(let entries)? = try? MsgPack.decode(list) else { return }
    var added = 0
    blackholeLock.lock()
    for case (.bytes(let hash), let value) in entries where blackholedIdentities[hash] == nil {
      let fields = value.asDictionary ?? [:]
      blackholedIdentities[hash] = BlackholeEntry(
        source: fields["source"]?.asData, until: fields["until"]?.asDouble,
        reason: fields["reason"]?.asString)
      added += 1
    }
    blackholeLock.unlock()
    guard added > 0, let blackholeDirectory else { return }
    do {
      try FileManager.default.createDirectory(
        at: blackholeDirectory, withIntermediateDirectories: true)
      try list.write(
        to: blackholeDirectory.appendingPathComponent(source.hexString), options: .atomic)
    } catch {
      Reticulum.log(
        "Error while persisting blackhole list from \(RNSUtilities.prettyhexrep(source)): \(error)",
        level: .error)
    }
  }

  /// Returns true if `identityHash` is blackholed.
  public func isBlackholed(_ identityHash: Data) -> Bool {
    blackholeLock.lock()
    defer { blackholeLock.unlock() }
    return blackholedIdentities[identityHash] != nil
  }

  /// Remove path table entries whose associated identity is blackholed, and tear down the
  /// interfaces a blackholed transport node is the remote of.
  ///
  /// Mirrors Python's `Transport.remove_blackholed_paths()` (`Transport.py:4811-4840`).
  public func removeBlackholedPaths() {
    defer {
      for iface in interfaces {
        if let remote = iface.interfaceState.tunnelSynthesis.remoteTransportID,
          isBlackholed(remote)
        {
          detachUnlessExempt(iface)
        }
      }
    }
    // Snapshot (destHash → identityHash) under `lock`, decide which are
    // blackholed under blackholeLock, then remove under `lock`. The two locks
    // are never held simultaneously.
    lock.lock()
    let candidates: [(dest: Data, identity: Data)] = paths.keys.compactMap { destHash in
      guard let identity = knownIdentities[destHash] else { return nil }
      return (destHash, identity.hash)
    }
    lock.unlock()
    blackholeLock.lock()
    let toRemove = candidates.filter { blackholedIdentities[$0.identity] != nil }.map { $0.dest }
    blackholeLock.unlock()
    guard !toRemove.isEmpty else { return }
    lock.lock()
    for h in toRemove { paths.removeValue(forKey: h) }
    lock.unlock()
  }

  /// Remove expired blackhole entries (where `until` has passed).
  ///
  /// Called from the jobs loop. Mirrors Python's expiry sweep in the scheduler.
  public func sweepExpiredBlackholes(now: TimeInterval = Date().timeIntervalSince1970) {
    blackholeLock.lock()
    defer { blackholeLock.unlock() }
    let expired = blackholedIdentities.keys.filter { hash in
      if let until = blackholedIdentities[hash]?.until { return now > until }
      return false
    }
    for h in expired { blackholedIdentities.removeValue(forKey: h) }
  }

  // MARK: - Persistence

  /// Save only own-sourced entries to `<directory>/local`.
  ///
  /// Mirrors Python's `Transport.persist_blackhole()` (`RNS/Transport.py:3550`), which
  /// writes `umsgpack.packb({identity_hash: entry})` for entries whose source is the
  /// local transport identity.
  ///
  /// The encoding is **msgpack, keyed by the raw 16-byte identity hash**, not JSON and
  /// not hex strings. These files are a shared, cross-implementation format: an instance
  /// publishes its `local` list for others to consume as a blackhole source, and
  /// `reload_blackhole` on the other side feeds whatever it finds straight into
  /// `umsgpack.unpackb`. A JSON file written here makes a Python instance raise
  /// `TypeError: 'int' object is not iterable` on startup, because `{` decodes as the
  /// msgpack positive fixint 123.
  ///
  /// A local client writes nothing: it changes the list through the shared instance
  /// (`Reticulum.py:2017-2021`), whose file this is.
  public func persistBlacklist(toDirectory directory: URL) throws {
    guard !isConnectedToSharedInstance else { return }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let ownHash = transportIdentity?.hash
    blackholeLock.lock()
    let local = blackholedIdentities.filter { $0.value.source == ownHash }
    blackholeLock.unlock()
    let pairs: [(MsgPack.Value, MsgPack.Value)] =
      local
      .sorted { $0.key.hexString < $1.key.hexString }  // deterministic file bytes
      .map { (.bytes($0.key), $0.value.msgPackValue) }
    let data = MsgPack.encode(.map(pairs))
    let localFile = directory.appendingPathComponent(
      StorageInventory.Entry.blackholeLocal.fileName)
    let tmpFile = directory.appendingPathComponent(
      StorageInventory.Entry.blackholeLocalTemp.fileName)
    try data.write(to: tmpFile, options: .atomic)
    _ = try? FileManager.default.replaceItemAt(localFile, withItemAt: tmpFile)
    // Fallback: rename if replaceItemAt fails (for example, localFile didn't exist).
    if FileManager.default.fileExists(atPath: tmpFile.path) {
      try? FileManager.default.moveItem(at: tmpFile, to: localFile)
    }
  }

  /// Load blackhole entries from a directory, matching Python's multi-source logic.
  ///
  /// - `<directory>/local`: own entries (source = transportIdentity.hash)
  /// - `<directory>/<identity-hash-hex>`: external source files; only loaded
  ///   when the source identity hash is in `allowedSources`.
  ///
  /// Entries whose `until` timestamp is in the past are skipped.
  /// Existing own-sourced entries aren't overwritten by external sources.
  ///
  /// Mirrors Python's `Transport.reload_blackhole()`.
  public func reloadBlacklist(fromDirectory directory: URL, allowedSources: [Data]) throws {
    guard FileManager.default.fileExists(atPath: directory.path) else { return }
    let now = Date().timeIntervalSince1970
    let ownHash = transportIdentity?.hash
    let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
    for filename in files {
      let fileURL = directory.appendingPathComponent(filename)
      let sourceHash: Data?
      if filename == "local" {
        sourceHash = ownHash
      } else {
        guard let decoded = Data(hex: filename),
          decoded.count == Constants.truncatedHashLength
        else { continue }
        guard allowedSources.contains(decoded) else { continue }
        sourceHash = decoded
      }
      guard let src = sourceHash else { continue }
      // Python: `source_list = umsgpack.unpackb(packed)`, a map keyed by the raw
      // 16-byte identity hash. Decoding these as JSON silently yields nothing, so a
      // Swift instance would ignore every blackhole list published by a Python one.
      guard let data = try? Data(contentsOf: fileURL),
        case .map(let entries)? = try? MsgPack.decode(data)
      else { continue }
      // File I/O is done; guard only the in-memory merge under blackholeLock.
      blackholeLock.lock()
      for (key, value) in entries {
        guard case .bytes(let hash) = key,
          hash.count == Constants.truncatedHashLength
        else { continue }
        let fields = value.asDictionary ?? [:]
        let until = fields["until"]?.asDouble
        let reason = fields["reason"]?.asString
        // Skip expired entries.
        if let until, now >= until { continue }
        // Don't overwrite an existing own-source entry with an external one.
        if let existing = blackholedIdentities[hash],
          existing.source == ownHash, src != ownHash
        {
          continue
        }
        // Python overrides the file's own "source" with the identity the file
        // came from, so a source can't attribute a blackhole to somebody else.
        blackholedIdentities[hash] = BlackholeEntry(source: src, until: until, reason: reason)
      }
      blackholeLock.unlock()
    }
    removeBlackholedPaths()
  }
}
