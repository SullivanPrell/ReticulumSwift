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

/// Windowed, receiver-driven Resource transfer protocol over a Link.
///
/// Wire-compatible with Python `RNS.Resource`:
/// - Sender: sends ADV, waits for RESOURCE_REQ, sends requested segments,
///   waits for RESOURCE_PRF proof.
/// - Receiver: receives ADV, sends RESOURCE_REQ for first window,
///   receives parts, requests more, assembles, sends proof.
/// - RESOURCE data parts aren't link-encrypted (resource pre-encrypts).
/// - RESOURCE_PRF proof is a PROOF type packet, sent without link encryption.
/// - All other resource control packets (ADV, REQ, HMU, ICL, RCL) are
///   link-encrypted like normal DATA packets.
///
/// ## Thread safety
///
/// A single non-recursive `stateLock` guards all mutable transfer state
/// (a strict LEAF in the Transport lock hierarchy). The watchdog fires on a
/// dedicated serial queue while the Link receive thread and app/API threads
/// also drive the transfer, so every field mutation happens under `stateLock`
/// using **snapshot-under-lock / act-outside**: the lock is taken only to read
/// or mutate fields, and is ALWAYS released before any `link.*` call, callback,
/// `Resource` construction, or watchdog start/stop (all of which are callouts
/// that could re-enter this object or acquire another lock). Terminal
/// transitions (`.complete`/`.failed`/`.rejected`) are one-shot check-and-set
/// under the lock via `beginTerminalLocked(_:)`, and the paired callback fires
/// exactly once, outside the lock. This mirrors the discipline already used by
/// `RequestReceipt` and never holds `stateLock` across a callout (the
/// callout-under-lock pattern that previously deadlocked `Channel`).
public final class ResourceTransfer {

  /// Lifecycle state of a resource transfer.
  public enum Status: Equatable {
    case idle
    case advertised  // Sender: ADV sent, waiting for REQ
    case transferring  // Both sides: transfer in progress
    case awaitingProof  // Sender: all parts sent, waiting for proof
    case complete
    case failed(reason: String)
    case rejected

    var isTerminal: Bool {
      switch self {
      case .complete, .failed, .rejected: return true
      default: return false
      }
    }
  }

  /// Errors raised while transferring a resource.
  public enum Error: Swift.Error {
    case linkNotActive
    case payloadEmpty
  }

  // MARK: - Protocol constants (mirrors Python Resource class)

  static let mapHashLength: Int = 4  // MAPHASH_LEN
  static let hashmapIsNotExhausted: UInt8 = 0x00
  static let hashmapIsExhausted: UInt8 = 0xFF
  /// `HASHMAP_IS_EMPTY`: the advertisement carried no hashmap (`Resource.py:142`).
  static let hashmapIsEmpty: UInt8 = 0xFE
  static let windowInitial: Int = 4  // WINDOW
  static let windowMinimum: Int = 2  // WINDOW_MIN
  static let windowMaxSlow: Int = 10  // WINDOW_MAX_SLOW
  static let windowMaxVerySlow: Int = 4  // WINDOW_MAX_VERY_SLOW
  /// Fast-window cap, which also sizes the collision-guard search window and rewinds the
  /// sender's search height after a hashmap update.
  ///
  /// Mirrors Python `Resource.WINDOW_MAX = WINDOW_MAX_FAST = 75`.
  static let windowMaxFast: Int = 75
  static let windowFlexibility: Int = 4  // WINDOW_FLEXIBILITY
  /// `FAST_RATE_THRESHOLD = WINDOW_MAX_SLOW - WINDOW - 2` (`Resource.py:79`).
  static let fastRateThreshold: Int = windowMaxSlow - windowInitial - 2
  static let verySlowRateThreshold: Int = 2  // VERY_SLOW_RATE_THRESHOLD
  /// Bytes per second (`Resource.py:89`, `:95`).
  static let rateFast: Double = (50 * 1000) / 8
  static let rateVerySlow: Double = (2 * 1000) / 8

  // Watchdog timing (`Resource.py:127-138`).
  static let partTimeoutFactorInitial: Double = 4  // PART_TIMEOUT_FACTOR
  static let partTimeoutFactorAfterRtt: Double = 2
  static let proofTimeoutFactor: Double = 3
  static let senderGraceTimeDefault: TimeInterval = 10  // SENDER_GRACE_TIME
  static let processingGrace: TimeInterval = 1
  static let retryGraceTime: TimeInterval = 0.25
  static let perRetryDelay: TimeInterval = 0.5
  static let hmuWaitFactor: Double = 3.5
  static let watchdogMaxSleep: TimeInterval = 1
  /// Maximum efficient segment size (~1 MB).
  ///
  /// Mirrors Python Resource.MAX_EFFICIENT_SIZE.
  public static let maxEfficientSize: Int = 1 * 1024 * 1024 - 1

  /// Test-only override for the segment size threshold.
  ///
  /// When non-nil, this value
  /// is used instead of `maxEfficientSize` to enable small-payload multi-segment tests.
  /// Set to nil (default) in production code.
  var testSegmentSizeOverride: Int? = nil

  /// Same override, for transfers the library constructs internally—the
  /// request and response resources built inside `Link`—which a test has no
  /// reference to.
  ///
  /// Nil in production; only ever set from tests, and only while
  /// no other transfer is running.
  static var testSegmentSizeOverrideGlobal: Int? {
    get { testSegmentSizeOverrideGlobalStorage.wrappedValue }
    set { testSegmentSizeOverrideGlobalStorage.wrappedValue = newValue }
  }
  private static let testSegmentSizeOverrideGlobalStorage = Locked<Int?>(wrappedValue: nil)

  // MARK: - Public state

  /// Link the resource is transferred over.
  public let link: Link

  /// Serializes ALL mutable transfer state.
  ///
  /// A strict LEAF lock: it's NEVER
  /// held across any `link.*` call, callback, `Resource` init, or watchdog
  /// start/stop. Non-recursive—internal code holding it must use the `_`-backed
  /// fields (`unsafeStatus`/`unsafeAdvertisement`/…) and must never call a self-locking
  /// method (`sendRequest`/`assemble`/`fail`/`cancel`/`sendSegment`) while held.
  private let stateLock = NSLock()

  private var unsafeStatus: Status = .idle
  /// Current transfer status. `stateLock` serializes reads and writes.
  ///
  /// Torn reads of this enum (its `.failed` case carries a `String`) could
  /// crash—not merely garble—so external access goes through the lock.
  public private(set) var status: Status {
    get {
      stateLock.lock()
      defer { stateLock.unlock() }
      return unsafeStatus
    }
    set {
      stateLock.lock()
      unsafeStatus = newValue
      stateLock.unlock()
    }
  }

  private var unsafeAdvertisement: ResourceAdvertisement?
  /// The resource advertisement (nil until sent/received).
  ///
  /// Lock-guarded: a torn
  /// read of this optional class reference would be an ARC use-after-free.
  public private(set) var advertisement: ResourceAdvertisement? {
    get {
      stateLock.lock()
      defer { stateLock.unlock() }
      return unsafeAdvertisement
    }
    set {
      stateLock.lock()
      unsafeAdvertisement = newValue
      stateLock.unlock()
    }
  }

  /// The sender's application flag, Python's `resource.app_flag` (`Resource.py:186`).
  public var appFlag: Bool { advertisement?.appFlag ?? false }

  /// True when this transfer is the RECEIVER of an incoming resource (set once an
  /// advertisement is received).
  ///
  /// Senders leave this false. Mirrors the inverse of
  /// Python's `Resource.initiator`: on cancel a receiver emits RESOURCE_RCL while a
  /// sender emits RESOURCE_ICL.
  private var isReceiver: Bool = false

  /// Wall-clock time when data transfer began (first REQ sent/received).
  ///
  /// Used to compute `link.expectedRate` on completion. Mirrors Python `Resource.started_transferring`.
  private var startedTransferring: Date?

  private var unsafeResourceHash: Data = Data()
  /// Full 32-byte SHA256 resource hash.
  ///
  /// Set after send() or receiveAdvertisement().
  /// Lock-guarded for safe concurrent reads from the public getter.
  public private(set) var resourceHash: Data {
    get {
      stateLock.lock()
      defer { stateLock.unlock() }
      return unsafeResourceHash
    }
    set {
      stateLock.lock()
      unsafeResourceHash = newValue
      stateLock.unlock()
    }
  }

  /// Called when the transfer completes.
  public var onComplete: (@Sendable (ResourceTransfer) -> Void)?
  /// Called with the failing status when the transfer fails.
  public var onFailed: (@Sendable (ResourceTransfer, Status) -> Void)?
  /// Receiver-side: fires with the reassembled plaintext once verified.
  public var onPayloadReceived: (@Sendable (Data, ResourceTransfer) -> Void)?

  // MARK: - Accessor properties (mirrors Python Resource getter methods)

  /// Transfer progress as a value from 0.0 to 1.0.
  ///
  /// Mirrors Python's `Resource.get_progress()`.
  public var progress: Double {
    stateLock.lock()
    defer { stateLock.unlock() }
    return progressLocked()
  }

  /// `progress` without taking the lock, for callers that already hold it.
  private func progressLocked() -> Double {
    if case .complete = unsafeStatus { return 1.0 }
    // Python's `get_progress` branches on `self.initiator`: a sender measures
    // parts *sent*, a receiver parts *received* (Resource.py:1146-1149). Using
    // the receive counter for both left every sender pinned at 0.0 until the
    // moment it completed.
    if !isReceiver {
      if mapHashes.isEmpty { return 0.0 }
      let withinSegment = Double(sentMapHashes.count) / Double(mapHashes.count)
      // Both counters are per-segment and are reset when a segment starts,
      // so this alone reports 0→1 once *per segment*—a 3-segment send
      // would hit 1.0 three times and go backwards twice. Python spreads the
      // same measurement across the whole split transfer
      // (Resource.py:1151-1167: `previously_processed_parts =
      // processed_segments * max_parts_per_segment`), so fold the segment
      // position in. Python's per-segment figure is a separate method,
      // `get_segment_progress`.
      let total = max(1, totalSegments)
      guard total > 1 else { return min(1.0, withinSegment) }
      let completed = Double(max(0, segmentIndex - 1))
      return min(1.0, (completed + withinSegment) / Double(total))
    }
    if totalParts == 0 { return 0.0 }
    return min(1.0, Double(receivedCount) / Double(totalParts))
  }

