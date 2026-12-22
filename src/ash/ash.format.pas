unit ash.format;

interface

uses
    ash.memory,
    ash.values;

type
    TAshFormatWriter = procedure(context : Pointer; text : PChar);

function FormatValue(var arena : TAshArena; value : PAshValue; context : Pointer; writer : TAshFormatWriter) : Boolean;
function FormatNumericValue(var arena : TAshArena; value : PAshValue; pattern : PChar; var formatted : PAshValue) : Boolean;

implementation

uses
    ash.strings;

type
    PColumn = ^TColumn;
    TColumn = record
        Next    : PColumn;
        Name    : PChar;
        Width   : uint32;
        Numeric : Boolean;
        FixedWidth : Boolean;
        Alignment  : TAshColumnAlignment;
    end;

function FormatNumericValue(var arena : TAshArena; value : PAshValue; pattern : PChar; var formatted : PAshValue) : Boolean;
var
    digits      : array[0..20] of char;
    output      : array[0..95] of char;
    magnitude   : array[0..63] of char;
    text        : PChar;
    precision   : uint32;
    parsed      : sint64;
    mode        : char;
    negative    : Boolean;
    whole       : uint32;
    used        : uint32;
    index       : uint32;
    position    : uint32;
    bits        : uint64;
    carry       : Boolean;
    alphabet    : PChar;

