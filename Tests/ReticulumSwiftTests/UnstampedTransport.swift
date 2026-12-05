//===----------------------------------------------------------------------===//
// Copyright (c) 2026 ReticulumSwift contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

@testable import ReticulumSwift

extension Transport {
  /// A transport that neither stamps nor enforces stamps, and announces synchronously.
  ///
  /// RNS 1.6.1 stamps announces and path requests by default (`Transport.py:194-195`), which
  /// grinds a destination stamp on a background queue before the first announce leaves, and
  /// 1.6.2 enforces stamps and stamps every link request. Tests about routing rather than
  /// stamps use this transport so their announces arrive before the next line runs.
  static func unstamped() -> Transport {
    let transport = Transport.unenforced()
    transport.stamps.stampDestinations = false
    transport.stamps.stampPRs = false
    return transport
  }

  /// A transport on RNS 1.6.1's stamp defaults, for tests that feed it hand-built unstamped
  /// announces and path requests and are about routing rather than enforcement.
  static func unenforced() -> Transport {
    let transport = Transport()
    transport.stamps = .unenforced
    return transport
  }
}

extension StampSettings {
  /// RNS 1.6.1's stamp defaults.
  ///
  /// Stamps are checked and emitted but not enforced, and link requests are stamped only to a
  /// destination that announced a cost. 1.6.2 turns all three on (`Transport.py:192-197`).
  static var unenforced: StampSettings {
    var stamps = StampSettings()
    stamps.enforced = false
    stamps.lrEnforced = false
    stamps.alwaysStampLRs = false
    return stamps
  }
}
