unit svc.regd;

{$MODESWITCH RESULT}
{$POINTERMATH ON}

interface

uses
    driver.storage.types;

const
    REGISTRY_DEFAULT_CACHE_BYTES = 50 * 1024 * 1024;

{ Set the value cache budget before the registry mounts. }
procedure SetCacheBudget(bytes : uint32);
function Revision : uint32;
type
    PRegistryChange = ^TRegistryChange;
    TRegistryChange = record
        Next : PRegistryChange;
        Path : PChar;
        Kind : uint8;
        Bytes : PUInt8;
        Length : uint32;
    end;

{ Apply existing logical keys as one in-memory update. }
function ApplyChanges(changes : PRegistryChange) : Boolean;
{ Paths are relative to the registry root and use logical key names.
  List callbacks receive borrowed names valid for the duration of the call. }
type
    TRegistryEntryVisitor = procedure(name : PChar; isDirectory : Boolean;
                                      kind : uint8; length : uint32; context : Pointer);

function ListKeys(path : PChar; visit : TRegistryEntryVisitor;
                  context : Pointer) : TError;
function LookupKey(path : PChar; kind : uint8; var length : uint32) : Boolean;
function ReadKey(path : PChar; kind : uint8; offset : uint32;
                 buffer : PUInt8; length : uint32) : uint32;
function ReplaceKey(path : PChar; kind : uint8; buffer : PUInt8;
                    length : uint32) : uint32;
function CanCreateKey(path : PChar) : Boolean;
function CreateKey(path : PChar; kind : uint8; buffer : PUInt8;
                   length : uint32) : Boolean;
function CreateRegistryDirectory(path : PChar) : TError;
procedure UnitTest;

implementation

uses
    core.panic,
    proc.mgr,
    proc.env,
    proc.types,
    proc.virtual,
    driver.storage.vfs,
    driver.storage.fs.registry,
    core.ds.hashmap,
    core.strings,
    core.fmt.cbor,
    memory.heap,
    core.util,
    io.syslog,
    io.stdio,
    test.harness;

const
    REGISTRY_TAG_BASE = 65000;
    REGISTRY_DELETED_TAG = 65014;
    REGISTRY_REPLACEMENT_DIRECTORY_TAG = 65015;
    DISCOVERY_TOPIC = 'discoveryComplete';
    EVENT_ENDPOINT = '/dev/event/svc.regd';

type
    PSource = ^TSource;
    TSource = record
        Next : PSource;
        Name, Path : PChar;
        Writable, CanRead : Boolean;
    end;

    POverride = ^TOverride;
    TOverride = record
        References : uint32;
        Length : uint32;
        Bytes : PUInt8;
    end;

    PNode = ^TNode;
    PPNode = ^PNode;
    TNode = record
        Next, Children : PNode;
        Name : PChar;
        IsDirectory : Boolean;
        Deleted, ReplaceDirectory : Boolean;
        Identity : uint64;
        PersistVersion : uint32;
        Source : PSource;
        Offset, Length : uint32;
        Data : PUInt8;
        ValueType : uint8;
        Scalar : QWord;
        OverrideValue : POverride;
    end;

    TReader = record
        Handle : TFileHandle;
        Size, Position, BufferStart, BufferLength : uint32;
        Buffer : array[0..511] of Byte;
    end;

var
    cacheBudget, cachedBytes, overrideBytes : uint32;
    sources, writeSource, fallbackSources : PSource;
    root : PNode;
    scanStarted, scanComplete : Boolean;
    executable : TVirtualExecutable;
    mounted : Boolean;
    changeVersion : uint32 = 1;
    savedGeneration : QWord;
    nextIdentity : uint64;
    primarySavePath, recoverySavePath, saveDirectory : PChar;
    recoveryPending, saveBlocked : Boolean;

procedure ReleaseOverride(value : POverride); forward;

procedure MarkChanged(node : PNode);
begin
    if not mounted then Exit;
    Inc(changeVersion);
    if node^.PersistVersion = 0 then node^.PersistVersion := changeVersion;
end;

function Revision : uint32;
begin
    Revision := changeVersion;
end;

procedure SetCacheBudget(bytes : uint32);
begin
    if not scanStarted then cacheBudget := bytes;
end;

procedure CollectVolume(key : PChar; data : void; unused : void);
var
    obj : PVFSObject;
    volume : PStorage_Volume;
    source, current, previous : PSource;
    directory : PChar;
begin
    obj := PVFSObject(data);
    if obj = nil then Exit;
    if obj^.ObjectType <> otDRIVE then Exit;
    volume := PStorage_Volume(obj^.Reference);
    if volume = nil then Exit;
    if (volume^.device = nil) or (volume^.filesystem = nil) then Exit;

    source := PSource(kalloc(SizeOf(TSource)));
    source^.Name := stringCopy(key);
    directory := stringConcat('/disk/', key);
    source^.Path := stringConcat(directory, '/sys/asuro.db');
    if (volume^.isBootDrive or volume^.device^.isBootDevice) and
       (PathValid(source^.Path) <> pvFile) then begin
        kfree(void(source^.Path));
        source^.Path := stringConcat(directory, '/sys/asuro.db.cbor');
    end;
    kfree(void(directory));
    source^.Writable := volume^.device^.writable and
                        (volume^.filesystem^.writeOffsetCallback <> nil) and
                        (volume^.filesystem^.readOffsetCallback <> nil);
    source^.CanRead := volume^.filesystem^.readOffsetCallback <> nil;

    previous := nil;
    current := sources;
    while current <> nil do begin
        if stringCompare(source^.Name, current^.Name) < 0 then Break;
        previous := current;
        current := current^.Next;
    end;
    source^.Next := current;
    if previous = nil then sources := source
    else previous^.Next := source;
end;

function ReadHeader(var reader : TReader; var head : TCBORHead) : Boolean;
var
    offset : SizeUInt;
begin
    Result := False;
    if reader.Position >= reader.Size then Exit;
    if (reader.Position < reader.BufferStart) or
       (reader.Position - reader.BufferStart >= reader.BufferLength) or
       (reader.BufferLength - (reader.Position - reader.BufferStart) < 9) then begin
        reader.BufferStart := reader.Position;
        reader.BufferLength := ReadFile(reader.Handle, reader.Position,
                                       @reader.Buffer[0], SizeOf(reader.Buffer));
    end;
    offset := reader.Position - reader.BufferStart;
    if ReadHead(@reader.Buffer[0], reader.BufferLength, offset, head) <> cborOK then Exit;
    reader.Position := reader.BufferStart + offset;
    Result := True;
end;

function ReadName(var reader : TReader; var name : PChar) : Boolean;
var
    bytes : array[0..263] of Byte;
    head : TCBORHead;
    start, size, i : uint32;
    offset, length : SizeUInt;
    data : PUInt8;
    kind : TCBORKind;
begin
    Result := False;
    name := nil;
    start := reader.Position;
    if not ReadHeader(reader, head) then Exit;
    if head.Kind <> cborText then Exit;
    if (head.Argument = 0) or (head.Argument > 255) then Exit;
    if head.Argument > reader.Size - reader.Position then Exit;
    size := reader.Position - start + uint32(head.Argument);
    if ReadFile(reader.Handle, start, @bytes[0], size) <> size then Exit;
    offset := 0;
    if ReadString(@bytes[0], size, offset, data, length, kind) <> cborOK then Exit;
    for i := 0 to length - 1 do
        if (data[i] = 0) or (data[i] = Ord('/')) then Exit;
    name := stringNew(length);
    memcpy(uint32(data), uint32(name), length);
    if stringEquals(name, '.') or stringEquals(name, '..') then begin
        kfree(void(name));
        name := nil;
        Exit;
    end;
    Inc(reader.Position, length);
    Result := True;
end;

procedure FreeNodes(node : PNode);
var
    next : PNode;
begin
    while node <> nil do begin
        next := node^.Next;
        FreeNodes(node^.Children);
        if node^.Data <> nil then begin
            Dec(cachedBytes, node^.Length);
            kfree(void(node^.Data));
        end;
        ReleaseOverride(node^.OverrideValue);
        kfree(void(node^.Name));
        kfree(void(node));
        node := next;
    end;
end;

procedure ReleaseRegistryState(handle : void);
var
    source, next : PSource;
begin
    mounted := false;
    FreeNodes(root);
    root := nil;

    source := fallbackSources;
    while source <> nil do begin
        next := source^.Next;
        kfree(void(source));
        source := next;
    end;
    fallbackSources := nil;

    source := sources;
    while source <> nil do begin
        next := source^.Next;
        kfree(void(source^.Name));
        kfree(void(source^.Path));
        kfree(void(source));
        source := next;
    end;
    sources := nil;
    writeSource := nil;
    if primarySavePath <> nil then kfree(void(primarySavePath));
    if recoverySavePath <> nil then kfree(void(recoverySavePath));
    if saveDirectory <> nil then kfree(void(saveDirectory));
    primarySavePath := nil;
    recoverySavePath := nil;
    saveDirectory := nil;
    cachedBytes := 0;
    savedGeneration := 0;
    nextIdentity := 0;
    changeVersion := 1;
    recoveryPending := false;
    saveBlocked := false;
    scanStarted := false;
    scanComplete := false;
end;

function FindNode(list : PNode; name : PChar) : PNode;
begin
    while list <> nil do begin
        if stringEquals(list^.Name, name) then Break;
        list := list^.Next;
    end;
    Result := list;
end;

function HasTypeSuffix(name : PChar) : Boolean;
var
    valueType : uint8;
begin
    Result := True;
    for valueType := REGISTRY_UINT32 to REGISTRY_BOOLEAN do
        if stringEndsWith(name, TypeSuffix(valueType)) then Exit;
    Result := False;
end;

function ScalarSize(valueType : uint8) : uint32;
begin
    case valueType of
        REGISTRY_UINT8, REGISTRY_INT8, REGISTRY_BOOLEAN:
            Result := 1;
        REGISTRY_UINT16, REGISTRY_INT16:
            Result := 2;
        REGISTRY_UINT32, REGISTRY_INT32, REGISTRY_FLOAT32:
            Result := 4;
        REGISTRY_UINT64, REGISTRY_INT64, REGISTRY_FLOAT64:
            Result := 8;
    else
        Result := 0;
    end;
end;

function ReadScalar(node : PNode; const head : TCBORHead) : Boolean;
var
    limit : QWord;
begin
    Result := False;
    node^.Length := ScalarSize(node^.ValueType);
    if node^.Length = 0 then Exit;
    case node^.ValueType of
        REGISTRY_UINT8, REGISTRY_UINT16, REGISTRY_UINT32, REGISTRY_UINT64:
            begin
                if head.Kind <> cborUnsigned then Exit;
                limit := High(QWord) shr (64 - 8 * node^.Length);
                if head.Argument > limit then Exit;
                node^.Scalar := head.Argument;
            end;
        REGISTRY_INT8, REGISTRY_INT16, REGISTRY_INT32, REGISTRY_INT64:
            begin
                if not (head.Kind in [cborUnsigned, cborNegative]) then Exit;
                limit := High(QWord) shr (65 - 8 * node^.Length);
                if head.Argument > limit then Exit;
                if head.Kind = cborNegative then node^.Scalar := not head.Argument
                else node^.Scalar := head.Argument;
            end;
        REGISTRY_FLOAT32:
            begin
                if head.Kind <> cborFloat32 then Exit;
                node^.Scalar := head.Argument;
            end;
        REGISTRY_FLOAT64:
            begin
                if head.Kind <> cborFloat64 then Exit;
                node^.Scalar := head.Argument;
            end;
        REGISTRY_BOOLEAN:
            begin
                if not (head.Kind in [cborFalse, cborTrue]) then Exit;
                node^.Scalar := Ord(head.Kind = cborTrue);
            end;
    end;
    Result := True;
