# Changelog

All notable changes to ReticulumSwift are documented here. This project follows
[Semantic Versioning](https://semver.org).

## [2.1.2] - the announce cache clean stays small

### Fixed

- `Transport.cleanAnnounceCache()` reads and removes the saved announces in batches, so its memory no
  longer grows with the number of files. 2.0.0 made the jobs loop call it every five minutes. On an
  iPhone, a folder that nothing had cleaned before took the network extension past its memory limit.
  iOS then ended the process before it removed a file, so the same thing happened five minutes after
  each restart.

## [2.1.1] - a client no longer asks the instance for each path request

### Fixed

- A client of a shared instance no longer calls the instance for each repeated path request it hears.
  2.0.0 made `Transport.mediumPathTimeout()` ask the instance, and the receive path used it while it
  held the transport's lock. It uses the node's own interfaces again, as Python does
  (`Transport.py:2253`). A client with the wrong RPC key filled the instance's log with
  `RPC auth failed`.

## [2.1.0] - relaying on one interface, and one interface per local peer

### Added

- `TCPRNodeTransport`, and `port = tcp://<host>` in an `RNodeInterface` block, which reach an RNode
  over Wi-Fi (`RNodeInterface.py:188-193`).
- `AutoInterfacePeer`. An `AutoInterface` now spawns one interface per peer, as Python does
  (`AutoInterface.py:649-650`), and `AutoInterface` itself carries no traffic.
  `AutoInterface.peerInterfaces`, `onPeerConnected` and `onPeerDisconnected` follow them.
- `AutoInterface` reads `devices`, `ignored_devices`, `discovery_scope` and
  `multicast_address_type`, and beacons back to a peer it hears by unicast.
- `TCPClientInterface` reads `kiss_framing`, `i2p_tunneled` and `fixed_mtu`. `TCPServerInterface`
  reads `i2p_tunneled` and `prefer_ipv6`.
- `Stamps.maxWorkers`, set by `max_workers` in `[stamps]`, limits the threads that a stamped key
  grinds on (`Reticulum.py:581-583`).
- `InterfaceState.outgoing`.
- A `TCPClientInterface` with KISS framing announces itself for discovery as a `KISSInterface`
  (`Discovery.py:226-228`).

### Changed

- An interface block with neither `enabled` nor `interface_enabled` is skipped, as in Python
  (`Reticulum.py:1323`). It used to start. Add `enabled = yes` to a block that relied on that.
- A channel waits at least one second before it resends, which is how often Python looks at receipts
  (`Transport.py:339`). On a fast link, five tries took 0.8 seconds, so a peer that paused for a
  moment lost the link.
- Sent bytes count what goes on the wire, framing and access code included, for TCP, Backbone, local
  and UDP interfaces.

### Fixed

- A transport node with one interface relays between two neighbors on it. Announces, link requests
  and link traffic weren't sent back out of the interface they came in on, so two nodes that could
  each hear only the relay never reached each other (`Transport.py:1741-1752`, `:2439-2491`,
  `:2708-2746`).
- Clients of one TCP server have separate announce queues. They shared one, because the queues were
  keyed by a name that every client has.
- A channel message lost in transit is resent while later messages keep flowing. Each send restarted
  the timers of all the earlier messages, so the receiver ran out of room and dropped messages that
  the sender counted as delivered.
- A channel packet that arrives before the channel is open isn't proved, so the sender tries again
  (`Link.py:1270-1273`). It was proved, then dropped.
- A proof that arrives while its channel packet is still being sent counts.
- `remote_management_allowed` takes effect. The list was read but never reached the management
  destination, so every remote `rnstatus` and `rnpath` was refused.
- `outgoing = no` stops an interface from sending. It was ignored.
- A quoted value in the config loses its quotes, and `#` inside quotes doesn't start a comment.
- An interface block is on when either `enabled` or `interface_enabled` says so.
- `port` and `device` win over `listen_port` and `listen_ip` for a TCP server. A `device` without an
  address is an error (`TCPInterface.py:475`). The server listened on every device instead.
- A server's row and the node's totals include the bytes its clients send.
- An `I2PInterface` keeps its totals when a peer leaves. They count what accepted peers send and
  what every peer receives (`I2PInterface.py:842`).
- A new link counts as used from the moment it comes up (`Link.py:486`, `:550`). `noDataFor()`
  reported decades, so a cleanup that closes idle links could close it before its first message.
- The announce rate table drops entries that are quiet for an hour (`Transport.py:1057-1060`). It
  grew for as long as the node ran.

## [2.0.3] - forwarded path requests share the announce cap

### Fixed

- A path request that a transport node forwards for another node counts against the outgoing
  interface's announce cap, as in Python (`Transport.py:3944-3957`). It isn't sent while announces
  are queued there or the window is closed. Forwarded requests ignored the cap, so on a slow
  interface they could use more than its 2%.

## [2.0.2] - queued announces leave when the window opens

### Fixed

- A queued announce leaves when its window opens, as in Python (`Transport.py:1864-1867`,
  `Interface.py:492-494`). An interface sent one queued announce per pass of the 5-second jobs loop,
  whatever its bitrate, so a node that relays many announces fell behind and dropped some.
- `Transport.dropAnnounceQueues()` could crash if an announce was relayed at the same time, because it
  took a lock that nothing else used for the queues.

## [2.0.1] - queued announce limits match Python

### Changed

- An interface queues at most 4096 announces, as in Python (`Reticulum.py:112`). The limit was
  16384. `Reticulum.maxQueuedAnnounces` and `Transport.maxQueuedAnnounces` hold the new value.

### Fixed

- A queued announce expires after three hours, as in Python (`Reticulum.py:113`,
  `Interface.py:464-472`). The port never dropped one, so a slow interface could send an announce
  hours after Python discards it. `Reticulum.queuedAnnounceLife` and `Transport.queuedAnnounceLife`
  were 24 hours.
- The announce cap adds no random delay, as in Python (`Transport.py:1827-1830`,
  `Interface.py:480-484`). The port waited up to twice as long between announces, so it could use as
  little as half of the bandwidth that the cap allows.

## [2.0.0] - unused API wired up or removed

Source-breaking: apps that use a removed or changed API need edits.

### Added

- A code wiki, built from DocC: `make docs`. The guides that were in `docs/` are now articles in
  `Sources/ReticulumSwift/ReticulumSwift.docc`.
- `Transport.blackholeDirectory`, where the blackhole lists are saved.
- `Transport.recall(identity:markingUsed:)` and `recallAppData(forDestination:markingUsed:)`. A
  recall now counts as a use of the destination, which keeps it known, as in Python; pass `false`
  for a lookup made on a peer's behalf (`Identity.py:156-170`).
- `RNGitProcessRunner(timeout:)`. A page request gives each git command 8 seconds
  (`GIT_COMMAND_TIMEOUT`).

### Fixed

- A node with `blackhole_sources` never fetched a list. The updater looked for a path to the
  source's identity hash instead of its `rnstransport.info.blackhole` destination
  (`Discovery.py:932-1004`). Each change to the blackhole list is now saved at once, and a start
  loads the saved lists.
- A client of a shared instance answered questions about paths, links, timeouts and blackholes from
  its own empty tables. It now asks the instance, as Python does over RPC.
- A running stack saves its state every 12 hours (`Reticulum.py:435`) and cleans its announce
  cache (`Transport.py:1420-1423`).
- A receipt for a packet on a link times out from the link's round trip (`Packet.py:437-441`).
- A link carries one outgoing resource at a time, and the next one starts when it concludes
  (`Resource.py:541-545`). Closing a link cancels its transfers (`Link.py:798-801`).
- KISS, AX.25 KISS and RNode interfaces with flow control send again after a missed `READY`, and
  send their station ID on time. A failed configuration write closes the port and redials.
- An `RNodeMultiInterface` waits for each radio to confirm its settings before the radio goes
  online.
- A relay forgets a proof it waited three minutes for (`Transport.py:1082-1089`).
- A relay keeps a link that crosses a radio of an `RNodeMultiInterface`. It dropped the link within
  seconds, because only the parent interface is registered (`Transport.py:1097-1100`).
- Packets carry the signal readings of the radio they arrived on (`Transport.py:2296-2314`), so
  `Link.rssi`, `rnprobe` and a client of a shared instance see them. No interface supplied them.
- A git command that writes more than 64 KiB to standard error no longer hangs `rngit`.
- `RequestReceipt.onProgress` reports 1.0 before the response callback (`Link.py:1574-1580`).
- `rnid` reports a file it can't read or write as Python does, such as
  `[Errno 13] Permission denied: 'message'`. It printed the whole Cocoa error.
  `RNIDFileSystemError.notFound` is now `.system(_:_:)`, which is breaking.
- Log and `rnpath` timestamps use the 24-hour clock and the Gregorian calendar whatever the host's
  region settings.

### Changed

- **Breaking:** `Reticulum.checkpoint()` doesn't throw; it logs what it can't save, and replaces
  `DaemonBootstrap.persistState(of:)`.
- **Breaking:** `isConnectedToSharedInstance()` is true only for a client of a shared instance, not
  for the instance itself, as in Python.
- **Breaking:** `RPCClient.blackholeIdentity(_:until:reason:)` and `unblackholeIdentity(_:)` return
  the instance's answer: `true`, `false`, or `nil` when nothing changed.
- **Breaking:** the `set…` methods of `KISSInterface` and `AX25KISSInterface` throw when the write
  fails, and `RNodeMultiInterface.initRadio(for:)` takes its argument without `inout`.

### Removed

Every item here is breaking. None had a caller in ReticulumSwift, its utilities, LXMFSwift,
LXSTSwift, NomadNetSwift or RetiOS, except where a replacement is named.

- Deprecated names: `Reticulum.fromConfigDir(_:)` (use `InstanceConnection.attach`),
  `haltInterface(_:)`, `resumeInterface(_:)` (use `detachInterface(named:)` and
  `attachInterface(named:)`), the `TCPInterface` alias (use `TCPClientInterface`), and
  `InstanceError.couldNotConnect`.
- `Reticulum.Configuration.shareInstance`, which did nothing. `share_instance` in the config file
  decides, through `InstanceConnection`.
- Errors nothing threw: `KISSInterfaceError`, `SerialInterfaceError`,
  `AX25KISSInterfaceError.portOpenFailed`, `AuthError.missingChallengePrefix` and `.rejected`,
  `NetworkProbe.SendError.noIdentity`, `.encryptionFailed` and `.notSent`,
  `RNIDFileCrypto.CryptoError.missingPublicKey`, `RNXClient.ClientError.linkClosed`,
  `RNXError.executionDenied`, `ChannelError.alreadySent`, `RPCError.invalidPort` and
  `.invalidProtocol`, and `RNCopyError.overwriteFailed`.
- Types: `DestinationAnnouncer`, `Resolver`, `RNSHSessionState`, `Resource.Status`, and the test
  doubles `RNIDCapturingOutput`, `RNIDDataWriter` and `RNIDMemoryFileSystem`.
- `Transport`: `halt(interfaceName:)`, `resume(interfaceName:)`, `voidQueues()`,
  `markPathUnknownState(for:)`, `nextHopPerByteLatency(for:)`, `send(_:exceptInterface:)`,
  `saveBlacklist(to:)`, `loadBlacklist(from:)`, `pathRequestGrace`, `pathRequestRG`, `readyWait`,
  `ownerIdentity`, which nothing read (drop the assignment), and the copies of constants that
  `Reticulum` has. `BlackholeEntry` isn't `Codable`. The test helpers `forceHeldRelease(for:to:)`
  and `announceRateTimestampCount(for:)` are internal.
- `Link`: `cancelOutgoingResource(_:)`, `cancelIncomingResource(_:)` (use
  `ResourceTransfer.cancel()`), `getSalt()`, `getContext()`, and `send(_:packetType:context:)`.
- `Identity`: `ratchetSize`, `hashLength`, `aes128BlockSize`, `derivedKeyLength`,
  `derivedKeyLengthLegacy`, and `validateAnnounce(_:onlyValidateSignature:)`.
- `Hashes.sha512(_:)`, `Destination.prTagWindow`, `MessageState.new`, `Channel.windowMinLimitSlow`,
  `StreamDataMessage.overhead`, `Packet.isOutboundPR`, `Resource.status`,
  `ResourceTransfer.sentPartCount` and `getSegmentProgress()`,
  `Reticulum.resourceCacheLifetime`, `InterfaceState.ecBurstMinSamples`,
  `InterfaceAnnounceHandler.flagSigned`, `SubBlockConfig.subscript`,
  `I2PDaemon.isTerminatedForProcess`, `KISS.cmdFullDuplex` and `cmdSetHardware`,
  `KISSInterface.init(parityString:)`, `RNodeInterface.queue(_:)` and `callsignMaxLength`,
  `RNodeMultiInterface.callsignMaxLen`, and `BlackholeUpdater.sourceTimeout` and `tick()`.
- In the utilities: `FileLogSink.handler`, `PickleDecoder.string(for:)`, `convertMarkdownToMicron(_:)`
  (use `MarkdownToMicron().formatBlock(_:)`), `RNPathFormatter.timestampString`,
  `RNStatusStats.rss`, `StorageInventory.Authority.isPortOnly`, `RSG.data(from:)`,
  `RSGArmour.wrap(_:)` for `RSG.Encoded`, `OutputFormat.isText`, `RNIDFileWriter.close()`,
  `RNGitPageNodeSettings.init()`, and `RNGitPage.appName`, `aspect`,
  `jobsInterval` and `linkCleanInterval`.

## [1.43.0] - BLE mesh with ble-reticulum nodes

### Changed

- **Breaking: `BLEMeshInterface` speaks [ble-reticulum](https://github.com/torlando-tech/ble-reticulum)
  protocol v2.2.** It sends that project's fragments (`BLEFragmentation.py`) in place of HDLC, so it
  can't mesh with 1.42.3 or earlier. The default IFAC size is 16 bytes, from 8
  (`BLEInterface.py:239`). No fragment is 16 bytes long, because Python takes one for a handshake
  (`BLEInterface.py:1198`).
- **Breaking: `BLEMeshTransport` has a new requirement, `maximumPayloadLength(for:)`.** A conformer
  passes on one GATT value for each call, runs the identity handshake itself, and reports a peer
  under the ID from its handshake.
- Each BLE peer is a `BLEMeshPeerInterface` registered with Transport, as ble-reticulum does
  (`BLEInterface.py:1998`). Register the mesh before starting it.

### Fixed

- Two BLE peers that reached each other only through one node couldn't open a link. They shared an
  interface, and Transport never relays a link request back out of the interface it arrived on.

## [1.42.3] - fast passphrase interfaces

### Changed

- Curve25519 runs on libsodium 1.0.22, from the swift-sodium package, where it measured faster than
  CryptoKit. The public API keeps CryptoKit's key types, and the wire format is unchanged. CPU
  times per operation, on an M1 Pro:

  | Operation | Before | After |
  |---|---|---|
  | IFAC signature | 47 ms | 0.02 ms |
  | Ed25519 signature | 93 µs | 42 µs |
  | Ed25519 verification | 41 µs | 36 µs |
  | X25519 agreement | 37 µs | 30 µs |
  | X25519 key pair | 37 µs | 11 µs |

  An interface with a network name or passphrase signs every packet each way, as Python does
  (`Transport.py:1598`, `2053`). The stamp on a link request searches through key pairs.
- `Identity.sign` gives the same signature each time for the same message, as Python's does.
  CryptoKit's Ed25519 adds random bytes.

### Removed

- The Ed25519 written in Swift behind `DeterministicEd25519`. The type stays, on libsodium.

## [1.42.2] - faster stamps, crypto and hashing

### Changed

CPU times are per operation, measured on an M1 Pro. The wire format is unchanged.

- Stamp searches take a ninth of the CPU: 62 ms before and 7 ms after at a cost of 16. They hash
  through CommonCrypto and count up from a random start, where they drew 32 random bytes for each
  try. LXMF's 3,000-round workblock takes 68 ms before and 18 ms after.
- HMAC and HKDF run on CommonCrypto, and a packet hashes its fields without packing itself first.
  A link data packet takes 26 µs before and 17 µs after, and a resource about 34 µs per KB
  before and 24 µs after, counting both ends.
- `Data.hexString`, `Identity.hexHash`, `Destination.hexHash` and `prettyhexrep` use a digit table.
  A 16-byte hash takes 14.6 µs before and 0.3 µs after.
- Announce cache files are written in place, as Python writes them, and no longer to a temporary
  file that is then renamed. A partial file reads as a cache miss. With a cache directory,
  a new announce takes 402 µs before and 233 µs after.
- Forwarding a packet takes 9.2 µs before and 6.4 µs after.

## [1.42.1] - background memory

Keeps a shared instance small enough for an iOS network extension.

### Fixed

- A shared instance used about 1 KB for each frame waiting for a client that had stopped
  reading, such as an app iOS suspended, so the 4 MiB queue limit allowed tens of MB. The
  frames now wait packed in 64 KB chunks, as in Python's `TransmitBuffer`. A
  client asleep for 90,000 path requests took the instance to 101 MB before and 54 MB after.
- Each remembered packet hash took about 155 bytes. The hashes now sit inline in the set.
- With a cache directory, an announce is no longer also held in memory. A path request is
  answered from the copy on disk, as in Python (`Transport.py:4026`).

## [1.42.0] - rnsh client

Apps can open a remote shell on an `rnsh` server.

### Added

- `RNSHClient` and `RNSHClientSession`, the initiator half of `rnsh` (`rnsh/initiator.py`), for
  apps. `connect` opens the link, identifies and starts a command or the server's default
  shell; the session carries keystrokes, output and window sizes. The command always gets a
  pseudo-terminal: on macOS Python's server reported no output or exit for an all-pipes
  command. The listener and an `rnsh` executable aren't ported.

### Fixed

- `RNSHStreamDataMessage` ignored the compressed flag, so output that Python's `rnsh` server
  bz2-compressed reached the reader as raw bz2. It now decodes through `StreamDataMessage`,
  with the same size cap.

## [1.41.2] - shared-instance restart

A restarted `rnsd` opens its shared-instance port again, and the utilities use `rpc_key`.

### Fixed

- An `rnsd` started within about 30 s of one that had clients attached ran without a shared
  instance until restarted. The old connections in `TIME_WAIT` blocked the bind on port 37428.
  The listener now sets `SO_REUSEADDR`, as Python's `allow_reuse_address` does.
- `rnstatus`, `rnpath`, `rnprobe` and the other utilities ignored a configured `rpc_key`, so
  the instance refused them. They now present it, as Python does (`Reticulum.py:616-622`).

## [1.41.1] - reclaimed sockets

Stops the battery drain after iOS suspends an app.

### Fixed

- `AutoInterface` used two CPU cores without stopping after iOS suspended and resumed the app.
  iOS reclaims a suspended app's sockets, and the receive loops retried the failed read at once,
  forever. They now stop, and the peer job binds new sockets within 4 s, so discovery comes back
  too.
- `UDPInterface` had the same fault through its read source. It now binds a new socket.
- A shared instance queued without a limit for a local client that stopped reading, such as a
  suspended app. It now holds 4 MiB per client and drops frames past that, as Python's `tx_hwm`
  does (`Interface.py:190`, `LocalInterface.py:219-222`).

## [1.41.0] - shared-instance reconnect

A client of a restarted shared instance comes back and resyncs with it.

### Fixed

- A shared-instance client whose instance restarted could stay offline for good. A redial
  nothing answered sat in Network.framework's `.waiting`, which retries only on a network path
  change, and a socket file never has one. The client now cancels it and redials every
  `reconnectWait`, as Python's `LocalClientInterface.reconnect()` loops.
- A client of a restarted instance kept the old instance's links and routes, and the new one
  never learned the client's destinations. Ported Python's `shared_connection_disappeared()`
  and `shared_connection_reappeared()` (`Transport.py:4404-4423`) as
  `Transport.sharedConnectionDisappeared()` and `sharedConnectionReappeared()`, called from
  `LocalInterface` as `LocalInterface.py:180,258` calls them. Python's `held_announces` has no
  counterpart here, so there's nothing to clear for it.

## [1.40.0] - link-request hook

Lets a packet tunnel notice a call to its suspended app.

### Added

- `Transport.onLinkRequest` reports the destination hash and link ID of each link request no
  local destination answers, before it's relayed or dropped. Python has no counterpart. A
  packet tunnel relaying for its suspended app uses it to post a missed-call notice, and
  `linkRoute(for:)` to see whether the call was answered. Relaying is unchanged.

## [1.39.0] - shared instance over a Unix socket

Lets an iOS app reach a Reticulum instance running in its packet-tunnel extension.

### Added

- The shared instance can run over a Unix stream socket at a filesystem path:
  `InstanceConnection.attach(localSocketPath:)`, `PosixTCPServer(socketPath:)` and
  `LocalInterface(socketPath:)`. Python does the same on Linux and Android, in the abstract
  namespace (`Reticulum.py:874-885`). An iOS packet tunnel can't host a network listener
  (TN3120), so an app reaches an instance in its network extension this way, through the App
  Group container. No config key sets the path: Python on Apple ignores `shared_instance_type`
  and always uses TCP, and a Swift daemon that honoured it would strand Python clients. The
  names follow Python's: `Shared Instance[<path>]`, and `LocalInterface[<path>]` for the
  client and for each accepted connection, whose `name` is `<n>@<path>`. A socket file nothing answers on is replaced;
  one a running instance answers on is left alone, and the second process attaches as its
  client. TCP behaviour is unchanged.
- With a socket path, the instance-control channel moves off `instance_control_port` too, to
  the same path with `.rpc` appended, as Python puts it at `rns/<instance>/rpc` on Linux
  (`Reticulum.py:392-397`). `RPCServer(socketPath:)`, `RPCClient(socketPath:)` and
  `Reticulum.Configuration.localSocketPath` carry it; `attach` sets all three, so a local
  client's `rpc` and its destination-type filter calls reach the instance over the file. A
  packet tunnel then binds no TCP port at all.

## [1.38.0] - encrypted discovery and start-order races

Fixes from the 2026-12-12 parity and bug sweep, and an `AutoInterface` that could come up deaf.

### Changed

- **Source-breaking:** `Interface.discoveryStampValue` is a `Double?`, as RNS 1.6.0's stamps
  are (`Discovery.py:134`). A `discovery_stamp_value` of `12.5` was read as `nil`, and `0`
  now means the default value of 16, as it does in Python.
- `POSIXSerialPort` is `Sendable`. Its state was already guarded by its lock.

### Fixed

- Encrypted discovery announces were dropped. `InterfaceAnnounceHandler` now decrypts them
  with the network identity (`Discovery.py:314-316`). A test decodes one that RNS 1.6.2
  sealed.
- The blackhole `/list` handler asks a link cost of 5.25 (`Transport.py:517`).
- A local client dropped every frame the shared instance sent before `InstanceConnection`
  registered it, such as forwarded announces. `LocalInterface` now holds those frames and
  delivers them once Transport installs its handler.
- `Link.onEstablished` fired twice when a callback was set while the link went active.
- `POSIXSerialPort` dropped bytes that arrived between `open` and `setReadCallback`, which a
  `SerialInterface`, `KISSInterface` or `AX25KISSInterface` might miss at startup.
- An I2P stream could deliver bytes out of order, or run its handler on two threads at once,
  when data arrived while `startStreaming` handed over the bytes buffered behind the STREAM
  STATUS line.
- `TCPServerInterface.stop()` and `PosixTCPServer.stop()` left open a client accepted while
  they ran.
- An `AutoInterface` could come up deaf. `start()` set `isOnline` after it queued the receive
  loops, so a loop that ran first read `false` and exited for good. The interface
  reported itself online but never received a beacon or a packet. This failed
  `testDataOnlyFromPeersThatBeaconed` in three CI runs on `main` in the week to 2026-12-12.

## [1.37.0] - the reference examples, run against this package

Every script in the reference implementation's `Examples/` now runs against ReticulumSwift, in
CI and with `make compatibility`. It found the two bugs fixed here.

### Added

- `Compatibility/`, a separate package that runs the reference implementation's examples,
  unmodified, against ReticulumSwift. Run it with `make compatibility`.
- **Source-breaking:** `MsgPack.Value.ext(type:data:)`. MessagePack's `ext` types decode and
  encode, so a Swift program can read what `Examples/Channel.py` sends: a `datetime`, which
  Python packs as a timestamp. Decoding one used to throw `unsupportedType`. A `switch` over
  `MsgPack.Value` with no `default` needs the new case.

### Fixed

- An `AnnounceHandler` that implemented one of the two shorter `receivedAnnounce` callbacks
  compiled but never heard an announce. Both are now protocol requirements.

## [1.36.0] - test hooks and `Resource.assemble` removed

RetiOS and the other Swift packages call none of these.

### Removed

- **Source-breaking:** `Resource.assemble(encryptedParts:…)`, deprecated since 1.26.0. Receive
  through `ResourceTransfer`.
- **Source-breaking:** four test hooks on `Transport` are no longer public: `testInjectReceipt(_:)`,
  `testReceiptCount()`, `testInjectRateEntry(for:last:)`, and
  `testInjectAnnounceQueue(interfaceName:)`.

## [1.35.1] - `WeaveInterface` disabled, request handlers locked

### Changed

- **`WeaveInterface` is disabled.** Its protocol is still changing upstream and isn't
  documented well enough to port, so a `WeaveInterface` block in a config file now logs an
  error and isn't created, like an unknown type. The rest of the config still comes up. The
  Weave classes stay for when the protocol settles.

### Fixed

- Registering or removing request handlers on a `Destination` from two threads at once raced
  on the handler table, which a link thread also reads. `requestHandlers` is now behind a lock,
  and each register or deregister call changes it in one locked step. Its name and type are
  unchanged.

## [1.35.0] - Swift 6.2 and strict memory safety

### Changed

- The twelve executables build in the Swift 6 language mode. A handler written in `main.swift`
  takes main-actor isolation unless it's `@Sendable`, and traps when it runs on another
  thread, so the Ctrl-C handlers of `rnpath`, `rncp`, `rnstatus` and `rnid` and `rnsd`'s
  persistence timer are `@Sendable`. `rncp`'s spinner and interrupt target and `rnx`'s session
  keep their state under a lock.
- `InstanceConnection`, `RPCClient`, `ReticulumConfig`, `ArgumentParser`, `ParsedArguments`,
  `RNCopyDiskFileSystem` and the `rnsd`, `rnpath` and `rnstatus` option types are `Sendable`.
  `InstanceConnection.role` and `rpc` are constants; nothing set them after `init`.
- **Building needs Swift 6.2 (Xcode 26).** `swift-tools-version` is 6.2.
- The library builds with strict memory safety (SE-0458). Each use of a pointer, a C function
  or a `nonisolated(unsafe)` variable is marked `unsafe`, so the compiler rejects an unmarked one.
  `InterfaceState` and `KnownDestinationsStore` are `@safe`: they keep a lock and an SQLite
  handle behind their own API.

## [1.34.1] - Builds with Swift 6.0

### Fixed

- 1.34.0 didn't compile with Swift 6.0 (Xcode 16.0), the oldest toolchain its tools version
  accepts. `Stamps.generateStampedKey` captured a `SHA256` and kept a key in a `Mutex`, types the
  macOS 15.0 SDK doesn't mark `Sendable`, and Swift 6.0 didn't infer `@Sendable` for `Transport`'s raw inbound
  handler. CI now builds the library with the oldest Xcode on the runner image.

## [1.34.0] - Swift 6 language mode, Sendable callbacks and an iOS 18 floor

### Added

- `Benchmarks/`, a separate package-benchmark package that times packet pack and unpack,
  token encryption, HDLC framing, MsgPack, `Transport` inbound delivery and the log-level gate.
  `make bench` runs it. The library gains no dependency.
- Benchmarks for `Locked`, `LockedFlag` and `InterfaceCounters.addRx`.
- `Locked.withLock(_:)`, reached through the wrapper's projected value (`$name.withLock`), for a
  read-modify-write that separate get and set calls would split.

### Changed

- **Behavior change: the platform floor is iOS 18, macOS 15, tvOS 18 and watchOS 11**, up from
  iOS 16, macOS 13, tvOS 16 and watchOS 9, and the package needs Swift 6.0 tools (Xcode 16).
  Every target still builds in the Swift 5 language mode.
- `Locked` uses `Mutex`, `LockedFlag` uses `Atomic<Bool>`, and `InterfaceCounters` keeps its
  four totals in one `Mutex`, so `snapshot()` still reads them together. `Locked`'s accessors
  are `@inlinable`. Median times per 1000 operations:

  | Operation | Before | After |
  | --- | --- | --- |
  | `LockedFlag` read | 9.3 µs | 1.6 µs |
  | `InterfaceCounters.addRx` | 9.3 µs | 8.3 µs |
  | `Locked<Int>` read and write, from another module | 39 µs | 16 µs |

  Part of the `Locked` gain comes from callers specializing the newly inlinable accessors.
  `InterfaceCounters.Snapshot`'s fields are `public internal(set) var`.
- Global mutable state is thread-safe. The 52 public and internal `static var`s that nothing
  guarded (the `Reticulum.stored*` configuration values, `Reticulum.shared`, `allowProbes`,
  `rpcKey`, `compactLogFmt`, `useImplicitProof`, `linkMtuDiscoveryEnabled`,
  `sharedInstanceType`, `Transport.allowLinkPathRebalance`, both `compressor`s and the four
  `InterfaceTransportFactories`) are now computed properties over a lock, so names and access
  levels don't change. Complete concurrency checking reports 70 library diagnostics, down
  from 172, none of them global state, down from 102.
- `Destination.ProofStrategy`, `Destination.AllowPolicy`, `Packet.Context`,
  `StorageInventory.Entry`, `ArgparseHelp.Entry`, `ArgumentParser.OptionSpec` and
  `RNXExecution` conform to `Sendable`. `FileLogSink.defaultConsoleWriter` is `@Sendable`.
- **`RNXCommandExecutor` requires `Sendable`.** `RNXListener` runs `execute` on its execution
  queue, one call per request. `Stamps.generateStampedKey`'s `isCancelled` is `@Sendable`, because
  every core calls it. In the Swift 5 language mode a conformer or closure that isn't `Sendable`
  draws a warning.
- `Link`, `Destination`, `PacketReceipt`, `Transport`, `KnownDestinationsStore`,
  `InterfaceDiscovery`, `BlackholeUpdater`, `RPCServer` and `RNXListener` are `Sendable`, and
  `StampSettings`, `DiscoveredInterfaceInfo` and `RNXRequest` too.
- **Behavior change: the library builds in the Swift 6 language mode, and its public callback
  types are `@Sendable`.** Every closure property and escaping closure parameter outside
  `Utilities/` is `@Sendable`, as are `Reticulum.logHandler`, `FileLogSink.consoleWriter` and
  `FileLogSink.handler`. `Interface` and `SAMSocket` require `Sendable`. A caller in the Swift 5
  language mode gets a warning for a closure or conformer that isn't `Sendable`, and a caller in
  the Swift 6 mode gets an error. The executables and tests still build in the Swift 5 mode.
- `Reticulum`, `Channel`, `RawChannelReader`, `RequestReceipt`, `FileLogSink`, `RNGitNode`,
  `RNGitPageNode`, `RemoteStatusQuery`, `RNCopyListener`, `RNCopySender`, `RNCopyFetcher`,
  `RNGitLinkTransport`, `InterfaceState`, `SerialRNodeTransport`, every interface, the Weave
  types, `MsgPack.Value` and `ResourceAdvertisement` are `Sendable`. `Reticulum.config` and
  `rpcServer` are `@Locked`, and `RNGitNode.settings` is a `let`.

### Fixed

- **`Channel` reads its message-type registry under its lock.** `receive(_:)` read
  `messageFactories` unlocked while `registerMessageType(_:)` wrote it, so a stream reader created
  while frames arrived raced the receive thread (ThreadSanitizer, `Channel.swift:524`).
  `RawChannelReader.close()` takes its handler token under the reader's lock, and
  `onDataAvailable` and `isClosed` are `@Locked`.
- **`UDPInterface.stop()` can't close the socket under a send.** `send(_:)` read the descriptor
  while `start()` and `stop()` wrote it (ThreadSanitizer, `UDPInterface.swift:167`), and could pass
  `sendto` a descriptor `stop()` had closed and the system had reused. One lock now guards the
  socket, and `send` holds it across `sendto`.
- **`WeaveInterface` locks its peer table.** `addPeer` on the WDCL receive thread wrote `peers` and
  `spawnedInterfaces` while `peerJobs` on the jobs thread iterated them (ThreadSanitizer,
  `WeaveInterface.swift:824` and `:881`). `onPeerAdded` and `onPeerRemoved` run outside the lock,
  and `onPeerRemoved` now runs after the peer leaves the table. The duplicate-suppression deque the
  peers share is guarded by one lock on the parent, not one per peer (`WeaveInterface.swift:1051`).
  The device's switch and endpoint IDs and stats, and each peer's `viaSwitchID`, are `@Locked`.
- **An interface's handlers and settings are locked.** `inboundHandler`, `rawInboundHandler`,
  `ifacIdentity`, `ifacKey`, `ifacSize`, `bitrate` and `hwMtu` were unlocked stored properties
  on every interface, 132 declarations in 17 files. `Transport` and applications set them
  while the interface's own threads read them for every frame (ThreadSanitizer,
  `TCPServerInterface.swift:249`). They're now `@Locked`, and their names and types don't
  change.
- **`PacketReceipt` state is read and set under its lock.** `setTimeout(_:)` and the `timeout`
  and `peerIdentity` setters wrote without `stateLock`, and the `status`, `proved`,
  `concludedAt`, `proofPacket` and `rtt` getters read without it, while the `Transport` jobs
  loop checked the receipt under the lock (ThreadSanitizer, `PacketReceipt.swift:147`). The
  properties keep their names and access levels.
- **A spawned interface is registered before its first read.** `TCPServerInterface` started
  reading an accepted connection before `onClientConnected` registered it with `Transport`, and
  `I2PInterfacePeer` started streaming before `onConnected`. A frame that arrived in between found
  no handler and was dropped, and the handler assignment raced the delivery thread. Python adds
  the interface to `Transport` before its read loop (`TCPInterface.py:665-669`,
  `I2PInterface.py:875`, `:933-936`). `PosixTCPServer` already did.
- **A restarted TCP, Local or Backbone client decodes each connection on its own.** The three
  clients shared one HDLC decoder across connections, and reset it on reconnect while a
  superseded connection's last read could still be feeding it (ThreadSanitizer,
  `HDLC.swift:95`). That read also restarted the receive loop on the new connection, which
  left it with two loops. Each connection now has its own decoder and receive loop.
  `LocalInterface` also ignores the end of a superseded connection's read. It used to take the
  new connection offline and schedule a reconnect, which made `start()` throw `could not
  connect` after a quick `stop()`. The TCP and Backbone clients already checked.
  `TCPClientInterface` is `Sendable`, and `reconnectWait` and `maxReconnectTries` are
  `@Locked`.
