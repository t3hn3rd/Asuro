unit driver.storage.fs.registry;

interface

uses
    driver.storage.types;

type
    PRegistryFileChange = ^TRegistryFileChange;
    TRegistryFileChange = record
        Next : PRegistryFileChange;
        Path : PChar;
        Bytes : PUInt8;
        Length : uint32;
    end;

const
    REGISTRY_UINT32 = 1;
    REGISTRY_UINT8 = 2;
    REGISTRY_UINT16 = 3;
    REGISTRY_UINT64 = 4;
    REGISTRY_INT8 = 5;
    REGISTRY_INT16 = 6;
    REGISTRY_INT32 = 7;
    REGISTRY_INT64 = 8;
    REGISTRY_FLOAT32 = 9;
    REGISTRY_FLOAT64 = 10;
    REGISTRY_TEXT = 11;
    REGISTRY_BOOLEAN = 12;
    REGISTRY_BYTES = 13;

    REGISTRY_CONTROL = '/dev/service/regd/control';
    REGISTRY_FRAME_SIZE = 1024;
    REGISTRY_PROTOCOL = 1;
    REGISTRY_READY = 0;
    REGISTRY_MKDIR = 1;
    REGISTRY_READ = 2;
    REGISTRY_LOOKUP = 3;
    REGISTRY_LIST = 4;
    REGISTRY_WRITE = 5;
    REGISTRY_BATCH = 6;
    REGISTRY_SNAPSHOT = 7;
    REGISTRY_READ_BATCH = 8;
    REGISTRY_SNAPSHOT_CAPACITY = 64 * 1024;
    REGISTRY_HEADER_SIZE = 12;
    REGISTRY_READ_PATH_OFFSET = 24;
    REGISTRY_REPLY_CAPACITY = REGISTRY_FRAME_SIZE - REGISTRY_HEADER_SIZE;

function ApplyFileChanges(changes : PRegistryFileChange) : Boolean;
function ReadRegistrySnapshot(path : PChar; buffer : PUInt8; capacity : uint32;
                              var received : uint32) : TError;
function ReadRegistryBatch(paths : PUInt8; pathsLength : uint32; buffer : PUInt8;
                           capacity : uint32; var received : uint32) : TError;
function TypeSuffix(valueType : uint8) : PChar;
function WaitRegistryDiscovery(endpoint : PChar; deadline : uint64) : Boolean;
procedure UnitTest;

implementation

uses
    driver.storage.vfs.types,
    boot.mgr,
    core.ds.lists,
    core.strings,
    core.util,
    driver.storage.vfs,
    io.syslog,
    memory.heap,
    proc.mgr,
    proc.types,
    test.harness;

type
    POpenKey = ^TOpenKey;
    TOpenKey = record
        Path : PChar;
        Kind : uint8;
        Pending : Boolean;
    end;

var
    registryVolume : TStorage_Volume;
    filesystem, controlFS : TFilesystem;
    controlVolume : TStorage_Volume;
    controlOpen, controlReady, unmountPending : Boolean;
    controlOwner : PProcessContext;
    controlRevision : uint64;
    cachedKey : PChar;
    cachedKeyKind : uint8;
    cachedKeySize : uint32;
    cachedKeyRevision : uint64;
    requestID, requestOwner, requestLength : uint32;
    requestPending, requestDone, requestMutates : Boolean;
    requestStatus : TError;
    replyLength : uint32;
    replyBuffer : PUInt8;
    replyCapacity : uint32;
    requestPayload : PUInt8;
    requestPayloadLength : uint32;
    requestFrame : array[0..REGISTRY_FRAME_SIZE - 1] of Char;

function Mount : Boolean; forward;

function LockControl : uint32;
var
    flags : uint32;
begin
    asm
        pushfd
        cli
        pop flags
    end;
    LockControl := flags;
end;

procedure UnlockControl(flags : uint32);
begin
    asm
        push flags
        popfd
    end;
end;

function RequestProcess : PProcessContext;
var
    index, count : uint32;
    process : PProcessContext;
