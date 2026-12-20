unit ash.regex.values;

interface

uses
    ash.memory,
    ash.values,
    ash.regex;

function RegexCaptureTable(var arena : TAshArena; var regex : TAshRegex; text : PChar; var matched : TAshRegexMatch) : PAshValue;
function RegexMatchObject(var arena : TAshArena; var regex : TAshRegex; text : PChar; var matched : TAshRegexMatch) : PAshValue;
function RegexReplace(var arena : TAshArena; var regex : TAshRegex; text, replacement : PChar; var value : PAshValue; var budget : uint32) : Boolean;
function RegexSplit(var arena : TAshArena; var regex : TAshRegex; text : PChar; limit : uint32; var value : PAshValue; var budget : uint32) : Boolean;

implementation

uses
    ash.strings;

function Captured(capture : TAshRegexCapture) : Boolean;
begin
    Captured := (capture.Start >= 0) and (capture.Finish >= capture.Start);
end;

function SpanText(var arena : TAshArena; text : PChar; start, length : uint32) : PAshValue;
var
    data : PChar;

begin
    SpanText := nil;
    data := CopySpan(arena, @text[start], length);
    if data = nil then exit;
    SpanText := NewText(arena, data);
    ArenaFree(arena, data);
end;

function CaptureValue(var arena : TAshArena; text : PChar; capture : TAshRegexCapture) : PAshValue;
begin
    if Captured(capture) then exit(SpanText(arena, text, uint32(capture.Start), uint32(capture.Finish - capture.Start)));
    CaptureValue := NewText(arena, '');
end;

function CaptureName(var regex : TAshRegex; index : uint32; buffer : PChar) : PChar;
begin
    if regex.GroupNames[index] <> nil then exit(regex.GroupNames[index]);
    CaptureName := UInt32Text(index, buffer);
end;

function RegexCaptureTable(var arena : TAshArena; var regex : TAshRegex; text : PChar; var matched : TAshRegexMatch) : PAshValue;
var
    table   : PAshValue;
    member  : PAshValue;
    index   : uint32;
    digits  : array[0..10] of char;
    success : Boolean;

begin
    RegexCaptureTable := nil;
    table := NewHashtable(arena);
    if table = nil then exit;
    success := true;
    index := 0;
    while (index < regex.GroupCount) and success do begin
        if Captured(matched.Captures[index]) then begin
            member := CaptureValue(arena, text, matched.Captures[index]);
            success := (member <> nil) and AddProperty(arena, table, CaptureName(regex, index, @digits[0]), member, true);
            ReleaseValue(arena, member);
        end;
        inc(index);
    end;
    if success then RegexCaptureTable := table else ReleaseValue(arena, table);
end;

function GroupObject(var arena : TAshArena; name, text : PChar; capture : TAshRegexCapture) : PAshValue;
var
    value   : PAshValue;
    member  : PAshValue;
    start   : uint32;
    length  : uint32;
    success : Boolean;

begin
    GroupObject := nil;
    start := 0;
    length := 0;
    if Captured(capture) then begin
        start := uint32(capture.Start);
        length := uint32(capture.Finish - capture.Start);
    end;
    value := NewObject(arena);
    member := CaptureValue(arena, text, capture);
    success := (value <> nil) and (member <> nil) and AddProperty(arena, value, 'Value', member, true) and
        AddIntegerProperty(arena, value, 'Index', start, true) and AddIntegerProperty(arena, value, 'Length', length, true) and
        AddBooleanProperty(arena, value, 'Success', Captured(capture), true) and AddTextProperty(arena, value, 'Name', name, false);
    ReleaseValue(arena, member);
    if success then GroupObject := value else ReleaseValue(arena, value);
end;

function RegexMatchObject(var arena : TAshArena; var regex : TAshRegex; text : PChar; var matched : TAshRegexMatch) : PAshValue;
var
    value   : PAshValue;
    groups  : PAshValue;
    group   : PAshValue;
    index   : uint32;
    digits  : array[0..10] of char;
    success : Boolean;

begin
    RegexMatchObject := nil;
    value := GroupObject(arena, '0', text, matched.Captures[0]);
    groups := NewArray(arena);
    success := (value <> nil) and (groups <> nil);
    index := 0;
    while (index < regex.GroupCount) and success do begin
        group := GroupObject(arena, CaptureName(regex, index, @digits[0]), text, matched.Captures[index]);
        success := (group <> nil) and AppendValue(arena, groups, group);
        ReleaseValue(arena, group);
        inc(index);
    end;
    if success then success := AddProperty(arena, value, 'Groups', groups, false);
    ReleaseValue(arena, groups);
    if success then RegexMatchObject := value else ReleaseValue(arena, value);
end;

type
    TRegexText = record
        Data     : PChar;
        Used     : uint32;
        Capacity : uint32;
    end;

function AppendSpan(var arena : TAshArena; var buffer : TRegexText; source : PChar; length : uint32) : Boolean;
var
    required : uint32;
    capacity : uint32;
    data     : PChar;
    index    : uint32;

begin
    if length >= High(uint32) - buffer.Used then exit(false);
    required := buffer.Used + length + 1;
    if required > buffer.Capacity then begin
        capacity := buffer.Capacity;
        if capacity = 0 then capacity := 64;
        while capacity < required do begin
            if capacity > High(uint32) div 2 then capacity := required else capacity := capacity * 2;
        end;
        data := PChar(ArenaAlloc(arena, capacity));
        if data = nil then exit(false);
        index := 0;
        while index < buffer.Used do begin
            data[index] := buffer.Data[index];
            inc(index);
        end;
        ArenaFree(arena, buffer.Data);
        buffer.Data := data;
        buffer.Capacity := capacity;
    end;
    index := 0;
    while index < length do begin
        buffer.Data[buffer.Used] := source[index];
        inc(buffer.Used);
        inc(index);
    end;
    buffer.Data[buffer.Used] := #0;
    AppendSpan := true;
