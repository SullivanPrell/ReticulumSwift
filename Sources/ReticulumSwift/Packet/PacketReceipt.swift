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

/// Tracks delivery of a sent DATA packet and optionally validates an
/// explicit proof from the recipient.
///
/// Created automatically by `Transport.send(_:generateReceipt:)` for
/// DATA packets addressed to SINGLE destinations. Matches Python's
/// `RNS.PacketReceipt`.
public final class PacketReceipt: @unchecked Sendable {

  /// Delivery state of a sent packet.
  public enum Status: Sendable { case sent, delivered, failed, culled }

  // MARK: - Wire sizes

  /// Implicit proof: Ed25519 signature only (64 bytes).
  ///
  /// Python default.
  /// Mirrors Python `PacketReceipt.IMPL_LENGTH`.
  public static let implicitProofLength = Constants.signatureLength

  /// Explicit proof: full hash (32 bytes) + Ed25519 signature (64 bytes).
  ///
  /// Mirrors Python `PacketReceipt.EXPL_LENGTH`.
  public static let explicitProofLength = Constants.fullHashLength + Constants.signatureLength

  // MARK: - Properties

  /// Full 32-byte SHA-256 of the hashable packet bytes.
  public let packetHash: Data
  /// Truncated 16-byte hash used as the packet's identity on wire.
  public let truncatedHash: Data

  /// Time the packet was sent.
  public let sentAt: Date
  /// Time delivery concluded, or `nil` while it is outstanding.
  public var concludedAt: Date? { stateLock.withLock { unsafeConcludedAt } }
  /// Current delivery state.
  public var status: Status { stateLock.withLock { unsafeStatus } }
  /// Whether a proof for the packet has arrived.
  public var proved: Bool { stateLock.withLock { unsafeProved } }

  /// The inbound proof `Packet` that concluded this receipt, when the proof arrived as
  /// a packet rather than as bare bytes.
  ///
  /// Mirrors Python's `PacketReceipt.proof_packet` (Packet.py:411), which is likewise
  /// only populated by `validate_proof_packet` → `validate_proof(proof, proof_packet)`
  /// (Packet.py:427-431) and legitimately stays `None` otherwise. Its value to callers
  /// is the physical-layer metadata the receiving interface stamped on it—`rssi`,
  /// `snr`, `quality`—which `rnprobe` reports for a delivered probe.
  public var proofPacket: Packet? { stateLock.withLock { unsafeProofPacket } }

  /// Timeout interval in seconds.
  ///
  /// When `sentAt + timeout < now` the
  /// receipt transitions to `.failed` (or `.culled` when `timeout == -1`).
  public var timeout: TimeInterval {
    get { stateLock.withLock { unsafeTimeout } }
    set { stateLock.withLock { unsafeTimeout = newValue } }
  }

  /// The identity whose public key validates the proof signature.
  ///
  /// For outbound packets this is the remote destination's identity
  /// (public key only), looked up from `Transport.knownIdentities`.
  public var peerIdentity: Identity? {
    get { stateLock.withLock { unsafePeerIdentity } }
    set { stateLock.withLock { unsafePeerIdentity = newValue } }
  }

  private var unsafeConcludedAt: Date?
  private var unsafeStatus: Status = .sent
  private var unsafeProved = false
  private var unsafeProofPacket: Packet?
  private var unsafeTimeout: TimeInterval
  private var unsafePeerIdentity: Identity?

  /// Guards every `unsafe` property, so the terminal-state transition is check-and-set atomic
  /// and app threads read and set them while the jobs loop checks the receipt.
  ///
  /// Without this,
  /// `checkTimeout()` (jobs thread, under Transport.receiptsLock) races
  /// `validateExplicit/ImplicitProof` (receive thread) over `status`, allowing
  /// both a delivery and a timeout callback to fire. Self-contained: callbacks
  /// are always invoked OUTSIDE this lock, so it never nests with any other.
  private let stateLock = NSLock()

