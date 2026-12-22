unit ash.methods;

interface

uses
    ash.memory,
    ash.values;

function InvokeValueMethod(var arena : TAshArena; receiver : PAshValue; name : PChar; var arguments : array of PAshValue; count : uint32; var value : PAshValue; var errorText : PChar) : Boolean;
function InvokeStaticMethod(var arena : TAshArena; typeName, name : PChar; var arguments : array of PAshValue; count : uint32; var value : PAshValue) : Boolean;
function ReadBuiltinStaticMember(var arena : TAshArena; typeName, name : PChar; var value : PAshValue) : Boolean;
function ReadEncodingProperty(var arena : TAshArena; receiver : PAshValue; name : PChar; var value : PAshValue) : Boolean;

implementation

uses
    ash.encoding,
    ash.strings;

function IsEncodingType(name : PChar) : Boolean;
begin
    IsEncodingType := SameName(name, 'System.Text.Encoding') or SameName(name, 'Text.Encoding') or SameName(name, 'Encoding');
end;

function ReadBuiltinStaticMember(var arena : TAshArena; typeName, name : PChar; var value : PAshValue) : Boolean;
var
    kind : TAshEncodingKind;
    bom  : Boolean;

begin
    value := nil;
    if IsEncodingType(typeName) then begin
        if SameName(name, 'Default') then value := NewEncoding(arena, aeUtf8, false)
        else if ParseEncoding(name, kind, bom) then value := NewEncoding(arena, kind, kind <> aeAscii);
    end else if (SameName(typeName, 'BitConverter') or SameName(typeName, 'System.BitConverter')) and SameName(name, 'IsLittleEndian') then
        value := NewBoolean(arena, true);
    ReadBuiltinStaticMember := value <> nil;
end;

function ReadEncodingProperty(var arena : TAshArena; receiver : PAshValue; name : PChar; var value : PAshValue) : Boolean;
begin
    value := nil;
    if SameName(name, 'CodePage') then value := NewInteger(arena, EncodingCodePage(receiver^.EncodingKind))
    else if SameName(name, 'WebName') then value := NewText(arena, EncodingWebName(receiver^.EncodingKind))
    else if SameName(name, 'IsSingleByte') then value := NewBoolean(arena, receiver^.EncodingKind = aeAscii);
    ReadEncodingProperty := value <> nil;
end;

function EncodingMethod(var arena : TAshArena; receiver : PAshValue; name : PChar; var arguments : array of PAshValue; count : uint32; var value : PAshValue; var errorText : PChar) : Boolean;
var
    bytes  : PAshValue;
    prefix : TAshEncodedBytes;
    size   : uint32;
    offset : uint64;
    length : uint64;
    data   : PUInt8;
    rejectedNul : Boolean;

begin
    value := nil;
    if SameName(name, 'GetPreamble') and (count = 0) then begin
        size := 0;
        if receiver^.EncodingBom then size := EncodingPreamble(receiver^.EncodingKind, prefix);
        value := NewBytes(arena, @prefix[0], size);
    end else if (SameName(name, 'GetBytes') or SameName(name, 'GetByteCount')) and (count = 1) then begin
        if (arguments[0] = nil) or (arguments[0]^.Kind <> avText) then exit(false);
        if SameName(name, 'GetBytes') then value := EncodeText(arena, arguments[0]^.Text, TextLength(arguments[0]^.Text), receiver^.EncodingKind, false)
        else if EncodedByteCount(arguments[0]^.Text, TextLength(arguments[0]^.Text), receiver^.EncodingKind, size) then value := NewInteger(arena, size);
    end else if SameName(name, 'GetString') and (count in [1, 3]) then begin
        if arguments[0] = nil then exit(false);
        bytes := ByteArrayFromValue(arena, arguments[0]);
        if bytes = nil then exit(false);
        offset := 0;
        length := bytes^.ByteCount;
        if (count = 3) and (not IntegerBits(arguments[1], aikUInt32, offset) or not IntegerBits(arguments[2], aikUInt32, length)) then begin
            ReleaseValue(arena, bytes);
            exit(false);
        end;
        if (offset <= bytes^.ByteCount) and (length <= uint64(bytes^.ByteCount) - offset) then begin
            data := PUInt8(PtrUInt(bytes^.Bytes) + PtrUInt(offset));
            value := DecodeText(arena, data, uint32(length), receiver^.EncodingKind, rejectedNul);
            if rejectedNul then errorText := 'Ash: decoded text contains an embedded NUL. Retain the data as a byte array.';
        end;
        ReleaseValue(arena, bytes);
    end;
    EncodingMethod := value <> nil;
