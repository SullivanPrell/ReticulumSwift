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

/// Request/response framing over a Link, matching Python's REQUEST
/// (0x09) / RESPONSE (0x0A) contexts.
///
/// Wire format (both directions are msgpack arrays):
///   request  = [time, path_hash, data]
///   response = [request_id, response_data]
/// where `path_hash = truncatedHash(path.utf8)` (16 bytes) and
/// `request_id = truncatedHash(hashable_part_of_wire_packet)` (16 bytes).
///
/// The request_id is derived from the wire packet's hashable bytes
/// (header nibble + dest_hash + context + ciphertext), **not** from the
/// plaintext body. This matches Python's `packet.getTruncatedHash()` which
/// hashes the same fields so that initiator and responder agree on the id
/// regardless of implementation language.
///
/// For payloads that exceed the link MDU, requests and responses are
/// sent as Resources with `isRequest`/`isResponse` flags set in the
/// advertisement. In the Resource path Python uses
/// `truncated_hash(packed_request)` (plaintext hash), so Swift uses the same
/// for large payloads.
public final class RequestReceipt: @unchecked Sendable {
  /// Mirrors Python's RequestReceipt status constants.
  public enum Status: Equatable {
    case sent  // request packet/resource sent
    case delivered  // request delivered, awaiting response
    case receiving(Double)  // response resource in progress (0–1)
    case ready(Data)  // response fully received
    case failed(reason: String)  // failed or timed out

    /// Returns whether two statuses are equal.
    public static func == (lhs: Status, rhs: Status) -> Bool {
      switch (lhs, rhs) {
      case (.sent, .sent): return true
      case (.delivered, .delivered): return true
      case (.receiving(let a), .receiving(let b)): return a == b
      case (.ready(let a), .ready(let b)): return a == b
      case (.failed(let a), .failed(let b)): return a == b
      default: return false
      }
    }
  }

  /// Identifier of the request this receipt tracks.
  public let requestID: Data
  /// Request path the request was sent to.
  public let path: String
  /// Time the request was sent.
  public let sentAt: Date
  /// Size of the request payload in bytes.
  public let requestSize: Int

  /// Maximum accepted response size in bytes, or `nil` for unlimited.
  ///
  /// A response exceeding it fails the receipt instead of being delivered;
  /// when the response arrives as a Resource the advertisement is rejected so
  /// nothing is transferred at all.
  /// Mirrors Python's RNS 1.4.1 `RequestReceipt.max_response_size`.
  public let maxResponseSize: Int?

  /// Guards every mutable field and callback below. `timeoutFired()` runs on a
  /// global queue while `deliverReady()`/`fail()`/`updateProgress()` run on the
  /// receive thread; without synchronization they race on `status` (allowing
  /// both onResponse and onFailed to fire) and a lockless read of the
  /// `Status`-with-`Data` enum can tear.
  ///
  /// Callbacks always fire OUTSIDE this
  /// lock, so it never nests with any other lock.
  private let stateLock = NSLock()

  private var unsafeResponseSize: Int?
  /// Size of the response payload in bytes, or `nil` before it is known.
  public var responseSize: Int? {
    stateLock.lock()
    defer { stateLock.unlock() }
    return unsafeResponseSize
  }
  private var unsafeResponseTransferSize: Int?
  /// Bytes actually moved on the wire to deliver the response (post-compression,
  /// including Resource framing).
  ///
  /// Mirrors Python's
  /// `RequestReceipt.response_transfer_size` (Link.py:1314), which `rnx` renders in its
  /// The "Receiving result" spinner (N of M).
  public var responseTransferSize: Int? {
    stateLock.lock()
    defer { stateLock.unlock() }
    return unsafeResponseTransferSize
  }