  /// Number of parts this sender has transmitted at least once.
  ///
  /// Mirrors Python `Resource.sent_parts`.
  public var sentPartCount: Int {
    stateLock.lock()
    defer { stateLock.unlock() }
    return sentMapHashes.count
  }

  /// Progress within the current segment only.
  ///
  /// Mirrors Python's `Resource.get_segment_progress()` (RNS/Resource.py:1196-1205).
  ///
  /// Swift's part accounting is already per-segment—`mapHashes`/`parts` are rebuilt for
  /// each segment—so this equals ``progress``. It exists as a distinct name
  /// because `rncp -P/--phy-rates` multiplies it by `transferSize` to derive the
  /// physical-layer rate (rncp.py:331), and because a future cross-segment `progress`
  /// must not change this one.
  public var segmentProgress: Double {
    stateLock.lock()
    defer { stateLock.unlock() }
    return progressLocked()
  }

  /// The number of bytes needed to transfer the resource (encrypted).
  ///
  /// Mirrors Python's `Resource.get_transfer_size()`.
  public var transferSize: Int { Int(advertisement?.transferSize ?? 0) }

  /// The total data size of the resource (original uncompressed).
  ///
  /// Mirrors Python's `Resource.get_data_size()`.
  public var dataSize: Int { Int(advertisement?.dataSize ?? 0) }

  /// The number of parts the resource is transferred in.
  ///
  /// Mirrors Python's `Resource.get_parts()`.
  public var partCount: Int {
    stateLock.lock()
    defer { stateLock.unlock() }
    return totalParts > 0 ? totalParts : encryptedSegments.count
  }

  /// The number of segments the resource is divided into.
  ///
  /// Mirrors Python's `Resource.get_segments()`.
  public var segmentCount: Int { Int(advertisement?.totalSegments ?? 1) }

  /// The resource hash (32-byte SHA-256).
  ///
  /// Mirrors Python's `Resource.get_hash()`.
  public var hash: Data { resourceHash }

  /// Whether the resource data is compressed.
  ///
  /// Mirrors Python's `Resource.is_compressed()`.
  public var isCompressed: Bool { advertisement?.compressed ?? false }

  /// Returns `true` if metadata was included with this resource.
  ///
  /// Mirrors Python `Resource.has_metadata()` (on ResourceAdvertisement).
  public var hasMetadata: Bool { advertisement?.hasMetadata ?? false }

  /// The link this resource is being transferred over.
  ///
  /// Mirrors Python `Resource.get_link()`.
  public var resourceLink: Link { link }

  /// Returns the fraction of the resource transferred.
  ///
  /// Python-compatible getter methods (mirrors Python `Resource.get_progress()` and so on)
  public func getProgress() -> Double { progress }
  /// Returns the fraction of the current segment transferred.
  public func getSegmentProgress() -> Double { segmentProgress }
  /// Returns the bytes sent over the wire.
  public func getTransferSize() -> Int { transferSize }
  /// Returns the uncompressed payload size in bytes.
  public func getDataSize() -> Int { dataSize }
  /// Returns the number of parts the payload is split into.
  public func getParts() -> Int { partCount }
  /// Returns the number of segments the resource is split into.
  public func getSegments() -> Int { segmentCount }
  /// Returns the hash identifying the resource.
  public func getHash() -> Data { hash }

  /// Called with (progress, resource) as each part is accepted (receiver) or a
  /// batch of parts goes out (sender).
  ///
  /// Mirrors Python's `progress_callback` (Resource.py:889-893 receiver,
  /// 1079-1081 sender).
  public var onProgress: (@Sendable (Double, ResourceTransfer) -> Void)?

  /// Fire `onProgress` with the current value.
  ///
  /// Must be called with the state
  /// lock *released*: the callback is app code and reaches back into the
  /// transfer (`progress`, `resourceHash`) and, via RequestReceipt, into the
  /// link. Python has the same constraint and swallows callback exceptions;
  /// Swift's non-throwing closure provides that for free.
  private func emitProgress() {
    guard let cb = onProgress else { return }
    cb(progress, self)
  }

  /// Set the completion callback.
  ///
  /// Mirrors Python `Resource.set_callback(callback)`.
  public func setCallback(_ callback: @escaping @Sendable (ResourceTransfer) -> Void) {
    onComplete = callback
  }

  /// Set the progress callback.
  ///
  /// Mirrors Python `Resource.progress_callback(callback)`.
  public func setProgressCallback(
    _ callback: @escaping @Sendable (Double, ResourceTransfer) -> Void
  ) {
    onProgress = callback
  }

  /// Internal hook used by Link to intercept isRequest/isResponse assemblies
  /// before calling the public callbacks.
  ///
  /// Set by Link.receive().
  var onAssembledInternal: (@Sendable (Data, ResourceTransfer) -> Void)?

  private var unsafeReceivedMetadata: Data?
  /// Set on the receiver side after successful assembly when the sender included metadata.
  ///
  /// The bytes are the raw pre-packed metadata (without the 3-byte size prefix).
  /// Lock-guarded for safe concurrent reads.
  public private(set) var receivedMetadata: Data? {
    get {
      stateLock.lock()
      defer { stateLock.unlock() }
      return unsafeReceivedMetadata
    }
    set {
      stateLock.lock()
      unsafeReceivedMetadata = newValue
      stateLock.unlock()
    }
  }

  // MARK: - Multi-segment receiver state
  // Mirrors Python's segmented resource protocol (total_segments > 1).

  /// Number of completed prior segments appended to ``storagePath``.
  private var segmentsStored: Int = 0
  private var unsafeStoragePath: URL?
  /// The file a multi-segment receive appends each completed segment to, Python's
  /// `resource.storagepath` (Resource.py:202, 725-727).
  ///
  /// Still set while the conclusion callbacks run, so a consumer can move the finished
  /// file into place as Python's rncp does (`shutil.move(resource.data.name, …)`);
  /// removed afterwards (Resource.py:759-761). Nil for a single-segment receive.
  public private(set) var storagePath: URL? {
    get {
      stateLock.lock()
      defer { stateLock.unlock() }
      return unsafeStoragePath
    }
    set {
      stateLock.lock()
      unsafeStoragePath = newValue
      stateLock.unlock()
    }
  }
  /// Original hash (same across all segments of one multi-segment transfer).
  private(set) var originalHash: Data?
  /// Metadata extracted from the first segment (if any).
  ///
  /// Preserved across segment transitions.
  private var multiSegmentMetadata: Data?

  // MARK: - Sender state

  private var encryptedSegments: [Data] = []
  private var mapHashes: [Data] = []
  private var randomHash: Data = Data()
  private var expectedProof: Data = Data()
  /// Set of map-hashes for segments that have been sent at least once.
  private var sentMapHashes: Set<Data> = []
  /// Lower bound of the sender's part-search window, advanced as the receiver pulls
  /// later hashmap segments.
  ///
  /// Mirrors Python `Resource.receiver_min_consecutive_height`.
  private var receiverMinConsecutiveHeight: Int = 0

  /// Where a multi-segment transfer reads each segment's data from.
  enum SegmentSource {
    case none
    case memory(Data)
    case file(FileHandle)
  }

  // Multi-segment sender state.
  private var segmentSource: SegmentSource = .none
  /// Data length of each segment, ahead of any metadata block.
  private var segmentLengths: [Int] = []
  /// Index into ``segmentLengths`` of the next segment to read.
  private var segmentCursor: Int = 0
  /// Byte offset into the source that the next segment starts at.
  private var segmentOffset: Int = 0
  /// Size of the whole resource's data, which every segment advertises.
  private var segmentTotalDataSize: Int = 0
  /// Size of the metadata block segment 1 carried, repeated to later segments.
  private var segmentMetadataBlockSize: Int = 0
  private var segmentIndex: Int = 1
  private var totalSegments: Int = 1
  private var overallOriginalHash: Data = Data()
  private var segmentRequestID: Data?
  private var segmentIsRequest: Bool = false
  private var segmentIsResponse: Bool = false
  private var segmentAppFlag: Bool = false
  private var segmentMetadata: Data?
  private var segmentAutoCompress: Resource.AutoCompress = .enabled

  // MARK: - Receiver state

  private var parts: [Data?] = []
  private var hashmap: [Data?] = []
  private var consecutiveCompletedHeight: Int = -1
  private(set) var window: Int = windowInitial
  private(set) var windowMax: Int = windowMaxSlow
  private(set) var windowMin: Int = windowMinimum
  private var outstandingParts: Int = 0
  private var waitingForHMU: Bool = false
  private var receivedCount: Int = 0
  private var totalParts: Int = 0
  /// The receiver's part size, Python `self.sdu` (`Resource.py:345`).
  private var sdu: Int = 0

  // Rate measurement (`Resource.py:356-366`).
  private var reqSent: Date?
  private var reqSentBytes: Int = 0
  private var reqResp: Date?
  private var rttRxdBytes: Int = 0
  private var rttRxdBytesAtPartReq: Int = 0
  private(set) var reqRespRttRate: Double = 0
  private(set) var reqDataRttRate: Double = 0
  /// Expected in-flight rate, bits per second (`update_eifr`, `Resource.py:566-575`).
  private(set) var eifr: Double?
  private var previousEifr: Double?
  private(set) var fastRateRounds: Int = 0
  private(set) var verySlowRateRounds: Int = 0

