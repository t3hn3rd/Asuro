unit driver.storage.fs.process;

interface

procedure UnitTest;
procedure LaunchUnitTest;

implementation

uses
    boot.mgr,
    core.ds.lists,
    core.strings,
    core.util,
    driver.storage.filedispatch,
    driver.storage.types,
    driver.storage.vfs,
    io.syslog,
    io.stdio,
    memory.heap,
    proc.mgr,
    proc.env,
    proc.types,
    test.harness;

const
    STREAM_CAPACITY = 4096;

type
    TProcessFileKind = (pfMetadata, pfControl, pfLaunch, pfArgs, pfInput, pfOutput, pfError, pfExitCode, pfEnvironment);
    PLaunchSession = ^TLaunchSession;
    TLaunchSession = record
        Next        : PLaunchSession;
        Owner       : PProcessContext;
        Child       : PProcessContext;
        PID         : uint32;
        Reservation : TProcessIDReservation;
        References  : uint32;
        Started     : Boolean;
        Finished    : Boolean;
        ExitCode    : uint32;
        FinalState  : TProcessState;
        Name        : array[0..31] of char;
        Args        : POutBuf;
        StdIn       : POutBuf;
        StdOut      : POutBuf;
        StdErr      : POutBuf;
    end;

    PProcessFile = ^TProcessFile;
    TProcessFile = record
        Length    : uint32;
        Data      : array[0..31] of char;
        Kind      : TProcessFileKind;
        PID       : uint32;
        Identity  : PProcessContext;
        Session   : PLaunchSession;
        Writable  : Boolean;
        Submitted : Boolean;
    end;

var
    filesystem : TFilesystem;
    volume     : TStorage_Volume;
    sessions   : PLaunchSession;

function Lock : uint32;
var
    flags : uint32;

begin
    asm
        pushfd
        cli
        pop flags
    end;
    Lock := flags;
end;

procedure Unlock(flags : uint32);
begin
    asm
        push flags
        popfd
    end;
end;

function RelativePath(path : PChar) : PChar;
begin
    if path = nil then exit('');
    while path^ = '/' do inc(path);
    RelativePath := path;
end;

function ParsePID(path : PChar; var pid : uint32) : Boolean;
var
    digit : uint32;

