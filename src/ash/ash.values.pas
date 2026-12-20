unit ash.values;

interface

uses
    ash.memory,
    ash.decimal;

type
    TAshValueKind = (
        avText,
        avInteger,
        avDecimal,
        avBoolean,
        avArray,
        avObject,
        avHashtable
    );
    PAshValue = ^TAshValue;
    PAshValueItem = ^TAshValueItem;
    PAshProperty = ^TAshProperty;
    PAshPropertyBuckets = ^TAshPropertyBuckets;
    TAshPropertyBuckets = array[0..4095] of PAshProperty;
    TAshValueItem = record
        Next  : PAshValueItem;
        Value : PAshValue;
    end;
    TAshProperty = record
        Next     : PAshProperty;
        HashNext : PAshProperty;
        Name     : PChar;
        Value    : PAshValue;
        Visible  : Boolean;
    end;
    TAshValue = record
        References : uint32;
        case Kind : TAshValueKind of
            avText: (Text : PChar);
            avInteger: (Number : sint64);
            avDecimal: (Fraction : TAshDecimal; FractionText : PChar);
            avBoolean: (Truth : Boolean);
            avArray: (
                Count : uint32;
                First : PAshValueItem;
                Last  : PAshValueItem);
            avObject, avHashtable: (
                Properties    : PAshProperty;
                LastProperty  : PAshProperty;
                PropertyCount : uint32;
                Buckets       : PAshPropertyBuckets;
                BucketCount   : uint32;
                Group         : PAshProperty;
                GroupLabel    : PChar;
                DisplayText   : PChar;
                ListView      : Boolean);
    end;

function NewText(var arena : TAshArena; text : PChar) : PAshValue;
function NewInteger(var arena : TAshArena; number : sint64) : PAshValue;
function NewDecimal(var arena : TAshArena; var number : TAshDecimal) : PAshValue;
function NumericValue(value : PAshValue; var number : TAshDecimal) : Boolean;
function NewBoolean(var arena : TAshArena; truth : Boolean) : PAshValue;
function NewArray(var arena : TAshArena) : PAshValue;
function NewObject(var arena : TAshArena) : PAshValue;
function NewHashtable(var arena : TAshArena) : PAshValue;
function ObjectFromHashtable(var arena : TAshArena; table : PAshValue) : PAshValue;
function RetainValue(value : PAshValue) : PAshValue;
procedure ReleaseValue(var arena : TAshArena; value : PAshValue);
function AppendValue(var arena : TAshArena; values, value : PAshValue) : Boolean;
function ArrayItem(values : PAshValue; index : uint32) : PAshValue;
function FindProperty(value : PAshValue; name : PChar) : PAshProperty;
function AddProperty(var arena : TAshArena; value : PAshValue; name : PChar; member : PAshValue; visible : Boolean) : Boolean;
function SetProperty(var arena : TAshArena; value : PAshValue; name : PChar; member : PAshValue) : Boolean;
function RemoveHashtableProperty(var arena : TAshArena; value : PAshValue; name : PChar) : Boolean;
procedure ClearHashtable(var arena : TAshArena; value : PAshValue);
function ContainsReference(value, target : PAshValue; depth : uint32) : Boolean;
function AddTextProperty(var arena : TAshArena; value : PAshValue; name, text : PChar; visible : Boolean) : Boolean;
function AddIntegerProperty(var arena : TAshArena; value : PAshValue; name : PChar; number : sint64; visible : Boolean) : Boolean;
function AddBooleanProperty(var arena : TAshArena; value : PAshValue; name : PChar; truth, visible : Boolean) : Boolean;
function SetDisplayGroup(var arena : TAshArena; value : PAshValue; name, labelText : PChar) : Boolean;
function ValueText(value : PAshValue; buffer : PChar) : PChar;
function ParseInteger(text : PChar; var number : sint64) : Boolean;
function ValueTruthy(value : PAshValue) : Boolean;
function CompareValues(left, right : PAshValue) : sint32;
function ValuesEqual(left, right : PAshValue) : Boolean;