  // MARK: - Watchdog

  /// Maximum retries before failing (sender: awaiting proof; receiver: awaiting parts).
  public var maxRetries: Int = 16
  /// Maximum ADV retransmissions (sender: awaiting first REQ).
  public var maxAdvRetries: Int = 4
  /// Slack a sender allows on top of its RTT-scaled waits, Python `sender_grace_time`
  /// (`Resource.py:353`).
  public var senderGraceTime: TimeInterval = senderGraceTimeDefault

  /// The time source for every timestamp the transfer and its watchdog compare.
  var clock: @Sendable () -> Date = Date.init

  private(set) var retriesLeft: Int = 16
  private(set) var lastActivity: Date = Date()
  /// The sender's wait for a first request, `link.rtt * traffic_timeout_factor`
  /// (`Resource.py:386-387`).
  private(set) var timeout: TimeInterval = 0
  private(set) var timeoutFactor: Double = Link.trafficTimeoutFactor
  private(set) var partTimeoutFactor: Double = partTimeoutFactorInitial
  /// The transfer's own round-trip time.
  ///
  /// Sender: time from advertisement to first request (`Resource.py:1011-1013`).
  /// Receiver: the link's RTT, then smoothed per round (`Resource.py:856-863`).
  private(set) var rtt: TimeInterval?
  private var advSent: Date = Date()
  private var lastPartSent: Date = Date()
  private(set) var watchdogTimer: DispatchSourceTimer?
  private var firstSegmentTimeout: TimeInterval?
  private static let watchdogQueue = DispatchQueue(label: "ResourceTransfer.watchdog")

  // MARK: - Init

  /// Creates a transfer bound to `link`.
  public init(link: Link) {
    self.link = link
  }

  // MARK: - Watchdog

  /// Runs `watchdogStep()` and sleeps what it returns, capped at `WATCHDOG_MAX_SLEEP`, as
  /// Python's watchdog thread loops (`Resource.py:581-687`).
  private func startWatchdog() {
    stopWatchdog()
    let t = DispatchSource.makeTimerSource(queue: ResourceTransfer.watchdogQueue)
    t.setEventHandler { [weak self, weak t] in
      guard let self, let t else { return }
      guard let sleep = self.watchdogStep() else {
        self.stopWatchdog(only: t)
        return
      }
      // Python sleeps 0.001 after acting so the next pass reads the new deadlines.
      t.schedule(deadline: .now() + min(max(sleep, 0.001), ResourceTransfer.watchdogMaxSleep))
    }
    t.schedule(deadline: .now() + 0.001)
    stateLock.lock()
    watchdogTimer = t
    stateLock.unlock()
    t.resume()
  }

  /// Cancels the watchdog.
  ///
  /// With `only`, cancels that timer and leaves a newer one installed.
  func stopWatchdog(only expected: DispatchSourceTimer? = nil) {
    stateLock.lock()
    let t = watchdogTimer
    let current = expected.map { $0 === t } ?? true
    if current { watchdogTimer = nil }
    stateLock.unlock()
    (current ? t : expected)?.cancel()
  }

  /// Updates the expected in-flight rate, Python `update_eifr` (`Resource.py:566-575`).
  ///
  /// Caller MUST hold `stateLock`; `linkRtt` and `establishmentCost` are read from the link
  /// before taking it.
  private func updateEifrLocked(linkRtt: TimeInterval, establishmentCost: Int) {
    let rtt = self.rtt ?? linkRtt
    if reqDataRttRate != 0 {
      eifr = reqDataRttRate * 8
    } else if let previousEifr {
      eifr = previousEifr
    } else {
      eifr = Double(establishmentCost * 8) / max(rtt, 0.0001)
    }
  }

  private enum WatchdogAction {
    case none
    case resendAdvertisement(ResourceAdvertisement?)
    case requestNext
    case cacheRequest(Data)
    case cancel(String)
  }

  /// Runs one pass of Python's watchdog loop (`Resource.py:584-687`).
  ///
  /// Computes the state's deadline, acts when it has passed, and returns `sleep_time`,
  /// negative when it acted.
  /// Nil once the transfer is past the states the watchdog covers.
  @discardableResult
  func watchdogStep() -> TimeInterval? {
    let now = clock()
    let linkRtt = link.rtt ?? 0
    let establishmentCost = link.establishmentCost
    var action = WatchdogAction.none
    var publishEifr: Double?

    stateLock.lock()
    let sleepTime: TimeInterval
    switch unsafeStatus {
    case .advertised:
      sleepTime =
        advSent.addingTimeInterval(timeout + ResourceTransfer.processingGrace)
        .timeIntervalSince(now)
      if sleepTime < 0 {
        if retriesLeft <= 0 {
          action = .cancel("resource transfer timeout after sending advertisement")
        } else {
          retriesLeft -= 1
          lastActivity = now
          advSent = now
          action = .resendAdvertisement(unsafeAdvertisement)
        }
      }

    case .transferring where isReceiver:
      // Python's ASSEMBLING ends the loop; this port assembles in `.transferring`.
      guard receivedCount < totalParts || totalParts == 0 else {
        stateLock.unlock()
        return nil
      }
      let extraWait = Double(maxRetries - retriesLeft) * ResourceTransfer.perRetryDelay
      updateEifrLocked(linkRtt: linkRtt, establishmentCost: establishmentCost)
      publishEifr = eifr
      let eifr = self.eifr ?? 1
      let expectedHmuWaitRemaining =
        waitingForHMU || outstandingParts == 0
        ? Double(sdu * 8) * ResourceTransfer.hmuWaitFactor / eifr : 0
      let expectedTofRemaining = Double(outstandingParts * sdu * 8) / eifr
      // Python mixes units here (bytes over bits per second); ported as written (`:623`).
      let wait =
        reqRespRttRate != 0
        ? partTimeoutFactor * expectedTofRemaining + expectedHmuWaitRemaining
        : partTimeoutFactor * (Double(3 * sdu) / eifr)
      sleepTime =
        lastActivity.addingTimeInterval(wait + ResourceTransfer.retryGraceTime + extraWait)
        .timeIntervalSince(now)
      if sleepTime < 0 {
        if retriesLeft > 0 {
          if window > windowMin {
            window -= 1
            if windowMax > windowMin {
              windowMax -= 1
              if windowMax - window > ResourceTransfer.windowFlexibility - 1 { windowMax -= 1 }
            }
          }
          retriesLeft -= 1
          waitingForHMU = false
          action = .requestNext
        } else {
          action = .cancel("resource timed out waiting for parts")
        }
      }

    case .transferring:
      let maxExtraWait = (0..<ResourceTransfer.maxRetriesForExtraWait).reduce(0.0) {
        $0 + Double($1 + 1) * ResourceTransfer.perRetryDelay
      }
      let maxWait =
        (rtt ?? 0) * timeoutFactor * Double(maxRetries) + senderGraceTime + maxExtraWait
      sleepTime = lastActivity.addingTimeInterval(maxWait).timeIntervalSince(now)
      if sleepTime < 0 { action = .cancel("resource timed out waiting for part requests") }

    case .awaitingProof:
      // Proofs are much smaller than a full request/response round trip (`:656-659`).
      timeoutFactor = ResourceTransfer.proofTimeoutFactor
      sleepTime =
        lastPartSent.addingTimeInterval((rtt ?? 0) * timeoutFactor + senderGraceTime)
        .timeIntervalSince(now)
      if sleepTime < 0 {
        if retriesLeft <= 0 {
          action = .cancel("resource timed out waiting for proof")
        } else {
          retriesLeft -= 1
          lastPartSent = now
          action = .cacheRequest(unsafeResourceHash + expectedProof)
        }
      }

    default:
      stateLock.unlock()
      return nil
    }
    stateLock.unlock()

    // ACT OUTSIDE LOCK—every branch below calls into Link.
    if let publishEifr { link.updateExpectedRate(publishEifr) }
    switch action {
    case .none:
      break
    case .resendAdvertisement(let adv):
      guard ensureLinkActive() else { break }
      do {
        if let adv { try link.send(adv.pack(mdu: link.mdu), context: .resourceAdvertisement) }
      } catch {
        cancel(reason: "could not resend advertisement packet: \(error)")
      }
    case .requestNext:
      sendRequest()
    case .cacheRequest(let expectedProofData):
      // Ask the receiver's packet cache for the proof packet it should have sent
      // (`Resource.py:663-669`).
      guard let linkID = link.linkID,
        let hashable = try? Packet(
          destinationType: .link, packetType: .proof, destinationHash: linkID,
          context: .resourceProof, data: expectedProofData
        ).hashablePart()
      else { break }
      link.transport?.cacheRequest(packetHash: Hashes.fullHash(hashable), link: link)
    case .cancel(let reason):
      cancel(reason: reason)
    }
    return sleepTime
  }

  /// `MAX_RETRIES` as the class constant, which `max_extra_wait` sums over (`:648`).
  private static let maxRetriesForExtraWait = 16

  // MARK: - Sender

  /// The part count a receiver computes for itself: `ceil(size / sdu)`, matching
  /// `Resource.py:187`.
  ///
  /// Deriving it's what makes a mismatch with the sender detectable.
  static func derivedPartCount(size: Int, segmentSize: Int) -> Int {
    guard segmentSize > 0 else { return 0 }
    return (size + segmentSize - 1) / segmentSize
  }

  /// Whether an advertised part count contradicts the one this side derived.
  ///
  /// Separate from the comparison itself so the meaning has a name: an advertisement that
  /// disagrees means the peer sized its parts against a different MTU, and the transfer can't
  /// complete however long it's left running.
  static func partCountDisagrees(advertised: Int, derived: Int) -> Bool {
    advertised != derived
  }

