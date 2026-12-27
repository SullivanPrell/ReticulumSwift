# Architecture

How the package is organized, and where to make a change.

## Layers

Each layer uses only the ones below it:

```
apps        LXMFSwift · LXSTSwift · NomadNetSwift · your app
transfers   Resource · Channel · Buffer
links       Link
routing     Transport: paths, announces, relaying, tunnels
packets     Identity · Destination · Packet · Announce
crypto      Token · AES · HKDF · HMAC · MsgPack
media       Interface: TCP, UDP, Auto, RNode, I2P, and others
```

## Source map

### The library: `Sources/ReticulumSwift`

| Path | Contents |
|------|----------|
| `Reticulum.swift` | ``Reticulum``: starting and stopping the stack, and building interfaces from config |
| `ReticulumConfig.swift` | ``ReticulumConfig``: the config file parser |
| `Constants.swift` | Wire-format numbers |
| `Announce.swift` | ``Announce``: packing and checking announces |
| `Discovery.swift` | ``DestinationAnnouncer``: announcing a destination on a timer |
| `InterfaceAnnouncer.swift` | Publishing this node's own interfaces |
| `InterfaceDiscovery.swift` | Finding and connecting to published interfaces |
| `Resolver.swift` | ``Resolver``: names for destination hashes |
| `Stamps.swift` | Proof-of-work stamps on announces and link requests |
| `Utilities.swift` | Formatting for sizes, speeds, times, and hashes |
| `Cryptography/` | Tokens, ciphers, hashes, MessagePack, and the libsodium calls |
| `Identity/` | ``Identity``: keys, encryption, signatures, and ratchets |
| `Destination/` | ``Destination``: hashes, announces, and request handlers |
| `Packet/` | ``Packet`` and ``PacketReceipt`` |
| `Link/` | ``Link``, and requests over a link |
| `Channel/`, `Buffer/` | Ordered messages and byte streams over a link |
| `Resource/` | Large transfers, and compression |
| `Transport/` | ``Transport``, its queues, and the files it saves |
| `Interfaces/` | One file per interface, plus framing, sockets, and counters |

### The command-line tools: `Sources/ReticulumSwift/Utilities` and `Sources/rn*`

Most of each tool is in the library, where tests can reach it. Its `main.swift` reads
arguments, connects the parts, and sets the exit code.

| Tool | Does | Logic in `Utilities/` |
|------|------|-----------------------|
| `rnsd` | Runs a node | `RNSDApp`, `DaemonBootstrap` |
| `rnstatus` | Shows interface status | `RNStatus*` |
| `rnpath` | Shows and drops paths | `RNPath*` |
| `rnprobe` | Probes a destination | `NetworkProbe*` |
| `rncp` | Copies files | `RNCopy*` |
| `rnid` | Manages identities and signatures | `RNID/` |
| `rnx` | Runs a command on another node | `RNX/` |
| `rngit`, `git-remote-rns` | Serve and use Git repositories | `RNGit/` |
| `rngcs` | Signs Git commits | `RNGit/RNGCSApp` |
| `rnir`, `rnpkg` | Start the stack and exit, as Python's do | `RNSDApp` |

The tools share `ArgumentParser` and `ArgparseHelp`, which match Python's
`argparse`, and `RPCServer` and `RPCClient`, which speak Python's control protocol
on port `37429`. `RNSH/` holds the remote shell protocol for apps that need it.

### Everything else

| Path | Contents |
|------|----------|
| `Sources/CBZip2` | The system bzip2 library |
| `Sources/CI2PDCShims` | Headers for the prebuilt i2pd library |
| `Tests/ReticulumSwiftTests` | Unit tests |
| `Compatibility/` | Python's own examples, run against this package |
| `Benchmarks/` | Speed measurements |

## Mapping to Python

Python's `snake_case` names become `camelCase`: `expand_name` is `expandName`. Doc
comments cite the Python line they translate.

| Swift | Python `RNS` |
|-------|--------------|
| ``Reticulum`` | `Reticulum.py` |
| ``Transport`` | `Transport.py` |
| ``Identity`` | `Identity.py` |
| ``Destination`` | `Destination.py` |
| ``Packet``, ``PacketReceipt`` | `Packet.py` |
| ``Link`` | `Link.py` |
| ``Resource``, ``ResourceTransfer`` | `Resource.py` |
| ``Channel`` | `Channel.py` |
| `Interfaces/` | `Interfaces/` |
| `Utilities/` | `Utilities/` |

## How a packet arrives

1. An interface reads bytes, removes the framing, and calls the transport on its own
   thread.
2. ``Transport`` checks the access code, drops duplicates, and applies the announce
   and path-request limits.
3. The packet joins a queue for its class: data, announce, path request, or
   ingress-limited. A full queue drops the packet and counts it for `rnstatus -q`.
4. One worker takes packets from the queues, data first, so a flood of announces
   doesn't delay messages. It routes each packet or hands it to a destination or link.

## Design choices

- The library runs inside the app. `rnsd` also opens Python's control port, so Python
  tools can query a Swift node.
- ``Transport`` keeps the state that has to survive a restart. It writes known
  destinations, paths, ratchets, and seen packets to `storagePath` when the stack stops
  or calls ``Reticulum/checkpoint()``.
- Curve25519 runs on libsodium, which is faster at it and signs the way Python does.
  Everything else runs on Apple's CryptoKit, CommonCrypto, and Security.

## Threads and locks

``Transport`` isn't an actor. Interface threads and the worker call it at the same time,
so locks guard its tables. Callbacks run on the worker, so return from them quickly, and
don't call one while you hold a lock.

## Common changes

| To | Change | Test in |
|----|--------|---------|
| Add an interface | A type in `Interfaces/`, and the construction switch in `Reticulum.swift` | `InterfaceConstructionTests` |
| Add a config option | ``ReticulumConfig``, and where `Reticulum.swift` applies it | `PerInterfaceConfigTests` |
| Change routing or announces | ``Transport`` | The suite named for the behavior |
| Change bytes on the wire | The type that packs them | `WireGoldenBytesTests` |
| Change a tool's output | Its files in `Utilities/` | The suite named for the tool |
| Save something new to disk | `StorageInventory`, which lists every path | `StorageInventoryTests` |
