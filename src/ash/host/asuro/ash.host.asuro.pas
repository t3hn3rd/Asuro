unit ash.host.asuro;

interface

uses
    ash.host,
    driver.storage.vfs;

type
    PAsuroHostState = ^TAsuroHostState;
    TAsuroHostState = record
        Input     : TFileHandle;
        Output    : TFileHandle;
        Error     : TFileHandle;
        Arguments : TFileHandle;
        Environment : TFileHandle;
    end;

function InitAsuroHost(pid : uint32; var state : TAsuroHostState; var host : TAshHost) : Boolean;
procedure CloseAsuroHost(var state : TAsuroHostState);

implementation

uses
    ash.memory,
    ash.strings,
    ash.environment,
    core.ds.hashmap,
    driver.storage.types;

type
    TAsuroChild = TAshChild;

function OpenEndpoint(pid : uint32; name : PChar; mode : TOpenMode) : TFileHandle;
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
    OpenEndpoint := OpenFile(@path[0], mode, nil);
end;

function ReadInput(context : Pointer; buffer : Pointer; length : uint32) : uint32;
var
    handle   : TFileHandle;
    revision : uint64;
    before   : uint64;
    count    : uint32;

begin
    ReadInput := 0;
    if length = 0 then exit;
    handle := PAsuroHostState(context)^.Input;
    repeat
        if GetChangeRevision(handle, csObject, revision) <> eNone then exit;
        count := ReadFile(handle, 0, PUInt8(buffer), length);
        if count <> 0 then exit(count);
        before := revision;
        if AwaitChange(handle, csObject, revision, 0) <> eNone then exit;
        { An unchanged ready revision with no input remaining indicates EOF. }
        if revision = before then exit(ReadFile(handle, 0, PUInt8(buffer), length));
    until false;
end;

function WriteStream(handle : TFileHandle; buffer : Pointer; length : uint32) : uint32;
var
    revision : uint64;
    before   : uint64;
    count    : uint32;
    total    : uint32;

begin
    total := 0;
    while total < length do begin
        if GetChangeRevision(handle, csObject, revision) <> eNone then break;
        count := WriteFile(handle, 0, PUInt8(PtrUInt(buffer) + total), length - total);
        inc(total, count);
        if total = length then break;
        before := revision;
        if AwaitChange(handle, csObject, revision, 0) <> eNone then break;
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
    handle : TFileHandle;
    length : uint32;
    offset : uint32;
    count  : uint32;

begin
    LoadText := false;
    text.Data := nil;
    text.Length := 0;
    handle := OpenFile(path, omRead, nil);
    if handle = 0 then exit;
    length := FileSizeFromHandle(handle);
    if length <> High(uint32) then text.Data := PChar(ArenaAlloc(arena, length + 1));
    if text.Data <> nil then begin
        offset := 0;
        while offset < length do begin
            count := ReadFile(handle, offset, PUInt8(PtrUInt(text.Data) + offset), length - offset);
            if count = 0 then break;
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
    CloseFile(handle);
end;

function LoadEndpoint(handle : TFileHandle; var arena : TAshArena; var text : TAshText) : Boolean;
var
    capacity : uint32;
    count    : uint32;
    index    : uint32;
    value    : PChar;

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
        count := ReadFile(handle, text.Length, PUInt8(PtrUInt(text.Data) + text.Length), capacity - text.Length - 1);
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
    if text.Length = 0 then StoreEnvironment := WriteFile(PAsuroHostState(context)^.Environment, 0, PUInt8(@zero), 1) = 1
    else StoreEnvironment := WriteFile(PAsuroHostState(context)^.Environment, 0, PUInt8(text.Data), text.Length) = text.Length;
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

function AddDirectoryEntry(var arena : TAshArena; var listing : TAshDirectoryListing; name : PChar; kind : TAshDirectoryKind; size : uint32) : Boolean;
var
    item : PAshDirectoryEntry;

begin
    AddDirectoryEntry := false;
    item := PAshDirectoryEntry(ArenaAlloc(arena, SizeOf(TAshDirectoryEntry)));
    if item = nil then exit;
    item^.Name := CopySpan(arena, name, TextLength(name));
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

function CollectDirectory(var arena : TAshArena; var listing : TAshDirectoryListing; map : PHashMap) : Boolean;
var
    index : uint32;
    item  : PHashItem;
    obj   : PVFSObject;
    kind  : TAshDirectoryKind;

