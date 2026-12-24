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

/// RFC 8032 deterministic Ed25519 signing.
///
/// Python RNS checks an IFAC code by signing again and comparing, so each signature must come
/// out the same. CryptoKit's Ed25519 mixes in random bytes, so it can't be used there.
public enum DeterministicEd25519 {
  /// Returns the 64-byte signature of `message` under a 32-byte `seed`.
  public static func sign(_ message: Data, seed: Data) -> Data {
    Sodium.sign(message, seed: seed, publicKey: publicKey(forSeed: seed))
  }

  /// Returns the 32-byte Ed25519 public key for a 32-byte `seed`.
  public static func publicKey(forSeed seed: Data) -> Data { Sodium.signingPublicKey(seed: seed) }
}
