//===----------------------------------------------------------------------===//
// Copyright (c) 2026 ReticulumSwift contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import XCTest

@testable import ReticulumSwift

/// The parser reads and applies every key that the example config emits.
///
/// An absent key fails visibly, but an advertised key that's ignored doesn't. The key list is
/// derived from `RNSConfigTemplates`, so a key added to a template is always checked.
final class ConfigTemplateRoundTripTests: XCTestCase {

  // MARK: - Extracting what the templates actually emit

  /// One `key = value` line in a template, with the section it belongs to.
  private struct TemplateKey: Hashable {
    let section: String  // "reticulum", "logging", or "" for an interface subsection
    let key: String
    var qualified: String { section.isEmpty ? "interface.\(key)" : "\(section).\(key)" }
  }

  /// Every `key = value` the two templates emit, commented or not.
  ///
  /// A commented directive in an example config documents a supported control that a user can
  /// uncomment, so it counts.
  private func templateKeys() -> (
    top: Set<TemplateKey>, interface: Set<String>,
    interfaceTypes: Set<String>
  ) {
    var top: Set<TemplateKey> = []
    var interface: Set<String> = []
    var types: Set<String> = []

    for blob in [RNSConfigTemplates.exampleConfig, RNSConfigTemplates.defaultConfig] {
      var section = ""
      var inInterfaceBlock = false

      for rawLine in blob.components(separatedBy: .newlines) {
        // A commented directive is still a directive; strip the marker, not the line.
        let line = rawLine.trimmingCharacters(in: .whitespaces)
          .drop(while: { $0 == "#" })
          .trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { continue }

        if line.hasPrefix("[[") && line.hasSuffix("]]") {
          inInterfaceBlock = true
          continue
        }
        if line.hasPrefix("[") && line.hasSuffix("]") {
          section = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
          inInterfaceBlock = false
          continue
        }

        guard let eq = line.range(of: "=") else { continue }
        let key = String(line[line.startIndex..<eq.lowerBound])
          .trimmingCharacters(in: .whitespaces).lowercased()
        let value = String(line[eq.upperBound...]).trimmingCharacters(in: .whitespaces)
        // Prose that happens to contain "=" isn't a directive.
        guard !key.isEmpty, key.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" })
        else { continue }

        if inInterfaceBlock {
          if key == "type" { types.insert(value) } else { interface.insert(key) }
        } else if !section.isEmpty {
          top.insert(TemplateKey(section: section, key: key))
        }
      }
    }
    return (top, interface, types)
  }

  // MARK: - The primary gate: nothing emitted is discarded

  /// Every top-level key either template emits must be one the parser recognizes.
  ///
  /// This is the assertion with no coverage hole in it: the parser reports what it discarded,
  /// so a key nobody thought to probe still fails here.
  func testTemplatesEmitNoKeyTheParserDiscards() {
    var discarded: [String] = []

    for (label, blob) in [
      ("example", RNSConfigTemplates.exampleConfig),
      ("default", RNSConfigTemplates.defaultConfig),
    ] {
      // Parse the template with every commented directive uncommented, so the documented
      // controls are exercised as a user who uncomments them would exercise them.
      let uncommented = blob.components(separatedBy: .newlines).map { line -> String in
        let stripped = line.trimmingCharacters(in: .whitespaces)
        guard stripped.hasPrefix("#") else { return line }
        let body = stripped.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
        // Only uncomment things that are actually `key = value` directives.
        guard let eq = body.range(of: "="),
          case let key = String(body[body.startIndex..<eq.lowerBound])
            .trimmingCharacters(in: .whitespaces),
          !key.isEmpty,
          key.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" })
        else { return line }
        return body
      }.joined(separator: "\n")

      for key in ReticulumConfig.parse(uncommented).unrecognisedKeys
      where Self.ignoredByPython[key] == nil {
        discarded.append("  \(key)  (\(label) config)")
      }
    }

    XCTAssertTrue(
      discarded.isEmpty,
      """
      \(discarded.count) key(s) the port's own config templates emit are silently \
      discarded by its parser:
      \(discarded.sorted().joined(separator: "\n"))
      Each is a control the generated config advertises and the daemon ignores. An
      operator who sets one gets no error, no warning and no effect. Either the parser
      reads it, or it stops being emitted (design D8).
      """)
  }

  // MARK: - Reading isn't applying