implementation

uses
    ash.strings;

function NewValue(var arena : TAshArena; kind : TAshValueKind) : PAshValue;
var
    value : PAshValue;

begin
    value := PAshValue(ArenaAlloc(arena, SizeOf(TAshValue)));
    if value <> nil then begin
        value^.References := 1;
        value^.Kind := kind;
    end;
    NewValue := value;
end;

function NewText(var arena : TAshArena; text : PChar) : PAshValue;
var
    value : PAshValue;

begin
    NewText := nil;
    if text = nil then exit;
    value := NewValue(arena, avText);
    if value = nil then exit;
    value^.Text := CopySpan(arena, text, TextLength(text));
    if value^.Text = nil then begin
        ArenaFree(arena, value);
        exit;
    end;
    NewText := value;
end;

function NewInteger(var arena : TAshArena; number : sint64) : PAshValue;
begin
    NewInteger := NewValue(arena, avInteger);
    if NewInteger <> nil then NewInteger^.Number := number;
end;

function NewDecimal(var arena : TAshArena; var number : TAshDecimal) : PAshValue;
var
    value  : PAshValue;
    buffer : TAshDecimalBuffer;

begin
    NewDecimal := nil;
    value := NewValue(arena, avDecimal);
    if value = nil then exit;
    value^.Fraction := number;
    DecimalText(number, buffer);
    value^.FractionText := CopySpan(arena, @buffer[0], TextLength(@buffer[0]));
    if value^.FractionText = nil then begin
        ArenaFree(arena, value);
        exit;
    end;
    NewDecimal := value;
end;

function NumericValue(value : PAshValue; var number : TAshDecimal) : Boolean;
begin
    if value = nil then exit(false);
    if value^.Kind = avDecimal then number := value^.Fraction
    else if value^.Kind = avInteger then begin
        number.Coefficient := value^.Number;
        number.Scale := 0;
    end else exit(false);
    NumericValue := true;
end;

function NewBoolean(var arena : TAshArena; truth : Boolean) : PAshValue;
begin
    NewBoolean := NewValue(arena, avBoolean);
    if NewBoolean <> nil then NewBoolean^.Truth := truth;
end;

function NewArray(var arena : TAshArena) : PAshValue;
begin
    NewArray := NewValue(arena, avArray);
    if NewArray <> nil then begin
        NewArray^.First := nil;
        NewArray^.Last := nil;
        NewArray^.Count := 0;
    end;
end;

function NewPropertyContainer(var arena : TAshArena; kind : TAshValueKind) : PAshValue;
begin
    NewPropertyContainer := NewValue(arena, kind);
    if NewPropertyContainer <> nil then begin
        NewPropertyContainer^.Properties := nil;
        NewPropertyContainer^.LastProperty := nil;
        NewPropertyContainer^.PropertyCount := 0;
        NewPropertyContainer^.Buckets := nil;
        NewPropertyContainer^.BucketCount := 0;
        NewPropertyContainer^.Group := nil;
        NewPropertyContainer^.GroupLabel := nil;
        NewPropertyContainer^.DisplayText := nil;
        NewPropertyContainer^.ListView := false;
    end;
end;

function NewObject(var arena : TAshArena) : PAshValue;
begin
    NewObject := NewPropertyContainer(arena, avObject);
end;

function NewHashtable(var arena : TAshArena) : PAshValue;
begin
    NewHashtable := NewPropertyContainer(arena, avHashtable);
end;

function RetainValue(value : PAshValue) : PAshValue;
begin
    if value <> nil then inc(value^.References);
    RetainValue := value;
end;

procedure ReleaseValue(var arena : TAshArena; value : PAshValue);
var
    item         : PAshValueItem;
    propertyItem : PAshProperty;

