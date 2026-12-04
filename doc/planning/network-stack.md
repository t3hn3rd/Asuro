# Network Stack Overhaul

This is a working proposal for the network refactor. The first target is one
E1000 adapter with frame I/O through VFS and protocol processing in a scheduled
process. The interface should accommodate additional adapters and a WASM host
bridge when those are implemented.

## Ownership

| Component | Responsibility |
| --- | --- |
| E1000 link driver | PCI and link setup, interrupts, DMA rings, frame I/O, MAC and link status. |
| `svc.netd` | Interface configuration, packet processing, protocol timers, routes, neighbour state, and TCP and UDP bindings. |
| `svc.dhcpd` | DHCP acquisition, renewal, rebinding, release and expiry. It pushes configuration updates and withdrawals to `netd`. |
| `svc.cfgd` and `regd` | Settings Apply notifications and the saved profile under `/cfg`. |

Ethernet, ARP, IPv4, TCP and UDP become internal units named
`svc.netd.eth`, `svc.netd.arp`, `svc.netd.ipv4`, `svc.netd.tcp` and
`svc.netd.udp`. ICMP can live alongside IPv4. One process owns the protocol
state and calls between those units. Applications use VFS handles to interact
with the stack.

## Link driver contract

### Human-readable configuration and status

Make the VFS usable from Files and a text editor. Use descriptive file names
and plain text for ordinary configuration and status. An operator should be
able to inspect the MAC, link state, local and remote endpoints, and active IP
configuration without a network-specific tool. Use familiar values such as
`up`, `dhcp`, and `192.168.1.20:8080`. Document accepted values, units,
and whether entries are read-only, writable, or actions. Accept the trailing
newline a text editor normally saves.

Saved policy lives under `/cfg`. Status under `/dev/net` reports the active
state. A malformed edit must leave the active configuration intact and
return an error. Where fields must be applied together, stage and validate
the complete edit before changing live state. Opening an entry for inspection
must have no side effects.

Frame and datagram transfers can use binary records, and TCP streams carry
the application's raw bytes. Document the field widths, byte order, and
versioning of binary records so they can be inspected with a hex editor.
Keep binary control formats for operations that need them, such as an atomic
service-to-service update, while exposing a readable view of the result.

Text controls accept a complete value in one write at offset zero. Accept
LF or CRLF at the end, reject embedded NULs and unknown values, and leave
the old state intact on failure. A write of `192.168.1.20:8080` to a connect
control starts one attempt. For settings that must change together, read
the saved fields through `/cfg` and submit them with its existing atomic
Apply flow. Opening files for read or write has no network side effects.

### Frame and link entries

| Entry | Proposed behaviour |
| --- | --- |
| `/dev/net/interface/e1000/mac` | Read the adapter MAC address. |
| `/dev/net/interface/e1000/link` | Read and watch link state. |
| `/dev/net/interface/e1000/rx` | Read one complete Ethernet frame. An empty queue returns zero bytes. A short buffer leaves the frame queued. |
| `/dev/net/interface/e1000/tx` | Write one complete frame. Success means accepted for transmission. A full queue returns `eQueueFull`. |

The driver owns the DMA memory. The initial interface copies frames so VFS
callers can release their buffers once a call completes. An interrupt
acknowledges the device, makes RX completions available, reclaims completed TX
descriptors, and wakes waiters. The driver bounds the work done per interrupt
and returns promptly. Protocol handlers and TX completion waits run in
scheduled context.

Define queue limits, drop counters, and how a TX waiter detects space. Link down
or device removal must wake waiters with a useful status. Choose a stable
interface identity separately from any display name. The E1000 adapter
initially registers as `e1000`.

### Readiness and binary formats

Add `AwaitChanges`, a VFS wait for any of a caller's handles, with the same revision and
absolute-deadline model as `AwaitChange`. The result identifies which handle
woke the caller. The pump checks all its inputs after waking, including any
that became ready at the same time. RX and accept waits are immediately ready
when their queues contain data. For TX backpressure, capture the TX revision
before attempting a write and wait on that revision if the write returns
`eQueueFull`. A full-to-writable transition advances the revision. Handle
closure or device removal wakes the caller with an error.

