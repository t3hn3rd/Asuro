unit ash.modules.data;

interface

uses
    ash.memory,
    ash.modules;

function RegisterDataCommands(var arena : TAshArena; ownerModule : PAshModule) : Boolean;

implementation

uses
    ash.encoding,
    ash.runtime,
    ash.host,
    ash.values,
    ash.decimal,
    ash.regex,
    ash.regex.values,
    ash.strings,
    ash.format,
    ash.modules.pipeline;

type
    PTextBuffer = ^TTextBuffer;
    TTextBuffer = record
        Arena    : PAshArena;
        Data     : PChar;
        Used     : uint32;
        Capacity : uint32;
        Failed   : Boolean;
    end;
    TJsonReader = record
        Arena     : PAshArena;
        Source    : PChar;
        AsTable   : Boolean;
        MaxDepth  : uint32;
    end;

procedure InitBuffer(var buffer : TTextBuffer; var arena : TAshArena);
begin
    buffer.Arena := @arena;
    buffer.Data := nil;
    buffer.Used := 0;
    buffer.Capacity := 0;
    buffer.Failed := false;
end;

procedure AppendSpan(var buffer : TTextBuffer; source : PChar; length : uint32);
var
    capacity : uint32;
    data     : PChar;
    index    : uint32;

begin
    if buffer.Failed then exit;
    if length >= High(uint32) - buffer.Used then begin
        buffer.Failed := true;
        exit;
    end;
    if buffer.Used + length + 1 > buffer.Capacity then begin
        capacity := buffer.Capacity;
        if capacity = 0 then capacity := 128;
        while capacity < buffer.Used + length + 1 do begin
            if capacity > High(uint32) div 2 then begin
                buffer.Failed := true;
                exit;
            end;
            capacity := capacity * 2;
        end;
        data := PChar(ArenaAlloc(buffer.Arena^, capacity));
        if data = nil then begin
            buffer.Failed := true;
            exit;
        end;
        index := 0;
        while index < buffer.Used do begin
            data[index] := buffer.Data[index];
            inc(index);
        end;
        ArenaFree(buffer.Arena^, buffer.Data);
        buffer.Data := data;
        buffer.Capacity := capacity;
    end;
    index := 0;
    while index < length do begin
        buffer.Data[buffer.Used + index] := source[index];
        inc(index);
    end;
    inc(buffer.Used, length);
    buffer.Data[buffer.Used] := #0;
end;

procedure AppendText(var buffer : TTextBuffer; source : PChar);
begin
    AppendSpan(buffer, source, TextLength(source));
end;

procedure AppendChar(var buffer : TTextBuffer; value : char);
begin
    AppendSpan(buffer, @value, 1);
end;

procedure CaptureFormatted(context : Pointer; text : PChar);
begin
    AppendText(PTextBuffer(context)^, text);
end;

function ParameterText(arguments : PAshArgument; name : PChar) : PChar;
var
    item : PAshArgument;

begin
    item := BoundArgument(arguments, name);
    if item = nil then exit(nil);
    ParameterText := item^.Value;
end;

function PathArgument(arguments : PAshArgument) : PChar;
begin
    PathArgument := ParameterText(arguments, '-LiteralPath');
    if PathArgument = nil then PathArgument := ParameterText(arguments, '-Path');
    if PathArgument = nil then PathArgument := ParameterText(arguments, '-FilePath');
end;

function FileEncoding(var session : TAshSession; arguments : PAshArgument; var kind : TAshEncodingKind; var bom, explicitEncoding : Boolean) : Boolean;
var
    argument : PAshArgument;

begin
    kind := aeUtf8;
    bom := false;
    argument := BoundArgument(arguments, '-Encoding');
    explicitEncoding := argument <> nil;
    if argument = nil then exit(true);
    FileEncoding := ResolveEncoding(argument^.Resolved, argument^.Value, kind, bom);
    if not FileEncoding then WriteError(session, 'Ash: unsupported text encoding.');
end;

function SaveBuffer(var session : TAshSession; path : PChar; var buffer : TTextBuffer; arguments : PAshArgument; append, noClobber : Boolean) : Boolean;
var
    stream : TAshFileStream;
    mode   : TAshFileMode;
    kind   : TAshDirectoryKind;
    size   : uint32;
    offset : uint32;
    count  : uint32;
    encoding : TAshEncodingKind;
    bom      : Boolean;
    explicitEncoding : Boolean;
    encoded  : PAshValue;
    data     : PUInt8;
    length   : uint32;

begin
    SaveBuffer := false;
    if buffer.Failed or (path = nil) or (session.Host.OpenStream = nil) or
       (session.Host.WriteStream = nil) or (session.Host.CloseStream = nil) then exit;
    if not FileEncoding(session, arguments, encoding, bom, explicitEncoding) then exit;
    if noClobber then begin
        if session.Host.ItemInfo = nil then exit;
        if session.Host.ItemInfo(session.Host.Context, path, kind, size) then exit;
    end;
    if not ShouldProcess(session, path, nil) then exit(true);
    encoded := nil;
    if not append then begin
        encoded := EncodeText(session.Arena^, buffer.Data, buffer.Used, encoding, bom);
        if encoded = nil then exit;
    end;
    if append then mode := afmAppend else mode := afmReplace;
    if not session.Host.OpenStream(session.Host.Context, path, mode, stream) then begin
        ReleaseValue(session.Arena^, encoded);
        exit;
    end;
    if append then begin
        if stream.Device then begin
            session.Host.CloseStream(session.Host.Context, stream);
            exit;
        end;
        if stream.Offset > 0 then begin
            bom := false;
            if not explicitEncoding and not DetectFileEncoding(session.Host, path, encoding) then begin
                session.Host.CloseStream(session.Host.Context, stream);
                exit;
            end;
        end;
        encoded := EncodeText(session.Arena^, buffer.Data, buffer.Used, encoding, bom);
        if encoded = nil then begin
            session.Host.CloseStream(session.Host.Context, stream);
            exit;
        end;
    end;
    data := encoded^.Bytes;
    length := encoded^.ByteCount;
    if stream.Device then begin
        count := session.Host.WriteStream(session.Host.Context, stream, data, length);
        session.Host.CloseStream(session.Host.Context, stream);
        ReleaseValue(session.Arena^, encoded);
        exit(count = length);
    end;
    offset := 0;
    while offset < length do begin
        count := session.Host.WriteStream(session.Host.Context, stream, @data[offset], length - offset);
        if (count = 0) or (count > length - offset) then break;
        inc(offset, count);
    end;
    session.Host.CloseStream(session.Host.Context, stream);
    ReleaseValue(session.Arena^, encoded);
    SaveBuffer := offset = length;
end;

function FormatInput(var session : TAshSession; arguments : PAshArgument; var buffer : TTextBuffer) : Boolean;
var
    values : PAshValue;

