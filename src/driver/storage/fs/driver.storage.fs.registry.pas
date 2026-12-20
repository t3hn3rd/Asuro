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
    REGISTRY_PROTOCOL = 2;
    REGISTRY_READY = 0;
    REGISTRY_MKDIR = 1;
    REGISTRY_READ = 2;
    REGISTRY_LOOKUP = 3;
    REGISTRY_LIST = 4;
    REGISTRY_WRITE = 5;
    REGISTRY_BATCH = 6;
    REGISTRY_SNAPSHOT = 7;
    REGISTRY_READ_BATCH = 8;
    REGISTRY_DELETE = 9;
    REGISTRY_RENAME = 10;
    REGISTRY_MKDIR_OPEN = 11;
    REGISTRY_FLUSH = 12;
    REGISTRY_SNAPSHOT_CAPACITY = 64 * 1024;
    REGISTRY_HEADER_SIZE = 12;
    REGISTRY_ID_OFFSET = 24;
    REGISTRY_READ_PATH_OFFSET = 32;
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
        Identity : uint64;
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
    cachedKeyIdentity : uint64;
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

function ExchangeRegistryIdentity(operation : uint32; path : PChar; kind : uint8; offset, capacity : uint32; output : PUInt8; var received : uint32; payload : PUInt8; payloadLength : uint32; identity : uint64; outputCapacity : uint32) : TError;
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
        ExchangeRegistryIdentity := eDeviceNotReady
    else if ((flags and $200) = 0) or stringEquals(@process^.Name[0], 'regd') then
        ExchangeRegistryIdentity := eNotSupported
    else if RequestProcess <> nil then ExchangeRegistryIdentity := eQueueFull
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
            PUInt64(@requestFrame[REGISTRY_ID_OFFSET])^ := identity;
        end;
        replyLength := 0;
        replyBuffer := output;
        replyCapacity := outputCapacity;
        requestPayload := payload;
        requestPayloadLength := payloadLength;
        memcpy(uint32(path), uint32(@requestFrame[pathOffset]), length + 1);
        requestMutates := operation in [REGISTRY_MKDIR, REGISTRY_WRITE, REGISTRY_BATCH, REGISTRY_DELETE, REGISTRY_RENAME, REGISTRY_MKDIR_OPEN];
        requestPending := true;
        requestDone := false;
        NotifyChange(@controlVolume);
        while not requestDone do begin
            process^.State := psAwaiting;
            UnlockControl(flags);
            proc_await;
            flags := LockControl;
        end;
        ExchangeRegistryIdentity := requestStatus;
        received := replyLength;
        replyBuffer := nil;
        replyCapacity := 0;
        requestPayload := nil;
        requestPayloadLength := 0;
        requestOwner := 0;
    end;
    UnlockControl(flags);
end;

function ExchangeRegistry(operation : uint32; path : PChar; kind : uint8; offset, capacity : uint32; output : PUInt8; var received : uint32; payload : PUInt8; payloadLength : uint32) : TError;
begin
    ExchangeRegistry := ExchangeRegistryIdentity(operation, path, kind, offset, capacity, output, received, payload, payloadLength, 0, capacity);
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
    if prefix = nil then exit(nil);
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
        DeleteFile(subscriptionPath, nil);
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
    if path = nil then exit(nil);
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

function ReadDirectoryIdentity(volume : PStorage_Volume; directory : PChar; identity : uint64; status : PUInt32) : PLinkedListBase;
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
        error := ExchangeRegistryIdentity(REGISTRY_LIST, RelativeDirectory(directory), 0, cursor,
                                 SizeOf(page), PUInt8(@page[0]), received, nil, 0, identity, SizeOf(page));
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
    ReadDirectoryIdentity := entries;
end;

function ReadDirectory(volume : PStorage_Volume; directory : PChar; status : PUInt32) : PLinkedListBase;
begin
    ReadDirectory := ReadDirectoryIdentity(volume, directory, 0, status);
end;

function ReadDirectoryHandle(volume : PStorage_Volume; path : PChar; context : Pointer; status : PUInt32) : PLinkedListBase;
var
    handle : POpenKey;

begin
    handle := POpenKey(context);
    if (handle = nil) or (handle^.Kind <> 0) then begin
        if status <> nil then status^ := Ord(eInvalidHandle);
        exit(nil);
    end;
    ReadDirectoryHandle := ReadDirectoryIdentity(volume, handle^.Path, handle^.Identity, status);