begin
    CollectDirectory := false;
    if map = nil then exit;
    index := 0;
    while index < map^.Size do begin
        item := map^.Table[index];
        while item <> nil do begin
            obj := PVFSObject(item^.Data);
            if (obj <> nil) and (item^.Key <> nil) and not SameName(item^.Key, '.') and not SameName(item^.Key, '..') then begin
                case obj^.ObjectType of
                    otVDIRECTORY, otDRIVE, otMOUNT, otDIRECTORY: kind := adDirectory;
                    otSYMLINK: kind := adLink;
                    otDEVICE: kind := adDevice;
                    else kind := adFile;
                end;
                if not AddDirectoryEntry(arena, listing, item^.Key, kind, obj^.FileSize) then exit;
            end;
            item := item^.Next;
        end;
        inc(index);
    end;
    CollectDirectory := true;
end;

function ListItems(context : Pointer; path : PChar; var arena : TAshArena; var listing : TAshDirectoryListing) : Boolean;
var
    cwd      : PChar;
    absolute : PChar;
    parent   : PChar;
    validity : TIsPathValid;
    map      : PHashMap;
    size     : uint32;
    boundary : uint32;
    error    : TError;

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
            map := GetDirectoryListingFrom(absolute, cwd);
            ListItems := CollectDirectory(arena, listing, map);
            FreeDirectoryListing(map);
        end;
    end else if validity = pvFile then begin
        absolute := MakeAbsolutePathFrom(path, cwd);
        if absolute <> nil then begin
            size := FileSize(absolute, @error);
            if error = eNone then begin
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
                    if listing.Path <> nil then ListItems := AddDirectoryEntry(arena, listing, @absolute[boundary], adFile, size);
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
    handle : TFileHandle;
    magic  : array[0..7] of byte;
    count  : uint32;

begin
    IsExecutable := false;
    if path = nil then exit;
    handle := OpenFile(path, omRead, nil);
    if handle = 0 then exit;
    count := ReadFile(handle, 0, @magic[0], SizeOf(magic));
    CloseFile(handle);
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
            if (listing.First <> nil) and (listing.First^.Next = nil) and (listing.First^.Kind = adFile) then begin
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
                    if (item^.Kind = adFile) and StartsWithName(item^.Name, prefix, length) then begin
                        path := MakeAbsolutePathFrom(item^.Name, directory);
                        if IsExecutable(path) then begin
                            ListExecutables := AddDirectoryEntry(arena, listing, item^.Name, adFile, item^.Size);
                            if ListExecutables then begin
                                listing.First^.FullPath := CopySpan(arena, path, TextLength(path));
                                ListExecutables := listing.First^.FullPath <> nil;
                            end;
                        end;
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
    length : uint32;

begin
    length := TextLength(command);
    ChildControl := (child.Control <> 0) and (WriteFile(child.Control, 0, PUInt8(command), length) = length);
end;

function ChildExited(var child : TAsuroChild; var code : uint32) : Boolean;
begin
    ChildExited := (child.ExitCode <> 0) and (ReadFile(child.ExitCode, 0, PUInt8(@code), SizeOf(code)) = SizeOf(code));
end;

procedure FinishChild(var child : TAsuroChild; cancel : Boolean);
var
    revision : uint64;
    code     : uint32;

begin
    if child.PID = 0 then exit;
    if child.Control = 0 then child.Control := OpenEndpoint(child.PID, 'control', omWrite);
    if cancel and not ChildExited(child, code) then begin
        ChildControl(child, 'kill');
        if (child.ExitCode <> 0) and (GetChangeRevision(child.ExitCode, csObject, revision) = eNone) then
            if not ChildExited(child, code) then AwaitChange(child.ExitCode, csObject, revision, ChangeDeadlineAfter(2000));
    end;
    ChildControl(child, 'release');
    if child.Input <> 0 then CloseFile(child.Input);
    if child.Output <> 0 then CloseFile(child.Output);
    if child.Error <> 0 then CloseFile(child.Error);
    if child.ExitCode <> 0 then CloseFile(child.ExitCode);
    if child.Control <> 0 then CloseFile(child.Control);
    child.PID := 0;
end;

function PrepareChild(path : PChar; var arguments : TAshText; console : Boolean; var child : TAsuroChild) : Boolean;
var
    handle : TFileHandle;
    length : uint32;

