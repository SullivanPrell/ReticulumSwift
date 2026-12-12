# ReticulumSwift

> **Reticulum is the work of [Mark Qvist](https://github.com/markqvist).** ReticulumSwift
> is a community translation of his Python reference implementation into Swift. It's
> **not an official Reticulum project** and **not a clean-room implementation**. The
> canonical project, the protocol, and the reference implementation live at
> **[github.com/markqvist/Reticulum](https://github.com/markqvist/Reticulum)**; start there
> to understand Reticulum itself. See [Provenance](#provenance).

A Swift port of the [Reticulum Network Stack](https://reticulum.network) for Apple
platforms, built to interoperate with the Python reference implementation.

[![Platforms](https://img.shields.io/badge/platforms-iOS%2018%2B%20%7C%20macOS%2015%2B%20%7C%20tvOS%2018%2B%20%7C%20watchOS%2011%2B-blue)](#requirements)
[![Swift](https://img.shields.io/badge/Swift-6.2-orange)](https://swift.org)
[![CI](https://github.com/SullivanPrell/ReticulumSwift/actions/workflows/ci.yml/badge.svg)](https://github.com/SullivanPrell/ReticulumSwift/actions/workflows/ci.yml)
[![Coverage](https://img.shields.io/badge/coverage-78%25-green)](#testing)
[![License](https://img.shields.io/badge/license-Reticulum-lightgrey)](LICENSE)

Reticulum is a cryptography-based networking stack for building local and wide-area
networks with readily available hardware—operable over anything from packet radio
and LoRa to TCP/IP and I2P. A self-certifying cryptographic address
identifies every destination, and every packet carries end-to-end encryption by
default.

**ReticulumSwift** translates that stack into Swift. It tracks Python Reticulum
(RNS 1.5.5). The interoperability suite runs Swift and Python nodes on one network,
where they exchange announces, establish links, and transfer resources.

---

## The ReticulumSwift stack

This repository is the foundation. Four packages build on top of it, mirroring the
Python ecosystem:

| Package | What it's | Repo |
|---------|-----------|------|
| **ReticulumSwift** | Core stack: identity, transport, links, resources, interfaces, `rnsd` | *(this repo)* |
| **LXMFSwift** | Lightweight Extensible Message Format—store-and-forward messaging | [LXMFSwift](https://github.com/SullivanPrell/LXMFSwift) |
| **LXSTSwift** | Reticulum audio/video streaming (codec2 / opus, Telephone) | [LXSTSwift](https://github.com/SullivanPrell/LXSTSwift) |
| **NomadNetSwift** | NomadNet: Micron pages, Browser, node, RRC chat rooms | [NomadNetSwift](https://github.com/SullivanPrell/NomadNetSwift) |
| **RetiOS** | Reference iOS/macOS app consuming all four packages | [RetiOS](https://github.com/SullivanPrell/RetiOS) |

The goal of the stack is a complete iOS/macOS Reticulum experience—think
"Meshtastic for Reticulum"—that interoperates with every standard Reticulum node.

---

## Status

ReticulumSwift is **experimental**. It covers the core layers of Reticulum 1.5.5 and
the standard interfaces listed below, but it hasn't had an independent security review
and isn't a substitute for the reference implementation. The Python implementation is
the authority on how Reticulum behaves. Where this port differs from it, the port is
wrong.

| Layer | State |
|-------|-------|
| Cryptography (Curve25519, Token, HKDF, HMAC, ratchets) | ✅ |
| Identity / Destination / Packet / Announce | ✅ wire-compatible |
| Transport (routing, paths, relay, dedup, blackholing, rate-limit) | ✅ |
| Link (handshake, keepalive, MTU, request/response) | ✅ |
| Resource (segmented transfer + windowed retransmit) | ✅ |
| Channel / Buffer | ✅ |
| IFAC (deterministic Ed25519) | ✅ wire-compatible |
| `rnsd` daemon + RPC + shared instance | ✅ config-compatible |

An XCTest suite covers behavior (3,580 tests, ~78% line coverage), and a live
interoperability suite tests wire compatibility against Python RNS—see
[docs/INTEROP.md](docs/INTEROP.md). Passing tests show interoperation in the cases
tested, not parity in every case.

### Interfaces

TCP client/server · UDP · AutoInterface (mDNS) · Backbone · Local · RNode (LoRa) ·
RNodeMulti · I2P (embedded i2pd) · Serial · KISS · AX.25 KISS · Pipe (macOS).
Weave is disabled: its wire protocol is still changing upstream, so a `WeaveInterface` block
logs an error and isn't created. Backbone
runs as a client only on Apple platforms. `PipeInterface` runs on macOS only, because iOS,
tvOS and watchOS can't start a child process.

See [docs/INTERFACES.md](docs/INTERFACES.md) for configuration of each.

---

## Requirements

- Swift 6.2+ (Xcode 26+ on Apple platforms)
- iOS 18+ / macOS 15+ / tvOS 18+ / watchOS 11+
- SwiftPM fetches the embedded i2pd binary automatically from a GitHub Release
  (a checksummed `binaryTarget`), built from pinned source by the
  *Build binaries* workflow—a normal `git clone` + `swift build` is all you need.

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

Or, in Xcode, choose **File ▸ Add Package Dependencies…** and paste the repository URL.

## Quick start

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

## Running a node (`rnsd`)

ReticulumSwift ships `rnsd`, a daemon that reads the same INI config as Python's
`rnsd` and defaults to the same `~/.reticulum` directory:

```sh
swift run rnsd            # uses ~/.reticulum/config (writes a default if missing)
swift run rnsd -v         # info logging
swift run rnsd --help
```

For a full local-network walkthrough—toolchain setup, configuration, connecting
to the public testnet, and pairing with a Python node—see
**[docs/RUNNING-LOCALLY.md](docs/RUNNING-LOCALLY.md)**.

---

## Documentation

| Doc | Contents |
|-----|----------|
| [docs/RUNNING-LOCALLY.md](docs/RUNNING-LOCALLY.md) | Build, test, run `rnsd`, connect to a network |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | Module map and how it mirrors Python RNS |
| [docs/INTERFACES.md](docs/INTERFACES.md) | Every interface and how to configure it |
| [docs/INTEROP.md](docs/INTEROP.md) | Wire compatibility and testing against Python |
| [Compatibility](Compatibility/README.md) | The reference examples, run against this package |
| [CONTRIBUTING.md](CONTRIBUTING.md) | Dev workflow, conventions, rebuilding CI2PD |

## Testing

```sh
swift test                              # 2358 tests
swift test --filter <TestSuiteName>     # a single suite
```

If you hit `SwiftShims` module-cache errors: `rm -rf .build && swift test`.

---

## Provenance

ReticulumSwift is a translation of the Python reference implementation of Reticulum,
not an independent or clean-room implementation of the protocol. Its authors wrote it
from the Python source, and the code follows that source closely: types, functions, constants, and
control flow mirror their Python counterparts, and doc comments throughout
`Sources/` cite the Python file, function, or line that each part translates. That
makes it a derivative work of Reticulum. It carries Reticulum's copyright notice and
license. See [LICENSE](LICENSE) and [NOTICE](NOTICE).

Its authors wrote most of the code with machine assistance (Claude Code). Commits made
that way carry a `Co-Authored-By: Claude` trailer.

---

## License

ReticulumSwift is released under the **Reticulum License**—a permissive MIT-style
license with two binding conditions inherited from upstream Reticulum: the software
**may not be used in systems that can purposefully harm human beings**, and it **may
not be used to create AI/ML/LLM training datasets**. See [LICENSE](LICENSE).

ReticulumSwift is a derivative work of [Reticulum](https://github.com/markqvist/Reticulum)
by Mark Qvist, as [Provenance](#provenance) describes. See [NOTICE](NOTICE) and
[docs/THIRD-PARTY.md](docs/THIRD-PARTY.md) for attribution and bundled-binary licenses
(i2pd, Boost, OpenSSL).
