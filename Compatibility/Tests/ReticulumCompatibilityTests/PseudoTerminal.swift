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
import ReticulumSwift

/// A serial cable to another process, which opens the other end at `path`.
final class PseudoTerminal: SerialPortTransport {

  /// The device file of the other end.
  let path: String

  var isOpen: Bool { true }
  var onTransportError: (@Sendable (any Error) -> Void)?

  private let end: FileHandle
  private let otherEnd: FileHandle

  /// Creates the cable.
  init() throws {
    var descriptor: Int32 = 0
    var otherDescriptor: Int32 = 0
    guard openpty(&descriptor, &otherDescriptor, nil, nil, nil) == 0 else {
      throw POSIXError(.ENXIO)
    }
    path = String(cString: ttyname(otherDescriptor))
    end = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    otherEnd = FileHandle(fileDescriptor: otherDescriptor, closeOnDealloc: true)
  }

  func open(
    port: String, baudRate: Int, dataBits: Int, parity: SerialParity, stopBits: Int
  ) throws {}

  func close() {
    end.readabilityHandler = nil
  }

  func write(_ data: Data) throws -> Int {
    try end.write(contentsOf: data)
    return data.count
  }

  func setReadCallback(_ callback: @escaping @Sendable (Data) -> Void) {
    end.readabilityHandler = { callback($0.availableData) }
  }
}
