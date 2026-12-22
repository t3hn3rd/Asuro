unit ash.modules.help;

interface

uses
    ash.memory,
    ash.modules,
    ash.runtime;

function RegisterHelpCommand(var arena : TAshArena; ownerModule : PAshModule) : Boolean;
function ShowCommandHelp(var session : TAshSession; command : PAshCommand) : Boolean;

implementation

uses
    ash.host,
    ash.help,
    ash.help.core,
    ash.module.catalog,
    ash.parser,
    ash.strings,
    ash.values;

type
    TAshHelpView = (
        hvBasic,
        hvDetailed,
        hvFull,
        hvExamples,
        hvParameter
    );
    THelpBuilder = record
        Arena    : PAshArena;
        Data     : PChar;
        Length   : uint32;
        Capacity : uint32;
        Failed   : Boolean;
    end;
    THelpQuery = record
        Name          : PChar;
        View          : TAshHelpView;
        ParameterName : PChar;
        Category      : PAshArgument;
        Component     : PAshArgument;
        Functionality : PAshArgument;
        Role          : PAshArgument;
    end;

procedure InitBuilder(var builder : THelpBuilder; var arena : TAshArena);
begin
    builder.Arena := @arena;
    builder.Data := nil;
    builder.Length := 0;
    builder.Capacity := 0;
    builder.Failed := false;
end;

procedure Append(var builder : THelpBuilder; text : PChar);
var
    length   : uint32;
    capacity : uint32;
    index    : uint32;
    buffer   : PChar;

begin
    if builder.Failed or (text = nil) then exit;
    length := TextLength(text);
    if length >= High(uint32) - builder.Length then begin
        builder.Failed := true;
        exit;
    end;
    if builder.Length + length + 1 > builder.Capacity then begin
        capacity := builder.Capacity;
        if capacity < 256 then capacity := 256;
        while capacity < builder.Length + length + 1 do begin
            if capacity > High(uint32) div 2 then begin
                builder.Failed := true;
                exit;
            end;
            capacity := capacity * 2;
        end;
        buffer := PChar(ArenaAlloc(builder.Arena^, capacity));
        if buffer = nil then begin
            builder.Failed := true;
            exit;
        end;
        index := 0;
        while index < builder.Length do begin
            buffer[index] := builder.Data[index];
            inc(index);
        end;
        ArenaFree(builder.Arena^, builder.Data);
        builder.Data := buffer;
        builder.Capacity := capacity;
    end;
    index := 0;
    while index < length do begin
        builder.Data[builder.Length + index] := text[index];
        inc(index);
    end;
    inc(builder.Length, length);
    builder.Data[builder.Length] := #0;
end;

procedure IndentText(var builder : THelpBuilder; text, indent : PChar);
var
    start  : PChar;
    finish : PChar;
    line   : PChar;

