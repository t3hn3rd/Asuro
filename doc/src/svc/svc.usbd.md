# svc.usbd

USB hotplug daemon that polls for USB port changes once per second.

## Overview

`svcd` launches `/bin/svc/usbd`. The daemon calls `driver.bus.usb.core.usb_check_hotplug` and sleeps for approximately one second between polls to detect USB device connection and disconnection events.

The daemon runs at priority 2, giving it a quantum of 10 ticks, which is sufficient for the low-frequency polling workload.

## Dependencies

- `driver.bus.usb.core`
- `proc.mgr`
- `proc.types`
- `proc.virtual`
- `driver.storage.fs.event`

## Boot Registration

The virtual executable is registered during unit initialization and started by the service controller after kernel USB initialization. The worker publishes retained `svc.usbd:ready` when it is ready to poll.

## Functions and Procedures

### usbd_loop (internal)

```pascal
procedure usbd_loop(ctx: PProcessContext);
```

Process entry point. Loops indefinitely, calling `driver.bus.usb.core.usb_check_hotplug` and then sleeping for 1000 ms via `proc.mgr.proc_sleep_ms(1000)`.

## Notes

`proc_sleep_ms(1000)` translates to approximately 1024 BDA ticks at the 1024 Hz tick rate, so the actual polling interval is close to but not exactly one second.

The loop exits on `smTerminate` or `smKill`.
