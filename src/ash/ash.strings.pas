unit ash.strings;

interface

uses
    ash.memory;

function TextLength(value : PChar) : uint32;
function SameName(first, second : PChar) : Boolean;
function CompareNames(first, second : PChar) : sint32;
function StartsWithName(value, prefix : PChar; length : uint32) : Boolean;
function MatchWildcard(value, pattern : PChar) : Boolean;
function MatchWildcardMode(value, pattern : PChar; caseSensitive : Boolean) : Boolean;
function CopySpan(var arena : TAshArena; source : PChar; length : uint32) : PChar;
function UInt32Text(value : uint32; buffer : PChar) : PChar;

implementation

function Fold(value : char) : char; forward;

function TextLength(value : PChar) : uint32;
begin
    TextLength := 0;
    if value = nil then exit;
    while value[TextLength] <> #0 do inc(TextLength);
end;

function MatchWildcardMode(value, pattern : PChar; caseSensitive : Boolean) : Boolean;
var
    star  : PChar;
    retry : PChar;

begin
    MatchWildcardMode := false;
    if (value = nil) or (pattern = nil) then exit;
    star := nil;
    retry := nil;
    while value^ <> #0 do begin
        if pattern^ = '*' then begin
            inc(pattern);
            star := pattern;
            retry := value;
        end else if (pattern^ = '?') or (caseSensitive and (pattern^ = value^)) or
            (not caseSensitive and (Fold(pattern^) = Fold(value^))) then begin
            inc(value);
            inc(pattern);
        end else if star <> nil then begin
            inc(retry);
            value := retry;
            pattern := star;
        end else exit;
    end;
    while pattern^ = '*' do inc(pattern);
    MatchWildcardMode := pattern^ = #0;
end;

function MatchWildcard(value, pattern : PChar) : Boolean;
begin
    MatchWildcard := MatchWildcardMode(value, pattern, false);
end;

function Fold(value : char) : char;
begin
    Fold := value;
    if value in ['A'..'Z'] then Fold := char(Ord(value) + Ord('a') - Ord('A'));
end;

function SameName(first, second : PChar) : Boolean;
begin
    SameName := false;
    if (first = nil) or (second = nil) then exit;
    while Fold(first^) = Fold(second^) do begin
        if first^ = #0 then exit(true);
        inc(first);
        inc(second);
    end;
end;

function CompareNames(first, second : PChar) : sint32;
begin
    while Fold(first^) = Fold(second^) do begin
        if first^ = #0 then exit(0);
        inc(first);
        inc(second);
    end;
    CompareNames := Ord(Fold(first^)) - Ord(Fold(second^));
end;

function StartsWithName(value, prefix : PChar; length : uint32) : Boolean;
begin
    while length > 0 do begin
        if (value^ = #0) or (Fold(value^) <> Fold(prefix^)) then exit(false);
        inc(value);
        inc(prefix);
        dec(length);
    end;
    StartsWithName := true;
end;

function CopySpan(var arena : TAshArena; source : PChar; length : uint32) : PChar;
var
    index : uint32;
    value : PChar;

begin
    CopySpan := nil;
    if source = nil then exit;
    if length = High(uint32) then exit;
    value := PChar(ArenaAlloc(arena, length + 1));
    if value = nil then exit;
    index := 0;
    while index < length do begin
        value[index] := source[index];
        inc(index);
    end;
    value[length] := #0;
    CopySpan := value;
end;

function UInt32Text(value : uint32; buffer : PChar) : PChar;
var
    index : uint32;

begin
    index := 10;
    buffer[index] := #0;
    repeat
        dec(index);
        buffer[index] := char(Ord('0') + value mod 10);
        value := value div 10;
    until value = 0;
    UInt32Text := @buffer[index];
end;

end.
