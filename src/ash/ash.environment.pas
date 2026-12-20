unit ash.environment;

interface

uses
    ash.host,
    ash.memory;

function FindEnvironmentValue(var environment : TAshText; name : PChar) : PChar;
function SetEnvironmentValue(var host : TAshHost; var arena : TAshArena; name, value : PChar) : Boolean;

implementation

uses
    ash.strings;

function FindEnvironmentValue(var environment : TAshText; name : PChar) : PChar;
var
    offset : uint32;
    length : uint32;
    size   : uint32;

begin
    FindEnvironmentValue := nil;
    length := TextLength(name);
    if length = 0 then exit;
    offset := 0;
    while offset < environment.Length do begin
        size := TextLength(@environment.Data[offset]);
        if (size > length) and (environment.Data[offset + length] = '=') and
           StartsWithName(@environment.Data[offset], name, length) then exit(@environment.Data[offset + length + 1]);
        inc(offset, size + 1);
    end;
end;

function SetEnvironmentValue(var host : TAshHost; var arena : TAshArena; name, value : PChar) : Boolean;
var
    previous : TAshText;
    updated  : TAshText;
    nameSize : uint32;
    valueSize : uint32;
    offset   : uint32;
    size     : uint32;
    index    : uint32;

begin
    SetEnvironmentValue := false;
    if (host.LoadEnvironment = nil) or (host.StoreEnvironment = nil) then exit;
    nameSize := TextLength(name);
    if nameSize = 0 then exit;
    index := 0;
    while index < nameSize do begin
        if name[index] = '=' then exit;
        inc(index);
    end;
    previous.Data := nil;
    previous.Length := 0;
    if not host.LoadEnvironment(host.Context, arena, previous) then exit;
    valueSize := TextLength(value);
    if (nameSize > High(uint32) - valueSize - 2) or (previous.Length > High(uint32) - nameSize - valueSize - 2) then begin
        ArenaFree(arena, previous.Data);
        exit;
    end;
    updated.Data := PChar(ArenaAlloc(arena, previous.Length + nameSize + valueSize + 2));
    updated.Length := 0;
    if updated.Data <> nil then begin
        offset := 0;
        while offset < previous.Length do begin
            size := TextLength(@previous.Data[offset]);
            if not ((size > nameSize) and (previous.Data[offset + nameSize] = '=') and
                StartsWithName(@previous.Data[offset], name, nameSize)) then begin
                index := 0;
                while index <= size do begin
                    updated.Data[updated.Length] := previous.Data[offset + index];
                    inc(updated.Length);
                    inc(index);
                end;
            end;
            inc(offset, size + 1);
        end;
        if value <> nil then begin
            index := 0;
            while index < nameSize do begin
                updated.Data[updated.Length] := name[index];
                inc(updated.Length);
                inc(index);
            end;
            updated.Data[updated.Length] := '=';
            inc(updated.Length);
            index := 0;
            while index <= valueSize do begin
                updated.Data[updated.Length] := value[index];
                inc(updated.Length);
                inc(index);
            end;
        end;
        SetEnvironmentValue := host.StoreEnvironment(host.Context, updated);
        ArenaFree(arena, updated.Data);
    end;
    ArenaFree(arena, previous.Data);
end;

end.
