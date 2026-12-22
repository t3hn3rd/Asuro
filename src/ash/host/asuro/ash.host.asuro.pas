unit ash.host.asuro;

interface

uses
    ash.host,
    core.vfs.api;

type
    PAsuroHostState = ^TAsuroHostState;
    TAsuroHostState = record
        Input       : TVFSHandle;
        Output      : TVFSHandle;
        Error       : TVFSHandle;
        Arguments   : TVFSHandle;
        Environment : TVFSHandle;
    end;

function InitAsuroHost(pid : uint32; var state : TAsuroHostState; var host : TAshHost) : Boolean;
procedure CloseAsuroHost(var state : TAsuroHostState);

implementation

uses
    ash.memory,
    ash.strings,
    ash.environment,
    driver.storage.vfs,
    driver.storage.types;

type
    TAsuroChild = TAshChild;
    PVFSDirectoryEntry = ^TVFSDirectoryEntry;

function OpenExisting(path : PChar; access : TVFSAccess) : TVFSHandle;
var
    handle : TVFSHandle;

begin
    if core.vfs.api.Open(0, path, access, VFS_OPEN_DEFAULT, vodOpenExisting, handle) <> vrSuccess then exit(VFS_INVALID_HANDLE);
    OpenExisting := handle;
end;

function ReadCount(handle : TVFSHandle; offset : uint32; buffer : Pointer; length : uint32) : uint32;
var
    transferred : uint32;

begin
    core.vfs.api.ReadAt(handle, offset, buffer, length, transferred);
    ReadCount := transferred;
end;

function WriteCount(handle : TVFSHandle; offset : uint32; buffer : Pointer; length : uint32) : uint32;
var
    transferred : uint32;

begin
    core.vfs.api.WriteAt(handle, offset, buffer, length, transferred);
    WriteCount := transferred;
end;

function HandleSize(handle : TVFSHandle; var size : uint32) : Boolean;
var
    value  : uint64;
    length : uint32;

begin
    size := 0;
    if core.vfs.api.GetInfo(handle, 'Size', @value, SizeOf(value), length) <> vrSuccess then exit(false);
    if (length <> SizeOf(value)) or (value > High(uint32)) then exit(false);
    size := uint32(value);
    HandleSize := true;
end;

function MapKind(value : uint32; var kind : TAshDirectoryKind) : Boolean;
begin
    case value of
        Ord(vokDirectory): kind := adDirectory;
        Ord(vokFile): kind := adFile;
        Ord(vokSymbolicLink): kind := adLink;
        Ord(vokDevice): kind := adDevice;
        else exit(false);
    end;
    MapKind := true;
end;

function HandleKind(handle : TVFSHandle; var kind : TAshDirectoryKind) : Boolean;
var
    value  : uint32;
    length : uint32;

begin
    if core.vfs.api.GetInfo(handle, 'Type', @value, SizeOf(value), length) <> vrSuccess then exit(false);
    HandleKind := (length = SizeOf(value)) and MapKind(value, kind);
end;

function OpenEndpoint(pid : uint32; name : PChar; access : TVFSAccess) : TVFSHandle;
var
    path   : array[0..63] of char;
    digits : array[0..9] of char;
    prefix : PChar;
    count  : uint32;
    index  : uint32;

begin
    prefix := '/dev/process/';
    index := 0;
    while prefix[index] <> #0 do begin
        path[index] := prefix[index];
        inc(index);
    end;
    count := 0;
    repeat
        digits[count] := char(Ord('0') + pid mod 10);
        pid := pid div 10;
        inc(count);
    until pid = 0;
    while count > 0 do begin
        dec(count);
        path[index] := digits[count];
        inc(index);
    end;
    path[index] := '/';
    inc(index);
    while name^ <> #0 do begin
        if index >= High(path) then exit(0);
        path[index] := name^;
        inc(index);
        inc(name);
    end;
    path[index] := #0;
    OpenEndpoint := OpenExisting(@path[0], access);
end;

function ReadInput(context : Pointer; buffer : Pointer; length : uint32) : uint32;
var
    handle   : TVFSHandle;
    revision : uint64;
    before   : uint64;
    count    : uint32;
    status   : TVFSResult;

begin
    ReadInput := 0;
    if length = 0 then exit;
    handle := PAsuroHostState(context)^.Input;
    repeat
        if core.vfs.api.GetChangeRevision(handle, vcsObject, revision) <> vrSuccess then exit;
        status := core.vfs.api.ReadAt(handle, 0, buffer, length, count);
        if count <> 0 then exit(count);
        if not (status in [vrSuccess, vrWouldBlock, vrTransferUnknown]) then exit;
        before := revision;
        if core.vfs.api.AwaitChange(handle, vcsObject, revision, VFS_WAIT_INFINITE) <> vrSuccess then exit;
        { An unchanged ready revision with no input remaining indicates EOF. }
        if revision = before then exit(ReadCount(handle, 0, buffer, length));
    until false;
end;

function WriteStream(handle : TVFSHandle; buffer : Pointer; length : uint32) : uint32;
var
    revision : uint64;
    before   : uint64;
    count    : uint32;
    total    : uint32;
    status   : TVFSResult;

begin
    total := 0;
    while total < length do begin
        if core.vfs.api.GetChangeRevision(handle, vcsObject, revision) <> vrSuccess then break;
        status := core.vfs.api.WriteAt(handle, 0, Pointer(PtrUInt(buffer) + total), length - total, count);
        inc(total, count);
        if total = length then break;
        if not (status in [vrSuccess, vrWouldBlock, vrTransferUnknown]) then break;
        before := revision;
        if core.vfs.api.AwaitChange(handle, vcsObject, revision, VFS_WAIT_INFINITE) <> vrSuccess then break;
        if (count = 0) and (revision = before) then break;
    end;
    WriteStream := total;
end;