  /// A key the parser recognizes must also have an effect: a config that sets it must parse to a
  /// different result from one that doesn't.
  func testEveryTopLevelTemplateKeyChangesTheParsedResult() {
    var inert: [String] = []
    var unprobed: [String] = []

    for templateKey in templateKeys().top.sorted(by: { $0.qualified < $1.qualified }) {
      guard let probe = Self.probes[templateKey.qualified] else {
        unprobed.append("  \(templateKey.qualified)")
        continue
      }
      guard case .value(let probeValue) = probe else { continue }
      if Self.ignoredByPython[templateKey.qualified] != nil { continue }

      let baseline = ReticulumConfig.parse("[\(templateKey.section)]\n")
      let probed = ReticulumConfig.parse(
        "[\(templateKey.section)]\n\(templateKey.key) = \(probeValue)\n")

      if Self.dump(baseline, section: templateKey.section)
        == Self.dump(probed, section: templateKey.section)
      {
        inert.append("  \(templateKey.qualified) = \(probeValue)")
      }
    }

    XCTAssertTrue(
      unprobed.isEmpty,
      """
      \(unprobed.count) template key(s) have no probe value in this test:
      \(unprobed.joined(separator: "\n"))
      A key the templates emit that nothing here exercises is a coverage hole, not a pass.
      Add it to `probes` with a value that differs from the parser's default.
      """)

    XCTAssertTrue(
      inert.isEmpty,
      """
      \(inert.count) key(s) are recognised by the parser but change nothing:
      \(inert.joined(separator: "\n"))
      Setting each of these in a config file produces exactly the same parsed state as
      omitting it, so the control is advertised, matched, and dropped.
      """)
  }

  // MARK: - Interface blocks

  /// The config path can bring up every interface type that the templates document.
  ///
  /// `synthesizeInterfaces` logs and skips a type it doesn't know, so the daemon would start
  /// without an interface that its own example config documents.
  ///
  /// This checks the `case` labels of the switch, because running `synthesizeInterfaces` would bind
  /// sockets and open serial ports.
  func testEveryInterfaceTypeTheTemplatesDocumentCanBeBroughtUp() throws {
    let source = try String(
      contentsOf: URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Sources/ReticulumSwift/Reticulum.swift"),
      encoding: .utf8)

    // The body of `synthesizeInterfaces`, so a `case "RNodeInterface"` belonging to some
    // other switch in the file can't be mistaken for config-path support.
    guard let start = source.range(of: "public func synthesizeInterfaces(from cfg:") else {
      return XCTFail("synthesizeInterfaces not found — this guard has stopped guarding")
    }
    let body = source[start.lowerBound...].prefix(while: { _ in true })
    let end =
      body.range(of: "\n    // MARK: - Path and interface queries")
      ?? body.range(of: "\n    }\n\n    // MARK:")
    let switchBody = String(body[body.startIndex..<(end?.lowerBound ?? body.endIndex)])

    let unconstructible = templateKeys().interfaceTypes
      .filter { !switchBody.contains("\"\($0)\"") }
      .sorted()

    XCTAssertTrue(
      unconstructible.isEmpty,
      """
      \(unconstructible.count) interface type(s) the config templates document cannot be \
      constructed from a config file:
      \(unconstructible.map { "  \($0)" }.joined(separator: "\n"))
      `synthesizeInterfaces` has no case for these, so the block falls through to
      `iface = nil` and is skipped — no throw, no log. The daemon starts, reports healthy,
      and the interface simply is not there.
      """)
  }

  /// Something must read every key an interface block emits.
  ///
  /// The parser keeps interface keys verbatim in `parameters`, so this checks the source text for a
  /// construction path that looks each key up.
  func testEveryInterfaceBlockKeyIsConsultedBySomeConstructionPath() throws {
    let sourcesDir = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()  // ReticulumSwiftTests
      .deletingLastPathComponent()  // Tests
      .deletingLastPathComponent()  // package root
      .appendingPathComponent("Sources")

    var sources = ""
    let files = FileManager.default.enumerator(at: sourcesDir, includingPropertiesForKeys: nil)
    while let url = files?.nextObject() as? URL {
      guard url.pathExtension == "swift" else { continue }
      // The templates themselves mention every key they emit; reading them back as
      // evidence that the key is consumed would make this test prove itself.
      guard url.lastPathComponent != "RNSConfigTemplates.swift" else { continue }
      sources += try String(contentsOf: url, encoding: .utf8)
    }

    let ignored: Set<String> = [
      // Handled structurally by the parser itself, not by a keyed lookup.
      "type", "enabled",
    ]

    let unread = templateKeys().interface
      .subtracting(ignored)
      .filter { !sources.contains("\"\($0)\"") }
      .sorted()

    XCTAssertTrue(
      unread.isEmpty,
      """
      \(unread.count) interface-block key(s) the config templates emit are read by \
      nothing in Sources/:
      \(unread.map { "  \($0)" }.joined(separator: "\n"))
      Each is documented in the config the port itself generates and has no reader, so
      configuring it has no effect of any kind.
      """)
  }

  // MARK: - Template bytes

