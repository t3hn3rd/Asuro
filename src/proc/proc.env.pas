unit proc.env;

interface

uses
    proc.types;

const
    DEFAULT_PATH = '/bin/cmd:/bin/app';
    DEFAULT_ASMODULEPATH = '/sys/ash/modules';
    MAX_ENVIRONMENT_BYTES = 64 * 1024;

procedure GetEnvironment(process : PProcessContext; var data : PChar; var length : uint32);
function GetEnvironmentVariable(process : PProcessContext; name : PChar) : PChar;
function InheritEnvironment(parent, child : PProcessContext) : Boolean;
function ReplaceEnvironment(process : PProcessContext; data : Pointer; length : uint32) : Boolean;
function ConfigureDefaults(data : Pointer; length : uint32) : Boolean;
procedure FreeEnvironment(process : PProcessContext);

implementation

uses
    core.strings,
    core.util,
    memory.heap;

const
    FALLBACK_ENVIRONMENT = 'PATH=' + DEFAULT_PATH;

var
    defaults     : PChar;
    defaultsSize : uint32;

procedure GetEnvironment(process : PProcessContext; var data : PChar; var length : uint32);
begin
    if (process <> nil) and process^.EnvironmentDefined then begin
        data := process^.Environment;
        length := process^.EnvironmentSize;
    end else if defaults <> nil then begin
        data := defaults;
        length := defaultsSize;
    end else begin
        data := FALLBACK_ENVIRONMENT;
        length := stringSize(FALLBACK_ENVIRONMENT) + 1;
    end;
end;

function ValidEnvironment(data : PChar; length : uint32) : Boolean;
var
    offset : uint32;
    start  : uint32;

begin
    ValidEnvironment := false;
    if length = 0 then exit(true);
    if (data = nil) or (length > MAX_ENVIRONMENT_BYTES) then exit;
    offset := 0;
    while offset < length do begin
        start := offset;
        while (offset < length) and not (data[offset] in ['=', #0]) do inc(offset);
        if (offset = start) or (offset >= length) or (data[offset] <> '=') then exit;
        inc(offset);
        while (offset < length) and (data[offset] <> #0) do inc(offset);
        if offset >= length then exit;
        inc(offset);
    end;
    ValidEnvironment := true;
end;

function GetEnvironmentVariable(process : PProcessContext; name : PChar) : PChar;
var
    data   : PChar;
    length : uint32;
    offset : uint32;
    size   : uint32;
    nameLength : uint32;
    index  : uint32;
    left   : char;
    right  : char;

begin
    GetEnvironmentVariable := nil;
    if name = nil then exit;
    nameLength := stringSize(name);
    if nameLength = 0 then exit;
    GetEnvironment(process, data, length);
    offset := 0;
    while offset < length do begin
        size := stringSize(@data[offset]);
        if (size > nameLength) and (data[offset + nameLength] = '=') then begin
            index := 0;
            while index < nameLength do begin
                left := data[offset + index];
                right := name[index];
                if left in ['A'..'Z'] then left := char(Ord(left) + 32);
                if right in ['A'..'Z'] then right := char(Ord(right) + 32);
                if left <> right then break;
                inc(index);
            end;
            if index = nameLength then exit(@data[offset + nameLength + 1]);
        end;
        inc(offset, size + 1);
    end;
end;

function ReplaceEnvironment(process : PProcessContext; data : Pointer; length : uint32) : Boolean;
var
    copy : PChar;

begin
    ReplaceEnvironment := false;
    if process = nil then exit;
    if (length = 1) and (data <> nil) and (PChar(data)^ = #0) then length := 0;
    if not ValidEnvironment(PChar(data), length) then exit;
    copy := nil;
    if length <> 0 then begin
        copy := PChar(kalloc(length));
        if copy = nil then exit;
        memcpy(uint32(data), uint32(copy), length);
    end;
    FreeEnvironment(process);
    process^.Environment := copy;
    process^.EnvironmentSize := length;
    process^.EnvironmentDefined := true;
    ReplaceEnvironment := true;
end;

function InheritEnvironment(parent, child : PProcessContext) : Boolean;
var
    data   : PChar;
    length : uint32;
    flags  : uint32;

begin
    InheritEnvironment := true;
    asm pushfd; cli; pop flags end;
    if ((parent <> nil) and parent^.EnvironmentDefined) or (defaults <> nil) then begin
        GetEnvironment(parent, data, length);
        InheritEnvironment := ReplaceEnvironment(child, data, length);
    end;
    asm push flags; popfd end;
end;

function ConfigureDefaults(data : Pointer; length : uint32) : Boolean;
var
    copy       : PChar;
    flags      : uint32;
    offset     : uint32;
    recordSize : uint32;
    extra      : uint32;

begin
    ConfigureDefaults := false;
    if not ValidEnvironment(PChar(data), length) then exit;
    extra := stringSize(FALLBACK_ENVIRONMENT) + 1;
    offset := 0;
    while offset < length do begin
        recordSize := stringSize(@PChar(data)[offset]);
        if (recordSize >= 5) and (PChar(data)[offset] in ['P', 'p']) and
            (PChar(data)[offset + 1] in ['A', 'a']) and (PChar(data)[offset + 2] in ['T', 't']) and
            (PChar(data)[offset + 3] in ['H', 'h']) and (PChar(data)[offset + 4] = '=') then begin
            extra := 0;
            break;
        end;
        inc(offset, recordSize + 1);
    end;
    if length > MAX_ENVIRONMENT_BYTES - extra then exit;
    copy := PChar(kalloc(length + extra));
    if copy = nil then exit;
    if length <> 0 then memcpy(uint32(data), uint32(copy), length);
    if extra <> 0 then memcpy(uint32(PChar(FALLBACK_ENVIRONMENT)), uint32(@copy[length]), extra);
    asm pushfd; cli; pop flags end;
    if defaults <> nil then kfree(void(defaults));
    defaults := copy;
    defaultsSize := length + extra;
    asm push flags; popfd end;
    ConfigureDefaults := true;
end;

procedure FreeEnvironment(process : PProcessContext);
begin
    if process = nil then exit;
    if process^.Environment <> nil then kfree(void(process^.Environment));
    process^.Environment := nil;
    process^.EnvironmentSize := 0;
    process^.EnvironmentDefined := false;
end;

end.
