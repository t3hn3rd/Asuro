unit ash.streams;

interface

uses
    ash.memory,
    ash.values,
    ash.host;

function IsStreamType(name : PChar) : Boolean;
function StreamTypeMatches(name : PChar; value : PAshValue) : Boolean;
function StreamStatic(var arena : TAshArena; var host : TAshHost; typeName, name : PChar; var arguments : array of PAshValue; count : uint32; var value : PAshValue) : Boolean;
function StreamStaticMember(var arena : TAshArena; typeName, name : PChar; var value : PAshValue) : Boolean;
function StreamProperty(var arena : TAshArena; receiver : PAshValue; name : PChar; var value : PAshValue) : Boolean;
function SetStreamProperty(receiver : PAshValue; name : PChar; value : PAshValue) : Boolean;
function StreamMethod(var arena : TAshArena; receiver : PAshValue; name : PChar; var arguments : array of PAshValue; count : uint32; var value : PAshValue) : Boolean;

implementation

uses
    ash.strings,
    ash.encoding,
    ash.methods;

function IOType(name, expected : PChar) : Boolean;
begin
    if name = nil then exit(false);
    if StartsWithName(name, 'System.IO.', 10) then inc(name, 10)
    else if StartsWithName(name, 'IO.', 3) then inc(name, 3)
    else exit(false);
    IOType := SameName(name, expected);
end;

function IsStreamType(name : PChar) : Boolean;
begin
    IsStreamType := IOType(name, 'File') or IOType(name, 'Stream') or IOType(name, 'FileStream') or
        IOType(name, 'MemoryStream') or IOType(name, 'StreamReader') or IOType(name, 'StreamWriter') or
        IOType(name, 'BinaryReader') or IOType(name, 'BinaryWriter') or IOType(name, 'FileMode') or
        IOType(name, 'FileAccess') or IOType(name, 'SeekOrigin');
end;

function StreamTypeMatches(name : PChar; value : PAshValue) : Boolean;
begin
    if (value = nil) or (value^.Kind <> avStream) then exit(false);
    if IOType(name, 'Stream') then exit(value^.Stream^.Kind in [askFile, askMemory]);
    case value^.Stream^.Kind of
        askFile: StreamTypeMatches := IOType(name, 'FileStream');
        askMemory: StreamTypeMatches := IOType(name, 'MemoryStream');
        askReader: StreamTypeMatches := IOType(name, 'StreamReader');
        askWriter: StreamTypeMatches := IOType(name, 'StreamWriter');
        askBinaryReader: StreamTypeMatches := IOType(name, 'BinaryReader');
        askBinaryWriter: StreamTypeMatches := IOType(name, 'BinaryWriter');
    end;
end;

function ModeFromText(name : PChar; var mode : TAshStreamMode) : Boolean;
begin
    if SameName(name, 'Open') then mode := asmOpen
    else if SameName(name, 'CreateNew') then mode := asmCreateNew
    else if SameName(name, 'Create') then mode := asmCreate
    else if SameName(name, 'OpenOrCreate') then mode := asmOpenOrCreate
    else if SameName(name, 'Truncate') then mode := asmTruncate
    else if SameName(name, 'Append') then mode := asmAppend
    else exit(false);
    ModeFromText := true;
end;

function AccessFromText(name : PChar; var access : TAshStreamAccess) : Boolean;
begin
    if SameName(name, 'Read') then access := asaRead
    else if SameName(name, 'Write') then access := asaWrite
    else if SameName(name, 'ReadWrite') then access := asaReadWrite
    else exit(false);
    AccessFromText := true;
end;

function OriginFromText(name : PChar; var origin : TAshSeekOrigin) : Boolean;
begin
    if SameName(name, 'Begin') then origin := asoBegin
    else if SameName(name, 'Current') then origin := asoCurrent
    else if SameName(name, 'End') then origin := asoEnd
    else exit(false);
    OriginFromText := true;
end;

function StreamStaticMember(var arena : TAshArena; typeName, name : PChar; var value : PAshValue) : Boolean;
var
    mode   : TAshStreamMode;
    access : TAshStreamAccess;
    origin : TAshSeekOrigin;

begin
    value := nil;
    if (IOType(typeName, 'FileMode') and ModeFromText(name, mode)) or
       (IOType(typeName, 'FileAccess') and AccessFromText(name, access)) or
       (IOType(typeName, 'SeekOrigin') and OriginFromText(name, origin)) then value := NewText(arena, name);
    StreamStaticMember := value <> nil;