begin
    RequestProcess := nil;
    if requestOwner = 0 then exit;
    count := processCount;
    if count = 0 then exit;
    for index := 0 to count - 1 do begin
        process := getProcessByIndex(index);
        if (process <> nil) and (process^.ProcessID = requestOwner) and
           not (process^.State in [psFinished, psError]) then exit(process);
    end;
end;

procedure CompleteRequest(status : TError);
var
    process : PProcessContext;
begin
    requestPending := false;
    requestDone := true;
    requestStatus := status;
    process := RequestProcess;
    if (process <> nil) and (process^.State = psAwaiting) then process^.State := psReady;
end;

function ExchangeRegistry(operation : uint32; path : PChar; kind : uint8;
                         offset, capacity : uint32; output : PUInt8;
                         var received : uint32; payload : PUInt8;
                         payloadLength : uint32) : TError;
var
    flags, length, pathOffset : uint32;
    process : PProcessContext;
begin
    received := 0;
    pathOffset := REGISTRY_HEADER_SIZE;
    if operation <> REGISTRY_MKDIR then pathOffset := REGISTRY_READ_PATH_OFFSET;
    length := stringSize(path);
    if length >= REGISTRY_FRAME_SIZE - pathOffset then exit(eFilenameTooLong);
    process := CurrentProcess;
    if (process = nil) or (process^.ProcessID = 0) then exit(eNotSupported);
    flags := LockControl;
    while controlReady and (controlOwner^.PendingMsg <> smKill) and
          (RequestProcess <> nil) and ((flags and $200) <> 0) and
          not stringEquals(@process^.Name[0], 'regd') do begin
        if process^.PendingMsg in [smKill, smTerminate] then begin
            UnlockControl(flags);
            exit(eIOCancelled);
        end;
        UnlockControl(flags);
        proc_yield;
        flags := LockControl;
    end;
    if not controlReady or (controlOwner^.PendingMsg = smKill) then
        ExchangeRegistry := eDeviceNotReady
    else if ((flags and $200) = 0) or stringEquals(@process^.Name[0], 'regd') then
        ExchangeRegistry := eNotSupported
    else if RequestProcess <> nil then ExchangeRegistry := eQueueFull
    else begin
        inc(requestID);
        if requestID = 0 then inc(requestID);
        requestOwner := process^.ProcessID;
        requestLength := pathOffset + length + 1;
        PUInt32(@requestFrame[0])^ := REGISTRY_PROTOCOL;
        PUInt32(@requestFrame[4])^ := requestID;
        PUInt32(@requestFrame[8])^ := operation;
        if operation <> REGISTRY_MKDIR then begin
            PUInt32(@requestFrame[12])^ := kind;
            PUInt32(@requestFrame[16])^ := offset;
            PUInt32(@requestFrame[20])^ := capacity;
        end;
        replyLength := 0;
        replyBuffer := output;
        replyCapacity := capacity;
        requestPayload := payload;
        requestPayloadLength := payloadLength;
        memcpy(uint32(path), uint32(@requestFrame[pathOffset]), length + 1);
        requestMutates := operation in [REGISTRY_MKDIR, REGISTRY_WRITE, REGISTRY_BATCH];
        requestPending := true;
        requestDone := false;
        NotifyChange(@controlVolume);
        while not requestDone do begin
            process^.State := psAwaiting;
            UnlockControl(flags);
            proc_await;
            flags := LockControl;
        end;
        ExchangeRegistry := requestStatus;
        if requestStatus = eNone then received := replyLength;
        replyBuffer := nil;
        replyCapacity := 0;
        requestPayload := nil;
        requestPayloadLength := 0;
        requestOwner := 0;
    end;
    UnlockControl(flags);
end;


function RequestRegistry(operation : uint32; path : PChar; kind : uint8;
                         offset, capacity : uint32; output : PUInt8;
                         var received : uint32) : TError;
begin
    RequestRegistry := ExchangeRegistry(operation, path, kind, offset, capacity,
        output, received, nil, 0);
end;

function ReadRegistrySnapshot(path : PChar; buffer : PUInt8; capacity : uint32;
                              var received : uint32) : TError;
begin
    if not stringStartsWith(path, '/cfg/') or (buffer = nil) or
       (capacity > REGISTRY_SNAPSHOT_CAPACITY) then exit(eInvalidArgument);
    ReadRegistrySnapshot := RequestRegistry(REGISTRY_SNAPSHOT, @path[5], 0, 0,
        capacity, buffer, received);
