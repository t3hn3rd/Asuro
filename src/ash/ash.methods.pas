unit ash.methods;

interface

uses
    ash.memory,
    ash.values;

function InvokeValueMethod(var arena : TAshArena; receiver : PAshValue; name : PChar; var arguments : array of PAshValue; count : uint32; var value : PAshValue) : Boolean;

implementation

uses
    ash.strings;

function MatchText(text, pattern : PChar; length : uint32) : Boolean;
var
    index : uint32;

begin
    index := 0;
    while index < length do begin
        if (text[index] = #0) or (text[index] <> pattern[index]) then exit(false);
        inc(index);
    end;
    MatchText := true;
end;

function TextIndex(text, pattern : PChar; start : uint32; last : Boolean) : sint64;
var
    length : uint32;
    offset : uint32;
    size   : uint32;

begin
    TextIndex := -1;
    length := TextLength(text);
    size := TextLength(pattern);
    if start > length then exit;
    offset := start;
    while (offset <= length) and (size <= length - offset) do begin
        if MatchText(@text[offset], pattern, size) then begin
            TextIndex := offset;
            if not last then exit;
        end;
        inc(offset);
    end;
end;

function TextValueSpan(var arena : TAshArena; text : PChar; length : uint32) : PAshValue;
var
    copy : PChar;

begin
    TextValueSpan := nil;
    copy := CopySpan(arena, text, length);
    if copy = nil then exit;
    TextValueSpan := NewText(arena, copy);
    ArenaFree(arena, copy);
end;

function TrimCharacter(ch : char; characters : PChar) : Boolean;
begin
    if characters = nil then exit(ch in [#9, #10, #11, #12, #13, ' ']);
    while characters^ <> #0 do begin
        if ch = characters^ then exit(true);
        inc(characters);
    end;
    TrimCharacter := false;
end;

function ReplaceLiteral(var arena : TAshArena; text, pattern, replacement : PChar; var value : PAshValue) : Boolean;
var
    length      : uint32;
    oldLength   : uint32;
    newLength   : uint32;
    offset      : uint32;
    occurrences : uint32;
    size        : uint64;
    data        : PChar;
    output      : uint32;
    index       : uint32;

begin
    value := nil;
    oldLength := TextLength(pattern);
    if oldLength = 0 then exit(false);
    length := TextLength(text);
    newLength := TextLength(replacement);
    offset := 0;
    occurrences := 0;
    while offset < length do begin
        if (oldLength <= length - offset) and MatchText(@text[offset], pattern, oldLength) then begin
            inc(occurrences);
            inc(offset, oldLength);
        end else inc(offset);
    end;
    size := uint64(length - occurrences * oldLength) + uint64(occurrences) * newLength;
    if size >= High(uint32) then exit(false);
    data := PChar(ArenaAlloc(arena, uint32(size) + 1));
    if data = nil then exit(false);
    offset := 0;
    output := 0;
    while offset < length do begin
        if (oldLength <= length - offset) and MatchText(@text[offset], pattern, oldLength) then begin
            index := 0;
            while index < newLength do begin
                data[output] := replacement[index];
                inc(output);
                inc(index);
            end;
            inc(offset, oldLength);
        end else begin
            data[output] := text[offset];
            inc(output);
            inc(offset);
        end;
    end;
    data[output] := #0;
    value := NewText(arena, data);
    ArenaFree(arena, data);
    ReplaceLiteral := value <> nil;
end;

function AppendTextPart(var arena : TAshArena; values : PAshValue; text : PChar; length : uint32) : Boolean;
var
    item : PAshValue;

begin
    item := TextValueSpan(arena, text, length);
    AppendTextPart := (item <> nil) and AppendValue(arena, values, item);
    ReleaseValue(arena, item);
end;

function SplitLiteral(var arena : TAshArena; text, separator : PChar; limit : uint32; var value : PAshValue) : Boolean;
var
    start  : uint32;
    offset : uint32;
    length : uint32;
    size   : uint32;
    found  : Boolean;
    valid  : Boolean;

begin
    value := NewArray(arena);
    if value = nil then exit(false);
    length := TextLength(text);
    size := TextLength(separator);
    if (separator <> nil) and (size = 0) then begin
        ReleaseValue(arena, value);
        value := nil;
        exit(false);
    end;
    if separator = nil then size := 1;
    start := 0;
    offset := 0;
    valid := true;
    while (offset < length) and (value^.Count + 1 < limit) and valid do begin
        if separator = nil then found := TrimCharacter(text[offset], nil)
        else found := (size <= length - offset) and MatchText(@text[offset], separator, size);
        if found then begin
            valid := AppendTextPart(arena, value, @text[start], offset - start);
            inc(offset, size);
            start := offset;
        end else inc(offset);
    end;
    if valid and (limit > 0) then valid := AppendTextPart(arena, value, @text[start], length - start);
    if not valid then begin
        ReleaseValue(arena, value);
        value := nil;
    end;
    SplitLiteral := valid;
end;

function StringMethod(var arena : TAshArena; receiver : PAshValue; name : PChar; var arguments : array of PAshValue; count : uint32; var value : PAshValue) : Boolean;
var
    text       : PChar;
    first      : PChar;
    second     : PChar;
    length     : uint32;
    start      : uint32;
    finish     : uint32;
    size       : uint32;
    index      : uint32;
    number     : sint64;
    limit      : uint32;
    data       : PChar;
    firstBuf   : array[0..20] of char;
    secondBuf  : array[0..20] of char;
    upper      : Boolean;

begin
    StringMethod := false;
    text := receiver^.Text;
    length := TextLength(text);
    first := nil;
    second := nil;
    if count > 0 then first := ValueText(arguments[0], @firstBuf[0]);
    if count > 1 then second := ValueText(arguments[1], @secondBuf[0]);
    if SameName(name, 'Trim') or SameName(name, 'TrimStart') or SameName(name, 'TrimEnd') then begin
        if count > 1 then exit;
        start := 0;
        finish := length;
        if not SameName(name, 'TrimEnd') then
            while (start < finish) and TrimCharacter(text[start], first) do inc(start);
        if not SameName(name, 'TrimStart') then
            while (finish > start) and TrimCharacter(text[finish - 1], first) do dec(finish);
        value := TextValueSpan(arena, @text[start], finish - start);
    end else if SameName(name, 'ToUpper') or SameName(name, 'ToLower') or SameName(name, 'ToUpperInvariant') or SameName(name, 'ToLowerInvariant') then begin
        if count <> 0 then exit;
        data := CopySpan(arena, text, length);
        if data = nil then exit;
        upper := SameName(name, 'ToUpper') or SameName(name, 'ToUpperInvariant');
        index := 0;
        while index < length do begin
            if upper then begin
                if data[index] in ['a'..'z'] then data[index] := char(Ord(data[index]) - 32);
            end else if data[index] in ['A'..'Z'] then data[index] := char(Ord(data[index]) + 32);
            inc(index);
        end;
        value := NewText(arena, data);
        ArenaFree(arena, data);
    end else if SameName(name, 'Substring') then begin
        if (count < 1) or (count > 2) or not ParseInteger(first, number) or (number < 0) or (number > length) then exit;
        start := uint32(number);
        size := length - start;
        if count = 2 then begin
            if not ParseInteger(second, number) or (number < 0) or (number > size) then exit;
            size := uint32(number);
        end;
        value := TextValueSpan(arena, @text[start], size);
    end else if SameName(name, 'Contains') or SameName(name, 'StartsWith') or SameName(name, 'EndsWith') then begin
        if count <> 1 then exit;
        size := TextLength(first);
        if SameName(name, 'Contains') then value := NewBoolean(arena, TextIndex(text, first, 0, false) >= 0)
        else if SameName(name, 'StartsWith') then value := NewBoolean(arena, (size <= length) and MatchText(text, first, size))
        else value := NewBoolean(arena, (size <= length) and MatchText(@text[length - size], first, size));
    end else if SameName(name, 'IndexOf') or SameName(name, 'LastIndexOf') then begin
        if (count < 1) or (count > 2) then exit;
        if (count = 2) and SameName(name, 'LastIndexOf') then exit;
        start := 0;
        if count = 2 then begin
            if not ParseInteger(second, number) or (number < 0) or (number > length) then exit;
            start := uint32(number);
        end;
        value := NewInteger(arena, TextIndex(text, first, start, SameName(name, 'LastIndexOf')));
    end else if SameName(name, 'Replace') then begin
        if count <> 2 then exit;
        exit(ReplaceLiteral(arena, text, first, second, value));
    end else if SameName(name, 'Split') then begin
        if count > 2 then exit;
        limit := High(uint32);
        if count = 2 then begin
            if not ParseInteger(second, number) or (number < 0) or (number > High(uint32)) then exit;
            limit := uint32(number);
        end;
        exit(SplitLiteral(arena, text, first, limit, value));
    end;
    StringMethod := value <> nil;
end;

function MethodEqual(left, right : PAshValue) : Boolean;
begin
    if (left <> nil) and (right <> nil) and (left^.Kind = avText) and (right^.Kind = avText) then
        exit((TextLength(left^.Text) = TextLength(right^.Text)) and MatchText(left^.Text, right^.Text, TextLength(right^.Text)));
    MethodEqual := ValuesEqual(left, right);
end;

function CollectionMethod(var arena : TAshArena; receiver : PAshValue; name : PChar; var arguments : array of PAshValue; count : uint32; var value : PAshValue) : Boolean;
var
    item   : PAshValueItem;
    member : PAshProperty;
    index  : sint64;
    key    : PChar;
    digits : array[0..20] of char;

begin
    CollectionMethod := false;
    if receiver^.Kind = avArray then begin
        if (count = 1) and (SameName(name, 'Contains') or SameName(name, 'IndexOf')) then begin
            item := receiver^.First;
            index := 0;
            while (item <> nil) and not MethodEqual(item^.Value, arguments[0]) do begin
                inc(index);
                item := item^.Next;
            end;
            if SameName(name, 'Contains') then value := NewBoolean(arena, item <> nil)
            else begin
                if item = nil then index := -1;
                value := NewInteger(arena, index);
            end;
            exit(value <> nil);
        end;
        exit;
    end;
    if receiver^.Kind <> avHashtable then exit;
    if (count = 0) and SameName(name, 'Clear') then begin
        ClearHashtable(arena, receiver);
        exit(true);
    end;
    if count = 0 then exit;
    key := ValueText(arguments[0], @digits[0]);
    if (count = 1) and (SameName(name, 'Contains') or SameName(name, 'ContainsKey')) then
        value := NewBoolean(arena, FindProperty(receiver, key) <> nil)
    else if (count = 1) and SameName(name, 'ContainsValue') then begin
        member := receiver^.Properties;
        while (member <> nil) and not MethodEqual(member^.Value, arguments[0]) do member := member^.Next;
        value := NewBoolean(arena, member <> nil);
    end else if (count = 1) and SameName(name, 'Remove') then exit(RemoveHashtableProperty(arena, receiver, key))
    else if (count = 2) and SameName(name, 'Add') then begin
        if ContainsReference(arguments[1], receiver, 0) then exit;
        exit(AddProperty(arena, receiver, key, arguments[1], true));
    end;
    CollectionMethod := value <> nil;
end;

function InvokeValueMethod(var arena : TAshArena; receiver : PAshValue; name : PChar; var arguments : array of PAshValue; count : uint32; var value : PAshValue) : Boolean;
var
    digits : array[0..20] of char;

begin
    value := nil;
    InvokeValueMethod := false;
    if receiver = nil then exit;
    if (count = 0) and SameName(name, 'ToString') then begin
        value := NewText(arena, ValueText(receiver, @digits[0]));
        exit(value <> nil);
    end;
    if receiver^.Kind = avText then exit(StringMethod(arena, receiver, name, arguments, count, value));
    InvokeValueMethod := CollectionMethod(arena, receiver, name, arguments, count, value);
end;

end.
