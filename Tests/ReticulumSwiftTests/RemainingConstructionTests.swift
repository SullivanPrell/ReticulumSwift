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

/// The last three implemented interface types a config file couldn't build—the remainder of
/// `bugs/031` after the first four cases landed.
///
/// Python constructs `SerialInterface`
/// (`Reticulum.py:1024-1026`), `RNodeMultiInterface` (`:1044-1047`, plus `start()`) and
/// `WeaveInterface` (`:1049-1051`) from their blocks; this port had real, tested classes for all
/// three and dropped their config entries through the default case with an ERROR log calling
/// them "Unsupported"—a daemon configured with any of them started healthy and had no presence
/// on that medium. Weave is the aggravated case: this port's own discovery emits
/// `type = WeaveInterface` config entries (`InterfaceDiscovery.swift`, mirroring
/// `Discovery.py:380-392`) that its own config path then rejected. Weave has since been
/// disabled on purpose; its test below pins the skip.
///
/// `PipeInterface` (`Reticulum.py:1154-1156`) builds from its block too, through the `pipe`
/// transport factory, which exists only on macOS.
final class RemainingConstructionTests: XCTestCase {

  private final class StubSerialPort: SerialPortTransport {
    var onTransportError: (@Sendable (Error) -> Void)?
    var isOpen = false
    func open(
      port: String, baudRate: Int, dataBits: Int,
      parity: SerialParity, stopBits: Int
    ) throws { isOpen = true }
    func close() { isOpen = false }
    @discardableResult func write(_ data: Data) throws -> Int { data.count }
    func setReadCallback(_ callback: @escaping (Data) -> Void) {}
  }

  private final class StubRNodeTransport: RNodeTransport {
    var onTransportError: (@Sendable (Error) -> Void)?
    var byteHandler: (@Sendable (Data) -> Void)?
    func open() throws {}
    func close() {}
    func write(_ data: Data) throws {}
  }

  private var savedSerial: (@Sendable (String) throws -> SerialPortTransport)?
  private var savedRNode: (@Sendable (String) throws -> RNodeTransport)?
  private var savedPipe: (@Sendable () throws -> PipeProcessTransport)?
  private var tempDir: URL!