  /// Record response sizing.
  ///
  /// Mirrors Python Link.py:1027-1031, where `response_size` is
  /// set once and `response_transfer_size` accumulates across a segmented Resource.
  ///
  /// - Parameters:
  ///   - size: Response payload size in bytes, recorded only the first time it is supplied.
  ///   - transferSize: Bytes transferred so far.
  ///   - accumulate: When true, `transferSize` is added to any existing value; when false
  ///     it replaces it.
  func setResponseSizes(size: Int?, transferSize: Int?, accumulate: Bool) {
    stateLock.lock()
    defer { stateLock.unlock() }
    if let size, unsafeResponseSize == nil { unsafeResponseSize = size }
    if let transferSize {
      unsafeResponseTransferSize =
        accumulate ? (unsafeResponseTransferSize ?? 0) + transferSize : transferSize
    }
  }
  private var unsafeProgress: Double = 0
  /// Fraction of the response received so far.
  public var progress: Double {
    stateLock.lock()
    defer { stateLock.unlock() }
    return unsafeProgress
  }
  private var unsafeConcludedAt: Date?
  /// Time the request concluded, or `nil` while it is outstanding.
  public var concludedAt: Date? {
    stateLock.lock()
    defer { stateLock.unlock() }
    return unsafeConcludedAt
  }
  private var unsafeResponseConcludedAt: Date?
  /// Time the response finished arriving, or `nil` before then.
  public var responseConcludedAt: Date? {
    stateLock.lock()
    defer { stateLock.unlock() }
    return unsafeResponseConcludedAt
  }
  private var unsafeStatus: Status = .sent
  /// Current state of the request.
  public var status: Status {
    stateLock.lock()
    defer { stateLock.unlock() }
    return unsafeStatus
  }

  private var unsafeMetadata: MsgPack.Value?
  /// Metadata the responder sent alongside a file response, or `nil`.
  ///
  /// Only a file response carries it: Python passes the concluded resource's metadata
  /// into `response_received` (`Link.py:902-903`, `1437-1441`). `rngit` puts the fetch
  /// result code here (`Utilities/rngit/server.py:3001`).
  public var metadata: MsgPack.Value? {
    stateLock.lock()
    defer { stateLock.unlock() }
    return unsafeMetadata
  }

  private var timeoutItem: DispatchWorkItem?

  private var unsafeOnResponse: (@Sendable (Data, RequestReceipt) -> Void)?
  /// Called with the response payload when it arrives.
  public var onResponse: (@Sendable (Data, RequestReceipt) -> Void)? {
    get {
      stateLock.lock()
      defer { stateLock.unlock() }
      return unsafeOnResponse
    }
    set {
      // Replay-if-already-ready decided atomically with the assignment,
      // then fired outside the lock (closes the lost/double-callback window).
      stateLock.lock()
      unsafeOnResponse = newValue
      var replay: Data? = nil
      if case .ready(let d) = unsafeStatus { replay = d }
      stateLock.unlock()
      if let d = replay { newValue?(d, self) }
    }
  }
  private var unsafeOnFailed: (@Sendable (String, RequestReceipt) -> Void)?
  /// Called with a reason when the request fails.
  public var onFailed: (@Sendable (String, RequestReceipt) -> Void)? {
    get {
      stateLock.lock()
      defer { stateLock.unlock() }
      return unsafeOnFailed
    }
    set {
      stateLock.lock()
      unsafeOnFailed = newValue
      var replay: String? = nil
      if case .failed(let r) = unsafeStatus { replay = r }
      stateLock.unlock()
      if let r = replay { newValue?(r, self) }
    }
  }
  private var unsafeOnProgress: (@Sendable (Double, RequestReceipt) -> Void)?
  /// Called as the response transfer progresses.
  public var onProgress: (@Sendable (Double, RequestReceipt) -> Void)? {
    get {
      stateLock.lock()
      defer { stateLock.unlock() }
      return unsafeOnProgress
    }
    set {
      stateLock.lock()
      unsafeOnProgress = newValue
      stateLock.unlock()
    }
  }
  private var unsafeOnConclude: (@Sendable () -> Void)?
  /// Fires EXACTLY ONCE when the receipt concludes (ready OR failed), OUTSIDE
  /// `stateLock`.
  ///
  /// Link wires this to evict the receipt from `pendingRequests` so
  /// timed-out / failed requests are removed too (not only successful ones),
  /// bounding the dictionary. Wire-neutral: no packet is sent on conclusion.
  var onConclude: (@Sendable () -> Void)? {
    get {
      stateLock.lock()
      defer { stateLock.unlock() }
      return unsafeOnConclude
    }
    set {
      stateLock.lock()
      unsafeOnConclude = newValue
      stateLock.unlock()
    }
  }

  /// Creates a receipt tracking an outbound request.
  public convenience init(
    requestID: Data, path: String, requestSize: Int, timeout: TimeInterval? = nil,
    maxResponseSize: Int? = nil
  ) {
    self.init(
      requestID: requestID, path: path, requestSize: requestSize, timeout: timeout,
      maxResponseSize: maxResponseSize, sentAsResource: false)
  }

