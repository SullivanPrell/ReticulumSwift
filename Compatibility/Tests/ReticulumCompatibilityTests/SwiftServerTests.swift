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

  @Suite("A Python example as the client of a Swift server")
  struct SwiftServerTests {

    private let node: Node
    private let links = Inbox<Link>()

    init() throws {
      node = try Node.shared.get()
    }

    /// Registers a destination that puts each link it accepts in `links`.
    private func acceptLinks(
      _ aspects: String..., configure: @escaping @Sendable (Link) -> Void = { _ in }
    ) throws -> Destination {
      let destination = try node.serve(aspects)
      destination.setLinkEstablishedCallback { [links] link in
        configure(link)
        links.put(link)
      }
      return destination
    }

    @Test("Announce.py hears fruits, and no noble gases")
    func announce() async throws {
      let gases = try node.serve(["announcesample", "noble_gases"])
      let fruits = try node.serve(["announcesample", "fruits"])
      let example = try node.run("Announce.py")
      defer { example.stop() }
      try await example.waitFor("running")
      _ = try node.transport.announce(destination: gases, appData: Data("Helium".utf8))
      _ = try node.transport.announce(destination: fruits, appData: Data("Peach".utf8))
      try await example.waitFor("The announce contained the following app data: Peach")
      #expect(try !example.transcript.contains("Helium"))
    }

    @Test("Echo.py and Ratchets.py get an echo", arguments: ["Echo.py", "Ratchets.py"])
    func echo(script: String) async throws {
      let ratchets = script == "Ratchets.py"
      let destination = try node.serve((ratchets ? ["ratchet"] : []) + ["echo", "request"])
      if ratchets {
        try destination.enableRatchets(path: node.directory.appending(path: "ratchets"))
        #expect(destination.enforceRatchets())
      }
      destination.setProofStrategy(.proveAll)
      let requests = Inbox<Data>()
      destination.setPacketCallback { data, _ in requests.put(data) }

      let example = try node.run(script, [destination.hexHash])
      defer { example.stop() }
      try await example.sendEchoRequest()
      #expect(try await requests.next().count == 16)
      try await example.waitFor("Valid reply received from")
    }

    @Test("Link.py exchanges packets over a link, which the server closes")
    func link() async throws {
      let received = Inbox<String>()
      let destination = try acceptLinks("linkexample") { link in
        link.setPacketCallback { data, link in
          let text = String(decoding: data, as: UTF8.self)
          received.put(text)
          _ = try? link.send(Data("I received \"\(text)\" over the link".utf8))
        }
      }
      destination.setLinkCost(14.2)
      let example = try node.run("Link.py", [destination.hexHash])
      defer { example.stop() }
      let link = try await links.next()
      try example.type("hello")
      #expect(try await received.next() == "hello")
      try await example.waitFor("Received data on the link: I received \"hello\" over the link")
      try link.teardown()
      try await example.waitFor("The link was closed by the server, exiting now")
    }

    @Test("Link.py closes the link")
    func linkClosedByClient() async throws {
      let closed = Inbox<Link.TeardownReason?>()
      let destination = try acceptLinks("linkexample") { link in
        link.setLinkClosedCallback { closed.put($0.teardownReason) }
      }
      let example = try node.run("Link.py", [destination.hexHash])
      defer { example.stop() }
      _ = try await links.next()
      try example.type("quit")
      #expect(try await closed.next() == .initiatorClosed)
    }

    @Test("Identify.py identifies itself")
    func identify() async throws {
      let identities = Inbox<Identity>()
      let destination = try acceptLinks("identifyexample") { link in
        link.setRemoteIdentifiedCallback { _, identity in identities.put(identity) }
        link.setPacketCallback { data, link in
          let peer = link.getRemoteIdentity().map { RNSUtilities.prettyhexrep($0.hash) }
          _ = try? link.send(data + Data(" from \(peer ?? "an unidentified peer")".utf8))
        }
      }
      let example = try node.run("Identify.py", [destination.hexHash])
      defer { example.stop() }
      let name = RNSUtilities.prettyhexrep(try await identities.next().hash)
      try await example.waitFor("Client created new identity \(name)")
      try example.type("hello")
      try await example.waitFor("Received data on the link: hello from \(name)")
    }

    @Test("Request.py gets a response")
    func request() async throws {
      let destination = try acceptLinks("requestexample")
      destination.registerNativeRequestHandler(path: "/random/text", allow: .all) {
        _, data, _, _, _ in
        data == .nil ? .string("They looked up") : nil
      }
      let example = try node.run("Request.py", [destination.hexHash])
      defer { example.stop() }
      try await example.waitFor("Link established")
      try example.type()
      try await example.waitFor(">: They looked up")
    }

    @Test("Channel.py exchanges messages over a channel")
    func channel() async throws {
      let destination = try acceptLinks("channelexample")
      let example = try node.run("Channel.py", [destination.hexHash])
      defer { example.stop() }
      let channel = try await links.next().getChannel()
      try channel.registerMessageType(StringMessage.self)
      let received = Inbox<String>()
      _ = channel.addMessageHandler { message in
        guard let message = message as? StringMessage else { return false }
        received.put(message.text)
        return true
      }
      try example.type("hello")
      #expect(try await received.next() == "hello")
      let reply = StringMessage()
      reply.text = "I received it"
      try channel.send(reply)
      try await example.waitFor("Received data on the link: I received it (message created at 20")
    }

    @Test("Buffer.py exchanges data over a buffer")
    func buffer() async throws {
      let destination = try acceptLinks("bufferexample")
      let example = try node.run("Buffer.py", [destination.hexHash])
      defer { example.stop() }
      let channel = try await links.next().getChannel()
      let available = Inbox<Int>()
      let (reader, writer) = Buffer.createBidirectionalBuffer(
        receiveStreamID: 0, sendStreamID: 0, channel: channel, onDataAvailable: available.put)
      try example.type("hello")
      let data = try #require(reader.read(try await available.next()))
      #expect(String(decoding: data, as: UTF8.self) == "hello")
      _ = try writer.write(Data("I received it".utf8))
      try await example.waitFor("Received data over the link buffer: I received it")
    }

    @Test("Resource.py sends 32 MiB with metadata")
    func resource() async throws {
      let payloads = Inbox<Data>()
      let extras = Inbox<(metadata: Data?, flag: Bool)>()
      let destination = try acceptLinks("resourceexample") { link in
        link.setResourceStrategy(.acceptAll)
        link.setResourceStartedCallback { transfer in
          transfer.onComplete = { extras.put(($0.receivedMetadata, $0.appFlag)) }
        }
        link.setResourceConcludedCallback { data, _, _ in payloads.put(data) }
      }
      let example = try node.run("Resource.py", [destination.hexHash])
      defer { example.stop() }
      _ = try await links.next()
      try example.type()
      let payload = try await payloads.next()
      #expect(payload.count == 32 * 1024 * 1024)
      let first = RNSUtilities.hexrep(payload.prefix(32))
      try await example.waitFor("First 32 bytes of data: \(first)")
      let (packed, flag) = try await extras.next()
      #expect(flag)
      guard case .map(let metadata) = try MsgPack.decode(try #require(packed)) else {
        Issue.record("The metadata isn't a map.")
        return
      }
      #expect(metadata.map(\.0) == [.string("text"), .string("numbers"), .string("blob")])
      #expect(metadata[1].1 == .array([.uint(1), .uint(2), .uint(3), .uint(4)]))
      try await example.waitFor("was sent successfully")
    }

    @Test("Speedtest.py floods a link until the server closes it")
    func speedtest() async throws {
      let received = Inbox<Int>()
      let destination = try acceptLinks("speedtest") { link in
        link.setPacketCallback { data, _ in received.put(data.count) }
      }
      let example = try node.run("Speedtest.py", [destination.hexHash])
      defer { example.stop() }
      let link = try await links.next()
      var total = 0
      while total <= 2 * 1024 * 1024 { total += try await received.next() }
      try link.teardown()
      try await example.waitFor("--- Statistics -----")
      try await example.waitFor("The link was closed by the server, exiting now")
    }

    @Test("Filetransfer.py downloads a file")
    func fileTransfer() async throws {
      let delivered = Inbox<PacketReceipt>()
      let file = try PythonExample.examples.appending(path: "Filetransfer.py")
      let destination = try acceptLinks("filetransfer", "server") { link in
        let list = MsgPack.encode(.array([.string(file.lastPathComponent)]))
        (try? link.send(list))??.setDeliveryCallback(delivered.put)
        link.setPacketCallback { name, link in
          guard name == Data(file.lastPathComponent.utf8) else { return }
          try? ResourceTransfer(link: link).send(file: file)
        }
      }
      let example = try node.run("Filetransfer.py", [destination.hexHash])
      defer { example.stop() }
      _ = try await delivered.next()
      try await example.waitFor("Ready!")
      try example.type("0")
      try await example.waitFor("The download completed!")
      #expect(
        try Data(contentsOf: example.directory.appending(path: file.lastPathComponent))
          == Data(contentsOf: file))
    }
  }
}
