# svc.netd.udp

UDP (User Datagram Protocol) implementation.

## Overview

This unit implements UDP over IPv4 (protocol `$11`). It maintains a 65536-entry port binding table and provides send, bind, and unbind operations. Incoming datagrams are dispatched to the callback registered for the destination port. Checksum calculation uses the standard IPv4 UDP pseudo-header.

## Dependencies

- `driver.net`
- `driver.net.types`
- `driver.net.util`
- `svc.netd.ipv4`
- `syslog`

## Functions and Procedures

### Init
```pascal
procedure Init(const ipv4 : TIPv4Hooks; const link : TEthernetHooks;
               const arp : TARPHooks; settings : PIPv4Configuration);
```
Registers UDP as the handler for IPv4 protocol `$11` and mounts `/dev/net/protocol/udp`.

## VFS

- Open `bind` and read at offset zero with a buffer of at least 29 bytes to reserve an ephemeral port. To reserve an explicit port, open read/write, write a decimal port and optional queue depth, then read the assigned path.
- Each port directory has `rx`, `tx`, and `status`. Reads from `rx` consume one datagram. An empty queue returns zero bytes. A short buffer leaves the datagram queued. Use `AwaitChange` on `rx` to wait for data.
- For TX, capture the `tx` revision before writing. If the write returns `eQueueFull`, wait on that revision and retry the write. The readiness change also wakes writers when the interface goes offline.
- An RX or TX record contains version 1, a zero reserved byte, four IPv4 octets, a big-endian remote port, then the payload. RX carries the source and TX carries the destination. An eight-byte record carries an empty payload.
- Keep `bind`, `rx`, or `tx` open to hold a binding. Closing the last owning handle releases the port, including on process exit. The owner can also delete the port directory. `status` displays dropped datagrams and can be read without holding the port open.

### bind
```pascal
procedure bind(port: uint16; callback: TUDPRecieveCallback);
```
Registers a receive callback for a free UDP port. An existing binding stays active if another caller tries to bind the same port.
The port table checks and installs bindings atomically on the current single-core target. Receive dispatch copies the callback before releasing the table lock.

### unbind
```pascal
procedure unbind(port: uint16);
```
Clears the receive handler for the given port.

### send
```pascal
procedure send(dst_ip: TIPv4Address; src_port, dst_port: uint16; data: pointer; length: uint32);
```
Builds a `TUDPHeader`, computes the checksum using `CalculateChecksum` with the pseudo-header, and transmits through the IPv4 send callback using the shared `/cfg/asuro/net/protocol/ipv4/default-ttl.u8`. The payload limit is 1,472 bytes. An empty payload sends a header-only datagram.

### recv (internal)
Dispatched by IPv4. Checks that the UDP header and declared datagram length fit inside the received IPv4 payload before calling the destination port's receive callback. A header-only datagram passes a zero-byte payload. The packet context is valid for the duration of the callback.

### CalculateChecksum (internal)
Computes the UDP checksum over the pseudo-header (source IP, destination IP, protocol `$11`, UDP length) and the UDP header plus data, with appropriate endian swapping.

## Notes

- The `Ports` array holds one callback pointer per port number (0–65535). Concurrent bindings on the same port are not supported.
- A checksum of zero in the received header disables checksum verification for that datagram (permitted by RFC 768).
