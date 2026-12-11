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

extension ReferenceExamples {

  @Suite("Two Python examples with Swift between them")
  struct SwiftNetworkTests {

    /// A client and a server of one example, and what each prints when they reach each other.
    struct Conversation: CustomTestStringConvertible {
      let script: String
      /// The line typed into the client, or `nil` for none.
      var typed: String? = ""
      let client: String
      let server: String

      var testDescription: String { script }
    }

    static let conversations = [
      Conversation(
        script: "Echo.py", typed: nil, client: "Valid reply received from",
        server: "Received packet from echo client, proof sent"),
      Conversation(
        script: "Ratchets.py", typed: nil, client: "Valid reply received from",
        server: "Received packet from echo client, proof sent"),
      Conversation(
        script: "Link.py", typed: "hello", client: "I received \"hello\" over the link",
        server: "Received data on the link: hello"),
      Conversation(
        script: "Identify.py", typed: "hello", client: "I received \"hello\" over the link from <",
        server: "Remote identified as: <"),
      Conversation(
        script: "Request.py", client: "Got response for request",
        server: "Generating response to request"),
      Conversation(
        script: "Channel.py", typed: "hello", client: "I received \"hello\" over the link",
        server: "Received data on the link: hello"),
      Conversation(
        script: "Buffer.py", typed: "hello", client: "I received \"hello\" over the buffer",
        server: "Received data over the buffer: hello"),
      Conversation(
        script: "Resource.py", client: "was sent successfully", server: "Data length: 33554432"),
      Conversation(
        script: "Speedtest.py", typed: nil, client: "The link was closed by the server",
        server: "--- Statistics -----"),
      Conversation(
        script: "Filetransfer.py", typed: "Filetransfer.py", client: "The download completed!",
        server: "Done sending \"Filetransfer.py\" to client"),
    ]

    @Test("A client reaches a server", arguments: conversations, PythonExample.Route.allCases)
    func reach(_ conversation: Conversation, over route: PythonExample.Route) async throws {
      let node = try Node.shared.get()
      let served =
        conversation.script == "Filetransfer.py" ? [try PythonExample.examples.path] : []
      let server = try node.run(conversation.script, ["-s"] + served, route: route)
      defer { server.stop() }
      let hash = try await server.destinationHash
      // Ratchets.py keeps its ratchets here.
      defer { try? FileManager.default.removeItem(atPath: "/tmp/\(hash.hexString).ratchets") }
      try server.type()
      _ = try await eventually { node.transport.hasPath(to: hash) ? hash : nil }

      let client = try node.run(conversation.script, [hash.hexString], route: route)
      defer { client.stop() }
      switch conversation.script {
      case "Echo.py", "Ratchets.py": try await client.sendEchoRequest()
      default: if let typed = conversation.typed { try client.type(typed) }
      }
      try await client.waitFor(conversation.client)
      try await server.waitFor(conversation.server)
    }

    @Test("Announce.py hears another Announce.py", arguments: PythonExample.Route.allCases)
    func announce(over route: PythonExample.Route) async throws {
      let node = try Node.shared.get()
      let sender = try node.run("Announce.py", route: route)
      defer { sender.stop() }
      let receiver = try node.run("Announce.py", route: route)
      defer { receiver.stop() }
      try await sender.waitFor("running")
      try await receiver.waitFor("running")
      try sender.type()
      try await receiver.waitFor("The announce contained the following app data")
    }

    @Test("Broadcast.py hears another Broadcast.py sharing an instance")
    func broadcast() async throws {
      let node = try Node.shared.get()
      let sender = try node.run("Broadcast.py", route: .sharedInstance)
      defer { sender.stop() }
      let receiver = try node.run("Broadcast.py", route: .sharedInstance)
      defer { receiver.stop() }
      try await sender.waitFor("running")
      try await receiver.waitFor("running")
      try sender.type("hello")
      try await receiver.waitFor("Received data: hello")
    }
  }
}
