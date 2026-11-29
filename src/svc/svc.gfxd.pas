// Copyright 2026 Aaron Hance
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// http://www.apache.org/licenses/LICENSE-2.0
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

{
    prog->GraphicsRefresh - Continuous graphics rendering process.

    Spawns a dedicated render process that loops indefinitely, driving the
    driver.video.desktop, LVGL and driver.video-flush pipeline.  The loop does real work every
    iteration selected by the timer and presents the full back buffer.

    @author(Kieron Morris <kjm@kieronmorris.me>)
    @author(Aaron Hance <ah@aaronhance.me>)
}
unit svc.gfxd;

interface

var
    SHOULD_CRASH : boolean;  { set to true to intentionally trigger a crash for testing purposes }
    

procedure init;

implementation

uses
    boot.mgr,
    driver.video.desktop,
    app.uidebug,
    driver.video.lvgl,
    driver.video,
    driver.video.windows,
    proc.mgr,
    proc.types,
    io.syslog,
    arch.platform.interrupts;

{ Render process entry point — runs as a normal scheduled process with
  interrupts enabled.  Continuously drives the full render pipeline so
  the vCPU is always executing real work (no HLT / PAUSE spin-waits
  that would trigger pause-loop exits under NEM/Hyper-V). }

const
    TICKS_PER_FRAME = 32;  { target ticks per frame; adjust as needed to balance refresh rate and CPU usage }

var
    LAST_UPDATE : uint32 = 0;
    CURRENT_TICK : uint32 = 0;

procedure render_loop(ctx : PProcessContext);
var
    should_update : boolean;

begin
    while true do begin
        should_update := (CURRENT_TICK - LAST_UPDATE) >= TICKS_PER_FRAME;
        should_update := should_update or (CURRENT_TICK < LAST_UPDATE);  { handle tick counter wraparound }
        if (should_update) then begin
            LAST_UPDATE := CURRENT_TICK;
            lvgl_lock;
            driver.video.windows.reapOrphanedWindows;
            driver.video.desktop.update;
            app.uidebug.update;
            lvgl_handler;
            driver.video.Flush;
            lvgl_unlock;
        end;
        if SHOULD_CRASH then begin
            asm
                XOR EAX, EAX
                DIV EAX  { this will trigger a divide by zero exception (interrupt 0) }
            end;
        end;
    end;
end;

procedure tick(data: void);
begin
    { This function is called on every timer tick (interrupt 32) via the ISR hooks.
      It can be used to trigger periodic tasks without needing a dedicated process. }
    CURRENT_TICK := CURRENT_TICK + 1;
end;

procedure init;
begin
    arch.platform.interrupts.registerTimer(@tick);  { Register the tick handler to run on every timer interrupt }
    proc.mgr.create('gfxd', @render_loop, nil, 5);
    io.syslog.logln('gfxd', 'Render process spawned.');
end;

Initialization
    boot.mgr.registerBoot('svc.gfxd', @init, 'GFX Daemon', BOOT_MGR_BARRIER_LATE);

end.
