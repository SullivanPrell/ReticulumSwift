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
import Testing

private final class ProductsMarker {}

/// Ctrl-C on the built utilities.
///
/// Their handlers run on a global queue, and in the Swift 6
/// language mode a handler written in `main.swift` without `@Sendable` takes main-actor
/// isolation and traps (exit 133) when it runs there.
@Suite struct UtilityInterruptTests {

  /// Python: `rnpath.py` and `rncp.py` catch `KeyboardInterrupt`, print an empty line and exit 0.
  @Test(arguments: [
    ["rnpath", "-w", "60", "00112233445566778899aabbccddeeff"],
    ["rncp", "-l"],
  ])
  func ctrlCExitsZero(_ command: [String]) async throws {
    let products = Bundle(for: ProductsMarker.self).bundleURL.deletingLastPathComponent()
    let tool = products.appendingPathComponent(command[0])
    try #require(FileManager.default.isExecutableFile(atPath: tool.path))

    // `share_instance = No`: an empty config directory would bind or join 37428/37429.
    let home = FileManager.default.temporaryDirectory
      .appendingPathComponent("UtilityInterruptTests-\(UUID().uuidString)")
    let config = home.appendingPathComponent("config")
    try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }
    try "[reticulum]\n  share_instance = No\n\n[interfaces]\n"
      .write(to: config.appendingPathComponent("config"), atomically: true, encoding: .utf8)

    let process = Process()
    process.executableURL = tool
    process.arguments = ["--config", config.path] + command.dropFirst()
    process.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
    let output = Pipe()
    process.standardOutput = output
    process.standardError = output
    try process.run()

    // Both tools install the handler before their first line of output.
    let printed = output.fileHandleForReading.availableData
    #expect(!printed.isEmpty)
    try await Task.sleep(for: .milliseconds(500))
    process.interrupt()

    let deadline = Date().addingTimeInterval(10)
    while process.isRunning, Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
    if process.isRunning { process.terminate() }
    process.waitUntilExit()
    #expect(process.terminationReason == .exit)
    #expect(process.terminationStatus == 0)
  }
}
