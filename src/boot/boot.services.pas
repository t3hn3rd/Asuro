unit boot.services;

interface

implementation

uses
    boot.mgr,
    core.panic,
    driver.storage.filedispatch,
    proc.mgr,
    proc.types;

procedure RegistryExited(data : void);
var
    context : PProcessContext;
begin
    context := PProcessContext(data);
    if context^.PendingMsg <> smTerminate then
        panic('svc.regd', 'The registry process exited unexpectedly.', nil);
end;

procedure LaunchRegistry;
var
    pid : uint32;
    context : PProcessContext;
begin
    pid := driver.storage.filedispatch.dispatch('/bin/svc/regd', nil,
                                              nil, nil, nil);
    context := nil;
    if pid <> 0 then context := findByID(pid);
    if context = nil then begin
        panic('svc.regd', 'Could not launch /bin/svc/regd.', nil);
        exit;
    end;
    bindResource(context, rkCustom, void(context), @RegistryExited);
    if driver.storage.filedispatch.dispatch('/bin/svc/svcd', nil,
                                           nil, nil, nil) = 0 then
        panic('svc.svcd', 'Could not launch /bin/svc/svcd.', nil);
end;

initialization
    boot.mgr.registerBoot('svc.regd', @LaunchRegistry, 'Load Settings Registry',
                          'proc.virtual');

end.