- **`AutoInterface.stop()` no longer races its receive loops.** The loops read `discoverySocket`
  and `dataSocket` on their own threads while `stop()` closed them. Both are now `@Locked`.
- **`AutoInterface.start()` adopts addresses under `peersLock`.** It wrote the address table
  and the timers without the lock while a peer-job tick from before a restart rewrote the
  table under it (ThreadSanitizer, `AutoInterface.swift:180`).
- **`NWSAMSocket` reads and clears its connection under its lock.** `write(_:)` read the
  connection while `close()` cleared it on another thread (ThreadSanitizer,
  `SAMSocket.swift:158`).
- **`LocalInterface` and `I2PInterfacePeer` lock their remaining settings.** `LocalInterface`'s
  `reconnectWait`, `maxReconnectTries` and `connectTimeout`, and `I2PInterfacePeer`'s dial
  settings, `wantsTunnel`, `tunnelID`, `kissFraming`, `i2pTunneled`, `tunnelState`,
  `socketFactory`, `onConnected` and `onDisconnected`, are `@Locked`. Their names and types
  don't change.
- `AutoInterface`, `BackboneInterface`, `LocalInterface`, `I2PInterfacePeer` and `NWSAMSocket`
  are `Sendable`. `Locked` holds its value in an `@unchecked Sendable` box, so complete
  concurrency checking no longer reports the accessors it flagged once `Locked` moved to
  `Mutex`.
- **`RNodeInterface.queue(_:)` no longer loses a frame to the dispatcher.** It appended while
  `processQueue()` removed from the same array on the transport's delivery thread
  (ThreadSanitizer, `RNodeInterface.queue(_:)`). Both now hold the queue's lock, and so does the
  `hwErrors` trim.
- **The TCP and shared-instance servers start and stop under their lock.** Two `stop()` calls on
  different threads waited on one cancel semaphore, which signals once, and the shared-instance
  server closed its listening descriptor twice (ThreadSanitizer, `TCPServerInterface.swift:164`
  and `PosixTCPServer.swift:215`).
- **`PipeInterface` feeds and resets its decoder under `stateLock`.** A restart reset it while a
  killed child's last read still fed it (ThreadSanitizer, `HDLC.FrameDecoder.feed`).
- **The RNode, serial, KISS, AX.25 and pipe interfaces lock their settings.** The requested
  radio parameters, flow control, station ID, timeouts, `wantsTunnel`, `tunnelID`, the KISS
  timing values and `interfaceReady`, the servers' `onClientConnected` and
  `onClientDisconnected`, and the pipe child's handlers are `@Locked`. Their names and types
  don't change. `RNodeMultiInterface.subInterfaces` is a `let`.
- Every interface class is `Sendable`, and complete concurrency checking reports nothing in
  `Interfaces/`. `TransportReconnector`'s attempt closure is `@Sendable`.
- **`Link`, `Destination` and `Transport` lock what applications set while packets arrive.**
  `Link`'s callbacks, `resourceStrategy`, `trackPhyStats` and PHY readings, and the RTT,
  timestamps, MTU, peer key and remote identity its receive path writes, were read and written
  on different threads (ThreadSanitizer, `Link.swift:2458`). So were `Destination`'s callbacks,
  `proofStrategy`, app data, ratchet settings, stamp and group key, and `Transport`'s callbacks,
  `transportEnabled`, `localHopsDelta`, stamp settings and the values `start()` sets
  (ThreadSanitizer, `Transport.swift:6874`). They're `@Locked`, and their names and types
  don't change.
- **`RPCServer` starts and stops under a lock.** `stop()` on one thread cleared the accept
  source while `start()` on another set it (ThreadSanitizer, `RPCServer.swift:116` and `:129`).
- `InterfaceDiscovery.initialAutoconnectRan` and `reenableBootstrapInterfaces` are `@Locked`.
  The startup reconnect pass sets the first on its own thread while the monitor job reads it.

## [1.33.0] - RNS 1.6.2: enforced stamps and stamped link requests

### Reference parity moves to RNS 1.6.2

`Reticulum.rnsProtocolVersion` reads `1.6.2`, up from `1.6.1`.

### Changed in RNS 1.6.2

- **Behavior change: stamps are enforced.** `StampSettings.enforced` and `lrEnforced` default to
  `true` (`Transport.py:192-193`, upstream e2b846b6). An announce or path request without a stamp
  reaching the receiving interface's cost is dropped, and a link request whose key doesn't reach
  the destination's link cost is refused. `Announce.validate(_:)` and
  `Identity.validateAnnounce(_:)` take the same defaults, so they reject an unstamped announce
  too, as Python's `Identity.validate_announce` does. `enforce_stamps = no` can't turn this off,
  as in Python.
- **Behavior change: every link request is stamped.** `StampSettings.alwaysStampLRs` defaults
  to `true` (`Transport.py:197`, upstream 38e36d44), so a link to a destination that announced
  no link cost grinds its key to `lr_cost`, 12.5 by default.
- Stamps are made over the bare material. `Stamps.workblockExpandRounds` is 0, down from 3000
  (`Stamps.py:46`, upstream 077f2eb1); every RNS-level caller already passed 0. Interface
  discovery generates its stamp over the non-expanded workblock
  (`InterfaceAnnouncer.workblockExpandRounds` is 0, down from 20) and still accepts a 20-round
  stamp, now `InterfaceAnnounceHandler.workblockExpandRoundsLegacy`, until RNS 1.6.3
  (`Discovery.py:78-79`, upstream bc848250). The handler's `workblockExpandRounds` is renamed.
- Autoconnect dials only interfaces announced by RNS 1.6.1 or later, up from 1.5.7
  (`Discovery.py:497`, upstream 5f8e3b3d).

### Not ported from RNS 1.6.2

- The batched link packet callback thread (upstream b2c2f590). Python replaced a thread per
  inbound packet with one consumer thread and a 2048-packet queue that drops when full. This
  port calls `onPacketReceived` synchronously and in order, so there is no thread to batch and
  nothing to drop.
- UV-K1 support in the Android `KISSInterface` (upstream 20bd15cd).

Already in earlier releases: the resource advertisement registration order (upstream c40791e5,
which this port already had), same-second announce deferral (bd1024ff, 1.32.0), the
discoverable-interface identity rule (606a1691, 1.31.0) and the `rngit` media input cap
(840eb369, 1.31.0).

## [1.32.1] - resource retries and stamped announces follow Python

### Fixed

- A link records its establishment cost the way Python does: the raw bytes of the link request
  and the proof on each side (`Link.py:215`, `:402`, `:460`, `:497`), about 204 bytes. It was a
  fixed 288 on the initiator and 0 on the responder, so a resource's first wait for parts ran
  about 29% shorter than Python's (`Resource.py:572`).
- An awaited hashmap update restores a receiver's retries and restarts its activity clock
  (`Resource.py:491-495`). The retries it had used kept counting against it.
- A sender restarts its activity clock only after it sends a part or a hashmap update
  (`Resource.py:1054-1055`, `:1093`), not on every request.
- A receiver asks only for the missing parts in `parts[cch+1 : cch+1+window]`, the range
  `receive_part` accepts (`Resource.py:966-979`, `:883`). It scanned on until it had `window`
  missing parts, so a retry could ask for parts it would then discard, and each such round
  shrank the window.
- An announce waiting for its destination stamp is sent without the same-second check, and a
  later announce for that destination replaces one still waiting (`Transport.py:111-115`,
  `:1529-1561`). Two announces made before the stamp was ready sent the second 2.5 s late.

## [1.32.0] - resource timing, same-second announces and Channel timeouts follow Python

### Fixed

- A destination announced twice in the same second no longer loses the second announce. Each
  announce carries its emission second, and a peer that already holds a path drops one whose
  second equals the stored one (`Transport.py:2631-2638`), so app data sent right after a start-up
  announce never reached it. As on RNS master (bd1024ff, past 1.6.1), the second announce now
  waits 2.5 s, a third in that window is dropped with a warning, and path responses are exempt
  (`Destination.py:299-311`). `rnsProtocolVersion` stays 1.6.1 until upstream tags this.
- The resource watchdog now times each state the way Python's `__watchdog_job` does
  (`Resource.py:577-687`), where it used one flat 30 s timeout for all of them. On a TCP link a
  lost part costs well under a second, not 30 s, and a stalled sender gives up after about 80 s,
  not 8 minutes.
  - An advertisement is resent at `adv_sent + link.rtt * 6 + PROCESSING_GRACE`
    (`Resource.py:386-387`, `:590`). A request too large for one packet waits the request's
    timeout instead, `rtt * 6 + 11.25` s unless the caller set one (`Link.py:577-593`), on its
    first segment. The new `timeout:` parameter of `ResourceTransfer.send(payload:)` carries it.
  - A receiver retries at `last_activity + part_timeout_factor * expected_tof_remaining +
    expected_hmu_wait_remaining + RETRY_GRACE_TIME + retries_used * PER_RETRY_DELAY`, from
    `update_eifr` (`:566-575`, `:612-643`). `part_timeout_factor` drops from 4 to 2 after the
    first part (`:858`). Each timeout shrinks `window` and `window_max`, and clears
    `waiting_for_hmu`, so a lost hashmap update is asked for again. Before, a receiver waiting
    for one never asked.
  - A sender no longer sends a RESOURCE_REQ for its own resource. It cancels after
    `rtt * timeout_factor * MAX_RETRIES + SENDER_GRACE_TIME + 68 s` without a request
    (`:646-653`), its `rtt` taken from the first request (`:1011-1013`).
  - A sender awaiting proof makes three cache requests, at `last_part_sent + rtt * 3 +
    sender_grace_time`, then cancels (`:655-675`, `:1104-1106`).
- A receiver adapts its window to the link, as `receive_part` does (`Resource.py:846-945`),
  where it was capped at 10 parts. After `FAST_RATE_THRESHOLD` rounds above `RATE_FAST`
  (6250 B/s) `window_max` rises to `WINDOW_MAX_FAST` (75). After `VERY_SLOW_RATE_THRESHOLD`
  rounds below `RATE_VERY_SLOW` (250 B/s) it falls to `WINDOW_MAX_VERY_SLOW` (4). The next
  resource on the link starts from the last one's window and EIFR (`Resource.py:216-221`,
  `Link.py:1348-1350`). `Link.recordIncomingResourceConclusion` was never called before. Each
  EIFR update also sets `link.expectedRate` (`Resource.py:575`).
- A sender that cancels stays `.failed` when the receiver's RCL arrives in reply. It became
  `.rejected`. Python's `_rejected` acts only below COMPLETE (`Resource.py:1148-1149`).
- Channel retransmit timeouts now scale by the send ring's size plus 1.5, as Python's
  `_get_packet_timeout_time` has since 0.5.9 (`RNS/Channel.py:456`, commit `8c8affc8`), not
  plus 1. Swift retried channel messages 20 to 33% sooner than Python, so on a slow link it
  reached the five-try teardown sooner. The formula is now `Channel.packetTimeout`, pinned
  against values Python computes.

### Removed

- `ResourceTransfer.retryTimeout`. Python has no such setting. `senderGraceTime`
  (Python `sender_grace_time`, `Resource.py:353`) replaces it as the sender's adjustable slack.

## [1.31.1] - link requests grind their stamped key on every core

### Fixed

- Link requests to a destination that announces a link cost now grind the stamped key on every
  core, as Python does on Linux and Android, instead of one. A NomadNet node announces 17.8 by
  default, which took about 9 s on average on one Apple-silicon Mac core and often outran the
  15 s `LINK_STAMP_TIMEOUT` on a phone, so the page never loaded. The grind also runs at
  `.userInitiated` rather than `.utility`.

## [1.31.0] - rngit media conversion hardened (RNS 1.6.1 security hotpatch)

### Security

- rngit media conversion no longer lets ImageMagick guess what it is reading. The guess can
  reach coders that read arbitrary files into the output image, so a pushed file served as an
  image could leak any file the node's user can read. This is RNS's 1.6.1 hotpatch (commit
  `840eb369`, notice `docs/security/2026_11_19_Media_conversion_in_rngit_and_nomadnet.md`).
  `RNGitMediaProcessConverter` reads the first 64 bytes before starting an encoder, refuses
  anything that isn't PNG, JPEG, GIF, TIFF, WebP or BMP (`RNGitMedia.imageFormat`), and names
  the format to the ImageMagick family (`png:-` for `-`). Input over 32 MiB is refused, and
  produced input is now relayed through the process so it can be counted. A file is sized,
  read and fed from one open handle. `RNGitMediaConverter` now takes the encoder as a
  `(Data) -> [String]?` closure, and `RNGitMediaOutcome` gains `.refused`, which is logged at
  debug as Python does. Writes to the encoder are non-blocking and meet the same
  deadline, so an encoder that stops reading, or fills its error stream, times out. Python's
  `_pump` blocks there.

### Changed

- A `discoverable = yes` interface on a non-transport instance no longer switches the
  transport identity to static. The interface's `discoverable` is turned off instead, with
  Python's six-line warning, unless `static_transport_identity = yes` is set in `[reticulum]`.
  Before, one discoverable block, even a disabled one, gave up the ephemeral identity's
  unlinkability. This ports upstream RNS commit `606a1691` (2026-11-20,
  `Reticulum.py:1195-1203`), which is in no released RNS tag yet. The new
  `Reticulum.staticTransportIdentity()` mirrors Python's `Reticulum.static_transport_identity()`.

## [1.30.0] - Links bound to their interface, BSD socket listeners, and bounded resource memory

### Tests

- No test picks a port at random. The eight suites that drew one from a literal range take it
  from `freeLoopbackPort()` (#44) or the new `freeLoopbackPorts(_:)`, and a guard,
  `testNoTestPicksAPortAtRandom`, fails on any new `random(in:)` port range in `Tests/`. The two
  `NWListener` retry loops never retried, because `NWListener(using:on:)` doesn't bind; they
  use `readyLoopbackListener`, which waits for `.ready`. Two tests no longer bind TCP port 4242,
  and two never-started `RPCServer`s no longer name the live control port 37429.
- `TunnelPathRestoreTests` replays seven `handle_tunnel` cases captured from Python RNS 1.6.1
  by `scripts/capture-tunnel-restore-vectors.py`. The tunnel test citations that still named
  RNS 1.3.x lines now name 1.5.5 lines, and `DeferredRestoreTests` no longer says Python
  restores a tunnel path with no interface.

### Changed

- Receiving a resource costs about a quarter of the CPU it did. `HDLC.FrameDecoder.feed`,
  `HDLC.escape` and `HDLC.unescape` walked every byte through `Data`'s iterator and `append`;
  they now scan for the delimiter and copy whole runs, as Python's `bytes.find` and
  `bytes.replace` do. Five `reduce(Data(), +)` joins of resource parts, segments, and hash maps
  copied the accumulated buffer once per element, which is quadratic in the part count. They
  now append in place. A 50 MB `rncp` receive over loopback TCP went from 3.6 s to 0.8 s of CPU
  (Python 1.6.1: 0.75 s), and the transfer from 4.7 s to 1.6 s.

### Fixed

- `RNGitAccessControl.repositoryPath(_:)` and `groupPath(_:)` cap each name at 256 code points,
  as Python's `len()` does (`server.py:2307`, `:2316` in RNS 1.6.1). They counted grapheme
  clusters, so a name of 129 letters each followed by a combining mark, 258 code points, passed
  in Swift and was refused in Python.

- A relayed announce's retry no longer outlives its path. The relay filter read the next hop
  from the interface the announce arrived on, captured at receipt; Python reads
  `next_hop_interface()` from the path table when it sends (`Transport.py:1764`) and blocks the
  announce when there's none. After `rnstatus --detach` and the cull, a daemon still sent the
  retry, so a local client attaching in that window learned a path the daemon no longer had.

- A link's packets go out only on the interface its request or proof arrived on, and packets
  for it from any other interface are dropped, as Python's `attached_interface` does
  (`Transport.py:1757`, `:2974`, `Link.py:1027`). `Link` had no attached interface, so every
  link packet fell through to the broadcast branch: a TCP file transfer from a node that also
  had an RNode went over the radio too. `Link.attachedInterface` is new. A link DATA packet from
  the wrong interface also leaves the packet hashlist, so the genuine copy still gets through.
- A responder caps a link's MTU at what the receiving interface carries
  (`Transport.py:2944-2962`). It adopted any requested MTU, so a Python `BackboneInterface`
  client asking for 1 MB on a 262 144-byte `TCPServerInterface` link sent parts the HDLC decoder
  dropped, and the transfer stalled without an error.
- `AutoInterface` accepts data only from peers that sent a valid beacon
  (`AutoInterface.py:613-615`), and data refreshes the peer. The data socket binds every
  address, so any host reaching port 42671, over IPv4 or a global IPv6 address, could inject
  packets past the group ID.
- `AutoInterface` follows a changed link-local address on its adopted interfaces, as Python's
  `peer_jobs` does (`AutoInterface.py:411-427`). It beaconed the address it read at start, so
  after a MAC or address change every peer rejected its beacons until a restart.
- `UDPInterface` reads `port` into whichever of `listen_port` and `forward_port` is unset
  (`UDPInterface.py:68-72`); the manual's `device`/`port` block got no ports at all. The
  interface now runs on one BSD socket with `SO_BROADCAST`, so `forward_ip = 255.255.255.255`
  sends (Network.framework can't send a broadcast, and dropped the error), and inbound senders no
  longer each keep an `NWConnection` for the life of the interface.
- TCP sockets set the persist timeout to the 24 s user timeout. Linux's `TCP_USER_TIMEOUT`
  also ends a peer holding a zero window; on Darwin a client that stopped reading kept
  answering keepalives, and every relayed frame queued in memory for it.
- `cleanKnownDestinations` drops the destination's announce packet hash with the rest of its
  entry. Python keeps the hash inside the `known_destinations` entry; the port's separate map
  was never pruned.
- `panic_on_interface_error = yes` now exits the process with status 255 when an interface gives
  up for good, as Python's `RNS.panic()` does. The config option was parsed and never read. The
  exit comes after a TCP or Backbone client runs out of `max_reconnect_tries`, and when a Serial,
  KISS, AX.25 KISS, RNode or RNode multi interface loses its device. Each site first logs
  Python's "experienced an unrecoverable error" line. `Reticulum.panicOnInterfaceError` holds
  the setting.
- `TCPServerInterface` binds the address `listen_ip` or `device` names, with a BSD socket
  carrying `SO_REUSEADDR`, as Python's `ThreadingTCPServer` does (`TCPInterface.py:518`,
  `:543-573`). `NWListener` refused a port any local address held, so a socket on `[::1]:P`
  kept a server configured for `127.0.0.1:P` offline (`bugs/040`). `start()` now throws an
  error naming the address and port when the bind fails, where it returned and left the
  interface offline. Accepted sockets carry keepalive, Python's three timers, the user timeout
  and `TCP_NODELAY` (`TCPInterface.py:241`, `:259-261`), read back with `getsockopt` in
  `SocketOptionsTests`. `listen_ip = 0.0.0.0` binds IPv4 only, as in Python. `NWListener`'s
  wildcard accepted IPv6 too, so an IPv6 server needs `listen_ip = ::`.
- Data races and lost updates on the `rngit` node's shared state. Transport threads and the
  jobs loop read and wrote `RNGitNode`'s store, statistics, links, temporary directories and
  job schedule with no lock, and each request handler assigned its copy back over the
  property, so two overlapping fetches kept one count. One lock now guards that state and is
  never held across a link, a `git` call or a callback. Handlers add their counts and
  directories as changes (`RNGitStatistics.add(_:since:)`), the page node does the same
  instead of overwriting the owner's counts, and the requests that change the store run one at
  a time. Python mutates one dictionary in place under the GIL.
- A link request whose mode bits name a mode outside `Link.enabledModes` is refused, as Python
  refuses it (`Link.py:168-177`, `:453`). `Link.answer` ignored the bits and answered with
  AES-256-CBC, so a peer asking for another mode got a link keyed differently from its own.
- `Link.remoteIdentity` is set on an initiator link once its proof validates, to the
  destination's identity, as Python's `validate_proof` sets `__remote_identity`
  (`Link.py:507`). It was nil on every outgoing link. `onRemoteIdentified` still fires only
  for an identify packet (`Link.py:1077-1078`), so setting it on an initiator doesn't replay.
- Data races on the RNode interfaces' radio state. The KISS frame dispatcher wrote the `r...`
  radio fields, `detected`, `firmwareOk` and the firmware version while the bring-up thread,
  `Transport` and apps read them, with no lock. `RNodeInterface` and `RNodeSubInterface` now
  keep each of these behind its own lock, through the new `Locked` property wrapper.
- Data races on `Reticulum.globalLogLevel`, `logHandler` and `logTimestamps`. Config loads,
  `InstanceConnection.attach` and apps set them while every thread reads them in `log()`. One
  lock now guards all three, and `log()` calls the handler outside it.
- A data race on `LocalInterface.rawInboundHandler`, which the receive queue read while a caller
  replaced it.
- `Reticulum.rand()` trapped in debug builds with a misaligned 8-byte load. It now reads with
  `loadUnaligned`.
- The interface stats payload reports the `ifac_signature` Python stores, so `rnstatus` prints
  the same `Access` fingerprint on every refresh and on every node of one IFAC segment. Python
  signs `full_hash(ifac_key)` once with RFC 8032 Ed25519 and reports that value
  (`Reticulum.py:1306`, `:1863`). The port signed with CryptoKit's hedged Ed25519 on every
  stats call, so the fingerprint changed each time. It now signs with `DeterministicEd25519`,
  once per key.
- A multi-segment resource receive keeps bounded memory. Each completed segment is appended to
  a storage file, as Python appends to `resource.storagepath` (`Resource.py:725-727`), instead
  of being held in memory and joined at the end. The completion callbacks still get `Data`,
  now memory-mapped from that file, and the new `ResourceTransfer.storagePath` exposes the file
  while they run; it is removed afterwards (`Resource.py:759-761`). `rncp` moves that file into
  place like Python's `shutil.move(resource.data.name, …)`. Receiving a 100 MB file with
  `rncp` peaked at 289 MB and now peaks at 33 MB, the same as for 10 MB.

### Deliberate differences from Python

- A destination's ratchet private keys stay in this port's JSON sidecar beside the identity.
  Python writes a signed msgpack file at the path the app passes to `enable_ratchets`
  (`Destination.py:233-246`, `:575`). No peer reads the file; it differs only for a storage directory
  moved between implementations, and changing it would mean reading both formats.
- The announce cache stays one file per announce in `cache/announces/`. Python 1.6 keeps it in
  `cache/announces.db` (`Transport.py:3502-3514`, `Storage.py:734-754`) and imports a
  `cache/announces/` directory on start (`:3506-3509`), so Python reads a Swift directory. A
  Swift daemon started on a Python 1.6 directory restores no path until announces return.
  reticulum-interop's `test_python_state_read_by_swift` is a strict xfail for it.

## [1.29.0] - RNS 1.6.1 parity: default stamps, tunnel synthesis v2, and inbound accounting

### Reference parity moves to RNS 1.6.1

`Reticulum.rnsProtocolVersion` reads `1.6.1`, up from `1.6.0`.

### Added in RNS 1.6.1

- Tunnel synthesis v2. A synthesis carries a signed MessagePack extension table holding the
  implementation, version, transport flag and both stamp costs, and is answered with a reverse
  synthesis (`Transport.py:3170-3298`). A tunnel's interface can be detached by tunnel ID
  (`Reticulum.py:976-1016`).
- Inbound accounting. `rxb` counts the bytes `Transport.inbound` accepts and `frxb` the bytes it
  filters, on the interface and its parent (`Transport.py:1973-1995`). Link traffic, filtered
  traffic and filtered announces have their own counters and speeds, and `interface_stats`,
  `path_table` and a new `known_destinations` call carry them over RPC.
- The announce rate table persists as `storage/announce_rate_table`, byte for byte as the
  reference writes it (`Storage.py:167-345`).
- Restoring the path table skips blackholed identities and blocked or disallowed names
  (`Transport.py:582-599`). Path culling keeps 0-hop paths, drops paths past the hop limiter,
  and sizes the never-used pool from the used count (`:1181-1229`).
- An interface block takes `hop_limiter`, and shared-medium interfaces aren't re-sent an
  announce they delivered (`Transport.py:985`, `:2692-2696`).
- Announce ingress counts oversized, malformed, and short announces as protocol violations
  (`Interface.py:296-341`).
- A local client's answer to a path request goes back to the interface that asked, and an
  announce reviving an unresponsive path only updates the table (`Transport.py:2611-2772`).
- `autoconnect_discovered_interfaces` is capped at 12 and warns above 6, unless
  `autoconnect_discovered_interfaces_disable_caps` is set (`Reticulum.py:743-768`).
- Interface discovery accepts a stamp made over the non-expanded workblock
  (`Discovery.py:321-331`).
- `rnstatus` gains `-F` and `-T`, the links totals, filtered announce counts, and five sort keys.
  `rnpath` gains the path state, usage text, `-a`, `-M`, `-V`, `-E` and the `-A` stub. Both
  help pages match 1.6.1.
- `rngit` reads `link_cost` (default 18.0) and `stamp_value` from `[rngit]` and `[pages]`, and
  ships the 1.6.1 configuration template.

### Changed in RNS 1.6.1

- `STAMP_DESTINATIONS` and `STAMP_PRS` default to on. `REVERSE_TIMEOUT` is 3 minutes and
  `MAX_HELD_ANNOUNCES` is 64 (`Transport.py:194-238`).
- `Packet.rawByteCount` includes the context byte, so it equals `len(raw)`.

### Not ported from RNS 1.6.1

- The `Link` mode check against `ENABLED_MODES`. This port's `Link` has no caller-chosen mode.
- `lossless_medium`, `destination_type_map` and the flagged and known types files: Python
  sets them and reads them only for logs.
- `blocked_ips`, a Backbone server table. This port's Backbone interface is client-only.
- Validation cache sizes, stamp worker counts and the RPC exit timeout, which are Python
  process internals.
- `rnpath --capture` is parsed and dropped. It feeds only the reference's unfinished analysis.
- The `rnsh` log change. There is no Swift `rnsh`.

## [1.28.0] - RNS 1.6.0 parity: stamps, type filters and the known-destinations database

### Reference parity moves to RNS 1.6.0

`Reticulum.rnsProtocolVersion` reads `1.6.0`, up from `1.5.7`.

The port covers what reaches the wire or changes a default, the opt-in stamping and its
enforcement, and the `[stamps]` and `[filter]` sections. Python's internal rework is out of
scope: the SQLite announce cache, heap trimming, worker queues and validation caches.

reticulum-interop ran against this tree with RNS 1.6.0. `make test-utilities` passed 163 tests
with 1 expected failure, and `make test-rngit` passed 5 with 4 skipped: the NomadNet fetcher
cells, which need the Swift and Go nodes built.

### Added in RNS 1.6.0

- `Stamps`, a port of `RNS/Stamps.py`: fixed-point costs, fractional stamp values, workblock
  expansion, hash-mode and X25519 key-mode generation, and `.dstamp` persistence. Vectors
  come from RNS 1.6.0.
- Announce stamps. An announce may carry an 18-byte `0xC1` trailer with a 14-byte stamp and
  the destination's link-request cost (`Identity.py:840-889`, `Destination.py:348-357`). A
  valid stamp is stripped from the app data, and its value and cost are remembered. Known
  destinations persist Python's eight-field entry, which a 1.5.7 reader tolerates.
- Path requests always carry the transport identity and a 16-byte tag
  (`Transport.py:3685-3746`). Ingress drops tagless, oversized and odd-sized bodies as protocol
  violations (`:3982-4017`) and deduplicates on destination plus tag.
- Link-request stamps. The responder values the initiator's X25519 key as a stamp
  (`Link.py:192-200`). An initiator grinds one when the destination announced a cost, and closes
  with `STAMP_FAILURE` when it can't within `LINK_STAMP_TIMEOUT` (`Link.py:310-387`).
- Resources carry the application flag (`Resource.py:1343`). An advertisement too large for the
  link MDU goes out with an empty hashmap and serves it on request (`:1375-1378`).
- Path use. Outbound, forwarded and link-transported traffic stamps a path's use time rather
  than refreshing its timestamp (`Transport.py:1618`, `:2387`, `:2440`). The jobs loop drops a
  never-used path after `unused_path_linger`, and holds the never-used pool to 2,048 entries
  (`:1120-1159`). The path and tunnel stores write the use time as a ninth field.
- `Reticulum.Configuration.enableStamping` and `enforceStamps`, the `[stamps]` section, and the
  regenerated config templates that document it.
- The `[filter]` section and the destination-type registry: blocked, allowed and wanted types,
  `required_only`, and the hop limiter (`Transport.py:2022`, `:2033-2042`, `:4623-4693`;
  `Reticulum.py:487-503`). A shared instance answers the registration calls over RPC
  (`Reticulum.py:1514-1529`).
- `rnpath`, `rnstatus`, `rncp`, `rnx` and `rngit` register the destination types they need, so
  a `required_only` shared instance keeps those announces for them.
- Interface discovery stamps with `Stamps`, so a stack publishes discoverable interfaces
  without an injected generator. Announces carry the interface's destination and path-request
  costs (`Discovery.py:166-172`). A receiver records them, ignores an announce from
  `PATHFINDER_M` hops (`:294-296`), and auto-connects only to an implementation at 1.5.7 or
  later.
- `RNSUtilities.prettycost`. `rnstatus` prints stamp values with it and shows a discovered
  interface's costs (`rnstatus.py:265-300`).
- The `rnstatus -j` statistics gain the packet counters (`rxpkts`, `txpkts`, `arxpkts`,
  `atxpkts`, `prxpkts`, `ptxpkts`), the link and path-pool counts (`tlinks`, `alinks`,
  `plinks`, `tpcount`, `unupcount`, `actpcount`), and an RNode's radio parameters
  (`Reticulum.py:1652-1661`, `:1820-1850`).
- The `path_table` RPC reply and the remote `/path` table carry `value`, `used` and `lr_cost`
  (`Reticulum.py:1881-1888`). `rnpath -t` prints 1.6.0's row (`rnpath.py:302`) and gains
  `-u`/`--usage`.
- `KnownDestinationsStore`, Python's SQLite store of known destinations and their ratchets at
  `storage/known_destinations.db` (`Storage.py:215-547`). The schema, pragmas and pre-release
  rebuild match Python's, and each side reads the other's file. A shared or standalone
  instance imports the legacy `known_destinations` file once, renaming it
  `known_destinations.imported`, and moves the per-destination ratchet files into the database
  (`Identity.py:286-312`). It writes what changed every 10 seconds and at stop
  (`Transport.py:1005-1007`). When the database can't be opened, the legacy files stay in use.
- A local client loads the shared instance's table from that database read-only, and looks up
  a ratchet it doesn't hold there (`Identity.py:259-273`, `:636-648`). It no longer reads the
  legacy file or the ratchet files.
- A failed `interface_stats`, `path_table`, `rate_table`, `link_distribution` or packet-stat
  RPC logs `Shared instance RPC failed while …` at error level, with a refused connection
  rendered as Python prints it (`Reticulum.py:1616`, `:1876`, `:1904`, `:2070-2120`).
  `RPCClientError.connectionFailed` carries the socket's `errno`.

### Changed in RNS 1.6.0

- `rnpath -t` and `rnpath -r` print an empty table when the shared instance's RPC call fails,
  after the error line. They printed the error and exited 1 (`Reticulum.py:1875-1877`,
  `:1903-1905`).

- An `rngit` node whose configuration sits under `~/.config/rngit` now keeps its files there.
  It used `~/.rngit/reticulum` (`rngit/server.py:2017-2023`).

- A rate-blocked announce is cached, reaches the announce handlers and local clients, and
  updates an existing path's next hop, hops, random blobs, interface and packet, leaving the
  path's timestamp and expiry alone (`Transport.py:2579-2760`). It still isn't rebroadcast,
  creates no path and writes no tunnel entry. The port dropped it outright. The rate check also
  moves to where Python makes it: only for an announce the path table would accept, and never
  for a path response (`:2584`). The port counted every announce and blocked path responses
  too. Only an interface with `announce_rate_target` set rate-blocks.

### Fixed with RNS 1.6.0

- A repeated announce carrying the ratchet already known keeps that ratchet's received time.
  The port refreshed it on every announce, so a ratchet outlived Python's 30-day expiry
  (`Identity.py:538`).

- The interface announcer runs on a dispatch timer, and `Transport.stop()` releases it and the
  blackhole updater. The old loop held a GCD thread in a 60-second sleep and was never stopped.
  With discovery on by default, 64 stopped stacks in one process exhausted the pool and
  deadlocked any caller waiting on a global queue.

### Not ported from RNS 1.6.0

- `destination_type_map`, which only names types in log lines (`Transport.py:271`, `:4695`).
- Requester signatures on type registrations. Python leaves validating them as a TODO
  (`Transport.py:4652`).
- Quarantining a row that breaks a table constraint at flush (`Storage.py:333-353`, `:409-417`).
  The only constraints are `NOT NULL`, on fields the port's row doesn't make optional, so only a
  disk or lock fault fails a write, and that fails the whole flush.

### Deliberate differences from RNS 1.6.0

- `alinks` counts the relayed links whose proof was validated. Python's `active_link_count`
  iterates the link table's keys, so it tests byte 7 of each link ID (`Transport.py:3576-3577`).
- An announcer pass that runs past 60 s is followed at once by the next. Python waits 60 s
  after each pass.

### Added

- `InterfaceConstructionError.unsupportedPlatform(interface:reason:)`, thrown for an interface
  type Python can't run on this platform.
- `Transport.hopsToOrUnknown(_:)`, Python's `hops_to`: the hop count, or `pathfinderM` (128)
  when no path is known (`Transport.py:3141-3143`).
- `Packet.contextByte`, the context byte as it travels. It differs from `context.rawValue` only
  for a packet that arrived with a byte `Packet.Context` doesn't name, whose `context` reads
  `.none`.
- A node with `publish_blackhole` on now serves its blackhole list at
  `rnstransport.info.blackhole` on the transport identity, so `rnpath -p` against it works.
  The `/list` request answers anyone with every entry, as Python's does (`Transport.py:375-380`,
  `:4091-4097`).