begin
    InitBuffer(buffer, session.Arena^);
    if not PipelineValues(session, arguments, values) then exit(false);
    FormatInput := FormatValue(session.Arena^, values, @buffer, @CaptureFormatted) and not buffer.Failed;
    ReleaseValue(session.Arena^, values);
end;

function CmdOutString(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session : PAshSession;
    buffer  : TTextBuffer;
    start   : uint32;
    finish  : uint32;
    text    : PChar;
    success : Boolean;

begin
    session := PAshSession(context);
    success := FormatInput(session^, arguments, buffer);
    if success and (BoundArgument(arguments, '-Stream') <> nil) then begin
        start := 0;
        while success and (start < buffer.Used) do begin
            finish := start;
            while (finish < buffer.Used) and (buffer.Data[finish] <> #10) do inc(finish);
            text := CopySpan(session^.Arena^, @buffer.Data[start], finish - start);
            success := (text <> nil) and EmitTextValue(session^, text);
            ArenaFree(session^.Arena^, text);
            start := finish + 1;
        end;
    end else if success then begin
        if buffer.Data = nil then success := EmitTextValue(session^, '')
        else success := EmitTextValue(session^, buffer.Data);
    end;
    ArenaFree(session^.Arena^, buffer.Data);
    CmdOutString := success;
end;

function CmdOutFile(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session : PAshSession;
    buffer  : TTextBuffer;
    success : Boolean;

begin
    session := PAshSession(context);
    success := FormatInput(session^, arguments, buffer);
    if success then success := SaveBuffer(session^, PathArgument(arguments), buffer, arguments,
        BoundArgument(arguments, '-Append') <> nil, BoundArgument(arguments, '-NoClobber') <> nil);
    ArenaFree(session^.Arena^, buffer.Data);
    if not success then WriteError(session^, 'Out-File: could not write output.');
    CmdOutFile := success;
end;

procedure JsonQuote(var buffer : TTextBuffer; text : PChar);
const
    HEX : PChar = '0123456789abcdef';

begin
    AppendChar(buffer, '"');
    if text <> nil then while text^ <> #0 do begin
        case text^ of
            '"': AppendText(buffer, '\"');
            '\': AppendText(buffer, '\\');
            #8: AppendText(buffer, '\b');
            #9: AppendText(buffer, '\t');
            #10: AppendText(buffer, '\n');
            #13: AppendText(buffer, '\r');
            else begin
                if Ord(text^) < 32 then begin
                    AppendText(buffer, '\u00');
                    AppendChar(buffer, HEX[Ord(text^) shr 4]);
                    AppendChar(buffer, HEX[Ord(text^) and 15]);
                end else AppendChar(buffer, text^);
            end;
        end;
        inc(text);
    end;
    AppendChar(buffer, '"');
end;

procedure JsonIndent(var buffer : TTextBuffer; depth : uint32; compress : Boolean);
var
    index : uint32;

begin
    if compress then exit;
    AppendChar(buffer, #10);
    for index := 1 to depth * 2 do AppendChar(buffer, ' ');
end;

function WriteJson(var buffer : TTextBuffer; value : PAshValue; depth, maxDepth : uint32; compress : Boolean) : Boolean;
var
    item   : PAshValueItem;
    member : PAshProperty;
    digits : array[0..20] of char;
    index  : uint32;

begin
    if buffer.Failed then exit(false);
    if value = nil then AppendText(buffer, 'null')
    else case value^.Kind of
        avText, avScriptBlock: JsonQuote(buffer, value^.Text);
        avEncoding: JsonQuote(buffer, EncodingWebName(value^.EncodingKind));
        avStream: JsonQuote(buffer, ValueTypeName(value));
        avInteger: AppendText(buffer, IntegerText(value^.Number, @digits[0]));
        avUnsigned, avDecimal: AppendText(buffer, ValueText(value, @digits[0]));
        avBoolean: if value^.Truth then AppendText(buffer, 'true') else AppendText(buffer, 'false');
        avReference: begin
            if depth > maxDepth then exit(false);
            AppendChar(buffer, '{');
            JsonIndent(buffer, depth + 1, compress);
            JsonQuote(buffer, 'Value');
            AppendChar(buffer, ':');
            if not compress then AppendChar(buffer, ' ');
            if not WriteJson(buffer, value^.ReferencedValue, depth + 1, maxDepth, compress) then exit(false);
            JsonIndent(buffer, depth, compress);
            AppendChar(buffer, '}');
        end;
        avArray: begin
            if depth > maxDepth then exit(false);
            AppendChar(buffer, '[');
            item := value^.First;
            while item <> nil do begin
                JsonIndent(buffer, depth + 1, compress);
                if not WriteJson(buffer, item^.Value, depth + 1, maxDepth, compress) then exit(false);
                item := item^.Next;
                if item <> nil then AppendChar(buffer, ',');
            end;
            if value^.First <> nil then JsonIndent(buffer, depth, compress);
            AppendChar(buffer, ']');
        end;
        avBytes: begin
            if depth > maxDepth then exit(false);
            AppendChar(buffer, '[');
            index := 0;
            while index < value^.ByteCount do begin
                if index <> 0 then AppendChar(buffer, ',');
                JsonIndent(buffer, depth + 1, compress);
                AppendText(buffer, UInt32Text(value^.Bytes[index], @digits[0]));
                inc(index);
            end;
            if index <> 0 then JsonIndent(buffer, depth, compress);
            AppendChar(buffer, ']');
        end;
        avObject, avHashtable: begin
            if depth > maxDepth then exit(false);
            AppendChar(buffer, '{');
            member := value^.Properties;
            while member <> nil do begin
                JsonIndent(buffer, depth + 1, compress);
                JsonQuote(buffer, member^.Name);
                AppendChar(buffer, ':');
                if not compress then AppendChar(buffer, ' ');
                if not WriteJson(buffer, member^.Value, depth + 1, maxDepth, compress) then exit(false);
                member := member^.Next;
                if member <> nil then AppendChar(buffer, ',');
            end;
            if value^.Properties <> nil then JsonIndent(buffer, depth, compress);
            AppendChar(buffer, '}');
        end;
    end;
    WriteJson := not buffer.Failed;
end;

function JsonDepth(arguments : PAshArgument; fallback : uint32; var depth : uint32) : Boolean;
var
    text   : PChar;
    number : sint64;

begin
    depth := fallback;
    text := ParameterText(arguments, '-Depth');
    if text = nil then exit(true);
    JsonDepth := ParseInteger(text, number) and (number >= 0) and (number <= 64);
    if JsonDepth then depth := uint32(number);
end;

function CmdConvertToJson(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session : PAshSession;
    values  : PAshValue;
    value   : PAshValue;
    buffer  : TTextBuffer;
    depth   : uint32;
    success : Boolean;

begin
    session := PAshSession(context);
    if not JsonDepth(arguments, 2, depth) or not PipelineValues(session^, arguments, values) then exit(false);
    value := values;
    if (values^.Count = 1) and (BoundArgument(arguments, '-AsArray') = nil) then value := values^.First^.Value;
    InitBuffer(buffer, session^.Arena^);
    success := WriteJson(buffer, value, 0, depth, BoundArgument(arguments, '-Compress') <> nil);
    if success then success := EmitTextValue(session^, buffer.Data)
    else WriteError(session^, 'ConvertTo-Json: depth or memory limit exceeded.');
    ArenaFree(session^.Arena^, buffer.Data);
    ReleaseValue(session^.Arena^, values);
    CmdConvertToJson := success;
end;

procedure JsonWhitespace(var reader : TJsonReader);
begin
    while reader.Source^ in [' ', #9, #10, #13] do inc(reader.Source);
end;

function JsonHex(var reader : TJsonReader; var code : uint32) : Boolean;
var
    index : uint32;
    digit : uint32;

begin
    code := 0;
    for index := 1 to 4 do begin
        case reader.Source^ of
            '0'..'9': digit := Ord(reader.Source^) - Ord('0');
            'a'..'f': digit := Ord(reader.Source^) - Ord('a') + 10;
            'A'..'F': digit := Ord(reader.Source^) - Ord('A') + 10;
            else exit(false);
        end;
        code := code * 16 + digit;
        inc(reader.Source);
    end;
    JsonHex := true;
end;

procedure AppendUtf8(var buffer : TTextBuffer; code : uint32);
begin
    if code < $80 then AppendChar(buffer, char(code))
    else if code < $800 then begin
        AppendChar(buffer, char($C0 or (code shr 6)));
        AppendChar(buffer, char($80 or (code and $3F)));
    end else if code < $10000 then begin
        AppendChar(buffer, char($E0 or (code shr 12)));
        AppendChar(buffer, char($80 or ((code shr 6) and $3F)));
        AppendChar(buffer, char($80 or (code and $3F)));
    end else begin
        AppendChar(buffer, char($F0 or (code shr 18)));
        AppendChar(buffer, char($80 or ((code shr 12) and $3F)));
        AppendChar(buffer, char($80 or ((code shr 6) and $3F)));
        AppendChar(buffer, char($80 or (code and $3F)));
    end;
end;

function ReadJsonString(var reader : TJsonReader) : PChar;
var
    buffer  : TTextBuffer;
    code    : uint32;
    lowCode : uint32;
    success : Boolean;

begin
    ReadJsonString := nil;
    if reader.Source^ <> '"' then exit;
    inc(reader.Source);
    InitBuffer(buffer, reader.Arena^);
    AppendText(buffer, '');
    success := true;
    while success and not buffer.Failed and not (reader.Source^ in ['"', #0]) do begin
        if reader.Source^ = '\' then begin
            inc(reader.Source);
            case reader.Source^ of
                '"', '\', '/': AppendChar(buffer, reader.Source^);
                'b': AppendChar(buffer, #8);
                'f': AppendChar(buffer, #12);
                'n': AppendChar(buffer, #10);
                'r': AppendChar(buffer, #13);
                't': AppendChar(buffer, #9);
                'u': begin
                    inc(reader.Source);
                    success := JsonHex(reader, code);
                    if success and (code >= $D800) and (code <= $DBFF) then begin
                        success := (reader.Source^ = '\') and (reader.Source[1] = 'u');
                        if success then begin
                            inc(reader.Source, 2);
                            success := JsonHex(reader, lowCode) and (lowCode >= $DC00) and (lowCode <= $DFFF);
                            if success then code := $10000 + (code - $D800) * 1024 + lowCode - $DC00;
                        end;
                    end;
                    if success and (code <> 0) and not ((code >= $D800) and (code <= $DFFF)) then AppendUtf8(buffer, code)
                    else success := false;
                    continue;
                end;
                else success := false;
            end;
        end else if Ord(reader.Source^) < 32 then success := false
        else AppendChar(buffer, reader.Source^);
        if success then inc(reader.Source);
    end;
    if success and not buffer.Failed and (reader.Source^ = '"') then begin
        inc(reader.Source);
        ReadJsonString := buffer.Data;
    end else ArenaFree(reader.Arena^, buffer.Data);
end;

function JsonLiteral(var reader : TJsonReader; literal : PChar) : Boolean;
begin
    while literal^ <> #0 do begin
        if reader.Source^ <> literal^ then exit(false);
        inc(literal);
        inc(reader.Source);
    end;
    JsonLiteral := true;
end;

function ReadJson(var reader : TJsonReader; depth : uint32; var value : PAshValue) : Boolean;
var
    key     : PChar;
    text    : PChar;
    start   : PChar;
    member  : PAshValue;
    number  : sint64;
    wide    : uint64;
    fraction : TAshDecimal;
    closing : char;
    success : Boolean;

begin
    ReadJson := false;
    value := nil;
    JsonWhitespace(reader);
    case reader.Source^ of
        '"': begin
            text := ReadJsonString(reader);
            if text = nil then exit;
            value := NewText(reader.Arena^, text);
            ArenaFree(reader.Arena^, text);
            exit(value <> nil);
        end;
        'n': exit(JsonLiteral(reader, 'null'));
        't': begin
            if not JsonLiteral(reader, 'true') then exit;
            value := NewBoolean(reader.Arena^, true);
            exit(value <> nil);
        end;
        'f': begin
            if not JsonLiteral(reader, 'false') then exit;
            value := NewBoolean(reader.Arena^, false);
            exit(value <> nil);
        end;
        '-', '0'..'9': begin
            start := reader.Source;
            if reader.Source^ = '-' then inc(reader.Source);
            if not (reader.Source^ in ['0'..'9']) then exit;
            if reader.Source^ = '0' then inc(reader.Source)
            else while reader.Source^ in ['0'..'9'] do inc(reader.Source);
            if reader.Source^ = '.' then begin
                inc(reader.Source);
                if not (reader.Source^ in ['0'..'9']) then exit;
                while reader.Source^ in ['0'..'9'] do inc(reader.Source);
            end;
            if reader.Source^ in ['e', 'E'] then begin
                inc(reader.Source);
                if reader.Source^ in ['+', '-'] then inc(reader.Source);
                if not (reader.Source^ in ['0'..'9']) then exit;
                while reader.Source^ in ['0'..'9'] do inc(reader.Source);
            end;
            text := CopySpan(reader.Arena^, start, PtrUInt(reader.Source) - PtrUInt(start));
            if text = nil then exit;
            if ParseInteger(text, number) then value := NewInteger(reader.Arena^, number)
            else if ParseUnsigned(text, wide) then value := NewUnsignedInteger(reader.Arena^, wide)
            else if ParseDecimal(text, fraction) then value := NewDecimal(reader.Arena^, fraction);
            ArenaFree(reader.Arena^, text);
            exit(value <> nil);
        end;
        '[', '{': begin
            if depth > reader.MaxDepth then exit;
            if reader.Source^ = '[' then begin
                value := NewArray(reader.Arena^);
                closing := ']';
            end else begin
                if reader.AsTable then value := NewHashtable(reader.Arena^) else value := NewObject(reader.Arena^);
                closing := '}';
            end;
            if value = nil then exit;
            inc(reader.Source);
            JsonWhitespace(reader);
            success := true;
            if reader.Source^ <> closing then repeat
                key := nil;
                if closing = '}' then begin
                    key := ReadJsonString(reader);
                    success := key <> nil;
                    JsonWhitespace(reader);
                    success := success and (reader.Source^ = ':');
                    if success then inc(reader.Source);
                end;
                member := nil;
                if success then success := ReadJson(reader, depth + 1, member);
                if success then begin
                    if closing = ']' then success := AppendValue(reader.Arena^, value, member)
                    else if FindProperty(value, key) = nil then success := AddProperty(reader.Arena^, value, key, member, true)
                    else success := SetProperty(reader.Arena^, value, key, member);
                end;
                ArenaFree(reader.Arena^, key);
                ReleaseValue(reader.Arena^, member);
                if not success then break;
                JsonWhitespace(reader);
                if reader.Source^ <> ',' then break;
                inc(reader.Source);
                JsonWhitespace(reader);
            until false;
            if success and (reader.Source^ = closing) then begin
                inc(reader.Source);
                exit(true);
            end;
            ReleaseValue(reader.Arena^, value);
            value := nil;
        end;
    end;
end;

function CmdConvertFromJson(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session : PAshSession;
    values  : PAshValue;
    item    : PAshValueItem;
    buffer  : TTextBuffer;
    reader  : TJsonReader;
    value   : PAshValue;
    success : Boolean;

begin
    session := PAshSession(context);
    if not JsonDepth(arguments, 64, reader.MaxDepth) or not PipelineValues(session^, arguments, values) then exit(false);
    InitBuffer(buffer, session^.Arena^);
    item := values^.First;
    success := true;
    while success and (item <> nil) do begin
        success := (item^.Value <> nil) and (item^.Value^.Kind = avText);
        if success then begin
            AppendText(buffer, item^.Value^.Text);
            AppendChar(buffer, #10);
            success := not buffer.Failed;
        end;
        item := item^.Next;
    end;
    reader.Arena := session^.Arena;
    reader.Source := buffer.Data;
    reader.AsTable := BoundArgument(arguments, '-AsHashtable') <> nil;
    value := nil;
    if success and (reader.Source <> nil) then begin
        success := ReadJson(reader, 0, value);
        JsonWhitespace(reader);
        success := success and (reader.Source^ = #0);
    end else success := false;
    if success then begin
        if BoundArgument(arguments, '-NoEnumerate') <> nil then success := EmitSingleValue(session^, value)
        else success := EmitValue(session^, value);
    end else WriteError(session^, 'ConvertFrom-Json: invalid JSON or unsupported number, depth or string.');
    ReleaseValue(session^.Arena^, value);
    ReleaseValue(session^.Arena^, values);
    ArenaFree(session^.Arena^, buffer.Data);
    CmdConvertFromJson := success;
end;

function CsvDelimiter(arguments : PAshArgument; var delimiter : char) : Boolean;
var
    text : PChar;

begin
    delimiter := ',';
    text := ParameterText(arguments, '-Delimiter');
    if text = nil then exit(true);
    CsvDelimiter := (TextLength(text) = 1) and not (text^ in ['"', #10, #13]);
    if CsvDelimiter then delimiter := text^;
end;

procedure WriteCsvField(var buffer : TTextBuffer; text : PChar; delimiter : char; quoteMode : PChar);
var
    cursor : PChar;
    quoted : Boolean;

begin
    quoted := not SameName(quoteMode, 'Never');
    if SameName(quoteMode, 'AsNeeded') then begin
        quoted := false;
        cursor := text;
        if cursor <> nil then while cursor^ <> #0 do begin
            if (cursor^ = delimiter) or (cursor^ in ['"', #10, #13]) then begin
                quoted := true;
                break;
            end;
            inc(cursor);
        end;
    end;
    if not quoted then begin
        AppendText(buffer, text);
        exit;
    end;
    AppendChar(buffer, '"');
    if text <> nil then while text^ <> #0 do begin
        if text^ = '"' then AppendChar(buffer, '"');
        AppendChar(buffer, text^);
        inc(text);
    end;
    AppendChar(buffer, '"');
end;

function FinishCsvRecord(var session : TAshSession; var buffer : TTextBuffer; convert : Boolean) : Boolean;
begin
    if buffer.Failed then exit(false);
    if convert then begin
        FinishCsvRecord := EmitTextValue(session, buffer.Data);
        buffer.Used := 0;
        if buffer.Data <> nil then buffer.Data^ := #0;
    end else begin
        AppendChar(buffer, #10);
        FinishCsvRecord := not buffer.Failed;
    end;
end;

function ReadCsvRow(var arena : TAshArena; var cursor : PChar; delimiter : char; var row : PAshValue) : Boolean; forward;

function PrepareCsvHeaders(var session : TAshSession; arguments : PAshArgument; first : PAshValue; delimiter : char; append : Boolean; var buffer : TTextBuffer; var headers : PAshValue; var existing : Boolean) : Boolean;
var
    path     : PChar;
    itemKind : TAshDirectoryKind;
    size     : uint32;
    encoding : TAshEncodingKind;
    bom      : Boolean;
    explicitEncoding : Boolean;
    text     : PAshValue;
    cursor   : PChar;
    member   : PAshProperty;
    name     : PAshValue;
    success  : Boolean;
    rejectedNul : Boolean;

begin
    headers := nil;
    existing := false;
    if append then begin
        path := PathArgument(arguments);
        if (path = nil) or (session.Host.ItemInfo = nil) or not FileEncoding(session, arguments, encoding, bom, explicitEncoding) then exit(false);
        if session.Host.ItemInfo(session.Host.Context, path, itemKind, size) and (size > 0) then begin
            text := ReadEncodedText(session.Arena^, session.Host, path, encoding, rejectedNul);
            if text = nil then begin
                if rejectedNul then WriteError(session, 'Export-Csv: existing file contains embedded NUL text.');
                exit(false);
            end;
            cursor := text^.Text;
            existing := cursor^ <> #0;
            success := true;
            if existing then begin
                size := TextLength(cursor);
                if not (cursor[size - 1] in [#10, #13]) then AppendChar(buffer, #10);
                if StartsWithName(cursor, '#TYPE ', 6) then begin
                    while not (cursor^ in [#0, #10, #13]) do inc(cursor);
                    if cursor^ = #13 then inc(cursor);
                    if cursor^ = #10 then inc(cursor);
                end;
                if (BoundArgument(arguments, '-NoHeader') = nil) and (cursor^ <> #0) then
                    success := ReadCsvRow(session.Arena^, cursor, delimiter, headers);
            end;
            ReleaseValue(session.Arena^, text);
            if not success then exit(false);
        end;
    end;
    if headers <> nil then exit(true);
    headers := NewArray(session.Arena^);
    if headers = nil then exit(false);
    success := true;
    member := first^.Properties;
    while success and (member <> nil) do begin
        name := NewText(session.Arena^, member^.Name);
        success := (name <> nil) and AppendValue(session.Arena^, headers, name);
        ReleaseValue(session.Arena^, name);
        member := member^.Next;
    end;
    PrepareCsvHeaders := success;
end;

function WriteCsv(context : Pointer; arguments : PAshArgument; convert : Boolean) : Boolean;
var
    session : PAshSession;
    values  : PAshValue;
    item    : PAshValueItem;
    header  : PAshValueItem;
    headers : PAshValue;
    member  : PAshProperty;
    first   : PAshValue;
    buffer  : TTextBuffer;
    delimiter : char;
    digits  : array[0..20] of char;
    quoteMode : PChar;
    success : Boolean;
    append  : Boolean;
    existing : Boolean;

begin
    session := PAshSession(context);
    quoteMode := ParameterText(arguments, '-UseQuotes');
    if quoteMode = nil then quoteMode := 'Always';
    if not SameName(quoteMode, 'Always') and not SameName(quoteMode, 'AsNeeded') and not SameName(quoteMode, 'Never') then exit(false);
    if not CsvDelimiter(arguments, delimiter) or not PipelineValues(session^, arguments, values) then exit(false);
    InitBuffer(buffer, session^.Arena^);
    item := values^.First;
    if (item <> nil) and (item^.Next = nil) and (item^.Value <> nil) and (item^.Value^.Kind = avArray) then item := item^.Value^.First;
    if convert and (item = nil) then begin
        ReleaseValue(session^.Arena^, values);
        exit(true);
    end;
    success := item <> nil;
    append := not convert and (BoundArgument(arguments, '-Append') <> nil);
    headers := nil;
    existing := false;
    first := nil;
    if success then begin
        first := item^.Value;
        success := (first <> nil) and (first^.Kind in [avObject, avHashtable]);
    end;
    if success then success := PrepareCsvHeaders(session^, arguments, first, delimiter, append, buffer, headers, existing);
    if success and not existing and (BoundArgument(arguments, '-IncludeTypeInformation') <> nil) then begin
        AppendText(buffer, '#TYPE ');
        AppendText(buffer, ValueTypeName(first));
        success := FinishCsvRecord(session^, buffer, convert);
    end;
    if success and not existing and (BoundArgument(arguments, '-NoHeader') = nil) then begin
        header := headers^.First;
        while header <> nil do begin
            WriteCsvField(buffer, header^.Value^.Text, delimiter, quoteMode);
            header := header^.Next;
            if header <> nil then AppendChar(buffer, delimiter);
        end;
        success := FinishCsvRecord(session^, buffer, convert);
    end;
    while success and (item <> nil) do begin
        success := (item^.Value <> nil) and (item^.Value^.Kind in [avObject, avHashtable]);
        if success then begin
            header := headers^.First;
            while success and (header <> nil) do begin
                member := FindProperty(item^.Value, header^.Value^.Text);
                if (member = nil) and existing then success := false
                else if member = nil then WriteCsvField(buffer, '', delimiter, quoteMode)
                else WriteCsvField(buffer, ValueText(member^.Value, @digits[0]), delimiter, quoteMode);
                header := header^.Next;
                if header <> nil then AppendChar(buffer, delimiter);
            end;
            if success then success := FinishCsvRecord(session^, buffer, convert);
        end;
        item := item^.Next;
    end;
    if success and not convert then success := SaveBuffer(session^, PathArgument(arguments), buffer, arguments, append, BoundArgument(arguments, '-NoClobber') <> nil);
    if not success then WriteError(session^, 'CSV: expected object input and valid output.');
    ArenaFree(session^.Arena^, buffer.Data);
    ReleaseValue(session^.Arena^, values);
    ReleaseValue(session^.Arena^, headers);
    WriteCsv := success;
end;

function CmdExportCsv(context : Pointer; arguments : PAshArgument) : Boolean;
begin
    CmdExportCsv := WriteCsv(context, arguments, false);
end;

function CmdConvertToCsv(context : Pointer; arguments : PAshArgument) : Boolean;
begin
    CmdConvertToCsv := WriteCsv(context, arguments, true);
end;

function ReadCsvField(var arena : TAshArena; var cursor : PChar; delimiter : char; var field : PAshValue) : Boolean;
var
    buffer  : TTextBuffer;
    closed  : Boolean;
    success : Boolean;

begin
    field := nil;
    InitBuffer(buffer, arena);
    AppendText(buffer, '');
    success := true;
    if cursor^ = '"' then begin
        inc(cursor);
        closed := false;
        while (cursor^ <> #0) and not buffer.Failed do begin
            if cursor^ = '"' then begin
                inc(cursor);
                if cursor^ <> '"' then begin
                    closed := true;
                    break;
                end;
            end;
            AppendChar(buffer, cursor^);
            inc(cursor);
        end;
        success := closed and ((cursor^ = delimiter) or (cursor^ in [#0, #10, #13]));
    end else begin
        while (cursor^ <> delimiter) and not (cursor^ in [#0, #10, #13, '"']) and not buffer.Failed do begin
            AppendChar(buffer, cursor^);
            inc(cursor);
        end;
        success := cursor^ <> '"';
    end;
    if success and not buffer.Failed then field := NewText(arena, buffer.Data);
    ArenaFree(arena, buffer.Data);
    ReadCsvField := field <> nil;
end;

function ReadCsvRow(var arena : TAshArena; var cursor : PChar; delimiter : char; var row : PAshValue) : Boolean;
var
    field   : PAshValue;
    success : Boolean;

begin
    row := NewArray(arena);
    if row = nil then exit(false);
    repeat
        field := nil;
        success := ReadCsvField(arena, cursor, delimiter, field);
        if success then success := AppendValue(arena, row, field);
        ReleaseValue(arena, field);
        if not success or (cursor^ <> delimiter) then break;
        inc(cursor);
    until false;
    if cursor^ = #13 then inc(cursor);
    if cursor^ = #10 then inc(cursor);
    if not success then begin
        ReleaseValue(arena, row);
        row := nil;
    end;
    ReadCsvRow := success;
end;

function ReadCsvRecords(var session : TAshSession; cursor : PChar; delimiter : char; arguments : PAshArgument) : Boolean;
var
    headers : PAshValue;
    row     : PAshValue;
    recordValue : PAshValue;
    name    : PAshValueItem;
    field   : PAshValueItem;
    success : Boolean;

begin
    if cursor = nil then exit(true);
    if StartsWithName(cursor, '#TYPE ', 6) then begin
        while not (cursor^ in [#0, #10, #13]) do inc(cursor);
        if cursor^ = #13 then inc(cursor);
        if cursor^ = #10 then inc(cursor);
    end;
    headers := nil;
    success := AppendModulePatterns(session.Arena^, arguments, '-Header', headers);
    if success and (headers = nil) and (cursor^ <> #0) then success := ReadCsvRow(session.Arena^, cursor, delimiter, headers);
    while success and (headers <> nil) and (cursor^ <> #0) do begin
        row := nil;
        success := ReadCsvRow(session.Arena^, cursor, delimiter, row);
        recordValue := nil;
        if success then begin
            recordValue := NewObject(session.Arena^);
            success := recordValue <> nil;
            name := headers^.First;
            field := row^.First;
            while success and (name <> nil) do begin
                if (name^.Value^.Text^ = #0) or (FindProperty(recordValue, name^.Value^.Text) <> nil) then success := false
                else if field <> nil then begin
                    success := AddProperty(session.Arena^, recordValue, name^.Value^.Text, field^.Value, true);
                    field := field^.Next;
                end else success := AddTextProperty(session.Arena^, recordValue, name^.Value^.Text, '', true);
                name := name^.Next;
            end;
        end;
        if success then success := EmitSingleValue(session, recordValue);
        ReleaseValue(session.Arena^, recordValue);
        ReleaseValue(session.Arena^, row);
    end;
    ReleaseValue(session.Arena^, headers);
    if not success then WriteError(session, 'CSV: invalid CSV header or record.');
    ReadCsvRecords := success;
end;

function CmdImportCsv(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session   : PAshSession;
    text      : PAshValue;
    path      : PChar;
    cursor    : PChar;
    delimiter : char;
    encoding  : TAshEncodingKind;
    bom       : Boolean;
    explicitEncoding : Boolean;
    rejectedNul : Boolean;

begin
    session := PAshSession(context);
    path := PathArgument(arguments);
    if (path = nil) or not CsvDelimiter(arguments, delimiter) or not FileEncoding(session^, arguments, encoding, bom, explicitEncoding) then exit(false);
    text := ReadEncodedText(session^.Arena^, session^.Host, path, encoding, rejectedNul);
    if text = nil then begin
        if rejectedNul then WriteError(session^, 'Import-Csv: file contains embedded NUL text.')
        else WriteError(session^, 'Import-Csv: could not read file.');
        exit(false);
    end;
    cursor := text^.Text;
    CmdImportCsv := ReadCsvRecords(session^, cursor, delimiter, arguments);
    ReleaseValue(session^.Arena^, text);
end;

function CmdConvertFromCsv(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session   : PAshSession;
    values    : PAshValue;
    item      : PAshValueItem;
    buffer    : TTextBuffer;
    delimiter : char;
    success   : Boolean;

begin
    session := PAshSession(context);
    if not CsvDelimiter(arguments, delimiter) or not PipelineValues(session^, arguments, values) then exit(false);
    InitBuffer(buffer, session^.Arena^);
    item := values^.First;
    if (item <> nil) and (item^.Next = nil) and (item^.Value <> nil) and (item^.Value^.Kind = avArray) then item := item^.Value^.First;
    success := true;
    while success and (item <> nil) do begin
        success := (item^.Value <> nil) and (item^.Value^.Kind = avText);
        if success then begin
            AppendText(buffer, item^.Value^.Text);
            if (buffer.Used = 0) or not (buffer.Data[buffer.Used - 1] in [#10, #13]) then AppendChar(buffer, #10);
            success := not buffer.Failed;
        end;
        item := item^.Next;
    end;
    if success then success := ReadCsvRecords(session^, buffer.Data, delimiter, arguments);
    ArenaFree(session^.Arena^, buffer.Data);
    ReleaseValue(session^.Arena^, values);
    CmdConvertFromCsv := success;
end;

function ReadStringData(var session : TAshSession; text : PChar; delimiter : char) : Boolean;
var
    resultValue : PAshValue;
    name        : PChar;
    start       : PChar;
    finish      : PChar;
    cursor      : PChar;
    buffer      : TTextBuffer;
    success     : Boolean;
    ch          : char;

begin
    resultValue := NewHashtable(session.Arena^);
    success := resultValue <> nil;
    while success and (text^ <> #0) do begin
        start := text;
        while not (text^ in [#0, #10, #13]) do inc(text);
        finish := text;
        while (start < finish) and (start^ in [' ', #9]) do inc(start);
        if (start < finish) and (start^ <> '#') then begin
            cursor := start;
            while (cursor < finish) and (cursor^ <> delimiter) do inc(cursor);
            if cursor = finish then begin
                success := false;
                break;
            end;
            name := nil;
            if cursor > start then begin
                name := CopySpan(session.Arena^, start, PtrUInt(cursor) - PtrUInt(start));
                if name <> nil then begin
                    start := @name[TextLength(name)];
                    while (start > name) and (PChar(PtrUInt(start) - 1)^ in [' ', #9]) do begin
                        dec(start);
                        start^ := #0;
                    end;
                end;
            end;
            inc(cursor);
            while (cursor < finish) and (cursor^ in [' ', #9]) do inc(cursor);
            while (finish > cursor) and (PChar(PtrUInt(finish) - 1)^ in [' ', #9]) do dec(finish);
            InitBuffer(buffer, session.Arena^);
            AppendText(buffer, '');
            while success and (cursor < finish) do begin
                ch := cursor^;
                inc(cursor);
                if ch = '\' then begin
                    if cursor = finish then begin
                        success := false;
                        break;
                    end;
                    ch := cursor^;
                    inc(cursor);
                    case ch of
                        'n': ch := #10;
                        'r': ch := #13;
                        't': ch := #9;
                        'a': ch := #7;
                        'b': ch := #8;
                        'f': ch := #12;
                        'v': ch := #11;
                        '\': ch := '\';
                        else success := false;
                    end;
                end;
                AppendChar(buffer, ch);
            end;
            success := success and not buffer.Failed and (name <> nil) and (name^ <> #0) and
                (FindProperty(resultValue, name) = nil) and AddTextProperty(session.Arena^, resultValue, name, buffer.Data, true);
            ArenaFree(session.Arena^, name);
            ArenaFree(session.Arena^, buffer.Data);
        end;
        if text^ = #13 then inc(text);
        if text^ = #10 then inc(text);
    end;
    if success then success := EmitSingleValue(session, resultValue);
    ReleaseValue(session.Arena^, resultValue);
    if not success then WriteError(session, 'ConvertFrom-StringData: invalid or duplicate key, delimiter or escape.');
    ReadStringData := success;
end;

function CmdConvertFromStringData(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session   : PAshSession;
    values    : PAshValue;
    item      : PAshValueItem;
    delimiter : char;
    text      : PChar;
    success   : Boolean;

begin
    session := PAshSession(context);
    delimiter := '=';
    text := ParameterText(arguments, '-Delimiter');
    if text <> nil then begin
        if (TextLength(text) <> 1) or (text^ in [#10, #13]) then exit(false);
        delimiter := text^;
    end;
    if not PipelineInputValues(session^, arguments, '-StringData', values) then exit(false);
    item := values^.First;
    if (item <> nil) and (item^.Next = nil) and (item^.Value <> nil) and (item^.Value^.Kind = avArray) then item := item^.Value^.First;
    success := true;
    while success and (item <> nil) do begin
        success := (item^.Value <> nil) and (item^.Value^.Kind = avText) and ReadStringData(session^, item^.Value^.Text, delimiter);
        item := item^.Next;
    end;
    ReleaseValue(session^.Arena^, values);
    CmdConvertFromStringData := success;
end;

function CmdTeeObject(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session : PAshSession;
    values  : PAshValue;
    value   : PAshValue;
    name    : PChar;
    path    : PChar;
    buffer  : TTextBuffer;
    success : Boolean;

begin
    session := PAshSession(context);
    name := ParameterText(arguments, '-Variable');
    path := PathArgument(arguments);
    if (name = nil) = (path = nil) then begin
        WriteError(session^, 'Tee-Object: specify Variable or FilePath.');
        exit(false);
    end;
    if not PipelineValues(session^, arguments, values) then exit(false);
    if name <> nil then begin
        value := values;
        if values^.Count = 1 then value := values^.First^.Value
        else if values^.Count = 0 then value := nil;
        success := StoreNamedValue(session^, name, value);
    end else begin
        InitBuffer(buffer, session^.Arena^);
        success := FormatValue(session^.Arena^, values, @buffer, @CaptureFormatted) and
            SaveBuffer(session^, path, buffer, arguments, BoundArgument(arguments, '-Append') <> nil, false);
        ArenaFree(session^.Arena^, buffer.Data);
    end;
    if success then success := EmitValue(session^, values);
    ReleaseValue(session^.Arena^, values);
    CmdTeeObject := success;
end;

function ContainsText(text, pattern : PChar; sensitive : Boolean) : Boolean;
var
    length : uint32;
    position : uint32;
    same   : Boolean;

begin
    length := TextLength(pattern);
    if length = 0 then exit(true);
    while text^ <> #0 do begin
        if sensitive then begin
            position := 0;
            while (position < length) and (text[position] <> #0) and (text[position] = pattern[position]) do inc(position);
            same := position = length;
        end else same := StartsWithName(text, pattern, length);
        if same then exit(true);
        inc(text);
    end;
    ContainsText := false;
end;

function SearchLine(var session : TAshSession; arguments : PAshArgument; path, line, pattern : PChar; number : uint32; var regex : TAshRegex; simple : Boolean; var budget : uint32; var found : Boolean) : Boolean;
var
    match       : Boolean;
    value       : PAshValue;
    matches     : PAshValue;
    recordValue : PAshValue;
    matched     : TAshRegexMatch;
    status      : TAshRegexResult;
    start       : uint32;
    length      : uint32;
    success     : Boolean;

begin
    status := arrNoMatch;
    if simple then match := ContainsText(line, pattern, BoundArgument(arguments, '-CaseSensitive') <> nil)
    else begin
        status := FindRegexMatch(session.Arena^, regex, line, 0, matched, budget);
        if status = arrLimit then begin
            WriteError(session, 'Select-String: regular expression exceeded its matching limits.');
            exit(false);
        end;
        match := status = arrMatch;
    end;
    if BoundArgument(arguments, '-NotMatch') <> nil then match := not match;
    if not match then exit(true);
    found := true;
    if BoundArgument(arguments, '-Quiet') <> nil then exit(true);
    if BoundArgument(arguments, '-Raw') <> nil then exit(EmitTextValue(session, line));
    value := NewObject(session.Arena^);
    matches := NewArray(session.Arena^);
    success := (value <> nil) and (matches <> nil) and AddTextProperty(session.Arena^, value, 'Path', path, true) and
        AddIntegerProperty(session.Arena^, value, 'LineNumber', number, true) and
        AddTextProperty(session.Arena^, value, 'Line', line, true) and
        AddTextProperty(session.Arena^, value, 'Pattern', pattern, false);
    length := TextLength(line);
    while success and (status = arrMatch) do begin
        recordValue := RegexMatchObject(session.Arena^, regex, line, matched);
        success := (recordValue <> nil) and AppendValue(session.Arena^, matches, recordValue);
        ReleaseValue(session.Arena^, recordValue);
        if not success or (BoundArgument(arguments, '-AllMatches') = nil) then break;
        start := uint32(matched.Captures[0].Finish);
        if matched.Captures[0].Start = matched.Captures[0].Finish then inc(start);
        if start > length then break;
        status := FindRegexMatch(session.Arena^, regex, line, start, matched, budget);
        if status = arrLimit then begin
            WriteError(session, 'Select-String: regular expression exceeded its matching limits.');
            success := false;
        end;
    end;
    if success then success := AddProperty(session.Arena^, value, 'Matches', matches, false);
    if success then success := EmitSingleValue(session, value);
    ReleaseValue(session.Arena^, matches);
    ReleaseValue(session.Arena^, value);
    SearchLine := success;
end;

function CmdSelectString(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session : PAshSession;
    path    : PChar;
    pattern : PChar;
    cursor  : PChar;
    start   : PChar;
    line    : PChar;
    number  : uint32;
    text    : PAshValue;
    values  : PAshValue;
    item    : PAshValueItem;
    value   : PAshValue;
    digits  : array[0..20] of char;
    found   : Boolean;
    success : Boolean;
    regex   : TAshRegex;
    simple  : Boolean;
    budget  : uint32;
    encoding : TAshEncodingKind;
    bom      : Boolean;
    explicitEncoding : Boolean;
    rejectedNul : Boolean;

begin
    session := PAshSession(context);
    pattern := ParameterText(arguments, '-Pattern');
    if pattern = nil then exit(false);
    if not FileEncoding(session^, arguments, encoding, bom, explicitEncoding) then exit(false);
    simple := BoundArgument(arguments, '-SimpleMatch') <> nil;
    if not simple and not CompileRegex(session^.Arena^, pattern, BoundArgument(arguments, '-CaseSensitive') <> nil, regex) then begin
        WriteError(session^, 'Select-String: invalid or unsupported regular expression.');
        exit(false);
    end;
    budget := ASH_REGEX_STEPS;
    path := PathArgument(arguments);
    number := 1;
    found := false;
    success := true;
    if path <> nil then begin
        text := ReadEncodedText(session^.Arena^, session^.Host, path, encoding, rejectedNul);
        if text = nil then begin
            if not simple then FreeRegex(session^.Arena^, regex);
            if rejectedNul then WriteError(session^, 'Select-String: file contains embedded NUL text.')
            else WriteError(session^, 'Select-String: could not read file.');
            exit(false);
        end;
        cursor := text^.Text;
        while success and (cursor^ <> #0) do begin
            start := cursor;
            while not (cursor^ in [#0, #10, #13]) do inc(cursor);
            line := CopySpan(session^.Arena^, start, PtrUInt(cursor) - PtrUInt(start));
            success := (line <> nil) and SearchLine(session^, arguments, path, line, pattern, number, regex, simple, budget, found);
            ArenaFree(session^.Arena^, line);
            if found and ((BoundArgument(arguments, '-Quiet') <> nil) or (BoundArgument(arguments, '-List') <> nil)) then break;
            if cursor^ = #13 then inc(cursor);
            if cursor^ = #10 then inc(cursor);
            inc(number);
        end;
        ReleaseValue(session^.Arena^, text);
    end else begin
        if not PipelineValues(session^, arguments, values) then begin
            if not simple then FreeRegex(session^.Arena^, regex);
            exit(false);
        end;
        item := values^.First;
        while success and (item <> nil) do begin
            success := SearchLine(session^, arguments, 'InputStream', ValueText(item^.Value, @digits[0]), pattern, number, regex, simple, budget, found);
            if found and ((BoundArgument(arguments, '-Quiet') <> nil) or (BoundArgument(arguments, '-List') <> nil)) then break;
            inc(number);
            item := item^.Next;
        end;
        ReleaseValue(session^.Arena^, values);
    end;
    if not simple then FreeRegex(session^.Arena^, regex);
    if success and (BoundArgument(arguments, '-Quiet') <> nil) then begin
        value := NewBoolean(session^.Arena^, found);
        success := (value <> nil) and EmitSingleValue(session^, value);
        ReleaseValue(session^.Arena^, value);
    end;
    CmdSelectString := success;
end;
function RegisterDataCommands(var arena : TAshArena; ownerModule : PAshModule) : Boolean;
begin
    RegisterDataCommands :=
        AddNativeCommand(arena, ownerModule, 'Tee-Object', @CmdTeeObject, true) and
        AddParameter(arena, ownerModule, 'Tee-Object', '-InputObject', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Tee-Object', '-FilePath', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'Tee-Object', '-LiteralPath', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Tee-Object', '-Variable', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Tee-Object', '-Append', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Tee-Object', '-Encoding', apkValue, -1, true) and
        SetAlias(arena, ownerModule, 'tee', 'Tee-Object') and
        AddNativeCommand(arena, ownerModule, 'ConvertTo-Csv', @CmdConvertToCsv, true) and
        AddParameter(arena, ownerModule, 'ConvertTo-Csv', '-InputObject', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'ConvertTo-Csv', '-Delimiter', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'ConvertTo-Csv', '-NoTypeInformation', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'ConvertTo-Csv', '-IncludeTypeInformation', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'ConvertTo-Csv', '-NoHeader', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'ConvertTo-Csv', '-UseQuotes', apkValue, -1, true) and
        AddNativeCommand(arena, ownerModule, 'ConvertFrom-Csv', @CmdConvertFromCsv, true) and
        AddParameter(arena, ownerModule, 'ConvertFrom-Csv', '-InputObject', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'ConvertFrom-Csv', '-Delimiter', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'ConvertFrom-Csv', '-Header', apkList, -1, true) and
        AddNativeCommand(arena, ownerModule, 'ConvertFrom-StringData', @CmdConvertFromStringData, true) and
        AddParameter(arena, ownerModule, 'ConvertFrom-StringData', '-StringData', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'ConvertFrom-StringData', '-Delimiter', apkValue, -1, true) and
        AddNativeCommand(arena, ownerModule, 'Out-String', @CmdOutString, true) and
        AddParameter(arena, ownerModule, 'Out-String', '-InputObject', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Out-String', '-Stream', apkSwitch, -1, true) and
        SetAlias(arena, ownerModule, 'oss', 'Out-String') and
        AddNativeCommand(arena, ownerModule, 'Out-File', @CmdOutFile, true) and
        AddParameter(arena, ownerModule, 'Out-File', '-InputObject', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Out-File', '-FilePath', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'Out-File', '-LiteralPath', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Out-File', '-Append', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Out-File', '-Encoding', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Out-File', '-NoClobber', apkSwitch, -1, true) and
        AddShouldProcessParameters(arena, FindModuleCommand(ownerModule, 'Out-File')) and
        AddNativeCommand(arena, ownerModule, 'Select-String', @CmdSelectString, true) and
        AddParameter(arena, ownerModule, 'Select-String', '-Pattern', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'Select-String', '-Path', apkValue, 1, true) and
        AddParameter(arena, ownerModule, 'Select-String', '-LiteralPath', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Select-String', '-Encoding', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Select-String', '-InputObject', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Select-String', '-SimpleMatch', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Select-String', '-CaseSensitive', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Select-String', '-AllMatches', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Select-String', '-NotMatch', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Select-String', '-Quiet', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Select-String', '-List', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Select-String', '-Raw', apkSwitch, -1, true) and
        SetAlias(arena, ownerModule, 'sls', 'Select-String') and
        AddNativeCommand(arena, ownerModule, 'ConvertTo-Json', @CmdConvertToJson, true) and
        AddParameter(arena, ownerModule, 'ConvertTo-Json', '-InputObject', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'ConvertTo-Json', '-Compress', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'ConvertTo-Json', '-Depth', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'ConvertTo-Json', '-AsArray', apkSwitch, -1, true) and
        AddNativeCommand(arena, ownerModule, 'ConvertFrom-Json', @CmdConvertFromJson, true) and
        AddParameter(arena, ownerModule, 'ConvertFrom-Json', '-InputObject', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'ConvertFrom-Json', '-AsHashtable', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'ConvertFrom-Json', '-NoEnumerate', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'ConvertFrom-Json', '-Depth', apkValue, -1, true) and
        AddNativeCommand(arena, ownerModule, 'Import-Csv', @CmdImportCsv, false) and
        AddParameter(arena, ownerModule, 'Import-Csv', '-Path', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'Import-Csv', '-LiteralPath', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Import-Csv', '-Delimiter', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Import-Csv', '-Encoding', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Import-Csv', '-Header', apkList, -1, true) and
        SetAlias(arena, ownerModule, 'ipcsv', 'Import-Csv') and
        AddNativeCommand(arena, ownerModule, 'Export-Csv', @CmdExportCsv, true) and
        AddParameter(arena, ownerModule, 'Export-Csv', '-Path', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'Export-Csv', '-LiteralPath', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Export-Csv', '-InputObject', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Export-Csv', '-Delimiter', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Export-Csv', '-Encoding', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Export-Csv', '-NoTypeInformation', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Export-Csv', '-IncludeTypeInformation', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Export-Csv', '-NoHeader', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Export-Csv', '-UseQuotes', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Export-Csv', '-NoClobber', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Export-Csv', '-Append', apkSwitch, -1, true) and
        AddShouldProcessParameters(arena, FindModuleCommand(ownerModule, 'Export-Csv')) and
        SetAlias(arena, ownerModule, 'epcsv', 'Export-Csv');
end;

end.