  /// Fires when the receipt is proved/delivered.
  ///
  /// If the proof already
  /// arrived before this callback was set (synchronous loopback), it
  /// is replayed immediately on assignment.
  private var unsafeOnDelivery: (@Sendable (PacketReceipt) -> Void)?
  /// Called when the packet is proved delivered.
  public var onDelivery: (@Sendable (PacketReceipt) -> Void)? {
    get {
      stateLock.lock()
      defer { stateLock.unlock() }
      return unsafeOnDelivery
    }
    set {
      // Set the callback and decide whether to replay atomically, then
      // fire outside the lock. This closes the window where a concurrent
      // markDelivered() and this assignment could each miss the other and
      // drop the callback entirely.
      stateLock.lock()
      unsafeOnDelivery = newValue
      let replay = (unsafeStatus == .delivered)
      stateLock.unlock()
      if replay { newValue?(self) }
    }
  }
  private var unsafeOnTimeout: (@Sendable (PacketReceipt) -> Void)?
  /// Called when no proof arrives before the timeout.
  public var onTimeout: (@Sendable (PacketReceipt) -> Void)? {
    get {
      stateLock.lock()
      defer { stateLock.unlock() }
      return unsafeOnTimeout
    }
    set {
      stateLock.lock()
      unsafeOnTimeout = newValue
      stateLock.unlock()
    }
  }

  // MARK: - Init

  /// Test-only convenience init for injecting a receipt without a full packet.
  init(testHash: Data) {
    self.packetHash = testHash
    self.truncatedHash = testHash.prefix(Constants.truncatedHashLength)
    self.sentAt = Date()
    self.unsafePeerIdentity = nil
    self.unsafeTimeout = 60
  }

  init(packetHash: Data, peerIdentity: Identity?, timeout: TimeInterval) {
    self.packetHash = packetHash
    self.truncatedHash = packetHash.prefix(Constants.truncatedHashLength)
    self.sentAt = Date()
    self.unsafePeerIdentity = peerIdentity
    self.unsafeTimeout = timeout
  }

  // MARK: - Timeout

  /// Whether the delivery timeout has elapsed.
  public var isTimedOut: Bool { sentAt.addingTimeInterval(timeout) < Date() }

  /// Check whether the receipt has timed out.
  ///
  /// Called periodically by
  /// the Transport jobs loop. Matches Python's `PacketReceipt.check_timeout`.
  func checkTimeout() {
    stateLock.lock()
    guard unsafeStatus == .sent, sentAt.addingTimeInterval(unsafeTimeout) < Date() else {
      stateLock.unlock()
      return
    }
    unsafeConcludedAt = Date()
    unsafeStatus = unsafeTimeout < 0 ? .culled : .failed
    let cb = unsafeOnTimeout
    unsafeOnTimeout = nil
    stateLock.unlock()
    DispatchQueue.global(qos: .utility).async { cb?(self) }
  }

  func cull() {
    stateLock.lock()
    defer { stateLock.unlock() }
    guard unsafeStatus == .sent else { return }
    unsafeConcludedAt = Date()
    unsafeStatus = .culled
  }

  // MARK: - Proof validation

  /// Validate an explicit proof: `[32-byte packet hash][64-byte sig]`.
  ///
  /// If the signature over the packet hash verifies against the
  /// destination's identity, marks the receipt delivered.
  /// Mirrors Python's `PacketReceipt.validate_proof` (EXPL_LENGTH branch).
  ///
  /// - Parameters:
  ///   - proof: The proof payload, a packet hash followed by a signature.
  ///   - packet: The inbound proof packet, when one is available. Recorded on
  ///     ``proofPacket`` so callers can read its physical-layer metadata, matching
  ///     `validate_proof(proof, proof_packet)`.
  /// - Returns: Whether the proof verified.
  @discardableResult
  func validateExplicitProof(_ proof: Data, packet: Packet? = nil) -> Bool {
    guard status == .sent else { return false }
    guard proof.count == PacketReceipt.explicitProofLength else { return false }
    let proofHash = proof.prefix(Constants.fullHashLength)
    let signature = proof.suffix(Constants.signatureLength)
    guard proofHash == packetHash else { return false }
    guard let identity = peerIdentity else { return false }
    guard identity.validate(signature: signature, for: packetHash) else { return false }
    return markDelivered(packet)
  }

