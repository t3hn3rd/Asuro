unit ash.format;

interface

uses
    ash.memory,
    ash.values;

type
    TAshFormatWriter = procedure(context : Pointer; text : PChar);

function FormatValue(var arena : TAshArena; value : PAshValue; context : Pointer; writer : TAshFormatWriter) : Boolean;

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

begin
    padding := 0;
    if TextLength(text) < column^.Width then padding := column^.Width - TextLength(text);
    if column^.Numeric then RepeatText(context, writer, ' ', padding);
    writer(context, text);
    if column^.Next <> nil then begin
        if not column^.Numeric then RepeatText(context, writer, ' ', padding);
        writer(context, '  ');
    end;
end;

function NextVisible(item : PAshProperty) : PAshProperty;
begin
    while (item <> nil) and not item^.Visible do item := item^.Next;
    NextVisible := item;
end;

function SameView(first, second : PAshValue) : Boolean;
var
    left  : PAshProperty;
    right : PAshProperty;
    a     : array[0..20] of char;
    b     : array[0..20] of char;

begin
    SameView := false;
    if (second = nil) or (second^.Kind <> avObject) then exit;
    if first^.ListView or second^.ListView then exit;
    if (first^.DisplayText <> nil) or (second^.DisplayText <> nil) then exit;
    if (first^.Group = nil) <> (second^.Group = nil) then exit;
    if first^.Group <> nil then begin
        if not SameName(first^.GroupLabel, second^.GroupLabel) then exit;
        if not SameName(ValueText(first^.Group^.Value, @a[0]), ValueText(second^.Group^.Value, @b[0])) then exit;
    end;
    left := NextVisible(first^.Properties);
    right := NextVisible(second^.Properties);
    while (left <> nil) and (right <> nil) do begin
        if not SameName(left^.Name, right^.Name) then exit;
        left := NextVisible(left^.Next);
        right := NextVisible(right^.Next);
    end;
    SameView := (left = nil) and (right = nil);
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
                if not (propertyItem^.Value^.Kind in [avInteger, avDecimal]) then column^.Numeric := false;
                text := ValueText(propertyItem^.Value, @digits[0]);
                length := TextLength(text);
                if length > column^.Width then column^.Width := length;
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
    if first^.Value^.Group <> nil then begin
        writer(context, '    ');
        writer(context, first^.Value^.GroupLabel);
        writer(context, ': ');
        writer(context, ValueText(first^.Value^.Group^.Value, @digits[0]));
        writer(context, #10#10);
    end;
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

function FormatValue(var arena : TAshArena; value : PAshValue; context : Pointer; writer : TAshFormatWriter) : Boolean;
var
    digits       : array[0..20] of char;
    item         : PAshValueItem;
    stop         : PAshValueItem;
    row          : TAshValueItem;
    propertyItem : PAshProperty;
    width        : uint32;

begin
    FormatValue := true;
    if value = nil then exit;
    case value^.Kind of
        avHashtable: FormatValue := FormatHashtable(arena, value, context, writer);
        avArray: begin
            item := value^.First;
            while item <> nil do begin
                if (item^.Value <> nil) and (item^.Value^.Kind = avObject) then begin
                    if item^.Value^.ListView or (item^.Value^.DisplayText <> nil) then begin
                        if not FormatValue(arena, item^.Value, context, writer) then exit(false);
                        item := item^.Next;
                    end else begin
                        stop := item^.Next;
                        while (stop <> nil) and SameView(item^.Value, stop^.Value) do stop := stop^.Next;
                        if not FormatTable(arena, item, stop, context, writer) then exit(false);
                        item := stop;
                    end;
                end else begin
                    if not FormatValue(arena, item^.Value, context, writer) then exit(false);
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
                width := 0;
                propertyItem := NextVisible(value^.Properties);
                while propertyItem <> nil do begin
                    if TextLength(propertyItem^.Name) > width then width := TextLength(propertyItem^.Name);
                    propertyItem := NextVisible(propertyItem^.Next);
                end;
                writer(context, #10);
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
