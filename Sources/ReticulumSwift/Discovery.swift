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

/// Periodically broadcasts an Announce for an owned destination so peers
/// can discover and route to it.
///
/// Call `start()` to begin emitting announces on the given transport and `stop()` to cancel.
///
/// Not Python's `Discovery.InterfaceAnnouncer`, which announces interfaces as discoverable
/// endpoints; that's ``InterfaceAnnouncer``.
public final class DestinationAnnouncer {
  /// Destination announced on each emit.
  public let destination: Destination
  /// Seconds between announces.
  public var interval: TimeInterval
  private weak var transport: Transport?
  private var timer: DispatchSourceTimer?
  private let queue = DispatchQueue(label: "DestinationAnnouncer")

  /// Creates an announcer for a destination.
  public init(destination: Destination, interval: TimeInterval = 1800, transport: Transport? = nil)
  {
    self.destination = destination
    self.interval = interval
    self.transport = transport
  }

  /// Start emitting periodic announces.
  ///
  /// The first announce fires immediately.
  public func start(on transport: Transport? = nil) {
    if let t = transport { self.transport = t }
    guard self.transport != nil else { return }
    stop()
    let t = DispatchSource.makeTimerSource(queue: queue)
    t.schedule(deadline: .now(), repeating: interval)
    t.setEventHandler { [weak self] in self?.emit() }
    t.resume()
    timer = t
  }

  /// Stops announcing.
  public func stop() {
    timer?.cancel()
    timer = nil
  }

  /// Sends one announce now.
  public func emit() {
    guard let transport else { return }
    _ = try? transport.announce(destination: destination)
  }
}

// MARK: - BlackholeUpdater

/// Background service that periodically connects to trusted blackhole-list
/// sources and merges their lists into the local blackhole table.
///
/// Mirrors Python `RNS.Discovery.BlackholeUpdater`.
public final class BlackholeUpdater: @unchecked Sendable {

  // MARK: - Constants (mirror Python)
  /// Seconds to wait before the first update.
  public static let initialWait: TimeInterval = 20
  /// Seconds between runs of the update job.
  public static let jobInterval: TimeInterval = 60
  /// Seconds between blackhole list updates, unless `blackhole_update_interval` is set.
  public static let updateInterval: TimeInterval = 3600

  // MARK: - State
  /// Whether the updater is running.
  public private(set) var isRunning = false
  /// Incremented on every start(); a job loop exits when its captured
  /// generation no longer matches, so a stop()+start() can't leave two loops
  /// running.
  ///
  /// Guarded by `lock`.
  private var generation = 0
  @Locked private var lastUpdates: [Data: Date] = [:]
  private let lock = NSLock()
  private weak var transport: Transport?

  /// Creates an updater that fetches blackhole lists over `transport`.
  public init(transport: Transport? = nil) {
    self.transport = transport
  }

  // MARK: - Lifecycle

  /// Starts the periodic update job.
  public func start() {
    lock.lock()
    guard !isRunning else {
      lock.unlock()
      return
    }
    isRunning = true
    generation &+= 1
    let myGeneration = generation
    lock.unlock()
    // `Discovery.py:908`, so a `required_only` node still hears blackhole lists.
    if let transport {
      transport.wantsDestinationType(
        "rnstransport.info.blackhole", requester: transport.applicationIdentity.hash)
    }
    DispatchQueue.global(qos: .background).asyncAfter(deadline: .now() + Self.initialWait) {
      [weak self] in
      self?.runJob(generation: myGeneration)
    }
  }

  /// Stops the periodic update job.
  public func stop() {
    lock.lock()
    isRunning = false
    lock.unlock()
  }

  // MARK: - Job loop

  private func runJob(generation myGeneration: Int) {
    while true {
      // Read the run flag AND this loop's generation under the lock, so a
      // stop() (or a stop()+start() that spawned a newer loop) makes this
      // one exit cleanly.
      lock.lock()
      let keepRunning = isRunning && generation == myGeneration
      lock.unlock()
      guard keepRunning else { return }
      tick()
      Thread.sleep(forTimeInterval: Self.jobInterval)
    }
  }

  /// Starts a fetch from each source whose ``Reticulum/blackholeUpdateInterval()`` has passed.
  ///
  /// `Discovery.py:968-988`. Waits for each source's path, so it blocks the job's thread. A source
  /// with no path is tried again on the next pass.
  func tick() {
    guard let transport else { return }
    for source in Reticulum.blackholeSources() {
      if let last = lastUpdates[source],
        Date().timeIntervalSince(last) <= Reticulum.blackholeUpdateInterval()
      {
        continue
      }
      let nameHash = Destination.computeNameHash(
        appName: "rnstransport", aspects: ["info", "blackhole"])
      let destinationHash = Hashes.truncatedHash(nameHash + source)
      guard transport.awaitPath(to: destinationHash) else {
        Reticulum.log(
          "No path available for blackhole list update from "
            + "\(RNSUtilities.prettyhexrep(source)), retrying later", level: .verbose)
        continue
      }
      do {
        guard let identity = transport.recall(identity: destinationHash) else { continue }
        let link = try Link.initiate(
          destination: Destination(
            identity: identity, direction: .out, kind: .single, appName: "rnstransport",
            aspects: ["info", "blackhole"]),
          transport: transport)
        link.onEstablished = { [weak self] link in self?.fetchList(over: link, from: source) }
        lastUpdates[source] = Date()
      } catch {
        Reticulum.log(
          "Error while establishing link for blackhole list update from "
            + "\(RNSUtilities.prettyhexrep(source)): \(error)", level: .error)
      }
    }
  }

  // MARK: - Network fetch

  private func fetchList(over link: Link, from source: Data) {
    do {
      _ = try link.request(
        path: "/list", data: nil,
        responseCallback: { [weak transport] list, _ in
          transport?.mergeBlacklist(list, from: source)
          try? link.teardown()
        },
        failedCallback: { _, _ in try? link.teardown() })
    } catch {
      try? link.teardown()
    }
  }
}