  /// Validate an implicit proof: just a 64-byte Ed25519 signature over the
  /// packet hash.
  ///
  /// Mirrors Python's `PacketReceipt.validate_proof` (IMPL_LENGTH branch).
  ///
  /// Unlike explicit proofs, implicit proofs can't be pre-filtered by hash,
  /// so the caller must try this against every outstanding receipt.
  @discardableResult
  func validateImplicitProof(_ proof: Data, packet: Packet? = nil) -> Bool {
    guard status == .sent else { return false }
    guard proof.count == PacketReceipt.implicitProofLength else { return false }
    guard let identity = peerIdentity else { return false }
    guard identity.validate(signature: proof, for: packetHash) else { return false }
    return markDelivered(packet)
  }

  /// Conclude a receipt whose proof the owning `Link` has already validated.
  ///
  /// A link data packet's proof is signed with the link's ephemeral signing key, not with the
  /// destination identity, so `peerIdentity` can't verify it and only the `Link` holds
  /// `peerSigPub`. `Link.receive` checks the signature and calls this; the check isn't
  /// skipped, it happens one layer up (`bugs/014`).
  @discardableResult
  func markDeliveredByLinkProof(_ packet: Packet? = nil) -> Bool {
    markDelivered(packet)
  }

  /// Atomic terminal-state commit.
  ///
  /// Returns `true` iff this call won the race
  /// (transitioned from `.sent` to `.delivered`); a loser returns `false`
  /// without firing a callback. The delivery callback fires outside the lock.
  @discardableResult
  private func markDelivered(_ packet: Packet? = nil) -> Bool {
    stateLock.lock()
    guard unsafeStatus == .sent else {
      stateLock.unlock()
      return false
    }
    unsafeStatus = .delivered
    unsafeProved = true
    // Assigned under the same lock as the terminal transition, so a reader that has
    // seen `.delivered` always receives the matching proof packet.
    unsafeProofPacket = packet
    unsafeConcludedAt = Date()
    let cb = unsafeOnDelivery
    unsafeOnDelivery = nil
    stateLock.unlock()
    DispatchQueue.global(qos: .utility).async { cb?(self) }
    return true
  }

  // MARK: - RTT

  /// Round-trip time from send to proof, or nil if not yet delivered.
  public var rtt: TimeInterval? {
    guard let concluded = concludedAt else { return nil }
    return concluded.timeIntervalSince(sentAt)
  }

  // MARK: - Python-compatible getter/setter methods

  /// Returns the RTT in seconds.
  ///
  /// Mirrors Python `PacketReceipt.get_rtt()`.
  public func getRtt() -> TimeInterval? { rtt }

  /// Returns whether the receipt has timed out.
  ///
  /// Mirrors Python `PacketReceipt.is_timed_out()`.
  public func isTimedOutMethod() -> Bool { isTimedOut }

  /// Sets the timeout.
  ///
  /// Mirrors Python `PacketReceipt.set_timeout(timeout)`.
  public func setTimeout(_ t: TimeInterval) { timeout = t }

  /// Sets the delivery callback.
  ///
  /// Mirrors Python `PacketReceipt.set_delivery_callback(callback)`.
  public func setDeliveryCallback(_ cb: @escaping @Sendable (PacketReceipt) -> Void) {
    onDelivery = cb
  }

  /// Sets the timeout callback.
  ///
  /// Mirrors Python `PacketReceipt.set_timeout_callback(callback)`.
  public func setTimeoutCallback(_ cb: @escaping @Sendable (PacketReceipt) -> Void) {
    onTimeout = cb
  }

  /// Returns the receipt status.
  ///
  /// Mirrors Python `PacketReceipt.get_status()`.
  public func getStatus() -> Status { status }

  /// Returns the full 32-byte SHA-256 packet hash.
  ///
  /// Mirrors Python `PacketReceipt.get_hash()`.
  public func getHash() -> Data { packetHash }

  /// Returns whether the remote destination proved the receipt.
  ///
  /// Mirrors Python `PacketReceipt.get_proved()`.
  public func getProved() -> Bool { proved }

  /// Returns the time the packet was sent.
  ///
  /// Mirrors Python `PacketReceipt.sent_at` (direct attribute access in Python).
  public func getSentAt() -> Date { sentAt }

  /// Returns the time the receipt was concluded (delivered or timed out), or nil.
  ///
  /// Mirrors Python `PacketReceipt.concluded_at`.
  public func getConcludedAt() -> Date? { concludedAt }
}
