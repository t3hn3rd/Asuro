# svc.dhcpd.proto

The DHCPv4 client builds messages for UDP port 67 and processes replies
from that port. It validates the BOOTP header, transaction ID, adapter MAC
and option lengths before applying a reply.

The client discovers a server, requests its offer, and publishes an
acknowledged lease through the `netd` lease session. It retries discovery
until a lease is acquired. It owns the renewal, rebinding and expiry
deadlines, using the server's T1 and T2 values when valid. Renewal requests
are directed to the selected server. Rebinding broadcasts a request.
NAK or expiry withdraws the address and returns to discovery.

The protocol unit receives its VFS handles and MAC address from
[svc.dhcpd](svc.dhcpd.md). The daemon passes each datagram and runs timer
work at the deadlines returned by the protocol unit.