  /// Creates a receipt, holding the timeout of a request sent as a resource.
  ///
  /// `RequestReceipt.request_resource_concluded` starts the response timeout only when
  /// the request resource completes (`Link.py:1366-1379`). A request sent as a packet
  /// times out from the send.
  init(
    requestID: Data, path: String, requestSize: Int, timeout: TimeInterval?,
    maxResponseSize: Int?, sentAsResource: Bool
  ) {
    self.requestID = requestID
    self.path = path
    self.sentAt = Date()
    self.requestSize = requestSize
    self.maxResponseSize = maxResponseSize
    if sentAsResource {
      self.heldTimeout = timeout
    } else if let t = timeout {
      armTimeout(t)
    }
  }

  /// Response timeout a resource-sent request starts when its resource completes.
  private var heldTimeout: TimeInterval?

  private func armTimeout(_ t: TimeInterval) {
    let item = DispatchWorkItem { [weak self] in self?.timeoutFired() }
    timeoutItem = item
    DispatchQueue.global().asyncAfter(deadline: .now() + t, execute: item)
  }

  func markDelivered() {
    stateLock.lock()
    defer { stateLock.unlock() }
    guard case .sent = unsafeStatus else { return }
    unsafeStatus = .delivered
  }

  func updateProgress(_ p: Double) {
    stateLock.lock()
    // Don't move backwards out of a terminal state.
    switch unsafeStatus {
    case .ready, .failed:
      stateLock.unlock()
      return
    default: break
    }
    unsafeProgress = p
    unsafeStatus = .receiving(p)
    let cb = unsafeOnProgress
    stateLock.unlock()
    cb?(p, self)
  }

  /// The response has begun arriving as a Resource.
  ///
  /// Disarm the fixed request
  /// timeout: from here the ResourceTransfer's own watchdog governs the
  /// (possibly long) transfer, exactly as Python hands lifetime control to the
  /// Resource watchdog once the RequestReceipt enters RECEIVING (Link.py
  /// `RequestReceipt.response_resource_progress`). Without this, a response
  /// whose Resource takes longer than the request timeout to transfer—any
  /// real, multi-KB page over a slower/multi-hop mesh—is aborted mid-download
  /// by `timeoutFired()` even though it's progressing normally.
  ///
  /// Idempotent and safe to call repeatedly; a no-op once the receipt has
  /// concluded (ready/failed). Distinct from `updateProgress` so the request
  /// *send* path (a large outbound request resource) is unaffected—only an
  /// incoming response resource disarms the timeout.
  /// - Parameter advertisedSize: the response's advertised size in bytes, if
  ///   known. Python assigns `pending_request.response_size` from
  ///   `ResourceAdvertisement.read_size(packet)` as soon as the response
  ///   advertisement arrives (Link.py), which is what lets a caller's progress
  ///   callback render "x of y bytes" while the transfer is still running.
  ///   Without it `responseSize` stayed nil until the transfer concluded, so
  ///   anything reading it mid-transfer saw nothing.
  func beginReceivingResponse(advertisedSize: Int? = nil) {
    stateLock.lock()
    switch unsafeStatus {
    case .ready, .failed:
      stateLock.unlock()
      return
    default: break
    }
    timeoutItem?.cancel()
    timeoutItem = nil
    if let advertisedSize, unsafeResponseSize == nil { unsafeResponseSize = advertisedSize }
    unsafeStatus = .receiving(unsafeProgress)
    stateLock.unlock()
  }

  func deliverReady(_ data: Data, size: Int? = nil, metadata: MsgPack.Value? = nil) {
    stateLock.lock()
    // Only conclude once, from a non-terminal state.
    switch unsafeStatus {
    case .ready, .failed:
      stateLock.unlock()
      return
    default: break
    }
    timeoutItem?.cancel()
    timeoutItem = nil
    // Only overwrite when a size is supplied, so a value already recorded from a
    // response Resource advertisement survives conclusion.
    if let size { unsafeResponseSize = size }
    unsafeMetadata = metadata
    unsafeResponseConcludedAt = Date()
    unsafeConcludedAt = Date()
    unsafeProgress = 1.0
    unsafeStatus = .ready(data)
    let cb = unsafeOnResponse
    let conclude = unsafeOnConclude
    stateLock.unlock()
    cb?(data, self)
    conclude?()
  }

