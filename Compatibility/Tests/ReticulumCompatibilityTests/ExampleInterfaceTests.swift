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

  @Suite("A Python example over ExampleInterface.py")
  struct ExampleInterfaceTests {

    @Test("ExampleInterface.py carries packets to and from a SerialInterface")
    func exampleInterface() async throws {
      let node = try Node.shared.get()
      let cable = try PseudoTerminal()
      let example = try PythonExample(
        "Minimal.py", [],
        config: """
          [reticulum]
          share_instance = No
          \(Node.stamps)
          [interfaces]
          [[Example]]
          type = ExampleInterface
          enabled = yes
          port = \(cable.path)
          """)
      defer { example.stop() }
      try await example.waitFor("running")

      let interface = SerialInterface(name: "Example", port: cable.path, transport: cable)
      try interface.start()
      node.transport.register(interface: interface)
      defer {
        node.transport.deregister(interface: interface)
        interface.stop()
      }
      let destination = try await node.destination(of: example, "minimalsample")
      try await node.send("hello", to: destination)
      #expect(interface.rxPackets > 0)
    }
  }
}
