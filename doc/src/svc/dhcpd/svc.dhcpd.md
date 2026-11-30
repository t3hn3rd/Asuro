# svc.dhcpd

`netd` dispatches `/bin/svc/dhcpd` when its Ethernet profile enables DHCP and tracks the returned child PID. The
daemon reads the adapter MAC from `/dev/net/interface/e1000/mac`, binds UDP port 68
through `/dev/net/protocol/udp/bind`, and opens `rx` and `tx` before closing the
allocation handle.

The main loop waits for UDP input or the next protocol deadline. The
protocol unit handles DHCP messages and lease timers. On graceful exit
the daemon attempts to release its lease and closes its VFS handles.
Closing the lease session withdraws the live configuration.

`/dev/net/protocol/dhcp/lease` is an exclusive configuration session for the
current daemon. A write at offset zero starts with version 1,
operation 0 to withdraw or 1 to apply, then the address, netmask, and
gateway as four octets each. An apply record can append DHCP nameservers
as four octets per address. `netd` validates and applies the record.
It revokes the session before replacing the network profile.

`/dev/net/protocol/dhcp/nameservers` exposes the active lease's IPv4 nameservers
one per line. It is read-only and supports `AwaitChange`. A lease
withdrawal clears the list.

`DHCLIENT` writes `1` to `/dev/net/protocol/dhcp/renew` to request a fresh DHCP
session when DHCP is enabled in Settings.
