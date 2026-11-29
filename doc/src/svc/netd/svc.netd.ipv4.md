# svc.netd.ipv4

IPv4 packet handling and protocol dispatch.

## Overview

This unit implements IPv4 over Ethernet II. It maintains the system IPv4 configuration (address, gateway, netmask, UP state) and provides transmit, receive, and protocol registration functions. On transmit, it builds a standard IPv4 header with incrementing packet IDs and computes the header checksum. On receive, it parses the header and dispatches to the registered layer-4 protocol handler.

## Dependencies

- `driver.net`
- `driver.net.types`
- `driver.net.util`
- `svc.netd.eth`
- `svc.netd.arp`
- `syslog`
- `terminal`

## Functions and Procedures

### register
```pascal
procedure register;
```
Registers IPv4 as the exclusive handler for EtherType `$0800` via `svc.netd.eth.registerType`.

### registerProtocol
```pascal
procedure registerProtocol(protocol: uint8; callback: TRecvCallback);
```
Registers a layer-4 protocol handler (e.g. ICMP=`$01`, TCP=`$06`, UDP=`$11`) that receives the packet context after the IPv4 header is stripped.

### send
```pascal
procedure send(dst_ip: TIPv4Address; protocol: uint8; data: pointer; length: uint32; ttl: uint8);
```
Builds a `TIPV4Header` (version=4, IHL=5, TTL from argument, incrementing `CurrentID`), computes the header checksum, and sends via `svc.netd.eth.send` using the ARP-resolved destination MAC.

### recv
```pascal
procedure recv(ctx: PPacketContext);
```
Called by ETH2 for EtherType `$0800` frames. Parses the IPv4 header into `ctx`, validates the header checksum, fills `ctx.src_ip` and `ctx.dst_ip`, and dispatches to the registered handler for `ctx.protocol`.

### Init
```pascal
procedure Init(const link : TEthernetHooks; settings : PIPv4Configuration;
               const arp : TARPHooks; var hooks : TIPv4Hooks);
```
Receives the live IPv4 configuration owned by `netd` and returns the private packet callbacks.

## VFS configuration

`/dev/net/protocol/ipv4/address`, `gateway`, and `netmask` return one dotted-decimal
value each. `/dev/net/protocol/ipv4/up` returns `true` or `false`. The MAC address is
available separately at `/dev/net/interface/e1000/mac`.

Write `set <address> <gateway> <netmask>`, `up`, or `down` at offset zero
to `/dev/net/protocol/ipv4/config`. These writes update the saved static
configuration or administrative enable state. Setting a static address
also turns off DHCP. `netd` applies the registry changes.

## Notes

- IPv4 fragmentation and reassembly are not implemented; frames that arrive fragmented are discarded.
- `CurrentID` is a module-level counter incremented for each outgoing packet.
- Packets not addressed to the local IP or broadcast IP are silently dropped.