begin
    PrepareChild := false;
    child.PID := 0;
    child.Control := 0;
    child.Input := 0;
    child.Output := 0;
    child.Error := 0;
    child.ExitCode := 0;
    handle := OpenFile('/dev/process/launch', omReadWrite, nil);
    if handle = 0 then exit;
    length := TextLength(path);
    if WriteFile(handle, 0, PUInt8(path), length) = length then
        if ReadFile(handle, 0, PUInt8(@child.PID), SizeOf(child.PID)) <> SizeOf(child.PID) then child.PID := 0;
    CloseFile(handle);
    if child.PID = 0 then exit;
    child.Control := OpenEndpoint(child.PID, 'control', omWrite);
    child.ExitCode := OpenEndpoint(child.PID, 'exitcode', omRead);
    child.Input := OpenEndpoint(child.PID, 'stdin', omWrite);
    child.Output := OpenEndpoint(child.PID, 'stdout', omRead);
    child.Error := OpenEndpoint(child.PID, 'stderr', omRead);
    if (child.Control = 0) or (child.ExitCode = 0) or (child.Input = 0) or (child.Output = 0) or (child.Error = 0) then exit;
    if arguments.Length <> 0 then begin
        handle := OpenEndpoint(child.PID, 'args', omWrite);
        if handle = 0 then exit;
        length := WriteFile(handle, 0, PUInt8(arguments.Data), arguments.Length);
        CloseFile(handle);
        if length <> arguments.Length then exit;
    end;
    if console then begin
        if not ChildControl(child, 'merge-stderr') then exit;
        CloseFile(child.Error);
        child.Error := 0;
    end;
    PrepareChild := ChildControl(child, 'resume');
end;

function WatchHandle(var watch : TChangeWatch; handle : TFileHandle) : Boolean;
begin
    watch.Handle := handle;
    watch.Scope := csObject;
    WatchHandle := GetChangeRevision(handle, csObject, watch.Revision) = eNone;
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
    ReadHandle := ReadFile(handle, 0, PUInt8(buffer), length);
end;

function WriteHandle(context : Pointer; handle : TAshHandle; buffer : Pointer; length : uint32) : uint32;
begin
    WriteHandle := WriteFile(handle, 0, PUInt8(buffer), length);
end;

function WaitHandles(context : Pointer; var handles : array of TAshHandle; var selected : sint32) : Boolean;
var
    watches : array[0..15] of TChangeWatch;
    count   : uint32;
    index   : uint32;
    status  : TError;

begin
    WaitHandles := false;
    selected := -1;
    count := Length(handles);
    if count = 0 then exit;
    if count > Length(watches) then count := Length(watches);
    for index := 0 to count - 1 do
        if not WatchHandle(watches[index], handles[index]) then exit;
    status := AwaitChanges(Slice(watches, count), ChangeDeadlineAfter(10), selected);
    WaitHandles := status in [eNone, eIOTimeout];
end;

function ControlChild(context : Pointer; var child : TAshChild; command : PChar) : Boolean;
begin
    ControlChild := ChildControl(child, command);
end;

procedure ReleaseChild(context : Pointer; var child : TAshChild; cancel : Boolean);
begin
    FinishChild(child, cancel);
end;

function IsDevicePath(path : PChar) : Boolean;
var
    absolute : PChar;
    parent   : PChar;
    boundary : uint32;
    map      : PHashMap;
    entry    : PVFSObject;

begin
    IsDevicePath := false;
    absolute := MakeAbsolutePath(path);
    if absolute = nil then exit;
    boundary := TextLength(absolute);
    while (boundary > 0) and (absolute[boundary - 1] <> '/') do dec(boundary);
    if boundary > 0 then begin
        parent := '/';
        if boundary > 1 then begin
            absolute[boundary - 1] := #0;
            parent := absolute;
        end;
        map := GetDirectoryListingFrom(parent, '/');
        if map <> nil then begin
            entry := PVFSObject(core.ds.hashmap.get(map, @absolute[boundary]));
            if entry <> nil then IsDevicePath := entry^.ObjectType = otDEVICE;
            FreeDirectoryListing(map);
        end;
    end;
    FreePath(absolute);
end;

function OpenRedirect(context : Pointer; path : PChar; mode : TAshFileMode; var stream : TAshFileStream) : Boolean;
var
    size : uint32;