function WriteOutput(context : Pointer; buffer : Pointer; length : uint32) : uint32;
begin
    WriteOutput := WriteStream(PAsuroHostState(context)^.Output, buffer, length);
end;

function WriteError(context : Pointer; buffer : Pointer; length : uint32) : uint32;
begin
    WriteError := WriteStream(PAsuroHostState(context)^.Error, buffer, length);
end;

function LoadText(context : Pointer; path : PChar; var arena : TAshArena; var text : TAshText) : Boolean;
var
    handle : TVFSHandle;
    length : uint32;
    offset : uint32;
    count  : uint32;
    status : TVFSResult;

begin
    LoadText := false;
    text.Data := nil;
    text.Length := 0;
    handle := OpenExisting(path, VFS_ACCESS_READ or VFS_ACCESS_READ_INFO);
    if handle = 0 then exit;
    if not HandleSize(handle, length) then begin
        core.vfs.api.Close(handle);
        exit;
    end;
    if length <> High(uint32) then text.Data := PChar(ArenaAlloc(arena, length + 1));
    if text.Data <> nil then begin
        offset := 0;
        while offset < length do begin
            status := core.vfs.api.ReadAt(handle, offset, Pointer(PtrUInt(text.Data) + offset), length - offset, count);
            if (status <> vrSuccess) or (count = 0) then break;
            inc(offset, count);
        end;
        if offset = length then begin
            text.Data[length] := #0;
            text.Length := length;
            LoadText := true;
        end else begin
            ArenaFree(arena, text.Data);
            text.Data := nil;
        end;
    end;
    core.vfs.api.Close(handle);
end;

function LoadEndpoint(handle : TVFSHandle; var arena : TAshArena; var text : TAshText) : Boolean;
var
    capacity : uint32;
    count    : uint32;
    index    : uint32;
    value    : PChar;
    status   : TVFSResult;

begin
    LoadEndpoint := false;
    text.Data := nil;
    text.Length := 0;
    capacity := 128;
    text.Data := PChar(ArenaAlloc(arena, capacity));
    if text.Data = nil then exit;
    while true do begin
        if text.Length = capacity - 1 then begin
            if capacity > High(uint32) div 2 then break;
            capacity := capacity * 2;
            value := PChar(ArenaAlloc(arena, capacity));
            if value = nil then break;
            index := 0;
            while index < text.Length do begin
                value[index] := text.Data[index];
                inc(index);
            end;
            ArenaFree(arena, text.Data);
            text.Data := value;
        end;
        status := core.vfs.api.ReadAt(handle, text.Length, Pointer(PtrUInt(text.Data) + text.Length), capacity - text.Length - 1, count);
        if not (status in [vrSuccess, vrEndOfData, vrTransferUnknown]) then break;
        if count = 0 then begin
            text.Data[text.Length] := #0;
            exit(true);
        end;
        inc(text.Length, count);
    end;
    ArenaFree(arena, text.Data);
    text.Data := nil;
    text.Length := 0;
end;

function LoadArguments(context : Pointer; var arena : TAshArena; var text : TAshText) : Boolean;
begin
    LoadArguments := LoadEndpoint(PAsuroHostState(context)^.Arguments, arena, text);
end;

function LoadEnvironment(context : Pointer; var arena : TAshArena; var text : TAshText) : Boolean;
begin
    LoadEnvironment := LoadEndpoint(PAsuroHostState(context)^.Environment, arena, text);
end;

function StoreEnvironment(context : Pointer; var text : TAshText) : Boolean;
var
    zero : char;

begin
    zero := #0;
    if text.Length = 0 then StoreEnvironment := WriteCount(PAsuroHostState(context)^.Environment, 0, @zero, 1) = 1
    else StoreEnvironment := WriteCount(PAsuroHostState(context)^.Environment, 0, text.Data, text.Length) = text.Length;
end;

function GetLocation(context : Pointer; var arena : TAshArena) : PChar;
var
    path : PChar;

begin
    path := GetWorkingDirectory;
    GetLocation := CopySpan(arena, path, TextLength(path));
    FreePath(path);
end;

function SetLocation(context : Pointer; path : PChar) : Boolean;
begin
    SetLocation := ChangeDirectory(path) = pvDirectory;
end;

function AddDirectoryEntry(var arena : TAshArena; var listing : TAshDirectoryListing; name : PChar; nameLength : uint32; kind : TAshDirectoryKind; size : uint32) : Boolean;
var
    item : PAshDirectoryEntry;

begin
    AddDirectoryEntry := false;
    item := PAshDirectoryEntry(ArenaAlloc(arena, SizeOf(TAshDirectoryEntry)));
    if item = nil then exit;
    item^.Name := CopySpan(arena, name, nameLength);
    if item^.Name = nil then begin
        ArenaFree(arena, item);
        exit;
    end;
    item^.Kind := kind;
    item^.Size := size;
    item^.FullPath := nil;
    item^.Next := listing.First;
    listing.First := item;
    AddDirectoryEntry := true;
end;

function CollectDirectory(var arena : TAshArena; var listing : TAshDirectoryListing; handle : TVFSHandle) : Boolean;
var
    buffer   : Pointer;
    capacity : uint32;
    count    : uint32;
    offset   : uint32;
    entry    : PVFSDirectoryEntry;
    name     : PChar;
    kind     : TAshDirectoryKind;
    size     : uint32;
    status   : TVFSResult;
    success  : Boolean;

