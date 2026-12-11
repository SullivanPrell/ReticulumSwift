//===----------------------------------------------------------------------===//
// Copyright (c) 2026 ReticulumSwift contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import Synchronization

/// The values a callback delivers, for a test to await in order.
final class Inbox<Value: Sendable>: Sendable {
  private let values = Mutex<[Value]>([])

  /// Whether every value has been removed.
  var isEmpty: Bool { values.withLock(\.isEmpty) }

  /// Adds a value.
  func put(_ value: Value) {
    values.withLock { $0.append(value) }
  }

  /// Removes the oldest value, waiting for one to arrive.
  func next() async throws -> Value {
    try await eventually { values.withLock { $0.isEmpty ? nil : $0.removeFirst() } }
  }
}
