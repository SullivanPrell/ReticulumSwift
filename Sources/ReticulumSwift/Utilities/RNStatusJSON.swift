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

/// `json.dumps`-compatible serialisation for `rnstatus -j`.
///
/// Python reference: `RNS/Utilities/rnstatus.py:343-359` (stats) and
/// `rnstatus.py:187-193` (discovered interfaces).
///
/// Foundation's `JSONSerialization` can't preserve dictionary key order, and `-j` output
/// *is* ordered. Python emits the stats dict in insertion order (`interfaces`, `rxb`,
/// `txb`, `rxs`, `txs`, the optional transport block, then `rss` last). So this is a small
/// hand-rolled encoder over ``MsgPack/Value``, which already carries its map pairs in wire
/// order.
///
/// Defaults matched to `json.dumps`: `", "` and `": "` separators, `null` for nil,
/// lowercase booleans, `\uXXXX` escaping for non-ASCII (`ensure_ascii=True`) and
/// shortest-round-trip float reprs.
public enum RNStatusJSON {

  // MARK: - bytes → hex normalisation

  /// Python: the two-pass loop at rnstatus.py:346-355.
  ///
  /// Converts every top-level `bytes` value (`transport_id`, `network_id`,
  /// `probe_responder`) and every `bytes` value one level inside an array-valued key
  /// (`interfaces` → `hash`, `ifac_signature`, `parent_interface_hash`) to undelimited
  /// lowercase hex. Values nested deeper are left alone. Python would raise a
  /// `TypeError` out of `json.dumps` for those.
  public static func normaliseStats(_ value: MsgPack.Value) -> MsgPack.Value {
    guard case .map(let pairs) = value else { return value }
    let converted: [(MsgPack.Value, MsgPack.Value)] = pairs.map { key, element in
      if case .bytes(let raw) = element {
        return (key, .string(RNSUtilities.hexrep(raw, delimit: false)))
      }
      if case .array(let items) = element {
        return (key, .array(items.map(normaliseInnerMap)))
      }
      return (key, element)
    }
    return .map(converted)
  }

  /// Python: rnstatus.py:189-191: every `bytes` value in each discovery entry
  /// becomes undelimited hex.
  ///
  /// In practice only `stamp` and `discovery_hash` are bytes;
  /// `transport_id` / `network_id` are already hex strings on disk.
  public static func normaliseDiscovered(_ value: MsgPack.Value) -> MsgPack.Value {
    guard case .array(let items) = value else { return value }
    return .array(items.map(normaliseInnerMap))
  }

  private static func normaliseInnerMap(_ value: MsgPack.Value) -> MsgPack.Value {
    guard case .map(let pairs) = value else { return value }
    return .map(
      pairs.map { key, element in
        if case .bytes(let raw) = element {
          return (key, .string(RNSUtilities.hexrep(raw, delimit: false)))
        }
        return (key, element)
      })
  }

  // MARK: - Discovered entries → msgpack

  /// One discovery entry as a msgpack map, in the order Python's `rnstatus -d -j` prints it.
  ///
  /// That's the persisted order (`DiscoveredInterfaceInfo/persistedPairs()`) followed by
  /// the `status` and `status_code` that `list_discovered_interfaces` adds
  /// (`Discovery.py:565-569`).
  ///
  /// An entry persisted by RNS 1.5.4 or earlier has no `impl_name` or `version` key, and
  /// Python prints none. This port can't tell absent from nil, so it prints both as null.
  public static func msgpackValue(for info: DiscoveredInterfaceInfo) -> MsgPack.Value {
    var pairs = info.persistedPairs()
    if let status = info.status { pairs.append((.string("status"), .string(status))) }
    if let code = info.statusCode { pairs.append((.string("status_code"), .int(Int64(code)))) }
    return .map(pairs)
  }

  /// `-d -j`: the normalised array of entries, on one line.
  ///
  /// The caller supplies the leading blank line (rnstatus.py:185).
  public static func encodeDiscovered(_ interfaces: [DiscoveredInterfaceInfo]) -> String {
    encode(normaliseDiscovered(.array(interfaces.map(msgpackValue(for:)))))
  }

  // MARK: - Encoder

  /// Serialise in map order, matching `json.dumps(obj)` with its default separators.
  public static func encode(_ value: MsgPack.Value) -> String {
    var out = ""
    write(value, into: &out)
    return out
  }

  private static func write(_ value: MsgPack.Value, into out: inout String) {
    switch value {
    case .nil: out += "null"
    case .bool(let b): out += b ? "true" : "false"
    case .int(let n): out += "\(n)"
    case .uint(let n): out += "\(n)"
    case .double(let d): out += float(d)
    case .string(let s): writeString(s, into: &out)
    case .bytes(let d), .ext(_, let d):
      // Unreachable after normalisation; Python would raise TypeError here.
      writeString(RNSUtilities.hexrep(d, delimit: false), into: &out)
    case .array(let items):
      out += "["
      for (index, item) in items.enumerated() {
        if index > 0 { out += ", " }
        write(item, into: &out)
      }
      out += "]"
    case .map(let pairs):
      out += "{"
      for (index, pair) in pairs.enumerated() {
        if index > 0 { out += ", " }
        // json.dumps stringifies non-string keys; every RNS map is string-keyed.
        if case .string(let key) = pair.0 {
          writeString(key, into: &out)
        } else {
          writeString(RNStatusRenderer.pythonStr(pair.0), into: &out)
        }
        out += ": "
        write(pair.1, into: &out)
      }
      out += "}"
    }
  }

  /// Python `json.encoder`: `Infinity` / `-Infinity` / `NaN` are emitted bare (they're
  /// not valid JSON, but `json.dumps` produces them unless `allow_nan=False`).
  private static func float(_ value: Double) -> String {
    if value.isNaN { return "NaN" }
    if value.isInfinite { return value < 0 ? "-Infinity" : "Infinity" }
    return "\(value)"
  }

  /// `json.dumps` with `ensure_ascii=True`: escape quotes, backslash, control characters
  /// and everything above U+007F, using surrogate pairs beyond the BMP.
  private static func writeString(_ value: String, into out: inout String) {
    out += "\""
    for scalar in value.unicodeScalars {
      switch scalar {
      case "\"": out += "\\\""
      case "\\": out += "\\\\"
      case "\n": out += "\\n"
      case "\r": out += "\\r"
      case "\t": out += "\\t"
      case "\u{08}": out += "\\b"
      case "\u{0C}": out += "\\f"
      default:
        if scalar.value < 0x20 || scalar.value > 0x7E {
          if scalar.value > 0xFFFF {
            let base = scalar.value - 0x10000
            let high = 0xD800 + (base >> 10)
            let low = 0xDC00 + (base & 0x3FF)
            unsafe out += String(format: "\\u%04x\\u%04x", high, low)
          } else {
            unsafe out += String(format: "\\u%04x", scalar.value)
          }
        } else {
          out.unicodeScalars.append(scalar)
        }
      }
    }
    out += "\""
  }
}
