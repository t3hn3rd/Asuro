unit ash.completion;

interface

uses
    ash.memory,
    ash.runtime,
    ash.lexer,
    ash.modules,
    ash.values;

type
    TAshCompletionKind = (
        ackNone,
        ackCommand,
        ackPath,
        ackMetadata
    );
    TAshCompletionContext = record
        Kind       : TAshCompletionKind;
        Token      : TAshToken;
        Offset     : uint32;
        EndOffset  : uint32;
        Command    : PAshCommand;
        Candidates : PAshValue;
    end;

function AnalyzeCompletion(var session : TAshSession; line : PChar; length, caret : uint32; var context : TAshCompletionContext) : Boolean;
function CompleteMetadata(candidates : PAshValue; previous : PChar; maxLength : uint32; reverse : Boolean) : PChar;

implementation

uses
    ash.host,
    ash.parser,
    ash.strings,
    ash.types;

const
    BUILTIN_TYPES : PChar = 'bool'#0'boolean'#0'byte'#0'byte[]'#0'decimal'#0'double'#0'float'#0'hashtable'#0'int'#0'int16'#0'int32'#0'int64'#0'long'#0'object'#0'PSCustomObject'#0'ref'#0'sbyte'#0'short'#0'single'#0'string'#0'uint'#0'uint16'#0'uint32'#0'uint64'#0'ulong'#0'ushort'#0#0;
    SYSTEM_TYPES : PChar = 'System.Boolean'#0'System.Byte'#0'System.Byte[]'#0'System.Collections.Hashtable'#0'System.Decimal'#0'System.Double'#0'System.Int16'#0'System.Int32'#0'System.Int64'#0'System.Object'#0'System.SByte'#0'System.Single'#0'System.String'#0'System.UInt16'#0'System.UInt32'#0'System.UInt64'#0#0;
    STATIC_TYPES : PChar = 'BitConverter'#0'Convert'#0'Encoding'#0'Text.Encoding'#0'System.BitConverter'#0'System.Convert'#0'System.Text.Encoding'#0'System.Management.Automation.PSCustomObject'#0'System.Management.Automation.PSReference'#0#0;
    IO_TYPES : PChar = 'System.IO.File'#0'System.IO.Stream'#0'System.IO.FileStream'#0'System.IO.MemoryStream'#0'System.IO.StreamReader'#0'System.IO.StreamWriter'#0'System.IO.BinaryReader'#0'System.IO.BinaryWriter'#0'System.IO.FileMode'#0'System.IO.FileAccess'#0'System.IO.SeekOrigin'#0#0;
    SHORT_IO_TYPES : PChar = 'IO.File'#0'IO.Stream'#0'IO.FileStream'#0'IO.MemoryStream'#0'IO.StreamReader'#0'IO.StreamWriter'#0'IO.BinaryReader'#0'IO.BinaryWriter'#0'IO.FileMode'#0'IO.FileAccess'#0'IO.SeekOrigin'#0#0;
    AUTOMATIC_VARIABLES : PChar = 'true'#0'false'#0'null'#0'LASTEXITCODE'#0'?'#0'_'#0'PSItem'#0'Error'#0'args'#0'PSBoundParameters'#0'PSCmdlet'#0#0;
    ENCODING_STATICS : PChar = 'UTF8'#0'ASCII'#0'Unicode'#0'BigEndianUnicode'#0'UTF32'#0'BigEndianUTF32'#0'Default'#0#0;

type
    TCandidateBuilder = record
        Arena        : PAshArena;
        Prefix       : PChar;
        PrefixLength : uint32;
        Candidates   : PAshValue;
        Quote        : char;
        QuoteValues  : Boolean;
    end;
    TFrameKind = (
        cfCommand,
        cfExpression,
        cfHashtable,
        cfType,
        cfIndex
    );
    TCompletionFrame = record
        Kind           : TFrameKind;
        ExpectsCommand : Boolean;
        HasCommand     : Boolean;
        Command        : PAshCommand;
        Pending        : PAshParameter;
        LastParameter  : PAshParameter;
        TypeStart      : uint32;
        ExpectedEnum   : PAshTypeDefinition;
        SourceCommand  : PAshCommand;
        SourceValue    : PAshValue;
        Used           : array[0..3] of uint32;
    end;

    TCompletionFrames = array[0..31] of TCompletionFrame;
    PCompletionFrames = ^TCompletionFrames;

function IdentifierChar(value : char) : Boolean;
begin
    IdentifierChar := value in ['a'..'z', 'A'..'Z', '0'..'9', '_'];
end;

function VariableChar(value : char) : Boolean;
begin
    VariableChar := IdentifierChar(value) or (value in [':', '?']);
end;

procedure InitBuilder(var builder : TCandidateBuilder; var arena : TAshArena; prefix : PChar; length : uint32);
begin
    builder.Arena := @arena;
    builder.Prefix := prefix;
    builder.PrefixLength := length;
    builder.Candidates := nil;
    builder.Quote := #0;
    builder.QuoteValues := false;
end;

procedure AddCandidate(var builder : TCandidateBuilder; name, leading, trailing : PChar);
var
    size  : uint32;
    index : uint32;
    used  : uint32;
    quote : char;
    text  : PChar;
    item  : PAshValueItem;
    value : PAshValue;

