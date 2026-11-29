# Network Configuration Service

`netd` applies the single Ethernet profile under
`/cfg/asuro/net`. It waits for registry discovery, reads the
profile through VFS, and watches the registry root for changes to the
selected adapter and network settings. It checks the registry revision
around each read so a concurrent edit cannot mix settings.

The Network section offers Ethernet enable, DHCP, static IPv4 address,
subnet mask, and default gateway. Disabling Ethernet gates traffic at the
network layer and clears the active IPv4 configuration. The physical
carrier can stay up. Check `IFCONFIG` for the active IPv4 state and the
`[netd]` serial message for the profile applied. The default profile
leaves Ethernet disabled. With DHCP off, the service validates the address and
mask before submitting a static configuration. Invalid profiles leave
the current configuration active. The registry also holds the IPv4 TTL,
TCP and UDP defaults, and DNS retry policy.

The service opens the adapter in `/cfg/asuro/net/interface.txt` and reads
its `mac` and `link` files. Its `config` file gates frame I/O.
`netd` applies the live IPv4 configuration and starts or stops
[`dhcpd`](../dhcpd/svc.dhcpd.md) as the profile changes. It watches physical
carrier and TX completion alongside incoming frames and registry changes.
Carrier loss disables frame I/O, clears the active IPv4 configuration,
and revokes DHCP. When carrier returns, the service rereads the saved
profile.

On graceful exit, `netd` disables frame I/O, stops DHCP, closes its
handles, and unmounts the TCP, UDP, ICMP, ARP, IPv4, and DHCP paths.
Unmounting cancels socket waits and closes existing handles. The driver
keeps its own Ethernet endpoints mounted.
See the [network driver](../../driver/net/driver.net.md).

`PING`, `ARP`, `IFCONFIG`, and the TCP commands use VFS. The protocol
units are internal to the network service.

At boot, Ethernet initialization supplies callbacks for frame I/O, MAC
access, and EtherType registration. `netd` passes them to the protocol
layers during initialization. IPv4 initialization supplies callbacks for sending packets and
registering handlers to `netd`. The service passes them to ICMP, TCP, and
UDP during initialization. TCP initialization returns its timer callback
to the service loop. These operations are private to their protocol units.
