# Network Configuration Service

`netd` applies the single Ethernet profile under
`/cfg/asuro/driver/net/e1000`. It waits for registry discovery, reads the
profile through VFS, and listens to `svc.cfgd:network.*` for changes made
with Settings Apply. It checks the registry revision around the read so a
concurrent edit cannot mix the fields of different profiles.

The Network section offers Ethernet enable, DHCP, static IPv4 address,
subnet mask, and default gateway. Disabling Ethernet gates traffic at the
network layer. The default profile leaves Ethernet disabled. DHCP uses
the existing client. With DHCP off, the service validates the address and
mask before submitting a static configuration. Invalid profiles leave
the current configuration active. DNS remains stored in the profile for
future resolver integration.

The service reads adapter presence through `/dev/net/e1000/mac` and submits
configuration through `/dev/net/e1000/config`. The driver owns the live
configuration and packet handling. See the [network driver](../driver/net/driver.net.md).
