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

/// The channel message `Channel.py` defines: a string and the time it was created.
final class StringMessage: MessageBase {

  /// The message's text.
  var text = ""

  override class var typeID: UInt16 { 0x0101 }

  override func pack() throws -> Data {
    let created = UInt32(Date.now.timeIntervalSince1970)
    let timestamp = withUnsafeBytes(of: created.bigEndian) { Data($0) }
    return MsgPack.encode(.array([.string(text), .ext(type: -1, data: timestamp)]))
  }

  override func unpack(_ data: Data) throws {
    guard case .array(let fields) = try MsgPack.decode(data), fields.count == 2,
      case .string(let text) = fields[0], case .ext(type: -1, data: _) = fields[1]
    else { throw CocoaError(.coderReadCorrupt) }
    self.text = text
  }
}
