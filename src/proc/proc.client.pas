unit proc.client;

interface

uses
    driver.storage.vfs,
    io.stdio;

type
    TChildProcess = record
        PID      : uint32;
        Control  : TFileHandle;
        StdIn    : TFileHandle;
        StdOut   : TFileHandle;
        StdErr   : TFileHandle;
        ExitCode : TFileHandle;
    end;

function OpenProcessFile(pid : uint32; name : PChar; mode : TOpenMode) : TFileHandle;
function PrepareChild(path : PChar; params : PParamList; var child : TChildProcess) : Boolean;
function SendControl(var child : TChildProcess; command : PChar) : Boolean;
function ChildExited(var child : TChildProcess; var code : uint32) : Boolean;
procedure CloseChild(var child : TChildProcess);
procedure ReleaseChild(var child : TChildProcess);
procedure CancelChild(var child : TChildProcess);

implementation

uses
    core.strings,
    core.util,
    driver.storage.types,
    memory.heap;

function OpenProcessFile(pid : uint32; name : PChar; mode : TOpenMode) : TFileHandle;
var
    number : PChar;
    root   : PChar;
    prefix : PChar;
    path   : PChar;

begin
    number := intToString(pid);
    root := stringConcat('/dev/process/', number);
    prefix := stringConcat(root, '/');
    path := stringConcat(prefix, name);
    kfree(void(number));
    kfree(void(root));
    kfree(void(prefix));
    OpenProcessFile := OpenFile(path, mode, nil);
    kfree(void(path));
end;

function SendControl(var child : TChildProcess; command : PChar) : Boolean;
var
    length : uint32;

begin
    length := stringSize(command);
    SendControl := (child.Control <> 0) and (WriteFile(child.Control, 0, PUInt8(command), length) = length);
end;

function ChildExited(var child : TChildProcess; var code : uint32) : Boolean;
begin
    ChildExited := (child.ExitCode <> 0) and (ReadFile(child.ExitCode, 0, PUInt8(@code), SizeOf(code)) = SizeOf(code));
end;

procedure CloseChild(var child : TChildProcess);
begin
    if child.StdIn <> 0 then CloseFile(child.StdIn);
    if child.StdOut <> 0 then CloseFile(child.StdOut);
    if child.StdErr <> 0 then CloseFile(child.StdErr);
    if child.ExitCode <> 0 then CloseFile(child.ExitCode);
    if child.Control <> 0 then CloseFile(child.Control);
    memset(uint32(@child), 0, SizeOf(child));
end;

procedure ReleaseChild(var child : TChildProcess);
begin
    SendControl(child, 'release');
    CloseChild(child);
end;

procedure CancelChild(var child : TChildProcess);
var
    revision : uint64;
    code     : uint32;

begin
    if child.PID = 0 then exit;
    SendControl(child, 'kill');
    revision := 0;
    if (child.ExitCode <> 0) and not ChildExited(child, code) then
        AwaitChange(child.ExitCode, csObject, revision, ChangeDeadlineAfter(2000));
    ReleaseChild(child);
end;

function WriteArguments(pid : uint32; params : PParamList) : Boolean;
var
    handle : TFileHandle;
    item   : PParamList;
    bytes  : POutBuf;
    length : uint32;

begin
    if params = nil then exit(true);
    item := params^.Next;
    if (item = nil) or (item^.Param = nil) then exit(true);
    bytes := createOutBuf(64);
    if bytes = nil then exit(false);
    while (item <> nil) and (item^.Param <> nil) do begin
        length := stringSize(item^.Param) + 1;
        if bufTryWriteBytes(bytes, item^.Param, length) <> length then begin
            freeOutBuf(bytes);
            exit(false);
        end;
        item := item^.Next;
    end;
    handle := OpenProcessFile(pid, 'args', omWrite);
    WriteArguments := false;
    if handle <> 0 then begin
        WriteArguments := WriteFile(handle, 0, PUInt8(bytes^.buf), bytes^.len) = bytes^.len;
        CloseFile(handle);
    end;
    freeOutBuf(bytes);
end;

function PrepareChild(path : PChar; params : PParamList; var child : TChildProcess) : Boolean;
var
    handle : TFileHandle;
    length : uint32;

begin
    PrepareChild := false;
    memset(uint32(@child), 0, SizeOf(child));
    if (path = nil) or (path^ <> '/') then exit;
    handle := OpenFile('/dev/process/launch', omReadWrite, nil);
    if handle = 0 then exit;
    length := stringSize(path);
    if WriteFile(handle, 0, PUInt8(path), length) = length then
        if ReadFile(handle, 0, PUInt8(@child.PID), SizeOf(child.PID)) <> SizeOf(child.PID) then child.PID := 0;
    CloseFile(handle);
    if child.PID = 0 then exit;
    child.Control := OpenProcessFile(child.PID, 'control', omWrite);
    child.ExitCode := OpenProcessFile(child.PID, 'exitcode', omRead);
    child.StdIn := OpenProcessFile(child.PID, 'stdin', omWrite);
    child.StdOut := OpenProcessFile(child.PID, 'stdout', omRead);
    child.StdErr := OpenProcessFile(child.PID, 'stderr', omRead);
    if (child.Control = 0) or (child.ExitCode = 0) or (child.StdIn = 0) or (child.StdOut = 0) or (child.StdErr = 0) or not WriteArguments(child.PID, params) then begin
        CancelChild(child);
        exit;
    end;
    PrepareChild := true;
end;

end.
