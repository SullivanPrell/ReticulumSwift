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
import Testing

/// A reference example, running unmodified in a Python process of its own.
final class PythonExample {

  /// How the process reaches the Swift node.
  enum Route: CaseIterable {
    /// Through a `TCPClientInterface`, as another node on the network.
    case tcp
    /// As a program sharing the Swift node's Reticulum instance.
    case sharedInstance

    /// The sections of a Reticulum config that set up the route.
    func config(to node: Node) -> String {
      switch self {
      case .tcp:
        """
        [reticulum]
        share_instance = No
        \(Node.stamps)
        [interfaces]
        [[Swift]]
        type = TCPClientInterface
        enabled = yes
        target_host = 127.0.0.1
        target_port = \(node.listenPort)
        """
      case .sharedInstance:
        node.sharedInstanceConfig + Node.stamps
      }
    }
  }

  /// The directory holding the reference examples.
  static var examples: URL {
    get throws {
      let reference = ProcessInfo.processInfo.environment["RNS_REFERENCE"]
      return URL(filePath: try #require(reference, "Run with `make compatibility`."))
        .appending(path: "Examples")
    }
  }

  /// The process's working directory, which also holds its Reticulum config.
  let directory: URL

  private let process = Process()
  private let input = Pipe()
  private let script: String
  private var output: URL { directory.appending(path: "output.txt") }

  /// Starts `script` with `arguments`, configured with the text in `config`.
  init(_ script: String, _ arguments: [String], config: String) throws {
    self.script = script
    directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let environment = ProcessInfo.processInfo.environment
    let python = try #require(environment["RNS_PYTHON"], "Run with `make compatibility`.")

    // ExampleInterface.py is a module that Reticulum loads from here.
    let interfaces = directory.appending(path: "interfaces")
    try FileManager.default.createDirectory(at: interfaces, withIntermediateDirectories: true)
    try FileManager.default.copyItem(
      at: Self.examples.appending(path: "ExampleInterface.py"),
      to: interfaces.appending(path: "ExampleInterface.py"))
    try Data(config.utf8).write(to: directory.appending(path: "config"))
    try Data().write(to: output)

    // A process that exits early must not end the tests with `SIGPIPE`.
    _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
    process.executableURL = URL(filePath: python)
    process.arguments =
      [try Self.examples.appending(path: script).path, "--config", directory.path]
      + arguments
    process.currentDirectoryURL = directory
    process.environment = environment.merging([
      "PYTHONUNBUFFERED": "1", "TERM": "xterm",
    ]) { $1 }
    process.standardInput = input
    process.standardOutput = try FileHandle(forWritingTo: output)
    process.standardError = process.standardOutput
    try process.run()
  }

  /// Everything the process has printed.
  var transcript: String {
    get throws { String(decoding: try Data(contentsOf: output), as: UTF8.self) }
  }

  /// The destination hash the process printed when it started.
  var destinationHash: Data {
    get async throws {
      try await waitFor("running")
      let hash = try transcript.firstMatch(of: /<([0-9a-f]{32})>/)
      return try #require(hash.flatMap { Data(hex: String($0.1)) })
    }
  }

  /// Types `line` and presses enter.
  func type(_ line: String = "") throws {
    try input.fileHandleForWriting.write(contentsOf: Data("\(line)\n".utf8))
  }

  /// Makes an echo client send a request.
  ///
  /// The example asks for a path on the first line, and sends a request once it has one.
  func sendEchoRequest() async throws {
    try await waitFor("Echo client ready")
    while try !transcript.contains("Sent echo request") {
      try type()
      try await Task.sleep(for: .seconds(1))
    }
  }

  /// Waits until the process has printed `text`.
  func waitFor(_ text: String) async throws {
    do {
      _ = try await eventually { try transcript.contains(text) ? text : nil }
    } catch {
      Issue.record("\(script) never printed “\(text)”. It printed:\n\(try transcript)")
      throw error
    }
  }

  /// Ends the process and deletes its files.
  func stop() {
    // `waitUntilExit()` can hang in an async test, so the process gets no chance to linger.
    kill(process.processIdentifier, SIGKILL)
    try? FileManager.default.removeItem(at: directory)
  }
}
