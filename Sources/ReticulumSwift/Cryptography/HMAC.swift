//===----------------------------------------------------------------------===//
// Copyright (c) 2026 ReticulumSwift contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import CommonCrypto
import Foundation

/// HMAC-SHA256 authentication and constant-time verification.
public enum HMACSHA256 {
  /// Returns the HMAC-SHA256 of `data` under `key`.
  public static func authenticate(_ data: Data, key: Data) -> Data {
    // CommonCrypto: CryptoKit's per-call setup costs more than the hash at packet sizes.
    var mac = Data(count: Int(CC_SHA256_DIGEST_LENGTH))
    unsafe mac.withUnsafeMutableBytes { mac in
      unsafe data.withUnsafeBytes { data in
        unsafe key.withUnsafeBytes { key in
          unsafe CCHmac(
            CCHmacAlgorithm(kCCHmacAlgSHA256), key.baseAddress, key.count, data.baseAddress,
            data.count, mac.baseAddress)
        }
      }
    }
    return mac
  }

  /// Returns whether `expected` is the HMAC-SHA256 of `data` under `key`.
  public static func verify(_ data: Data, key: Data, expected: Data) -> Bool {
    let computed = authenticate(data, key: key)
    return constantTimeEquals(computed, expected)
  }

  /// Constant-time byte comparison.
  ///
  /// Avoids timing-channel leaks during
  /// HMAC verification.
  public static func constantTimeEquals(_ a: Data, _ b: Data) -> Bool {
    guard a.count == b.count else { return false }
    var diff: UInt8 = 0
    for i in 0..<a.count { diff |= a[a.startIndex + i] ^ b[b.startIndex + i] }
    return diff == 0
  }
}