end;

function CheckText(var reader : TReader; length : uint32) : Boolean;
var
    bytes : array[0..511] of uint8;
    position, remaining, size : uint32;
begin
    Result := False;
    position := reader.Position;
    remaining := length;
    while remaining <> 0 do begin
        size := remaining;
        if size > SizeOf(bytes) then size := SizeOf(bytes);
        if ReadFile(reader.Handle, position, @bytes[0], size) <> size then Exit;
        if size < remaining then begin
            { Re-read the last code point with the next block. }
            Dec(size);
            while (size > 0) and ((bytes[size] and $C0) = $80) do Dec(size);
            if size = 0 then Exit;
        end;
        if not ValidUTF8(@bytes[0], size) then Exit;
        Inc(position, size);
        Dec(remaining, size);
    end;
    Result := True;
end;

function ReadLeaf(
    var reader : TReader;
    source : PSource;
    node : PNode;
    head : TCBORHead
) : Boolean;
begin
    Result := False;
    if head.Kind = cborTag then begin
        if (head.Argument <= REGISTRY_TAG_BASE) or
           (head.Argument > REGISTRY_TAG_BASE + REGISTRY_BOOLEAN) then Exit;
        node^.ValueType := uint8(head.Argument - REGISTRY_TAG_BASE);
        if not ReadHeader(reader, head) then Exit;
        if node^.ValueType <> REGISTRY_TEXT then begin
            Result := ReadScalar(node, head);
            Exit;
        end;
        if head.Kind <> cborText then Exit;
    end else begin
        if head.Kind <> cborBytes then Exit;
        node^.ValueType := REGISTRY_BYTES;
    end;

    if head.Argument > reader.Size - reader.Position then Exit;
    node^.Length := uint32(head.Argument);
    if node^.ValueType = REGISTRY_TEXT then
        if not CheckText(reader, node^.Length) then Exit;
    node^.Source := source;
    node^.Offset := reader.Position;
    Inc(reader.Position, node^.Length);
    Result := True;
end;

function ReadMap(var reader : TReader; source : PSource; count : QWord;
                 depth : uint32; var nodes : PNode) : Boolean;
var
    head : TCBORHead;
    node : PNode;
    name : PChar;
begin
    Result := False;
    if depth > CBOR_MAX_DEPTH then Exit;
    if count > (reader.Size - reader.Position) div 3 then Exit;
    while count <> 0 do begin
        if not ReadName(reader, name) then Exit;
        if FindNode(nodes, name) <> nil then begin
            kfree(void(name));
            Exit;
        end;
        node := PNode(kalloc(SizeOf(TNode)));
        if node = nil then begin
            kfree(void(name));
            Exit;
        end;
        memset(uint32(node), 0, SizeOf(TNode));
        node^.Name := name;
        node^.Next := nodes;
        nodes := node;

        if not ReadHeader(reader, head) then Exit;
        if (head.Kind = cborTag) and (head.Argument = REGISTRY_DELETED_TAG) then begin
            if HasTypeSuffix(node^.Name) or not ReadHeader(reader, head) or (head.Kind <> cborNull) then Exit;
            node^.Deleted := True;
            Dec(count);
            Continue;
        end;
        if (head.Kind = cborTag) and (head.Argument = REGISTRY_REPLACEMENT_DIRECTORY_TAG) then begin
            if not ReadHeader(reader, head) or (head.Kind <> cborMap) then Exit;
            node^.ReplaceDirectory := True;
        end;
        case head.Kind of
            cborMap: begin
                if HasTypeSuffix(node^.Name) then Exit;
                node^.IsDirectory := True;
                if not ReadMap(reader, source, head.Argument, depth + 1, node^.Children) then Exit;
            end;
        else
            if not ReadLeaf(reader, source, node, head) then Exit;
            if (node^.ValueType = REGISTRY_BYTES) and HasTypeSuffix(node^.Name) then Exit;
        end;
        Dec(count);
    end;
    Result := True;
end;

{ Higher priority values replace lower priority values. Two maps merge. }
procedure Merge(var list : PNode; incoming : PNode);
var
    link : ^PNode;
    old, next : PNode;
begin
    while incoming <> nil do begin
        next := incoming^.Next;
        link := @list;
        while link^ <> nil do begin
            if stringEquals(link^^.Name, incoming^.Name) then Break;
            link := @link^^.Next;
        end;
        old := link^;
        if old = nil then begin
            incoming^.Next := nil;
            link^ := incoming;
        end else if old^.IsDirectory and incoming^.IsDirectory and not incoming^.ReplaceDirectory then begin
            Merge(old^.Children, incoming^.Children);
            if incoming^.PersistVersion <> 0 then old^.PersistVersion := incoming^.PersistVersion;
            incoming^.Children := nil;
            incoming^.Next := nil;
            FreeNodes(incoming);
        end else begin
            incoming^.Next := old^.Next;
            link^ := incoming;
            old^.Next := nil;
            FreeNodes(old);
        end;
        incoming := next;
    end;
end;

function LoadSource(source : PSource) : Boolean;
var
    reader : TReader;
    head : TCBORHead;
    error : TError;
    nodes : PNode;
    generation : QWord;
begin
    Result := False;
    if PathValid(source^.Path) <> pvFile then Exit;
    if not source^.CanRead then begin
        io.syslog.logln('registry', 'Database filesystem lacks offset reads.');
        Exit;
    end;
    reader.Handle := OpenFile(source^.Path, omRead, @error);
    if reader.Handle = 0 then Exit;
    reader.Size := FileSizeFromHandle(reader.Handle);
    reader.Position := 0;
    reader.BufferStart := 0;
    reader.BufferLength := 0;
    nodes := nil;
    if ReadHeader(reader, head) then begin
        if head.Kind = cborMap then
            Result := ReadMap(reader, source, head.Argument, 1, nodes)
        else if (head.Kind = cborArray) and (head.Argument = 3) and
                ReadHeader(reader, head) and (head.Kind = cborUnsigned) then begin
            generation := head.Argument;
            if ReadHeader(reader, head) and (head.Kind = cborMap) then
                Result := ReadMap(reader, source, head.Argument, 1, nodes) and
                          ReadHeader(reader, head) and (head.Kind = cborUnsigned) and
                          (head.Argument = generation);
        end;
        Result := Result and (reader.Position = reader.Size);
    end;
    CloseFile(reader.Handle);
    if Result then Merge(root, nodes)
    else begin
        FreeNodes(nodes);
        io.syslog.logln('registry', 'Invalid registry database ignored.');
    end;
end;

function ReadBacking(node : PNode; offset : uint32; buffer : PUInt8;
                     length : uint32) : uint32;
var
    handle : TFileHandle;
    error : TError;
begin
    Result := 0;
    handle := OpenFile(node^.Source^.Path, omRead, @error);
    if handle = 0 then Exit;
    Result := ReadFile(handle, node^.Offset + offset, buffer, length);
    CloseFile(handle);
end;

function RetainOverride(node : PNode) : POverride;
var
    flags : uint32;
begin
    asm
        pushfd
        cli
        pop flags
    end;
    Result := node^.OverrideValue;
    if Result <> nil then Inc(Result^.References);
    asm
        push flags
        popfd
    end;
end;

procedure ReleaseOverride(value : POverride);
var
    flags : uint32;
    release : Boolean;
begin
    if value = nil then Exit;
    asm
        pushfd
        cli
        pop flags
    end;
    Dec(value^.References);
    release := value^.References = 0;
    if release then Dec(overrideBytes, value^.Length + SizeOf(TOverride));
    asm
        push flags
        popfd
    end;
    if release then kfree(void(value));
end;

function ReadNode(data : Pointer; offset : uint32; buffer : PUInt8;
                  length : uint32) : uint32;
var
    node : PNode;
    value : POverride;
    size, i : uint32;
begin
    Result := 0;
    node := PNode(data);
    value := RetainOverride(node);
    if value <> nil then size := value^.Length
    else size := node^.Length;
    if (offset >= size) or (length = 0) then begin
        ReleaseOverride(value);
        Exit;
    end;
    if length > size - offset then length := size - offset;
    if value <> nil then begin
        memcpy(uint32(value^.Bytes + offset), uint32(buffer), length);
        ReleaseOverride(value);
    end else if node^.Source = nil then begin
        for i := 0 to length - 1 do
            buffer[i] := uint8((node^.Scalar shr (8 * (offset + i))) and $FF);
    end else if node^.Data <> nil then
        memcpy(uint32(node^.Data + offset), uint32(buffer), length)
    else begin
        Result := ReadBacking(node, offset, buffer, length);
        Exit;
    end;
    Result := length;
end;

function PrepareOverride(node : PNode; buffer : PUInt8;
                         length : uint32) : POverride;
var
    value : POverride;
    valueType : uint8;
    allocation, flags : uint32;
    reserved : Boolean;
begin
    Result := nil;
    if (node = nil) or (buffer = nil) then Exit;
    valueType := node^.ValueType;
    case valueType of
        REGISTRY_TEXT:
            if not ValidUTF8(buffer, length) then Exit;
        REGISTRY_UINT32..REGISTRY_FLOAT64:
            if length <> ScalarSize(valueType) then Exit;
        REGISTRY_BOOLEAN:
            begin
                if length <> 1 then Exit;
                if buffer[0] > 1 then Exit;
            end;
    else
        if valueType <> REGISTRY_BYTES then Exit;
    end;
    if length > High(uint32) - SizeOf(TOverride) then Exit;
    allocation := length + SizeOf(TOverride);
    asm
        pushfd
        cli
        pop flags
    end;
    reserved := allocation <= cacheBudget - overrideBytes;
    if reserved then Inc(overrideBytes, allocation);
    asm
        push flags
        popfd
    end;
    if not reserved then Exit;

    value := POverride(kalloc(allocation));
    if value = nil then begin
        asm
            pushfd
            cli
            pop flags
        end;
        Dec(overrideBytes, allocation);
        asm
            push flags
            popfd
        end;
        Exit;
    end;
    value^.References := 1;
    value^.Length := length;
    value^.Bytes := PUInt8(uint32(value) + SizeOf(TOverride));
    if length <> 0 then memcpy(uint32(buffer), uint32(value^.Bytes), length);

    Result := value;
end;

function WriteNode(data : Pointer; offset : uint32; buffer : PUInt8;
                   length : uint32) : uint32;
var
    node : PNode;
    value, previous : POverride;
    flags : uint32;
begin
    Result := 0;
    if offset <> 0 then Exit;
    node := PNode(data);
    value := PrepareOverride(node, buffer, length);
    if value = nil then Exit;

    asm
        pushfd
        cli
        pop flags
    end;
    previous := node^.OverrideValue;
    node^.OverrideValue := value;
    MarkChanged(node);
    asm
        push flags
        popfd
    end;
    ReleaseOverride(previous);
    Result := length;
end;

function FindKeyPath(first : PNode; path : PChar) : PNode;
var
    copy, name, cursor : PChar;
    node, nodes : PNode;