end;

function OpenFileStream(var arena : TAshArena; var host : TAshHost; path : PChar; mode : TAshStreamMode; access : TAshStreamAccess) : PAshValue;
var
    value  : PAshValue;
    stream : PAshStream;

begin
    OpenFileStream := nil;
    if not Assigned(host.OpenPersistent) or not Assigned(host.CloseStream) or
       not Assigned(host.ReadPersistent) or not Assigned(host.WritePersistent) then exit;
    if (access = asaRead) and (mode <> asmOpen) then exit;
    if (mode = asmAppend) and (access <> asaWrite) then exit;
    value := NewStream(arena, askFile, @host);
    if value = nil then exit;
    stream := value^.Stream;
    stream^.Access := access;
    if not host.OpenPersistent(host.Context, path, mode, access, stream^.FileStream) then begin
        ReleaseValue(arena, value);
        exit;
    end;
    stream^.Seekable := not stream^.FileStream.ZeroOffset;
    stream^.Position := stream^.FileStream.Offset;
    if Assigned(host.WatchRevision) and Assigned(host.AwaitRevision) then
        stream^.Watching := host.WatchRevision(host.Context, stream^.FileStream.Handle, awsObject, stream^.Revision);
    OpenFileStream := value;
end;

function ReserveMemory(var arena : TAshArena; stream : PAshStream; size : uint32) : Boolean;
var
    data     : PUInt8;
    capacity : uint32;
    index    : uint32;

begin
    if size <= stream^.Capacity then exit(true);
    if stream^.MemoryBuffer <> nil then exit(false);
    capacity := stream^.Capacity;
    if capacity < 64 then capacity := 64;
    while capacity < size do begin
        if capacity > High(uint32) div 2 then capacity := size
        else capacity := capacity * 2;
    end;
    data := PUInt8(ArenaAlloc(arena, capacity));
    if data = nil then exit(false);
    index := 0;
    while index < stream^.Size do begin
        data[index] := stream^.Data[index];
        inc(index);
    end;
    ArenaFree(arena, stream^.Data);
    stream^.Data := data;
    stream^.Capacity := capacity;
    ReserveMemory := true;
end;

function StreamStatic(var arena : TAshArena; var host : TAshHost; typeName, name : PChar; var arguments : array of PAshValue; count : uint32; var value : PAshValue) : Boolean;
var
    mode     : TAshStreamMode;
    access   : TAshStreamAccess;
    kind     : TAshStreamKind;
    base     : PAshValue;
    stream   : PAshStream;
    size     : sint64;
    encoding : TAshEncodingKind;