  /// The templates stay byte-identical to Python's, so the parser must implement every key they
  /// emit.
  ///
  /// Removing an unimplemented key from the template isn't an option.
  func testTheTemplatesRemainPythonsOwnBytes() {
    XCTAssertEqual(
      RNSConfigTemplates.exampleConfig.utf8.count, 18342,
      "the example config is Python's literal; trimming keys from it is a "
        + "divergence, not a fix (task 4.4)")
    for documented in ["rpc_key", "instance_name", "shared_instance_type", "network_identity"] {
      XCTAssertTrue(
        RNSConfigTemplates.exampleConfig.contains(documented),
        "'\(documented)' was implemented in 4.2, so it stays documented")
    }
  }

  // MARK: - Probe table

  /// Keys Python's own templates advertise where Python itself never reads them.
  ///
  /// The port ignores them too: honouring one would make a Swift node act on a line a Python node
  /// treats as inert.
  private static let ignoredByPython: [String: String] = [
    "reticulum.hop_limiter":
      "rnsd.py:296 documents it under [reticulum]; Reticulum.py:501 reads it only from [filter]"
  ]

  private enum Probe {
    /// Set the key to this value and require the parsed result to change.
    case value(String)
    /// The key is read, but its effect isn't observable in the parsed structure.
    /// Carries why, so an exemption can't be silent.
    case notObservableInParsedState(String)
  }

  /// A value per template key that differs from the parser's default for it.
  ///
  /// Hand-written, and guarded: a template key missing from this table fails
  /// `testEveryTopLevelTemplateKeyChangesTheParsedResult` as a coverage hole rather than
  /// being skipped.
  private static let probes: [String: Probe] = [
    "reticulum.enable_transport": .value("yes"),
    "reticulum.share_instance": .value("no"),
    "reticulum.instance_name": .value("alternate"),
    "reticulum.shared_instance_port": .value("47428"),
    "reticulum.instance_control_port": .value("47429"),
    "reticulum.shared_instance_type": .value("tcp"),
    "reticulum.rpc_key": .value("e5c032d3ec4e64a6aca9927ba8ab73336780f6d71790"),
    "reticulum.enable_remote_management": .value("yes"),
    "reticulum.network_identity": .value("~/.reticulum/storage/identity/network"),
    "reticulum.default_gravity": .value("7"),
    "reticulum.discover_interfaces": .value("yes"),
    "reticulum.interface_discovery_sources": .value("78616ff7c4b8d3886d67d494b440f333"),
    "reticulum.autoconnect_discovered_interfaces": .value("3"),
    "reticulum.required_discovery_value": .value("21"),
    "reticulum.enable_interface_management": .value("no"),
    "reticulum.panic_on_interface_error": .value("yes"),
    "reticulum.autoconnect_interface_mode": .value("gateway"),
    "reticulum.autoconnect_announces_to_internal": .value("yes"),
    "reticulum.autoconnect_interface_gravity": .value("5"),
    "reticulum.respond_to_probes": .value("yes"),
    "reticulum.publish_blackhole": .value("yes"),
    "reticulum.blackhole_sources": .value("521c87a83afb8f29e4455e77930b973b"),
    "reticulum.blackhole_update_interval": .value("90"),
    "reticulum.static_transport_identity": .value("yes"),
    "reticulum.hop_limiter": .value("16"),
    "stamps.enforce_stamps": .value("yes"),
    "stamps.stamp_destinations": .value("yes"),
    "stamps.stamp_prs": .value("yes"),
    "stamps.destination_cost": .value("23.5"),
    "stamps.destination_value": .value("25.0"),
    "stamps.pr_cost": .value("15.8"),
    "stamps.pr_value": .value("15.8"),
    "stamps.lr_cost": .value("12.5"),
    "stamps.lr_stamp_timeout": .value("15"),
    "stamps.pr_stamp_timeout": .value("15"),
    "logging.loglevel": .value("6"),
    "logging.logtimestamps": .value("no"),

    // Python appends the raw hash bytes to its ACL (`Reticulum.py:545-552`). Here each hash
    // resolves to a known `Identity` first, so probing an unknown one would test that resolution,
    // not whether the key was read.
    "reticulum.remote_management_allowed":
      .notObservableInParsedState("resolves through Identity.recall, which needs a known identity"),
  ]

  /// `String(describing:)` of every stored property of one parsed section.
  ///
  /// Reflection rather than `Equatable` so a field added to `ReticulumSection` is compared
  /// without anyone updating this test—the same reason the key list is derived rather than
  /// listed.
  private static func dump(_ config: ReticulumConfig, section: String) -> String {
    let sections: [String: Any] = [
      "logging": config.logging, "stamps": config.stamps, "filter": config.filter,
    ]
    let subject = sections[section] ?? config.reticulum
    return Mirror(reflecting: subject).children
      .map { "\($0.label ?? "?")=\(String(describing: $0.value))" }
      .joined(separator: "|")
  }
}
