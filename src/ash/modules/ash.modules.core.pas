unit ash.modules.core;

interface

uses
    ash.runtime;

function RegisterCoreModule(var session : TAshSession) : Boolean;

implementation

uses
    ash.encoding,
    ash.host,
    ash.help.core,
    ash.history,
    ash.memory,
    ash.modules,
    ash.modules.help,
    ash.modules.jobs,
    ash.modules.pipeline,
    ash.modules.data,
    ash.strings,
    ash.values,
    ash.version;

type
    TParameterSpec = record
        Command   : PChar;
        Name      : PChar;
        Kind      : TAshParameterKind;
        Position  : sint32;
        Supported : Boolean;
    end;

const
    PARAMETERS : array[0..107] of TParameterSpec = (
        (Command: 'Write-Output'; Name: '-InputObject'; Kind: apkRemaining; Position: 0; Supported: true),
        (Command: 'Write-Output'; Name: '-NoEnumerate'; Kind: apkSwitch; Position: -1; Supported: true),
        (Command: 'Write-Host'; Name: '-Object'; Kind: apkRemaining; Position: 0; Supported: true),
        (Command: 'Write-Host'; Name: '-NoNewline'; Kind: apkSwitch; Position: -1; Supported: true),
        (Command: 'Write-Host'; Name: '-Separator'; Kind: apkValue; Position: -1; Supported: true),
        (Command: 'Write-Host'; Name: '-ForegroundColor'; Kind: apkValue; Position: -1; Supported: false),
        (Command: 'Write-Host'; Name: '-BackgroundColor'; Kind: apkValue; Position: -1; Supported: false),
        (Command: 'Get-Command'; Name: '-Name'; Kind: apkValue; Position: 0; Supported: true),
        (Command: 'Get-Command'; Name: '-ArgumentList'; Kind: apkValue; Position: -1; Supported: false),
        (Command: 'Get-Command'; Name: '-Verb'; Kind: apkValue; Position: -1; Supported: true),
        (Command: 'Get-Command'; Name: '-Noun'; Kind: apkValue; Position: -1; Supported: true),
        (Command: 'Get-Command'; Name: '-Module'; Kind: apkValue; Position: -1; Supported: true),
        (Command: 'Get-Command'; Name: '-FullyQualifiedModule'; Kind: apkValue; Position: -1; Supported: false),
        (Command: 'Get-Command'; Name: '-CommandType'; Kind: apkValue; Position: -1; Supported: true),
        (Command: 'Get-Command'; Name: '-TotalCount'; Kind: apkValue; Position: -1; Supported: true),
        (Command: 'Get-Command'; Name: '-Syntax'; Kind: apkSwitch; Position: -1; Supported: true),
        (Command: 'Get-Command'; Name: '-ShowCommandInfo'; Kind: apkSwitch; Position: -1; Supported: false),
        (Command: 'Get-Command'; Name: '-All'; Kind: apkSwitch; Position: -1; Supported: true),
        (Command: 'Get-Command'; Name: '-ListImported'; Kind: apkSwitch; Position: -1; Supported: true),
        (Command: 'Get-Command'; Name: '-ParameterName'; Kind: apkValue; Position: -1; Supported: true),
        (Command: 'Get-Command'; Name: '-ParameterType'; Kind: apkValue; Position: -1; Supported: false),
        (Command: 'Get-Command'; Name: '-UseFuzzyMatching'; Kind: apkSwitch; Position: -1; Supported: false),
        (Command: 'Get-Command'; Name: '-FuzzyMinimumDistance'; Kind: apkValue; Position: -1; Supported: false),
        (Command: 'Get-Command'; Name: '-UseAbbreviationExpansion'; Kind: apkSwitch; Position: -1; Supported: false),
        (Command: 'Get-Location'; Name: '-PSProvider'; Kind: apkValue; Position: -1; Supported: false),
        (Command: 'Get-Location'; Name: '-PSDrive'; Kind: apkValue; Position: -1; Supported: false),
        (Command: 'Get-Location'; Name: '-Stack'; Kind: apkSwitch; Position: -1; Supported: true),
        (Command: 'Get-Location'; Name: '-StackName'; Kind: apkValue; Position: -1; Supported: true),
        (Command: 'Set-Location'; Name: '-Path'; Kind: apkValue; Position: 0; Supported: true),
        (Command: 'Set-Location'; Name: '-LiteralPath'; Kind: apkValue; Position: -1; Supported: true),
        (Command: 'Set-Location'; Name: '-PassThru'; Kind: apkSwitch; Position: -1; Supported: true),
        (Command: 'Set-Location'; Name: '-StackName'; Kind: apkValue; Position: -1; Supported: true),
        (Command: 'Get-ChildItem'; Name: '-Path'; Kind: apkValue; Position: 0; Supported: true),
        (Command: 'Get-ChildItem'; Name: '-LiteralPath'; Kind: apkValue; Position: -1; Supported: true),
        (Command: 'Get-ChildItem'; Name: '-Filter'; Kind: apkValue; Position: 1; Supported: true),
        (Command: 'Get-ChildItem'; Name: '-Include'; Kind: apkValue; Position: -1; Supported: true),
        (Command: 'Get-ChildItem'; Name: '-Exclude'; Kind: apkValue; Position: -1; Supported: true),
        (Command: 'Get-ChildItem'; Name: '-Recurse'; Kind: apkSwitch; Position: -1; Supported: true),
        (Command: 'Get-ChildItem'; Name: '-Depth'; Kind: apkValue; Position: -1; Supported: true),
        (Command: 'Get-ChildItem'; Name: '-Force'; Kind: apkSwitch; Position: -1; Supported: false),
        (Command: 'Get-ChildItem'; Name: '-Name'; Kind: apkSwitch; Position: -1; Supported: true),
        (Command: 'Get-ChildItem'; Name: '-Directory'; Kind: apkSwitch; Position: -1; Supported: true),
        (Command: 'Get-ChildItem'; Name: '-File'; Kind: apkSwitch; Position: -1; Supported: true),
        (Command: 'Get-ChildItem'; Name: '-Attributes'; Kind: apkValue; Position: -1; Supported: false),
        (Command: 'Get-ChildItem'; Name: '-FollowSymlink'; Kind: apkSwitch; Position: -1; Supported: false),
        (Command: 'Get-ChildItem'; Name: '-Hidden'; Kind: apkSwitch; Position: -1; Supported: false),
        (Command: 'Get-ChildItem'; Name: '-ReadOnly'; Kind: apkSwitch; Position: -1; Supported: false),
        (Command: 'Get-ChildItem'; Name: '-System'; Kind: apkSwitch; Position: -1; Supported: false),
        (Command: 'Set-Alias'; Name: '-Name'; Kind: apkValue; Position: 0; Supported: true),
        (Command: 'Set-Alias'; Name: '-Value'; Kind: apkValue; Position: 1; Supported: true),
        (Command: 'Set-Alias'; Name: '-Description'; Kind: apkValue; Position: -1; Supported: false),
        (Command: 'Set-Alias'; Name: '-Option'; Kind: apkValue; Position: -1; Supported: false),
        (Command: 'Set-Alias'; Name: '-Scope'; Kind: apkValue; Position: -1; Supported: false),
        (Command: 'Set-Alias'; Name: '-Force'; Kind: apkSwitch; Position: -1; Supported: false),
        (Command: 'Set-Alias'; Name: '-PassThru'; Kind: apkSwitch; Position: -1; Supported: true),
        (Command: 'Get-Alias'; Name: '-Name'; Kind: apkValue; Position: 0; Supported: true),
        (Command: 'Get-Alias'; Name: '-Definition'; Kind: apkValue; Position: -1; Supported: true),
        (Command: 'Get-Alias'; Name: '-Exclude'; Kind: apkValue; Position: -1; Supported: true),
        (Command: 'Get-Alias'; Name: '-Scope'; Kind: apkValue; Position: -1; Supported: true),
        (Command: 'Get-History'; Name: '-Id'; Kind: apkValue; Position: 0; Supported: true),
        (Command: 'Get-History'; Name: '-Count'; Kind: apkValue; Position: -1; Supported: true),
        (Command: 'Get-Content'; Name: '-Path'; Kind: apkRemaining; Position: 0; Supported: true),
        (Command: 'Get-Content'; Name: '-LiteralPath'; Kind: apkRemaining; Position: -1; Supported: true),
        (Command: 'Get-Content'; Name: '-Raw'; Kind: apkSwitch; Position: -1; Supported: true),
        (Command: 'Get-Content'; Name: '-TotalCount'; Kind: apkValue; Position: -1; Supported: true),
        (Command: 'Get-Content'; Name: '-Head'; Kind: apkValue; Position: -1; Supported: true),
        (Command: 'Get-Content'; Name: '-First'; Kind: apkValue; Position: -1; Supported: true),
        (Command: 'Get-Content'; Name: '-Tail'; Kind: apkValue; Position: -1; Supported: true),
        (Command: 'Get-Content'; Name: '-Last'; Kind: apkValue; Position: -1; Supported: true),
        (Command: 'Get-Content'; Name: '-ReadCount'; Kind: apkValue; Position: -1; Supported: true),
        (Command: 'Get-Content'; Name: '-Delimiter'; Kind: apkValue; Position: -1; Supported: true),
        (Command: 'Get-Content'; Name: '-Encoding'; Kind: apkValue; Position: -1; Supported: true),
        (Command: 'Get-Content'; Name: '-AsByteStream'; Kind: apkSwitch; Position: -1; Supported: true),
        (Command: 'Get-Content'; Name: '-Filter'; Kind: apkValue; Position: -1; Supported: true),
        (Command: 'Get-Content'; Name: '-Include'; Kind: apkRemaining; Position: -1; Supported: true),
        (Command: 'Get-Content'; Name: '-Exclude'; Kind: apkRemaining; Position: -1; Supported: true),
        (Command: 'Get-Content'; Name: '-Force'; Kind: apkSwitch; Position: -1; Supported: false),
        (Command: 'Get-Content'; Name: '-Wait'; Kind: apkSwitch; Position: -1; Supported: true),
        (Command: 'Get-Content'; Name: '-Stream'; Kind: apkValue; Position: -1; Supported: false),
        (Command: 'Get-Content'; Name: '-Credential'; Kind: apkValue; Position: -1; Supported: false),
        (Command: 'Get-Content'; Name: '-LP'; Kind: apkRemaining; Position: -1; Supported: true),
        (Command: 'Get-Content'; Name: '-PSPath'; Kind: apkRemaining; Position: -1; Supported: true),
        (Command: 'Import-Module'; Name: '-Name'; Kind: apkList; Position: 0; Supported: true),
        (Command: 'Import-Module'; Name: '-Global'; Kind: apkSwitch; Position: -1; Supported: true),
        (Command: 'Import-Module'; Name: '-Prefix'; Kind: apkValue; Position: -1; Supported: true),
        (Command: 'Import-Module'; Name: '-Function'; Kind: apkList; Position: -1; Supported: true),
        (Command: 'Import-Module'; Name: '-Cmdlet'; Kind: apkValue; Position: -1; Supported: false),
        (Command: 'Import-Module'; Name: '-Variable'; Kind: apkList; Position: -1; Supported: true),
        (Command: 'Import-Module'; Name: '-Alias'; Kind: apkList; Position: -1; Supported: true),
        (Command: 'Import-Module'; Name: '-Force'; Kind: apkSwitch; Position: -1; Supported: true),
        (Command: 'Import-Module'; Name: '-SkipEditionCheck'; Kind: apkSwitch; Position: -1; Supported: false),
        (Command: 'Import-Module'; Name: '-PassThru'; Kind: apkSwitch; Position: -1; Supported: true),
        (Command: 'Import-Module'; Name: '-AsCustomObject'; Kind: apkSwitch; Position: -1; Supported: false),
        (Command: 'Import-Module'; Name: '-MinimumVersion'; Kind: apkValue; Position: -1; Supported: true),
        (Command: 'Import-Module'; Name: '-MaximumVersion'; Kind: apkValue; Position: -1; Supported: true),
        (Command: 'Import-Module'; Name: '-RequiredVersion'; Kind: apkValue; Position: -1; Supported: true),
        (Command: 'Import-Module'; Name: '-ArgumentList'; Kind: apkValue; Position: -1; Supported: false),
        (Command: 'Import-Module'; Name: '-DisableNameChecking'; Kind: apkSwitch; Position: -1; Supported: false),
        (Command: 'Import-Module'; Name: '-NoClobber'; Kind: apkSwitch; Position: -1; Supported: true),
        (Command: 'Import-Module'; Name: '-Scope'; Kind: apkValue; Position: -1; Supported: false),
        (Command: 'Import-Module'; Name: '-PSSession'; Kind: apkValue; Position: -1; Supported: false),
        (Command: 'Import-Module'; Name: '-CimSession'; Kind: apkValue; Position: -1; Supported: false),
        (Command: 'Import-Module'; Name: '-CimResourceUri'; Kind: apkValue; Position: -1; Supported: false),
        (Command: 'Import-Module'; Name: '-CimNamespace'; Kind: apkValue; Position: -1; Supported: false),
        (Command: 'Import-Module'; Name: '-UseWindowsPowerShell'; Kind: apkSwitch; Position: -1; Supported: false),
        (Command: 'Import-Module'; Name: '-FullyQualifiedName'; Kind: apkValue; Position: -1; Supported: false),
        (Command: 'Import-Module'; Name: '-ModuleInfo'; Kind: apkValue; Position: -1; Supported: false),
        (Command: 'Import-Module'; Name: '-Assembly'; Kind: apkValue; Position: -1; Supported: false)
    );

function RegisterParameters(var arena : TAshArena; ownerModule : PAshModule) : Boolean;
var
    index   : uint32;
    command : PAshCommand;
    parameter : PAshParameter;

begin
    RegisterParameters := false;
    for index := 0 to High(PARAMETERS) do
        if not AddParameter(arena, ownerModule, PARAMETERS[index].Command, PARAMETERS[index].Name,
            PARAMETERS[index].Kind, PARAMETERS[index].Position, PARAMETERS[index].Supported) then exit;
    command := ownerModule^.Commands;
    while command <> nil do begin
        if (command^.Handler <> nil) and not SameName(command^.Name, 'exit') and not SameName(command^.Name, 'Clear-Host') then
            if not AddCommonParameters(arena, command) then exit;
        parameter := command^.Parameters;
        while parameter <> nil do begin
            if SameName(parameter^.Name, '-Encoding') then
                parameter^.CompletionChoices := 'ascii'#0'utf8'#0'utf8BOM'#0'utf8NoBOM'#0'Unicode'#0'BigEndianUnicode'#0'utf32'#0'BigEndianUTF32'#0#0
            else if SameName(parameter^.Name, '-UseQuotes') then parameter^.CompletionChoices := 'Always'#0'AsNeeded'#0'Never'#0#0
            else if SameName(parameter^.Name, '-PathType') then parameter^.CompletionChoices := 'Any'#0'Container'#0'Leaf'#0#0
            else if SameName(parameter^.Name, '-ItemType') then parameter^.CompletionChoices := 'File'#0'Directory'#0#0
            else if SameName(parameter^.Name, '-MemberType') and SameName(command^.Name, 'Add-Member') then parameter^.CompletionChoices := 'NoteProperty'#0#0
            else if SameName(parameter^.Name, '-Scope') then begin
                if SameName(command^.Name, 'Watch-Item') then parameter^.CompletionChoices := 'Object'#0'Children'#0'Subtree'#0#0
                else parameter^.CompletionChoices := 'Local'#0'Global'#0'Script'#0#0;
            end;
            parameter := parameter^.Next;
        end;
        command := command^.Next;
    end;
    RegisterParameters := true;
end;



function EmitObject(var session : TAshSession; value : PAshValue; complete : Boolean) : Boolean;
begin
    if complete then EmitObject := EmitValue(session, value)
    else begin
        WriteError(session, 'Ash: insufficient arena memory for command results.');
        EmitObject := false;
    end;
    ReleaseValue(session.Arena^, value);
end;

function ParameterText(arguments : PAshArgument; name : PChar) : PChar;
var
    item : PAshArgument;

begin
    item := BoundArgument(arguments, name);
    if item = nil then exit(nil);
    ParameterText := item^.Value;
end;

function ReportPathError(var session : TAshSession; message, path : PChar) : Boolean;
var
    target : PAshValue;

begin
    target := nil;
    if path <> nil then target := NewText(session.Arena^, path);
    ReportPathError := ReportError(session, message, 'PathOperationFailed', 'ObjectNotFound', target, false);
    ReleaseValue(session.Arena^, target);
end;

function Matches(value, pattern : PChar) : Boolean;
begin
    Matches := (pattern = nil) or MatchWildcard(value, pattern);
end;

function CommandType(command : PAshCommand) : PChar;
begin
    if command^.AliasTarget <> nil then exit('Alias');
    if command^.Handler <> nil then exit('Cmdlet');
    CommandType := 'Function';
end;