Start with untagged Ethernet II frames up to 1,514 bytes, excluding the FCS.
Use the VFS transfer length as the frame length. Start with a 1,500-byte
IPv4 MTU and a 1,472-byte UDP payload limit for IPv4 without options.
Oversized messages fail before consuming queue space. The first UDP record
format has eight header bytes, followed by the payload:

| Field | Encoding |
| --- | --- |
| Version | One byte, initially 1 |
| Reserved | One byte, zero |
| Remote IPv4 address | Four octets in address order |
| Remote port | Two bytes, big-endian |

The remote endpoint is the source on RX and the destination on TX. An
eight-byte record represents an empty datagram. Drop the newest frame or
datagram on RX overflow and expose the drop count as text. For the first
implementation, bound the link RX queue to 32 frames and each UDP RX queue
to 16 datagrams. TX capacity follows the hardware ring, with backpressure
reported to callers. Keep the frame, payload and queue limits easy to
reconfigure in their owning components. Measure queue use before tuning
these defaults.

## UDP and TCP through VFS

The stack creates numeric port directories through the allocation files.
Callers cannot create folders directly under the UDP or TCP roots.
A binding belongs to the calling process. Initially use one wildcard IPv4
binding per local port and protocol. Conflicting binds fail. Other
processes can inspect the port listing and status. Ownership is required
to use a binding or its streams.

### Binding through one file

Each protocol exposes one allocation file, `/dev/net/protocol/tcp/bind` or
`/dev/net/protocol/udp/bind`. The first operation on a fresh handle selects the
allocation mode.

| First operation | TCP | UDP |
| --- | --- | --- |
| Read at offset zero | Reserve an ephemeral port for one outbound connection. | Bind an ephemeral port for sending and receiving datagrams. |
| Write at offset zero | Bind the requested port and start listening. The text contains the port and an optional backlog, for example `80` or `80 16`. | Bind the requested port. The text contains the port and an optional receive queue depth, for example `68` or `65530 16`. |

A successful read-first allocation returns the numeric directory as a line
of text, such as `/dev/net/protocol/udp/49152/`. The configurable ephemeral range
starts at 49152–65535. In write-first mode, the write commits the binding.
A subsequent read on the same handle returns its path. A read after a
failed write reports that failure and leaves the handle in write-first mode.

Opening, listing or querying the size of the file has no allocation side
effect. A short read-first buffer or an exhausted range returns an error
without allocating a port. A short read after a successful write leaves the
existing binding intact. Each handle creates at most one binding. Later
reads expose the same path. The allocation handle keeps the port bound.
Open the next owning file before closing it. Closing the last owning
handle releases the binding, subject to TCP port reuse rules. Status
handles are observers. Process exit closes the owned handles.

### UDP

Both modes expose `rx`, `tx` and `status` at the root of the numeric port
directory. An RX record carries one datagram and its source endpoint.
A TX record carries one datagram and its destination endpoint. A valid
zero-length payload still has a record header, so it is distinguishable
from an empty queue. Short reads leave the datagram queued. A single
binding can exchange datagrams with several peers. UDP has no listener,
accept step, or connection subtree.

### TCP

```text
/dev/net/protocol/tcp/bind
/dev/net/protocol/tcp/49152/{connect,status}
/dev/net/protocol/tcp/49152/{rx,tx}                   after the handshake
/dev/net/protocol/tcp/80/{accept,error,status,connections/}
/dev/net/protocol/tcp/80/connections/1/{rx,tx,status}
```

Reading `bind` reserves a port for one outbound connection. The caller
writes the remote endpoint to `connect` to start the handshake. The
port is visible before the SYN is sent, and `rx` and `tx` appear at the
port root when the connection is established. Status distinguishes idle,
connecting, connected, failed and closed.

Writing `80 16` to `/dev/net/protocol/tcp/bind` binds port 80 and starts a listener
with backlog 16. Reading its `accept` file dequeues the next completed
connection, creates its subtree, and returns that path. An empty queue
leaves the caller able to wait for readiness. Reading `error` retrieves
queued listener errors. Accepted connections have their own streams and
status and survive listener closure if held by their own stream or
shutdown handle. The accept handle holds the latest accepted connection
until it closes or another connection is accepted on that handle.

Use status-bearing reads so a live empty stream reports would-block and
peer FIN reports EOF once buffered bytes have been read. TX may accept a
partial write. A text `shutdown` action with value `write` sends FIN after
queued data and leaves RX available. Deleting a connection requests a
graceful close, or cancels a pending handshake. Forced owner exit discards
unread data and aborts the connection. `netd` retains any protocol state
needed to enforce port reuse rules after the process-visible files close.

