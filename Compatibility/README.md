# Compatibility

This package runs the [examples](https://github.com/markqvist/Reticulum/tree/master/Examples)
from the Python reference implementation, unmodified, against ReticulumSwift.

```sh
make compatibility
```

The first run clones the reference at the version in `Reticulum.rnsProtocolVersion`, and
installs the same version of `rns` in a virtual environment under `Compatibility/.build`. To use
copies you already have, set `RNS_REFERENCE` to a checkout and `RNS_PYTHON` to a Python that has
`rns` installed.

## What the tests cover

Each test starts an example in a Python process of its own and types into it, as a person would.
The Swift side calls only the public API.

| Example | Swift client, Python server | Python client, Swift server | Python at both ends, Swift between |
|---|---|---|---|
| `Minimal.py` | ✓ | n/a | n/a |
| `Announce.py` | ✓ | ✓ | ✓ |
| `Broadcast.py` | ✓ | ✓ | ✓ (shared instance) |
| `Echo.py` | ✓ | ✓ | ✓ |
| `Ratchets.py` | ✓ | ✓ | ✓ |
| `Link.py` | ✓ | ✓ | ✓ |
| `Identify.py` | ✓ | ✓ | ✓ |
| `Request.py` | ✓ | ✓ | ✓ |
| `Channel.py` | ✓ | ✓ | ✓ |
| `Buffer.py` | ✓ | ✓ | ✓ |
| `Resource.py` | ✓ | ✓ | ✓ |
| `Speedtest.py` | ✓ | ✓ | ✓ |
| `Filetransfer.py` | ✓ | ✓ | ✓ |

- Where Swift is between two Python programs, it's a transport node they reach over TCP in one run
  and the shared instance they attach to in the other. Reticulum relays a plain broadcast only
  between programs on one instance.
- `ExampleInterface.py` carries `Minimal.py` over a pseudoterminal to a Swift `SerialInterface`.
- Both sides enforce stamps, at a lower cost than the default so that announces don't take
  seconds to send.