end;

function IntegerWidth(kind : TAshIntegerKind) : uint32;
begin
    case kind of
        aikByte, aikSByte, aikInt16, aikUInt16: IntegerWidth := 2;
        aikInt32, aikUInt32: IntegerWidth := 4;
        aikInt64, aikUInt64: IntegerWidth := 8;
    end;
end;

function BitConverterMethod(var arena : TAshArena; name : PChar; var arguments : array of PAshValue; count : uint32; var value : PAshValue) : Boolean;
var
    bytes  : PAshValue;
    kind   : TAshIntegerKind;
    bits   : uint64;
    width  : uint32;
    index  : uint32;
    start  : uint64;
    valid  : Boolean;

begin
    value := nil;
    if SameName(name, 'GetBytes') then begin
        if (count <> 1) or (arguments[0] = nil) then exit(false);
        case arguments[0]^.Kind of
            avInteger: begin
                bits := uint64(arguments[0]^.Number);
                width := IntegerWidth(arguments[0]^.IntegerKind);
            end;
            avUnsigned: begin
                bits := arguments[0]^.UnsignedNumber;
                width := 8;
            end;
            avBoolean: begin
                bits := Ord(arguments[0]^.Truth);
                width := 1;
            end;
            else exit(false);
        end;
        value := NewBytes(arena, nil, width);
        if value = nil then exit(false);
        for index := 0 to width - 1 do
            value^.Bytes[index] := uint8((bits shr (index * 8)) and $FF);
        exit(true);
    end;
    if count <> 2 then exit(false);
    if SameName(name, 'ToInt16') then kind := aikInt16
    else if SameName(name, 'ToUInt16') then kind := aikUInt16
    else if SameName(name, 'ToInt32') then kind := aikInt32
    else if SameName(name, 'ToUInt32') then kind := aikUInt32
    else if SameName(name, 'ToInt64') then kind := aikInt64
    else if SameName(name, 'ToUInt64') then kind := aikUInt64
    else if SameName(name, 'ToBoolean') then kind := aikByte
    else exit(false);
    width := IntegerWidth(kind);
    if kind = aikByte then width := 1;
    if not IntegerBits(arguments[1], aikUInt32, start) then exit(false);
    bytes := ByteArrayFromValue(arena, arguments[0]);
    if bytes = nil then exit(false);
    valid := (start <= bytes^.ByteCount) and (width <= uint64(bytes^.ByteCount) - start);
    if valid then begin
        bits := 0;
        for index := 0 to width - 1 do
            bits := bits or (uint64(bytes^.Bytes[uint32(start) + index]) shl (index * 8));
        case kind of
            aikByte: value := NewBoolean(arena, bits <> 0);
            aikInt16: value := NewTypedInteger(arena, sint16(uint16(bits)), kind);
            aikInt32: value := NewTypedInteger(arena, sint32(uint32(bits)), kind);
            aikInt64: value := NewTypedInteger(arena, sint64(bits), kind);
            aikUInt64: value := NewUnsignedInteger(arena, bits);
            else value := NewTypedInteger(arena, sint64(bits), kind);
        end;
    end;
    ReleaseValue(arena, bytes);
    BitConverterMethod := value <> nil;