  /// Prepare and advertise a resource.
  ///
  /// The sender registers with the link,
  /// which calls `handleRequest(_:)` when the receiver requests parts.
  /// Set `requestID` and `isRequest`/`isResponse` for request/response transfers.
  public func send(
    payload: Data,
    metadata: Data? = nil,
    /// `nil` derives the part size from the link's negotiated MTU, which is what the
    /// reference does on both sides (`Resource.py:335`). See `Resource.segmentSize(for:)`.
    ///
    /// **Passing a value is almost always wrong.** The reference has no such override: the
    /// receiver derives its own part count from *its* view of the link (`Resource.py:187`),
    /// so a size that disagrees with what the peer derives produces a part-count mismatch and
    /// the transfer never completes. To exercise small parts, lower the link's MTU—that
    /// moves both sides together, as a real low-MTU link does.
    segmentSize: Int? = nil,
    requestID: Data? = nil,
    isRequest: Bool = false,
    isResponse: Bool = false,
    autoCompress: Resource.AutoCompress = .enabled,
    /// Carried to the receiver on every segment for the application's own use
    /// (`Resource.py:262`).
    appFlag: Bool = false,
    /// The first segment's advertisement wait; `nil` is `link.rtt * trafficTimeoutFactor`.
    /// Later segments always use the default, as Python passes no timeout to them
    /// (`Resource.py:386-387`, `:787-795`).
    timeout: TimeInterval? = nil
  ) throws {
    guard !payload.isEmpty else { throw Error.payloadEmpty }
    try send(
      source: .memory(payload), dataSize: payload.count, metadata: metadata,
      segmentSize: segmentSize, requestID: requestID, isRequest: isRequest,
      isResponse: isResponse, autoCompress: autoCompress, appFlag: appFlag,
      firstSegmentTimeout: timeout)
  }

  /// Prepare and advertise a resource whose payload is a file on disk.
  ///
  /// Each segment is read from the file as it is sent, so only one segment is resident
  /// at a time. Python does the same, seeking the open handle per segment rather than
  /// buffering the whole resource (`Resource.py:307-322`); it is how a request handler
  /// answers with a file (`Link.py:846`).
  ///
  /// Throws when the file cannot be read, and ``Error/payloadEmpty`` when it is empty.
  public func send(
    /// Read at each segment boundary, so it must stay unchanged for the duration of the
    /// transfer.
    file: URL,
    metadata: Data? = nil,
    segmentSize: Int? = nil,
    requestID: Data? = nil,
    isRequest: Bool = false,
    isResponse: Bool = false,
    autoCompress: Resource.AutoCompress = .enabled,
    appFlag: Bool = false
  ) throws {
    let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
    let dataSize = (attributes[.size] as? NSNumber)?.intValue ?? 0
    guard dataSize > 0 else { throw Error.payloadEmpty }
    let handle = try FileHandle(forReadingFrom: file)
    do {
      try send(
        source: .file(handle), dataSize: dataSize, metadata: metadata,
        segmentSize: segmentSize, requestID: requestID, isRequest: isRequest,
        isResponse: isResponse, autoCompress: autoCompress, appFlag: appFlag)
    } catch {
      try? handle.close()
      throw error
    }
  }

  /// Data lengths of each segment, ahead of any metadata block.
  ///
  /// Python decides the split on `total_size`, which counts the metadata block
  /// (`Resource.py:297-307`), and then gives segment 1 that much less room for data
  /// (`first_read_size = MAX_EFFICIENT_SIZE - metadata_size`, `Resource.py:311`) while
  /// every later segment reads a full one (`Resource.py:318-320`). A split computed on
  /// the payload alone puts the boundaries somewhere the reference does not.
  static func segmentDataLengths(
    dataSize: Int, metadataBlockSize: Int, maxSegment: Int
  ) -> [Int] {
    let totalSize = dataSize + metadataBlockSize
    guard totalSize > maxSegment else { return [dataSize] }

    var lengths: [Int] = []
    var remaining = dataSize
    var room = maxSegment - metadataBlockSize
    while remaining > 0 {
      let take = min(room, remaining)
      lengths.append(take)
      remaining -= take
      room = maxSegment
    }
    return lengths
  }

  private func send(
    source: SegmentSource, dataSize: Int, metadata: Data?, segmentSize: Int?,
    requestID: Data?, isRequest: Bool, isResponse: Bool,
    autoCompress: Resource.AutoCompress, appFlag: Bool,
    firstSegmentTimeout: TimeInterval? = nil
  ) throws {
    guard link.status == .active else { throw Error.linkNotActive }

    let maxSeg =
      testSegmentSizeOverride
      ?? ResourceTransfer.testSegmentSizeOverrideGlobal
      ?? ResourceTransfer.maxEfficientSize
    let metadataBlockSize = metadata.map { Resource.metadataPrefixSize + $0.count } ?? 0
    let lengths = ResourceTransfer.segmentDataLengths(
      dataSize: dataSize, metadataBlockSize: metadataBlockSize, maxSegment: maxSeg)

    stateLock.lock()
    segmentSource = source
    segmentLengths = lengths
    segmentCursor = 0
    segmentOffset = 0
    segmentTotalDataSize = dataSize
    segmentMetadataBlockSize = metadataBlockSize
    segmentIndex = 1
    totalSegments = lengths.count
    segmentMetadata = metadata
    segmentRequestID = requestID
    segmentIsRequest = isRequest
    segmentIsResponse = isResponse
    segmentAutoCompress = autoCompress
    segmentAppFlag = appFlag
    self.firstSegmentTimeout = firstSegmentTimeout
    stateLock.unlock()

    guard let first = try readNextSegment() else { throw Error.payloadEmpty }
    try sendSegment(
      payload: first, metadata: metadata, segmentSize: segmentSize,
      requestID: requestID, isRequest: isRequest, isResponse: isResponse,
      autoCompress: autoCompress, sentMetadataSize: 0)
  }

  /// Read the segment the cursor points at, and advance it.
  ///
  /// The read happens outside the lock: a file-backed transfer hits the disk here.
  private func readNextSegment() throws -> Data? {
    stateLock.lock()
    guard segmentCursor < segmentLengths.count else {
      stateLock.unlock()
      return nil
    }
    let length = segmentLengths[segmentCursor]
    let offset = segmentOffset
    segmentOffset += length
    segmentCursor += 1
    let source = segmentSource
    stateLock.unlock()

    switch source {
    case .memory(let data):
      let start = data.startIndex + offset
      return Data(data[start..<min(start + length, data.endIndex)])
    case .file(let handle):
      try handle.seek(toOffset: UInt64(offset))
      return try handle.read(upToCount: length) ?? Data()
    case .none:
      return nil
    }
  }

  /// Release a file-backed transfer's handle.
  func closeSegmentSource() {
    stateLock.lock()
    let source = segmentSource
    segmentSource = .none
    stateLock.unlock()
    if case .file(let handle) = source { try? handle.close() }
  }

  private func sendSegment(
    payload: Data, metadata: Data?, segmentSize: Int?,
    requestID: Data?, isRequest: Bool, isResponse: Bool,
    autoCompress: Resource.AutoCompress = .enabled, sentMetadataSize: Int = 0
  ) throws {
    stateLock.lock()
    let totalDataSize = segmentTotalDataSize
    stateLock.unlock()

    // Resource construction is a callout (reads link state, performs crypto)—build
    // it OUTSIDE the lock.
    let resource = try Resource(
      link: link, payload: payload, metadata: metadata,
      segmentSize: segmentSize, autoCompress: autoCompress,
      totalDataSize: totalDataSize, sentMetadataSize: sentMetadataSize)

    stateLock.lock()
    encryptedSegments = resource.encryptedSegments
    mapHashes = resource.mapHashes
    randomHash = resource.randomHash
    unsafeResourceHash = resource.resourceHash
    expectedProof = resource.expectedProof
    // Each segment is a distinct Resource with its own hashmap, so the sender's
    // per-segment part-serving cursors must restart. `receiverMinConsecutiveHeight`
    // (the lower bound of the collision-guard search window) and `sentMapHashes`
    // otherwise carry the PREVIOUS segment's progress into this one: for a two-segment
    // transfer the window starts past the second, shorter segment's part count, so
    // `handleRequest` matched nothing and served zero parts—every segment after the
    // first stalled and the receiver failed the transfer. Python sidesteps this by
    // building a brand-new Resource per segment, whose cursors are zero by construction.
    sentMapHashes.removeAll()
    receiverMinConsecutiveHeight = 0
    // For segment 1, set overallOriginalHash = first segment's resource hash.
    if segmentIndex == 1 { overallOriginalHash = resource.resourceHash }
    let segIdxSnapshot = segmentIndex
    let totalSegSnapshot = totalSegments
    let overallHashSnapshot = overallOriginalHash
    let reqIDSnapshot = requestID ?? segmentRequestID
    let isReqSnapshot = isRequest || segmentIsRequest
    let isRespSnapshot = isResponse || segmentIsResponse
    let appFlagSnapshot = segmentAppFlag
    stateLock.unlock()

    let adv = ResourceAdvertisement(
      transferSize: UInt64(resource.transferSize),
      dataSize: UInt64(resource.dataSize),
      partCount: UInt64(resource.partCount),
      resourceHash: resource.resourceHash,
      randomHash: resource.randomHash,
      originalHash: overallHashSnapshot,
      segmentIndex: UInt64(segIdxSnapshot),
      totalSegments: UInt64(totalSegSnapshot),
      requestID: reqIDSnapshot,
      hashmap: resource.mapHashes.reduce(into: Data()) { $0.append($1) },
      encrypted: true,
      compressed: resource.isCompressed,
      split: totalSegSnapshot > 1,
      isRequest: isReqSnapshot,
      isResponse: isRespSnapshot,
      hasMetadata: resource.hasMetadata,
      appFlag: appFlagSnapshot
    )

    // Each segment is a new Resource in Python, so its timing starts over (`Resource.py:386-387`,
    // `:548-554`).
    let linkRtt = link.rtt ?? 0
    stateLock.lock()
    unsafeAdvertisement = adv
    unsafeStatus = .advertised
    retriesLeft = maxAdvRetries
    timeout =
      (segIdxSnapshot == 1 ? firstSegmentTimeout : nil) ?? linkRtt * Link.trafficTimeoutFactor
    timeoutFactor = Link.trafficTimeoutFactor
    rtt = nil
    lastActivity = clock()
    advSent = lastActivity
    stateLock.unlock()

    link.registerOutgoingResource(self)
    guard ensureLinkActive() else { return }
    try link.send(adv.pack(mdu: link.mdu), context: .resourceAdvertisement)
    startWatchdog()
  }

