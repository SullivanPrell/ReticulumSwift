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

extension ReferenceExamples {

  @Suite("A Swift client of a Python example")
  struct SwiftClientTests {

    private let node: Node
    private let replies = Inbox<String>()

    init() throws {
      node = try Node.shared.get()
    }

    /// Links to `example`, sends “hello” over the link, and returns the reply.
    private func exchange(over link: Link) async throws -> String {
      _ = try link.send(Data("hello".utf8))
      return try await replies.next()
    }

    /// Links to `destination`, collecting what arrives in `replies`.
    private func link(to destination: Destination) async throws -> Link {
      try await node.link(to: destination) { link in
        link.setPacketCallback { [replies] data, _ in
          replies.put(String(decoding: data, as: UTF8.self))
        }
      }
    }

    @Test("Minimal.py proves a packet")
    func minimal() async throws {
      let example = try node.run("Minimal.py")
      defer { example.stop() }
      let destination = try await node.destination(of: example, "minimalsample")
      try await node.send("hello", to: destination)
    }

    @Test("Announce.py announces to a handler for fruits, which hears no noble gases")
    func announce() async throws {
      let handler = FruitHandler()
      node.transport.register(announceHandler: handler)
      defer { node.transport.deregister(announceHandler: handler) }
      let example = try node.run("Announce.py")
      defer { example.stop() }
      try await example.waitFor("running")
      try example.type()

      let (identity, fruit) = try await handler.announces.next()
      #expect(
        ["Peach", "Quince", "Date", "Tangerine", "Pomelo", "Carambola", "Grape"].contains(fruit))
      let gases = Destination.hash(
        identity: identity, appName: "example_utilities",
        aspects: ["announcesample", "noble_gases"])
      _ = try await eventually { node.transport.hasPath(to: gases) ? gases : nil }
      #expect(handler.announces.isEmpty)
    }

    @Test("Broadcast.py broadcasts both ways")
    func broadcast() async throws {
      let destination = try Destination(
        identity: nil, direction: .in, kind: .plain,
        appName: "example_utilities", aspects: ["broadcast", "public_information"])
      destination.setPacketCallback { [replies] data, _ in
        replies.put(String(decoding: data, as: UTF8.self))
      }
      node.transport.register(destination: destination)
      let example = try node.run("Broadcast.py")
      defer { example.stop() }
      #expect(try await example.destinationHash == destination.hash)

      try example.type("from Python")
      #expect(try await replies.next() == "from Python")
      _ = try node.transport.send(
        Packet(
          destinationType: .plain, packetType: .data, destinationHash: destination.hash,
          data: Data("from Swift".utf8)))
      try await example.waitFor("Received data: from Swift")
    }

    @Test("Echo.py proves an echo request")
    func echo() async throws {
      let example = try node.run("Echo.py", ["-s"])
      defer { example.stop() }
      let destination = try await node.destination(of: example, "echo", "request")
      try await node.send("hello", to: destination)
      try await example.waitFor("Received packet from echo client, proof sent")
    }

    @Test("Ratchets.py proves an echo request encrypted to its ratchet")
    func ratchets() async throws {
      let example = try node.run("Ratchets.py", ["-s"])
      defer { example.stop() }
      let destination = try await node.destination(of: example, "ratchet", "echo", "request")
      defer {
        try? FileManager.default.removeItem(atPath: "/tmp/\(destination.hexHash).ratchets")
      }
      try await node.send("hello", to: destination)
      #expect(destination.latestRatchetID != nil)
      try await example.waitFor("Received packet from echo client, proof sent")
    }

    @Test("Link.py replies over a link")
    func link() async throws {
      let example = try node.run("Link.py", ["-s"])
      defer { example.stop() }
      let link = try await link(to: node.destination(of: example, "linkexample"))
      #expect(try await exchange(over: link) == "I received \"hello\" over the link")
      try await example.waitFor("Received data on the link: hello")
      try link.teardown()
      try await example.waitFor("Client disconnected")
    }

    @Test("Identify.py learns who sent it a packet")
    func identify() async throws {
      let example = try node.run("Identify.py", ["-s"])
      defer { example.stop() }
      let link = try await link(to: node.destination(of: example, "identifyexample"))
      let identity = Identity()
      let name = RNSUtilities.prettyhexrep(identity.hash)
      try link.identify(as: identity)
      try await example.waitFor("Remote identified as: \(name)")
      #expect(try await exchange(over: link) == "I received \"hello\" over the link from \(name)")
    }

    @Test("Request.py answers a request")
    func request() async throws {
      let example = try node.run("Request.py", ["-s"])
      defer { example.stop() }
      let link = try await link(to: node.destination(of: example, "requestexample"))
      let responses = Inbox<Data>()
      _ = try link.request(
        path: "/random/text", responseCallback: { data, _ in responses.put(data) })
      guard case .string(let response) = try MsgPack.decode(try await responses.next()) else {
        Issue.record("The response isn't a string.")
        return
      }
      let source = try String(
        contentsOf: PythonExample.examples.appending(path: "Request.py"), encoding: .utf8)
      #expect(source.contains("\"\(response)\""))
    }

