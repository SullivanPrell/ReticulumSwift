//===----------------------------------------------------------------------===//
// Copyright (c) 2026 ReticulumSwift contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import Benchmark
import Foundation
import ReticulumSwift

/// A registered interface that delivers nothing on its own; the benchmark feeds Transport directly.
final class SinkInterface: Interface {
  var name = "bench"
  var bitrate = 10_000_000
  var isOnline = true
  var hwMtu: Int? = 500
  var inboundHandler: ((Packet, any Interface) -> Void)?
  func start() throws {}
  func stop() {}
  func send(_ packet: Packet) throws {}
}

/// A 400-byte payload: a full single-packet data MDU, the common case on the wire.
let payload = Data((0..<400).map { UInt8(truncatingIfNeeded: $0) })

func dataPacket(_ data: Data, to hash: Data) -> Packet {
  Packet(destinationType: .plain, packetType: .data, destinationHash: hash, data: data)
}

let benchmarks: @Sendable () -> Void = {
  Benchmark.defaultConfiguration = .init(
    metrics: [.wallClock, .cpuTotal, .throughput],
    warmupIterations: 100,
    maxDuration: .seconds(2),
    maxIterations: 10_000
  )

  let hash = Data(repeating: 0xAB, count: 16)

  Benchmark("Packet.pack") { benchmark in
    let packet = dataPacket(payload, to: hash)
    benchmark.startMeasurement()
    for _ in benchmark.scaledIterations {
      blackHole(try packet.pack())
    }
  }

  Benchmark("Packet.unpack") { benchmark in
    let raw = try dataPacket(payload, to: hash).pack()
    benchmark.startMeasurement()
    for _ in benchmark.scaledIterations {
      blackHole(try Packet.unpack(raw))
    }
  }

  Benchmark("Token.encrypt") { benchmark in
    let token = try Token(key: Data(repeating: 0x11, count: 64))
    benchmark.startMeasurement()
    for _ in benchmark.scaledIterations {
      blackHole(try token.encrypt(payload))
    }
  }

  Benchmark("Token.decrypt") { benchmark in
    let token = try Token(key: Data(repeating: 0x11, count: 64))
    let ciphertext = try token.encrypt(payload)
    benchmark.startMeasurement()
    for _ in benchmark.scaledIterations {
      blackHole(try token.decrypt(ciphertext))
    }
  }

  Benchmark("HDLC.frame+feed (8 frames)") { benchmark in
    let raw = try dataPacket(payload, to: hash).pack()
    let stream = Data((0..<8).map { _ in HDLC.frame(raw) }.joined())
    let decoder = HDLC.FrameDecoder()
    benchmark.startMeasurement()
    for _ in benchmark.scaledIterations {
      blackHole(HDLC.frame(raw))
      blackHole(decoder.feed(stream, hwMtu: 500))
    }
  }

  Benchmark("MsgPack.encode+decode") { benchmark in
    let value = MsgPack.Value.array([
      .bytes(hash), .double(1_733_400_000.5), .uint(42), .string("lxmf.delivery"), .bytes(payload),
    ])
    benchmark.startMeasurement()
    for _ in benchmark.scaledIterations {
      blackHole(try MsgPack.decode(MsgPack.encode(value)))
    }
  }

  // Each iteration carries a distinct payload: Transport's packet hashlist drops repeats.
  Benchmark("Transport.inbound (plain data, local destination)") { benchmark in
    let transport = Transport()
    let destination = try Destination(identity: nil, direction: .in, kind: .plain, appName: "bench")
    transport.register(destination: destination)
    let interface = SinkInterface()
    transport.register(interface: interface)
    let packets = try (0..<benchmark.scaledIterations.count).map { i -> Packet in
      var data = payload
      withUnsafeBytes(of: UInt64(i).bigEndian) { data.replaceSubrange(0..<8, with: $0) }
      return try Packet.unpack(dataPacket(data, to: destination.hash).pack())
    }
    var delivered = 0
    destination.onPacketReceived = { _, _ in delivered += 1 }
    benchmark.startMeasurement()
    for packet in packets {
      interface.inboundHandler?(packet, interface)
    }
    benchmark.stopMeasurement()
    // A drop before delivery would time the wrong path.
    precondition(delivered == packets.count, "delivered \(delivered) of \(packets.count)")
  }

  // The lock benchmarks run 1000 operations per iteration: one is too short to time alone.
  Benchmark("Locked get+set (1000)") { benchmark in
    let box = Locked(wrappedValue: 0)
    benchmark.startMeasurement()
    for _ in benchmark.scaledIterations {
      for _ in 0..<1000 { box.wrappedValue = box.wrappedValue &+ 1 }
    }
    benchmark.stopMeasurement()
    blackHole(box.wrappedValue)
  }

  Benchmark("LockedFlag get (1000)") { benchmark in
    let flag = LockedFlag(true)
    benchmark.startMeasurement()
    for _ in benchmark.scaledIterations {
      for _ in 0..<1000 { blackHole(flag.value) }
    }
  }

  Benchmark("InterfaceCounters.addRx (1000)") { benchmark in
    let counters = InterfaceCounters()
    benchmark.startMeasurement()
    for _ in benchmark.scaledIterations {
      for _ in 0..<1000 { counters.addRx(bytes: 400) }
    }
    benchmark.stopMeasurement()
    blackHole(counters.snapshot())
  }

  Benchmark("Reticulum.log below level") { benchmark in
    Reticulum.globalLogLevel = .notice
    benchmark.startMeasurement()
    for _ in benchmark.scaledIterations {
      Reticulum.log("bench", level: .debug)
    }
  }
}