function CmdWriteOutput(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session : PAshSession;
    noEnumerate : Boolean;

begin
    session := PAshSession(context);
    noEnumerate := BoundArgument(arguments, '-NoEnumerate') <> nil;
    if session^.PipelineInput <> nil then begin
        if BoundArgument(arguments, '-InputObject') <> nil then begin
            WriteError(session^, 'Write-Output: specify InputObject or pipeline input.');
            exit(false);
        end;
        exit(EmitValue(session^, session^.PipelineInput));
    end;
    while arguments <> nil do begin
        if not arguments^.NamedToken and (arguments^.Binding <> nil) and SameName(arguments^.Binding^.Name, '-InputObject') then begin
            if arguments^.IsVariable or arguments^.IsExpression or (arguments^.Resolved <> nil) then begin
                if noEnumerate then begin
                    if not EmitSingleValue(session^, arguments^.Resolved) then exit(false);
                end else if not EmitValue(session^, arguments^.Resolved) then exit(false);
            end else if not EmitTextValue(session^, arguments^.Value) then exit(false);
        end;
        arguments := arguments^.Next;
    end;
    CmdWriteOutput := true;
end;

function CmdWriteHost(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session : PAshSession;
    separator : PChar;
    noNewline : Boolean;
    first : Boolean;
    item : PAshValueItem;
    digits : array[0..20] of char;

begin
    session := PAshSession(context);
    separator := ParameterText(arguments, '-Separator');
    if separator = nil then separator := ' ';
    noNewline := BoundArgument(arguments, '-NoNewline') <> nil;
    if session^.PipelineInput <> nil then begin
        if BoundArgument(arguments, '-Object') <> nil then begin
            WriteError(session^, 'Write-Host: specify Object or pipeline input.');
            exit(false);
        end;
        item := session^.PipelineInput^.First;
        while item <> nil do begin
            WriteText(session^, ValueText(item^.Value, @digits[0]));
            if not noNewline then WriteText(session^, #10);
            item := item^.Next;
        end;
        exit(true);
    end;
    first := true;
    while arguments <> nil do begin
        if not arguments^.NamedToken and (arguments^.Binding <> nil) and SameName(arguments^.Binding^.Name, '-Object') then begin
            if not first then WriteText(session^, separator);
            WriteText(session^, arguments^.Value);
            first := false;
        end;
        arguments := arguments^.Next;
    end;
    if not noNewline then WriteText(session^, #10);
    CmdWriteHost := true;
end;

procedure AppendText(buffer : PChar; var offset : uint32; text : PChar);
begin
    while text^ <> #0 do begin
        buffer[offset] := text^;
        inc(offset);
        inc(text);
    end;
    buffer[offset] := #0;
end;

function EmitCommandSyntax(var session : TAshSession; command : PAshCommand) : Boolean;
var
    parameter : PAshParameter;
    size      : uint32;
    offset    : uint32;
    text      : PChar;

begin
    size := TextLength(PublishedCommandName(command)) + 1;
    parameter := command^.Parameters;
    while parameter <> nil do begin
        if parameter^.Supported then inc(size, TextLength(parameter^.Name) + 12);
        parameter := parameter^.Next;
    end;
    text := PChar(ArenaAlloc(session.Arena^, size));
    if text = nil then exit(false);
    offset := 0;
    AppendText(text, offset, PublishedCommandName(command));
    parameter := command^.Parameters;
    while parameter <> nil do begin
        if parameter^.Supported then begin
            AppendText(text, offset, ' [');
            AppendText(text, offset, parameter^.Name);
            if parameter^.Kind <> apkSwitch then AppendText(text, offset, ' <value>');
            AppendText(text, offset, ']');
        end;
        parameter := parameter^.Next;
    end;
    EmitCommandSyntax := EmitTextValue(session, text);
    ArenaFree(session.Arena^, text);
end;

function MatchesCommand(var session : TAshSession; command : PAshCommand; name, moduleName, kind, verb, noun, parameterName : PChar) : Boolean;
var
    index : uint32;
    text  : PChar;
    found : Boolean;
    parameter : PAshParameter;
    publicName : PChar;

begin
    MatchesCommand := false;
    publicName := PublishedCommandName(command);
    if (not Matches(publicName, name) and ((name = nil) or (FindCommand(session.Modules, name) <> command))) or
       not Matches(command^.Owner^.Name, moduleName) or not Matches(CommandType(command), kind) then exit;
    if (verb <> nil) or (noun <> nil) then begin
        index := 0;
        while not (publicName[index] in ['-', #0]) do inc(index);
        if publicName[index] = #0 then exit;
        if not Matches(@publicName[index + 1], noun) then exit;
        if verb <> nil then begin
            text := CopySpan(session.Arena^, publicName, index);
            if text = nil then exit;
            found := MatchWildcard(text, verb);
            ArenaFree(session.Arena^, text);
            if not found then exit;
        end;
    end;
    if parameterName <> nil then begin
        found := false;
        parameter := command^.Parameters;
        while parameter <> nil do begin
            if parameter^.Supported and (MatchWildcard(parameter^.Name, parameterName) or MatchWildcard(@parameter^.Name[1], parameterName)) then begin
                found := true;
                break;
            end;
            parameter := parameter^.Next;
        end;
        if not found then exit;
    end;
    MatchesCommand := true;
end;

function CmdGetCommand(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session     : PAshSession;
    ownerModule : PAshModule;
    command     : PAshCommand;
    value       : PAshValue;
    complete    : Boolean;
    name        : PChar;
    moduleName  : PChar;
    kind        : PChar;
    verb        : PChar;
    noun        : PChar;
    parameterName : PChar;
    totalText   : PChar;
    remaining   : sint64;
    syntax      : Boolean;
    allCommands : Boolean;
    executables : TAshDirectoryListing;
    item        : PAshDirectoryEntry;
    cursor      : PChar;
    loaded      : Boolean;

begin
    session := PAshSession(context);
    name := ParameterText(arguments, '-Name');
    moduleName := ParameterText(arguments, '-Module');
    kind := ParameterText(arguments, '-CommandType');
    verb := ParameterText(arguments, '-Verb');
    noun := ParameterText(arguments, '-Noun');
    parameterName := ParameterText(arguments, '-ParameterName');
    totalText := ParameterText(arguments, '-TotalCount');
    remaining := High(sint64);
    if (totalText <> nil) and (not ParseInteger(totalText, remaining) or (remaining < 0)) then begin
        WriteError(session^, 'Get-Command: TotalCount requires a nonnegative integer.');
        exit(false);
    end;
    syntax := BoundArgument(arguments, '-Syntax') <> nil;
    allCommands := BoundArgument(arguments, '-All') <> nil;
    if (name <> nil) and (moduleName = nil) and (BoundArgument(arguments, '-ListImported') = nil) and
       Matches('Function', kind) and (FindCommand(session^.Modules, name) = nil) then begin
        cursor := name;
        while not (cursor^ in [#0, '*', '?']) do inc(cursor);
        if cursor^ = #0 then
            if not AutoLoadCommand(session^, name, loaded) then exit(false);
    end;
    ownerModule := session^.Modules.First;
    while (ownerModule <> nil) and (remaining > 0) do begin
        command := ownerModule^.Commands;
        while (command <> nil) and (remaining > 0) do begin
            if (ownerModule^.NestedOwner = nil) and command^.Exported and MatchesCommand(session^, command, name, moduleName, kind, verb, noun, parameterName) and
                ((command^.Unqualified and (allCommands or (FindCommand(session^.Modules, PublishedCommandName(command)) = command))) or
                 ((name <> nil) and (FindCommand(session^.Modules, name) = command))) then begin
                if syntax then begin
                    if not EmitCommandSyntax(session^, command) then exit(false);
                end else begin
                    value := NewObject(session^.Arena^);
                    complete := (value <> nil) and
                        AddTextProperty(session^.Arena^, value, 'CommandType', CommandType(command), true) and
                        AddTextProperty(session^.Arena^, value, 'Name', PublishedCommandName(command), true) and
                        AddTextProperty(session^.Arena^, value, 'Source', ownerModule^.Name, true) and
                        AddTextProperty(session^.Arena^, value, 'ModuleName', ownerModule^.Name, false) and
                        AddTextProperty(session^.Arena^, value, 'Definition', PublishedAliasTarget(command), false);
                    if not EmitObject(session^, value, complete) then exit(false);
                end;
                dec(remaining);
            end;
            command := command^.Next;
        end;
        ownerModule := ownerModule^.Next;
    end;
    if (remaining > 0) and ((name <> nil) or (kind <> nil)) and Matches('Application', kind) and
        (moduleName = nil) and (verb = nil) and (noun = nil) and (parameterName = nil) and
        (BoundArgument(arguments, '-ListImported') = nil) and (session^.Host.ListExecutables <> nil) then begin
        if not session^.Host.ListExecutables(session^.Host.Context, '', 0, session^.Arena^, executables) then exit(false);
        item := executables.First;
        while (item <> nil) and (remaining > 0) do begin
            if Matches(item^.Name, name) and (allCommands or (FindCommand(session^.Modules, item^.Name) = nil)) then begin
                if syntax then complete := EmitTextValue(session^, item^.FullPath)
                else begin
                    value := NewObject(session^.Arena^);
                    complete := (value <> nil) and
                        AddTextProperty(session^.Arena^, value, 'CommandType', 'Application', true) and
                        AddTextProperty(session^.Arena^, value, 'Name', item^.Name, true) and
                        AddTextProperty(session^.Arena^, value, 'Source', item^.FullPath, true) and
                        AddTextProperty(session^.Arena^, value, 'Path', item^.FullPath, false) and
                        AddTextProperty(session^.Arena^, value, 'Definition', item^.FullPath, false);
                    complete := EmitObject(session^, value, complete);
                end;
                if not complete then begin
                    FreeAshDirectoryListing(session^.Arena^, executables);
                    exit(false);
                end;
                dec(remaining);
            end;
            item := item^.Next;
        end;
        FreeAshDirectoryListing(session^.Arena^, executables);
    end;
    CmdGetCommand := true;
end;

function LocationStackName(var session : TAshSession; arguments : PAshArgument) : PChar;
begin
    LocationStackName := ParameterText(arguments, '-StackName');
    if LocationStackName = nil then LocationStackName := session.LocationStackName;
    if (LocationStackName = nil) or (LocationStackName^ = #0) then LocationStackName := 'default';
end;

function FindLocationStack(var session : TAshSession; name : PChar; create : Boolean) : PAshValue;
var
    member : PAshProperty;
    stack  : PAshValue;

begin
    member := FindProperty(session.LocationStacks, name);
    if member <> nil then exit(member^.Value);
    if not create then exit(nil);
    if session.LocationStacks = nil then session.LocationStacks := NewHashtable(session.Arena^);
    if session.LocationStacks = nil then exit(nil);
    stack := NewArray(session.Arena^);
    if (stack = nil) or not AddProperty(session.Arena^, session.LocationStacks, name, stack, true) then begin
        ReleaseValue(session.Arena^, stack);
        exit(nil);
    end;
    ReleaseValue(session.Arena^, stack);
    FindLocationStack := stack;
end;

function CmdGetLocation(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session  : PAshSession;
    path     : PChar;
    value    : PAshValue;
    complete : Boolean;
    stack    : PAshValue;
    index    : uint32;

begin
    session := PAshSession(context);
    CmdGetLocation := false;
    if (BoundArgument(arguments, '-Stack') <> nil) or (BoundArgument(arguments, '-StackName') <> nil) then begin
        stack := FindLocationStack(session^, LocationStackName(session^, arguments), false);
        if stack = nil then exit(true);
        index := stack^.Count;
        while index > 0 do begin
            dec(index);
            if not EmitSingleValue(session^, ArrayItem(stack, index)) then exit(false);
        end;
        exit(true);
    end;
    if session^.Host.GetLocation = nil then exit;
    path := session^.Host.GetLocation(session^.Host.Context, session^.Arena^);
    if path = nil then begin
        WriteError(session^, 'Get-Location: could not read the current location.');
        exit;
    end;
    value := NewObject(session^.Arena^);
    complete := (value <> nil) and AddTextProperty(session^.Arena^, value, 'Path', path, true);
    ArenaFree(session^.Arena^, path);
    CmdGetLocation := EmitObject(session^, value, complete);
end;

function CmdSetLocation(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session : PAshSession;
    path    : PChar;
    literal : PChar;
    name    : PChar;
    copy    : PChar;

begin
    session := PAshSession(context);
    CmdSetLocation := false;
    path := ParameterText(arguments, '-Path');
    literal := ParameterText(arguments, '-LiteralPath');
    name := ParameterText(arguments, '-StackName');
    if name <> nil then begin
        if (path <> nil) or (literal <> nil) then exit(false);
        if name^ = #0 then name := 'default';
        if FindLocationStack(session^, name, SameName(name, 'default')) = nil then begin
            WriteError(session^, 'Set-Location: location stack does not exist.');
            exit(false);
        end;
        copy := CopySpan(session^.Arena^, name, TextLength(name));
        if copy = nil then exit(false);
        ArenaFree(session^.Arena^, session^.LocationStackName);
        session^.LocationStackName := copy;
        if BoundArgument(arguments, '-PassThru') <> nil then exit(CmdGetLocation(context, arguments));
        exit(true);
    end;
    if (path <> nil) and (literal <> nil) then begin
        WriteError(session^, 'Set-Location: specify Path or LiteralPath.');
        exit;
    end;
    if literal <> nil then path := literal;
    if path = nil then path := '/';
    if path^ = #0 then begin
        WriteError(session^, 'Set-Location requires a nonempty directory path.');
        exit;
    end;
    if session^.Host.SetLocation = nil then exit;
    CmdSetLocation := session^.Host.SetLocation(session^.Host.Context, path);
    if not CmdSetLocation then exit(ReportPathError(session^, 'Set-Location: directory does not exist or is inaccessible.', path));
    if CmdSetLocation then session^.ExecutableCacheValid := false;
    if CmdSetLocation and (BoundArgument(arguments, '-PassThru') <> nil) then CmdSetLocation := CmdGetLocation(context, nil);
end;

function CmdPushLocation(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session : PAshSession;
    stack   : PAshValue;
    path    : PChar;
    target  : PChar;
    literal : PChar;
    value   : PAshValue;
    prior   : PAshValueItem;
    success : Boolean;

begin
    session := PAshSession(context);
    if session^.Host.GetLocation = nil then exit(false);
    target := ParameterText(arguments, '-Path');
    literal := ParameterText(arguments, '-LiteralPath');
    if (target <> nil) and (literal <> nil) then exit(false);
    if literal <> nil then target := literal;
    stack := FindLocationStack(session^, LocationStackName(session^, arguments), true);
    if stack = nil then exit(false);
    path := session^.Host.GetLocation(session^.Host.Context, session^.Arena^);
    if path = nil then exit(false);
    value := NewObject(session^.Arena^);
    prior := stack^.Last;
    success := (value <> nil) and AddTextProperty(session^.Arena^, value, 'Path', path, true) and AppendValue(session^.Arena^, stack, value);
    ArenaFree(session^.Arena^, path);
    ReleaseValue(session^.Arena^, value);
    if not success then exit(false);
    if target <> nil then begin
        success := (session^.Host.SetLocation <> nil) and session^.Host.SetLocation(session^.Host.Context, target);
        if not success then begin
            ReleaseValue(session^.Arena^, stack^.Last^.Value);
            ArenaFree(session^.Arena^, stack^.Last);
            stack^.Last := prior;
            if prior = nil then stack^.First := nil else prior^.Next := nil;
            dec(stack^.Count);
            exit(ReportPathError(session^, 'Push-Location: could not change location.', target));
        end;
        session^.ExecutableCacheValid := false;
    end;
    if BoundArgument(arguments, '-PassThru') <> nil then exit(CmdGetLocation(context, nil));
    CmdPushLocation := true;
end;

function CmdPopLocation(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session : PAshSession;
    stack   : PAshValue;
    prior   : PAshValueItem;
    member  : PAshProperty;

begin
    session := PAshSession(context);
    stack := FindLocationStack(session^, LocationStackName(session^, arguments), false);
    if (stack = nil) or (stack^.Count = 0) then exit(true);
    member := FindProperty(stack^.Last^.Value, 'Path');
    if (session^.Host.SetLocation = nil) or not session^.Host.SetLocation(session^.Host.Context, member^.Value^.Text) then
        exit(ReportPathError(session^, 'Pop-Location: could not restore location.', member^.Value^.Text));
    prior := stack^.First;
    if prior = stack^.Last then prior := nil
    else while prior^.Next <> stack^.Last do prior := prior^.Next;
    ReleaseValue(session^.Arena^, stack^.Last^.Value);
    ArenaFree(session^.Arena^, stack^.Last);
    stack^.Last := prior;
    if prior = nil then stack^.First := nil else prior^.Next := nil;
    dec(stack^.Count);
    session^.ExecutableCacheValid := false;
    if BoundArgument(arguments, '-PassThru') <> nil then exit(CmdGetLocation(context, nil));
    CmdPopLocation := true;
end;

function DirectoryEntryBefore(first, second : PAshDirectoryEntry) : Boolean;
begin
    if (first^.Kind = adDirectory) <> (second^.Kind = adDirectory) then exit(first^.Kind = adDirectory);
    DirectoryEntryBefore := CompareNames(first^.Name, second^.Name) <= 0;
end;

function MergeDirectoryEntries(left, right : PAshDirectoryEntry) : PAshDirectoryEntry;
var
    item : PAshDirectoryEntry;
    tail : PAshDirectoryEntry;

begin
    MergeDirectoryEntries := nil;
    tail := nil;
    while (left <> nil) and (right <> nil) do begin
        if DirectoryEntryBefore(left, right) then begin
            item := left;
            left := left^.Next;
        end else begin
            item := right;
            right := right^.Next;
        end;
        if tail = nil then MergeDirectoryEntries := item else tail^.Next := item;
        tail := item;
    end;
    if left = nil then left := right;
    if tail = nil then MergeDirectoryEntries := left else tail^.Next := left;
end;

function SortDirectoryEntries(first : PAshDirectoryEntry) : PAshDirectoryEntry;
var
    slow  : PAshDirectoryEntry;
    fast  : PAshDirectoryEntry;
    right : PAshDirectoryEntry;

begin
    if (first = nil) or (first^.Next = nil) then exit(first);
    slow := first;
    fast := first^.Next;
    while (fast <> nil) and (fast^.Next <> nil) do begin
        slow := slow^.Next;
        fast := fast^.Next^.Next;
    end;
    right := slow^.Next;
    slow^.Next := nil;
    first := SortDirectoryEntries(first);
    right := SortDirectoryEntries(right);
    SortDirectoryEntries := MergeDirectoryEntries(first, right);
end;

function DirectoryKindText(kind : TAshDirectoryKind) : PChar;
begin
    case kind of
        adDirectory: DirectoryKindText := 'Directory';
        adFile: DirectoryKindText := 'File';
        adLink: DirectoryKindText := 'Link';
        adDevice: DirectoryKindText := 'Device';
    end;
end;

function JoinPath(var arena : TAshArena; directory, name : PChar) : PChar;
var
    directoryLength : uint32;
    nameLength      : uint32;
    index           : uint32;
    offset          : uint32;
    path            : PChar;

begin
    JoinPath := nil;
    directoryLength := TextLength(directory);
    nameLength := TextLength(name);
    if (directoryLength = 0) or (directoryLength > High(uint32) - 2) then exit;
    if nameLength > High(uint32) - directoryLength - 2 then exit;
    path := PChar(ArenaAlloc(arena, directoryLength + nameLength + 2));
    if path = nil then exit;
    index := 0;
    while index < directoryLength do begin
        path[index] := directory[index];
        inc(index);
    end;
    offset := directoryLength;
    if directory[directoryLength - 1] <> '/' then begin
        path[offset] := '/';
        inc(offset);
    end;
    index := 0;
    while index < nameLength do begin
        path[offset + index] := name[index];
        inc(index);
    end;
    path[offset + nameLength] := #0;
    JoinPath := path;
end;

function EmitDirectoryEntry(var session : TAshSession; directory : PChar; item : PAshDirectoryEntry) : Boolean;
var
    value     : PAshValue;
    fullName  : PChar;
    baseName  : PChar;
    extension : PChar;
    modeText  : PChar;
    length    : uint32;
    dot       : uint32;
    container : Boolean;
    complete  : Boolean;

begin
    value := NewObject(session.Arena^);
    if item^.FullPath <> nil then fullName := CopySpan(session.Arena^, item^.FullPath, TextLength(item^.FullPath))
    else fullName := JoinPath(session.Arena^, directory, item^.Name);
    container := item^.Kind = adDirectory;
    length := TextLength(item^.Name);
    dot := length;
    if not container then begin
        while (dot > 0) and (item^.Name[dot - 1] <> '.') do dec(dot);
        if dot = 0 then dot := length else dec(dot);
    end;
    extension := @item^.Name[dot];
    baseName := CopySpan(session.Arena^, item^.Name, dot);
    if container then modeText := 'd-----' else if item^.Kind = adLink then modeText := 'l-----' else modeText := '------';
    complete := (value <> nil) and (fullName <> nil) and (baseName <> nil) and
        AddTextProperty(session.Arena^, value, 'Type', DirectoryKindText(item^.Kind), true);
    if complete then begin
        if container then complete := AddProperty(session.Arena^, value, 'Length', nil, true)
        else complete := AddIntegerProperty(session.Arena^, value, 'Length', item^.Size, true);
    end;
    complete := complete and
        AddTextProperty(session.Arena^, value, 'Name', item^.Name, true) and
        AddTextProperty(session.Arena^, value, 'FullName', fullName, false) and
        AddTextProperty(session.Arena^, value, 'DirectoryName', directory, false) and
        AddProperty(session.Arena^, value, 'PSChildName', FindProperty(value, 'Name')^.Value, false) and
        AddProperty(session.Arena^, value, 'PSPath', FindProperty(value, 'FullName')^.Value, false) and
        AddProperty(session.Arena^, value, 'PSParentPath', FindProperty(value, 'DirectoryName')^.Value, false) and
        AddBooleanProperty(session.Arena^, value, 'PSIsContainer', container, false) and
        AddProperty(session.Arena^, value, 'IsDirectory', FindProperty(value, 'PSIsContainer')^.Value, false) and
        AddTextProperty(session.Arena^, value, 'Mode', modeText, false) and
        AddTextProperty(session.Arena^, value, 'BaseName', baseName, false) and
        AddTextProperty(session.Arena^, value, 'Extension', extension, false) and
        SetDisplayGroup(session.Arena^, value, 'DirectoryName', 'Directory');
    ArenaFree(session.Arena^, fullName);
    ArenaFree(session.Arena^, baseName);
    EmitDirectoryEntry := EmitObject(session, value, complete);
end;

type
    PDirectoryTask = ^TDirectoryTask;
    TDirectoryTask = record
        Next  : PDirectoryTask;
        Path  : PChar;
        Depth : uint32;
    end;

function QueueDirectory(var arena : TAshArena; var first, last : PDirectoryTask; directory, name : PChar; depth : uint32) : Boolean;
var
    task : PDirectoryTask;

begin
    QueueDirectory := false;
    task := PDirectoryTask(ArenaAlloc(arena, SizeOf(TDirectoryTask)));
    if task = nil then exit;
    task^.Path := JoinPath(arena, directory, name);
    if task^.Path = nil then begin
        ArenaFree(arena, task);
        exit;
    end;
    task^.Depth := depth;
    task^.Next := nil;
    if last = nil then first := task else last^.Next := task;
    last := task;
    QueueDirectory := true;
end;

function CmdGetChildItem(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session       : PAshSession;
    listing       : TAshDirectoryListing;
    item          : PAshDirectoryEntry;
    path          : PChar;
    namesOnly     : Boolean;
    directories   : Boolean;
    files         : Boolean;
    literal       : PChar;
    filter        : PChar;
    include       : PChar;
    exclude       : PChar;
    depthText     : PChar;
    number        : sint64;
    maxDepth      : uint32;
    depth         : uint32;
    firstTask     : PDirectoryTask;
    lastTask      : PDirectoryTask;
    task          : PDirectoryTask;
    root          : PChar;
    fullPath      : PChar;
    relativeStart : uint32;
    listed        : Boolean;

begin
    session := PAshSession(context);
    CmdGetChildItem := false;
    path := ParameterText(arguments, '-Path');
    literal := ParameterText(arguments, '-LiteralPath');
    if (path <> nil) and (literal <> nil) then begin
        WriteError(session^, 'Get-ChildItem: specify Path or LiteralPath.');
        exit;
    end;
    if literal <> nil then path := literal;
    filter := ParameterText(arguments, '-Filter');
    include := ParameterText(arguments, '-Include');
    exclude := ParameterText(arguments, '-Exclude');
    namesOnly := BoundArgument(arguments, '-Name') <> nil;
    directories := BoundArgument(arguments, '-Directory') <> nil;
    files := BoundArgument(arguments, '-File') <> nil;
    maxDepth := 0;
    if BoundArgument(arguments, '-Recurse') <> nil then maxDepth := High(uint32);
    depthText := ParameterText(arguments, '-Depth');
    if depthText <> nil then begin
        if not ParseInteger(depthText, number) or (number < 0) or (number > High(uint32)) then begin
            WriteError(session^, 'Get-ChildItem: Depth requires a nonnegative integer.');
            exit;
        end;
        maxDepth := uint32(number);
    end;
    if (directories and files) or ((path <> nil) and (path^ = #0)) then begin
        WriteError(session^, 'Get-ChildItem: invalid arguments.');
        exit;
    end;
    if session^.Host.ListItems = nil then begin
        WriteError(session^, 'Get-ChildItem: directory listing is unavailable.');
        exit;
    end;
    if not session^.Host.ListItems(session^.Host.Context, path, session^.Arena^, listing) then begin
        exit(ReportPathError(session^, 'Get-ChildItem: could not list the requested path.', path));
    end;
    root := CopySpan(session^.Arena^, listing.Path, TextLength(listing.Path));
    firstTask := nil;
    lastTask := nil;
    depth := 0;
    CmdGetChildItem := root <> nil;
    if not CmdGetChildItem then WriteError(session^, 'Ash: insufficient arena memory for directory traversal.');
    listed := true;
    repeat
        if listed and CmdGetChildItem then begin
            listing.First := SortDirectoryEntries(listing.First);
            item := listing.First;
            while item <> nil do begin
                if (item^.Kind = adDirectory) and (depth < maxDepth) then
                    if not QueueDirectory(session^.Arena^, firstTask, lastTask, listing.Path, item^.Name, depth + 1) then begin
                        WriteError(session^, 'Ash: insufficient memory for directory traversal.');
                        CmdGetChildItem := false;
                        break;
                    end;
                if ((not directories) or (item^.Kind = adDirectory)) and ((not files) or (item^.Kind = adFile)) and
                    Matches(item^.Name, filter) and Matches(item^.Name, include) and
                    ((exclude = nil) or not MatchWildcard(item^.Name, exclude)) then begin
                    if namesOnly then begin
                        if depth = 0 then CmdGetChildItem := EmitTextValue(session^, item^.Name)
                        else begin
                            fullPath := JoinPath(session^.Arena^, listing.Path, item^.Name);
                            if fullPath = nil then CmdGetChildItem := false
                            else begin
                                relativeStart := TextLength(root);
                                if root[relativeStart - 1] <> '/' then inc(relativeStart);
                                CmdGetChildItem := EmitTextValue(session^, @fullPath[relativeStart]);
                                ArenaFree(session^.Arena^, fullPath);
                            end;
                        end;
                    end else CmdGetChildItem := EmitDirectoryEntry(session^, listing.Path, item);
                    if not CmdGetChildItem then break;
                end;
                item := item^.Next;
            end;
        end;
        if listed then FreeAshDirectoryListing(session^.Arena^, listing);
        if (firstTask = nil) or not CmdGetChildItem then break;
        task := firstTask;
        firstTask := task^.Next;
        if firstTask = nil then lastTask := nil;
        depth := task^.Depth;
        listed := session^.Host.ListItems(session^.Host.Context, task^.Path, session^.Arena^, listing);
        if not listed then CmdGetChildItem := ReportPathError(session^, 'Get-ChildItem: could not list a child directory.', task^.Path);
        ArenaFree(session^.Arena^, task^.Path);
        ArenaFree(session^.Arena^, task);
    until false;
    while firstTask <> nil do begin
        task := firstTask;
        firstTask := task^.Next;
        ArenaFree(session^.Arena^, task^.Path);
        ArenaFree(session^.Arena^, task);
    end;
    ArenaFree(session^.Arena^, root);
end;

type
    TContentAction = (
        caRead,
        caSet,
        caAdd,
        caClear
    );
    TContentOptions = record
        Action        : TContentAction;
        Raw           : Boolean;
        Bytes         : Boolean;
        Wait          : Boolean;
        Encoding      : TAshEncodingKind;
        ExplicitEncoding : Boolean;
        Bom           : Boolean;
        Literal       : Boolean;
        NoNewline     : Boolean;
        PassThru      : Boolean;
        TotalCount    : sint64;
        Tail          : sint64;
        ReadCount     : sint64;
        Delimiter     : PChar;
        Filter        : PAshArgument;
        Include       : PAshArgument;
        Exclude       : PAshArgument;
        WriteBuffer   : PChar;
        WriteLength   : uint32;
        WriteCapacity : uint32;
        WrittenValues : PAshValue;
    end;
    TContentReader = record
        Options    : TContentOptions;
        Buffer     : PChar;
        Length     : uint32;
        Capacity   : uint32;
        Seen       : sint64;
        SkipLF     : Boolean;
        Failure    : PChar;
        Group      : PAshValue;
        TailValues : PAshValue;
        Decoder    : TAshDecoder;
    end;

function ContentCount(arguments : PAshArgument; name, alias1, alias2 : PChar; var number : sint64) : Boolean;
var
    value : PAshArgument;
    item  : PAshArgument;

begin
    value := BoundArgument(arguments, name);
    if alias1 <> nil then begin
        item := BoundArgument(arguments, alias1);
        if item <> nil then begin
            if value <> nil then exit(false);
            value := item;
        end;
    end;
    if alias2 <> nil then begin
        item := BoundArgument(arguments, alias2);
        if item <> nil then begin
            if value <> nil then exit(false);
            value := item;
        end;
    end;
    if value = nil then exit(true);
    ContentCount := ParseInteger(value^.Value, number) and (number >= 0);
end;

function ReadContentPathOptions(var session : TAshSession; arguments : PAshArgument; var options : TContentOptions) : Boolean;
var
    literalCount : uint32;
    item         : PAshArgument;

begin
    ReadContentPathOptions := false;
    literalCount := 0;
    if BoundArgument(arguments, '-LiteralPath') <> nil then inc(literalCount);
    if BoundArgument(arguments, '-LP') <> nil then inc(literalCount);
    if BoundArgument(arguments, '-PSPath') <> nil then inc(literalCount);
    options.Literal := literalCount > 0;
    if literalCount > 1 then begin
        WriteError(session, 'Ash: LiteralPath was supplied more than once.');
        exit;
    end;
    item := arguments;
    while item <> nil do begin
        if options.Literal and item^.NamedToken and (item^.Binding <> nil) and SameName(item^.Binding^.Name, '-Path') then begin
            WriteError(session, 'Ash: specify Path or LiteralPath.');
            exit;
        end;
        item := item^.Next;
    end;
    options.Filter := BoundArgument(arguments, '-Filter');
    options.Include := BoundArgument(arguments, '-Include');
    options.Exclude := BoundArgument(arguments, '-Exclude');
    ReadContentPathOptions := true;
end;

function ReadContentOptions(var session : TAshSession; arguments : PAshArgument; var options : TContentOptions) : Boolean;
var
    value : PChar;
    encodingArgument : PAshArgument;

begin
    ReadContentOptions := false;
    options.Action := caRead;
    if not ReadContentPathOptions(session, arguments, options) then exit;
    options.Raw := BoundArgument(arguments, '-Raw') <> nil;
    options.Bytes := BoundArgument(arguments, '-AsByteStream') <> nil;
    options.Wait := BoundArgument(arguments, '-Wait') <> nil;
    options.Encoding := aeUtf8;
    options.ExplicitEncoding := false;
    options.TotalCount := -1;
    options.Tail := -1;
    options.ReadCount := 1;
    options.Delimiter := ParameterText(arguments, '-Delimiter');
    if not ContentCount(arguments, '-TotalCount', '-Head', '-First', options.TotalCount) or
       not ContentCount(arguments, '-Tail', '-Last', nil, options.Tail) then begin
        WriteError(session, 'Get-Content: invalid or duplicate line count.');
        exit;
    end;
    value := ParameterText(arguments, '-ReadCount');
    if (value <> nil) and not ParseInteger(value, options.ReadCount) then begin
        WriteError(session, 'Get-Content: ReadCount requires an integer.');
        exit;
    end;
    if (options.Wait and options.Raw) or ((options.TotalCount >= 0) and (options.Tail >= 0)) or
       (options.Raw and ((options.TotalCount >= 0) or (options.Tail >= 0))) or
       ((options.Raw or options.Bytes) and (options.Delimiter <> nil)) then begin
        WriteError(session, 'Get-Content: incompatible content parameters.');
        exit;
    end;
    encodingArgument := BoundArgument(arguments, '-Encoding');
    if not options.Bytes and (encodingArgument <> nil) then begin
        options.ExplicitEncoding := true;
        if not ResolveEncoding(encodingArgument^.Resolved, encodingArgument^.Value, options.Encoding, options.Bom) then begin
            WriteError(session, 'Get-Content: this encoding is not supported yet.');
            exit;
        end;
    end;
    if options.Raw then begin
        if options.Bytes then options.ReadCount := 0 else options.ReadCount := 1;
    end;
    ReadContentOptions := true;
end;

function AddContentByte(var arena : TAshArena; var data : PChar; var length, allocated : uint32; value : char) : Boolean;
var
    capacity : uint32;
    buffer   : PChar;
    index    : uint32;

begin
    if length + 1 >= allocated then begin
        capacity := allocated;
        if capacity = 0 then capacity := 256
        else begin
            if capacity > High(uint32) div 2 then exit(false);
            capacity := capacity * 2;
        end;
        buffer := PChar(ArenaAlloc(arena, capacity));
        if buffer = nil then exit(false);
        index := 0;
        while index < length do begin
            buffer[index] := data[index];
            inc(index);
        end;
        ArenaFree(arena, data);
        data := buffer;
        allocated := capacity;
    end;
    data[length] := value;
    inc(length);
    data[length] := #0;
    AddContentByte := true;
end;

function FlushContentGroup(var session : TAshSession; var reader : TContentReader) : Boolean;
begin
    if reader.Group = nil then exit(true);
    if reader.Options.Wait and not session.Capturing then FlushContentGroup := DisplayValue(session, reader.Group)
    else FlushContentGroup := EmitSingleValue(session, reader.Group);
    ReleaseValue(session.Arena^, reader.Group);
    reader.Group := nil;
end;

function EmitContentItem(var session : TAshSession; var reader : TContentReader; value : PAshValue) : Boolean;
begin
    if reader.Options.ReadCount = 1 then begin
        if reader.Options.Wait and not session.Capturing then exit(DisplayValue(session, value));
        exit(EmitSingleValue(session, value));
    end;
    if reader.Group = nil then reader.Group := NewArray(session.Arena^);
    if not AppendValue(session.Arena^, reader.Group, value) then exit(false);
    if (reader.Options.ReadCount > 0) and (reader.Group^.Count >= reader.Options.ReadCount) then
        exit(FlushContentGroup(session, reader));
    EmitContentItem := true;
end;

function StoreContentItem(var session : TAshSession; var reader : TContentReader; value : PAshValue) : Boolean;
var
    item : PAshValueItem;

begin
    StoreContentItem := false;
    if value = nil then exit;
    inc(reader.Seen);
    if reader.Options.Tail = 0 then begin
        ReleaseValue(session.Arena^, value);
        exit(true);
    end;
    if reader.Options.Tail < 0 then StoreContentItem := EmitContentItem(session, reader, value)
    else begin
        if reader.TailValues = nil then reader.TailValues := NewArray(session.Arena^);
        if reader.TailValues <> nil then begin
            if reader.TailValues^.Count >= reader.Options.Tail then begin
                item := reader.TailValues^.First;
                reader.TailValues^.First := item^.Next;
                dec(reader.TailValues^.Count);
                if reader.TailValues^.First = nil then reader.TailValues^.Last := nil;
                ReleaseValue(session.Arena^, item^.Value);
                ArenaFree(session.Arena^, item);
            end;
            StoreContentItem := AppendValue(session.Arena^, reader.TailValues, value);
        end;
    end;
    ReleaseValue(session.Arena^, value);
end;

function StoreContentLine(var session : TAshSession; var reader : TContentReader) : Boolean;
var
    text : PChar;

begin
    text := reader.Buffer;
    if reader.Length = 0 then text := '';
    StoreContentLine := StoreContentItem(session, reader, NewText(session.Arena^, text));
    reader.Length := 0;
    if reader.Buffer <> nil then reader.Buffer[0] := #0;
end;

function ReadContentByte(var session : TAshSession; var reader : TContentReader; value : char) : Boolean;
var
    length : uint32;
    index  : uint32;

begin
    if reader.Options.Bytes then begin
        if reader.Options.Raw then exit(AddContentByte(session.Arena^, reader.Buffer, reader.Length, reader.Capacity, value));
        exit(StoreContentItem(session, reader, NewTypedInteger(session.Arena^, Ord(value), aikByte)));
    end;
    if value = #0 then begin
        reader.Failure := 'Get-Content: embedded zero byte requires AsByteStream.';
        exit(false);
    end;
    if reader.Options.Raw then exit(AddContentByte(session.Arena^, reader.Buffer, reader.Length, reader.Capacity, value));
    if reader.Options.Delimiter = nil then begin
        if reader.SkipLF then begin
            reader.SkipLF := false;
            if value = #10 then exit(true);
        end;
        if value in [#10, #13] then begin
            reader.SkipLF := value = #13;
            exit(StoreContentLine(session, reader));
        end;
    end;
    if not AddContentByte(session.Arena^, reader.Buffer, reader.Length, reader.Capacity, value) then exit(false);
    if reader.Options.Delimiter <> nil then begin
        length := TextLength(reader.Options.Delimiter);
        if reader.Length >= length then begin
            index := 0;
            while (index < length) and (reader.Buffer[reader.Length - length + index] = reader.Options.Delimiter[index]) do inc(index);
            if index = length then exit(StoreContentLine(session, reader));
        end;
    end;
    ReadContentByte := true;
end;

function StoreDecodedContent(var session : TAshSession; var reader : TContentReader; var decoded : TAshDecodedScalars) : Boolean;
var
    index     : uint32;
    byteIndex : uint32;
    count     : uint32;
    bytes     : TAshEncodedBytes;

begin
    index := 0;
    while index < decoded.Count do begin
        count := EncodeScalar(aeUtf8, decoded.Scalars[index], bytes);
        for byteIndex := 0 to count - 1 do
            if not ReadContentByte(session, reader, char(bytes[byteIndex])) then exit(false);
        inc(index);
    end;
    StoreDecodedContent := true;
end;

function ReadEncodedContentByte(var session : TAshSession; var reader : TContentReader; value : char) : Boolean;
var
    decoded : TAshDecodedScalars;

begin
    if reader.Options.Bytes then exit(ReadContentByte(session, reader, value));
    if not DecodeByte(reader.Decoder, uint8(value), decoded) then begin
        reader.Failure := 'Get-Content: embedded NUL text requires AsByteStream.';
        exit(false);
    end;
    ReadEncodedContentByte := StoreDecodedContent(session, reader, decoded);
end;

function FinishContentDecode(var session : TAshSession; var reader : TContentReader) : Boolean;
var
    decoded : TAshDecodedScalars;

begin
    if reader.Options.Bytes then exit(true);
    FinishDecoder(reader.Decoder, decoded);
    FinishContentDecode := StoreDecodedContent(session, reader, decoded);
end;

function ContentLimitReached(var reader : TContentReader) : Boolean;
begin
    ContentLimitReached := (reader.Options.TotalCount >= 0) and (reader.Seen >= reader.Options.TotalCount);
end;

function WaitForItemChange(var session : TAshSession; handle : TAshHandle; scope : TAshWatchScope; var revision : uint64; timeout : uint64) : TAshWatchResult;
var
    slice  : uint64;
    status : TAshWatchResult;
    ch     : uint8;

begin
    if session.Host.AwaitRevision = nil then exit(awrFailed);
    repeat
        slice := timeout;
        if session.Console and (session.Host.ReadHandle <> nil) and (session.Host.ConsoleInput <> 0) then begin
            if session.Host.ReadHandle(session.Host.Context, session.Host.ConsoleInput, @ch, 1) = 1 then begin
                if ch = 3 then begin
                    WriteLine(session, '^C');
                    exit(awrCancelled);
                end;
                if ch = 4 then exit(awrCancelled);
            end;
            if slice > 100 then slice := 100;
        end;
        status := session.Host.AwaitRevision(session.Host.Context, handle, scope, revision, slice);
        if status <> awrTimeout then exit(status);
        if timeout <> High(uint64) then begin
            if timeout <= slice then exit(awrTimeout);
            dec(timeout, slice);
        end;
    until false;
end;

function FlushContentTail(var session : TAshSession; var reader : TContentReader) : Boolean;
var
    item : PAshValueItem;

begin
    if reader.TailValues = nil then exit(true);
    item := reader.TailValues^.First;
    while item <> nil do begin
        if not EmitContentItem(session, reader, item^.Value) then exit(false);
        item := item^.Next;
    end;
    ReleaseValue(session.Arena^, reader.TailValues);
    reader.TailValues := nil;
    FlushContentTail := true;
end;

function ReadContentFile(var session : TAshSession; path : PChar; var options : TContentOptions) : Boolean;
var
    reader  : TContentReader;
    stream  : TAshFileStream;
    bytes   : array[0..511] of char;
    prefix  : array[0..3] of char;
    used    : uint32;
    count   : uint32;
    index   : uint32;
    success : Boolean;
    raw     : PAshValue;
    revision : uint64;
    before   : uint64;
    waited   : TAshWatchResult;
    kind     : TAshEncodingKind;
    snapshot : PChar;
    allocatedSnapshot : PChar;
    snapshotCapacity  : uint32;
    itemKind          : TAshDirectoryKind;
    itemSize          : uint32;

begin
    ReadContentFile := false;
    if not session.Host.OpenStream(session.Host.Context, path, afmRead, stream) then begin
        exit(ReportPathError(session, 'Get-Content: could not open the requested file.', path));
    end;
    reader.Options := options;
    reader.Buffer := nil;
    reader.Length := 0;
    reader.Capacity := 0;
    reader.Seen := 0;
    reader.SkipLF := false;
    reader.Failure := nil;
    reader.Group := nil;
    reader.TailValues := nil;
    InitDecoder(reader.Decoder, options.Encoding);
    snapshot := @bytes[0];
    allocatedSnapshot := nil;
    snapshotCapacity := SizeOf(bytes);
    success := true;
    if options.Wait then begin
        success := (session.Host.WatchRevision <> nil) and (session.Host.AwaitRevision <> nil) and
            session.Host.WatchRevision(session.Host.Context, stream.Handle, awsObject, revision);
        if not success then reader.Failure := 'Get-Content: this item does not support waiting for changes.';
    end;
    if success and (options.TotalCount <> 0) and ((options.Tail <> 0) or options.Wait) and ((options.Delimiter = nil) or (options.Delimiter^ <> #0)) then begin
        { Read the encoding signature separately so partial reads cannot split it. }
        if not options.Bytes and not stream.ZeroOffset then begin
            used := 0;
            while used < SizeOf(prefix) do begin
                count := session.Host.ReadStream(session.Host.Context, stream, @prefix[used], SizeOf(prefix) - used);
                if count = 0 then break;
                inc(used, count);
            end;
            kind := options.Encoding;
            index := DetectEncoding(@prefix[0], used, kind);
            InitDecoder(reader.Decoder, kind);
            while success and (index < used) and not ContentLimitReached(reader) do begin
                success := ReadEncodedContentByte(session, reader, prefix[index]);
                inc(index);
            end;
        end;
        while success and not ContentLimitReached(reader) do begin
            if stream.ZeroOffset and (session.Host.ItemInfo <> nil) and
               session.Host.ItemInfo(session.Host.Context, path, itemKind, itemSize) and (itemSize > snapshotCapacity) then begin
                ArenaFree(session.Arena^, allocatedSnapshot);
                allocatedSnapshot := PChar(ArenaAlloc(session.Arena^, itemSize));
                if allocatedSnapshot = nil then begin
                    success := false;
                    break;
                end;
                snapshot := allocatedSnapshot;
                snapshotCapacity := itemSize;
            end;
            if options.Wait then begin
                if not session.Host.WatchRevision(session.Host.Context, stream.Handle, awsObject, revision) then begin
                    success := false;
                    break;
                end;
            end;
            count := session.Host.ReadStream(session.Host.Context, stream, snapshot, snapshotCapacity);
            if count = 0 then begin
                if not options.Wait then break;
                if not options.Bytes and (reader.Length <> 0) then success := StoreContentLine(session, reader);
                if success then success := FlushContentTail(session, reader);
                if success then success := FlushContentGroup(session, reader);
                reader.Options.Tail := -1;
                if not success or ContentLimitReached(reader) then break;
                before := revision;
                waited := WaitForItemChange(session, stream.Handle, awsObject, revision, High(uint64));
                if waited = awrCancelled then break;
                if waited <> awrChanged then begin
                    success := false;
                    break;
                end;
                { An unchanged ready revision with no data left can mean EOF. }
                if (revision = before) and stream.ZeroOffset then begin
                    count := session.Host.ReadStream(session.Host.Context, stream, snapshot, snapshotCapacity);
                    if count = 0 then break;
                end;
                if count = 0 then continue;
            end;
            index := 0;
            if stream.ZeroOffset and not options.Bytes then begin
                kind := options.Encoding;
                index := DetectEncoding(PUInt8(snapshot), count, kind);
                InitDecoder(reader.Decoder, kind);
            end;
            while success and (index < count) and not ContentLimitReached(reader) do begin
                success := ReadEncodedContentByte(session, reader, snapshot[index]);
                inc(index);
            end;
            if stream.ZeroOffset then begin
                if success and not ContentLimitReached(reader) then success := FinishContentDecode(session, reader);
                if not options.Wait or not success or ContentLimitReached(reader) then break;
                if not options.Bytes and (reader.Length <> 0) then success := StoreContentLine(session, reader);
                if success then success := FlushContentTail(session, reader);
                if success then success := FlushContentGroup(session, reader);
                reader.Options.Tail := -1;
                if not success or ContentLimitReached(reader) then break;
                before := revision;
                waited := WaitForItemChange(session, stream.Handle, awsObject, revision, High(uint64));
                if waited = awrCancelled then break;
                if waited <> awrChanged then begin
                    success := false;
                    break;
                end;
                if revision = before then break;
            end;
        end;
        if success and not ContentLimitReached(reader) then success := FinishContentDecode(session, reader);
        if success and not options.Bytes and (options.Raw or (reader.Length <> 0)) then
            if not ContentLimitReached(reader) then success := StoreContentLine(session, reader);
        if success and options.Bytes and options.Raw then begin
            raw := NewBytes(session.Arena^, PUInt8(reader.Buffer), reader.Length);
            success := (raw <> nil) and EmitSingleValue(session, raw);
            ReleaseValue(session.Arena^, raw);
        end;
        if success then success := FlushContentTail(session, reader);
        if success then success := FlushContentGroup(session, reader);
    end;
    session.Host.CloseStream(session.Host.Context, stream);
    ArenaFree(session.Arena^, allocatedSnapshot);
    ArenaFree(session.Arena^, reader.Buffer);
    ReleaseValue(session.Arena^, reader.Group);
    ReleaseValue(session.Arena^, reader.TailValues);
    if not success then begin
        if reader.Failure = nil then reader.Failure := 'Get-Content: could not read or retain content.';
        WriteError(session, reader.Failure);
    end;
    ReadContentFile := success;
end;

function ContentPatternMatches(name : PChar; argument : PAshArgument) : Boolean;
var
    item    : PAshValueItem;
    binding : PAshParameter;

begin
    if argument = nil then exit(false);
    binding := argument^.Binding;
    while (argument <> nil) and (argument^.Binding = binding) do begin
        if (argument^.Resolved <> nil) and (argument^.Resolved^.Kind = avArray) then begin
            item := argument^.Resolved^.First;
            while item <> nil do begin
                if (item^.Value <> nil) and (item^.Value^.Kind = avText) and MatchWildcard(name, item^.Value^.Text) then exit(true);
                item := item^.Next;
            end;
        end else if MatchWildcard(name, argument^.Value) then exit(true);
        argument := argument^.Next;
    end;
    ContentPatternMatches := false;
end;

function ContentNameAccepted(name : PChar; var options : TContentOptions) : Boolean;
begin
    ContentNameAccepted := ((options.Filter = nil) or ContentPatternMatches(name, options.Filter)) and
        ((options.Include = nil) or ContentPatternMatches(name, options.Include)) and
        not ContentPatternMatches(name, options.Exclude);
end;

function WriteContentFile(var session : TAshSession; path : PChar; var options : TContentOptions) : Boolean;
var
    stream      : TAshFileStream;
    mode        : TAshFileMode;
    count       : uint32;
    offset      : uint32;
    empty       : char;
    success     : Boolean;
    encoded     : PAshValue;
    data        : PUInt8;
    size        : uint32;
    kind        : TAshEncodingKind;
    bom         : Boolean;

begin
    WriteContentFile := false;
    if (options.Action = caClear) and (session.Host.ClearItem = nil) then begin
        { Clearing an item requires an existing path. }
        if not session.Host.OpenStream(session.Host.Context, path, afmRead, stream) then begin
            exit(ReportPathError(session, 'Clear-Content: could not open the existing file.', path));
        end;
        session.Host.CloseStream(session.Host.Context, stream);
    end;
    if not ShouldProcess(session, path, nil) then exit(true);
    if (session.Host.ClearItem <> nil) and
       ((options.Action = caClear) or ((options.Action = caSet) and (options.WriteLength = 0) and not options.Bom)) then begin
        success := session.Host.ClearItem(session.Host.Context, path, options.Action = caSet);
        if not success then success := ReportPathError(session, 'Ash: could not clear content.', path)
        else if options.PassThru then success := EmitValue(session, options.WrittenValues);
        exit(success);
    end;
    mode := afmReplace;
    if options.Action = caAdd then mode := afmAppend;
    encoded := nil;
    data := PUInt8(options.WriteBuffer);
    size := options.WriteLength;
    if (options.Action = caSet) and not options.Bytes then begin
        encoded := EncodeText(session.Arena^, options.WriteBuffer, options.WriteLength, options.Encoding, options.Bom);
        if encoded = nil then begin
            WriteError(session, 'Set-Content: could not encode text.');
            exit;
        end;
    end;
    if not session.Host.OpenStream(session.Host.Context, path, mode, stream) then begin
        ReleaseValue(session.Arena^, encoded);
        exit(ReportPathError(session, 'Ash: could not open the content destination.', path));
    end;
    if (options.Action = caAdd) and stream.Device then begin
        session.Host.CloseStream(session.Host.Context, stream);
        WriteError(session, 'Add-Content: append is unavailable on this device.');
        exit;
    end;
    if (options.Action = caAdd) and not options.Bytes then begin
        kind := options.Encoding;
        bom := options.Bom and (stream.Offset = 0);
        if (stream.Offset > 0) and not options.ExplicitEncoding then
            if not DetectFileEncoding(session.Host, path, kind) then begin
                session.Host.CloseStream(session.Host.Context, stream);
                WriteError(session, 'Add-Content: could not determine the existing file encoding.');
                exit;
            end;
        encoded := EncodeText(session.Arena^, options.WriteBuffer, options.WriteLength, kind, bom);
        if encoded = nil then begin
            session.Host.CloseStream(session.Host.Context, stream);
            WriteError(session, 'Add-Content: could not encode text.');
            exit;
        end;
    end;
    if encoded <> nil then begin
        data := encoded^.Bytes;
        size := encoded^.ByteCount;
    end;
    offset := 0;
    success := true;
    if size = 0 then begin
        if stream.Device then begin
            empty := #0;
            session.Host.WriteStream(session.Host.Context, stream, @empty, 0);
        end;
    end else begin
        while offset < size do begin
            count := session.Host.WriteStream(session.Host.Context, stream, @data[offset], size - offset);
            if (count = 0) or (count > size - offset) then begin
                success := false;
                break;
            end;
            inc(offset, count);
            { A device may replace its entire value on each write. }
            if stream.Device and (offset <> size) then begin
                success := false;
                break;
            end;
        end;
    end;
    session.Host.CloseStream(session.Host.Context, stream);
    ReleaseValue(session.Arena^, encoded);
    if not success then success := ReportPathError(session, 'Ash: could not write all content.', path)
    else if options.PassThru then success := EmitValue(session, options.WrittenValues);
    WriteContentFile := success;
end;

function ProcessContentFile(var session : TAshSession; path : PChar; var options : TContentOptions) : Boolean;
begin
    if options.Action = caRead then exit(ReadContentFile(session, path, options));
    ProcessContentFile := WriteContentFile(session, path, options);
end;

function ReadContentPath(var session : TAshSession; path : PChar; var options : TContentOptions) : Boolean;
var
    listing   : TAshDirectoryListing;
    entry     : PAshDirectoryEntry;
    boundary : uint32;
    index     : uint32;
    wildcard  : Boolean;
    parent    : PChar;
    fullPath  : PChar;
    matched   : Boolean;
    success   : Boolean;

begin
    ReadContentPath := false;
    if (path = nil) or (path^ = #0) then begin
        WriteError(session, 'Ash: an item path is required.');
        exit;
    end;
    boundary := TextLength(path);
    while (boundary > 0) and (path[boundary - 1] <> '/') do dec(boundary);
    wildcard := false;
    if not options.Literal then begin
        index := 0;
        while path[index] <> #0 do begin
            if path[index] in ['*', '?'] then begin
                if index < boundary then begin
                    WriteError(session, 'Ash: wildcard directory components are not supported yet.');
                    exit;
                end;
                wildcard := true;
            end;
            inc(index);
        end;
    end;
    if not wildcard then begin
        if not ContentNameAccepted(@path[boundary], options) then exit(true);
        exit(ProcessContentFile(session, path, options));
    end;
    if session.Host.ListItems = nil then begin
        WriteError(session, 'Ash: wildcard path discovery is unavailable.');
        exit;
    end;
    if boundary = 0 then parent := CopySpan(session.Arena^, '.', 1)
    else begin
        index := boundary;
        if index > 1 then dec(index);
        parent := CopySpan(session.Arena^, path, index);
    end;
    if parent = nil then exit;
    success := session.Host.ListItems(session.Host.Context, parent, session.Arena^, listing);
    ArenaFree(session.Arena^, parent);
    if not success then begin
        exit(ReportPathError(session, 'Ash: could not list the requested directory.', path));
    end;
    listing.First := SortDirectoryEntries(listing.First);
    entry := listing.First;
    matched := false;
    while success and (entry <> nil) do begin
        if (entry^.Kind <> adDirectory) and MatchWildcard(entry^.Name, @path[boundary]) then begin
            matched := true;
            if ContentNameAccepted(entry^.Name, options) then begin
                fullPath := JoinPath(session.Arena^, listing.Path, entry^.Name);
                success := (fullPath <> nil) and ProcessContentFile(session, fullPath, options);
                ArenaFree(session.Arena^, fullPath);
            end;
        end;
        entry := entry^.Next;
    end;
    FreeAshDirectoryListing(session.Arena^, listing);
    if not matched then exit(ReportPathError(session, 'Ash: no files matched the path.', path));
    ReadContentPath := success;
end;

function ReadContentValue(var session : TAshSession; value : PAshValue; var options : TContentOptions) : Boolean;
var
    item   : PAshValueItem;
    member : PAshProperty;

begin
    if value <> nil then begin
        case value^.Kind of
            avText: exit(ReadContentPath(session, value^.Text, options));
            avArray: begin
                item := value^.First;
                while item <> nil do begin
                    if not ReadContentValue(session, item^.Value, options) then exit(false);
                    item := item^.Next;
                end;
                exit(true);
            end;
            avObject, avHashtable: begin
                member := FindProperty(value, 'FullName');
                if member = nil then member := FindProperty(value, 'PSPath');
                if member = nil then member := FindProperty(value, 'Path');
                if (member <> nil) and (member^.Value <> nil) and (member^.Value^.Kind = avText) then
                    exit(ReadContentPath(session, member^.Value^.Text, options));
            end;
        end;
    end;
    WriteError(session, 'Ash: expected a path or an object containing a path.');
    ReadContentValue := false;
end;

function IsContentPathArgument(argument : PAshArgument) : Boolean;
begin
    IsContentPathArgument := (argument^.Binding <> nil) and
        (SameName(argument^.Binding^.Name, '-Path') or SameName(argument^.Binding^.Name, '-LiteralPath') or
         SameName(argument^.Binding^.Name, '-LP') or SameName(argument^.Binding^.Name, '-PSPath'));
end;

function CmdGetContent(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session : PAshSession;
    options : TContentOptions;
    item    : PAshArgument;
    hasPath : Boolean;

begin
    session := PAshSession(context);
    CmdGetContent := false;
    if (session^.Host.OpenStream = nil) or (session^.Host.ReadStream = nil) or (session^.Host.CloseStream = nil) then begin
        WriteError(session^, 'Get-Content: file streams are unavailable.');
        exit;
    end;
    if not ReadContentOptions(session^, arguments, options) then exit;
    hasPath := false;
    item := arguments;
    while item <> nil do begin
        if IsContentPathArgument(item) and not item^.NamedToken then hasPath := true;
        item := item^.Next;
    end;
    if session^.PipelineInput <> nil then begin
        if hasPath then begin
            WriteError(session^, 'Get-Content: specify a path or pipeline input.');
            exit;
        end;
        exit(ReadContentValue(session^, session^.PipelineInput, options));
    end;
    if not hasPath then begin
        WriteError(session^, 'Get-Content: an item path is required.');
        exit;
    end;
    item := arguments;
    while item <> nil do begin
        if not item^.NamedToken and IsContentPathArgument(item) then begin
            if item^.Resolved <> nil then begin
                if not ReadContentValue(session^, item^.Resolved, options) then exit;
            end else if not ReadContentPath(session^, item^.Value, options) then exit;
        end;
        item := item^.Next;
    end;
    CmdGetContent := true;
end;

function ReadWriteOptions(var session : TAshSession; arguments : PAshArgument; action : TContentAction; var options : TContentOptions) : Boolean;
var
    encoding : PAshArgument;

begin
    ReadWriteOptions := false;
    options.Action := action;
    options.WriteBuffer := nil;
    options.WriteLength := 0;
    options.WriteCapacity := 0;
    options.WrittenValues := nil;
    if not ReadContentPathOptions(session, arguments, options) then exit;
    options.NoNewline := BoundArgument(arguments, '-NoNewline') <> nil;
    options.PassThru := BoundArgument(arguments, '-PassThru') <> nil;
    options.Bytes := BoundArgument(arguments, '-AsByteStream') <> nil;
    options.Encoding := aeUtf8;
    options.ExplicitEncoding := false;
    options.Bom := false;
    encoding := BoundArgument(arguments, '-Encoding');
    if not options.Bytes and (encoding <> nil) then begin
        options.ExplicitEncoding := true;
        if not ResolveEncoding(encoding^.Resolved, encoding^.Value, options.Encoding, options.Bom) then begin
            WriteError(session, 'Ash: this content encoding is not supported yet.');
            exit;
        end;
    end;
    ReadWriteOptions := true;
end;

function AddWriteByte(var arena : TAshArena; var options : TContentOptions; value : char) : Boolean;
begin
    AddWriteByte := AddContentByte(arena, options.WriteBuffer, options.WriteLength, options.WriteCapacity, value);
end;

function EncodeContentValue(var session : TAshSession; var options : TContentOptions; value : PAshValue) : Boolean;
var
    item    : PAshValueItem;
    text    : PChar;
    cursor  : PChar;
    written : PAshValue;
    digits  : array[0..20] of char;
    success : Boolean;
    index   : uint32;

begin
    if value = nil then exit(true);
    if value^.Kind = avBytes then begin
        index := 0;
        while index < value^.ByteCount do begin
            if options.Bytes and not options.PassThru then
                success := AddWriteByte(session.Arena^, options, char(value^.Bytes[index]))
            else begin
                written := NewTypedInteger(session.Arena^, value^.Bytes[index], aikByte);
                success := (written <> nil) and EncodeContentValue(session, options, written);
                ReleaseValue(session.Arena^, written);
            end;
            if not success then exit(false);
            inc(index);
        end;
        exit(true);
    end;
    if value^.Kind = avArray then begin
        item := value^.First;
        while item <> nil do begin
            if not EncodeContentValue(session, options, item^.Value) then exit(false);
            item := item^.Next;
        end;
        exit(true);
    end;
    EncodeContentValue := false;
    if options.Bytes then begin
        if (value^.Kind <> avInteger) or (value^.Number < 0) or (value^.Number > 255) then begin
            WriteError(session, 'Ash: AsByteStream requires integer byte values between 0 and 255.');
            exit;
        end;
        if not AddWriteByte(session.Arena^, options, char(value^.Number)) then exit;
        if options.PassThru then exit(AppendValue(session.Arena^, options.WrittenValues, value));
        exit(true);
    end;
    text := ValueText(value, @digits[0]);
    cursor := text;
    while cursor^ <> #0 do begin
        if not AddWriteByte(session.Arena^, options, cursor^) then exit;
        inc(cursor);
    end;
    if not options.NoNewline then
        if not AddWriteByte(session.Arena^, options, #10) then exit;
    if options.PassThru then begin
        written := NewText(session.Arena^, text);
        success := (written <> nil) and AppendValue(session.Arena^, options.WrittenValues, written);
        ReleaseValue(session.Arena^, written);
        if not success then exit;
    end;
    EncodeContentValue := true;
end;

function IsWriteValueArgument(argument : PAshArgument; var options : TContentOptions) : Boolean;
begin
    IsWriteValueArgument := (argument^.Binding <> nil) and not argument^.NamedToken and
        (SameName(argument^.Binding^.Name, '-Value') or
         (options.Literal and (options.Action <> caClear) and SameName(argument^.Binding^.Name, '-Path')));
end;

function IsWritePathArgument(argument : PAshArgument; var options : TContentOptions) : Boolean;
begin
    IsWritePathArgument := not argument^.NamedToken and IsContentPathArgument(argument) and not IsWriteValueArgument(argument, options);
end;

function EncodeContentArgument(var session : TAshSession; var options : TContentOptions; argument : PAshArgument) : Boolean;
var
    value : PAshValue;

begin
    if (argument^.Resolved <> nil) or argument^.IsVariable or argument^.IsExpression then
        exit(EncodeContentValue(session, options, argument^.Resolved));
    value := NewText(session.Arena^, argument^.Value);
    EncodeContentArgument := (value <> nil) and EncodeContentValue(session, options, value);
    ReleaseValue(session.Arena^, value);
end;

function PrepareWriteContent(var session : TAshSession; arguments : PAshArgument; var options : TContentOptions; hasPath, hasValue : Boolean) : Boolean;
var
    item : PAshArgument;

begin
    PrepareWriteContent := false;
    if options.Action = caClear then exit(true);
    if options.PassThru then begin
        options.WrittenValues := NewArray(session.Arena^);
        if options.WrittenValues = nil then exit;
    end;
    if not hasValue then begin
        if hasPath and (session.PipelineInput <> nil) then
            exit(EncodeContentValue(session, options, session.PipelineInput));
        WriteError(session, 'Ash: content values are required.');
        exit;
    end;
    item := arguments;
    while item <> nil do begin
        if IsWriteValueArgument(item, options) then
            if not EncodeContentArgument(session, options, item) then exit;
        item := item^.Next;
    end;
    PrepareWriteContent := true;
end;

function ProcessWritePaths(var session : TAshSession; arguments : PAshArgument; var options : TContentOptions; hasPath : Boolean) : Boolean;
var
    item : PAshArgument;

begin
    if not hasPath then exit(ReadContentValue(session, session.PipelineInput, options));
    item := arguments;
    while item <> nil do begin
        if IsWritePathArgument(item, options) then begin
            if item^.Resolved <> nil then begin
                if not ReadContentValue(session, item^.Resolved, options) then exit(false);
            end else if not ReadContentPath(session, item^.Value, options) then exit(false);
        end;
        item := item^.Next;
    end;
    ProcessWritePaths := true;
end;

function CmdWriteContent(context : Pointer; arguments : PAshArgument; action : TContentAction) : Boolean;
var
    session  : PAshSession;
    options  : TContentOptions;
    item     : PAshArgument;
    hasPath  : Boolean;
    hasValue : Boolean;
    success  : Boolean;

begin
    session := PAshSession(context);
    CmdWriteContent := false;
    if (session^.Host.OpenStream = nil) or (session^.Host.ReadStream = nil) or
       (session^.Host.WriteStream = nil) or (session^.Host.CloseStream = nil) then begin
        WriteError(session^, 'Ash: file streams are unavailable.');
        exit;
    end;
    if not ReadWriteOptions(session^, arguments, action, options) then exit;
    hasPath := false;
    hasValue := false;
    item := arguments;
    while item <> nil do begin
        if IsWritePathArgument(item, options) then hasPath := true;
        if IsWriteValueArgument(item, options) then hasValue := true;
        item := item^.Next;
    end;
    if not hasPath and (session^.PipelineInput = nil) then begin
        WriteError(session^, 'Ash: an item path is required.');
        exit;
    end;
    if hasPath and (session^.PipelineInput <> nil) and (hasValue or (action = caClear)) then begin
        WriteError(session^, 'Ash: explicit and pipeline content arguments conflict.');
        exit;
    end;
    success := PrepareWriteContent(session^, arguments, options, hasPath, hasValue);
    if success then success := ProcessWritePaths(session^, arguments, options, hasPath)
    else WriteError(session^, 'Ash: could not prepare content for writing.');
    ArenaFree(session^.Arena^, options.WriteBuffer);
    ReleaseValue(session^.Arena^, options.WrittenValues);
    CmdWriteContent := success;
end;

function CmdSetContent(context : Pointer; arguments : PAshArgument) : Boolean;
begin
    CmdSetContent := CmdWriteContent(context, arguments, caSet);
end;

function CmdAddContent(context : Pointer; arguments : PAshArgument) : Boolean;
begin
    CmdAddContent := CmdWriteContent(context, arguments, caAdd);
end;

function CmdClearContent(context : Pointer; arguments : PAshArgument) : Boolean;
begin
    CmdClearContent := CmdWriteContent(context, arguments, caClear);
end;

function CmdWatchItem(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session  : PAshSession;
    path     : PChar;
    text     : PChar;
    scope    : TAshWatchScope;
    timeout  : uint64;
    revision : uint64;
    previous : uint64;
    stream   : TAshFileStream;
    status   : TAshWatchResult;
    result   : PAshValue;
    number   : PAshValue;
    success  : Boolean;

begin
    session := PAshSession(context);
    CmdWatchItem := false;
    if (session^.Host.OpenWatch = nil) or (session^.Host.WatchRevision = nil) or
       (session^.Host.AwaitRevision = nil) or (session^.Host.CloseStream = nil) then begin
        WriteError(session^, 'Watch-Item: change notifications are unavailable.');
        exit;
    end;
    path := ParameterText(arguments, '-Path');
    if (path = nil) or (path^ = #0) then exit(ReportPathError(session^, 'Watch-Item: a path is required.', path));
    scope := awsObject;
    text := ParameterText(arguments, '-Scope');
    if text <> nil then begin
        if SameName(text, 'Children') then scope := awsChildren
        else if SameName(text, 'Subtree') then scope := awsSubtree
        else if not SameName(text, 'Object') then begin
            WriteError(session^, 'Watch-Item: Scope must be Object, Children or Subtree.');
            exit;
        end;
    end;
    timeout := High(uint64);
    text := ParameterText(arguments, '-TimeoutMilliseconds');
    if text <> nil then
        if not ParseUnsigned(text, timeout) or (timeout > High(uint32)) then begin
            WriteError(session^, 'Watch-Item: invalid timeout.');
            exit;
        end;
    if not session^.Host.OpenWatch(session^.Host.Context, path, stream) then
        exit(ReportPathError(session^, 'Watch-Item: could not open the requested item.', path));
    success := session^.Host.WatchRevision(session^.Host.Context, stream.Handle, scope, revision);
    text := ParameterText(arguments, '-Revision');
    if success and (text <> nil) then success := ParseUnsigned(text, revision);
    if success then begin
        previous := revision;
        status := WaitForItemChange(session^, stream.Handle, scope, revision, timeout);
        success := status <> awrFailed;
    end else status := awrFailed;
    session^.Host.CloseStream(session^.Host.Context, stream);
    if not success then exit(ReportPathError(session^, 'Watch-Item: change notifications failed or are unsupported.', path));
    if status in [awrTimeout, awrCancelled] then exit(true);
    result := NewObject(session^.Arena^);
    if result = nil then exit;
    success := AddTextProperty(session^.Arena^, result, 'Path', path, true);
    number := NewUnsignedInteger(session^.Arena^, previous);
    success := success and (number <> nil) and AddProperty(session^.Arena^, result, 'PreviousRevision', number, true);
    ReleaseValue(session^.Arena^, number);
    number := NewUnsignedInteger(session^.Arena^, revision);
    success := success and (number <> nil) and AddProperty(session^.Arena^, result, 'Revision', number, true);
    ReleaseValue(session^.Arena^, number);
    success := success and AddBooleanProperty(session^.Arena^, result, 'Changed', previous <> revision, true);
    if success then success := EmitValue(session^, result);
    ReleaseValue(session^.Arena^, result);
    CmdWatchItem := success;
end;

function RegisterContentWriters(var arena : TAshArena; ownerModule : PAshModule) : Boolean;
const
    COMMANDS : array[0..2] of PChar = ('Set-Content', 'Add-Content', 'Clear-Content');

var
    index : uint32;
    name  : PChar;

begin
    RegisterContentWriters := false;
    if not AddNativeCommand(arena, ownerModule, 'Set-Content', @CmdSetContent, true) or
       not AddNativeCommand(arena, ownerModule, 'Add-Content', @CmdAddContent, true) or
       not AddNativeCommand(arena, ownerModule, 'Clear-Content', @CmdClearContent, true) then exit;
    for index := 0 to High(COMMANDS) do begin
        name := COMMANDS[index];
        if not AddParameter(arena, ownerModule, name, '-Path', apkList, 0, true) or
           not AddParameter(arena, ownerModule, name, '-LiteralPath', apkList, -1, true) or
           not AddParameter(arena, ownerModule, name, '-LP', apkList, -1, true) or
           not AddParameter(arena, ownerModule, name, '-PSPath', apkList, -1, true) or
           not AddParameter(arena, ownerModule, name, '-Filter', apkValue, -1, true) or
           not AddParameter(arena, ownerModule, name, '-Include', apkList, -1, true) or
           not AddParameter(arena, ownerModule, name, '-Exclude', apkList, -1, true) or
           not AddShouldProcessParameters(arena, FindModuleCommand(ownerModule, name)) or
           not AddParameter(arena, ownerModule, name, '-Force', apkSwitch, -1, false) or
           not AddParameter(arena, ownerModule, name, '-Credential', apkValue, -1, false) or
           not AddParameter(arena, ownerModule, name, '-Stream', apkValue, -1, false) then exit;
        if index < 2 then begin
            if not AddParameter(arena, ownerModule, name, '-Value', apkRemaining, 1, true) or
               not AddParameter(arena, ownerModule, name, '-NoNewline', apkSwitch, -1, true) or
               not AddParameter(arena, ownerModule, name, '-PassThru', apkSwitch, -1, true) or
               not AddParameter(arena, ownerModule, name, '-Encoding', apkValue, -1, true) or
               not AddParameter(arena, ownerModule, name, '-AsByteStream', apkSwitch, -1, true) then exit;
        end;
    end;
    RegisterContentWriters := SetAlias(arena, ownerModule, 'sc', 'Set-Content') and
        SetAlias(arena, ownerModule, 'ac', 'Add-Content') and
        SetAlias(arena, ownerModule, 'clc', 'Clear-Content');
end;

function EmitAliasInfo(var session : TAshSession; command : PAshCommand) : Boolean;
var
    value    : PAshValue;
    complete : Boolean;

begin
    value := NewObject(session.Arena^);
    complete := (value <> nil) and
        AddTextProperty(session.Arena^, value, 'Name', PublishedCommandName(command), true) and
        AddTextProperty(session.Arena^, value, 'Definition', PublishedAliasTarget(command), true) and
        AddTextProperty(session.Arena^, value, 'CommandType', 'Alias', false) and
        AddTextProperty(session.Arena^, value, 'Source', command^.Owner^.Name, false);
    EmitAliasInfo := EmitObject(session, value, complete);
end;

function CmdSetAlias(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session     : PAshSession;
    ownerModule : PAshModule;
    name        : PChar;
    target      : PChar;
    scope       : PAshScope;
    command     : PAshCommand;
    existing    : Boolean;

begin
    session := PAshSession(context);
    CmdSetAlias := false;
    name := ParameterText(arguments, '-Name');
    target := ParameterText(arguments, '-Value');
    if (name = nil) or (target = nil) then begin
        WriteError(session^, 'Set-Alias requires an alias name and a command name.');
        exit;
    end;
    if not ShouldProcess(session^, name, nil) then exit(true);
    scope := session^.Scope;
    while (scope <> nil) and (scope^.ModuleOwner = nil) do scope := scope^.Parent;
    if scope <> nil then ownerModule := scope^.ModuleOwner else ownerModule := FindModule(session^.Modules, 'Ash.Core');
    existing := FindModuleCommand(ownerModule, name) <> nil;
    CmdSetAlias := SetAlias(session^.Arena^, ownerModule, name, target);
    if not CmdSetAlias then WriteError(session^, 'Set-Alias: could not set alias.');
    if CmdSetAlias then begin
        command := FindModuleCommand(ownerModule, name);
        if scope = nil then begin
            command^.Exported := true;
            command^.Unqualified := true;
        end;
        if not existing and (scope <> nil) and (session^.ImportingModule <> ownerModule) then begin
            command^.Exported := false;
            command^.Unqualified := false;
        end;
        if BoundArgument(arguments, '-PassThru') <> nil then CmdSetAlias := EmitAliasInfo(session^, command);
    end;
end;

function CmdNewAlias(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session : PAshSession;
    scope   : PAshScope;
    name    : PChar;
    command : PAshCommand;

begin
    session := PAshSession(context);
    name := ParameterText(arguments, '-Name');
    if name = nil then exit(false);
    scope := session^.Scope;
    while (scope <> nil) and (scope^.ModuleOwner = nil) do scope := scope^.Parent;
    if scope <> nil then command := FindModuleCommand(scope^.ModuleOwner, name)
    else command := FindCommand(session^.Modules, name);
    if (command <> nil) and (command^.AliasTarget <> nil) and (BoundArgument(arguments, '-Force') = nil) then begin
        WriteError(session^, 'New-Alias: alias already exists.');
        exit(false);
    end;
    CmdNewAlias := CmdSetAlias(context, arguments);
end;

function CmdRemoveAlias(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session : PAshSession;
    owner   : PAshModule;
    command : PAshCommand;
    name    : PChar;
    found   : Boolean;

begin
    session := PAshSession(context);
    name := ParameterText(arguments, '-Name');
    if name = nil then exit(false);
    owner := session^.Modules.First;
    found := false;
    while owner <> nil do begin
        command := owner^.Commands;
        while command <> nil do begin
            if (command^.AliasTarget <> nil) and command^.Exported and command^.Unqualified and
               MatchWildcard(PublishedCommandName(command), name) and (FindCommand(session^.Modules, PublishedCommandName(command)) = command) then begin
                found := true;
                if ShouldProcess(session^, PublishedCommandName(command), nil) then begin
                    command^.Unqualified := false;
                    if SameName(owner^.Name, 'Ash.Core') then command^.Exported := false;
                end;
            end;
            command := command^.Next;
        end;
        owner := owner^.Next;
    end;
    if not found then exit(WriteNonTerminatingError(session^, 'Remove-Alias: no matching alias.'));
    CmdRemoveAlias := true;
end;

function CmdGetAlias(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session     : PAshSession;
    ownerModule : PAshModule;
    command     : PAshCommand;
    name        : PChar;
    definition  : PChar;
    exclude     : PChar;
    scope       : PChar;
    currentScope : PAshScope;

begin
    session := PAshSession(context);
    name := ParameterText(arguments, '-Name');
    definition := ParameterText(arguments, '-Definition');
    exclude := ParameterText(arguments, '-Exclude');
    scope := ParameterText(arguments, '-Scope');
    if (name <> nil) and (definition <> nil) then begin
        WriteError(session^, 'Get-Alias: specify Name or Definition.');
        exit(false);
    end;
    if (scope <> nil) and not SameName(scope, 'Local') and not SameName(scope, 'Global') and not SameName(scope, '0') then begin
        WriteError(session^, 'Get-Alias: only the current session scope is available.');
        exit(false);
    end;
    ownerModule := session^.Modules.First;
    currentScope := session^.Scope;
    while (currentScope <> nil) and (currentScope^.ModuleOwner = nil) do currentScope := currentScope^.Parent;
    while ownerModule <> nil do begin
        command := ownerModule^.Commands;
        while command <> nil do begin
            if (command^.AliasTarget <> nil) and (((ownerModule^.NestedOwner = nil) and command^.Exported and command^.Unqualified) or
               ((currentScope <> nil) and (currentScope^.ModuleOwner = ownerModule))) then begin
                if Matches(PublishedCommandName(command), name) and Matches(PublishedAliasTarget(command), definition) and
                    ((exclude = nil) or ((definition = nil) and not MatchWildcard(PublishedCommandName(command), exclude)) or
                    ((definition <> nil) and not MatchWildcard(PublishedAliasTarget(command), exclude))) then begin
                    if not EmitAliasInfo(session^, command) then exit(false);
                end;
            end;
            command := command^.Next;
        end;
        ownerModule := ownerModule^.Next;
    end;
    CmdGetAlias := true;
end;

function CmdGetHistory(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session     : PAshSession;
    entry       : PAshHistoryEntry;
    value       : PAshValue;
    id          : sint64;
    count       : sint64;
    first       : uint32;
    stop        : uint32;
    index       : uint32;
    statusText  : PChar;
    complete    : Boolean;
    text        : PChar;

begin
    session := PAshSession(context);
    CmdGetHistory := false;
    id := 0;
    count := -1;
    text := ParameterText(arguments, '-Count');
    if (text <> nil) and (not ParseInteger(text, count) or (count < 0)) then begin
        WriteError(session^, 'Get-History: -Count requires a nonnegative integer.');
        exit;
    end;
    text := ParameterText(arguments, '-Id');
    if (text <> nil) and (not ParseInteger(text, id) or (id <= 0)) then begin
        WriteError(session^, 'Get-History: -Id requires a positive history ID.');
        exit;
    end;
    stop := session^.History.Count;
    if id <> 0 then begin
        index := 0;
        while index < stop do begin
            entry := HistoryAt(session^.History, index);
            if entry^.Id = id then break;
            inc(index);
        end;
        if index = stop then begin
            WriteError(session^, 'Get-History: history ID was not found.');
            exit;
        end;
        stop := index + 1;
        if count = -1 then count := 1;
    end;
    first := 0;
    if (count >= 0) and (count < stop) then first := stop - uint32(count);
    index := first;
    while index < stop do begin
        entry := HistoryAt(session^.History, index);
        if entry^.Completed then statusText := 'Completed' else statusText := 'Failed';
        value := NewObject(session^.Arena^);
        complete := (value <> nil) and
            AddIntegerProperty(session^.Arena^, value, 'Id', entry^.Id, true) and
            AddTextProperty(session^.Arena^, value, 'CommandLine', entry^.CommandLine, true) and
            AddTextProperty(session^.Arena^, value, 'ExecutionStatus', statusText, false);
        if not EmitObject(session^, value, complete) then exit;
        inc(index);
    end;
    CmdGetHistory := true;
end;

function CmdClearHistory(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session : PAshSession;
    entry   : PAshHistoryEntry;
    text    : PChar;
    pattern : PChar;
    id      : sint64;
    count   : sint64;
    index   : uint32;
    newest  : Boolean;
    digits  : array[0..20] of char;

begin
    session := PAshSession(context);
    text := ParameterText(arguments, '-Id');
    pattern := ParameterText(arguments, '-CommandLine');
    id := 0;
    if (text <> nil) and ((pattern <> nil) or not ParseInteger(text, id) or (id <= 0)) then exit(false);
    count := session^.History.Count;
    text := ParameterText(arguments, '-Count');
    if (text <> nil) and (not ParseInteger(text, count) or (count < 0)) then exit(false);
    newest := BoundArgument(arguments, '-Newest') <> nil;
    if newest then index := session^.History.Count else index := 0;
    while (count > 0) and (session^.History.Count > 0) do begin
        if newest then begin
            if index = 0 then break;
            dec(index);
        end else if index >= session^.History.Count then break;
        entry := HistoryAt(session^.History, index);
        if ((id = 0) or (entry^.Id = id)) and ((pattern = nil) or MatchWildcard(entry^.CommandLine, pattern)) then begin
            dec(count);
            if ShouldProcess(session^, IntegerText(entry^.Id, @digits[0]), nil) then RemoveHistoryAt(session^.Arena^, session^.History, index)
            else if not newest then inc(index);
        end else if not newest then inc(index);
    end;
    CmdClearHistory := true;
end;

function CmdInvokeHistory(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session : PAshSession;
    entry   : PAshHistoryEntry;
    text    : PChar;
    line    : PChar;
    id      : sint64;
    index   : uint32;
    numeric : Boolean;
    success : Boolean;

begin
    session := PAshSession(context);
    text := ParameterText(arguments, '-Id');
    numeric := (text <> nil) and ParseInteger(text, id);
    index := session^.History.Count;
    while index > 0 do begin
        dec(index);
        entry := HistoryAt(session^.History, index);
        if (text = nil) or (numeric and (entry^.Id = id)) or
           (not numeric and StartsWithName(entry^.CommandLine, text, TextLength(text))) then begin
            line := CopySpan(session^.Arena^, entry^.CommandLine, TextLength(entry^.CommandLine));
            if line = nil then exit(false);
            success := true;
            if ShouldProcess(session^, line, nil) then success := ExecuteSource(session^, line, TextLength(line));
            ArenaFree(session^.Arena^, line);
            exit(success);
        end;
    end;
    WriteError(session^, 'Invoke-History: no matching history entry.');
    CmdInvokeHistory := false;
end;

function CmdImportModule(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session : PAshSession;
    argument : PAshArgument;
    item    : PAshValueItem;
    imported : PAshModule;
    value   : PAshValue;
    minimum : PChar;
    maximum : PChar;
    required : PChar;
    force   : Boolean;
    noClobber : Boolean;
    passThru : Boolean;
    success : Boolean;
    found   : Boolean;
    options : TAshImportOptions;

begin
    session := PAshSession(context);
    minimum := ParameterText(arguments, '-MinimumVersion');
    maximum := ParameterText(arguments, '-MaximumVersion');
    required := ParameterText(arguments, '-RequiredVersion');
    force := BoundArgument(arguments, '-Force') <> nil;
    noClobber := BoundArgument(arguments, '-NoClobber') <> nil;
    passThru := BoundArgument(arguments, '-PassThru') <> nil;
    options.Prefix := ParameterText(arguments, '-Prefix');
    options.Functions := nil;
    options.Aliases := nil;
    options.Variables := nil;
    success := AppendModulePatterns(session^.Arena^, arguments, '-Function', options.Functions) and
        AppendModulePatterns(session^.Arena^, arguments, '-Alias', options.Aliases) and
        AppendModulePatterns(session^.Arena^, arguments, '-Variable', options.Variables);
    if not success then WriteError(session^, 'Import-Module: member filters must be strings.');
    found := false;
    argument := arguments;
    while success and (argument <> nil) do begin
        if not argument^.NamedToken and (argument^.Binding <> nil) and SameName(argument^.Binding^.Name, '-Name') then begin
            found := true;
            if (argument^.Resolved <> nil) and (argument^.Resolved^.Kind = avArray) then begin
                item := argument^.Resolved^.First;
                while success and (item <> nil) do begin
                    success := (item^.Value <> nil) and (item^.Value^.Kind = avText) and
                        ImportModuleFiltered(session^, item^.Value^.Text, minimum, maximum, required, force, noClobber, options, imported);
                    if success and passThru then begin
                        value := ModuleRecord(session^, imported);
                        success := EmitObject(session^, value, value <> nil);
                    end;
                    item := item^.Next;
                end;
            end else begin
                success := ImportModuleFiltered(session^, argument^.Value, minimum, maximum, required, force, noClobber, options, imported);
                if success and passThru then begin
                    value := ModuleRecord(session^, imported);
                    success := EmitObject(session^, value, value <> nil);
                end;
            end;
        end;
        argument := argument^.Next;
    end;
    ReleaseValue(session^.Arena^, options.Functions);
    ReleaseValue(session^.Arena^, options.Aliases);
    ReleaseValue(session^.Arena^, options.Variables);
    if success and not found then WriteError(session^, 'Import-Module: Name is required.');
    CmdImportModule := success and found;
end;

function CmdClearHost(context : Pointer; arguments : PAshArgument) : Boolean;
begin
    WriteText(PAshSession(context)^, #27'[2J'#27'[H');
    CmdClearHost := true;
end;

function CmdExit(context : Pointer; arguments : PAshArgument) : Boolean;
begin
    PAshSession(context)^.Running := false;
    CmdExit := true;
end;

function AbsoluteItemPath(var session : TAshSession; path : PChar) : PChar;
var
    combined : PChar;
    cwd      : PChar;
    position : uint32;
    start    : uint32;
    length   : uint32;
    used     : uint32;
    index    : uint32;

begin
    AbsoluteItemPath := nil;
    if (path = nil) or (path^ = #0) then exit;
    if path^ = '/' then combined := CopySpan(session.Arena^, path, TextLength(path))
    else begin
        if session.Host.GetLocation = nil then exit;
        cwd := session.Host.GetLocation(session.Host.Context, session.Arena^);
        combined := JoinPath(session.Arena^, cwd, path);
        ArenaFree(session.Arena^, cwd);
    end;
    if combined = nil then exit;
    position := 0;
    used := 1;
    while combined[position] <> #0 do begin
        while combined[position] = '/' do inc(position);
        start := position;
        while not (combined[position] in ['/', #0]) do inc(position);
        length := position - start;
        if length = 0 then break;
        if (length = 1) and (combined[start] = '.') then continue;
        if (length = 2) and (combined[start] = '.') and (combined[start + 1] = '.') then begin
            if used > 1 then begin
                while (used > 1) and (combined[used - 1] <> '/') do dec(used);
                if used > 1 then dec(used);
            end;
            continue;
        end;
        if used > 1 then begin
            combined[used] := '/';
            inc(used);
        end;
        for index := 0 to length - 1 do combined[used + index] := combined[start + index];
        inc(used, length);
    end;
    combined[0] := '/';
    combined[used] := #0;
    AbsoluteItemPath := combined;
end;

function PathLeaf(path : PChar) : PChar;
var
    index : uint32;

begin
    index := TextLength(path);
    while (index > 0) and (path[index - 1] <> '/') do dec(index);
    PathLeaf := @path[index];
end;

function PathParent(var arena : TAshArena; path : PChar) : PChar;
var
    length : uint32;

begin
    length := PtrUInt(PathLeaf(path)) - PtrUInt(path);
    if length > 1 then dec(length);
    PathParent := CopySpan(arena, path, length);
end;

function ItemPathArgument(arguments : PAshArgument) : PChar;
begin
    ItemPathArgument := ParameterText(arguments, '-LiteralPath');
    if ItemPathArgument = nil then ItemPathArgument := ParameterText(arguments, '-Path');
end;

function ReadItemInfo(var session : TAshSession; path : PChar; var kind : TAshDirectoryKind; var length : uint32) : Boolean;
begin
    ReadItemInfo := (session.Host.ItemInfo <> nil) and session.Host.ItemInfo(session.Host.Context, path, kind, length);
end;

function EmitPathItem(var session : TAshSession; path : PChar; kind : TAshDirectoryKind; length : uint32) : Boolean;
var
    item   : TAshDirectoryEntry;
    parent : PChar;

begin
    parent := PathParent(session.Arena^, path);
    if parent = nil then exit(false);
    item.Next := nil;
    item.FullPath := path;
    item.Name := PathLeaf(path);
    if SameName(path, '/') then item.Name := '/';
    item.Kind := kind;
    item.Size := length;
    EmitPathItem := EmitDirectoryEntry(session, parent, @item);
    ArenaFree(session.Arena^, parent);
end;

function CmdJoinPath(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session : PAshSession;
    joined  : PChar;
    child   : PChar;
    parent  : PChar;

begin
    session := PAshSession(context);
    parent := ParameterText(arguments, '-Path');
    child := ParameterText(arguments, '-ChildPath');
    if (parent = nil) or (child = nil) then begin
        WriteError(session^, 'Join-Path: Path and ChildPath are required.');
        exit(false);
    end;
    while child^ = '/' do inc(child);
    joined := JoinPath(session^.Arena^, parent, child);
    CmdJoinPath := (joined <> nil) and EmitTextValue(session^, joined);
    ArenaFree(session^.Arena^, joined);
end;

function CmdSplitPath(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session : PAshSession;
    path    : PChar;
    part    : PChar;
    length  : uint32;
    value   : PAshValue;

begin
    session := PAshSession(context);
    path := ItemPathArgument(arguments);
    if path = nil then exit(false);
    if BoundArgument(arguments, '-IsAbsolute') <> nil then begin
        value := NewBoolean(session^.Arena^, path^ = '/');
        CmdSplitPath := EmitObject(session^, value, value <> nil);
        exit;
    end;
    if BoundArgument(arguments, '-Leaf') <> nil then exit(EmitTextValue(session^, PathLeaf(path)));
    if BoundArgument(arguments, '-Qualifier') <> nil then begin
        WriteError(session^, 'Split-Path: this VFS path has no drive qualifier.');
        exit(false);
    end;
    length := PtrUInt(PathLeaf(path)) - PtrUInt(path);
    if length > 1 then dec(length);
    part := CopySpan(session^.Arena^, path, length);
    CmdSplitPath := (part <> nil) and EmitTextValue(session^, part);
    ArenaFree(session^.Arena^, part);
end;

function CmdInspectItem(context : Pointer; arguments : PAshArgument; action : uint32) : Boolean;
var
    session : PAshSession;
    path    : PChar;
    kind    : TAshDirectoryKind;
    size    : uint32;
    exists  : Boolean;
    pathType : PChar;
    value   : PAshValue;

begin
    session := PAshSession(context);
    if session^.Host.ItemInfo = nil then begin
        WriteError(session^, 'Ash: the host does not provide item information.');
        exit(false);
    end;
    path := AbsoluteItemPath(session^, ItemPathArgument(arguments));
    exists := (path <> nil) and ReadItemInfo(session^, path, kind, size);
    if action = 0 then begin
        pathType := ParameterText(arguments, '-PathType');
        if exists and (pathType <> nil) then begin
            if SameName(pathType, 'Container') then exists := kind = adDirectory
            else if SameName(pathType, 'Leaf') then exists := kind <> adDirectory
            else if not SameName(pathType, 'Any') then begin
                ArenaFree(session^.Arena^, path);
                WriteError(session^, 'Test-Path: invalid PathType.');
                exit(false);
            end;
        end;
        value := NewBoolean(session^.Arena^, exists);
        CmdInspectItem := EmitObject(session^, value, value <> nil);
    end else if exists then begin
        if action = 1 then CmdInspectItem := EmitPathItem(session^, path, kind, size)
        else begin
            value := NewObject(session^.Arena^);
            CmdInspectItem := EmitObject(session^, value, (value <> nil) and
                AddTextProperty(session^.Arena^, value, 'Path', path, true));
        end;
    end else begin
        CmdInspectItem := ReportPathError(session^, 'Ash: item path was not found.', path);
    end;
    ArenaFree(session^.Arena^, path);
end;

function CmdTestPath(context : Pointer; arguments : PAshArgument) : Boolean;
begin
    CmdTestPath := CmdInspectItem(context, arguments, 0);
end;

function CmdGetItem(context : Pointer; arguments : PAshArgument) : Boolean;
begin
    CmdGetItem := CmdInspectItem(context, arguments, 1);
end;

function CmdResolvePath(context : Pointer; arguments : PAshArgument) : Boolean;
begin
    CmdResolvePath := CmdInspectItem(context, arguments, 2);
end;

function SafeItemParents(var session : TAshSession; path : PChar) : Boolean;
var
    position : uint32;
    kind     : TAshDirectoryKind;
    size     : uint32;
    valid    : Boolean;

begin
    SafeItemParents := false;
    if (path = nil) or SameName(path, '/') then exit;
    position := 1;
    while path[position] <> #0 do begin
        if path[position] = '/' then begin
            path[position] := #0;
            valid := ReadItemInfo(session, path, kind, size) and (kind = adDirectory);
            path[position] := '/';
            if not valid then exit;
        end;
        inc(position);
    end;
    SafeItemParents := true;
end;

function CmdNewItem(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session  : PAshSession;
    path     : PChar;
    combined : PChar;
    name     : PChar;
    typeName : PChar;
    kind     : TAshDirectoryKind;
    existing : TAshDirectoryKind;
    size     : uint32;
    success  : Boolean;
    value    : PChar;
    stream   : TAshFileStream;
    length   : uint32;

begin
    session := PAshSession(context);
    if (session^.Host.CreateItem = nil) or (session^.Host.ItemInfo = nil) then exit(false);
    name := ParameterText(arguments, '-Name');
    if (ItemPathArgument(arguments) = nil) and (name <> nil) then path := AbsoluteItemPath(session^, '.')
    else path := AbsoluteItemPath(session^, ItemPathArgument(arguments));
    if (path <> nil) and (name <> nil) then begin
        combined := JoinPath(session^.Arena^, path, name);
        ArenaFree(session^.Arena^, path);
        path := AbsoluteItemPath(session^, combined);
        ArenaFree(session^.Arena^, combined);
    end;
    typeName := ParameterText(arguments, '-ItemType');
    kind := adFile;
    if SameName(typeName, 'Directory') then kind := adDirectory
    else if (typeName <> nil) and not SameName(typeName, 'File') then begin
        ArenaFree(session^.Arena^, path);
        WriteError(session^, 'New-Item: ItemType must be File or Directory.');
        exit(false);
    end;
    success := SafeItemParents(session^, path) and not ReadItemInfo(session^, path, existing, size);
    value := ParameterText(arguments, '-Value');
    if (value <> nil) and (kind = adDirectory) then success := false;
    if success and ShouldProcess(session^, path, nil) then begin
        success := session^.Host.CreateItem(session^.Host.Context, path, kind);
        if success and (value <> nil) then begin
            length := TextLength(value);
            if (length = 0) and (session^.Host.ClearItem <> nil) then
                success := session^.Host.ClearItem(session^.Host.Context, path, true)
            else begin
                success := (session^.Host.OpenStream <> nil) and (session^.Host.WriteStream <> nil) and (session^.Host.CloseStream <> nil) and
                    session^.Host.OpenStream(session^.Host.Context, path, afmReplace, stream);
                if success then begin
                    success := session^.Host.WriteStream(session^.Host.Context, stream, value, length) = length;
                    session^.Host.CloseStream(session^.Host.Context, stream);
                end;
            end;
        end;
        if success then success := ReadItemInfo(session^, path, kind, size) and EmitPathItem(session^, path, kind, size);
    end;
    if not success then success := ReportPathError(session^, 'New-Item: could not create item.', path);
    ArenaFree(session^.Arena^, path);
    CmdNewItem := success;
end;

function DeleteTree(var session : TAshSession; path : PChar; recurse : Boolean; depth : uint32) : Boolean;
var
    kind    : TAshDirectoryKind;
    size    : uint32;
    listing : TAshDirectoryListing;
    item    : PAshDirectoryEntry;
    child   : PChar;
    success : Boolean;

begin
    DeleteTree := false;
    if (depth >= 64) or not ReadItemInfo(session, path, kind, size) or not (kind in [adFile, adDirectory]) then exit;
    if kind = adDirectory then begin
        if not session.Host.ListItems(session.Host.Context, path, session.Arena^, listing) then exit;
        success := recurse or (listing.First = nil);
        item := listing.First;
        while success and (item <> nil) do begin
            child := JoinPath(session.Arena^, path, item^.Name);
            success := (child <> nil) and DeleteTree(session, child, recurse, depth + 1);
            ArenaFree(session.Arena^, child);
            item := item^.Next;
        end;
        FreeAshDirectoryListing(session.Arena^, listing);
        if not success then exit;
    end;
    DeleteTree := session.Host.DeleteItem(session.Host.Context, path, kind);
end;

function CmdRemoveItem(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session : PAshSession;
    path    : PChar;
    success : Boolean;
    kind    : TAshDirectoryKind;
    size    : uint32;

begin
    session := PAshSession(context);
    path := AbsoluteItemPath(session^, ItemPathArgument(arguments));
    success := (session^.Host.DeleteItem <> nil) and SafeItemParents(session^, path) and
        ReadItemInfo(session^, path, kind, size) and (kind in [adFile, adDirectory]);
    if success and ShouldProcess(session^, path, nil) then success := DeleteTree(session^, path, BoundArgument(arguments, '-Recurse') <> nil, 0);
    if not success then success := ReportPathError(session^, 'Remove-Item: could not remove item.', path);
    ArenaFree(session^.Arena^, path);
    CmdRemoveItem := success;
end;

function CopyRegularFile(var session : TAshSession; source, destination : PChar; size : uint32) : Boolean;
var
    input   : TAshFileStream;
    output  : TAshFileStream;
    buffer  : Pointer;
    count   : uint32;
    written : uint32;
    total   : uint32;
    chunk   : uint32;
    success : Boolean;

begin
    CopyRegularFile := false;
    if (session.Host.OpenStream = nil) or (session.Host.ReadStream = nil) or (session.Host.WriteStream = nil) or (session.Host.CloseStream = nil) then exit;
    buffer := ArenaAlloc(session.Arena^, 4096);
    if buffer = nil then exit;
    success := session.Host.OpenStream(session.Host.Context, source, afmRead, input);
    if success then begin
        success := session.Host.OpenStream(session.Host.Context, destination, afmReplace, output);
        if success then begin
            total := 0;
            while success and (total < size) do begin
                chunk := size - total;
                if chunk > 4096 then chunk := 4096;
                count := session.Host.ReadStream(session.Host.Context, input, buffer, chunk);
                success := (count > 0) and (count <= chunk);
                written := 0;
                while success and (written < count) do begin
                    chunk := session.Host.WriteStream(session.Host.Context, output, Pointer(PtrUInt(buffer) + written), count - written);
                    success := (chunk > 0) and (chunk <= count - written);
                    if success then inc(written, chunk);
                end;
                if success then inc(total, count);
            end;
            session.Host.CloseStream(session.Host.Context, output);
        end;
        session.Host.CloseStream(session.Host.Context, input);
    end;
    ArenaFree(session.Arena^, buffer);
    CopyRegularFile := success;
end;

function CopyTree(var session : TAshSession; source, destination : PChar; recurse, move : Boolean; depth : uint32) : Boolean;
var
    kind    : TAshDirectoryKind;
    other   : TAshDirectoryKind;
    size    : uint32;
    unused  : uint32;
    listing : TAshDirectoryListing;
    item    : PAshDirectoryEntry;
    fromPath : PChar;
    toPath   : PChar;
    success  : Boolean;

begin
    CopyTree := false;
    if (depth >= 64) or not ReadItemInfo(session, source, kind, size) or not (kind in [adFile, adDirectory]) or
       ReadItemInfo(session, destination, other, unused) then exit;
    if not session.Host.CreateItem(session.Host.Context, destination, kind) then exit;
    if kind = adFile then begin
        CopyTree := CopyRegularFile(session, source, destination, size);
        if not CopyTree then session.Host.DeleteItem(session.Host.Context, destination, kind);
        if CopyTree and move then begin
            if not ReadItemInfo(session, source, other, unused) or (other <> adFile) or (unused <> size) then exit(false);
            CopyTree := session.Host.DeleteItem(session.Host.Context, source, adFile);
        end;
        exit;
    end;
    if not recurse then exit(true);
    if not session.Host.ListItems(session.Host.Context, source, session.Arena^, listing) then exit;
    success := true;
    item := listing.First;
    while success and (item <> nil) do begin
        fromPath := JoinPath(session.Arena^, source, item^.Name);
        toPath := JoinPath(session.Arena^, destination, item^.Name);
        success := (fromPath <> nil) and (toPath <> nil) and CopyTree(session, fromPath, toPath, true, move, depth + 1);
        ArenaFree(session.Arena^, fromPath);
        ArenaFree(session.Arena^, toPath);
        item := item^.Next;
    end;
    FreeAshDirectoryListing(session.Arena^, listing);
    if success and move then begin
        if not session.Host.ListItems(session.Host.Context, source, session.Arena^, listing) then exit(false);
        success := listing.First = nil;
        FreeAshDirectoryListing(session.Arena^, listing);
        if success then success := session.Host.DeleteItem(session.Host.Context, source, adDirectory);
    end;
    CopyTree := success;
end;

function CmdTransferItem(context : Pointer; arguments : PAshArgument; move : Boolean) : Boolean;
var
    session     : PAshSession;
    source      : PChar;
    destination : PChar;
    expanded    : PChar;
    kind        : TAshDirectoryKind;
    size        : uint32;
    length      : uint32;
    success     : Boolean;

begin
    session := PAshSession(context);
    source := AbsoluteItemPath(session^, ItemPathArgument(arguments));
    destination := AbsoluteItemPath(session^, ParameterText(arguments, '-Destination'));
    success := (session^.Host.CreateItem <> nil) and (session^.Host.DeleteItem <> nil) and
        SafeItemParents(session^, source) and ((destination <> nil) and (SameName(destination, '/') or SafeItemParents(session^, destination)));
    if success and ReadItemInfo(session^, destination, kind, size) and (kind = adDirectory) then begin
        expanded := JoinPath(session^.Arena^, destination, PathLeaf(source));
        ArenaFree(session^.Arena^, destination);
        destination := expanded;
    end;
    if success then begin
        length := TextLength(source);
        success := SafeItemParents(session^, destination) and not SameName(source, destination) and
            not (StartsWithName(destination, source, length) and (destination[length] = '/')) and
            not ReadItemInfo(session^, destination, kind, size);
    end;
    if success and ShouldProcess(session^, destination, nil) then begin
        success := CopyTree(session^, source, destination, move or (BoundArgument(arguments, '-Recurse') <> nil), move, 0);
        if success and (BoundArgument(arguments, '-PassThru') <> nil) then
            success := ReadItemInfo(session^, destination, kind, size) and EmitPathItem(session^, destination, kind, size);
    end;
    if not success then success := WriteNonTerminatingError(session^, 'Ash: item transfer failed; the destination must not already exist.');
    ArenaFree(session^.Arena^, source);
    ArenaFree(session^.Arena^, destination);
    CmdTransferItem := success;
end;

function CmdCopyItem(context : Pointer; arguments : PAshArgument) : Boolean;
begin
    CmdCopyItem := CmdTransferItem(context, arguments, false);
end;

function CmdMoveItem(context : Pointer; arguments : PAshArgument) : Boolean;
begin
    CmdMoveItem := CmdTransferItem(context, arguments, true);
end;

function CmdRenameItem(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session     : PAshSession;
    path        : PChar;
    name        : PChar;
    cursor      : PChar;
    parent      : PChar;
    destination : PChar;
    kind        : TAshDirectoryKind;
    size        : uint32;
    success     : Boolean;

begin
    session := PAshSession(context);
    path := AbsoluteItemPath(session^, ItemPathArgument(arguments));
    name := ParameterText(arguments, '-NewName');
    success := (session^.Host.RenameItem <> nil) and SafeItemParents(session^, path) and
        (name <> nil) and (name^ <> #0) and not SameName(name, '.') and not SameName(name, '..');
    cursor := name;
    while success and (cursor^ <> #0) do begin
        if cursor^ = '/' then success := false;
        inc(cursor);
    end;
    destination := nil;
    if success then begin
        parent := PathParent(session^.Arena^, path);
        destination := JoinPath(session^.Arena^, parent, name);
        ArenaFree(session^.Arena^, parent);
        success := (destination <> nil) and ReadItemInfo(session^, path, kind, size) and (kind in [adFile, adDirectory]) and
            not ReadItemInfo(session^, destination, kind, size);
    end;
    if success and ShouldProcess(session^, path, nil) then begin
        success := session^.Host.RenameItem(session^.Host.Context, path, name);
        if success and (BoundArgument(arguments, '-PassThru') <> nil) then
            success := ReadItemInfo(session^, destination, kind, size) and EmitPathItem(session^, destination, kind, size);
    end;
    if not success then success := WriteNonTerminatingError(session^, 'Rename-Item: could not rename item.');
    ArenaFree(session^.Arena^, path);
    ArenaFree(session^.Arena^, destination);
    CmdRenameItem := success;
end;

function CmdGetDate(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session : PAshSession;
    date    : TAshText;
    success : Boolean;

begin
    session := PAshSession(context);
    if session^.Host.ReadClock = nil then begin
        WriteError(session^, 'Get-Date: the host does not provide a clock.');
        exit(false);
    end;
    date.Data := nil;
    date.Length := 0;
    success := session^.Host.ReadClock(session^.Host.Context, date, session^.Arena^);
    if success then success := (date.Data <> nil) and EmitTextValue(session^, date.Data);
    ArenaFree(session^.Arena^, date.Data);
    CmdGetDate := success;
end;

function CmdStartSleep(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session : PAshSession;
    seconds : PChar;
    millis  : PChar;
    number  : sint64;

begin
    session := PAshSession(context);
    if session^.Host.Sleep = nil then begin
        WriteError(session^, 'Start-Sleep: the host does not provide a timer.');
        exit(false);
    end;
    seconds := ParameterText(arguments, '-Seconds');
    millis := ParameterText(arguments, '-Milliseconds');
    if (seconds = nil) = (millis = nil) then exit(false);
    if seconds <> nil then begin
        if not ParseInteger(seconds, number) or (number < 0) or (number > High(uint32) div 1000) then exit(false);
        number := number * 1000;
    end else if not ParseInteger(millis, number) or (number < 0) or (number > High(uint32)) then exit(false);
    CmdStartSleep := session^.Host.Sleep(session^.Host.Context, uint32(number));
end;

function CmdMeasureCommand(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session  : PAshSession;
    block    : PAshArgument;
    start    : uint64;
    finish   : uint64;
    results  : PAshValue;
    previous : PAshValue;
    value    : PAshValue;
    elapsed  : uint64;
    success  : Boolean;
    previousCapture : Boolean;
    previousFlow    : TAshFlow;

begin
    session := PAshSession(context);
    if session^.Host.MonotonicTime = nil then begin
        WriteError(session^, 'Measure-Command: the host does not provide a monotonic clock.');
        exit(false);
    end;
    block := BoundArgument(arguments, '-Expression');
    if block = nil then exit(false);
    results := NewArray(session^.Arena^);
    if results = nil then exit(false);
    previous := session^.Results;
    previousCapture := session^.Capturing;
    previousFlow := session^.Flow;
    session^.Results := results;
    session^.Capturing := true;
    success := session^.Host.MonotonicTime(session^.Host.Context, start) and
        ExecuteSource(session^, block^.Value, TextLength(block^.Value)) and session^.Host.MonotonicTime(session^.Host.Context, finish);
    session^.Results := previous;
    session^.Capturing := previousCapture;
    session^.Flow := previousFlow;
    ReleaseValue(session^.Arena^, results);
    if not success or (finish < start) then exit(false);
    elapsed := finish - start;
    if elapsed > uint64(High(sint64)) then exit(false);
    value := NewObject(session^.Arena^);
    CmdMeasureCommand := EmitObject(session^, value, (value <> nil) and
        AddIntegerProperty(session^.Arena^, value, 'TotalMilliseconds', sint64(elapsed), true) and
        AddIntegerProperty(session^.Arena^, value, 'TotalSeconds', sint64(elapsed div 1000), true));
end;

function NextRandom(var session : TAshSession) : uint32;
var
    state : uint32;

begin
    state := session.RandomState;
    state := state xor (state shl 13);
    state := state xor (state shr 17);
    state := state xor (state shl 5);
    session.RandomState := state;
    NextRandom := state;
end;

function CmdGetRandom(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session : PAshSession;
    minimum : sint64;
    maximum : sint64;
    seed    : sint64;
    text    : PChar;
    span    : uint64;
    limit   : uint64;
    sample  : uint64;
    value   : PAshValue;

begin
    session := PAshSession(context);
    minimum := 0;
    maximum := High(sint32);
    text := ParameterText(arguments, '-Minimum');
    if (text <> nil) and not ParseInteger(text, minimum) then exit(false);
    text := ParameterText(arguments, '-Maximum');
    if (text <> nil) and not ParseInteger(text, maximum) then exit(false);
    if (minimum < Low(sint32)) or (maximum > High(sint32)) or (maximum <= minimum) then begin
        WriteError(session^, 'Get-Random: require Minimum < Maximum in the signed 32-bit range.');
        exit(false);
    end;
    text := ParameterText(arguments, '-SetSeed');
    if text <> nil then begin
        if not ParseInteger(text, seed) or (seed < Low(sint32)) or (seed > High(uint32)) then exit(false);
        session^.RandomState := uint32(seed);
        if session^.RandomState = 0 then session^.RandomState := $9E3779B9;
    end;
    span := uint64(maximum - minimum);
    limit := uint64(High(uint32)) - (uint64(High(uint32)) mod span);
    repeat
        sample := uint64(NextRandom(session^)) - 1;
    until sample < limit;
    value := NewInteger(session^.Arena^, minimum + sint64(sample mod span));
    CmdGetRandom := EmitObject(session^, value, value <> nil);
end;

function CmdWriteError(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session  : PAshSession;
    message  : PChar;
    errorId  : PChar;
    category : PChar;
    argument : PAshArgument;
    target   : PAshValue;

begin
    session := PAshSession(context);
    message := ParameterText(arguments, '-Message');
    if message = nil then begin
        WriteError(session^, 'Write-Error: Message is required.');
        exit(false);
    end;
    errorId := ParameterText(arguments, '-ErrorId');
    if errorId = nil then errorId := 'WriteErrorException';
    category := ParameterText(arguments, '-Category');
    if category = nil then category := 'NotSpecified';
    argument := BoundArgument(arguments, '-TargetObject');
    target := nil;
    if argument <> nil then begin
        if argument^.IsVariable or argument^.IsExpression or (argument^.Resolved <> nil) then target := RetainValue(argument^.Resolved)
        else target := NewText(session^.Arena^, argument^.Value);
    end;
    CmdWriteError := ReportError(session^, message, errorId, category, target, false);
    ReleaseValue(session^.Arena^, target);
end;

function WriteDiagnostic(context : Pointer; arguments : PAshArgument; kind : TAshDiagnosticKind) : Boolean;
var
    session : PAshSession;
    message : PChar;

begin
    session := PAshSession(context);
    message := ParameterText(arguments, '-Message');
    if message = nil then begin
        WriteError(session^, 'Ash: a diagnostic message is required.');
        exit(false);
    end;
    WriteDiagnostic := ReportDiagnostic(session^, kind, message);
end;

function CmdWriteWarning(context : Pointer; arguments : PAshArgument) : Boolean;
begin
    CmdWriteWarning := WriteDiagnostic(context, arguments, adWarning);
end;

function CmdWriteVerbose(context : Pointer; arguments : PAshArgument) : Boolean;
begin
    CmdWriteVerbose := WriteDiagnostic(context, arguments, adVerbose);
end;

function CmdWriteDebug(context : Pointer; arguments : PAshArgument) : Boolean;
begin
    CmdWriteDebug := WriteDiagnostic(context, arguments, adDebug);
end;

function CmdWriteInformation(context : Pointer; arguments : PAshArgument) : Boolean;
var
    message : PChar;

begin
    message := ParameterText(arguments, '-MessageData');
    if message = nil then begin
        WriteError(PAshSession(context)^, 'Write-Information: MessageData is required.');
        exit(false);
    end;
    CmdWriteInformation := ReportDiagnostic(PAshSession(context)^, adInformation, message);
end;

function RegisterUtilityCommands(var arena : TAshArena; ownerModule : PAshModule) : Boolean;
begin
    RegisterUtilityCommands :=
        AddNativeCommand(arena, ownerModule, 'Push-Location', @CmdPushLocation, false) and
        AddParameter(arena, ownerModule, 'Push-Location', '-Path', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'Push-Location', '-LiteralPath', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Push-Location', '-StackName', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Push-Location', '-PassThru', apkSwitch, -1, true) and
        SetAlias(arena, ownerModule, 'pushd', 'Push-Location') and
        AddNativeCommand(arena, ownerModule, 'Pop-Location', @CmdPopLocation, false) and
        AddParameter(arena, ownerModule, 'Pop-Location', '-StackName', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Pop-Location', '-PassThru', apkSwitch, -1, true) and
        SetAlias(arena, ownerModule, 'popd', 'Pop-Location') and
        AddNativeCommand(arena, ownerModule, 'New-Alias', @CmdNewAlias, false) and
        AddParameter(arena, ownerModule, 'New-Alias', '-Name', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'New-Alias', '-Value', apkValue, 1, true) and
        AddParameter(arena, ownerModule, 'New-Alias', '-Force', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'New-Alias', '-PassThru', apkSwitch, -1, true) and
        AddShouldProcessParameters(arena, FindModuleCommand(ownerModule, 'New-Alias')) and
        SetAlias(arena, ownerModule, 'nal', 'New-Alias') and
        AddNativeCommand(arena, ownerModule, 'Remove-Alias', @CmdRemoveAlias, false) and
        AddParameter(arena, ownerModule, 'Remove-Alias', '-Name', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'Remove-Alias', '-Force', apkSwitch, -1, true) and
        AddShouldProcessParameters(arena, FindModuleCommand(ownerModule, 'Remove-Alias')) and
        SetAlias(arena, ownerModule, 'ral', 'Remove-Alias') and
        AddNativeCommand(arena, ownerModule, 'Clear-History', @CmdClearHistory, false) and
        AddParameter(arena, ownerModule, 'Clear-History', '-Id', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'Clear-History', '-CommandLine', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Clear-History', '-Count', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Clear-History', '-Newest', apkSwitch, -1, true) and
        AddShouldProcessParameters(arena, FindModuleCommand(ownerModule, 'Clear-History')) and
        SetAlias(arena, ownerModule, 'clhy', 'Clear-History') and
        AddNativeCommand(arena, ownerModule, 'Invoke-History', @CmdInvokeHistory, false) and
        AddParameter(arena, ownerModule, 'Invoke-History', '-Id', apkValue, 0, true) and
        AddShouldProcessParameters(arena, FindModuleCommand(ownerModule, 'Invoke-History')) and
        SetAlias(arena, ownerModule, 'ihy', 'Invoke-History') and
        SetAlias(arena, ownerModule, 'r', 'Invoke-History') and
        AddNativeCommand(arena, ownerModule, 'Watch-Item', @CmdWatchItem, false) and
        AddParameter(arena, ownerModule, 'Watch-Item', '-Path', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'Watch-Item', '-Scope', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Watch-Item', '-Revision', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Watch-Item', '-TimeoutMilliseconds', apkValue, -1, true) and
        AddNativeCommand(arena, ownerModule, 'Get-Date', @CmdGetDate, false) and
        AddNativeCommand(arena, ownerModule, 'Start-Sleep', @CmdStartSleep, false) and
        AddParameter(arena, ownerModule, 'Start-Sleep', '-Seconds', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'Start-Sleep', '-Milliseconds', apkValue, -1, true) and
        SetAlias(arena, ownerModule, 'sleep', 'Start-Sleep') and
        AddNativeCommand(arena, ownerModule, 'Measure-Command', @CmdMeasureCommand, false) and
        AddParameter(arena, ownerModule, 'Measure-Command', '-Expression', apkScriptBlock, 0, true) and
        AddNativeCommand(arena, ownerModule, 'Get-Random', @CmdGetRandom, false) and
        AddParameter(arena, ownerModule, 'Get-Random', '-Minimum', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Get-Random', '-Maximum', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'Get-Random', '-SetSeed', apkValue, -1, true) and
        AddNativeCommand(arena, ownerModule, 'Write-Error', @CmdWriteError, false) and
        AddParameter(arena, ownerModule, 'Write-Error', '-Message', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'Write-Error', '-ErrorId', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Write-Error', '-Category', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Write-Error', '-TargetObject', apkValue, -1, true) and
        AddNativeCommand(arena, ownerModule, 'Write-Warning', @CmdWriteWarning, false) and
        AddParameter(arena, ownerModule, 'Write-Warning', '-Message', apkValue, 0, true) and
        AddNativeCommand(arena, ownerModule, 'Write-Verbose', @CmdWriteVerbose, false) and
        AddParameter(arena, ownerModule, 'Write-Verbose', '-Message', apkValue, 0, true) and
        AddNativeCommand(arena, ownerModule, 'Write-Debug', @CmdWriteDebug, false) and
        AddParameter(arena, ownerModule, 'Write-Debug', '-Message', apkValue, 0, true) and
        AddNativeCommand(arena, ownerModule, 'Write-Information', @CmdWriteInformation, false) and
        AddParameter(arena, ownerModule, 'Write-Information', '-MessageData', apkValue, 0, true);
end;

function RegisterItemCommands(var arena : TAshArena; ownerModule : PAshModule) : Boolean;
begin
    RegisterItemCommands :=
        AddNativeCommand(arena, ownerModule, 'New-Item', @CmdNewItem, false) and
        AddParameter(arena, ownerModule, 'New-Item', '-Path', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'New-Item', '-Name', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'New-Item', '-ItemType', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'New-Item', '-Value', apkValue, -1, true) and
        AddShouldProcessParameters(arena, FindModuleCommand(ownerModule, 'New-Item')) and
        SetAlias(arena, ownerModule, 'ni', 'New-Item') and
        AddNativeCommand(arena, ownerModule, 'Remove-Item', @CmdRemoveItem, false) and
        AddParameter(arena, ownerModule, 'Remove-Item', '-Path', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'Remove-Item', '-LiteralPath', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Remove-Item', '-Recurse', apkSwitch, -1, true) and
        AddShouldProcessParameters(arena, FindModuleCommand(ownerModule, 'Remove-Item')) and
        SetAlias(arena, ownerModule, 'ri', 'Remove-Item') and
        SetAlias(arena, ownerModule, 'rm', 'Remove-Item') and
        SetAlias(arena, ownerModule, 'del', 'Remove-Item') and
        SetAlias(arena, ownerModule, 'erase', 'Remove-Item') and
        SetAlias(arena, ownerModule, 'rd', 'Remove-Item') and
        SetAlias(arena, ownerModule, 'rmdir', 'Remove-Item') and
        AddNativeCommand(arena, ownerModule, 'Copy-Item', @CmdCopyItem, false) and
        AddParameter(arena, ownerModule, 'Copy-Item', '-Path', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'Copy-Item', '-LiteralPath', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Copy-Item', '-Destination', apkValue, 1, true) and
        AddParameter(arena, ownerModule, 'Copy-Item', '-Recurse', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Copy-Item', '-PassThru', apkSwitch, -1, true) and
        AddShouldProcessParameters(arena, FindModuleCommand(ownerModule, 'Copy-Item')) and
        SetAlias(arena, ownerModule, 'ci', 'Copy-Item') and
        SetAlias(arena, ownerModule, 'cp', 'Copy-Item') and
        SetAlias(arena, ownerModule, 'copy', 'Copy-Item') and
        AddNativeCommand(arena, ownerModule, 'Move-Item', @CmdMoveItem, false) and
        AddParameter(arena, ownerModule, 'Move-Item', '-Path', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'Move-Item', '-LiteralPath', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Move-Item', '-Destination', apkValue, 1, true) and
        AddParameter(arena, ownerModule, 'Move-Item', '-PassThru', apkSwitch, -1, true) and
        AddShouldProcessParameters(arena, FindModuleCommand(ownerModule, 'Move-Item')) and
        SetAlias(arena, ownerModule, 'mi', 'Move-Item') and
        SetAlias(arena, ownerModule, 'mv', 'Move-Item') and
        SetAlias(arena, ownerModule, 'move', 'Move-Item') and
        AddNativeCommand(arena, ownerModule, 'Rename-Item', @CmdRenameItem, false) and
        AddParameter(arena, ownerModule, 'Rename-Item', '-Path', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'Rename-Item', '-LiteralPath', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Rename-Item', '-NewName', apkValue, 1, true) and
        AddParameter(arena, ownerModule, 'Rename-Item', '-PassThru', apkSwitch, -1, true) and
        AddShouldProcessParameters(arena, FindModuleCommand(ownerModule, 'Rename-Item')) and
        SetAlias(arena, ownerModule, 'rni', 'Rename-Item') and
        SetAlias(arena, ownerModule, 'ren', 'Rename-Item') and
        AddNativeCommand(arena, ownerModule, 'Get-Item', @CmdGetItem, false) and
        AddParameter(arena, ownerModule, 'Get-Item', '-Path', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'Get-Item', '-LiteralPath', apkValue, -1, true) and
        SetAlias(arena, ownerModule, 'gi', 'Get-Item') and
        AddNativeCommand(arena, ownerModule, 'Test-Path', @CmdTestPath, false) and
        AddParameter(arena, ownerModule, 'Test-Path', '-Path', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'Test-Path', '-LiteralPath', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Test-Path', '-PathType', apkValue, -1, true) and
        AddNativeCommand(arena, ownerModule, 'Join-Path', @CmdJoinPath, false) and
        AddParameter(arena, ownerModule, 'Join-Path', '-Path', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'Join-Path', '-ChildPath', apkValue, 1, true) and
        AddNativeCommand(arena, ownerModule, 'Split-Path', @CmdSplitPath, false) and
        AddParameter(arena, ownerModule, 'Split-Path', '-Path', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'Split-Path', '-LiteralPath', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Split-Path', '-Leaf', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Split-Path', '-Parent', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Split-Path', '-IsAbsolute', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Split-Path', '-Qualifier', apkSwitch, -1, false) and
        AddNativeCommand(arena, ownerModule, 'Resolve-Path', @CmdResolvePath, false) and
        AddParameter(arena, ownerModule, 'Resolve-Path', '-Path', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'Resolve-Path', '-LiteralPath', apkValue, -1, true) and
        SetAlias(arena, ownerModule, 'rvpa', 'Resolve-Path');
end;

function RegisterCoreModule(var session : TAshSession) : Boolean;
var
    ownerModule : PAshModule;
    version     : TAshVersionBuffer;

begin
    RegisterCoreModule := false;
    ownerModule := CreateModule(session.Arena^, 'Ash.Core');
    if ownerModule = nil then exit;
    VersionText(version);
    ownerModule^.Version := CopySpan(session.Arena^, @version[0], TextLength(@version[0]));
    if ownerModule^.Version = nil then begin
        FreeModule(session.Arena^, ownerModule);
        exit;
    end;
    if not AddNativeCommand(session.Arena^, ownerModule, 'Write-Output', @CmdWriteOutput, true) or
       not AddNativeCommand(session.Arena^, ownerModule, 'Write-Host', @CmdWriteHost, true) or
       not AddNativeCommand(session.Arena^, ownerModule, 'Get-Command', @CmdGetCommand, false) or
       not AddNativeCommand(session.Arena^, ownerModule, 'Import-Module', @CmdImportModule, false) or
       not AddNativeCommand(session.Arena^, ownerModule, 'Clear-Host', @CmdClearHost, false) or
       not AddNativeCommand(session.Arena^, ownerModule, 'Get-Location', @CmdGetLocation, false) or
       not AddNativeCommand(session.Arena^, ownerModule, 'Set-Location', @CmdSetLocation, false) or
       not AddNativeCommand(session.Arena^, ownerModule, 'Get-ChildItem', @CmdGetChildItem, false) or
       not AddNativeCommand(session.Arena^, ownerModule, 'Get-Content', @CmdGetContent, true) or
       not AddNativeCommand(session.Arena^, ownerModule, 'Set-Alias', @CmdSetAlias, false) or
       not AddShouldProcessParameters(session.Arena^, FindModuleCommand(ownerModule, 'Set-Alias')) or
       not AddNativeCommand(session.Arena^, ownerModule, 'Get-Alias', @CmdGetAlias, false) or
       not AddNativeCommand(session.Arena^, ownerModule, 'Get-History', @CmdGetHistory, false) or
       not SetAlias(session.Arena^, ownerModule, 'cd', 'Set-Location') or
       not SetAlias(session.Arena^, ownerModule, 'chdir', 'Set-Location') or
       not SetAlias(session.Arena^, ownerModule, 'sl', 'Set-Location') or
       not SetAlias(session.Arena^, ownerModule, 'pwd', 'Get-Location') or
       not SetAlias(session.Arena^, ownerModule, 'gl', 'Get-Location') or
       not SetAlias(session.Arena^, ownerModule, 'gci', 'Get-ChildItem') or
       not SetAlias(session.Arena^, ownerModule, 'ls', 'Get-ChildItem') or
       not SetAlias(session.Arena^, ownerModule, 'dir', 'Get-ChildItem') or
       not SetAlias(session.Arena^, ownerModule, 'gc', 'Get-Content') or
       not SetAlias(session.Arena^, ownerModule, 'cat', 'Get-Content') or
       not SetAlias(session.Arena^, ownerModule, 'type', 'Get-Content') or
       not SetAlias(session.Arena^, ownerModule, 'cls', 'Clear-Host') or
       not SetAlias(session.Arena^, ownerModule, 'clear', 'Clear-Host') or
       not SetAlias(session.Arena^, ownerModule, 'echo', 'Write-Output') or
       not SetAlias(session.Arena^, ownerModule, 'write', 'Write-Output') or
       not SetAlias(session.Arena^, ownerModule, 'gcm', 'Get-Command') or
       not SetAlias(session.Arena^, ownerModule, 'ipmo', 'Import-Module') or
       not SetAlias(session.Arena^, ownerModule, 'gal', 'Get-Alias') or
       not SetAlias(session.Arena^, ownerModule, 'ghy', 'Get-History') or
       not SetAlias(session.Arena^, ownerModule, 'h', 'Get-History') or
       not SetAlias(session.Arena^, ownerModule, 'history', 'Get-History') or
       not SetAlias(session.Arena^, ownerModule, 'sal', 'Set-Alias') or
       not AddNativeCommand(session.Arena^, ownerModule, 'exit', @CmdExit, false) then begin
        FreeModule(session.Arena^, ownerModule);
        exit;
    end;
    if not RegisterPipelineCommands(session.Arena^, ownerModule) or not RegisterJobCommands(session.Arena^, ownerModule) or
       not RegisterContentWriters(session.Arena^, ownerModule) or not RegisterHelpCommand(session.Arena^, ownerModule) or
       not RegisterItemCommands(session.Arena^, ownerModule) or not RegisterSessionCommands(session.Arena^, ownerModule) or
       not RegisterUtilityCommands(session.Arena^, ownerModule) or not RegisterDataCommands(session.Arena^, ownerModule) or
       not RegisterParameters(session.Arena^, ownerModule) or not RegisterCoreHelp(ownerModule) then begin
        FreeModule(session.Arena^, ownerModule);
        exit;
    end;
    PublishModule(session.Modules, ownerModule);
    RegisterCoreModule := true;
end;

end.
