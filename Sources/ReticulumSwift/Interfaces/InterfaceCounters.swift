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
import Synchronization

/// Thread-safe cumulative traffic counters for an `Interface`.
///
/// ## Why this exists
///
/// Every interface reports four running totals—`rxBytes`, `txBytes`,
/// `rxPackets`, `txPackets` (Python's `Interface.rxb`/`txb`/`rxp`/`txp`). They
/// are written from whichever queue that interface's I/O happens to run on:
/// CoreBluetooth's dispatch queue for `BLEMeshInterface`, an `NWConnection`
/// queue for the TCP/UDP family, a serial read thread for `SerialInterface`.
/// They're *read* from somewhere else entirely—the app polls them on the
/// main thread to draw the interface list, and `rnstatus`-style reporting reads
/// them from the caller's thread.
///
/// `Int` isn't atomic in Swift, and `counter += 1` is a load-modify-store. Two
/// queues incrementing concurrently silently drop updates, and a reader racing
/// a writer can observe a torn value. That's undefined behaviour under the
/// Swift memory model—not merely an inaccurate statistic—and it's exactly
/// what the Thread Sanitizer flags on these properties.
///
/// Rather than bolt a lock onto each of the fourteen interfaces independently
/// (and leave the next interface to rediscover the problem), the counters live
/// here once. Interfaces hold one instance and expose the four values as
/// computed properties, so the `Interface` protocol is unchanged and the
/// reported numbers are identical.
///
/// ## Cost
///
/// One uncontended `Mutex` acquisition per packet, far below the cost of the framing and
/// crypto already on the same path.
/// A `Bool` that's safe to read and write from different threads.
///
/// Exists for `Interface.isOnline`, which every interface flips from its own
/// I/O queue (an `NWConnection` state handler, a CoreBluetooth callback, a
/// serial reader) while callers read it from elsewhere—`Transport` consults
/// it before routing, and apps read it for every row of an interface list.
/// A racing `Bool` is undefined behaviour just as a racing `Int` is.
///
/// Interfaces keep `isOnline` as a computed property over one of these, which
/// means every existing `isOnline = ...` assignment keeps working unchanged—the
/// setter is simply guarded now.
public final class LockedFlag: Sendable {
  private let storage: Atomic<Bool>

  /// Creates a flag holding `value`.
  public init(_ value: Bool) { storage = Atomic(value) }

  /// Current value of the flag.
  public var value: Bool {
    get { storage.load(ordering: .acquiring) }
    set { storage.store(newValue, ordering: .releasing) }
  }
}

/// A stored property that's safe to read and write from different threads.
///
/// Exists for the RNode interfaces' radio state, which the KISS frame dispatcher writes as
/// replies arrive while the bring-up thread, `Transport` and apps read it. Each read and write
/// is atomic on its own, as a Python attribute is under the GIL; there's no multi-field
/// snapshot.
///
/// `Value` needn't be `Sendable`: a reference type or closure stored here must be safe to use
/// from any thread on its own.
@propertyWrapper
public final class Locked<Value>: @unchecked Sendable {
  /// Lets `Mutex` hand out a value that isn't `Sendable`.
  @usableFromInline struct Box: @unchecked Sendable {
    @usableFromInline var value: Value
    @inlinable init(_ value: Value) { self.value = value }
  }

  @usableFromInline let storage: Mutex<Box>

  /// Creates storage holding `wrappedValue`.
  public init(wrappedValue: Value) { storage = Mutex(Box(wrappedValue)) }

  /// Current value.
  @inlinable public var wrappedValue: Value {
    get { storage.withLock { $0 }.value }
    set {
      let box = Box(newValue)
      storage.withLock { $0 = box }
    }
  }

  /// The storage itself, for ``withLock(_:)``.
  public var projectedValue: Locked<Value> { self }

  /// Runs `body` with the value under the lock, for a read-modify-write that a separate get
  /// and set would split.
  @inlinable public func withLock<Result: Sendable>(_ body: (inout Value) -> Result) -> Result {
    storage.withLock { body(&$0.value) }
  }
}

/// Thread-safe traffic counters for one interface.
public final class InterfaceCounters: Sendable {

  /// A consistent view of all four counters, taken under a single lock
  /// acquisition.
  ///
  /// Reading the properties one at a time is safe but can
  /// straddle an update—a snapshot can't, so `txBytes` and `txPackets`
  /// always describe the same set of packets.
  public struct Snapshot: Sendable, Equatable {
    /// Bytes received at the time of the snapshot.
    public internal(set) var rxBytes: Int
    /// Bytes transmitted at the time of the snapshot.
    public internal(set) var txBytes: Int
    /// Packets received at the time of the snapshot.
    public internal(set) var rxPackets: Int
    /// Packets transmitted at the time of the snapshot.
    public internal(set) var txPackets: Int
  }

  private let totals = Mutex(Snapshot(rxBytes: 0, txBytes: 0, rxPackets: 0, txPackets: 0))

  /// Creates counters starting at zero.
  public init() {}

  // MARK: - Reading

  /// Total bytes received.
  public var rxBytes: Int { totals.withLock { $0.rxBytes } }

  /// Total bytes transmitted.
  public var txBytes: Int { totals.withLock { $0.txBytes } }

  /// Total packets received.
  public var rxPackets: Int { totals.withLock { $0.rxPackets } }

  /// Total packets transmitted.
  public var txPackets: Int { totals.withLock { $0.txPackets } }

  /// Returns all four counters read together.
  public func snapshot() -> Snapshot { totals.withLock { $0 } }

  // MARK: - Writing

  /// Records inbound traffic. `packets` defaults to 1—pass 0 when adding
  /// bytes that don't correspond to a whole packet (for example, counting raw
  /// stream bytes on an interface that tallies packets elsewhere).
  public func addRx(bytes: Int, packets: Int = 1) {
    totals.withLock {
      $0.rxBytes += bytes
      $0.rxPackets += packets
    }
  }

  /// Records outbound traffic.
  ///
  /// See `addRx(bytes:packets:)`.
  public func addTx(bytes: Int, packets: Int = 1) {
    totals.withLock {
      $0.txBytes += bytes
      $0.txPackets += packets
    }
  }

  /// Resets every counter to zero.
  public func reset() {
    totals.withLock { $0 = Snapshot(rxBytes: 0, txBytes: 0, rxPackets: 0, txPackets: 0) }
  }
}