  /// Called by Link when a RESOURCE_REQ arrives for this resource hash.
  internal func handleRequest(_ data: Data) {
    guard !data.isEmpty else { return }

    // `HASHMAP_IS_EMPTY` asks for the first segment with no last map hash to pivot on
    // (`Resource.py:1021-1030`).
    let hashmapIsEmpty = data[0] == ResourceTransfer.hashmapIsEmpty
    let wantsMoreHashmap = data[0] == ResourceTransfer.hashmapIsExhausted || hashmapIsEmpty
    let pad =
      data[0] == ResourceTransfer.hashmapIsExhausted ? 1 + ResourceTransfer.mapHashLength : 1
    // Zero requested hashes is valid: the receiver only wants the next hashmap segment.
    guard data.count >= pad + Constants.hashLength else { return }

    let requestedHashesData = data[(pad + Constants.hashLength)...]
    var requestedHashes: Set<Data> = []
    var i = requestedHashesData.startIndex
    while i + ResourceTransfer.mapHashLength <= requestedHashesData.endIndex {
      requestedHashes.insert(Data(requestedHashesData[i..<i + ResourceTransfer.mapHashLength]))
      i += ResourceTransfer.mapHashLength
    }

    stateLock.lock()
    guard
      unsafeStatus == .advertised || unsafeStatus == .transferring || unsafeStatus == .awaitingProof
    else {
      stateLock.unlock()
      return
    }
    let now = clock()
    if rtt == nil { rtt = now.timeIntervalSince(advSent) }  // `Resource.py:1011-1013`
    if unsafeStatus != .transferring {
      unsafeStatus = .transferring
      if startedTransferring == nil { startedTransferring = Date() }
    }
    // `last_activity` moves only once a part or an HMU goes out (`Resource.py:1054`, `:1093`).
    retriesLeft = maxRetries

    // Send the requested parts, searching only within the collision-guard window
    // around the receiver's consecutive height. A windowed search ensures the
    // correct part is sent even when a 4-byte map-hash collides with a distant
    // part elsewhere in the resource. Mirrors Python `Resource.request`.
    //
    // Snapshot the exact byte payloads to send (NOT indices) under the lock so a
    // concurrent multi-segment advance can't swap `encryptedSegments` out from
    // under the send loop.
    var partsToSend: [Data] = []
    let sendStart = min(receiverMinConsecutiveHeight, mapHashes.count)
    let sendEnd = min(
      receiverMinConsecutiveHeight + ResourceAdvertisement.collisionGuardSize, mapHashes.count)
    for idx in sendStart..<sendEnd {
      let mapHash = mapHashes[idx]
      if requestedHashes.contains(mapHash) {
        partsToSend.append(encryptedSegments[idx])
        sentMapHashes.insert(mapHash)
      }
    }

    // If the receiver exhausted its known hashmap, compute the next HMU segment
    // (or a cancellation) under the lock—but SEND it outside.
    var hmuPayload: Data? = nil
    var cancelReason: String? = nil
    if wantsMoreHashmap, data.count >= 1 + ResourceTransfer.mapHashLength {
      let lastMapHash = Data(data[1..<1 + ResourceTransfer.mapHashLength])

      // Locate the part following lastMapHash within the collision-guard window.
      // After the loop `partIndex` is (index of lastMapHash) + 1—the first part
      // of the next hashmap segment. Mirrors Python `Resource.request`.
      var partIndex = receiverMinConsecutiveHeight
      let pivotEnd =
        hashmapIsEmpty
        ? receiverMinConsecutiveHeight
        : min(
          receiverMinConsecutiveHeight + ResourceAdvertisement.collisionGuardSize, mapHashes.count)
      for idx in receiverMinConsecutiveHeight..<pivotEnd {
        partIndex += 1
        if mapHashes[idx] == lastMapHash { break }
      }
      receiverMinConsecutiveHeight = max(partIndex - 1 - ResourceTransfer.windowMaxFast, 0)

      let hml = ResourceAdvertisement.hashmapMaxLength
      if !hashmapIsEmpty && partIndex % hml != 0 {
        // Next segment isn't aligned to a HASHMAP_MAX_LEN boundary—the
        // receiver's request is out of sequence. Abort, as Python does.
        cancelReason = "resource sequencing error"
      } else {
        let segment = partIndex / hml
        let hashmapStart = segment * hml
        let hashmapEnd = min((segment + 1) * hml, mapHashes.count)
        if hashmapStart >= hashmapEnd {
          // Degenerate/empty HMU request—abort rather than silently skip.
          // Mirrors Python `request()` (`if not hashmap: cancel()`).
          cancelReason = "resource HMU error"
        } else {
          let hmuHashmap = mapHashes[hashmapStart..<hashmapEnd].reduce(into: Data()) {
            $0.append($1)
          }
          hmuPayload =
            unsafeResourceHash
            + MsgPack.encode(
              .array([
                .uint(UInt64(segment)),
                .bytes(hmuHashmap),
              ]))
        }
      }
    }
    stateLock.unlock()

    // ACT OUTSIDE LOCK—preserve the original send order: parts, then HMU
    // (or, on a sequencing error, cancel and return before advancing state).
    for part in partsToSend {
      try? link.sendResourcePart(part)
    }
    if !partsToSend.isEmpty {
      stateLock.lock()
      lastActivity = clock()
      lastPartSent = lastActivity
      stateLock.unlock()
    }
    if let cancelReason {
      cancel(reason: cancelReason)
      return
    }
    if let hmuPayload {
      guard ensureLinkActive() else { return }
      _ = try? link.send(hmuPayload, context: .resourceHashmapUpdate)
      stateLock.lock()
      lastActivity = clock()
      stateLock.unlock()
    }

    // If proof already arrived (loopback) leave the completed status alone.
    // Advance to awaitingProof once every segment has been sent at least once.
    stateLock.lock()
    if unsafeStatus != .complete, unsafeStatus != .rejected, sentMapHashes.count == mapHashes.count
    {
      unsafeStatus = .awaitingProof
      retriesLeft = 3  // `Resource.py:1104-1106`
    }
    stateLock.unlock()

    // Sender-side progress, fired once per batch of outgoing parts exactly as
    // Python does at the tail of its send loop (Resource.py:1075-1081).
    emitProgress()
  }

  /// Called by Link when a RESOURCE_PRF proof arrives for this resource hash.
  internal func validateProof(_ proofData: Data) {
    // Proof wire format: hash (32 bytes) || sha256(transferData + hash) (32 bytes)
    guard proofData.count == Constants.hashLength * 2 else {
      fail("proof wrong length: \(proofData.count)")
      return
    }
    let receivedProof = proofData.suffix(Constants.hashLength)
    stateLock.lock()
    let expected = expectedProof
    stateLock.unlock()
    guard Data(receivedProof) == expected else {
      fail("proof mismatch")
      return
    }

    // Snapshot conclusion / segment-advance state under the lock; act outside.
    stateLock.lock()
    let started = startedTransferring
    let advDataSize = Int(unsafeAdvertisement?.dataSize ?? 0)
    let hasMoreSegments = segmentCursor < segmentLengths.count
    var nextReqID: Data? = nil
    var nextIsRequest = false
    var nextIsResponse = false
    var nextAutoCompress: Resource.AutoCompress = .enabled
    var nextSentMetadataSize = 0
    if hasMoreSegments {
      segmentIndex += 1
      nextReqID = segmentRequestID
      nextIsRequest = segmentIsRequest
      nextIsResponse = segmentIsResponse
      nextAutoCompress = segmentAutoCompress
      nextSentMetadataSize = segmentMetadataBlockSize
    }
    stateLock.unlock()

    // Reads the next segment—off disk for a file-backed transfer—so it stays outside
    // the lock.
    let nextSegment = hasMoreSegments ? ((try? readNextSegment()) ?? nil) : nil

    // ACT OUTSIDE LOCK.
    stopWatchdog()
    link.unregisterOutgoingResource(self)

    // Update link expected rate (mirrors Python Link.resource_concluded).
    if let started {
      let duration = Date().timeIntervalSince(started)
      link.resourceConcluded(dataSize: advDataSize, duration: duration)
    }

    // Multi-segment: if more segments remain, advance and advertise next.
    if hasMoreSegments, let next = nextSegment {
      stateLock.lock()
      unsafeStatus = .idle
      stateLock.unlock()
      do {
        try sendSegment(
          payload: next,
          metadata: nil,  // metadata only on first segment
          // Derived from the link, like every other segment (`bugs/016`). This
          // site was the second of the two that hardcoded the base constant.
          segmentSize: nil,
          requestID: nextReqID,
          isRequest: nextIsRequest,
          isResponse: nextIsResponse,
          autoCompress: nextAutoCompress,
          // Python forwards the first segment's metadata size to every later one, so
          // they keep advertising the flag without repeating the block
          // (`Resource.py:791-792`).
          sentMetadataSize: nextSentMetadataSize
        )
      } catch {
        fail("multi-segment next: \(error)")
      }
      return
    }

    closeSegmentSource()
    stateLock.lock()
    unsafeStatus = .complete
    stateLock.unlock()
    onComplete?(self)
  }

