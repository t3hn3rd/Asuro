# Network adapter driver

Drivers register a name, frame-send callback, and MAC address with
`registerNetworkCard`. The returned handle identifies the adapter for
receive frames, carrier changes, and TX completion. `driver.net` mounts
each adapter at `/dev/net/interface/<name>`. E1000 registers as `e1000`.

`/dev/net/interfaces` lists each mounted adapter in the form
`name /dev/net/interface/name/`, one per line.

| Adapter file | Behavior |
| --- | --- |
| `mac` | Read the adapter MAC address as colon-separated text. |
| `link` | Read physical carrier as `up` or `down`, or watch it with `AwaitChange`. |
| `rx` | Read one complete Ethernet frame. An empty queue returns zero bytes. A short read leaves the frame queued. |
| `tx` | Write one complete frame at offset zero. A full hardware ring reports `eQueueFull`. |
| `config` | Internal control used by `netd` to enable or disable frame I/O. |

The control accepts a 14-byte record at offset zero. The first byte is
version 1, and the second byte is mode 0 (disabled), 1 (DHCP), or 2
(static). The driver uses the mode to gate RX and TX. Enabling one adapter
disables the previously active adapter. The remaining bytes come from
`netd`'s IPv4 profile.

The driver retains up to 32 received frames per adapter and drops the
newest arrival when the queue is full. Its TX and link notifications
wake the network service. The driver owns hardware state and frame I/O.
