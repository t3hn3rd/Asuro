# driver.video.desktop

LVGL-based graphical desktop shell.

## Overview

This unit implements the Asuro graphical desktop environment using the LVGL 9.x widget library. It provides a gradient background, a floating macOS-style dock, a search box for launching registered programs, a clock label, and a software mouse cursor. A system information panel can be opened from the dock. The desktop responds to GPU mode changes by invoking `relayout` to reposition elements for the new resolution.

## Dependencies

- `driver.video.lvgl`
- `driver.video.gpu`
- `driver.hid.mouse`
- `driver.timer.rtc`
- `syslog`

## Boot Registration

Registered with `boot.mgr` as `proc.desktop`, depending on `boot.splash.teardown`.

## Functions and Procedures

### init
```pascal
procedure init;
```
Creates all LVGL objects: gradient background, dock container with application icons, search textarea, clock label, and mouse cursor object. Registers mouse hooks for dock interaction and search box activation. Registers `desktopModeChanged` as a GPU mode-change callback.

### update
```pascal
procedure update;
```
Called each kernel frame. Updates the clock label text from the RTC, advances LVGL's animation tick, and calls `lv_timer_handler`. Should be called at approximately 30–60 Hz.

### relayout
```pascal
procedure relayout;
```
Repositions all desktop elements to fit the current framebuffer resolution. Called automatically when the GPU mode changes via `desktopModeChanged`.

### Application menu

The desktop loads its menu at startup from `/cfg/asuro/driver/video/desktop/applications/`. Each entry supplies `label.txt` and an executable `path.txt` under `/bin/app/`. Search filters these entries. Selecting an entry dispatches its executable, and the console shortcut uses the catalog entry with ID `terminal`. Tasks remains accessible through the window-manager shortcut.

Each app entry exposes `scheduler-priority.u8` and `single-instance.bool` for the process loader. These fields apply to launches of the same executable from the app menu, Files, or the terminal.

### openSysInfo (internal)
Creates a windowed system information panel displaying: CPU identification string, total and used memory, display resolution, active GPU driver name, OS version string, and CPU feature badges (SSE, SSE2, AVX, etc.).

### desktopModeChanged (internal callback)
Registered with the GPU framework. Calls `relayout` when the display mode changes.

## Notes

- The fixed-size application menu opens above the taskbar. Its scrollable list shows registered applications that match the search text, using case-insensitive substring matching.
- Either Windows key opens the application menu and focuses the taskbar search field.
- The footer contains a disabled Shutdown placeholder, a Restart button, and a Console shortcut that opens Terminal.
- The dock uses LVGL's flex layout with a fixed height; icon buttons are added programmatically for each registered program.
- The mouse cursor is an LVGL object that is repositioned each frame by reading `driver.hid.mouse.MouseX`/`MouseY`.