end;

function LookupRegistryKeyIdentity(path : PChar; kind : uint8; allowCreate : Boolean; expectedIdentity : uint64; var exists : Boolean; var size : uint32; var identity : uint64) : TError;
var
    reply            : array[0..3] of uint32;
    received, flags  : uint32;
    observedRevision : uint64;
    status           : TError;
begin
    exists := false;
    size := 0;
    identity := 0;
    flags := LockControl;
    observedRevision := controlRevision;
    if controlReady and (controlOwner^.PendingMsg <> smKill) and
       (cachedKey <> nil) and (cachedKeyRevision = observedRevision) and
       (cachedKeyKind = kind) and stringEquals(cachedKey, path) and
       ((expectedIdentity = 0) or (expectedIdentity = cachedKeyIdentity)) then begin
        exists := true;
        size := cachedKeySize;
        identity := cachedKeyIdentity;
        UnlockControl(flags);
        exit(eNone);
    end;
    UnlockControl(flags);

    status := ExchangeRegistryIdentity(REGISTRY_LOOKUP, path, kind, Ord(allowCreate), SizeOf(reply), PUInt8(@reply[0]), received, nil, 0, expectedIdentity, SizeOf(reply));
    if status <> eNone then exit(status);
    if received <> SizeOf(reply) then exit(eIOError);
    exists := reply[0] <> 0;
    size := reply[1];
    identity := PUInt64(@reply[2])^;
    if exists then begin
        flags := LockControl;
        if controlReady and (controlOwner^.PendingMsg <> smKill) and
           (controlRevision = observedRevision) then begin
            if cachedKey <> nil then kfree(void(cachedKey));
            cachedKey := stringCopy(path);
            cachedKeyKind := kind;
            cachedKeySize := size;
            cachedKeyIdentity := identity;
            cachedKeyRevision := observedRevision;
        end;
        UnlockControl(flags);
    end;
    LookupRegistryKeyIdentity := eNone;
end;

function LookupRegistryKeyStatus(path : PChar; kind : uint8; allowCreate : Boolean; var exists : Boolean; var size : uint32) : TError;
var
    identity : uint64;

begin
    LookupRegistryKeyStatus := LookupRegistryKeyIdentity(path, kind, allowCreate, 0, exists, size, identity);
end;

function LookupRegistryKey(path : PChar; kind : uint8; allowCreate : Boolean; var exists : Boolean; var size : uint32) : Boolean;
begin
    LookupRegistryKey := LookupRegistryKeyStatus(path, kind, allowCreate, exists, size) = eNone;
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

procedure DeleteRegistryFile(volume : PStorage_Volume; filePath : PChar; status : PUInt32);
var
    path     : PChar;
    kind     : uint8;
    received : uint32;
    error    : TError;

begin
    path := DecodeKey('', filePath, kind);
    if path = nil then error := eOutOfMemory
    else begin
        error := RequestRegistry(REGISTRY_DELETE, path, kind, 0, 0, nil, received);
        kfree(void(path));
    end;
    if status <> nil then status^ := Ord(error);
end;

procedure DeleteRegistryDirectory(volume : PStorage_Volume; path : PChar; status : PUInt32);
var
    received : uint32;
    error    : TError;

begin
    error := RequestRegistry(REGISTRY_DELETE, RelativeDirectory(path), 0, 0, 0, nil, received);
    if status <> nil then status^ := Ord(error);
end;

procedure RenameRegistryFile(volume : PStorage_Volume; filePath, newName : PChar; status : PUInt32);
var
    source, destination, directory : PChar;
    kind, destKind                 : uint8;
    index, split, received, length : uint32;
    error                          : TError;

