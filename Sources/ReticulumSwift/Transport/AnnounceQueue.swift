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

/// Per-interface announce queue.
///
/// Buffers forwarded announces when the
/// interface's bitrate cap would be exceeded. `Transport` drains it when the window opens.
///
/// Mirrors Python's per-interface `announce_queue` + `announce_cap` /
/// `announce_allowed_at` attributes attached to Interface objects in
/// `Transport.outbound`.
final class AnnounceQueue: @unchecked Sendable {

  struct Entry {
    var destinationHash: Data
    var raw: Packet
    var hops: UInt8
    var emitted: TimeInterval  // timestamp from announce body
    var enqueuedAt: TimeInterval
  }

  /// Per-interface backlog cap.
  ///
  /// A low cap drops forwarded announces on a busy network, and their destinations stay
  /// unreachable. Python: `Reticulum.MAX_QUEUED_ANNOUNCES`.
  static let maxQueued: Int = Reticulum.maxQueuedAnnounces
  /// Maximum lifetime for a queued announce in seconds.
  ///
  /// Mirrors Python's `Reticulum.QUEUED_ANNOUNCE_LIFE`.
  static let maxQueuedLifetime: TimeInterval = Reticulum.queuedAnnounceLife
  /// Fraction of interface bandwidth the announce queue may consume.
  ///
  /// Derived from `Reticulum.announceCap / 100.0`.
  /// Python: `announce_cap = Reticulum.ANNOUNCE_CAP / 100.0`  → 0.02 (2%).
  static let announceCap: Double = Double(Reticulum.announceCap) / 100.0

  private(set) var entries: [Entry] = []
  /// Destination hashes queued, for duplicate detection without scanning `entries`.
  ///
  /// Kept in sync with `entries`, which can hold `maxQueued` items.
  private var queuedDests: Set<Data> = []
  var allowedAt: TimeInterval = 0  // wall clock when next announce may go out
  /// Whether a drain is scheduled, so that the queue has one timer at a time.
  private var isDrainScheduled = false

  /// Guards `entries`, `queuedDests`, `allowedAt`, and `isDrainScheduled`.
  ///
  /// The Transport fetches a
  /// queue object (under its own `queueLock`), releases that lock, then calls
  /// `shouldTransmit`/`drain` here, so the same queue is mutated concurrently
  /// by the inbound thread and the jobs-timer thread. Self-contained leaf lock:
  /// the bodies below make no callouts, so it never nests with any other lock.
  private let lock = NSLock()

  init() {}

  /// Claims the window for a packet of `size` bytes, and closes it for that packet's share of the cap.
  ///
  /// Returns false when announces are queued or the window is closed. A forwarded path request that
  /// finds it so isn't sent (`Transport.py:3944-3957`).
  func claimWindow(size: Int, now: TimeInterval, bitrate: Int, announceCap: Double) -> Bool {
    // Zero/unknown bitrate: transmit immediately without rate limiting.
    guard bitrate > 0 else { return true }
    lock.lock()
    defer { lock.unlock() }
    guard entries.isEmpty, now >= allowedAt else { return false }
    allowedAt = now + Double(size) * 8.0 / Double(bitrate) / announceCap
    return true
  }

  /// Attempt to transmit `packet` now.
  ///
  /// If the interface is rate-limited,
  /// enqueue it and return false; otherwise update `allowedAt` and return true.
  ///
  /// Mirrors the core of Python's `Transport.outbound` announce-handling block:
  /// `allowed_at = now + tx_time/cap` (`Transport.py:1827-1830`).
  ///
  /// `announceCap` is the interface's own fraction (`Interface.announceCap`), because Python
  /// divides by `interface.announce_cap` at every rate computation (`Transport.py:1284`, `:2893`).
  @discardableResult
  func shouldTransmit(
    packet: Packet,
    now: TimeInterval,
    bitrate: Int,
    announceCap: Double,
    emitted: TimeInterval
  ) -> Bool {
    if claimWindow(
      size: packet.rawByteCount, now: now, bitrate: bitrate, announceCap: announceCap)
    {
      return true
    }

    // Rate-limited: queue if room.
    lock.lock()
    defer { lock.unlock() }
    enqueue(
      Entry(
        destinationHash: packet.destinationHash,
        raw: packet,
        hops: packet.hops,
        emitted: emitted,
        enqueuedAt: now
      ))
    return false
  }

  /// Add or replace an entry, keeping the queue bounded and deduped.
  ///
  /// Caller must hold `lock` (called only from `shouldTransmit`).
  private func enqueue(_ entry: Entry) {
    if queuedDests.contains(entry.destinationHash) {
      // Duplicate destination already queued: keep the fresher announce. Rare
      // path (only when the same destination re-queues), so the linear scan to
      // find it is acceptable.
      if let idx = entries.firstIndex(where: { $0.destinationHash == entry.destinationHash }),
        entry.emitted > entries[idx].emitted
      {
        entries[idx] = entry
      }
      return
    }
    guard entries.count < AnnounceQueue.maxQueued else { return }
    entries.append(entry)
    queuedDests.insert(entry.destinationHash)
  }

  /// Claims the queue's one timer, and returns the seconds until the window opens.
  ///
  /// Returns nil when the queue is empty or its timer is taken.
  func claimDrainTimer(now: TimeInterval) -> TimeInterval? {
    lock.lock()
    defer { lock.unlock() }
    guard !entries.isEmpty, !isDrainScheduled else { return nil }
    isDrainScheduled = true
    return max(allowedAt - now, 0)
  }

  /// Frees the timer that `claimDrainTimer(now:)` took, once it fires.
  func releaseDrainTimer() {
    lock.lock()
    isDrainScheduled = false
    lock.unlock()
  }

  /// Drain entries that are now within their transmission window.
  ///
  /// Returns packets that should be sent now, updating `allowedAt`. Drops the entries
  /// older than `maxQueuedLifetime` first (`Interface.py:464-472`).
  func drain(now: TimeInterval, bitrate: Int, announceCap: Double) -> [Packet] {
    lock.lock()
    defer { lock.unlock() }
    entries.removeAll { entry in
      guard now > entry.enqueuedAt + AnnounceQueue.maxQueuedLifetime else { return false }
      queuedDests.remove(entry.destinationHash)
      return true
    }
    guard bitrate > 0 else {
      let all = entries.map { $0.raw }
      entries.removeAll()
      queuedDests.removeAll()
      return all
    }
    // Prioritize announces with fewer hops (mirrors Python's announce prioritization:
    // "Reticulum will always prioritise propagating announces with fewer hops").
    entries.sort { $0.hops < $1.hops }

    var out: [Packet] = []
    while !entries.isEmpty && now >= allowedAt {
      let e = entries.removeFirst()
      queuedDests.remove(e.destinationHash)
      let txTime = Double(e.raw.rawByteCount) * 8.0 / Double(bitrate)
      allowedAt = now + txTime / announceCap
      out.append(e.raw)
    }
    return out
  }

  var isEmpty: Bool {
    lock.lock()
    defer { lock.unlock() }
    return entries.isEmpty
  }
  var count: Int {
    lock.lock()
    defer { lock.unlock() }
    return entries.count
  }
}