begin
    value := nil;
    if IOType(typeName, 'File') or IOType(typeName, 'FileStream') then begin
        if (count = 0) or (arguments[0] = nil) or (arguments[0]^.Kind <> avText) then exit(false);
        mode := asmOpen;
        access := asaReadWrite;
        if IOType(typeName, 'File') and SameName(name, 'OpenRead') and (count = 1) then access := asaRead
        else if IOType(typeName, 'File') and SameName(name, 'OpenWrite') and (count = 1) then begin
            mode := asmOpenOrCreate;
            access := asaWrite;
        end else begin
            if not ((IOType(typeName, 'File') and SameName(name, 'Open')) or
                    (IOType(typeName, 'FileStream') and SameName(name, 'new'))) then exit(false);
            if (count < 2) or (count > 3) or (arguments[1] = nil) or (arguments[1]^.Kind <> avText) or
               not ModeFromText(arguments[1]^.Text, mode) then exit(false);
            if mode = asmAppend then access := asaWrite;
            if count = 3 then
                if (arguments[2] = nil) or (arguments[2]^.Kind <> avText) or not AccessFromText(arguments[2]^.Text, access) then exit(false);
        end;
        value := OpenFileStream(arena, host, arguments[0]^.Text, mode, access);
        exit(value <> nil);
    end;
    if not SameName(name, 'new') then exit(false);
    if IOType(typeName, 'MemoryStream') then begin
        if count > 1 then exit(false);
        size := 0;
        if count = 1 then begin
            if arguments[0] = nil then exit(false);
            if arguments[0]^.Kind = avBytes then size := arguments[0]^.ByteCount
            else if arguments[0]^.Kind = avInteger then size := arguments[0]^.Number
            else exit(false);
        end;
        if (size < 0) or (size > High(uint32)) then exit(false);
        value := NewStream(arena, askMemory, @host);
        if value = nil then exit(false);
        stream := value^.Stream;
        if (count = 1) and (arguments[0]^.Kind = avBytes) then begin
            stream^.Size := uint32(size);
            stream^.Capacity := uint32(size);
            stream^.MemoryBuffer := RetainValue(arguments[0]);
            stream^.Data := arguments[0]^.Bytes;
        end else if not ReserveMemory(arena, stream, uint32(size)) then begin
            ReleaseValue(arena, value);
            value := nil;
            exit(false);
        end;
        exit(true);
    end;
    if IOType(typeName, 'StreamReader') then kind := askReader
    else if IOType(typeName, 'StreamWriter') then kind := askWriter
    else if IOType(typeName, 'BinaryReader') then kind := askBinaryReader
    else if IOType(typeName, 'BinaryWriter') then kind := askBinaryWriter
    else exit(false);
    if (count < 1) or (count > 2) or (arguments[0] = nil) then exit(false);
    encoding := aeUtf8;
    if count = 2 then begin
        if (arguments[1] = nil) or (arguments[1]^.Kind <> avEncoding) then exit(false);
        encoding := arguments[1]^.EncodingKind;
    end;
    base := arguments[0];
    if (base^.Kind = avText) and (kind in [askReader, askWriter]) then begin
        if kind = askReader then base := OpenFileStream(arena, host, base^.Text, asmOpen, asaRead)
        else base := OpenFileStream(arena, host, base^.Text, asmCreate, asaWrite);
    end else base := RetainValue(base);
    if base = nil then exit(false);
    if (base^.Kind <> avStream) or base^.Stream^.Closed or not (base^.Stream^.Kind in [askFile, askMemory]) or
       ((kind in [askReader, askBinaryReader]) and (base^.Stream^.Access = asaWrite)) or
       ((kind in [askWriter, askBinaryWriter]) and (base^.Stream^.Access = asaRead)) then begin
        ReleaseValue(arena, base);
        exit(false);
    end;
    value := NewStream(arena, kind, @host);
    if value = nil then begin
        ReleaseValue(arena, base);
        exit(false);
    end;
    value^.Stream^.Base := base;
    value^.Stream^.Encoding := encoding;
    StreamStatic := true;
end;

procedure CopyBytes(source, destination : PUInt8; length : uint32);
var
    index : uint32;

begin
    if (length = 0) or (source = destination) then exit;
    if (PtrUInt(destination) > PtrUInt(source)) and (PtrUInt(destination) - PtrUInt(source) < length) then begin
        index := length;
        while index > 0 do begin
            dec(index);
            destination[index] := source[index];
        end;
    end else
        for index := 0 to length - 1 do destination[index] := source[index];
end;

function ReadData(stream : PAshStream; data : PUInt8; length : uint32; var transferred : uint32) : Boolean;
var
    revision : uint64;
    status   : TAshStreamResult;

begin
    transferred := 0;
    if stream^.Closed or (stream^.Access = asaWrite) then exit(false);
    if length = 0 then exit(true);
    if stream^.Kind = askMemory then begin
        if stream^.Position >= stream^.Size then exit(true);
        transferred := stream^.Size - uint32(stream^.Position);
        if transferred > length then transferred := length;
        CopyBytes(@stream^.Data[uint32(stream^.Position)], data, transferred);
    end else begin
        repeat
            revision := 0;
            if stream^.Watching then
                if not stream^.Host^.WatchRevision(stream^.Host^.Context, stream^.FileStream.Handle, awsObject, revision) then exit(false);
            status := stream^.Host^.ReadPersistent(stream^.Host^.Context, stream^.FileStream, data, length, transferred);
            if (status <> asrWouldBlock) or (transferred <> 0) then break;
            if not stream^.Watching then exit(false);
            if stream^.Host^.AwaitRevision(stream^.Host^.Context, stream^.FileStream.Handle, awsObject, revision, High(uint64)) <> awrChanged then exit(false);
        until false;
        if not (status in [asrSuccess, asrEnd, asrWouldBlock]) or (transferred > length) then exit(false);
    end;
    if stream^.Seekable then inc(stream^.Position, transferred);
    ReadData := true;