begin
    formatted := nil;
    if (value = nil) then begin
        formatted := NewText(arena, '');
        exit(formatted <> nil);
    end;
    if (pattern = nil) or (pattern^ = #0) then exit(false);
    mode := pattern^;
    if mode in ['a'..'z'] then mode := char(Ord(mode) - 32);
    if not (mode in ['N', 'F', 'D', 'X']) then exit(false);
    precision := 2;
    if mode in ['D', 'X'] then precision := 1;
    if pattern[1] <> #0 then begin
        if not ParseInteger(@pattern[1], parsed) or (parsed < 0) or (parsed > 18) then exit(false);
        precision := uint32(parsed);
    end;
    if not (value^.Kind in [avInteger, avUnsigned, avDecimal]) then exit(false);
    if (mode in ['D', 'X']) and (value^.Kind = avDecimal) then exit(false);
    if mode = 'X' then begin
        if value^.Kind = avUnsigned then bits := value^.UnsignedNumber
        else begin
            bits := uint64(value^.Number);
            case value^.IntegerKind of
                aikByte, aikSByte: bits := bits and $FF;
                aikInt16, aikUInt16: bits := bits and $FFFF;
                aikInt32, aikUInt32: bits := bits and $FFFFFFFF;
            end;
        end;
        alphabet := '0123456789ABCDEF';
        if pattern^ = 'x' then alphabet := '0123456789abcdef';
        position := High(output);
        output[position] := #0;
        used := 0;
        repeat
            dec(position);
            output[position] := alphabet[bits and $F];
            bits := bits shr 4;
            inc(used);
        until (bits = 0) and (used >= precision);
        formatted := NewText(arena, @output[position]);
        exit(formatted <> nil);
    end;
    text := ValueText(value, @digits[0]);
    negative := text^ = '-';
    if negative then inc(text);
    whole := 0;
    while text^ in ['0'..'9'] do begin
        magnitude[whole] := text^;
        inc(whole);
        inc(text);
    end;
    if whole = 0 then exit(false);
    used := whole;
    if mode = 'D' then begin
        position := 0;
        if negative then begin
            output[position] := '-';
            inc(position);
        end;
        index := whole;
        while index < precision do begin
            output[position] := '0';
            inc(position);
            inc(index);
        end;
        for index := 0 to whole - 1 do begin
            output[position] := magnitude[index];
            inc(position);
        end;
        output[position] := #0;
        formatted := NewText(arena, @output[0]);
        exit(formatted <> nil);
    end;
    if text^ = '.' then inc(text);
    while used < whole + precision do begin
        if text^ in ['0'..'9'] then begin
            magnitude[used] := text^;
            inc(text);
        end else magnitude[used] := '0';
        inc(used);
    end;
    carry := text^ in ['5'..'9'];
    index := used;
    while carry and (index > 0) do begin
        dec(index);
        if magnitude[index] = '9' then magnitude[index] := '0'
        else begin
            inc(magnitude[index]);
            carry := false;
        end;
    end;
    if carry then begin
        index := used;
        while index > 0 do begin
            magnitude[index] := magnitude[index - 1];
            dec(index);
        end;
        magnitude[0] := '1';
        inc(whole);
        inc(used);
    end;
    position := 0;
    if negative then begin
        output[position] := '-';
        inc(position);
    end;
    for index := 0 to used - 1 do begin
        if (index = whole) and (precision > 0) then begin
            output[position] := '.';
            inc(position);
        end else if (mode = 'N') and (index > 0) and (index < whole) and ((whole - index) mod 3 = 0) then begin
            output[position] := ',';
            inc(position);
        end;
        output[position] := magnitude[index];
        inc(position);
    end;
    output[position] := #0;
    formatted := NewText(arena, @output[0]);
    FormatNumericValue := formatted <> nil;
end;

procedure RepeatText(context : Pointer; writer : TAshFormatWriter; value : char; count : uint32);
var
    buffer : array[0..63] of char;
    chunk  : uint32;
    index  : uint32;

begin
    while count > 0 do begin
        chunk := count;
        if chunk > High(buffer) then chunk := High(buffer);
        index := 0;
        while index < chunk do begin
            buffer[index] := value;
            inc(index);
        end;
        buffer[chunk] := #0;
        writer(context, @buffer[0]);
        dec(count, chunk);
    end;
end;

procedure WriteCell(context : Pointer; writer : TAshFormatWriter; column : PColumn; text : PChar);
var
    padding : uint32;
    leading : uint32;
    size    : uint32;
    copied  : uint32;
    index   : uint32;
    chunk   : uint32;
    buffer  : array[0..64] of char;

begin
    size := TextLength(text);
    if size > column^.Width then begin
        copied := 0;
        if column^.Width > 3 then copied := column^.Width - 3;
        while copied > 0 do begin
            chunk := copied;
            if chunk > High(buffer) then chunk := High(buffer);
            for index := 0 to chunk - 1 do buffer[index] := text[index];
            buffer[chunk] := #0;
            writer(context, @buffer[0]);
            inc(text, chunk);
            dec(copied, chunk);
        end;
        chunk := column^.Width;
        if chunk > 3 then chunk := 3;
        RepeatText(context, writer, '.', chunk);
        if column^.Next <> nil then writer(context, '  ');
        exit;
    end;
    padding := column^.Width - size;
    leading := 0;
    if (column^.Alignment = acaRight) or ((column^.Alignment = acaAutomatic) and column^.Numeric) then leading := padding
    else if column^.Alignment = acaCenter then leading := padding div 2;
    RepeatText(context, writer, ' ', leading);
    writer(context, text);
    if column^.Next <> nil then begin
        RepeatText(context, writer, ' ', padding - leading);
        writer(context, '  ');
    end;
end;

function NextVisible(item : PAshProperty) : PAshProperty;
begin
    while (item <> nil) and not item^.Visible do item := item^.Next;
    NextVisible := item;
end;

function SameGroup(first, second : PAshValue) : Boolean;
begin
    if (first = nil) or (second = nil) or (first^.Kind <> avObject) or (second^.Kind <> avObject) then exit(false);
    if (first^.Group = nil) <> (second^.Group = nil) then exit(false);
    if first^.Group = nil then exit(true);
    SameGroup := SameName(first^.GroupLabel, second^.GroupLabel) and ValuesEqual(first^.Group^.Value, second^.Group^.Value);
end;

function SameView(first, second : PAshValue) : Boolean;
var
    left  : PAshProperty;
    right : PAshProperty;

begin
    SameView := false;
    if (second = nil) or (second^.Kind <> avObject) then exit;
    if first^.ListView or second^.ListView then exit;
    if first^.HideHeaders <> second^.HideHeaders then exit;
    if (first^.DisplayText <> nil) or (second^.DisplayText <> nil) then exit;
    if not SameGroup(first, second) then exit;
    left := NextVisible(first^.Properties);
    right := NextVisible(second^.Properties);
    while (left <> nil) and (right <> nil) do begin
        if not SameName(left^.Name, right^.Name) or (left^.DisplayWidth <> right^.DisplayWidth) or (left^.Alignment <> right^.Alignment) then exit;
        left := NextVisible(left^.Next);
        right := NextVisible(right^.Next);
    end;
    SameView := (left = nil) and (right = nil);
end;

procedure WriteGroupHeading(value : PAshValue; context : Pointer; writer : TAshFormatWriter);
var
    digits : array[0..20] of char;

begin
    if value^.Group = nil then exit;
    writer(context, '    ');
    writer(context, value^.GroupLabel);
    writer(context, ': ');
    writer(context, ValueText(value^.Group^.Value, @digits[0]));
    writer(context, #10#10);
end;

procedure FreeColumns(var arena : TAshArena; columns : PColumn);
var
    next : PColumn;

begin
    while columns <> nil do begin
        next := columns^.Next;
        ArenaFree(arena, columns);
        columns := next;
    end;
end;

function BuildColumns(var arena : TAshArena; first, stop : PAshValueItem; var columns : PColumn) : Boolean;
var
    propertyItem : PAshProperty;
    column       : PColumn;
    tail         : PColumn;
    row          : PAshValueItem;
    text         : PChar;
    digits       : array[0..20] of char;
    length       : uint32;

begin
    BuildColumns := false;
    columns := nil;
    tail := nil;
    propertyItem := NextVisible(first^.Value^.Properties);
    while propertyItem <> nil do begin
        column := PColumn(ArenaAlloc(arena, SizeOf(TColumn)));
        if column = nil then begin
            FreeColumns(arena, columns);
            columns := nil;
            exit;
        end;
        column^.Name := propertyItem^.Name;
        column^.Width := TextLength(propertyItem^.Name);
        column^.FixedWidth := propertyItem^.DisplayWidth > 0;
        if column^.FixedWidth then column^.Width := propertyItem^.DisplayWidth;
        column^.Alignment := propertyItem^.Alignment;
        column^.Numeric := true;
        column^.Next := nil;
        if tail = nil then columns := column else tail^.Next := column;
        tail := column;
        propertyItem := NextVisible(propertyItem^.Next);
    end;
    row := first;
    while row <> stop do begin
        column := columns;
        while column <> nil do begin
            propertyItem := FindProperty(row^.Value, column^.Name);
            if propertyItem^.Value <> nil then begin
                if not (propertyItem^.Value^.Kind in [avInteger, avUnsigned, avDecimal]) or
                   ((propertyItem^.Value^.Kind = avInteger) and (propertyItem^.Value^.EnumLabel <> nil)) then column^.Numeric := false;
                text := ValueText(propertyItem^.Value, @digits[0]);
                length := TextLength(text);
                if not column^.FixedWidth and (length > column^.Width) then column^.Width := length;
            end;
            column := column^.Next;
        end;
        row := row^.Next;
    end;
    BuildColumns := true;
end;

function FormatTable(var arena : TAshArena; first, stop : PAshValueItem; context : Pointer; writer : TAshFormatWriter) : Boolean;
var
    columns      : PColumn;
    column       : PColumn;
    row          : PAshValueItem;
    propertyItem : PAshProperty;
    digits       : array[0..20] of char;

begin
    FormatTable := false;
    if not BuildColumns(arena, first, stop, columns) then exit;
    if columns = nil then begin
        row := first;
        while row <> stop do begin
            writer(context, ValueText(row^.Value, @digits[0]));
            writer(context, #10);
            row := row^.Next;
        end;
        exit(true);
    end;
    writer(context, #10);
    WriteGroupHeading(first^.Value, context, writer);
    if not first^.Value^.HideHeaders then begin
        column := columns;
        while column <> nil do begin
            WriteCell(context, writer, column, column^.Name);
            column := column^.Next;
        end;
        writer(context, #10);
        column := columns;
        while column <> nil do begin
            RepeatText(context, writer, '-', column^.Width);
            if column^.Next <> nil then writer(context, '  ');
            column := column^.Next;
        end;
        writer(context, #10);
    end;
    row := first;
    while row <> stop do begin
        column := columns;
        while column <> nil do begin
            propertyItem := FindProperty(row^.Value, column^.Name);
            WriteCell(context, writer, column, ValueText(propertyItem^.Value, @digits[0]));
            column := column^.Next;
        end;
        writer(context, #10);
        row := row^.Next;
    end;
    writer(context, #10);
    FreeColumns(arena, columns);
    FormatTable := true;
end;

function FormatHashtable(var arena : TAshArena; value : PAshValue; context : Pointer; writer : TAshFormatWriter) : Boolean;
var
    rows         : PAshValue;
    row          : PAshValue;
    propertyItem : PAshProperty;
    success      : Boolean;

begin
    rows := NewArray(arena);
    if rows = nil then exit(false);
    success := true;
    propertyItem := value^.Properties;
    while (propertyItem <> nil) and success do begin
        row := NewObject(arena);
        success := (row <> nil) and AddTextProperty(arena, row, 'Name', propertyItem^.Name, true) and
            AddProperty(arena, row, 'Value', propertyItem^.Value, true) and AppendValue(arena, rows, row);
        ReleaseValue(arena, row);
        propertyItem := propertyItem^.Next;
    end;
    if success then success := FormatValue(arena, rows, context, writer);
    ReleaseValue(arena, rows);
    FormatHashtable := success;
end;

procedure FormatListRow(value : PAshValue; context : Pointer; writer : TAshFormatWriter; groupHeading : Boolean);
var
    propertyItem : PAshProperty;
    width        : uint32;
    digits       : array[0..20] of char;

begin
    width := 0;
    propertyItem := NextVisible(value^.Properties);
    while propertyItem <> nil do begin
        if TextLength(propertyItem^.Name) > width then width := TextLength(propertyItem^.Name);
        propertyItem := NextVisible(propertyItem^.Next);
    end;
    writer(context, #10);
    if groupHeading then WriteGroupHeading(value, context, writer);
    propertyItem := NextVisible(value^.Properties);
    while propertyItem <> nil do begin
        writer(context, propertyItem^.Name);
        RepeatText(context, writer, ' ', width - TextLength(propertyItem^.Name));
        writer(context, ' : ');
        writer(context, ValueText(propertyItem^.Value, @digits[0]));
        writer(context, #10);
        propertyItem := NextVisible(propertyItem^.Next);
    end;
    writer(context, #10);
end;

function FormatValue(var arena : TAshArena; value : PAshValue; context : Pointer; writer : TAshFormatWriter) : Boolean;
var
    digits       : array[0..20] of char;
    item         : PAshValueItem;
    stop         : PAshValueItem;
    row          : TAshValueItem;
    index        : uint32;
    previous     : PAshValue;

begin
    FormatValue := true;
    if value = nil then exit;
    case value^.Kind of
        avHashtable: FormatValue := FormatHashtable(arena, value, context, writer);
        avReference: begin
            row.Value := NewObject(arena);
            row.Next := nil;
            FormatValue := (row.Value <> nil) and AddProperty(arena, row.Value, 'Value', value^.ReferencedValue, true);
            if FormatValue then FormatValue := FormatTable(arena, @row, nil, context, writer);
            ReleaseValue(arena, row.Value);
        end;
        avBytes: begin
            index := 0;
            while index < value^.ByteCount do begin
                writer(context, UInt32Text(value^.Bytes[index], @digits[0]));
                writer(context, #10);
                inc(index);
            end;
        end;
        avArray: begin
            item := value^.First;
            previous := nil;
            while item <> nil do begin
                if (item^.Value <> nil) and (item^.Value^.Kind = avObject) then begin
                    if item^.Value^.ListView and (item^.Value^.DisplayText = nil) then begin
                        FormatListRow(item^.Value, context, writer, not SameGroup(previous, item^.Value));
                        previous := item^.Value;
                        item := item^.Next;
                    end else if item^.Value^.DisplayText <> nil then begin
                        if not FormatValue(arena, item^.Value, context, writer) then exit(false);
                        previous := nil;
                        item := item^.Next;
                    end else begin
                        stop := item^.Next;
                        while (stop <> nil) and SameView(item^.Value, stop^.Value) do stop := stop^.Next;
                        if not FormatTable(arena, item, stop, context, writer) then exit(false);
                        previous := nil;
                        item := stop;
                    end;
                end else begin
                    if not FormatValue(arena, item^.Value, context, writer) then exit(false);
                    previous := nil;
                    item := item^.Next;
                end;
            end;
        end;
        avObject: begin
            if value^.DisplayText <> nil then begin
                writer(context, value^.DisplayText);
                exit(true);
            end;
            if value^.ListView then begin
                FormatListRow(value, context, writer, true);
                exit(true);
            end;
            row.Value := value;
            row.Next := nil;
            FormatValue := FormatTable(arena, @row, nil, context, writer);
        end;
        else begin
            writer(context, ValueText(value, @digits[0]));
            writer(context, #10);
        end;
    end;
end;

end.
