{
    prog->GraphicsRefresh - Continuous graphics rendering process.

    Spawns a dedicated render process that loops indefinitely, driving the
    driver.video.desktop, LVGL and driver.video-flush pipeline.  The loop does real work every
    iteration (especially the 7.3 MB SSE framebuffer copy in driver.video.Flush),
    which keeps the vCPU active so the NEM/Hyper-V back-end never
    deschedules it and starves the PIT of interrupts.

    @author(Kieron Morris <kjm@kieronmorris.me>)
}
unit svc.gfxd;

interface

var
    SHOULD_CRASH : boolean;  { set to true to intentionally trigger a crash for testing purposes }
    

procedure init;

implementation

uses
    driver.storage.vfs.types,
    boot.mgr,
    boot.splash,
    driver.storage.fs.registry,
    core.strings,
    driver.storage.vfs,
    driver.storage.types,
    driver.video.desktop,
    driver.video.gpu,
    app.uidebug,
    driver.video.lvgl,
    driver.video,
    driver.video.windows,
    memory.heap,
    proc.mgr,
    proc.types,
    io.syslog,
    arch.x86.isr.tmr0;

{ Render process entry point — runs as a normal scheduled process with
  interrupts enabled.  Continuously drives the full render pipeline so
  the vCPU is always executing real work (no HLT / PAUSE spin-waits
  that would trigger pause-loop exits under NEM/Hyper-V). }

const
    TICKS_PER_FRAME = 32;  { target ticks per frame; adjust as needed to balance refresh rate and CPU usage }
    DISPLAY_MODE_EVENT = 'svc.cfgd:display.display-mode.changed';
    WALLPAPER_EVENT = 'svc.cfgd:desktop.background.changed';

var
    LAST_UPDATE : uint32 = 0;
    CURRENT_TICK : uint32 = 0;

procedure WaitForRegistry;
const
    ENDPOINT = '/dev/event/svc.gfxd';
begin
    if CreateDirectory(ENDPOINT, nil) <> eNone then exit;
    if WaitRegistryDiscovery(ENDPOINT, 0) then
        io.syslog.logln('gfxd', 'Received registry discovery event.');
end;

function SubscribeSettings : TFileHandle;
const
    SUB_ROOT = '/dev/event/svc.gfxd/sub/';
var
    subscription : TFileHandle;
    path : PChar;
begin
    path := stringConcat(SUB_ROOT, DISPLAY_MODE_EVENT);
    subscription := OpenFile(path, omCreate, nil);
    kfree(void(path));
    if subscription <> 0 then CloseFile(subscription)
    else io.syslog.logln('gfxd', 'Could not subscribe to display mode changes.');

    path := stringConcat(SUB_ROOT, WALLPAPER_EVENT);
    subscription := OpenFile(path, omCreate, nil);
    kfree(void(path));
    if subscription <> 0 then CloseFile(subscription)
    else io.syslog.logln('gfxd', 'Could not subscribe to wallpaper changes.');

    SubscribeSettings := OpenFile('/dev/event/svc.gfxd/queue', omRead, nil);
end;

procedure ApplySettingsEvents(queue : TFileHandle);
const
    MAX_EVENTS_PER_FRAME = 32;
var
    buffer : array[0..127] of Char;
    count, events : uint32;
    modeChanged, wallpaperChanged : Boolean;
begin
    if queue = 0 then exit;
    modeChanged := false;
    wallpaperChanged := false;
    events := 0;
    while events < MAX_EVENTS_PER_FRAME do begin
        count := ReadFile(queue, 0, PUInt8(@buffer[0]), SizeOf(buffer) - 1);
        if count = 0 then break;
        buffer[count] := #0;
        if stringEquals(@buffer[0], DISPLAY_MODE_EVENT) then modeChanged := true;
        if stringEquals(@buffer[0], WALLPAPER_EVENT) then wallpaperChanged := true;
        inc(events);
    end;
    { A full batch may follow an overflow. Reconcile both values in that case. }
    if events = MAX_EVENTS_PER_FRAME then begin
        modeChanged := true;
        wallpaperChanged := true;
    end;
    if modeChanged then begin
        lvgl_lock;
        driver.video.gpu.ApplyRegistryMode;
        lvgl_unlock;
    end;
    if wallpaperChanged then driver.video.desktop.PrepareBackground;
end;

procedure render_loop(ctx : PProcessContext);
var
    should_update : boolean;
    settingsQueue : TFileHandle;

begin
    boot.splash.update(100, 'Loading settings');
    WaitForRegistry;
    settingsQueue := SubscribeSettings;
    driver.video.gpu.ApplyRegistryMode;
    boot.splash.update(100, 'Preparing desktop');
    driver.video.desktop.PrepareBackground;
    lvgl_lock;
    driver.video.desktop.init(boot.splash.DesktopScreen);
    boot.splash.teardown;
    lvgl_unlock;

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
            lvgl_unlock;
            driver.video.Flush;
        end else begin
            ApplySettingsEvents(settingsQueue);
        end;
        if SHOULD_CRASH then begin
            asm
                XOR EAX, EAX
                DIV EAX  { this will trigger a divide by zero exception (interrupt 0) }
            end;
        end;
    end;
end;

procedure tick;
begin
    { This function is called on every timer tick (interrupt 32) via the ISR hooks.
      It can be used to trigger periodic tasks without needing a dedicated process. }
    CURRENT_TICK := CURRENT_TICK + 1;
end;

procedure init;
begin
    arch.x86.isr.tmr0.hook(uint32(@tick));  { Register the tick handler to run on every timer interrupt }
    proc.mgr.create('gfxd', @render_loop, nil, 5);
    io.syslog.logln('gfxd', 'Render process spawned.');
end;

Initialization
    boot.mgr.registerBoot('svc.gfxd', @init, 'GFX Daemon', 'svc.regd');

end.