end;

function WriteData(var arena : TAshArena; stream : PAshStream; data : PUInt8; length : uint32) : Boolean;
var
    index       : uint32;
    finish      : uint32;
    transferred : uint32;
    revision    : uint64;
    status      : TAshStreamResult;

begin
    if stream^.Closed or (stream^.Access = asaRead) then exit(false);
    if length = 0 then exit(true);
    if stream^.Kind = askMemory then begin
        if (stream^.Position > High(uint32)) or (length > High(uint32) - stream^.Position) then exit(false);
        finish := uint32(stream^.Position) + length;
        if not ReserveMemory(arena, stream, finish) then exit(false);
        index := stream^.Size;
        while index < stream^.Position do begin
            stream^.Data[index] := 0;
            inc(index);
        end;
        CopyBytes(data, @stream^.Data[uint32(stream^.Position)], length);
        if finish > stream^.Size then stream^.Size := finish;
        stream^.Position := finish;
        exit(true);
    end;
    index := 0;
    while index < length do begin
        revision := 0;
        if stream^.Watching then
            if not stream^.Host^.WatchRevision(stream^.Host^.Context, stream^.FileStream.Handle, awsObject, revision) then exit(false);
        status := stream^.Host^.WritePersistent(stream^.Host^.Context, stream^.FileStream, @data[index], length - index, transferred);
        if (transferred > length - index) or not (status in [asrSuccess, asrWouldBlock]) then exit(false);
        inc(index, transferred);
        if stream^.Seekable then inc(stream^.Position, transferred);
        if index = length then break;
        if (status = asrWouldBlock) or (transferred = 0) then begin
            if not stream^.Watching then exit(false);
            if stream^.Host^.AwaitRevision(stream^.Host^.Context, stream^.FileStream.Handle, awsObject, revision, High(uint64)) <> awrChanged then exit(false);
        end;
    end;
    WriteData := true;
end;

function StreamLength(stream : PAshStream; var length : uint64) : Boolean;
begin
    if stream^.Closed or not stream^.Seekable then exit(false);
    if stream^.Kind = askMemory then begin
        length := stream^.Size;
        exit(true);
    end;
    StreamLength := Assigned(stream^.Host^.SizePersistent) and
        stream^.Host^.SizePersistent(stream^.Host^.Context, stream^.FileStream.Handle, length);
end;

function SeekStream(stream : PAshStream; offset : sint64; origin : TAshSeekOrigin) : Boolean;
var
    base     : uint64;
    distance : uint64;
    position : uint64;

begin
    if stream^.Closed or not stream^.Seekable then exit(false);
    if stream^.Kind = askFile then begin
        if not Assigned(stream^.Host^.SeekPersistent) then exit(false);
        if not stream^.Host^.SeekPersistent(stream^.Host^.Context, stream^.FileStream, offset, origin, position) then exit(false);
    end else begin
        case origin of
            asoBegin: base := 0;
            asoCurrent: base := stream^.Position;
            asoEnd: base := stream^.Size;
        end;
        if offset < 0 then begin
            distance := uint64(-(offset + 1)) + 1;
            if distance > base then exit(false);
            position := base - distance;
        end else begin
            if uint64(offset) > High(uint32) - base then exit(false);
            position := base + uint64(offset);
        end;
    end;
    stream^.Position := position;
    SeekStream := true;
end;

function SetStreamProperty(receiver : PAshValue; name : PChar; value : PAshValue) : Boolean;
begin
    SetStreamProperty := (receiver^.Stream^.Base = nil) and SameName(name, 'Position') and
        (value <> nil) and (value^.Kind = avInteger) and (value^.Number >= 0) and
        SeekStream(receiver^.Stream, value^.Number, asoBegin);
end;

function StreamProperty(var arena : TAshArena; receiver : PAshValue; name : PChar; var value : PAshValue) : Boolean;
var
    stream : PAshStream;
    length : uint64;

