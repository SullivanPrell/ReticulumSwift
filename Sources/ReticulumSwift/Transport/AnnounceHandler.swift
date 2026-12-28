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

/// Protocol for objects that want to be notified of incoming announces.
///
/// Mirrors Python's announce handler contract: the handler exposes an optional
/// `aspectFilter` string (for example, `"lxmf.delivery"`) and a
/// `receivedAnnounce` callback. When `aspectFilter` is non-nil, Transport
/// computes the expected destination hash for that app/aspect combination
/// paired with the announcing identity and only calls the handler when the
/// hashes match, matching Python's `Transport._announce_handlers` dispatch
/// logic exactly.
public protocol AnnounceHandler: AnyObject {
  /// If non-nil, only announces whose destination hash matches
  /// `Destination.computeHash` for this filter + the announcing identity
  /// is dispatched. A nil filter receives every announce.
  var aspectFilter: String? { get }

  /// Set to `true` to also receive announces that are path responses.
  /// When `false` (the default), path-response announces are filtered out.
  /// Mirrors Python's optional `receive_path_responses` attribute.
  var receivePathResponses: Bool { get }

  /// While `true`, Transport skips this handler. Mirrors the `paused` attribute RNS 1.6.0
  /// gives every handler (`Transport.py:2769`, `3229`).
  var paused: Bool { get }

  /// Called when a matching announce arrives. Mirrors Python's
  /// `received_announce(destination_hash, announced_identity, app_data, announce_packet_hash, is_path_response)`.
  ///
  /// - Parameters:
  ///   - destinationHash: 16-byte truncated hash of the announced destination.
  ///   - identity: The announcing identity (public key only).
  ///   - appData: Optional app data attached to the announce.
  ///   - announcePacketHash: 4-byte truncated hash of the announce packet itself.
  ///   - isPathResponse: True when the announce arrived in response to a path request.
  func receivedAnnounce(
    destinationHash: Data, identity: Identity, appData: Data?,
    announcePacketHash: Data, isPathResponse: Bool)

  /// Called in place of the longer callback when a handler doesn't implement that one.
  func receivedAnnounce(
    destinationHash: Data, identity: Identity, appData: Data?, isPathResponse: Bool)

  /// Called in place of the longer callbacks when a handler implements neither.
  func receivedAnnounce(destinationHash: Data, identity: Identity, appData: Data?)
}

// The members below are default implementations of documented protocol requirements.
// swift-format-ignore: AllPublicDeclarationsHaveDocumentation
extension AnnounceHandler {
  // Default: don't filter path-response announces (handlers opt in by overriding to true).
  public var receivePathResponses: Bool { false }
  public var paused: Bool { false }

  // Backwards-compatible shim: if the full signature isn't overridden,
  // fall back through the chain to the no-arg baseline.
  public func receivedAnnounce(
    destinationHash: Data, identity: Identity, appData: Data?,
    announcePacketHash: Data, isPathResponse: Bool
  ) {
    receivedAnnounce(
      destinationHash: destinationHash, identity: identity,
      appData: appData, isPathResponse: isPathResponse)
  }
  public func receivedAnnounce(
    destinationHash: Data, identity: Identity, appData: Data?, isPathResponse: Bool
  ) {
    receivedAnnounce(destinationHash: destinationHash, identity: identity, appData: appData)
  }
  public func receivedAnnounce(destinationHash: Data, identity: Identity, appData: Data?) {}
}