  override func setUp() {
    super.setUp()
    savedSerial = InterfaceTransportFactories.serial
    savedRNode = InterfaceTransportFactories.rnode
    savedPipe = InterfaceTransportFactories.pipe
    InterfaceTransportFactories.serial = { _ in StubSerialPort() }
    InterfaceTransportFactories.rnode = { _ in StubRNodeTransport() }
    tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("rns_restconstruct_\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
  }

  override func tearDown() {
    InterfaceTransportFactories.serial = savedSerial
    InterfaceTransportFactories.rnode = savedRNode
    InterfaceTransportFactories.pipe = savedPipe
    try? FileManager.default.removeItem(at: tempDir)
    super.tearDown()
  }

  private func makeStack() -> Reticulum {
    Reticulum(configuration: .init(storagePath: tempDir, shareInstance: false))
  }

  private func parse(_ blocks: String) -> ReticulumConfig {
    ReticulumConfig.parse(
      """
      [reticulum]
        enable_transport = no
        share_instance = no

      [interfaces]
      \(blocks)
      """)
  }

  // MARK: - The parser must see sub-blocks as sub-blocks

  /// A `[[[sub]]]` line begins with `[[` and ends with `]]`, so the parser's subsection check
  /// matched it first and every RNodeMulti sub-interface became a *top-level* interface named
  /// `[High Datarate]` with type Unknown—the multi block itself lost its radio rows.
  func testTripleBracketBlocksParseAsSubInterfacesNotInterfaces() {
    let cfg = parse(
      """
        [[Dual Radio]]
          type = RNodeMultiInterface
          enabled = yes
          port = /dev/cu.usbserial-multi

          [[[High Datarate]]]
            vport = 1
            frequency = 2400000000
            bandwidth = 1625000
            txpower = 7
            spreadingfactor = 5
            codingrate = 5

          [[[Low Datarate]]]
            interface_enabled = yes
            vport = 2
            frequency = 867200000
            bandwidth = 125000
            txpower = 7
            spreadingfactor = 8
            codingrate = 5
      """)
    XCTAssertEqual(
      cfg.interfaces.count, 1,
      "sub-blocks leaked out as top-level interfaces: "
        + "\(cfg.interfaces.map(\.name))")
    let multi = cfg.interfaces[0]
    XCTAssertEqual(
      multi.subBlocks.map(\.name), ["High Datarate", "Low Datarate"],
      "the radio rows must live inside their block, as configobj nests them")
    XCTAssertEqual(multi.subBlocks[0].int("frequency"), 2_400_000_000)
    XCTAssertEqual(multi.subBlocks[1].int("vport"), 2)
    XCTAssertEqual(
      multi["port"], "/dev/cu.usbserial-multi",
      "the parent block's own keys stay its own")
  }

  // MARK: - The three types construct

  func testASerialBlockConstructs() throws {
    let stack = makeStack()
    try stack.synthesizeInterfaces(
      from: parse(
        """
          [[Direct Serial]]
            type = SerialInterface
            enabled = yes
            port = /dev/cu.usbserial-ser
            speed = 57600
            parity = E
        """))
    guard let iface = stack.transport.interfaces.first(where: { $0.name == "Direct Serial" })
    else {
      return XCTFail(
        "a SerialInterface block must construct (Reticulum.py:1024-1026); "
          + "the class exists and its config-facing init had no caller")
    }
    let serial = try XCTUnwrap(iface as? SerialInterface)
    XCTAssertEqual(serial.speed, 57600)
    XCTAssertEqual(serial.parity, .even, "parity = E parses as Python's serial.PARITY_EVEN")
  }

  /// Weave is disabled: its WDCL protocol still churns on RNS `master` and isn't documented
  /// well enough to port, so a `WeaveInterface` block takes the unknown-type path—an ERROR
  /// log and no interface—while the rest of the config still comes up.
  func testAWeaveBlockIsSkippedWhileWeaveIsDisabled() throws {
    let stack = makeStack()
    try stack.synthesizeInterfaces(
      from: parse(
        """
          [[Fabric]]
            type = WeaveInterface
            enabled = yes
            port = /dev/cu.usbserial-weave
          [[Radio]]
            type = SerialInterface
            enabled = yes
            port = /dev/cu.usbserial-radio
        """))
    let names = stack.transport.interfaces.map(\.name)
    XCTAssertFalse(names.contains("Fabric"), "a WeaveInterface block must not construct")
    XCTAssertTrue(names.contains("Radio"), "the other interfaces still come up")
  }

  func testAnRNodeMultiBlockConstructsWithItsSubInterfaces() throws {
    let stack = makeStack()
    try stack.synthesizeInterfaces(
      from: parse(
        """
          [[Dual Radio]]
            type = RNodeMultiInterface
            enabled = yes
            port = /dev/cu.usbserial-multi

            [[[High Datarate]]]
              vport = 1
              frequency = 2400000000
              bandwidth = 1625000
              txpower = 7
              spreadingfactor = 5
              codingrate = 5
        """))
    guard let iface = stack.transport.interfaces.first(where: { $0.name == "Dual Radio" })
    else {
      return XCTFail(
        "an RNodeMultiInterface block must construct "
          + "(Reticulum.py:1044-1047)")
    }
    let multi = try XCTUnwrap(iface as? RNodeMultiInterface)
    XCTAssertEqual(multi.subInterfaces.map(\.name), ["High Datarate"])
    XCTAssertEqual(multi.subInterfaces[0].index, 1, "vport binds the sub's index")
    XCTAssertEqual(multi.subInterfaces[0].frequency, 2_400_000_000)
  }

  // MARK: - Reference failure semantics

  func testASerialBlockWithoutAPortFailsConstruction() {
    let stack = makeStack()
    XCTAssertThrowsError(
      try stack.synthesizeInterfaces(
        from: parse(
          """
            [[Portless]]
              type = SerialInterface
              enabled = yes
          """)),
      "Python raises \"No port specified for ...\" (SerialInterface.py) and rnsd "
        + "panics; constructing nothing silently is the bugs/031 shape"
    ) { error in
      XCTAssertEqual(
        error as? InterfaceConstructionError,
        .missingKey(interface: "Portless", key: "port"))
    }
  }

  func testAnRNodeMultiBlockWithoutSubInterfacesFailsConstruction() {
    let stack = makeStack()
    XCTAssertThrowsError(
      try stack.synthesizeInterfaces(
        from: parse(
          """
            [[Empty Multi]]
              type = RNodeMultiInterface
              enabled = yes
              port = /dev/cu.usbserial-multi
          """)),
      "Python raises ValueError(\"No subinterfaces configured\") "
        + "(RNodeMultiInterface.py:220-222)")
  }

  /// A sub-block is enabled when its own `interface_enabled` is true **or the parent used the
  /// literal `enabled` spelling** (`RNodeMultiInterface.py:178`,`:188`)—a parent enabled via
  /// `interface_enabled` doesn't blanket-enable its subs.
  ///
  /// Faithfully quirky.
  func testSubInterfaceEnablementFollowsThePythonQuirk() {
    let stack = makeStack()
    XCTAssertThrowsError(
      try stack.synthesizeInterfaces(
        from: parse(
          """
            [[Quirk Multi]]
              type = RNodeMultiInterface
              interface_enabled = yes
              port = /dev/cu.usbserial-multi

              [[[Silent Radio]]]
                vport = 1
                frequency = 867200000
                bandwidth = 125000
                txpower = 7
                spreadingfactor = 8
                codingrate = 5
          """)),
      "with the parent enabled via interface_enabled and the sub carrying no "
        + "interface_enabled of its own, Python counts zero enabled subs and raises "
        + "ValueError(\"No subinterfaces enabled\")")
  }

  // MARK: - PipeInterface

  private func pipeBlock(_ extra: String = "") -> ReticulumConfig {
    parse(
      """
        [[Pipes]]
          type = PipeInterface
          enabled = yes
          command = netcat -l 5757
      \(extra)
      """)
  }

  func testAPipeBlockBuildsAPipeInterface() throws {
    let child = PipeInterfaceTests.FakeChild()
    InterfaceTransportFactories.pipe = { child }
    let stack = makeStack()
    try stack.synthesizeInterfaces(from: pipeBlock("      respawn_delay = 2.5"))
    let pipe = try XCTUnwrap(
      stack.transport.interfaces.first { $0.name == "Pipes" } as? PipeInterface)
    defer { pipe.stop() }
    XCTAssertEqual(pipe.command, "netcat -l 5757")
    XCTAssertEqual(pipe.respawnDelay, 2.5, "c.as_float(\"respawn_delay\"), PipeInterface.py:68")
    XCTAssertEqual(child.spawned, [["netcat", "-l", "5757"]])
    XCTAssertTrue(pipe.isOnline)
  }

  func testAPipeBlockRespawnsEveryFiveSecondsByDefault() throws {
    InterfaceTransportFactories.pipe = { PipeInterfaceTests.FakeChild() }
    let stack = makeStack()
    try stack.synthesizeInterfaces(from: pipeBlock())
    let pipe = try XCTUnwrap(
      stack.transport.interfaces.first { $0.name == "Pipes" } as? PipeInterface)
    defer { pipe.stop() }
    XCTAssertEqual(pipe.respawnDelay, 5, "PipeInterface.py:73-74")
  }

  func testAPipeBlockWithoutACommandFailsConstruction() {
    InterfaceTransportFactories.pipe = { PipeInterfaceTests.FakeChild() }
    let stack = makeStack()
    XCTAssertThrowsError(
      try stack.synthesizeInterfaces(
        from: parse(
          """
            [[Pipes]]
              type = PipeInterface
              enabled = yes
          """)),
      "ValueError(\"No command specified for PipeInterface\"), PipeInterface.py:70-71"
    ) { error in
      XCTAssertEqual(
        error as? InterfaceConstructionError,
        .missingKey(interface: "Pipes", key: "command"))
    }
    XCTAssertTrue(stack.transport.interfaces.isEmpty)
  }

  func testAPipeBlockWithAnUnreadableRespawnDelayFailsConstruction() {
    InterfaceTransportFactories.pipe = { PipeInterfaceTests.FakeChild() }
    let stack = makeStack()
    XCTAssertThrowsError(
      try stack.synthesizeInterfaces(from: pipeBlock("      respawn_delay = soon")),
      "as_float raises ValueError"
    ) { error in
      XCTAssertEqual(
        error as? InterfaceConstructionError,
        .invalidValue(interface: "Pipes", key: "respawn_delay", value: "soon"))
    }
    XCTAssertTrue(stack.transport.interfaces.isEmpty)
  }

  func testAPipeWhoseChildWontSpawnFailsConstruction() {
    let child = PipeInterfaceTests.FakeChild()
    child.spawnError = PipeInterfaceTests.SpawnFailure()
    InterfaceTransportFactories.pipe = { child }
    let stack = makeStack()
    XCTAssertThrowsError(
      try stack.synthesizeInterfaces(from: pipeBlock()),
      "PipeInterface.__init__ re-raises, and Reticulum.py panics")
    XCTAssertTrue(
      stack.transport.interfaces.isEmpty, "the failed interface isn't left registered")
  }

  /// Off macOS there's no `pipe` factory, and the block takes the unknown-type path: an ERROR
  /// log naming it, and the other interfaces still come up.
  func testAPipeBlockOnAPlatformWithoutSubprocessesTakesTheUnknownTypePath() throws {
    InterfaceTransportFactories.pipe = nil
    let savedHandler = Reticulum.logHandler
    defer { Reticulum.logHandler = savedHandler }
    let lock = NSLock()
    let errors = Locked<[String]>(wrappedValue: [])
    Reticulum.logHandler = { message, level in
      if level == .error { lock.withLock { errors.wrappedValue.append(message) } }
    }
    let stack = makeStack()
    XCTAssertNoThrow(try stack.synthesizeInterfaces(from: pipeBlock()))
    XCTAssertTrue(stack.transport.interfaces.isEmpty)
    XCTAssertTrue(
      lock.withLock { errors.wrappedValue }.contains {
        $0.hasPrefix("Unsupported interface type 'PipeInterface' for interface 'Pipes'")
      })
  }
}