  func fail(_ reason: String) {
    stateLock.lock()
    // Only conclude once, from a non-terminal state (matches Python's guard;
    // don't overwrite a delivered .ready result with a late timeout).
    switch unsafeStatus {
    case .ready, .failed:
      stateLock.unlock()
      return
    default: break
    }
    timeoutItem?.cancel()
    timeoutItem = nil
    unsafeConcludedAt = Date()
    unsafeStatus = .failed(reason: reason)
    let cb = unsafeOnFailed
    let conclude = unsafeOnConclude
    stateLock.unlock()
    cb?(reason, self)
    conclude?()
  }

  /// Conclude this receipt because the response exceeded `maxResponseSize`.
  ///
  /// Mirrors Python's RNS 1.4.1 `RequestReceipt.response_rejected()`, which
  /// runs the *failed* callback path—a caller that set a size cap wants a
  /// failure, not a truncated success.
  ///
  /// Python guards on `SENT` or `DELIVERED` (RNS 1.5.5, `Link.py:1407-1408`), so a
  /// rejection for a receipt already `RECEIVING` or concluded fires nothing. A request
  /// sent as one packet stays `SENT` until its response arrives, which 1.5.4's
  /// `DELIVERED`-only guard left hanging. `fail()` alone accepts any non-terminal
  /// state, so the state check is explicit here.
  func responseRejected() {
    stateLock.lock()
    let awaitingResponse: Bool
    switch unsafeStatus {
    case .sent, .delivered: awaitingResponse = true
    default: awaitingResponse = false
    }
    stateLock.unlock()
    guard awaitingResponse else { return }
    fail("response exceeds maximum accepted size")
  }

  /// The resource carrying this request concluded (`Link.py:1366-1386`).
  ///
  /// A complete resource marks the request delivered and starts the response timeout
  /// from now. A failed one fails the receipt.
  func requestResourceConcluded(complete: Bool) {
    guard complete else { return fail("resource request transfer failed") }
    stateLock.lock()
    defer { stateLock.unlock() }
    guard case .sent = unsafeStatus else { return }
    unsafeStatus = .delivered
    if let t = heldTimeout { armTimeout(t) }
  }

  private func timeoutFired() {
    // fail() itself is guarded; calling it unconditionally is safe.
    fail("timeout")
  }

  /// True if the response has been fully received.
  public var isReady: Bool {
    if case .ready = status { return true }
    return false
  }

  /// True if the request failed or timed out.
  public var isFailed: Bool {
    if case .failed = status { return true }
    return false
  }

  /// The response data if status is `.ready`, otherwise nil.
  public var response: Data? {
    if case .ready(let d) = status { return d }
    return nil
  }

  /// Elapsed seconds from `sentAt` to when the response was received.
  public var responseTime: TimeInterval? {
    guard let r = responseConcludedAt else { return nil }
    return r.timeIntervalSince(sentAt)
  }
}

extension Link {

  /// Sends a request along `path`.
  ///
  /// A payload that fits the link MDU is sent as a single data packet; anything larger goes
  /// as a resource, matching `Link.request`. The request identifier is the truncated hash of
  /// the wire packet for the former and of the packed request for the latter.
  ///
  /// - Parameters:
  ///   - path: Request path registered on the remote destination.
  ///   - data: Request payload, or `nil` for a request that carries none.
  ///   - responseCallback: Called with the response payload when it arrives.
  ///   - failedCallback: Called with a reason when the request fails.
  ///   - progressCallback: Called as the response transfer progresses.
  ///   - timeout: Seconds to wait for a response. When the deadline elapses the receipt
  ///     transitions to `.failed` and `failedCallback` is called.
  ///   - maxResponseSize: Largest response accepted, in bytes.
  /// - Returns: A receipt tracking the request.
  /// - Throws: `LinkError` when the link cannot carry the request.
  @discardableResult
  public func request(
    path: String,
    data: Data? = nil,
    responseCallback: (@Sendable (Data, RequestReceipt) -> Void)? = nil,
    failedCallback: (@Sendable (String, RequestReceipt) -> Void)? = nil,
    progressCallback: (@Sendable (Double, RequestReceipt) -> Void)? = nil,
    timeout: TimeInterval? = nil,
    maxResponseSize: Int? = nil
  ) throws -> RequestReceipt {
    // Wrap raw bytes as msgpack .bytes in the outer array (backward compatible).
    let dataValue: MsgPack.Value = data.map { .bytes($0) } ?? .nil
    return try request(
      path: path, dataValue: dataValue,
      responseCallback: responseCallback, failedCallback: failedCallback,
      progressCallback: progressCallback, timeout: timeout,
      maxResponseSize: maxResponseSize)
  }