begin
    error := eInvalidFileName;
    if (filePath <> nil) and (newName <> nil) and (newName^ <> #0) then begin
        split := 0;
        index := 0;
        while filePath[index] <> #0 do begin
            if filePath[index] = '/' then split := index + 1;
            Inc(index);
        end;
        index := 0;
        while (newName[index] <> #0) and (newName[index] <> '/') do Inc(index);
        if newName[index] = #0 then begin
            if split > 0 then Dec(split);
            directory := stringNew(split);
            if directory = nil then error := eOutOfMemory
            else begin
                memcpy(uint32(filePath), uint32(directory), split);
                source := DecodeKey('', filePath, kind);
                destination := DecodeKey(directory, newName, destKind);
                if (source = nil) or (destination = nil) then error := eOutOfMemory
                else if kind = destKind then begin
                    length := stringSize(destination) + 1;
                    error := ExchangeRegistry(REGISTRY_RENAME, source, kind, 0, length, nil, received, PUInt8(destination), length);
                end;
                if source <> nil then kfree(void(source));
                if destination <> nil then kfree(void(destination));
                kfree(void(directory));
            end;
        end;
    end;
    if status <> nil then status^ := Ord(error);
end;

function OpenKey(volume : PStorage_Volume; directory, filename : PChar;
                 allowCreate : Boolean; var fileSize : uint32) : Pointer;
var
    path : PChar;
    kind : uint8;
    exists : Boolean;
    handle : POpenKey;
    identity : uint64;
begin
    path := DecodeKey(directory, filename, kind);
    if path = nil then exit(nil);
    if LookupRegistryKeyIdentity(path, kind, allowCreate, 0, exists, fileSize, identity) <> eNone then begin
        kfree(void(path));
        exit(nil);
    end;
    handle := POpenKey(kalloc(SizeOf(TOpenKey)));
    if handle = nil then begin
        kfree(void(path));
        exit(nil);
    end;
    handle^.Path := path;
    handle^.Kind := kind;
    handle^.Pending := not exists;
    handle^.Identity := identity;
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

function KeySizeStatus(volume : PStorage_Volume; directory, filename : PChar; context : Pointer; var size : uint32) : TError;
var
    handle : POpenKey;
    exists : Boolean;
    status : TError;
    identity : uint64;

begin
    size := 0;
    handle := POpenKey(context);
    if handle = nil then exit(eInvalidHandle);
    if handle^.Pending then exit(eNone);
    status := LookupRegistryKeyIdentity(handle^.Path, handle^.Kind, false, handle^.Identity, exists, size, identity);
    if (status = eNone) and not exists then status := eFileDoesNotExist;
    KeySizeStatus := status;
end;

function ReadRegistryKey(path : PChar; kind : uint8; identity : uint64; offset : uint32; buffer : PUInt8; length : uint32; var transferred : uint32) : TError;
var
    count    : uint32;
    received : uint32;
    status   : TError;

begin
    transferred := 0;
    while transferred < length do begin
        if offset > High(uint32) - transferred then exit(eOutOfRange);
        count := length - transferred;
        if count > REGISTRY_REPLY_CAPACITY then count := REGISTRY_REPLY_CAPACITY;
        status := ExchangeRegistryIdentity(REGISTRY_READ, path, kind, offset + transferred, count,
                           buffer + transferred, received, nil, 0, identity, count);
        if received > count then exit(eIOError);
        inc(transferred, received);
        if status <> eNone then exit(status);
        if received < count then break;
    end;
    if (transferred = 0) and (length <> 0) then exit(eEndOfData);
    ReadRegistryKey := eNone;
end;

function ReadKeyStatus(volume : PStorage_Volume; directory, filename : PChar; offset : uint32; buffer : PUInt32; length : uint32; context : Pointer; var transferred : uint32) : TError;
var
    handle : POpenKey;
    path : PChar;
    kind : uint8;
begin
    transferred := 0;
    if (registryVolume.lifecycleFlags and STORAGE_VOLUME_FLAG_REMOVED) <> 0 then exit(eDeviceRemoved);
    handle := POpenKey(context);
    if handle <> nil then begin
        if handle^.Pending then exit(eFileDoesNotExist);
        exit(ReadRegistryKey(handle^.Path, handle^.Kind, handle^.Identity, offset, PUInt8(buffer), length, transferred));
    end;
    path := DecodeKey(directory, filename, kind);
    if path = nil then exit(eOutOfMemory);
    ReadKeyStatus := ReadRegistryKey(path, kind, 0, offset, PUInt8(buffer), length, transferred);
    kfree(void(path));
end;

function ReadKey(volume : PStorage_Volume; directory, filename : PChar; offset : uint32; buffer : PUInt32; length : uint32; context : Pointer) : uint32;
var
    transferred : uint32;

begin
    ReadKeyStatus(volume, directory, filename, offset, buffer, length, context, transferred);
    ReadKey := transferred;
end;

function WriteKeyStatus(volume : PStorage_Volume; directory, filename : PChar; offset : uint32; buffer : PUInt32; length : uint32; context : Pointer; var transferred : uint32) : TError;
var
    handle   : POpenKey;
    received : uint32;
    status   : TError;
    identity : uint64;

begin
    transferred := 0;
    if (registryVolume.lifecycleFlags and STORAGE_VOLUME_FLAG_REMOVED) <> 0 then exit(eDeviceRemoved);
    handle := POpenKey(context);
    if handle = nil then exit(eInvalidHandle);
    if offset <> 0 then exit(eInvalidArgument);
    identity := 0;
    if handle^.Pending then
        status := ExchangeRegistryIdentity(REGISTRY_WRITE, handle^.Path, handle^.Kind, 1,
            length, PUInt8(@identity), received, PUInt8(buffer), length, 0, SizeOf(identity))
    else status := ExchangeRegistryIdentity(REGISTRY_WRITE, handle^.Path, handle^.Kind, 0,
            length, nil, received, PUInt8(buffer), length, handle^.Identity, 0);
    if status = eNone then begin
        if handle^.Pending then begin
            if (received <> SizeOf(identity)) or (identity = 0) then exit(eIOError);
            handle^.Identity := identity;
        end;
        handle^.Pending := false;
        transferred := length;
    end;
    WriteKeyStatus := status;
end;

function WriteKey(volume : PStorage_Volume; directory, filename : PChar; offset : uint32; buffer : PUInt32; length : uint32; context : Pointer) : uint32;
var
    transferred : uint32;

begin
    WriteKeyStatus(volume, directory, filename, offset, buffer, length, context, transferred);
    WriteKey := transferred;
end;

function ClearKey(volume : PStorage_Volume; directory, filename : PChar; context : Pointer) : TError;
var
    empty       : uint32;
    transferred : uint32;

begin
    empty := 0;
    ClearKey := WriteKeyStatus(volume, directory, filename, 0, @empty, 0, context, transferred);
end;

function FlushKey(volume : PStorage_Volume; directory, filename : PChar; context : Pointer) : TError;
var
    handle   : POpenKey;
    received : uint32;

begin
    handle := POpenKey(context);
    if (handle = nil) or handle^.Pending then exit(eInvalidHandle);
    FlushKey := ExchangeRegistryIdentity(REGISTRY_FLUSH, handle^.Path, handle^.Kind, 0, 0, nil, received, nil, 0, handle^.Identity, 0);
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
    handle   : POpenKey;
    exists   : Boolean;
    size     : uint32;
    identity : uint64;
    status   : TError;

begin
    context := nil;
    path := RelativeDirectory(path);
    identity := 0;
    if path^ <> #0 then begin
        status := LookupRegistryKeyIdentity(path, 0, false, 0, exists, size, identity);
        if status <> eNone then exit(status);
        if not exists then exit(eDirectoryDoesNotExist);
    end;
    handle := POpenKey(kalloc(SizeOf(TOpenKey)));
    if handle = nil then exit(eOutOfMemory);
    handle^.Path := stringCopy(path);
    if handle^.Path = nil then begin
        kfree(void(handle));
        exit(eOutOfMemory);
    end;
    handle^.Kind := 0;
    handle^.Pending := false;
    handle^.Identity := identity;
    context := handle;
    OpenDirectory := eNone;
end;

function CreateRegistryDirectoryHandle(volume : PStorage_Volume; directory, name : PChar; var context : Pointer) : TError;
var
    handle   : POpenKey;
    identity : uint64;
    received : uint32;
    status   : TError;

begin
    context := nil;
    handle := POpenKey(kalloc(SizeOf(TOpenKey)));
    if handle = nil then exit(eOutOfMemory);
    handle^.Path := JoinKey(directory, name);
    if handle^.Path = nil then begin
        kfree(void(handle));
        exit(eOutOfMemory);
    end;
    identity := 0;
    status := ExchangeRegistryIdentity(REGISTRY_MKDIR_OPEN, handle^.Path, 0, 0, SizeOf(identity), PUInt8(@identity), received, nil, 0, 0, SizeOf(identity));
    if (status = eNone) and ((received <> SizeOf(identity)) or (identity = 0)) then status := eIOError;
    if status = eNone then begin
        handle^.Kind := 0;
        handle^.Pending := false;
        handle^.Identity := identity;
        context := handle;
    end else CloseKey(handle);
    CreateRegistryDirectoryHandle := status;
end;

function QueryChange(volume : PStorage_Volume; directory : Boolean; context : Pointer;
                     scope : TChangeScope; var source : Pointer; var revision : uint64;
                     var readable : Boolean) : TError;
begin
    if not directory or (context = nil) or (scope <> csSubtree) then exit(eNotSupported);
    if (POpenKey(context)^.Kind <> 0) or (POpenKey(context)^.Path^ <> #0) then exit(eNotSupported);
    if not controlReady or (controlOwner^.PendingMsg = smKill) then exit(eDeviceRemoved);
    source := volume;
    revision := controlRevision;
    QueryChange := eNone;
end;

function DeleteRegistryHandle(volume : PStorage_Volume; context : Pointer) : TError;
var
    handle   : POpenKey;
    received : uint32;

begin
    handle := POpenKey(context);
    if (handle = nil) or handle^.Pending or (handle^.Identity = 0) then exit(eInvalidHandle);
    DeleteRegistryHandle := ExchangeRegistryIdentity(REGISTRY_DELETE, handle^.Path, handle^.Kind, 0, 0, nil, received, nil, 0, handle^.Identity, 0);
end;

function RenameRegistryHandle(volume : PStorage_Volume; directory, name : PChar; context : Pointer; replace : Boolean) : TError;
var
    handle      : POpenKey;
    destination : PChar;
    kind        : uint8;
    length      : uint32;
    received    : uint32;
    status      : TError;

begin
    handle := POpenKey(context);
    if (handle = nil) or handle^.Pending or (handle^.Identity = 0) then exit(eInvalidHandle);
    if handle^.Kind = 0 then begin
        destination := JoinKey(directory, name);
        kind := 0;
    end else destination := DecodeKey(directory, name, kind);
    if destination = nil then exit(eOutOfMemory);
    status := eInvalidFileName;
    if kind = handle^.Kind then begin
        length := stringSize(destination) + 1;
        status := ExchangeRegistryIdentity(REGISTRY_RENAME, handle^.Path, kind, Ord(replace), length, nil, received,
            PUInt8(destination), length, handle^.Identity, 0);
    end;
    if status = eNone then begin
        kfree(void(handle^.Path));
        handle^.Path := destination;
    end else kfree(void(destination));
    RenameRegistryHandle := status;
end;

function RegistryExclusiveCreate(volume : PStorage_Volume; context : Pointer) : TError;
begin
    if context = nil then exit(eInvalidHandle);
    if not POpenKey(context)^.Pending then exit(eAlreadyExists);
    RegistryExclusiveCreate := eNone;
end;

function RegistryPendingCreate(volume : PStorage_Volume; context : Pointer) : Boolean;
begin
    RegistryPendingCreate := (context <> nil) and POpenKey(context)^.Pending;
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
    filesystem.deleteFileCallback := @DeleteRegistryFile;
    filesystem.deleteDirCallback := @DeleteRegistryDirectory;
    filesystem.renameFileCallback := @RenameRegistryFile;
    filesystem.openFileModeCallback := @OpenKey;
    filesystem.closeFileCallback := @CloseKey;
    filesystem.fileSizeCallback := @KeySize;
    filesystem.fileSizeStatusCallback := @KeySizeStatus;
    filesystem.readOffsetCallback := @ReadKey;
    filesystem.writeOffsetCallback := @WriteKey;
    filesystem.readOffsetStatusCallback := @ReadKeyStatus;
    filesystem.writeOffsetStatusCallback := @WriteKeyStatus;
    filesystem.positionedIO := true;
    filesystem.clearFileCallback := @ClearKey;
    filesystem.flushFileCallback := @FlushKey;
    filesystem.wholeValueReplacement := true;
    filesystem.openDirectoryCallback := @OpenDirectory;
    filesystem.closeDirectoryCallback := @CloseKey;
    filesystem.readDirectoryHandleCallback := @ReadDirectoryHandle;
    filesystem.deleteHandleCallback := @DeleteRegistryHandle;
    filesystem.renameHandleCallback := @RenameRegistryHandle;
    filesystem.createExclusiveCallback := @RegistryExclusiveCreate;
    filesystem.pendingCreateCallback := @RegistryPendingCreate;
    filesystem.createDirectoryHandleCallback := @CreateRegistryDirectoryHandle;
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
                replyLength := 0;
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