begin
    CollectDirectory := false;
    capacity := 4096;
    buffer := ArenaAlloc(arena, capacity);
    if buffer = nil then begin
        capacity := 512;
        buffer := ArenaAlloc(arena, capacity);
    end;
    if buffer = nil then exit;
    success := true;
    while success do begin
        status := core.vfs.api.Read(handle, buffer, capacity, count);
        if status = vrEndOfData then break;
        if status = vrBufferTooSmall then begin
            ArenaFree(arena, buffer);
            if (count <= capacity) or (count > VFS_MAX_PATH_LENGTH + SizeOf(TVFSDirectoryEntry)) then exit;
            capacity := count;
            buffer := ArenaAlloc(arena, capacity);
            if buffer = nil then exit;
            continue;
        end;
        if (status <> vrSuccess) or (count = 0) or (count > capacity) then begin
            success := false;
            break;
        end;
        offset := 0;
        while (offset < count) and success do begin
            if count - offset < SizeOf(TVFSDirectoryEntry) then begin
                success := false;
                break;
            end;
            entry := PVFSDirectoryEntry(PtrUInt(buffer) + offset);
            inc(offset, SizeOf(TVFSDirectoryEntry));
            if (entry^.NameLength = 0) or (entry^.NameLength > count - offset) or not MapKind(entry^.Kind, kind) then begin
                success := false;
                break;
            end;
            name := PChar(PtrUInt(buffer) + offset);
            if not ((entry^.NameLength = 1) and (name[0] = '.')) and
               not ((entry^.NameLength = 2) and (name[0] = '.') and (name[1] = '.')) then begin
                size := 0;
                if (entry^.Flags and VFS_DIRECTORY_SIZE_KNOWN) <> 0 then begin
                    if entry^.Size > High(uint32) then size := High(uint32)
                    else size := uint32(entry^.Size);
                end;
                success := AddDirectoryEntry(arena, listing, name, entry^.NameLength, kind, size);
            end;
            inc(offset, entry^.NameLength);
        end;
    end;
    ArenaFree(arena, buffer);
    CollectDirectory := success;
end;

function ItemInfo(context : Pointer; path : PChar; var kind : TAshDirectoryKind; var size : uint32) : Boolean; forward;

function ListItems(context : Pointer; path : PChar; var arena : TAshArena; var listing : TAshDirectoryListing) : Boolean;
var
    cwd      : PChar;
    absolute : PChar;
    parent   : PChar;
    validity : TIsPathValid;
    handle   : TVFSHandle;
    kind     : TAshDirectoryKind;
    size     : uint32;
    boundary : uint32;

