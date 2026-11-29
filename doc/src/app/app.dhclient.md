# app.dhclient

The `DHCLIENT` terminal command requests a fresh DHCP session. It writes
`1` to `/dev/net/protocol/dhcp/renew` and reports whether `netd` accepted the
request. Enable DHCP in Network settings before running the command.

[`dhcpd`](../svc/dhcpd/svc.dhcpd.md) handles discovery and applies the
lease through its configuration session.
