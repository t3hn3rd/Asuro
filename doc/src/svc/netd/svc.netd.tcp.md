# svc.netd.tcp

TCP (Transmission Control Protocol) implementation.

## Overview

This unit implements a full TCP stack (RFC 793) with Jacobson/Karels RTT estimation, Nagle algorithm, congestion control, keep-alive, zero-window probing, and delayed acknowledgements. The implementation is connection-oriented and supports both active (client) and passive (server) modes. Connections are represented by `TTCPSocket` handles backed by `TTCB` control blocks.

## Dependencies

- `driver.net`
- `driver.net.types`
- `driver.net.util`
- `svc.netd.eth`
- `svc.netd.arp`
- `svc.netd.ipv4`
- `syslog`
- `terminal`

## Constants

### Protocol Constants
- `TCP_PROTOCOL_ID`: `$06`
- `TCP_DEFAULT_MSS`: `1460` bytes
- `TCP_DEFAULT_WINDOW`: `8192` bytes
- `TCP_MAX_RETRANSMISSIONS`: `5`

### Timing Constants (in kernel ticks)
- `TCP_RETRANS_TICKS`: `1024`
- `TCP_TIMEWAIT_TICKS`: `61440` (approx 2× MSL)
- `TCP_SYN_RETRANS_TICKS`: `3072`
- `TCP_DELAYED_ACK_TICKS`: `205`
- `TCP_KEEPALIVE_TICKS`, `TCP_KEEPALIVE_INTVL_TICKS`, `TCP_ZWP_TICKS`

### TCP Flag Bits
`TCP_FLAG_FIN` (`$01`), `TCP_FLAG_SYN` (`$02`), `TCP_FLAG_RST` (`$04`), `TCP_FLAG_PSH` (`$08`), `TCP_FLAG_ACK` (`$10`), `TCP_FLAG_URG` (`$20`).

## Functions and Procedures

### Init

Registers TCP as the handler for IPv4 protocol `$06`, mounts `/dev/net/protocol/tcp`, and returns the TCP timer callback to `netd`.

## VFS

- Read `/dev/net/protocol/tcp/bind` at offset zero to reserve an outbound port. Write `IPv4-address port` to the returned directory's `connect` file, then watch `status` for the handshake result.
- For a listener, open `bind` read/write, write `port backlog`, and read back the listener path. Read `accept` to obtain the next connection directory under `connections`. An empty accept returns zero bytes. Use `AwaitChange` on `accept` to wait for a connection. `error` reports queued resets and timeouts.
- Established connections have `rx`, `tx`, `status`, and `shutdown`. Transfer at offset zero. Status-bearing RX reads return `eNoFreeSlot` while the stream is empty and zero bytes with `eNone` once the peer closes its write side. TX returns the accepted byte count, which can be smaller than the request. Writing `write` to `shutdown` closes the local write side.
- Keep an owning handle open to hold a binding. `status` is an observer. Open a connection stream before closing the accept handle or accepting again on that handle. Deleting or closing a listener leaves connections with their own owning handles accessible. Process exit aborts the owner's remaining bindings.
- [TCP terminal commands](../../app/app.tcp.md) use these VFS endpoints.

### connect
```pascal
function connect(dst_ip: TIPv4Address; dst_port: uint16; OnRecv: TTCPReceiveCallback; OnEvent: TTCPEventCallback): PTCPSocket;
```
Initiates an active TCP connection. Allocates a TCB, selects an ephemeral source port, sends SYN, and transitions to `tsTCPSynSent`. Returns a socket handle.

### listen
```pascal
function listen(port: uint16; OnRecv: TTCPReceiveCallback; OnEvent: TTCPEventCallback): PTCPSocket;
```
Creates a passive listening socket on the given port. Transitions to `tsTCPListen`.


### send
```pascal
function send(socket: PTCPSocket; data: pointer; length: uint32): uint32;
```
Copies data into the socket's send buffer. The Nagle algorithm controls when segments are actually transmitted. Returns the number of bytes accepted into the buffer.

### close
```pascal
procedure close(socket: PTCPSocket);
```
Initiates an orderly close by sending FIN and transitioning through the FIN_WAIT or CLOSE_WAIT states.

### abort_connection
```pascal
procedure abort_connection(socket: PTCPSocket);
```
Sends RST and immediately frees the TCB, without waiting for the remote to acknowledge.

### recv (internal)
Dispatched by IPv4. Parses the TCP header, validates checksum using the pseudo-header, and drives the state machine. Delivers in-order data to the `OnRecv` callback. Out-of-order segments are queued in the TCB's OOO list.

### tick (called by kernel timer)
Advances all active TCP timers: retransmission, TIME_WAIT, delayed ACK, keep-alive, and zero-window probe.

## Notes

- RTT estimation uses the Jacobson/Karels algorithm: SRTT and RTTVAR are updated per ACK, and RTO is clamped between 200 ms and 120 s.
- Congestion control implements slow start and congestion avoidance; `ssthresh` is halved on timeout.
- The Nagle algorithm buffers small writes until either a full MSS segment is available or all outstanding data has been acknowledged.
