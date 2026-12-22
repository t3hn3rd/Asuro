unit ash.module.catalog;

interface

uses
    ash.host,
    ash.memory,
    ash.values;

type
    PAshModuleCandidate = ^TAshModuleCandidate;
    TAshModuleCandidate = record
        Next          : PAshModuleCandidate;
        Name          : PChar;
        Path          : PChar;
        RootPath      : PChar;
        Version       : PChar;
        Descriptor    : PAshValue;
        ExportedNames : PAshValue;
    end;
    TAshVersionConstraint = record
        Minimum  : PChar;
        Maximum  : PChar;
        Required : PChar;
    end;

function IsAshScriptPath(path : PChar) : Boolean;
function IsModulePath(path : PChar) : Boolean;
function ValidModuleVersion(version : PChar) : Boolean;
function VersionMatches(version : PChar; var constraint : TAshVersionConstraint) : Boolean;
function CompareModuleVersions(left, right : PChar) : sint32;
function ValidVersionConstraint(var constraint : TAshVersionConstraint) : Boolean;
function DescriptorProperty(descriptor : PAshValue; name : PChar) : PAshValue;
function DescriptorText(descriptor : PAshValue; name : PChar) : PChar;
function ExportMatches(patterns : PAshValue; name : PChar) : Boolean;
function ResolveRootPath(var host : TAshHost; var arena : TAshArena; descriptorPath, root : PChar) : PChar;
function ModuleCandidate(var host : TAshHost; var arena : TAshArena; path : PChar) : PAshModuleCandidate;
function DiscoverModules(var host : TAshHost; var arena : TAshArena; filter : PChar; var first : PAshModuleCandidate) : Boolean;
function DiscoverModuleExports(var host : TAshHost; var arena : TAshArena; var first : PAshModuleCandidate) : Boolean;
function DiscoverModuleDirectory(var host : TAshHost; var arena : TAshArena; directory : PChar; var name : PChar; var first : PAshModuleCandidate) : Boolean;
function SelectModule(first : PAshModuleCandidate; name : PChar; var constraint : TAshVersionConstraint) : PAshModuleCandidate;
procedure FreeModuleCandidates(var arena : TAshArena; first : PAshModuleCandidate);

implementation

uses
    ash.strings,
    ash.environment,
    ash.lexer,
    ash.modules,
    ash.parser;

type
    TVersionParts = array[0..3] of uint32;

function HasSuffix(path, suffix : PChar) : Boolean;
var
    length : uint32;
    size   : uint32;

begin
    length := TextLength(path);
    size := TextLength(suffix);
    HasSuffix := (length > size) and SameName(@path[length - size], suffix);
end;

function IsAshScriptPath(path : PChar) : Boolean;
begin
    IsAshScriptPath := HasSuffix(path, '.ass') or HasSuffix(path, '.ash') or HasSuffix(path, '.ps1');
end;

function IsDescriptorPath(path : PChar) : Boolean;
begin
    IsDescriptorPath := HasSuffix(path, '.asd') or HasSuffix(path, '.psd1');
end;

function IsScriptModulePath(path : PChar) : Boolean;
begin
    IsScriptModulePath := HasSuffix(path, '.asm') or HasSuffix(path, '.psm1');
end;

function IsModulePath(path : PChar) : Boolean;
begin
    IsModulePath := IsDescriptorPath(path) or IsScriptModulePath(path);
end;

function ParseVersion(version : PChar; var parts : TVersionParts) : Boolean;
var
    index  : uint32;
    number : uint32;

