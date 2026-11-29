# svc.gfxd

The graphics daemon runs as a priority-5 process on i386 and x86-64. Its `init` registers a timer callback through `arch.platform.interrupts.registerTimer` and creates the process through `proc.mgr.create`.

## Render loop

Every 32 timer ticks, gfxd locks LVGL, reaps orphaned windows, updates the desktop and debug overlay, and calls the LVGL handler. It presents the full back buffer before releasing the lock so a resolution change cannot free a buffer during the copy.