  /// Python-wire-compatible request: embeds `nativeValue` directly in the outer
  /// msgpack array, matching Python's `msgpack.packb([ts, pathHash, data])` format.
  ///
  /// Use this when talking to Python nodes (for example, LXMF propagation).
  @discardableResult
  public func request(
    path: String,
    nativeValue: MsgPack.Value,
    responseCallback: (@Sendable (Data, RequestReceipt) -> Void)? = nil,
    failedCallback: (@Sendable (String, RequestReceipt) -> Void)? = nil,
    progressCallback: (@Sendable (Double, RequestReceipt) -> Void)? = nil,
    timeout: TimeInterval? = nil,
    maxResponseSize: Int? = nil
  ) throws -> RequestReceipt {
    try request(
      path: path, dataValue: nativeValue,
      responseCallback: responseCallback, failedCallback: failedCallback,
      progressCallback: progressCallback, timeout: timeout,
      maxResponseSize: maxResponseSize)
  }

  @discardableResult
  private func request(
    path: String,
    dataValue: MsgPack.Value,
    responseCallback: (@Sendable (Data, RequestReceipt) -> Void)?,
    failedCallback: (@Sendable (String, RequestReceipt) -> Void)?,
    progressCallback: (@Sendable (Double, RequestReceipt) -> Void)?,
    timeout: TimeInterval?,
    maxResponseSize: Int?
  ) throws -> RequestReceipt {
    guard status == .active else { throw LinkError.notActive }

    let pathHash = Hashes.truncatedHash(Data(path.utf8))
    let body = MsgPack.encode(
      .array([
        .double(Date().timeIntervalSince1970),
        .bytes(pathHash),
        dataValue,
      ]))

    // Default timeout mirrors Python: rtt * TRAFFIC_TIMEOUT_FACTOR + RESPONSE_MAX_GRACE_TIME*1.125
    let effectiveTimeout: TimeInterval?
    if let t = timeout {
      effectiveTimeout = t
    } else if let rtt {
      effectiveTimeout = rtt * Link.trafficTimeoutFactor + Link.requestTimeoutGrace
    } else {
      effectiveTimeout = nil
    }

    // The link's negotiated MDU, not the base constant: Python decides packet-vs-Resource
    // on `self.mdu` (`Link.py:493`), which tracks the negotiated MTU. Same seam as
    // `bugs/016`—see `Resource.segmentSize(for:)`.
    guard body.count <= mdu else {
      // ---------------------------------------------------------------
      // Large-payload (Resource) path
      // Python uses truncated_hash(packed_request) here, so this port matches.
      // ---------------------------------------------------------------
      let requestID = Hashes.truncatedHash(body)

      let receipt = RequestReceipt(
        requestID: requestID,
        path: path,
        requestSize: body.count,
        timeout: effectiveTimeout,
        maxResponseSize: maxResponseSize,
        sentAsResource: true
      )
      if let cb = responseCallback { receipt.onResponse = cb }
      if let cb = failedCallback { receipt.onFailed = cb }
      if let cb = progressCallback { receipt.onProgress = cb }

      receipt.onConclude = { [weak self] in self?.evictPendingRequest(requestID) }
      stateLock.lock()
      pendingRequests[requestID] = receipt
      stateLock.unlock()

      let rt = ResourceTransfer(link: self)
      rt.onFailed = { [weak receipt] _, _ in receipt?.requestResourceConcluded(complete: false) }
      rt.onComplete = { [weak receipt] _ in receipt?.requestResourceConcluded(complete: true) }
      try rt.send(payload: body, requestID: requestID, isRequest: true, timeout: effectiveTimeout)

      return receipt
    }
    // ---------------------------------------------------------------
    // Small-packet path
    // Build the wire Packet first to compute request_id from its
    // hashable bytes (mirrors Python's getTruncatedHash).
    // Receipt is stored BEFORE send() so a synchronous loopback
    // transport can deliver the response without missing the lookup.
    // ---------------------------------------------------------------
    let (requestPacket, requestID) = try buildRequestPacket(body)

    let receipt = RequestReceipt(
      requestID: requestID,
      path: path,
      requestSize: body.count,
      timeout: effectiveTimeout,
      maxResponseSize: maxResponseSize
    )
    if let cb = responseCallback { receipt.onResponse = cb }
    if let cb = failedCallback { receipt.onFailed = cb }
    if let cb = progressCallback { receipt.onProgress = cb }

    // Store before sending—response may arrive synchronously. Evict on
    // conclusion (success OR timeout/failure) so the dictionary stays bounded.
    receipt.onConclude = { [weak self] in self?.evictPendingRequest(requestID) }
    stateLock.lock()
    pendingRequests[requestID] = receipt
    stateLock.unlock()

    try sendPrebuiltPacket(requestPacket)

    return receipt
  }

