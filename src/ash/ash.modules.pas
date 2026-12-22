unit ash.modules;

interface

uses
    ash.memory,
    ash.host,
    ash.values;

type
    TAshParameterKind = (
        apkSwitch,
        apkValue,
        apkScriptBlock,
        apkRemaining,
        apkList
    );
    TAshParameterType = (
        aptAny,
        aptString,
        aptInt32,
        aptInt64,
        aptDecimal,
        aptBoolean,
        aptHashtable,
        aptPSCustomObject,
        aptByte,
        aptSByte,
        aptInt16,
        aptUInt16,
        aptUInt32,
        aptUInt64,
        aptReference,
        aptNamed
    );
    PAshParameterRule = ^TAshParameterRule;
    TAshParameterRule = record
        Next         : PAshParameterRule;
        SetName      : PChar;
        Position     : sint32;
        Mandatory    : Boolean;
        FromPipeline : Boolean;
        FromProperty : Boolean;
        Remaining    : Boolean;
    end;
    PAshParameter = ^TAshParameter;
    TAshParameter = record
        Next              : PAshParameter;
        Name              : PChar;
        Kind              : TAshParameterKind;
        Position          : sint32;
        Supported         : Boolean;
        DefaultExpression : PChar;
        ValueType         : TAshParameterType;
        NamedType         : PChar;
        DeclarationOrder  : sint32;
        IsArray           : Boolean;
        Rules             : PAshParameterRule;
        Aliases           : PAshValue;
        CommonAlias       : PChar;
        Validations       : PAshValue;
        CompletionChoices : PChar;
    end;
    PAshArgument = ^TAshArgument;
    TAshArgument = record
        Next           : PAshArgument;
        Value          : PChar;
        IsVariable     : Boolean;
        IsInteger      : Boolean;
        IsDecimal      : Boolean;
        IsScriptBlock  : Boolean;
        IsExpression   : Boolean;
        IsSplat        : Boolean;
        Expandable     : PChar;
        Resolved       : PAshValue;
        NamedToken     : Boolean;
        CommaSeparated : Boolean;
        Binding        : PAshParameter;
    end;

    TAshCommandHandler = function(context : Pointer; arguments : PAshArgument) : Boolean;
    TAshConfirmImpact = (
        aciNone,
        aciLow,
        aciMedium,
        aciHigh
    );

    PAshModule = ^TAshModule;
    PAshCommand = ^TAshCommand;
    TAshCommand = record
        Next                  : PAshCommand;
        Owner                 : PAshModule;
        Name                  : PChar;
        PublicName            : PChar;
        ForwardTarget         : PAshCommand;
        Handler               : TAshCommandHandler;
        AliasTarget           : PChar;
        BodyOffset            : uint32;
        BodyLength            : uint32;
        Parameters            : PAshParameter;
        AcceptsPipeline       : Boolean;
        HelpText              : PChar;
        HelpOwned             : Boolean;
        Exported              : Boolean;
        Unqualified           : Boolean;
        Advanced              : Boolean;
        SupportsShouldProcess : Boolean;
        ConfirmImpact         : TAshConfirmImpact;
        Positional            : Boolean;
        DefaultSet            : PChar;
        ParameterSets         : PAshValue;
        NamedBlocks           : Boolean;
        BeginOffset           : uint32;
        BeginLength           : uint32;
        ProcessOffset         : uint32;
        ProcessLength         : uint32;
        HasProcess            : Boolean;
        EndOffset             : uint32;
        EndLength             : uint32;
    end;

    TAshModule = record
        Next           : PAshModule;
        Name           : PChar;
        Commands       : PAshCommand;
        Source         : TAshText;
        ScopeOwner     : Pointer;
        ScopeDepth     : uint32;
        PrivateScope   : Pointer;
        HelpText       : PChar;
        HelpOwned      : Boolean;
        ExportPatterns : PAshValue;
        AliasPatterns  : PAshValue;
        VariablePatterns : PAshValue;
        ExportExplicit : Boolean;
        ExportedVariables : PAshValue;
        NestedOwner    : PAshModule;
        Path           : PChar;
        RootPath       : PChar;
        Version        : PChar;
        Descriptor     : PAshValue;
        Dependencies   : PAshValue;
        Loading        : Boolean;
    end;

    TAshModules = record
        First : PAshModule;
    end;

