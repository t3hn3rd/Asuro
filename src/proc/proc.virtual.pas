unit proc.virtual;

interface

uses
    io.stdio,
    proc.types;

type
    PVirtualExecutable = ^TVirtualExecutable;
    TVirtualExecutable = record
        Path : PChar;
        DisplayName : PChar;
        EntryPoint : TProcessEntryPoint;
        Command : TCommandMethod;
        HelpText : PChar;
        DefaultPriority : uint8;
        RequiresSingleInstance : Boolean;
        Next : PVirtualExecutable;
    end;

{ The descriptor and its strings must remain valid for the life of the kernel.
  Unit initialization can register descriptors before the heap is ready. }
procedure RegisterExecutable(var executable : TVirtualExecutable);
procedure RegisterCommandExecutable(var executable : TVirtualExecutable;
                                    path, name, helpText : PChar;
                                    command : TCommandMethod);

implementation

uses
    boot.mgr,
    core.panic,
    core.strings,
    driver.storage.filedispatch,
    driver.storage.fs.layerfs,
    driver.storage.types,
    driver.storage.vfs,
    io.syslog,
    proc.loader;

const
    BUILTIN_MAGIC : array[0..7] of uint8 =
        ($41, $53, $55, $52, $4F, $56, $58, $01);

var
    first, last : PVirtualExecutable;
    publishing : Boolean;

procedure RegisterExecutable(var executable : TVirtualExecutable);
var
    item : PVirtualExecutable;
begin
    if publishing then exit;
    item := first;
    while item <> nil do begin
        if item = @executable then exit;
        item := item^.Next;
    end;
    executable.Next := nil;
    if last = nil then first := @executable
    else last^.Next := @executable;
    last := @executable;
end;

procedure RunCommandExecutable(context : PProcessContext);
var
    executable : PVirtualExecutable;
    args : PParamList;
    commandArg : TParamList;
begin
    executable := PVirtualExecutable(context^.Local);
    args := context^.LaunchParams;
    if stringEquals(getParam(0, args), '--help') and
       (executable^.HelpText <> nil) then begin
        bufWriteStrLn(context^.StdOut, executable^.HelpText);
        exit;
    end;
    if args = nil then begin
        commandArg.Param := executable^.DisplayName;
        commandArg.Next := nil;
        args := @commandArg;
    end;
    executable^.Command(args, context^.StdIn, context^.StdOut, context^.StdErr);
end;

procedure RegisterCommandExecutable(var executable : TVirtualExecutable;
                                    path, name, helpText : PChar;
                                    command : TCommandMethod);
begin
    executable.Path := path;
    executable.DisplayName := name;
    executable.EntryPoint := @RunCommandExecutable;
    executable.Command := command;
    executable.HelpText := helpText;
    executable.DefaultPriority := 1;
    RegisterExecutable(executable);
end;

function LaunchBuiltin(path : PChar; params : PParamList; stdin_buf, stdout_buf, stderr_buf : POutBuf; suspended : Boolean; observer : TProcessLaunchObserver; observerData : Pointer) : uint32;
var
    identity : Pointer;
    item : PVirtualExecutable;
    handle : TFileHandle;
    launchData : void;
begin
    LaunchBuiltin := 0;
    handle := OpenFile(path, omRead, nil);
    if handle = 0 then exit;
    identity := OpenBinVirtualIdentity(handle);
    CloseFile(handle);
    if identity = nil then exit;
    item := first;
    while item <> nil do begin
        if (Pointer(item) = identity) and stringEquals(item^.Path, path) then begin
            launchData := nil;
            if item^.Command <> nil then launchData := void(item);
            exit(proc.loader.launch(path, item^.DisplayName, item^.EntryPoint,
                launchData, item^.DefaultPriority, params, stdin_buf, stdout_buf, stderr_buf,
                item^.RequiresSingleInstance, nil, nil, suspended, observer, observerData));
        end;
        item := item^.Next;
    end;
end;

procedure PublishExecutables;
var
    item : PVirtualExecutable;
    status : TError;
begin
    publishing := true;
    item := first;
    while item <> nil do begin
        if (item^.Path = nil) or (item^.DisplayName = nil) or
           (item^.EntryPoint = nil) then begin
            panic('proc.virtual', 'Invalid built-in executable descriptor.', nil);
            exit;
        end;
        if not (stringStartsWith(item^.Path, '/bin/app/') or
                stringStartsWith(item^.Path, '/bin/svc/') or
                stringStartsWith(item^.Path, '/bin/cmd/')) then begin
            panic('proc.virtual', 'Invalid built-in executable path.', nil);
            exit;
        end;
        status := AddBinVirtualFile(item^.Path, @BUILTIN_MAGIC[0],
                                    SizeOf(BUILTIN_MAGIC), item);
        if status <> eNone then begin
            io.syslog.logln('proc.virtual', item^.Path);
            panic('proc.virtual', 'Could not publish built-in executable.', nil);
            exit;
        end;
        item := item^.Next;
    end;
    driver.storage.filedispatch.registerHandler(@BUILTIN_MAGIC[0],
        SizeOf(BUILTIN_MAGIC), 'Built-in', @LaunchBuiltin);
end;

initialization
    boot.mgr.registerBoot('proc.virtual', @PublishExecutables,
                          'Publish Built-in Executables', 'driver.layerfs.bin');

end.