end;

function Base64Digit(ch : char) : sint32;
begin
    case ch of
        'A'..'Z': exit(Ord(ch) - Ord('A'));
        'a'..'z': exit(Ord(ch) - Ord('a') + 26);
        '0'..'9': exit(Ord(ch) - Ord('0') + 52);
        '+': exit(62);
        '/': exit(63);
        else exit(-1);
    end;
end;

function Base64Encode(var arena : TAshArena; source : PAshValue) : PAshValue;
var
    bytes    : PAshValue;
    alphabet : PChar;
    data     : PChar;
    length   : uint64;
    offset   : uint32;
    used     : uint32;
    group    : uint32;
    remaining : uint32;

begin
    Base64Encode := nil;
    bytes := ByteArrayFromValue(arena, source);
    if bytes = nil then exit;
    length := ((uint64(bytes^.ByteCount) + 2) div 3) * 4;
    if length >= High(uint32) then begin
        ReleaseValue(arena, bytes);
        exit;
    end;
    data := PChar(ArenaAlloc(arena, uint32(length) + 1));
    if data = nil then begin
        ReleaseValue(arena, bytes);
        exit;
    end;
    alphabet := 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
    offset := 0;
    used := 0;
    while offset < bytes^.ByteCount do begin
        remaining := bytes^.ByteCount - offset;
        group := uint32(bytes^.Bytes[offset]) shl 16;
        if remaining > 1 then group := group or (uint32(bytes^.Bytes[offset + 1]) shl 8);
        if remaining > 2 then group := group or bytes^.Bytes[offset + 2];
        data[used] := alphabet[(group shr 18) and 63];
        data[used + 1] := alphabet[(group shr 12) and 63];
        data[used + 2] := '=';
        data[used + 3] := '=';
        if remaining > 1 then data[used + 2] := alphabet[(group shr 6) and 63];
        if remaining > 2 then data[used + 3] := alphabet[group and 63];
        if remaining >= 3 then inc(offset, 3) else offset := bytes^.ByteCount;
        inc(used, 4);
    end;
    data[used] := #0;
    Base64Encode := NewText(arena, data);
    ArenaFree(arena, data);
    ReleaseValue(arena, bytes);
end;

function Base64Decode(var arena : TAshArena; text : PChar) : PAshValue;
var
    cursor : PChar;
    count  : uint32;
    pad    : uint32;
    length : uint32;
    block  : array[0..3] of uint32;
    index  : uint32;
    used   : uint32;
    digit  : sint32;
    value  : PAshValue;
    group  : uint32;