begin
    if (text = nil) or (text^ = #0) then begin
        Append(builder, indent);
        Append(builder, 'None.'#10);
        exit;
    end;
    start := text;
    while start^ <> #0 do begin
        finish := start;
        while not (finish^ in [#0, #10, #13]) do inc(finish);
        while (start <> finish) and (start^ in [' ', #9]) do inc(start);
        line := CopySpan(builder.Arena^, start, PtrUInt(finish) - PtrUInt(start));
        if line = nil then begin
            builder.Failed := true;
            exit;
        end;
        Append(builder, indent);
        Append(builder, line);
        Append(builder, #10);
        ArenaFree(builder.Arena^, line);
        start := finish;
        if start^ = #13 then inc(start);
        if start^ = #10 then inc(start);
    end;
end;

procedure Heading(var builder : THelpBuilder; name : PChar);
begin
    if builder.Length <> 0 then Append(builder, #10);
    Append(builder, name);
    Append(builder, #10);
end;

function TextProperty(value : PAshValue; name : PChar) : PChar;
var
    member : PAshProperty;

begin
    TextProperty := nil;
    member := FindProperty(value, name);
    if (member <> nil) and (member^.Value <> nil) and (member^.Value^.Kind = avText) then TextProperty := member^.Value^.Text;
end;

function PropertyValue(value : PAshValue; name : PChar) : PAshValue;
var
    member : PAshProperty;

begin
    PropertyValue := nil;
    member := FindProperty(value, name);
    if member <> nil then PropertyValue := member^.Value;
end;

function TextOr(text, fallback : PChar) : PChar;
begin
    if (text = nil) or (text^ = #0) then exit(fallback);
    TextOr := text;
end;

function AppendTextValue(var arena : TAshArena; values : PAshValue; text : PChar) : Boolean;
var
    value : PAshValue;

begin
    value := NewText(arena, text);
    AppendTextValue := (value <> nil) and AppendValue(arena, values, value);
    ReleaseValue(arena, value);
end;

function AddWrapper(var arena : TAshArena; topic : PAshValue; name, innerName : PChar; inner : PAshValue) : Boolean;
var
    wrapper : PAshValue;

begin
    wrapper := NewObject(arena);
    AddWrapper := (wrapper <> nil) and AddProperty(arena, wrapper, innerName, inner, true) and AddProperty(arena, topic, name, wrapper, true);
    ReleaseValue(arena, wrapper);
end;

function AddTypeName(var arena : TAshArena; topic : PAshValue; propertyName, typeName : PChar) : Boolean;
var
    value : PAshValue;

begin
    value := NewText(arena, typeName);
    AddTypeName := (value <> nil) and AddWrapper(arena, topic, propertyName, 'Name', value);
    ReleaseValue(arena, value);
end;

function CanonicalParameter(command : PAshCommand; name : PChar) : PChar;
begin
    if SameName(name, '-LP') or SameName(name, '-PSPath') then exit('-LiteralPath');
    if SameName(name, '-wi') then exit('-WhatIf');
    if SameName(name, '-cf') then exit('-Confirm');
    if SameName(command^.Name, 'Get-Content') then begin
        if SameName(name, '-Head') or SameName(name, '-First') then exit('-TotalCount');
        if SameName(name, '-Last') then exit('-Tail');
    end;
    CanonicalParameter := name;
end;

function IsCommonParameter(name : PChar) : Boolean;
const
    NAMES : array[0..11] of PChar = ('-Debug', '-ErrorAction', '-ErrorVariable', '-InformationAction',
        '-InformationVariable', '-OutBuffer', '-OutVariable', '-PipelineVariable', '-ProgressAction',
        '-Verbose', '-WarningAction', '-WarningVariable');

var
    index : uint32;

begin
    IsCommonParameter := false;
    for index := 0 to High(NAMES) do
        if SameName(name, NAMES[index]) or SameName(name, @NAMES[index][1]) then exit(true);
end;

function ParameterTypeName(command : PAshCommand; parameter : PAshParameter) : PChar;
var
    name : PChar;

begin
    if parameter^.Kind = apkSwitch then exit('SwitchParameter');
    if parameter^.Kind = apkScriptBlock then exit('ScriptBlock');
    if parameter^.ValueType = aptNamed then exit(parameter^.NamedType);
    if parameter^.IsArray or ((command^.Handler = nil) and (parameter^.Kind = apkRemaining)) then begin
        case parameter^.ValueType of
            aptString: exit('String[]');
            aptInt32: exit('Int32[]');
            aptInt64: exit('Int64[]');
            aptByte: exit('Byte[]');
            aptSByte: exit('SByte[]');
            aptInt16: exit('Int16[]');
            aptUInt16: exit('UInt16[]');
            aptUInt32: exit('UInt32[]');
            aptUInt64: exit('UInt64[]');
            aptReference: exit('PSReference[]');
            aptDecimal: exit('Decimal[]');
            aptBoolean: exit('Boolean[]');
            aptHashtable: exit('Hashtable[]');
            aptPSCustomObject: exit('PSCustomObject[]');
            else exit('Object[]');
        end;
    end;
    case parameter^.ValueType of
        aptString: exit('String');
        aptInt32: exit('Int32');
        aptInt64: exit('Int64');
        aptByte: exit('Byte');
        aptSByte: exit('SByte');
        aptInt16: exit('Int16');
        aptUInt16: exit('UInt16');
        aptUInt32: exit('UInt32');
        aptUInt64: exit('UInt64');
        aptReference: exit('PSReference');
        aptDecimal: exit('Decimal');
        aptBoolean: exit('Boolean');
        aptHashtable: exit('Hashtable');
        aptPSCustomObject: exit('PSCustomObject');
    end;
    if command^.Handler = nil then exit('Object');
    name := parameter^.Name;
    if SameName(name, '-Count') or SameName(name, '-Id') or SameName(name, '-Depth') or SameName(name, '-ReadCount') or
       SameName(name, '-TotalCount') or SameName(name, '-Tail') or SameName(name, '-First') or SameName(name, '-Last') or
       SameName(name, '-Skip') or SameName(name, '-SkipLast') or SameName(name, '-OutBuffer') or
       SameName(name, '-Seconds') or SameName(name, '-Milliseconds') or SameName(name, '-Minimum') or SameName(name, '-Maximum') or SameName(name, '-SetSeed') then exit('Int64');
    if SameName(name, '-InputObject') or SameName(name, '-Object') or SameName(name, '-Value') or SameName(name, '-Job') or SameName(name, '-MessageData') then begin
        if parameter^.Kind in [apkRemaining, apkList] then exit('Object[]');
        exit('Object');
    end;
    if SameName(name, '-ReferenceObject') or SameName(name, '-DifferenceObject') then exit('Object[]');
    if parameter^.Kind in [apkRemaining, apkList] then exit('String[]');
    ParameterTypeName := 'String';
end;

function ParameterDescription(command : PAshCommand; parameter : PAshParameter; sections : PAshHelpSection) : PChar;
var
    name : PChar;

begin
    name := CanonicalParameter(command, parameter^.Name);
    ParameterDescription := HelpText(sections, hkParameter, @name[1]);
    if ParameterDescription <> nil then exit;
    if not parameter^.Supported then exit('Recognized for compatibility; this parameter is not implemented.');
    if SameName(name, '-OutVariable') then exit('Retains the emitted values in the specified variable and forwards them to the pipeline.');
    if SameName(name, '-InputObject') then exit('Explicit values to process instead of pipeline input.');
    if SameName(name, '-Filter') then exit('Filename pattern used to restrict matching items.');
    if SameName(name, '-Include') then exit('Filename patterns to include.');
    if SameName(name, '-Exclude') then exit('Filename patterns to exclude.');
    if SameName(name, '-Skip') then exit('Skips the specified number of initial input objects.');
    if SameName(name, '-SkipLast') then exit('Skips the specified number of final input objects.');
    if SameName(name, '-MemberName') then exit('Returns the named member from each input object.');
    if SameName(name, '-EQ') then exit('Selects values equal to the comparison value.');
    if SameName(name, '-NE') then exit('Selects values unequal to the comparison value.');
    if SameName(name, '-GT') then exit('Selects values greater than the comparison value.');
    if SameName(name, '-GE') then exit('Selects values greater than or equal to the comparison value.');
    if SameName(name, '-LT') then exit('Selects values less than the comparison value.');
    if SameName(name, '-LE') then exit('Selects values less than or equal to the comparison value.');
    if SameName(name, '-Like') then exit('Selects values matching the wildcard pattern.');
    if SameName(name, '-NotLike') then exit('Selects values not matching the wildcard pattern.');
    if SameName(name, '-Match') or SameName(name, '-IMatch') or SameName(name, '-CMatch') then exit('Selects values matching the regular expression.');
    if SameName(name, '-NotMatch') or SameName(name, '-INotMatch') or SameName(name, '-CNotMatch') then exit('Selects values that do not match the regular expression.');
    if SameName(name, '-Not') then exit('Negates the property truth test.');
    if SameName(name, '-LiteralPath') then exit('A literal VFS path without wildcard expansion.');
    if SameName(name, '-FilePath') then exit('Destination file path.');
    if SameName(name, '-Name') then exit('Name or name pattern as described by the command.');
    if SameName(name, '-Scope') then exit('Scope to access, such as Local, Global, Script or a numeric parent scope.');
    if SameName(name, '-ValueOnly') then exit('Returns variable values without variable metadata.');
    if SameName(name, '-PassThru') then exit('Emits the resulting item or value.');
    if SameName(name, '-Recurse') then exit('Includes items in child directories.');
    if SameName(name, '-WhatIf') then exit('Reports the requested operation without applying it.');
    if SameName(name, '-Confirm') then exit('Requests confirmation before applying an operation.');
    if SameName(name, '-NoClobber') then exit('Prevents overwriting an existing destination file.');
    if SameName(name, '-Append') then exit('Appends output to existing contents.');
    if SameName(name, '-Delimiter') then exit('Single character separating CSV fields.');
    if SameName(name, '-Compress') then exit('Omits optional JSON whitespace.');
    if SameName(name, '-Depth') then exit('Maximum supported nesting depth.');
    if SameName(name, '-AsArray') then exit('Wraps the output in a JSON array.');
    if SameName(name, '-AsHashtable') then exit('Creates hashtables for JSON object members.');
    if SameName(name, '-NoEnumerate') then exit('Preserves a root array as one pipeline value.');
    if SameName(name, '-Stream') then exit('Emits individual formatted text lines.');
    if SameName(name, '-Pattern') then exit('Text to find in input lines.');
    if SameName(name, '-SimpleMatch') then exit('Matches the supplied text literally.');
    if SameName(name, '-CaseSensitive') then exit('Requires matching character case.');
    if SameName(name, '-NotMatch') then exit('Selects lines without the requested text.');
    if SameName(name, '-Quiet') then exit('Returns a Boolean indicating whether a match was found.');
    if SameName(name, '-List') then exit('Stops after the first match.');
    if SameName(name, '-Raw') then exit('Returns matching text rather than match metadata.');
    if SameName(name, '-Seconds') then exit('Duration in whole seconds.');
    if SameName(name, '-Milliseconds') then exit('Duration in whole milliseconds.');
    if SameName(name, '-Expression') then exit('Script block to evaluate.');
    if SameName(name, '-Minimum') then exit('Inclusive lower bound.');
    if SameName(name, '-Maximum') then exit('Exclusive upper bound.');
    if SameName(name, '-SetSeed') then exit('Initializes the session pseudorandom sequence.');
    if SameName(name, '-Message') or SameName(name, '-MessageData') then exit('Message to display.');
    if SameName(name, '-Verbose') or SameName(name, '-Debug') then exit('Enables display of the corresponding diagnostic.');
    if SameName(name, '-ErrorAction') then exit('Controls whether the diagnostic continues, is suppressed, or terminates execution.');
    if SameName(name, '-InformationAction') then exit('Controls whether informational output is displayed.');
    if SameName(name, '-Function') then exit('Names or wildcard patterns of public functions.');
    if SameName(name, '-ChildPath') then exit('Path component appended to the parent path.');
    if SameName(name, '-Leaf') then exit('Returns the final component of the path.');
    if SameName(name, '-Parent') then exit('Returns the parent path.');
    if SameName(name, '-IsAbsolute') then exit('Tests whether the path starts at the VFS root.');
    if SameName(name, '-ItemType') then exit('Type of item to create, File or Directory.');
    if SameName(name, '-NewName') then exit('New leaf name in the same directory.');
    if SameName(name, '-Destination') then exit('Destination path for a transfer.');
    if SameName(name, '-PathType') then exit('Expected item type, Any, Leaf or Container.');
    if SameName(name, '-ReferenceObject') then exit('Reference array used for comparison.');
    if SameName(name, '-DifferenceObject') then exit('Second array used for comparison.');
    if SameName(name, '-Property') then exit('Property name to inspect or compare.');
    if SameName(name, '-NoTypeInformation') then exit('Omits type metadata from CSV output.');
    ParameterDescription := 'No authored parameter description is available.';
end;

function RequiredParameter(command : PAshCommand; name : PChar) : Boolean;
var
    parameter : PAshParameter;
    rule      : PAshParameterRule;

begin
    RequiredParameter := false;
    if command^.Handler = nil then begin
        parameter := FindParameter(command, name);
        if parameter = nil then exit;
        rule := parameter^.Rules;
        while rule <> nil do begin
            if rule^.Mandatory then exit(true);
            rule := rule^.Next;
        end;
        exit;
    end;
    if SameName(command^.Name, 'Set-Alias') then exit(SameName(name, '-Name') or SameName(name, '-Value'));
    if SameName(command^.Name, 'Import-Module') then exit(SameName(name, '-Name'));
    if SameName(command^.Name, 'Start-Job') then exit(SameName(name, '-ScriptBlock'));
    if SameName(command^.Name, 'Where-Object') then exit(SameName(name, '-FilterScript') or SameName(name, '-Property'));
    if SameName(command^.Name, 'ForEach-Object') then exit(SameName(name, '-Process') or SameName(name, '-MemberName'));
    if SameName(command^.Name, 'Get-Content') or SameName(command^.Name, 'Set-Content') or SameName(command^.Name, 'Add-Content') or
       SameName(command^.Name, 'Clear-Content') or SameName(command^.Name, 'Set-Location') then
        exit(SameName(name, '-Path') or SameName(name, '-LiteralPath') or SameName(name, '-Value'));
end;

function PipelineParameter(command : PAshCommand; name : PChar) : PChar;
var
    parameter : PAshParameter;
    rule      : PAshParameterRule;
    byValue   : Boolean;
    byName    : Boolean;

begin
    PipelineParameter := 'false';
    if not command^.AcceptsPipeline then exit;
    if command^.Handler = nil then begin
        parameter := FindParameter(command, name);
        if parameter = nil then exit;
        byValue := false;
        byName := false;
        rule := parameter^.Rules;
        while rule <> nil do begin
            byValue := byValue or rule^.FromPipeline;
            byName := byName or rule^.FromProperty;
            rule := rule^.Next;
        end;
        if byValue and byName then exit('true (ByValue, ByPropertyName)');
        if byValue then exit('true (ByValue)');
        if byName then exit('true (ByPropertyName)');
        exit;
    end;
    if SameName(name, '-InputObject') or SameName(name, '-Object') or
       SameName(name, '-Value') or SameName(name, '-Job') or SameName(name, '-Id') then exit('true (ByValue)');
    if SameName(name, '-Path') or SameName(name, '-LiteralPath') then exit('true (ByPropertyName)');
end;

function WildcardParameter(command : PAshCommand; name : PChar) : Boolean;
begin
    WildcardParameter := SameName(name, '-Filter') or SameName(name, '-Include') or SameName(name, '-Exclude') or
        SameName(name, '-Verb') or SameName(name, '-Noun') or SameName(name, '-ParameterName') or
        SameName(name, '-Component') or SameName(name, '-Functionality') or SameName(name, '-Role') or SameName(name, '-Category') or SameName(name, '-Parameter');
    if SameName(name, '-Path') and (SameName(command^.Name, 'Get-Content') or SameName(command^.Name, 'Set-Content') or
       SameName(command^.Name, 'Add-Content') or SameName(command^.Name, 'Clear-Content')) then exit(true);
    if SameName(name, '-Name') and (SameName(command^.Name, 'Get-Help') or SameName(command^.Name, 'Get-Command') or SameName(command^.Name, 'Get-Alias')) then exit(true);
end;

function DefaultParameter(parameter : PAshParameter) : PChar;
begin
    if parameter^.DefaultExpression <> nil then exit(parameter^.DefaultExpression);
    if parameter^.Kind = apkSwitch then exit('false');
    if SameName(parameter^.Name, '-ReadCount') then exit('1');
    if SameName(parameter^.Name, '-Encoding') then exit('utf8NoBOM');
    if SameName(parameter^.Name, '-Separator') then exit('Space');
    DefaultParameter := 'None';
end;

function BoolText(value : Boolean) : PChar;
begin
    if value then BoolText := 'true' else BoolText := 'false';
end;

function ParameterOrder(first, second : PAshParameter) : Boolean;
var
    a : sint32;
    b : sint32;

begin
    if second = nil then exit(true);
    a := first^.Position;
    b := second^.Position;
    if a < 0 then a := High(sint32);
    if b < 0 then b := High(sint32);
    if a <> b then exit(a < b);
    ParameterOrder := CompareNames(first^.Name, second^.Name) < 0;
end;

function NextHelpParameter(command : PAshCommand; previous : PAshParameter) : PAshParameter;
var
    parameter : PAshParameter;

begin
    NextHelpParameter := nil;
    parameter := command^.Parameters;
    while parameter <> nil do begin
        if SameName(CanonicalParameter(command, parameter^.Name), parameter^.Name) and
           ((previous = nil) or ParameterOrder(previous, parameter)) and ParameterOrder(parameter, NextHelpParameter) then NextHelpParameter := parameter;
        parameter := parameter^.Next;
    end;
end;

function BuildParameter(var arena : TAshArena; command : PAshCommand; parameter : PAshParameter; sections : PAshHelpSection) : PAshValue;
var
    value     : PAshValue;
    aliases   : THelpBuilder;
    item      : PAshParameter;
    position  : PChar;
    typeName  : PChar;
    digits    : array[0..10] of char;
    success   : Boolean;
    aliasItem : PAshValueItem;
    rule      : PAshParameterRule;
    ordinal   : sint32;

begin
    BuildParameter := nil;
    InitBuilder(aliases, arena);
    item := command^.Parameters;
    while item <> nil do begin
        if not SameName(item^.Name, parameter^.Name) and SameName(CanonicalParameter(command, item^.Name), parameter^.Name) then begin
            if aliases.Length <> 0 then Append(aliases, ', ');
            Append(aliases, @item^.Name[1]);
        end;
        item := item^.Next;
    end;
    if parameter^.Aliases <> nil then begin
        aliasItem := parameter^.Aliases^.First;
        while aliasItem <> nil do begin
            if aliases.Length <> 0 then Append(aliases, ', ');
            Append(aliases, @aliasItem^.Value^.Text[1]);
            aliasItem := aliasItem^.Next;
        end;
    end;
    if parameter^.CommonAlias <> nil then begin
        if aliases.Length <> 0 then Append(aliases, ', ');
        Append(aliases, @parameter^.CommonAlias[1]);
    end;
    if aliases.Length = 0 then Append(aliases, 'None');
    position := 'Named';
    ordinal := parameter^.Position;
    if command^.Advanced then begin
        if not command^.Positional then ordinal := -1;
        rule := parameter^.Rules;
        if (rule <> nil) and (rule^.Position >= 0) then ordinal := rule^.Position;
    end;
    if ordinal >= 0 then position := UInt32Text(uint32(ordinal), @digits[0]);
    typeName := ParameterTypeName(command, parameter);
    value := NewObject(arena);
    success := (value <> nil) and not aliases.Failed and
        AddTextProperty(arena, value, 'Name', @parameter^.Name[1], true) and
        AddTextProperty(arena, value, 'Type', typeName, true) and
        AddTypeName(arena, value, 'ParameterType', typeName) and
        AddTextProperty(arena, value, 'ParameterValue', typeName, false) and
        AddTextProperty(arena, value, 'Description', ParameterDescription(command, parameter, sections), true) and
        AddTextProperty(arena, value, 'Required', BoolText(RequiredParameter(command, parameter^.Name)), true) and
        AddTextProperty(arena, value, 'Position', position, true) and
        AddTextProperty(arena, value, 'DefaultValue', DefaultParameter(parameter), true) and
        AddTextProperty(arena, value, 'PipelineInput', PipelineParameter(command, parameter^.Name), true) and
        AddTextProperty(arena, value, 'Globbing', BoolText(WildcardParameter(command, parameter^.Name)), true) and
        AddTextProperty(arena, value, 'Aliases', aliases.Data, true) and
        AddBooleanProperty(arena, value, 'Supported', parameter^.Supported, true);
    ArenaFree(arena, aliases.Data);
    if success then BuildParameter := value else ReleaseValue(arena, value);
end;

function BuildParameters(var arena : TAshArena; command : PAshCommand; sections : PAshHelpSection) : PAshValue;
var
    parameter : PAshParameter;
    value     : PAshValue;
    values    : PAshValue;
    success   : Boolean;

begin
    BuildParameters := nil;
    values := NewArray(arena);
    if values = nil then exit;
    success := true;
    if command <> nil then begin
        parameter := NextHelpParameter(command, nil);
        while success and (parameter <> nil) do begin
            value := BuildParameter(arena, command, parameter, sections);
            success := (value <> nil) and AppendValue(arena, values, value);
            ReleaseValue(arena, value);
            parameter := NextHelpParameter(command, parameter);
        end;
    end;
    if success then BuildParameters := values else ReleaseValue(arena, values);
end;

procedure ParameterField(var builder : THelpBuilder; labelText, value : PChar);
var
    padding : uint32;

begin
    Append(builder, '        ');
    Append(builder, labelText);
    padding := TextLength(labelText);
    while padding < 30 do begin
        Append(builder, ' ');
        inc(padding);
    end;
    Append(builder, TextOr(value, 'None'));
    Append(builder, #10);
end;

procedure RenderParameter(var builder : THelpBuilder; value : PAshValue; full : Boolean);
begin
    Append(builder, '    -');
    Append(builder, TextProperty(value, 'Name'));
    if not SameName(TextProperty(value, 'Type'), 'SwitchParameter') then begin
        Append(builder, ' <');
        Append(builder, TextProperty(value, 'Type'));
        Append(builder, '>');
    end;
    Append(builder, #10);
    IndentText(builder, TextProperty(value, 'Description'), '        ');
    if not PropertyValue(value, 'Supported')^.Truth then IndentText(builder, 'This parameter is not implemented in Ash.', '        ');
    if full then begin
        ParameterField(builder, 'Required?', TextProperty(value, 'Required'));
        ParameterField(builder, 'Position?', TextProperty(value, 'Position'));
        ParameterField(builder, 'Default value', TextProperty(value, 'DefaultValue'));
        ParameterField(builder, 'Accept pipeline input?', TextProperty(value, 'PipelineInput'));
        ParameterField(builder, 'Accept wildcard characters?', TextProperty(value, 'Globbing'));
        ParameterField(builder, 'Aliases', TextProperty(value, 'Aliases'));
    end;
    Append(builder, #10);
end;

function SyntaxVariantAllows(name, variant : PChar) : Boolean;
begin
    SyntaxVariantAllows := true;
    if variant = nil then exit;
    if SameName(variant, 'Path') then exit(not SameName(name, 'LiteralPath'));
    if SameName(variant, 'LiteralPath') then exit(not SameName(name, 'Path'));
    if SameName(variant, 'FilterScript') then exit(not (SameName(name, 'Property') or SameName(name, 'Value') or
        SameName(name, 'EQ') or SameName(name, 'NE') or SameName(name, 'GT') or SameName(name, 'GE') or SameName(name, 'LT') or SameName(name, 'LE') or SameName(name, 'Like') or SameName(name, 'NotLike') or SameName(name, 'Not') or
        SameName(name, 'Match') or SameName(name, 'IMatch') or SameName(name, 'CMatch') or SameName(name, 'NotMatch') or SameName(name, 'INotMatch') or SameName(name, 'CNotMatch')));
    if SameName(variant, 'Property') then exit(not SameName(name, 'FilterScript'));
    if SameName(variant, 'Process') then exit(not SameName(name, 'MemberName'));
    if SameName(variant, 'MemberName') then exit(not SameName(name, 'Process'));
    if SameName(name, 'Full') or SameName(name, 'Detailed') or SameName(name, 'Examples') or SameName(name, 'Parameter') then exit(SameName(name, variant));
end;

function AppendSyntaxVariant(var arena : TAshArena; command : PAshCommand; parameters, items : PAshValue; variant : PChar) : Boolean;
var
    builder   : THelpBuilder;
    item      : PAshValueItem;
    value     : PAshValue;
    selected  : PAshValue;
    name      : PChar;
    required  : Boolean;
    position  : Boolean;
    common    : Boolean;
    success   : Boolean;
    parameter : PAshParameter;
    rule      : PAshParameterRule;

begin
    InitBuilder(builder, arena);
    selected := NewArray(arena);
    if selected = nil then exit(false);
    Append(builder, command^.Name);
    common := false;
    success := true;
    item := parameters^.First;
    while success and (item <> nil) do begin
        value := item^.Value;
        name := TextProperty(value, 'Name');
        if IsCommonParameter(name) then begin
            common := true;
            if PropertyValue(value, 'Supported')^.Truth then success := AppendValue(arena, selected, value);
        end else if PropertyValue(value, 'Supported')^.Truth then begin
            parameter := nil;
            rule := nil;
            if command^.Advanced then begin
                parameter := command^.Parameters;
                while (parameter <> nil) and not SameName(@parameter^.Name[1], name) do parameter := parameter^.Next;
                if parameter <> nil then rule := ParameterRule(parameter, variant);
            end;
            if (command^.Advanced and (parameter <> nil) and ((parameter^.Rules = nil) or (rule <> nil))) or
                (not command^.Advanced and SyntaxVariantAllows(name, variant)) then begin
                required := SameName(TextProperty(value, 'Required'), 'true');
                position := not SameName(TextProperty(value, 'Position'), 'Named');
                if command^.Advanced then begin
                    required := (rule <> nil) and rule^.Mandatory;
                    position := command^.Positional and (parameter^.Position >= 0);
                    if (rule <> nil) and (rule^.Position >= 0) then position := true;
                end;
                Append(builder, ' ');
                if not required then Append(builder, '[');
                if position then Append(builder, '[');
                Append(builder, '-');
                Append(builder, name);
                if position then Append(builder, ']');
                if not SameName(TextProperty(value, 'Type'), 'SwitchParameter') then begin
                    Append(builder, ' <');
                    Append(builder, TextProperty(value, 'Type'));
                    Append(builder, '>');
                end;
                if not required then Append(builder, ']');
                success := AppendValue(arena, selected, value);
            end;
        end;
        item := item^.Next;
    end;
    if common then Append(builder, ' [<CommonParameters>]');
    value := NewObject(arena);
    success := success and not builder.Failed and (value <> nil) and
        AddTextProperty(arena, value, 'Name', command^.Name, true) and
        AddTextProperty(arena, value, 'Text', builder.Data, true) and
        AddProperty(arena, value, 'Parameter', selected, false) and AppendValue(arena, items, value);
    ReleaseValue(arena, selected);
    ReleaseValue(arena, value);
    ArenaFree(arena, builder.Data);
    AppendSyntaxVariant := success;
end;

function BuildSyntax(var arena : TAshArena; command : PAshCommand; parameters : PAshValue) : PAshValue;
var
    items   : PAshValue;
    success : Boolean;
    setItem : PAshValueItem;

begin
    BuildSyntax := nil;
    items := NewArray(arena);
    if items = nil then exit;
    success := true;
    if command <> nil then begin
        if command^.Advanced then begin
            if command^.ParameterSets = nil then success := AppendSyntaxVariant(arena, command, parameters, items, nil)
            else begin
                setItem := command^.ParameterSets^.First;
                while (setItem <> nil) and success do begin
                    success := AppendSyntaxVariant(arena, command, parameters, items, setItem^.Value^.Text);
                    setItem := setItem^.Next;
                end;
            end;
        end else if (FindParameter(command, '-Path') <> nil) and (FindParameter(command, '-LiteralPath') <> nil) then
            success := AppendSyntaxVariant(arena, command, parameters, items, 'Path') and AppendSyntaxVariant(arena, command, parameters, items, 'LiteralPath')
        else if SameName(command^.Name, 'Get-Help') then
            success := AppendSyntaxVariant(arena, command, parameters, items, 'Basic') and
                AppendSyntaxVariant(arena, command, parameters, items, 'Detailed') and AppendSyntaxVariant(arena, command, parameters, items, 'Full') and
                AppendSyntaxVariant(arena, command, parameters, items, 'Examples') and AppendSyntaxVariant(arena, command, parameters, items, 'Parameter')
        else if SameName(command^.Name, 'Where-Object') then
            success := AppendSyntaxVariant(arena, command, parameters, items, 'FilterScript') and AppendSyntaxVariant(arena, command, parameters, items, 'Property')
        else if SameName(command^.Name, 'ForEach-Object') then
            success := AppendSyntaxVariant(arena, command, parameters, items, 'Process') and AppendSyntaxVariant(arena, command, parameters, items, 'MemberName')
        else success := AppendSyntaxVariant(arena, command, parameters, items, nil);
    end;
    if success then BuildSyntax := items else ReleaseValue(arena, items);
end;

function CollectTextSections(var arena : TAshArena; sections : PAshHelpSection; kind : TAshHelpKind) : PAshValue;
var
    values : PAshValue;

begin
    CollectTextSections := nil;
    values := NewArray(arena);
    if values = nil then exit;
    while sections <> nil do begin
        if (sections^.Kind = kind) and not AppendTextValue(arena, values, sections^.Text) then begin
            ReleaseValue(arena, values);
            exit;
        end;
        sections := sections^.Next;
    end;
    CollectTextSections := values;
end;

function BuildSectionRecords(var arena : TAshArena; texts : PAshValue; kind : TAshHelpKind) : PAshValue;
var
    values  : PAshValue;
    value   : PAshValue;
    item    : PAshValueItem;
    text    : PChar;
    finish  : PChar;
    code    : PChar;
    title   : array[0..18] of char;
    digits  : array[0..10] of char;
    number  : PChar;
    index   : uint32;
    count   : uint32;
    success : Boolean;

begin
    BuildSectionRecords := nil;
    values := NewArray(arena);
    if values = nil then exit;
    item := texts^.First;
    count := 0;
    success := true;
    while success and (item <> nil) do begin
        inc(count);
        text := item^.Value^.Text;
        value := NewObject(arena);
        success := value <> nil;
        if success then case kind of
            hkExample: begin
                title[0] := 'E';
                title[1] := 'X';
                title[2] := 'A';
                title[3] := 'M';
                title[4] := 'P';
                title[5] := 'L';
                title[6] := 'E';
                title[7] := ' ';
                number := UInt32Text(count, @digits[0]);
                index := 0;
                repeat
                    title[8 + index] := number[index];
                    inc(index);
                until number[index - 1] = #0;
                finish := text;
                while not (finish^ in [#0, #10, #13]) do inc(finish);
                code := CopySpan(arena, text, PtrUInt(finish) - PtrUInt(text));
                while finish^ in [#10, #13] do inc(finish);
                success := (code <> nil) and AddTextProperty(arena, value, 'Title', @title[0], true) and
                    AddTextProperty(arena, value, 'Code', code, true) and AddTextProperty(arena, value, 'Remarks', finish, true) and
                    AddTextProperty(arena, value, 'Text', text, false);
                ArenaFree(arena, code);
            end;
            hkLink: begin
                success := AddTextProperty(arena, value, 'LinkText', text, true);
                if StartsWithName(text, 'https://', 8) or StartsWithName(text, 'http://', 7) then
                    success := success and AddTextProperty(arena, value, 'Uri', text, true)
                else success := success and AddTextProperty(arena, value, 'Uri', '', true);
            end;
            hkInputs, hkOutputs: success := AddTypeName(arena, value, 'Type', text) and AddTextProperty(arena, value, 'Description', text, true);
            hkNotes: success := AddTextProperty(arena, value, 'Text', text, true);
        end;
        if success then success := AppendValue(arena, values, value);
        ReleaseValue(arena, value);
        item := item^.Next;
    end;
    if success then BuildSectionRecords := values else ReleaseValue(arena, values);
end;

function AddSectionFields(var arena : TAshArena; topic : PAshValue; sections : PAshHelpSection; kind : TAshHelpKind; plainName, wrapperName, innerName : PChar) : Boolean;
var
    texts   : PAshValue;
    records : PAshValue;
    success : Boolean;

begin
    texts := CollectTextSections(arena, sections, kind);
    if texts = nil then exit(false);
    records := BuildSectionRecords(arena, texts, kind);
    success := (records <> nil) and AddProperty(arena, topic, plainName, texts, true) and AddWrapper(arena, topic, wrapperName, innerName, records);
    ReleaseValue(arena, texts);
    ReleaseValue(arena, records);
    AddSectionFields := success;
end;

function AliasValues(var session : TAshSession; command : PAshCommand) : PAshValue;
var
    moduleItem : PAshModule;
    item       : PAshCommand;
    values     : PAshValue;
    success    : Boolean;

begin
    AliasValues := nil;
    values := NewArray(session.Arena^);
    if values = nil then exit;
    success := true;
    if command <> nil then begin
        moduleItem := session.Modules.First;
        while success and (moduleItem <> nil) do begin
            item := moduleItem^.Commands;
            while success and (item <> nil) do begin
                if (item^.AliasTarget <> nil) and (EffectiveCommand(ResolveAliasTarget(session, item)) = EffectiveCommand(command)) and (FindCommand(session.Modules, PublishedCommandName(item)) = item) then
                    success := AppendTextValue(session.Arena^, values, PublishedCommandName(item));
                item := item^.Next;
            end;
            moduleItem := moduleItem^.Next;
        end;
    end;
    if success then AliasValues := values else ReleaseValue(session.Arena^, values);
end;

function ModuleCommands(var arena : TAshArena; owner : PAshModule) : PAshValue;
var
    values : PAshValue;
    item   : PAshCommand;

begin
    values := NewArray(arena);
    if values = nil then exit(nil);
    if owner <> nil then begin
        item := owner^.Commands;
        while item <> nil do begin
            if item^.Exported and not AppendTextValue(arena, values, PublishedCommandName(item)) then begin
                ReleaseValue(arena, values);
                exit(nil);
            end;
            item := item^.Next;
        end;
    end;
    ModuleCommands := values;
end;

procedure RenderTextArray(var builder : THelpBuilder; values : PAshValue);
var
    item : PAshValueItem;

begin
    if (values = nil) or (values^.Count = 0) then begin
        IndentText(builder, nil, '    ');
        exit;
    end;
    item := values^.First;
    while item <> nil do begin
        IndentText(builder, item^.Value^.Text, '    ');
        item := item^.Next;
    end;
end;

function RenderTopic(var arena : TAshArena; topic : PAshValue; view : TAshHelpView) : Boolean;
var
    builder : THelpBuilder;
    values  : PAshValue;
    item    : PAshValueItem;
    common  : Boolean;

begin
    InitBuilder(builder, arena);
    Heading(builder, 'NAME');
    IndentText(builder, TextProperty(topic, 'Name'), '    ');
    Heading(builder, 'SYNOPSIS');
    IndentText(builder, TextProperty(topic, 'Synopsis'), '    ');
    if view <> hvExamples then begin
        Heading(builder, 'SYNTAX');
        values := PropertyValue(PropertyValue(topic, 'Syntax'), 'SyntaxItem');
        if (values <> nil) and (values^.Count > 0) then begin
            item := values^.First;
            while item <> nil do begin
                IndentText(builder, TextProperty(item^.Value, 'Text'), '    ');
                item := item^.Next;
            end;
        end else IndentText(builder, 'None.', '    ');
        Heading(builder, 'DESCRIPTION');
        IndentText(builder, TextProperty(topic, 'Description'), '    ');
        if SameName(TextProperty(topic, 'Category'), 'Module') then begin
            Heading(builder, 'COMMANDS');
            RenderTextArray(builder, PropertyValue(topic, 'Commands'));
        end;
        if view in [hvDetailed, hvFull] then begin
            Heading(builder, 'PARAMETERS');
            values := PropertyValue(PropertyValue(topic, 'Parameters'), 'Parameter');
            item := values^.First;
            common := false;
            if item = nil then IndentText(builder, nil, '    ');
            while item <> nil do begin
                if IsCommonParameter(TextProperty(item^.Value, 'Name')) then common := true
                else RenderParameter(builder, item^.Value, view = hvFull);
                item := item^.Next;
            end;
            if common then begin
                Append(builder, '    <CommonParameters>'#10);
                IndentText(builder, 'OutVariable is supported. See Get-Help about_CommonParameters for the remaining common parameters.', '        ');
            end;
        end;
        if view = hvFull then begin
            Heading(builder, 'INPUTS');
            RenderTextArray(builder, PropertyValue(topic, 'Inputs'));
            Heading(builder, 'OUTPUTS');
            RenderTextArray(builder, PropertyValue(topic, 'Outputs'));
            Heading(builder, 'NOTES');
            RenderTextArray(builder, PropertyValue(topic, 'Notes'));
            Heading(builder, 'ALIASES');
            RenderTextArray(builder, PropertyValue(topic, 'Aliases'));
            Heading(builder, 'MODULE');
            IndentText(builder, TextProperty(topic, 'ModuleName'), '    ');
            Heading(builder, 'COMPONENT');
            IndentText(builder, TextProperty(topic, 'Component'), '    ');
            Heading(builder, 'ROLE');
            IndentText(builder, TextProperty(topic, 'Role'), '    ');
            Heading(builder, 'FUNCTIONALITY');
            IndentText(builder, TextProperty(topic, 'Functionality'), '    ');
        end;
    end;
    if view <> hvBasic then begin
        Heading(builder, 'EXAMPLES');
        values := PropertyValue(PropertyValue(topic, 'Examples'), 'Example');
        item := values^.First;
        if item = nil then IndentText(builder, nil, '    ');
        while item <> nil do begin
            Append(builder, '    -------------------- ');
            Append(builder, TextProperty(item^.Value, 'Title'));
            Append(builder, ' --------------------'#10#10);
            IndentText(builder, TextProperty(item^.Value, 'Text'), '    ');
            Append(builder, #10);
            item := item^.Next;
        end;
    end;
    if view <> hvExamples then begin
        Heading(builder, 'RELATED LINKS');
        RenderTextArray(builder, PropertyValue(topic, 'Links'));
    end;
    if view = hvBasic then begin
        Heading(builder, 'REMARKS');
        IndentText(builder, TextProperty(topic, 'Remarks'), '    ');
    end;
    RenderTopic := not builder.Failed;
    if RenderTopic then topic^.DisplayText := builder.Data else ArenaFree(arena, builder.Data);
end;

function DefaultFunctionality(name, moduleName : PChar) : PChar;
begin
    DefaultFunctionality := 'Shell';
    if not SameName(moduleName, 'Ash.Core') then exit;
    if SameName(name, 'Get-Content') or SameName(name, 'Set-Content') or SameName(name, 'Add-Content') or SameName(name, 'Clear-Content') or
       SameName(name, 'Get-ChildItem') or SameName(name, 'Get-Location') or SameName(name, 'Set-Location') then exit('FileSystem');
    if SameName(name, 'Start-Job') or SameName(name, 'Get-Job') or SameName(name, 'Receive-Job') or SameName(name, 'Wait-Job') or
       SameName(name, 'Stop-Job') or SameName(name, 'Remove-Job') then exit('Jobs');
    if SameName(name, 'Where-Object') or SameName(name, 'ForEach-Object') or SameName(name, 'Select-Object') or SameName(name, 'Sort-Object') or
       SameName(name, 'Measure-Object') or SameName(name, 'Format-Table') or SameName(name, 'Format-List') then exit('Objects');
    if SameName(name, 'Get-Command') or SameName(name, 'Get-Help') then exit('Discovery');
end;

function AddTopicDetails(var arena : TAshArena; details : PAshValue; name, synopsis, moduleName : PChar) : Boolean;
var
    boundary : uint32;
    verb     : PChar;
    noun     : PChar;

begin
    boundary := 0;
    while not (name[boundary] in ['-', #0]) do inc(boundary);
    verb := nil;
    noun := '';
    if name[boundary] = '-' then begin
        verb := CopySpan(arena, name, boundary);
        if verb = nil then exit(false);
        noun := @name[boundary + 1];
    end;
    AddTopicDetails := AddTextProperty(arena, details, 'Name', name, true) and
        AddTextProperty(arena, details, 'Description', synopsis, true) and
        AddTextProperty(arena, details, 'ModuleName', moduleName, true) and
        AddTextProperty(arena, details, 'Verb', verb, true) and
        AddTextProperty(arena, details, 'Noun', noun, true);
    ArenaFree(arena, verb);
end;

function BuildTopic(var session : TAshSession; owner : PAshModule; command : PAshCommand; name, category : PChar; sections : PAshHelpSection; view : TAshHelpView; moduleName : PChar) : PAshValue;
var
    value      : PAshValue;
    parameters : PAshValue;
    syntax     : PAshValue;
    aliases    : PAshValue;
    commands   : PAshValue;
    details    : PAshValue;
    examples   : PAshValue;
    records    : PAshValue;
    success    : Boolean;
    synopsis   : PChar;
    component  : PChar;

begin
    BuildTopic := nil;
    value := NewObject(session.Arena^);
    if value = nil then exit;
    synopsis := TextOr(HelpText(sections, hkSynopsis, nil), 'No authored synopsis is available.');
    component := TextOr(HelpText(sections, hkComponent, nil), TextOr(moduleName, 'Ash'));
    success := AddTextProperty(session.Arena^, value, 'Name', name, true) and
        AddTextProperty(session.Arena^, value, 'Category', category, true) and
        AddTextProperty(session.Arena^, value, 'ModuleName', moduleName, true) and
        AddTextProperty(session.Arena^, value, 'Synopsis', synopsis, true) and
        AddTextProperty(session.Arena^, value, 'Description', TextOr(HelpText(sections, hkDescription, nil), synopsis), true) and
        AddTextProperty(session.Arena^, value, 'Component', component, true) and
        AddTextProperty(session.Arena^, value, 'Role', TextOr(HelpText(sections, hkRole, nil), 'User'), true) and
        AddTextProperty(session.Arena^, value, 'Functionality', TextOr(HelpText(sections, hkFunctionality, nil), DefaultFunctionality(name, moduleName)), true) and
        AddTextProperty(session.Arena^, value, 'Remarks', 'Use Get-Help <name> -Full for parameter details and examples.', true) and
        AddTextProperty(session.Arena^, value, 'ForwardHelpTargetName', HelpText(sections, hkForwardTarget, nil), false) and
        AddTextProperty(session.Arena^, value, 'ForwardHelpCategory', HelpText(sections, hkForwardCategory, nil), false) and
        AddTextProperty(session.Arena^, value, 'ExternalHelp', HelpText(sections, hkExternalHelp, nil), false) and
        AddTextProperty(session.Arena^, value, 'RemoteHelpRunspace', HelpText(sections, hkRemoteRunspace, nil), false);
    parameters := nil;
    syntax := nil;
    aliases := nil;
    commands := nil;
    details := nil;
    examples := nil;
    records := nil;
    if success then begin
        parameters := BuildParameters(session.Arena^, command, sections);
        if parameters <> nil then syntax := BuildSyntax(session.Arena^, command, parameters);
        aliases := AliasValues(session, command);
        if command = nil then commands := ModuleCommands(session.Arena^, owner)
        else commands := NewArray(session.Arena^);
        details := NewObject(session.Arena^);
        examples := CollectTextSections(session.Arena^, sections, hkExample);
        if examples <> nil then records := BuildSectionRecords(session.Arena^, examples, hkExample);
        success := (parameters <> nil) and (syntax <> nil) and (aliases <> nil) and (commands <> nil) and (details <> nil) and (records <> nil) and
            AddWrapper(session.Arena^, value, 'Parameters', 'Parameter', parameters) and
            AddWrapper(session.Arena^, value, 'Syntax', 'SyntaxItem', syntax) and
            AddWrapper(session.Arena^, value, 'Examples', 'Example', records) and
            AddProperty(session.Arena^, value, 'Aliases', aliases, true) and
            AddProperty(session.Arena^, value, 'Commands', commands, true) and
            AddTopicDetails(session.Arena^, details, name, synopsis, moduleName) and
            AddProperty(session.Arena^, value, 'Details', details, true) and
            AddSectionFields(session.Arena^, value, sections, hkInputs, 'Inputs', 'InputTypes', 'InputType') and
            AddSectionFields(session.Arena^, value, sections, hkOutputs, 'Outputs', 'ReturnValues', 'ReturnValue') and
            AddSectionFields(session.Arena^, value, sections, hkNotes, 'Notes', 'AlertSet', 'Alert') and
            AddSectionFields(session.Arena^, value, sections, hkLink, 'Links', 'RelatedLinks', 'NavigationLink');
    end;
    ReleaseValue(session.Arena^, parameters);
    ReleaseValue(session.Arena^, syntax);
    ReleaseValue(session.Arena^, aliases);
    ReleaseValue(session.Arena^, commands);
    ReleaseValue(session.Arena^, details);
    ReleaseValue(session.Arena^, examples);
    ReleaseValue(session.Arena^, records);
    if success then success := RenderTopic(session.Arena^, value, view);
    if success then BuildTopic := value else ReleaseValue(session.Arena^, value);
end;

function CommandCategory(command : PAshCommand) : PChar;
begin
    if command^.AliasTarget <> nil then exit('Alias');
    if command^.Handler <> nil then exit('Cmdlet');
    CommandCategory := 'Function';
end;

function MatchQuery(argument : PAshArgument; text : PChar) : Boolean;
var
    item    : PAshValueItem;
    binding : PAshParameter;

begin
    if argument = nil then exit(true);
    binding := argument^.Binding;
    while (argument <> nil) and (argument^.Binding = binding) do begin
        if (argument^.Resolved <> nil) and (argument^.Resolved^.Kind = avArray) then begin
            item := argument^.Resolved^.First;
            while item <> nil do begin
                if (item^.Value <> nil) and (item^.Value^.Kind = avText) and
                   (SameName(item^.Value^.Text, 'All') or MatchWildcard(text, item^.Value^.Text)) then exit(true);
                item := item^.Next;
            end;
        end else if SameName(argument^.Value, 'All') or MatchWildcard(text, argument^.Value) then exit(true);
        argument := argument^.Next;
    end;
    MatchQuery := false;
end;

function MatchesHelp(var query : THelpQuery; name, category, moduleName : PChar; sections : PAshHelpSection) : Boolean;
begin
    MatchesHelp := MatchQuery(query.Category, category) and
        MatchQuery(query.Component, TextOr(HelpText(sections, hkComponent, nil), TextOr(moduleName, 'Ash'))) and
        MatchQuery(query.Role, TextOr(HelpText(sections, hkRole, nil), 'User')) and
        MatchQuery(query.Functionality, TextOr(HelpText(sections, hkFunctionality, nil), DefaultFunctionality(name, moduleName)));
end;

function EmitHelpSummary(var session : TAshSession; name, category, moduleName : PChar; sections : PAshHelpSection) : Boolean;
var
    value : PAshValue;

begin
    value := NewObject(session.Arena^);
    EmitHelpSummary := (value <> nil) and AddTextProperty(session.Arena^, value, 'Name', name, true) and
        AddTextProperty(session.Arena^, value, 'Category', category, true) and
        AddTextProperty(session.Arena^, value, 'ModuleName', moduleName, true) and
        AddTextProperty(session.Arena^, value, 'Synopsis', TextOr(HelpText(sections, hkSynopsis, nil), 'No authored synopsis is available.'), true) and EmitSingleValue(session, value);
    ReleaseValue(session.Arena^, value);
end;

function ParameterMatches(command : PAshCommand; parameterName, pattern : PChar) : Boolean;
var
    parameter : PAshParameter;
    canonical : PChar;
    aliasItem : PAshValueItem;

begin
    if pattern^ = '-' then inc(pattern);
    if MatchWildcard(parameterName, pattern) then exit(true);
    parameter := command^.Parameters;
    while parameter <> nil do begin
        canonical := CanonicalParameter(command, parameter^.Name);
        if SameName(@canonical[1], parameterName) and MatchWildcard(@parameter^.Name[1], pattern) then exit(true);
        if (parameter^.CommonAlias <> nil) and SameName(@canonical[1], parameterName) and MatchWildcard(@parameter^.CommonAlias[1], pattern) then exit(true);
        if SameName(@canonical[1], parameterName) and (parameter^.Aliases <> nil) then begin
            aliasItem := parameter^.Aliases^.First;
            while aliasItem <> nil do begin
                if MatchWildcard(@aliasItem^.Value^.Text[1], pattern) then exit(true);
                aliasItem := aliasItem^.Next;
            end;
        end;
        parameter := parameter^.Next;
    end;
    ParameterMatches := false;
end;

function EmitParameterHelp(var session : TAshSession; command : PAshCommand; sections : PAshHelpSection; pattern : PChar; var matched : Boolean) : Boolean;
var
    values  : PAshValue;
    item    : PAshValueItem;
    builder : THelpBuilder;
    found   : Boolean;
    success : Boolean;

begin
    EmitParameterHelp := false;
    if command = nil then exit(true);
    values := BuildParameters(session.Arena^, command, sections);
    if values = nil then exit;
    found := false;
    success := true;
    item := values^.First;
    while success and (item <> nil) do begin
        if ParameterMatches(command, TextProperty(item^.Value, 'Name'), pattern) then begin
            found := true;
            InitBuilder(builder, session.Arena^);
            RenderParameter(builder, item^.Value, true);
            if builder.Failed then begin
                ArenaFree(session.Arena^, builder.Data);
                success := false;
            end else begin
                item^.Value^.DisplayText := builder.Data;
                success := EmitSingleValue(session, item^.Value);
            end;
        end;
        item := item^.Next;
    end;
    ReleaseValue(session.Arena^, values);
    if found then matched := true;
    EmitParameterHelp := success;
end;

function EmitTopic(var session : TAshSession; owner : PAshModule; command : PAshCommand; name, category, moduleName, source : PChar; var query : THelpQuery; summary : Boolean; var matched : Boolean) : Boolean;
var
    sections : PAshHelpSection;
    topic    : PAshValue;

begin
    EmitTopic := false;
    if not ParseHelp(session.Arena^, source, sections) then exit;
    if not MatchesHelp(query, name, category, moduleName, sections) then begin
        FreeHelp(session.Arena^, sections);
        exit(true);
    end;
    if query.View = hvParameter then EmitTopic := EmitParameterHelp(session, command, sections, query.ParameterName, matched)
    else if summary then begin
        matched := true;
        EmitTopic := EmitHelpSummary(session, name, category, moduleName, sections);
    end
    else begin
        matched := true;
        topic := BuildTopic(session, owner, command, name, category, sections, query.View, moduleName);
        EmitTopic := (topic <> nil) and EmitSingleValue(session, topic);
        ReleaseValue(session.Arena^, topic);
    end;
    FreeHelp(session.Arena^, sections);
end;

function ResolveHelpCommand(var session : TAshSession; command : PAshCommand) : PAshCommand;
var
    sections : PAshHelpSection;
    target   : PChar;
    category : PChar;
    hops     : uint32;

begin
    ResolveHelpCommand := nil;
    hops := 0;
    while (command <> nil) and (hops < 32) do begin
        if command^.AliasTarget <> nil then command := ResolveAliasTarget(session, command)
        else begin
            if not ParseHelp(session.Arena^, command^.HelpText, sections) then exit;
            target := HelpText(sections, hkForwardTarget, nil);
            if target = nil then begin
                FreeHelp(session.Arena^, sections);
                exit(command);
            end;
            category := HelpText(sections, hkForwardCategory, nil);
            command := FindCommand(session.Modules, target);
            if (command <> nil) and (category <> nil) and not SameName(category, 'All') and not SameName(category, CommandCategory(command)) then command := nil;
            FreeHelp(session.Arena^, sections);
        end;
        inc(hops);
    end;
end;

function EmitCommandTopic(var session : TAshSession; command : PAshCommand; var query : THelpQuery; summary : Boolean; var matched : Boolean) : Boolean;
var
    source : PChar;
    target : PAshCommand;

begin
    if (command^.AliasTarget <> nil) and (summary or ((query.Category <> nil) and MatchQuery(query.Category, 'Alias'))) then begin
        target := ResolveHelpCommand(session, command);
        source := command^.HelpText;
        if target <> nil then source := target^.HelpText;
        exit(EmitTopic(session, command^.Owner, command, PublishedCommandName(command), 'Alias', command^.Owner^.Name, source, query, true, matched));
    end;
    if not summary then begin
        command := ResolveHelpCommand(session, command);
        if command = nil then begin
            WriteError(session, 'Get-Help: the help target could not be resolved.');
            exit(false);
        end;
    end;
    EmitCommandTopic := EmitTopic(session, command^.Owner, command, PublishedCommandName(command), CommandCategory(command), command^.Owner^.Name, command^.HelpText, query, summary, matched);
end;

function EmitScriptTopic(var session : TAshSession; path : PChar; var query : THelpQuery; var matched : Boolean) : Boolean;
var
    owner   : PAshModule;
    success : Boolean;

begin
    EmitScriptTopic := false;
    if session.Host.LoadText = nil then exit;
    owner := CreateModule(session.Arena^, path);
    if owner = nil then exit;
    success := session.Host.LoadText(session.Host.Context, path, session.Arena^, owner^.Source);
    if success then success := ParseScriptCommand(session.Arena^, owner, path);
    if success then success := EmitTopic(session, owner, owner^.Commands, path, 'ExternalScript', '', owner^.Commands^.HelpText, query, false, matched);
    FreeModule(session.Arena^, owner);
    EmitScriptTopic := success;
end;

function HasPattern(name : PChar) : Boolean;
begin
    HasPattern := false;
    while name^ <> #0 do begin
        if name^ in ['*', '?'] then exit(true);
        inc(name);
    end;
end;

function CmdGetHelp(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session : PAshSession;
    query   : THelpQuery;
    item    : PAshArgument;
    moduleItem : PAshModule;
    command : PAshCommand;
    matched : Boolean;
    summary : Boolean;
    modes   : uint32;
    success : Boolean;

begin
    CmdGetHelp := false;
    session := PAshSession(context);
    query.View := hvBasic;
    query.ParameterName := nil;
    modes := 0;
    if BoundArgument(arguments, '-Full') <> nil then begin
        query.View := hvFull;
        inc(modes);
    end;
    if BoundArgument(arguments, '-Detailed') <> nil then begin
        query.View := hvDetailed;
        inc(modes);
    end;
    if BoundArgument(arguments, '-Examples') <> nil then begin
        query.View := hvExamples;
        inc(modes);
    end;
    item := BoundArgument(arguments, '-Parameter');
    if item <> nil then begin
        query.View := hvParameter;
        query.ParameterName := item^.Value;
        inc(modes);
    end;
    if modes > 1 then begin
        WriteError(session^, 'Get-Help: specify only one help display mode.');
        exit;
    end;
    query.Category := BoundArgument(arguments, '-Category');
    query.Component := BoundArgument(arguments, '-Component');
    query.Functionality := BoundArgument(arguments, '-Functionality');
    query.Role := BoundArgument(arguments, '-Role');
    item := BoundArgument(arguments, '-Name');
    if item <> nil then query.Name := item^.Value
    else if (query.Category <> nil) or (query.Component <> nil) or (query.Functionality <> nil) or (query.Role <> nil) then query.Name := '*'
    else query.Name := 'Get-Help';
    matched := false;
    summary := HasPattern(query.Name) and (query.View = hvBasic);
    success := true;
    if not HasPattern(query.Name) then begin
        command := FindCommand(session^.Modules, query.Name);
        moduleItem := FindModule(session^.Modules, query.Name);
        if command <> nil then success := EmitCommandTopic(session^, command, query, false, matched)
        else if moduleItem <> nil then success := EmitTopic(session^, moduleItem, nil, moduleItem^.Name, 'Module', moduleItem^.Name, moduleItem^.HelpText, query, false, matched)
        else if SameName(query.Name, 'about_CommonParameters') then success := EmitTopic(session^, nil, nil, 'about_CommonParameters', 'HelpFile', 'Ash.Core', CommonHelpTopic, query, false, matched)
        else begin
            if IsAshScriptPath(query.Name) then success := EmitScriptTopic(session^, query.Name, query, matched);
        end;
    end else begin
        moduleItem := session^.Modules.First;
        while success and (moduleItem <> nil) do begin
            if MatchWildcard(moduleItem^.Name, query.Name) and (moduleItem^.ScopeOwner = nil) and (moduleItem^.NestedOwner = nil) then
                success := EmitTopic(session^, moduleItem, nil, moduleItem^.Name, 'Module', moduleItem^.Name, moduleItem^.HelpText, query, summary, matched);
            command := moduleItem^.Commands;
            while success and (command <> nil) do begin
                if MatchWildcard(PublishedCommandName(command), query.Name) and (FindCommand(session^.Modules, PublishedCommandName(command)) = command) then
                    success := EmitCommandTopic(session^, command, query, summary, matched);
                command := command^.Next;
            end;
            moduleItem := moduleItem^.Next;
        end;
        if success and MatchWildcard('about_CommonParameters', query.Name) then
            success := EmitTopic(session^, nil, nil, 'about_CommonParameters', 'HelpFile', 'Ash.Core', CommonHelpTopic, query, summary, matched);
    end;
    if not matched then begin
        if query.View = hvParameter then WriteError(session^, 'Get-Help: no matching parameter.')
        else WriteError(session^, 'Get-Help: no matching help topic.');
    end;
    CmdGetHelp := success and matched;
end;

function ShowCommandHelp(var session : TAshSession; command : PAshCommand) : Boolean;
var
    query   : THelpQuery;
    matched : Boolean;

begin
    query.Name := command^.Name;
    query.View := hvBasic;
    query.ParameterName := nil;
    query.Category := nil;
    query.Component := nil;
    query.Functionality := nil;
    query.Role := nil;
    matched := false;
    ShowCommandHelp := EmitCommandTopic(session, command, query, false, matched) and matched;
end;

function RegisterHelpCommand(var arena : TAshArena; ownerModule : PAshModule) : Boolean;
begin
    RegisterHelpCommand :=
        AddNativeCommand(arena, ownerModule, 'Get-Help', @CmdGetHelp, false) and
        AddParameter(arena, ownerModule, 'Get-Help', '-Name', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'Get-Help', '-Full', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Get-Help', '-Detailed', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Get-Help', '-Examples', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Get-Help', '-Parameter', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Get-Help', '-Category', apkList, -1, true) and
        AddParameter(arena, ownerModule, 'Get-Help', '-Component', apkList, -1, true) and
        AddParameter(arena, ownerModule, 'Get-Help', '-Functionality', apkList, -1, true) and
        AddParameter(arena, ownerModule, 'Get-Help', '-Role', apkList, -1, true) and
        AddParameter(arena, ownerModule, 'Get-Help', '-Path', apkValue, -1, false) and
        AddParameter(arena, ownerModule, 'Get-Help', '-Online', apkSwitch, -1, false) and
        AddParameter(arena, ownerModule, 'Get-Help', '-ShowWindow', apkSwitch, -1, false) and
        SetAlias(arena, ownerModule, 'help', 'Get-Help') and
        SetAlias(arena, ownerModule, 'man', 'Get-Help');
end;

end.
