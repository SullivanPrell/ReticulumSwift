# ReticulumSwift

> **Reticulum is the work of [Mark Qvist](https://github.com/markqvist).**
> ReticulumSwift is a community translation of his Python reference
> implementation into Swift. It isn't an official Reticulum project or a
> clean-room implementation. The canonical project, the protocol, and the
> reference implementation live at
> [github.com/markqvist/Reticulum](https://github.com/markqvist/Reticulum).
> Start there to learn Reticulum itself. See [Provenance](#provenance).

A Swift port of the [Reticulum Network Stack](https://reticulum.network) for
Apple platforms, built to interoperate with the Python reference
implementation.

[![Platforms](https://img.shields.io/badge/platforms-iOS%2018%2B%20%7C%20macOS%2015%2B%20%7C%20tvOS%2018%2B%20%7C%20watchOS%2011%2B-blue)](#requirements)
[![Swift](https://img.shields.io/badge/Swift-6.2-orange)](https://swift.org)
[![CI](https://github.com/SullivanPrell/ReticulumSwift/actions/workflows/ci.yml/badge.svg)](https://github.com/SullivanPrell/ReticulumSwift/actions/workflows/ci.yml)
[![Coverage](https://img.shields.io/badge/coverage-78%25-green)](#run-the-tests)
[![License](https://img.shields.io/badge/license-Reticulum-lightgrey)](LICENSE)

Reticulum is a cryptography-based networking stack for building local and
wide-area networks with readily available hardware. It runs over anything from
packet radio and LoRa to TCP/IP and I2P. Every destination has a
self-certifying cryptographic address, and Reticulum encrypts every packet end
to end by default.

ReticulumSwift translates that stack into Swift and tracks Python Reticulum
(RNS 1.6.2). Swift and Python nodes share one network in the interoperability
suite, where they exchange announces, establish links, and transfer resources.

## The ReticulumSwift stack

This repository is the foundation. Three packages build on it, matching the
Python ecosystem, and the RetiOS app uses all four:

| Package | Description | Repository |
|---------|-----------|------|
| ReticulumSwift | Core stack: identity, transport, links, resources, interfaces, `rnsd` | *(this repository)* |
| LXMFSwift | Lightweight Extensible Message Format: store-and-forward messaging | [LXMFSwift](https://github.com/SullivanPrell/LXMFSwift) |
| LXSTSwift | Reticulum audio/video streaming (codec2 / opus, Telephone) | [LXSTSwift](https://github.com/SullivanPrell/LXSTSwift) |
| NomadNetSwift | NomadNet: Micron pages, Browser, node, RRC chat rooms | [NomadNetSwift](https://github.com/SullivanPrell/NomadNetSwift) |
| RetiOS | Reference iOS/macOS app consuming all four packages | [RetiOS](https://github.com/SullivanPrell/RetiOS) |

The stack's goal is a complete Reticulum client for iOS and macOS, in the spirit
of the Meshtastic app, that interoperates with every standard Reticulum node.

## Status

ReticulumSwift is **experimental**. It covers the core layers of Reticulum
1.6.2 and the standard interfaces listed below. It hasn't had an independent
security review and doesn't replace the reference implementation. The Python
implementation is the authority on how Reticulum behaves. Where this port
differs from it, the port is wrong.

| Layer | State |
|-------|-------|
| Cryptography (Curve25519, Token, HKDF, HMAC, ratchets) | ✅ |
| Identity / Destination / Packet / Announce | ✅ wire-compatible |
| Transport (routing, paths, relay, dedup, blackholing, rate-limit) | ✅ |
| Link (handshake, keepalive, MTU, request/response) | ✅ |
| Resource (segmented transfer + windowed retransmit) | ✅ |
| Channel / Buffer | ✅ |
| IFAC (deterministic Ed25519) | ✅ wire-compatible |
| `rnsd` daemon + RPC + shared instance | ✅ configuration-compatible |

An XCTest suite covers about 78% of lines, and a live interoperability suite
tests wire compatibility against Python RNS. See
[Interoperability](Sources/ReticulumSwift/ReticulumSwift.docc/Interoperability.md). The tests show interoperation in the cases
they cover, not parity in every case.

### Interfaces

TCP client/server · UDP · AutoInterface (mDNS) · Backbone · Local · RNode
(LoRa) · RNodeMulti · I2P (embedded i2pd) · Serial · KISS · AX.25 KISS · Pipe
(macOS).

Weave is disabled because its wire protocol is still changing upstream. A
`WeaveInterface` block logs an error and creates no interface. On Apple
platforms, Backbone runs as a client only. `PipeInterface` runs on macOS only,
because iOS, tvOS, and watchOS can't start a child process.

See [Interfaces](Sources/ReticulumSwift/ReticulumSwift.docc/Interfaces.md) to configure each one.

## Requirements

- Swift 6.2+ (Xcode 26+ on Apple platforms)
- iOS 18+ / macOS 15+ / tvOS 18+ / watchOS 11+
- SwiftPM downloads the embedded i2pd binary from a GitHub Release (a
  checksummed `binaryTarget`), which the *Build binaries* workflow builds from
  pinned source. A normal `git clone` and `swift build` need no extra steps.

## Installation

Add the package to your `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/SullivanPrell/ReticulumSwift.git", from: "1.0.0")
],
targets: [
    .target(name: "MyApp", dependencies: ["ReticulumSwift"])
]
```

Or, in Xcode, choose **File ▸ Add Package Dependencies…** and paste the
repository URL.

## Get started

```swift
import ReticulumSwift

// Bring up the stack with on-disk storage for identity, paths, and ratchets.
let stack = Reticulum(configuration: .init(
    storagePath: URL.documentsDirectory.appendingPathComponent("reticulum")
))
try stack.start()

// A self-certifying identity, persisted across launches.
let identity = try stack.loadOrCreateIdentity()

// An inbound destination others can address.
let destination = try Destination(
    identity: identity,
    direction: .in,
    kind: .single,
    appName: "example",
    aspects: ["demo"]
)
stack.transport.register(destination: destination)

// Reach the wider network over a TCP interface (e.g. a public hub or a Python node).
let tcp = TCPClientInterface(name: "hub", host: "192.0.2.10", port: 4242)
stack.transport.register(interface: tcp)
try tcp.start()

// Learn about peers as their announces arrive.
stack.transport.onAnnounceReceived = { decoded, iface in
    print("announce from \(decoded.identity.hexHash) via \(iface.name)")
}

// Tell the network this destination exists.
_ = try stack.transport.announce(destination: destination, appData: Data("hello".utf8))
```

## Run a node (`rnsd`)

ReticulumSwift ships `rnsd`, a daemon that reads the same INI configuration as
Python's `rnsd` and uses the same default `~/.reticulum` directory:

```sh
swift run rnsd            # uses ~/.reticulum/config (writes a default if missing)
swift run rnsd -v         # info logging
swift run rnsd --help
```

[Running locally](Sources/ReticulumSwift/ReticulumSwift.docc/RunningLocally.md) covers a full local network:
toolchain setup, configuration, connecting to the public testnet, and pairing
with a Python node.

## Documentation

The code wiki is a DocC catalog. Read it on GitHub, or run `make docs` and open
`.build/docs/ReticulumSwift.doccarchive` in Xcode to browse it with the API reference.

| Document | Contents |
|-----|----------|
| [Running locally](Sources/ReticulumSwift/ReticulumSwift.docc/RunningLocally.md) | Build, test, run `rnsd`, connect to a network |
| [Architecture](Sources/ReticulumSwift/ReticulumSwift.docc/Architecture.md) | Source map, locks, and where to make a change |
| [Interfaces](Sources/ReticulumSwift/ReticulumSwift.docc/Interfaces.md) | Every interface and how to configure it |
| [Interoperability](Sources/ReticulumSwift/ReticulumSwift.docc/Interoperability.md) | Wire compatibility and testing against Python |
| [Compatibility](Compatibility/README.md) | The reference examples, run against this package |
| [CONTRIBUTING.md](CONTRIBUTING.md) | Development workflow, conventions, rebuilding CI2PD |

## Run the tests

```sh
swift test                              # the full suite
swift test --filter <TestSuiteName>     # a single suite
```

For `SwiftShims` module-cache errors, run `rm -rf .build && swift test`.

## Contact

Report bugs and request features in
[GitHub issues](https://github.com/SullivanPrell/ReticulumSwift/issues). Report
security problems privately, as [SECURITY.md](SECURITY.md) describes.

## Provenance

ReticulumSwift is a translation of the Python reference implementation of
Reticulum, not an independent or clean-room implementation of the protocol.
Its authors wrote it from the Python source. Types, functions, constants, and
control flow mirror their Python counterparts, and doc comments throughout
`Sources/` cite the Python file, function, or line each part translates. That
makes ReticulumSwift a derivative work of Reticulum, so it carries Reticulum's
copyright notice and license. See [LICENSE](LICENSE) and [NOTICE](NOTICE).

Its authors wrote most of the code with machine assistance (Claude Code).
Commits made that way carry a `Co-Authored-By: Claude` trailer.

## License

ReticulumSwift is released under the Reticulum License, a permissive MIT-style
license with two binding conditions inherited from upstream Reticulum: the
software **may not be used in systems that can purposefully harm human
beings**, and it **may not be used to create AI/ML/LLM training datasets**. See
[LICENSE](LICENSE).

ReticulumSwift is a derivative work of
[Reticulum](https://github.com/markqvist/Reticulum) by Mark Qvist, as
[Provenance](#provenance) describes. See [NOTICE](NOTICE) and
[docs/THIRD-PARTY.md](docs/THIRD-PARTY.md) for attribution and bundled-binary
licenses (i2pd, Boost, OpenSSL).