begin
    Result := nil;
    if (path = nil) or (path^ = #0) then Exit;
    copy := stringCopy(path);
    name := copy;
    cursor := copy;
    nodes := first;
    while True do begin
        while (cursor^ <> #0) and (cursor^ <> '/') do Inc(cursor);
        if cursor^ = #0 then begin
            Result := FindNode(nodes, name);
            if (Result <> nil) and Result^.Deleted then Result := nil;
            Break;
        end;
        cursor^ := #0;
        node := FindNode(nodes, name);
        if (node = nil) or node^.Deleted or not node^.IsDirectory then Break;
        nodes := node^.Children;
        Inc(cursor);
        name := cursor;
    end;
    kfree(void(copy));
end;

function ApplyChangesTo(nodes : PNode; changes : PRegistryChange) : Boolean;
type
    PPreparedChange = ^TPreparedChange;
    TPreparedChange = record
        Next : PPreparedChange;
        Node : PNode;
        Value : POverride;
    end;
var
    prepared, entry : PPreparedChange;
    node : PNode;
    value, previous : POverride;
    flags : uint32;
begin
    Result := false;
    prepared := nil;
    while changes <> nil do begin
        node := FindKeyPath(nodes, changes^.Path);
        if (node = nil) or node^.IsDirectory or (node^.ValueType <> changes^.Kind) then Break;
        entry := prepared;
        while (entry <> nil) and (entry^.Node <> node) do entry := entry^.Next;
        if entry <> nil then Break;
        value := PrepareOverride(node, changes^.Bytes, changes^.Length);
        if value = nil then Break;
        entry := PPreparedChange(kalloc(SizeOf(TPreparedChange)));
        if entry = nil then begin
            ReleaseOverride(value);
            Break;
        end;
        entry^.Next := prepared;
        entry^.Node := node;
        entry^.Value := value;
        prepared := entry;
        changes := changes^.Next;
    end;

    if changes = nil then begin
        asm
            pushfd
            cli
            pop flags
        end;
        entry := prepared;
        while entry <> nil do begin
            previous := entry^.Node^.OverrideValue;
            entry^.Node^.OverrideValue := entry^.Value;
            MarkChanged(entry^.Node);
            entry^.Value := previous;
            entry := entry^.Next;
        end;
        asm
            push flags
            popfd
        end;
        Result := true;
    end;
    while prepared <> nil do begin
        entry := prepared;
        prepared := entry^.Next;
        ReleaseOverride(entry^.Value);
        kfree(void(entry));
    end;
end;

function ApplyChanges(changes : PRegistryChange) : Boolean;
begin
    Result := scanComplete and ApplyChangesTo(root, changes);
end;

function NodeSize(data : Pointer) : uint32;
var
    node : PNode;
    value : POverride;
begin
    node := PNode(data);
    value := RetainOverride(node);
    if value <> nil then Result := value^.Length
    else Result := node^.Length;
    ReleaseOverride(value);
end;

procedure CacheValues(nodes : PNode);
begin
    while nodes <> nil do begin
        if nodes^.Deleted then begin
            nodes := nodes^.Next;
            Continue;
        end;
        if nodes^.IsDirectory then CacheValues(nodes^.Children)
        else if (nodes^.Source <> nil) and (nodes^.Length <> 0) and
                (nodes^.Length <= cacheBudget - cachedBytes) then begin
            nodes^.Data := PUInt8(kalloc(nodes^.Length));
            if ReadBacking(nodes, 0, nodes^.Data, nodes^.Length) = nodes^.Length then
                Inc(cachedBytes, nodes^.Length)
            else begin
                kfree(void(nodes^.Data));
                nodes^.Data := nil;
            end;
        end;
        nodes := nodes^.Next;
    end;
end;

function ResolveRegistryParent(path : PChar; directory : Boolean; var list : PPNode; var name : PChar) : TError;
var
    segment, separator : PChar;
    length, depth : uint32;
    node : PNode;
begin
    Result := eInvalidPath;
    if path = nil then Exit;
    list := @root;
    segment := path;
    depth := 0;
    repeat
        Inc(depth);
        if (depth > CBOR_MAX_DEPTH) or (directory and (depth = CBOR_MAX_DEPTH)) then Exit;
        separator := segment;
        while (separator^ <> #0) and (separator^ <> '/') do Inc(separator);
        length := uint32(separator) - uint32(segment);
        if (length = 0) or (length > 255) then Exit;
        name := stringNew(length);
        if name = nil then Exit(eOutOfMemory);
        memcpy(uint32(segment), uint32(name), length);
        if (length = 0) or (length > 255) or HasTypeSuffix(name)
            or stringEquals(name, '.') or stringEquals(name, '..')
            or not ValidUTF8(PUInt8(name), length) then begin
            kfree(void(name));
            Exit;
        end;
        node := FindNode(list^, name);
        if separator^ = #0 then Exit(eNone);
        kfree(void(name));
        if (node = nil) or node^.Deleted or not node^.IsDirectory then Exit(eDirectoryDoesNotExist);
        list := @node^.Children;
        Inc(separator);
        segment := separator;
    until False;
end;

function ResolveNewPath(path : PChar; directory : Boolean; var list : PPNode; var name : PChar) : TError;
var
    existing : PNode;

begin
    Result := ResolveRegistryParent(path, directory, list, name);
    if Result <> eNone then Exit;
    existing := FindNode(list^, name);
    if (existing <> nil) and not existing^.Deleted then begin
        kfree(void(name));
        Result := eAlreadyExists;
    end;
end;

procedure InsertRegistryNode(list : PPNode; node : PNode);
var
    link : PPNode;
    old  : PNode;

begin
    link := list;
    while link^ <> nil do begin
        if stringEquals(link^^.Name, node^.Name) then Break;
        link := @link^^.Next;
    end;
    old := link^;
    if old = nil then begin
        node^.Next := list^;
        list^ := node;
    end else begin
        if node^.IsDirectory then node^.ReplaceDirectory := True;
        node^.Next := old^.Next;
        link^ := node;
        old^.Next := nil;
        FreeNodes(old);
    end;
end;

function CreateRegistryDirectory(path : PChar) : TError;
var
    list : PPNode;
    node : PNode;
    name : PChar;
    flags : uint32;
begin
    if not mounted then Exit(eDeviceNotReady);
    asm
        pushfd
        cli
        pop flags
    end;
    Result := ResolveNewPath(path, True, list, name);
    if Result = eNone then begin
        node := PNode(kalloc(SizeOf(TNode)));
        if node = nil then begin
            kfree(void(name));
            Result := eOutOfMemory;
        end else begin
            memset(uint32(node), 0, SizeOf(TNode));
            node^.Name := name;
            node^.IsDirectory := True;
            InsertRegistryNode(list, node);
            MarkChanged(node);
        end;
    end;
    asm
        push flags
        popfd
    end;
end;

function ListKeys(path : PChar; visit : TRegistryEntryVisitor;
                  context : Pointer) : TError;
var
    node : PNode;
begin
    if not mounted then Exit(eDeviceNotReady);
    if (path = nil) or (path^ = #0) then node := root
    else begin
        node := FindKeyPath(root, path);
        if (node = nil) or not node^.IsDirectory then Exit(eDirectoryDoesNotExist);
        node := node^.Children;
    end;
    while node <> nil do begin
        if not node^.Deleted then visit(node^.Name, node^.IsDirectory, node^.ValueType, NodeSize(node), context);
        node := node^.Next;
    end;
    Result := eNone;
end;

function FindTypedKey(path : PChar; kind : uint8) : PNode;
begin
    Result := nil;
    if not mounted then Exit;
    Result := FindKeyPath(root, path);
    if Result <> nil then
        if Result^.IsDirectory or (Result^.ValueType <> kind) then Result := nil;
end;

function LookupKey(path : PChar; kind : uint8; var length : uint32) : Boolean;
var
    node : PNode;
begin
    length := 0;
    node := FindTypedKey(path, kind);
    Result := node <> nil;
    if Result then length := NodeSize(node);
end;

function ReadKey(path : PChar; kind : uint8; offset : uint32;
                 buffer : PUInt8; length : uint32) : uint32;
var
    node : PNode;
begin
    node := FindTypedKey(path, kind);
    if node = nil then Exit(0);
    Result := ReadNode(node, offset, buffer, length);
end;

function ReplaceKey(path : PChar; kind : uint8; buffer : PUInt8;
                    length : uint32) : uint32;
var
    node : PNode;
begin
    node := FindTypedKey(path, kind);
    if node = nil then Exit(0);
    Result := WriteNode(node, 0, buffer, length);
end;

function CanCreateKey(path : PChar) : Boolean;
var
    list : PPNode;
    name : PChar;
begin
    Result := mounted and (ResolveNewPath(path, False, list, name) = eNone);
    if Result then kfree(void(name));
end;

function CreateKey(path : PChar; kind : uint8; buffer : PUInt8;
                   length : uint32) : Boolean;
var
    list : PPNode;
    name : PChar;
    node : PNode;
    value : POverride;
    flags : uint32;
begin
    Result := False;
    if not mounted then Exit;
    node := PNode(kalloc(SizeOf(TNode)));
    if node = nil then Exit;
    memset(uint32(node), 0, SizeOf(TNode));
    node^.ValueType := kind;
    value := PrepareOverride(node, buffer, length);
    if value = nil then begin
        kfree(void(node));
        Exit;
    end;

    asm
        pushfd
        cli
        pop flags
    end;
    if ResolveNewPath(path, False, list, name) = eNone then begin
        node^.Name := name;
        node^.OverrideValue := value;
        InsertRegistryNode(list, node);
        MarkChanged(node);
        Result := True;
    end;
    asm
        push flags
        popfd
    end;
    if not Result then begin
        ReleaseOverride(value);
        kfree(void(node));
    end;
end;

function HasLiveChildren(node : PNode) : Boolean;
var
    child : PNode;

begin
    child := node^.Children;
    while child <> nil do begin
        if not child^.Deleted then Exit(True);
        child := child^.Next;
    end;
    Result := False;
end;

function CheckRegistryKind(node : PNode; kind : uint8) : TError;
begin
    if node = nil then Exit(eFileDoesNotExist);
    if kind = 0 then begin
        if not node^.IsDirectory then Exit(eNotADirectory);
    end else if node^.IsDirectory or (node^.ValueType <> kind) then Exit(eInvalidFileName);
    Result := eNone;
end;

function RegistryIdentity(node : PNode) : uint64;
begin
    if node^.Identity = 0 then begin
        Inc(nextIdentity);
        if nextIdentity = 0 then Inc(nextIdentity);
        node^.Identity := nextIdentity;
    end;
    Result := node^.Identity;
end;

function DeleteRegistryObject(path : PChar; kind : uint8; identity : uint64) : TError;
var
    node : PNode;
    name : PChar;
    next : PNode;

begin
    if not mounted then Exit(eDeviceNotReady);
    node := FindKeyPath(root, path);
    if (identity <> 0) and ((node = nil) or (node^.Identity <> identity)) then Exit(eInvalidHandle);
    Result := CheckRegistryKind(node, kind);
    if Result <> eNone then Exit;
    if node^.IsDirectory and HasLiveChildren(node) then Exit(eDirectoryNotEmpty);

    FreeNodes(node^.Children);
    if node^.Data <> nil then begin
        Dec(cachedBytes, node^.Length);
        kfree(void(node^.Data));
    end;
    ReleaseOverride(node^.OverrideValue);
    name := node^.Name;
    next := node^.Next;
    memset(uint32(node), 0, SizeOf(TNode));
    node^.Name := name;
    node^.Next := next;
    node^.Deleted := True;
    MarkChanged(node);
    Result := eNone;
end;

function IsChildPath(parent, path : PChar) : Boolean;
var
    index : uint32;

begin
    index := 0;
    while parent[index] <> #0 do begin
        if parent[index] <> path[index] then Exit(False);
        Inc(index);
    end;
    Result := path[index] = '/';
end;

function RegistryTreeDepth(node : PNode) : uint32;
var
    child : PNode;
    depth : uint32;

begin
    Result := 1;
    if node^.IsDirectory then begin
        Result := 2;
        child := node^.Children;
        while child <> nil do begin
            depth := RegistryTreeDepth(child) + 1;
            if depth > Result then Result := depth;
            child := child^.Next;
        end;
    end;
end;

procedure MarkMovedTree(node : PNode; version : uint32);
var
    child : PNode;

begin
    node^.PersistVersion := version;
    child := node^.Children;
    while child <> nil do begin
        MarkMovedTree(child, version);
        child := child^.Next;
    end;
end;

function RenameRegistryObject(source, destination : PChar; kind : uint8; replace : Boolean; identity : uint64) : TError;
var
    node, existing, marker : PNode;
    sourceList, destList   : PPNode;
    sourceName, destName   : PChar;
    link                   : PPNode;
    depth, index           : uint32;

begin
    if not mounted then Exit(eDeviceNotReady);
    node := FindKeyPath(root, source);
    if (identity <> 0) and ((node = nil) or (node^.Identity <> identity)) then Exit(eInvalidHandle);
    if (node <> nil) and node^.IsDirectory and (kind = REGISTRY_BYTES) then kind := 0;
    Result := CheckRegistryKind(node, kind);
    if Result <> eNone then Exit;
    if (destination = nil) or (destination^ = #0) then Exit(eInvalidPath);
    if stringEquals(source, destination) then Exit(eNone);
    if node^.IsDirectory and IsChildPath(source, destination) then Exit(eInvalidPath);
    depth := 1;
    for index := 0 to stringSize(destination) - 1 do
        if destination[index] = '/' then Inc(depth);
    if (depth - 1) + RegistryTreeDepth(node) > CBOR_MAX_DEPTH then Exit(eInvalidPath);

    Result := ResolveRegistryParent(source, node^.IsDirectory, sourceList, sourceName);
    if Result <> eNone then Exit;
    kfree(void(sourceName));
    Result := ResolveRegistryParent(destination, node^.IsDirectory, destList, destName);
    if Result <> eNone then Exit;
    existing := FindNode(destList^, destName);
    if (existing <> nil) and not existing^.Deleted then begin
        if not replace then Result := eAlreadyExists
        else if existing^.IsDirectory <> node^.IsDirectory then Result := eInvalidArgument
        else if not existing^.IsDirectory and (existing^.ValueType <> node^.ValueType) then Result := eInvalidFileName
        else if existing^.IsDirectory and HasLiveChildren(existing) then Result := eDirectoryNotEmpty;
        if Result <> eNone then begin
            kfree(void(destName));
            Exit;
        end;
    end;
    marker := PNode(kalloc(SizeOf(TNode)));
    if marker = nil then begin
        kfree(void(destName));
        Exit(eOutOfMemory);
    end;
    memset(uint32(marker), 0, SizeOf(TNode));
    link := sourceList;
    while (link^ <> nil) and (link^ <> node) do link := @link^^.Next;
    if link^ = nil then begin
        kfree(void(marker));
        kfree(void(destName));
        Exit(eFileDoesNotExist);
    end;
    marker^.Name := node^.Name;
    marker^.Next := node^.Next;
    marker^.Deleted := True;
    link^ := marker;
    node^.Name := destName;
    node^.Next := nil;
    if node^.IsDirectory then node^.ReplaceDirectory := True;
    MarkChanged(marker);
    MarkMovedTree(node, changeVersion);
    InsertRegistryNode(destList, node);
    Result := eNone;
end;

type
    TSnapshotWriter = record
        Handle : TFileHandle;
        Position, Used : uint32;
        Failure, Key : PChar;
        Buffer : array[0..1023] of uint8;
    end;

function FlushSnapshotBuffer(var writer : TSnapshotWriter) : Boolean;
var
    written : uint32;
begin
    if writer.Used = 0 then exit(true);
    if writer.Used > High(uint32) - writer.Position then begin
        writer.Failure := 'snapshot exceeds the VFS offset range';
        exit(false);
    end;
    written := WriteFile(writer.Handle, writer.Position, @writer.Buffer[0], writer.Used);
    if written <> writer.Used then begin
        writer.Failure := 'short snapshot write';
        exit(false);
    end;
    Inc(writer.Position, written);
    writer.Used := 0;
    FlushSnapshotBuffer := true;
end;

function SnapshotBytes(var writer : TSnapshotWriter; bytes : PUInt8;
                       length : uint32) : Boolean;
var
    count : uint32;
begin
    while length <> 0 do begin
        count := SizeOf(writer.Buffer) - writer.Used;
        if count > length then count := length;
        memcpy(uint32(bytes), uint32(@writer.Buffer[writer.Used]), count);
        Inc(writer.Used, count);
        Inc(bytes, count);
        Dec(length, count);
        if writer.Used = SizeOf(writer.Buffer) then
            if not FlushSnapshotBuffer(writer) then Exit(False);
    end;
    Result := True;
end;

function SnapshotHead(var writer : TSnapshotWriter; kind : TCBORKind;
                      argument : QWord) : Boolean;
var
    bytes : array[0..8] of uint8;
    length : SizeUInt;
begin
    length := 0;
    if WriteHead(@bytes[0], SizeOf(bytes), length, MakeHead(kind, argument)) <> cborOK then begin
        writer.Failure := 'encode CBOR header';
        exit(false);
    end;
    Result := SnapshotBytes(writer, @bytes[0], length);
end;

function SnapshotLeaf(var writer : TSnapshotWriter; node : PNode) : Boolean;
var
    value : POverride;
    kind : TCBORKind;
    argument : QWord;
    length, i, offset, count : uint32;
    bytes : array[0..511] of uint8;
begin
    Result := False;
    value := RetainOverride(node);
    if value = nil then length := node^.Length else length := value^.Length;
    if node^.ValueType <> REGISTRY_BYTES then
        if not SnapshotHead(writer, cborTag, REGISTRY_TAG_BASE + node^.ValueType) then begin
            ReleaseOverride(value);
            Exit;
        end;
    case node^.ValueType of
        REGISTRY_TEXT, REGISTRY_BYTES:
            begin
                kind := cborBytes;
                if node^.ValueType = REGISTRY_TEXT then kind := cborText;
                Result := SnapshotHead(writer, kind, length);
                if Result then begin
                    if value <> nil then Result := SnapshotBytes(writer, value^.Bytes, length)
                    else begin
                        offset := 0;
                        while (offset < length) and Result do begin
                            count := length - offset;
                            if count > SizeOf(bytes) then count := SizeOf(bytes);
                            Result := ReadNode(node, offset, @bytes[0], count) = count;
                            if Result then Result := SnapshotBytes(writer, @bytes[0], count)
                            else writer.Failure := 'read renamed key value';
                            Inc(offset, count);
                        end;
                    end;
                end;
            end;
    else
        argument := 0;
        if (length = 0) or (length > 8) then begin
            ReleaseOverride(value);
            Exit;
        end;
        if value = nil then begin
            if ReadNode(node, 0, @bytes[0], length) <> length then Exit;
        end else memcpy(uint32(value^.Bytes), uint32(@bytes[0]), length);
        for i := 0 to length - 1 do
            argument := argument or (QWord(bytes[i]) shl (8 * i));
        kind := cborUnsigned;
        case node^.ValueType of
            REGISTRY_INT8..REGISTRY_INT64:
                if (bytes[length - 1] and $80) <> 0 then begin
                    kind := cborNegative;
                    argument := (not argument) and (High(QWord) shr (64 - 8 * length));
                end;
            REGISTRY_FLOAT32: kind := cborFloat32;
            REGISTRY_FLOAT64: kind := cborFloat64;
            REGISTRY_BOOLEAN: begin
                if argument = 0 then kind := cborFalse
                else kind := cborTrue;
                argument := 0;
            end;
        end;
        Result := SnapshotHead(writer, kind, argument);
    end;
    ReleaseOverride(value);
end;

function InSnapshot(node : PNode; version : uint32) : Boolean;
var
    child : PNode;
begin
    if (node^.PersistVersion <> 0) and (node^.PersistVersion <= version) then Exit(True);
    child := node^.Children;
    while child <> nil do begin
        if InSnapshot(child, version) then Exit(True);
        child := child^.Next;
    end;
    Result := False;
end;

function SnapshotMap(var writer : TSnapshotWriter; nodes : PNode;
                     version : uint32) : Boolean;
var
    node : PNode;
    count, length : uint32;
begin
    count := 0;
    node := nodes;
    while node <> nil do begin
        if InSnapshot(node, version) then Inc(count);
        node := node^.Next;
    end;
    if not SnapshotHead(writer, cborMap, count) then Exit(False);
    node := nodes;
    while node <> nil do begin
        if InSnapshot(node, version) then begin
            writer.Key := node^.Name;
            length := stringSize(node^.Name);
            if not SnapshotHead(writer, cborText, length) or
                not SnapshotBytes(writer, PUInt8(node^.Name), length) then Exit(False);
            if node^.Deleted then begin
                if not SnapshotHead(writer, cborTag, REGISTRY_DELETED_TAG) or not SnapshotHead(writer, cborNull, 0) then Exit(False);
            end else if node^.IsDirectory then begin
                if node^.ReplaceDirectory and not SnapshotHead(writer, cborTag, REGISTRY_REPLACEMENT_DIRECTORY_TAG) then Exit(False);
                if not SnapshotMap(writer, node^.Children, version) then Exit(False);
            end else if not SnapshotLeaf(writer, node) then Exit(False);
        end;
        node := node^.Next;
    end;
    Result := True;
end;

function MaterializeSnapshot(node : PNode) : Boolean;
var
    bytes : PUInt8;
    length : uint32;
begin
    while node <> nil do begin
        node^.PersistVersion := 1;
        if node^.Deleted then begin
            node := node^.Next;
            Continue;
        end;
        if node^.IsDirectory then begin
            if not MaterializeSnapshot(node^.Children) then Exit(False);
        end else begin
            length := node^.Length;
            if length > cacheBudget - overrideBytes then Exit(False);
            bytes := PUInt8(kalloc(length + 1));
            if ReadNode(node, 0, bytes, length) = length then
                node^.OverrideValue := PrepareOverride(node, bytes, length);
            kfree(void(bytes));
            if node^.OverrideValue = nil then Exit(False);
            node^.Source := nil;
        end;
        node := node^.Next;
    end;
    Result := True;
end;

function ReadSave(path : PChar; allowMap, legacy : Boolean; var nodes : PNode;
                  var generation : QWord) : Boolean;
var
    source : TSource;
    reader : TReader;
    head : TCBORHead;
    error : TError;
    framed : Boolean;
begin
    Result := False;
    generation := 0;
    nodes := nil;
    reader.Handle := OpenFile(path, omRead, @error);
    if reader.Handle = 0 then Exit;
    reader.Size := FileSizeFromHandle(reader.Handle);
    reader.Position := 0;
    reader.BufferStart := 0;
    reader.BufferLength := 0;
    source.Path := path;
    if ReadHeader(reader, head) then begin
        if allowMap and (head.Kind = cborMap) then
            Result := ReadMap(reader, @source, head.Argument, 1, nodes)
        else if (head.Kind = cborArray) and
                ((head.Argument = 3) or (legacy and (head.Argument = 2))) then begin
            framed := head.Argument = 3;
            if ReadHeader(reader, head) and (head.Kind = cborUnsigned) then begin
                generation := head.Argument;
                Result := (generation <> 0) and ReadHeader(reader, head) and
                          (head.Kind = cborMap) and
                          ReadMap(reader, @source, head.Argument, 1, nodes);
                if Result and framed then
                    Result := ReadHeader(reader, head) and (head.Kind = cborUnsigned)
                              and (head.Argument = generation);
            end;
        end;
        Result := Result and (reader.Position = reader.Size) and MaterializeSnapshot(nodes);
    end;
    CloseFile(reader.Handle);
    if not Result then begin
        FreeNodes(nodes);
        nodes := nil;
    end;
end;

function ReadGeneration(path : PChar; legacy : Boolean) : QWord;
var
    reader : TReader;
    head : TCBORHead;
    error : TError;
begin
    Result := 0;
    reader.Handle := OpenFile(path, omRead, @error);
    if reader.Handle = 0 then Exit;
    reader.Size := FileSizeFromHandle(reader.Handle);
    reader.Position := 0;
    reader.BufferStart := 0;
    reader.BufferLength := 0;
    if ReadHeader(reader, head) and (head.Kind = cborArray) and
       ((head.Argument = 3) or (legacy and (head.Argument = 2))) and
        ReadHeader(reader, head) and (head.Kind = cborUnsigned) then
        Result := head.Argument;
    CloseFile(reader.Handle);
end;

function RestoreLegacy(prefix : PChar) : Boolean;
const
    FILES : array[0..3] of PChar =
        ('asuroa.cbr', 'asurob.cbr', 'asuro-save-a.cbor', 'asuro-save-b.cbor');
var
    paths : array[0..3] of PChar;
    generations : array[0..3] of QWord;
    best, i : uint32;
    nodes : PNode;
begin
    for i := Low(FILES) to High(FILES) do begin
        paths[i] := stringConcat(prefix, FILES[i]);
        generations[i] := ReadGeneration(paths[i], True);
    end;
    Result := False;
    repeat
        best := Low(FILES);
        for i := Low(FILES) + 1 to High(FILES) do
            if generations[i] > generations[best] then best := i;
        if generations[best] = 0 then Break;
        Result := ReadSave(paths[best], False, True, nodes, savedGeneration);
        if Result then Merge(root, nodes)
        else generations[best] := 0;
    until Result;
    if not Result then savedGeneration := 0;
    for i := Low(FILES) to High(FILES) do kfree(void(paths[i]));
end;

function RestoreWritable(path : PChar; allowMap : Boolean) : Boolean;
var
    nodes : PNode;
    source : PSource;
begin
    Result := ReadSave(path, allowMap, False, nodes, savedGeneration);
    if Result then begin
        Merge(root, nodes);
        Exit;
    end;

    { Preserve a valid database that is too large to materialize. }
    if PathValid(path) <> pvFile then Exit;
    source := PSource(kalloc(SizeOf(TSource)));
    source^.Path := path;
    source^.CanRead := True;
    Result := LoadSource(source);
    if Result then begin
        source^.Next := fallbackSources;
        fallbackSources := source;
        saveBlocked := True;
        savedGeneration := ReadGeneration(path, False);
        io.syslog.logln('registry', 'Writable database exceeds the save budget.');
    end else
        kfree(void(source));
end;

function RestoreSnapshot : Boolean;
var
    directory, prefix : PChar;
    primaryGeneration, recoveryGeneration : QWord;
begin
    directory := stringConcat('/disk/', writeSource^.Name);
    prefix := stringConcat(directory, '/sys/');
    saveDirectory := stringConcat(directory, '/sys');
    primarySavePath := stringConcat(prefix, 'asuro.db');
    recoverySavePath := stringConcat(prefix, '~asuro.db');
    kfree(void(directory));

    primaryGeneration := ReadGeneration(primarySavePath, False);
    recoveryGeneration := ReadGeneration(recoverySavePath, False);
    Result := False;
    if recoveryGeneration > primaryGeneration then begin
        Result := RestoreWritable(recoverySavePath, False);
        recoveryPending := Result;
    end;
    if not Result then Result := RestoreWritable(primarySavePath, True);
    if not Result and (recoveryGeneration <> 0) and (recoveryGeneration <= primaryGeneration) then begin
        Result := RestoreWritable(recoverySavePath, False);
        recoveryPending := Result;
    end;
    if not Result and not stringEquals(primarySavePath, writeSource^.Path) then
        Result := RestoreWritable(writeSource^.Path, True);
    if not Result then savedGeneration := 0;
    if savedGeneration = 0 then
        if RestoreLegacy(prefix) then Result := True;
    kfree(void(prefix));
end;

function PromoteRecovery : TError;
begin
    if PathValid(primarySavePath) = pvFile then begin
        PromoteRecovery := DeleteFile(primarySavePath, nil);
        if PromoteRecovery <> eNone then exit;
    end;
    PromoteRecovery := RenameFile(recoverySavePath, 'asuro.db', nil);
    if PromoteRecovery = eNone then recoveryPending := False;
end;

function SaveSnapshot(version : uint32; var stage, path, key : PChar) : TError;
var
    writer : TSnapshotWriter;
    error, closeError : TError;
begin
    key := nil;
    stage := 'promote recovery snapshot';
    path := primarySavePath;
    if recoveryPending then begin
        error := PromoteRecovery;
        if error <> eNone then exit(error);
    end;
    stage := 'create save directory';
    path := saveDirectory;
    if PathValid(saveDirectory) <> pvDirectory then begin
        error := CreateDirectory(saveDirectory, nil);
        if error <> eNone then exit(error);
    end;
    stage := 'remove old recovery snapshot';
    path := recoverySavePath;
    if PathValid(recoverySavePath) = pvFile then begin
        error := DeleteFile(recoverySavePath, nil);
        if error <> eNone then exit(error);
    end;
    stage := 'open recovery snapshot';
    writer.Handle := OpenFile(recoverySavePath, omCreate, @error);
    if writer.Handle = 0 then begin
        if error = eNone then error := eIOError;
        exit(error);
    end;
    writer.Position := 0;
    writer.Failure := nil;
    writer.Key := nil;
    writer.Used := 0;
    stage := 'write recovery snapshot';
    error := eIOError;
    if SnapshotHead(writer, cborArray, 3) and
       SnapshotHead(writer, cborUnsigned, savedGeneration + 1) and
       SnapshotMap(writer, root, version) and (changeVersion = version) and
       SnapshotHead(writer, cborUnsigned, savedGeneration + 1) and
       FlushSnapshotBuffer(writer) then error := eNone;
    closeError := CloseFile(writer.Handle);
    if error <> eNone then begin
        if writer.Failure <> nil then stage := writer.Failure;
        key := writer.Key;
        exit(error);
    end;
    if closeError <> eNone then begin
        stage := 'close recovery snapshot';
        exit(closeError);
    end;

    recoveryPending := True;
    Inc(savedGeneration);
    key := nil;
    stage := 'promote recovery snapshot';
    path := primarySavePath;
    SaveSnapshot := PromoteRecovery;
end;

function LoadRegistry : Boolean;
var
    listing : PHashMap;
    source : PSource;
    loaded : Boolean;
begin
    LoadRegistry := false;
    scanStarted := True;
    listing := GetDirectoryListingFrom('/disk', '/');
    if listing = nil then Exit;
    core.ds.hashmap.forEach(listing, @CollectVolume, nil);
    FreeDirectoryListing(listing);

    source := sources;
    while source <> nil do begin
        if source^.Writable then begin
            writeSource := source;
            Break;
        end;
        source := source^.Next;
    end;

    loaded := False;
    source := sources;
    while source <> nil do begin
        if source <> writeSource then
            if LoadSource(source) then loaded := True;
        source := source^.Next;
    end;
    if writeSource <> nil then
        if RestoreSnapshot then loaded := True;
    if not loaded and (writeSource = nil) then begin
        io.syslog.logln('registry', 'No valid registry database found.');
        Exit;
    end;
    CacheValues(root);
    LoadRegistry := true;
end;

function PublishDiscovery : Boolean;
var
    declaration, queue : TFileHandle;
    active : Boolean;
begin
    PublishDiscovery := false;
    if CreateDirectory(EVENT_ENDPOINT, nil) <> eNone then exit;
    declaration := OpenFile('/dev/event/svc.regd/pub/discoveryComplete', omCreate, nil);
    if declaration <> 0 then begin
        active := WriteFile(declaration, 0, PUInt8(PChar('retained')), 8) = 8;
        CloseFile(declaration);
        if active then begin
            queue := OpenFile('/dev/event/svc.regd/queue', omWrite, nil);
            if queue <> 0 then begin
                PublishDiscovery := WriteFile(queue, 0, PUInt8(PChar(DISCOVERY_TOPIC)),
                    stringSize(DISCOVERY_TOPIC)) = stringSize(DISCOVERY_TOPIC);
                CloseFile(queue);
            end;
        end;
    end;
    if not PublishDiscovery then DeleteDirectory(EVENT_ENDPOINT, nil);
end;

procedure CompleteDiscovery;
begin
    scanComplete := true;
    if not PublishDiscovery then
        panic('svc.regd', 'Could not publish registry discovery completion.', nil);
end;

type
    PRegistryListPage = ^TRegistryListPage;
    TRegistryListPage = record
        Output : PUInt8;
        Skip, Used : uint32;
        Full, Oversized : Boolean;
    end;

procedure AppendRegistryEntry(name : PChar; isDirectory : Boolean; kind : uint8;
                             length : uint32; context : Pointer);
var
    page : PRegistryListPage;
    nameLength, entryLength : uint32;
    output : PUInt8;
begin
    page := PRegistryListPage(context);
    if page^.Skip <> 0 then begin
        dec(page^.Skip);
        exit;
    end;
    if page^.Full then exit;
    nameLength := stringSize(name);
    entryLength := 13 + nameLength;
    if entryLength > REGISTRY_REPLY_CAPACITY - page^.Used then begin
        page^.Oversized := page^.Used = 0;
        page^.Full := true;
        exit;
    end;
    output := page^.Output + page^.Used;
    if isDirectory then kind := 0;
    PUInt32(output)^ := kind;
    PUInt32(output + 4)^ := length;
    PUInt32(output + 8)^ := nameLength;
    memcpy(uint32(name), uint32(output + 12), nameLength + 1);
    inc(page^.Used, entryLength);
end;

function ApplyRegistryPayload(payload : PUInt8; length : uint32) : TError;
var
    changes, change : PRegistryChange;
    kind, nameLength, valueLength, entryLength : uint32;
begin
    ApplyRegistryPayload := eInvalidArgument;
    changes := nil;
    while length >= 13 do begin
        kind := PUInt32(payload)^;
        nameLength := PUInt32(payload + 4)^;
        valueLength := PUInt32(payload + 8)^;
        if (kind < REGISTRY_UINT32) or (kind > REGISTRY_BYTES) or (nameLength = 0) or
           (uint64(nameLength) + valueLength + 13 > length) then break;
        if PChar(payload + 12)[nameLength] <> #0 then break;
        if stringSize(PChar(payload + 12)) <> nameLength then break;
        change := PRegistryChange(kalloc(SizeOf(TRegistryChange)));
        if change = nil then begin
            ApplyRegistryPayload := eOutOfMemory;
            break;
        end;
        change^.Path := PChar(payload + 12);
        change^.Kind := uint8(kind);
        change^.Length := valueLength;
        change^.Bytes := payload + 13 + nameLength;
        change^.Next := changes;
        changes := change;
        entryLength := 13 + nameLength + valueLength;
        inc(payload, entryLength);
        dec(length, entryLength);
    end;
    if (length = 0) and ApplyChanges(changes) then ApplyRegistryPayload := eNone;
    while changes <> nil do begin
        change := changes;
        changes := change^.Next;
        kfree(void(change));
    end;
end;

function HandleRegistryMutation(control : TFileHandle; frame : PChar;
                                operation, count : uint32) : TError;
var
    payload : PUInt8;
    length, kind : uint32;
    path : PChar;
    change : TRegistryChange;
    node : PNode;
    identity : uint64;
begin
    if count <= REGISTRY_READ_PATH_OFFSET then exit(eInvalidArgument);
    length := PUInt32(@frame[20])^;
    if length > High(uint32) - REGISTRY_FRAME_SIZE then exit(eInvalidArgument);
    kind := PUInt32(@frame[12])^;
    path := @frame[REGISTRY_READ_PATH_OFFSET];
    identity := PUInt64(@frame[REGISTRY_ID_OFFSET])^;
    payload := PUInt8(kalloc(length + 1));
    if payload = nil then exit(eOutOfMemory);
    HandleRegistryMutation := eInvalidArgument;
    if (length = 0) or (ReadFile(control, REGISTRY_FRAME_SIZE, payload, length) = length) then begin
        if operation = REGISTRY_BATCH then
            HandleRegistryMutation := ApplyRegistryPayload(payload, length)
        else if (kind >= REGISTRY_UINT32) and (kind <= REGISTRY_BYTES) then begin
            if PUInt32(@frame[16])^ <> 0 then begin
                if CreateKey(path, uint8(kind), payload, length) then HandleRegistryMutation := eNone;
            end else begin
                node := FindTypedKey(path, uint8(kind));
                if (node = nil) or ((identity <> 0) and (node^.Identity <> identity)) then HandleRegistryMutation := eInvalidHandle
                else begin
                    change.Next := nil;
                    change.Path := path;
                    change.Kind := uint8(kind);
                    change.Bytes := payload;
                    change.Length := length;
                    if ApplyChanges(@change) then HandleRegistryMutation := eNone;
                end;
            end;
        end;
    end else HandleRegistryMutation := eIOCancelled;
    kfree(void(payload));
end;

function HandleRegistryRename(control : TFileHandle; frame : PChar; count : uint32) : TError;
var
    destination : PChar;
    length      : uint32;
    kind        : uint32;
    flags       : uint32;
    index       : uint32;

begin
    if count <= REGISTRY_READ_PATH_OFFSET + 1 then Exit(eInvalidArgument);
    kind := PUInt32(@frame[12])^;
    flags := PUInt32(@frame[16])^;
    length := PUInt32(@frame[20])^;
    if (kind > REGISTRY_BYTES) or (flags > 1) or (length < 2) or (length > 4097) then Exit(eInvalidArgument);
    destination := PChar(kalloc(length));
    if destination = nil then Exit(eOutOfMemory);
    Result := eInvalidArgument;
    if ReadFile(control, REGISTRY_FRAME_SIZE, PUInt8(destination), length) = length then begin
        index := 0;
        while (index < length) and (destination[index] <> #0) do Inc(index);
        if index = length - 1 then
            Result := RenameRegistryObject(@frame[REGISTRY_READ_PATH_OFFSET], destination, uint8(kind), flags <> 0, PUInt64(@frame[REGISTRY_ID_OFFSET])^);
    end else Result := eIOCancelled;
    kfree(void(destination));
end;

function AppendSnapshot(nodes : PNode; parent : PChar; buffer : PUInt8;
                        capacity : uint32; var used : uint32) : TError;
var
    path, typedPath : PChar;
    kind, pathLength, valueLength : uint32;
    entry : PUInt8;
    status : TError;
begin
    while nodes <> nil do begin
        if nodes^.Deleted then begin
            nodes := nodes^.Next;
            Continue;
        end;
        path := stringConcat(parent, nodes^.Name);
        if nodes^.IsDirectory then begin
            typedPath := stringCopy(path);
            kind := 0;
            valueLength := 0;
        end else begin
            kind := nodes^.ValueType;
            typedPath := stringConcat(path, TypeSuffix(uint8(kind)));
            valueLength := NodeSize(nodes);
        end;
        pathLength := stringSize(typedPath);
        if uint64(used) + 13 + pathLength + valueLength > capacity then
            status := eDirectoryFull
        else begin
            entry := buffer + used;
            PUInt32(entry)^ := kind;
            PUInt32(entry + 4)^ := pathLength;
            PUInt32(entry + 8)^ := valueLength;
            memcpy(uint32(typedPath), uint32(entry + 12), pathLength + 1);
            inc(used, 13 + pathLength + valueLength);
            status := eNone;
            if nodes^.IsDirectory then begin
                kfree(void(typedPath));
                typedPath := stringConcat(path, '/');
                status := AppendSnapshot(nodes^.Children, typedPath, buffer, capacity, used);
            end else if (valueLength <> 0) and
                        (ReadNode(nodes, 0, entry + 13 + pathLength, valueLength) <> valueLength) then
                status := eIOError;
        end;
        kfree(void(typedPath));
        kfree(void(path));
        if status <> eNone then exit(status);
        nodes := nodes^.Next;
    end;
    AppendSnapshot := eNone;
end;

function AppendReadBatch(control : TFileHandle; payloadLength : uint32;
                         buffer : PUInt8; capacity : uint32; var used : uint32) : TError;
var
    payload, entry : PUInt8;
    path, logical : PChar;
    cursor, pathLength, keyLength, valueLength : uint32;
    kind, candidate : uint8;
    suffix : PChar;
    node : PNode;
begin
    if payloadLength > REGISTRY_SNAPSHOT_CAPACITY then exit(eInvalidArgument);
    if payloadLength = 0 then exit(eNone);
    payload := PUInt8(kalloc(payloadLength));
    if payload = nil then exit(eOutOfMemory);
    AppendReadBatch := eIOCancelled;
    if ReadFile(control, REGISTRY_FRAME_SIZE, payload, payloadLength) = payloadLength then begin
        AppendReadBatch := eNone;
        cursor := 0;
        while cursor < payloadLength do begin
            path := PChar(payload + cursor);
            pathLength := 0;
            while (pathLength < payloadLength - cursor) and (path[pathLength] <> #0) do inc(pathLength);
            if pathLength = payloadLength - cursor then begin
                AppendReadBatch := eInvalidArgument;
                break;
            end;
            inc(cursor, pathLength + 1);
            if not stringStartsWith(path, '/cfg/') or (pathLength <= 5) then continue;
            kind := REGISTRY_BYTES;
            keyLength := pathLength - 5;
            for candidate := REGISTRY_UINT32 to REGISTRY_BOOLEAN do begin
                suffix := TypeSuffix(candidate);
                if stringEndsWith(@path[5], suffix) then begin
                    kind := candidate;
                    dec(keyLength, stringSize(suffix));
                    break;
                end;
            end;
            logical := stringSub(@path[5], 0, keyLength);
            node := FindTypedKey(logical, kind);
            kfree(void(logical));
            if node = nil then continue;
            valueLength := NodeSize(node);
            if uint64(used) + 13 + pathLength + valueLength > capacity then begin
                AppendReadBatch := eDirectoryFull;
                break;
            end;
            entry := buffer + used;
            PUInt32(entry)^ := kind;
            PUInt32(entry + 4)^ := pathLength;
            PUInt32(entry + 8)^ := valueLength;
            memcpy(uint32(path), uint32(entry + 12), pathLength + 1);
            if (valueLength <> 0) and
               (ReadNode(node, 0, entry + 13 + pathLength, valueLength) <> valueLength) then begin
                AppendReadBatch := eIOError;
                break;
            end;
            inc(used, 13 + pathLength + valueLength);
        end;
    end;
    kfree(void(payload));
end;

function SendRegistrySnapshot(control : TFileHandle; frame : PChar) : Boolean;
var
    path, base, prefix : PChar;
    node : PNode;
    reply : PUInt8;
    capacity, used : uint32;
    status : TError;
begin
    SendRegistrySnapshot := false;
    capacity := PUInt32(@frame[20])^;
    if capacity > REGISTRY_SNAPSHOT_CAPACITY then exit;
    reply := PUInt8(kalloc(capacity + REGISTRY_HEADER_SIZE));
    if reply = nil then exit;
    path := @frame[REGISTRY_READ_PATH_OFFSET];
    node := FindKeyPath(root, path);
    used := 0;
    if PUInt32(@frame[8])^ = REGISTRY_READ_BATCH then
        status := AppendReadBatch(control, PUInt32(@frame[16])^,
                                  reply + REGISTRY_HEADER_SIZE, capacity, used)
    else begin
        status := eDirectoryDoesNotExist;
        if (node <> nil) and node^.IsDirectory then begin
            base := stringConcat('/cfg/', path);
            prefix := stringConcat(base, '/');
            kfree(void(base));
            status := AppendSnapshot(node^.Children, prefix, reply + REGISTRY_HEADER_SIZE,
                                     capacity, used);
            kfree(void(prefix));
        end;
    end;
    if status <> eNone then used := 0;
    PUInt32(reply)^ := REGISTRY_PROTOCOL;
    PUInt32(reply + 4)^ := PUInt32(@frame[4])^;
    PUInt32(reply + 8)^ := Ord(status);
    SendRegistrySnapshot := WriteFile(control, 0, reply, used + REGISTRY_HEADER_SIZE) =
                            used + REGISTRY_HEADER_SIZE;
    kfree(void(reply));
end;

procedure HandleRegistryRequest(control : TFileHandle; frame : PChar; count : uint32; var savedVersion : uint32);
var
    reply : array[0..REGISTRY_FRAME_SIZE - 1] of Char;
    replyLength, kind, capacity : uint32;
    status : TError;
    exists : Boolean;
    size : uint32;
    offset, expected, transferred : uint32;
    identity : uint64;
    node : PNode;
    stage, savePath, key : PChar;
    version : uint32;
    page : TRegistryListPage;
begin
    if (count < REGISTRY_HEADER_SIZE) or (PUInt32(frame)^ <> REGISTRY_PROTOCOL) then exit;
    replyLength := REGISTRY_HEADER_SIZE;
    status := eInvalidArgument;
    if frame[count - 1] = #0 then begin
        case PUInt32(@frame[8])^ of
            REGISTRY_MKDIR:
                if count > REGISTRY_HEADER_SIZE + 1 then
                    status := CreateRegistryDirectory(@frame[REGISTRY_HEADER_SIZE]);
            REGISTRY_MKDIR_OPEN:
                if count > REGISTRY_READ_PATH_OFFSET + 1 then begin
                    status := CreateRegistryDirectory(@frame[REGISTRY_READ_PATH_OFFSET]);
                    if status = eNone then begin
                        node := FindKeyPath(root, @frame[REGISTRY_READ_PATH_OFFSET]);
                        if node = nil then status := eIOError
                        else begin
                            PUInt64(@reply[REGISTRY_HEADER_SIZE])^ := RegistryIdentity(node);
                            inc(replyLength, SizeOf(uint64));
                        end;
                    end;
                end;
            REGISTRY_READ:
                if count > REGISTRY_READ_PATH_OFFSET + 1 then begin
                    kind := PUInt32(@frame[12])^;
                    capacity := PUInt32(@frame[20])^;
                    offset := PUInt32(@frame[16])^;
                    if (kind >= REGISTRY_UINT32) and (kind <= REGISTRY_BYTES) and (capacity <= REGISTRY_REPLY_CAPACITY) then begin
                        node := FindTypedKey(@frame[REGISTRY_READ_PATH_OFFSET], uint8(kind));
                        identity := PUInt64(@frame[REGISTRY_ID_OFFSET])^;
                        if (identity <> 0) and ((node = nil) or (node^.Identity <> identity)) then status := eInvalidHandle
                        else if node <> nil then begin
                            size := NodeSize(node);
                            expected := 0;
                            if offset < size then begin
                                expected := size - offset;
                                if expected > capacity then expected := capacity;
                            end;
                            transferred := ReadNode(node, offset, PUInt8(@reply[REGISTRY_HEADER_SIZE]), capacity);
                            inc(replyLength, transferred);
                            if transferred = expected then status := eNone else status := eIOError;
                        end else status := eFileDoesNotExist;
                    end;
                end;
            REGISTRY_LOOKUP:
                if count > REGISTRY_READ_PATH_OFFSET + 1 then begin
                    kind := PUInt32(@frame[12])^;
                    if kind <= REGISTRY_BYTES then begin
                        node := FindKeyPath(root, @frame[REGISTRY_READ_PATH_OFFSET]);
                        identity := PUInt64(@frame[REGISTRY_ID_OFFSET])^;
                        exists := CheckRegistryKind(node, uint8(kind)) = eNone;
                        if (identity <> 0) and (not exists or (node^.Identity <> identity)) then status := eInvalidHandle
                        else if exists or ((kind <> 0) and (PUInt32(@frame[16])^ = 1) and
                                      CanCreateKey(@frame[REGISTRY_READ_PATH_OFFSET])) then begin
                            size := 0;
                            identity := 0;
                            if exists then begin
                                if not node^.IsDirectory then size := NodeSize(node);
                                identity := RegistryIdentity(node);
                            end;
                            PUInt32(@reply[REGISTRY_HEADER_SIZE])^ := Ord(exists);
                            PUInt32(@reply[REGISTRY_HEADER_SIZE + 4])^ := size;
                            PUInt64(@reply[REGISTRY_HEADER_SIZE + 8])^ := identity;
                            inc(replyLength, 16);
                            status := eNone;
                        end else status := CheckRegistryKind(node, uint8(kind));
                    end;
                end;
            REGISTRY_SNAPSHOT, REGISTRY_READ_BATCH:
                if count > REGISTRY_READ_PATH_OFFSET then begin
                    if SendRegistrySnapshot(control, frame) then exit;
                    status := eOutOfMemory;
                end;
            REGISTRY_WRITE, REGISTRY_BATCH: begin
                status := HandleRegistryMutation(control, frame, PUInt32(@frame[8])^, count);
                if (status = eNone) and (PUInt32(@frame[8])^ = REGISTRY_WRITE) and (PUInt32(@frame[16])^ <> 0) then begin
                    node := FindTypedKey(@frame[REGISTRY_READ_PATH_OFFSET], uint8(PUInt32(@frame[12])^));
                    if node = nil then status := eIOError
                    else begin
                        PUInt64(@reply[REGISTRY_HEADER_SIZE])^ := RegistryIdentity(node);
                        inc(replyLength, SizeOf(uint64));
                    end;
                end;
            end;
            REGISTRY_DELETE:
                if count > REGISTRY_READ_PATH_OFFSET + 1 then begin
                    kind := PUInt32(@frame[12])^;
                    if kind <= REGISTRY_BYTES then status := DeleteRegistryObject(@frame[REGISTRY_READ_PATH_OFFSET], uint8(kind), PUInt64(@frame[REGISTRY_ID_OFFSET])^);
                end;
            REGISTRY_RENAME:
                status := HandleRegistryRename(control, frame, count);
            REGISTRY_FLUSH:
                if count > REGISTRY_READ_PATH_OFFSET then begin
                    identity := PUInt64(@frame[REGISTRY_ID_OFFSET])^;
                    node := FindKeyPath(root, @frame[REGISTRY_READ_PATH_OFFSET]);
                    if (identity <> 0) and ((node = nil) or (node^.Identity <> identity)) then status := eInvalidHandle
                    else if (writeSource = nil) or saveBlocked then status := eReadOnly
                    else begin
                        version := Revision;
                        status := eNone;
                        if savedVersion <> version then begin
                            status := SaveSnapshot(version, stage, savePath, key);
                            if status = eNone then savedVersion := version;
                        end;
                    end;
                end;
            REGISTRY_LIST:
                if count > REGISTRY_READ_PATH_OFFSET then begin
                    page.Output := PUInt8(@reply[REGISTRY_HEADER_SIZE]);
                    page.Skip := PUInt32(@frame[16])^;
                    page.Used := 0;
                    page.Full := false;
                    page.Oversized := false;
                    identity := PUInt64(@frame[REGISTRY_ID_OFFSET])^;
                    node := FindKeyPath(root, @frame[REGISTRY_READ_PATH_OFFSET]);
                    if (identity <> 0) and ((node = nil) or (node^.Identity <> identity)) then status := eInvalidHandle
                    else status := ListKeys(@frame[REGISTRY_READ_PATH_OFFSET], @AppendRegistryEntry, @page);
                    if page.Oversized then status := eFilenameTooLong;
                    if status = eNone then inc(replyLength, page.Used);
                end;
        end;
    end;
    PUInt32(@reply[0])^ := REGISTRY_PROTOCOL;
    PUInt32(@reply[4])^ := PUInt32(@frame[4])^;
    PUInt32(@reply[8])^ := Ord(status);
    WriteFile(control, 0, PUInt8(@reply[0]), replyLength);
end;

procedure RegistryPump(ctx : PProcessContext; control : TFileHandle; var savedVersion : uint32);
const
    SAVE_DELAY_MS = 1000;
var
    frame : array[0..REGISTRY_FRAME_SIZE - 1] of Char;
    version : uint32;
    observedChange, deadline : uint64;
    status : TError;
    count : uint32;
    canSave : Boolean;
    stage, path, key, lastStage : PChar;
    lastError : TError;
begin
    version := 1;
    observedChange := 0;
    deadline := 0;
    lastStage := nil;
    lastError := eNone;
    canSave := mounted and (writeSource <> nil) and not saveBlocked;
    while not (ctx^.PendingMsg in [smKill, smTerminate]) do begin
        if canSave and (version <> Revision) then begin
            version := Revision;
            deadline := ChangeDeadlineAfter(SAVE_DELAY_MS);
        end;
        status := AwaitChange(control, csObject, observedChange, deadline);
        case status of
            eNone: begin
                count := ReadFile(control, 0, PUInt8(@frame[0]), SizeOf(frame));
                HandleRegistryRequest(control, @frame[0], count, savedVersion);
                if savedVersion = Revision then begin
                    version := savedVersion;
                    deadline := 0;
                end;
            end;
            eIOTimeout: begin
                if version <> Revision then continue;
                status := SaveSnapshot(version, stage, path, key);
                if status = eNone then begin
                    savedVersion := version;
                    io.syslog.logln('registry', 'Database flush complete.');
                    lastStage := nil;
                    lastError := eNone;
                    deadline := 0;
                end else if version = Revision then begin
                    if (stage <> lastStage) or (status <> lastError) then begin
                        io.syslog.log('registry', 'Save failed while attempting to ');
                        io.syslog.writestring(stage);
                        io.syslog.writestring(' at ');
                        io.syslog.writestring(path);
                        if key <> nil then begin
                            io.syslog.writestring(' near key ');
                            io.syslog.writestring(key);
                        end;
                        io.syslog.writestring(' (status ');
                        io.syslog.writeint(Ord(status));
                        io.syslog.writestringln('). Retrying in one second.');
                        lastStage := stage;
                        lastError := status;
                    end;
                    deadline := ChangeDeadlineAfter(SAVE_DELAY_MS);
                end;
            end;
            else break;
        end;
    end;
end;

procedure CollectEnvironmentDefault(name : PChar; isDirectory : Boolean; kind : uint8; length : uint32; context : Pointer);
var
    bytes : POutBuf;
    path  : PChar;
    data  : PChar;
    index : uint32;
    zero  : char;

begin
    if isDirectory or (kind <> REGISTRY_TEXT) or (name = nil) or (length > MAX_ENVIRONMENT_BYTES) then exit;
    index := 0;
    while name[index] <> #0 do begin
        if name[index] = '=' then exit;
        inc(index);
    end;
    if index = 0 then exit;
    bytes := POutBuf(context);
    if (bytes^.len >= MAX_ENVIRONMENT_BYTES) or (length + index + 2 > MAX_ENVIRONMENT_BYTES - bytes^.len) then exit;
    path := stringConcat('asuro/system/environment/', name);
    if path = nil then exit;
    data := PChar(kalloc(length + 1));
    if data <> nil then begin
        if ReadKey(path, REGISTRY_TEXT, 0, PUInt8(data), length) = length then begin
            data[length] := #0;
            if stringSize(data) = length then begin
                zero := #0;
                if (bufTryWriteBytes(bytes, name, index) <> index) or
                   (bufTryWriteBytes(bytes, PChar('='), 1) <> 1) or
                   ((length <> 0) and (bufTryWriteBytes(bytes, data, length) <> length)) or
                   (bufTryWriteBytes(bytes, @zero, 1) <> 1) then bytes^.Closed := true;
            end;
        end;
        kfree(void(data));
    end;
    kfree(void(path));
end;

procedure LoadEnvironmentDefaults;
var
    bytes  : POutBuf;
    length : uint32;

begin
    CreateRegistryDirectory('asuro');
    CreateRegistryDirectory('asuro/system');
    CreateRegistryDirectory('asuro/system/environment');
    if not LookupKey('asuro/system/environment/PATH', REGISTRY_TEXT, length) then
        CreateKey('asuro/system/environment/PATH', REGISTRY_TEXT, PUInt8(PChar(DEFAULT_PATH)), stringSize(DEFAULT_PATH));
    if not LookupKey('asuro/system/environment/ASMODULEPATH', REGISTRY_TEXT, length) then
        CreateKey('asuro/system/environment/ASMODULEPATH', REGISTRY_TEXT, PUInt8(PChar(DEFAULT_ASMODULEPATH)), stringSize(DEFAULT_ASMODULEPATH));
    bytes := createOutBuf(128);
    if bytes = nil then exit;
    if (ListKeys('asuro/system/environment', @CollectEnvironmentDefault, bytes) = eNone) and not bytes^.Closed then
        ConfigureDefaults(bytes^.buf, bytes^.len);
    freeOutBuf(bytes);
end;

procedure RegistryMain(ctx : PProcessContext);
var
    control : TFileHandle;
    ready : array[0..2] of uint32;
    savedVersion : uint32;
    stage, path, key : PChar;
begin
    control := OpenFile(REGISTRY_CONTROL, omReadWrite, nil);
    if control = 0 then begin
        panic('svc.regd', 'Could not open registry service control.', nil);
        exit;
    end;
    bindResource(ctx, rkCustom, @root, @ReleaseRegistryState);
    if not LoadRegistry then begin
        panic('svc.regd', 'Could not load the registry database.', nil);
        exit;
    end;
    ready[0] := REGISTRY_PROTOCOL;
    ready[1] := REGISTRY_READY;
    ready[2] := Ord(eNone);
    mounted := WriteFile(control, 0, PUInt8(@ready[0]), SizeOf(ready)) = SizeOf(ready);
    if not mounted then begin
        panic('svc.regd', 'Could not mount /cfg.', nil);
        exit;
    end;
    io.syslog.logln('registry', 'Mounted /cfg.');
    LoadEnvironmentDefaults;
    CompleteDiscovery;
    savedVersion := 1;
    RegistryPump(ctx, control, savedVersion);
    if ctx^.PendingMsg = smTerminate then DeleteDirectory(EVENT_ENDPOINT, nil);
    CloseFile(control);
    if (ctx^.PendingMsg = smTerminate) and mounted and (writeSource <> nil) and
       not saveBlocked and (savedVersion <> Revision) then begin
        if SaveSnapshot(Revision, stage, path, key) = eNone then
            io.syslog.logln('registry', 'Database flush complete.')
        else
            io.syslog.logln('registry', 'Database flush failed during shutdown.');
    end;
end;

procedure TestBatch(context : PTestContext);
var
    directory, width, height : TNode;
    widthChange, heightChange : TRegistryChange;
    newWidth, newHeight : uint8;
    readWidth, readHeight : uint8;
begin
    memset(uint32(@directory), 0, SizeOf(directory));
    memset(uint32(@width), 0, SizeOf(width));
    memset(uint32(@height), 0, SizeOf(height));
    directory.Name := 'display';
    directory.IsDirectory := true;
    directory.Children := @width;
    width.Name := 'width';
    width.Next := @height;
    width.ValueType := REGISTRY_UINT8;
    height.Name := 'height';
    height.ValueType := REGISTRY_UINT8;

    newWidth := 80;
    newHeight := 60;
    widthChange.Next := @heightChange;
    widthChange.Path := 'display/width';
    widthChange.Kind := REGISTRY_UINT8;
    widthChange.Bytes := @newWidth;
    widthChange.Length := 1;
    heightChange.Next := nil;
    heightChange.Path := 'display/height';
    heightChange.Kind := REGISTRY_UINT32;
    heightChange.Bytes := @newHeight;
    heightChange.Length := 1;

    test.harness.Assert(context, not ApplyChangesTo(@directory, @widthChange) and (width.OverrideValue = nil) and (height.OverrideValue = nil), 'A wrong target type leaves the whole batch unchanged');

    heightChange.Kind := REGISTRY_UINT8;
    test.harness.Assert(context, ApplyChangesTo(@directory, @widthChange), 'Apply multiple typed targets together');
    ReadNode(@width, 0, @readWidth, 1);
    ReadNode(@height, 0, @readHeight, 1);
    test.harness.Assert(context, (readWidth = 80) and (readHeight = 60), 'Read both updated values after applying a batch');

    newWidth := 90;
    heightChange.Length := 0;
    test.harness.Assert(context, not ApplyChangesTo(@directory, @widthChange), 'Reject an invalid payload in a batch');
    ReadNode(@width, 0, @readWidth, 1);
    test.harness.Assert(context, readWidth = 80, 'Preserve an existing override when a later change fails');
    ReleaseOverride(width.OverrideValue);
    ReleaseOverride(height.OverrideValue);
end;

procedure TestSnapshotEncoding(context : PTestContext);
var
    node : TNode;
    writer : TSnapshotWriter;
    bytes : array[0..1] of uint8;
    offset : SizeUInt;
    head : TCBORHead;
begin
    memset(uint32(@node), 0, SizeOf(node));
    node.ValueType := REGISTRY_INT16;
    bytes[0] := $FE;
    bytes[1] := $FF;
    node.OverrideValue := PrepareOverride(@node, @bytes[0], SizeOf(bytes));
    writer.Used := 0;
    test.harness.Assert(context, SnapshotLeaf(writer, @node), 'Encode an overridden registry leaf');
    offset := 0;
    test.harness.Assert(context, (ReadHead(@writer.Buffer[0], writer.Used, offset, head) = cborOK) and (head.Kind = cborTag) and (head.Argument = REGISTRY_TAG_BASE + REGISTRY_INT16) and (ReadHead(@writer.Buffer[0], writer.Used, offset, head) = cborOK) and (head.Kind = cborNegative) and (head.Argument = 1), 'Persist signed override bytes as a tagged negative CBOR value');
    ReleaseOverride(node.OverrideValue);
end;

procedure TestSnapshotBoolean(context : PTestContext; value : uint8; expected : TCBORKind);
var
    node : TNode;
    writer : TSnapshotWriter;
    offset : SizeUInt;
    head : TCBORHead;
begin
    memset(uint32(@node), 0, SizeOf(node));
    node.ValueType := REGISTRY_BOOLEAN;
    node.OverrideValue := PrepareOverride(@node, @value, SizeOf(value));
    writer.Used := 0;
    offset := 0;
    test.harness.Assert(context, SnapshotLeaf(writer, @node), 'Encode a registry boolean in the snapshot');
    test.harness.Assert(context, (ReadHead(@writer.Buffer[0], writer.Used, offset, head) = cborOK) and (head.Kind = cborTag) and (head.Argument = REGISTRY_TAG_BASE + REGISTRY_BOOLEAN), 'Preserve the registry boolean type tag');
    test.harness.Assert(context, (ReadHead(@writer.Buffer[0], writer.Used, offset, head) = cborOK) and (head.Kind = expected) and (offset = writer.Used), 'Encode the expected CBOR boolean value');
    ReleaseOverride(node.OverrideValue);
end;

procedure TestSnapshotNamespaceTag(context : PTestContext; deleted : Boolean; expectedTag : uint64; expectedKind : TCBORKind);
var
    node   : TNode;
    writer : TSnapshotWriter;
    offset : SizeUInt;
    length : SizeUInt;
    data   : PUInt8;
    kind   : TCBORKind;
    head   : TCBORHead;

begin
    memset(uint32(@node), 0, SizeOf(node));
    node.Name := 'entry';
    node.PersistVersion := 1;
    node.Deleted := deleted;
    node.IsDirectory := not deleted;
    node.ReplaceDirectory := not deleted;
    writer.Used := 0;
    test.harness.Assert(context, SnapshotMap(writer, @node, 1), 'encode registry namespace overlay');
    offset := 0;
    test.harness.Assert(context, (ReadHead(@writer.Buffer[0], writer.Used, offset, head) = cborOK) and (head.Kind = cborMap) and (head.Argument = 1), 'namespace overlay contains one key');
    test.harness.Assert(context, (ReadString(@writer.Buffer[0], writer.Used, offset, data, length, kind) = cborOK) and (kind = cborText) and (length = 5), 'namespace overlay retains logical name');
    test.harness.Assert(context, (ReadHead(@writer.Buffer[0], writer.Used, offset, head) = cborOK) and (head.Kind = cborTag) and (head.Argument = expectedTag), 'persist namespace overlay tag');
    test.harness.Assert(context, (ReadHead(@writer.Buffer[0], writer.Used, offset, head) = cborOK) and (head.Kind = expectedKind) and (head.Argument = 0) and (offset = writer.Used), 'encode expected overlay payload');
end;

procedure UnitTest;
var
    context : TTestContext;
    node : TNode;
    bytes : array[0..4] of uint8;
    count, versionBefore : uint32;
begin
    versionBefore := changeVersion;
    test.harness.Start(@context, 'svc.regd');
    memset(uint32(@node), 0, SizeOf(node));

    node.ValueType := REGISTRY_UINT32;
    test.harness.Assert(@context, ReadScalar(@node, MakeHead(cborUnsigned, 1920)), 'Decode a tagged UINT32');
    count := ReadNode(@node, 0, @bytes[0], SizeOf(bytes));
    test.harness.Assert(@context, (count = 4) and (bytes[0] = $80) and (bytes[1] = 7) and (bytes[2] = 0) and (bytes[3] = 0), 'Read UINT32 as little-endian bytes');

    node.ValueType := REGISTRY_INT8;
    test.harness.Assert(@context, ReadScalar(@node, MakeHead(cborNegative, 127)), 'Decode minimum INT8');
    count := ReadNode(@node, 0, @bytes[0], 1);
    test.harness.Assert(@context, (count = 1) and (bytes[0] = $80), 'Read INT8 as two''s-complement bytes');
    test.harness.Assert(@context, not ReadScalar(@node, MakeHead(cborNegative, 128)), 'Reject INT8 underflow');
    node.ValueType := REGISTRY_UINT8;
    test.harness.Assert(@context, not ReadScalar(@node, MakeHead(cborUnsigned, 256)), 'Reject UINT8 overflow');

    test.harness.Assert(@context, stringEquals(TypeSuffix(REGISTRY_UINT8), '.u8'), 'Publish UINT8 with the .u8 suffix');
    test.harness.Assert(@context, stringEquals(TypeSuffix(REGISTRY_BYTES), ''), 'Publish raw bytes without a suffix');
    test.harness.Assert(@context, HasTypeSuffix('setting.txt') and not HasTypeSuffix('setting.backup'), 'Reserve only recognised suffixes');

    bytes[0] := 32;
    bytes[1] := 0;
    test.harness.Assert(@context, WriteNode(@node, 0, @bytes[0], 1) = 1, 'Accept UINT8 payload without a type prefix');
    test.harness.Assert(@context, NodeSize(@node) = 1, 'Report the current payload size');
    test.harness.Assert(@context, WriteNode(@node, 1, @bytes[0], 1) = 0, 'Reject nonzero write offset');
    test.harness.Assert(@context, WriteNode(@node, 0, @bytes[0], 2) = 0, 'Reject a payload wider than the published type');
    count := ReadNode(@node, 0, @bytes[0], SizeOf(bytes));
    test.harness.Assert(@context, (count = 1) and (bytes[0] = 32), 'Rejected writes preserve the previous value');

    ReleaseOverride(node.OverrideValue);
    node.OverrideValue := nil;
    node.ValueType := REGISTRY_BOOLEAN;
    bytes[0] := 2;
    test.harness.Assert(@context, WriteNode(@node, 0, @bytes[0], 1) = 0, 'Reject invalid boolean payload');
    node.ValueType := REGISTRY_TEXT;
    bytes[0] := $FF;
    test.harness.Assert(@context, WriteNode(@node, 0, @bytes[0], 1) = 0, 'Reject invalid UTF-8 payload');
    bytes[0] := Ord('A');
    bytes[1] := Ord('s');
    test.harness.Assert(@context, WriteNode(@node, 0, @bytes[0], 2) = 2, 'Accept plain UTF-8 text');

    ReleaseOverride(node.OverrideValue);
    node.OverrideValue := nil;
    node.ValueType := REGISTRY_BYTES;
    bytes[0] := 0;
    test.harness.Assert(@context, WriteNode(@node, 0, @bytes[0], 1) = 1, 'Accept raw data starting with zero');
    count := ReadNode(@node, 0, @bytes[0], SizeOf(bytes));
    test.harness.Assert(@context, (count = 1) and (bytes[0] = 0), 'Allow zero in a raw-byte payload');

    ReleaseOverride(node.OverrideValue);
    TestBatch(@context);
    TestSnapshotEncoding(@context);
    TestSnapshotBoolean(@context, 0, cborFalse);
    TestSnapshotBoolean(@context, 1, cborTrue);
    TestSnapshotNamespaceTag(@context, true, REGISTRY_DELETED_TAG, cborNull);
    TestSnapshotNamespaceTag(@context, false, REGISTRY_REPLACEMENT_DIRECTORY_TAG, cborMap);
    changeVersion := versionBefore;
    test.harness.Finish(@context);
end;

initialization
    cacheBudget := REGISTRY_DEFAULT_CACHE_BYTES;
    executable.Path := '/bin/svc/regd';
    executable.DisplayName := 'regd';
    executable.EntryPoint := @RegistryMain;
    executable.DefaultPriority := 2;
    executable.RequiresSingleInstance := true;
    proc.virtual.RegisterExecutable(executable);

end.
