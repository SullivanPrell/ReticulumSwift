"""Prints an encrypted interface discovery announce that InterfaceAnnouncerTests decodes.

Captured with RNS 1.6.2:

    python -I scripts/capture-encrypted-discovery-vectors.py

`InterfaceAnnouncer.get_interface_announce_data` (`Discovery.py:133-255`) seals the packed info
and its stamp to the network identity when `discovery_encrypt` is set. The encryption is
randomized, so only the network identity's private key and one sealed announce are pinned.
"""
import hashlib

import RNS
from RNS import Discovery

network = RNS.Identity.from_bytes(hashlib.sha512(b"rs-25-network").digest())
RNS.Transport.identity = RNS.Identity.from_bytes(hashlib.sha512(b"rs-25-transport").digest())


class Owner:
    identity = RNS.Transport.identity
    network_identity = network

    def has_network_identity(self):
        return True


class TCPServerInterface:
    discovery_stamp_value = 2
    discovery_location = None
    discovery_name = "Python hub"
    discovery_latitude = None
    discovery_longitude = None
    discovery_height = None
    discovery_lxmf_address = None
    discovery_encrypt = True
    discovery_publish_ifac = False
    destination_cost = 0
    pr_cost = 0
    reachable_on = "python.example.net"
    bind_port = 4242


# No Reticulum instance runs here: stub what the announcer reads from one.
RNS.Transport.register_destination = lambda destination: None
RNS.Reticulum._Reticulum__transport_enabled = True
announcer = Discovery.InterfaceAnnouncer(Owner())
data = announcer.get_interface_announce_data(TCPServerInterface())
print("rns", RNS.__version__)
print("network", network.get_private_key().hex())
print("transport_id", RNS.Transport.identity.hash.hex())
print("announce", data.hex())
