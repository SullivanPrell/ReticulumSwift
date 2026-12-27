//===----------------------------------------------------------------------===//
// Copyright (c) 2026 ReticulumSwift contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import Dispatch

extension DispatchSourceProtocol {

  /// Discard a dispatch source that was created but never started.
  ///
  /// A source from `DispatchSource.make…Source` starts suspended, and libdispatch traps when the
  /// last reference to a suspended object is released, even after `cancel()`:
  ///
  ///     BUG IN CLIENT OF LIBDISPATCH: Release of a suspended object
  ///
  /// So an abandoned source must be resumed after it's canceled. `resume()` after `cancel()`
  /// delivers no events.
  ///
  /// Use this, not `cancel()`, wherever code creates a source and then decides not to install it,
  /// such as when a concurrent `stop()` arrives. `DispatchSourceDiscardTests` checks every site.
  func cancelUnstarted() {
    cancel()
    // Clears the initial suspension so the release below is legal. Not redundant: without
    // it this whole function is the crash.
    resume()
  }
}