begin
    ParsePID := false;
    path := RelativePath(path);
    pid := 0;
    if path^ = #0 then exit;
    if (path^ = '0') and (path[1] <> #0) then exit;
    while path^ <> #0 do begin
        if not (path^ in ['0'..'9']) then exit;
        digit := Ord(path^) - Ord('0');
        if pid > ($FFFFFFFF - digit) div 10 then exit;
        pid := pid * 10 + digit;
        inc(path);
    end;
    ParsePID := true;
end;

function StateText(state : TProcessState) : PChar;
begin
    case state of
        psCreated: StateText := 'created';
        psRunning: StateText := 'running';
        psReady: StateText := 'ready';
        psSuspended: StateText := 'suspended';
        psAwaiting: StateText := 'awaiting';
        psFinished: StateText := 'finished';
        psError: StateText := 'error';
    end;
end;

function FindSession(pid : uint32) : PLaunchSession;
begin
    FindSession := sessions;
    while FindSession <> nil do begin
        if FindSession^.PID = pid then exit;
        FindSession := FindSession^.Next;
    end;
end;

procedure ReleaseReference(session : PLaunchSession);
begin
    dec(session^.References);
    if session^.References <> 0 then exit;
    freeOutBuf(session^.Args);
    freeOutBuf(session^.StdIn);
    if session^.StdErr <> session^.StdOut then freeOutBuf(session^.StdErr);
    freeOutBuf(session^.StdOut);
    kfree(void(session));
end;

procedure ChildExited(handle : void);
var
    session : PLaunchSession;
    flags   : uint32;

begin
    flags := Lock;
    session := PLaunchSession(handle);
    session^.ExitCode := session^.Child^.ExitCode;
    session^.FinalState := session^.Child^.State;
    session^.Child := nil;
    session^.Finished := true;
    NotifyChange(session);
    bufClose(session^.StdIn);
    bufClose(session^.StdOut);
    bufClose(session^.StdErr);
    { The child and owner both hold references to the session. }
    ReleaseReference(session);
    Unlock(flags);
end;

procedure OwnerExited(handle : void);
var
    session : PLaunchSession;
    link    : ^PLaunchSession;
    flags   : uint32;

begin
    flags := Lock;
    session := PLaunchSession(handle);
    link := @sessions;
    while (link^ <> nil) and (link^ <> session) do link := @link^^.Next;
    if link^ = session then begin
        link^ := session^.Next;
        proc.mgr.releaseProcessID(session^.Reservation);
    end;
    session^.Owner := nil;
    bufClose(session^.StdIn);
    bufClose(session^.StdOut);
    bufClose(session^.StdErr);
    if session^.Child <> nil then proc.mgr.kill(session^.PID);
    ReleaseReference(session);
    Unlock(flags);
end;

procedure AttachChild(process : PProcessContext; data : Pointer);
var
    session : PLaunchSession;
    cwd     : PChar;
    length  : uint32;

begin
    session := PLaunchSession(data);
    if (session^.Owner <> nil) and (session^.Owner^.Cwd <> nil) then begin
        length := stringSize(session^.Owner^.Cwd) + 1;
        cwd := PChar(kalloc(length));
        if cwd <> nil then begin
            memcpy(uint32(session^.Owner^.Cwd), uint32(cwd), length);
            kfree(void(process^.Cwd));
            process^.Cwd := cwd;
        end;
    end;
    session^.PID := process^.ProcessID;
    proc.mgr.reserveProcessID(session^.Reservation, process^.ProcessID);
    session^.Child := process;
    memcpy(uint32(@process^.Name[0]), uint32(@session^.Name[0]), SizeOf(session^.Name));
    inc(session^.References);
    proc.mgr.bindResource(process, rkCustom, void(session), @ChildExited);
    session^.Next := sessions;
    sessions := session;
end;

function NewSession(path : PChar; length : uint32) : PLaunchSession;
var
    session : PLaunchSession;

begin
    NewSession := nil;
    session := PLaunchSession(kalloc(SizeOf(TLaunchSession)));
    if session = nil then exit;
    memset(uint32(session), 0, SizeOf(TLaunchSession));
    session^.References := 1;
    session^.Owner := CurrentProcess;
    session^.Args := createOutBuf(length + 1);
    session^.StdIn := createStreamBuf(STREAM_CAPACITY);
    session^.StdOut := createStreamBuf(STREAM_CAPACITY);
    session^.StdErr := createStreamBuf(STREAM_CAPACITY);
    if (session^.Args = nil) or (session^.StdIn = nil) or (session^.StdOut = nil) or (session^.StdErr = nil) then begin
        ReleaseReference(session);
        exit;
    end;
    if bufWriteBytes(session^.Args, path, length + 1) <> length + 1 then begin
        ReleaseReference(session);
        exit;
    end;
    NewSession := session;
end;

function LaunchExecutable(data : PProcessFile; offset : uint32; buffer : Pointer; length : uint32) : TError;
var
    session : PLaunchSession;
    path    : PChar;
    arg     : TParamList;
    flags   : uint32;

begin
    if (offset <> 0) or (buffer = nil) or (length = 0) or (length >= High(uint32) - 2) then exit(eInvalidArgument);
    flags := Lock;
    if data^.Submitted then begin
        Unlock(flags);
        exit(eFileInUse);
    end;
    data^.Submitted := true;
    Unlock(flags);
    path := PChar(kalloc(length + 1));
    if path = nil then exit(eOutOfMemory);
    memcpy(uint32(buffer), uint32(path), length);
    path[length] := #0;
    if (path^ <> '/') or (stringSize(path) <> length) then begin
        kfree(void(path));
        exit(eInvalidArgument);
    end;
    session := NewSession(path, length);
    kfree(void(path));
    if session = nil then exit(eOutOfMemory);
    flags := Lock;
    proc.mgr.bindResource(session^.Owner, rkCustom, void(session), @OwnerExited);
    Unlock(flags);
    arg.Param := session^.Args^.buf;
    arg.Next := nil;
    data^.PID := driver.storage.filedispatch.dispatchDeferred(arg.Param, @arg, session^.StdIn, session^.StdOut, session^.StdErr, @AttachChild, session);
    if data^.PID = 0 then begin
        flags := Lock;
        proc.mgr.unbindResource(session^.Owner, void(session));
        Unlock(flags);
    end;
    LaunchExecutable := eNone;
end;

function DecodeArgs(bytes : POutBuf) : PParamList;
var
    head, tail, item : PParamList;
    offset, length   : uint32;

begin
    head := nil;
    tail := nil;
    offset := 0;
    while offset < bytes^.len do begin
        length := stringSize(@bytes^.buf[offset]);
        item := PParamList(kalloc(SizeOf(TParamList)));
        if item = nil then begin
            freeParams(head);
            exit(nil);
        end;
        item^.Next := nil;
        item^.Param := PChar(kalloc(length + 1));
        if item^.Param = nil then begin
            kfree(void(item));
            freeParams(head);
            exit(nil);
        end;
        memcpy(uint32(@bytes^.buf[offset]), uint32(item^.Param), length + 1);
        if tail = nil then head := item else tail^.Next := item;
        tail := item;
        inc(offset, length + 1);
    end;
    DecodeArgs := head;
end;

function ReplaceArgs(session : PLaunchSession; offset : uint32; buffer : Pointer; length : uint32) : TError;
var
    bytes      : POutBuf;
    args       : PParamList;
    pathLength : uint32;

begin
    if (session^.Child = nil) or session^.Started or (session^.Child^.State <> psSuspended) then exit(eFileInUse);
    if (offset <> 0) or ((length <> 0) and (buffer = nil)) then exit(eInvalidArgument);
    if (length <> 0) and (PChar(buffer)[length - 1] <> #0) then exit(eInvalidArgument);
    pathLength := stringSize(session^.Args^.buf) + 1;
    if length >= High(uint32) - pathLength then exit(eInvalidArgument);
    bytes := createOutBuf(pathLength + length + 1);
    if bytes = nil then exit(eOutOfMemory);
    if (bufWriteBytes(bytes, session^.Args^.buf, pathLength) <> pathLength) or
       (bufWriteBytes(bytes, buffer, length) <> length) then begin
        freeOutBuf(bytes);
        exit(eOutOfMemory);
    end;
    args := DecodeArgs(bytes);
    if args = nil then begin
        freeOutBuf(bytes);
        exit(eOutOfMemory);
    end;
    freeParams(session^.Child^.LaunchParams);
    session^.Child^.LaunchParams := args;
    freeOutBuf(session^.Args);
    session^.Args := bytes;
    ReplaceArgs := eNone;
end;

function Snapshot(pid : uint32; name : PChar; var data : TProcessFile) : Boolean;
var
    flags   : uint32;
    process : PProcessContext;
    session : PLaunchSession;
    text    : PChar;

begin
    Snapshot := false;
    flags := Lock;
    process := findByID(pid);
    text := nil;
    if process <> nil then begin
        if stringEquals(name, 'name') then text := @process^.Name[0]
        else if stringEquals(name, 'status') then text := StateText(process^.State);
    end else begin
        session := FindSession(pid);
        if session <> nil then begin
            if stringEquals(name, 'name') then text := @session^.Name[0]
            else if stringEquals(name, 'status') then text := StateText(session^.FinalState);
        end;
    end;
    if text <> nil then begin
        data.Length := stringSize(text);
        memcpy(uint32(text), uint32(@data.Data[0]), data.Length);
        Snapshot := true;
    end;
    Unlock(flags);
end;

procedure AddEntry(entries : PLinkedListBase; name : PChar; kind : TDirectory_Entry_Type; size : uint32);
var
    entry : PDirectory_Entry;

begin
    entry := PDirectory_Entry(LL_Add(entries));
    entry^.fileName := stringCopy(name);
    entry^.entryType := kind;
    entry^.fileSize := size;
end;

function ReadDirectory(source : PStorage_Volume; directory : PChar; status : PUInt32) : PLinkedListBase;
var
    entries : PLinkedListBase;
    flags   : uint32;
    index   : uint32;
    pid     : uint32;
    process : PProcessContext;
    name    : PChar;
    session : PLaunchSession;
    envData : PChar;
    envSize : uint32;

begin
    ReadDirectory := nil;
    if status <> nil then status^ := Ord(eDirectoryDoesNotExist);
    directory := RelativePath(directory);
    flags := Lock;
    if directory^ = #0 then begin
        entries := LL_New(SizeOf(TDirectory_Entry));
        AddEntry(entries, 'launch', fileEntry, SizeOf(uint32));
        index := 0;
        while index < processCount do begin
            process := getProcessByIndex(index);
            if process <> nil then begin
                name := intToString(process^.ProcessID);
                AddEntry(entries, name, directoryEntry, 0);
                kfree(void(name));
            end;
            inc(index);
        end;
        session := sessions;
        while session <> nil do begin
            if session^.Finished then begin
                name := intToString(session^.PID);
                AddEntry(entries, name, directoryEntry, 0);
                kfree(void(name));
            end;
            session := session^.Next;
        end;
        ReadDirectory := entries;
    end else if ParsePID(directory, pid) then begin
        process := findByID(pid);
        session := FindSession(pid);
        if (process <> nil) or (session <> nil) then begin
            entries := LL_New(SizeOf(TDirectory_Entry));
            if process <> nil then begin
                AddEntry(entries, 'name', fileEntry, stringSize(@process^.Name[0]));
                AddEntry(entries, 'status', fileEntry, stringSize(StateText(process^.State)));
                GetEnvironment(process, envData, envSize);
                AddEntry(entries, 'env', fileEntry, envSize);
            end else begin
                AddEntry(entries, 'name', fileEntry, stringSize(@session^.Name[0]));
                AddEntry(entries, 'status', fileEntry, stringSize(StateText(session^.FinalState)));
            end;
            if pid <> 0 then AddEntry(entries, 'control', fileEntry, 0);
            if session <> nil then begin
                AddEntry(entries, 'args', fileEntry, session^.Args^.len);
                AddEntry(entries, 'stdin', fileEntry, session^.StdIn^.len);
                AddEntry(entries, 'stdout', fileEntry, session^.StdOut^.len);
                AddEntry(entries, 'stderr', fileEntry, session^.StdErr^.len);
                AddEntry(entries, 'exitcode', fileEntry, SizeOf(uint32));
            end;
            ReadDirectory := entries;
        end;
    end;
    Unlock(flags);
    if (ReadDirectory <> nil) and (status <> nil) then status^ := Ord(eNone);
end;

function EnvironmentProcess(data : PProcessFile) : PProcessContext;
var
    process : PProcessContext;
    session : PLaunchSession;

begin
    EnvironmentProcess := nil;
    process := findByID(data^.PID);
    if (process = nil) or (process <> data^.Identity) then exit;
    if process = CurrentProcess then exit(process);
    session := FindSession(data^.PID);
    if (session <> nil) and (session^.Owner = CurrentProcess) and (session^.Child = process) and not session^.Started then
        EnvironmentProcess := process;
end;

function OpenProcessFile(data : PProcessFile; name : PChar) : TError;
var
    session : PLaunchSession;
    owner   : Boolean;
    child   : Boolean;

begin
    data^.Identity := findByID(data^.PID);
    session := FindSession(data^.PID);
    if stringEquals(name, 'env') then begin
        if EnvironmentProcess(data) = nil then exit(ePermissionDenied);
        data^.Kind := pfEnvironment;
        data^.Length := High(uint32);
        if session <> nil then begin
            data^.Session := session;
            inc(session^.References);
        end;
        exit(eNone);
    end;
    if stringEquals(name, 'control') then begin
        if data^.PID = 0 then exit(ePermissionDenied);
        if not data^.Writable then exit(eWriteOnly);
        if (data^.Identity = nil) and (session = nil) then exit(eFileDoesNotExist);
        if (session <> nil) and (session^.Owner <> CurrentProcess) then exit(ePermissionDenied);
        data^.Kind := pfControl;
    end else if stringEquals(name, 'args') then data^.Kind := pfArgs
    else if stringEquals(name, 'stdin') then data^.Kind := pfInput
    else if stringEquals(name, 'stdout') then data^.Kind := pfOutput
    else if stringEquals(name, 'stderr') then data^.Kind := pfError
    else if stringEquals(name, 'exitcode') then data^.Kind := pfExitCode
    else begin
        if data^.Writable then exit(eReadOnly);
        data^.Kind := pfMetadata;
        if Snapshot(data^.PID, name, data^) then exit(eNone);
        exit(eFileDoesNotExist);
    end;
    if session = nil then begin
        if data^.Kind = pfControl then exit(eNone);
        exit(eFileDoesNotExist);
    end;
    owner := session^.Owner = CurrentProcess;
    child := session^.Child = CurrentProcess;
    case data^.Kind of
        pfArgs: begin
            if not owner and (data^.Writable or not child) then exit(ePermissionDenied);
            data^.Length := High(uint32);
        end;
        pfInput: begin
            if (data^.Writable and not owner) or (not data^.Writable and not child) then exit(ePermissionDenied);
            data^.Length := High(uint32);
        end;
        pfOutput, pfError: begin
            if (data^.Writable and not child) or (not data^.Writable and not owner) then exit(ePermissionDenied);
            data^.Length := High(uint32);
        end;
        pfExitCode: begin
            if data^.Writable then exit(eReadOnly);
            if not owner then exit(ePermissionDenied);
            data^.Length := SizeOf(uint32);
        end;
    end;
    data^.Session := session;
    inc(session^.References);
    OpenProcessFile := eNone;
end;

function OpenFile(source : PStorage_Volume; directory, name : PChar; writable, allowCreate : Boolean; var size : uint32; var status : TError) : Pointer;
var
    data  : PProcessFile;
    flags : uint32;

begin
    OpenFile := nil;
    size := 0;
    data := PProcessFile(kalloc(SizeOf(TProcessFile)));
    if data = nil then begin
        status := eOutOfMemory;
        exit;
    end;
    memset(uint32(data), 0, SizeOf(TProcessFile));
    data^.Writable := writable;
    flags := Lock;
    if (RelativePath(directory)^ = #0) and stringEquals(name, 'launch') then begin
        data^.Kind := pfLaunch;
        data^.Length := SizeOf(uint32);
        if writable then status := eNone else status := eWriteOnly;
    end else if ParsePID(directory, data^.PID) then status := OpenProcessFile(data, name)
    else status := eFileDoesNotExist;
    Unlock(flags);
    if status <> eNone then begin
        kfree(void(data));
        exit;
    end;
    size := data^.Length;
    OpenFile := data;
end;

procedure CloseFile(context : Pointer);
var
    data  : PProcessFile;
    flags : uint32;

begin
    data := PProcessFile(context);
    if data = nil then exit;
    flags := Lock;
    if data^.Session <> nil then ReleaseReference(data^.Session);
    kfree(context);
    Unlock(flags);
end;

function CopyRead(source : Pointer; size, offset : uint32; buffer : Pointer; length : uint32) : uint32;
begin
    if offset >= size then exit(0);
    CopyRead := size - offset;
    if CopyRead > length then CopyRead := length;
    if CopyRead > 0 then memcpy(uint32(source) + offset, uint32(buffer), CopyRead);
end;

function StreamBuffer(data : PProcessFile) : POutBuf;
begin
    case data^.Kind of
        pfArgs: StreamBuffer := data^.Session^.Args;
        pfInput: StreamBuffer := data^.Session^.StdIn;
        pfOutput: StreamBuffer := data^.Session^.StdOut;
        pfError: StreamBuffer := data^.Session^.StdErr;
        else StreamBuffer := nil;
    end;
end;

function ReadProcessFile(data : PProcessFile; offset : uint32; buffer : Pointer; length : uint32; var count : uint32) : TError;
var
    stream : POutBuf;
    process : PProcessContext;
    envData : PChar;
    envSize : uint32;

begin
    count := 0;
    if data = nil then exit(eInvalidHandle);
    if (buffer = nil) and (length <> 0) then exit(eInvalidArgument);
    case data^.Kind of
        pfMetadata: count := CopyRead(@data^.Data[0], data^.Length, offset, buffer, length);
        pfLaunch: count := CopyRead(@data^.PID, SizeOf(uint32), offset, buffer, length);
        pfControl: exit(eWriteOnly);
        pfExitCode: if data^.Session^.Finished then count := CopyRead(@data^.Session^.ExitCode, SizeOf(uint32), offset, buffer, length);
        pfInput, pfOutput, pfError: begin
            if data^.Writable then exit(eWriteOnly);
            count := bufReadInput(StreamBuffer(data), buffer, length);
        end;
        pfArgs: begin
            stream := StreamBuffer(data);
            count := CopyRead(stream^.buf, stream^.len, offset, buffer, length);
        end;
        pfEnvironment: begin
            process := EnvironmentProcess(data);
            if process = nil then exit(ePermissionDenied);
            GetEnvironment(process, envData, envSize);
            count := CopyRead(envData, envSize, offset, buffer, length);
        end;
    end;
    ReadProcessFile := eNone;
end;

procedure ReadFile(source : PStorage_Volume; directory, name : PChar; offset : uint32; buffer : PUInt32; length : uint32; context : Pointer; bytesRead : PUInt32; callback : TIOCallback; callbackData : Pointer);
var
    count : uint32;
    error : TError;
    flags : uint32;

begin
    flags := Lock;
    error := ReadProcessFile(PProcessFile(context), offset, buffer, length, count);
    Unlock(flags);
    if bytesRead <> nil then bytesRead^ := count;
    if callback <> nil then callback(error, callbackData);
end;

function ControlProcess(data : PProcessFile; command : PChar) : TError;
var
    flags   : uint32;
    process : PProcessContext;

begin
    flags := Lock;
    if (data^.Session <> nil) and (data^.Session^.Owner <> CurrentProcess) then begin
        Unlock(flags);
        exit(ePermissionDenied);
    end;
    if (data^.Session <> nil) and stringEquals(command, 'release') then begin
        ControlProcess := eFileInUse;
        if data^.Session^.Finished and (data^.Session^.Owner = CurrentProcess) then begin
            proc.mgr.unbindResource(CurrentProcess, void(data^.Session));
            ControlProcess := eNone;
        end;
        Unlock(flags);
        exit;
    end;
    process := findByID(data^.PID);
    ControlProcess := eFileDoesNotExist;
    if (process <> nil) and (process = data^.Identity) and not (process^.State in [psFinished, psError]) then begin
        ControlProcess := eNone;
        if stringEquals(command, 'resume') and (data^.Session <> nil) and (process^.State = psSuspended) then begin
            data^.Session^.Started := true;
            proc.mgr.makeRunnable(process);
        end else if stringEquals(command, 'merge-stderr') and (data^.Session <> nil) and (process^.State = psSuspended) and not data^.Session^.Started then begin
            if data^.Session^.StdErr <> data^.Session^.StdOut then begin
                if data^.Session^.StdErr^.len <> 0 then ControlProcess := eFileInUse
                else begin
                    freeOutBuf(data^.Session^.StdErr);
                    data^.Session^.StdErr := data^.Session^.StdOut;
                    process^.StdErr := data^.Session^.StdOut;
                end;
            end;
        end else if stringEquals(command, 'close-stdin') and (data^.Session <> nil) then begin
            bufClose(data^.Session^.StdIn);
        end else if stringEquals(command, 'terminate') then begin
            if (data^.Session <> nil) and not data^.Session^.Started then proc.mgr.kill(data^.PID)
            else proc.mgr.terminate(data^.PID);
        end
        else if stringEquals(command, 'kill') then proc.mgr.kill(data^.PID)
        else ControlProcess := eInvalidArgument;
    end;
    Unlock(flags);
end;

function WriteControl(data : PProcessFile; offset : uint32; buffer : PUInt32; length : uint32) : TError;
var
    command : array[0..15] of char;

begin
    if data = nil then exit(eInvalidHandle);
    if data^.Kind <> pfControl then exit(eReadOnly);
    if (offset <> 0) or (buffer = nil) or (length = 0) or (length >= SizeOf(command)) then exit(eInvalidArgument);
    memcpy(uint32(buffer), uint32(@command[0]), length);
    command[length] := #0;
    if stringSize(@command[0]) <> length then exit(eInvalidArgument);
    WriteControl := ControlProcess(data, @command[0]);
end;

function WriteProcessFile(data : PProcessFile; offset : uint32; buffer : PUInt32; length : uint32; var written : uint32) : TError;
var
    stream : POutBuf;
    process : PProcessContext;

begin
    if data = nil then exit(eInvalidHandle);
    if not data^.Writable then exit(eReadOnly);
    case data^.Kind of
        pfEnvironment: begin
            process := EnvironmentProcess(data);
            if process = nil then exit(ePermissionDenied);
            if offset <> 0 then exit(eInvalidArgument);
            if not ReplaceEnvironment(process, buffer, length) then exit(eInvalidArgument);
            written := length;
            exit(eNone);
        end;
        pfArgs: begin
            WriteProcessFile := ReplaceArgs(data^.Session, offset, buffer, length);
            if WriteProcessFile = eNone then written := length;
            exit;
        end;
        pfInput, pfOutput, pfError: begin
            if data^.Session^.Finished then exit(eIOCancelled);
            if (length <> 0) and (buffer = nil) then exit(eInvalidArgument);
            stream := StreamBuffer(data);
            if stream^.Closed then exit(eIOCancelled);
            written := bufTryWriteBytes(stream, buffer, length);
            exit(eNone);
        end;
    end;
    WriteProcessFile := eReadOnly;
end;

procedure WriteFile(source : PStorage_Volume; directory, name : PChar; offset : uint32; buffer : PUInt32; length : uint32; context : Pointer; bytesWritten : PUInt32; callback : TIOCallback; callbackData : Pointer);
var
    error : TError;
    data  : PProcessFile;
    flags : uint32;
    count : uint32;

begin
    if bytesWritten <> nil then bytesWritten^ := 0;
    count := 0;
    data := PProcessFile(context);
    if data = nil then error := eInvalidHandle
    else if data^.Kind = pfLaunch then begin
        error := LaunchExecutable(data, offset, buffer, length);
        if error = eNone then count := length;
    end else if data^.Kind = pfControl then begin
        error := WriteControl(data, offset, buffer, length);
        if error = eNone then count := length;
    end
    else begin
        flags := Lock;
        error := WriteProcessFile(data, offset, buffer, length, count);
        Unlock(flags);
    end;
    if bytesWritten <> nil then bytesWritten^ := count;
    if callback <> nil then callback(error, callbackData);
end;

function QueryChange(sourceVolume : PStorage_Volume; directory : Boolean; context : Pointer; scope : TChangeScope; var source : Pointer; var revision : uint64; var readable : Boolean) : TError;
var
    data   : PProcessFile;
    stream : POutBuf;

begin
    data := PProcessFile(context);
    if directory or (scope <> csObject) or (data = nil) or (data^.Session = nil) then exit(eNotSupported);
    readable := false;
    revision := 0;
    if data^.Kind = pfExitCode then begin
        source := data^.Session;
        if data^.Session^.Finished then begin
            revision := 1;
            readable := true;
        end;
        exit(eNone);
    end;
    if not (data^.Kind in [pfInput, pfOutput, pfError]) then exit(eNotSupported);
    stream := StreamBuffer(data);
    source := stream;
    revision := stream^.Revision;
    if data^.Writable then readable := (stream^.len < stream^.cap) or stream^.Closed
    else readable := (stream^.len > 0) or stream^.Closed;
    QueryChange := eNone;
end;

procedure Init;
begin
    filesystem.sName := 'process';
    filesystem.readDirCallback := @ReadDirectory;
    filesystem.openFileAccessCallback := @OpenFile;
    filesystem.closeFileCallback := @CloseFile;
    filesystem.readOffsetAsyncCallback := @ReadFile;
    filesystem.writeOffsetAsyncCallback := @WriteFile;
    filesystem.queryChangeCallback := @QueryChange;
    volume.filesystem := @filesystem;
    volume.lifecycleFlags := STORAGE_VOLUME_FLAG_DEVICELESS;
    if mountVolume('/dev/process', @volume) <> pvRegistered then
        io.syslog.logln('processfs', 'Could not mount /dev/process');
end;

procedure TestProcess(context : PProcessContext);
begin
end;

procedure TestControl(context : PTestContext);
var
    process : PProcessContext;
    pid     : uint32;
    name    : PChar;
    prefix  : PChar;
    path    : PChar;
    handle  : TFileHandle;

begin
    process := proc.mgr.createSuspended(nil, 'processfs-test', @TestProcess, nil, 1, false);
    test.harness.Assert(context, process <> nil, 'create test process');
    if process = nil then exit;
    pid := process^.ProcessID;
    name := intToString(pid);
    prefix := stringConcat('/dev/process/', name);
    path := stringConcat(prefix, '/control');
    kfree(void(name));
    kfree(void(prefix));
    handle := driver.storage.vfs.OpenFile(path, omWrite, nil);
    kfree(void(path));
    test.harness.Assert(context, handle <> 0, 'open process control through VFS');
    if handle <> 0 then begin
        test.harness.Assert(context, driver.storage.vfs.WriteFile(handle, 0, PUInt8(PChar('invalid')), 7) = 0, 'reject invalid control command');
        test.harness.Assert(context, driver.storage.vfs.WriteFile(handle, 0, PUInt8(PChar('terminate')), 9) = 9, 'request termination through VFS');
        test.harness.Assert(context, process^.PendingMsg = smTerminate, 'termination delivered');
        test.harness.Assert(context, driver.storage.vfs.WriteFile(handle, 0, PUInt8(PChar('kill')), 4) = 4, 'kill through VFS');
        driver.storage.vfs.CloseFile(handle);
    end;
    proc.mgr.kill(pid);
end;

procedure UnitTest;
var
    context : TTestContext;
    handle  : TFileHandle;
    buffer  : array[0..31] of char;
    count   : uint32;
    pid     : uint32;

begin
    test.harness.Start(@context, 'driver.storage.fs.process');
    test.harness.Assert(@context, ParsePID('0', pid) and (pid = 0), 'parse idle PID');
    test.harness.Assert(@context, ParsePID('4294967295', pid) and (pid = $FFFFFFFF), 'parse maximum PID');
    test.harness.Assert(@context, not ParsePID('4294967296', pid), 'reject overflowing PID');
    test.harness.Assert(@context, not ParsePID('0/nested', pid), 'reject nested PID');
    handle := driver.storage.vfs.OpenFile('/dev/process/0/name', omRead, nil);
    test.harness.Assert(@context, handle <> 0, 'open idle name through VFS');
    if handle <> 0 then begin
        count := driver.storage.vfs.ReadFile(handle, 0, PUInt8(@buffer[0]), 31);
        buffer[count] := #0;
        test.harness.Assert(@context, stringEquals(@buffer[0], 'Idle'), 'idle name snapshot');
        count := driver.storage.vfs.ReadFile(handle, 1, PUInt8(@buffer[0]), 2);
        buffer[count] := #0;
        test.harness.Assert(@context, stringEquals(@buffer[0], 'dl'), 'offset read');
        test.harness.Assert(@context, driver.storage.vfs.ReadFile(handle, 32, PUInt8(@buffer[0]), 1) = 0, 'end of file');
        driver.storage.vfs.CloseFile(handle);
    end;
    test.harness.Assert(@context, driver.storage.vfs.OpenFile('/dev/process/0/unknown', omRead, nil) = 0, 'reject unknown file');
    test.harness.Assert(@context, driver.storage.vfs.OpenFile('/dev/process/0/name', omWrite, nil) = 0, 'reject write access');
    test.harness.Assert(@context, driver.storage.vfs.OpenFile('/dev/process/0/control', omWrite, nil) = 0, 'protect idle process');
    TestControl(@context);
    test.harness.Finish(@context);
end;

function OpenChildFile(pid : uint32; name : PChar; mode : TOpenMode) : TFileHandle;
var
    number : PChar;
    prefix : PChar;
    path   : PChar;
    root   : PChar;

begin
    number := intToString(pid);
    root := stringConcat('/dev/process/', number);
    prefix := stringConcat(root, '/');
    path := stringConcat(prefix, name);
    kfree(void(number));
    kfree(void(root));
    kfree(void(prefix));
    OpenChildFile := driver.storage.vfs.OpenFile(path, mode, nil);
    kfree(void(path));
end;

procedure TestBoundedInput(context : PTestContext; process : PProcessContext; input : TFileHandle);
var
    bytes    : PChar;
    revision : uint64;
    count    : uint32;

begin
    bytes := PChar(kalloc(STREAM_CAPACITY + 1));
    test.harness.Assert(context, bytes <> nil, 'allocate stream test data');
    if bytes = nil then exit;
    memset(uint32(bytes), Ord('A'), STREAM_CAPACITY + 1);
    test.harness.Assert(context, driver.storage.vfs.WriteFile(input, 0, PUInt8(bytes), STREAM_CAPACITY + 1) = STREAM_CAPACITY, 'stdin returns partial write at capacity');
    test.harness.Assert(context, process^.StdIn^.len = STREAM_CAPACITY, 'stdin stays bounded');
    test.harness.Assert(context, driver.storage.vfs.WriteFile(input, 0, PUInt8(bytes), 1) = 0, 'full stdin accepts no bytes');
    test.harness.Assert(context, driver.storage.vfs.GetChangeRevision(input, csObject, revision) = eNone, 'stdin writer supports change waits');
    test.harness.Assert(context, bufReadInput(process^.StdIn, bytes, 2) = 2, 'reader frees stream space');
    test.harness.Assert(context, driver.storage.vfs.AwaitChange(input, csObject, revision, 0) = eNone, 'writer wakes when stream space becomes available');
    test.harness.Assert(context, driver.storage.vfs.WriteFile(input, 0, PUInt8(PChar('BC')), 2) = 2, 'write wraps within bounded stdin');
    count := bufReadInput(process^.StdIn, bytes, STREAM_CAPACITY + 1);
    test.harness.Assert(context, count = STREAM_CAPACITY, 'read wrapped fifo');
    test.harness.Assert(context, (bytes[0] = 'A') and (bytes[STREAM_CAPACITY - 2] = 'B') and (bytes[STREAM_CAPACITY - 1] = 'C'), 'preserve fifo order');
    test.harness.Assert(context, bufReadInput(process^.StdIn, bytes, 1) = 0, 'consumed input no longer retained');
    kfree(void(bytes));
end;

procedure LaunchUnitTest;
var
    context : TTestContext;
    launch, other, args, input, output, control, exitFile : TFileHandle;
    pid, failedPID, count, code : uint32;
    process : PProcessContext;
    buffer  : array[0..63] of char;
    revision : uint64;

begin
    test.harness.Start(@context, 'driver.storage.fs.process.launch');
    launch := driver.storage.vfs.OpenFile('/dev/process/launch', omReadWrite, nil);
    other := driver.storage.vfs.OpenFile('/dev/process/launch', omReadWrite, nil);
    test.harness.Assert(@context, (launch <> 0) and (other <> 0), 'open independent launch handles');
    pid := 0;
    failedPID := High(uint32);
    if (launch <> 0) and (other <> 0) then begin
        test.harness.Assert(@context, driver.storage.vfs.WriteFile(launch, 0, PUInt8(PChar('/bin/cmd/echo')), 13) = 13, 'dispatch executable');
        test.harness.Assert(@context, driver.storage.vfs.WriteFile(other, 0, PUInt8(PChar('/no-such-executable')), 19) = 19, 'submit missing executable');
        test.harness.Assert(@context, driver.storage.vfs.ReadFile(launch, 0, PUInt8(@pid), SizeOf(pid)) = SizeOf(pid), 'read launch result');
        test.harness.Assert(@context, driver.storage.vfs.ReadFile(other, 0, PUInt8(@failedPID), SizeOf(failedPID)) = SizeOf(failedPID), 'read failed launch result');
        test.harness.Assert(@context, (pid <> 0) and (failedPID = 0), 'launch results are independent');
    end;
    if launch <> 0 then driver.storage.vfs.CloseFile(launch);
    if other <> 0 then driver.storage.vfs.CloseFile(other);
    process := nil;
    if pid <> 0 then process := findByID(pid);
    test.harness.Assert(@context, (process <> nil) and (process^.State = psSuspended), 'executable remains suspended');
    if process <> nil then begin
        args := OpenChildFile(pid, 'args', omWrite);
        input := OpenChildFile(pid, 'stdin', omWrite);
        output := OpenChildFile(pid, 'stdout', omRead);
        exitFile := OpenChildFile(pid, 'exitcode', omRead);
        control := OpenChildFile(pid, 'control', omWrite);
        test.harness.Assert(@context, (args <> 0) and (input <> 0) and (output <> 0) and (exitFile <> 0) and (control <> 0), 'open suspended process files');
        if (args <> 0) and (input <> 0) and (output <> 0) and (exitFile <> 0) and (control <> 0) then begin
            test.harness.Assert(@context, driver.storage.vfs.WriteFile(args, 0, PUInt8(PChar('with spaces'#0#0'last'#0)), 18) = 18, 'write NUL-separated arguments');
            test.harness.Assert(@context, paramCount(process^.LaunchParams) = 3, 'preserve empty argument');
            test.harness.Assert(@context, stringEquals(getParam(0, process^.LaunchParams), 'with spaces'), 'preserve argument spaces');
            test.harness.Assert(@context, driver.storage.vfs.WriteFile(args, 0, PUInt8(PChar('invalid')), 7) = 0, 'reject unterminated argument');
            TestBoundedInput(@context, process, input);
            test.harness.Assert(@context, driver.storage.vfs.WriteFile(input, 0, PUInt8(PChar('A'#0'B')), 3) = 3, 'write binary stdin');
            test.harness.Assert(@context, bufReadInput(process^.StdIn, @buffer[0], 2) = 2, 'consume initial stdin');
            test.harness.Assert(@context, (buffer[0] = 'A') and (buffer[1] = #0), 'preserve stdin NUL');
            test.harness.Assert(@context, bufReadInput(process^.StdIn, @buffer[0], 2) = 1, 'consume remaining stdin');
            test.harness.Assert(@context, buffer[0] = 'B', 'stdin cursor advances');
            test.harness.Assert(@context, driver.storage.vfs.GetChangeRevision(output, csObject, revision) = eNone, 'output supports change waits');
            test.harness.Assert(@context, driver.storage.vfs.WriteFile(control, 0, PUInt8(PChar('resume')), 6) = 6, 'resume child');
            test.harness.Assert(@context, process^.State = psReady, 'child becomes runnable');
            test.harness.Assert(@context, driver.storage.vfs.WriteFile(args, 0, PUInt8(PChar('late'#0)), 5) = 0, 'reject args after resume');
            test.harness.Assert(@context, driver.storage.vfs.WriteFile(input, 0, PUInt8(PChar('C')), 1) = 1, 'write stdin after resume');
            test.harness.Assert(@context, driver.storage.vfs.WriteFile(control, 0, PUInt8(PChar('close-stdin')), 11) = 11, 'close stdin');
            test.harness.Assert(@context, driver.storage.vfs.WriteFile(input, 0, PUInt8(PChar('D')), 1) = 0, 'reject closed stdin');
            { Boot tests run before the scheduler. Execute the child entry with its own context. }
            process^.EntryPoint(process);
            test.harness.Assert(@context, driver.storage.vfs.AwaitChange(output, csObject, revision, 0) = eNone, 'output readiness notification');
            process^.State := psFinished;
            proc.mgr.reapFinished;
            test.harness.Assert(@context, findByID(pid) = nil, 'child reaped');
            count := driver.storage.vfs.ReadFile(output, 0, PUInt8(@buffer[0]), 63);
            buffer[count] := #0;
            test.harness.Assert(@context, stringEquals(@buffer[0], 'with spaces  last '#10), 'retain output after reaping');
            test.harness.Assert(@context, driver.storage.vfs.ReadFile(output, 0, PUInt8(@buffer[0]), 63) = 0, 'stdout reads consume fifo data');
            code := High(uint32);
            test.harness.Assert(@context, driver.storage.vfs.ReadFile(exitFile, 0, PUInt8(@code), SizeOf(code)) = SizeOf(code), 'read retained exit code');
            test.harness.Assert(@context, code = 0, 'successful exit code');
            other := OpenChildFile(pid, 'exitcode', omRead);
            test.harness.Assert(@context, other <> 0, 'reopen exit code after child reaped');
            if other <> 0 then driver.storage.vfs.CloseFile(other);
            test.harness.Assert(@context, driver.storage.vfs.WriteFile(control, 0, PUInt8(PChar('release')), 7) = 7, 'release retained session');
            other := OpenChildFile(pid, 'exitcode', omRead);
            test.harness.Assert(@context, other = 0, 'released session is no longer visible');
            if other <> 0 then driver.storage.vfs.CloseFile(other);
        end else proc.mgr.kill(pid);
        if args <> 0 then driver.storage.vfs.CloseFile(args);
        if input <> 0 then driver.storage.vfs.CloseFile(input);
        if output <> 0 then driver.storage.vfs.CloseFile(output);
        if control <> 0 then driver.storage.vfs.CloseFile(control);
        if exitFile <> 0 then driver.storage.vfs.CloseFile(exitFile);
    end;
    test.harness.Finish(@context);
end;

initialization
    boot.mgr.registerBoot('driver.storage.fs.process', @Init, 'Mount Process Information', 'driver.storage.vfs');

end.