begin
    listing.Path := nil;
    listing.First := nil;
    ListItems := false;
    cwd := GetWorkingDirectory;
    if cwd = nil then exit;
    if (path = nil) or (path^ = #0) then path := '.';
    absolute := nil;
    validity := ChangeDirectoryFrom(path, cwd, absolute);
    if validity = pvDirectory then begin
        listing.Path := CopySpan(arena, absolute, TextLength(absolute));
        if listing.Path <> nil then begin
            if core.vfs.api.Open(0, absolute, VFS_ACCESS_READ, VFS_OPEN_DIRECTORY, vodOpenExisting, handle) = vrSuccess then begin
                ListItems := CollectDirectory(arena, listing, handle);
                core.vfs.api.Close(handle);
            end;
        end;
    end else if validity = pvFile then begin
        absolute := MakeAbsolutePathFrom(path, cwd);
        if absolute <> nil then begin
            if ItemInfo(context, absolute, kind, size) then begin
                boundary := TextLength(absolute);
                while (boundary > 0) and (absolute[boundary - 1] <> '/') do dec(boundary);
                if (boundary > 0) and (absolute[boundary] <> #0) then begin
                    if boundary = 1 then listing.Path := CopySpan(arena, absolute, 1)
                    else begin
                        absolute[boundary - 1] := #0;
                        parent := nil;
                        if ChangeDirectoryFrom(absolute, cwd, parent) = pvDirectory then
                            listing.Path := CopySpan(arena, parent, TextLength(parent));
                        FreePath(parent);
                    end;
                    if listing.Path <> nil then ListItems := AddDirectoryEntry(arena, listing, @absolute[boundary], TextLength(@absolute[boundary]), kind, size);
                end;
            end;
        end;
    end;
    FreePath(absolute);
    FreePath(cwd);
    if not ListItems then FreeAshDirectoryListing(arena, listing);
end;

function IsExecutable(path : PChar) : Boolean;
var
    handle : TVFSHandle;
    magic  : array[0..7] of byte;
    count  : uint32;

begin
    IsExecutable := false;
    if path = nil then exit;
    handle := OpenExisting(path, VFS_ACCESS_READ);
    if handle = 0 then exit;
    count := ReadCount(handle, 0, @magic[0], SizeOf(magic));
    core.vfs.api.Close(handle);
    IsExecutable := ((count >= 4) and (magic[0] = 0) and (magic[1] = $61) and (magic[2] = $73) and (magic[3] = $6D)) or
        ((count = 8) and (magic[0] = $41) and (magic[1] = $53) and (magic[2] = $55) and (magic[3] = $52) and
         (magic[4] = $4F) and (magic[5] = $56) and (magic[6] = $58) and (magic[7] = $01));
end;

function NextSearchDirectory(var cursor : PChar; cwd : PChar) : PChar;
var
    segment : PChar;
    absolute : PChar;

begin
    NextSearchDirectory := nil;
    while cursor <> nil do begin
        segment := cursor;
        while not (cursor^ in [':', #0]) do inc(cursor);
        if cursor^ = #0 then cursor := nil
        else begin
            cursor^ := #0;
            inc(cursor);
        end;
        absolute := nil;
        if (segment^ <> #0) and (ChangeDirectoryFrom(segment, cwd, absolute) = pvDirectory) then exit(absolute);
    end;
end;

function ResolveExecutable(context : Pointer; name : PChar; var arena : TAshArena) : PChar;
var
    path        : PChar;
    directory   : PChar;
    cwd         : PChar;
    cursor      : PChar;
    lower       : PChar;
    index       : uint32;
    length      : uint32;
    environment : TAshText;
    listing     : TAshDirectoryListing;

begin
    ResolveExecutable := nil;
    length := TextLength(name);
    if length = 0 then exit;
    index := 0;
    while (index < length) and (name[index] <> '/') do inc(index);
    if index < length then begin
        cwd := GetWorkingDirectory;
        if cwd = nil then exit;
        index := Ord(ResolvePathFrom(name, cwd));
        FreePath(cwd);
        if index <> Ord(pvFile) then exit;
        if ListItems(context, name, arena, listing) then begin
            if (listing.First <> nil) and (listing.First^.Next = nil) and (listing.First^.Kind in [adFile, adLink, adDevice]) then begin
                path := MakeAbsolutePathFrom(listing.First^.Name, listing.Path);
                if IsExecutable(path) then ResolveExecutable := CopySpan(arena, path, TextLength(path));
                FreePath(path);
            end;
            FreeAshDirectoryListing(arena, listing);
        end;
        exit;
    end;
    if not LoadEnvironment(context, arena, environment) then exit;
    cwd := GetWorkingDirectory;
    lower := CopySpan(arena, name, length);
    if lower <> nil then begin
        index := 0;
        while index < length do begin
            if lower[index] in ['A'..'Z'] then lower[index] := char(Ord(lower[index]) + Ord('a') - Ord('A'));
            inc(index);
        end;
    end;
    if cwd <> nil then begin
        cursor := FindEnvironmentValue(environment, 'PATH');
        directory := NextSearchDirectory(cursor, cwd);
        while directory <> nil do begin
            path := MakeAbsolutePathFrom(name, directory);
            if IsExecutable(path) then ResolveExecutable := CopySpan(arena, path, TextLength(path));
            FreePath(path);
            if (ResolveExecutable = nil) and (lower <> nil) then begin
                path := MakeAbsolutePathFrom(lower, directory);
                if IsExecutable(path) then ResolveExecutable := CopySpan(arena, path, TextLength(path));
                FreePath(path);
            end;
            FreePath(directory);
            if ResolveExecutable <> nil then break;
            directory := NextSearchDirectory(cursor, cwd);
        end;
    end;
    FreePath(cwd);
    ArenaFree(arena, lower);
    ArenaFree(arena, environment.Data);
end;

function ListExecutables(context : Pointer; prefix : PChar; length : uint32; var arena : TAshArena; var listing : TAshDirectoryListing) : Boolean;
var
    environment : TAshText;
    cursor      : PChar;
    cwd         : PChar;
    directory   : PChar;
    entries     : TAshDirectoryListing;
    item        : PAshDirectoryEntry;
    path        : PChar;

begin
    listing.Path := nil;
    listing.First := nil;
    ListExecutables := false;
    if not LoadEnvironment(context, arena, environment) then exit;
    cwd := GetWorkingDirectory;
    if cwd <> nil then begin
        ListExecutables := true;
        cursor := FindEnvironmentValue(environment, 'PATH');
        directory := NextSearchDirectory(cursor, cwd);
        while directory <> nil do begin
            if ListItems(context, directory, arena, entries) then begin
                item := entries.First;
                while item <> nil do begin
                    if (item^.Kind in [adFile, adLink]) and StartsWithName(item^.Name, prefix, length) then begin
                        path := MakeAbsolutePathFrom(item^.Name, directory);
                        if path <> nil then begin
                            ListExecutables := AddDirectoryEntry(arena, listing, item^.Name, TextLength(item^.Name), adFile, item^.Size);
                            if ListExecutables then begin
                                listing.First^.FullPath := CopySpan(arena, path, TextLength(path));
                                ListExecutables := listing.First^.FullPath <> nil;
                            end;
                        end else ListExecutables := false;
                        FreePath(path);
                        if not ListExecutables then break;
                    end;
                    item := item^.Next;
                end;
                FreeAshDirectoryListing(arena, entries);
            end;
            FreePath(directory);
            if not ListExecutables then break;
            directory := NextSearchDirectory(cursor, cwd);
        end;
    end;
    FreePath(cwd);
    ArenaFree(arena, environment.Data);
    if not ListExecutables then FreeAshDirectoryListing(arena, listing);
end;

function ChildControl(var child : TAsuroChild; command : PChar) : Boolean;
var
    length      : uint32;
    transferred : uint32;

begin
    length := TextLength(command);
    ChildControl := (child.Control <> 0) and
        (core.vfs.api.WriteAt(child.Control, 0, command, length, transferred) = vrSuccess) and (transferred = length);
end;

function ChildExited(var child : TAsuroChild; var code : uint32) : Boolean;
var
    transferred : uint32;

begin
    ChildExited := (child.ExitCode <> 0) and
        (core.vfs.api.ReadAt(child.ExitCode, 0, @code, SizeOf(code), transferred) = vrSuccess) and (transferred = SizeOf(code));
end;

procedure FinishChild(var child : TAsuroChild; cancel : Boolean);
var
    revision : uint64;
    code     : uint32;

begin
    if child.PID = 0 then exit;
    if child.Control = 0 then child.Control := OpenEndpoint(child.PID, 'control', VFS_ACCESS_WRITE);
    if cancel and not ChildExited(child, code) then begin
        ChildControl(child, 'kill');
        if (child.ExitCode <> 0) and (core.vfs.api.GetChangeRevision(child.ExitCode, vcsObject, revision) = vrSuccess) then
            if not ChildExited(child, code) then core.vfs.api.AwaitChange(child.ExitCode, vcsObject, revision, 2000);
    end;
    ChildControl(child, 'release');
    if child.Input <> 0 then core.vfs.api.Close(child.Input);
    if child.Output <> 0 then core.vfs.api.Close(child.Output);
    if child.Error <> 0 then core.vfs.api.Close(child.Error);
    if child.ExitCode <> 0 then core.vfs.api.Close(child.ExitCode);
    if child.Control <> 0 then core.vfs.api.Close(child.Control);
    child.PID := 0;
end;

function PrepareChild(path : PChar; var arguments : TAshText; console : Boolean; var child : TAsuroChild) : Boolean;
var
    handle      : TVFSHandle;
    length      : uint32;
    transferred : uint32;
    status      : TVFSResult;

begin
    PrepareChild := false;
    child.PID := 0;
    child.Control := 0;
    child.Input := 0;
    child.Output := 0;
    child.Error := 0;
    child.ExitCode := 0;
    handle := OpenExisting('/dev/process/launch', VFS_ACCESS_READ_WRITE);
    if handle = 0 then exit;
    length := TextLength(path);
    if (core.vfs.api.WriteAt(handle, 0, path, length, transferred) = vrSuccess) and (transferred = length) then
        if (core.vfs.api.ReadAt(handle, 0, @child.PID, SizeOf(child.PID), transferred) <> vrSuccess) or
           (transferred <> SizeOf(child.PID)) then child.PID := 0;
    core.vfs.api.Close(handle);
    if child.PID = 0 then exit;
    child.Control := OpenEndpoint(child.PID, 'control', VFS_ACCESS_WRITE);
    child.ExitCode := OpenEndpoint(child.PID, 'exitcode', VFS_ACCESS_READ);
    child.Input := OpenEndpoint(child.PID, 'stdin', VFS_ACCESS_WRITE);
    child.Output := OpenEndpoint(child.PID, 'stdout', VFS_ACCESS_READ);
    child.Error := OpenEndpoint(child.PID, 'stderr', VFS_ACCESS_READ);
    if (child.Control = 0) or (child.ExitCode = 0) or (child.Input = 0) or (child.Output = 0) or (child.Error = 0) then exit;
    if arguments.Length <> 0 then begin
        handle := OpenEndpoint(child.PID, 'args', VFS_ACCESS_WRITE);
        if handle = 0 then exit;
        status := core.vfs.api.WriteAt(handle, 0, arguments.Data, arguments.Length, transferred);
        core.vfs.api.Close(handle);
        if (status <> vrSuccess) or (transferred <> arguments.Length) then exit;
    end;
    if console then begin
        if not ChildControl(child, 'merge-stderr') then exit;
        core.vfs.api.Close(child.Error);
        child.Error := 0;
    end;
    PrepareChild := ChildControl(child, 'resume');
end;

function WatchHandle(var watch : TVFSChangeWatch; handle : TVFSHandle) : Boolean;
begin
    watch.Handle := handle;
    watch.Scope := vcsObject;
    WatchHandle := core.vfs.api.GetChangeRevision(handle, vcsObject, watch.Revision) = vrSuccess;
end;


function StartExternal(context : Pointer; name : PChar; var arguments : TAshText; mergeError : Boolean; var arena : TAshArena; var child : TAshChild) : TAshExternalResult;
var
    path : PChar;

begin
    child.PID := 0;
    path := ResolveExecutable(context, name, arena);
    if path = nil then exit(aerNotFound);
    StartExternal := aerFailed;
    if PrepareChild(path, arguments, mergeError, child) then StartExternal := aerCompleted
    else FinishChild(child, true);
    ArenaFree(arena, path);
end;

function StartJob(context : Pointer; source : PChar; var arena : TAshArena; var child : TAshChild) : Boolean;
var
    arguments : TAshText;
    length    : uint32;
    index     : uint32;
    prefix    : PChar;
    code      : uint32;

begin
    StartJob := false;
    length := TextLength(source);
    if length > High(uint32) - 10 then exit;
    arguments.Length := length + 10;
    arguments.Data := PChar(ArenaAlloc(arena, arguments.Length));
    if arguments.Data = nil then exit;
    prefix := '-Command';
    for index := 0 to 8 do arguments.Data[index] := prefix[index];
    for index := 0 to length do arguments.Data[9 + index] := source[index];
    StartJob := StartExternal(context, '/bin/app/ash', arguments, false, arena, child) = aerCompleted;
    ArenaFree(arena, arguments.Data);
    if StartJob and not ChildControl(child, 'close-stdin') and not ChildExited(child, code) then begin
        FinishChild(child, true);
        StartJob := false;
    end;
end;

function ReadHandle(context : Pointer; handle : TAshHandle; buffer : Pointer; length : uint32) : uint32;
begin
    ReadHandle := ReadCount(handle, 0, buffer, length);
end;

function WriteHandle(context : Pointer; handle : TAshHandle; buffer : Pointer; length : uint32) : uint32;
begin
    WriteHandle := WriteCount(handle, 0, buffer, length);
end;

function WaitHandles(context : Pointer; var handles : array of TAshHandle; var selected : sint32) : Boolean;
var
    watches : array[0..VFS_MAX_WATCHES - 1] of TVFSChangeWatch;
    count   : uint32;
    index   : uint32;
    status  : TVFSResult;

begin
    WaitHandles := false;
    selected := -1;
    count := Length(handles);
    if count = 0 then exit;
    if count > Length(watches) then count := Length(watches);
    for index := 0 to count - 1 do
        if not WatchHandle(watches[index], handles[index]) then exit;
    status := core.vfs.api.AwaitChanges(@watches[0], count, 10, selected);
    WaitHandles := status in [vrSuccess, vrTimeout];
end;

function ControlChild(context : Pointer; var child : TAshChild; command : PChar) : Boolean;
begin
    ControlChild := ChildControl(child, command);
end;

procedure ReleaseChild(context : Pointer; var child : TAshChild; cancel : Boolean);
begin
    FinishChild(child, cancel);
end;

function OpenRedirect(context : Pointer; path : PChar; mode : TAshFileMode; var stream : TAshFileStream) : Boolean;
var
    access      : TVFSAccess;
    disposition : TVFSOpenDisposition;
    kind        : TAshDirectoryKind;
    status      : TVFSResult;
    revision    : uint64;
    position    : uint64;

begin
    OpenRedirect := false;
    stream.Handle := 0;
    stream.Offset := 0;
    stream.Device := false;
    stream.ZeroOffset := false;
    if (path = nil) or (path^ = #0) then exit;
    access := VFS_ACCESS_READ or VFS_ACCESS_READ_INFO;
    if mode <> afmRead then access := VFS_ACCESS_WRITE or VFS_ACCESS_READ_INFO;
    status := core.vfs.api.Open(0, path, access, VFS_OPEN_DEFAULT, vodOpenExisting, stream.Handle);
    if (status = vrNotFound) and (mode <> afmRead) then begin
        disposition := vodCreateOrOpen;
        if mode = afmReplace then disposition := vodCreateOrReplace;
        status := core.vfs.api.Create(0, path, vokFile, access, VFS_OPEN_DEFAULT, disposition, stream.Handle);
        if status = vrSuccess then begin
            if mode = afmAppend then OpenRedirect := HandleSize(stream.Handle, stream.Offset)
            else OpenRedirect := true;
        end;
    end else if status = vrSuccess then begin
        if HandleKind(stream.Handle, kind) and (kind in [adFile, adDevice]) then begin
            stream.Device := kind = adDevice;
            if stream.Device or (mode = afmRead) then OpenRedirect := true
            else if mode = afmAppend then OpenRedirect := HandleSize(stream.Handle, stream.Offset)
            else begin
                core.vfs.api.Close(stream.Handle);
                stream.Handle := 0;
                OpenRedirect := core.vfs.api.Open(0, path, access, VFS_OPEN_DEFAULT, vodOpenReplace, stream.Handle) = vrSuccess;
            end;
        end;
    end;
    if not OpenRedirect then begin
        if stream.Handle <> 0 then core.vfs.api.Close(stream.Handle);
        stream.Handle := 0;
    end else if (mode = afmRead) and not stream.Device then
        stream.ZeroOffset := (core.vfs.api.Tell(stream.Handle, position) = vrNotSupported) and
            (core.vfs.api.GetChangeRevision(stream.Handle, vcsObject, revision) = vrSuccess);
end;

function ReadRedirect(context : Pointer; var stream : TAshFileStream; buffer : Pointer; length : uint32) : uint32;
begin
    ReadRedirect := ReadCount(stream.Handle, stream.Offset, buffer, length);
    if not stream.ZeroOffset then inc(stream.Offset, ReadRedirect);
end;

function WriteRedirect(context : Pointer; var stream : TAshFileStream; buffer : Pointer; length : uint32) : uint32;
begin
    if not stream.Device and (length > High(uint32) - stream.Offset) then exit(0);
    WriteRedirect := WriteCount(stream.Handle, stream.Offset, buffer, length);
    if not stream.Device then inc(stream.Offset, WriteRedirect);
end;

procedure CloseRedirect(context : Pointer; var stream : TAshFileStream);
begin
    if stream.Handle <> 0 then core.vfs.api.Close(stream.Handle);
    stream.Handle := 0;
end;

function OpenPersistent(context : Pointer; path : PChar; mode : TAshStreamMode; access : TAshStreamAccess; var stream : TAshFileStream) : Boolean;
var
    rights      : TVFSAccess;
    disposition : TVFSOpenDisposition;
    options     : TVFSOpenOptions;
    status      : TVFSResult;
    position    : uint64;
    kind        : TAshDirectoryKind;

begin
    stream.Handle := 0;
    stream.Offset := 0;
    stream.Device := false;
    stream.ZeroOffset := false;
    rights := VFS_ACCESS_READ_INFO or (Ord(access) + 1);
    options := VFS_OPEN_DEFAULT;
    case mode of
        asmOpen: disposition := vodOpenExisting;
        asmCreateNew: disposition := vodCreateNew;
        asmCreate: disposition := vodCreateOrReplace;
        asmOpenOrCreate, asmAppend: disposition := vodCreateOrOpen;
        asmTruncate: disposition := vodOpenReplace;
    end;
    if mode in [asmOpen, asmTruncate] then
        status := core.vfs.api.Open(0, path, rights, options, disposition, stream.Handle)
    else status := core.vfs.api.Create(0, path, vokFile, rights, options, disposition, stream.Handle);
    if status <> vrSuccess then exit(false);
    if not HandleKind(stream.Handle, kind) or not (kind in [adFile, adDevice]) then begin
        core.vfs.api.Close(stream.Handle);
        stream.Handle := 0;
        exit(false);
    end;
    stream.Device := kind = adDevice;
    status := core.vfs.api.Tell(stream.Handle, position);
    if not (status in [vrSuccess, vrNotSupported]) then begin
        core.vfs.api.Close(stream.Handle);
        stream.Handle := 0;
        exit(false);
    end;
    stream.ZeroOffset := status = vrNotSupported;
    if not stream.ZeroOffset then stream.Offset := uint32(position);
    if mode = asmAppend then begin
        if core.vfs.api.Seek(stream.Handle, 0, vsoEnd, position) <> vrSuccess then begin
            core.vfs.api.Close(stream.Handle);
            stream.Handle := 0;
            exit(false);
        end;
        stream.Offset := uint32(position);
    end;
    OpenPersistent := true;
end;

function MapStreamResult(status : TVFSResult) : TAshStreamResult;
begin
    case status of
        vrSuccess: MapStreamResult := asrSuccess;
        vrEndOfData: MapStreamResult := asrEnd;
        vrWouldBlock: MapStreamResult := asrWouldBlock;
        else MapStreamResult := asrFailed;
    end;
end;

function ReadPersistent(context : Pointer; var stream : TAshFileStream; buffer : Pointer; length : uint32; var transferred : uint32) : TAshStreamResult;
var
    status   : TVFSResult;
    size     : uint32;
    position : uint64;

begin
    if stream.ZeroOffset then status := core.vfs.api.ReadAt(stream.Handle, 0, buffer, length, transferred)
    else status := core.vfs.api.Read(stream.Handle, buffer, length, transferred);
    if (status = vrTransferUnknown) and not stream.ZeroOffset and
       (core.vfs.api.Tell(stream.Handle, position) = vrSuccess) and HandleSize(stream.Handle, size) and (position >= size) then
        status := vrEndOfData;
    ReadPersistent := MapStreamResult(status);
end;

function WritePersistent(context : Pointer; var stream : TAshFileStream; buffer : Pointer; length : uint32; var transferred : uint32) : TAshStreamResult;
var
    status : TVFSResult;

begin
    if stream.ZeroOffset then status := core.vfs.api.WriteAt(stream.Handle, 0, buffer, length, transferred)
    else status := core.vfs.api.Write(stream.Handle, buffer, length, transferred);
    WritePersistent := MapStreamResult(status);
end;

function SeekPersistent(context : Pointer; var stream : TAshFileStream; offset : sint64; origin : TAshSeekOrigin; var position : uint64) : Boolean;
begin
    SeekPersistent := core.vfs.api.Seek(stream.Handle, offset, TVFSSeekOrigin(Ord(origin)), position) = vrSuccess;
end;

function SizePersistent(context : Pointer; handle : TAshHandle; var size : uint64) : Boolean;
var
    length : uint32;

begin
    SizePersistent := (core.vfs.api.GetInfo(handle, 'Size', @size, SizeOf(size), length) = vrSuccess) and (length = SizeOf(size));
end;

function FlushPersistent(context : Pointer; handle : TAshHandle) : Boolean;
begin
    FlushPersistent := core.vfs.api.Flush(handle) = vrSuccess;
end;

function OpenWatch(context : Pointer; path : PChar; var stream : TAshFileStream) : Boolean;
begin
    stream.Handle := 0;
    stream.Offset := 0;
    stream.Device := false;
    stream.ZeroOffset := false;
    OpenWatch := core.vfs.api.Open(0, path, VFS_ACCESS_READ_INFO, VFS_OPEN_DEFAULT, vodOpenExisting, stream.Handle) = vrSuccess;
end;

function WatchRevision(context : Pointer; handle : TAshHandle; scope : TAshWatchScope; var revision : uint64) : Boolean;
begin
    WatchRevision := core.vfs.api.GetChangeRevision(handle, TVFSChangeScope(Ord(scope)), revision) = vrSuccess;
end;

function AwaitRevision(context : Pointer; handle : TAshHandle; scope : TAshWatchScope; var revision : uint64; timeoutMilliseconds : uint64) : TAshWatchResult;
begin
    case core.vfs.api.AwaitChange(handle, TVFSChangeScope(Ord(scope)), revision, timeoutMilliseconds) of
        vrSuccess: AwaitRevision := awrChanged;
        vrTimeout: AwaitRevision := awrTimeout;
        vrCancelled: AwaitRevision := awrCancelled;
        else AwaitRevision := awrFailed;
    end;
end;

function ItemInfo(context : Pointer; path : PChar; var kind : TAshDirectoryKind; var size : uint32) : Boolean;
var
    handle : TVFSHandle;
    cwd    : PChar;
    status : TVFSResult;

begin
    ItemInfo := false;
    size := 0;
    if (path = nil) or (path^ = #0) then exit;
    status := core.vfs.api.Open(0, path, VFS_ACCESS_READ_INFO, VFS_OPEN_NO_FOLLOW, vodOpenExisting, handle);
    if status <> vrSuccess then begin
        { Legacy providers can expose a zero size for an absent file. Until
          their open contracts report absence unambiguously, verify the path. }
        cwd := driver.storage.vfs.GetWorkingDirectory;
        if cwd = nil then exit;
        if driver.storage.vfs.ResolvePathFrom(path, cwd) = pvInvalid then begin
            driver.storage.vfs.FreePath(cwd);
            exit;
        end;
        driver.storage.vfs.FreePath(cwd);
        status := core.vfs.api.Open(0, path, VFS_ACCESS_READ_INFO, VFS_OPEN_DEFAULT, vodOpenExisting, handle);
        if status <> vrSuccess then exit;
    end;
    ItemInfo := HandleKind(handle, kind);
    if ItemInfo and (kind in [adFile, adDevice]) then HandleSize(handle, size);
    core.vfs.api.Close(handle);
end;

function CreateItem(context : Pointer; path : PChar; kind : TAshDirectoryKind) : Boolean;
var
    handle : TVFSHandle;
    status : TVFSResult;

begin
    if kind = adDirectory then begin
        status := core.vfs.api.Create(0, path, vokDirectory, VFS_ACCESS_READ or VFS_ACCESS_READ_INFO, VFS_OPEN_DIRECTORY, vodCreateNew, handle);
        if status = vrNotSupported then exit(driver.storage.vfs.CreateDirectory(path, nil) = eNone);
    end else if kind = adFile then
        status := core.vfs.api.Create(0, path, vokFile, VFS_ACCESS_WRITE or VFS_ACCESS_READ_INFO, VFS_OPEN_DEFAULT, vodCreateOrOpen, handle)
    else exit(false);
    CreateItem := status = vrSuccess;
    if handle <> 0 then core.vfs.api.Close(handle);
end;

function ClearItem(context : Pointer; path : PChar; allowCreate : Boolean) : Boolean;
var
    handle : TVFSHandle;
    status : TVFSResult;

begin
    status := core.vfs.api.Open(0, path, VFS_ACCESS_WRITE, VFS_OPEN_DEFAULT, vodOpenExisting, handle);
    if (status = vrNotFound) and allowCreate then
        status := core.vfs.api.Create(0, path, vokFile, VFS_ACCESS_WRITE, VFS_OPEN_DEFAULT, vodCreateOrOpen, handle);
    if status <> vrSuccess then exit(false);
    ClearItem := core.vfs.api.Clear(handle) = vrSuccess;
    core.vfs.api.Close(handle);
end;

function DeleteItem(context : Pointer; path : PChar; kind : TAshDirectoryKind) : Boolean;
var
    handle : TVFSHandle;
    status : TVFSResult;

begin
    if not (kind in [adDirectory, adFile, adLink]) then exit(false);
    if kind = adLink then status := core.vfs.api.Open(0, path, VFS_ACCESS_DELETE, VFS_OPEN_NO_FOLLOW, vodOpenExisting, handle)
    else status := core.vfs.api.Open(0, path, VFS_ACCESS_DELETE, VFS_OPEN_DEFAULT, vodOpenExisting, handle);
    if status = vrSuccess then begin
        status := core.vfs.api.Delete(handle);
        core.vfs.api.Close(handle);
    end;
    if status = vrNotSupported then begin
        if kind = adDirectory then exit(driver.storage.vfs.DeleteDirectory(path, nil) = eNone);
        if kind = adFile then exit(driver.storage.vfs.DeleteFile(path, nil) = eNone);
    end;
    DeleteItem := status = vrSuccess;
end;

function RenameItem(context : Pointer; path, newName : PChar) : Boolean;
var
    handle   : TVFSHandle;
    base     : TVFSHandle;
    absolute : PChar;
    boundary : uint32;
    status   : TVFSResult;

begin
    RenameItem := false;
    absolute := driver.storage.vfs.MakeAbsolutePath(path);
    if absolute = nil then exit;
    boundary := TextLength(absolute);
    while (boundary > 0) and (absolute[boundary - 1] <> '/') do dec(boundary);
    if boundary = 0 then begin
        driver.storage.vfs.FreePath(absolute);
        exit;
    end;
    if boundary = 1 then absolute[1] := #0
    else absolute[boundary - 1] := #0;
    status := core.vfs.api.Open(0, absolute, VFS_ACCESS_READ_INFO, VFS_OPEN_DIRECTORY, vodOpenExisting, base);
    driver.storage.vfs.FreePath(absolute);
    if status <> vrSuccess then exit;
    status := core.vfs.api.Open(0, path, VFS_ACCESS_RENAME, VFS_OPEN_DEFAULT, vodOpenExisting, handle);
    if status = vrSuccess then begin
        status := core.vfs.api.Rename(handle, base, newName, VFS_RENAME_DEFAULT);
        core.vfs.api.Close(handle);
    end;
    core.vfs.api.Close(base);
    if status = vrNotSupported then exit(driver.storage.vfs.RenameFile(path, newName, nil) = eNone);
    RenameItem := status = vrSuccess;
end;

procedure CloseAsuroHost(var state : TAsuroHostState);
begin
    if state.Input <> 0 then core.vfs.api.Close(state.Input);
    if state.Output <> 0 then core.vfs.api.Close(state.Output);
    if state.Error <> 0 then core.vfs.api.Close(state.Error);
    if state.Arguments <> 0 then core.vfs.api.Close(state.Arguments);
    if state.Environment <> 0 then core.vfs.api.Close(state.Environment);
    state.Input := 0;
    state.Output := 0;
    state.Error := 0;
    state.Arguments := 0;
    state.Environment := 0;
end;

function InitAsuroHost(pid : uint32; var state : TAsuroHostState; var host : TAshHost) : Boolean;
begin
    state.Input := OpenEndpoint(pid, 'stdin', VFS_ACCESS_READ);
    state.Output := OpenEndpoint(pid, 'stdout', VFS_ACCESS_WRITE);
    state.Error := OpenEndpoint(pid, 'stderr', VFS_ACCESS_WRITE);
    state.Arguments := OpenEndpoint(pid, 'args', VFS_ACCESS_READ);
    state.Environment := OpenEndpoint(pid, 'env', VFS_ACCESS_READ_WRITE);
    if (state.Input = 0) or (state.Output = 0) or (state.Error = 0) or (state.Arguments = 0) or (state.Environment = 0) then begin
        CloseAsuroHost(state);
        exit(false);
    end;
    host.Context := @state;
    host.ReadInput := @ReadInput;
    host.WriteOutput := @WriteOutput;
    host.WriteError := @WriteError;
    host.LoadText := @LoadText;
    host.LoadArguments := @LoadArguments;
    host.GetLocation := @GetLocation;
    host.SetLocation := @SetLocation;
    host.ListItems := @ListItems;
    host.LoadEnvironment := @LoadEnvironment;
    host.StoreEnvironment := @StoreEnvironment;
    host.ListExecutables := @ListExecutables;
    host.ExecuteExternal := nil;
    host.ConsoleInput := state.Input;
    host.StartExternal := @StartExternal;
    host.StartJob := @StartJob;
    host.ReadHandle := @ReadHandle;
    host.WriteHandle := @WriteHandle;
    host.WaitHandles := @WaitHandles;
    host.ControlChild := @ControlChild;
    host.ReleaseChild := @ReleaseChild;
    host.OpenStream := @OpenRedirect;
    host.ReadStream := @ReadRedirect;
    host.WriteStream := @WriteRedirect;
    host.CloseStream := @CloseRedirect;
    host.OpenWatch := @OpenWatch;
    host.WatchRevision := @WatchRevision;
    host.AwaitRevision := @AwaitRevision;
    host.ItemInfo := @ItemInfo;
    host.CreateItem := @CreateItem;
    host.ClearItem := @ClearItem;
    host.DeleteItem := @DeleteItem;
    host.RenameItem := @RenameItem;
    host.ReadClock := nil;
    host.MonotonicTime := nil;
    host.Sleep := nil;
    host.OpenPersistent := @OpenPersistent;
    host.ReadPersistent := @ReadPersistent;
    host.WritePersistent := @WritePersistent;
    host.SeekPersistent := @SeekPersistent;
    host.SizePersistent := @SizePersistent;
    host.FlushPersistent := @FlushPersistent;
    InitAsuroHost := true;
end;

end.
