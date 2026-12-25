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

/// Splits a packet into the fragments ble-reticulum sends, one per GATT write or notification.
///
/// Each fragment is a type (1 byte), a sequence number (2) and the fragment count (2), all
/// big-endian, then data (`BLEFragmentation.py`, ble-reticulum 0.2.3).
enum BLEFragmenter {
  static let headerSize = 5

  /// Splits `packet` into fragments of at most `capacity` bytes, header included.
  static func fragments(of packet: Data, capacity: Int) -> [Data] {
    var payload = max(capacity, 20) - headerSize
    // Python takes any 16-byte write as an identity handshake (`BLEInterface.py:1198`), so a
    // fragment that long would be lost.
    let handshakePayload = 16 - headerSize
    while payload == handshakePayload || packet.count % payload == handshakePayload {
      payload -= 1
    }
    let total = (packet.count + payload - 1) / payload
    return (0..<total).map { sequence in
      let type: UInt8 = sequence == 0 ? 1 : sequence == total - 1 ? 3 : 2
      let header = Data([
        type, UInt8(sequence >> 8), UInt8(sequence & 0xFF), UInt8(total >> 8), UInt8(total & 0xFF),
      ])
      return header + packet.dropFirst(sequence * payload).prefix(payload)
    }
  }
}

/// Rebuilds packets from one peer's fragments.
///
/// GATT delivers a connection's writes and notifications in order, so a gap means the rest of
/// the packet is lost.
struct BLEReassembler {
  /// A packet at the Reticulum MTU with the longest IFAC, 64 bytes.
  private static let maximumPacketLength = Constants.mtu + 64

  private var packet = Data()
  private var nextSequence = 0
  private var total = 0

  /// Returns the packet that `fragment` completes, or `nil`.
  mutating func receive(_ fragment: Data) -> Data? {
    let bytes = [UInt8](fragment)
    guard bytes.count > BLEFragmenter.headerSize, (1...3).contains(bytes[0]) else { return nil }
    let sequence = Int(bytes[1]) << 8 | Int(bytes[2])
    let count = Int(bytes[3]) << 8 | Int(bytes[4])
    if sequence == 0 {
      packet = Data()
      nextSequence = 0
      total = count
    }
    guard sequence < count, count == total, sequence == nextSequence,
      packet.count + bytes.count - BLEFragmenter.headerSize <= Self.maximumPacketLength
    else {
      total = 0
      return nil
    }
    packet += bytes.dropFirst(BLEFragmenter.headerSize)
    nextSequence += 1
    guard nextSequence == total else { return nil }
    total = 0
    return packet
  }
}
