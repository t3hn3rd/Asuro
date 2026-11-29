# svc.netd.eth

Ethernet II (DIX) framing layer.

## Overview

When the driver TX ring is full, the Ethernet layer queues up to 32 frames
in FIFO order. `netd` retries queued writes on TX completion and drains at
most 16 frames per pass. A full software queue returns `eQueueFull` to the
caller. Profile changes and carrier loss discard queued frames.

This unit implements Ethernet II frame encapsulation and de-multiplexing. It maintains a 65536-entry dispatch table indexed by EtherType for exclusive per-protocol receive handlers, and a parallel boolean array for promiscuous handlers that receive all frames regardless of EtherType or destination. On transmit, it prepends the Ethernet header and pads short payloads to the minimum Ethernet frame size.

## Dependencies

- `driver.storage.vfs`
- `driver.net.types`
- `driver.net.util`
- `syslog`

## Functions and Procedures

### register
```pascal
procedure register;
```
Initialises the EtherType dispatch table. At service startup, `LoadAdapterMAC` reads and validates the address in `/dev/net/interface/e1000/mac`. `AdapterMAC` supplies the cached address to the protocol layers.

### registerType
```pascal
procedure registerType(ethertype: uint16; callback: TRecvCallback);
```
Registers an exclusive receive handler for the given EtherType. Only one handler per EtherType is supported; subsequent registrations replace the previous entry.

### registerTypePromisc
```pascal
procedure registerTypePromisc(ethertype: uint16; callback: TRecvCallback);
```
Registers a promiscuous receive handler. The handler receives every incoming frame, regardless of the destination MAC or whether another handler is registered for the same EtherType.

### send
```pascal
procedure send(dst_mac: TMACAddress; ethertype: uint16; data: pointer; length: uint32);
```
Constructs a `TEthernetHeader` with the source and destination MAC addresses from the packet context and the given EtherType. Pads the payload to a minimum of 46 bytes and writes the frame to `/dev/net/interface/e1000/tx`.

### recv
```pascal
procedure recv(ctx: PPacketContext);
```
The `netd` receive loop passes frames from `/dev/net/interface/e1000/rx` to `ReceiveFrame`. The Ethernet layer parses the header, records the source and destination addresses in the packet context, and dispatches local or broadcast frames and frames for promiscuous handlers by EtherType.

## Notes

- The dispatch table occupies 65536 pointer entries; entries for unregistered EtherTypes are `nil`.
- Promiscuous handlers are notified after the regular EtherType handler.
- Minimum Ethernet frame payload is 46 bytes (to achieve the 64-byte minimum frame size including header and CRC); padding is zero-filled.