begin
    if value = nil then exit;
    dec(value^.References);
    if value^.References <> 0 then exit;
    case value^.Kind of
        avText: ArenaFree(arena, value^.Text);
        avDecimal: ArenaFree(arena, value^.FractionText);
        avArray: while value^.First <> nil do begin
            item := value^.First;
            value^.First := item^.Next;
            ReleaseValue(arena, item^.Value);
            ArenaFree(arena, item);
        end;
        avObject, avHashtable: begin
            while value^.Properties <> nil do begin
                propertyItem := value^.Properties;
                value^.Properties := propertyItem^.Next;
                ReleaseValue(arena, propertyItem^.Value);
                ArenaFree(arena, propertyItem^.Name);
                ArenaFree(arena, propertyItem);
            end;
            ArenaFree(arena, value^.GroupLabel);
            ArenaFree(arena, value^.DisplayText);
            ArenaFree(arena, value^.Buckets);
        end;
    end;
    ArenaFree(arena, value);
end;

function AppendValue(var arena : TAshArena; values, value : PAshValue) : Boolean;
var
    item : PAshValueItem;

begin
    AppendValue := false;
    if (values = nil) or (values^.Kind <> avArray) or (values = value) then exit;
    if values^.Count = High(uint32) then exit;
    item := PAshValueItem(ArenaAlloc(arena, SizeOf(TAshValueItem)));
    if item = nil then exit;
    item^.Value := RetainValue(value);
    item^.Next := nil;
    if values^.Last = nil then values^.First := item else values^.Last^.Next := item;
    values^.Last := item;
    inc(values^.Count);
    AppendValue := true;
end;

function ArrayItem(values : PAshValue; index : uint32) : PAshValue;
var
    item : PAshValueItem;

begin
    ArrayItem := nil;
    if (values = nil) or (values^.Kind <> avArray) or (index >= values^.Count) then exit;
    item := values^.First;
    while index > 0 do begin
        item := item^.Next;
        dec(index);
    end;
    ArrayItem := item^.Value;
end;

function PropertyHash(name : PChar) : uint32;
var
    ch   : char;
    hash : uint32;

begin
    hash := 2166136261;
    while name^ <> #0 do begin
        ch := name^;
        if ch in ['A'..'Z'] then ch := char(Ord(ch) + 32);
        hash := uint32((uint64(hash xor uint32(Ord(ch))) * 16777619) and $FFFFFFFF);
        inc(name);
    end;
    PropertyHash := hash;
end;

function EnsureHashtableBuckets(var arena : TAshArena; value : PAshValue) : Boolean;
var
    buckets : PAshPropertyBuckets;
    count   : uint32;
    index   : uint32;
    item    : PAshProperty;

begin
    EnsureHashtableBuckets := true;
    if value^.Kind <> avHashtable then exit;
    count := value^.BucketCount;
    if count = 0 then count := 8
    else begin
        if (value^.PropertyCount < count * 2) or (count > (High(TAshPropertyBuckets) + 1) div 2) then exit;
        count := count * 2;
    end;
    buckets := PAshPropertyBuckets(ArenaAlloc(arena, count * SizeOf(PAshProperty)));
    if buckets = nil then exit(value^.Buckets <> nil);
    for index := 0 to count - 1 do buckets^[index] := nil;
    item := value^.Properties;
    while item <> nil do begin
        index := PropertyHash(item^.Name) mod count;
        item^.HashNext := buckets^[index];
        buckets^[index] := item;
        item := item^.Next;
    end;
    ArenaFree(arena, value^.Buckets);
    value^.Buckets := buckets;
    value^.BucketCount := count;
end;

function FindProperty(value : PAshValue; name : PChar) : PAshProperty;
var
    item : PAshProperty;

begin
    FindProperty := nil;
    if (value = nil) or not (value^.Kind in [avObject, avHashtable]) or (name = nil) then exit;
    if value^.Kind = avHashtable then begin
        if value^.BucketCount = 0 then exit;
        item := value^.Buckets^[PropertyHash(name) mod value^.BucketCount];
        while item <> nil do begin
            if SameName(item^.Name, name) then exit(item);
            item := item^.HashNext;
        end;
        exit;
    end;
    item := value^.Properties;
    while item <> nil do begin
        if SameName(item^.Name, name) then exit(item);
        item := item^.Next;
    end;