- The jobs loop now announces the management destinations 15 s after start, then every 2
  hours (`Transport.py:397`, `:1178-1187`). Before this, other nodes learned a path to a Swift
  node's remote-management, blackhole, network, and probe destinations only by asking for one.
- `Transport.cache(_:)`, `Transport.getCachedPacket(hash:)`,
  `Transport.cacheRequest(packetHash:link:)`, and `Transport.cleanPacketCache(now:)`.

### Fixed

- Announce handlers hear only an announce the path table accepts, as Python calls them inside
  `if should_add:` (`Transport.py:2579`, `:2758`). The port called them for every announce past
  the duplicate filter, so a replayed or older announce reached them too.
- A local destination answers a link request only when the request's header names the
  destination's type, as Python checks `destination.type == packet.destination_type`
  (`Transport.py:2543`). A request marked PLAIN, GROUP or LINK for a SINGLE destination's hash
  got a proof from this port and nothing from Python.
- `rngit` reads a `doc_id` or `var_page` sent as a byte string the way Python's `int` reads one:
  ASCII text with only ASCII whitespace stripped, so `int(b"42")` is 42 (`server.py:3810`,
  `:3819`, `:3825`, `:3943`, `pages.py:578`, `:857`). The port refused every byte string, so a
  work request carrying a binary `doc_id` got "Invalid request" and a binary `var_page` showed
  page 0.
- A `BackboneInterface` block with no `remote` or `target_host` fails to build, as it does in
  Python off Linux: that block is the listener, whose constructor raises "BackboneInterface is
  only supported on Linux-based operating systems" (`Reticulum.py:1128-1130`,
  `BackboneInterface.py:127-128`), and `rnsd` exits 255. The port skipped the block and logged
  nothing, so a daemon configured to listen ran without the interface.