  internal func reject() {
    stateLock.lock()
    // `if self.status < Resource.COMPLETE` (`Resource.py:1148-1149`): a sender that cancelled
    // gets the receiver's RCL back and stays failed.
    guard !unsafeStatus.isTerminal else {
      stateLock.unlock()
      return
    }
    unsafeStatus = .rejected
    stateLock.unlock()
    closeSegmentSource()
    stopWatchdog()
    link.unregisterOutgoingResource(self)
    onFailed?(self, .rejected)
  }

  // MARK: - Receiver

  /// Bind this transfer as a receiver.
  ///
  /// The link calls `receiveAdvertisement`
  /// when an ADV arrives and route RESOURCE parts here.
  public func bindAsReceiver() {
    link.registerIncomingResource(self)
  }

  /// Whether this transfer is parked between segments of a multi-segment
  /// receive and `adv` is the segment it's waiting for.
  ///
  /// Link uses this to route a continuation advertisement back to the object
  /// holding the accumulated bytes. Python needs no equivalent: it appends each
  /// segment to a file keyed on the original hash and drops the concluded
  /// segment's Resource from `incoming_resources` (Resource.py:190/710,
  /// Link.py:1252-1257), so segments are never correlated in memory.
  func continuesMultiSegmentReceive(_ adv: ResourceAdvertisement) -> Bool {
    stateLock.lock()
    defer { stateLock.unlock() }
    return isParkedBetweenSegmentsLocked(matching: adv)
  }

  /// Caller must hold `stateLock`.
  private func isParkedBetweenSegmentsLocked(matching adv: ResourceAdvertisement) -> Bool {
    guard isReceiver, segmentsStored > 0, let originalHash else { return false }
    return originalHash == Data(adv.originalHash)
      && Int(adv.segmentIndex) == segmentsStored + 1
  }

  /// Whether this transfer should adopt `adv` at all.
  ///
  /// A transfer that hasn't yet buffered a segment takes anything (it's
  /// fresh, or Link picked it deliberately). One that's mid-multi-segment
  /// takes only its own next segment.
  private func acceptsAsContinuation(_ adv: ResourceAdvertisement) -> Bool {
    stateLock.lock()
    defer { stateLock.unlock() }
    if segmentsStored == 0 { return true }
    return isParkedBetweenSegmentsLocked(matching: adv)
  }

  /// Called by Link when a RESOURCE_ADV arrives (decrypted plaintext).
  ///
  /// - Parameters:
  ///   - data: The decrypted advertisement payload.
  ///   - started: Fired once the advertisement has been adopted but before the transfer
  ///     machinery starts, matching where Python calls `link.callbacks.resource_started`
  ///     inside `Resource.accept` (Resource.py:224-230), after `resource.hash = adv.h` and
  ///     before `hashmap_update`. An observer called earlier is handed a transfer whose
  ///     `resourceHash` is still empty. A rejected advertisement fires nothing, which is
  ///     also what `accept` does.
  internal func receiveAdvertisement(
    _ data: Data,
    started: (@Sendable (ResourceTransfer) -> Void)? = nil
  ) {
    guard let adv = try? ResourceAdvertisement.unpack(data) else {
      fail("unparseable advertisement")
      return
    }
    // Bound the advertised part count before it sizes the `parts`/`hashmap`
    // arrays. `partCount` (the wire "n" field) is attacker-controlled; a
    // hostile advertisement could declare a near-UInt64 count and force an
    // astronomical allocation (OOM/trap DoS) even over an authenticated link.
    // The transfer size `t` is already capped at 3*maxEfficientSize by
    // ResourceAdvertisement.unpack, and every part carries at least one byte of
    // the transfer, so a legitimate `n` can never exceed `t`. (Python never
    // trusts `n` at all—it derives total_parts = ceil(size/sdu); this bound
    // is the wire-neutral equivalent that still accepts every valid transfer.)
    guard adv.partCount <= adv.transferSize else {
      fail("advertised part count exceeds transfer size")
      return
    }

    // A receiver parked between segments stays registered on the link so the
    // next segment's advertisement reaches it directly—but Link hands every
    // subsequent advertisement to every registered receiver, so without this
    // check a *different* resource advertised mid-transfer is downloaded into
    // the storage file and spliced into the middle of the delivered payload.
    // (It would also bypass `resourceStrategy` and never fire
    // `onResourceStarted`.) Only adopt what actually continues this transfer:
    // same overall resource, and the awaited segment.
    guard acceptsAsContinuation(adv) else { return }

    // Derive the part count rather than reading it off the wire.
    //
    // `bugs/016`. Python doesn't trust the advertisement—it computes
    // `total_parts = ceil(size / sdu)` from its *own* `sdu` (`Resource.py:187`), which is
    // what makes a disagreement between the two sides detectable at all. Trusting
    // `adv.partCount` is why two consistently wrong implementations interoperate with each
    // other and with nothing else: this port sized parts at a fixed 464 and believed whatever
    // it was told, so Swift↔Swift always agreed and Swift↔Python silently timed out.
    let partSize = Resource.segmentSize(for: link)
    let derived = ResourceTransfer.derivedPartCount(
      size: Int(adv.transferSize),
      segmentSize: partSize)

    stateLock.lock()
    isReceiver = true
    unsafeAdvertisement = adv
    unsafeResourceHash = adv.resourceHash
    totalParts = derived

    // Build hashmap array from advertisement bytes.
    hashmap = []
    var offset = 0
    let hm = adv.hashmap
    while offset + ResourceTransfer.mapHashLength <= hm.count {
      hashmap.append(Data(hm[offset..<offset + ResourceTransfer.mapHashLength]))
      offset += ResourceTransfer.mapHashLength
    }
    // Pad with nil for unknown entries (large resources with multi-segment hashmap).
    while hashmap.count < totalParts {
      hashmap.append(nil)
    }
    stateLock.unlock()

    // Surface a disagreement instead of absorbing it. In the reference the mismatch shows up
    // as an `IndexError` swallowed behind a `LOG_DEBUG` line (`Resource.py:240`), so the
    // operator sees a transfer that never finishes and no reason why. Saying so out loud is
    // the difference between a diagnosable failure and a hang.
    if ResourceTransfer.partCountDisagrees(advertised: Int(adv.partCount), derived: derived) {
      Reticulum.log(
        "Resource \(RNSUtilities.hexrep(adv.resourceHash, delimit: false)) "
          + "advertises \(adv.partCount) parts, but \(derived) is what this link's "
          + "MTU (\(link.establishedMtu)) implies for \(adv.transferSize) bytes. "
          + "The peer is sizing parts from a different MTU; the transfer will not "
          + "complete.", level: .error)
    }
    // Python builds a Resource per segment, seeded from the link's last one (`Resource.py:216-221`).
    let previousWindow = link.getLastResourceWindow()
    let lastEifr = link.getLastResourceEifr()
    stateLock.lock()

    parts = [Data?](repeating: nil, count: totalParts)
    consecutiveCompletedHeight = -1
    receivedCount = 0
    window = previousWindow.flatMap { $0 > 0 ? $0 : nil } ?? ResourceTransfer.windowInitial
    windowMax = ResourceTransfer.windowMaxSlow
    windowMin = ResourceTransfer.windowMinimum
    previousEifr = lastEifr.flatMap { $0 > 0 ? $0 : nil }
    eifr = nil
    rtt = nil
    reqSent = nil
    reqResp = nil
    reqSentBytes = 0
    rttRxdBytes = 0
    rttRxdBytesAtPartReq = 0
    reqRespRttRate = 0
    reqDataRttRate = 0
    fastRateRounds = 0
    verySlowRateRounds = 0
    partTimeoutFactor = ResourceTransfer.partTimeoutFactorInitial
    sdu = partSize
    outstandingParts = 0
    waitingForHMU = false
    unsafeStatus = .transferring
    retriesLeft = maxRetries
    lastActivity = clock()
    if startedTransferring == nil { startedTransferring = Date() }
    stateLock.unlock()

    started?(self)

    startWatchdog()
    sendRequest()
  }