## Event pump and configuration

`netd` uses `AwaitChanges` to wait on multiple VFS handles for frame
arrivals, TX space, socket requests, link changes and Settings notifications.
The wait also accepts a deadline for protocol timers. It detects readiness
already present at registration and wakes promptly when an input closes.
Bound work per pass so RX traffic cannot starve timers or control requests.

`netd` reads the saved profile after registry discovery and revisits it on
`svc.cfgd:network.*` events. Validate a complete profile before replacing
the active one. Keep live addresses, routes and DNS state separate from the
saved profile.

When DHCP is enabled, `dhcpd` binds UDP port 68 through VFS and uses the
existing client/server wire protocol. It obtains a configuration session for
the interface and pushes all lease updates through that session. `netd`
applies updates from the current session. Switching to static or disabling
the interface revokes the session before changing the active profile.
Closing the DHCP control handle withdraws configuration from that session.
Expiry and renewal timers belong to `dhcpd`.

Process exit releases owned bindings and wakes blocked callers. `netd`
shutdown closes its driver and service handles and makes socket endpoints
unavailable. Define how ports in TCP closing states remain reserved until the
protocol allows reuse. The driver retains DMA buffers until hardware can no
longer reach them.

### DHCP supervision

`netd` starts one `dhcpd` instance for the enabled interface and revokes
its configuration session before requesting a stop. `dhcpd` owns any
lease release it can perform during graceful shutdown. A crash withdraws
that session's configuration when the handle closes. Restarting `netd`
opens a fresh link session, rereads saved policy, and starts a fresh
`dhcpd` if required. Application sockets and leases from the prior session
are discarded. Initial recovery is explicit service restart, with
automatic supervision deferred until there is a service manager.

## DNS service

`dnsd` runs as a service and resolves queries through the UDP VFS
endpoints. Network Settings saves the DNS source and the manual
nameserver list in the registry. The DNS source is independent of IPv4
address configuration. A user can obtain an address through DHCP and
still select manual nameservers.

In automatic mode, `dhcpd` includes the offered nameservers in its lease
update to `netd`. `dnsd` reads and watches `/dev/net/protocol/dhcp/nameservers`.
In manual mode, `dnsd` reads the configured list from the registry.
Settings Apply and live lease changes can update the resolver without a
reboot. A change to the effective nameserver list invalidates cached
answers from the previous list.

Each network service owns its live settings. It reads and watches its
configuration under `/cfg`, and exposes service VFS endpoints for live
changes. Accepted changes through those endpoints are reflected in the
registry. Entries under `/cfg/settings` describe the Settings UI and
point at the service's registry keys. For DNS, applications use the
`dnsd` nameservers endpoint to update the manual list.

The shared lookup tree is mounted at `/dev/net/protocol/dns`. Each domain label is
a directory in reverse order. For example, `site.com` is
`/dev/net/protocol/dns/com/site/@` and `my.site.com` is
`/dev/net/protocol/dns/com/site/my/@`. Any process can create label directories
and the reserved `@` file. Only creation of `@` starts a lookup, and
concurrent callers share the result. Reads can wait with `AwaitChange`
while the lookup is pending. Only `dnsd` can delete entries. On expiry,
it removes `@` so the next creation can refresh the answer.

## Network namespace and saved configuration

Use one selected adapter and one saved network configuration. Per-adapter
profiles can be added when the stack supports more interfaces. The selected
adapter path is stored under `/cfg/asuro/net` alongside the protocol policy.