- An interface block that fails to build logs Python's two lines, naming the interface: `The
  interface "<name>" could not be created. Check your configuration file for errors!` and `The
  contained exception was: <error>` (`Reticulum.py:1215-1217`). `rnsd` logged them without the
  name, and a stack started through `InstanceConnection` logged nothing.
- A link to a destination with no known path gave up after `firstHopTimeout + 6` s. Python
  allows `first_hop_timeout + 6 * 128`, 774 s at the default, because `hops_to` answers 128
  (`Link.py:280-282`). Swift now does too, and `expectedHops` is 128 rather than nil.
- A packet receipt's default timeout was `max(6, 6 * hops)`, with 6 s for an unknown path. It
  is now `first_hop_timeout + 6 * hops_to`, as Python computes it (`Packet.py:432-433`), so a
  known path gains its first-hop term and an unknown one waits for 128 hops.
- A path-request tag was forgotten after 4,096 newer ones, so a request circulating longer was
  answered again where Python drops it. Tags now live in two generations of up to 16,000, as
  Python's `discovery_pr_tags` and `discovery_pr_tags_prev` do (`Transport.py:193-195`,
  `:1849-1851`), and the jobs loop rotates them (`:850-853`). Eviction no longer shifts an
  array under the transport lock for every request. Swift's jobs loop runs every 5 s, where
  Python's runs every 0.25 s, so a flood can grow the current generation past the cap for up
  to 5 s before it rotates. A tag is never forgotten sooner than in Python.
- Nothing removed a tunnel or a tunnel path, so `tunnels` and `storage/tunnels` grew for the
  life of a node. The jobs loop now culls the table as Python's does (`Transport.py:1015-1064`,
  `:1127-1131`). It drops a tunnel that has expired or expires more than twice
  `tunnelTimeout` ahead, clears a live tunnel's interface once it's detached, and drops a
  tunnel path older than `tunnelPathTimeout` or superseded by a later announce in the path
  table. A tunnel left with no paths stays, as in Python.
- `Packet.unpack` refused a context byte that `Packet.Context` doesn't name, so every Swift
  node on a path dropped a packet carrying a context a newer peer adds. Python stores any byte
  (`Packet.py:264`, `:271`). Swift now keeps it, hashes it, and relays it unchanged. A link
  counts such a packet and delivers nothing, as Python's `Link.__receive` does
  (`Link.py:942-950`). The enum stays, so an exhaustive `switch` over it still compiles.
- A shared-instance client built its own probe, remote-management, network, and instance
  destinations when its config asked for them. Python leaves all of them to the instance
  (`Transport.py:367`, `:382`, and `Reticulum.py:440-442` for probes), so Swift now builds
  none in a client. Python also builds the probe destination only with transport on
  (`Transport.py:404`, `:511`), and Swift now does the same on any node.
- Blackhole entries, the `local` blackhole file, and tunnel synthesis read `ownerIdentity`,
  which nothing in the package sets. Every entry had no source, so Python's `rnpath -b` and
  `rnpath -p` stopped on the list (`rnpath.py:192`). `local` was saved but never loaded, so
  a node's own blackholes didn't survive a restart. No tunnel was synthesized unless the host
  set `ownerIdentity`. All three now use the transport identity, as Python does
  (`Transport.py:2767`, `:3995`, `:4036`, `:4104`). `ownerIdentity` stays, and Transport reads
  nothing from it.
- When another process holds the shared-instance port but can't be reached, a stack now runs
  standalone with the config's interfaces, as Python's does (`Reticulum.py:445-450`, `:756`).
  `InstanceConnection.attach` logs Python's two error lines and returns `.standalone`, so
  `rnstatus` reports its own interfaces and exits 0. Before, `attach` threw: `rnsd`, `rnir`, and
  `rnpkg` exited 255, and `rnstatus` printed `No shared RNS instance available`. `attach` now
  writes a missing config and connects to the instance before the stack starts, in Python's
  order (`:341-345`, then `:754`). A required shared instance that isn't running still throws
  `noSharedInstance` (`:452-453`).
- `rnsd`, `rnir`, and `rnpkg` now exit 1 when the stack can't start for another reason, as an
  uncaught Python exception does. They printed the could-not-connect lines for any error.
- A resource whose proof is lost on the link now recovers through the packet cache, as
  Python's does. The receiver caches the proof it sends (`Resource.py:772-773`,
  `Transport.py:3053-3067`). A sender still waiting for it asks with a plaintext
  `CACHE_REQUEST` on the link when its watchdog fires (`Resource.py:652-672`), and the
  receiver answers from its cache on the link (`Transport.py:2575-2581`). Before this, a
  Python sender timed out against a Swift receiver, and a Swift sender never asked.
- `cacheRequestPacket` and `cacheRequest(packetHash:destination:)` read `announces/` and
  replayed onto the first interface. They now read the packet cache and replay on the
  interface the packet arrived on (`Transport.py:3070-3124`). `processInbound` checks the cache
  only inside Python's transport block (`:1997`, `:2012-2013`), so a leaf node answers a link's
  request on the link instead.
- The jobs loop culls packet-cache entries older than seven days every 15 minutes, as
  `Reticulum.__clean_caches` does (`Reticulum.py:388-392`, `:1346-1357`). It leaves
  `announces/` alone.

### Deprecated

- `InstanceConnection.InstanceError.couldNotConnect`. Nothing throws it.

### Deliberate differences from Python

- A `TCPClientInterface` block with no `target_host` builds nothing. Python registers an
  interface that never connects (`TCPInterface.py:102-103`, `:138-151`).
- A failed `rnstatus --attach` logs the error and answers false. Python's `_synthesize_interface`
  calls `RNS.panic()` there too (`Reticulum.py:1219`), so a broken block stops the daemon.

## [1.27.0] - client interfaces start as Python's do, and Backbone clients redial a refused peer

`TCPClientInterface.start()` and `BackboneInterface.start()` wait up to 5 s for the first dial,
as Python's constructors do, so a packet sent right after `start()` reaches the wire. A Backbone
client redials a refused peer on Python's clock. A level passed in `Reticulum.Configuration` wins
over the config file. This is a minor release because `Configuration.logLevel` is now optional.

Startup now waits for each configured client in turn, so three peers that never answer add 15 s.
Call `start()` off the main thread.

reticulum-interop's `RRC py→swift` cell, in Docker, passed 5 of 5 with these changes. On 1.26.0
it passed 1 of 5, then 0 of 3.

### Fixed

- A `BackboneInterface` client whose peer refused a dial never redialled. Network.framework
  reports a refused dial as `.waiting` and retries only when the network path changes, so a
  client that started while its hub was down, or redialled while the hub restarted, stayed
  offline until then. It now cancels and redials every `reconnectWait`, as Python's
  `reconnect()` does (`BackboneInterface.py:1004-1031`). `maxReconnectTries` now caps these
  attempts too.
- A `BackboneInterface` client cancels the connection it drops. Before, each peer hang-up left
  a socket in `CLOSE_WAIT` for the life of the process: the `bugs/013` leak, fixed in
  `TCPClientInterface` but not here. Callbacks from a replaced connection no longer reach
  the live one.
- `NWSAMSocket.connect` fails at once when the SAM bridge refuses, as Python's
  `asyncio.open_connection` does (`i2plib/aiosam.py:26`). It waited out its timeout instead,
  which `I2PInterfacePeer` sets to 180 s, so an I2P peer that dialled before i2pd's SAM bridge
  was listening sat idle for 3 minutes before its 15 s retry.
- A level passed as `Reticulum.Configuration.logLevel` now wins over the config file's
  `loglevel`, which applies only when none is passed (`Reticulum.py:310-316`, `:465`). Before,
  `start()` always applied the file's level, 4 when the file sets none, and never read
  `logLevel`. `logLevel` is now optional and defaults to `nil`. `rnstatus`, `rnsd`, `rnir` and
  `rnpkg` no longer set the level again after `start()`.
- `TCPClientInterface.start()` and `BackboneInterface.start()` return once the initial dial
  has connected or failed, waiting up to `initialConnectTimeout` (5 s), as Python's
  constructors do (`SYNCHRONOUS_START`, `TCPInterface.py:162-165`,
  `BackboneInterface.py:909-912`). `send()` drops packets while the interface is offline, so an
  announce, path request or link request sent on the line after `start()` was lost. An RRC
  client that requested its hub's path at startup waited 40 s and failed with "Hub identity
  unknown". A refused peer returns at once. Neither method throws. Don't call them from the
  main thread: a peer that never answers holds the caller for the full timeout. With three
  such peers in the config, `synthesizeInterfaces` takes 15 s, one peer after another, as
  Python's constructors do.
- Every `TCPClientInterface` and `BackboneInterface` dial gives up after 5 s, as Python's socket
  timeout does on every connect (`TCPInterface.py:241`, `BackboneInterface.py:976`). A peer that
  never answered held each dial until macOS's own TCP timeout, so the reconnect loop never ran
  on Python's clock.
- Discovery autoconnect runs off the inbound path, and `discoverInterfaces` dials the persisted
  endpoints in the background. Python runs each announce handler on its own thread
  (`Transport.py:2508-2512`) and starts `connect_discovered` on another (`Discovery.py:516`).
  With the wait above, a discovered peer that never answered would otherwise have held up packet
  processing, or `Reticulum.start()`, for 5 s per peer.
- Two `TCPClientInterfaceReconnectTests` dropped the listener's connections before the listener
  had accepted one. `testRedialsAfterAnEstablishedConnectionDrops` could then pass without a
  drop happening. Both now wait for the accept.

## [1.26.0] - hostile peer input, and HDLC recovery after a lost FLAG

A peer can no longer stop the process with an integer past `Int.max`, or hold hundreds of
megabytes with a few kilobytes of compressed resource data. A TCP, backbone, or local interface
recovers from a lost FLAG byte without reconnecting. This is a minor release because
`Resource.assemble` is deprecated.

reticulum-interop's distributed run against #96 matched the 1.25.0 release. Force-route passed 3
of 4 chains and the matrix 7 of 9 cases. The two failing matrix cells failed the same way on
1.25.0, and the failing chain has no Swift node.

### Fixed

- A resource advertisement with a data size, part count, segment index or segment total past
  `Int.max` is refused. Python's `int` has no upper bound (`Resource.py:1352-1376`), and the
  receive path converted these with `Int(_:)`, so a peer could stop the process with one
  advertisement on any link that accepts resources.
- A received resource segment that decompresses past 64 MiB fails the transfer, as Python's
  `max_decompressed_size` does (`Resource.py:368`, `:699-704`). The receive path decompressed
  without a bound, up to 256 MiB, so a few kilobytes on the wire held hundreds of megabytes of
  memory.
- Every HDLC FLAG opens a frame, as in Python's `TCPInterface` read loop, which keeps the closing
  FLAG as the next frame's opening one (`TCPInterface.py:394-412`). The decoder treated the FLAG
  after a frame as outside one. After a lost FLAG byte, or a body discarded at `2 * hwMtu`, every
  later frame decoded as empty and the interface dropped all traffic until it reconnected. TCP,
  backbone, local, serial, pipe, Weave and BLE mesh interfaces use this decoder.
- An interface discovery announce with a port, spreading factor, coding rate or channel past
  `Int.max` no longer stops the process. The port drops the announce, and the radio fields read
  as unset.
- `MsgPack.Value.asInt` returns `nil` for an `int` value outside the range of `Int`. On a
  platform with a 32-bit `Int`, it trapped.

### Deprecated

- `Resource.assemble(encryptedParts:randomHash:resourceHash:compressed:hasMetadata:maxDecompressedSize:link:)`.
  Nothing in the package calls it, and it reads metadata from every segment, where Python reads
  it from the first (`Resource.py:709`). Receive through `ResourceTransfer`.

## [1.25.0] - idle links that stay up, PipeInterface, and parity moves to 1.5.7

An idle link to a Python or Go peer stays up: keepalives travel unencrypted, as Python sends
them. `PipeInterface` runs on macOS. Interface discovery follows the RNS 1.5.6 rules, which
covers every code change in RNS 1.5.6 and 1.5.7, so `rnsProtocolVersion` moves to 1.5.7.

### Reference parity moves to RNS 1.5.7

`Reticulum.rnsProtocolVersion` reads `1.5.7`, up from `1.5.5`.

RNS 1.5.6 and 1.5.7 change three things in code. The two discovery changes from 1.5.6 are under
Changed. The 1.5.7 egress-control reset is under Deliberate differences from Python.

reticulum-interop ran against this tree's discovery changes (#94) with RNS 1.5.7 and with 1.5.5.
Under both, `make test-utilities` passed 154 tests with 1 expected failure, and
`make test-rngit` passed 9 of 9.

### Added

- `PipeInterface`, on macOS (`Reticulum.py:1154-1156`). A Python config with a
  `type = PipeInterface` block now brings the interface up on a Swift `rnsd`. It starts
  `command`, split as `shlex.split` splits it (`PipeInterface.py:106`), writes each packet to
  the child's standard input as an HDLC frame (`:128-135`), reads frames from its standard
  output (`:138-170`), and starts the child again `respawn_delay` seconds after it exits, 5 by
  default (`:68-74`, `:193-204`). A block without `command`, or with a `respawn_delay` that
  isn't a number, fails construction, and a child that won't start makes `rnsd` exit with the
  panic code, as `Reticulum.py:1211-1215` does. Before, the block took the unknown-type path,
  so a Swift node couldn't join a topology bridged by pipes (`bugs/059`). On iOS, tvOS and
  watchOS it still does, because those platforms can't start a child process. Four
  differences from Python remain:
  - Detaching or reloading the interface kills the child. Python's `PipeInterface` inherits
    the empty `Interface.detach()` (`Interface.py:437-438`), so a detached Python pipe leaves
    its child running and keeps passing what the child writes to `Transport.inbound`
    (`PipeInterface.py:125`).
  - A frame longer than `HW_MTU` plus the IFAC size is dropped. Python delivers its first
    1064 bytes (`PipeInterface.py:160`). A sender that frames as Python does never emits one.
  - The port unmasks any byte after an escape byte, and resets the escape state at each frame.
    Python unmasks only `0x5E` and `0x5D` and carries the state across a frame end
    (`PipeInterface.py:161-169`). Frames Python writes decode the same.
  - When the child's output closes before the child exits, the log reads
    `Subprocess terminated`, and `panic_on_interface_error` isn't honored. Python logs a pipe
    error there (`PipeInterface.py:175-188`). Both start the child again.

### Changed

- Interface discovery auto-connects only to an endpoint whose announce says `transport` is
  true, as RNS 1.5.6 does (`Discovery.py:783`). The check comes before
  `autoconnect_unverified_implementations`, so that switch doesn't bypass it. Before, a
  qualifying announce from a non-transport instance was dialled.
- A non-transport shared or standalone instance with a `discoverable` interface block keeps its
  persistent transport identity and logs the RNS 1.5.6 warning "Discoverable interface was
  configured, enabling static transport identity on non-transport instance"
  (`Reticulum.py:992-994`). A block with `interface_enabled = No` counts too, because Python
  reads `discoverable` (`:988`) before it checks whether the interface is enabled (`:1108`).
  Before, such a node ran behind an ephemeral transport identity unless
  `static_transport_identity` was set.

### Fixed

- A link keepalive travels unencrypted, as Python packs it (`Packet.py:209-212`), and its byte
  is read raw: a responder that has sent nothing for a keepalive interval answers `0xFF` with
  `0xFE` (`Link.py:1130-1135`). Before, `Link` encrypted both and decrypted every inbound
  keepalive. A Python peer never answered the Swift probe, and the Swift link dropped the
  Python or Go peer's reply as undecryptable, so an idle Swift initiator saw no inbound
  traffic, went stale and closed the link about 15 s after its last data. An idle link from a
  Python initiator to a Swift responder closed the same way. A Swift RRC
  client lost its Go hub this way off localhost (`bugs/064`).
- Every link packet counts as inbound before its decrypt, as in Python's `Link.__receive`
  (`Link.py:942-946`): it sets `lastInbound`, sets `lastData` unless it's a keepalive, and
  counts toward `rx` and `rxBytes`. Before, a packet that failed to decrypt counted for none of
  them, a channel, identify or resource packet left `lastData` alone, and a resource proof
  didn't count toward `rx`. `noDataFor()` grew on a link that carried only channel or resource
  traffic, where Python's `no_data_for()` stays near zero.
- A link initiator drops an inbound keepalive probe (`0xFF`) before it counts as traffic
  (`Link.py:938`). Before, the probe set `lastInbound`, counted toward `rx` and moved a stale
  link back to active.
- `Reticulum.stop()` closes the instance-control socket. Python never closes its control
  `Listener` (`Reticulum.py:366`; `exit_handler` at `:182-195` doesn't touch it) and refuses a
  second `Reticulum` in one process (`:225-226`), so process exit releases the port. A Swift
  process outlives its stack. Before, `stop()` left `rpcServer` listening. A shared instance
  stopped and attached again in one process failed its second control-socket bind with
  `Address already in use`, and a test process kept a listener for every shared instance it
  had stopped, which a later pick of a port could land on.
- `RPCServer.stop()` and `PosixTCPServer.stop()` close the listening socket before they return.
  Before, each cancelled its accept source and left the close to the cancel handler, which runs
  afterwards on the source's queue. A connect straight after `stop()` was accepted, and a bind
  of the same port could fail with `Address already in use`. `PosixTCPServer.stop()` must not be
  called from `onClientConnected`, which runs inside the accept source's event handler.
- `Transport.interfaces` returns a snapshot taken under its own lock, as Python guards the list
  with `Transport.interfaces_lock` (`Transport.py:200`). `register(interface:)`,
  `deregister(interface:)` and `prioritizeInterfaces()` change the list under it, as
  `add_interface`, `remove_interface` and `prioritize_interfaces` do (`:543`, `:549`, `:565`).
  Before, 15 sites in `Transport` and 13 callers outside it read the list without `lock`,
  among them `stop()`, `detachInterfaces()`, `start()`, the broadcast paths of `send`, and
  `InterfaceDiscovery`. A shared instance that stopped while a local client was attached raced
  the client's `deregister(interface:)` on a network-callback thread, which ThreadSanitizer
  reports as a Swift access race.

### Deliberate differences from Python

- RNS 1.5.7 resets an interface's egress-control state after the egress-control dead-time
  teardown (`_dp_ec_reset`, `BackboneInterface.py:411-417`, called at `:445`). This port has no
  `TransmitBuffer`, `tx_stalled` gate or egress-control job, so there's nothing to reset.

## [1.24.0] - inbound queues, and hop counts as Python counts them

Inbound packets queue by traffic class for one drain worker, as they do in Python since RNS
1.5.0. A flood of announces or path requests now fills its own bounded queue and drops there.
Before, it held up the data that arrived after it on the same interface.

Hop counts read as Python's in the API, in saved files and in routing decisions: one more than
the wire count, except on a local client's interface or the interface to a shared instance. A
shared instance and its local clients behave as Python's do. A client keeps none of the shared
instance's state, and two clients can open a link to each other. The parity target stays RNS
1.5.5.

**Upgrading a node with transport enabled:** delete `storage/destination_table` and
`storage/tunnels` before 1.24.0 first starts. Earlier versions wrote wire hop counts there, and
this version reads each restored path one hop short. A path to a destination two hops away then
sends packets without a transport ID, and the Python transport node in between drops them until
the destination announces again. A node without transport restores no paths and needs nothing.

### Added

- `Transport.start()` brings up a drain worker before it starts the interfaces. Each
  interface's reader runs Python's `preprocess_inbound` (`Transport.py:1795-1897`), then
  queues the packet under its `Transport.TrafficClass`: `data`, `announce`, `pathRequest` or
  `ingressLimited` (`Transport.py:111-114`). The worker takes the lowest non-empty class first
  (`InboundQueues`, `Transport.py:47-95`), so data never waits behind an announce. Preprocessing
  covers the packet filter's verdict, the receive counters, an announce's signature check and
  the ingress hold, and a path request's tag checks, deduplication, limiter reading and
  in-flight batching. A full class drops the packet and counts the drop.
- The `[reticulum]` options `qlen_in_data`, `qlen_in_announce`, `qlen_in_pr` and `qlen_in_il`
  set the four capacities, 1024, 128, 128 and 8 by default (`Reticulum.py:716-730`). As in
  Python, the parser ignores a value of zero or less.
- `rnstatus -q` reports the queue heights, the drop counts, and the pressures. Python divides each
  height by its class's configured capacity (`Reticulum.py:1667-1702`). These read zero
  before.
- `Transport.usesInboundQueue`, `inboundQueueSnapshot()` and `inboundQueueLengths`. Set
  `usesInboundQueue = false` before `start()` to handle every packet on its reader thread,
  as Python does with `USE_INBOUND_QUEUE = False`.
- Link-failure path rediscovery, from Python's jobs loop. When a link this node initiated
  closes before it activates, a node without transport expires the destination's path, and
  asks for it again unless a shared instance asks on its behalf (`Transport.py:697-724`).
  When a relayed link request's proof hasn't arrived by its proof timeout, the relay asks
  for the path again if the path has gone, a local client sent the request, or the destination
  or the initiator is one hop away (`Transport.py:885-955`). In the two one-hop cases it skips
  the interface the request arrived on, and with transport enabled marks the path unresponsive
  unless that interface is in boundary mode. Both wait `PATH_REQUEST_MI` after this node's
  last request for the destination, except for a path that has gone.
- The rediscovery requests queue, at most 32 and one per destination, and go out half a second
  apart (`Transport.py:196`, `:1226-1264`).
- `DemultiplexingInterface`, for an interface that delivers inbound traffic on spawned
  interfaces that `Transport` doesn't register. `RNodeMultiInterface` conforms, so a path
  through one of its sub-interfaces stays attached while the multi-interface is registered.
  Python registers each sub-interface itself (`RNodeMultiInterface.py:381`).
- `I2PInterfacePeer.isDetached`, Python's `detached`: whether `stop()` has ended redialing.
- `SharedInstanceClientInterface`, which `LocalInterface` adopts. `interfaceToSharedInstance(_:)`
  is true for a conformer, as Python's is for an interface with
  `is_connected_to_shared_instance` (`Transport.py:3620-3622`).
- `PosixTCPServer.bind()` binds and listens without accepting, so a caller can learn whether
  it holds the shared-instance port before it starts the stack. Connections wait in the listen
  backlog until `start()`.
- `Transport.savePathTable(to:)` and `saveTunnelTable(to:)`, which write nothing in a local
  client (`Transport.py:3789`, `:3880`).

### Changed

- On a started transport, delivery callbacks such as `onPacketDelivered` and
  `onAnnounceReceived` run on the drain worker, a thread named
  `ReticulumSwift.Transport.inbound`, not on the interface's reader. Code that expects the
  transport to finish with a packet before an interface's delivery call returns has to wait
  for the callback, or set `usesInboundQueue = false`. A transport that isn't started still handles
  packets inline.
- A held announce re-enters as ingress-limited on release, as `Interface.py:296` does. A path
  request admitted as ingress-limited stays limited when the worker answers it, which ORs that
  with a second limiter reading (`Transport.py:3427`).
- Each connection the shared instance accepts is a `LocalServerClientInterface`, which
  `Transport` registers when the client connects and removes when it hangs up. Its name is the
  client's port, and it reports as `LocalInterface[<port>]` and type `LocalClientInterface`,
  with the shared instance as its parent, as Python's spawned interface does. `rnstatus -a`
  lists one per attached program, and `rnstatus` hides them by that prefix, as Python's does
  (`rnstatus.py:452`). `PosixTCPServer` no longer conforms to `LocalClientServingInterface`, its
  `send` does nothing (`LocalInterface.py:462-463`), and `detachInterface` refuses it, as
  `Reticulum.py:809-811` refuses `LocalServerInterface`.
- With transport enabled, a local client receives an announce twice, as Python's do: the
  shared instance's immediate copy (`Transport.py:2400-2429`), then its relay, at the same hop
  count (`Transport.py:808`).
- `rnsd` exits with status 1 when it can't bind its instance control socket, and logs
  `Could not start the instance control socket on port N: [Errno 48] Address already in use` at
  CRITICAL. Python's `rnsd` ends on the uncaught `OSError` (`Reticulum.py:366`,
  `rnsd.py:84-88`). `InstanceConnection.attach` stops the stack, releases the shared-instance
  port and rethrows `RPCServer.RPCError.listenerFailed`, where it logged the failure and
  carried on. `RPCServer.RPCError` prints a socket failure as Python prints an `OSError`.
- `LocalInterface`'s dial doesn't set `allowLocalEndpointReuse`. Python's sets only
  `TCP_NODELAY` (`LocalInterface.py:139-140`).
- `Link` no longer marks its destination's path. Python's `Link` never does. The transport
  marks a path unresponsive only for a relayed link request nobody proved
  (`Transport.py:931`, `:944`), and nothing marks one responsive. Before, a link that timed
  out or went stale marked the path unresponsive, which let the same announce arriving over
  another route replace it (`Transport.py:2288-2296`), and an established link marked it
  responsive.
- A relayed link request's link-table entry leaves at its proof timeout if no proof validates
  it (`Transport.py:884`). `handleLinkRequest` records that timeout as Python does
  (`Transport.py:2061-2062`), with the request's hop count. Before, an unproved entry stayed
  for the link timeout, 15 minutes.
- `I2PInterfacePeer.onDisconnected` fires when `stop()` detaches an offline peer too, so a
  peer stopped while it redials leaves the transport. It used to fire on `stop()` only for an
  online peer.
- `PathStore.Entry.init(_:of:destinationHash:interfaceHash:announceHash:)` and
  `PathStore.Entry.pathEntry(interface:identityHash:in:)` take the transport, which converts
  between the wire count and Python's.
- `InterfaceAnnounceHandler.init` takes `hopsTo`. A handler built without one reports
  `Transport.pathfinderM`, the count `hops_to` returns for a destination with no path
  (`Transport.py:3141-3142`), where it reported 0.
- A `destination_table` or `tunnels` file an earlier version wrote holds wire counts. This
  version reads them as Python's, so a restored path learned over a mesh interface more than
  one hop away reports one hop short until its destination announces again. A destination two
  hops away is unreachable until then, because packets toward it go out without a transport ID.
  The upgrade note above says which files to delete.
- A packet Transport hands to a link, a destination callback (`onPacketDelivered`,
  `Destination.onPacketReceived`) or a receipt's `proofPacket` carries Python's hop count: one
  more than the wire value, except on a local client's interface or the interface to a shared
  instance (`Transport.py:1800`, `:1937-1940`). It carried the wire value.
- A local client runs with transport disabled from `start()` on, because Python disables it
  before `Transport.start` (`Reticulum.py:440`). Its transport identity is ephemeral
  (`Transport.py:332`). Set `Transport.isConnectedToSharedInstance` before
  `Reticulum.start()`, as `InstanceConnection.attach` now does.
- Without transport, `start()` restores no path, tunnel or packet-hashlist table, and `stop()`
  writes no `packet_hashlist.raw` (`Transport.py:340`, `:404-408`, `:3747`). An app that runs
  without transport, as RetiOS does by default, starts with an empty path table.

### Fixed

- `TCPServerInterface` and `UDPInterface` listen on the address `listen_ip` names, as Python
  binds it (`TCPInterface.py:551`, `:567`, `:573`; `UDPInterface.py:101-103`). A host name
  resolves to its IPv4 address where it has one, as `get_address_for_host` prefers
  (`TCPInterface.py:490-497`). A `TCPServerInterface` with `device` binds the device's IPv4
  address, and `0.0.0.0`, the default, still binds every address. Before, both listened on
  every address, so a server configured with `listen_ip = 127.0.0.1` accepted connections and
  datagrams from every network the host was on.
- Each interface-jobs pass looks at the announce and path-request bursts before it releases a
  held announce, as Python's jobs loop does (`Transport.py:1150-1158`). Before, only arrivals
  looked. A burst that had subsided stayed active until the next unknown announce. When that
  was the released announce, its look cleared the burst but still held it, for another
  release interval. A path-request burst's cooldown, which counts looks, ran down only as
  new path requests arrived.
- Among the held announces with the fewest hops, the first one held is the first released,
  as with Python's `dict` (`Interface.py:283-288`). A newer copy keeps its destination's
  place. Before, a `Dictionary` picked one in no defined order.
- The transport stores an announce's identity before its path becomes visible, as Python's
  `validate_announce` remembers it before `_inbound` writes the path table
  (`Identity.py:577`). Before, the path store released the lock to write the announce cache
  ahead of the identity, so a caller that waited for the path and then recalled the identity,
  as `git-remote-rns` does, could find none. reticulum-interop's Swift-to-Swift `git clone`
  failed 2 of 6 runs that way. 1.23.0 has the same order.
- The shared instance keeps a local client attached until the client hangs up, as Python's
  `LocalClientInterface.read_loop` does (`LocalInterface.py:276-295`). Each accepted
  connection asked `DispatchIO` for 4096 bytes and took the read's completion for a hang-up,
  although a stream read also completes when it has delivered that length. So the
  shared instance dropped every client after its first 4 KB, closed its socket, and discarded
  everything addressed to it afterwards. A local client sending a file stalled once its first
  windows of parts had gone out, because the receiver's next requests never reached it. The
  loop also started another read on every partial delivery, so a busy client's outstanding
  reads grew without bound. reticulum-interop had no cell in which a client of a Swift daemon
  sends more than 4 KB. All released versions behave this way.
- Stopping the shared instance hangs up on its local clients. Closing a connection didn't
  cancel the read still waiting on it, and `DispatchIO` waits for pending operations before it
  closes, so each client's socket stayed open until the client itself hung up. 1.23.0 behaves
  the same way.
- Two programs attached to one Swift shared instance can open a link to each other, and an
  announce from one reaches the other. Python's `LocalServerInterface` gives each accepted
  connection a `LocalClientInterface` of its own (`LocalInterface.py:447-460`). This port put
  every connection behind the one `PosixTCPServer`, so a path between two local clients left
  through the interface the link request arrived on, and `handleLinkRequest` dropped the
  request as a loop. The announce fan-out to local clients also skipped the interface the
  announce came in on, which was every client's. `rncp` between two clients of a Swift `rnsd`
  timed out establishing its link. All released versions behave this way.
- A packet the shared instance routes to one local client reaches that client only. Before,
  `PosixTCPServer.send` wrote it to every connected client.
- The shared instance counts a local client's traffic on the client's connection and adds it
  to the shared instance's own counters, as `process_incoming` and `process_outgoing` do
  (`LocalInterface.py:204-243`). Sent bytes count the HDLC-framed length, as Python's do.
- The shared instance's own announces, path requests, and plain packets reach its local
  clients. Python's `LocalServerInterface` copies its `OUT = True` onto each connection it
  spawns (`LocalInterface.py:450`, `Reticulum.py:403`), so every loop in `Transport.outbound`
  that sends on all interfaces reaches them (`Transport.py:1449`). This port left the
  connections out of those loops. A program attached to a Swift shared instance never heard an
  announce for a destination registered on the shared instance itself, and couldn't answer the
  shared instance's path requests. All released versions behave this way.
- A transport shared instance searching for a destination it doesn't know asks its local
  clients too, as `Transport.py:3574-3583` does.
- Plain broadcasts pass between the local clients and the shared instance's other interfaces,
  as `Transport.py:1977-1991` relays them: from a local client to every other interface, and
  from anywhere else to every local client. Before, a plain broadcast stopped at the shared
  instance. Path requests and tunnel synthesis are control traffic, which this relay leaves to
  their own handlers (`Transport.py:359`, `:365`).
- For `PATH_REQUEST_GATE_TIMEOUT` after this node sends a path request, the ingress hold lets
  an announce for that destination through, as Python's `path_requests` table does
  (`Transport.py:1819`). `requestPath` records each request it sends, including those it
  forwards for peers (`Transport.py:3321`), and the jobs loop culls the entry
  (`Transport.py:981-1100`). Before, only a waiting discovery request exempted an announce,
  so during a burst the answer to this node's own request waited for a release.
- A path installed for a requested destination marks the destination used, as Python's
  `_used_destination_data` call does (`Transport.py:2462-2463`).
- The instance control socket binds a loopback port that another process holds on a LAN or
  IPv6 address. It was an `NWListener`, which refuses a port held on any local address, so a
  daemon given such a port had no control socket and every `rn*` utility reported it missing.
  `RPCServer` binds `127.0.0.1:port` with a BSD socket carrying `SO_REUSEADDR`, as Python's
  `multiprocessing.connection` listener does (`Reticulum.py:359`, `:366`, and CPython
  `multiprocessing/connection.py:638-651`). See `bugs/040`.
- The jobs loop drops closed links from `Transport.links`, as Python's does
  (`Transport.py:697-745`). A link closed without a teardown, such as one whose establishment
  timed out, stayed there for the life of the transport.
- A validated link-table entry leaves when either of its interfaces does
  (`Transport.py:880-881`).
- A path request for a destination on one of the shared instance's local clients gets an
  answer. The shared instance remembers the request and marks the destination used
  (`Transport.py:3438-3448`), and the client's path response goes out as an announce on every
  interface, at the client's hop count (`Transport.py:2375-2395`). Before, the shared instance
  passed the request to its clients and dropped the client's answer, so a peer asking a
  shared instance without transport for its client's destination got no answer.
- Answering a path request from the path table marks the destination used
  (`Transport.py:3521`), except on a shared-instance client.
- A path request arriving on a roaming-mode interface gets no answer when the path leads back
  over that interface (`Transport.py:3468-3469`).
- The shared instance relays a local client's announce once, as Python does
  (`Transport.py:2356-2360`). Before, the jobs loop sent it again 5 to 10.5 seconds later.
  All released versions behave this way.
- Relayed announces, path answers, and relayed data, link, and proof packets carry the hop
  count Python's `inbound` leaves on the packet: one more than the wire value, except on a
  local client's interface or the interface to a shared instance, where it stays the wire
  value (`Transport.py:1800`, `:1937-1940`). `inboundHops(of:on:)` decides it for the
  announce relay and its retransmission, the copy for local clients, the discovery-request
  replay, the known-path answer, and `relayHops`. Plain broadcasts still go out unchanged, as
  Python transmits their raw bytes (`Transport.py:1977-1991`).
  Before, everything relayed from a local client went one hop further than Python sends it,
  the copy of a mesh announce for local clients went one hop short, and the known-path answer
  for a local client's destination said 1 hop where Python says 0. All released versions
  behave this way.
- The announce table holds Python's hop count, and a heard rebroadcast compares against it as
  `Transport.py:2186-2200` does.
- With `local_hops_delta` on, a relayed announce, a discovery-request replay or a known-path
  answer leaving at hop count 0 takes the delta, as `Transport.outbound` applies it
  (`Transport.py:1594-1611`). A queued announce keeps its real count, as Python queues the
  unmangled packet (`Transport.py:1554`, `:1561`). Data from a local client to a mesh
  neighbour takes the delta too: `to_local_client` needs a path Python counts as 0 hops
  (`Transport.py:1968`), which a neighbour isn't.
- The jobs loop removes a path whose interface is no longer attached, as Python's does
  (`Transport.py:972-976`): an interface that was deregistered or detached, or one that no
  longer exists. Before, such a path stayed in the table until it expired, and one through a
  detached interface that was still alive kept routing through it. The loop leaves alone an
  entry still waiting for its interface after a restart, and the tunnel table's copy of a path,
  which Python restores when the tunnel's endpoint returns (`Transport.py:2820-2867`).
- An I2P peer this node dials stays registered while it redials, as Python's does
  (`I2PInterface.py:678-680`, `:712`), so its paths survive the cull. When it reconnects,
  the transport synthesizes its tunnel again (`I2PInterface.py:533`). Before, the transport
  removed the peer each time its tunnel dropped and registered it again on reconnect.
- A local destination answers a link request only when the request carries no transport ID or
  this node's, as `Transport.py:2541` checks. A shared-instance client's packet filter passes
  every packet (`Transport.py:1627`), and its transport identity is ephemeral
  (`Transport.py:332-335`). A shared instance relays a link request to a local client with its
  own transport ID still in place when the path has 0 hops remaining and `local_hops_delta` is
  0 (`Transport.py:2038-2054`), and Python's client drops it. Before, this port's client
  answered it. All released versions behave this way.
- The path table reports hop counts as Python's does: one more than the count the announce
  carried, except on a local client's interface or the interface to a shared instance
  (`Transport.py:1800`, `:1937-1940`). Python stores that count as `IDX_PT_HOPS`
  (`Transport.py:2333`). `hopsTo(_:)` and `getPathTable(maxHops:)` report it through
  `pythonHops(of:)`, and so do the `path_table` RPC, `rnpath -t` and its `-m` filter, the remote
  `/path` handler, and a discovered interface's `hops` (`Discovery.py:373`). A mesh neighbour
  showed as 0 hops where Python shows 1, every path learned over a mesh interface showed one hop
  short, and `-m` filtered on that count. `PathEntry.hops` still holds the wire count. All
  released versions behave this way.
- `Link`'s expected hops and establishment timeout (`Link.py:281-283`), a packet receipt's
  default timeout (`Packet.py:433`), and the count `rnprobe` prints (`rnprobe.py:151`) use
  Python's count, so a link or a receipt over a mesh interface waits one hop's allowance longer,
  as Python's does.
- The `destination_table` and `tunnels` files hold Python's count in field 3
  (`Transport.py:3838`), and a restored entry reads it back as Python's count.
- A link-request proof's hop count is the one `inbound` leaves on it, as `link.expected_hops`
  holds it (`Link.py:281`, `Transport.py:2700-2707`), and re-balancing stores it as Python's count.
- A tunnel whose endpoint reappears restores its paths, as `Transport.handle_tunnel` does
  (`Transport.py:2829-2874`). Before, the port re-attached the tunnel and left its paths unused.
  An unexpired tunnel path enters the path table on the new interface when the table has no path
  to its destination. Over an existing path, it enters when it has no more hops or the existing
  path has expired, and its announce is no older. A path that doesn't enter leaves the tunnel.
  Hop counts compare as Python's `IDX_PT_HOPS`, and a restored path keeps Python's count on the
  new interface through `wireHops(fromPythonHops:on:)`.
- A tunnel records an announce's path only when the announce enters the path table, and records
  its random blobs and announce hash with it (`Transport.py:2465-2475`). Before, a rejected
  announce replaced the tunnel's path, and the recorded path had no announce hash, so
  `storage/tunnels` dropped it.
- Routing branches on Python's hop count through `pythonHops(of:)`, as it does on
  `IDX_PT_HOPS`. A sent packet takes a transport header above 1 hop, or at 1 hop behind a
  shared instance (`Transport.py:1396`, `:1416`). A relayed data packet or link request is
  re-addressed above 1 remaining hop and loses its transport header at 1. At 0, a local
  client, it keeps the header it arrived with unless `local_hops_delta` is on
  (`Transport.py:2024-2054`). `for_local_client` is a path of 0 hops (`:1968`), and the
  announce ladder compares the announce's count after `inbound` with the path's (`:2236`). Mesh
  paths branched the same way on wire counts. A path through a local client didn't: a shared
  instance stripped the header of a packet it relayed to a local client, and sent a transport
  header toward a local client's path learned at 1 hop. An announce against a path of the
  other locality took the wrong branch of the ladder: a mesh announce at wire 0 against a local
  client's path is 1 hop against 0. All released versions behave this way.
- A transport relay re-balances its path from a link-request proof that arrives over another
  hop count than the path predicted, as `Transport.py:2614-2634` does under
  `ALLOW_LINK_PATH_REBALANCE`. The proof's signature must verify against the responder's
  identity, and a route whose proof already validated keeps its count. The link-table entry
  holds Python's remaining hops as `LinkRoute.remainingHops`, and both it and the path take
  the proof's count. Before, only the initiator re-balanced, so a relay kept a stale count
  until the destination announced again. All released versions behave this way.
- A relay forwards a link-request proof only over the remaining hops (`Transport.py:2641`,
  `:2672`), and link traffic only over the count its direction expects: the remaining hops from
  the responder's side, the request's hop count from the initiator's, and either when one
  interface serves both sides (`Transport.py:2133-2150`). A proof over another count, or of
  the wrong length, drops without a protocol violation (`:2644`). Before, the relay carried
  every proof whose signature verified, and all link traffic, at any hop count. All released
  versions behave this way.
- A link responder reads the request's and the RTT packet's hop counts as Python's `inbound`
  leaves them (`Link.py:204`, `:525`). Before, it counted one hop fewer: its expected hops for
  an adjacent initiator were 0, and a relayed request's establishment timeout was one hop's
  allowance short. All released versions behave this way.
- A node relays a data packet or a link request along its path table only when the packet is
  in transport to it, as Python's transport block does (`Transport.py:2018-2019`). The packet's
  `transport_id` must be this node's, which the node stamps itself on a packet for a local
  client, whose path is 0 hops (`:1968`, `:2006-2007`). `Transport.relays(_:from:along:)`
  makes that decision for both. Before, a transport node relayed a HEADER_1 packet for any
  destination it had a path to, and a shared instance relayed one from a local client. On a
  shared medium, a transport node copied a packet between two neighbours onto another
  interface, and recorded a link-table entry for a link request between them. A local client
  with no path reached the mesh through a Swift shared instance. Python's drops that packet,
  because a client with a path sends it in transport (`Transport.py:1396`, `:1416`). A
  cache request is still answered before the check (`:2012-2013`), and link-table traffic
  doesn't take it (`:2121-2160`). All released versions behave this way.
- A relay adds a link packet's hash to the packet hashlist once the packet's hop count matches
  its direction (`Transport.py:2152-2156`), so the filter drops a repeat. An initiator adds a
  link-request proof's hash once its count matches the pending link's (`:2713-2717`). A packet
  out of turn and a relayed proof stay out of the list (`:1953`, `:1958`). Before, a relay
  carried every repeat of a link packet. All released versions behave this way.
- A program attached to a shared instance as a local client, such as `rnpath`, `rnstatus` or
  `rnprobe`, no longer reads or writes the shared instance's state (`bugs/063`).
  `InstanceConnection.attach` started the stack before it knew the role, so a client restored
  the path, tunnel and hashlist tables from the shared storage, and wrote them back with
  `known_destinations` and `blackhole/local` when it stopped. A path the shared instance had
  dropped came back from the file, and `rnpath -w` reported it at once, on interface `None`.
  The attach now binds the shared-instance port first, as Python decides the role before
  `Transport.start` (`Reticulum.py:754`, `:353`). Each load and save carries Python's guard:
  the path table (`Transport.py:404-408`, `:3789`), the tunnels (`:462`, `:3880`), the
  hashlist (`:340`, `:3746-3747`), known destinations (`Identity.py:179`, `:616`), learned
  ratchets (`:420`), the announce cache (`Transport.py:2457`) and the blackhole list, which a
  client changes through the shared instance (`Reticulum.py:2017-2021`). A client removes no
  ratchet file (`Reticulum.py:352`) and runs neither interface discovery nor the blackhole
  updater (`:371-374`). 1.23.0 behaves the same way.
- `rnstatus` or `rnpath` run while no shared instance is up no longer empties
  `destination_table`. The attach started the stack, which holds restored paths until their
  interfaces register (`bugs/041`), then stopped it and wrote the table without them. It now
  gives up before it starts the stack, as Python does (`Reticulum.py:410-413`, `:452-453`).

### Deliberate differences from Python

- A duplicate that queued behind its first copy drops when the worker reaches it. Python
  checks the hashlist before queueing and records the hash after, so it handles both copies.
- Path-request admission takes only a data packet for the plain path-request destination.
  Python admits any packet other than an announce for that hash (`Transport.py:1827`). A
  packet that nothing answers then spends a tag and holds its target's in-flight gate until
  `PATH_REQUEST_GATE_TIMEOUT`, so real requests for that target batch behind it.
- The data-queue high-water mark that throttles `BackboneInterface`'s server-side dataplane
  (`Transport.py:59-60`) isn't ported, because this port's Backbone is client-only.
- The ingress hold counts this node's own destinations as known, as this port did before.
  Python checks only the path table (`Transport.py:1812`), so a transport node's echo of a
  node's own announce can start a burst and take a release interval, although `_inbound`
  then ignores it (`Transport.py:2175-2176`). reticulum-interop's `test_announce_threeway`
  failed 2 of 5 runs that way: the Swift listener's echo started the burst, and the Python
  announcer's announce came out a release interval later, after the listener's timeout.
- A shared-instance client doesn't send Python's `destination_data` `used` RPC when a path it
  requested arrives (`Reticulum.py:1436-1441`). Its own table stays unmarked, as in Python.
- A rediscovery request asks every interface when the path has gone or a local client sent the
  link request. Python reuses whichever interface an earlier one-hop case in the same jobs
  pass blocked, because `blocked_if` carries over between link-table entries
  (`Transport.py:688`, `:918`, `:940`).
- The jobs loop checks links every 5 seconds. Python checks them every second
  (`Transport.py:250`), so a closed link's rediscovery can start up to 4 seconds later here.
- A local client's answer to a waiting path request goes out as it arrives. Python queues it
  for the next jobs pass (`Transport.py:2384-2395`).

## [1.23.0] - interface management, and parity moves to 1.5.5

A running instance attaches, detaches and reloads a configured interface on request, over RPC
and through `rnstatus --attach`, `--detach` and `--reload`. Discovery announces name the
implementation and version that sent them, and auto-connect follows the RNS 1.5.5 rules. That
covers every Python file RNS 1.5.5 changes, so `rnsProtocolVersion` moves to 1.5.5.

### Reference parity moves to RNS 1.5.5

`Reticulum.rnsProtocolVersion` reads `1.5.5`, up from `1.5.4`.

RNS 1.5.5 adds interface management to `Reticulum.py`, version fields and new auto-connect rules
to discovery, `--show-stale` and `--show-unknown` to `rnstatus`, and Micron downloads of Markdown
files to `rngit`. It also changes how the serial interfaces treat a port that won't open, what
an RNode does as it's detached, what a spawned interface inherits, and when a link request's
response timeout starts. The sections below list each change with its Python source lines.

reticulum-interop runs Python 1.5.5 against this port. On this tree `make test-utilities` passed
141 tests with 1 expected failure. `make test-rngit` passed 8 of 9, and the cell that failed runs
only Python and Go and passed 5 of 5 on its own.

This release closes the first-run gap that 1.22.0 recorded. A tool that finds no configuration file
writes the file Python writes and logs Python's two notices, and reticulum-interop compares the
output, the file and the directory tree with Python's.

### Fixed

- `RequestReceipt.responseRejected()` fails a receipt that's `SENT` as well as `DELIVERED`, as RNS
  1.5.5 does (`Link.py:1407-1408`). A request sent as one packet stays `SENT` until its response
  arrives, so an oversized response to it waited for the request timeout. Before this, no
  rejection fired at all: nothing moved a receipt to `DELIVERED`.
- A request sent as a resource becomes `DELIVERED` when the resource completes, and its response
  timeout starts then (`Link.py:1366-1379`). The timeout ran from the moment the request was
  made, so an upload that took longer than the timeout failed while still in progress.
- A spawned interface inherits its parent's `recursivePrs`, `announcesFromInternal`,
  `announcesToInternal`, `gravity` and `bootstrapOnly`, as RNS 1.5.5 copies the first three and
  `announce_cap` onto each spawned client (`TCPInterface.py:639-642`,
  `BackboneInterface.py:741-744`, `AutoInterface.py:589-592`). Nineteen conformers declared their
  own stored copies of these properties, which shadowed the ones `InterfaceState` holds, so
  `inherit(from:)` copied the defaults. This release removes the stored copies, and
  `InterfaceStateBackingTests` checks every conformer.
- `RNodeInterface.stop()` and `RNodeMultiInterface.stop()` turn the radio off and send the
  host-left command before closing the port, as Python's `detach` does
  (`RNodeInterface.py:1190-1209`, `RNodeMultiInterface.py:911-919`). A device detected on an
  ESP32 or NRF52 platform also has its external framebuffer turned off first. Both methods'
  documentation said they turned the radio off, but neither wrote anything. A detached or
  shut-down radio therefore stayed on. A write that fails is logged and the port still
  closes. Python's multi-radio `detach` leaves the port open on a failed write.
- A tool run where there's no config file prints Python's two notices around writing the
  default config, and writes the file Python writes, which is ConfigObj's serialisation of
  `__default_rns_config__` (`Reticulum.py:341-345`, `1355-1360`). The client tools wrote the
  template literal without a word, which ConfigObj lays out with indented sections.
  `RNSConfigTemplates.defaultConfigFile` holds the written form.
- `rnstatus`, `rnpath`, `rnprobe`, `rncp` and `rnid` log to stdout in Python's `RNS.log`
  format, as `rnsd` and `rnx` already did, and create the directories Python creates in the
  config directory. They logged in this port's `[NOTICE]` format. `rnstatus` brings its stack
  up at its own level, 3 plus `-v`, as Python's does, and no longer at error level.

### Added

- `DiscoveredInterfaceInfo.implName` and `version` hold the announcing implementation and version
  from `TRANSPORT_IMPL` and `TRANSPORT_VERS`, as RNS 1.5.5 reads them (`Discovery.py:348-349`).
  They persist under Python's `impl_name` and `version` keys, `nil` when absent, which Python's
  `rnstatus -d` reads from the discovery storage directly. Without them it hides the entry
  unless run with `--show-unknown`.
- The `autoconnect_unverified_implementations` option, and
  `Reticulum.shouldAutoconnectUnverifiedImplementations()` (RNS 1.5.5, `Reticulum.py:632-634`).
- Interface management, as RNS 1.5.5 adds it (`Reticulum.py:771-841`):
  - `Reticulum.attachInterface(named:)` builds the named entry from the config file as it
    stands, even when disabled.
  - `detachInterface(named:)` stops the interface and the interfaces it spawned and removes
    them. It refuses I2P and the shared-instance interfaces.
  - `reloadInterface(named:)` detaches the interface and attaches it again.

  Each returns Python's tri-state: `true`, `false` when refused, or `nil` when there's no such
  interface. The shared instance serves them as `{"manage": …, "name": …}` RPC calls
  (`Reticulum.py:1394-1398`), and `RPCClient` has a method for each. The
  `enable_interface_management` option, on by default, refuses all three to callers, and
  `rnsd --exampleconfig` documents it.
- `Transport.detach(interface:)` stops and removes an interface along with the interfaces it
  spawned. Discovery tears down an auto-connected interface through it, as Python's
  `teardown_interface` goes through `_detach_interface` (`Discovery.py:721-726`).
- `rnstatus --attach`, `--detach` and `--reload` take an interface name and print Python's
  result line, exiting `0` on success and `1` otherwise (`rnstatus.py:179-207`). Connected to a
  shared instance, they go over RPC. Monitor mode ignores them, as Python's does. An RPC call
  that throws prints `Unknown error while attaching interface …` and exits `1`, where Python
  prints a traceback.
- `rnstatus --show-stale` and `--show-unknown`, and `RNStatusRenderer.Options.showStale` and
  `showUnknown`.
- `InterfaceDiscovery` logs each discovered interface at debug level with the announcing
  implementation, `Discovered BackboneInterface (RNS 1.5.5) 2 hops away with stamp value 21: …`
  (`Discovery.py:594-600`).
- rngit's blob page offers an `as micron` link beside `Download` for a Markdown file, and the
  download page answers `fmt=mu` with the file converted to Micron, named for its stem with a
  `.mu` extension (RNS 1.5.5, `pages.py:779-783`, `1873-1962`). Links in the converted file
  point at the blob pages of the file's own directory. A format for any other file, or any
  format but `mu`, is answered with nothing. The download counts before the conversion runs,
  so a conversion that fails still counts, as Python's does.
  `RNGitPage.convertableExtensions` lists the files offered.

### Changed

- A discovered interface keeps an IFAC network name or passphrase only when it's a non-empty
  string (`Discovery.py:378-379`), and the listing drops the string `"None"` that nodes with an
  unset value published (`Discovery.py:540-547`).
- A discovered I2P interface's config entry names the peer with its `.b32.i2p` suffix
  (`Discovery.py:408`).
- Auto-connect follows the RNS 1.5.5 rules (`Discovery.py:483-490`, `772-876`):
  - It dials only a discovered `BackboneInterface`. `TCPServerInterface` left
    `AUTOCONNECT_TYPES`.
  - The announce must name the `RNS` implementation at 1.5.2 or later, unless
    the operator sets `autoconnect_unverified_implementations`. This port announces itself as `RNSwift`,
    so a Python or Swift node on the defaults doesn't auto-connect to a Swift-published
    endpoint.
  - A name already in use gets the lowest free ` (n)` suffix from 2.
  - On Darwin it dials the endpoint as a `TCPClientInterface`, as Python does wherever Backbone
    isn't supported. It dialled a `BackboneInterface`.
  - The existence check and the dial run under one lock, and an IFAC value of `"None"` counts
    as unset.
  - The monitor job drops an interface that's no longer attached instead of counting it as a
    connected peer, and teardown leaves such an interface alone.
- `Reticulum.reloadInterface(named:)` returns `Bool?` and rebuilds the interface from the
  config file. It stopped and restarted the running interface, and returned `false` for an
  unknown name. Source-breaking for a caller that stores the result as `Bool`.
- An attach that fails to build its interface logs and returns `false`, where Python panics
  (`Reticulum.py:1212-1216`). On this path a panic would let any RPC caller stop the daemon.
- A config value of `None` for `networkname`, `network_name`, `passphrase` or `pass_phrase` is
  ignored with a warning (RNS 1.5.5, `Reticulum.py:889-902`). It set an IFAC network name or
  passphrase of `None`.
- A discoverable interface with `publish_ifac` set and neither an IFAC network name nor a
  passphrase logs a warning and turns IFAC publishing off (`Reticulum.py:1095-1098`).
- The discovery announce leaves out `IFAC_NETNAME` or `IFAC_NETKEY` when that value is unset or
  empty (`Discovery.py:236-238`). It wrote a nil in its place, which changes the packed info and
  so the stamp a receiver checks.
- `rnstatus -d` and `-D` follow RNS 1.5.5 (`rnstatus.py:240-359`):
  - They hide stale entries unless run with `--show-stale`, and entries naming no implementation
    unless run with `--show-unknown`.
  - The table gains a Running column, clipped to 15 characters and `…` past 16, and its rule is
    110 wide.
  - The details gain a `Stack` line after `Type`.
  - The details separator is 47 `=` wide, as it has been since RNS 1.5.0. It was 32. Python
    prints it when the entry's index in the name-filtered list is above zero, so a hidden entry
    still counts, and the port does the same.
  - `--help` lists the new options.
- `rnstatus -d -j` prints `impl_name` and `version` after `type` and `operator_lxmf_address`
  after `discovery_hash`, as Python's does (`Discovery.py:363-463`). It left both
  implementation keys and the operator address out. An entry RNS 1.5.4 or earlier persisted
  has no implementation keys, and Python prints none. This port prints both as `null`.
- A discovery file holds its keys in Python's order, with `channel` before `modulation`, and a
  whole-number frequency or bandwidth as an integer. Python's `rnstatus -D`, reading a file this
  port wrote, printed `867,200,000.0 Hz`. The file and `-d -j` now share one encoder.
- rngit's work page shows a count after each scope filter, and the scope headings no longer
  carry one (RNS 1.5.5, `pages.py:1505-1541`, `1575-1579`). A count includes every numbered document the
  reader may read that has a `root` file, so a document whose root fails to load counts but
  isn't listed, as in Python.
- rngit's blob page reads a file's extension as `os.path.splitext` does, so a path ending in
  `/` has none and shows as raw text. It used `NSString.pathExtension`, which read `README.md/`
  as Markdown.
- `SerialInterface`, `KISSInterface` and `AX25KISSInterface` log a port that won't open at
  `start()` and redial it every `reconnectWait` seconds instead of throwing, as RNS 1.5.5
  does (`SerialInterface.py:108-120`, `KISSInterface.py:142-154`,
  `AX25KISSInterface.py:154-166`). `stop()` ends the redial loop. An interface built from the
  config file stayed offline until restart, because the config path ignores a `start()` that
  throws.

### Deprecated

- `Reticulum.haltInterface(_:)` and `resumeInterface(_:)` do nothing and mirror methods RNS
  1.5.5 removed. Use `detachInterface(named:)` and `attachInterface(named:)`.
  `Transport.halt(interfaceName:)` and `resume(interfaceName:)` stay as this port's own API.

## [1.22.1] - six fixes from the RNS spec scenarios

reticulum-interop's RNS spec scenarios, with Python 1.5.4 as the oracle, found six places where
this port departed from the reference. A `SINGLE` packet now encrypts to the recalled ratchet,
proofs follow the destination's proof strategy and only follow decryption, `link_mtu_discovery`
off signals the base MTU, `RawChannelWriter` sends one chunk per `write` as Python's does, and a
resource sender answers a hashmap request that carries no part hashes.

### Fixed

- `Destination.encrypt` encrypts a `SINGLE` packet to the ratchet the transport recalls for the
  destination, and records its ID in `latestRatchetID` (`Destination.py:606-610`). It used the
  identity key, so a destination that enforces ratchets dropped every packet this port sent it.
- A destination proves an inbound packet only once it decrypts (`Destination.py:419-429`,
  `Transport.py:2599-2600`). It proved every `DATA` packet under `PROVE_ALL`, so a sender saw
  delivery of a packet the receiver had dropped.
- A link proves an inbound `DATA` packet as its destination's proof strategy says
  (`Link.py:961-967`). Under `PROVE_ALL` and `PROVE_APP` it proved none.
- `Link.initiate` signals `Reticulum.MTU` when `link_mtu_discovery` is off (`Link.py:305-309`). It
  signalled the next hop's hardware MTU whatever the setting.
- `RawChannelWriter.write` sends one message and returns how many bytes it carried, or `0` when
  the channel window is full, and compresses the chunk as `Buffer.py:232-267` does. It sent every
  chunk in a loop and threw on a full window after sending some of them, so a caller that
  retried sent those bytes twice. `close()` waits for room in the window before it ends the
  stream, where it dropped the end-of-stream message on a full window. `write` is no longer
  `@discardableResult`: a caller loops until it has written every byte, as `io.BufferedWriter`
  does over `RawChannelWriter` in Python.
- `RawChannelReader.read(_:)` returns what the buffer holds when it holds fewer bytes than asked,
  and `readinto(_:)` returns `nil` when the buffer is empty before the end of the stream and `0` at
  its end, as `RawChannelReader._read` and `readinto` do.
- A resource sender answers a request for the next hashmap segment that carries no part hashes
  (`Link.py:1081-1088`, `Resource.request`). It dropped the request, so a receiver that held
  every part of a segment before asking for the next one stalled, and the transfer failed.

## [1.22.0] - rngit serves its pages, and parity moves to 1.5.4

`rngit` serves its Nomad Network pages: the stats, releases, work, and file pages join the ones
1.21.0 rendered, and the node answers them on `nomadnetwork.node`. That completes what RNS 1.5.3
added, so `rnsProtocolVersion` moves to 1.5.4. `rngit` and `git-remote-rns` also reach the
network now; in 1.21.0 neither brought up an interface.

### Reference parity moves to RNS 1.5.4

`Reticulum.rnsProtocolVersion` reads `1.5.4`, up from `1.5.2`.

RNS 1.5.3 brought the `rngit` page layer, which this port now serves in full on
`nomadnetwork.node`, and an `HDLC.frame()` for the Backbone and Local client interfaces, which
this port already had. RNS 1.5.4 changes only `RNodeInterface.py`: a BLE detect timeout now
forces the link down so the next attempt connects afresh (`RNodeInterface.py:446-450`). This
port already closes the transport and redials after every failed bring-up.

reticulum-interop runs Python 1.5.4 against this port. `make test-utilities` drives each
implementation's `rn*` utilities against the other's daemon, and `make test-rngit` serves one
repository from a Python and a Swift `rngit` node, compares every page each browser reads, and
clones the repository through each `git-remote-rns`. On this tree the first passed 140 tests
with 1 expected failure, and the second passed all 9.

One gap is known. A utility that finds no configuration file uses the default one in memory,
where Python writes the default to disk and logs that it did. `rnsd`, `rnpkg`, `rnir` and
`rngit` write it; `rnstatus`, `rnpath`, `rnprobe`, `rncp`, `rnid`, `rnx` and `git-remote-rns`
do not.

### rngit and git-remote-rns reach the network

`rngit` and `git-remote-rns` built their stack with `Reticulum.fromConfigDir`, which brings up
no interfaces and joins no shared instance. A node announced to no one, and every clone, fetch,
push, and `rngit` client task failed with `Could not resolve path`. Both programs now build the
stack with `InstanceConnection.attach(configDirectory:)`, which joins the shared instance where
one is running and otherwise brings up the interfaces the configuration names, as
`RNS.Reticulum(configdir=...)` does (`server.py:67`, `client.py:152`).

`Reticulum.fromConfigDir` is deprecated. Its documentation said it follows
`RNS.Reticulum(configdir=...)`, and those two programs were its only callers.

`FileLogSink.install()` now keeps the sink for as long as it stays installed. The installed
handler held the sink weakly, so `git-remote-rns`, which kept no other reference, logged
nothing at all. `rnsd` and `rngit` no longer hold a reference of their own for that reason.

### The rngit page node

`rngit` now serves its pages over Nomad Network. `RNGitPageNode` is the port of
`NomadNetworkNode` (`pages.py:51`). It brings up a `nomadnetwork.node` destination under the
node's identity and answers the 17 paths the reference registers, in the same order. It sends
`/media` without compression, announces the node's name as UTF-8, and holds a link from the
moment it opens. Every 60 seconds it lets go of any link that is no longer active, and a closed
link's temporary directories go with it. `RNGitRuntime` brings the pages up after the
repositories destination, as `server.py:2065` does, and only where `serve_nomadnet` is on.

The `[pages]` section sets `unicode_icons` and `media_conversion`, which the node reads once
when it starts serving the pages. A value that names no boolean stops the pages and leaves the
repositories served. A request's fields are read as `pages.py` reads them: `page` as `int` reads
it and never below zero, a flag as true where its value is not empty, and text as the default
where it is not a string. The tests check 20 settings, 22 page numbers, and 17 flags against
Python RNS 1.5.4.

`RNGitPageHandler.useNerdFonts` chooses a node's icons, and every page asks the handler for
them. `RNGitPage.icon(_:usingNerdFonts:)` no longer has a default for its second argument, so a
page cannot draw its icons without asking the handler.

A page number far past the last page no longer stops the node. Once the pages are served, a
reader chooses `var_page`. The tree and commits pages multiplied it by the page size, and an
`Int` overflow traps. The arithmetic now saturates. For such a page, the tree page shows an
empty listing and the commits page says `Error reading commit history.`, as Python does.

`String.pythonIntegerClamped` reads `int` of a string and holds the answer to the range of
`Int`, where Python's integer has no bounds. `String.pythonInteger` now reads
`-9223372036854775808` as `Int.min` instead of `nil`, because the digits accumulate toward the
sign they carry.

### The rngit stats, releases, and release pages

`RNGitPageHandler` renders three more pages from `pages.py`: `serve_stats_page`,
`serve_releases_page` and `serve_release_page`. `RNGitStatistics.repositoryStats` totals a
repository's counters over a window of days as `repository_stats` does (`server.py:4644`),
and scores and grades its activity the same way. Each day falls where the node's time zone
puts it, and the days its level is spread over run from the first view, fetch or push, even
one older than the window. The tests check every page and figure against output recorded from
Python RNS 1.5.4.

The releases page answers nothing when a published release has no notes, and the release page
answers nothing when `latest` resolves to a tag that is not a string, since the reference raises
in both cases. Both methods return `Data?` for that reason. A release tag is joined to the
releases directory as `os.path.join` joins it.

### The rngit work pages

`RNGitPageHandler` renders a repository's work documents as `serve_work_page` lists them and
as `serve_work_doc_page` shows one, with its signature checked against the key it carries and
the updates posted to it. The tests check every page against output recorded from Python
RNS 1.5.4.

A document's own `allowed` file is now read in one place,
`RNGitAccessControl.allowsDocument(_:group:repository:number:permission:)`, which the pages
and the work handler both ask.

Three things the reference does are kept as it does them:

- A document kept in a directory named with leading zeroes is listed, but its page is not
  found, because the page looks under the number the listing links to.
- An update is shown as Markdown whatever format it was posted in. The reference reads the
  format from beside the update's content, and the node writes it into the update's `meta`.
- Both methods return `Data?`, and answer nothing where the reference raises: on a document
  with no `meta`, on a time that is not a number, and on a title it cannot cut short.

### The rngit page file handlers

`RNGitPageHandler` answers the four file requests the pages link to, as `pages.py` does:
`serveArtifact` sends a published release's artifact, `serveDownload` a repository file at a
ref, `serveWorkDocumentDownload` a work document's text named for its title, and `serveMedia` an
image a page shows. Where `mediaConversion` is on and the link is still open, `serveMedia`
converts an image to WebP through `mediaEncoder`, and sends the original where the conversion
fails. The tests check 71 requests against answers recorded from Python RNS 1.5.4.

The reference hands the transfer the pipe `git show` writes to. This port writes that output to
a directory held for the link and sends the file, and
`RNGitTemporaryDirectories.release(_:of:)` lets go of one such directory.

`RNGitPageMicron.unquotePlus` now reads a field as `urllib.parse.unquote_plus` does. It used to
leave the whole field undecoded when one escape was not two hexadecimal digits or did not decode
as UTF-8, so `a%20b%` read as `a%20b%` where Python reads `a b%`. It now replaces bytes that do
not decode and keeps a stray `%` as it is. The tree, blob, and commits pages and the artifact,
download, and media handlers all read their path or name through it, at the six places the
reference calls `unquote_plus`. `String.pythonBasename` and `String.pythonSplitExtension` take a path apart as
`os.path` does. Unlike `NSString.pathExtension`, they give `logo.png/` no extension.

Four things the reference does are kept as it does them:

- `serveWorkDocumentDownload` reads a `proposed` scope as `active`, so it finds no proposed
  document by name.
- A document number is written back as Python writes it, so `01` finds document 1.
- Where a work document's text is bytes, the download is counted and nothing is sent.
- `serveMedia` answers `false` to a request it cannot serve, and counts nothing.

## [1.21.0] - Git repositories over Reticulum

The `rngit` utility RNS 1.5.3 added: the client, the repository node and its request handlers,
`git-remote-rns`, and `rngcs`. The node does not serve its NomadNet pages yet. The front,
group, repository, refs, tree, blob, commits, and commit pages render, but the stats, releases,
work and file pages and the `nomadnetwork.node` destination that serves them are unported, so
`rnsProtocolVersion` stays at 1.5.2.

### Seven more rngit pages

`RNGitPageHandler` renders seven more pages from `pages.py`: `serve_group_page`,
`serve_repo_page`, `serve_refs_page`, `serve_tree_page`, `serve_blob_page`,
`serve_commits_page` and `serve_commit_page`. Each keeps the reference's order of validation,
lookup, blocked-identity check and view count, which differs from page to page: the group page
checks a blocked reader before counting the view, and the front page after. The repository
page's readme renders through `SyntaxHighlighter`. Its "forked from" indent clamps at zero,
where Python's string repetition accepts a negative count.

### Unpadding reads only the length byte, as Python does

`PKCS7.unpad` refused any pad byte other than the length, and any input that was empty, not a
whole number of blocks, or ended in a zero. Python's `PKCS7.unpad` reads only the last byte `n`,
raises only when `n` is larger than the block size, and drops `n` bytes. microReticulum 0.5.0
pads a token's plaintext with zeros followed by the length byte (ANSI X.923). Python accepts that
padding. Swift refused it after the HMAC had already verified, so every encrypted packet, link
RTT, request and resource a microReticulum node sent to a Swift node was dropped.

`unpad` now follows Python: it reads the last byte, throws when it exceeds the block size, and
returns the data with that many bytes removed, so a length of zero leaves the data as it was. It
still throws on empty input and on a length longer than the data, where Python raises
`IndexError` or slices from the end. `Token.decrypt` never passes either, because it only unpads
authenticated, block-aligned AES-CBC output. Because the HMAC check comes first, accepting
more padding gives no padding oracle. The tests pin values captured from the Python reference,
including a token that Python built with X.923 padding and decrypted.

### A test that needs a free port proves the port is free

`LocalInterfaceReadinessTests` picked a throwaway port at random out of a fixed range and
asserted that connecting to it fails. Nothing checked the pick, so a collision with any
listener on the machine made the connect succeed and the test report `XCTAssertThrowsError
failed: did not throw an error`.
Six consecutive full-suite runs on one tree scored 0, 5, 0, 2, 0, 0 failures, and both
failing runs were that test.

`freeLoopbackPort()` asks the kernel for a port instead. It binds to port 0, reads back what
the kernel assigned, and then proves that port: a candidate comes back only once a connect to
it draws a reset. A port something listens on is rejected, and so is one a socket holds without
listening, because macOS drops the segment there and a connect hangs until its own timeout. Running
out of candidates skips the test. The fixture is shared, so the
other suites that take a throwaway port can move onto it.

### Writing a page into its template

`RNGitPageTemplates` carries the fifteen templates a node ships and the base every page is
written into. A template of the same name in the node's template directory replaces
a shipped one, and an executable one is run and its output used. Trailing whitespace is
dropped either way, and a directory is not a template. A name the node neither ships nor finds a
file for leaves the page unchanged, and a page with no template name is written straight into
the base.

The base carries the node's name, the version, the navigation and the page, and says how long the
page took to make, if known. The time is written as a fraction (`12.0s`, not `12s`),
because Python's `prettytime` prints whichever its argument's type calls for and the time
a page took is always a float.

### Counting thanks

`RNGitPageThanks` counts the thanks a repository or a release has received, in
`<repository>.thanks` and `<release>/THANKS` as msgpack. The last 256 additions are held, keyed
by the reader and the path together, so thanking the same thing twice is counted once. One
addition past that forgets the first.

Thanking something that has never been thanked answers zero and writes one. The count reaches
the reader on the next read. A file that does not read as msgpack, or reads as msgpack carrying
no count, answers zero without writing.

### Charts

Three renderers. A half-block chart draws two rows to the character, each bar shaded along a
gradient from a dark end to the color it is given, the dark end being 42% of that color where
the caller names none, and the gradient run 1.3 times its height so a bar reaches full color
before its top. A full-block chart draws one row to the character and picks one of four shades by
how far up the bar the row stands. A combined chart stacks pushes, fetches, views, and downloads
in that order, each point's four counts taking the fraction of the character they are worth.

Nothing to draw is drawn as `No data available`. Labels are cut to twelve characters, the first
padded left and the last padded right, and the axis is two characters wider than the points it
carries.

The single-half branches of the combined chart are unreachable: the four category ranges tile
the character with no gap between them, so a half that resolves to nothing is a half whose
character is empty. Measured over 20,000 random stacks against the reference's own resolver:
147,383 characters with both halves resolved, none with one.

### Page access

`RNGitPageAccess` resolves a reader who has not identified against a standing identity recovered
from a key of nothing but zeroes, which no grant names, so a reader can ask for a page without
identifying. A group lists only the repositories the reader may read, and a group with none of
those isn't listed.

Behavior is pinned by 67 tests recorded from Python RNS 1.5.4. An 85-mutant sweep leaves three
survivors, each of which is the same program: both single-half branches of the combined chart, as
measured above; refusing a template that is a directory, because a directory is executable and
running one answers nothing either way; and substituting a group for one the node does not hold,
because the grant resolver refuses a group name it does not hold before reading anything from it.

### Repository data for a page

`RNGitRepositoryReader` runs `git` and answers what a page needs from it: what the repository
says it is, its branches and tags with the subject and any tag message each points at, the object
a ref names, what a directory holds, what is known about a file, what that file holds, the
readme under whichever of eleven names it carries one, how many commits a ref has behind it, a
page of those commits, everything a commit page prints, and what a commit's signature says.

The envelope's namespace isn't checked, so a signature made for something other than `git` still
reaches a verdict. The eight verdicts and their wording match the reference.

`RNGitCommandRunner` gained a second call that answers bytes rather than text, because a file is
binary when its first 8 KiB carry a zero byte, and a run that could not start and a run whose
output is not text are not the same answer.

A repository's description is read from its configuration, and from the file beside the
repository rather than inside it where the configuration carries none.

`get_blob_stream` and `get_webp_stream` are not included: both hand back an open handle whose
lifetime belongs to the link that asked, which the page server owns.

### Page building blocks

The micron a page is built from: headings, bold, italics, underlines,
foreground color, dividers, alignment, escaping, and the three link forms (one bold, one drawn as
body text, and one naming another node). A link's fields are carried in the order they are given
and written the way a query string writes them, a space as `+` and everything else outside
letters, digits and `_.-~` as `%XX`, because a link is compared by the text it reads as.

The paths of the seventeen things a node serves, the limits it serves them under (256 KiB before a
file is offered as a download rather than rendered, 1,000 directory entries and 100 commits to a
page, 8 seconds for one `git` call, 100 columns wide, a tab drawn as three spaces), the colours a
page and a chart draw with, and the ten icons in both the Nerd Font and the plain Unicode
tables.

Sizes, absolute and relative timestamps, tab expansion, and the colouring of a diff and of a
commit message.

### Converting an image for a reader

`RNGitMediaEncoder` converts an image to WebP through whichever of `magick`, `convert`, `gm`,
`ffmpeg` and `avconv` stands on the search path, in that order. `RNGIT_MEDIA_BACKEND` names one
and makes it the only one tried. Otherwise the backend that last converted something is tried
before the rest. A quality outside one to a hundred is brought inside it, a size below one pixel
is not asked for, and each family takes its options at the one place the rest of its words still
read the same way afterwards.

A conversion is given 8 seconds. What is left at the output path is a WebP file or nothing: a run
that timed out, failed, could not start, or wrote something whose header does not read as WebP
has its output taken away. The header is read from all three chunk kinds, each of which carries
the size in a different place and to a different width.

A machine carrying none of the five backends is told so once rather than on every conversion.

No WebP encoding backend stands on the machine this was recorded on: the only one of the five on
the search path is `ffmpeg`, and this build of it carries no WebP encoder. The conversion command
lines are pinned by 175 recorded rows and the outcome handling by a scripted converter, so a
conversion through a real encoder is pinned rather than run.

Behavior is pinned by 62 readings of a deterministic repository, 85 micron and formatter rows,
both icon tables and the class constants, and the 175 conversion command lines, all recorded from
Python RNS 1.5.4. An 82-mutant sweep leaves four survivors, each of which is the same program:
the `git diff --numstat --no-index` fallback cannot report a revision as binary, because `git`
cannot reach a revision as a path; zeroing a `-` before reading it as a number changes nothing,
because a number that does not read falls back to zero anyway; dropping the one space a
signature's continuation line carries changes nothing, because the armour reader trims every line
it takes; and `git ls-tree <ref>:` lists the tree `git ls-tree <ref>` lists. 4,109 tests, 0
failures.

### Stopping a conversion that could not be started

A conversion whose producing process could not be started no longer waits for it. A run
waited for both processes whether or not they had started, and on macOS 14
`Process.waitUntilExit` can wait forever on a process that never launched, so a missing producer
could hang the run. A process with no identifier is now left alone, and one that started is still
stopped and waited for. Two readings that count the processes a run waits for tell the cases apart.

### The `rngit` executable

A twelfth executable product, and the node behind it. `rngit node` brings a repository node up
from its configuration directory and serves repositories on a destination the
node's own identity names; every other subcommand asks a node to do one thing and stops.

A node keeps four files: the log `server_log`, the configuration `config`, the identity
`repositories_identity` and the statistics `stats`. It reads `/etc/rngit` before anything under
the user's home, so one machine can serve repositories for everyone on it, and keeps its files
under `~/.rngit/reticulum` where a client's own configuration stands at `~/.config/rngit/config`.
A directory holding no configuration is given the shipped one, and one holding no identity is
given a new one.

Eleven request paths are served on an inbound single destination, each to any peer, with each
handler deciding what the peer may do. The node holds the one store, the
one set of statistics and the one set of temporary directories the handlers read and write, so
what a handler changed is read back before its answer goes out. A peer is held from the moment it
identifies until its link is no longer up, and the directories made for a link go with it.

Between requests the node wakes every 5 seconds and runs what has come due: announcing itself on
the configured interval, writing its statistics out every 180 seconds, bringing mirrors up to
their upstreams every 900 seconds, and sweeping links every 5 seconds. A mirror whose interval
has not passed is left where it is, and a repository that mirrors nothing is never reached for.

`rngit node --print-identity` prints the peer identity, the node identity, the repositories
destination and, where the node serves pages, the Nomad Network destination, and stops without
bringing the stack up. A node that cannot be brought up far enough to say what it is stops the
run with 255, as a node that cannot be brought up at all does.

The page server a node can run alongside its repositories is not part of this; the
`serve_nomadnet` setting is read and carried, and the destination it names is printed, but
nothing serves on it yet.

### Exit statuses `rngit` stops on

A run that gives up part way now stops with 1 rather than 255. `rngit` and `git-remote-rns` stop
on different statuses, and the helper's had been carried across to both; the helper keeps its
255. A client configuration that does not parse stops the run with 255, where it had stopped
with 1.

A sync request is written to the node's log as an upstream sync.

Behavior is pinned by the eleven recorded request-handler registrations and the 26-row task
dispatch, both recorded from Python RNS 1.5.4, and by the shipped configuration file's text. An
80-mutant sweep leaves two survivors, both inside the handlers registered on the destination, and
both needing a link a peer has identified over to tell apart. 4,046 tests, 0 failures.

### The `git-remote-rns` executable

An eleventh executable product. Git runs it for an `rns://` remote, handing it the remote's name
and the URL, and it takes `RNGIT_CONFIG` and `RNS_CONFIG` from its environment. It reads its own
configuration, brings Reticulum up with its log written to a file rather than the stream git is
reading, opens a link to the node the URL names, and answers git over that link.