begin
    Base64Decode := nil;
    if text = nil then exit;
    cursor := text;
    count := 0;
    pad := 0;
    while cursor^ <> #0 do begin
        if not (cursor^ in [' ', #9, #10, #13]) then begin
            if cursor^ = '=' then begin
                inc(pad);
                if pad > 2 then exit;
            end else if (pad <> 0) or (Base64Digit(cursor^) < 0) then exit;
            inc(count);
        end;
        inc(cursor);
    end;
    if (count mod 4 <> 0) or (pad > count div 4 * 3) then exit;
    length := count div 4 * 3 - pad;
    value := NewBytes(arena, nil, length);
    if value = nil then exit;
    cursor := text;
    index := 0;
    used := 0;
    while cursor^ <> #0 do begin
        if not (cursor^ in [' ', #9, #10, #13]) then begin
            digit := Base64Digit(cursor^);
            if cursor^ = '=' then digit := 0;
            block[index] := uint32(digit);
            inc(index);
            if index = 4 then begin
                group := (block[0] shl 18) or (block[1] shl 12) or (block[2] shl 6) or block[3];
                if used < length then begin value^.Bytes[used] := uint8(group shr 16); inc(used); end;
                if used < length then begin value^.Bytes[used] := uint8(group shr 8); inc(used); end;
                if used < length then begin value^.Bytes[used] := uint8(group); inc(used); end;
                index := 0;
            end;
        end;
        inc(cursor);
    end;
    Base64Decode := value;
end;

function InvokeStaticMethod(var arena : TAshArena; typeName, name : PChar; var arguments : array of PAshValue; count : uint32; var value : PAshValue) : Boolean;
var
    length : uint64;
    kind   : TAshEncodingKind;
    bom    : Boolean;
    digits : array[0..20] of char;

begin
    value := nil;
    if SameName(typeName, 'BitConverter') or SameName(typeName, 'System.BitConverter') then
        exit(BitConverterMethod(arena, name, arguments, count, value));
    if count <> 1 then exit(false);
    if IsEncodingType(typeName) and SameName(name, 'GetEncoding') then begin
        if (arguments[0] <> nil) and ParseEncoding(ValueText(arguments[0], @digits[0]), kind, bom) then
            value := NewEncoding(arena, kind, kind <> aeAscii);
    end else if SameName(typeName, 'Convert') or SameName(typeName, 'System.Convert') then begin
        if SameName(name, 'ToBase64String') then value := Base64Encode(arena, arguments[0])
        else if SameName(name, 'FromBase64String') and (arguments[0] <> nil) and (arguments[0]^.Kind = avText) then
            value := Base64Decode(arena, arguments[0]^.Text);
    end else if SameName(typeName, 'Byte[]') and SameName(name, 'new') then begin
        if IntegerBits(arguments[0], aikUInt32, length) then value := NewBytes(arena, nil, uint32(length));
    end;
    InvokeStaticMethod := value <> nil;
end;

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
    number : uint8;

begin
    CollectionMethod := false;
    if receiver^.Kind = avBytes then begin
        if (count <> 1) or not (SameName(name, 'Contains') or SameName(name, 'IndexOf')) then exit;
        index := -1;
        if ByteValue(arguments[0], number) then begin
            index := 0;
            while (index < receiver^.ByteCount) and (receiver^.Bytes[uint32(index)] <> number) do inc(index);
            if index >= receiver^.ByteCount then index := -1;
        end;
        if SameName(name, 'Contains') then value := NewBoolean(arena, index >= 0)
        else value := NewInteger(arena, index);
        exit(value <> nil);
    end;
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

function InvokeValueMethod(var arena : TAshArena; receiver : PAshValue; name : PChar; var arguments : array of PAshValue; count : uint32; var value : PAshValue; var errorText : PChar) : Boolean;
var
    digits : array[0..20] of char;
    fullName : PChar;
    shortName : PChar;
    index : uint32;

begin
    value := nil;
    errorText := nil;
    InvokeValueMethod := false;
    if receiver = nil then exit;
    if (count = 0) and SameName(name, 'GetType') then begin
        fullName := ValueTypeName(receiver);
        shortName := fullName;
        index := 0;
        while fullName[index] <> #0 do begin
            if fullName[index] = '.' then shortName := @fullName[index + 1];
            inc(index);
        end;
        value := NewObject(arena);
        if value = nil then exit;
        if not AddTextProperty(arena, value, 'Name', shortName, true) or
           not AddTextProperty(arena, value, 'FullName', fullName, true) or
           not AddBooleanProperty(arena, value, 'IsArray', receiver^.Kind in [avArray, avBytes], true) then begin
            ReleaseValue(arena, value);
            value := nil;
            exit;
        end;
        exit(true);
    end;
    if (count = 0) and SameName(name, 'ToString') then begin
        value := NewText(arena, ValueText(receiver, @digits[0]));
        exit(value <> nil);
    end;
    if receiver^.Kind = avText then exit(StringMethod(arena, receiver, name, arguments, count, value));
    if receiver^.Kind = avEncoding then exit(EncodingMethod(arena, receiver, name, arguments, count, value, errorText));
    InvokeValueMethod := CollectionMethod(arena, receiver, name, arguments, count, value);
end;

end.
