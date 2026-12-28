# ``ReticulumSwift``

A Reticulum network stack for Apple platforms.

## Overview

ReticulumSwift is a Swift translation of Python
[Reticulum](https://github.com/markqvist/Reticulum). Create a ``Reticulum``, start
it, and register a ``Destination`` and at least one ``Interface`` on its
``Transport``.

To run a node, start with <doc:RunningLocally>. To change the package, start with
<doc:Architecture>.

## Topics

### Guides

- <doc:RunningLocally>
- <doc:Interfaces>
- <doc:Interoperability>
- <doc:Architecture>

### Stack

- ``Reticulum``
- ``ReticulumConfig``
- ``Transport``

### Addresses and packets

- ``Identity``
- ``Destination``
- ``Packet``
- ``PacketReceipt``
- ``Announce``

### Links and transfers

- ``Link``
- ``ResourceTransfer``
- ``Channel``

### Interface types

- ``Interface``
- ``AutoInterface``
- ``TCPClientInterface``
- ``TCPServerInterface``
- ``UDPInterface``
- ``RNodeInterface``
- ``BLEMeshInterface``
- ``I2PInterface``