begin
    value := nil;
    stream := receiver^.Stream;
    if stream^.Base <> nil then begin
        if SameName(name, 'BaseStream') then value := RetainValue(stream^.Base);
        exit(value <> nil);
    end;
    if SameName(name, 'CanRead') then value := NewBoolean(arena, not stream^.Closed and (stream^.Access <> asaWrite))
    else if SameName(name, 'CanWrite') then value := NewBoolean(arena, not stream^.Closed and (stream^.Access <> asaRead))
    else if SameName(name, 'CanSeek') then value := NewBoolean(arena, not stream^.Closed and stream^.Seekable)
    else if SameName(name, 'Position') and not stream^.Closed and stream^.Seekable then value := NewInteger(arena, sint64(stream^.Position))
    else if SameName(name, 'Length') and StreamLength(stream, length) then value := NewInteger(arena, sint64(length));
    StreamProperty := value <> nil;
end;

function BufferRange(var arguments : array of PAshValue; count : uint32; var offset, length : uint32) : Boolean;
begin
    if (count <> 3) or (arguments[0] = nil) or (arguments[0]^.Kind <> avBytes) or
       (arguments[1] = nil) or (arguments[1]^.Kind <> avInteger) or
       (arguments[2] = nil) or (arguments[2]^.Kind <> avInteger) then exit(false);
    if (arguments[1]^.Number < 0) or (arguments[1]^.Number > arguments[0]^.ByteCount) or
       (arguments[2]^.Number < 0) or (arguments[2]^.Number > arguments[0]^.ByteCount - arguments[1]^.Number) then exit(false);
    offset := uint32(arguments[1]^.Number);
    length := uint32(arguments[2]^.Number);
    BufferRange := true;
end;

function ReadBytes(var arena : TAshArena; stream : PAshStream; length : uint32; var value : PAshValue) : Boolean;
var
    used        : uint32;
    transferred : uint32;

begin
    value := NewBytes(arena, nil, length);
    if value = nil then exit(false);
    used := 0;
    while used < length do begin
        if not ReadData(stream, @value^.Bytes[used], length - used, transferred) then begin
            ReleaseValue(arena, value);
            value := nil;
            exit(false);
        end;
        if transferred = 0 then break;
        inc(used, transferred);
    end;
    value^.ByteCount := used;
    ReadBytes := true;
end;

function ReadText(var arena : TAshArena; stream : PAshStream; lineOnly : Boolean; var value : PAshValue) : Boolean;
var
    base        : PAshStream;
    collected   : PAshValue;
    memory      : PAshStream;
    buffer      : array[0..511] of uint8;
    decoder     : TAshDecoder;
    decoded     : TAshDecodedScalars;
    transferred : uint32;
    length      : uint32;
    offset      : uint32;
    rejectedNul : Boolean;
    success     : Boolean;