A run that cannot bring itself up exits 1: two words git did not give, a URL under another
scheme, a URL naming no repository, or a configuration file that does not parse. A run that gives
up part way writes `git-remote-rns failed: <reason>` where its failures go and exits 255.

### Where a client keeps its files

A client keeps three files under `~/.rngit`: the log `client_log`, the configuration
`client_config` and the identity `client_identity`. They stand under `~/.rngit/reticulum`
instead where a node's own configuration stands at `~/.config/rngit/config`, so the two do not
share a directory. A directory named on the command line or in the environment is taken as it
stands. The client
writes the default configuration where it finds none, and generates an identity where it finds
none, keeping it for the next run.

### A client reaches a node over a link

`RNGitLinkTransport` carries a request to a node, and is the first type to do so outside the
test stubs. It waits for a path for the longer of 15 seconds and the slowest interface's own
timeout, recalls the node's identity, opens a link, identifies over it, and waits for the link
for the longer of 15 seconds and the link's own establishment timeout. A response carrying
metadata is a file, and its bytes are written under a directory the run makes and removes, so
they outlive the request; a response carrying none is bytes.

### The `rngit` argument surface

Eight subcommands, `node`, `release`, `perms`, `work`, `create`, `fork`, `sync` and `mirror`,
each carrying its own options, positionals, usage block, and help text. A first word naming none of
them leaves the run on `node`, which refuses it as an unrecognized argument. The `rngit`
executable itself waits on the node runtime; what lands here is the reading, as library types.

Behavior is pinned by 71 `rngit` command lines, 13 `git-remote-rns` command lines, 7
configuration-directory resolutions and the default configuration file's text, all recorded from
Python RNS 1.5.4. A 74-mutant sweep leaves five survivors: four inside the one function that
needs a live link behind it, and the line that joins the two tested halves of the run once the
stack is up. 3,991 tests, 0 failures.

### `git-remote-rns`

The remote helper git runs for an `rns://` remote, ported from
`RNS/Utilities/rngit/client.py`. It reads git's commands on standard input and answers on
standard output: `capabilities` names what it supports, `list` reads the node's refs, `fetch`
asks the node for a bundle carrying the objects a ref needs and hands it to `git bundle
unbundle`, and `push` builds a bundle of what the node does not hold and sends it. A batch ends
at a blank line, and `fetch` and `push` clear each other's queue, so one batch carries only one
of the two.

A URL names a destination, a group and a repository as `rns://<hash>/<group>/<repo>`, where the
destination may be a name the configuration file aliases. Everything past the group is the
repository, so a repository name may carry slashes.

A push whose ref reaches nothing the node lacks builds no bundle, and the helper asks the node
to move the ref instead. A push git cannot be told about any other way is answered with `error
<ref> "<reason>"`, quoted the way git reads a quoted string: every scalar outside printable
ASCII is written as its hexadecimal.

The link comes down when git stops sending commands, and when the helper stops on a failure it
reports. A command carrying fewer words than the command it names leaves the link standing,
which is what the reference does.

The helper reads `ref_batch_size` out of the `[client]` section of its configuration file. An
`rngit` client reads the same file and passes that section over, so the two read it through
separate types.

Behavior is pinned by 96 runs, 20 URLs, 13 configurations, and 17 quoted values recorded from
Python RNS 1.5.4. An 84-mutant sweep over the helper leaves two survivors, neither of which can
change what the helper writes: `fetch` and `push` swapped where a batch ends, which is a no-op
because each clears the other's queue, and a strip applied a second time. 3,970 tests, 0
failures.

### The `rngit` client keeps work documents

The work-document commands are the client half of a repository's proposal and review flow,
ported from `RNS/Utilities/rngit/server.py`. `list` and `view` read what a repository holds;
`create`, `propose`, `edit`, `comment` and `permissions` hand the operator an editor and send
back what they wrote; `delete` asks the operator to confirm, and `complete` and `activate`
move a document between scopes. Each opens a link, sends one request on the node's
`/mgmt/work` path, and tears the link down on the way out. The client signs a document the
operator writes, and `view` validates that signature over the document's content and prints
the signer's hash in place of the author the node claims.

Where a node answers with a value of the wrong type (a listing that is no map,
a title that is no text, or content that is no text under a signature), the client refuses the
answer and closes the link. Python RNS 1.5.4 reads those answers without checking them and
raises out of the interpreter, so the text it prints names CPython's own types. The tests pin the
refusal, not that text.

Behavior is pinned by 323 runs recorded from Python RNS 1.5.4, and eight malformed answers
recorded alongside them. A 33-mutant sweep over the commands leaves no survivors; three of the
runs were recorded to close what it found. 3,963 tests, 0 failures.

### The `rngit` client fetches a release

`fetch-release` is the client half of a release download, ported from
`RNS/Utilities/rngit/server.py`. It reads the release manifest, resolves the origin the
manifest names, asks the node for each artifact the target selects, and validates what
arrives against the manifest's hashes. A manifest already on disk is read rather than
fetched, which is what an offline verification runs on.

Artifact selection is `fnmatch`, ported as `FileNameMatching`: a pattern matches a whole
name, `*` stands for any run of characters, `?` for one, and `[abc]` for one of the
characters a set holds, which `[!abc]` turns around. Consecutive `*` collapse into one and a
reversed range such as `[c-a]` matches nothing, as they do in CPython's `fnmatch.translate`.

A request that carries a resource reports its progress as it arrives, rendered the way the
reference renders it, so `RNGitClientTransport.request` now takes a progress callback and
answers with the node's metadata alongside the result.

Behavior is pinned by 66 runs recorded from Python RNS 1.5.4 and 2,028 name-and-pattern pairs
recorded from CPython's own `fnmatch`. 3,961 tests, 0 failures.

### The storage-inventory guard reads paths built by concatenation

`StorageInventoryTests` holds the claim that every persisted path is declared in
`StorageInventory` rather than composed at a call site. Its scan matched one form,
`appendingPathComponent("literal")`, so a path built as `base + "/name"` was invisible to it.
No file under `Utilities/RNGit` calls `appendingPathComponent` with a literal at all, so the
whole subsystem passed a guard that never looked at it.

The scan now reads both forms. Thirty-three sites across the `rngit` node surface, and the two
`<root>/rngit-<uuid>` scratch directories, are outside a Reticulum configuration directory, because an
`rngit` repository group is wherever the node configuration's `repositories` section puts it
(`server.py:2246`). They're exempted by name, in two sets stating why, alongside the
existing exemption for the components that find the configuration directory itself.

### The `rngit` node: eleven request handlers, its permission model, and its stores

`rngit` serves git repositories over Reticulum. The node half of it is now ported from
`RNS/Utilities/rngit/server.py`, as the library types a node is built from.

Every request path the reference registers is answered: `/git/list`, `/git/fetch`,
`/git/push`, `/git/create`, `/git/fork`, `/git/mirror`, `/git/sync`, `/git/delete`,
`/mgmt/release`, `/mgmt/work` and `/mgmt/perms`. `RNGitCloneHandler` answers the fork and
mirror paths, which the reference routes into one routine, and it is the only handler that
reads the link a request arrived over, because it builds the repository in a directory
belonging to that link.

`RNGitAccessControl` is the permission model: nine permissions over three targets, resolved
at repository level with a fallback to the group, and separately at group level, where the
blocklist does not apply. `RNGitPermissionSet` reads the `allowed` file beside a group or a
repository, which may be a program the node runs rather than a file it reads.

Four stores carry what the handlers read and write: `RNGitRepositoryStore` for the groups
and repositories, `RNGitWorkStore` for the work documents, `RNGitReleaseStore` for the
releases, and `RNGitStatsStore` for the counts a node keeps. `RNGitConfigFile` parses the
node configuration and `RNGitNodeSettings` reads every section of it.

The page-rendering primitives a node serves Nomad Network with are here as well:
`GitReferenceNames`, `DisplayWidth`, `MarkdownToMicron` and `SyntaxHighlighter`.

Behaviour is pinned by vectors recorded from Python RNS 1.5.4, run against the reference's
own routines rather than written by hand. 3,937 tests, 0 failures.

The `rngit` command line and `git-remote-rns` are not here yet, so
`Reticulum.rnsProtocolVersion` stays at 1.5.2.

### Request handlers can answer with a file, and responses carry metadata

RNS 0.9.6 (`594f5fba`) let a response generator return `(file_handle, metadata)`: the file is
sent as a resource whose payload is its raw bytes, the metadata rides in the resource's
metadata block, and the requester reads it off `RequestReceipt.metadata`
(`Link.py:836-846`, `902-903`, `1437-1441`). None of it was ported. `rngit` serves a git
bundle this way, with the fetch result code in the metadata
(`Utilities/rngit/server.py:3001`), so the whole fetch path depended on it.

`Destination.registerResponseGenerator` registers a handler returning
`Destination.RequestResponse`, either a `.value` or a `.file`. A file response is streamed
from disk one segment at a time rather than read whole into memory, matching the reference's
per-segment seek (`Resource.py:307-322`). On the receiving side a resource that carries
metadata is delivered as a file response: its payload has no `[request_id, response]`
envelope, because the request ID rode in the advertisement.

`auto_compress` is a flag or an integer byte ceiling in the reference
(`Resource.py:372-376`), and is now `Resource.AutoCompress` here, accepting both literal forms.

### A resource's advertised size counts its metadata

The reference advertises `total_size = data_size + metadata_size` (`Resource.py:297`) and
gives segment 1 that much less room for data
(`first_read_size = MAX_EFFICIENT_SIZE - metadata_size`, `Resource.py:311`). This port counted
neither: a resource carrying metadata advertised a short size and split on boundaries the
reference does not use. Both ends of a Swift-to-Swift transfer agreed on the same wrong
boundaries, so it round-tripped and the divergence stayed invisible.

`data_size` is also the whole resource's size on every segment of a split transfer, not the
segment's own share, and the metadata flag stays set on segments 2 and later through
`sent_metadata_size` (`Resource.py:259-272`, `791-792`).

`rncp` reports the advertised size, so a transfer now prints the same total the Python tool
prints (`rncp.py:582`).

### A tenth utility: `rngcs` signs git commits with a Reticulum identity

`rngit` serves git repositories over Reticulum, and `rngcs` is the piece git itself runs.
Named in `gpg.ssh.program`, it lets git sign a commit against a Reticulum identity rather
than an SSH key (`Utilities/rngit/commitsigs.py`). All four operations git invokes are
present: `sign`, `verify`, `find-principals` and `check-novalidate`.

The signature is an `rsg`, the format `rnid` already produces, carried in the `signature` field
of an ordinary `SSHSIG` envelope, so git stores and hands back a blob it understands while the
trust decision stays Reticulum's. `SSHSignature` builds and reads that envelope;
`GitCommitSignature` is the four operations over it.

Validity alone does not make a commit signed: the author field has to be the signer's identity
hash, or on a tag the tagger field, which is the convention `rngit` repositories are built on
(`commitsigs.py:288-290`). A commit signed by someone other than its author is refused.

Verified against the reference in both directions. A commit the Python `rngcs` signs verifies
here and reports the same signer, one signed here verifies there, and the signed envelope is
byte-identical across the two except for the Ed25519 signature, which CryptoKit randomises
and the reference does not. A signature captured from Python 1.5.4 is pinned in the suite.

### A failed RNode bring-up redials instead of parking the interface

RNS 1.5.3 hardened the BLE arm of the RNode bring-up: a detect timeout now forces the link
down so the next attempt connects afresh instead of reusing a wedged one
(`RNodeInterface.py:446-450`).