end;

function ReadRegistryBatch(paths : PUInt8; pathsLength : uint32; buffer : PUInt8;
                           capacity : uint32; var received : uint32) : TError;
begin
    if (paths = nil) or (pathsLength > REGISTRY_SNAPSHOT_CAPACITY) or
       (buffer = nil) or (capacity > REGISTRY_SNAPSHOT_CAPACITY) then exit(eInvalidArgument);
    ReadRegistryBatch := ExchangeRegistry(REGISTRY_READ_BATCH, '', 0, pathsLength,
        capacity, buffer, received, paths, pathsLength);
end;

function RelativeDirectory(directory : PChar) : PChar;
begin
    if directory = nil then exit('');
    while directory^ = '/' do Inc(directory);
    RelativeDirectory := directory;
end;

function JoinKey(directory, name : PChar) : PChar;
var
    prefix : PChar;
begin
    directory := RelativeDirectory(directory);
    if directory^ = #0 then exit(stringCopy(name));
    prefix := stringConcat(directory, '/');
    JoinKey := stringConcat(prefix, name);
    kfree(void(prefix));
end;

function TypeSuffix(valueType : uint8) : PChar;
begin
    case valueType of
        REGISTRY_UINT8: TypeSuffix := '.u8';
        REGISTRY_UINT16: TypeSuffix := '.u16';
        REGISTRY_UINT32: TypeSuffix := '.u32';
        REGISTRY_UINT64: TypeSuffix := '.u64';
        REGISTRY_INT8: TypeSuffix := '.i8';
        REGISTRY_INT16: TypeSuffix := '.i16';
        REGISTRY_INT32: TypeSuffix := '.i32';
        REGISTRY_INT64: TypeSuffix := '.i64';
        REGISTRY_FLOAT32: TypeSuffix := '.f32';
        REGISTRY_FLOAT64: TypeSuffix := '.f64';
        REGISTRY_TEXT: TypeSuffix := '.txt';
        REGISTRY_BOOLEAN: TypeSuffix := '.bool';
    else
        TypeSuffix := '';
    end;
end;

function WaitRegistryDiscovery(endpoint : PChar; deadline : uint64) : Boolean;
var
    subscription, queue : TFileHandle;
    path, subscriptionPath : PChar;
    wakeRevision : uint64;
begin
    WaitRegistryDiscovery := false;
    path := stringConcat(endpoint, '/queue');
    queue := OpenFile(path, omRead, nil);
    kfree(void(path));
    if queue = 0 then exit;

    subscriptionPath := stringConcat(endpoint, '/sub/svc.regd:discoveryComplete');
    subscription := OpenFile(subscriptionPath, omCreate, nil);
    if subscription <> 0 then begin
        CloseFile(subscription);
        wakeRevision := 0;
        WaitRegistryDiscovery := AwaitChange(queue, csObject, wakeRevision, deadline) = eNone;
        DeleteItem(subscriptionPath, itFile, nil);
    end;
    kfree(void(subscriptionPath));
    CloseFile(queue);
end;

function DecodeKey(directory, filename : PChar; var kind : uint8) : PChar;
var
    candidate : uint8;
    suffix, path : PChar;
begin
    path := JoinKey(directory, filename);
    kind := REGISTRY_BYTES;
    for candidate := REGISTRY_UINT32 to REGISTRY_BOOLEAN do begin
        suffix := TypeSuffix(candidate);
        if stringEndsWith(filename, suffix) then begin
            path[stringSize(path) - stringSize(suffix)] := #0;
            kind := candidate;
            break;
        end;
    end;
    DecodeKey := path;
end;

procedure AddEntry(name : PChar; isDirectory : Boolean; kind : uint8;
                   length : uint32; context : Pointer);
var
    entry : PDirectory_Entry;
begin
    entry := PDirectory_Entry(LL_Add(PLinkedListBase(context)));
    memset(uint32(entry), 0, SizeOf(TDirectory_Entry));
    if isDirectory then begin
        entry^.entryType := directoryEntry;
        entry^.fileName := stringCopy(name);
    end else begin
        entry^.entryType := fileEntry;
        entry^.fileName := stringConcat(name, TypeSuffix(kind));
        entry^.fileSize := length;
    end;
