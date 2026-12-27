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

@testable import ReticulumSwift

/// Install a path the way the stack learns one, with its announce in the announce cache.
///
/// Python discards any `destination_table` entry whose announce can't be loaded
/// (`Transport.py:334-345`), so an entry with a made-up hash is neither persisted nor restored.
///
/// `transport.cacheDirectory` must be set. `Reticulum.start()` does that, and a bare `Transport()`
/// doesn't.
@discardableResult
func installPersistablePath(
  on transport: Transport,
  through interface: any Interface,
  hops: UInt8 = 1,
  aspect: String = "path",
  lastHeard: Date = Date(),
  expires: Date? = nil,
  identity: Identity = Identity(),
  ratchet: Data? = nil
) throws -> (destinationHash: Data, identity: Identity, announceHash: Data) {
  let destination = try Destination(
    identity: identity, direction: .in, kind: .single,
    appName: "persistfixture", aspects: [aspect])
  let announce = try Announce.make(for: destination)
  let announceHash = Hashes.fullHash(try announce.hashablePart())
  try transport.cacheAnnounce(announce, receivingInterfaceName: interface.name)

  transport.restore(
    path: Transport.PathEntry(
      destinationHash: destination.hash,
      nextHopInterface: interface,
      hops: hops,
      lastHeard: lastHeard,
      identityHash: identity.hash,
      expires: expires,
      cachedAnnounceHash: announceHash
    ), forDestination: destination.hash)
  transport.restore(identity: identity, forDestination: destination.hash)
  if let ratchet { transport.restore(ratchet: ratchet, forDestination: destination.hash) }

  return (destination.hash, identity, announceHash)
}
