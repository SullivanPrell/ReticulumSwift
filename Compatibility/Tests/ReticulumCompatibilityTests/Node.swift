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

/// The Swift Reticulum instance every example runs against.
struct Node {

  /// The instance, which the process keeps until it exits.
  static let shared = Result { try Node() }

  /// Stamps the default config would spend up to 20 seconds on, still enforced but cheaper.
  static let stamps = """

    [stamps]
    enforce_stamps = yes
    destination_cost = 12
    destination_value = 14

    """

  /// The port the node's `TCPServerInterface` listens on.
  let listenPort: UInt16

  /// The config section that shares this node's instance with another process.
  let sharedInstanceConfig: String

  private let connection: InstanceConnection

  private init() throws {
    // A port in use makes `attach` fail, or find the role other than `sharedInstance`.
    listenPort = .random(in: 20_000..<45_000)
    sharedInstanceConfig = """
      [reticulum]
      enable_transport = yes
      share_instance = yes
      shared_instance_type = tcp
      shared_instance_port = \(listenPort + 1)
      instance_control_port = \(listenPort + 2)
      rpc_key = \(Identity.truncatedHash(Data(UUID().uuidString.utf8)).hexString)

      """
    let interfaces = """
      [interfaces]
      [[Python]]
      type = TCPServerInterface
      enabled = yes
      listen_ip = 127.0.0.1
      listen_port = \(listenPort)
      """
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data((sharedInstanceConfig + Self.stamps + interfaces).utf8)
      .write(to: directory.appending(path: "config"))
    connection = try InstanceConnection.attach(configDirectory: directory)
    try #require(connection.role == .sharedInstance)
  }

  /// The node's transport.
  var transport: Transport { connection.reticulum.transport }

  /// Where the node keeps its config and storage.
  var directory: URL { connection.configDirectory }

  /// Starts an example that reaches this node over `route`.
  func run(
    _ script: String, _ arguments: [String] = [], route: PythonExample.Route = .tcp
  ) throws -> PythonExample {
    try PythonExample(script, arguments, config: route.config(to: self))
  }

  /// Registers a destination of the example application, with a new identity.
  func serve(_ aspects: [String]) throws -> Destination {
    let destination = try Destination(
      identity: Identity(), direction: .in, kind: .single,
      appName: "example_utilities", aspects: aspects)
    transport.register(destination: destination)
    return destination
  }

  /// Makes `example` announce itself, and returns the destination it announced.
  func destination(of example: PythonExample, _ aspects: String...) async throws -> Destination {
    let hash = try await example.destinationHash
    try example.type()
    let identity = try await eventually { transport.recall(identity: hash) }
    let destination = try Destination(
      identity: identity, direction: .out, kind: .single,
      appName: "example_utilities", aspects: aspects)
    try #require(destination.hash == hash)
    return destination
  }

  /// Sends `text` to `destination`, and returns once the recipient has proved it arrived.
  func send(_ text: String, to destination: Destination) async throws {
    let packet = Packet(
      destinationType: .single, packetType: .data, destinationHash: destination.hash,
      data: try destination.encrypt(Data(text.utf8)))
    let receipt = try #require(try transport.send(packet))
    _ = try await eventually { receipt.status == .delivered ? receipt : nil }
  }

  /// Establishes a link, after `configure` sets its callbacks.
  func link(
    to destination: Destination, configure: (Link) throws -> Void = { _ in }
  ) async throws -> Link {
    let link = try Link.initiate(destination: destination, transport: transport)
    try configure(link)
    return try await eventually { link.status == .active ? link : nil }
  }
}