  /// Called by Link for each inbound RESOURCE data part (raw pre-encrypted bytes).
  ///
  /// `rawSize` is the packet's `len(packet.raw)`, which the request/response rate counts
  /// (`Resource.py:866`); it defaults to a HEADER_1 link packet carrying `data`.
  internal func receivePart(_ data: Data, rawSize: Int? = nil) {
    let linkRtt = link.rtt ?? 0
    let establishmentCost = link.establishmentCost
    let now = clock()
    stateLock.lock()
    guard unsafeStatus == .transferring else {
      stateLock.unlock()
      return
    }
    lastActivity = now
    retriesLeft = maxRetries

    // `Resource.py:854-875`.
    if reqResp == nil {
      reqResp = now
      let roundTrip = reqSent.map { now.timeIntervalSince($0) } ?? 0
      partTimeoutFactor = ResourceTransfer.partTimeoutFactorAfterRtt
      if let current = rtt {
        if roundTrip < current {
          rtt = max(current - current * 0.05, roundTrip)
        } else if roundTrip > current {
          rtt = min(current + current * 0.05, roundTrip)
        }
      } else {
        rtt = linkRtt
      }
      if roundTrip > 0 {
        let reqRespCost = (rawSize ?? Constants.headerMinSize + data.count) + reqSentBytes
        reqRespRttRate = Double(reqRespCost) / roundTrip
        noteFastRoundLocked(reqRespRttRate)
      }
    }

    let partHash = Hashes.fullHash(data + randomHashForReceiverLocked()).prefix(
      ResourceTransfer.mapHashLength)
    let partHashData = Data(partHash)

    // Match the part against the window of known hashmap entries.
    let searchStart = max(0, consecutiveCompletedHeight + 1)
    let searchEnd = min(searchStart + window, totalParts)

    var acceptedPart = false
    for i in searchStart..<searchEnd {
      guard let mh = hashmap[i], mh == partHashData else { continue }
      if parts[i] == nil {
        parts[i] = data
        rttRxdBytes += data.count
        receivedCount += 1
        outstandingParts = max(0, outstandingParts - 1)

        // Advance consecutive completed pointer.
        if i == consecutiveCompletedHeight + 1 {
          consecutiveCompletedHeight = i
          var cp = consecutiveCompletedHeight + 1
          while cp < parts.count, parts[cp] != nil {
            consecutiveCompletedHeight = cp
            cp += 1
          }
        }
        acceptedPart = true
      }
      break
    }

    let doAssemble = (receivedCount == totalParts)
    var doSendRequest = false
    var publishEifr: Double?
    if !doAssemble, outstandingParts == 0 {
      // `Resource.py:913-944`.
      if window < windowMax {
        window += 1
        if window - windowMin > ResourceTransfer.windowFlexibility - 1 { windowMin += 1 }
      }
      if let reqSent {
        let roundTrip = now.timeIntervalSince(reqSent)
        let reqTransferred = rttRxdBytes - rttRxdBytesAtPartReq
        if roundTrip != 0 {
          reqDataRttRate = Double(reqTransferred) / roundTrip
          updateEifrLocked(linkRtt: linkRtt, establishmentCost: establishmentCost)
          publishEifr = eifr
          rttRxdBytesAtPartReq = rttRxdBytes
          noteFastRoundLocked(reqDataRttRate)
          if fastRateRounds == 0, reqDataRttRate < ResourceTransfer.rateVerySlow,
            verySlowRateRounds < ResourceTransfer.verySlowRateThreshold
          {
            verySlowRateRounds += 1
            if verySlowRateRounds == ResourceTransfer.verySlowRateThreshold {
              windowMax = ResourceTransfer.windowMaxVerySlow
            }
          }
        }
      }
      doSendRequest = true
    }
    stateLock.unlock()
    if let publishEifr { link.updateExpectedRate(publishEifr) }

    // Python fires the progress callback for every newly accepted part, right
    // after advancing the consecutive-completed pointer (Resource.py:889-893).
    // Swift declared `onProgress` but never called it from anywhere, so every
    // progress observer above this layer was inert—including
    // `RequestReceipt.updateProgress`, and therefore LXMF's propagation-sync
    // progress and transfer size, which only exist to be read mid-transfer.
    if acceptedPart { emitProgress() }

    // ACT OUTSIDE LOCK (assemble/sendRequest do their own locking + callouts).
    if doAssemble {
      assemble()
    } else if doSendRequest {
      sendRequest()
    }
  }

  /// Called by Link when a RESOURCE_HMU arrives (decrypted plaintext starting with resourceHash).
  internal func handleHashmapUpdate(_ data: Data) {
    guard data.count > Constants.hashLength else { return }
    let payload = data.dropFirst(Constants.hashLength)
    guard case .array(let arr) = (try? MsgPack.decode(Data(payload))),
      arr.count >= 2,
      case .uint(let segIdx) = arr[0],
      case .bytes(let hmap) = arr[1]
    else { return }

    stateLock.lock()
    guard unsafeStatus == .transferring else {
      stateLock.unlock()
      return
    }
    // Only process a hashmap update this side actually requested; unsolicited or
    // duplicate HMUs are ignored. Mirrors Python `hashmap_update_packet`
    // gating on `self.waiting_for_hmu` (commit 3a36c367).
    guard waitingForHMU else {
      stateLock.unlock()
      return
    }
    lastActivity = clock()  // `Resource.py:494-495`
    retriesLeft = maxRetries

    // An HMU carrying fewer than one full map-hash is invalid—abort the
    // transfer. Mirrors Python `hashmap_update` (`if hashes < 1: cancel()`).
    guard hmap.count >= ResourceTransfer.mapHashLength || segIdx == 0 else {
      stateLock.unlock()
      cancel(reason: "invalid HMU received")
      return
    }

    let segLen = ResourceAdvertisement.hashmapMaxLength
    var offset = 0
    // `segIdx` is an attacker-controlled msgpack uint. The original
    // `Int(segIdx) * segLen` traps twice: the UInt64→Int narrowing crashes for
    // values > Int.max, and the multiply can overflow Int. Compute the start
    // index with overflow-safe arithmetic; any value that doesn't fit or whose
    // product overflows is out of range and clamped past the end, so the loop's
    // existing `i < totalParts` guard makes it a no-op instead of crashing.
    // Wire-neutral: for a valid (small) segment index the result is identical.
    let start: Int
    if let s = Int(exactly: segIdx) {
      let (product, overflow) = s.multipliedReportingOverflow(by: segLen)
      start = overflow ? totalParts : product
    } else {
      start = totalParts
    }
    var i = start
    while offset + ResourceTransfer.mapHashLength <= hmap.count, i < totalParts {
      if hashmap[i] == nil {
        hashmap[i] = Data(hmap[offset..<offset + ResourceTransfer.mapHashLength])
      }
      offset += ResourceTransfer.mapHashLength
      i += 1
    }

    waitingForHMU = false
    stateLock.unlock()
    sendRequest()
  }

  /// Cancel the resource transfer.
  ///
  /// Transitions to `.failed` and calls `onFailed`.
  /// Mirrors Python's `Resource.cancel()`.
  public func cancel() {
    cancel(reason: "cancelled by application")
  }

  internal func cancel(reason: String) {
    fail(reason)
  }

  // MARK: - Private receiver helpers

  /// Caller MUST hold `stateLock`.
  private func randomHashForReceiverLocked() -> Data {
    unsafeAdvertisement?.randomHash ?? Data()
  }

  /// Counts a round above `RATE_FAST`.
  ///
  /// At `FAST_RATE_THRESHOLD` rounds the window opens to `WINDOW_MAX_FAST`
  /// (`Resource.py:871-875`, `:930-934`). Caller MUST hold `stateLock`.
  private func noteFastRoundLocked(_ rate: Double) {
    guard rate > ResourceTransfer.rateFast, fastRateRounds < ResourceTransfer.fastRateThreshold
    else { return }
    fastRateRounds += 1
    if fastRateRounds == ResourceTransfer.fastRateThreshold {
      windowMax = ResourceTransfer.windowMaxFast
    }
  }

  /// `len(packet.raw)` of a HEADER_1 link DATA packet carrying `plaintext` once encrypted:
  /// IV, PKCS7-padded ciphertext and HMAC (`Token.py`).
  static func linkPacketRawSize(plaintext: Int) -> Int {
    Constants.headerMinSize + Constants.tokenOverhead
      + (plaintext / Constants.aes128BlockSize + 1) * Constants.aes128BlockSize
  }

  private func sendRequest() {
    stateLock.lock()
    guard !waitingForHMU else {
      stateLock.unlock()
      return
    }
    outstandingParts = 0
    var requestedHashes = Data()
    var hashmapExhausted = false
    var lastKnownHash = Data()

    // "Initial advertisement-carried hashmap was empty" (`Resource.py:958-961`).
    let hashmapIsEmpty = hashmap.first.map { $0 == nil } ?? false
    // The slice `parts[cch+1 : cch+1+window]`, as `receive_part` scans it (`Resource.py:966-979`).
    let searchStart = max(0, consecutiveCompletedHeight + 1)
    let searchEnd = min(searchStart + window, totalParts)
    var i = searchStart
    while !hashmapIsEmpty, i < searchEnd {
      if parts[i] == nil {
        guard let mh = hashmap[i] else {
          // Hashmap entry unknown—request more hashmap.
          hashmapExhausted = true
          // Find the last known hash to send to sender.
          for j in stride(from: i - 1, through: 0, by: -1) {
            if let mh = hashmap[j] {
              lastKnownHash = mh
              break
            }
          }
          break
        }
        requestedHashes.append(contentsOf: mh)
        outstandingParts += 1
      }
      i += 1
    }

    var reqData = Data()
    if hashmapIsEmpty {
      reqData.append(ResourceTransfer.hashmapIsEmpty)
      waitingForHMU = true
    } else if hashmapExhausted {
      reqData.append(ResourceTransfer.hashmapIsExhausted)
      reqData.append(contentsOf: lastKnownHash.prefix(ResourceTransfer.mapHashLength))
      waitingForHMU = true
    } else {
      reqData.append(ResourceTransfer.hashmapIsNotExhausted)
    }
    reqData.append(contentsOf: unsafeResourceHash)
    reqData.append(contentsOf: requestedHashes)
    // Recorded before the send: a loopback peer answers inside it (`Resource.py:987-993`).
    lastActivity = clock()
    reqSent = lastActivity
    reqSentBytes = ResourceTransfer.linkPacketRawSize(plaintext: reqData.count)
    rttRxdBytesAtPartReq = rttRxdBytes
    reqResp = nil
    stateLock.unlock()

    guard ensureLinkActive() else { return }
    do {
      try link.send(reqData, context: .resourceRequest)
    } catch {
      cancel(reason: "could not send resource request packet: \(error)")
    }
  }