end;

function AppendReplacement(var arena : TAshArena; var regex : TAshRegex; var buffer : TRegexText; text, replacement : PChar; var matched : TAshRegexMatch) : Boolean;
var
    cursor  : PChar;
    start   : PChar;
    finish  : PChar;
    name    : PChar;
    index   : sint32;
    capture : TAshRegexCapture;
    success : Boolean;

begin
    cursor := replacement;
    while cursor^ <> #0 do begin
        if cursor^ <> '$' then begin
            if not AppendSpan(arena, buffer, cursor, 1) then exit(false);
            inc(cursor);
            continue;
        end;
        start := cursor;
        inc(cursor);
        if cursor^ = '$' then begin
            if not AppendSpan(arena, buffer, cursor, 1) then exit(false);
            inc(cursor);
            continue;
        end;
        index := -1;
        if cursor^ = '&' then begin
            index := 0;
            inc(cursor);
        end else if cursor^ = '{' then begin
            inc(cursor);
            finish := cursor;
            while not (finish^ in [#0, '}']) do inc(finish);
            if finish^ = '}' then begin
                name := CopySpan(arena, cursor, PtrUInt(finish) - PtrUInt(cursor));
                if name = nil then exit(false);
                index := RegexGroupIndex(regex, name);
                ArenaFree(arena, name);
                cursor := finish;
                inc(cursor);
            end else begin
                cursor := start;
                inc(cursor);
            end;
        end else if cursor^ in ['0'..'9'] then begin
            finish := cursor;
            while finish^ in ['0'..'9'] do inc(finish);
            name := CopySpan(arena, cursor, PtrUInt(finish) - PtrUInt(cursor));
            if name = nil then exit(false);
            index := RegexGroupIndex(regex, name);
            ArenaFree(arena, name);
            cursor := finish;
        end;
        if index < 0 then success := AppendSpan(arena, buffer, start, PtrUInt(cursor) - PtrUInt(start))
        else begin
            capture := matched.Captures[index];
            success := true;
            if Captured(capture) then success := AppendSpan(arena, buffer, @text[capture.Start], uint32(capture.Finish - capture.Start));
        end;
        if not success then exit(false);
    end;
    AppendReplacement := true;
end;

function RegexReplace(var arena : TAshArena; var regex : TAshRegex; text, replacement : PChar; var value : PAshValue; var budget : uint32) : Boolean;
var
    buffer   : TRegexText;
    matched  : TAshRegexMatch;
    status   : TAshRegexResult;
    start    : uint32;
    search   : uint32;
    length   : uint32;
    capture  : TAshRegexCapture;
    success  : Boolean;

begin
    value := nil;
    buffer.Data := nil;
    buffer.Used := 0;
    buffer.Capacity := 0;
    start := 0;
    search := 0;
    length := TextLength(text);
    success := true;
    while (search <= length) and success do begin
        status := FindRegexMatch(arena, regex, text, search, matched, budget);
        if status = arrNoMatch then break;
        if status = arrLimit then begin
            success := false;
            break;
        end;
        capture := matched.Captures[0];
        success := AppendSpan(arena, buffer, @text[start], uint32(capture.Start) - start) and
            AppendReplacement(arena, regex, buffer, text, replacement, matched);
        start := uint32(capture.Finish);
        search := start;
        if capture.Start = capture.Finish then inc(search);
    end;
    if success then success := AppendSpan(arena, buffer, @text[start], length - start);
    if success then value := NewText(arena, buffer.Data);
    ArenaFree(arena, buffer.Data);
    RegexReplace := value <> nil;
end;

function AppendCapture(var arena : TAshArena; values : PAshValue; text : PChar; start, length : uint32) : Boolean;
var
    item : PAshValue;

begin
    item := SpanText(arena, text, start, length);
    AppendCapture := (item <> nil) and AppendValue(arena, values, item);
    ReleaseValue(arena, item);
end;

function RegexSplit(var arena : TAshArena; var regex : TAshRegex; text : PChar; limit : uint32; var value : PAshValue; var budget : uint32) : Boolean;
var
    matched : TAshRegexMatch;
    status  : TAshRegexResult;
    start   : uint32;
    search  : uint32;
    length  : uint32;
    pieces  : uint32;
    index   : uint32;
    capture : TAshRegexCapture;
    success : Boolean;

begin
    value := NewArray(arena);
    if value = nil then exit(false);
    if limit = 0 then limit := High(uint32);
    start := 0;
    search := 0;
    length := TextLength(text);
    pieces := 1;
    success := true;
    while (search <= length) and (pieces < limit) and success do begin
        status := FindRegexMatch(arena, regex, text, search, matched, budget);
        if status = arrNoMatch then break;
        if status = arrLimit then begin
            success := false;
            break;
        end;
        capture := matched.Captures[0];
        success := AppendCapture(arena, value, text, start, uint32(capture.Start) - start);
        start := uint32(capture.Finish);
        search := start;
        if capture.Start = capture.Finish then inc(search);
        index := 1;
        while (index < regex.GroupCount) and success do begin
            capture := matched.Captures[index];
            if Captured(capture) then success := AppendCapture(arena, value, text, uint32(capture.Start), uint32(capture.Finish - capture.Start));
            inc(index);
        end;
        inc(pieces);
    end;
    if success then success := AppendCapture(arena, value, text, start, length - start);
    if not success then begin
        ReleaseValue(arena, value);
        value := nil;
    end;
    RegexSplit := success;
end;

end.
