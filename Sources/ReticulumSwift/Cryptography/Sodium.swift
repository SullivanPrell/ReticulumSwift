//===----------------------------------------------------------------------===//
// Copyright (c) 2026 ReticulumSwift contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import Clibsodium
import Foundation

/// Curve25519 operations on libsodium, over raw key bytes.
///
/// libsodium is faster than CryptoKit at these, and its Ed25519 signatures are deterministic, as
/// Python's are. Hashing, HMAC, AES and random bytes stay on Apple's libraries, which are faster.
enum Sodium {
  enum SodiumError: Error { case invalidKey }

  /// Whether libsodium has set itself up, which it must before any other call.
  private static let isReady = sodium_init() >= 0

  /// Returns the Ed25519 public key of a 32-byte `seed`.
  static func signingPublicKey(seed: Data) -> Data {
    precondition(isReady && seed.count == 32, "Ed25519 seed must be exactly 32 bytes")
    var publicKey = [UInt8](repeating: 0, count: 32)
    var secretKey = [UInt8](repeating: 0, count: 64)
    unsafe crypto_sign_seed_keypair(&publicKey, &secretKey, [UInt8](seed))
    return Data(publicKey)
  }

  /// Returns the Ed25519 signature of `message`.
  ///
  /// `publicKey` must be the one `seed` gives: signing under another reveals the private key.
  static func sign(_ message: Data, seed: Data, publicKey: Data) -> Data {
    precondition(isReady && seed.count == 32 && publicKey.count == 32)
    var signature = [UInt8](repeating: 0, count: 64)
    unsafe crypto_sign_detached(
      &signature, nil, [UInt8](message), UInt64(message.count), [UInt8](seed + publicKey))
    return Data(signature)
  }

  /// Returns whether `signature` is a valid Ed25519 signature of `message` under `publicKey`.
  static func isValidSignature(_ signature: Data, for message: Data, publicKey: Data) -> Bool {
    guard isReady, signature.count == 64, publicKey.count == 32 else { return false }
    return unsafe crypto_sign_verify_detached(
      [UInt8](signature), [UInt8](message), UInt64(message.count), [UInt8](publicKey)) == 0
  }

  /// Returns the X25519 public key of a 32-byte `privateKey`.
  static func agreementPublicKey(privateKey: Data) -> Data {
    precondition(isReady && privateKey.count == 32, "X25519 key must be exactly 32 bytes")
    var publicKey = [UInt8](repeating: 0, count: 32)
    unsafe crypto_scalarmult_base(&publicKey, [UInt8](privateKey))
    return Data(publicKey)
  }

  /// Returns the X25519 shared secret.
  ///
  /// Throws for a key of the wrong length, or a low-order `publicKey`, as Python's `exchange` does.
  static func sharedSecret(privateKey: Data, publicKey: Data) throws -> Data {
    guard isReady, privateKey.count == 32, publicKey.count == 32 else {
      throw SodiumError.invalidKey
    }
    var secret = [UInt8](repeating: 0, count: 32)
    guard unsafe crypto_scalarmult(&secret, [UInt8](privateKey), [UInt8](publicKey)) == 0 else {
      throw SodiumError.invalidKey
    }
    return Data(secret)
  }
}