  private func assemble() {
    stateLock.lock()
    unsafeStatus = .transferring
    let allParts = parts.compactMap { $0 }
    let totalPartsSnapshot = totalParts
    let adv = unsafeAdvertisement
    stateLock.unlock()

    guard allParts.count == totalPartsSnapshot, let adv else {
      fail("assembly: missing parts")
      return
    }

    // Inline assembly with specific failure diagnostics. Decrypt, decompress and
    // hash-verify are pure/callout work—done OUTSIDE the lock.
    let encryptedStream = allParts.reduce(into: Data()) { $0.append($1) }
    let decrypted: Data
    do {
      decrypted = try link.decrypt(encryptedStream)
    } catch {
      fail("assembly: decryption failed (\(error))")
      return
    }
    guard decrypted.count > Resource.randomHashSize else {
      fail("assembly: decrypted data too short (\(decrypted.count) bytes)")
      return
    }
    let body = Data(decrypted.dropFirst(Resource.randomHashSize))
    let assembledPlaintext: Data
    if adv.compressed {
      // `max_decompressed_size` (`Resource.py:368`, `:699-704`).
      switch Resource.compressor.decompress(body, maxLength: Resource.autoCompressMaxSize) {
      case .success(let d):
        assembledPlaintext = d
      case .exceededMaxLength:
        fail("assembly: decompressed size exceeds \(Resource.autoCompressMaxSize) bytes")
        return
      case .error:
        fail("assembly: decompression failed (body=\(body.count)B)")
        return
      }
    } else {
      assembledPlaintext = body
    }
    let computedHash = Hashes.fullHash(assembledPlaintext + adv.randomHash)
    guard computedHash == adv.resourceHash else {
      fail(
        "assembly: hash mismatch (computed=\(computedHash.hexString) expected=\(adv.resourceHash.hexString) compressed=\(adv.compressed) plaintext=\(assembledPlaintext.count)B)"
      )
      return
    }
    // Hash matches—construct result.
    //
    // Metadata (the 3-byte big-endian size prefix + packed msgpack) rides only in
    // the FIRST segment's plaintext; segments 2..N are pure payload. Python still
    // sets the advertisement's metadata flag on every segment of a multi-segment
    // resource (Resource.__init__ sets has_metadata whenever sent_metadata_size > 0),
    // but its receiver extracts the prefix only for segment 1
    // (`if self.has_metadata and self.segment_index == 1`, Resource.py:700). Gating on
    // the flag alone made a later segment's first three payload bytes read as a bogus
    // metadata length, so every >1 MB (multi-segment) receive failed here with
    // "metadata prefix out of range". Segment index is 1-based, matching Python.
    let result: Resource.AssemblyResult
    if adv.hasMetadata, adv.segmentIndex == 1, assembledPlaintext.count >= 3 {
      let sz =
        Int(assembledPlaintext[0]) << 16 | Int(assembledPlaintext[1]) << 8
        | Int(assembledPlaintext[2])
      guard assembledPlaintext.count >= 3 + sz else {
        fail("assembly: metadata prefix out of range")
        return
      }
      let meta = Data(assembledPlaintext[3..<3 + sz])
      let payload = Data(assembledPlaintext[(3 + sz)...])
      result = Resource.AssemblyResult(payload: payload, metadata: meta)
    } else {
      result = Resource.AssemblyResult(payload: assembledPlaintext, metadata: nil)
    }

    let plaintext = result.payload

    let segIdx = Int(adv.segmentIndex)
    let segTotal = Int(adv.totalSegments)

    if segIdx < segTotal {
      // More segments to come.
      // Store bytes BEFORE sending proof so the receiver is ready when the
      // next ADV arrives synchronously (loopback interfaces cascade instantly).
      let path: URL
      do {
        path = try storeSegment(plaintext, originalHash: Data(adv.originalHash))
      } catch {
        fail("assembly: could not store segment (\(error))")
        return
      }
      stateLock.lock()
      unsafeReceivedMetadata = result.metadata
      unsafeStoragePath = path
      segmentsStored += 1
      originalHash = Data(adv.originalHash)
      // Preserve metadata from segment 1 (subsequent segments have no metadata).
      if result.metadata != nil { multiSegmentMetadata = result.metadata }
      unsafeStatus = .idle
      stateLock.unlock()
      stopWatchdog()
      recordConclusionOnLink()
      // Stay registered in incomingResources so the next ADV is dispatched
      // to this object directly—don't unregister + re-register since that
      // would miss synchronously cascaded ADVs from loopback interfaces.

      // Same proof basis logic as for the final segment.
      let midProofBasis: Data
      if let meta = result.metadata {
        let sz = meta.count
        var encoded = Data()
        encoded.append(UInt8((sz >> 16) & 0xFF))
        encoded.append(UInt8((sz >> 8) & 0xFF))
        encoded.append(UInt8(sz & 0xFF))
        encoded.append(contentsOf: meta)
        encoded.append(contentsOf: plaintext)
        midProofBasis = encoded
      } else {
        midProofBasis = plaintext
      }
      let proof = Hashes.fullHash(midProofBasis + adv.resourceHash)
      let proofPacket = adv.resourceHash + proof
      do {
        try link.sendResourceProof(proofPacket)
      } catch {
        fail("proof send failed: \(error)")
      }
      return
    }

    // All segments received—deliver. A multi-segment payload is mapped from its storage
    // file rather than read, so it isn't held in memory unless a consumer touches it.
    let fullPayload: Data
    if segTotal > 1 {
      do {
        let path = try storeSegment(plaintext, originalHash: Data(adv.originalHash))
        fullPayload = try Data(contentsOf: path, options: .alwaysMapped)
      } catch {
        fail("assembly: could not store segment (\(error))")
        return
      }
    } else {
      fullPayload = plaintext
    }
    stateLock.lock()
    unsafeReceivedMetadata = result.metadata
    // Use metadata from segment 1 if this was a multi-segment transfer.
    if multiSegmentMetadata != nil {
      unsafeReceivedMetadata = multiSegmentMetadata
      multiSegmentMetadata = nil
    }
    let startedSnapshot = startedTransferring
    stateLock.unlock()

    // Proof must be computed over the FULL encoded data (transferData),
    // which includes the metadata prefix when hasMetadata=true.
    // Reconstruct: [3-byte size][meta][payload] when metadata is present.
    let proofBasis: Data
    if let meta = result.metadata {
      let sz = meta.count
      var encoded = Data()
      encoded.append(UInt8((sz >> 16) & 0xFF))
      encoded.append(UInt8((sz >> 8) & 0xFF))
      encoded.append(UInt8(sz & 0xFF))
      encoded.append(contentsOf: meta)
      encoded.append(contentsOf: plaintext)
      proofBasis = encoded
    } else {
      proofBasis = plaintext
    }

    recordConclusionOnLink()
    // Send proof before notifying application.
    let proof = Hashes.fullHash(proofBasis + adv.resourceHash)
    let proofPacket = adv.resourceHash + proof
    do {
      try link.sendResourceProof(proofPacket)
    } catch {
      fail("proof send failed: \(error)")
      return
    }

    if let hook = onAssembledInternal {
      hook(fullPayload, self)
    } else {
      onPayloadReceived?(fullPayload, self)
    }

    // Update link expected rate (mirrors Python Link.resource_concluded).
    if let started = startedSnapshot {
      let duration = Date().timeIntervalSince(started)
      link.resourceConcluded(dataSize: Int(adv.dataSize), duration: duration)
    }

    stateLock.lock()
    unsafeStatus = .complete
    stateLock.unlock()
    stopWatchdog()
    link.unregisterIncomingResource(self)
    onComplete?(self)
    removeStorage()
  }

  /// The window and EIFR the link hands its next incoming resource (`Link.py:1348-1350`).
  private func recordConclusionOnLink() {
    stateLock.lock()
    let (window, eifr) = (self.window, self.eifr)
    stateLock.unlock()
    link.recordIncomingResourceConclusion(window: window, eifr: eifr)
  }

  /// Appends one segment's payload to ``storagePath``, creating it for the first segment.
  private func storeSegment(_ data: Data, originalHash: Data) throws -> URL {
    let path: URL
    if let existing = storagePath {
      path = existing
    } else {
      // shortcut: lives in the temp dir, not Python's <configdir>/storage/resources; plumb
      // the configured path through if a consumer needs it there.
      path = FileManager.default.temporaryDirectory
        .appendingPathComponent("rns-resource-\(originalHash.hexString)-\(UUID().uuidString)")
      guard FileManager.default.createFile(atPath: path.path, contents: nil) else {
        throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: path.path])
      }
    }
    let handle = try FileHandle(forWritingTo: path)
    defer { try? handle.close() }
    try handle.seekToEnd()
    try handle.write(contentsOf: data)
    return path
  }

  /// Deletes the storage file (if a consumer hasn't moved it) and forgets stored segments.
  private func removeStorage() {
    stateLock.lock()
    let path = unsafeStoragePath
    unsafeStoragePath = nil
    segmentsStored = 0
    stateLock.unlock()
    if let path { try? FileManager.default.removeItem(at: path) }
  }

  /// Aborts the transfer (via `fail`) when the link is no longer active, before
  /// attempting a send.
  ///
  /// Mirrors Python `Resource.ensure_link()` (commit 3a36c367).
  /// Returns `true` when the link is usable.
  @discardableResult
  private func ensureLinkActive() -> Bool {
    if link.status != .active {
      fail("invalid link state, aborting transfer")
      return false
    }
    return true
  }

  private func fail(_ reason: String) {
    let s = Status.failed(reason: reason)
    stateLock.lock()
    // Idempotent ONLY against re-failing: fail() overrides any other state
    // (including a prior .complete/.rejected), exactly as the original did—the
    // ResourceCancel/LinkDrop tests rely on cancel-after-reject → .failed.
    // The lock adds atomicity; it doesn't change the state-machine semantics.
    if case .failed = unsafeStatus {
      stateLock.unlock()
      return
    }
    unsafeStatus = s
    let receiver = isReceiver
    let rhash = unsafeResourceHash
    stateLock.unlock()

    stopWatchdog()
    // Notify the peer that this transfer is being aborted so it concludes
    // promptly instead of waiting for its own watchdog timeout. A receiver
    // sends RESOURCE_RCL, a sender sends RESOURCE_ICL—mirrors Python
    // Resource.cancel() (the RCL branch was added in commit bb289744; the
    // ICL branch is long-standing). Only emitted while the link is active
    // and the resource hash is known.
    if link.status == .active, !rhash.isEmpty {
      let cancelContext: Packet.Context =
        receiver ? .resourceReceiverCancel : .resourceInitiatorCancel
      _ = try? link.send(rhash, context: cancelContext)
    }
    link.unregisterOutgoingResource(self)
    link.unregisterIncomingResource(self)
    closeSegmentSource()
    removeStorage()
    onFailed?(self, s)
  }
}