| Registry key | Purpose |
| --- | --- |
| `/cfg/asuro/net/interface.txt` | Selected adapter VFS path, initially `/dev/net/interface/e1000/`. |
| `/cfg/asuro/net/enabled.bool` | Administrative enable state. |
| `/cfg/asuro/net/protocol/ipv4/address.txt` | Saved static IPv4 address. |
| `/cfg/asuro/net/protocol/ipv4/netmask.txt` | Saved static IPv4 netmask. |
| `/cfg/asuro/net/protocol/ipv4/gateway.txt` | Saved static IPv4 gateway. |
| `/cfg/asuro/net/protocol/dhcp/enabled.bool` | Use DHCP for IPv4 configuration. |
| `/cfg/asuro/net/protocol/dns/automatic.bool` | Use the DHCP lease's nameservers. |
| `/cfg/asuro/net/protocol/dns/nameservers.txt` | Saved manual nameservers. |
| `/cfg/asuro/net/protocol/ipv4/default-ttl.u8` | Initial IPv4 TTL, default 137. |
| `/cfg/asuro/net/protocol/tcp/ephemeral-low.u16` | Lowest TCP ephemeral port, default 49152. |
| `/cfg/asuro/net/protocol/tcp/ephemeral-high.u16` | Highest TCP ephemeral port, default 65535. |
| `/cfg/asuro/net/protocol/tcp/default-listen-backlog.u8` | TCP listen backlog when omitted, default 5. |
| `/cfg/asuro/net/protocol/udp/ephemeral-low.u16` | Lowest UDP ephemeral port, default 49152. |
| `/cfg/asuro/net/protocol/udp/ephemeral-high.u16` | Highest UDP ephemeral port, default 65535. |
| `/cfg/asuro/net/protocol/udp/default-rx-depth.u16` | UDP receive queue depth, default 16 datagrams. |
| `/cfg/asuro/net/protocol/dns/query-timeout-ms.u32` | Timeout per DNS server, default 1000 ms. |
| `/cfg/asuro/net/protocol/dns/max-attempts.u8` | DNS servers attempted per lookup, default 4. |

The target VFS layout puts adapter files under `/dev/net/interface/e1000/`
and service endpoints under `/dev/net/protocol/{ipv4,dhcp,dns,arp,icmp,tcp,udp}`.
`driver.net` derives each adapter path from the driver-supplied name under
`/dev/net/interface/`. The E1000 driver supplies `e1000`. Other drivers
can register their own names while only one adapter is selected for use.

`/dev/net/interfaces` is a read-only list of registered adapters. Each
line contains a space-free adapter name and its absolute directory path,
separated by one space. For example:

```text
e1000 /dev/net/interface/e1000/
```

Clients can use these rows to discover valid values for
`/cfg/asuro/net/interface.txt`. The Settings adapter dropdown and its
text-row parser are tracked separately from this migration.

`netd` opens the selected adapter. Each service owns its live controls,
watches its saved configuration, and persists accepted setting changes.
The Settings catalogue targets the new registry keys. Static addresses
and manual nameservers remain saved while DHCP supplies the active values.

Ship the new keys in the registry seed and have services read those keys
exclusively. This change assumes a fresh VM database and requires no
migration or legacy fallback. A missing or invalid required setting is
reported as a configuration error.

TCP and UDP ephemeral ranges are inclusive. Port ranges and queue
defaults apply to new bindings. Writing only a port to TCP `bind` uses
the configured default listen backlog. Writing a port and backlog
overrides it for that listener.

## WASM compatibility

Native and WASM clients can share the same VFS socket objects. The WASM host
must map guest handles, enforce path and network permissions, and translate
readiness, EOF and errors. Asuro-aware modules can use an Asuro VFS bridge.
Portable socket clients need a host adapter for their socket ABI. Asuro's
current WASI I/O bridge handles standard streams, so general VFS and socket
access are separate milestones.

## Migration and acceptance

1. **Stabilize E1000.** Fix the inclusive RX and TX ring bounds and initialize
   the rings before enabling interrupts. Check descriptor and DMA buffer
   lifetimes, make TX failure observable, and verify VirtualBox traffic.
2. **Introduce link frame queues.** Exchange frames through VFS with IRQ
   handling limited to hardware and queue work. Exercise RX overflow, TX
   saturation, and link transitions.
3. **Move the protocol pump to netd.** Preserve single-adapter operation.
   Verify static IPv4, ARP, ICMP, and existing TCP and UDP behaviour outside
   interrupt context. See the [existing TCP plan](tcp.md).
4. **Expose VFS socket bindings.** Test read-first allocation, write-first
   path readback, and failed writes without ephemeral allocation. Exercise
   UDP datagrams including empty payloads, TCP listen and accept, outbound
   port visibility, short buffers, concurrent bindings, and cleanup after
   forced process exit.
5. **Extract dhcpd.** Verify lease acquisition, renewal, and withdrawal.
   Test disabling DHCP during negotiation, terminating dhcpd, and switching
   to a saved static profile without rebooting.