function CreateModule(var arena : TAshArena; name : PChar) : PAshModule;
function AddNativeCommand(var arena : TAshArena; ownerModule : PAshModule; name : PChar; handler : TAshCommandHandler; acceptsPipeline : Boolean) : Boolean;
function AddScriptCommand(var arena : TAshArena; ownerModule : PAshModule; name : PChar; offset, length : uint32) : Boolean;
function SetAlias(var arena : TAshArena; ownerModule : PAshModule; name, target : PChar) : Boolean;
procedure PublishModule(var modules : TAshModules; ownerModule : PAshModule);
procedure UnpublishModule(var modules : TAshModules; ownerModule : PAshModule);
function AttachScriptCommand(ownerModule, temporary : PAshModule; offset : uint32) : Boolean;
function FindModuleCommand(ownerModule : PAshModule; name : PChar) : PAshCommand;
function PublishedCommandName(command : PAshCommand) : PChar;
function PublishedAliasTarget(command : PAshCommand) : PChar;
function FindPublishedCommand(ownerModule : PAshModule; name : PChar) : PAshCommand;
function EffectiveCommand(command : PAshCommand) : PAshCommand;
function AddForwardCommand(var arena : TAshArena; owner : PAshModule; target : PAshCommand) : Boolean;
procedure PublishScopedFunction(var arena : TAshArena; var modules : TAshModules; ownerModule : PAshModule; scope : Pointer; scopeDepth : uint32);
procedure FreeScopedModules(var arena : TAshArena; var modules : TAshModules; scope : Pointer);
function FindModule(var modules : TAshModules; name : PChar) : PAshModule;
function FindCommand(var modules : TAshModules; name : PChar) : PAshCommand;
function QualifiedCommand(var modules : TAshModules; name : PChar; var qualified : Boolean) : PAshCommand;
function AddParameter(var arena : TAshArena; ownerModule : PAshModule; commandName, name : PChar; kind : TAshParameterKind; position : sint32; supported : Boolean) : Boolean;
function AddScriptParameter(var arena : TAshArena; ownerModule : PAshModule; commandName, name, defaultExpression : PChar; position : sint32; kind : TAshParameterKind; valueType : TAshParameterType) : Boolean;
function ParseParameterType(name : PChar; var valueType : TAshParameterType) : Boolean;
function AddCommonParameters(var arena : TAshArena; command : PAshCommand) : Boolean;
function AddShouldProcessParameters(var arena : TAshArena; command : PAshCommand) : Boolean;
function ParseConfirmImpact(value : PChar; var impact : TAshConfirmImpact) : Boolean;
function FindParameter(command : PAshCommand; name : PChar) : PAshParameter;
function ParameterRule(parameter : PAshParameter; setName : PChar) : PAshParameterRule;
function BoundArgument(arguments : PAshArgument; name : PChar) : PAshArgument;
function CompleteParameter(command : PAshCommand; prefix : PChar; length, maxLength : uint32; previous : PChar; reverse : Boolean) : PChar;
function CompleteCommand(var modules : TAshModules; prefix : PChar; length, maxLength : uint32; previous : PChar; reverse : Boolean) : PChar;
function CompleteWithExecutables(var modules : TAshModules; executables : PAshDirectoryEntry; prefix : PChar; length, maxLength : uint32; previous : PChar; reverse : Boolean) : PChar;
function CompleteWithModuleExports(var modules : TAshModules; moduleExports : PAshValue; executables : PAshDirectoryEntry; prefix : PChar; length, maxLength : uint32; previous : PChar; reverse : Boolean) : PChar;
procedure FreeModule(var arena : TAshArena; ownerModule : PAshModule);
procedure FreeModules(var arena : TAshArena; var modules : TAshModules);

implementation

uses
    ash.strings;

function ParseParameterType(name : PChar; var valueType : TAshParameterType) : Boolean;
begin
    if StartsWithName(name, 'System.', 7) then name := @name[7];
    if SameName(name, 'string') then valueType := aptString
    else if SameName(name, 'int') or SameName(name, 'int32') then valueType := aptInt32
    else if SameName(name, 'long') or SameName(name, 'int64') then valueType := aptInt64
    else if SameName(name, 'byte') then valueType := aptByte
    else if SameName(name, 'sbyte') then valueType := aptSByte
    else if SameName(name, 'short') or SameName(name, 'int16') then valueType := aptInt16
    else if SameName(name, 'ushort') or SameName(name, 'uint16') then valueType := aptUInt16
    else if SameName(name, 'uint') or SameName(name, 'uint32') then valueType := aptUInt32
    else if SameName(name, 'ulong') or SameName(name, 'uint64') then valueType := aptUInt64
    else if SameName(name, 'decimal') or SameName(name, 'double') or SameName(name, 'float') or SameName(name, 'single') then valueType := aptDecimal
    else if SameName(name, 'bool') or SameName(name, 'boolean') then valueType := aptBoolean
    else if SameName(name, 'hashtable') or SameName(name, 'Collections.Hashtable') then valueType := aptHashtable
    else if SameName(name, 'PSCustomObject') or SameName(name, 'Management.Automation.PSCustomObject') then valueType := aptPSCustomObject
    else if SameName(name, 'ref') or SameName(name, 'Management.Automation.PSReference') then valueType := aptReference
    else if SameName(name, 'object') then valueType := aptAny
    else exit(false);
    ParseParameterType := true;