begin
    OpenRedirect := false;
    stream.Handle := 0;
    stream.Offset := 0;
    stream.Device := false;
    if (path = nil) or (path^ = #0) then exit;
    if mode = afmRead then stream.Handle := OpenFile(path, omRead, nil)
    else begin
        stream.Device := IsDevicePath(path);
        stream.Handle := OpenFile(path, omWrite, nil);
        if stream.Handle = 0 then stream.Handle := OpenFile(path, omCreate, nil);
        if stream.Handle = 0 then exit;
        size := FileSizeFromHandle(stream.Handle);
        if not stream.Device then begin
            if mode = afmAppend then stream.Offset := size
            else if size <> 0 then begin
                CloseFile(stream.Handle);
                stream.Handle := 0;
                { The existing VFS supports creation and deletion but has no truncate operation. }
                if DeleteFile(path, nil) <> eNone then exit;
                stream.Handle := OpenFile(path, omCreate, nil);
            end;
        end;
    end;
    OpenRedirect := stream.Handle <> 0;
end;

function ReadRedirect(context : Pointer; var stream : TAshFileStream; buffer : Pointer; length : uint32) : uint32;
begin
    ReadRedirect := ReadFile(stream.Handle, stream.Offset, PUInt8(buffer), length);
    inc(stream.Offset, ReadRedirect);
end;

function WriteRedirect(context : Pointer; var stream : TAshFileStream; buffer : Pointer; length : uint32) : uint32;
begin
    if not stream.Device and (length > High(uint32) - stream.Offset) then exit(0);
    WriteRedirect := WriteFile(stream.Handle, stream.Offset, PUInt8(buffer), length);
    if not stream.Device then inc(stream.Offset, WriteRedirect);
end;

procedure CloseRedirect(context : Pointer; var stream : TAshFileStream);
begin
    if stream.Handle <> 0 then CloseFile(stream.Handle);
    stream.Handle := 0;
end;

function ItemInfo(context : Pointer; path : PChar; var kind : TAshDirectoryKind; var size : uint32) : Boolean;
var
    absolute : PChar;
    parent   : PChar;
    boundary : uint32;
    map      : PHashMap;
    entry    : PVFSObject;

begin
    ItemInfo := false;
    size := 0;
    if (path = nil) or (path^ = #0) then exit;
    if SameName(path, '/') then begin
        kind := adDirectory;
        exit(true);
    end;
    absolute := MakeAbsolutePath(path);
    if absolute = nil then exit;
    boundary := TextLength(absolute);
    while (boundary > 0) and (absolute[boundary - 1] <> '/') do dec(boundary);
    if boundary > 0 then begin
        parent := '/';
        if boundary > 1 then begin
            absolute[boundary - 1] := #0;
            parent := absolute;
        end;
        map := GetDirectoryListingFrom(parent, '/');
        if map <> nil then begin
            entry := PVFSObject(core.ds.hashmap.get(map, @absolute[boundary]));
            if entry <> nil then begin
                case entry^.ObjectType of
                    otVDIRECTORY, otDRIVE, otMOUNT, otDIRECTORY: kind := adDirectory;
                    otSYMLINK: kind := adLink;
                    otDEVICE: kind := adDevice;
                    else kind := adFile;
                end;
                size := entry^.FileSize;
                ItemInfo := true;
            end;
            FreeDirectoryListing(map);
        end;
    end;
    FreePath(absolute);
end;

function CreateItem(context : Pointer; path : PChar; kind : TAshDirectoryKind) : Boolean;
var
    handle : TFileHandle;

begin
    if kind = adDirectory then exit(CreateDirectory(path, nil) = eNone);
    if kind <> adFile then exit(false);
    handle := OpenFile(path, omCreate, nil);
    CreateItem := handle <> 0;
    if handle <> 0 then CloseFile(handle);
end;

function DeleteItem(context : Pointer; path : PChar; kind : TAshDirectoryKind) : Boolean;
begin
    if kind = adDirectory then exit(DeleteDirectory(path, nil) = eNone);
    if kind = adFile then exit(DeleteFile(path, nil) = eNone);
    DeleteItem := false;
end;

function RenameItem(context : Pointer; path, newName : PChar) : Boolean;
begin
    RenameItem := RenameFile(path, newName, nil) = eNone;
end;

procedure CloseAsuroHost(var state : TAsuroHostState);
begin
    if state.Input <> 0 then CloseFile(state.Input);
    if state.Output <> 0 then CloseFile(state.Output);
    if state.Error <> 0 then CloseFile(state.Error);
    if state.Arguments <> 0 then CloseFile(state.Arguments);
    if state.Environment <> 0 then CloseFile(state.Environment);
    state.Input := 0;
    state.Output := 0;
    state.Error := 0;
    state.Arguments := 0;
    state.Environment := 0;
end;

function InitAsuroHost(pid : uint32; var state : TAsuroHostState; var host : TAshHost) : Boolean;
begin
    state.Input := OpenEndpoint(pid, 'stdin', omRead);
    state.Output := OpenEndpoint(pid, 'stdout', omWrite);
    state.Error := OpenEndpoint(pid, 'stderr', omWrite);
    state.Arguments := OpenEndpoint(pid, 'args', omRead);
    state.Environment := OpenEndpoint(pid, 'env', omReadWrite);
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
    host.ItemInfo := @ItemInfo;
    host.CreateItem := @CreateItem;
    host.DeleteItem := @DeleteItem;
    host.RenameItem := @RenameItem;
    host.ReadClock := nil;
    host.MonotonicTime := nil;
    host.Sleep := nil;
    InitAsuroHost := true;
end;

end.