  // MARK: - Incoming request (responder side)

  /// Dispatch an incoming REQUEST packet to the registered handler.
  ///
  /// `requestID` must be the **wire-format** packet hash
  /// (`packet.truncatedPacketHash()`), which is what Link.receive()
  /// passes after extracting it from the raw Packet. This matches Python's
  /// `request_id = packet.getTruncatedHash()` so the response body sent
  /// back carries the id the initiator expects.
  func handleIncomingRequest(_ data: Data, requestID: Data) {
    guard case .array(let parts) = (try? MsgPack.decode(data)) ?? .nil,
      parts.count >= 3
    else { return }
    let requestedAt: Double = {
      if case .double(let t) = parts[0] { return t }
      if case .uint(let n) = parts[0] { return Double(n) }
      if case .int(let n) = parts[0] { return Double(n) }
      return 0
    }()
    guard case .bytes(let pathHash) = parts[1] else { return }
    // Re-encode parts[2] so bytes-based handlers receive msgpack bytes regardless of
    // whether the sender embedded the value natively (Python) or as bytes (old Swift).
    // A .nil parts[2] yields nil payload (matches Python's data=None).
    let rawValue = parts[2]
    let payload: Data? = {
      switch parts[2] {
      case .nil: return nil
      case .bytes(let b):  // old Swift: try decoding inner bytes first
        if let decoded = try? MsgPack.decode(Data(b)),
          case .nil = decoded
        {
          return nil
        }
        return Data(b)
      default: return MsgPack.encode(parts[2])
      }
    }()
    dispatchRequest(
      pathHash: pathHash, payload: payload, rawValue: rawValue,
      requestID: requestID, requestedAt: requestedAt)
  }

  /// Dispatches a received request to its handler and sends the response.
  ///
  /// Mirrors `Link.handle_request()`, including the allow policy check and the choice
  /// between a single packet and a resource for the response.
  ///
  /// - Parameters:
  ///   - pathHash: Truncated hash of the requested path.
  ///   - payload: Request payload as bytes, or `nil` when the request carried none.
  ///   - rawValue: The raw value from the incoming request frame. Passed to native
  ///     handlers and unused by byte handlers.
  ///   - requestID: Identifier the response is tagged with.
  ///   - requestedAt: Time the requester recorded for the request.
  func dispatchRequest(
    pathHash: Data, payload: Data?, rawValue: MsgPack.Value = .nil,
    requestID: Data, requestedAt: Double
  ) {
    guard let entry = destination.requestHandlers[pathHash] else { return }

    // Check allow policy (mirrors Python ALLOW_NONE/ALL/LIST).
    switch entry.allow {
    case .none:
      return
    case .all:
      break
    case .list:
      stateLock.lock()
      let rid = remoteIdentity
      stateLock.unlock()
      guard let remoteHash = rid?.hash,
        entry.allowedHashes.contains(remoteHash)
      else { return }
    }

    // The Resource payload for an over-MDU response is the SAME envelope as the
    // single-packet path: msgpack([request_id, response]). Mirrors Python
    // Link.handle_request (Link.py:848-852) which resources `packed_response =
    // umsgpack.packb([request_id, response])`, and its initiator-side
    // response_resource_concluded (Link.py:890-904) which unpacks exactly that.
    // Resourcing the bare response value instead sends an un-enveloped payload: a Python
    // fetcher's `unpackb([request_id, response])` throws on it, which surfaces as a timeout.
    //
    // The three handler kinds differ only in how they produce a response; what to do
    // with one is decided once, in `emitResponse`.
    let response: Destination.RequestResponse?
    if let generator = entry.responseGenerator {
      response = generator(pathHash, rawValue, requestID, self, requestedAt)
    } else if let native = entry.nativeHandler {
      response = native(pathHash, rawValue, requestID, self, requestedAt).map { .value($0) }
    } else {
      // Bytes handler: response wrapped as .bytes in the envelope.
      response = entry.handler(pathHash, payload, requestID, self, requestedAt)
        .map { .value(.bytes($0)) }
    }
    guard let response else { return }
    emitResponse(response, requestID: requestID, autoCompress: entry.autoCompress)
  }

