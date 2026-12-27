# Architecture

ReticulumSwift mirrors the structure of the Python Reticulum reference
implementation (`RNS`) closely enough that the two are wire-compatible. Where
Python uses snake_case, Swift uses the camelCase equivalent (`expand_name` →
`expandName`); otherwise types and responsibilities line up one-to-one.

## Layer overview

```
            ┌──────────────────────────────────────────────┐
   apps     │  LXMFSwift · LXSTSwift · NomadNetSwift · …     │
            └──────────────────────────────────────────────┘
                               │
            ┌──────────────────────────────────────────────┐
   high     │  Resource   Channel   Buffer   Link            │
            ├──────────────────────────────────────────────┤
   routing  │  Transport (paths, announces, relay, tunnels)  │
            ├──────────────────────────────────────────────┤
   identity │  Identity   Destination   Packet   Announce     │
            ├──────────────────────────────────────────────┤
   crypto   │  Token · AES-CBC · HKDF · HMAC · Hashes · MsgPack│
            ├──────────────────────────────────────────────┤
   links    │  Interface protocol + TCP/UDP/Auto/RNode/I2P/…  │
            └──────────────────────────────────────────────┘
```

## Source map

```
Sources/ReticulumSwift/
├── Reticulum.swift          Entry point, stack lifecycle (start/stop), config, identity load
├── Constants.swift          Wire-format numeric constants
├── Announce.swift           Announce packet encode / decode / validate
├── Discovery.swift          Interface discovery
├── Resolver.swift           Path / announce resolution, label→hash address book
├── ReticulumConfig.swift    INI config parser (Python-compatible)
├── Utilities.swift          prettyHex / prettySize / prettySpeed / prettyTime
├── Cryptography/
│   ├── AES.swift            AES-128/256-CBC
│   ├── HKDF.swift           HKDF-SHA256
│   ├── HMAC.swift           HMAC-SHA256
│   ├── Hashes.swift         fullHash / truncatedHash / randomHash
│   ├── MsgPack.swift        Minimal MsgPack encode / decode
│   ├── PKCS7.swift          PKCS#7 padding
│   └── Token.swift          IV + AES + HMAC token (Reticulum "Token")
├── Identity/Identity.swift  Keys, encrypt/decrypt, sign/verify, ratchets, recall/remember
├── Destination/Destination.swift   Hash computation, announce, link accept, requests
├── Packet/
│   ├── Packet.swift         Header pack/unpack, all packet types
│   └── PacketReceipt.swift  Delivery / proof tracking
├── Link/
│   ├── Link.swift           Establishment, keepalive, MTU, ratchets
│   └── LinkRequest.swift    Outbound link-request state
├── Transport/
│   ├── Transport.swift          Core routing: inbound, announce, path, tunnel
│   ├── AnnounceHandler.swift    AnnounceHandler protocol + dispatch
│   ├── AnnounceQueue.swift      Rate-limited announce queuing (announce cap)
│   ├── BlackholeManagement.swift Blackhole list + path pruning
│   ├── PacketCache.swift        Packet hashlist (duplicate suppression)
│   └── PathStore.swift          Path table persistence
├── Channel/Channel.swift    Reliable, ordered message channel
├── Buffer/Buffer.swift      RawChannelReader / Writer stream wrappers
├── Resource/
│   ├── Resource.swift           Multi-segment file/data transfer
│   ├── ResourceTransfer.swift   Transfer state machine
│   ├── BZip2Compressor.swift    Compression wrapper (CBZip2)
│   └── Compression.swift        Compression type enum
└── Interfaces/
    ├── Interface.swift          Interface protocol + base types
    ├── InterfaceState.swift     Per-interface mutable configuration
    ├── IngressControlState.swift Ingress burst / rate control
    ├── InterfaceFreqTracker.swift Announce / path-request frequency tracking
    ├── HDLC.swift / KISS framing
    ├── AutoInterface.swift      mDNS / UDP-multicast auto-discovery
    ├── BLEMeshInterface.swift   ble-reticulum mesh, one BLEMeshPeerInterface per peer
    ├── BackboneInterface.swift  High-bandwidth TCP backbone
    ├── LocalInterface.swift     Shared-instance loopback
    ├── RNodeInterface.swift     LoRa RNode over BLE / serial
    ├── RNodeMultiInterface.swift Multi-subinterface RNode
    ├── TCPClientInterface.swift / TCPServerInterface.swift / TCPInterface.swift
    ├── UDPInterface.swift
    └── (I2P, Serial, KISS, AX25KISS, Weave)
Sources/rnsd/main.swift       Daemon executable (config, shared instance, RPC)
Sources/CI2PDCShims/          Clang module wrapping the i2pd C API (see Package.swift notes)
```

## Key design choices

- Python Reticulum uses a multiprocessing RPC layer
  between the daemon and client tools. ReticulumSwift is in-process: callers use
  the `Reticulum` / `Transport` API directly. (`rnsd` still exposes the Python
  RPC port `37429` for compatibility with Python client tools.)
- Persistence lives on `Transport`. Known destinations, path table, ratchets,
  and packet hashlists snapshot to `storagePath` on `stop()` / `checkpoint()` and
  rehydrate on `start()`. Identities and ratchet privates persist alongside them.
- IFAC uses libsodium's deterministic Ed25519 (RFC 8032), so its codes match
  Python's bit for bit. `ifac_size` in the
  config is in **bits** (so `ifac_size = 64` means an 8-byte field).
- Curve25519 operations run on libsodium, which is faster at them than CryptoKit. The public
  API keeps CryptoKit's key types. Hashing, HMAC, AES-CBC and random bytes stay on CryptoKit,
  CommonCrypto and Security, which are faster at those.
- Inbound packets queue by traffic class. As in Python, each interface's reader
  thread runs the packet filter and announce and path-request admission, then queues the
  packet as data, announce, path request or ingress-limited. One drain worker,
  started by `Transport.start()`, takes the lowest non-empty class first, so data
  never waits behind an announce flood. A full class drops the packet and counts it
  for `rnstatus -q`. Set `usesInboundQueue = false` before `start()` to handle every
  packet on its reader thread instead.
- `Transport` isn't actor-isolated. Interface readers and the
  drain worker call into it concurrently, so locks guard its tables. Callbacks such
  as `onPacketDelivered` run on the drain worker while it runs.

## How it maps to Python

| ReticulumSwift | Python `RNS` |
|----------------|--------------|
| `Identity` | `RNS.Identity` |
| `Destination` | `RNS.Destination` |
| `Packet` / `PacketReceipt` | `RNS.Packet` / `RNS.PacketReceipt` |
| `Transport` | `RNS.Transport` |
| `Link` / `LinkRequest` | `RNS.Link` |
| `Resource` | `RNS.Resource` |
| `Channel` / `Buffer` | `RNS.Channel` / `RNS.Buffer` |
| `Cryptography.Token` | `RNS.Cryptography.Token` |
| `Interfaces.*` | `RNS.Interfaces.*` |

To trace a behavior against the reference, read the corresponding Python file, which
is the authoritative source: <https://github.com/markqvist/Reticulum>.