begin
    ParseVersion := false;
    for index := 0 to 3 do parts[index] := 0;
    if (version = nil) or (version^ = #0) then exit;
    index := 0;
    while true do begin
        if not (version^ in ['0'..'9']) then exit;
        number := 0;
        while version^ in ['0'..'9'] do begin
            if number > (High(uint32) - uint32(Ord(version^) - Ord('0'))) div 10 then exit;
            number := number * 10 + uint32(Ord(version^) - Ord('0'));
            inc(version);
        end;
        parts[index] := number;
        if version^ = #0 then exit(true);
        if (version^ <> '.') or (index = 3) then exit;
        inc(index);
        inc(version);
    end;
end;

function ValidModuleVersion(version : PChar) : Boolean;
var
    parts : TVersionParts;

begin
    ValidModuleVersion := ParseVersion(version, parts);
end;

function CompareModuleVersions(left, right : PChar) : sint32;
var
    a     : TVersionParts;
    b     : TVersionParts;
    index : uint32;

begin
    CompareModuleVersions := 0;
    if not ParseVersion(left, a) or not ParseVersion(right, b) then exit;
    for index := 0 to 3 do begin
        if a[index] < b[index] then exit(-1);
        if a[index] > b[index] then exit(1);
    end;
end;

function ValidVersionConstraint(var constraint : TAshVersionConstraint) : Boolean;
begin
    ValidVersionConstraint := ((constraint.Minimum = nil) or ValidModuleVersion(constraint.Minimum)) and
        ((constraint.Maximum = nil) or ValidModuleVersion(constraint.Maximum)) and
        ((constraint.Required = nil) or ValidModuleVersion(constraint.Required));
    if not ValidVersionConstraint then exit;
    if (constraint.Required <> nil) and ((constraint.Minimum <> nil) or (constraint.Maximum <> nil)) then exit(false);
    if (constraint.Minimum <> nil) and (constraint.Maximum <> nil) then
        ValidVersionConstraint := CompareModuleVersions(constraint.Minimum, constraint.Maximum) <= 0;
end;

function VersionMatches(version : PChar; var constraint : TAshVersionConstraint) : Boolean;
begin
    if not ValidModuleVersion(version) or not ValidVersionConstraint(constraint) then exit(false);
    if (constraint.Required <> nil) and (CompareModuleVersions(version, constraint.Required) <> 0) then exit(false);
    if (constraint.Minimum <> nil) and (CompareModuleVersions(version, constraint.Minimum) < 0) then exit(false);
    if (constraint.Maximum <> nil) and (CompareModuleVersions(version, constraint.Maximum) > 0) then exit(false);
    VersionMatches := true;
end;

function DescriptorProperty(descriptor : PAshValue; name : PChar) : PAshValue;
var
    member : PAshProperty;

begin
    member := FindProperty(descriptor, name);
    if member = nil then exit(nil);
    DescriptorProperty := member^.Value;
end;

function DescriptorText(descriptor : PAshValue; name : PChar) : PChar;
var
    value : PAshValue;

begin
    value := DescriptorProperty(descriptor, name);
    if (value = nil) or (value^.Kind <> avText) then exit(nil);
    DescriptorText := value^.Text;
end;

function ExportMatches(patterns : PAshValue; name : PChar) : Boolean;
var
    item : PAshValueItem;

begin
    if patterns = nil then exit(true);
    if patterns^.Kind = avText then exit(MatchWildcard(name, patterns^.Text));
    if patterns^.Kind <> avArray then exit(false);
    item := patterns^.First;
    while item <> nil do begin
        if (item^.Value <> nil) and (item^.Value^.Kind = avText) and MatchWildcard(name, item^.Value^.Text) then exit(true);
        item := item^.Next;
    end;
    ExportMatches := false;
end;

function JoinText(var arena : TAshArena; first, second : PChar; separator : char) : PChar;
var
    a     : uint32;
    b     : uint32;
    index : uint32;
    used  : uint32;
    path  : PChar;

begin
    JoinText := nil;
    a := TextLength(first);
    b := TextLength(second);
    if a > High(uint32) - b - 2 then exit;
    path := PChar(ArenaAlloc(arena, a + b + 2));
    if path = nil then exit;
    index := 0;
    while index < a do begin
        path[index] := first[index];
        inc(index);
    end;
    used := a;
    if (separator <> #0) and (used > 0) and (path[used - 1] <> separator) then begin
        path[used] := separator;
        inc(used);
    end;
    index := 0;
    while index < b do begin
        path[used + index] := second[index];
        inc(index);
    end;
    path[used + b] := #0;
    JoinText := path;
end;

function AbsolutePath(var host : TAshHost; var arena : TAshArena; path : PChar) : PChar;
var
    cwd      : PChar;
    absolute : PChar;
    position : uint32;
    start    : uint32;
    used     : uint32;
    length   : uint32;
    index    : uint32;

begin
    AbsolutePath := nil;
    if (path = nil) or (path^ = #0) then exit;
    if path^ = '/' then absolute := CopySpan(arena, path, TextLength(path))
    else begin
        if host.GetLocation = nil then exit;
        cwd := host.GetLocation(host.Context, arena);
        if cwd = nil then exit;
        absolute := JoinText(arena, cwd, path, '/');
        ArenaFree(arena, cwd);
    end;
    if absolute = nil then exit;
    position := 0;
    used := 1;
    while absolute[position] <> #0 do begin
        while absolute[position] = '/' do inc(position);
        start := position;
        while not (absolute[position] in ['/', #0]) do inc(position);
        length := position - start;
        if length = 0 then break;
        if (length = 1) and (absolute[start] = '.') then continue;
        if (length = 2) and (absolute[start] = '.') and (absolute[start + 1] = '.') then begin
            while (used > 1) and (absolute[used - 1] <> '/') do dec(used);
            if used > 1 then dec(used);
            continue;
        end;
        if used > 1 then begin
            absolute[used] := '/';
            inc(used);
        end;
        for index := 0 to length - 1 do absolute[used + index] := absolute[start + index];
        inc(used, length);
    end;
    absolute[0] := '/';
    absolute[used] := #0;
    AbsolutePath := absolute;
end;

function LeafName(path : PChar) : PChar;
var
    index : uint32;

begin
    index := TextLength(path);
    while (index > 0) and (path[index - 1] <> '/') do dec(index);
    LeafName := @path[index];
end;

function BaseModuleName(var arena : TAshArena; path : PChar) : PChar;
var
    leaf   : PChar;
    length : uint32;

begin
    leaf := LeafName(path);
    length := TextLength(leaf);
    if HasSuffix(leaf, '.psd1') or HasSuffix(leaf, '.psm1') then dec(length, 5)
    else if HasSuffix(leaf, '.asd') or HasSuffix(leaf, '.asm') then dec(length, 4);
    BaseModuleName := CopySpan(arena, leaf, length);
end;

function NextDataToken(var lexer : TAshLexer) : TAshToken;
begin
    repeat
        NextDataToken := NextToken(lexer);
    until NextDataToken.Kind <> atNewLine;
end;

function ReadDataValue(var arena : TAshArena; var lexer : TAshLexer; depth : uint32; var value : PAshValue) : Boolean; forward;

function ReadDataAtom(var arena : TAshArena; var lexer : TAshLexer; depth : uint32; var value : PAshValue) : Boolean;
var
    token   : TAshToken;
    preview : TAshLexer;
    text    : PChar;
    name    : PChar;
    member  : PAshValue;
    index   : uint32;
    number  : sint64;
    success : Boolean;

begin
    ReadDataAtom := false;
    value := nil;
    if depth >= 24 then exit;
    token := NextDataToken(lexer);
    if token.Kind in [atSingleQuoted, atDoubleQuoted] then begin
        if token.Kind = atDoubleQuoted then begin
            for index := token.Offset + 1 to token.Offset + token.Length - 2 do
                if lexer.Source[index] = '$' then exit;
        end;
        text := DecodeToken(arena, lexer.Source, token);
        if text = nil then exit;
        value := NewText(arena, text);
        ArenaFree(arena, text);
        exit(value <> nil);
    end;
    if token.Kind = atVariable then begin
        text := DecodeToken(arena, lexer.Source, token);
        if text = nil then exit;
        success := SameName(text, '$true') or SameName(text, '$false') or SameName(text, '$null');
        if success and not SameName(text, '$null') then begin
            value := NewBoolean(arena, SameName(text, '$true'));
            success := value <> nil;
        end;
        ArenaFree(arena, text);
        exit(success);
    end;
    if token.Kind <> atWord then exit;
    if (token.Length <> 1) or (lexer.Source[token.Offset] <> '@') then begin
        text := DecodeToken(arena, lexer.Source, token);
        if text = nil then exit;
        success := ParseInteger(text, number);
        ArenaFree(arena, text);
        if success then value := NewInteger(arena, number);
        exit(value <> nil);
    end;
    token := NextToken(lexer);
    if token.Kind = atOpenBrace then begin
        value := NewHashtable(arena);
        if value = nil then exit;
        repeat
            repeat
                token := NextToken(lexer);
            until not (token.Kind in [atNewLine, atSemicolon]);
            if token.Kind = atCloseBrace then exit(true);
            if not (token.Kind in [atWord, atSingleQuoted, atDoubleQuoted]) then break;
            if token.Kind = atDoubleQuoted then begin
                success := true;
                for index := token.Offset + 1 to token.Offset + token.Length - 2 do
                    if lexer.Source[index] = '$' then success := false;
                if not success then break;
            end;
            name := DecodeToken(arena, lexer.Source, token);
            if name = nil then break;
            token := NextToken(lexer);
            member := nil;
            success := (token.Kind = atAssignment) and ReadDataValue(arena, lexer, depth + 1, member);
            if success then success := AddProperty(arena, value, name, member, true);
            ArenaFree(arena, name);
            ReleaseValue(arena, member);
            if not success then break;
            token := NextToken(lexer);
            if token.Kind = atCloseBrace then exit(true);
            if not (token.Kind in [atNewLine, atSemicolon]) then break;
        until false;
    end else if token.Kind = atOpenParen then begin
        value := NewArray(arena);
        if value = nil then exit;
        repeat
            preview := lexer;
            token := NextDataToken(preview);
            if token.Kind = atCloseParen then begin
                lexer := preview;
                exit(true);
            end;
            member := nil;
            success := ReadDataAtom(arena, lexer, depth + 1, member);
            if success then success := AppendValue(arena, value, member);
            ReleaseValue(arena, member);
            if not success then break;
            token := NextToken(lexer);
            if token.Kind = atCloseParen then exit(true);
            if not (token.Kind in [atComma, atNewLine, atSemicolon]) then break;
        until false;
    end;
    ReleaseValue(arena, value);
    value := nil;
end;

function ReadDataValue(var arena : TAshArena; var lexer : TAshLexer; depth : uint32; var value : PAshValue) : Boolean;
var
    preview : TAshLexer;
    token   : TAshToken;
    values  : PAshValue;
    member  : PAshValue;
    success : Boolean;

begin
    ReadDataValue := false;
    if not ReadDataAtom(arena, lexer, depth, value) then exit;
    preview := lexer;
    token := NextToken(preview);
    if token.Kind <> atComma then exit(true);
    values := NewArray(arena);
    success := (values <> nil) and AppendValue(arena, values, value);
    ReleaseValue(arena, value);
    value := nil;
    while success and (token.Kind = atComma) do begin
        lexer := preview;
        member := nil;
        success := ReadDataAtom(arena, lexer, depth, member);
        if success then success := AppendValue(arena, values, member);
        ReleaseValue(arena, member);
        preview := lexer;
        token := NextToken(preview);
    end;
    if success then value := values else ReleaseValue(arena, values);
    ReadDataValue := success;
end;

function ParseDescriptor(var arena : TAshArena; var text : TAshText; var value : PAshValue) : Boolean;
var
    lexer : TAshLexer;
    token : TAshToken;

begin
    value := nil;
    InitLexer(lexer, text.Data, text.Length);
    if (text.Length >= 3) and (text.Data[0] = #$EF) and (text.Data[1] = #$BB) and (text.Data[2] = #$BF) then lexer.Offset := 3;
    ParseDescriptor := ReadDataValue(arena, lexer, 0, value) and (value <> nil) and (value^.Kind = avHashtable);
    if ParseDescriptor then begin
        token := NextDataToken(lexer);
        ParseDescriptor := token.Kind = atEnd;
    end;
    if not ParseDescriptor then begin
        ReleaseValue(arena, value);
        value := nil;
    end;
end;

function TextList(value : PAshValue) : Boolean;
var
    item : PAshValueItem;

begin
    if (value = nil) or (value^.Kind = avText) then exit(true);
    if value^.Kind <> avArray then exit(false);
    item := value^.First;
    while item <> nil do begin
        if (item^.Value = nil) or (item^.Value^.Kind <> avText) then exit(false);
        item := item^.Next;
    end;
    TextList := true;
end;

function HasItems(value : PAshValue) : Boolean;
begin
    if value = nil then exit(false);
    if value^.Kind = avArray then exit(value^.Count <> 0);
    if value^.Kind = avText then exit(value^.Text^ <> #0);
    HasItems := true;
end;

function ValidDescriptor(value : PAshValue) : Boolean;
var
    root   : PChar;
    nested : PAshValue;

begin
    root := DescriptorText(value, 'RootModule');
    nested := DescriptorProperty(value, 'NestedModules');
    ValidDescriptor := ValidModuleVersion(DescriptorText(value, 'ModuleVersion')) and
        ((DescriptorProperty(value, 'RootModule') = nil) or (root <> nil)) and
        (IsScriptModulePath(root) or ((TextLength(root) = 0) and HasItems(nested))) and
        TextList(DescriptorProperty(value, 'FunctionsToExport')) and
        TextList(DescriptorProperty(value, 'AliasesToExport')) and
        TextList(DescriptorProperty(value, 'VariablesToExport')) and
        ((nested = nil) or (nested^.Kind in [avText, avHashtable, avArray])) and
        ((DescriptorProperty(value, 'DefaultCommandPrefix') = nil) or (DescriptorText(value, 'DefaultCommandPrefix') <> nil)) and
        not HasItems(DescriptorProperty(value, 'RequiredAssemblies')) and
        not HasItems(DescriptorProperty(value, 'ScriptsToProcess')) and
        not HasItems(DescriptorProperty(value, 'TypesToProcess')) and
        not HasItems(DescriptorProperty(value, 'FormatsToProcess'));
end;

function ResolveRootPath(var host : TAshHost; var arena : TAshArena; descriptorPath, root : PChar) : PChar;
var
    parent : PChar;
    joined : PChar;
    length : uint32;
    index  : uint32;
    start  : uint32;

begin
    ResolveRootPath := nil;
    if (root = nil) or (root^ in ['/', '\', #0]) then exit;
    length := PtrUInt(LeafName(descriptorPath)) - PtrUInt(descriptorPath);
    parent := CopySpan(arena, descriptorPath, length);
    if parent = nil then exit;
    joined := JoinText(arena, parent, root, '/');
    ArenaFree(arena, parent);
    if joined = nil then exit;
    index := length;
    while joined[index] <> #0 do begin
        if joined[index] = '\' then joined[index] := '/';
        inc(index);
    end;
    index := length;
    while joined[index] <> #0 do begin
        while joined[index] = '/' do inc(index);
        start := index;
        while not (joined[index] in ['/', #0]) do inc(index);
        if (index - start = 2) and (joined[start] = '.') and (joined[start + 1] = '.') then begin
            ArenaFree(arena, joined);
            exit;
        end;
    end;
    ResolveRootPath := AbsolutePath(host, arena, joined);
    ArenaFree(arena, joined);
end;

procedure FreeModuleCandidates(var arena : TAshArena; first : PAshModuleCandidate);
var
    item : PAshModuleCandidate;

begin
    while first <> nil do begin
        item := first;
        first := item^.Next;
        ArenaFree(arena, item^.Name);
        ArenaFree(arena, item^.Path);
        ArenaFree(arena, item^.RootPath);
        ArenaFree(arena, item^.Version);
        ReleaseValue(arena, item^.Descriptor);
        ReleaseValue(arena, item^.ExportedNames);
        ArenaFree(arena, item);
    end;
end;

function TokenIs(var lexer : TAshLexer; token : TAshToken; text : PChar) : Boolean;
begin
    TokenIs := (token.Kind = atWord) and (token.Length = TextLength(text)) and StartsWithName(@lexer.Source[token.Offset], text, token.Length);
end;

function ReadStaticExports(var arena : TAshArena; var source : TAshText; descriptor : PAshValue; var ExportedNames : PAshValue) : Boolean;
var
    lexer       : TAshLexer;
    token       : TAshToken;
    definition  : TAshFunctionSpan;
    names       : PAshValue;
    patterns    : PAshValue;
    value       : PAshValue;
    item        : PAshValueItem;
    argument    : PAshArgument;
    name        : PChar;
    dataLexer   : TAshLexer;
    dataToken   : TAshToken;
    staticValue : PAshValue;
    patternItem : PAshValueItem;
    cursor      : PChar;
    literal     : Boolean;
    offset      : uint32;
    length      : uint32;
    atStart     : Boolean;
    success     : Boolean;
    unknown     : Boolean;
    explicitExport : Boolean;
    functionMode : Boolean;
    declared     : PAshValue;

begin
    ExportedNames := nil;
    names := NewArray(arena);
    patterns := NewArray(arena);
    success := (names <> nil) and (patterns <> nil);
    InitLexer(lexer, source.Data, source.Length);
    if (source.Length >= 3) and (source.Data[0] = #$EF) and (source.Data[1] = #$BB) and (source.Data[2] = #$BF) then lexer.Offset := 3;
    atStart := true;
    explicitExport := false;
    unknown := false;
    while success do begin
        token := NextToken(lexer);
        if token.Kind = atEnd then break;
        if token.Kind = atInvalid then begin
            success := false;
            break;
        end;
        if token.Kind in [atNewLine, atSemicolon] then begin
            atStart := true;
            continue;
        end;
        if atStart and TokenIs(lexer, token, 'function') then begin
            success := ReadFunctionDefinition(lexer, definition);
            if success then begin
                name := DecodeToken(arena, source.Data, definition.Name);
                value := nil;
                if name <> nil then value := NewText(arena, name);
                success := (value <> nil) and AppendValue(arena, names, value);
                ReleaseValue(arena, value);
                ArenaFree(arena, name);
            end;
            atStart := true;
            continue;
        end;
        if atStart and TokenIs(lexer, token, 'Export-ModuleMember') then begin
            explicitExport := true;
            functionMode := true;
            repeat
                token := NextToken(lexer);
                if token.Kind in [atEnd, atNewLine, atSemicolon] then break;
                if token.Kind = atComma then continue;
                if TokenIs(lexer, token, '-Function') then begin
                    functionMode := true;
                    continue;
                end;
                if TokenIs(lexer, token, '-Alias') or TokenIs(lexer, token, '-Variable') or TokenIs(lexer, token, '-Cmdlet') then begin
                    functionMode := false;
                    continue;
                end;
                if token.Kind in [atWord, atSingleQuoted, atDoubleQuoted] then begin
                    success := ParseArgument(arena, lexer, token, argument) = apCommand;
                    if not success then break;
                    if not functionMode then begin
                        FreeArguments(arena, argument);
                        continue;
                    end;
                    if argument^.NamedToken or argument^.IsSplat then unknown := true
                    else if argument^.IsExpression then begin
                        InitLexer(dataLexer, argument^.Value, TextLength(argument^.Value));
                        staticValue := nil;
                        literal := ReadDataValue(arena, dataLexer, 0, staticValue);
                        dataToken := NextToken(dataLexer);
                        if literal and (staticValue <> nil) and (staticValue^.Kind = avArray) and TextList(staticValue) and (dataToken.Kind = atEnd) then begin
                            patternItem := staticValue^.First;
                            while success and (patternItem <> nil) do begin
                                success := AppendValue(arena, patterns, patternItem^.Value);
                                patternItem := patternItem^.Next;
                            end;
                        end else unknown := true;
                        ReleaseValue(arena, staticValue);
                    end else begin
                        cursor := argument^.Expandable;
                        if cursor <> nil then begin
                            while not (cursor^ in ['$', #0]) do inc(cursor);
                            if cursor^ = '$' then unknown := true;
                        end;
                        value := NewText(arena, argument^.Value);
                        success := (value <> nil) and AppendValue(arena, patterns, value);
                        ReleaseValue(arena, value);
                    end;
                    FreeArguments(arena, argument);
                end else begin
                    if functionMode then unknown := true;
                    if token.Kind in [atOpenParen, atOpenBrace, atOpenBracket] then
                        success := ReadBlock(lexer, token, offset, length);
                end;
            until not success;
            atStart := true;
            continue;
        end;
        if token.Kind in [atOpenParen, atOpenBrace, atOpenBracket] then success := ReadBlock(lexer, token, offset, length);
        atStart := false;
    end;
    if success then begin
        ExportedNames := NewArray(arena);
        success := ExportedNames <> nil;
        item := names^.First;
        while success and (item <> nil) do begin
            if (not unknown or (DescriptorProperty(descriptor, 'FunctionsToExport') <> nil)) and
               (not explicitExport or unknown or ExportMatches(patterns, item^.Value^.Text)) and
               ExportMatches(DescriptorProperty(descriptor, 'FunctionsToExport'), item^.Value^.Text) then
                success := AppendValue(arena, ExportedNames, item^.Value);
            item := item^.Next;
        end;
        { Literal manifest export names can identify functions from nested modules. }
        if success and HasItems(DescriptorProperty(descriptor, 'NestedModules')) then begin
            declared := DescriptorProperty(descriptor, 'FunctionsToExport');
            if (declared <> nil) and (declared^.Kind = avArray) then begin
                item := declared^.First;
                while success and (item <> nil) do begin
                    cursor := item^.Value^.Text;
                    while not (cursor^ in ['*', '?', #0]) do inc(cursor);
                    if (cursor^ = #0) and not ExportMatches(ExportedNames, item^.Value^.Text) and (not explicitExport or unknown or ExportMatches(patterns, item^.Value^.Text)) then
                        success := AppendValue(arena, ExportedNames, item^.Value);
                    item := item^.Next;
                end;
            end else if (declared <> nil) and (declared^.Kind = avText) then begin
                cursor := declared^.Text;
                while not (cursor^ in ['*', '?', #0]) do inc(cursor);
                if (cursor^ = #0) and not ExportMatches(ExportedNames, declared^.Text) and (not explicitExport or unknown or ExportMatches(patterns, declared^.Text)) then success := AppendValue(arena, ExportedNames, declared);
            end;
        end;
        if success then begin
            declared := DescriptorProperty(descriptor, 'AliasesToExport');
            if (declared <> nil) and (declared^.Kind = avArray) then begin
                item := declared^.First;
                while success and (item <> nil) do begin
                    cursor := item^.Value^.Text;
                    while not (cursor^ in ['*', '?', #0]) do inc(cursor);
                    if (cursor^ = #0) and not ExportMatches(ExportedNames, item^.Value^.Text) then success := AppendValue(arena, ExportedNames, item^.Value);
                    item := item^.Next;
                end;
            end else if (declared <> nil) and (declared^.Kind = avText) then begin
                cursor := declared^.Text;
                while not (cursor^ in ['*', '?', #0]) do inc(cursor);
                if (cursor^ = #0) and not ExportMatches(ExportedNames, declared^.Text) then success := AppendValue(arena, ExportedNames, declared);
            end;
        end;
    end;
    ReleaseValue(arena, names);
    ReleaseValue(arena, patterns);
    if not success then begin
        ReleaseValue(arena, ExportedNames);
        ExportedNames := nil;
    end;
    ReadStaticExports := success;
end;

function AppendDeclaredExport(var arena : TAshArena; names, value : PAshValue) : Boolean;
var
    cursor : PChar;

begin
    AppendDeclaredExport := true;
    if (value = nil) or (value^.Kind <> avText) or (TextLength(value^.Text) = 0) then exit;
    cursor := value^.Text;
    while not (cursor^ in ['*', '?', #0]) do inc(cursor);
    if cursor^ <> #0 then exit;
    if not ExportMatches(names, value^.Text) then AppendDeclaredExport := AppendValue(arena, names, value);
end;

function AppendDeclaredExports(var arena : TAshArena; names, declared : PAshValue) : Boolean;
var
    item : PAshValueItem;

begin
    if declared = nil then exit(true);
    if declared^.Kind = avText then exit(AppendDeclaredExport(arena, names, declared));
    if declared^.Kind <> avArray then exit(false);
    item := declared^.First;
    while item <> nil do begin
        if not AppendDeclaredExport(arena, names, item^.Value) then exit(false);
        item := item^.Next;
    end;
    AppendDeclaredExports := true;
end;

function ReadDeclaredExports(var arena : TAshArena; descriptor : PAshValue; var names : PAshValue) : Boolean;
var
    success : Boolean;

begin
    names := NewArray(arena);
    success := (names <> nil) and
        AppendDeclaredExports(arena, names, DescriptorProperty(descriptor, 'FunctionsToExport')) and
        AppendDeclaredExports(arena, names, DescriptorProperty(descriptor, 'AliasesToExport'));
    if not success then begin
        ReleaseValue(arena, names);
        names := nil;
    end;
    ReadDeclaredExports := success;
end;

function ReadModuleCandidate(var host : TAshHost; var arena : TAshArena; path : PChar; descriptorsOnly : Boolean) : PAshModuleCandidate;
var
    item    : PAshModuleCandidate;
    text    : TAshText;
    version : PChar;
    success : Boolean;

begin
    ReadModuleCandidate := nil;
    if (host.LoadText = nil) or not IsModulePath(path) then exit;
    if descriptorsOnly and not IsDescriptorPath(path) then exit;
    item := PAshModuleCandidate(ArenaAlloc(arena, SizeOf(TAshModuleCandidate)));
    if item = nil then exit;
    item^.Next := nil;
    item^.Name := BaseModuleName(arena, path);
    item^.Path := AbsolutePath(host, arena, path);
    item^.RootPath := nil;
    item^.Version := nil;
    item^.Descriptor := nil;
    item^.ExportedNames := nil;
    success := (item^.Name <> nil) and (item^.Path <> nil);
    text.Data := nil;
    text.Length := 0;
    if success and IsDescriptorPath(item^.Path) then begin
        success := host.LoadText(host.Context, item^.Path, arena, text);
        if success then success := ParseDescriptor(arena, text, item^.Descriptor) and ValidDescriptor(item^.Descriptor);
        ArenaFree(arena, text.Data);
        text.Data := nil;
        if success then begin
            version := DescriptorText(item^.Descriptor, 'ModuleVersion');
            if TextLength(DescriptorText(item^.Descriptor, 'RootModule')) = 0 then item^.RootPath := CopySpan(arena, '', 0)
            else item^.RootPath := ResolveRootPath(host, arena, item^.Path, DescriptorText(item^.Descriptor, 'RootModule'));
        end;
    end else if success then begin
        version := '0.0.0';
        item^.RootPath := CopySpan(arena, item^.Path, TextLength(item^.Path));
    end;
    if success then begin
        item^.Version := CopySpan(arena, version, TextLength(version));
        success := (item^.RootPath <> nil) and (item^.Version <> nil);
        if success and not descriptorsOnly and (item^.RootPath^ <> #0) then success := host.LoadText(host.Context, item^.RootPath, arena, text);
    end;
    if success then begin
        if descriptorsOnly then success := ReadDeclaredExports(arena, item^.Descriptor, item^.ExportedNames)
        else success := ReadStaticExports(arena, text, item^.Descriptor, item^.ExportedNames);
    end;
    ArenaFree(arena, text.Data);
    if success then ReadModuleCandidate := item else FreeModuleCandidates(arena, item);
end;

function ModuleCandidate(var host : TAshHost; var arena : TAshArena; path : PChar) : PAshModuleCandidate;
begin
    ModuleCandidate := ReadModuleCandidate(host, arena, path, false);
end;

{ The caller supplies whether the file is already known to exist. Invalid
  descriptors still take precedence over lower-priority script files. }
function TryModulePath(var host : TAshHost; var arena : TAshArena; path, folderVersion : PChar; descriptorsOnly, knownPresent : Boolean; var first, last : PAshModuleCandidate) : Boolean;
var
    candidate : PAshModuleCandidate;
    existing  : PAshModuleCandidate;
    kind      : TAshDirectoryKind;
    size      : uint32;
    text      : TAshText;

begin
    existing := first;
    while existing <> nil do begin
        if SameName(existing^.Path, path) then exit(true);
        existing := existing^.Next;
    end;
    candidate := ReadModuleCandidate(host, arena, path, descriptorsOnly);
    if candidate = nil then begin
        if knownPresent then exit(true);
        if host.ItemInfo <> nil then exit(host.ItemInfo(host.Context, path, kind, size) and (kind <> adDirectory));
        TryModulePath := false;
        if host.LoadText <> nil then begin
            text.Data := nil;
            text.Length := 0;
            TryModulePath := host.LoadText(host.Context, path, arena, text);
            ArenaFree(arena, text.Data);
        end;
        exit;
    end;
    if (folderVersion <> nil) and (CompareModuleVersions(candidate^.Version, folderVersion) <> 0) then begin
        FreeModuleCandidates(arena, candidate);
        exit(true);
    end;
    { Also compare normalized paths when a search root contains dot segments. }
    existing := first;
    while existing <> nil do begin
        if SameName(existing^.Path, candidate^.Path) then begin
            FreeModuleCandidates(arena, candidate);
            exit(true);
        end;
        existing := existing^.Next;
    end;
    if last = nil then first := candidate else last^.Next := candidate;
    last := candidate;
    TryModulePath := true;
end;

function TryModuleFile(var host : TAshHost; var arena : TAshArena; directory, name, extension, folderVersion : PChar; descriptorsOnly : Boolean; var first, last : PAshModuleCandidate) : Boolean;
var
    filename : PChar;
    path     : PChar;

begin
    TryModuleFile := false;
    filename := JoinText(arena, name, extension, #0);
    if filename = nil then exit;
    path := JoinText(arena, directory, filename, '/');
    ArenaFree(arena, filename);
    if path = nil then exit;
    TryModuleFile := TryModulePath(host, arena, path, folderVersion, descriptorsOnly, false, first, last);
    ArenaFree(arena, path);
end;

function PreferredModuleFile(var listing : TAshDirectoryListing; name : PChar; descriptorsOnly : Boolean) : PAshDirectoryEntry;
var
    item       : PAshDirectoryEntry;
    priority   : uint32;
    best       : uint32;
    nameLength : uint32;
    size       : uint32;

begin
    PreferredModuleFile := nil;
    best := 5;
    nameLength := TextLength(name);
    item := listing.First;
    while item <> nil do begin
        if item^.Kind in [adFile, adLink] then begin
            priority := 5;
            size := 0;
            if HasSuffix(item^.Name, '.asd') then begin
                priority := 1;
                size := 4;
            end else if HasSuffix(item^.Name, '.psd1') then begin
                priority := 2;
                size := 5;
            end else if not descriptorsOnly then begin
                if HasSuffix(item^.Name, '.asm') then begin
                    priority := 3;
                    size := 4;
                end else if HasSuffix(item^.Name, '.psm1') then begin
                    priority := 4;
                    size := 5;
                end;
            end;
            if (priority < best) and (TextLength(item^.Name) = nameLength + size) and StartsWithName(item^.Name, name, nameLength) then begin
                PreferredModuleFile := item;
                best := priority;
            end;
        end;
        item := item^.Next;
    end;
end;

procedure AddListedModule(var host : TAshHost; var arena : TAshArena; directory, filename : PChar; descriptorsOnly : Boolean; var first, last : PAshModuleCandidate);
var
    path : PChar;

begin
    path := JoinText(arena, directory, filename, '/');
    if path = nil then exit;
    TryModulePath(host, arena, path, nil, descriptorsOnly, true, first, last);
    ArenaFree(arena, path);
end;

procedure DiscoverFolder(var host : TAshHost; var arena : TAshArena; directory, name : PChar; descriptorsOnly : Boolean; var first, last : PAshModuleCandidate);
var
    listing   : TAshDirectoryListing;
    item      : PAshDirectoryEntry;
    preferred : PAshDirectoryEntry;
    path      : PChar;

begin
    if not host.ListItems(host.Context, directory, arena, listing) then begin
        { Allow direct discovery on hosts which cannot enumerate this folder. }
        if not TryModuleFile(host, arena, directory, name, '.asd', nil, descriptorsOnly, first, last) and
           not TryModuleFile(host, arena, directory, name, '.psd1', nil, descriptorsOnly, first, last) and not descriptorsOnly then
            if not TryModuleFile(host, arena, directory, name, '.asm', nil, false, first, last) then
                TryModuleFile(host, arena, directory, name, '.psm1', nil, false, first, last);
        exit;
    end;
    preferred := PreferredModuleFile(listing, name, descriptorsOnly);
    if preferred <> nil then AddListedModule(host, arena, directory, preferred^.Name, descriptorsOnly, first, last);
    item := listing.First;
    while item <> nil do begin
        if (item^.Kind = adDirectory) and ValidModuleVersion(item^.Name) then begin
            path := JoinText(arena, directory, item^.Name, '/');
            if path <> nil then begin
                if not TryModuleFile(host, arena, path, name, '.asd', item^.Name, descriptorsOnly, first, last) then
                    TryModuleFile(host, arena, path, name, '.psd1', item^.Name, descriptorsOnly, first, last);
                ArenaFree(arena, path);
            end;
        end;
        item := item^.Next;
    end;
    FreeAshDirectoryListing(arena, listing);
end;

function DiscoverModuleDirectory(var host : TAshHost; var arena : TAshArena; directory : PChar; var name : PChar; var first : PAshModuleCandidate) : Boolean;
var
    path    : PChar;
    parent  : PChar;
    leaf    : PChar;
    length  : uint32;
    last    : PAshModuleCandidate;

begin
    first := nil;
    last := nil;
    name := nil;
    if host.ListItems = nil then exit(false);
    path := AbsolutePath(host, arena, directory);
    if path = nil then exit(false);
    leaf := LeafName(path);
    if ValidModuleVersion(leaf) then begin
        length := PtrUInt(leaf) - PtrUInt(path);
        if length > 1 then dec(length);
        parent := CopySpan(arena, path, length);
        if parent <> nil then begin
            name := BaseModuleName(arena, parent);
            ArenaFree(arena, parent);
        end;
        if name <> nil then
            if not TryModuleFile(host, arena, path, name, '.asd', leaf, false, first, last) then
                TryModuleFile(host, arena, path, name, '.psd1', leaf, false, first, last);
    end else begin
        name := BaseModuleName(arena, path);
        if name <> nil then DiscoverFolder(host, arena, path, name, false, first, last);
    end;
    ArenaFree(arena, path);
    DiscoverModuleDirectory := name <> nil;
end;

function DiscoverModulesInternal(var host : TAshHost; var arena : TAshArena; filter : PChar; descriptorsOnly : Boolean; var first : PAshModuleCandidate) : Boolean;
var
    environment : TAshText;
    cursor      : PChar;
    start       : PChar;
    root        : PChar;
    path        : PChar;
    name        : PChar;
    item        : PAshDirectoryEntry;
    listing     : TAshDirectoryListing;
    last        : PAshModuleCandidate;

begin
    first := nil;
    last := nil;
    if (host.LoadEnvironment = nil) or (host.ListItems = nil) then exit(true);
    if not host.LoadEnvironment(host.Context, arena, environment) then exit(false);
    cursor := FindEnvironmentValue(environment, 'ASModulePath');
    while cursor <> nil do begin
        start := cursor;
        while not (cursor^ in [':', #0]) do inc(cursor);
        root := CopySpan(arena, start, PtrUInt(cursor) - PtrUInt(start));
        if cursor^ = #0 then cursor := nil else inc(cursor);
        if (root <> nil) and (root^ <> #0) and host.ListItems(host.Context, root, arena, listing) then begin
            item := listing.First;
            while item <> nil do begin
                if item^.Kind = adDirectory then begin
                    if (filter = nil) or MatchWildcard(item^.Name, filter) then begin
                        path := JoinText(arena, listing.Path, item^.Name, '/');
                        if path <> nil then DiscoverFolder(host, arena, path, item^.Name, descriptorsOnly, first, last);
                        ArenaFree(arena, path);
                    end;
                end else if (item^.Kind in [adFile, adLink]) and IsModulePath(item^.Name) and (not descriptorsOnly or IsDescriptorPath(item^.Name)) then begin
                    name := BaseModuleName(arena, item^.Name);
                    if (name <> nil) and ((filter = nil) or MatchWildcard(name, filter)) then begin
                        if PreferredModuleFile(listing, name, descriptorsOnly) = item then
                            AddListedModule(host, arena, listing.Path, item^.Name, descriptorsOnly, first, last);
                    end;
                    ArenaFree(arena, name);
                end;
                item := item^.Next;
            end;
            FreeAshDirectoryListing(arena, listing);
        end;
        ArenaFree(arena, root);
    end;
    ArenaFree(arena, environment.Data);
    DiscoverModulesInternal := true;
end;

function DiscoverModules(var host : TAshHost; var arena : TAshArena; filter : PChar; var first : PAshModuleCandidate) : Boolean;
begin
    DiscoverModules := DiscoverModulesInternal(host, arena, filter, false, first);
end;

function DiscoverModuleExports(var host : TAshHost; var arena : TAshArena; var first : PAshModuleCandidate) : Boolean;
begin
    DiscoverModuleExports := DiscoverModulesInternal(host, arena, nil, true, first);
end;

function SelectModule(first : PAshModuleCandidate; name : PChar; var constraint : TAshVersionConstraint) : PAshModuleCandidate;
begin
    SelectModule := nil;
    while first <> nil do begin
        if SameName(first^.Name, name) and VersionMatches(first^.Version, constraint) and
           ((SelectModule = nil) or (CompareModuleVersions(first^.Version, SelectModule^.Version) > 0)) then SelectModule := first;
        first := first^.Next;
    end;
end;

end.