begin
    value := nil;
    base := stream^.Base^.Stream;
    if base^.Seekable and (base^.Position = 0) then begin
        if not ReadData(base, @buffer[0], 4, transferred) then exit(false);
        offset := DetectEncoding(@buffer[0], transferred, stream^.Encoding);
        if not SeekStream(base, offset, asoBegin) then exit(false);
    end;
    collected := NewStream(arena, askMemory, stream^.Host);
    if collected = nil then exit(false);
    memory := collected^.Stream;
    length := SizeOf(buffer);
    if lineOnly then length := 1;
    InitDecoder(decoder, stream^.Encoding);
    success := true;
    repeat
        success := ReadData(base, @buffer[0], length, transferred);
        if not success or (transferred = 0) then break;
        if lineOnly then begin
            DecodeByte(decoder, buffer[0], decoded);
            if (decoded.Count = 1) and (decoded.Scalars[0] = 10) then begin
                success := WriteData(arena, memory, @buffer[0], transferred);
                break;
            end;
        end;
        success := WriteData(arena, memory, @buffer[0], transferred);
    until not success;
    if success and (not lineOnly or (memory^.Size <> 0)) then begin
        value := DecodeText(arena, memory^.Data, memory^.Size, stream^.Encoding, rejectedNul);
        success := value <> nil;
        if success and lineOnly then begin
            length := TextLength(value^.Text);
            if (length > 0) and (value^.Text[length - 1] = #10) then dec(length);
            if (length > 0) and (value^.Text[length - 1] = #13) then dec(length);
            value^.Text[length] := #0;
        end;
    end;
    ReleaseValue(arena, collected);
    ReadText := success;
end;

function WriteTextValue(var arena : TAshArena; stream : PAshStream; text : PChar; newline : Boolean) : Boolean;
var
    data    : PAshValue;
    ending  : PAshValue;
    success : Boolean;

begin
    data := EncodeText(arena, text, TextLength(text), stream^.Encoding, false);
    if data = nil then exit(false);
    success := WriteData(arena, stream^.Base^.Stream, data^.Bytes, data^.ByteCount);
    ReleaseValue(arena, data);
    if success and newline then begin
        ending := EncodeText(arena, #10, 1, stream^.Encoding, false);
        if ending = nil then exit(false);
        success := WriteData(arena, stream^.Base^.Stream, ending^.Bytes, ending^.ByteCount);
        ReleaseValue(arena, ending);
    end;
    WriteTextValue := success;
end;

function BinaryRead(var arena : TAshArena; stream : PAshStream; name : PChar; var arguments : array of PAshValue; count : uint32; var value : PAshValue) : Boolean;
var
    data   : PAshValue;
    args   : array[0..1] of PAshValue;
    method : PChar;
    width  : uint32;
    valid  : Boolean;

begin
    if SameName(name, 'ReadBytes') and (count = 1) and (arguments[0] <> nil) and
       (arguments[0]^.Kind = avInteger) and (arguments[0]^.Number >= 0) and (arguments[0]^.Number <= High(sint32)) then
        exit(ReadBytes(arena, stream^.Base^.Stream, uint32(arguments[0]^.Number), value));
    if count <> 0 then exit(false);
    method := nil;
    width := 1;
    if SameName(name, 'ReadBoolean') then method := 'ToBoolean'
    else if SameName(name, 'ReadInt16') then begin
        width := 2;
        method := 'ToInt16';
    end else if SameName(name, 'ReadUInt16') then begin
        width := 2;
        method := 'ToUInt16';
    end else if SameName(name, 'ReadInt32') then begin
        width := 4;
        method := 'ToInt32';
    end else if SameName(name, 'ReadUInt32') then begin
        width := 4;
        method := 'ToUInt32';
    end else if SameName(name, 'ReadInt64') then begin
        width := 8;
        method := 'ToInt64';
    end else if SameName(name, 'ReadUInt64') then begin
        width := 8;
        method := 'ToUInt64';
    end
    else if not SameName(name, 'ReadByte') and not SameName(name, 'ReadSByte') then exit(false);
    if not ReadBytes(arena, stream^.Base^.Stream, width, data) then exit(false);
    valid := data^.ByteCount = width;
    if valid then begin
        if method <> nil then begin
            args[0] := data;
            args[1] := NewInteger(arena, 0);
            valid := (args[1] <> nil) and InvokeStaticMethod(arena, 'BitConverter', method, args, 2, value);
            ReleaseValue(arena, args[1]);
        end else if SameName(name, 'ReadSByte') then value := NewTypedInteger(arena, sint8(data^.Bytes[0]), aikSByte)
        else value := NewTypedInteger(arena, data^.Bytes[0], aikByte);
    end;
    ReleaseValue(arena, data);
    BinaryRead := valid and (value <> nil);
end;

function WrapperMethod(var arena : TAshArena; stream : PAshStream; name : PChar; var arguments : array of PAshValue; count : uint32; var value : PAshValue) : Boolean;
var
    data     : PAshValue;
    base     : PAshStream;
    offset   : uint32;
    length   : uint32;
    digits   : array[0..20] of char;
    valid    : Boolean;
    byteData : uint8;

begin
    base := stream^.Base^.Stream;
    if base^.Closed then exit(false);
    if (count = 0) and SameName(name, 'Flush') and (stream^.Kind in [askWriter, askBinaryWriter]) then begin
        if base^.Kind = askMemory then exit(true);
        exit(Assigned(base^.Host^.FlushPersistent) and base^.Host^.FlushPersistent(base^.Host^.Context, base^.FileStream.Handle));
    end;
    case stream^.Kind of
        askReader: begin
            if count <> 0 then exit(false);
            if SameName(name, 'ReadLine') then exit(ReadText(arena, stream, true, value));
            if SameName(name, 'ReadToEnd') then exit(ReadText(arena, stream, false, value));
        end;
        askWriter: begin
            if (count = 1) and (SameName(name, 'Write') or SameName(name, 'WriteLine')) then
                exit(WriteTextValue(arena, stream, ValueText(arguments[0], @digits[0]), SameName(name, 'WriteLine')));
            if (count = 0) and SameName(name, 'WriteLine') then exit(WriteTextValue(arena, stream, '', true));
        end;
        askBinaryReader: exit(BinaryRead(arena, stream, name, arguments, count, value));
        askBinaryWriter: if SameName(name, 'Write') then begin
            if BufferRange(arguments, count, offset, length) then
                exit(WriteData(arena, base, @arguments[0]^.Bytes[offset], length));
            if (count <> 1) or (arguments[0] = nil) then exit(false);
            if arguments[0]^.Kind = avBytes then exit(WriteData(arena, base, arguments[0]^.Bytes, arguments[0]^.ByteCount));
            if (arguments[0]^.Kind = avInteger) and (arguments[0]^.IntegerKind in [aikByte, aikSByte]) then begin
                byteData := uint8(arguments[0]^.Number and $FF);
                exit(WriteData(arena, base, @byteData, 1));
            end;
            data := nil;
            if not InvokeStaticMethod(arena, 'BitConverter', 'GetBytes', arguments, 1, data) then exit(false);
            valid := WriteData(arena, base, data^.Bytes, data^.ByteCount);
            ReleaseValue(arena, data);
            exit(valid);
        end;
    end;
    WrapperMethod := false;
end;

function StreamMethod(var arena : TAshArena; receiver : PAshValue; name : PChar; var arguments : array of PAshValue; count : uint32; var value : PAshValue) : Boolean;
var
    stream      : PAshStream;
    offset      : uint32;
    length      : uint32;
    transferred : uint32;
    timeout     : uint64;
    origin      : TAshSeekOrigin;
    waitResult  : TAshWatchResult;
    byteData    : uint8;

begin
    value := nil;
    stream := receiver^.Stream;
    if (count = 0) and (SameName(name, 'Close') or SameName(name, 'Dispose')) then begin
        CloseStreamValue(receiver);
        exit(true);
    end;
    if (stream^.Kind = askMemory) and (count = 0) and SameName(name, 'ToArray') then begin
        value := NewBytes(arena, stream^.Data, stream^.Size);
        exit(value <> nil);
    end;
    if stream^.Closed then exit(false);
    if stream^.Base <> nil then exit(WrapperMethod(arena, stream, name, arguments, count, value));
    if SameName(name, 'Read') and BufferRange(arguments, count, offset, length) then begin
        if not ReadData(stream, @arguments[0]^.Bytes[offset], length, transferred) then exit(false);
        value := NewInteger(arena, transferred);
    end else if SameName(name, 'Write') and BufferRange(arguments, count, offset, length) then
        exit(WriteData(arena, stream, @arguments[0]^.Bytes[offset], length))
    else if (count = 0) and SameName(name, 'ReadByte') then begin
        if not ReadData(stream, @byteData, 1, transferred) then exit(false);
        if transferred = 0 then value := NewInteger(arena, -1) else value := NewInteger(arena, byteData);
    end else if (count = 1) and SameName(name, 'WriteByte') and ByteValue(arguments[0], byteData) then
        exit(WriteData(arena, stream, @byteData, 1))
    else if (count = 2) and SameName(name, 'Seek') and (arguments[0] <> nil) and (arguments[0]^.Kind = avInteger) and
            (arguments[1] <> nil) and (arguments[1]^.Kind = avText) and OriginFromText(arguments[1]^.Text, origin) then begin
        if not SeekStream(stream, arguments[0]^.Number, origin) then exit(false);
        value := NewInteger(arena, sint64(stream^.Position));
    end else if (count = 0) and SameName(name, 'Flush') then begin
        if stream^.Kind = askMemory then exit(true);
        exit(Assigned(stream^.Host^.FlushPersistent) and stream^.Host^.FlushPersistent(stream^.Host^.Context, stream^.FileStream.Handle));
    end else if (count <= 1) and SameName(name, 'AwaitChange') and stream^.Watching then begin
        timeout := High(uint64);
        if count = 1 then begin
            if (arguments[0] = nil) or (arguments[0]^.Kind <> avInteger) or (arguments[0]^.Number < -1) then exit(false);
            if arguments[0]^.Number >= 0 then timeout := uint64(arguments[0]^.Number);
        end;
        waitResult := stream^.Host^.AwaitRevision(stream^.Host^.Context, stream^.FileStream.Handle, awsObject, stream^.Revision, timeout);
        if not (waitResult in [awrChanged, awrTimeout]) then exit(false);
        value := NewBoolean(arena, waitResult = awrChanged);
    end;
    StreamMethod := value <> nil;
end;

end.