    @Test("Channel.py replies over a channel")
    func channel() async throws {
      let example = try node.run("Channel.py", ["-s"])
      defer { example.stop() }
      let link = try await link(to: node.destination(of: example, "channelexample"))
      let channel = link.getChannel()
      try channel.registerMessageType(StringMessage.self)
      _ = channel.addMessageHandler { [replies] message in
        guard let message = message as? StringMessage else { return false }
        replies.put(message.text)
        return true
      }
      let message = StringMessage()
      message.text = "hello"
      try channel.send(message)
      #expect(try await replies.next() == "I received \"hello\" over the link")
      try await example.waitFor("Received data on the link: hello (message created at 20")
    }

    @Test("Buffer.py replies over a buffer")
    func buffer() async throws {
      let example = try node.run("Buffer.py", ["-s"])
      defer { example.stop() }
      let link = try await link(to: node.destination(of: example, "bufferexample"))
      let available = Inbox<Int>()
      let (reader, writer) = Buffer.createBidirectionalBuffer(
        receiveStreamID: 0, sendStreamID: 0, channel: link.getChannel(),
        onDataAvailable: available.put)
      _ = try writer.write(Data("hello".utf8))
      let reply = try #require(reader.read(try await available.next()))
      #expect(String(decoding: reply, as: UTF8.self) == "I received \"hello\" over the buffer")
      try await example.waitFor("Received data over the buffer: hello")
    }

    @Test("Resource.py receives 32 MiB with metadata")
    func resource() async throws {
      let example = try node.run("Resource.py", ["-s"])
      defer { example.stop() }
      let link = try await link(to: node.destination(of: example, "resourceexample"))
      let payload = try randomData(byteCount: 32 * 1024 * 1024)
      let metadata = MsgPack.encode(
        .map([
          (.string("text"), .string("They looked up")),
          (.string("numbers"), .array([.int(1), .int(2), .int(3), .int(4)])),
        ]))
      let transfer = ResourceTransfer(link: link)
      try transfer.send(
        payload: payload, metadata: metadata, autoCompress: .disabled, appFlag: true)
      let first = RNSUtilities.hexrep(payload.prefix(32))
      try await example.waitFor("First 32 bytes of data: \(first)")
      try await example.waitFor("Metadata: {'text': 'They looked up', 'numbers': [1, 2, 3, 4]}")
      try await example.waitFor("Application flag is set")
      try await example.waitFor("Data length: \(payload.count)")
      _ = try await eventually { transfer.status == .complete ? payload : nil }
    }

    @Test("Speedtest.py measures a flood of packets, then closes the link")
    func speedtest() async throws {
      let example = try node.run("Speedtest.py", ["-s"])
      defer { example.stop() }
      let link = try await link(to: node.destination(of: example, "speedtest"))
      let payload = try randomData(byteCount: link.mdu)
      var sent = 0
      while link.status == .active, sent < 2_621_440 {
        _ = try link.send(payload)
        sent += payload.count
      }
      try await example.waitFor("--- Statistics -----")
      _ = try await eventually { link.status == .closed ? link : nil }
      #expect(link.teardownReason == .destinationClosed)
    }

    @Test("Filetransfer.py serves a file")
    func fileTransfer() async throws {
      let example = try node.run("Filetransfer.py", ["-s", try PythonExample.examples.path])
      defer { example.stop() }
      let destination = try await node.destination(of: example, "filetransfer", "server")
      destination.setProofStrategy(.proveAll)
      let lists = Inbox<Data>()
      let files = Inbox<Data>()
      let link = try await node.link(to: destination) { link in
        link.setPacketCallback { data, _ in lists.put(data) }
        link.setResourceStrategy(.acceptAll)
        link.setResourceConcludedCallback { data, _, _ in files.put(data) }
      }
      guard case .array(let names) = try MsgPack.decode(try await lists.next()) else {
        Issue.record("The file list isn't an array.")
        return
      }
      #expect(names.contains(.string("Filetransfer.py")))
      try await example.waitFor("The file list was received by the client")
      _ = try link.send(Data("Filetransfer.py".utf8))
      let expected = try Data(
        contentsOf: PythonExample.examples.appending(path: "Filetransfer.py"))
      #expect(try await files.next() == expected)
      try await example.waitFor("Done sending \"Filetransfer.py\" to client")
    }
  }
}

/// Collects announces of the fruit destination in `Announce.py`.
private final class FruitHandler: AnnounceHandler, Sendable {
  let announces = Inbox<(Identity, String)>()
  let aspectFilter: String? = "example_utilities.announcesample.fruits"

  func receivedAnnounce(destinationHash: Data, identity: Identity, appData: Data?) {
    announces.put((identity, String(decoding: appData ?? Data(), as: UTF8.self)))
  }
}

/// Returns `byteCount` random bytes.
func randomData(byteCount: Int) throws -> Data {
  let random = try FileHandle(forReadingFrom: URL(filePath: "/dev/urandom"))
  return try #require(try random.read(upToCount: byteCount))
}