  /// Send one response, as a packet, an enveloped resource, or a file resource.
  ///
  /// Python: `Link.handle_request`'s tail (`Link.py:844-852`). A file response is the
  /// one case that carries no `[request_id, response]` envelope—the request ID rides in
  /// the resource advertisement instead.
  private func emitResponse(
    _ response: Destination.RequestResponse, requestID: Data,
    autoCompress: Resource.AutoCompress
  ) {
    switch response {
    case .file(let url, let metadata):
      let packedMetadata = metadata.map { MsgPack.encode($0) }
      let rt = ResourceTransfer(link: self)
      do {
        try rt.send(
          file: url, metadata: packedMetadata, requestID: requestID, isResponse: true,
          autoCompress: autoCompress)
      } catch {
        // Python lets the exception escape `handle_request`, which answers nothing and
        // leaves the requester to time out. Answering with an empty body instead would
        // read as success.
        Reticulum.log(
          "Could not send file response for \(url.lastPathComponent): \(error)",
          level: .error)
      }

    case .value(let value):
      let responseBody = MsgPack.encode(.array([.bytes(requestID), value]))
      if responseBody.count <= mdu {
        _ = try? send(responseBody, context: .response)
      } else {
        let rt = ResourceTransfer(link: self)
        try? rt.send(
          payload: responseBody, requestID: requestID, isResponse: true,
          autoCompress: autoCompress)
      }
    }
  }

  // MARK: - Incoming response (initiator side)

  func handleIncomingResponse(_ data: Data) {
    guard case .array(let parts) = (try? MsgPack.decode(data)) ?? .nil,
      parts.count >= 2,
      case .bytes(let requestID) = parts[0]
    else { return }
    stateLock.lock()
    let receipt = pendingRequests.removeValue(forKey: requestID)
    stateLock.unlock()
    guard let receipt else { return }
    // Response data may be any msgpack value (Python sends native objects; old Swift sent bytes).
    // Re-encode as bytes so callbacks receive a consistent Data payload to decode.
    let responseData: Data
    switch parts[1] {
    case .bytes(let b): responseData = Data(b)  // already bytes (old Swift encoding)
    default: responseData = MsgPack.encode(parts[1])  // native value (Python encoding)
    }
    // RNS 1.4.1 `max_response_size`. Python measures
    // `len(umsgpack.packb(response_data)) - 2`—the response value re-encoded
    // as msgpack, less 2—and caps THAT, not the delivered payload. The two
    // differ: for a native value the delivered bytes are the encoding without
    // the -2, and for a `.bytes` response the delivered bytes omit the msgpack
    // bin header entirely. Measure Python's quantity explicitly rather than
    // reusing whatever `responseData` happens to be.
    //
    // The same quantity is what Python passes as both `response_size` and
    // `response_transfer_size` with `update_sizes=True` (Link.py:998-999), so
    // record it on the receipt too—rnx's `-d` "Transferred N bytes …
    // effective rate" line has nothing to report otherwise.
    let measuredSize = MsgPack.encode(parts[1]).count - 2
    if let cap = receipt.maxResponseSize, measuredSize > cap {
      Reticulum.log(
        "Rejected response with excessive size \(measuredSize) B on \(self)", level: .debug)
      receipt.responseRejected()
      return
    }
    let transferSize = max(0, measuredSize)
    receipt.setResponseSizes(size: transferSize, transferSize: transferSize, accumulate: false)
    receipt.deliverReady(responseData, size: transferSize)
  }

  // MARK: - Legacy stub (kept for call-site compatibility)

  /// No-op.
  ///
  /// REQUEST and RESPONSE contexts are now dispatched directly in
  /// `Link.receive()` using `packet.truncatedPacketHash()` for the request_id,
  /// matching Python's `packet.getTruncatedHash()` wire-compat semantics.
  func bindRequestDispatchIfNeeded() {}
}