The reference reaches its retry loop by closing the port, which ends the read loop and lands
in `reconnect_port`, a 5 s ladder that re-runs the whole `configure_device` gate
(`:1172-1187`). Every failed exit from a bring-up takes that path: no detect answer, a radio
that cannot be configured, echoed parameters that do not match the configuration. This port
closed the transport on all three and returned, leaving the interface offline until something
called `start()` again, so an RNode that was slow to boot never joined at all.

Both `RNodeInterface` and `RNodeMultiInterface` now redial on those exits, on the same ladder
device loss already used, and `stop()` ends it. The reference gates its retry on `detached` for
the same reason. `RNodeTransport.close()` is documented as releasing the device: a conformer
that only pauses delivery hands the next attempt the same dead link.

### RNS 1.5.4 audit

The rest of the release is already present or does not apply:

- `HDLC.frame()` and its use in `BackboneClientInterface` / `LocalClientInterface`: this port
  has framed through `HDLC.frame` since it had those interfaces.
- `Packet.py:305-310`, suppressing an outbound-failure log when the packet named an
  interface: this port logs nothing on that path.
- `Link.get_expected_rate`'s docstring typo: never carried here.
- `_get_windows_paired_ble_addresses`, which is WinRT and has no Apple-platform
  equivalent.

`Reticulum.rnsProtocolVersion` stays at 1.5.2 until the rest of `rngit` lands, which is the
remainder of 1.5.3.

## [1.20.0] - Interface discovery publishes, and path requests batch

The two areas 1.19.0 listed as outstanding are now ported. Nothing in the wire protocol
changes for a node that leaves both switched off.

### Publishing

Interface discovery has had a complete receive side since RNS 1.4.0: this port parsed a
neighbour's announcement, validated its stamp, and rendered it. It had no publish side. A
config carrying `discoverable = yes` moved from a Python node to a Swift one produced a
stack that read every key and announced nothing, and the interface it described stayed
invisible to every peer looking for it.

`InterfaceAnnouncer` adds one. It announces `rnstransport.discovery.interface` once per
`discovery_announce_interval`, choosing the interface that has waited longest, and emits
msgpack in upstream's field order so a Python peer decodes it field for field. The
`discoverable` block now parses in full: `discovery_name`, `discovery_stamp_value`,
`discovery_encrypt`, `reachable_on`, `publish_ifac`, `location_cmd`, `latitude`,
`longitude`, `height`, `discovery_lxmf_address`, and the three RNode radio keys. An
announcing interface has to route for the peers that find it, so a mode that doesn't
gets corrected the way `Reticulum.py:927-934` corrects it.

Announcing costs a proof-of-work stamp, and generating one belongs to LXMF, which this
package can't depend on. `Configuration.discoveryStampGenerator` inverts that: a host
supplies the generator, and a stack configured as discoverable without one logs an error
and announces nothing rather than putting an unstamped announcement on the wire.

The autoconnect half dials what it hears. It connects discovered Backbone and TCP server
endpoints under `Reticulum.maxAutoconnectedInterfaces`, skips `.onion` addresses,
Yggdrasil `200::/7` addresses and the two invalid IP literals, monitors what it dialed,
tears down an endpoint that stays down past the threshold, and re-enables the bootstrap
interfaces when nothing it dialed survives.

### A receive-side defect

`sanitizeName` built its allowed set from two ASCII ranges where upstream's `san_map` uses
three (`Discovery.py:898-901`), dropping lowercase. Every ordinary name truncated to its
first character: a neighbour announcing `Example hub` arrived as `E`. The test covering
this came from the implementation rather than the reference, so it asserted the
truncation.

### Batching

A transport node that can't answer a path request from its own tables amplifies it: one
inbound request becomes one outbound request per other interface. `inflight_path_requests`
marks a destination as already under search, so requests arriving during that search join
it, and `discovery_path_requests` records who joined so the announce that resolves the
search replays to each of them as a path response. Both halves land together: batching
alone would drop those duplicates with nothing to answer them.

`Transport.pathRequestGateTimeout`, ported in 1.19.0, gets its first consumer here.

### Breaking

`InterfaceAnnouncer` is now the interface-discovery announcer. The unrelated type that
held the name, a periodic announcer for a single destination that nothing in this package
or its dependents constructed, is now `DestinationAnnouncer`.

## [1.19.0] - reference parity moves to RNS 1.5.2

`Reticulum.rnsProtocolVersion` names the Python RNS release whose wire protocol and
behavior this port matches. It has read `1.4.2` since that audit. It now reads `1.5.2`.

The transport half of 1.5.0 through 1.5.2 landed over the preceding releases: packet
validation and hop limits, the inclusive `optimise_mtu` ladder, the announce and
path-request burst detectors with their trailing-edge hold and cooldown, ingress-limited
path requests, and `medium_path_timeout` flooring every utility's path deadline. What held
the constant back was the stats payload. Python 1.5.2's `rnstatus` subscripts
`ifstat["txdrp"]` with no presence check, so a daemon that omits the key makes the
operator's own tool raise `KeyError` instead of printing a listing.

### The gate

`tri-test`'s `make test-utilities` runs Python 1.5.2's `rn*` utilities against this port's
daemon, and this port's utilities against a Python daemon: 136 passed, 1 xfailed.
`test_json_payload_shape_is_identical` compares `rnstatus -j` key by key in order, so the
payload matches the reference field for field, including fields no renderer
reads.

### Keys this port emits

Of upstream's 77 per-interface `ifstats` keys this port emits 73, and adds none of its own.
All 28 top-level keys are present. Four omissions are deliberate:

- `interference_last_ts` and `interference_last_dbm` are dead upstream. Upstream comments
  out every writer (`RNodeInterface.py:957-966`), and the guard tests `type(...) == list`
  against an attribute that starts as `None`, so a Python daemon never emits them either.
- `blocked_ips` and `blocked_ip_list` are `BackboneInterface` server-side state. This
  port's Backbone is client-only and holds nothing to report. `RNStatusRenderer` still
  renders both when a Python daemon supplies them.

`rnstatus.py` guards all four with `if "key" in ifstat`, so their absence costs a display
line rather than the listing.

### Still outstanding

Interface-discovery publishing stays unimplemented (`publishesInterfaceDiscovery` reads
`false`). The receive side is complete. `discovery_path_requests` batching needs an
announce handler that replays to `requesting_interfaces`. Three areas stay unported on
purpose because the seam differs, and a test pins each one: traffic classes, `ifac_handled`,
and the adaptive dataplane controls.

## [1.18.0] - the conditional half of the interface stats payload

`get_interface_stats` publishes two kinds of key: the ones every interface has, and the
ones it reaches through `hasattr(interface, …)` because only some types carry them
(`Reticulum.py:1409-1526`). This port covered the first kind. This release covers the
second, and corrects two places where a key this port already emitted did not match what a
Python daemon puts in the same field.

`Reticulum.rnsProtocolVersion` stays at 1.4.2. None of this is a 1.5.x delta; these are
divergences that reading 1.5.2's stats surface brought to light.

### Interfaces that keep peers report how many

`rnstatus` prints a peer count as `N reachable`, and also falls back to it for the client
column when an interface reports no clients (`rnstatus.py:555, 617, 642`). Upstream
publishes it for the two interface types that keep a peer table, `AutoInterface` and
`WeaveInterface` (`Reticulum.py:1501-1503`). This port published neither, so a Swift daemon
with a busy AutoInterface described it to a Python operator as having no peers and no
clients.

### A spawned interface names the interface that spawned it

Clients of one server share a display name by design, so the parent is the only thing in
the listing that says which server, radio, or tunnel each row belongs to. Upstream reaches
it through `hasattr(interface, "parent_interface")` and publishes the name and hash
(`:1412-1414`).

Python's duck typing needs no declaration for that. Swift does, so this
release adds a `SpawnedInterface` protocol and conforms the four types that hold a parent:
`TCPServerClientInterface`, `I2PInterfacePeer`, `RNodeSubInterface` and
`WeaveInterfacePeer`. The payload makes one cast against the protocol rather than one cast
per type, so the set of interfaces that publish a parent is the set that declares one. A
test enumerates the conformers from the type system and pins the set, which is what keeps a
fifth spawned type from reaching the payload silently parentless.

### A radio reports its temperature, and a Weave switch its load

`cpu_temp` rides on RNode interfaces and reads null until the radio first reports
(`RNodeInterface.py:237, 1067`). `cpu_load` and `mem_load` ride on Weave interfaces and
read 0 until the switch does, because upstream initialises both device attributes to 0 and
assigns the device unconditionally during `final_init` (`WeaveInterface.py:584-588, 883`).
Publishing null in that state would have made this port's listing disagree with a Python
daemon describing the same silent switch.

`mem_load` is a percentage rounded to two decimals, mirroring
`round((memory_used/memory_total)*100, 2)` (`:763`). A switch reporting a zero total
divides by zero upstream, so this port guards it: the field reads 0 rather than reaching
`rnstatus` as a printed NaN.

### Two Weave identifiers move to the interface that owns them

`switch_id` and `endpoint_id` are properties of `WeaveInterface` (`:838-845`);
`via_switch_id` is an attribute only `WeaveInterfacePeer` declares (`:1014`). This port
published all three from the peer. That described each peer as the switch and left the
interface attached to that switch reporting nothing, which is the row an operator
reads the switch identity from (`rnstatus.py:543-553`).

Each identifier also now goes through `RNSUtilities.hexrep`, matching `RNS.hexrep`, whose
`delimit` argument defaults to true (`__init__.py:168-174`). An operator sees
`de:ad:be:ef` on both implementations instead of plain hex on one.

### Four keys stay unemitted

`interference_last_ts` and `interference_last_dbm` come from `r_interference_l`, which
upstream initialises to `None` and never assigns, because every write is commented out
(`RNodeInterface.py:281, 957-966`). The guard is `type(...) == list`, so upstream's own keys
never appear either. Emitting them would put this port ahead of the reference for a field
with no settled meaning.

`blocked_ips` and `blocked_ip_list` come from `BackboneInterface.blocked_ip_count`, which
lives on upstream's server side. This port's Backbone support is client-only, so there is
no ingress blocking to report. `RNStatusRenderer` already renders both keys when a Python
daemon supplies them.

Tests pin all four as absent, so a later change that starts emitting one has to say why.

## [1.17.0] - the rest of the protocol-violation sites, and three upstream never reaches

1.16.0 landed the announce violation. This release finishes the survey of the other six
sites in `Transport.py`: three land here, and three stay out with the reason recorded.
Reading them also showed that this port counted path requests on arrival instead of when
the node acted on one.

`Reticulum.rnsProtocolVersion` stays at 1.4.2. As in 1.16.0, none of this is a 1.5.x
delta. These are pre-existing divergences that reading 1.5.2's transport surfaced.

### A tagless path request counts a violation

A path request carries a destination hash and a tag, and the tag is what distinguishes one
request from a replay of itself. Without it, nothing can deduplicate a request, so upstream
refuses to act on it and charges the sender
`protocol_violation("Tagless path request")` (`Transport.py:1838-1840`). This port dropped
the frame silently.

The two lengths on either side of that boundary are one byte apart and upstream treats
them differently: a body too short to hold a destination hash returns earlier and costs
nothing (`:1830`). Both boundaries now have a test.

### An oversized path request tag counts a violation

Upstream truncates a tag longer than the hash length and counts
`protocol_violation("Excessive path request tag size")` (`:1843-1845`). This port
truncated and said nothing. The truncation matters for correctness, because
a sender could defeat deduplication keyed on untruncated bytes by varying a tail nothing
reads. This port already truncated. Only the counter shows that a peer is trying.

### The path-request counter counts requests this node acted on

`received_path_request(size=…)` sits below the length guard, both tag checks, and the
duplicate check (`:1857`). This port called it on the opening line of the handler, so the
path-request columns described path-request-shaped frames that arrived. On any interface
seeing replays that's a different number: a request repeated ten times moved the counter
ten times and provoked one lookup. The announce counter in 1.16.0 had the same fault.

### A transport node no longer relays link traffic before validation

A link-table entry appears when a transport node relays a link request, and becomes
validated only once that node verifies the responder's proof. Upstream refuses to carry
traffic before that and counts
`protocol_violation("Link packet received before link validation")`
(`Transport.py:2124-2128`). This port had no such gate: it relayed on any route it held.

Anyone can create the half-open entry, because pushing a link request through a transport
node takes no credential. A node that then carries traffic on the resulting route forwards
packets for a link that may never complete.

Upstream's condition exempts ANNOUNCE, LINKREQUEST and link-request proofs (`:2122`), and
only the proof reaches this path. A test pins the exemption.

Adding the gate also exposed an ordering assumption. This port marked a
route validated on the line after it relayed the proof, matching upstream's line order.
Upstream can afford that order because its transmit leaves through a socket, so the
initiator's answer arrives on a later pass. An in-process interface calls straight through:
the initiator receives the proof and answers with a link RTT packet inside the forward,
and that reply reached the new gate before the flag landed. Five relayed-link test
classes broke. The flag now goes up before the transmit, which is safe because the signature check
precedes both.

### Three upstream counters stay unported

Each of these is reachable in upstream only through behaviour this port doesn't share, so
porting the counter would charge peers for frames that are fine.

* **Undecodable path MTU** (`:2086`, `:2563`). Upstream reaches these through
  `min()` raising on a `None`, which happens because it hands the raw field around before
  decoding it. This port decodes at the boundary and has no such value to trip over. The
  violation would only ever fire on a peer that had done nothing wrong.
* **Announce without a random blob** (`:2218`). Unreachable: anything arriving here has
  already passed a signature gate that requires at least 148 bytes, which is more than
  enough to contain the blob.
* **Invalid tunnel synthesis packet** (`:2808-2810`). Fires from the handler's `except`,
  and once the frame length matches nothing inside can raise. `load_public_key` swallows
  its own exception, and neither X25519 nor Ed25519 rejects a 32-byte value at
  construction. Ed25519 defers point decoding to verification time. CryptoKit agrees, so
  degenerate key bytes load, fail verification, and go unremarked on both sides. A test
  pins that silence.

## [1.16.0] - announce admission runs in upstream's order

The announce counter, the blackhole list and the protocol-violation counter all hang off
one gate in Python (`Transport.py:1806-1811`). This port ran the three checks in three
different places, in a different order, and dropped one of them entirely.

`Reticulum.rnsProtocolVersion` stays at 1.4.2. Nothing here is a 1.5.x delta; these are
pre-existing divergences that reading 1.5.2's transport surfaced.

### An unverifiable announce is now a protocol violation

Upstream answers a bad announce signature with
`protocol_violation("Invalid announce signature for …")` (`Transport.py:1809`). This port
caught the validation error and returned, so a peer putting forgeries on the wire looked
exactly like a quiet peer. The operator's only signal was an absence of traffic.

### The announce counter counts announces the node accepted

`received_announce(size=…)` sits below the signature gate (`Transport.py:1811`). This port
called it at the top of `handleAnnounce`, before any validation ran, so the announce
columns described announce-shaped frames that arrived rather than announces the node took.
A blackholed peer and a peer sending garbage both still moved the counter.

### The blackhole test runs before the signature check

Python tests the blackhole list inside `validate_announce`, after the public key loads and
before it checks the signature (`Identity.py:551-556`). This port tested it much later,
past the deduplication cache. Two consequences, both now gone:

* A blackholed announce still cost a full signature verification.
* A blackholed announce that also failed to verify would have cost that peer a protocol
  violation once the counter landed. A blackholed peer isn't misbehaving on the wire, and
  upstream charges it nothing.

Moving the test ahead of the cache also narrows a divergence this port had documented and left
alone: a blackholed announce no longer leaves a cache entry for a later copy to collide
with. The ingress-burst and announce-rate filters still sit below the cache, so that note
now covers those two only.

### A single announce parser

`Identity.validateAnnounce`'s signature-only path carried its own copy of the announce
layout, separate from `Announce.validate`'s, and the two had drifted. The copy read a
ratchet only when the body was long enough to hold one, and it never checked that the
packet was an announce at all, so a DATA packet whose payload happened to be a well-formed
announce body validated as an announce.

Both now read the wire through `Announce.parse`, which mirrors the parse at the top of
Python's `validate_announce` (`Identity.py:510-548`). The transport never called that
function before this release, so the drift went unnoticed.

### A single signature verification per announce

Splitting the admission gate off from the full validation puts two Ed25519
verifications on the path an announce takes. Upstream avoids the second with the
`packet.announce_signature_validated` flag (`Identity.py:559-560`), which the full
validation reads instead of re-verifying. This port carries the mark as an argument
on an internal overload of `Announce.validate` rather than a field on `Packet`, so
no caller outside the module can ask to skip a signature check.

The skip scopes to the signature alone. The destination hash still has to match
`truncated_hash(name_hash || identity_hash)`, because a signature is valid over
whatever destination hash the signer chose and says nothing about which hash the
announce should carry.

### Blackhole reporting reaches the API

`Identity.validateAnnounce(_:onlyValidateSignature:isBlackholed:)` returns
`AnnounceAdmission` (`.valid`, `.invalid` or `.blackholed`), mirroring the `"blackholed"`
string upstream returns under `signal_blackholed=True` (`Identity.py:555`). Python reads a
global blackhole list at that point. This port has a per-instance transport, so the caller
passes the test in. The existing `Bool`-returning overload keeps its behaviour and reports
a blackholed announcer as a plain failure, matching upstream without the flag.

## [1.15.0] - the `packet_filter` surface matches upstream again

Found while reading `Transport.py` for the protocol-violation counters: the packet filter
itself had drifted from the Python function it mirrors, in four places, none of them
visible from outside.

`Reticulum.rnsProtocolVersion` stays at 1.4.2. Nothing here is a 1.5.x delta; these are
pre-existing divergences the 1.5.2 read surfaced.

### Six contexts no longer deduplicate

Upstream answers `True` for `KEEPALIVE`, `RESOURCE_REQ`, `RESOURCE_PRF`, `RESOURCE`,
`CACHE_REQUEST` and `CHANNEL` before it consults the hashlist (`Transport.py:1635-1640`).
This port ran all six through the duplicate check.

The hashable part of a packet excludes the hop count, so two sightings of one frame hash
identically. That's what the exemption is for: every one of these contexts repeats
legitimately, and on shared media the copy a node must forward can arrive after a copy it
has already seen.

The cost was small. A fresh random
IV encrypts every link packet, so an endpoint retransmitting its own keepalive or resource
part produced a different ciphertext that the filter never caught. The exposure was
relayed link traffic over shared media, the case upstream's own comment names.

### PLAIN and GROUP packets are no longer deduplicated either

Both branches return before the duplicate check upstream (`Transport.py:1654-1655`,
`:1667-1668`). The filter now drops a PLAIN or GROUP announce regardless of hop count,
rather than passing it through for announce validation to reject later.

### A client of a shared instance filters nothing

`packet_filter` returns on its first line for a client (`Transport.py:1625-1627`), and
`add_packet_hash` is a no-op there too (`:1619-1621`). This port honoured the flag only in
the transport-id branch, so a client re-filtered traffic its instance had already vetted and
kept a hashlist it had no use for.

### A packet for a link this node carries stays out of the hashlist

Upstream defers recording when the destination is in the link table (`Transport.py:1944-1952`):
on shared media the node can see the packet before its turn to route it, and recording the
hash then filters the copy it must forward. This port had the link-request-proof half of
that guard and not the link-table half.

### Five violation counters upstream can't reach, deliberately not ported

Python counts a protocol violation at five points inside `packet_filter`. All five are
unreachable: an `if packet.receiving_interface` guards each one, `Packet.__init__` leaves
that `None` (`Packet.py:166`), `unpack()` never sets it, and the function's only caller
assigns it after the filter returns (`Transport.py:1795-1799`). Counting them here would
make this port's `Violatns.` column report events the daemon it mirrors reports as zero.

### The public filter and the live filter are one function

`Transport.packetFilter(_:)` was a second public implementation of the same decision,
carrying none of these fixes and called by nothing but its own tests. Both spellings now run
one implementation.

## [1.14.0] - the `rnstatus` and `rnir` command surfaces at RNS 1.5.2

1.13.0 taught the daemon to publish the traffic aggregates a Python `rnstatus` reads. This
release is the other half: the client that renders them, and the flags that ask for them.

`Reticulum.rnsProtocolVersion` stays at 1.4.2. These are the `rnstatus` and `rnir` parts of
RNS 1.5.2, not the whole release: the traffic-class queues, the path-request gate and the
`Reticulum.py` changes are still outstanding.

### `rnir` no longer advertises an option the real tool rejects

`rnsd`, `rnpkg` and `rnir` share one option table, gated by a single `allowServiceFlags`
boolean. That boolean described one of two independent axes: `rnsd` takes `-s`/`-i` and
`--exampleconfig`, `rnpkg` takes only `--exampleconfig`, and `rnir` (`rnir.py:54-58`) takes
neither. The port gave `rnir` an `--exampleconfig` that the real tool rejects.

An `RNSDApp.Variant` enum now carries each tool's whole identity, so a third axis can't
repeat the mistake. A string substitution had produced the `rnpkg` help expectation from the
`rnir` one, so it could never have caught this. Both are literal captures now.

### `rnstatus` gains `-b`, `-p`, `-q` and `-z`

- `-b, --blocked-ips` lists the blocked addresses a `BackboneInterface` server reports,
  under the `Blocked` count that already printed.
- `-p, --pps` appends the packet rates to both `-t` totals lines.
- `-q, --queues` prints the five `Qu. Pressure` rows: total, data, announce, path request,
  and ingress limiter. Each row carries a depth and a drop count.
- `-z, --profiling` parses. This port instruments nothing, so it prints nothing, the same
  output an uninstrumented Python daemon gives, because `RNS.Profiler.ran()` is false there
  too. The RPC server answers the `profiling_results` verb explicitly rather than letting it
  reach the unknown-verb warning.

The `--sort` vocabulary was twelve keys short: `arxc`, `atxc`, `prxc`, `ptxc`, `pvs`, `ivs`,
`flt`, `gravity` (and its `g` alias), `txdrp`, `txdrb` and `txbuf`, plus `anns` alongside
`announces`. It also accepted `announce`, which Python has never had: `-s announce` sorted
here and left the order untouched there. This release removes that alias.

### The per-interface block was missing six of its lines

Against RNS 1.5.2 the port dropped `TX Drops`, `Violatns.`, `Flt. Hits`, the `, MTU n`
suffix on `Rate`, the `, gravity n` suffix on `Status`, and the `n↓ m↑ total` header that
`Path Rqs.` and `Announces` grow once both lifetime counters are non-zero. The `-t` totals
block was missing the `% data` share, and the whole `Path Rqs.`/`Announces` aggregate
blocks under `-P` and `-A`. The `-d`/`-D` details never rendered `LXMF address`.

Two of these carried a hazard. Python builds `pc_str` and `rpc_str` with a
leading space and interpolates them with one more. The port dropped the leading space
and compensated with a second literal space at each print site. The two errors cancelled
while the string was always non-empty, and the announce and path-request percentage
suffixes introduced here are the case where it isn't. The strings now carry the leading
space, every print site uses one separator, and this release corrects the three goldens
that had recorded the extra space.

The other is a copy-and-paste error in Python that this port reproduces. Python guards
the announce `% of flow` suffix on the path-request speed keys while its body reads the
announce ones (`rnstatus.py:621-626`). An interface reporting `arxs` but not `prxs` prints
no suffix on Python, and now prints none here.

Where Python subscripts a stats key without a presence test, the port reads it with a zero
default. `rnstatus -q` against a peer that predates these counters renders zeros here and
raises a `KeyError` there.

## [1.13.0] - Traffic aggregates a Python `rnstatus` reads without asking

`Reticulum.get_interface_stats()` publishes thirty-one top-level fields this port never
emitted: the announce and path-request byte, speed and frequency totals, packets per second,
and the inbound queue depths and pressures.

Presence isn't optional for most of them. `rnstatus` guards the per-interface fields with
`if "key" in ifstat`, but subscripts the top-level ones bare: `stats['rxpps']` under `-p`,
`stats['rxqt']` under `-q` (`rnstatus.py:740`, `:785`). An operator running their own Python
`rnstatus` against a Swift daemon got a `KeyError` traceback and no output at all, which is
the failure a missing `txdrp` produced in 1.11.0.

`sampleInterfaceSpeeds` derives the announce and path-request aggregates in the pass that
already computes `rxs`/`txs` from the same per-interface counters, so `arxb` and `arxs` can
never describe different traffic. Byte totals accumulate, and each pass reassigns the
speeds and frequencies, matching `Transport.py:645-671`. An accumulating speed would keep
climbing after the traffic stopped.

`rxpps` and `txpps` needed transport-level packet counters. The inbound one increments after
the duplicate filter, where Python has it, so a replayed frame counts as a filter hit rather
than as received traffic. The outbound one needed a seam: Python funnels every send through
`Transport.transmit`, while this port called `interface.send` from eighteen places. All
eighteen now route through `Transport.transmit(_:on:)`, and a structural test fails if a
nineteenth ever calls an interface directly. Rates round half-to-even, the way Python's
`int(round())` does.

The queue depths and pressures report zero. This port has no traffic-class worker queues:
`handleIncoming` runs each frame to completion on the receiving interface's thread, so the
depth is zero and nothing is ever dropped for want of queue space. Porting the queues turns these
into reads of the snapshot.

`Reticulum.rnsProtocolVersion` stays at 1.4.2.

## [1.12.0] - relays now check the proofs they forward

A transport node relaying a link-request proof forwarded it without looking at the signature.
Python validates every one against the responder's recalled identity and branches hard on the
result (`Transport.py:2641-2669`): a valid proof goes on and marks the link-table entry
validated, and the receiving interface drops an invalid one and raises a protocol violation.
It also requires the proof to arrive on the link's next-hop interface, the side facing the
responder, since that's the only direction a proof can legitimately travel.

This port applied none of the three checks. A link endpoint still validates, so a forged proof
could never establish a link. But a Swift transport node would
carry an attacker's forgery to the initiator, from either direction, and never count it.
The gap dated back to 1.4.2.

All three checks now sit together in `handleLinkRequestProof`, the only place this port can
examine a relayed proof. `Link.proofSignatureIsValid(_:responderIdentity:)` is the relay
form of the terminus check. A transport node holds a routing entry and an identity from an
earlier announce rather than a `Link`, and an LRPROOF's destination hash is the link ID, which
makes the packet self-describing enough to verify without any link state. Python has the same
split: `Link.validate_proof` at the terminus, an open-coded copy in `Transport.inbound`.

A relay that can't recall the responder's identity drops the proof without raising a violation,
matching the Python path where `recall` returns `None` and the enclosing `except Exception`
swallows the failure. Five existing tests seeded a relay's path table but no identity and so
went quiet under the new gate. A real relay always has the identity, because the announce that
taught it the path is the packet that carried the keys. Confirmed against live Python peers: a
20 KB file still crosses two Python daemons through a Swift hub.

### `active_link_count`

With `LinkRoute.validated` set at the one place this port checks a signature, RNS 1.5.0's
`active_link_count` becomes portable. `getActiveLinkCount()`, the `active_link_count` RPC verb
and the `(N active)` suffix `rnstatus` renders beside the table size are all present.

The count differs from upstream's on purpose. `sum(1 for e in (True for entry in
Transport.link_table if entry[IDX_LT_VALIDATED]))` (`Transport.py:3215`) iterates a dict, so
`entry` is a link ID and `entry[7]` is that ID's eighth byte rather than the validated flag. It
reports roughly 255 of every 256 entries as active however many the relay verified. This port
counts the entries that expression aimed at. Reproducing the bug would show
an operator a meaningless number.

Nil and 0 both render no suffix, matching Python's truthiness guard, so a daemon predating the
verb prints what it printed before.

`Reticulum.rnsProtocolVersion` stays at 1.4.2.

## [1.11.1] - `link_count` reported the wrong links

Python's `Transport.link_count()` is `len(Transport.link_table)` (`Transport.py:3211`). The
link table holds one entry per link a node relays, so the count measures transit load. A
link the node terminates never enters it. This port returned the number of active links it
held an endpoint of, which is a different quantity and, on a transport node carrying traffic
for others, an unrelated one.

`rnstatus` prints the value as "N entries in link table" (`rnstatus.py:711`), so two nodes
with a direct link between them each claimed one entry while relaying nothing, and a busy
transport node reported its own handful of links instead of the hundreds it was carrying.

`getLinkCount()` now returns `linkRoutes.count`. The links a node terminates are still
reachable through `activeLinks`, and the tests that used `getLinkCount()` as a stand-in for
the link registry now assert against `activeLinks` directly.

### Not ported: `active_link_count`

RNS 1.5.0 added `Transport.active_link_count()` and an `rnstatus` suffix that renders it as
`(N active)`. Two things block a faithful port:

Upstream counts the wrong thing. `sum(1 for e in (True for entry in Transport.link_table if
entry[IDX_LT_VALIDATED]))` (`Transport.py:3215`) iterates a dict, so `entry` is a link ID and
`entry[7]` is that ID's eighth byte rather than the validated flag. The expression reports
roughly 255 of every 256 table entries as active however many the relay validated.

Counting the entries upstream meant to count needs a `validated` flag, and that flag is only
accurate where the proof signature is checked. This port forwards a relayed
link-request proof without validating it, so it has nowhere to set the flag. Adding
the validation is a change to what a relay forwards, and it belongs in its own change with its
own interop run. See the note below.

Python's `rnstatus` wraps the query in `try/except` and the unknown-verb path already answers
`nil`, so a Python peer querying a Swift daemon omits the "(N active)" suffix rather than
failing.

### Known gap: relayed link-request proofs aren't validated

Python validates the signature on every link-request proof it relays and, on failure, drops
the proof and raises a protocol violation (`Transport.py:2666-2669`). It also requires the
proof to arrive on the link's next-hop interface specifically. This port forwards any
well-formed proof whose link ID is in the table, from either side. Link endpoints do validate,
so a forged proof can't establish a link. The gap is that a Swift transport node relays it
instead of dropping and counting it. Present since 1.4.2, and unchanged here.

`Reticulum.rnsProtocolVersion` stays at 1.4.2.

## [1.11.0] - the Python `rnstatus` couldn't display a Swift daemon at all

`rnstatus` reads most of the interface-stats dictionary defensively, guarding each lookup
with `if "key" in ifstat`. It doesn't guard `ifstat["txdrp"]` (`rnstatus.py:495`), and the
`if "bitrate" in ifstat` on the very next line is what marks that as an upstream oversight
rather than a contract. This port emitted no such key, so the reference status tool raised
`KeyError` partway through rendering and printed nothing further:

```
 Shared Instance[38911]
    Status    : Up
    Serving   : 0 programs
Traceback (most recent call last):
  File ".../RNS/Utilities/rnstatus.py", line 495, in program_setup
    if ifstat["txdrp"]:
KeyError: 'txdrp'
```

Twenty-two of the keys Python emits unconditionally were missing. `rnstatus -j` serialises
the dictionary with `json.dumps`, which preserves insertion order, so their positions are
part of the output contract too: `mtu` belongs between `type` and `rxb`, and each burst
counter interleaves with its own pair rather than appending at the end. The payload now
carries all fifty-two keys in Python's order, verified by pointing the real Python 1.5.2
`rnstatus` at a Swift `rnsd`.

### The counters behind the new keys

A key that's emitted but never incremented reports a wrong answer rather than a missing
one: an operator reading `protocol_violations: 0` concludes the interface has seen no
malformed traffic. So each new counter sits on the site that already makes the decision
it reports.

- **Announce and path-request byte and frame totals** (`arxb`, `atxb`, `arxc`, `atxc`,
  `prxb`, `ptxb`, `prxc`, `ptxc`). Python bumps these in the same four methods that append
  to the frequency deques (`Interface.py:302-323`), so an event and its count can't drift
  apart. `InterfaceFreqTracker` now does both under one lock acquisition, and the five
  production notification sites pass the frame's real byte count.
- **Announce and path-request rates** (`arxs`, `atxs`, `prxs`, `ptxs`). These are the
  derivative of the preceding totals, computed in the same pass that already produces `rxs` and
  `txs` (`Transport.py:605-640`). A hardcoded zero would have contradicted the `arxb` total
  published beside it.
- **`protocol_violations` and `ifac_violations`**, wired at the four inbound checks that
  already reject a frame: a failed IFAC unwrap, a frame past the interface MTU, a packet
  that fails to unpack, and an oversized announce.
- **`packet_filter_hits`**, wired to the `filterAndRecord` guard in `handleIncoming`.
  That's this port's live filter. The public `packetFilter` covers only the hashlist
  branch and no production path calls it, so counting there would have left the key at
  zero forever.

`burst_count` and `pr_burst_count` report `nil`, matching the base-class properties Python
returns for every interface except a Backbone *server* (`Interface.py:341,344`), which this
port doesn't implement. `txdrp`, `txdrb`, `txstalled` and `txbuffered` report zero and
false: Python mutates them only from the `TransmitBuffer` dataplane in `LocalInterface` and
`BackboneInterface`, which this port doesn't carry.

`Reticulum.rnsProtocolVersion` stays at 1.4.2. This closes one 1.5.2 gap, not all of them.

## [1.10.3]

### Regressions from the same day's releases, found by the post-release audit

- **The RNode redial loop decided success from state it couldn't yet have.** 1.10.1 made
  `start()` asynchronous; the redial predicate still read `isOnline` on the next line, so it
  always saw `false` and always fired a second, spurious bring-up over a radio that had
  already recovered. `resetRadioState()` wiped the validated parameters mid-flight while
  `isOnline` was still true. Both RNode interfaces now wait for the outcome the attempt
  produced.
- **A config-constructed `RNodeMultiInterface` transmitted nothing.** 1.10.0 began
  registering the parent object with `Transport`, and the parent's `send(_:)` was an empty
  body, so all outbound traffic was lost silently: the `bugs/013` defect again, in the change that
  closed `bugs/031`. Both `send` bodies now have a real transmit path.
- **`Reticulum.version` reported 1.9.0 from a 1.10.2 build** in every `rn*` tool, `--version`
  and the RetiOS About screen. Now pinned to this file's newest released heading by a test
  that reads the file, because all six existing version tests interpolate the constant
  they check, so none can fail.

## [1.10.2] - every idle low-RTT initiator link died after ten seconds

`Link.watchdogMaxSleep = 5` was declared and never used; its only reference in the whole
package was a test asserting its value. Python clamps every watchdog sleep to it
(`RNS/Link.py:775`), so a status change is observed within five seconds no matter what the
previous state scheduled. Without the clamp, a link that established scheduled its next tick at
`requestTime + establishmentTimeout` (~10.4 s) and slept straight through the window in which
the initiator's keepalive was due (the interval floors at 5 s). No keepalive was ever sent, so
the first tick after establishment found the link idle past `stale_time` and tore it down
immediately.

Every idle initiator link on a low-RTT path therefore died at about ten seconds. It surfaced as
`bugs/034`, intermittent RRC chat-message loss, because the receiver's link expired in the gap
between joining a room and the hub's fan-out, and the failure looked like message loss rather
than link loss. The Go hub independently stale-closed both Swift clients at ~17 s idle, having
received no keepalive from either.

Three Python behaviours were missing alongside the clamp, and are ported with it:

- The keepalive goes out before the stale check (`RNS/Link.py:749-751`), so a link crossing
  `stale_time` still probes its peer instead of being abandoned unasked.
- Crossing `stale_time` marks the link stale and schedules a grace tick
  (`rtt * KEEPALIVE_TIMEOUT_FACTOR + STALE_GRACE`, `:753-755`) rather than tearing down on the
  spot; only the tick that follows tears down.
- Inbound traffic on a stale link recovers it to active (`:939`). The port dropped all
  inbound on a non-active link, so a link that went stale could never come back.

A stale link now also emits `LINKCLOSE` on teardown, as Python does for every status but pending
and closed, so the peer doesn't wait for its own timeout.

The defect predates the initial public release. The `bugs/034` investigation found it, not a
failing test.

## [1.10.1] - the RNode bring-up must not block its caller's thread

1.10.0's bring-up gate (`bugs/057`) waited for the device's detect response on the thread that
called `start()`. That's safe for a config-file interface, but deadlocks for the port's only
real BLE transport: `RNodeScannerController` hands `CBCentralManager` one serial queue and calls
`start()` from `onGATTReady`, which arrives on it, so every subsequent delegate callback,
including the `didUpdateValueFor` that sets `detected`, is queued behind the wait. The wait
could only time out, close the transport, and leave the interface offline for good.

`start()` now performs open and detect and returns; the rest of the sequence runs on a queue the
interface owns, which by construction is never a transport's delivery queue. A caller that wants
the reference's synchronous `__init__` semantics, such as `rnsd` bringing up a config-file radio, calls
the new `waitUntilOnline(timeout:)` explicitly, and `synthesizeInterfaces` does. Same shape for
`RNodeMultiInterface`.

The `bugs/057` fix broke the rule `bugs/058` records: a component must
not depend on a scheduling property its callers can't be relied on to have.

## [1.10.0] - interface construction, bring-up, and device loss

### Every documented interface type constructs from a config file (`bugs/031`)

`RNodeInterface`, `KISSInterface`, `AX25KISSInterface` and `I2PInterface` fell through
`synthesizeInterfaces` to `iface = nil` with no throw or log, so an operator who uncommented a
documented radio block got a daemon that started, reported healthy, and had no radio.

The four types construct through `InterfaceTransportFactories`: device strings resolve
through per-platform factory registrations, so the construction switch carries no platform
conditionals and the split (serial on macOS, BLE from the application, embedded i2pd
everywhere) is expressed as which factories are registered. The unavailable path throws naming
the family, the device string and where to register support; a missing or out-of-range radio
parameter throws per the reference's `validcfg` gates, and the propagated throw is this port's
`RNS.panic()`. Absent *hardware* isn't a construction failure: transports open at `start()`,
so a discovery-written entry with an unfilled `port =` constructs and fails at bring-up with a
real cause, matching the reference's retry posture.

Ships the package's first concrete serial transport (`POSIXSerialPort`, termios, macOS), the
serial-backed `RNodeTransport` adapter, RNode station identification
(`id_callsign`/`id_interval`, the reference's `first_tx` machinery), and all 18 previously
unread interface-block keys, including `device`, which now binds the named network device's
address on UDP and TCP server instead of the wildcard. An unknown interface type is a loud
error naming the type, matching the current reference's external-module miss
(`Reticulum.py:1055-1061`); it no longer vanishes.

New storage inventory entry: `storage/i2p` (`I2PInterface.py:90-91`), the embedded daemon's
data directory when a config block constructs the interface.

**The rest of the types followed.** `SerialInterface`, `RNodeMultiInterface` and
`WeaveInterface` construct too. Weave was the worst case, because this port's own
discovery emits `type = WeaveInterface` entries its config path then rejected. The config
parser gained configobj's third section level: a `[[[sub]]]` line begins with `[[` and ends
with `]]`, so every RNodeMulti radio row had been leaking out as a *top-level* interface named
`[sub]` with type Unknown. `PipeInterface` keeps taking the loud unknown-type path by
documented design (POSIX subprocess pipes, no mobile use case), now pinned by a test.

### An RNode reports online only after a validated bring-up

`start()` was `open(); isOnline = true`, with `detect`, `initRadio` and `validateRadioState`
called only from tests. A host-mode RNode was
therefore never sent `CMD_FREQUENCY`/…/`CMD_RADIO_STATE ON`: its radio stayed off while
`rnstatus` reported the interface Up and Transport routed packets into it. `start()` now runs
the reference's `configure_device` gate (`RNodeInterface.py:424-467`): detect, bounded wait,
`initRadio`, validate the echoed parameters, and only then online. Any failure closes the
transport and stays offline. `RNodeMultiInterface` gets the same gate. `validateRadioState`
now `None`-guards only the frequency comparison as the reference does, because guarding all
five made validation vacuously true against a device that answered nothing.

### Serial-family interfaces notice device loss, and redial

Nothing in the port could observe a USB flap: the transport seams had no error surface,
`POSIXSerialPort` discarded device-gone reads and never checked `write()`'s `-1`, and no
serial-family interface went offline except an explicit `stop()`. The interface stayed Up with
growing TX counters while every packet went into a dead descriptor, where a Python node
resumes within ~5 s. Both transport protocols now require `onTransportError`; one shared
reconnect loop serves all five interfaces, re-running the full `start()` (an RNode re-runs its
whole bring-up, because a re-powered modem has lost its configuration); and a failed write
is no longer counted as transmitted bytes.

### Hardware MTU follows bitrate

`optimise_mtu` (`Interface.py:205-217`) had no port, and the class constants were `let`s that
couldn't be recomputed. Swift advertised 262144/1048576 in `LINKREQUEST` MTU signalling where
Python advertises 8192/16384 in the identical topology. The ladder now runs after the
configured bitrate and on every spawned server-side client. `LocalInterface` gains the
`HW_MTU`/`AUTOCONFIGURE_MTU` it never had, which had disabled link-MTU discovery for every
link crossing a Swift shared instance.

### Two attributes that were written but never read, and one never written

- `wants_tunnel`: a TCP or Backbone client never requested tunnel synthesis, so the remote
  transport never rebuilt the paths it held and every reconnect silently lost them. Requested
  on connect, served from the jobs loop.
- `announce_cap`: parsed, validated, written onto the interface, inherited by spawned
  clients, and then every rate computation divided by a hardcoded 2%. Both `AnnounceQueue`
  paths now use the interface's own cap.
- `packetFilter` (`bugs/038`): keyed on the 16-byte truncated hash against a list of
  32-byte full hashes, so "seen" was always false. Reader and writer now share one key.

### Smaller corrections

- The instance-control RPC listener binds loopback instead of the wildcard, matching
  `Reticulum.py:352`. It had been reachable from every network the host was attached to.
- A dialing backbone reports `BackboneClientInterface` in `ifstats["type"]`; it had been
  publishing the Python *listener*'s class name to every consumer keying on that field.
- `prettyshorttime`'s integer-microsecond rounding is recorded as a deliberate divergence with
  the reference's own float-artifact strings captured beside each pinned assertion.

## [1.9.0] - persisted state, and a node that listened to itself

A minor rather than a patch release: **every persisted state file changes name, encoding or
both**, so a config directory written by 1.8.0 or earlier isn't read by this version. See
Upgrading below. The cost is one cold start, and nothing is destroyed.

### Changed: persisted state is now the reference's, byte for byte (`bugs/029`)

A Reticulum config directory is a shared surface the moment `rnsd` can be either
implementation, which is what the RetiOS macOS daemon probe and the interop suite already
assume. Four files diverged from the Python reference in name and encoding for the whole
life of the port, and a fifth wasn't written at all. None of it was visible: the names
resembled the reference's closely enough to read as correct in a directory listing, and
3400 unit tests round-tripped the port's own shape through the port's own codec.

| was | is now | encoding |
|---|---|---|
| `storage/paths.json` | `storage/destination_table` | umsgpack, 8-element entries (`Transport.py:3390-3407`) |
| `storage/known_destinations.json` | `storage/known_destinations` | umsgpack dict → 5-element list (`Identity.py:107,198`) |
| `storage/packet_hashlist` | `storage/packet_hashlist.raw` | raw concatenated 32-byte hashes (`Transport.py:3323`) |
| *(not written)* | `storage/tunnels` | umsgpack, `[tunnel_id, interface_hash, paths, expires]` (`Transport.py:3487`) |
| `storage/cache/announces/<hash>` | unchanged name | umsgpack `[raw, interface_name]` (`Transport.py:2655`) |
| `storage/ratchets/<hash>` | unchanged name | umsgpack `{ratchet, received}` (`Identity.py:424-434`) |

The path table's shape changed as well as its encoding: an entry now references an
announce packet in `storage/cache/announces/` instead of inlining the destination's public
key and ratchet, which are resolved through `known_destinations` and `storage/ratchets/` as
the reference does. Re-encoding the old shape under the reference's name would have produced
a file that looks right and that Python still can't read.

Three fields of the known-destinations entry weren't being persisted at all and now are:
the last-announce time (previously overwritten with "now" on every save, so
`UNUSED_DESTINATION_LINGER` could never expire anything), the last-use time, and the
retention sentinel (so a pinned destination was eligible for the next sweep).

`storage/ratchets/` is the one to note if you run both implementations: the port wrote JSON
where the reference writes msgpack, at the same path under the same filename, and **both
implementations delete what they can't parse there**, so each side was destroying the
other's forward-secrecy state on every switch (`bugs/039`).

### Fixed: the path table now restores (`bugs/041`)

`Reticulum.start()` reads the path table and resolves each entry's interface; `rnsd`
synthesises the configured interfaces *after* `start()` returns. So the restore ran against
an empty interface set and dropped every entry, on every start, under every on-disk format.
A Swift daemon had never restored a path table. Entries whose interface hasn't appeared yet
are now held and installed as interfaces register, with a bounded give-up matching the
reference's outcome for an interface that isn't there.

With only `029` fixed, the daemon writes a correct `destination_table` and still starts with no
paths.

### Fixed: a node acted on its own announces (`bugs/047`)

A transport-enabled neighbour reflects announces back to the node that originated them, by
design: `Transport.outbound`'s broadcast loop (`Transport.py:1197`) has no receiving-interface
exclusion, and the PATHFINDER_R retransmission re-sends with `attached_interface = None`
(`:604-637`). Every node hears its own announces come back, and every node is expected to ignore
them.

The reference ignores them with one test: it looks up `local_destination` in
`destinations_map`, and the entire announce block runs only when that's nil
(`Transport.py:1767-1772`), with the ownership check repeated at the path-table admission test
(`:1806-1807`). This port had no equivalent anywhere in `handleAnnounce`. The one place it
consulted `registeredDestinations` in that path was an ingress-limit exemption, which
made the node more eager to process its own announce.

So a node learned a path to itself, re-cached its own identity from the wire, handed its own
announce to every registered handler, and could relay it onward. For most destination types that
is invisible: a delivery destination re-learning its own stamp cost changes nothing. It became
visible only with a handler that creates state: an LXMF propagation node, which
peers. A lone one, on a mesh with nobody else on it, ended with exactly one peer: itself.

Three existing tests were passing only because the gate was missing; each registered the
destination it then announced to itself, which was never what they were testing. A fourth
asserted "the handler was NOT called" and would have started passing for the gate's reason rather
than the path-response filter's; it's fixed too.

### Fixed: a control listener that reported a bind it didn't achieve (`bugs/040`)

`NWListener` reports bind failures asynchronously through `stateUpdateHandler`. None was set,
so a listener that never bound still logged `RPC server started on port N`, and the caller
discarded the errors that were raised. The daemon then ran normally while `rnstatus`,
`rnpath`, `rnprobe`, `rnid -r` and `rnx` all answered "Couldn't connect to instance control
socket" as if there were no daemon. The failure is
now detected and logged at CRITICAL, naming what has become unreachable.

### Upgrading

**Expect one cold start.** A daemon upgrading past this release meets none of its own
previous state files and starts with an empty path table, no known destinations, and an
empty replay window, relearning them from announces. That's what the reference does on a
fresh install, and what it does for any file it can't find (`Identity.py:238-240`,
`Transport.py:243`).

There is no migration reader. A converter for the port's own earlier formats
would be implementation-specific code, which this change exists to remove, and the reference has no
counterpart to it.

**Three files are left behind as orphans and are safe to delete:**

```
~/.reticulum/storage/paths.json
~/.reticulum/storage/known_destinations.json
~/.reticulum/storage/packet_hashlist
```

They aren't read, written or deleted; whether to remove them is the operator's decision.
Learned peer ratchets under `storage/ratchets/` are
removed as they're encountered, because they sit at a name the reference uses and a Python
daemon deletes them anyway.

Rolling back is symmetric: the reference-format files a rolled-back build leaves behind
become orphans in their turn, and the older build starts empty. No data is destroyed in
either direction.

## [1.8.0] - the bugs/013 defect class: config, transport identity, delivery truth

A minor rather than a patch release, for the same reason 1.7.0 was: `displayName` changes
for eleven more interface types and `Interface.hash` is `fullHash(displayName)`, so
interface identity changes again.

### Corrections to 1.7.0

Two claims in the 1.7.0 notes below were wrong when published. The 2026-07-29 audit
falsified both. They're corrected here.

- **"All config-directory resolution now goes through
  `InstanceConnection.homeDirectory(environment:)`"**: it didn't. One resolver was
  converted; fourteen other sites still reached a platform home API. `rnir` and `rnpkg`
  passed `FileManager.homeDirectoryForCurrentUser` into the config resolver;
  `RNCopyDiskFileSystem.homeDirectoryPath` (which is where `rncp`'s `$HOME/.rncp` identity
  and allow-list come from, and which the same 1.7.0 note describes as a problem) was still
  `NSHomeDirectory()`; and eleven `expandingTildeInPath` sites across `rnid`, `rnpath`,
  `rnstatus`, `rnx` and two library files resolved every user-supplied `~` against the
  account's real home. So the failure the note describes (a utility under a relocated
  `HOME` reading the real `~/.reticulum`, finding the live daemon's identity and
  authenticating to the live daemon) remained reachable through all of them. Fixed below,
  with a structural guard that checks the claim.

- **"Python sets `SO_KEEPALIVE` and the probe timers on every TCP socket it opens … this
  port set none"**: the statement about Python is right, but what shipped covered only the two
  dialing paths. `TCPServerInterface.start()` still passed `.tcp` to `NWListener`, so every
  connection a listening interface accepted took Network.framework's defaults with keepalive
  off, which is the case Python's own `connected_socket` branch exists to handle
  (`TCPInterface.py:241`, `:259-261`, reached from `:591`). Three further sites were also
  never covered. Fixed below.

### Fixed

- **A packet on an MTU-upgraded link couldn't be sent at all** (`bugs/033`). `pack()` capped
  every packet at the global 500-byte MTU. Python carries a per-packet cap and takes it from
  the destination (`self.MTU = destination.mtu` for LINK-typed packets, `Packet.py:153-154`), so
  once MTU discovery raised a link, the resource parts `bugs/016` sizes from that negotiated
  MTU exceeded the global cap and every one of the thirteen interfaces refused to transmit
  them. The sender advertised a resource and then sent nothing; the peer timed out. This is the
  outbound half of `bugs/010`. `Packet.mtu` is now set from the link in `Transport.send`, and
  from the packet's own size in `unpack` so a relay forwards an upgraded link's traffic without
  re-capping it. The interop suite found it. There was no
  package-level test of an over-MDU request response.

- **The path table and the link table routed by interface name** (`bugs/027`). Both stored
  `Interface.name` and resolved it with `first(where:)`, and every connection accepted by one
  `TCPServerInterface` is named `"Client on <server>"` by design (`TCPInterface.py:590`). With
  two clients attached, every route resolved to whichever registered first, regardless of
  which one heard the announce, so traffic went to the wrong peer while the table insisted it
  had a route. Both tables now hold weak references to the interface object, as the reference
  does (`Transport.py:1639`, `:1693`), and keep the name for display only (`Reticulum.py:1532`).
  Persistence stores `Interface.hash` and resolves it through the new
  `Transport.findInterface(fromHash:)`; an entry whose interface is gone isn't persisted
  (`:3374`) and one whose hash resolves to nothing is dropped on load rather than restored
  unroutable. Only the new interop cell found the link-table half: link
  establishment routes through the path table, so a relayed link came up normally and only
  the traffic afterwards was misrouted, which looked like a resource bug.

- **Shutdown never tore links down** (`bugs/028`). `Transport.detachInterfaces()` was a
  faithful port with zero callers, so a node exiting cleanly emitted no `LINK_CLOSE` and every
  peer held the link ACTIVE until its own keepalive watchdog expired, up to 360 s, while the
  sessions on those links hung. `Reticulum.stop()` now calls it
  before `transport.stop()`, because stopped interfaces would emit none of the closes.

- **Discarding an unstarted dispatch source killed the process** (`bugs/032`). A source from
  `DispatchSource.make…Source` begins suspended, and libdispatch traps when a suspended
  object's last reference is released, cancelled or not. `Link.rescheduleWatchdog` and
  `TCPClientInterface.scheduleReconnect` released one after only `cancel()`, on paths reached
  by ordinary link teardown and by a `stop()` landing during a failed dial. `SIGTRAP`, nothing
  thrown or logged. Both now use `DispatchSourceProtocol.cancelUnstarted()`.

- **Link data packets generated no receipt** (`bugs/014`, the transport half). `Transport.send`
  gated receipt creation on `destinationType == .single`, and `Link.send` hardcoded
  `generateReceipt: false`, so nothing above the link could learn whether a packet arrived.
  Receipts are now generated for link packets matching the reference's predicate
  (`Transport.py:1113-1124`), and `Link.receive` routes a context-`.none` PROOF to the
  packet-receipt table when no channel-proof waiter matches.

- **Eleven interface types published a name Python doesn't** (`bugs/022`). `displayName`
  defaulted to the bare configured `name`, and 1.7.0 corrected it for the TCP and UDP
  families by adding per-type overrides, so every type it didn't touch kept the wrong
  shape. Since `Interface.hash` is `fullHash(displayName)` and `rnstatus` filters and hides
  rows by class prefix, each was a different interface identity on the wire than the Python
  interface beside it, and invisible to a class-name filter.

  The default is now the composed `"\(statsTypeName)[\(name)]"`, so a new interface type
  gets the correct shape by declaring nothing. Overrides remain only where the reference
  string is a different shape:

  | | before | after |
  |---|---|---|
  | Serial, KISS, AX25KISS, RNode, RNodeMulti, I2P, Weave | `<name>` | `<Class>[<name>]` |
  | `BackboneInterface` | `<name>` | `BackboneInterface[<name>/<ip>:<port>]` |
  | `RNodeSubInterface` | `<name>` | `<parent name>[<name>]` |
  | `PosixTCPServer` | `<name>[<port>]` | `Shared Instance[<port>]` |
  | `WeaveInterfacePeer` | `WeaveInterfacePeer[01020304]` | `WeaveInterfacePeer[01:02:03:04]` |

  The last two weren't in the audit's list. `PosixTCPServer` built Python's literal
  `"Shared Instance[<port>]"` (`LocalInterface.py:496-498`) out of `name`, so it matched only
  because its one caller happens to pass that string. `WeaveInterfacePeer` published
  undelimited hex where `RNS.hexrep` delimits with `:` (`RNS/__init__.py:176-183`), a
  correct-looking string with a different hash.

  `RNodeSubInterface` gained the `parentInterface` back-reference Python passes into its
  `__init__` (`RNodeMultiInterface.py:939`), assigned when the multi-interface adopts its
  sub-interfaces, since Swift constructs them before the parent exists.

- **A non-connectable I2P interface was never hidden from status output** (`bugs/022`).
  The suppression gate was a faithful port of `rnstatus.py:393-403` and its tests passed, but against
  a hand-built stats dict named `"I2PInterface["`, the string the gate keys on. A
  real interface published its bare configured name, so the prefix never matched and the
  gate suppressed nothing. Fixed by the published-name change above; now asserted from a
  real interface through the rendered output, for any configured name.

- **Sockets this port accepted or listened on took Network.framework's defaults**
  (`bugs/023`). Python configures the socket it accepts as it does the one it dials, so
  direction must not decide whether the options apply. All socket options now come from a
  single `RNSSocketOptions` factory, and a structural test fails if any other file
  constructs them. Six sites were bypassing it:

  - `TCPServerInterface.start()`: the listener, and so every connection accepted from it.
  - `LocalInterface.connect()`: missing the `TCP_NODELAY` Python sets at
    `LocalInterface.py:147`.
  - `TCPClientInterface`: built its own; now delegates.
  - `RPCServer.start()`: `.tcp` on the loopback control listener.
  - `SAMSocket.connect()`: `.tcp`, so a SAM bridge that stopped answering left the I2P peer
    online forever. It now takes Python's **I2P** timing set (`I2P_USER_TIMEOUT` 45,
    `I2P_PROBE_AFTER` 10, `I2P_PROBE_INTERVAL` 9, `I2P_PROBES` 5), selected by
    `i2p_tunneled = True` at `TCPInterface.py:190-194`. This port didn't make that distinction
    before, and the direct-TCP timers would tear down a healthy tunnel.
  - `PosixTCPServer.acceptOne()`: set only `SO_NOSIGPIPE` where Python sets `TCP_NODELAY`
    on every accepted shared-instance socket (`LocalInterface.py:98-100`).

  The last three weren't in the audit's list. The shared-instance option set is
  `TCP_NODELAY` only, matching Python: `LocalClientInterface` calls no `set_timeouts_*`
  on either direction, so enabling keepalive there would exceed the reference.

- **Fourteen sites resolved a home path without honouring `$HOME`** (`bugs/024`). See the
  1.7.0 correction above. `InstanceConnection.expandTilde` is now the single expansion, with
  `posixpath.expanduser`'s semantics including the `rstrip('/')` on the home;
  `RNCopyDiskFileSystem` takes an injected environment. `rncp` already had a correct
  `$HOME`-aware expansion and now delegates to the shared one rather than keeping a second
  copy of the rules. The unset-`HOME` fallback in `InstanceConnection` is the one sanctioned
  exception, and a test pins it at exactly one occurrence.

### Changed

- **Resource part size, and every payload limit on a link, now derive from the negotiated
  per-link MTU** rather than the base constant (`bugs/016`): resource segmentation, channel
  and buffer chunking, and request/response body limits. The receiver derives
  `total_parts = ceil(size / sdu)` itself instead of trusting the advertisement
  (`Resource.py:187`) and surfaces a disagreement at error level. **This is a wire change**: a
  1.8.0 node serving a resource over an upgraded link sizes parts differently from a 1.7.0
  peer. Old-receiver/new-sender works by accident (the old receiver follows the
  advertisement); new-receiver/old-sender now reports the mismatch instead of timing out.
- `Transport.PathEntry` and `Transport.LinkRoute` gain interface references and hand-written
  `==`; the name-only `PathEntry` initialiser still exists but builds an
  unroutable entry, and production code is forbidden from using it by a structural test.
- **Persisted path entries are keyed on `Interface.hash`.** Since that derives from
  `displayName` and eleven display names changed, a daemon upgrading across this release drops
  those paths and relearns them from announces. This mirrors the reference, which drops an
  entry whose interface hash is no longer active rather than misrouting it.
- `Interface.displayName`'s default is the class-qualified form rather than `name`. Any
  downstream conformer that relied on publishing a bare name, including test doubles, publishes
  `TypeName[name]` now.
- `TCPClientInterface.tcpOptions()` / `.tcpParameters` and `BackboneInterface`'s equivalents
  are removed; use `RNSSocketOptions`.
- `RNCopyDiskFileSystem.init()` gains an `environment:` parameter (defaulted, so existing
  callers are unaffected).

## [1.7.0] - TCP interface naming, reconnection, and keepalive

A minor rather than a patch release: the fixes add public API (`reconnectWait`,
`maxReconnectTries`, `bindIP`, `HDLC.FrameDecoder.reset()`) and change what every TCP and
UDP interface calls itself, and therefore its `Interface.hash`, which is
`fullHash(displayName)`.

### Fixed

- **Configured TCP interfaces were invisible to `rnstatus`** (`bugs/013`).
  `TCPClientInterface.displayName` emitted `TCPInterface[Client on <host>:<port>]` for
  every client. In Python that form belongs only to a server-spawned client, whose
  `name` is `"Client on "+servername` (`TCPInterface.py:590`), and
  `rnstatus` hides every interface whose name starts with `TCPInterface[Client`
  (`rnstatus.py:397`), because those are per-connection sub-interfaces rather than
  anything an operator configured. So every interface from a config file was filtered out
  of every status report, by Python's `rnstatus` and this port's alike, while being online
  and passing traffic the whole time.

  The names now follow Python's `__str__` exactly:

  | | before | after (Python: `TCPInterface.py:456`, `:680`) |
  |---|---|---|
  | configured client | `TCPInterface[Client on 1.2.3.4:4242]` | `TCPInterface[<name>/1.2.3.4:4242]` |
  | listener | `TCPInterface[Server on 0.0.0.0:4242]` | `TCPServerInterface[<name>/<bind_ip>:4242]` |
  | spawned client | `TCPInterface[Client on <name>[client-N]]` | `TCPInterface[Client on <name>/<peer_ip>:<peer_port>]` |

  `Interface.hash` is `fullHash(displayName)`, so this also aligns interface identity with
  a Python daemon on the same network. Previously the two disagreed for every TCP
  interface. `TCPServerInterface` gained a `bindIP` (default `0.0.0.0`), and interface
  synthesis now reads `listen_ip` for it.

- **`TCPClientInterface` never reconnected** (`bugs/013`). It dialed once from `start()`;
  on peer FIN the receive loop set `isOnline = false` and returned without a log line, a
  `cancel()` or a redial. A peer that accepts and immediately hangs up (ordinary churn on
  the public transit nodes) took the node permanently offline with nothing in the log,
  while the dead connection sat in `CLOSE_WAIT` for the life of the process. Python has
  retried since forever (`RECONNECT_WAIT = 5`, `RECONNECT_MAX_TRIES = None`,
  `TCPInterface.py:270-293`), and every other reconnecting interface in this port already
  did too.

  Adds `reconnectWait` (default 5 seconds) and `maxReconnectTries` (default nil = unlimited,
  config key `max_reconnect_tries`), cancels the superseded connection before each redial,
  and logs Python's `Reconnected socket for …` and `Max reconnection attempts reached for …`.
  `.waiting` is no longer swallowed: a refused peer is retried on Python's clock instead of
  silently inside `NWConnection`.

- **No TCP keepalive on the dialing interfaces.** *(Corrected in 1.8.0: this covered the
  two dialing paths only; the listener and three other sites still took framework defaults.)*
  Python sets `SO_KEEPALIVE` and the probe
  timers on every TCP socket it opens (`TCPInterface.set_timeouts_osx` /
  `set_timeouts_linux`, `BackboneInterface.py:655`); this port set none, because
  `NWConnection(to:using: .tcp)` takes Network.framework's defaults and those have keepalive
  off. A peer that vanished without sending FIN (a machine that slept, a NAT that dropped
  the mapping, a peer that was hard-killed) therefore left the connection `.ready` forever:
  no event fired, the interface kept reporting `Up`, and everything sent through it was
  silently discarded. Reported as "RetiOS doesn't reconnect to the mesh after the laptop
  sleeps", and the reason the reconnect fix above couldn't cover that case on its own: nothing
  ever triggered it.

  The values live in `TCPClientInterface.tcpOptions()`, separately from the `NWParameters`
  built around them, because that object is the only place they can be read back at all:
  `NWParameters.defaultProtocolStack.transportProtocol` returns a different
  `NWProtocolTCP.Options` instance than the one passed to `NWParameters(tls:tcp:)` (`===`
  is false on every OS tested), and on macOS 14 that re-wrapped instance reports framework
  defaults rather than the configured values. Network.framework publishes no getters for TCP
  options at the C level either, so no readback anywhere is authoritative. The tests
  therefore assert the object this port constructs and hands over, and additionally verify
  the round trip through `NWParameters` on platforms where a control value proves the
  readback can be trusted.

  `TCPClientInterface` and `BackboneInterface` now dial with Python's values:
  `keepaliveIdle = 5`, `keepaliveInterval = 2`, `keepaliveCount = 12`,
  `connectionDropTime = 24`, and `noDelay = true` (`TCP_NODELAY`, which Python sets on every
  socket on both platforms).

- **Swift utilities ignored `$HOME`.** *(Corrected in 1.8.0: "all config-directory
  resolution" was one resolver; fourteen other sites still reached a platform home API,
  including the `rncp` allow-list this very note describes.)*
  Python expands `~` with `os.path.expanduser`, which
  returns `$HOME` when it's set; `NSHomeDirectory()` (and
  `FileManager.homeDirectoryForCurrentUser`, which `rnsd` used) always reports the
  account's real home on macOS. A utility launched with `HOME` pointed at a sandbox
  therefore read and wrote the developer's actual `~/.reticulum`, picked up the real
  transport identity, and could authenticate to the real daemon on 37428. Utilities that
  keep state in `$HOME` directly (`rncp`'s `$HOME/.rncp` identity and allow-list) wrote to
  the developer's real files. All config-directory resolution now goes through
  `InstanceConnection.homeDirectory(environment:)`.

- **`UDPInterface` hardcoded `0.0.0.0` as its bind address** instead of reporting the
  configured `listen_ip`, as Python does (`UDPInterface.py:63`, `:131-132`), so a
  loopback-bound interface published a different name, and a different `Interface.hash`,
  than the Python interface beside it. Gained a `bindIP`, which synthesis now populates.

- **A server-spawned client published `type = "TCPServerClientInterface"`**, which isn't an
  RNS interface class. Python builds a plain `TCPClientInterface` from the accepted socket
  (`TCPInterface.py:591`), so `type` now says that.

- `HDLC.FrameDecoder.reset()` drops a partially received frame, so a half-decoded frame
  can't be prepended to the first bytes of a reconnected session.

## [1.6.0] - the `rn*` command-line utilities

Ports of the tools in `RNS/Utilities`, each split into a testable library type under
`Sources/ReticulumSwift/Utilities/` and a thin executable target that only parses
arguments, prints, and sets an exit code. No SPM dependency was added; the `argparse`
subset the tools need is implemented in-package.

Every claim below was checked against the installed Python tools, not against the
reference source alone: help text and error pages byte-for-byte, live rendering against a
running daemon, and, for the payload fixes, a Swift `rnsd` on isolated ports driven by
the real Python `rnstatus` and `rnpath`.

### Added

- `rnstatus`: interface and transport status, JSON mode, sorting and filtering,
  monitor mode, and remote status over a management link.
- `rnpath`: path table, announce-rate table, path requests, drop path / all-via /
  announce queues, and blackhole listing and management.
- `rnprobe`: probe a destination and report round-trip time and physical-layer stats.
- `rncp`: authenticated file transfer over the Resource API, both directions,
  including fetch mode.
- `rnid`: identity generation, import/export, RSG signatures, signed messages, ASCII
  armour, and chunked file encryption and decryption.
- `rnx`: remote command execution. The listener half executes commands and is
  macOS-only.
- `rnsd`: brought to parity with `rnsd.py`: service mode, log destinations, verbosity
  arithmetic, and `--exampleconfig` (byte-identical, 14,960 bytes).
- `rnir`, `rnpkg`: the two placeholder tools, which only bring up an instance.

Supporting API:

- `InstanceConnection`: resolves the config directory the way Python does, then either
  becomes the shared instance, attaches to a running one as a local client, or runs
  standalone. The Swift equivalent of `RNS.Reticulum(require_shared_instance=…)` plus the
  `is_connected_to_shared_instance` branch.
- `RPCClient`: client for the instance-control channel, counterpart to `RPCServer`.
- `MultiprocessingAuth`: CPython's `multiprocessing.connection` handshake, both the
  pre-3.12 and 3.12+ generations.
- `ArgumentParser`: the `argparse` subset the utilities need, including `allow_abbrev`.
- `UtilityFormatting`: the utilities' own `size_str` / `speed_str` / `pretty_date`, which
  differ from the `RNSUtilities` helpers in ways that show up in output.
- `InterfaceStatsPayload`: the `get_interface_stats()` dictionary, shared by the RPC
  server, the `/status` request handler, and `rnstatus` running in-process.
- `Interface.statsTypeName` / `statsShortName`: what a Python peer should be told this
  interface is called.
- `MsgPack.Value` scalar accessors (`asInt`, `asDouble`, `asString`, `asData`, `asBool`,
  `asArray`, `asDictionary`, `isNil`) are now public.
- `ReticulumConfig` parses `shared_instance_port` and `instance_control_port`.

### Fixed

These are interop defects that predate the utilities: Swift produced something a Python
client indexes directly, so the Python side raised rather than degrading.

- **Instance-control authentication rejected CPython 3.12 and newer.** `RPCServer` only
  implemented the legacy handshake (a 20-byte challenge answered with a bare HMAC-MD5
  digest) and hard-rejected anything that wasn't exactly `#CHALLENGE#` plus 20 bytes.
  CPython 3.12 changed the format to `{digest}` plus 40 random bytes, with the MAC covering
  the whole prefixed message, so a modern `rnstatus` or `rnpath` couldn't authenticate
  against a Swift `rnsd` at all. Both generations now work in both directions.
- **Blackhole source files were written as JSON where Python writes msgpack.** Python's
  `reload_blackhole` unpacks each file with msgpack, so it couldn't read a Swift-written
  list, and Swift silently ignored every list Python published.
- **`Transport.isConnectedToSharedInstance` was never assigned.** It was declared and read
  in three places but set nowhere, so it was false in every process. A stack attached as a
  local client therefore redid work the shared instance had already done: `filterAndRecord`
  re-ran the HEADER_2 transport-id filter and dropped packets that had been forwarded to
  us, `shouldApplyDelta` applied the local hops delta a second time, and `rnprobe` took the
  standalone branch and never reported RSSI, SNR, or Link Quality.
- **`blackholed_identities` returned `{hash: true}`.** Python returns the entry dictionary
  `{"source", "until", "reason"}` verbatim, and `rnpath -b` reads all three fields.
- **The `/path` remote-management handler dropped keys.** `timestamp` and `interface` were
  missing from table entries, `blocked_until` and `timestamps` from rate entries, though
  `rnpath` prints `path["interface"]` and derives the announce rate from
  `entry["timestamps"]`. It also ignored the `max_hops` element of the request.
- **The `/status` remote-management handler returned a summary.** Python's
  `remote_status_handler` appends `get_interface_stats()` verbatim; this returned a list of
  `{name, rxb, txb}`, leaving `rnstatus -R` with nothing to read.
- **`ifac_signature` reported the IFAC key.** Python reports
  `ifac_identity.sign(full_hash(ifac_key))`, different bytes whose last five `rnstatus`
  prints as the network's "Access" fingerprint. A Swift node and a Python node on the same
  IFAC network displayed different access codes.
- **`drop:path` over RPC returned nil** instead of the bool from `expire_path`, which
  `rnpath` uses to choose between `Path to … was dropped` and `No path known`.
- **Interface `type` and `short_name` published Swift class names.** A Python client saw
  `PosixTCPServer` where a Python daemon reports `LocalServerInterface`, and would have seen
  `LocalInterface` for what Python calls `LocalClientInterface`; `short_name` reported
  `Shared Instance` where Python hardcodes `Reticulum`.
- **Per-interface key order in the stats payload didn't match Python's.** `rnstatus -j`
  serialises with `json.dumps`, which preserves insertion order, so the order is part of the
  `-j` output contract. `announce_queue` was also emitted unconditionally, where Python
  creates the attribute lazily and `rnstatus` branches on its presence.
- **`ResourceTransfer.onProgress` was never invoked**, so every progress readout sat at 0%.
- **`Link.handleIncomingRequestResource` unwrapped the request payload only for `.bytes`**
  and dropped the raw value, breaking large requests from Python peers.
- **`argparse` behaviour across all nine tools.** `allow_abbrev` is an `argparse` default
  that none of the RNS utilities disable, but only `rnsd` implemented it, so eight tools
  rejected `--conf` and `--vers`. Unrecognized options were reported in the singular where
  `argparse` always uses the plural; options were named by the spelling typed rather than
  by every spelling (`argument -s:` instead of `argument -s/--sort:`); `rnstatus` printed no
  usage block at all and `rnid` printed its entire help text where `argparse` prints four
  lines of usage and one of error; and `rnstatus -w`, `rnstatus -I`, `rncp -w` and `rncp -b`
  accepted non-numeric values and silently fell back to defaults.
- **`rnpath` couldn't be interrupted.** `signal(SIGINT, SIG_IGN)` disabled the default
  terminate action while the `DispatchSource` meant to replace it was scheduled on the main
  queue, which `rnpath`'s blocking wait never services, so Ctrl-C did nothing.
- **A short option's value may be attached to it.** `argparse` accepts `-s16` as `-s 16`,
  and accepts it at the end of a bundle (`-vvs16` is verbose twice plus size 16). The
  in-package parser only understood bundles of pure flags, so every attached value was
  rejected as an unrecognized argument, exit 2, across `rnprobe -s`/`-n`, `rnpath -m`/`-w`,
  `rncp -b`, `rnx -w` and `rnstatus -w`. A cluster now resolves left to right and the first
  value-taking option in it claims the remainder of the token, which is `argparse`'s rule.
- **`--help` and `--version` are reached by abbreviation.** `rnprobe` scans `argv` for those
  two before parsing, to reproduce `argparse` firing their actions the moment it reaches
  them. The scan compared exact tokens, so `--hel` and `--vers` (both unambiguous, both
  expanded by `allow_abbrev`) fell through to the ordinary parse and took a different code
  path entirely, printing the help page in place of the version.
- **`rnsd --exampleconfig` was 25 lines short of Python's.** RNS 1.4.1 added
  `default_gravity`, `autoconnect_interface_mode`, `autoconnect_announces_to_internal` and
  `autoconnect_interface_gravity` to `__example_rns_config__`. This blob is a document users
  copy verbatim, so it's compared byte for byte and is identical again (15663 bytes).
- **`interface_stats` was missing RNS 1.4.1's `gravity` and `announces_to_internal`.** Both
  are appended after `mode`, exactly where Python emits them: `rnstatus -j` serialises the
  dictionary in insertion order, so position is part of the contract, and Python's own
  `rnstatus` sorts interfaces by `gravity` when the key is present.

### RNS 1.4.2

Audited, no port required: `rnsProtocolVersion` moves to `1.4.2` on that basis rather than
on a changeset. The release is three core diffs against 1.4.1 plus `rnsh`, which isn't
ported:

- `Transport.py:3126` began skipping offline interfaces when fanning a recursive path
  request out. Every fan-out loop here already filtered on `isOnline`, so the port was
  already ahead of Python. Now pinned by a test.
- `Transport.py:1841` moved a gravity-replacement log line from `LOG_DEBUG` to
  `LOG_PATHING`. This port doesn't emit that line.
- `Discovery.py` began caching the blackholed identity set for 60 s inside
  `list_discovered_interfaces`. Python pays an RPC round-trip to the shared instance per
  `is_blackholed` call; here it's a dictionary lookup under a lock, so the cache would buy
  nothing and would delay a fresh blackhole by up to a minute. It isn't adopted,
  and a test pins that a blackhole takes effect at once.

### Known divergences

- **Failure exit codes reach the shell here and don't in Python.** Once a Python utility
  has started a stack, the code it asks for is discarded and the process exits 0. The cause
  is `Reticulum.exit_handler`, registered with `atexit` (`Reticulum.py:369`): isolated by
  unregistering it, after which the very same `sys.exit(2)` exits 2. It applies to every
  post-stack exit in every tool (`rnstatus`'s `exit(2)` on `Could not get RNS status`,
  `rnpath`'s `exit(1)` and `exit(20)`), so `rnstatus; echo $?` reports success when the
  status was never fetched. Matching that would mean no Swift utility could signal failure
  to a script either, so the codes each tool's own source asks for are used instead.
  `argparse` errors agree exactly (exit 2), because those are raised before the stack
  starts.
- **`--version` reports this port's release**, not the RNS protocol version it's
  wire-compatible with. All nine tools answer identically.
- **`rnprobe`'s spinner is gated on a TTY**, where Python writes backspaces and raw glyphs
  unconditionally and makes redirected output unusable for scripting.
- **A Swift shared instance doesn't enumerate a per-client interface entry.** Python
  creates a `LocalClientInterface` object per connected client, which appears in `rnstatus`
  output; Swift's server handles clients internally, so `rnstatus` against a Swift daemon
  lists fewer interfaces. The client count itself is reported correctly.

## [1.5.0] - RNS 1.4.1 parity: interface gravity and dynamic path re-balancing

Brings the port up to Python RNS 1.4.1 (released 2026-07-24). The two headline
features both change how paths are chosen, so a mixed Swift/Python mesh
converges differently than before, in the same direction Python now does.

### Added

- **Interface gravity.** Every interface carries an integer `gravity`
  (default 0, negative values allowed) expressing routing preference. When an
  announce arrives that's the same announce already recorded for a
  destination (same emission timebase, equal or fewer hops), the path now
  moves to the interface with the strictly higher gravity. Configurable per
  interface (`gravity`) and globally (`default_gravity`), and inherited by
  spawned child interfaces (TCP server clients, I2P peers, Weave peers), which
  is essential because the child, not the parent, is what Transport records as
  a path's receiving interface.

  A gravity takeover doesn't reset the path's responsiveness
  state; Python's gravity branch is the one place that omits
  `mark_path_unknown_state`, so a working path keeps its known-good status
  across the swap.
- **Dynamic link path re-balancing.** A link-request proof that arrives over a
  different number of hops than the path table predicted now corrects both
  `Link.expectedHops` and the path table's hop count, once the proof's
  signature has validated. A link request is the first real round-trip to a
  destination, so its proof is the earliest trustworthy hop measurement. Previously
  the port waited for the next announce to converge. Latched by the
  new `Link.rebalanced` timestamp so each link re-balances at most once, and
  gated by `Transport.allowLinkPathRebalance`.
- **`Destination.setMaxRequestSize(_:)`** caps inbound requests served by
  registered handlers. Oversized single-packet requests are dropped before the
  msgpack body is unpacked; oversized requests advertised as a Resource are
  rejected at advertisement time, so nothing transfers at all.
- **`maxResponseSize:` on `Link.request(...)`** caps the response a caller
  accepts, with the same two enforcement points. An over-size response fails the
  receipt (new `RequestReceipt.responseRejected()`) rather than delivering
  truncated data.
- **`announces_to_internal`** per-interface option. Set on the interface an
  announce arrived over, it lets that interface's announces onto internal-mode
  interfaces even when it's itself in boundary mode.
- **Boundary-mode path requests.** Boundary interfaces may now trigger
  recursive path requests, restricted to boundary and gateway peers via the new
  `InterfaceMode.boundarySearchModes`.
- **`autoconnect_interface_mode` / `autoconnect_interface_gravity` /
  `autoconnect_announces_to_internal`** config options, plus `gravity` and
  `announces_to_internal` keys in the interface-stats payload (Python's
  `rnstatus` reads both, and sorts by gravity).

### Fixed

- **Ingress burst control could latch on indefinitely.** Clearing the burst
  flag required 6 samples (`IC_BURST_MIN_SAMPLES`) in a frequency deque that a
  subsiding burst never refills, so the flag could only clear if new
  announces arrived, which is what it was suppressing. It now needs 2
  (`IC_DEQUE_MIN_SAMPLE`), matching the upstream fix.
- **Ingress limiting released one call early.** The call that clears the burst
  flag now still reports "limited"; Python's `return True` sits outside the
  deactivation branch, so only the *following* call passes. Applies to both
  announce and path-request limiting.
- **Egress path-request limiting triggered far too easily**, using the 2-sample
  minimum that merely makes a frequency computable instead of
  `IC_BURST_MIN_SAMPLES` (6), which throttled ordinary discovery bursts.
- **Channel accepted arbitrarily far-future sequence numbers**, letting a peer
  make the receive ring buffer grow on its say-so. Sequences beyond
  `nextRxSequence + WINDOW_MAX` are now dropped.
- **Channel's stale-sequence wraparound test was inverted and used the wrong
  constant** (`SEQ_MODULUS/2` instead of `WINDOW_MAX`), so near the top of the
  sequence space it dropped legitimate wrapped-future frames and accepted
  stale ones.
- **Discovered peers were dialled as `BackboneInterface` on Apple platforms.**
  Upstream excludes Darwin from backbone support, because the client side relies on
  polling semantics that don't hold there, so a discovered
  Backbone/TCPServer peer must be connected as a `TCPClientInterface`. Since
  Darwin is this port's whole target, every discovered peer was taking the
  wrong path.
- **Persisted interface discoveries were never re-checked against the
  blackhole list**, so an identity blackholed after its record was written
  stayed connectable forever. Records lacking a transport or network identity,
  or whose network identity isn't in `interface_discovery_sources`, are now
  pruned too.
- **Config log levels weren't clamped**, so an out-of-range value silently
  fell back to the default instead of saturating. The cap is now 8, matching
  RNS 1.4.1 raising it from 7 so `LOG_EXTREME` is reachable from a config file.

#### Resource progress was never reported

- **`ResourceTransfer.onProgress` was never called from anywhere.** It was
  declared, public, forwarded by `Link.request(progressCallback:)` into
  `RequestReceipt`, and consumed downstream, but nothing invoked it, so every
  progress observer in the stack silently read zero forever. Python fires it for
  each newly accepted part on the receiver and once per outgoing batch on the
  sender; both now do.
- **`progress` measured received parts for senders too**, so a sender reported
  0.0 for an entire transfer and then jumped to 1.0. Python's `get_progress`
  branches on `initiator` and counts parts sent.
- **`RequestReceipt.responseSize` was unreadable mid-transfer.** It's now
  populated from the response advertisement as soon as one arrives, which is the
  only window in which a progress display can use it.

#### Multi-segment (>1 MB) resource transfers were broken end to end

- **The sender stalled after the first segment.** Each segment is a distinct
  Resource with its own hashmap, but the per-segment part-serving cursors
  (`sentMapHashes`, the collision-guard window's lower bound) carried the
  previous segment's progress forward. For a two-segment transfer the search
  window started past the shorter second segment's part count, `handleRequest`
  matched nothing, and zero parts were served.
- **The receiver misparsed every segment after the first.** Metadata rides only
  in segment 1's plaintext, but the advertisement's metadata flag is set on all
  of them; gating on the flag alone made a later segment's first three payload
  bytes read as a metadata length. Now gated on segment index, as Python does.
- **A completed transfer was reported under the wrong advertisement.** The
  concluding callback passed the *first* segment's advertisement while the
  receiver's resource hash had advanced to the last, so a listener matching on
  that hash missed, and the file arrived intact but was discarded as invalid.

#### Other

- **A resource-started observer was handed an unpopulated hash.** The callback
  fired before the advertisement was parsed, so `resourceHash` was still empty.
  Python calls it from inside `Resource.accept`, after the hash is assigned;
  anything keying on that value (LXMF's inbound registry does) collapsed every
  concurrent transfer onto one key.
- **A transport header was stamped on zero-hop paths.** A destination zero hops
  away is directly reachable and must go out as `HEADER_1`, even when a next-hop
  transport ID is on file, which happens in one topology: a shared
  instance's own local clients seen from a sibling client. The stray transport
  header made a Python peer drop the packet, so a Swift client behind a shared
  instance could never open a link to one.
- **`LocalInterface.start()` returned before the connection was usable.**
  `NWConnection` is asynchronous and `send()` discards while offline, so the
  announce every client fires immediately after attaching went nowhere: the
  daemon reported the client as connected while its path table stayed empty.
  `start()` now waits for readiness (up to `connectTimeout`, 5 s) and throws
  `ConnectionError.couldNotConnect` otherwise, matching Python's blocking
  `socket.connect()`.
- **An embedded i2pd crashed the host process at exit.** i2pd's router lives on
  dylib-scope C++ singletons served by its own threads, so any `exit()` that had
  not called `I2PDaemon.stop()` destroyed them underneath live threads, with a
  reproducible `SIGSEGV` in `i2p::tunnel::Tunnels`, and a router that never
  flushed its netDb or dropped its leaseSets. An `atexit` handler registered on
  first start now performs the ordered shutdown.
- **`I2PDaemon` treated process-global state as per-instance.** `C_InitI2P`
  initialises singletons and `C_TerminateI2P` retires them for the life of the
  process, so a second daemon silently reconfigured a running one and a daemon
  started after any stop re-initialised torn-down globals. Both are refused with
  a specific error; `I2PDaemon.isTerminatedForProcess` lets a caller check first.
- **`BackboneInterface` config ignored the `remote`/`port` aliases** that Python
  normalises before constructing the interface, so a config written the
  documented way, including the one RNS's own discovery emits, parsed to
  nothing and the interface was silently skipped.
- **`interface_discovery_sources` was only enforced when pruning stored
  records**, leaving an unauthorised peer discoverable and dialable until the
  next prune. It's now checked at announce reception, as Python does.
- **A split request or response resource delivered only its last segment.**
  Segments 2..N carry the same request/response flags and request ID as segment
  1, so the advertisement dispatch built a fresh transfer for each one. The
  caller received the tail chunk as a successful response. A truncated
  payload fails to decode as the `[request_id, response]` envelope and
  falls back to raw bytes, so this was silent corruption rather than an error,
  on the LXMF propagation-sync and NomadNet file-fetch paths. Continuation
  advertisements are now routed to the transfer holding the earlier segments.
- **A receiver parked between segments adopted unrelated advertisements.** It
  stays registered so the next segment reaches it, but the link hands every
  advertisement to every registered receiver, so a different resource
  advertised in that window was downloaded into the segment buffer and spliced
  into the middle of the delivered payload, bypassing `resourceStrategy` and
  never firing `onResourceStarted`. A transfer now accepts only its own next
  segment.
- **Sender progress was measured per segment**, so a split transfer reported
  0→1 once per segment, reaching 1.0 while still running, then going
  backwards. Python folds the segment position in; the per-segment figure is a
  separate method there (`get_segment_progress`).
- **`LocalInterface.start()` stalled for the full connect timeout when nothing
  was listening.** A refused connection surfaces as `.waiting`, not `.failed`,
  and only `.failed`/`.cancelled` released the caller, so the normal
  standalone launch paid 5 s, serialized ahead of every later interface, on the
  main thread if that's where the caller ran. `.waiting` on the initial connect
  now fails fast, as Python's blocking `socket.connect()` does.
- **A superseded connection could take down its replacement.** After any
  `stop()`/`start()`, the old connection's terminal callback still ran, marked
  the healthy new connection offline and scheduled a reconnect that abandoned
  it uncancelled. That left a leaked socket the shared instance still counted as an
  attached client, and two concurrent receive loops on one HDLC decoder. State
  callbacks now ignore a connection that's no longer the current one.

### Added: public API

`InterfaceMode.init?(configName:)`, `InterfaceMode.defaultGravity`,
`InterfaceMode.boundarySearchModes`, `IngressControlState.icBurstMinSamples`,
`InterfaceDiscovery.isBlackholed`, `Destination.maxRequestSize` /
`setMaxRequestSize(_:)` / `DestinationError.invalidMaxRequestSize`,
`Link.rebalanced`, `LocalInterface.connectTimeout` /
`LocalInterface.ConnectionError`, `I2PDaemon.isTerminatedForProcess`,
`Transport.allowLinkPathRebalance`.

Note for consumers that switch exhaustively over `Destination.DestinationError`:
this minor version adds a case.

### Known limitations

- A Swift shared instance still can't relay between two of its own local
  clients: every client is served by one interface, and both relay paths refuse
  to send back out the interface a packet arrived on. Client-to-client traffic
  across a Python shared instance is unaffected.
- Announces forwarded to local clients pass their hop count through unchanged,
  matching Python's `new_announce.hops = packet.hops`, but Python's value has
  already been incremented on inbound and this port does no inbound increment.
  A destination one hop beyond a Swift shared instance therefore reads as
  directly reachable to a sibling client. Harmless with the default
  `allowLinkPathRebalance` (the first link re-balances and proceeds); with it
  disabled, such a link stays pending.

## [1.4.3] - thread-safe traffic counters and packet-handle state

Data races only, no wire-format or behavioural change. Every reported number is
computed exactly as before; the difference is that reading one no longer races
the thread writing it. Verified with `swift test --sanitize=thread` over the
full suite.

### Fixed

- **Interface traffic counters raced their readers.** `rxBytes` / `txBytes` /
  `rxPackets` / `txPackets` are written from whichever queue an interface's I/O
  runs on (CoreBluetooth's queue for `BLEMeshInterface`, an `NWConnection` queue
  for the TCP/UDP family, a serial read thread for `SerialInterface`) and read
  from another (an app polls them to draw its interface list; `rnstatus`-style
  reporting reads them from the caller's thread). `Int` isn't atomic and
  `counter += 1` is a load-modify-store, so concurrent increments silently lost
  updates and a concurrent read could observe a torn value, which is undefined
  behaviour under the Swift memory model.

  This affected thirteen interfaces. The counters now live in a
  single lock-guarded `InterfaceCounters` type that every interface holds, so
  the next interface added inherits the fix.
  `I2PInterfacePeer` previously took a lock on write only, which left every
  reader racing; it's fixed too.
- **`Link` traffic statistics raced their readers.** `tx` / `rx` / `txBytes` /
  `rxBytes` were written under `stateLock` but exposed as stored properties, so
  a reader on another thread raced every write. Now routed through the same
  guarded counters.
- **`Link.establishmentTimeout` and `Link.onTimeout` raced the watchdog.**
  `Link.initiate` starts the watchdog before returning, so the watchdog thread
  was already reading both by the time the caller assigned them on the very next
  line, which is the normal usage pattern. Both are now guarded by `stateLock`,
  matching how `status` and `teardownReason` already worked.
- **`ChannelPacketHandle.state` raced its readers.** `markDelivered()` /
  `markFailed()` wrote it under a lock, but `state` was a stored property that
  `Channel` polls via `ChannelOutlet.getPacketState` and `Link` filters its proof
  waiters on. Its `deliveredCallback` and `timeoutWork` were likewise assigned
  directly by outlets while the delivery thread cleared them under the lock;
  those now go through guarded setters.
- **`I2PInterface` always reported zero traffic.** It declared all four counters
  but never incremented them: the parent performs no I/O of its own, and every
  byte moves through a dialed or accepted peer. It now sums its peers.
- **`Interface.isOnline` raced its readers.** Every interface flips it from its
  own I/O queue (an `NWConnection` state handler, a CoreBluetooth callback, a
  serial reader) while `Transport` consults it before routing and apps read it
  for every row of an interface list. All 20 declarations across 16 files now
  sit over a lock-guarded `LockedFlag`. Because they became computed
  properties keeping the same access level, all 51 assignment sites are
  unchanged and only the setter is guarded.

### Known remaining race

- **`RNodeInterface` radio telemetry** (`rStatRssi`, `rStatSnr`,
  `rBatteryState`, `rFrequency`, …) is written on the radio read thread and read
  by UI. Deferred, because it's entangled with the radio state
  machine, and verifying a fix needs real RNode hardware. It's also why the
  radio-parameter readout on a connected RNode can show stale values.

## [1.4.2] - bz2 compression on by default; request-timeout fix

### Fixed

- **Compressed Resources from Python peers couldn't be received.**
  `Resource.compressor` defaulted to `NoCompressor`, whose `decompress` returns
  `nil`. Python RNS bz2-compresses any resource-sized payload and sets the
  per-resource `compressed` flag, so every compressed Resource a peer sent (large
  NomadNet pages, large LXMF messages, RRC notices, anything over the link MDU)
  failed to assemble and tore the link down. The default is now `BZip2Compressor`,
  matching Python. On send, a resource is compressed only when bz2
  shrinks it (the `compressed` flag records the choice), so **the wire format is
  unchanged** and stays compatible with every RNS implementation. `StreamDataMessage.compressor`
  (Buffer streams) likewise defaults to `BZip2Compressor`; compression on send
  there remains opt-in per write. Install `NoCompressor()` / `nil` to opt out.
- **A request whose response arrived as a Resource could time out mid-transfer.**
  A link request armed a single fixed-timeout timer that fired `fail("timeout")`
  unconditionally at `sentAt + timeout`; when the response came back as a Resource
  (any multi-KB payload, such as a real NomadNet page), the timer fired while the
  transfer was still in flight and tore the link down. Following Python
  (`RequestReceipt.response_resource_progress`), the request timeout is now
  disarmed the moment the response enters RECEIVING, handing the transfer's
  lifetime to the Resource's own watchdog. A stalled transfer still concludes the
  receipt via the transfer's failure hook. Fixes NomadNet "pages won't load" for
  real pages over slower / multi-hop meshes.

## [1.4.1] - correct the reported library version

### Fixed

- **`Reticulum.version` was stuck at `"0.1.0"`.** The constant was never bumped
  past the initial value, so `rnsd --version` and RetiOS's Settings ▸ About both
  reported "ReticulumSwift 0.1.0" despite the package being released through
  1.4.0. It now reports the real release version. (`version` is informational
  only; it never travels on the wire.)

### Added

- `Reticulum.rnsProtocolVersion`: the Python RNS release whose wire protocol
  this port matches (currently `"1.4.0"`), kept distinct from the library's own
  release `version`. Mirrors Python's single `RNS.__version__` as a parity
  reference.

## [1.4.0] - large link packets, response Resources & RNS 1.4.0 parity

### Fixed

- **Inbound link packets larger than the base MTU were silently dropped.**
  `Packet.pack()` enforces a 500-byte (`Constants.mtu`) transmit cap, and
  `Packet.hashablePart()` computed the packet hash through `pack()`, so hashing
  threw for any packet over 500 B, and `Transport.filterAndRecord()` treated the
  failed hash as a duplicate and dropped the packet before it reached
  `Link.receive`. Because links negotiate their MTU upward (a TCP link commonly
  reaches 8192), a peer legitimately sends single link packets far larger than
  500 B, as a NomadNet node serving any real page does. Every such packet was
  discarded, so browsing NomadNet pages timed out. Packet identity and byte
  accounting are now MTU-independent (new `Packet.packedBytes()`), matching Python
  (`get_hashable_part` slices the already-packed bytes; only `pack()` checks the
  MTU). (bugs/010)
- **Over-MDU request responses sent as Resources used the wrong payload envelope.**
  The responder resourced the bare response value and the initiator delivered it
  un-decoded, so a large response either arrived msgpack-wrapped (Swift↔Swift) or
  timed out (a Python fetcher's `unpackb([id, response])` threw). Both sides now
  use the `[request_id, response]` envelope, identical to the single-packet path, matching
  Python `Link.handle_request` / `response_resource_concluded`. (bugs/011)

### Changed: RNS 1.4.0 parity

- Link keepalive is now sent when either the inbound or the outbound
  direction has been idle for `keepalive` (previously inbound only), so a
  receive-only initiator no longer has its link torn down as stale by the peer.
  The responder rate-limits its `0xFE` keepalive echo (skips it when it has sent
  something within `keepalive`). (RNS commit e64d8150)
- **Default interface-discovery stamp value raised 14 → 16**
  (`DEFAULT_STAMP_VALUE`, RNS commit be36abd8).

### Tests

- Unit: `PacketOversizeMTUTests`, `LinkRequestTests.testLargeResponseViaResource*`,
  updated `KeepaliveTests`. Interop: tri-test `test_nomadnet_get_large` (py/swift
  matrix over a ~2 KB page) closes the blind spot where the suites only ever served
  a 20-byte page.

## [1.0.0] - initial public release

First public release of ReticulumSwift, a from-scratch Swift port of the
[Reticulum Network Stack](https://reticulum.network), wire-compatible with the
Python reference implementation (RNS 1.3.0).

### Highlights

- Cryptography: Curve25519 (X25519 + Ed25519), HMAC-SHA256, HKDF, SHA-256/512
  via CryptoKit; AES-CBC + PKCS#7 via CommonCrypto; Reticulum Token.
- Identity / Destination / Packet / Announce: byte-identical wire format.
- Transport: routing, path table, announce relaying and dedup, ratchet
  rotation/learning, blackholing, announce rate-limiting, multi-hop links.
- Link: full handshake, keepalive, MTU signalling, request/response.
- Resource: segmented transfers with hashmap-windowed retransmit.
- Channel / Buffer: reliable ordered messaging and stream wrappers.
- Interfaces: TCP client/server, UDP, AutoInterface (mDNS), Backbone,
  Local, RNode (+ RNodeMulti), I2P (embedded i2pd), Serial, KISS, AX.25 KISS,
  Weave. (PipeInterface is intentionally out of scope on Apple platforms.)
- `rnsd`: a Reticulum daemon executable, config-compatible with Python's.
- IFAC: deterministic Ed25519, wire-compatible with Python's pure25519.

Covered by 2,145 unit tests (~78% line coverage) plus a live Python↔Swift
interoperability suite.
