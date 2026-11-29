# app.mgr

Central initialization manager for all baked-in terminal programs and kernel-level command providers.

## Overview

`app.mgr` is the single entry point that registers all built-in shell commands and initializes bundled applications at the late boot barrier. The unit separates command registration (wiring handler function pointers directly into `io.stdio`) from application-level initialization (which may allocate state, register with the desktop).

## Dependencies

- `debug.tracer`, `io.stdio`, `proc.mgr`
- `app.base64`, `app.md5sum`, `app.dhclient`, `app.vbeinfo`, `app.testcmd`, `app.ping`, `app.meminfo`, `app.setres`
- `driver.storage.ctl.ram`, `driver.mgr`
- `driver.net.proto.ipv4`, `driver.net.proto.arp`, `driver.net.proto.tcp`
- `driver.storage.filedispatch`
- `app.wasm.runner`
- `core.version`, `arch.x86.cpu`
- `app.diskcmd`, `driver.bus.usb.core`, `app.diskutil`, `app.notepad`, `app.partcmd`, `app.volcmd`

## Boot Registration

Registered with `boot.mgr` as `app.mgr` at the `late` barrier.

## Functions and Procedures

### init

```pascal
procedure init();
```

Registers all kernel-level terminal commands and calls `init()` on its bundled application units. Commands registered directly from driver and subsystem modules:

| Command | Description |
|---|---|
| `CPU` | CPU information |
| `DEV` | Driver management interface |
| `PS` | List running processes |
| `KILL` | Force-kill a process by PID |
| `TERMINATE` | Gracefully terminate a process by PID |
| `ARP` | Get ARP table |
| `IFCONFIG` | Configure network settings |
| `TCPCONNECT` | Connect to a TCP host and send a test message |
| `TCPLISTEN` | Listen on a TCP port and log received data |
| `TCPHTTP` | Send HTTP GET to a host IP |
| `USB` | USB subsystem information |

Application modules initialized (each registers its own command internally): `app.diskcmd`, `app.partcmd`, `app.volcmd`, `app.diskutil`, `app.notepad`, `app.md5sum`, `app.base64`, `app.dhclient`, `app.vbeinfo`, `app.testcmd`, `app.ping`, `app.meminfo`.

The application manager initializes RAM storage and file dispatch before the final boot barrier.

The file browser displays one breadcrumb per directory segment. For `/one/two/three`, the button labeled `two` navigates to `/one/two`. The shared test runner checks the label and its owned navigation path.

## Notes

At the final barrier, `app.wasm` initializes the VM. Its dependent boot entry, `app.wasm.runner`, registers the WASM file handler with file dispatch. The test completion entry depends on the runner. It runs the upstream WASM suite on i386 and on native test-only boots. The standard and complex suites run earlier, during late boot.