end;

function AddProperty(var arena : TAshArena; value : PAshValue; name : PChar; member : PAshValue; visible : Boolean) : Boolean;
var
    item  : PAshProperty;
    index : uint32;

begin
    AddProperty := false;
    if (value = nil) or not (value^.Kind in [avObject, avHashtable]) or (value = member) or (name = nil) then exit;
    if (value^.Kind = avObject) and (name^ = #0) then exit;
    if value^.PropertyCount = High(uint32) then exit;
    if FindProperty(value, name) <> nil then exit;
    item := PAshProperty(ArenaAlloc(arena, SizeOf(TAshProperty)));
    if item = nil then exit;
    item^.Name := CopySpan(arena, name, TextLength(name));
    if item^.Name = nil then begin
        ArenaFree(arena, item);
        exit;
    end;
    if not EnsureHashtableBuckets(arena, value) then begin
        ArenaFree(arena, item^.Name);
        ArenaFree(arena, item);
        exit;
    end;
    item^.Value := RetainValue(member);
    item^.Visible := visible;
    item^.Next := nil;
    item^.HashNext := nil;
    if value^.Kind = avHashtable then begin
        index := PropertyHash(name) mod value^.BucketCount;
        item^.HashNext := value^.Buckets^[index];
        value^.Buckets^[index] := item;
    end;
    if value^.LastProperty = nil then value^.Properties := item else value^.LastProperty^.Next := item;
    value^.LastProperty := item;
    inc(value^.PropertyCount);
    AddProperty := true;
end;

function ContainsReference(value, target : PAshValue; depth : uint32) : Boolean;
var
    item         : PAshValueItem;
    propertyItem : PAshProperty;

begin
    ContainsReference := false;
    if value = nil then exit;
    if value = target then exit(true);
    if depth >= 32 then exit(true);
    if value^.Kind = avArray then begin
        item := value^.First;
        while item <> nil do begin
            if ContainsReference(item^.Value, target, depth + 1) then exit(true);
            item := item^.Next;
        end;
    end else if value^.Kind in [avObject, avHashtable] then begin
        propertyItem := value^.Properties;
        while propertyItem <> nil do begin
            if ContainsReference(propertyItem^.Value, target, depth + 1) then exit(true);
            propertyItem := propertyItem^.Next;
        end;
    end;
end;

function SetProperty(var arena : TAshArena; value : PAshValue; name : PChar; member : PAshValue) : Boolean;
var
    item : PAshProperty;
    old  : PAshValue;

begin
    SetProperty := false;
    if (value = nil) or not (value^.Kind in [avObject, avHashtable]) or (name = nil) then exit;
    if ContainsReference(member, value, 0) then exit;
    item := FindProperty(value, name);
    if item = nil then begin
        if value^.Kind = avHashtable then exit(AddProperty(arena, value, name, member, true));
        exit;
    end;
    old := item^.Value;
    item^.Value := RetainValue(member);
    ReleaseValue(arena, old);
    SetProperty := true;
end;

function RemoveHashtableProperty(var arena : TAshArena; value : PAshValue; name : PChar) : Boolean;
var
    item     : PAshProperty;
    previous : PAshProperty;
    bucket   : uint32;
    hashItem : PAshProperty;
    hashPrev : PAshProperty;

begin
    RemoveHashtableProperty := false;
    if (value = nil) or (value^.Kind <> avHashtable) or (name = nil) then exit;
    item := FindProperty(value, name);
    if item = nil then exit(true);
    previous := nil;
    hashItem := value^.Properties;
    while hashItem <> item do begin
        previous := hashItem;
        hashItem := hashItem^.Next;
    end;
    if previous = nil then value^.Properties := item^.Next else previous^.Next := item^.Next;
    if value^.LastProperty = item then value^.LastProperty := previous;
    bucket := PropertyHash(name) mod value^.BucketCount;
    hashPrev := nil;
    hashItem := value^.Buckets^[bucket];
    while hashItem <> item do begin
        hashPrev := hashItem;
        hashItem := hashItem^.HashNext;
    end;
    if hashPrev = nil then value^.Buckets^[bucket] := item^.HashNext else hashPrev^.HashNext := item^.HashNext;
    if value^.Group = item then begin
        value^.Group := nil;
        ArenaFree(arena, value^.GroupLabel);
        value^.GroupLabel := nil;
    end;
    dec(value^.PropertyCount);
    ReleaseValue(arena, item^.Value);
    ArenaFree(arena, item^.Name);
    ArenaFree(arena, item);
    RemoveHashtableProperty := true;
end;

procedure ClearHashtable(var arena : TAshArena; value : PAshValue);
var
    item : PAshProperty;

begin
    if (value = nil) or (value^.Kind <> avHashtable) then exit;
    while value^.Properties <> nil do begin
        item := value^.Properties;
        value^.Properties := item^.Next;
        ReleaseValue(arena, item^.Value);
        ArenaFree(arena, item^.Name);
        ArenaFree(arena, item);
    end;
    ArenaFree(arena, value^.Buckets);
    value^.Buckets := nil;
    value^.BucketCount := 0;
    value^.PropertyCount := 0;
    value^.LastProperty := nil;
    value^.Group := nil;
    ArenaFree(arena, value^.GroupLabel);
    value^.GroupLabel := nil;
end;

function ObjectFromHashtable(var arena : TAshArena; table : PAshValue) : PAshValue;
var
    value : PAshValue;
    item  : PAshProperty;

begin
    ObjectFromHashtable := nil;
    if (table = nil) or (table^.Kind <> avHashtable) then exit;
    value := NewObject(arena);
    if value = nil then exit;
    item := table^.Properties;
    while item <> nil do begin
        if not AddProperty(arena, value, item^.Name, item^.Value, true) then begin
            ReleaseValue(arena, value);
            exit;
        end;
        item := item^.Next;
    end;
    ObjectFromHashtable := value;
end;

function AddTextProperty(var arena : TAshArena; value : PAshValue; name, text : PChar; visible : Boolean) : Boolean;
var
    member : PAshValue;

begin
    if text = nil then exit(AddProperty(arena, value, name, nil, visible));
    member := NewText(arena, text);
    if member = nil then exit(false);
    AddTextProperty := AddProperty(arena, value, name, member, visible);
    ReleaseValue(arena, member);
end;

function AddIntegerProperty(var arena : TAshArena; value : PAshValue; name : PChar; number : sint64; visible : Boolean) : Boolean;
var
    member : PAshValue;

begin
    member := NewInteger(arena, number);
    if member = nil then exit(false);
    AddIntegerProperty := AddProperty(arena, value, name, member, visible);
    ReleaseValue(arena, member);
end;

function AddBooleanProperty(var arena : TAshArena; value : PAshValue; name : PChar; truth, visible : Boolean) : Boolean;
var
    member : PAshValue;

begin
    member := NewBoolean(arena, truth);
    if member = nil then exit(false);
    AddBooleanProperty := AddProperty(arena, value, name, member, visible);
    ReleaseValue(arena, member);
end;

function SetDisplayGroup(var arena : TAshArena; value : PAshValue; name, labelText : PChar) : Boolean;
var
    item      : PAshProperty;
    labelCopy : PChar;

begin
    SetDisplayGroup := false;
    item := FindProperty(value, name);
    if item = nil then exit;
    labelCopy := CopySpan(arena, labelText, TextLength(labelText));
    if labelCopy = nil then exit;
    ArenaFree(arena, value^.GroupLabel);
    value^.Group := item;
    value^.GroupLabel := labelCopy;
    SetDisplayGroup := true;
end;

function IntegerText(number : sint64; buffer : PChar) : PChar;
var
    magnitude : uint64;
    index     : uint32;

begin
    index := 20;
    buffer[index] := #0;
    if number < 0 then magnitude := uint64(-(number + 1)) + 1 else magnitude := uint64(number);
    repeat
        dec(index);
        buffer[index] := char(Ord('0') + magnitude mod 10);
        magnitude := magnitude div 10;
    until magnitude = 0;
    if number < 0 then begin
        dec(index);
        buffer[index] := '-';
    end;
    IntegerText := @buffer[index];
end;

function ValueText(value : PAshValue; buffer : PChar) : PChar;
var
    item : PAshProperty;

begin
    if value = nil then exit('');
    case value^.Kind of
        avText: ValueText := value^.Text;
        avInteger: ValueText := IntegerText(value^.Number, buffer);
        avDecimal: ValueText := value^.FractionText;
        avBoolean: if value^.Truth then ValueText := 'True' else ValueText := 'False';
        avArray: ValueText := 'System.Object[]';
        avHashtable: ValueText := 'System.Collections.Hashtable';
        avObject: begin
            item := FindProperty(value, 'FullName');
            if item = nil then item := FindProperty(value, 'Name');
            if (item <> nil) and (item^.Value <> nil) and (item^.Value^.Kind = avText) then ValueText := item^.Value^.Text
            else ValueText := 'PSCustomObject';
        end;
    end;
end;

function ValueTruthy(value : PAshValue) : Boolean;
begin
    while (value <> nil) and (value^.Kind = avArray) do begin
        if value^.Count = 0 then exit(false);
        if value^.Count > 1 then exit(true);
        value := value^.First^.Value;
    end;
    if value = nil then exit(false);
    case value^.Kind of
        avText: ValueTruthy := value^.Text[0] <> #0;
        avInteger: ValueTruthy := value^.Number <> 0;
        avDecimal: ValueTruthy := value^.Fraction.Coefficient <> 0;
        avBoolean: ValueTruthy := value^.Truth;
        else ValueTruthy := true;
    end;
end;

function CompareValues(left, right : PAshValue) : sint32;
var
    leftBuffer   : array[0..20] of char;
    rightBuffer  : array[0..20] of char;
    leftDecimal  : TAshDecimal;
    rightDecimal : TAshDecimal;

begin
    if left = right then exit(0);
    if left = nil then exit(-1);
    if right = nil then exit(1);
    if (left^.Kind = avInteger) and (right^.Kind = avInteger) then begin
        if left^.Number < right^.Number then exit(-1);
        if left^.Number > right^.Number then exit(1);
        exit(0);
    end;
    if NumericValue(left, leftDecimal) and NumericValue(right, rightDecimal) then exit(CompareDecimal(leftDecimal, rightDecimal));
    if (left^.Kind = avBoolean) and (right^.Kind = avBoolean) then exit(Ord(left^.Truth) - Ord(right^.Truth));
    CompareValues := CompareNames(ValueText(left, @leftBuffer[0]), ValueText(right, @rightBuffer[0]));
end;

function ValuesEqual(left, right : PAshValue) : Boolean;
begin
    if left = right then exit(true);
    if (left = nil) or (right = nil) then exit(false);
    if (left^.Kind in [avObject, avHashtable]) or (right^.Kind in [avObject, avHashtable]) then exit(false);
    ValuesEqual := CompareValues(left, right) = 0;
end;

function ParseInteger(text : PChar; var number : sint64) : Boolean;
var
    magnitude : uint64;
    limit     : uint64;
    digit     : uint32;
    negative  : Boolean;

begin
    ParseInteger := false;
    if (text = nil) or (text^ = #0) then exit;
    negative := text^ = '-';
    if text^ in ['+', '-'] then inc(text);
    if text^ = #0 then exit;
    limit := uint64(High(sint64));
    if negative then inc(limit);
    magnitude := 0;
    while text^ <> #0 do begin
        if not (text^ in ['0'..'9']) then exit;
        digit := Ord(text^) - Ord('0');
        if magnitude > (limit - digit) div 10 then exit;
        magnitude := magnitude * 10 + digit;
        inc(text);
    end;
    if negative then begin
        if magnitude = limit then number := Low(sint64) else number := -sint64(magnitude);
    end else number := sint64(magnitude);
    ParseInteger := true;
end;

end.