end;

function ReadDirectory(volume : PStorage_Volume; directory : PChar;
                       status : PUInt32) : PLinkedListBase;
var
    entries : PLinkedListBase;
    error : TError;
    page : array[0..REGISTRY_REPLY_CAPACITY - 1] of Char;
    cursor, received, position, nameLength, kind, length : uint32;
begin
    if status <> nil then status^ := Ord(eOutOfMemory);
    entries := LL_New(SizeOf(TDirectory_Entry));
    if entries = nil then exit(nil);
    cursor := 0;
    repeat
        error := RequestRegistry(REGISTRY_LIST, RelativeDirectory(directory), 0, cursor,
                                 SizeOf(page), PUInt8(@page[0]), received);
        if (error <> eNone) or (received = 0) then break;
        position := 0;
        while received - position >= 13 do begin
            kind := PUInt32(@page[position])^;
            length := PUInt32(@page[position + 4])^;
            nameLength := PUInt32(@page[position + 8])^;
            inc(position, 12);
            if (nameLength >= received - position) or (page[position + nameLength] <> #0) or
               (kind > REGISTRY_BYTES) then break;
            AddEntry(@page[position], kind = 0, uint8(kind), length, entries);
            inc(position, nameLength + 1);
            inc(cursor);
        end;
        if position <> received then begin
            error := eIOError;
            break;
        end;
    until false;
    if status <> nil then status^ := Ord(error);
    if error <> eNone then begin
        if LL_Size(entries) > 0 then
            for cursor := 0 to LL_Size(entries) - 1 do
            kfree(void(PDirectory_Entry(LL_Get(entries, cursor))^.fileName));
        LL_Free(entries);
        exit(nil);
    end;
    ReadDirectory := entries;
end;

function LookupRegistryKey(path : PChar; kind : uint8; allowCreate : Boolean;
                           var exists : Boolean; var size : uint32) : Boolean;
var
    reply : array[0..1] of uint32;
    received, flags : uint32;
    observedRevision : uint64;
begin
    exists := false;
    size := 0;
    flags := LockControl;
    observedRevision := controlRevision;
    if controlReady and (controlOwner^.PendingMsg <> smKill) and
       (cachedKey <> nil) and (cachedKeyRevision = observedRevision) and
       (cachedKeyKind = kind) and stringEquals(cachedKey, path) then begin
        exists := true;
        size := cachedKeySize;
        UnlockControl(flags);
        exit(true);
    end;
    UnlockControl(flags);

    if RequestRegistry(REGISTRY_LOOKUP, path, kind, Ord(allowCreate), SizeOf(reply),
                       PUInt8(@reply[0]), received) <> eNone then exit(false);
    if received <> SizeOf(reply) then exit(false);
    exists := reply[0] <> 0;
    size := reply[1];
    if exists then begin
        flags := LockControl;
        if controlReady and (controlOwner^.PendingMsg <> smKill) and
           (controlRevision = observedRevision) then begin
            if cachedKey <> nil then kfree(void(cachedKey));
            cachedKey := stringCopy(path);
            cachedKeyKind := kind;
            cachedKeySize := size;
            cachedKeyRevision := observedRevision;
        end;
        UnlockControl(flags);
    end;
    LookupRegistryKey := true;
end;

procedure MakeDirectory(volume : PStorage_Volume; directory, name : PChar;
                        attributes : uint32; status : PUInt32);
var
    path : PChar;
    error : TError;
    received : uint32;
begin
    if (registryVolume.lifecycleFlags and STORAGE_VOLUME_FLAG_REMOVED) <> 0 then begin
        if status <> nil then status^ := Ord(eDeviceRemoved);
        exit;
    end;
    path := JoinKey(directory, name);
    error := RequestRegistry(REGISTRY_MKDIR, path, 0, 0, 0, nil, received);
    kfree(void(path));
    if status <> nil then status^ := Ord(error);
end;

function OpenKey(volume : PStorage_Volume; directory, filename : PChar;
                 allowCreate : Boolean; var fileSize : uint32) : Pointer;
var
    path : PChar;
    kind : uint8;
    exists : Boolean;
    handle : POpenKey;
begin
    path := DecodeKey(directory, filename, kind);
    if not LookupRegistryKey(path, kind, allowCreate, exists, fileSize) then begin
        kfree(void(path));
        exit(nil);
    end;
    handle := POpenKey(kalloc(SizeOf(TOpenKey)));
    handle^.Path := path;
    handle^.Kind := kind;
    handle^.Pending := not exists;
    OpenKey := handle;
end;

procedure CloseKey(context : Pointer);
var
    handle : POpenKey;
begin
    handle := POpenKey(context);
    kfree(void(handle^.Path));
    kfree(void(handle));
end;

function KeySize(volume : PStorage_Volume; directory, filename : PChar) : uint32;
var
    path : PChar;
    kind : uint8;
    length : uint32;
    exists : Boolean;
begin
    path := DecodeKey(directory, filename, kind);
    LookupRegistryKey(path, kind, false, exists, length);
    kfree(void(path));
    KeySize := length;
end;

function ReadRegistryKey(path : PChar; kind : uint8; offset : uint32;
                         buffer : PUInt8; length : uint32) : uint32;
var
    count, received, total : uint32;
begin
    total := 0;
    while total < length do begin
        if offset > High(uint32) - total then break;
        count := length - total;
        if count > REGISTRY_REPLY_CAPACITY then count := REGISTRY_REPLY_CAPACITY;
        if RequestRegistry(REGISTRY_READ, path, kind, offset + total, count,
                           buffer + total, received) <> eNone then break;
        inc(total, received);
        if received < count then break;
    end;
    ReadRegistryKey := total;
end;

function ReadKey(volume : PStorage_Volume; directory, filename : PChar;
                 offset : uint32; buffer : PUInt32; length : uint32;
                 context : Pointer) : uint32;
var
    handle : POpenKey;
    path : PChar;
    kind : uint8;
begin
    if (registryVolume.lifecycleFlags and STORAGE_VOLUME_FLAG_REMOVED) <> 0 then exit(0);
    handle := POpenKey(context);
    if handle <> nil then begin
        if handle^.Pending then exit(0);
        exit(ReadRegistryKey(handle^.Path, handle^.Kind, offset, PUInt8(buffer), length));
    end;
    path := DecodeKey(directory, filename, kind);
    ReadKey := ReadRegistryKey(path, kind, offset, PUInt8(buffer), length);
    kfree(void(path));
end;

function WriteKey(volume : PStorage_Volume; directory, filename : PChar;
                  offset : uint32; buffer : PUInt32; length : uint32;
                  context : Pointer) : uint32;
var
    handle : POpenKey;
    received : uint32;
begin
    WriteKey := 0;
    handle := POpenKey(context);
    if (handle = nil) or (offset <> 0) then exit;
    if ExchangeRegistry(REGISTRY_WRITE, handle^.Path, handle^.Kind, Ord(handle^.Pending),
                        length, nil, received, PUInt8(buffer), length) = eNone then begin
        handle^.Pending := false;
        WriteKey := length;
    end;
end;

function ApplyFileChanges(changes : PRegistryFileChange) : Boolean;
var
    change : PRegistryFileChange;
    payload, position : PUInt8;
    total, nameLength, received : uint32;
    path : PChar;
    kind : uint8;
begin
    ApplyFileChanges := false;
    total := 0;
    change := changes;
    while change <> nil do begin
        if not stringStartsWith(change^.Path, '/cfg/') then exit;
        nameLength := stringSize(@change^.Path[5]);
        if uint64(total) + 13 + nameLength + change^.Length >
           High(uint32) - REGISTRY_FRAME_SIZE then exit;
        inc(total, 13 + nameLength + change^.Length);
        change := change^.Next;
    end;
    if total = 0 then exit(true);
    payload := PUInt8(kalloc(total));
    if payload = nil then exit;
    position := payload;
    change := changes;
    while change <> nil do begin
        path := DecodeKey(nil, @change^.Path[5], kind);
        nameLength := stringSize(path);
        PUInt32(position)^ := kind;
        PUInt32(position + 4)^ := nameLength;
        PUInt32(position + 8)^ := change^.Length;
        memcpy(uint32(path), uint32(position + 12), nameLength + 1);
        kfree(void(path));
        inc(position, 13 + nameLength);
        if change^.Length <> 0 then begin
            memcpy(uint32(change^.Bytes), uint32(position), change^.Length);
            inc(position, change^.Length);
        end;
        change := change^.Next;
    end;
    total := uint32(position) - uint32(payload);
    ApplyFileChanges := ExchangeRegistry(REGISTRY_BATCH, '', 0, 0, total, nil,
        received, payload, total) = eNone;
    kfree(void(payload));
end;

function OpenDirectory(volume : PStorage_Volume; path : PChar; var context : Pointer) : TError;
var
    absolute : PChar;
    validity : TIsPathValid;
begin
    context := nil;
    path := RelativeDirectory(path);
    if path^ = #0 then begin
        context := volume;
        exit(eNone);
    end;
    absolute := stringConcat('/cfg/', path);
    validity := PathValid(absolute);
    kfree(void(absolute));
    if validity = pvDirectory then exit(eNone);
    if validity = pvFile then exit(eNotADirectory);
    OpenDirectory := eDirectoryDoesNotExist;
end;

function QueryChange(volume : PStorage_Volume; directory : Boolean; context : Pointer;
                     scope : TChangeScope; var source : Pointer; var revision : uint64;
                     var readable : Boolean) : TError;
begin
    if not directory or (context <> Pointer(volume)) or (scope <> csSubtree) then exit(eNotSupported);
    if not controlReady or (controlOwner^.PendingMsg = smKill) then exit(eDeviceRemoved);
    source := volume;
    revision := controlRevision;
    QueryChange := eNone;
end;

procedure FinishUnmount(context : PProcessContext);
begin
    while not InvalidateMountedVolume(@registryVolume, '/cfg') do proc_sleep_ms(10);
    unmountPending := false;
end;

procedure ReleaseMount(handle : void);
begin
    registryVolume.lifecycleFlags := registryVolume.lifecycleFlags or STORAGE_VOLUME_FLAG_REMOVED;
    NotifyChange(@registryVolume);
    if InvalidateMountedVolume(@registryVolume, '/cfg') then exit;
    unmountPending := true;
    if proc.mgr.create('regd.cleanup', @FinishUnmount, nil, 1) = nil then
        io.syslog.logln('registry', 'Could not schedule deferred /cfg unmount.');
end;

function Mount : Boolean;
begin
    filesystem.sName := 'registry';
    filesystem.readDirCallback := @ReadDirectory;
    filesystem.createDirCallback := @MakeDirectory;
    filesystem.openFileModeCallback := @OpenKey;
    filesystem.closeFileCallback := @CloseKey;
    filesystem.fileSizeCallback := @KeySize;
    filesystem.readOffsetCallback := @ReadKey;
    filesystem.writeOffsetCallback := @WriteKey;
    filesystem.openDirectoryCallback := @OpenDirectory;
    filesystem.queryChangeCallback := @QueryChange;
    registryVolume.filesystem := @filesystem;
    registryVolume.lifecycleFlags := STORAGE_VOLUME_FLAG_DEVICELESS;
    Mount := mountVolume('/cfg', @registryVolume) = pvRegistered;
    if Mount then bindResource(CurrentProcess, rkCustom, void(@registryVolume), @ReleaseMount);
end;

procedure TestKeyPaths(context : PTestContext);
var
    path : PChar;
    kind : uint8;
begin
    path := DecodeKey('/display/gpu', 'width.u32', kind);
    test.harness.Assert(context, (kind = REGISTRY_UINT32) and stringEquals(path, 'display/gpu/width'), 'decode a typed key in a nested directory');
    kfree(void(path));

    path := DecodeKey(nil, 'background.txt', kind);
    test.harness.Assert(context, (kind = REGISTRY_TEXT) and stringEquals(path, 'background'), 'decode a root text key');
    kfree(void(path));

    path := DecodeKey(nil, 'video/enabled.bool', kind);
    test.harness.Assert(context, (kind = REGISTRY_BOOLEAN) and stringEquals(path, 'video/enabled'), 'decode a registry batch target');
    kfree(void(path));

    path := DecodeKey('/', 'value.custom', kind);
    test.harness.Assert(context, (kind = REGISTRY_BYTES) and stringEquals(path, 'value.custom'), 'preserve an unrecognised suffix on a raw key');
    kfree(void(path));
end;

procedure TestDirectoryEntries(context : PTestContext);
var
    entries : PLinkedListBase;
    entry : PDirectory_Entry;
    i : uint32;
begin
    entries := LL_New(SizeOf(TDirectory_Entry));
    AddEntry('display', true, REGISTRY_BYTES, 0, entries);
    AddEntry('width', false, REGISTRY_UINT32, 4, entries);
    AddEntry('raw', false, REGISTRY_BYTES, 7, entries);
    test.harness.Assert(context, LL_Size(entries) = 3, 'list one directory and two files');

    entry := PDirectory_Entry(LL_Get(entries, 0));
    test.harness.Assert(context, (entry <> nil) and (entry^.entryType = directoryEntry) and stringEquals(entry^.fileName, 'display'), 'list directories without a suffix');
    entry := PDirectory_Entry(LL_Get(entries, 1));
    test.harness.Assert(context, (entry <> nil) and (entry^.entryType = fileEntry) and (entry^.fileSize = 4) and stringEquals(entry^.fileName, 'width.u32'), 'list a typed file and its size');
    entry := PDirectory_Entry(LL_Get(entries, 2));
    test.harness.Assert(context, (entry <> nil) and (entry^.entryType = fileEntry) and (entry^.fileSize = 7) and stringEquals(entry^.fileName, 'raw'), 'list raw files without a suffix');

    for i := 0 to 2 do begin
        entry := PDirectory_Entry(LL_Get(entries, i));
        if entry <> nil then kfree(void(entry^.fileName));
    end;
    LL_Free(entries);
end;

procedure TestFileGuards(context : PTestContext);
var
    handle : TOpenKey;
    change : TRegistryFileChange;
    value : uint32;
begin
    handle.Path := 'test/width';
    handle.Kind := REGISTRY_UINT32;
    handle.Pending := true;
    value := 1280;
    test.harness.Assert(context, ReadKey(nil, 'test', 'width.u32', 0, @value, SizeOf(value), @handle) = 0, 'a pending key cannot be read');
    test.harness.Assert(context, WriteKey(nil, 'test', 'width.u32', 1, @value, SizeOf(value), @handle) = 0, 'reject a nonzero write offset');
    test.harness.Assert(context, WriteKey(nil, 'test', 'width.u32', 0, @value, SizeOf(value), nil) = 0, 'reject writes without an open handle');
    test.harness.Assert(context, handle.Pending, 'rejected writes leave a new key pending');

    change.Next := nil;
    change.Path := '/sys/width.u32';
    change.Bytes := PUInt8(@value);
    change.Length := SizeOf(value);
    test.harness.Assert(context, not ApplyFileChanges(@change), 'reject a batch targeting a file outside /cfg');
end;

procedure UnitTest;
var
    context : TTestContext;
begin
    test.harness.Start(@context, 'driver.storage.fs.registry');
    TestKeyPaths(@context);
    TestDirectoryEntries(@context);
    TestFileGuards(@context);
    test.harness.Finish(@context);
end;

function OpenControl(volume : PStorage_Volume; directory, name : PChar;
                     createFile : Boolean; var size : uint32) : Pointer;
var
    flags : uint32;
begin
    if (CurrentProcess = nil) or not stringEquals(@CurrentProcess^.Name[0], 'regd') or
       not stringEquals(name, 'control') or (RelativeDirectory(directory)^ <> #0) then exit(nil);
    flags := LockControl;
    OpenControl := nil;
    if not controlOpen and not unmountPending then begin
        controlOpen := true;
        controlOwner := CurrentProcess;
        size := High(uint32);
        OpenControl := @controlVolume;
    end;
    UnlockControl(flags);
end;

procedure CloseControl(context : Pointer);
var
    flags : uint32;
begin
    flags := LockControl;
    controlOpen := false;
    controlReady := false;
    controlOwner := nil;
    if cachedKey <> nil then begin
        kfree(void(cachedKey));
        cachedKey := nil;
    end;
    registryVolume.lifecycleFlags := registryVolume.lifecycleFlags or STORAGE_VOLUME_FLAG_REMOVED;
    NotifyChange(@registryVolume);
    if (requestOwner <> 0) and not requestDone then CompleteRequest(eIOCancelled);
    UnlockControl(flags);
end;

function QueryControl(volume : PStorage_Volume; directory : Boolean; context : Pointer;
                      scope : TChangeScope; var source : Pointer; var revision : uint64;
                      var readable : Boolean) : TError;
begin
    if directory or (context <> @controlVolume) or (scope <> csObject) then exit(eNotSupported);
    source := @controlVolume;
    revision := controlRevision;
    readable := requestPending;
    QueryControl := eNone;
end;

function ReadControl(volume : PStorage_Volume; directory, name : PChar;
                     offset : uint32; buffer : PUInt32; length : uint32;
                     context : Pointer) : uint32;
var
    flags : uint32;
begin
    ReadControl := 0;
    flags := LockControl;
    if requestPending and (offset = 0) and (length >= requestLength) then begin
        ReadControl := requestLength;
        memcpy(uint32(@requestFrame[0]), uint32(buffer), requestLength);
        requestPending := false;
    end else if (offset = REGISTRY_FRAME_SIZE) and (requestPayload <> nil) and
                (length = requestPayloadLength) and not requestDone and not requestPending and
                (RequestProcess <> nil) then begin
        memcpy(uint32(requestPayload), uint32(buffer), length);
        ReadControl := length;
    end;
    UnlockControl(flags);
end;

function WriteControl(volume : PStorage_Volume; directory, name : PChar;
                      offset : uint32; buffer : PUInt32; length : uint32;
                      context : Pointer) : uint32;
var
    flags, replyID, status : uint32;
begin
    WriteControl := 0;
    if (offset <> 0) or (length < REGISTRY_HEADER_SIZE) or
       (length > REGISTRY_HEADER_SIZE + REGISTRY_SNAPSHOT_CAPACITY) or
       (buffer^ <> REGISTRY_PROTOCOL) then exit;
    replyID := PUInt32(uint32(buffer) + 4)^;
    status := PUInt32(uint32(buffer) + 8)^;
    if replyID = REGISTRY_READY then begin
        if (length = REGISTRY_HEADER_SIZE) and not controlReady and (status = Ord(eNone)) and Mount then begin
            controlReady := true;
            WriteControl := length;
        end;
        exit;
    end;
    flags := LockControl;
    if (requestOwner <> 0) and not requestDone and not requestPending and
       (replyID = requestID) and (status <= Ord(High(TError))) then begin
        replyLength := length - REGISTRY_HEADER_SIZE;
        if replyLength <> 0 then begin
            if (RequestProcess = nil) or (replyBuffer = nil) or (replyLength > replyCapacity) then begin
                CompleteRequest(eIOCancelled);
                UnlockControl(flags);
                exit;
            end;
            memcpy(uint32(buffer) + REGISTRY_HEADER_SIZE, uint32(replyBuffer), replyLength);
        end;
        if (status = Ord(eNone)) and requestMutates then begin
            inc(controlRevision);
            NotifyChange(@registryVolume);
        end;
        CompleteRequest(TError(status));
        WriteControl := length;
    end;
    UnlockControl(flags);
end;

procedure InitControl;
begin
    controlFS.sName := 'regd-control';
    controlFS.openFileModeCallback := @OpenControl;
    controlFS.closeFileCallback := @CloseControl;
    controlFS.queryChangeCallback := @QueryControl;
    controlFS.readOffsetCallback := @ReadControl;
    controlFS.writeOffsetCallback := @WriteControl;
    controlVolume.filesystem := @controlFS;
    controlVolume.lifecycleFlags := STORAGE_VOLUME_FLAG_DEVICELESS;
    mountVolume('/dev/service/regd', @controlVolume);
end;

initialization
    boot.mgr.registerBoot('driver.storage.fs.registry.control', @InitControl,
                          'Mount Registry Service Control', 'driver.storage.vfs');

end.