begin
    if (name = nil) or not StartsWithName(name, builder.Prefix, builder.PrefixLength) then exit;
    size := TextLength(name);
    if size > 4096 then exit;
    quote := builder.Quote;
    if builder.QuoteValues and (quote = #0) then begin
        if (size = 0) or (name^ = '-') then quote := '''';
        index := 0;
        while (index < size) and (quote = #0) do begin
            if name[index] in [' ', #9, #10, #13, '''', '"', #96, '$', ';', '|', '&', '(', ')', '{', '}', '[', ']', ',', '=', '<', '>', '#'] then quote := '''';
            inc(index);
        end;
    end;
    text := PChar(ArenaAlloc(builder.Arena^, size * 2 + TextLength(leading) + TextLength(trailing) + 3));
    if text = nil then exit;
    used := 0;
    if leading <> nil then while leading^ <> #0 do begin
        text[used] := leading^;
        inc(used);
        inc(leading);
    end;
    if quote <> #0 then begin
        text[used] := quote;
        inc(used);
    end;
    index := 0;
    while index < size do begin
        if ((quote = '''') and (name[index] = '''')) or ((quote = '"') and (name[index] in ['"', #96, '$'])) then begin
            if quote = '''' then text[used] := '''' else text[used] := #96;
            inc(used);
        end;
        text[used] := name[index];
        inc(used);
        inc(index);
    end;
    if quote <> #0 then begin
        text[used] := quote;
        inc(used);
    end;
    if trailing <> nil then while trailing^ <> #0 do begin
        text[used] := trailing^;
        inc(used);
        inc(trailing);
    end;
    text[used] := #0;
    if builder.Candidates = nil then builder.Candidates := NewArray(builder.Arena^);
    if builder.Candidates <> nil then begin
        item := builder.Candidates^.First;
        while (item <> nil) and not SameName(item^.Value^.Text, text) do item := item^.Next;
        if item = nil then begin
            value := NewText(builder.Arena^, text);
            if value <> nil then AppendValue(builder.Arena^, builder.Candidates, value);
            ReleaseValue(builder.Arena^, value);
        end;
    end;
    ArenaFree(builder.Arena^, text);
end;

procedure AddChoices(var builder : TCandidateBuilder; choices, leading, trailing : PChar);
begin
    if choices = nil then exit;
    while choices^ <> #0 do begin
        AddCandidate(builder, choices, leading, trailing);
        inc(choices, TextLength(choices) + 1);
    end;
end;

function CompleteMetadata(candidates : PAshValue; previous : PChar; maxLength : uint32; reverse : Boolean) : PChar;
var
    item      : PAshValueItem;
    name      : PChar;
    first     : PChar;
    following : PChar;
    order     : sint32;

begin
    first := nil;
    following := nil;
    if candidates = nil then exit(nil);
    item := candidates^.First;
    while item <> nil do begin
        name := item^.Value^.Text;
        if TextLength(name) <= maxLength then begin
            order := 0;
            if first <> nil then order := CompareNames(name, first);
            if (first = nil) or (reverse and (order > 0)) or (not reverse and (order < 0)) then first := name;
            order := 0;
            if previous <> nil then order := CompareNames(name, previous);
            if (previous = nil) or (reverse and (order < 0)) or (not reverse and (order > 0)) then begin
                order := 0;
                if following <> nil then order := CompareNames(name, following);
                if (following = nil) or (reverse and (order > 0)) or (not reverse and (order < 0)) then following := name;
            end;
        end;
        item := item^.Next;
    end;
    if following <> nil then exit(following);
    CompleteMetadata := first;
end;

function EncodingType(name : PChar) : Boolean;
begin
    EncodingType := SameName(name, 'Encoding') or SameName(name, 'Text.Encoding') or SameName(name, 'System.Text.Encoding');
end;

procedure AddEncodingMembers(var builder : TCandidateBuilder; suffix : PChar);
begin
    AddChoices(builder, 'CodePage'#0'WebName'#0'IsSingleByte'#0#0, nil, nil);
    AddChoices(builder, 'GetBytes'#0'GetByteCount'#0'GetString'#0'GetPreamble'#0'GetType'#0'ToString'#0#0, nil, suffix);
end;

procedure AddEnumChoices(var builder : TCandidateBuilder; definition : PAshTypeDefinition);
var
    member : PAshProperty;

begin
    member := definition^.EnumValues^.Properties;
    while member <> nil do begin
        AddCandidate(builder, member^.Name, nil, nil);
        member := member^.Next;
    end;
end;

procedure AddClassMembers(var builder : TCandidateBuilder; definition : PAshTypeDefinition; staticMembers : Boolean; suffix : PChar);
var
    field  : PAshTypeField;
    method : PAshTypeMethod;

begin
    if definition = nil then exit;
    if definition^.Tag.IsEnum then begin
        if staticMembers then AddEnumChoices(builder, definition);
        exit;
    end;
    if staticMembers then AddCandidate(builder, 'new', nil, suffix);
    while definition <> nil do begin
        field := definition^.Fields;
        while field <> nil do begin
            if field^.IsStatic = staticMembers then AddCandidate(builder, field^.Name, nil, nil);
            field := field^.Next;
        end;
        method := definition^.Methods;
        while method <> nil do begin
            if not method^.ConstructorMethod and (method^.IsStatic = staticMembers) then AddCandidate(builder, method^.Name, nil, suffix);
            method := method^.Next;
        end;
        definition := definition^.BaseType;
    end;
end;

procedure AddStaticMembers(var session : TAshSession; var builder : TCandidateBuilder; name, suffix : PChar);
var
    definition : PAshTypeDefinition;

begin
    definition := FindType(session.Types, name);
    if definition <> nil then AddClassMembers(builder, definition, true, suffix)
    else if EncodingType(name) then begin
        AddChoices(builder, ENCODING_STATICS, nil, nil);
        AddCandidate(builder, 'GetEncoding', nil, suffix);
    end else if SameName(name, 'BitConverter') or SameName(name, 'System.BitConverter') then begin
        AddCandidate(builder, 'IsLittleEndian', nil, nil);
        AddChoices(builder, 'GetBytes'#0'ToInt16'#0'ToUInt16'#0'ToInt32'#0'ToUInt32'#0'ToInt64'#0'ToUInt64'#0'ToBoolean'#0#0, nil, suffix);
    end else if SameName(name, 'Convert') or SameName(name, 'System.Convert') then
        AddChoices(builder, 'ToBase64String'#0'FromBase64String'#0#0, nil, suffix)
    else if SameName(name, 'System.IO.File') or SameName(name, 'IO.File') then
        AddChoices(builder, 'Open'#0'OpenRead'#0'OpenWrite'#0#0, nil, suffix)
    else if SameName(name, 'System.IO.FileMode') or SameName(name, 'IO.FileMode') then
        AddChoices(builder, 'Open'#0'Create'#0'CreateNew'#0'OpenOrCreate'#0'Truncate'#0'Append'#0#0, nil, nil)
    else if SameName(name, 'System.IO.FileAccess') or SameName(name, 'IO.FileAccess') then
        AddChoices(builder, 'Read'#0'Write'#0'ReadWrite'#0#0, nil, nil)
    else if SameName(name, 'System.IO.SeekOrigin') or SameName(name, 'IO.SeekOrigin') then
        AddChoices(builder, 'Begin'#0'Current'#0'End'#0#0, nil, nil)
    else if StartsWithName(name, 'System.IO.', 10) or StartsWithName(name, 'IO.', 3) then
        AddCandidate(builder, 'new', nil, suffix)
    else if SameName(name, 'byte[]') or SameName(name, 'System.Byte[]') then AddCandidate(builder, 'new', nil, suffix);
end;

procedure AddObjectProperties(var builder : TCandidateBuilder; value : PAshValue);
var
    member : PAshProperty;
    quoteValues : Boolean;

begin
    if (value = nil) or not (value^.Kind in [avObject, avHashtable]) then exit;
    quoteValues := builder.QuoteValues;
    builder.QuoteValues := true;
    member := value^.Properties;
    while member <> nil do begin
        AddCandidate(builder, member^.Name, nil, nil);
        member := member^.Next;
    end;
    builder.QuoteValues := quoteValues;
end;

procedure AddValueMembers(var builder : TCandidateBuilder; value : PAshValue; suffix : PChar);
var
    item : PAshValueItem;

begin
    if value = nil then exit;
    if value^.TypeTag <> nil then AddClassMembers(builder, PAshTypeDefinition(value^.TypeTag^.Definition), false, suffix);
    AddChoices(builder, 'GetType'#0'ToString'#0#0, nil, suffix);
    AddObjectProperties(builder, value);
    case value^.Kind of
        avText: begin
            AddChoices(builder, 'Length'#0'Count'#0#0, nil, nil);
            AddChoices(builder, 'Trim'#0'TrimStart'#0'TrimEnd'#0'Substring'#0'Replace'#0'Split'#0'Contains'#0'StartsWith'#0'EndsWith'#0'IndexOf'#0'LastIndexOf'#0'ToUpper'#0'ToLower'#0'ToUpperInvariant'#0'ToLowerInvariant'#0#0, nil, suffix);
        end;
        avBytes, avArray: begin
            AddChoices(builder, 'Length'#0'Count'#0#0, nil, nil);
            AddChoices(builder, 'Contains'#0'IndexOf'#0#0, nil, suffix);
            if value^.Kind = avArray then begin
                item := value^.First;
                while item <> nil do begin
                    AddObjectProperties(builder, item^.Value);
                    item := item^.Next;
                end;
            end;
        end;
        avHashtable: begin
            AddChoices(builder, 'Count'#0'Keys'#0'Values'#0#0, nil, nil);
            AddChoices(builder, 'Contains'#0'ContainsKey'#0'ContainsValue'#0'Add'#0'Remove'#0'Clear'#0#0, nil, suffix);
        end;
        avReference: AddCandidate(builder, 'Value', nil, nil);
        avEncoding: AddEncodingMembers(builder, suffix);
        avStream: begin
            AddChoices(builder, 'Close'#0'Dispose'#0#0, nil, suffix);
            case value^.Stream^.Kind of
                askFile, askMemory: begin
                    AddChoices(builder, 'CanRead'#0'CanWrite'#0'CanSeek'#0'Length'#0'Position'#0#0, nil, nil);
                    AddChoices(builder, 'Read'#0'Write'#0'ReadByte'#0'WriteByte'#0'Seek'#0'Flush'#0#0, nil, suffix);
                    if value^.Stream^.Kind = askMemory then AddCandidate(builder, 'ToArray', nil, suffix)
                    else AddCandidate(builder, 'AwaitChange', nil, suffix);
                end;
                askReader: AddChoices(builder, 'ReadLine'#0'ReadToEnd'#0#0, nil, suffix);
                askWriter: AddChoices(builder, 'Write'#0'WriteLine'#0'Flush'#0#0, nil, suffix);
                askBinaryReader: AddChoices(builder, 'ReadBytes'#0'ReadByte'#0'ReadSByte'#0'ReadBoolean'#0'ReadInt16'#0'ReadUInt16'#0'ReadInt32'#0'ReadUInt32'#0'ReadInt64'#0'ReadUInt64'#0#0, nil, suffix);
                askBinaryWriter: AddChoices(builder, 'Write'#0'Flush'#0#0, nil, suffix);
            end;
            if value^.Stream^.Base <> nil then AddCandidate(builder, 'BaseStream', nil, nil);
        end;
    end;
end;

function SelectScope(var session : TAshSession; name : PChar; var leading : PChar; var parents : Boolean) : PAshScope;
begin
    SelectScope := session.Scope;
    leading := '$';
    parents := true;
    if StartsWithName(name, 'global:', 7) then begin
        leading := '$global:';
        while (SelectScope <> nil) and (SelectScope^.Parent <> nil) do SelectScope := SelectScope^.Parent;
        parents := false;
    end else if StartsWithName(name, 'local:', 6) then begin
        leading := '$local:';
        parents := false;
    end else if StartsWithName(name, 'script:', 7) then begin
        leading := '$script:';
        while (SelectScope <> nil) and not SelectScope^.ScriptRoot do SelectScope := SelectScope^.Parent;
        parents := false;
    end;
end;

function InspectVariable(var session : TAshSession; name : PChar) : PAshValue;
var
    scope    : PAshScope;
    variable : PAshVariable;
    leading  : PChar;
    parents  : Boolean;

begin
    InspectVariable := nil;
    scope := SelectScope(session, @name[1], leading, parents);
    name := @name[TextLength(leading)];
    if SameName(name, '_') or SameName(name, 'PSItem') then exit(session.CurrentObject);
    if SameName(name, 'Error') then exit(session.ErrorHistory);
    while scope <> nil do begin
        variable := scope^.Variables;
        while variable <> nil do begin
            if SameName(variable^.Name, name) then exit(variable^.Storage^.ReferencedValue);
            variable := variable^.Next;
        end;
        if not parents then break;
        scope := scope^.Parent;
    end;
end;

procedure AddVariableNames(var session : TAshSession; var builder : TCandidateBuilder; line : PChar; start, caret : uint32);
var
    scope     : PAshScope;
    variable  : PAshVariable;
    leading   : PChar;
    qualifier : uint32;
    parents   : Boolean;
    env       : TAshText;
    offset    : uint32;
    size      : uint32;
    name      : PChar;

begin
    if (caret - start >= 5) and StartsWithName(@line[start], '$env:', 5) then begin
        builder.Prefix := @line[start + 5];
        builder.PrefixLength := caret - start - 5;
        if (session.Host.LoadEnvironment <> nil) and session.Host.LoadEnvironment(session.Host.Context, session.Arena^, env) then begin
            offset := 0;
            while offset < env.Length do begin
                size := 0;
                while (offset + size < env.Length) and not (env.Data[offset + size] in ['=', #0]) do inc(size);
                if (size > 0) and (offset + size < env.Length) and (env.Data[offset + size] = '=') then begin
                    name := CopySpan(session.Arena^, @env.Data[offset], size);
                    AddCandidate(builder, name, '$env:', nil);
                    ArenaFree(session.Arena^, name);
                end;
                while (offset < env.Length) and (env.Data[offset] <> #0) do inc(offset);
                inc(offset);
            end;
            ArenaFree(session.Arena^, env.Data);
        end;
        exit;
    end;
    scope := SelectScope(session, @line[start + 1], leading, parents);
    qualifier := TextLength(leading);
    if qualifier > caret - start then begin
        scope := session.Scope;
        leading := '$';
        qualifier := 1;
        parents := true;
    end;
    builder.Prefix := @line[start + qualifier];
    builder.PrefixLength := caret - start - qualifier;
    AddChoices(builder, AUTOMATIC_VARIABLES, leading, nil);
    if qualifier = 1 then AddChoices(builder, 'env:'#0'global:'#0'local:'#0'script:'#0#0, '$', nil);
    while scope <> nil do begin
        variable := scope^.Variables;
        while variable <> nil do begin
            AddCandidate(builder, variable^.Name, leading, nil);
            variable := variable^.Next;
        end;
        if not parents then break;
        scope := scope^.Parent;
    end;
end;

function InspectVariableChain(var session : TAshSession; line : PChar; start, stop : uint32) : PAshValue;
var
    position : uint32;
    boundary : uint32;
    name     : PChar;
    value    : PAshValue;
    member   : PAshProperty;
    index    : sint64;

begin
    InspectVariableChain := nil;
    position := start + 1;
    while (position < stop) and VariableChar(line[position]) do inc(position);
    name := CopySpan(session.Arena^, @line[start], position - start);
    if name = nil then exit;
    value := InspectVariable(session, name);
    ArenaFree(session.Arena^, name);
    while (value <> nil) and (position < stop) do begin
        if line[position] = '.' then begin
            inc(position);
            boundary := position;
            while (position < stop) and IdentifierChar(line[position]) do inc(position);
            name := CopySpan(session.Arena^, @line[boundary], position - boundary);
            if name = nil then exit;
            if (value^.Kind = avReference) and SameName(name, 'Value') then value := value^.ReferencedValue
            else begin
                member := FindProperty(value, name);
                if member = nil then value := nil else value := member^.Value;
            end;
            ArenaFree(session.Arena^, name);
        end else if line[position] = '[' then begin
            inc(position);
            boundary := position;
            while (position < stop) and (line[position] <> ']') do inc(position);
            if position = stop then exit;
            name := CopySpan(session.Arena^, @line[boundary], position - boundary);
            if name = nil then exit;
            if (value^.Kind = avArray) and ParseInteger(name, index) then begin
                if index < 0 then index := index + value^.Count;
                if (index >= 0) and (index < value^.Count) then value := ArrayItem(value, uint32(index)) else value := nil;
            end else value := nil;
            ArenaFree(session.Arena^, name);
            inc(position);
        end else exit;
    end;
    InspectVariableChain := value;
end;

function CompleteReference(var session : TAshSession; line : PChar; length, caret : uint32; var context : TAshCompletionContext; var builder : TCandidateBuilder) : Boolean;
var
    start        : uint32;
    memberStart  : uint32;
    boundary     : uint32;
    typeEnd      : uint32;
    root         : PChar;
    memberName   : PChar;
    choice       : PChar;
    suffix       : PChar;
    value        : PAshValue;
    staticAccess : Boolean;

begin
    CompleteReference := false;
    memberStart := caret;
    while (memberStart > 0) and IdentifierChar(line[memberStart - 1]) do dec(memberStart);
    if memberStart = 0 then exit;
    staticAccess := (memberStart >= 2) and (line[memberStart - 1] = ':') and (line[memberStart - 2] = ':');
    if not staticAccess and (line[memberStart - 1] <> '.') then exit;
    boundary := memberStart - 1;
    if staticAccess then dec(boundary);
    start := boundary;
    while (start > 0) and (VariableChar(line[start - 1]) or (line[start - 1] in ['$', '[', ']', '.', '-'])) do dec(start);
    if not (line[start] in ['$', '[']) then exit;
    context.Offset := memberStart;
    context.EndOffset := caret;
    while (context.EndOffset < length) and IdentifierChar(line[context.EndOffset]) do inc(context.EndOffset);
    suffix := '(';
    if (context.EndOffset < length) and (line[context.EndOffset] = '(') then suffix := nil;
    builder.Prefix := @line[memberStart];
    builder.PrefixLength := caret - memberStart;
    if line[start] = '$' then begin
        if staticAccess then exit(true);
        value := InspectVariableChain(session, line, start, boundary);
        AddValueMembers(builder, value, suffix);
        exit(true);
    end;
    typeEnd := start + 1;
    while (typeEnd + 2 < caret) and not ((line[typeEnd] = ']') and (line[typeEnd + 1] = ':') and (line[typeEnd + 2] = ':')) do inc(typeEnd);
    if (typeEnd + 2 >= caret) or (line[typeEnd] <> ']') then exit(true);
    root := CopySpan(session.Arena^, @line[start + 1], typeEnd - start - 1);
    if root = nil then exit(true);
    if staticAccess and (boundary = typeEnd + 1) then AddStaticMembers(session, builder, root, suffix)
    else if not staticAccess and (boundary > typeEnd + 3) and EncodingType(root) then begin
        memberName := CopySpan(session.Arena^, @line[typeEnd + 3], boundary - typeEnd - 3);
        if memberName <> nil then begin
            choice := ENCODING_STATICS;
            while choice^ <> #0 do begin
                if SameName(choice, memberName) then begin
                    AddEncodingMembers(builder, suffix);
                    break;
                end;
                inc(choice, TextLength(choice) + 1);
            end;
            ArenaFree(session.Arena^, memberName);
        end;
    end;
    ArenaFree(session.Arena^, root);
    CompleteReference := true;
end;
procedure InitFrame(var frame : TCompletionFrame; kind : TFrameKind);
var
    index : uint32;

begin
    frame.Kind := kind;
    frame.ExpectsCommand := kind = cfCommand;
    frame.HasCommand := false;
    frame.Command := nil;
    frame.Pending := nil;
    frame.LastParameter := nil;
    frame.ExpectedEnum := nil;
    frame.SourceCommand := nil;
    frame.SourceValue := nil;
    frame.TypeStart := 0;
    for index := 0 to High(frame.Used) do frame.Used[index] := 0;
end;

function ParameterIndex(command : PAshCommand; parameter : PAshParameter) : uint32;
var
    item : PAshParameter;

begin
    ParameterIndex := 0;
    item := command^.Parameters;
    while (item <> nil) and (item <> parameter) do begin
        inc(ParameterIndex);
        item := item^.Next;
    end;
    if item = nil then ParameterIndex := High(uint32);
end;

function ParameterUsed(var frame : TCompletionFrame; parameter : PAshParameter) : Boolean;
var
    index : uint32;

begin
    index := ParameterIndex(frame.Command, parameter);
    ParameterUsed := (index < 128) and ((frame.Used[index div 32] and (uint32(1) shl (index mod 32))) <> 0);
end;

procedure MarkParameter(var frame : TCompletionFrame; parameter : PAshParameter);
var
    index : uint32;

begin
    if parameter = nil then exit;
    index := ParameterIndex(frame.Command, parameter);
    if index < 128 then frame.Used[index div 32] := frame.Used[index div 32] or (uint32(1) shl (index mod 32));
end;

function AvailableInSet(var frame : TCompletionFrame; parameter : PAshParameter; setName : PChar) : Boolean;
var
    item : PAshParameter;

begin
    if (parameter^.Rules <> nil) and (ParameterRule(parameter, setName) = nil) then exit(false);
    item := frame.Command^.Parameters;
    while item <> nil do begin
        if ParameterUsed(frame, item) and (item^.Rules <> nil) and (ParameterRule(item, setName) = nil) then exit(false);
        item := item^.Next;
    end;
    AvailableInSet := true;
end;

function AvailableParameter(var frame : TCompletionFrame; parameter : PAshParameter) : Boolean;
var
    item : PAshValueItem;

begin
    if not parameter^.Supported then exit(false);
    if frame.Command^.ParameterSets = nil then exit(true);
    item := frame.Command^.ParameterSets^.First;
    while item <> nil do begin
        if AvailableInSet(frame, parameter, item^.Value^.Text) then exit(true);
        item := item^.Next;
    end;
    AvailableParameter := false;
end;

function NextPositional(var frame : TCompletionFrame) : PAshParameter;
var
    parameter : PAshParameter;
    rule      : PAshParameterRule;
    position  : sint32;
    best      : sint32;

begin
    NextPositional := nil;
    if frame.Command = nil then exit;
    best := High(sint32);
    parameter := frame.Command^.Parameters;
    while parameter <> nil do begin
        if (parameter^.Kind <> apkSwitch) and AvailableParameter(frame, parameter) and
           ((parameter^.Kind = apkRemaining) or not ParameterUsed(frame, parameter)) then begin
            position := parameter^.Position;
            if frame.Command^.Advanced and not frame.Command^.Positional then position := -1;
            rule := parameter^.Rules;
            while rule <> nil do begin
                if (rule^.Position >= 0) and ((position < 0) or (rule^.Position < position)) then position := rule^.Position;
                rule := rule^.Next;
            end;
            if (position >= 0) and (position < best) then begin
                best := position;
                NextPositional := parameter;
            end;
        end;
        parameter := parameter^.Next;
    end;
end;

procedure ConsumeArgument(var frame : TCompletionFrame);
begin
    if frame.Command = nil then exit;
    if frame.Pending = nil then frame.Pending := NextPositional(frame);
    MarkParameter(frame, frame.Pending);
    frame.LastParameter := frame.Pending;
    frame.Pending := nil;
end;

function LookupCommand(var session : TAshSession; line : PChar; token : TAshToken) : PAshCommand;
var
    name    : PChar;
    command : PAshCommand;
    hops    : uint32;

begin
    name := DecodeToken(session.Arena^, line, token);
    if name = nil then exit(nil);
    command := EffectiveCommand(FindCommand(session.Modules, name));
    ArenaFree(session.Arena^, name);
    hops := 0;
    while (command <> nil) and (command^.AliasTarget <> nil) and (hops < 32) do begin
        command := EffectiveCommand(ResolveAliasTarget(session, command));
        inc(hops);
    end;
    LookupCommand := command;
end;

procedure AddParameterNames(var frame : TCompletionFrame; var builder : TCandidateBuilder);
var
    parameter : PAshParameter;
    item      : PAshValueItem;

begin
    parameter := frame.Command^.Parameters;
    while parameter <> nil do begin
        if AvailableParameter(frame, parameter) and not ParameterUsed(frame, parameter) then begin
            AddCandidate(builder, parameter^.Name, nil, nil);
            AddCandidate(builder, parameter^.CommonAlias, nil, nil);
            if parameter^.Aliases <> nil then begin
                item := parameter^.Aliases^.First;
                while item <> nil do begin
                    AddCandidate(builder, item^.Value^.Text, nil, nil);
                    item := item^.Next;
                end;
            end;
        end;
        parameter := parameter^.Next;
    end;
end;

function AddParameterValues(var session : TAshSession; var builder : TCandidateBuilder; parameter : PAshParameter) : Boolean;
var
    validation : PAshProperty;
    item       : PAshValueItem;
    definition : PAshTypeDefinition;
    digits     : array[0..20] of char;

begin
    if parameter = nil then exit(false);
    validation := FindProperty(parameter^.Validations, 'ValidateSet');
    if validation <> nil then begin
        item := validation^.Value^.First;
        while item <> nil do begin
            AddCandidate(builder, ValueText(item^.Value, @digits[0]), nil, nil);
            item := item^.Next;
        end;
        exit(true);
    end;
    if parameter^.CompletionChoices <> nil then begin
        AddChoices(builder, parameter^.CompletionChoices, nil, nil);
        exit(true);
    end;
    if parameter^.ValueType = aptNamed then begin
        definition := FindType(session.Types, parameter^.NamedType);
        if (definition <> nil) and definition^.Tag.IsEnum then begin
            AddEnumChoices(builder, definition);
            exit(true);
        end;
    end;
    if parameter^.ValueType = aptBoolean then begin
        builder.QuoteValues := false;
        AddChoices(builder, '$true'#0'$false'#0#0, nil, nil);
        exit(true);
    end;
    AddParameterValues := false;
end;

function AddPipelineProperties(var frame : TCompletionFrame; var builder : TCandidateBuilder; parameter : PAshParameter) : Boolean;
var
    item : PAshValueItem;

begin
    if (parameter = nil) or not (SameName(parameter^.Name, '-Property') or SameName(parameter^.Name, '-ExpandProperty') or SameName(parameter^.Name, '-GroupBy')) then exit(false);
    if frame.SourceValue <> nil then begin
        if frame.SourceValue^.Kind = avArray then begin
            item := frame.SourceValue^.First;
            while item <> nil do begin
                AddObjectProperties(builder, item^.Value);
                item := item^.Next;
            end;
        end else AddObjectProperties(builder, frame.SourceValue);
    end;
    if frame.SourceCommand <> nil then begin
        if SameName(frame.SourceCommand^.Name, 'Get-ChildItem') or SameName(frame.SourceCommand^.Name, 'Get-Item') then
            AddChoices(builder, 'Name'#0'FullName'#0'Length'#0'Type'#0'PSIsContainer'#0'IsDirectory'#0'DirectoryName'#0'BaseName'#0'Extension'#0'Mode'#0'PSPath'#0'PSParentPath'#0'PSChildName'#0#0, nil, nil)
        else if SameName(frame.SourceCommand^.Name, 'Get-Module') then
            AddChoices(builder, 'Name'#0'Version'#0'ModuleType'#0'Path'#0'RootModule'#0'Description'#0'Author'#0'ExportedCommands'#0'ExportedCommandCount'#0'ExportedAliases'#0'ExportedVariables'#0#0, nil, nil)
        else if SameName(frame.SourceCommand^.Name, 'Get-History') then
            AddChoices(builder, 'Id'#0'CommandLine'#0'ExecutionStatus'#0#0, nil, nil);
    end;
    AddPipelineProperties := true;
end;

function AnalyzeCompletionFrames(var session : TAshSession; line : PChar; length, caret : uint32; var context : TAshCompletionContext; var frames : TCompletionFrames) : Boolean;
var
    lexer      : TAshLexer;
    token      : TAshToken;
    previous   : TAshToken;
    depth      : uint32;
    index      : uint32;
    frame      : ^TCompletionFrame;
    kind       : TFrameKind;
    builder    : TCandidateBuilder;
    name       : PChar;
    parameter  : PAshParameter;
    definition : PAshTypeDefinition;
    quote      : char;
    start      : uint32;
    quoted     : Boolean;
    sourceCommand : PAshCommand;
    sourceValue   : PAshValue;
    brackets      : uint32;

begin
    AnalyzeCompletionFrames := false;
    context.Kind := ackNone;
    context.Candidates := nil;
    context.Command := nil;
    if caret > length then exit;
    InitLexer(lexer, line, caret);
    depth := 0;
    InitFrame(frames[0], cfCommand);
    previous.Kind := atEnd;
    previous.Offset := 0;
    previous.Length := 0;
    repeat
        token := NextToken(lexer);
        frame := @frames[depth];
        if token.Kind = atEnd then break;
        if (token.Offset + token.Length = caret) and (token.Kind in [atWord, atVariable, atDollar, atSingleQuoted, atDoubleQuoted, atInvalid]) then break;
        if token.Kind = atInvalid then exit;
        if token.Kind in [atOpenParen, atOpenBrace, atOpenBracket] then begin
            if depth = High(frames) then exit;
            kind := cfCommand;
            if token.Kind = atOpenBracket then begin
                kind := cfType;
                if (previous.Offset + previous.Length = token.Offset) and
                   ((previous.Kind in [atVariable, atCloseParen, atCloseBracket]) or
                    ((previous.Kind = atWord) and (line[previous.Offset] = '.'))) then kind := cfIndex;
            end else if (token.Kind = atOpenBrace) and (previous.Kind = atWord) and
                (previous.Length = 1) and (line[previous.Offset] = '@') and (previous.Offset + 1 = token.Offset) then kind := cfHashtable
            else if (token.Kind = atOpenParen) and (previous.Kind = atWord) and
                (previous.Offset + previous.Length = token.Offset) and (line[previous.Offset] in ['.', ':']) then kind := cfExpression;
            ConsumeArgument(frame^);
            frame^.ExpectsCommand := false;
            inc(depth);
            InitFrame(frames[depth], kind);
            frames[depth].TypeStart := token.Offset + 1;
            if (kind = cfType) and (frames[depth - 1].Kind = cfType) then frames[depth].TypeStart := frames[depth - 1].TypeStart;
        end else if token.Kind in [atCloseParen, atCloseBrace, atCloseBracket] then begin
            if depth > 0 then begin
                definition := nil;
                if (frame^.Kind = cfType) and (token.Kind = atCloseBracket) and (token.Offset >= frame^.TypeStart) then begin
                    name := CopySpan(session.Arena^, @line[frame^.TypeStart], token.Offset - frame^.TypeStart);
                    if name <> nil then definition := FindType(session.Types, name);
                    ArenaFree(session.Arena^, name);
                end;
                dec(depth);
                if (definition <> nil) and definition^.Tag.IsEnum then frames[depth].ExpectedEnum := definition;
            end;
        end else if token.Kind in [atPipe, atSemicolon, atNewLine, atAssignment] then begin
            if frame^.Kind = cfCommand then begin
                sourceCommand := frame^.Command;
                sourceValue := frame^.SourceValue;
                definition := frame^.ExpectedEnum;
                if (definition = nil) and (sourceValue <> nil) and (sourceValue^.TypeTag <> nil) and sourceValue^.TypeTag^.IsEnum then
                    definition := PAshTypeDefinition(sourceValue^.TypeTag^.Definition);
                if (sourceCommand <> nil) and (SameName(sourceCommand^.Name, 'Where-Object') or SameName(sourceCommand^.Name, 'Sort-Object') or SameName(sourceCommand^.Name, 'Tee-Object')) then
                    sourceCommand := frame^.SourceCommand
                else if sourceCommand <> nil then sourceValue := nil;
                InitFrame(frame^, cfCommand);
                if token.Kind = atPipe then begin
                    frame^.SourceCommand := sourceCommand;
                    frame^.SourceValue := sourceValue;
                end else if token.Kind = atAssignment then frame^.ExpectedEnum := definition;
            end;
        end else if token.Kind = atComma then begin
            if (frame^.LastParameter <> nil) and ((frame^.LastParameter^.Kind in [apkList, apkRemaining]) or frame^.LastParameter^.IsArray) then
                frame^.Pending := frame^.LastParameter;
        end else if frame^.Kind = cfCommand then begin
            if frame^.ExpectsCommand and (token.Kind <> atCall) then begin
                if (token.Kind in [atWord, atSingleQuoted, atDoubleQuoted]) and not ExpressionStart(lexer, token) then begin
                    frame^.Command := LookupCommand(session, line, token);
                    frame^.HasCommand := true;
                end;
                if token.Kind = atVariable then begin
                    name := DecodeToken(session.Arena^, line, token);
                    if name <> nil then frame^.SourceValue := InspectVariable(session, name);
                    ArenaFree(session.Arena^, name);
                end;
                frame^.ExpectsCommand := false;
            end else if (frame^.Command <> nil) and (token.Kind = atWord) and (line[token.Offset] = '-') and
                ((token.Length = 1) or not (line[token.Offset + 1] in ['0'..'9'])) then begin
                name := DecodeToken(session.Arena^, line, token);
                if name <> nil then begin
                    parameter := FindParameter(frame^.Command, name);
                    MarkParameter(frame^, parameter);
                    frame^.Pending := parameter;
                    if (parameter <> nil) and (parameter^.Kind = apkSwitch) then frame^.Pending := nil;
                    frame^.LastParameter := nil;
                end;
                ArenaFree(session.Arena^, name);
            end else ConsumeArgument(frame^);
        end;
        previous := token;
    until false;
    context.Token := token;
    context.Command := frame^.Command;
    context.Offset := token.Offset;
    context.EndOffset := caret;
    if (token.Kind = atInvalid) and ((token.Length = 0) or not (line[token.Offset] in ['''', '"'])) then exit;
    if (token.Kind = atEnd) and (caret > 0) and (previous.Offset + previous.Length < caret) then begin
        if not (line[caret - 1] in [' ', #9, #10, #13]) then exit;
        index := previous.Offset + previous.Length;
        while index < caret do begin
            if line[index] = '#' then exit;
            inc(index);
        end;
    end;
    InitBuilder(builder, session.Arena^, @line[token.Offset], caret - token.Offset);
    if frame^.Kind = cfType then begin
        context.Offset := frame^.TypeStart;
        builder.Prefix := @line[context.Offset];
        builder.PrefixLength := caret - context.Offset;
        brackets := 1;
        for index := context.Offset to caret - 1 do
            if line[index] = '[' then inc(brackets) else if line[index] = ']' then dec(brackets);
        while (context.EndOffset < length) and (brackets > 0) do begin
            if line[context.EndOffset] = '[' then inc(brackets)
            else if line[context.EndOffset] = ']' then dec(brackets)
            else if not (IdentifierChar(line[context.EndOffset]) or (line[context.EndOffset] = '.')) then break;
            inc(context.EndOffset);
        end;
        AddChoices(builder, BUILTIN_TYPES, nil, ']');
        AddChoices(builder, SYSTEM_TYPES, nil, ']');
        AddChoices(builder, STATIC_TYPES, nil, ']');
        AddChoices(builder, IO_TYPES, nil, ']');
        AddChoices(builder, SHORT_IO_TYPES, nil, ']');
        definition := session.Types;
        while definition <> nil do begin
            if definition^.Active then AddCandidate(builder, definition^.Tag.Name, nil, ']');
            definition := definition^.Next;
        end;
        AddChoices(builder, 'CmdletBinding'#0'Parameter'#0'Alias'#0'ValidateSet'#0'ValidateRange'#0'ValidateLength'#0'ValidateCount'#0'ValidateNotNull'#0'ValidateNotNullOrEmpty'#0#0, nil, '(');
        context.Kind := ackMetadata;
    end else if token.Kind in [atVariable, atDollar] then begin
        AddVariableNames(session, builder, line, token.Offset, caret);
        while (context.EndOffset < length) and VariableChar(line[context.EndOffset]) do inc(context.EndOffset);
        context.Kind := ackMetadata;
    end else if (token.Kind in [atWord, atEnd]) and CompleteReference(session, line, length, caret, context, builder) then context.Kind := ackMetadata
    else if (frame^.Command <> nil) and (token.Kind = atWord) and (token.Length > 0) and (line[token.Offset] = '-') and
        ((token.Length = 1) or not (line[token.Offset + 1] in ['0'..'9'])) then begin
        AddParameterNames(frame^, builder);
        context.Kind := ackMetadata;
    end else begin
        quoted := token.Kind in [atSingleQuoted, atDoubleQuoted, atInvalid];
        quote := #0;
        start := token.Offset;
        if quoted then begin
            quote := line[start];
            inc(start);
        end;
        builder.Prefix := @line[start];
        builder.PrefixLength := caret - start;
        if quoted and (token.Kind <> atInvalid) and (builder.PrefixLength > 0) then dec(builder.PrefixLength);
        builder.Quote := quote;
        builder.QuoteValues := true;
        parameter := frame^.Pending;
        if parameter = nil then parameter := NextPositional(frame^);
        if (frame^.ExpectedEnum <> nil) and quoted then begin
            AddEnumChoices(builder, frame^.ExpectedEnum);
            context.Kind := ackMetadata;
        end else if AddParameterValues(session, builder, parameter) or AddPipelineProperties(frame^, builder, parameter) then context.Kind := ackMetadata
        else if frame^.Kind = cfCommand then begin
            if frame^.ExpectsCommand and not quoted and (token.Kind in [atWord, atEnd]) then begin
                context.Kind := ackCommand;
                index := token.Offset;
                while index < caret do begin
                    if line[index] = '/' then context.Kind := ackPath;
                    inc(index);
                end;
            end else if frame^.HasCommand then context.Kind := ackPath
            else if quoted and frame^.ExpectsCommand then context.Kind := ackPath;
        end;
    end;
    if (context.Kind in [ackCommand, ackMetadata]) and (context.EndOffset = caret) and (context.Offset <= caret) then begin
        if token.Kind in [atSingleQuoted, atDoubleQuoted, atInvalid] then begin
            InitLexer(lexer, @line[token.Offset], length - token.Offset);
            token := NextToken(lexer);
            context.EndOffset := context.Token.Offset + token.Length;
        end else while (context.EndOffset < length) and not (line[context.EndOffset] in [' ', #9, #10, #13, ';', '|', '(', ')', '{', '}', '[', ']', ',', '=', '<', '>', '.']) do inc(context.EndOffset);
    end;
    context.Candidates := builder.Candidates;
    AnalyzeCompletionFrames := context.Kind <> ackNone;
end;

function AnalyzeCompletion(var session : TAshSession; line : PChar; length, caret : uint32; var context : TAshCompletionContext) : Boolean;
var
    frames : PCompletionFrames;

begin
    context.Kind := ackNone;
    context.Candidates := nil;
    context.Command := nil;
    frames := PCompletionFrames(ArenaAlloc(session.Arena^, SizeOf(TCompletionFrames)));
    if frames = nil then exit(false);
    AnalyzeCompletion := AnalyzeCompletionFrames(session, line, length, caret, context, frames^);
    ArenaFree(session.Arena^, frames);
end;

end.