end;

function CreateModule(var arena : TAshArena; name : PChar) : PAshModule;
var
    item : PAshModule;

begin
    CreateModule := nil;
    if (name = nil) or (name^ = #0) then exit;
    item := PAshModule(ArenaAlloc(arena, SizeOf(TAshModule)));
    if item = nil then exit;
    item^.Name := CopySpan(arena, name, TextLength(name));
    if item^.Name = nil then begin
        ArenaFree(arena, item);
        exit;
    end;
    item^.Next := nil;
    item^.Commands := nil;
    item^.Source.Data := nil;
    item^.Source.Length := 0;
    item^.ScopeOwner := nil;
    item^.ScopeDepth := 0;
    item^.PrivateScope := nil;
    item^.HelpText := nil;
    item^.HelpOwned := false;
    item^.ExportPatterns := nil;
    item^.AliasPatterns := nil;
    item^.VariablePatterns := nil;
    item^.ExportExplicit := false;
    item^.ExportedVariables := nil;
    item^.NestedOwner := nil;
    item^.Path := nil;
    item^.RootPath := nil;
    item^.Version := nil;
    item^.Descriptor := nil;
    item^.Dependencies := nil;
    item^.Loading := false;
    CreateModule := item;
end;

function FindExport(ownerModule : PAshModule; name : PChar) : PAshCommand;
var
    command : PAshCommand;

begin
    FindExport := nil;
    if ownerModule = nil then exit;
    command := ownerModule^.Commands;
    while command <> nil do begin
        if SameName(command^.Name, name) then exit(command);
        command := command^.Next;
    end;
end;

function FindModuleCommand(ownerModule : PAshModule; name : PChar) : PAshCommand;
begin
    FindModuleCommand := FindExport(ownerModule, name);
end;

function AddCommand(var arena : TAshArena; ownerModule : PAshModule; name : PChar) : PAshCommand;
var
    command : PAshCommand;

begin
    AddCommand := nil;
    if (ownerModule = nil) or (name = nil) or (name^ = #0) then exit;
    if FindExport(ownerModule, name) <> nil then exit;
    command := PAshCommand(ArenaAlloc(arena, SizeOf(TAshCommand)));
    if command = nil then exit;
    command^.Name := CopySpan(arena, name, TextLength(name));
    if command^.Name = nil then begin
        ArenaFree(arena, command);
        exit;
    end;
    command^.Owner := ownerModule;
    command^.PublicName := nil;
    command^.ForwardTarget := nil;
    command^.Handler := nil;
    command^.AliasTarget := nil;
    command^.BodyOffset := 0;
    command^.BodyLength := 0;
    command^.Parameters := nil;
    command^.AcceptsPipeline := false;
    command^.HelpText := nil;
    command^.HelpOwned := false;
    command^.Exported := true;
    command^.Unqualified := true;
    command^.Advanced := false;
    command^.SupportsShouldProcess := false;
    command^.ConfirmImpact := aciMedium;
    command^.Positional := true;
    command^.DefaultSet := nil;
    command^.ParameterSets := nil;
    command^.NamedBlocks := false;
    command^.BeginOffset := 0;
    command^.BeginLength := 0;
    command^.ProcessOffset := 0;
    command^.ProcessLength := 0;
    command^.HasProcess := false;
    command^.EndOffset := 0;
    command^.EndLength := 0;
    command^.Next := ownerModule^.Commands;
    ownerModule^.Commands := command;
    AddCommand := command;
end;

function AddNativeCommand(var arena : TAshArena; ownerModule : PAshModule; name : PChar; handler : TAshCommandHandler; acceptsPipeline : Boolean) : Boolean;
var
    command : PAshCommand;

begin
    AddNativeCommand := false;
    if handler = nil then exit;
    command := AddCommand(arena, ownerModule, name);
    if command = nil then exit;
    command^.Handler := handler;
    command^.AcceptsPipeline := acceptsPipeline;
    AddNativeCommand := true;
end;

function AddScriptCommand(var arena : TAshArena; ownerModule : PAshModule; name : PChar; offset, length : uint32) : Boolean;
var
    command : PAshCommand;

begin
    AddScriptCommand := false;
    if (ownerModule = nil) or (ownerModule^.Source.Data = nil) then exit;
    if offset > ownerModule^.Source.Length then exit;
    if length > ownerModule^.Source.Length - offset then exit;
    command := AddCommand(arena, ownerModule, name);
    if command = nil then exit;
    command^.BodyOffset := offset;
    command^.BodyLength := length;
    AddScriptCommand := true;
end;

function PublishedCommandName(command : PAshCommand) : PChar;
begin
    if command = nil then exit(nil);
    if command^.PublicName <> nil then exit(command^.PublicName);
    PublishedCommandName := command^.Name;
end;

function PublishedAliasTarget(command : PAshCommand) : PChar;
var
    target : PAshCommand;

begin
    if (command = nil) or (command^.AliasTarget = nil) then exit(nil);
    target := FindModuleCommand(command^.Owner, command^.AliasTarget);
    if (target <> nil) and target^.Exported and target^.Unqualified then exit(PublishedCommandName(target));
    PublishedAliasTarget := command^.AliasTarget;
end;

function FindPublishedCommand(ownerModule : PAshModule; name : PChar) : PAshCommand;
var
    command : PAshCommand;

begin
    if (ownerModule = nil) or (ownerModule^.NestedOwner <> nil) then exit(nil);
    command := ownerModule^.Commands;
    while command <> nil do begin
        if command^.Exported and command^.Unqualified and SameName(PublishedCommandName(command), name) then exit(command);
        command := command^.Next;
    end;
    FindPublishedCommand := nil;
end;

function EffectiveCommand(command : PAshCommand) : PAshCommand;
begin
    while (command <> nil) and (command^.ForwardTarget <> nil) do command := command^.ForwardTarget;
    EffectiveCommand := command;
end;

function AddForwardCommand(var arena : TAshArena; owner : PAshModule; target : PAshCommand) : Boolean;
var
    command : PAshCommand;
    name    : PChar;
    next    : PAshCommand;
    aliasText : PChar;

begin
    if FindExport(owner, target^.Name) <> nil then exit(true);
    aliasText := nil;
    if target^.AliasTarget <> nil then begin
        aliasText := CopySpan(arena, target^.AliasTarget, TextLength(target^.AliasTarget));
        if aliasText = nil then exit(false);
    end;
    command := AddCommand(arena, owner, target^.Name);
    if command = nil then begin
        ArenaFree(arena, aliasText);
        exit(false);
    end;
    name := command^.Name;
    next := command^.Next;
    command^ := target^;
    command^.Name := name;
    command^.Next := next;
    command^.Owner := owner;
    command^.ForwardTarget := target;
    command^.PublicName := nil;
    command^.AliasTarget := aliasText;
    command^.HelpOwned := false;
    command^.Unqualified := true;
    AddForwardCommand := true;
end;

function SetAlias(var arena : TAshArena; ownerModule : PAshModule; name, target : PChar) : Boolean;
var
    command : PAshCommand;
    copy    : PChar;

begin
    SetAlias := false;
    if (ownerModule = nil) or (name = nil) or (target = nil) then exit;
    if (name^ = #0) or (target^ = #0) then exit;
    command := FindExport(ownerModule, name);
    if (command <> nil) and ((command^.AliasTarget = nil) or (command^.ForwardTarget <> nil)) then exit;
    copy := CopySpan(arena, target, TextLength(target));
    if copy = nil then exit;
    if command = nil then command := AddCommand(arena, ownerModule, name);
    if command = nil then begin
        ArenaFree(arena, copy);
        exit;
    end;
    ArenaFree(arena, command^.AliasTarget);
    command^.AliasTarget := copy;
    SetAlias := true;
end;

procedure PublishModule(var modules : TAshModules; ownerModule : PAshModule);
begin
    ownerModule^.Next := modules.First;
    modules.First := ownerModule;
end;

procedure UnpublishModule(var modules : TAshModules; ownerModule : PAshModule);
var
    current  : PAshModule;
    previous : PAshModule;

begin
    previous := nil;
    current := modules.First;
    while current <> nil do begin
        if current = ownerModule then begin
            if previous = nil then modules.First := current^.Next else previous^.Next := current^.Next;
            current^.Next := nil;
            exit;
        end;
        previous := current;
        current := current^.Next;
    end;
end;

function AttachScriptCommand(ownerModule, temporary : PAshModule; offset : uint32) : Boolean;
var
    command : PAshCommand;

begin
    AttachScriptCommand := false;
    command := temporary^.Commands;
    if (command = nil) or (command^.Next <> nil) or (FindExport(ownerModule, command^.Name) <> nil) then exit;
    if offset > ownerModule^.Source.Length then exit;
    if command^.BodyOffset > ownerModule^.Source.Length - offset then exit;
    inc(offset, command^.BodyOffset);
    if command^.BodyLength > ownerModule^.Source.Length - offset then exit;
    temporary^.Commands := nil;
    command^.Owner := ownerModule;
    command^.BodyOffset := offset;
    command^.Next := ownerModule^.Commands;
    ownerModule^.Commands := command;
    AttachScriptCommand := true;
end;

procedure PublishScopedFunction(var arena : TAshArena; var modules : TAshModules; ownerModule : PAshModule; scope : Pointer; scopeDepth : uint32);
var
    current  : PAshModule;
    previous : PAshModule;

begin
    current := modules.First;
    previous := nil;
    while current <> nil do begin
        if (current^.ScopeOwner = scope) and (FindExport(current, ownerModule^.Commands^.Name) <> nil) then begin
            if previous = nil then modules.First := current^.Next else previous^.Next := current^.Next;
            FreeModule(arena, current);
            break;
        end;
        previous := current;
        current := current^.Next;
    end;
    ownerModule^.ScopeOwner := scope;
    ownerModule^.ScopeDepth := scopeDepth;
    PublishModule(modules, ownerModule);
end;

procedure FreeScopedModules(var arena : TAshArena; var modules : TAshModules; scope : Pointer);
var
    current  : PAshModule;
    previous : PAshModule;
    next     : PAshModule;

begin
    current := modules.First;
    previous := nil;
    while current <> nil do begin
        next := current^.Next;
        if current^.ScopeOwner = scope then begin
            if previous = nil then modules.First := next else previous^.Next := next;
            FreeModule(arena, current);
        end else previous := current;
        current := next;
    end;
end;

function FindModule(var modules : TAshModules; name : PChar) : PAshModule;
var
    ownerModule : PAshModule;

begin
    FindModule := nil;
    ownerModule := modules.First;
    while ownerModule <> nil do begin
        if (ownerModule^.ScopeOwner = nil) and (ownerModule^.NestedOwner = nil) and (SameName(ownerModule^.Name, name) or
           ((ownerModule^.Path <> nil) and SameName(ownerModule^.Path, name)) or
           ((ownerModule^.RootPath <> nil) and SameName(ownerModule^.RootPath, name))) then exit(ownerModule);
        ownerModule := ownerModule^.Next;
    end;
end;

function QualifiedCommand(var modules : TAshModules; name : PChar; var qualified : Boolean) : PAshCommand;
var
    ownerModule : PAshModule;
    command     : PAshCommand;
    length      : uint32;

begin
    QualifiedCommand := nil;
    qualified := false;
    if name = nil then exit;
    length := 0;
    while not (name[length] in [#0, '\']) do inc(length);
    if name[length] <> '\' then exit;
    qualified := true;
    if (length = 0) or (name[length + 1] = #0) then exit;
    ownerModule := modules.First;
    while ownerModule <> nil do begin
        if (ownerModule^.ScopeOwner = nil) and (ownerModule^.NestedOwner = nil) and (TextLength(ownerModule^.Name) = length) and StartsWithName(name, ownerModule^.Name, length) then begin
            command := FindModuleCommand(ownerModule, @name[length + 1]);
            if command = nil then command := FindPublishedCommand(ownerModule, @name[length + 1]);
            if (command <> nil) and command^.Exported then exit(command);
            exit;
        end;
        ownerModule := ownerModule^.Next;
    end;
end;

function FindCommand(var modules : TAshModules; name : PChar) : PAshCommand;
var
    ownerModule : PAshModule;
    command     : PAshCommand;
    qualified   : Boolean;

begin
    FindCommand := QualifiedCommand(modules, name, qualified);
    if qualified then exit;
    ownerModule := modules.First;
    while ownerModule <> nil do begin
        command := FindPublishedCommand(ownerModule, name);
        if (command <> nil) and command^.Exported and command^.Unqualified then begin
            if command^.AliasTarget <> nil then exit(command);
            if FindCommand = nil then FindCommand := command
            else if (command^.Handler = nil) and ((FindCommand^.Handler <> nil) or (command^.Owner^.ScopeDepth > FindCommand^.Owner^.ScopeDepth)) then FindCommand := command;
        end;
        ownerModule := ownerModule^.Next;
    end;
end;

function ComesBefore(first, second : PChar; reverse : Boolean) : Boolean;
begin
    if second = nil then exit(true);
    if reverse then exit(CompareNames(first, second) > 0);
    ComesBefore := CompareNames(first, second) < 0;
end;

function AddParameter(var arena : TAshArena; ownerModule : PAshModule; commandName, name : PChar; kind : TAshParameterKind; position : sint32; supported : Boolean) : Boolean;
var
    command : PAshCommand;
    item    : PAshParameter;

begin
    AddParameter := false;
    command := FindExport(ownerModule, commandName);
    if command = nil then exit;
    item := PAshParameter(ArenaAlloc(arena, SizeOf(TAshParameter)));
    if item = nil then exit;
    item^.Name := CopySpan(arena, name, TextLength(name));
    if item^.Name = nil then begin
        ArenaFree(arena, item);
        exit;
    end;
    item^.Kind := kind;
    item^.Position := position;
    item^.Supported := supported;
    item^.DefaultExpression := nil;
    item^.ValueType := aptAny;
    item^.NamedType := nil;
    item^.DeclarationOrder := -1;
    item^.IsArray := false;
    item^.Rules := nil;
    item^.Aliases := nil;
    item^.CommonAlias := nil;
    item^.Validations := nil;
    item^.CompletionChoices := nil;
    item^.Next := command^.Parameters;
    command^.Parameters := item;
    AddParameter := true;
end;

function AddScriptParameter(var arena : TAshArena; ownerModule : PAshModule; commandName, name, defaultExpression : PChar; position : sint32; kind : TAshParameterKind; valueType : TAshParameterType) : Boolean;
var
    command : PAshCommand;
    item    : PAshParameter;
    copy    : PChar;

begin
    AddScriptParameter := false;
    command := FindExport(ownerModule, commandName);
    if command = nil then exit;
    item := command^.Parameters;
    while item <> nil do begin
        if SameName(item^.Name, name) then exit;
        item := item^.Next;
    end;
    copy := nil;
    if defaultExpression <> nil then begin
        copy := CopySpan(arena, defaultExpression, TextLength(defaultExpression));
        if copy = nil then exit;
    end;
    if not AddParameter(arena, ownerModule, commandName, name, kind, position, true) then begin
        ArenaFree(arena, copy);
        exit;
    end;
    command^.Parameters^.DefaultExpression := copy;
    command^.Parameters^.ValueType := valueType;
    command^.Parameters^.DeclarationOrder := position;
    AddScriptParameter := true;
end;

function AddCommonParameters(var arena : TAshArena; command : PAshCommand) : Boolean;
const
    NAMES : array[0..11] of PChar = ('-Debug', '-ErrorAction', '-ErrorVariable', '-InformationAction', '-InformationVariable', '-OutBuffer', '-OutVariable', '-PipelineVariable', '-ProgressAction', '-Verbose', '-WarningAction', '-WarningVariable');
    ALIASES : array[0..11] of PChar = ('-db', '-ea', '-ev', '-infa', '-iv', '-ob', '-ov', '-pv', '-proga', '-vb', '-wa', '-wv');
var
    index     : uint32;
    parameter : PAshParameter;
    kind      : TAshParameterKind;
    supported : Boolean;

begin
    AddCommonParameters := false;
    for index := 0 to High(NAMES) do begin
        parameter := command^.Parameters;
        while parameter <> nil do begin
            if SameName(parameter^.Name, NAMES[index]) or SameName(parameter^.Name, ALIASES[index]) then exit;
            parameter := parameter^.Next;
        end;
        kind := apkValue;
        if (index = 0) or (index = 9) then kind := apkSwitch;
        supported := not (index in [5, 7, 8]);
        if not AddParameter(arena, command^.Owner, command^.Name, NAMES[index], kind, -1, supported) then exit;
        parameter := command^.Parameters;
        if kind = apkSwitch then parameter^.ValueType := aptBoolean else parameter^.ValueType := aptString;
        parameter^.CommonAlias := ALIASES[index];
        if index in [1, 3, 10] then
            parameter^.CompletionChoices := 'Continue'#0'SilentlyContinue'#0'Ignore'#0'Stop'#0#0;
    end;
    AddCommonParameters := true;
end;

function AddShouldProcessParameters(var arena : TAshArena; command : PAshCommand) : Boolean;
var
    parameter : PAshParameter;

begin
    AddShouldProcessParameters := false;
    if command = nil then exit;
    parameter := command^.Parameters;
    while parameter <> nil do begin
        if SameName(parameter^.Name, '-WhatIf') or SameName(parameter^.Name, '-Confirm') or
           SameName(parameter^.Name, '-wi') or SameName(parameter^.Name, '-cf') then exit;
        parameter := parameter^.Next;
    end;
    if not AddParameter(arena, command^.Owner, command^.Name, '-WhatIf', apkSwitch, -1, true) then exit;
    command^.Parameters^.CommonAlias := '-wi';
    command^.Parameters^.ValueType := aptBoolean;
    if not AddParameter(arena, command^.Owner, command^.Name, '-Confirm', apkSwitch, -1, true) then exit;
    command^.Parameters^.CommonAlias := '-cf';
    command^.Parameters^.ValueType := aptBoolean;
    command^.SupportsShouldProcess := true;
    AddShouldProcessParameters := true;
end;

function ParseConfirmImpact(value : PChar; var impact : TAshConfirmImpact) : Boolean;
begin
    ParseConfirmImpact := true;
    if SameName(value, 'None') or SameName(value, '0') then impact := aciNone
    else if SameName(value, 'Low') or SameName(value, '1') then impact := aciLow
    else if SameName(value, 'Medium') or SameName(value, '2') then impact := aciMedium
    else if SameName(value, 'High') or SameName(value, '3') then impact := aciHigh
    else ParseConfirmImpact := false;
end;

function ParameterRule(parameter : PAshParameter; setName : PChar) : PAshParameterRule;
var
    rule : PAshParameterRule;

begin
    ParameterRule := nil;
    rule := parameter^.Rules;
    while rule <> nil do begin
        if rule^.SetName = nil then ParameterRule := rule
        else if (setName <> nil) and SameName(rule^.SetName, setName) then exit(rule);
        rule := rule^.Next;
    end;
end;

function FindParameter(command : PAshCommand; name : PChar) : PAshParameter;
var
    item      : PAshParameter;
    match     : PAshParameter;
    ambiguous : Boolean;
    aliasItem : PAshValueItem;
    prefix    : Boolean;

begin
    FindParameter := nil;
    if command = nil then exit;
    match := nil;
    ambiguous := false;
    item := command^.Parameters;
    while item <> nil do begin
        if SameName(item^.Name, name) then exit(item);
        prefix := StartsWithName(item^.Name, name, TextLength(name));
        if item^.CommonAlias <> nil then begin
            if SameName(item^.CommonAlias, name) then exit(item);
            if StartsWithName(item^.CommonAlias, name, TextLength(name)) then prefix := true;
        end;
        if item^.Aliases <> nil then begin
            aliasItem := item^.Aliases^.First;
            while aliasItem <> nil do begin
                if SameName(aliasItem^.Value^.Text, name) then exit(item);
                if StartsWithName(aliasItem^.Value^.Text, name, TextLength(name)) then prefix := true;
                aliasItem := aliasItem^.Next;
            end;
        end;
        if prefix then begin
            if match <> nil then ambiguous := true;
            match := item;
        end;
        item := item^.Next;
    end;
    if not ambiguous then FindParameter := match;
end;

function BoundArgument(arguments : PAshArgument; name : PChar) : PAshArgument;
begin
    BoundArgument := nil;
    while arguments <> nil do begin
        if (arguments^.Binding <> nil) and SameName(arguments^.Binding^.Name, name) and
           (not arguments^.NamedToken or (arguments^.Binding^.Kind = apkSwitch)) then exit(arguments);
        arguments := arguments^.Next;
    end;
end;

procedure ConsiderCompletion(name, prefix : PChar; length, maxLength : uint32; previous : PChar; reverse : Boolean; var first, following : PChar);
begin
    if StartsWithName(name, prefix, length) and (TextLength(name) <= maxLength) then begin
        if ComesBefore(name, first, reverse) then first := name;
        if (previous = nil) or ComesBefore(previous, name, reverse) then begin
            if ComesBefore(name, following, reverse) then following := name;
        end;
    end;
end;

function CompleteParameter(command : PAshCommand; prefix : PChar; length, maxLength : uint32; previous : PChar; reverse : Boolean) : PChar;
var
    item      : PAshParameter;
    first     : PChar;
    following : PChar;
    aliasItem : PAshValueItem;

begin
    CompleteParameter := nil;
    if command = nil then exit;
    first := nil;
    following := nil;
    item := command^.Parameters;
    while item <> nil do begin
        if item^.Supported then begin
            ConsiderCompletion(item^.Name, prefix, length, maxLength, previous, reverse, first, following);
            if item^.CommonAlias <> nil then ConsiderCompletion(item^.CommonAlias, prefix, length, maxLength, previous, reverse, first, following);
            if item^.Aliases <> nil then begin
                aliasItem := item^.Aliases^.First;
                while aliasItem <> nil do begin
                    ConsiderCompletion(aliasItem^.Value^.Text, prefix, length, maxLength, previous, reverse, first, following);
                    aliasItem := aliasItem^.Next;
                end;
            end;
        end;
        item := item^.Next;
    end;
    if following <> nil then exit(following);
    CompleteParameter := first;
end;

function CompleteCommand(var modules : TAshModules; prefix : PChar; length, maxLength : uint32; previous : PChar; reverse : Boolean) : PChar;
begin
    CompleteCommand := CompleteWithExecutables(modules, nil, prefix, length, maxLength, previous, reverse);
end;

function CompleteWithExecutables(var modules : TAshModules; executables : PAshDirectoryEntry; prefix : PChar; length, maxLength : uint32; previous : PChar; reverse : Boolean) : PChar;
begin
    CompleteWithExecutables := CompleteWithModuleExports(modules, nil, executables, prefix, length, maxLength, previous, reverse);
end;

function CompleteWithModuleExports(var modules : TAshModules; moduleExports : PAshValue; executables : PAshDirectoryEntry; prefix : PChar; length, maxLength : uint32; previous : PChar; reverse : Boolean) : PChar;
var
    ownerModule : PAshModule;
    command     : PAshCommand;
    moduleEntry : PAshProperty;
    item        : PAshValueItem;
    first       : PChar;
    following   : PChar;

begin
    first := nil;
    following := nil;
    ownerModule := modules.First;
    while ownerModule <> nil do begin
        command := ownerModule^.Commands;
        while command <> nil do begin
            if (ownerModule^.NestedOwner = nil) and command^.Exported and command^.Unqualified then ConsiderCompletion(PublishedCommandName(command), prefix, length, maxLength, previous, reverse, first, following);
            command := command^.Next;
        end;
        ownerModule := ownerModule^.Next;
    end;
    if moduleExports <> nil then begin
        moduleEntry := moduleExports^.Properties;
        while moduleEntry <> nil do begin
            if FindModule(modules, moduleEntry^.Name) = nil then begin
                item := moduleEntry^.Value^.First;
                while item <> nil do begin
                    ConsiderCompletion(item^.Value^.Text, prefix, length, maxLength, previous, reverse, first, following);
                    item := item^.Next;
                end;
            end;
            moduleEntry := moduleEntry^.Next;
        end;
    end;
    while executables <> nil do begin
        ConsiderCompletion(executables^.Name, prefix, length, maxLength, previous, reverse, first, following);
        executables := executables^.Next;
    end;
    if following <> nil then exit(following);
    CompleteWithModuleExports := first;
end;

procedure FreeModule(var arena : TAshArena; ownerModule : PAshModule);
var
    command   : PAshCommand;
    next      : PAshCommand;
    parameter : PAshParameter;
    rule      : PAshParameterRule;

begin
    if ownerModule = nil then exit;
    command := ownerModule^.Commands;
    while command <> nil do begin
        next := command^.Next;
        ArenaFree(arena, command^.PublicName);
        if command^.ForwardTarget <> nil then begin
            ArenaFree(arena, command^.Name);
            ArenaFree(arena, command^.AliasTarget);
            ArenaFree(arena, command);
            command := next;
            continue;
        end;
        while command^.Parameters <> nil do begin
            parameter := command^.Parameters;
            command^.Parameters := parameter^.Next;
            ArenaFree(arena, parameter^.Name);
            ArenaFree(arena, parameter^.NamedType);
            ArenaFree(arena, parameter^.DefaultExpression);
            while parameter^.Rules <> nil do begin
                rule := parameter^.Rules;
                parameter^.Rules := rule^.Next;
                ArenaFree(arena, rule^.SetName);
                ArenaFree(arena, rule);
            end;
            ReleaseValue(arena, parameter^.Aliases);
            ReleaseValue(arena, parameter^.Validations);
            ArenaFree(arena, parameter);
        end;
        ArenaFree(arena, command^.Name);
        ArenaFree(arena, command^.AliasTarget);
        ArenaFree(arena, command^.DefaultSet);
        ReleaseValue(arena, command^.ParameterSets);
        if command^.HelpOwned then ArenaFree(arena, command^.HelpText);
        ArenaFree(arena, command);
        command := next;
    end;
    ArenaFree(arena, ownerModule^.Source.Data);
    if ownerModule^.HelpOwned then ArenaFree(arena, ownerModule^.HelpText);
    ReleaseValue(arena, ownerModule^.ExportPatterns);
    ReleaseValue(arena, ownerModule^.AliasPatterns);
    ReleaseValue(arena, ownerModule^.VariablePatterns);
    ReleaseValue(arena, ownerModule^.ExportedVariables);
    ReleaseValue(arena, ownerModule^.Descriptor);
    ReleaseValue(arena, ownerModule^.Dependencies);
    ArenaFree(arena, ownerModule^.Path);
    ArenaFree(arena, ownerModule^.RootPath);
    ArenaFree(arena, ownerModule^.Version);
    ArenaFree(arena, ownerModule^.Name);
    ArenaFree(arena, ownerModule);
end;

procedure FreeModules(var arena : TAshArena; var modules : TAshModules);
var
    ownerModule : PAshModule;

begin
    while modules.First <> nil do begin
        ownerModule := modules.First;
        modules.First := ownerModule^.Next;
        FreeModule(arena, ownerModule);
    end;
end;

end.
