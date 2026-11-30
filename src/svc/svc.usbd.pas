{
    Prog->USBHotplug - driver.bus.usb hotplug daemon process.

    Spawns a dedicated 'usbd' process that polls for driver.bus.usb port changes
    approximately once per second using proc.mgr.proc_sleep_ms.

    @author(Kieron Morris <kjm@kieronmorris.me>)
}
unit svc.usbd;

interface

implementation

uses
    driver.bus.usb.core,
    driver.storage.fs.event,
    driver.storage.types,
    driver.storage.vfs,
    proc.mgr,
    proc.types,
    proc.virtual;

const
    ENDPOINT = '/dev/event/svc.usbd';

var
    executable : TVirtualExecutable;

{ driver.bus.usb daemon process entry point — polls for hotplug events once per second. }
procedure usbd_loop(ctx : PProcessContext);
begin
    if CreateDirectory(ENDPOINT, nil) <> eNone then exit;
    if not DeclareEvent(ENDPOINT, 'ready', true) then exit;
    if not PublishEvent(ENDPOINT, 'ready') then exit;
    while not (ctx^.PendingMsg in [smTerminate, smKill]) do begin
        driver.bus.usb.core.usb_check_hotplug;
        proc.mgr.proc_sleep_ms(1000);
    end;
end;

Initialization
    executable.Path := '/bin/svc/usbd';
    executable.DisplayName := 'usbd';
    executable.EntryPoint := @usbd_loop;
    executable.DefaultPriority := 2;
    executable.RequiresSingleInstance := true;
    proc.virtual.RegisterExecutable(executable);

end.
