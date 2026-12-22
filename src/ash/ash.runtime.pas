unit ash.runtime;

interface

uses
    ash.memory,
    ash.host,
    ash.modules,
    ash.history,
    ash.values,
    ash.processes,
    ash.jobs,
    ash.types;

type
    PAshVariable = ^TAshVariable;
    TAshVariable = record
        Next    : PAshVariable;
        Name    : PChar;
        Storage : PAshValue;
        ImportOwner : PAshModule;
    end;
    PAshScope = ^TAshScope;
    TAshScope = record
        Parent      : PAshScope;
        Variables   : PAshVariable;
        Depth       : uint32;
        ScriptRoot  : Boolean;
        ModuleOwner : PAshModule;
    end;
    TAshFlow = (
        afNone,
        afBreak,
        afContinue,
        afReturn
    );
    PAshErrorFrame = ^TAshErrorFrame;
    TAshErrorFrame = record
        Parent      : PAshErrorFrame;
        Message     : PChar;
        Raised      : Boolean;
        ErrorRecord : PAshValue;
    end;
    TAshDiagnosticKind = (
        adError,
        adWarning,
        adVerbose,
        adDebug,
        adInformation
    );
    TAshDiagnosticAction = (
        adaInherited,
        adaContinue,
        adaSilentlyContinue,
        adaIgnore,
        adaStop
    );
    TAshInvocationSwitch = (
        aisInherited,
        aisEnabled,
        aisDisabled
    );
    PAshClassInvocation = ^TAshClassInvocation;
    TAshClassInvocation = record
        Parent        : PAshClassInvocation;
        Scope         : PAshScope;
        DeclaringType : PAshTypeDefinition;
        ReturnValue   : PAshValue;
        HasReturn     : Boolean;
        ReturnedValue : Boolean;
    end;
    PAshDiagnosticFrame = ^TAshDiagnosticFrame;
    TAshDiagnosticFrame = record
        Parent                : PAshDiagnosticFrame;
        CommandName           : PChar;
        Actions               : array[TAshDiagnosticKind] of TAshDiagnosticAction;
        Captures              : array[TAshDiagnosticKind] of PAshValue;
        CmdletObject          : PAshValue;
        SupportsShouldProcess : Boolean;
        ConfirmImpact         : TAshConfirmImpact;
        WhatIfMode            : TAshInvocationSwitch;
        ConfirmMode           : TAshInvocationSwitch;
        PreferenceScope       : PAshScope;
        ConfirmationAll       : TAshInvocationSwitch;
    end;
    PAshSession = ^TAshSession;
    TAshImportOptions = record
        Prefix    : PChar;
        Functions : PAshValue;
        Aliases   : PAshValue;
        Variables : PAshValue;
    end;
    TAshSession = record
        Arena                : PAshArena;
        Host                 : TAshHost;
        Modules              : TAshModules;
        History              : TAshHistory;
        LocationStacks       : PAshValue;
        LocationStackName    : PChar;
        Scope                : PAshScope;
        Results              : PAshValue;
        PipelineInput        : PAshValue;
        CurrentObject        : PAshValue;
        Capturing            : Boolean;
        Running              : Boolean;
        Console              : Boolean;
        ExecutableCacheValid : Boolean;
        ModuleCacheValid     : Boolean;
        ModuleExportCache    : PAshValue;
        Depth                : uint32;
        LastExitCode         : uint32;
        RandomState          : uint32;
        Flow                 : TAshFlow;
        LoopDepth            : uint32;
        ExpressionCalls      : uint32;
        ErrorFrame           : PAshErrorFrame;
        CaughtMessage        : PChar;
        CaughtRecord         : PAshValue;
        ErrorHistory         : PAshValue;
        Diagnostics          : PAshDiagnosticFrame;
        ErrorSerial          : uint32;
        LastSuccess          : Boolean;
        ConfirmationSkipLF   : Boolean;
        ImportingModule      : PAshModule;
        ModuleImportDepth    : uint32;
        ActiveRedirect       : PAshProcessStage;
        Jobs                 : TAshJobs;
        Types                : PAshTypeDefinition;
        NextTypeGroup        : uint32;
        ClassInvocation      : PAshClassInvocation;
    end;

procedure WriteText(var session : TAshSession; value : PChar);
procedure WriteLine(var session : TAshSession; value : PChar);
procedure WriteError(var session : TAshSession; value : PChar);
function WriteNonTerminatingError(var session : TAshSession; value : PChar) : Boolean;
function ReportError(var session : TAshSession; message, errorId, category : PChar; target : PAshValue; terminating : Boolean) : Boolean;
function ReportDiagnostic(var session : TAshSession; kind : TAshDiagnosticKind; message : PChar) : Boolean;
function ShouldProcess(var session : TAshSession; target, action : PChar) : Boolean;
function EmitValue(var session : TAshSession; value : PAshValue) : Boolean;
function EmitSingleValue(var session : TAshSession; value : PAshValue) : Boolean;
function DisplayValue(var session : TAshSession; value : PAshValue) : Boolean;
function EmitTextValue(var session : TAshSession; value : PChar) : Boolean;
function EvaluateExpression(var session : TAshSession; source : PChar; var value : PAshValue) : Boolean;
function EvaluateScriptBlock(var session : TAshSession; block, inputValue : PAshValue; var value : PAshValue) : Boolean;
function SelectProperty(var session : TAshSession; value : PAshValue; name : PChar; var selected : PAshValue) : Boolean;
function StoreNamedValue(var session : TAshSession; name : PChar; value : PAshValue) : Boolean;
function ConstructObject(var session : TAshSession; name : PChar; arguments : PAshValue; var value : PAshValue) : Boolean;
function AssignObjectProperty(var session : TAshSession; receiver : PAshValue; name : PChar; value : PAshValue) : Boolean;
function ImportModule(var session : TAshSession; name, minimum, maximum, required : PChar; force, noClobber : Boolean; var imported : PAshModule) : Boolean;
function ImportModuleFiltered(var session : TAshSession; name, minimum, maximum, required : PChar; force, noClobber : Boolean; var options : TAshImportOptions; var imported : PAshModule) : Boolean;
function AppendModulePatterns(var arena : TAshArena; arguments : PAshArgument; name : PChar; var patterns : PAshValue) : Boolean;
function ModuleRecord(var session : TAshSession; owner : PAshModule) : PAshValue;
function AutoLoadCommand(var session : TAshSession; name : PChar; var found : Boolean) : Boolean;
procedure RefreshModuleCompletion(var session : TAshSession);
function ResolveAliasTarget(var session : TAshSession; command : PAshCommand) : PAshCommand;
function RegisterSessionCommands(var arena : TAshArena; ownerModule : PAshModule) : Boolean;
function ExecuteSource(var session : TAshSession; source : PChar; length : uint32) : Boolean;
function ExecuteScriptFile(var session : TAshSession; source : PChar; length : uint32; argumentData : PChar; argumentLength : uint32) : Boolean;
function InitSession(var session : TAshSession; var arena : TAshArena; var host : TAshHost) : Boolean;
procedure CloseSession(var session : TAshSession);
function StartBackgroundJob(var session : TAshSession; source : PChar; var value : PAshValue) : Boolean;
function ReceiveJobOutput(var session : TAshSession; job : PAshJob; keep : Boolean) : Boolean;

implementation

uses
    ash.strings,
    ash.decimal,
    ash.methods,
    ash.streams,
    ash.regex,
    ash.regex.values,
    ash.lexer,
    ash.parser,
    ash.format,
    ash.environment,
    ash.module.catalog,
    ash.help,
    ash.modules.help,
    ash.modules.core;

const
    MAX_CALL_DEPTH = 16;
    MAX_ERROR_HISTORY = 256;
    PREFERENCE_NAMES : array[TAshDiagnosticKind] of PChar = ('ErrorActionPreference', 'WarningPreference', 'VerbosePreference', 'DebugPreference', 'InformationPreference');
    PREFERENCE_VARIABLES : array[TAshDiagnosticKind] of PChar = ('$ErrorActionPreference', '$WarningPreference', '$VerbosePreference', '$DebugPreference', '$InformationPreference');
    PREFERENCE_DEFAULTS : array[TAshDiagnosticKind] of PChar = ('Continue', 'Continue', 'SilentlyContinue', 'SilentlyContinue', 'SilentlyContinue');
    CONFIRM_NAMES : array[TAshConfirmImpact] of PChar = ('None', 'Low', 'Medium', 'High');

type
    PNativeCapture = ^TNativeCapture;
    TNativeCapture = record
        Session  : PAshSession;
        Data     : PChar;
        Length   : uint32;
        Capacity : uint32;
        Failed   : Boolean;
    end;
    PAshStatementStage = ^TAshStatementStage;
    TAshStatementStage = record
        Next        : PAshStatementStage;
        Parsed      : TAshParseResult;
        Name        : PChar;
        Target      : PChar;
        Arguments   : PAshArgument;
        Assignment  : TAshAssignmentKind;
        Redirects   : TAshRedirections;
        Resolved    : Boolean;
        NativeName  : PChar;
    end;
    TInputText = record
        Arena    : PAshArena;
        Text     : TAshText;
        Capacity : uint32;
        Failed   : Boolean;
    end;
    PInputText = ^TInputText;


function EmitBytes(var session : TAshSession; errorStream : Boolean; buffer : Pointer; length : uint32) : uint32;
var
    offset : uint32;
    count  : uint32;
    writer : TAshWrite;
    stream : ^TAshFileStream;
    frame  : PAshProcessStage;

begin
    EmitBytes := 0;
    stream := nil;
    frame := session.ActiveRedirect;
    while frame <> nil do begin
        if errorStream and frame^.MergeError then errorStream := false;
        if errorStream then stream := @frame^.ErrorFile
        else stream := @frame^.OutputFile;
        if stream^.Handle <> 0 then break;
        stream := nil;
        frame := frame^.ParentRedirect;
    end;
    if errorStream then writer := session.Host.WriteError
    else writer := session.Host.WriteOutput;
    if (writer = nil) or (buffer = nil) then exit;
    offset := 0;
    while offset < length do begin
        if stream <> nil then count := session.Host.WriteStream(session.Host.Context, stream^, Pointer(PtrUInt(buffer) + offset), length - offset)
        else count := writer(session.Host.Context, Pointer(PtrUInt(buffer) + offset), length - offset);
        if (count = 0) or (count > length - offset) then begin
            if session.ActiveRedirect <> nil then session.ActiveRedirect^.WriteFailed := true;
            break;
        end;
        inc(offset, count);
    end;
    EmitBytes := offset;
end;

procedure Emit(var session : TAshSession; errorStream : Boolean; value : PChar);
begin
    if value <> nil then EmitBytes(session, errorStream, value, TextLength(value));
end;

function EmitSingleValue(var session : TAshSession; value : PAshValue) : Boolean;
begin
    EmitSingleValue := true;
    if value = nil then exit;
    if session.Results = nil then exit(DisplayValue(session, value));
    EmitSingleValue := AppendValue(session.Arena^, session.Results, value);
    if not EmitSingleValue then WriteError(session, 'Ash: insufficient arena memory for command results.');
end;

procedure UnknownCommand(var session : TAshSession; name : PChar);
const
    SUFFIX = ': The term is not recognized as a name of a cmdlet, function, script file, or executable program.';
    PREFIX = ': The term ''';
    FULL_SUFFIX = ''' is not recognized as a name of a cmdlet, function, script file, or executable program.';

var
    message : PChar;
    size    : uint32;
    index   : uint32;
    source  : PChar;

begin
    if session.ErrorFrame <> nil then begin
        size := TextLength(name);
        message := PChar(ArenaAlloc(session.Arena^, size + TextLength(SUFFIX) + 1));
        if message = nil then begin
            WriteError(session, 'Ash: command not recognized.');
            exit;
        end;
        index := 0;
        while index < size do begin
            message[index] := name[index];
            inc(index);
        end;
        source := SUFFIX;
        while source^ <> #0 do begin
            message[index] := source^;
            inc(index);
            inc(source);
        end;
        message[index] := #0;
        ReportError(session, message, 'CommandNotFoundException', 'ObjectNotFound', nil, true);
        ArenaFree(session.Arena^, message);
        exit;
    end;
    size := TextLength(name);
    message := PChar(ArenaAlloc(session.Arena^, size * 2 + TextLength(PREFIX) + TextLength(FULL_SUFFIX) + 1));
    if message = nil then begin
        WriteError(session, 'Ash: command not recognized.');
        exit;
    end;
    index := 0;
    source := name;
    while source^ <> #0 do begin
        message[index] := source^;
        inc(index);
        inc(source);
    end;
    source := PREFIX;
    while source^ <> #0 do begin
        message[index] := source^;
        inc(index);
        inc(source);
    end;
    source := name;
    while source^ <> #0 do begin
        message[index] := source^;
        inc(index);
        inc(source);
    end;
    source := FULL_SUFFIX;
    while source^ <> #0 do begin
        message[index] := source^;
        inc(index);
        inc(source);
    end;
    message[index] := #0;
    ReportError(session, message, 'CommandNotFoundException', 'ObjectNotFound', nil, true);
    ArenaFree(session.Arena^, message);
    Emit(session, true, 'Check the spelling of the name, or if a path was included, verify that the path is correct and try again.'#10);
end;

procedure WriteText(var session : TAshSession; value : PChar);
begin
    Emit(session, false, value);
end;

procedure WriteLine(var session : TAshSession; value : PChar);
begin
    WriteText(session, value);
    WriteText(session, #10);
end;

function FindVariable(scope : PAshScope; name : PChar; searchParents : Boolean) : PAshVariable; forward;
function StoreVariable(var session : TAshSession; name : PChar; value : PAshValue) : Boolean; forward;
function ScopeIncludes(scope : PAshScope; owner : Pointer) : Boolean; forward;

function ParseDiagnosticAction(value : PChar; var action : TAshDiagnosticAction) : Boolean;
begin
    ParseDiagnosticAction := true;
    if SameName(value, 'Continue') or SameName(value, '2') then action := adaContinue
    else if SameName(value, 'SilentlyContinue') or SameName(value, '0') then action := adaSilentlyContinue
    else if SameName(value, 'Ignore') or SameName(value, '4') then action := adaIgnore
    else if SameName(value, 'Stop') or SameName(value, '1') then action := adaStop
    else ParseDiagnosticAction := false;
end;

function DiagnosticAction(var session : TAshSession; kind : TAshDiagnosticKind) : TAshDiagnosticAction;
var
    frame    : PAshDiagnosticFrame;
    variable : PAshVariable;
    action   : TAshDiagnosticAction;
    digits   : array[0..20] of char;

begin
    frame := session.Diagnostics;
    while frame <> nil do begin
        if frame^.Actions[kind] <> adaInherited then exit(frame^.Actions[kind]);
        frame := frame^.Parent;
    end;
    variable := FindVariable(session.Scope, PREFERENCE_NAMES[kind], true);
    if (variable <> nil) and ParseDiagnosticAction(ValueText(variable^.Storage^.ReferencedValue, @digits[0]), action) then exit(action);
    ParseDiagnosticAction(PREFERENCE_DEFAULTS[kind], action);
    DiagnosticAction := action;
end;

function EffectiveWhatIf(var session : TAshSession; frame : PAshDiagnosticFrame) : Boolean;
var
    variable : PAshVariable;

begin
    while frame <> nil do begin
        if frame^.WhatIfMode <> aisInherited then begin
            if (frame^.PreferenceScope <> nil) and ScopeIncludes(session.Scope, frame^.PreferenceScope) then break;
            exit(frame^.WhatIfMode = aisEnabled);
        end;
        frame := frame^.Parent;
    end;
    variable := FindVariable(session.Scope, 'WhatIfPreference', true);
    EffectiveWhatIf := (variable <> nil) and ValueTruthy(variable^.Storage^.ReferencedValue);
end;

function EffectiveConfirm(var session : TAshSession; frame : PAshDiagnosticFrame) : TAshConfirmImpact;
var
    variable : PAshVariable;
    impact   : TAshConfirmImpact;
    digits   : array[0..20] of char;

begin
    while frame <> nil do begin
        if frame^.ConfirmMode <> aisInherited then begin
            if (frame^.PreferenceScope <> nil) and ScopeIncludes(session.Scope, frame^.PreferenceScope) then break;
            if frame^.ConfirmMode = aisEnabled then exit(aciLow);
            exit(aciNone);
        end;
        frame := frame^.Parent;
    end;
    variable := FindVariable(session.Scope, 'ConfirmPreference', true);
    if (variable <> nil) and ParseConfirmImpact(ValueText(variable^.Storage^.ReferencedValue, @digits[0]), impact) then exit(impact);
    EffectiveConfirm := aciHigh;
end;

procedure ConfirmationText(var session : TAshSession; text : PChar);
var
    previous : PAshProcessStage;

begin
    previous := session.ActiveRedirect;
    session.ActiveRedirect := nil;
    Emit(session, false, text);
    session.ActiveRedirect := previous;
end;

procedure DescribeOperation(var session : TAshSession; target, action, description : PChar);
begin
    if description <> nil then ConfirmationText(session, description)
    else begin
        ConfirmationText(session, 'Performing the operation "');
        ConfirmationText(session, action);
        ConfirmationText(session, '" on target "');
        ConfirmationText(session, target);
        ConfirmationText(session, '".');
    end;
    ConfirmationText(session, #10);
end;

function ConfirmOperation(var session : TAshSession; frame : PAshDiagnosticFrame; allowAll : Boolean) : Boolean;
var
    answer : array[0..31] of char;
    value  : char;
    length : uint32;

begin
    ConfirmOperation := false;
    if session.Host.ReadInput = nil then exit;
    repeat
        if allowAll then ConfirmationText(session, '[Y] Yes  [A] Yes to All  [N] No  [L] No to All  (default is "Y"): ')
        else ConfirmationText(session, '[Y] Yes  [N] No  (default is "Y"): ');
        length := 0;
        repeat
            if ReadJobAwareInput(session.Host, session.Arena^, session.Jobs, @value, 1) <> 1 then begin
                ConfirmationText(session, #10);
                exit;
            end;
            if session.ConfirmationSkipLF then begin
                session.ConfirmationSkipLF := false;
                if value = #10 then continue;
            end;
            if value in [#3, #4] then begin
                ConfirmationText(session, #10);
                exit;
            end;
            if value in [#10, #13] then begin
                session.ConfirmationSkipLF := value = #13;
                break;
            end;
            if value in [#8, #127] then begin
                if length > 0 then begin
                    dec(length);
                    if session.Console then ConfirmationText(session, #8' '#8);
                end;
            end else if (value >= ' ') and (value <= '~') and (length < High(answer)) then begin
                answer[length] := value;
                inc(length);
                if session.Console then begin
                    answer[length] := #0;
                    ConfirmationText(session, @answer[length - 1]);
                end;
            end;
        until false;
        answer[length] := #0;
        ConfirmationText(session, #10);
        if (length = 0) or SameName(@answer[0], 'Y') or SameName(@answer[0], 'Yes') then exit(true);
        if SameName(@answer[0], 'N') or SameName(@answer[0], 'No') then exit;
        if allowAll then begin
            if SameName(@answer[0], 'A') or SameName(@answer[0], 'Yes to All') then begin
                frame^.ConfirmationAll := aisEnabled;
                exit(true);
            end;
            if SameName(@answer[0], 'L') or SameName(@answer[0], 'No to All') then begin
                frame^.ConfirmationAll := aisDisabled;
                exit;
            end;
        end;
    until false;
end;

function ShouldProcessDecision(var session : TAshSession; frame : PAshDiagnosticFrame; target, action, description, warning, caption : PChar) : Boolean;
var
    preference : TAshConfirmImpact;

begin
    ShouldProcessDecision := false;
    if (frame = nil) or not frame^.SupportsShouldProcess then exit;
    if action = nil then action := frame^.CommandName;
    if EffectiveWhatIf(session, frame) then begin
        ConfirmationText(session, 'What if: ');
        DescribeOperation(session, target, action, description);
        exit;
    end;
    if frame^.ConfirmationAll <> aisInherited then exit(frame^.ConfirmationAll = aisEnabled);
    preference := EffectiveConfirm(session, frame);
    if (preference = aciNone) or ((Ord(frame^.ConfirmImpact) < Ord(preference)) and (frame^.ConfirmMode <> aisEnabled)) then exit(true);
    if caption = nil then caption := 'Confirm';
    ConfirmationText(session, caption);
    ConfirmationText(session, #10);
    if warning = nil then begin
        ConfirmationText(session, 'Are you sure you want to perform this action?'#10);
        DescribeOperation(session, target, action, description);
    end else begin
        ConfirmationText(session, warning);
        ConfirmationText(session, #10);
    end;
    ShouldProcessDecision := ConfirmOperation(session, frame, true);
end;

function ShouldProcess(var session : TAshSession; target, action : PChar) : Boolean;
begin
    ShouldProcess := ShouldProcessDecision(session, session.Diagnostics, target, action, nil, nil, nil);
end;

procedure EmitErrorText(var session : TAshSession; value : PChar);
var
    text  : PAshValue;
    added : Boolean;

begin
    if (session.ActiveRedirect <> nil) and session.ActiveRedirect^.MergeError and session.Capturing and (session.Results <> nil) and (session.ActiveRedirect^.OutputFile.Handle = 0) then begin
        text := NewText(session.Arena^, value);
        added := (text <> nil) and AppendValue(session.Arena^, session.Results, text);
        ReleaseValue(session.Arena^, text);
        if added then exit;
    end;
    Emit(session, true, value);
    Emit(session, true, #10);
end;

function ErrorObject(var session : TAshSession; message, errorId, category : PChar; target : PAshValue) : PAshValue;
var
    value          : PAshValue;
    exceptionValue : PAshValue;
    categoryValue  : PAshValue;
    invocation     : PAshValue;
    commandName    : PChar;
    success        : Boolean;

begin
    ErrorObject := nil;
    commandName := '';
    if session.Diagnostics <> nil then commandName := session.Diagnostics^.CommandName;
    value := NewObject(session.Arena^);
    exceptionValue := NewObject(session.Arena^);
    categoryValue := NewObject(session.Arena^);
    invocation := NewObject(session.Arena^);
    success := (value <> nil) and (exceptionValue <> nil) and (categoryValue <> nil) and (invocation <> nil);
    if success then success :=
        AddTextProperty(session.Arena^, value, 'Message', message, true) and
        AddTextProperty(session.Arena^, value, 'FullyQualifiedErrorId', errorId, false) and
        AddTextProperty(session.Arena^, exceptionValue, 'Message', message, true) and
        AddTextProperty(session.Arena^, categoryValue, 'Category', category, true) and
        AddTextProperty(session.Arena^, categoryValue, 'Activity', commandName, true) and
        AddTextProperty(session.Arena^, invocation, 'MyCommand', commandName, true) and
        AddProperty(session.Arena^, value, 'Exception', exceptionValue, false) and
        AddProperty(session.Arena^, value, 'CategoryInfo', categoryValue, false) and
        AddProperty(session.Arena^, value, 'InvocationInfo', invocation, false) and
        AddProperty(session.Arena^, value, 'TargetObject', target, false);
    ReleaseValue(session.Arena^, exceptionValue);
    ReleaseValue(session.Arena^, categoryValue);
    ReleaseValue(session.Arena^, invocation);
    if success then ErrorObject := value else ReleaseValue(session.Arena^, value);
end;

procedure CaptureDiagnostic(var session : TAshSession; kind : TAshDiagnosticKind; value : PAshValue);
var
    frame : PAshDiagnosticFrame;

begin
    if value = nil then exit;
    frame := session.Diagnostics;
    while frame <> nil do begin
        if (frame^.Captures[kind] <> nil) and not ContainsReference(value, frame^.Captures[kind], 0) then
            AppendValue(session.Arena^, frame^.Captures[kind], value);
        frame := frame^.Parent;
    end;
end;

procedure RememberError(var session : TAshSession; value : PAshValue);
var
    history : PAshValue;
    item    : PAshValueItem;
    last    : PAshValueItem;

begin
    history := session.ErrorHistory;
    if (history = nil) or (value = nil) or ContainsReference(value, history, 0) then exit;
    item := PAshValueItem(ArenaAlloc(session.Arena^, SizeOf(TAshValueItem)));
    if item = nil then exit;
    item^.Value := RetainValue(value);
    item^.Next := history^.First;
    history^.First := item;
    if history^.Last = nil then history^.Last := item;
    inc(history^.Count);
    if history^.Count > MAX_ERROR_HISTORY then begin
        last := history^.First;
        while last^.Next <> history^.Last do last := last^.Next;
        item := history^.Last;
        last^.Next := nil;
        history^.Last := last;
        dec(history^.Count);
        ReleaseValue(session.Arena^, item^.Value);
        ArenaFree(session.Arena^, item);
    end;
end;

procedure ClearErrorHistory(var session : TAshSession);
var
    item : PAshValueItem;

begin
    if session.ErrorHistory = nil then exit;
    while session.ErrorHistory^.First <> nil do begin
        item := session.ErrorHistory^.First;
        session.ErrorHistory^.First := item^.Next;
        ReleaseValue(session.Arena^, item^.Value);
        ArenaFree(session.Arena^, item);
    end;
    session.ErrorHistory^.Last := nil;
    session.ErrorHistory^.Count := 0;
end;

procedure RaiseRecordedError(var session : TAshSession; message : PChar; value : PAshValue);
begin
    if session.ErrorFrame <> nil then begin
        if not session.ErrorFrame^.Raised then begin
            session.ErrorFrame^.Message := CopySpan(session.Arena^, message, TextLength(message));
            session.ErrorFrame^.ErrorRecord := RetainValue(value);
        end;
        session.ErrorFrame^.Raised := true;
    end else EmitErrorText(session, message);
end;

function ReportErrorValue(var session : TAshSession; message : PChar; value : PAshValue; action : TAshDiagnosticAction) : Boolean;
begin
    inc(session.ErrorSerial);
    session.LastSuccess := false;
    if action = adaIgnore then exit(true);
    RememberError(session, value);
    CaptureDiagnostic(session, adError, value);
    if action = adaStop then RaiseRecordedError(session, message, value)
    else if action = adaContinue then EmitErrorText(session, message);
    ReportErrorValue := action <> adaStop;
end;

function ReportError(var session : TAshSession; message, errorId, category : PChar; target : PAshValue; terminating : Boolean) : Boolean;
var
    action : TAshDiagnosticAction;
    value  : PAshValue;

begin
    action := adaStop;
    if not terminating then action := DiagnosticAction(session, adError);
    if action = adaIgnore then exit(ReportErrorValue(session, message, nil, action));
    if (session.ErrorHistory <> nil) and ContainsReference(target, session.ErrorHistory, 0) then target := nil;
    value := ErrorObject(session, message, errorId, category, target);
    ReportError := ReportErrorValue(session, message, value, action);
    ReleaseValue(session.Arena^, value);
end;

procedure WriteError(var session : TAshSession; value : PChar);
begin
    ReportError(session, value, 'Ash.RuntimeError', 'NotSpecified', nil, true);
end;

function WriteNonTerminatingError(var session : TAshSession; value : PChar) : Boolean;
begin
    WriteNonTerminatingError := ReportError(session, value, 'Ash.RuntimeError', 'NotSpecified', nil, false);
end;

function ReportDiagnostic(var session : TAshSession; kind : TAshDiagnosticKind; message : PChar) : Boolean;
const
    PREFIXES : array[TAshDiagnosticKind] of PChar = ('', 'WARNING: ', 'VERBOSE: ', 'DEBUG: ', '');
var
    action : TAshDiagnosticAction;
    value  : PAshValue;

begin
    action := DiagnosticAction(session, kind);
    if action = adaIgnore then exit(true);
    value := NewObject(session.Arena^);
    if value <> nil then begin
        if not AddTextProperty(session.Arena^, value, 'Message', message, true) then begin
            ReleaseValue(session.Arena^, value);
            value := nil;
        end else if kind = adInformation then
            if not AddTextProperty(session.Arena^, value, 'MessageData', message, false) then begin
                ReleaseValue(session.Arena^, value);
                value := nil;
            end;
    end;
    CaptureDiagnostic(session, kind, value);
    ReleaseValue(session.Arena^, value);
    if action in [adaContinue, adaStop] then begin
        Emit(session, false, PREFIXES[kind]);
        Emit(session, false, message);
        Emit(session, false, #10);
    end;
    if action = adaStop then exit(ReportError(session, message, 'Ash.DiagnosticActionStop', 'OperationStopped', nil, true));
    ReportDiagnostic := true;
end;

procedure FormatWrite(context : Pointer; value : PChar);
begin
    WriteText(PAshSession(context)^, value);
end;

function DisplayValue(var session : TAshSession; value : PAshValue) : Boolean;
begin
    DisplayValue := FormatValue(session.Arena^, value, @session, @FormatWrite);
    if not DisplayValue then WriteError(session, 'Ash: insufficient arena memory for formatting.');
end;

function EmitValue(var session : TAshSession; value : PAshValue) : Boolean;
var
    item : PAshValueItem;
    index : uint32;
    member : PAshValue;
    success : Boolean;

begin
    EmitValue := true;
    if value = nil then exit;
    if session.Results = nil then exit(DisplayValue(session, value));
    if value^.Kind = avBytes then begin
        index := 0;
        while index < value^.ByteCount do begin
            member := NewTypedInteger(session.Arena^, value^.Bytes[index], aikByte);
            success := (member <> nil) and AppendValue(session.Arena^, session.Results, member);
            ReleaseValue(session.Arena^, member);
            if not success then begin
                WriteError(session, 'Ash: insufficient arena memory for command results.');
                exit(false);
            end;
            inc(index);
        end;
    end else if value^.Kind = avArray then begin
        item := value^.First;
        while item <> nil do begin
            if (item^.Value <> nil) and not AppendValue(session.Arena^, session.Results, item^.Value) then begin
                WriteError(session, 'Ash: insufficient arena memory for command results.');
                exit(false);
            end;
            item := item^.Next;
        end;
    end else if not AppendValue(session.Arena^, session.Results, value) then begin
        WriteError(session, 'Ash: insufficient arena memory for command results.');
        exit(false);
    end;
end;

function EmitTextValue(var session : TAshSession; value : PChar) : Boolean;
var
    item : PAshValue;

begin
    item := NewText(session.Arena^, value);
    if item = nil then begin
        WriteError(session, 'Ash: insufficient arena memory.');
        exit(false);
    end;
    EmitTextValue := EmitValue(session, item);
    ReleaseValue(session.Arena^, item);
end;

function InitSession(var session : TAshSession; var arena : TAshArena; var host : TAshHost) : Boolean;
var
    kind  : TAshDiagnosticKind;
    value : PAshValue;

begin
    session.Arena := @arena;
    session.Host := host;
    session.Modules.First := nil;
    InitHistory(session.History);
    session.LocationStacks := nil;
    session.LocationStackName := nil;
    InitJobs(session.Jobs);
    session.Scope := nil;
    session.Types := nil;
    session.NextTypeGroup := 0;
    session.ClassInvocation := nil;
    session.Results := nil;
    session.PipelineInput := nil;
    session.CurrentObject := nil;
    session.Capturing := false;
    session.Running := true;
    session.Console := false;
    session.ExecutableCacheValid := false;
    session.ModuleCacheValid := false;
    session.ModuleExportCache := nil;
    session.Depth := 0;
    session.LastExitCode := 0;
    session.RandomState := $9E3779B9 xor uint32(PtrUInt(arena.Memory));
    if session.RandomState = 0 then session.RandomState := $9E3779B9;
    session.Flow := afNone;
    session.LoopDepth := 0;
    session.ExpressionCalls := 0;
    session.ErrorFrame := nil;
    session.CaughtMessage := nil;
    session.CaughtRecord := nil;
    session.Diagnostics := nil;
    session.ErrorHistory := nil;
    session.ErrorSerial := 0;
    session.LastSuccess := true;
    session.ConfirmationSkipLF := false;
    session.ImportingModule := nil;
    session.ModuleImportDepth := 0;
    session.ActiveRedirect := nil;
    if (host.WriteOutput = nil) or (host.WriteError = nil) then exit(false);
    session.Scope := PAshScope(ArenaAlloc(arena, SizeOf(TAshScope)));
    if session.Scope = nil then exit(false);
    session.Scope^.Parent := nil;
    session.Scope^.Variables := nil;
    session.Scope^.Depth := 0;
    session.Scope^.ScriptRoot := true;
    session.Scope^.ModuleOwner := nil;
    session.ErrorHistory := NewArray(arena);
    InitSession := (session.ErrorHistory <> nil) and StoreVariable(session, '$Error', session.ErrorHistory);
    for kind := Low(TAshDiagnosticKind) to High(TAshDiagnosticKind) do begin
        if not InitSession then break;
        value := NewText(arena, PREFERENCE_DEFAULTS[kind]);
        InitSession := (value <> nil) and StoreVariable(session, PREFERENCE_VARIABLES[kind], value);
        ReleaseValue(arena, value);
    end;
    if InitSession then begin
        value := NewBoolean(arena, false);
        InitSession := (value <> nil) and StoreVariable(session, '$WhatIfPreference', value);
        ReleaseValue(arena, value);
    end;
    if InitSession then begin
        value := NewText(arena, 'High');
        InitSession := (value <> nil) and StoreVariable(session, '$ConfirmPreference', value);
        ReleaseValue(arena, value);
    end;
    if InitSession then InitSession := RegisterCoreModule(session);
    if not InitSession then CloseSession(session);
end;

function RootScope(scope : PAshScope) : PAshScope;
begin
    while (scope <> nil) and (scope^.Parent <> nil) do scope := scope^.Parent;
    RootScope := scope;
end;

function PushScopeFrom(var session : TAshSession; parent : PAshScope; scriptRoot : Boolean; ownerModule : PAshModule) : Boolean;
var
    scope : PAshScope;

begin
    scope := PAshScope(ArenaAlloc(session.Arena^, SizeOf(TAshScope)));
    if scope = nil then begin
        WriteError(session, 'Ash: insufficient arena memory for function scope.');
        exit(false);
    end;
    scope^.Parent := parent;
    scope^.Variables := nil;
    scope^.Depth := parent^.Depth + 1;
    scope^.ScriptRoot := scriptRoot;
    scope^.ModuleOwner := ownerModule;
    session.Scope := scope;
    PushScopeFrom := true;
end;

procedure FreeVariableNodes(var arena : TAshArena; var variables : PAshVariable);
var
    variable : PAshVariable;

begin
    while variables <> nil do begin
        variable := variables;
        variables := variable^.Next;
        ArenaFree(arena, variable^.Name);
        ReleaseValue(arena, variable^.Storage);
        ArenaFree(arena, variable);
    end;
end;

procedure ReleaseScopeVariables(var session : TAshSession; scope : PAshScope);
begin
    if scope <> nil then FreeVariableNodes(session.Arena^, scope^.Variables);
end;

procedure PopScope(var session : TAshSession);
var
    scope : PAshScope;

begin
    scope := session.Scope;
    if scope = nil then exit;
    ReleaseScopeVariables(session, scope);
    FreeScopedModules(session.Arena^, session.Modules, scope);
    session.Scope := scope^.Parent;
    ArenaFree(session.Arena^, scope);
end;

procedure CloseSession(var session : TAshSession);
var
    ownerModule : PAshModule;

begin
    FreeJobs(session.Host, session.Arena^, session.Jobs);
    ReleaseValue(session.Arena^, session.ModuleExportCache);
    session.ModuleExportCache := nil;
    ownerModule := session.Modules.First;
    while ownerModule <> nil do begin
        if ownerModule^.PrivateScope <> nil then begin
            ReleaseScopeVariables(session, PAshScope(ownerModule^.PrivateScope));
            ArenaFree(session.Arena^, ownerModule^.PrivateScope);
            ownerModule^.PrivateScope := nil;
        end;
        ownerModule := ownerModule^.Next;
    end;
    while session.Scope <> nil do PopScope(session);
    FreeModules(session.Arena^, session.Modules);
    FreeHistory(session.Arena^, session.History);
    ReleaseValue(session.Arena^, session.LocationStacks);
    ArenaFree(session.Arena^, session.LocationStackName);
    ReleaseValue(session.Arena^, session.Results);
    ReleaseValue(session.Arena^, session.ErrorHistory);
    FreeTypes(session.Arena^, session.Types);
    session.ErrorHistory := nil;
    session.Results := nil;
    session.Running := false;
end;

procedure RemoveImportedVariables(var arena : TAshArena; scope : PAshScope; owner : PAshModule);
var
    item     : PAshVariable;
    previous : PAshVariable;
    next     : PAshVariable;

begin
    if scope = nil then exit;
    previous := nil;
    item := scope^.Variables;
    while item <> nil do begin
        next := item^.Next;
        if item^.ImportOwner = owner then begin
            if previous = nil then scope^.Variables := next else previous^.Next := next;
            item^.Next := nil;
            FreeVariableNodes(arena, item);
        end else previous := item;
        item := next;
    end;
end;

procedure UnloadModule(var session : TAshSession; owner : PAshModule);
var
    scope : PAshScope;
    child : PAshModule;

begin
    if owner = nil then exit;
    repeat
        child := session.Modules.First;
        while (child <> nil) and (child^.NestedOwner <> owner) do child := child^.Next;
        if child = nil then break;
        UnloadModule(session, child);
    until false;
    if owner^.NestedOwner = nil then RemoveImportedVariables(session.Arena^, RootScope(session.Scope), owner)
    else RemoveImportedVariables(session.Arena^, PAshScope(owner^.NestedOwner^.PrivateScope), owner);
    DeactivateModuleTypes(session.Types, owner);
    UnpublishModule(session.Modules, owner);
    scope := PAshScope(owner^.PrivateScope);
    if scope <> nil then begin
        FreeScopedModules(session.Arena^, session.Modules, scope);
        ReleaseScopeVariables(session, scope);
        ArenaFree(session.Arena^, scope);
        owner^.PrivateScope := nil;
    end;
    FreeModule(session.Arena^, owner);
end;

function ModuleInUse(var session : TAshSession; owner : PAshModule) : Boolean;
var
    current : PAshModule;
    item    : PAshValueItem;

begin
    ModuleInUse := false;
    current := session.Modules.First;
    while current <> nil do begin
        if (current <> owner) and (current^.Dependencies <> nil) then begin
            item := current^.Dependencies^.First;
            while item <> nil do begin
                if SameName(item^.Value^.Text, owner^.Name) then exit(true);
                item := item^.Next;
            end;
        end;
        current := current^.Next;
    end;
end;

function LoadDependency(var session : TAshSession; owner : PAshModule; specification : PAshValue) : Boolean;
var
    name     : PChar;
    minimum  : PChar;
    maximum  : PChar;
    required : PChar;
    imported : PAshModule;
    value    : PAshValue;
    success  : Boolean;

begin
    LoadDependency := false;
    if specification = nil then exit;
    minimum := nil;
    maximum := nil;
    required := nil;
    if specification^.Kind = avText then name := specification^.Text
    else if specification^.Kind = avHashtable then begin
        name := DescriptorText(specification, 'ModuleName');
        minimum := DescriptorText(specification, 'ModuleVersion');
        maximum := DescriptorText(specification, 'MaximumVersion');
        required := DescriptorText(specification, 'RequiredVersion');
        if (DescriptorProperty(specification, 'GUID') <> nil) or
           ((DescriptorProperty(specification, 'ModuleVersion') <> nil) and (minimum = nil)) or
           ((DescriptorProperty(specification, 'MaximumVersion') <> nil) and (maximum = nil)) or
           ((DescriptorProperty(specification, 'RequiredVersion') <> nil) and (required = nil)) then begin
            WriteError(session, 'Import-Module: unsupported dependency specification.');
            exit;
        end;
    end else begin
        WriteError(session, 'Import-Module: invalid required module.');
        exit;
    end;
    if (name = nil) or (name^ = #0) then begin
        WriteError(session, 'Import-Module: required module name is missing.');
        exit;
    end;
    if not ImportModule(session, name, minimum, maximum, required, false, false, imported) then exit;
    value := NewText(session.Arena^, imported^.Name);
    success := (value <> nil) and AppendValue(session.Arena^, owner^.Dependencies, value);
    ReleaseValue(session.Arena^, value);
    LoadDependency := success;
end;

function LoadDependencies(var session : TAshSession; owner : PAshModule) : Boolean;
var
    required : PAshValue;
    item     : PAshValueItem;
    success  : Boolean;

begin
    required := DescriptorProperty(owner^.Descriptor, 'RequiredModules');
    if required = nil then exit(true);
    owner^.Dependencies := NewArray(session.Arena^);
    if owner^.Dependencies = nil then exit(false);
    if required^.Kind <> avArray then exit(LoadDependency(session, owner, required));
    item := required^.First;
    success := true;
    while success and (item <> nil) do begin
        success := LoadDependency(session, owner, item^.Value);
        item := item^.Next;
    end;
    LoadDependencies := success;
end;

function SelectedExport(owner : PAshModule; patterns : PAshValue; name : PChar; defaultExport : Boolean) : Boolean;
begin
    if not owner^.ExportExplicit then exit(defaultExport);
    SelectedExport := (patterns <> nil) and ExportMatches(patterns, name);
end;

function AppendModulePatterns(var arena : TAshArena; arguments : PAshArgument; name : PChar; var patterns : PAshValue) : Boolean;
var
    item    : PAshValueItem;
    value   : PAshValue;
    success : Boolean;

begin
    success := true;
    while (arguments <> nil) and success do begin
        if not arguments^.NamedToken and (arguments^.Binding <> nil) and SameName(arguments^.Binding^.Name, name) then begin
            if patterns = nil then patterns := NewArray(arena);
            if patterns = nil then exit(false);
            if (arguments^.Resolved <> nil) and (arguments^.Resolved^.Kind = avArray) then begin
                item := arguments^.Resolved^.First;
                while (item <> nil) and success do begin
                    success := (item^.Value <> nil) and (item^.Value^.Kind = avText) and AppendValue(arena, patterns, item^.Value);
                    item := item^.Next;
                end;
            end else if arguments^.Resolved <> nil then begin
                success := (arguments^.Resolved^.Kind = avText) and AppendValue(arena, patterns, arguments^.Resolved);
            end else if not arguments^.IsVariable and not arguments^.IsExpression then begin
                value := NewText(arena, arguments^.Value);
                success := (value <> nil) and AppendValue(arena, patterns, value);
                ReleaseValue(arena, value);
            end;
        end;
        arguments := arguments^.Next;
    end;
    AppendModulePatterns := success;
end;

function BuildExportedVariables(var session : TAshSession; owner : PAshModule) : Boolean;
var
    scope    : PAshScope;
    variable : PAshVariable;
    success  : Boolean;

begin
    owner^.ExportedVariables := NewHashtable(session.Arena^);
    if owner^.ExportedVariables = nil then exit(false);
    scope := PAshScope(owner^.PrivateScope);
    if scope = nil then exit(true);
    variable := scope^.Variables;
    success := true;
    while (variable <> nil) and success do begin
        if (FindVariable(scope, variable^.Name, false) = variable) and
           SelectedExport(owner, owner^.VariablePatterns, variable^.Name, (variable^.ImportOwner <> nil) and (variable^.ImportOwner^.NestedOwner = owner)) and
           ExportMatches(DescriptorProperty(owner^.Descriptor, 'VariablesToExport'), variable^.Name) then
            success := AddProperty(session.Arena^, owner^.ExportedVariables, variable^.Name, variable^.Storage, true);
        variable := variable^.Next;
    end;
    BuildExportedVariables := success;
end;

function VariableClobber(scope : PAshScope; owner : PAshModule; name : PChar) : Boolean;
var
    item : PAshVariable;

begin
    item := scope^.Variables;
    while item <> nil do begin
        if SameName(item^.Name, name) then begin
            if (item^.ImportOwner = nil) or not SameName(item^.ImportOwner^.Name, owner^.Name) then exit(true);
        end;
        item := item^.Next;
    end;
    VariableClobber := false;
end;

function PrepareVariableBindings(var session : TAshSession; owner : PAshModule; scope : PAshScope; patterns : PAshValue; noClobber : Boolean; var bindings : PAshVariable) : Boolean;
var
    member : PAshProperty;
    item   : PAshVariable;

begin
    bindings := nil;
    if owner^.ExportedVariables = nil then exit(true);
    member := owner^.ExportedVariables^.Properties;
    while member <> nil do begin
        if ExportMatches(patterns, member^.Name) and (not noClobber or not VariableClobber(scope, owner, member^.Name)) then begin
            item := PAshVariable(ArenaAlloc(session.Arena^, SizeOf(TAshVariable)));
            if item = nil then begin
                FreeVariableNodes(session.Arena^, bindings);
                exit(false);
            end;
            item^.Name := CopySpan(session.Arena^, member^.Name, TextLength(member^.Name));
            if item^.Name = nil then begin
                ArenaFree(session.Arena^, item);
                FreeVariableNodes(session.Arena^, bindings);
                exit(false);
            end;
            item^.Storage := RetainValue(member^.Value);
            item^.ImportOwner := owner;
            item^.Next := bindings;
            bindings := item;
        end;
        member := member^.Next;
    end;
    PrepareVariableBindings := true;
end;

procedure PublishVariableBindings(var arena : TAshArena; owner : PAshModule; scope : PAshScope; bindings : PAshVariable);
var
    item : PAshVariable;

begin
    RemoveImportedVariables(arena, scope, owner);
    if bindings = nil then exit;
    item := bindings;
    while item^.Next <> nil do item := item^.Next;
    item^.Next := scope^.Variables;
    scope^.Variables := bindings;
end;

function PublishNestedVariables(var session : TAshSession; owner : PAshModule) : Boolean;
var
    child    : PAshModule;
    bindings : PAshVariable;
    scope    : PAshScope;

begin
    scope := PAshScope(owner^.PrivateScope);
    child := session.Modules.First;
    while child <> nil do begin
        if child^.NestedOwner = owner then begin
            if not PrepareVariableBindings(session, child, scope, nil, true, bindings) then exit(false);
            PublishVariableBindings(session.Arena^, child, scope, bindings);
        end;
        child := child^.Next;
    end;
    PublishNestedVariables := true;
end;

function ForwardNestedExports(var session : TAshSession; owner : PAshModule) : Boolean;
var
    child   : PAshModule;
    command : PAshCommand;

begin
    child := session.Modules.First;
    while child <> nil do begin
        if child^.NestedOwner = owner then begin
            command := child^.Commands;
            while command <> nil do begin
                if command^.Exported and not AddForwardCommand(session.Arena^, owner, command) then exit(false);
                command := command^.Next;
            end;
        end;
        child := child^.Next;
    end;
    ForwardNestedExports := true;
end;

type
    PCommandPublication = ^TCommandPublication;
    TCommandPublication = record
        Next    : PCommandPublication;
        Command : PAshCommand;
        Name    : PChar;
        Visible : Boolean;
    end;

function PrefixedName(var arena : TAshArena; name, prefix : PChar) : PChar;
var
    boundary : uint32;
    size     : uint32;
    length   : uint32;
    index    : uint32;
    text     : PChar;

begin
    size := TextLength(prefix);
    length := TextLength(name);
    if size = 0 then exit(nil);
    if length >= High(uint32) - size then exit(nil);
    boundary := 0;
    while (boundary < length) and (name[boundary] <> '-') do inc(boundary);
    if boundary = length then boundary := 0 else inc(boundary);
    text := PChar(ArenaAlloc(arena, length + size + 1));
    if text = nil then exit(nil);
    index := 0;
    while index < boundary do begin
        text[index] := name[index];
        inc(index);
    end;
    for index := 0 to size - 1 do text[boundary + index] := prefix[index];
    for index := boundary to length do text[index + size] := name[index];
    PrefixedName := text;
end;

procedure RefreshModuleCompletion(var session : TAshSession);
var
    catalog   : PAshModuleCandidate;
    candidate : PAshModuleCandidate;
    cache     : PAshValue;
    member    : PAshProperty;
    names     : PAshValue;
    item      : PAshValueItem;
    value     : PAshValue;
    prefix    : PChar;
    name      : PChar;
    success   : Boolean;

begin
    if session.ModuleCacheValid then exit;
    ReleaseValue(session.Arena^, session.ModuleExportCache);
    session.ModuleExportCache := nil;
    if not DiscoverModuleExports(session.Host, session.Arena^, catalog) then exit;
    if catalog = nil then begin
        session.ModuleCacheValid := true;
        exit;
    end;
    cache := NewHashtable(session.Arena^);
    success := cache <> nil;
    candidate := catalog;
    while (candidate <> nil) and success do begin
        if (candidate^.ExportedNames <> nil) and (candidate^.ExportedNames^.Count > 0) then begin
            member := FindProperty(cache, candidate^.Name);
            if member = nil then begin
                names := NewArray(session.Arena^);
                success := (names <> nil) and AddProperty(session.Arena^, cache, candidate^.Name, names, true);
                ReleaseValue(session.Arena^, names);
                if not success then break;
                member := FindProperty(cache, candidate^.Name);
            end;
            names := member^.Value;
            prefix := DescriptorText(candidate^.Descriptor, 'DefaultCommandPrefix');
            item := candidate^.ExportedNames^.First;
            while (item <> nil) and success do begin
                value := RetainValue(item^.Value);
                if TextLength(prefix) <> 0 then begin
                    ReleaseValue(session.Arena^, value);
                    name := PrefixedName(session.Arena^, item^.Value^.Text, prefix);
                    value := NewText(session.Arena^, name);
                    ArenaFree(session.Arena^, name);
                end;
                success := value <> nil;
                if success and not ExportMatches(names, value^.Text) then success := AppendValue(session.Arena^, names, value);
                ReleaseValue(session.Arena^, value);
                item := item^.Next;
            end;
        end;
        candidate := candidate^.Next;
    end;
    FreeModuleCandidates(session.Arena^, catalog);
    if success then begin
        session.ModuleExportCache := cache;
        session.ModuleCacheValid := true;
    end else ReleaseValue(session.Arena^, cache);
end;

function CommandClobber(var session : TAshSession; owner : PAshModule; name : PChar) : Boolean;
var
    other : PAshModule;

begin
    other := session.Modules.First;
    while other <> nil do begin
        if (other <> owner) and not SameName(other^.Name, owner^.Name) and (FindPublishedCommand(other, name) <> nil) then exit(true);
        other := other^.Next;
    end;
    CommandClobber := false;
end;

function PublishModuleMembers(var session : TAshSession; owner : PAshModule; noClobber : Boolean; var options : TAshImportOptions) : Boolean;
var
    publication : PCommandPublication;
    item        : PCommandPublication;
    command     : PAshCommand;
    prefix      : PChar;
    name        : PChar;
    success     : Boolean;
    scope       : PAshScope;
    variables   : PAshVariable;

begin
    if owner^.NestedOwner <> nil then exit(true);
    prefix := options.Prefix;
    if prefix = nil then prefix := DescriptorText(owner^.Descriptor, 'DefaultCommandPrefix');
    publication := nil;
    variables := nil;
    success := true;
    command := owner^.Commands;
    while (command <> nil) and success do begin
        item := PCommandPublication(ArenaAlloc(session.Arena^, SizeOf(TCommandPublication)));
        if item = nil then begin
            success := false;
            break;
        end;
        item^.Next := publication;
        publication := item;
        item^.Command := command;
        item^.Name := nil;
        item^.Visible := command^.Exported;
        if item^.Visible then begin
            if command^.AliasTarget <> nil then item^.Visible := ExportMatches(options.Aliases, command^.Name)
            else item^.Visible := ExportMatches(options.Functions, command^.Name);
        end;
        if item^.Visible and (TextLength(prefix) <> 0) then begin
            item^.Name := PrefixedName(session.Arena^, command^.Name, prefix);
            success := item^.Name <> nil;
        end;
        name := command^.Name;
        if item^.Name <> nil then name := item^.Name;
        if success and item^.Visible and noClobber then item^.Visible := not CommandClobber(session, owner, name);
        command := command^.Next;
    end;
    scope := RootScope(session.Scope);
    if success then success := PrepareVariableBindings(session, owner, scope, options.Variables, noClobber, variables);
    if success then PublishVariableBindings(session.Arena^, owner, scope, variables);
    while publication <> nil do begin
        item := publication;
        publication := item^.Next;
        if success then begin
            ArenaFree(session.Arena^, item^.Command^.PublicName);
            item^.Command^.PublicName := item^.Name;
            item^.Command^.Unqualified := item^.Visible;
            item^.Name := nil;
        end;
        ArenaFree(session.Arena^, item^.Name);
        ArenaFree(session.Arena^, item);
    end;
    if not success then WriteError(session, 'Import-Module: could not publish module members.');
    PublishModuleMembers := success;
end;

function LoadCandidate(var session : TAshSession; candidate : PAshModuleCandidate; previous, nestedOwner : PAshModule; noClobber : Boolean; var options : TAshImportOptions; var imported : PAshModule) : Boolean; forward;

procedure EmptyImportOptions(var options : TAshImportOptions);
begin
    options.Prefix := nil;
    options.Functions := nil;
    options.Aliases := nil;
    options.Variables := nil;
end;

function LoadNestedModule(var session : TAshSession; owner : PAshModule; specification : PAshValue) : Boolean;
var
    name       : PChar;
    path       : PChar;
    constraint : TAshVersionConstraint;
    catalog    : PAshModuleCandidate;
    candidate  : PAshModuleCandidate;
    ancestor   : PAshModule;
    imported   : PAshModule;
    child      : PAshModule;
    options    : TAshImportOptions;
    success    : Boolean;

begin
    if (specification = nil) or (session.ModuleImportDepth >= 16) then exit(false);
    constraint.Minimum := nil;
    constraint.Maximum := nil;
    constraint.Required := nil;
    if specification^.Kind = avText then name := specification^.Text
    else if specification^.Kind = avHashtable then begin
        name := DescriptorText(specification, 'ModuleName');
        constraint.Minimum := DescriptorText(specification, 'ModuleVersion');
        constraint.Maximum := DescriptorText(specification, 'MaximumVersion');
        constraint.Required := DescriptorText(specification, 'RequiredVersion');
        if (DescriptorProperty(specification, 'GUID') <> nil) or
           ((DescriptorProperty(specification, 'ModuleVersion') <> nil) and (constraint.Minimum = nil)) or
           ((DescriptorProperty(specification, 'MaximumVersion') <> nil) and (constraint.Maximum = nil)) or
           ((DescriptorProperty(specification, 'RequiredVersion') <> nil) and (constraint.Required = nil)) then exit(false);
    end else exit(false);
    if (name = nil) or (name^ = #0) or not ValidVersionConstraint(constraint) then exit(false);
    catalog := nil;
    if IsModulePath(name) then begin
        if name^ = '/' then path := CopySpan(session.Arena^, name, TextLength(name))
        else path := ResolveRootPath(session.Host, session.Arena^, owner^.Path, name);
        if path = nil then exit(false);
        catalog := ModuleCandidate(session.Host, session.Arena^, path);
        ArenaFree(session.Arena^, path);
        candidate := catalog;
    end else begin
        if not DiscoverModules(session.Host, session.Arena^, name, catalog) then exit(false);
        candidate := SelectModule(catalog, name, constraint);
    end;
    success := (candidate <> nil) and VersionMatches(candidate^.Version, constraint);
    ancestor := owner;
    while (ancestor <> nil) and success do begin
        if SameName(candidate^.Path, ancestor^.Path) then success := false;
        ancestor := ancestor^.NestedOwner;
    end;
    if success then begin
        child := session.Modules.First;
        while child <> nil do begin
            if (child^.NestedOwner = owner) and SameName(child^.Path, candidate^.Path) then begin
                FreeModuleCandidates(session.Arena^, catalog);
                exit(true);
            end;
            child := child^.Next;
        end;
        EmptyImportOptions(options);
        inc(session.ModuleImportDepth);
        success := LoadCandidate(session, candidate, nil, owner, false, options, imported);
        dec(session.ModuleImportDepth);
    end;
    FreeModuleCandidates(session.Arena^, catalog);
    if not success then WriteError(session, 'Import-Module: could not load nested module.');
    LoadNestedModule := success;
end;

function LoadNestedModules(var session : TAshSession; owner : PAshModule) : Boolean;
var
    nested  : PAshValue;
    item    : PAshValueItem;
    success : Boolean;

begin
    nested := DescriptorProperty(owner^.Descriptor, 'NestedModules');
    if nested = nil then exit(true);
    if nested^.Kind <> avArray then exit(LoadNestedModule(session, owner, nested));
    item := nested^.First;
    success := true;
    while (item <> nil) and success do begin
        success := LoadNestedModule(session, owner, item^.Value);
        item := item^.Next;
    end;
    LoadNestedModules := success;
end;

function InitializeImportedModule(var session : TAshSession; ownerModule : PAshModule) : Boolean;
var
    previousModule    : PAshModule;
    previousScope     : PAshScope;
    privateScope      : PAshScope;
    previousResults   : PAshValue;
    previousObject    : PAshValue;
    previousInput     : PAshValue;
    initResults       : PAshValue;
    previousCapture   : Boolean;
    previousLoopDepth : uint32;
    success           : Boolean;
    helpLexer         : TAshLexer;
    helpToken         : TAshToken;
    adjacentHelp      : PChar;
    command           : PAshCommand;

begin
    InitializeImportedModule := false;
    if ownerModule^.RootPath^ = #0 then begin
        ownerModule^.Source.Data := CopySpan(session.Arena^, '', 0);
        ownerModule^.Source.Length := 0;
        success := ownerModule^.Source.Data <> nil;
    end else success := session.Host.LoadText(session.Host.Context, ownerModule^.RootPath, session.Arena^, ownerModule^.Source);
    if not success then begin
        WriteError(session, 'Import-Module: could not load script module.');
        exit;
    end;
    if (ownerModule^.Source.Length >= 3) and (ownerModule^.Source.Data[0] = #$EF) and
       (ownerModule^.Source.Data[1] = #$BB) and (ownerModule^.Source.Data[2] = #$BF) then begin
        adjacentHelp := CopySpan(session.Arena^, @ownerModule^.Source.Data[3], ownerModule^.Source.Length - 3);
        if adjacentHelp = nil then exit;
        ArenaFree(session.Arena^, ownerModule^.Source.Data);
        ownerModule^.Source.Data := adjacentHelp;
        dec(ownerModule^.Source.Length, 3);
    end;
    ownerModule^.HelpText := LeadingHelp(session.Arena^, ownerModule^.Source.Data, ownerModule^.Source.Length);
    ownerModule^.HelpOwned := ownerModule^.HelpText <> nil;
    if ownerModule^.HelpOwned then begin
        InitLexer(helpLexer, ownerModule^.Source.Data, ownerModule^.Source.Length);
        repeat
            helpToken := NextToken(helpLexer);
        until not (helpToken.Kind in [atNewLine, atSemicolon]);
        if (helpToken.Kind = atWord) and (helpToken.Length = 8) and StartsWithName(@helpLexer.Source[helpToken.Offset], 'function', 8) then begin
            adjacentHelp := TrailingHelp(session.Arena^, helpLexer.Source, helpToken.Offset);
            if (adjacentHelp <> nil) and SameName(adjacentHelp, ownerModule^.HelpText) then begin
                ArenaFree(session.Arena^, ownerModule^.HelpText);
                ownerModule^.HelpText := nil;
                ownerModule^.HelpOwned := false;
            end;
            ArenaFree(session.Arena^, adjacentHelp);
        end;
    end;
    initResults := NewArray(session.Arena^);
    if initResults = nil then exit;
    previousScope := session.Scope;
    if not PushScopeFrom(session, RootScope(previousScope), true, ownerModule) then begin
        ReleaseValue(session.Arena^, initResults);
        exit;
    end;
    privateScope := session.Scope;
    ownerModule^.PrivateScope := privateScope;
    previousModule := session.ImportingModule;
    previousResults := session.Results;
    previousObject := session.CurrentObject;
    previousInput := session.PipelineInput;
    previousCapture := session.Capturing;
    previousLoopDepth := session.LoopDepth;
    session.ImportingModule := ownerModule;
    session.Results := initResults;
    session.CurrentObject := nil;
    session.PipelineInput := nil;
    session.Capturing := true;
    session.LoopDepth := 0;
    success := PublishNestedVariables(session, ownerModule);
    if success then success := ExecuteSource(session, ownerModule^.Source.Data, ownerModule^.Source.Length);
    if session.Flow = afReturn then session.Flow := afNone;
    session.ImportingModule := previousModule;
    session.Results := previousResults;
    session.CurrentObject := previousObject;
    session.PipelineInput := previousInput;
    session.Capturing := previousCapture;
    session.LoopDepth := previousLoopDepth;
    session.Scope := previousScope;
    ReleaseValue(session.Arena^, initResults);
    if not success then begin
        WriteError(session, 'Import-Module: module initialization failed.');
        exit;
    end;
    if not ForwardNestedExports(session, ownerModule) then exit;
    command := ownerModule^.Commands;
    while command <> nil do begin
        if command^.AliasTarget <> nil then command^.Exported := SelectedExport(ownerModule, ownerModule^.AliasPatterns, command^.Name, true) and
            ExportMatches(DescriptorProperty(ownerModule^.Descriptor, 'AliasesToExport'), command^.Name)
        else command^.Exported := SelectedExport(ownerModule, ownerModule^.ExportPatterns, command^.Name, true) and
            ExportMatches(DescriptorProperty(ownerModule^.Descriptor, 'FunctionsToExport'), command^.Name);
        command^.Unqualified := false;
        command := command^.Next;
    end;
    InitializeImportedModule := BuildExportedVariables(session, ownerModule);
end;

function LoadCandidate(var session : TAshSession; candidate : PAshModuleCandidate; previous, nestedOwner : PAshModule; noClobber : Boolean; var options : TAshImportOptions; var imported : PAshModule) : Boolean;
var
    owner : PAshModule;

begin
    LoadCandidate := false;
    imported := nil;
    owner := CreateModule(session.Arena^, candidate^.Name);
    if owner = nil then exit;
    owner^.Path := CopySpan(session.Arena^, candidate^.Path, TextLength(candidate^.Path));
    owner^.RootPath := CopySpan(session.Arena^, candidate^.RootPath, TextLength(candidate^.RootPath));
    owner^.Version := CopySpan(session.Arena^, candidate^.Version, TextLength(candidate^.Version));
    owner^.Descriptor := RetainValue(candidate^.Descriptor);
    owner^.NestedOwner := nestedOwner;
    if (owner^.Path = nil) or (owner^.RootPath = nil) or (owner^.Version = nil) then begin
        FreeModule(session.Arena^, owner);
        exit;
    end;
    owner^.Loading := true;
    PublishModule(session.Modules, owner);
    if not LoadDependencies(session, owner) or not LoadNestedModules(session, owner) or not InitializeImportedModule(session, owner) or
       not PublishModuleMembers(session, owner, noClobber, options) then exit;
    owner^.Loading := false;
    if previous <> nil then UnloadModule(session, previous);
    imported := owner;
    LoadCandidate := true;
end;

function ImportModuleInternal(var session : TAshSession; name, minimum, maximum, required : PChar; force, noClobber, republish : Boolean; var options : TAshImportOptions; var imported : PAshModule) : Boolean;
var
    constraint    : TAshVersionConstraint;
    existing      : PAshModule;
    checkpoint    : PAshModule;
    catalog       : PAshModuleCandidate;
    candidate     : PAshModuleCandidate;
    version       : PChar;
    directoryName : PChar;
    cursor        : PChar;
    success       : Boolean;
    explicitPath  : Boolean;

begin
    ImportModuleInternal := false;
    imported := nil;
    if (name = nil) or (name^ = #0) or (session.Host.LoadText = nil) then exit;
    if session.ModuleImportDepth >= 16 then begin
        WriteError(session, 'Import-Module: module dependency depth exceeded.');
        exit;
    end;
    if force and ((session.ModuleImportDepth <> 0) or (session.Depth > 1)) then begin
        WriteError(session, 'Import-Module: Force is available at the session scope.');
        exit;
    end;
    constraint.Minimum := minimum;
    constraint.Maximum := maximum;
    constraint.Required := required;
    if not ValidVersionConstraint(constraint) then begin
        WriteError(session, 'Import-Module: invalid version constraint.');
        exit;
    end;
    explicitPath := IsModulePath(name);
    existing := FindModule(session.Modules, name);
    if existing <> nil then begin
        if existing^.Loading then begin
            WriteError(session, 'Import-Module: cyclic module dependency.');
            exit;
        end;
        version := existing^.Version;
        if version = nil then version := '0.0.0';
        if not force then begin
            if not VersionMatches(version, constraint) then begin
                WriteError(session, 'Import-Module: the loaded version does not satisfy the request.');
                exit;
            end;
            imported := existing;
            if republish and (existing^.PrivateScope <> nil) then exit(PublishModuleMembers(session, existing, noClobber, options));
            exit(true);
        end;
        if (existing^.PrivateScope = nil) or ModuleInUse(session, existing) then begin
            WriteError(session, 'Import-Module: cannot reload a built-in or required module.');
            exit;
        end;
        if not explicitPath and (existing^.Path <> nil) and (minimum = nil) and (maximum = nil) and (required = nil) then begin
            name := existing^.Path;
            explicitPath := true;
        end;
    end;
    catalog := nil;
    if explicitPath then begin
        catalog := ModuleCandidate(session.Host, session.Arena^, name);
        candidate := catalog;
    end else begin
        cursor := name;
        while not (cursor^ in ['/', #0]) do inc(cursor);
        if cursor^ = '/' then begin
            success := DiscoverModuleDirectory(session.Host, session.Arena^, name, directoryName, catalog);
            candidate := SelectModule(catalog, directoryName, constraint);
            ArenaFree(session.Arena^, directoryName);
            if not success then begin
                FreeModuleCandidates(session.Arena^, catalog);
                exit;
            end;
        end else begin
            if not DiscoverModules(session.Host, session.Arena^, name, catalog) then exit;
            candidate := SelectModule(catalog, name, constraint);
        end;
    end;
    success := (candidate <> nil) and VersionMatches(candidate^.Version, constraint);
    if success then begin
        existing := FindModule(session.Modules, candidate^.Name);
        if existing <> nil then begin
            if existing^.Loading then begin
                WriteError(session, 'Import-Module: cyclic module dependency.');
                success := false;
            end else if not force then begin
                if SameName(existing^.Path, candidate^.Path) and VersionMatches(existing^.Version, constraint) then begin
                    imported := existing;
                    FreeModuleCandidates(session.Arena^, catalog);
                    if republish and (existing^.PrivateScope <> nil) then exit(PublishModuleMembers(session, existing, noClobber, options));
                    exit(true);
                end;
                WriteError(session, 'Import-Module: a different module with this name is already loaded.');
                success := false;
            end else if (existing^.PrivateScope = nil) or ModuleInUse(session, existing) then begin
                WriteError(session, 'Import-Module: cannot reload a built-in or required module.');
                success := false;
            end;
        end;
    end;
    if success then begin
        checkpoint := session.Modules.First;
        inc(session.ModuleImportDepth);
        success := LoadCandidate(session, candidate, existing, nil, noClobber, options, imported);
        dec(session.ModuleImportDepth);
        if not success then
            while (session.Modules.First <> nil) and (session.Modules.First <> checkpoint) do UnloadModule(session, session.Modules.First);
    end else if candidate = nil then WriteError(session, 'Import-Module: no valid module matched the requested name or version.')
    else if not VersionMatches(candidate^.Version, constraint) then WriteError(session, 'Import-Module: the module version does not satisfy the request.');
    FreeModuleCandidates(session.Arena^, catalog);
    ImportModuleInternal := success;
end;

function ImportModule(var session : TAshSession; name, minimum, maximum, required : PChar; force, noClobber : Boolean; var imported : PAshModule) : Boolean;
var
    options : TAshImportOptions;

begin
    EmptyImportOptions(options);
    ImportModule := ImportModuleInternal(session, name, minimum, maximum, required, force, noClobber, false, options, imported);
end;

function ImportModuleFiltered(var session : TAshSession; name, minimum, maximum, required : PChar; force, noClobber : Boolean; var options : TAshImportOptions; var imported : PAshModule) : Boolean;
begin
    ImportModuleFiltered := ImportModuleInternal(session, name, minimum, maximum, required, force, noClobber, true, options, imported);
end;

function AutoLoadCommand(var session : TAshSession; name : PChar; var found : Boolean) : Boolean;
var
    catalog       : PAshModuleCandidate;
    candidate     : PAshModuleCandidate;
    best          : PAshModuleCandidate;
    imported      : PAshModule;
    filter        : PChar;
    command       : PChar;
    index         : uint32;
    exportedNames : PAshValue;
    item          : PAshValueItem;
    prefix        : PChar;
    prefixed      : PChar;
    matches       : Boolean;

begin
    AutoLoadCommand := true;
    found := false;
    if (name = nil) or (name^ = #0) or IsAshScriptPath(name) then exit;
    index := 0;
    while not (name[index] in [#0, '\', '/']) do inc(index);
    if name[index] = '/' then exit;
    filter := nil;
    command := name;
    if name[index] = '\' then begin
        filter := CopySpan(session.Arena^, name, index);
        if filter = nil then exit(false);
        command := @name[index + 1];
        if FindModule(session.Modules, filter) <> nil then begin
            ArenaFree(session.Arena^, filter);
            exit;
        end;
    end;
    if not DiscoverModules(session.Host, session.Arena^, filter, catalog) then begin
        ArenaFree(session.Arena^, filter);
        exit(false);
    end;
    best := nil;
    candidate := catalog;
    while candidate <> nil do begin
        if FindModule(session.Modules, candidate^.Name) = nil then begin
            exportedNames := candidate^.ExportedNames;
            matches := false;
            prefix := DescriptorText(candidate^.Descriptor, 'DefaultCommandPrefix');
            if exportedNames <> nil then begin
                if (filter <> nil) or (TextLength(prefix) = 0) then matches := ExportMatches(exportedNames, command);
                if not matches and (TextLength(prefix) <> 0) then begin
                    item := exportedNames^.First;
                    while (item <> nil) and not matches do begin
                        prefixed := PrefixedName(session.Arena^, item^.Value^.Text, prefix);
                        matches := SameName(prefixed, command);
                        ArenaFree(session.Arena^, prefixed);
                        item := item^.Next;
                    end;
                end;
            end;
            if matches then begin
                if best = nil then best := candidate
                else if SameName(best^.Name, candidate^.Name) and (CompareModuleVersions(candidate^.Version, best^.Version) > 0) then best := candidate;
            end;
        end;
        candidate := candidate^.Next;
    end;
    if best <> nil then begin
        found := true;
        AutoLoadCommand := ImportModule(session, best^.Path, nil, nil, nil, false, false, imported);
    end;
    FreeModuleCandidates(session.Arena^, catalog);
    ArenaFree(session.Arena^, filter);
end;

function VariableScope(var session : TAshSession; name : PChar; var identifier : PChar; var searchParents : Boolean) : PAshScope;
var
    scope : PAshScope;
    check : PChar;

begin
    VariableScope := nil;
    identifier := nil;
    searchParents := true;
    if (name = nil) or (name^ <> '$') then exit;
    scope := session.Scope;
    identifier := @name[1];
    if StartsWithName(identifier, 'global:', 7) then begin
        inc(identifier, 7);
        while (scope <> nil) and (scope^.Parent <> nil) do scope := scope^.Parent;
        searchParents := false;
    end else if StartsWithName(identifier, 'local:', 6) then begin
        inc(identifier, 6);
        searchParents := false;
    end else if StartsWithName(identifier, 'script:', 7) then begin
        inc(identifier, 7);
        while (scope <> nil) and not scope^.ScriptRoot do scope := scope^.Parent;
        searchParents := false;
    end;
    if identifier^ = #0 then exit;
    check := identifier;
    while check^ <> #0 do begin
        if check^ = ':' then begin
            WriteError(session, 'Ash: this variable scope is not supported yet.');
            exit;
        end;
        inc(check);
    end;
    VariableScope := scope;
end;

function FindVariable(scope : PAshScope; name : PChar; searchParents : Boolean) : PAshVariable;
var
    variable : PAshVariable;

begin
    while scope <> nil do begin
        variable := scope^.Variables;
        while variable <> nil do begin
            if SameName(variable^.Name, name) then exit(variable);
            variable := variable^.Next;
        end;
        if not searchParents then break;
        scope := scope^.Parent;
    end;
    FindVariable := nil;
end;

function EvaluateVariable(var session : TAshSession; name : PChar; var value : PAshValue) : Boolean;
var
    variable      : PAshVariable;
    environment   : TAshText;
    text          : PChar;
    scope         : PAshScope;
    identifier    : PChar;
    searchParents : Boolean;

begin
    value := nil;
    if (TextLength(name) >= 5) and StartsWithName(name, '$env:', 5) then begin
        if session.Host.LoadEnvironment = nil then exit(true);
        if not session.Host.LoadEnvironment(session.Host.Context, session.Arena^, environment) then begin
            WriteError(session, 'Ash: could not read the process environment.');
            exit(false);
        end;
        text := FindEnvironmentValue(environment, @name[5]);
        if text <> nil then value := NewText(session.Arena^, text);
        EvaluateVariable := (text = nil) or (value <> nil);
        ArenaFree(session.Arena^, environment.Data);
        exit;
    end;
    scope := VariableScope(session, name, identifier, searchParents);
    if scope = nil then exit(false);
    if SameName(identifier, '_') or SameName(identifier, 'PSItem') then begin
        value := RetainValue(session.CurrentObject);
        exit(true);
    end;
    if SameName(identifier, 'LASTEXITCODE') then value := NewInteger(session.Arena^, session.LastExitCode)
    else if SameName(identifier, '?') then value := NewBoolean(session.Arena^, session.LastSuccess)
    else if SameName(identifier, 'Error') then begin
        value := RetainValue(session.ErrorHistory);
        exit(true);
    end
    else if SameName(identifier, 'true') then value := NewBoolean(session.Arena^, true)
    else if SameName(identifier, 'false') then value := NewBoolean(session.Arena^, false)
    else begin
        if SameName(identifier, 'null') then exit(true);
        variable := FindVariable(scope, identifier, searchParents);
        if variable <> nil then value := RetainValue(variable^.Storage^.ReferencedValue);
        exit(true);
    end;
    EvaluateVariable := value <> nil;
    if not EvaluateVariable then WriteError(session, 'Ash: insufficient arena memory.');
end;

function SelectIndex(var session : TAshSession; value : PAshValue; index : sint64; var selected : PAshValue) : Boolean;
var
    count : uint32;
    ch    : array[0..1] of char;

begin
    selected := nil;
    SelectIndex := true;
    if value = nil then exit;
    if value^.Kind in [avArray, avBytes] then begin
        count := SequenceLength(value);
        if index < 0 then index := index + count;
        if (index >= 0) and (index < count) then begin
            selected := SequenceItem(session.Arena^, value, uint32(index));
            if (value^.Kind = avBytes) and (selected = nil) then SelectIndex := false;
        end;
    end else if value^.Kind = avText then begin
        count := TextLength(value^.Text);
        if index < 0 then index := index + count;
        if (index >= 0) and (index < count) then begin
            ch[0] := value^.Text[uint32(index)];
            ch[1] := #0;
            selected := NewText(session.Arena^, @ch[0]);
            SelectIndex := selected <> nil;
        end;
    end else if (index = 0) or (index = -1) then selected := RetainValue(value);
end;

function SelectProperty(var session : TAshSession; value : PAshValue; name : PChar; var selected : PAshValue) : Boolean;
var
    propertyItem : PAshProperty;
    item         : PAshValueItem;
    child        : PAshValueItem;
    member       : PAshValue;
    values       : PAshValue;
    success      : Boolean;

begin
    SelectProperty := true;
    selected := nil;
    if value = nil then begin
        if SameName(name, 'Count') then begin
            selected := NewInteger(session.Arena^, 0);
            SelectProperty := selected <> nil;
        end;
        exit;
    end;
    if (value^.Kind = avReference) and SameName(name, 'Value') then begin
        selected := RetainValue(value^.ReferencedValue);
        exit;
    end;
    if value^.Kind = avEncoding then exit(ReadEncodingProperty(session.Arena^, value, name, selected));
    if value^.Kind = avStream then exit(StreamProperty(session.Arena^, value, name, selected));
    if value^.Kind in [avObject, avHashtable] then begin
        propertyItem := FindProperty(value, name);
        if propertyItem <> nil then begin
            selected := RetainValue(propertyItem^.Value);
            exit;
        end;
    end;
    if value^.Kind = avHashtable then begin
        if SameName(name, 'Count') then begin
            selected := NewInteger(session.Arena^, value^.PropertyCount);
            exit(selected <> nil);
        end;
        if SameName(name, 'Keys') or SameName(name, 'Values') then begin
            values := NewArray(session.Arena^);
            if values = nil then exit(false);
            propertyItem := value^.Properties;
            while propertyItem <> nil do begin
                if SameName(name, 'Keys') then member := NewText(session.Arena^, propertyItem^.Name)
                else member := RetainValue(propertyItem^.Value);
                if ((member = nil) and SameName(name, 'Keys')) or not AppendValue(session.Arena^, values, member) then begin
                    ReleaseValue(session.Arena^, member);
                    ReleaseValue(session.Arena^, values);
                    exit(false);
                end;
                ReleaseValue(session.Arena^, member);
                propertyItem := propertyItem^.Next;
            end;
            selected := values;
        end;
        exit(true);
    end;
    if value^.Kind = avBytes then begin
        if SameName(name, 'Count') or SameName(name, 'Length') then begin
            selected := NewInteger(session.Arena^, value^.ByteCount);
            SelectProperty := selected <> nil;
        end;
        exit;
    end;
    if value^.Kind = avArray then begin
        if SameName(name, 'Count') or SameName(name, 'Length') then begin
            selected := NewInteger(session.Arena^, value^.Count);
            exit(selected <> nil);
        end;
        values := NewArray(session.Arena^);
        if values = nil then exit(false);
        item := value^.First;
        while item <> nil do begin
            if not SelectProperty(session, item^.Value, name, member) then begin
                ReleaseValue(session.Arena^, values);
                exit(false);
            end;
            if member <> nil then begin
                if member^.Kind = avArray then begin
                    success := true;
                    child := member^.First;
                    while success and (child <> nil) do begin
                        success := AppendValue(session.Arena^, values, child^.Value);
                        child := child^.Next;
                    end;
                end else success := AppendValue(session.Arena^, values, member);
                if not success then begin
                    ReleaseValue(session.Arena^, member);
                    ReleaseValue(session.Arena^, values);
                    exit(false);
                end;
                ReleaseValue(session.Arena^, member);
            end;
            item := item^.Next;
        end;
        if values^.Count = 0 then ReleaseValue(session.Arena^, values) else selected := values;
    end else if (value^.Kind = avText) and SameName(name, 'Length') then begin
        selected := NewInteger(session.Arena^, TextLength(value^.Text));
        SelectProperty := selected <> nil;
    end else if SameName(name, 'Count') then begin
        selected := NewInteger(session.Arena^, 1);
        SelectProperty := selected <> nil;
    end;
end;

function ReferenceBaseLength(expression : PChar) : uint32;
begin
    ReferenceBaseLength := 0;
    while not (expression[ReferenceBaseLength] in [#0, '[', '.']) do inc(ReferenceBaseLength);
end;

function ReadReferenceKey(var session : TAshSession; var lexer : TAshLexer; var indexed : Boolean; var key : PAshValue) : Boolean;
var
    token  : TAshToken;
    offset : uint32;
    length : uint32;
    text   : PChar;

begin
    ReadReferenceKey := false;
    key := nil;
    indexed := lexer.Source[lexer.Offset] = '[';
    if indexed then begin
        token := NextToken(lexer);
        if not ReadBlock(lexer, token, offset, length) then exit;
        text := CopySpan(session.Arena^, @lexer.Source[offset], length);
        if text = nil then exit;
        ReadReferenceKey := EvaluateExpression(session, text, key);
        ArenaFree(session.Arena^, text);
        exit;
    end;
    if lexer.Source[lexer.Offset] <> '.' then exit;
    inc(lexer.Offset);
    offset := lexer.Offset;
    if (offset < lexer.Length) and (lexer.Source[offset] in ['''', '"']) then begin
        token := NextToken(lexer);
        if not (token.Kind in [atSingleQuoted, atDoubleQuoted]) then exit;
        text := DecodeToken(session.Arena^, lexer.Source, token);
    end else begin
        while (lexer.Offset < lexer.Length) and (lexer.Source[lexer.Offset] in ['a'..'z', 'A'..'Z', '0'..'9', '_']) do inc(lexer.Offset);
        if lexer.Offset = offset then exit;
        text := CopySpan(session.Arena^, @lexer.Source[offset], lexer.Offset - offset);
    end;
    if text = nil then exit;
    key := NewText(session.Arena^, text);
    ArenaFree(session.Arena^, text);
    ReadReferenceKey := key <> nil;
end;

function SelectReferenceKey(var session : TAshSession; value, key : PAshValue; indexed : Boolean; var selected : PAshValue) : Boolean;
var
    propertyItem : PAshProperty;
    digits       : array[0..20] of char;

begin
    selected := nil;
    if key = nil then exit(false);
    if indexed then begin
        if (value <> nil) and (value^.Kind = avHashtable) then begin
            if not (key^.Kind in [avText, avInteger]) then exit(false);
            propertyItem := FindProperty(value, ValueText(key, @digits[0]));
            if propertyItem <> nil then selected := RetainValue(propertyItem^.Value);
            exit(true);
        end;
        if key^.Kind <> avInteger then exit(false);
        exit(SelectIndex(session, value, key^.Number, selected));
    end;
    if key^.Kind <> avText then exit(false);
    SelectReferenceKey := SelectProperty(session, value, key^.Text, selected);
end;

type
    TAshMethodArguments = array[0..15] of PAshValue;

function FindRuntimeType(var session : TAshSession; name : PChar) : PAshTypeDefinition; forward;
function EnumNumber(definition : PAshTypeDefinition; value : PAshValue; var number : sint64) : Boolean; forward;
function ConvertTypeValue(var session : TAshSession; name : PChar; isArray : Boolean; var value : PAshValue) : Boolean; forward;
function InvokeClassMember(var session : TAshSession; definition : PAshTypeDefinition; receiver : PAshValue; name : PChar; var arguments : TAshMethodArguments; count : uint32; isStatic : Boolean; var value : PAshValue) : Boolean; forward;
function ReadStaticMember(var session : TAshSession; definition : PAshTypeDefinition; name : PChar; var value : PAshValue) : Boolean; forward;
function StoreStaticMember(var session : TAshSession; target : PChar; value : PAshValue) : Boolean; forward;
function StoreClassField(var session : TAshSession; receiver : PAshValue; name : PChar; value : PAshValue) : Boolean; forward;

function ReadMethodArguments(var session : TAshSession; var lexer : TAshLexer; var arguments : TAshMethodArguments; var count : uint32) : Boolean;
var
    opening : TAshToken;
    token   : TAshToken;
    spans   : TAshLexer;
    offset  : uint32;
    length  : uint32;
    start   : uint32;
    ignored : uint32;
    nested  : uint32;
    source  : PChar;
    success : Boolean;

begin
    count := 0;
    ReadMethodArguments := false;
    opening := NextToken(lexer);
    if (opening.Kind <> atOpenParen) or not ReadBlock(lexer, opening, offset, length) then exit;
    InitLexer(spans, @lexer.Source[offset], length);
    token := NextToken(spans);
    while token.Kind = atNewLine do token := NextToken(spans);
    if token.Kind = atEnd then exit(true);
    repeat
        if count > High(arguments) then exit;
        start := token.Offset;
        while not (token.Kind in [atComma, atEnd, atInvalid]) do begin
            if token.Kind in [atOpenParen, atOpenBracket, atOpenBrace] then
                if not ReadBlock(spans, token, ignored, nested) then exit;
            token := NextToken(spans);
        end;
        if (token.Kind = atInvalid) or (token.Offset = start) then exit;
        source := CopySpan(session.Arena^, @spans.Source[start], token.Offset - start);
        if source = nil then exit;
        success := EvaluateExpression(session, source, arguments[count]);
        ArenaFree(session.Arena^, source);
        inc(count);
        if not success then exit;
        if token.Kind = atEnd then exit(true);
        repeat
            token := NextToken(spans);
        until token.Kind <> atNewLine;
        if token.Kind = atEnd then exit;
    until false;
end;

function CmdletErrorMethod(var session : TAshSession; recordValue : PAshValue; terminating : Boolean) : Boolean;
var
    member          : PAshProperty;
    exceptionMember : PAshProperty;
    message         : PChar;
    errorId         : PChar;
    category        : PChar;
    target          : PAshValue;
    action          : TAshDiagnosticAction;
    complete        : Boolean;

begin
    member := FindProperty(recordValue, 'Message');
    exceptionMember := FindProperty(recordValue, 'Exception');
    if (member = nil) and (exceptionMember <> nil) then member := FindProperty(exceptionMember^.Value, 'Message');
    if (member = nil) or (member^.Value = nil) or (member^.Value^.Kind <> avText) then begin
        WriteError(session, 'Ash: the cmdlet error method requires an error record with a Message.');
        exit(false);
    end;
    message := member^.Value^.Text;
    complete := exceptionMember <> nil;
    errorId := 'Ash.CmdletError';
    category := 'NotSpecified';
    target := nil;
    member := FindProperty(recordValue, 'FullyQualifiedErrorId');
    if (member <> nil) and (member^.Value <> nil) and (member^.Value^.Kind = avText) then errorId := member^.Value^.Text
    else complete := false;
    member := FindProperty(recordValue, 'CategoryInfo');
    if member <> nil then member := FindProperty(member^.Value, 'Category');
    if member = nil then member := FindProperty(recordValue, 'Category');
    if (member <> nil) and (member^.Value <> nil) and (member^.Value^.Kind = avText) then category := member^.Value^.Text
    else complete := false;
    member := FindProperty(recordValue, 'TargetObject');
    if member <> nil then target := member^.Value;
    complete := complete and (FindProperty(recordValue, 'InvocationInfo') <> nil);
    if not complete then exit(ReportError(session, message, errorId, category, target, terminating));
    action := adaStop;
    if not terminating then action := DiagnosticAction(session, adError);
    CmdletErrorMethod := ReportErrorValue(session, message, recordValue, action);
end;

function InvokeMemberMethod(var session : TAshSession; var lexer : TAshLexer; receiver, key : PAshValue; var value : PAshValue) : Boolean;
var
    frame      : PAshDiagnosticFrame;
    arguments  : TAshMethodArguments;
    count      : uint32;
    index      : uint32;
    success    : Boolean;
    approved   : Boolean;
    first      : PChar;
    second     : PChar;
    third      : PChar;
    firstText  : array[0..20] of char;
    secondText : array[0..20] of char;
    thirdText  : array[0..20] of char;
    beforeError : uint32;
    methodError : PChar;

begin
    InvokeMemberMethod := false;
    value := nil;
    frame := session.Diagnostics;
    while frame <> nil do begin
        if (receiver <> nil) and (frame^.CmdletObject = receiver) then break;
        frame := frame^.Parent;
    end;
    if (receiver = nil) or (key = nil) or (key^.Kind <> avText) then begin
        WriteError(session, 'Ash: method invocation requires a valid receiver.');
        exit;
    end;
    for index := 0 to High(arguments) do arguments[index] := nil;
    success := ReadMethodArguments(session, lexer, arguments, count);
    if success and (frame = nil) then begin
        beforeError := session.ErrorSerial;
        methodError := nil;
        if (receiver^.TypeTag <> nil) and not receiver^.TypeTag^.IsEnum and not SameName(key^.Text, 'GetType') then
            success := InvokeClassMember(session, PAshTypeDefinition(receiver^.TypeTag^.Definition), receiver, key^.Text, arguments, count, false, value)
        else if (receiver^.Kind = avStream) and not SameName(key^.Text, 'GetType') and not SameName(key^.Text, 'ToString') then
            success := StreamMethod(session.Arena^, receiver, key^.Text, arguments, count, value)
        else success := InvokeValueMethod(session.Arena^, receiver, key^.Text, arguments, count, value, methodError);
        if not success and (beforeError = session.ErrorSerial) then begin
            if methodError = nil then methodError := 'Ash: unsupported method, invalid arguments or insufficient memory.';
            WriteError(session, methodError);
        end;
    end else if success then begin
        if SameName(key^.Text, 'ShouldProcess') and (count >= 1) and (count <= 3) then begin
            if not frame^.SupportsShouldProcess then begin
                WriteError(session, 'Ash: ShouldProcess requires SupportsShouldProcess in CmdletBinding.');
                success := false;
            end else begin
                first := ValueText(arguments[0], @firstText[0]);
                second := nil;
                if count >= 2 then second := ValueText(arguments[1], @secondText[0]);
                if count = 3 then begin
                    third := ValueText(arguments[2], @thirdText[0]);
                    approved := ShouldProcessDecision(session, frame, nil, nil, first, second, third);
                end else approved := ShouldProcessDecision(session, frame, first, second, nil, nil, nil);
                value := NewBoolean(session.Arena^, approved);
                success := value <> nil;
            end;
        end else if SameName(key^.Text, 'ShouldContinue') and (count = 2) then begin
            ConfirmationText(session, ValueText(arguments[1], @secondText[0]));
            ConfirmationText(session, #10);
            ConfirmationText(session, ValueText(arguments[0], @firstText[0]));
            ConfirmationText(session, #10);
            approved := ConfirmOperation(session, frame, false);
            value := NewBoolean(session.Arena^, approved);
            success := value <> nil;
        end else if (SameName(key^.Text, 'WriteError') or SameName(key^.Text, 'ThrowTerminatingError')) and (count = 1) then
            success := CmdletErrorMethod(session, arguments[0], SameName(key^.Text, 'ThrowTerminatingError'))
        else begin
            WriteError(session, 'Ash: unsupported PSCmdlet method or argument count.');
            success := false;
        end;
    end;
    for index := 0 to High(arguments) do ReleaseValue(session.Arena^, arguments[index]);
    InvokeMemberMethod := success;
end;

function AccessReference(var session : TAshSession; expression : PChar; assigning : Boolean; replacement : PAshValue; var value : PAshValue) : Boolean;
var
    lexer       : TAshLexer;
    offset      : uint32;
    saved       : char;
    selected    : PAshValue;
    key         : PAshValue;
    indexed     : Boolean;
    success     : Boolean;
    beforeError : uint32;
    byteIndex   : sint64;
    byteNumber  : uint8;

begin
    AccessReference := false;
    value := nil;
    InitLexer(lexer, expression, TextLength(expression));
    offset := ReferenceBaseLength(expression);
    saved := expression[offset];
    expression[offset] := #0;
    success := EvaluateVariable(session, expression, value);
    expression[offset] := saved;
    if not success then exit;
    lexer.Offset := offset;
    while lexer.Offset < lexer.Length do begin
        beforeError := session.ErrorSerial;
        success := ReadReferenceKey(session, lexer, indexed, key);
        if success and assigning and (lexer.Offset = lexer.Length) then begin
            if indexed and (value <> nil) and (value^.Kind = avBytes) and (key <> nil) and (key^.Kind = avInteger) then begin
                byteIndex := key^.Number;
                if byteIndex < 0 then byteIndex := byteIndex + value^.ByteCount;
                success := (byteIndex >= 0) and (byteIndex < value^.ByteCount) and ByteValue(replacement, byteNumber);
                if success then value^.Bytes[uint32(byteIndex)] := byteNumber;
            end else if not indexed and (value <> nil) and (value^.Kind = avReference) and (key <> nil) and (key^.Kind = avText) and SameName(key^.Text, 'Value') then
                success := SetReferenceValue(session.Arena^, value, replacement)
            else if not indexed and (value <> nil) and (value^.Kind = avStream) and (key <> nil) and (key^.Kind = avText) then
                success := SetStreamProperty(value, key^.Text, replacement)
            else if not indexed and (value <> nil) and (value^.Kind = avObject) and (value^.TypeTag <> nil) and (key <> nil) and (key^.Kind = avText) then
                success := StoreClassField(session, value, key^.Text, replacement)
            else success := (value <> nil) and (key <> nil) and (key^.Kind = avText) and
                ((not indexed) or (value^.Kind = avHashtable)) and SetProperty(session.Arena^, value, key^.Text, replacement);
            ReleaseValue(session.Arena^, key);
            ReleaseValue(session.Arena^, value);
            value := nil;
            if not success and (beforeError = session.ErrorSerial) then WriteError(session, 'Ash: cannot assign this member (missing property, invalid key or cyclic reference).');
            exit(success);
        end;
        selected := nil;
        if success then begin
            if not indexed and (lexer.Offset < lexer.Length) and (lexer.Source[lexer.Offset] = '(') then begin
                if assigning then success := false
                else success := InvokeMemberMethod(session, lexer, value, key, selected);
            end else success := SelectReferenceKey(session, value, key, indexed, selected);
        end;
        ReleaseValue(session.Arena^, key);
        ReleaseValue(session.Arena^, value);
        value := selected;
        if not success then begin
            ReleaseValue(session.Arena^, value);
            value := nil;
            if beforeError = session.ErrorSerial then WriteError(session, 'Ash: could not evaluate the variable expression.');
            exit;
        end;
    end;
    AccessReference := not assigning;
end;

function EvaluateReference(var session : TAshSession; expression : PChar; var value : PAshValue) : Boolean;
begin
    EvaluateReference := AccessReference(session, expression, false, nil, value);
end;

function CanAssign(var session : TAshSession; name : PChar) : Boolean;
var
    identifier    : PChar;
    searchParents : Boolean;

begin
    if StartsWithName(name, '$env:', 5) then exit(name[5] <> #0);
    if VariableScope(session, name, identifier, searchParents) = nil then exit(false);
    CanAssign := not (SameName(identifier, 'LASTEXITCODE') or SameName(identifier, 'null') or SameName(identifier, 'true') or SameName(identifier, 'false') or SameName(identifier, '_') or SameName(identifier, 'PSItem') or SameName(identifier, 'Error') or SameName(identifier, '?'));
    if not CanAssign then WriteError(session, 'Ash: cannot assign to this automatic variable.');
end;

function StoreVariable(var session : TAshSession; name : PChar; value : PAshValue) : Boolean;
var
    variable      : PAshVariable;
    buffer        : array[0..20] of char;
    text          : PChar;
    scope         : PAshScope;
    identifier    : PChar;
    searchParents : Boolean;
    kind          : TAshDiagnosticKind;
    action        : TAshDiagnosticAction;
    impact        : TAshConfirmImpact;

begin
    StoreVariable := false;
    if (TextLength(name) >= 5) and StartsWithName(name, '$env:', 5) then begin
        text := nil;
        if value <> nil then text := ValueText(value, @buffer[0]);
        StoreVariable := SetEnvironmentValue(session.Host, session.Arena^, @name[5], text);
        if not StoreVariable then WriteError(session, 'Ash: could not update the process environment.');
        if StoreVariable and SameName(@name[5], 'PATH') then session.ExecutableCacheValid := false;
        if StoreVariable and SameName(@name[5], 'ASModulePath') then session.ModuleCacheValid := false;
        exit;
    end;
    scope := VariableScope(session, name, identifier, searchParents);
    if scope = nil then exit;
    if SameName(identifier, 'ConfirmPreference') and not ParseConfirmImpact(ValueText(value, @buffer[0]), impact) then begin
        WriteError(session, 'Ash: ConfirmPreference requires None, Low, Medium or High.');
        exit;
    end;
    if SameName(identifier, 'WhatIfPreference') and ((value = nil) or not (value^.Kind in [avBoolean, avInteger])) then begin
        WriteError(session, 'Ash: WhatIfPreference requires a Boolean value.');
        exit;
    end;
    for kind := Low(TAshDiagnosticKind) to High(TAshDiagnosticKind) do
        if SameName(identifier, PREFERENCE_NAMES[kind]) then begin
            if not ParseDiagnosticAction(ValueText(value, @buffer[0]), action) then begin
                WriteError(session, 'Ash: unsupported diagnostic preference. Use Continue, SilentlyContinue, Ignore or Stop.');
                exit;
            end;
            break;
        end;
    variable := FindVariable(scope, identifier, false);
    if variable = nil then begin
        variable := PAshVariable(ArenaAlloc(session.Arena^, SizeOf(TAshVariable)));
        if variable <> nil then begin
            variable^.Name := CopySpan(session.Arena^, identifier, TextLength(identifier));
            if variable^.Name = nil then begin
                ArenaFree(session.Arena^, variable);
                variable := nil;
            end;
        end;
        if variable = nil then begin
            WriteError(session, 'Ash: insufficient arena memory.');
            exit;
        end;
        variable^.Storage := NewReference(session.Arena^, nil);
        variable^.ImportOwner := nil;
        if variable^.Storage = nil then begin
            ArenaFree(session.Arena^, variable^.Name);
            ArenaFree(session.Arena^, variable);
            WriteError(session, 'Ash: insufficient arena memory.');
            exit;
        end;
        variable^.Next := scope^.Variables;
        scope^.Variables := variable;
    end;
    StoreVariable := SetReferenceValue(session.Arena^, variable^.Storage, value);
    if not StoreVariable then WriteError(session, 'Ash: assignment would create a cyclic reference.');
end;

function StoreTarget(var session : TAshSession; target : PChar; value : PAshValue) : Boolean;
var
    ignored : PAshValue;

begin
    if target^ = '[' then exit(StoreStaticMember(session, target, value));
    if target[ReferenceBaseLength(target)] = #0 then exit(StoreVariable(session, target, value));
    StoreTarget := AccessReference(session, target, true, value, ignored);
    ReleaseValue(session.Arena^, ignored);
end;

function StoreNamedValue(var session : TAshSession; name : PChar; value : PAshValue) : Boolean;
var
    fullName : PChar;
    length   : uint32;
    index    : uint32;

begin
    if (name = nil) or (name^ = #0) then exit(false);
    if name^ = '$' then exit(CanAssign(session, name) and StoreVariable(session, name, value));
    length := TextLength(name);
    fullName := PChar(ArenaAlloc(session.Arena^, length + 2));
    if fullName = nil then exit(false);
    fullName[0] := '$';
    for index := 0 to length do fullName[index + 1] := name[index];
    StoreNamedValue := CanAssign(session, fullName) and StoreVariable(session, fullName, value);
    ArenaFree(session.Arena^, fullName);
end;

function AppendInterpolation(var session : TAshSession; var data : PChar; var used, capacity : uint32; source : PChar; length : uint32) : Boolean;
var
    expanded : PChar;
    index    : uint32;
    needed   : uint32;

begin
    AppendInterpolation := false;
    if length >= High(uint32) - used then exit;
    needed := used + length + 1;
    if capacity < needed then begin
        if capacity <= High(uint32) div 2 then capacity := capacity * 2;
        if capacity < needed then capacity := needed;
        expanded := PChar(ArenaAlloc(session.Arena^, capacity));
        if expanded = nil then exit;
        index := 0;
        while index < used do begin
            expanded[index] := data[index];
            inc(index);
        end;
        ArenaFree(session.Arena^, data);
        data := expanded;
    end;
    index := 0;
    while index < length do begin
        data[used + index] := source[index];
        inc(index);
    end;
    inc(used, length);
    data[used] := #0;
    AppendInterpolation := true;
end;

function CaptureSubexpression(var session : TAshSession; source : PChar; length : uint32; asArray : Boolean; var value : PAshValue) : Boolean;
var
    results         : PAshValue;
    previousResults : PAshValue;
    previousInput   : PAshValue;
    previousCapture : Boolean;

begin
    CaptureSubexpression := false;
    value := nil;
    results := NewArray(session.Arena^);
    if results = nil then exit;
    previousResults := session.Results;
    previousInput := session.PipelineInput;
    previousCapture := session.Capturing;
    session.Results := results;
    session.PipelineInput := nil;
    session.Capturing := true;
    CaptureSubexpression := ExecuteSource(session, source, length);
    session.Results := previousResults;
    session.PipelineInput := previousInput;
    session.Capturing := previousCapture;
    if CaptureSubexpression then begin
        if asArray or (results^.Count > 1) then begin
            value := results;
            exit;
        end;
        if results^.Count = 1 then value := RetainValue(results^.First^.Value);
    end;
    ReleaseValue(session.Arena^, results);
end;

function EvaluateScriptBlock(var session : TAshSession; block, inputValue : PAshValue; var value : PAshValue) : Boolean;
var
    previousObject : PAshValue;
    previousFlow   : TAshFlow;
    previousLoop   : uint32;

begin
    value := nil;
    if (block = nil) or (block^.Kind <> avScriptBlock) then exit(false);
    if not PushScopeFrom(session, session.Scope, false, nil) then exit(false);
    previousObject := session.CurrentObject;
    previousFlow := session.Flow;
    previousLoop := session.LoopDepth;
    session.CurrentObject := inputValue;
    session.Flow := afNone;
    session.LoopDepth := 0;
    EvaluateScriptBlock := CaptureSubexpression(session, block^.Text, TextLength(block^.Text), false, value);
    session.CurrentObject := previousObject;
    session.Flow := previousFlow;
    session.LoopDepth := previousLoop;
    PopScope(session);
end;

function Interpolate(var session : TAshSession; source : PChar; var value : PAshValue) : Boolean;
var
    data       : PChar;
    expression : PChar;
    text       : PChar;
    member     : PAshValue;
    item       : PAshValueItem;
    digits     : array[0..20] of char;
    lexer      : TAshLexer;
    token      : TAshToken;
    offset     : uint32;
    length     : uint32;
    start      : uint32;
    size       : uint32;
    used       : uint32;
    capacity   : uint32;
    ch         : char;
    success    : Boolean;
    handled    : Boolean;

begin
    value := nil;
    data := nil;
    used := 0;
    capacity := 0;
    offset := 0;
    length := TextLength(source);
    success := AppendInterpolation(session, data, used, capacity, '', 0);
    while (offset < length) and success do begin
        ch := source[offset];
        if (ch = '$') and (offset + 1 < length) then begin
            InitLexer(lexer, @source[offset], length - offset);
            token := NextToken(lexer);
            expression := nil;
            member := nil;
            handled := false;
            if token.Kind = atVariable then begin
                handled := true;
                expression := DecodeToken(session.Arena^, lexer.Source, token);
                success := (expression <> nil) and EvaluateReference(session, expression, member);
            end else if source[offset + 1] = '(' then begin
                handled := true;
                token := NextToken(lexer);
                success := ReadBlock(lexer, token, start, size);
                if success then success := CaptureSubexpression(session, @lexer.Source[start], size, false, member);
            end;
            if handled then begin
                if success then begin
                    if (member <> nil) and (member^.Kind = avArray) then begin
                        item := member^.First;
                        while success and (item <> nil) do begin
                            text := ValueText(item^.Value, @digits[0]);
                            success := AppendInterpolation(session, data, used, capacity, text, TextLength(text));
                            item := item^.Next;
                            if success and (item <> nil) then success := AppendInterpolation(session, data, used, capacity, ' ', 1);
                        end;
                    end else begin
                        text := ValueText(member, @digits[0]);
                        success := AppendInterpolation(session, data, used, capacity, text, TextLength(text));
                    end;
                end;
                ReleaseValue(session.Arena^, member);
                ArenaFree(session.Arena^, expression);
                inc(offset, lexer.Offset);
                continue;
            end;
        end;
        inc(offset);
        if (ch = '`') and (offset < length) then begin
            ch := source[offset];
            inc(offset);
            case ch of
                'n': ch := #10;
                'r': ch := #13;
                't': ch := #9;
            end;
        end else if (ch = '"') and (offset < length) and (source[offset] = '"') then inc(offset);
        success := AppendInterpolation(session, data, used, capacity, @ch, 1);
    end;
    if success then value := NewText(session.Arena^, data);
    ArenaFree(session.Arena^, data);
    Interpolate := value <> nil;
end;

function ArgumentValue(var session : TAshSession; argument : PAshArgument; var value : PAshValue) : Boolean;
var
    number   : sint64;
    wide     : uint64;
    fraction : TAshDecimal;

begin
    ArgumentValue := false;
    value := nil;
    if argument^.IsScriptBlock then begin
        value := NewScriptBlock(session.Arena^, argument^.Value);
        exit(value <> nil);
    end;
    if argument^.IsExpression then exit(EvaluateExpression(session, argument^.Value, value));
    if argument^.IsVariable then begin
        exit(EvaluateReference(session, argument^.Value, value));
    end else if argument^.Expandable <> nil then begin
        exit(Interpolate(session, argument^.Expandable, value));
    end else begin
        if argument^.IsInteger then begin
            if ParseInteger(argument^.Value, number) then value := NewInteger(session.Arena^, number)
            else if ParseUnsigned(argument^.Value, wide) then value := NewUnsignedInteger(session.Arena^, wide)
            else begin
                WriteError(session, 'Ash: integer literal is out of range.');
                exit;
            end;
        end else if argument^.IsDecimal then begin
            if not ParseDecimal(argument^.Value, fraction) then begin
                WriteError(session, 'Ash: fractional literal is out of range.');
                exit;
            end;
            value := NewDecimal(session.Arena^, fraction);
        end else value := NewText(session.Arena^, argument^.Value);
        if value = nil then begin
            WriteError(session, 'Ash: insufficient arena memory.');
            exit;
        end;
    end;
    ArgumentValue := true;
end;

function TokenMatches(var lexer : TAshLexer; token : TAshToken; expectedText : PChar) : Boolean;
begin
    TokenMatches := (token.Kind = atWord) and (token.Length = TextLength(expectedText)) and StartsWithName(@lexer.Source[token.Offset], expectedText, token.Length);
end;

function ComparisonMatches(var lexer : TAshLexer; token : TAshToken; expectedText : PChar) : Boolean;
var
    length : uint32;

begin
    if TokenMatches(lexer, token, expectedText) then exit(true);
    length := TextLength(expectedText);
    ComparisonMatches := (token.Kind = atWord) and (token.Length = length + 1) and
        (lexer.Source[token.Offset] = '-') and (lexer.Source[token.Offset + 1] in ['c', 'C', 'i', 'I']) and
        StartsWithName(@lexer.Source[token.Offset + 2], @expectedText[1], length - 1);
end;

function SensitiveOperator(var lexer : TAshLexer; token : TAshToken) : Boolean;
begin
    SensitiveOperator := (token.Length > 2) and (lexer.Source[token.Offset] = '-') and
        (lexer.Source[token.Offset + 1] in ['c', 'C']) and not TokenMatches(lexer, token, '-contains');
end;

function OperatorPrecedence(var lexer : TAshLexer; token : TAshToken) : uint32;
begin
    if TokenMatches(lexer, token, '-or') or TokenMatches(lexer, token, '-xor') then exit(1);
    if TokenMatches(lexer, token, '-and') then exit(2);
    if TokenMatches(lexer, token, '-band') or TokenMatches(lexer, token, '-bor') or TokenMatches(lexer, token, '-bxor') then exit(3);
    if ComparisonMatches(lexer, token, '-eq') or ComparisonMatches(lexer, token, '-ne') or
       ComparisonMatches(lexer, token, '-lt') or ComparisonMatches(lexer, token, '-le') or
       ComparisonMatches(lexer, token, '-gt') or ComparisonMatches(lexer, token, '-ge') or
       ComparisonMatches(lexer, token, '-like') or ComparisonMatches(lexer, token, '-notlike') or
       ComparisonMatches(lexer, token, '-match') or ComparisonMatches(lexer, token, '-notmatch') or
       ComparisonMatches(lexer, token, '-replace') or ComparisonMatches(lexer, token, '-split') or
       ComparisonMatches(lexer, token, '-contains') or ComparisonMatches(lexer, token, '-notcontains') or
       ComparisonMatches(lexer, token, '-in') or ComparisonMatches(lexer, token, '-notin') or TokenMatches(lexer, token, '-join') then exit(4);
    if token.Kind = atComma then exit(5);
    if TokenMatches(lexer, token, '-shl') or TokenMatches(lexer, token, '-shr') then exit(6);
    if TokenMatches(lexer, token, '+') or TokenMatches(lexer, token, '-') then exit(7);
    if TokenMatches(lexer, token, '*') or TokenMatches(lexer, token, '/') or TokenMatches(lexer, token, '%') then exit(8);
    if TokenMatches(lexer, token, '..') then exit(9);
    OperatorPrecedence := 0;
end;

function CreateRange(var session : TAshSession; first, last : sint64; var value : PAshValue) : Boolean;
var
    item    : PAshValue;
    success : Boolean;

begin
    value := NewArray(session.Arena^);
    if value = nil then exit(false);
    repeat
        item := NewInteger(session.Arena^, first);
        success := (item <> nil) and AppendValue(session.Arena^, value, item);
        ReleaseValue(session.Arena^, item);
        if not success or (first = last) then break;
        if first < last then inc(first) else dec(first);
    until false;
    if not success then begin
        ReleaseValue(session.Arena^, value);
        value := nil;
    end;
    CreateRange := success;
end;

function AddCollectionValues(var session : TAshSession; left, right : PAshValue; var value : PAshValue) : Boolean;
var
    success : Boolean;

begin
    value := NewArray(session.Arena^);
    if value = nil then exit(false);
    success := AppendSequence(session.Arena^, value, left) and AppendSequence(session.Arena^, value, right);
    if not success then begin
        ReleaseValue(session.Arena^, value);
        value := nil;
    end;
    AddCollectionValues := success;
end;

function AddTextValues(var session : TAshSession; left, right : PAshValue; var value : PAshValue) : Boolean;
var
    data     : PChar;
    text     : PChar;
    used     : uint32;
    capacity : uint32;
    digits   : array[0..20] of char;
    success  : Boolean;

begin
    value := nil;
    data := nil;
    used := 0;
    capacity := 0;
    success := AppendInterpolation(session, data, used, capacity, left^.Text, TextLength(left^.Text));
    if success then begin
        text := ValueText(right, @digits[0]);
        success := AppendInterpolation(session, data, used, capacity, text, TextLength(text));
    end;
    if success then value := NewText(session.Arena^, data);
    ArenaFree(session.Arena^, data);
    AddTextValues := value <> nil;
end;

function JoinValues(var session : TAshSession; left : PAshValue; separator : PChar; var value : PAshValue) : Boolean;
var
    data     : PChar;
    text     : PChar;
    used     : uint32;
    capacity : uint32;
    item     : PAshValueItem;
    index    : uint32;
    member   : PAshValue;
    digits   : array[0..20] of char;
    success  : Boolean;

begin
    value := nil;
    if (left = nil) or not (left^.Kind in [avArray, avBytes]) then begin
        value := NewText(session.Arena^, ValueText(left, @digits[0]));
        exit(value <> nil);
    end;
    data := nil;
    used := 0;
    capacity := 0;
    success := AppendInterpolation(session, data, used, capacity, '', 0);
    if left^.Kind = avBytes then begin
        index := 0;
        while success and (index < left^.ByteCount) do begin
            if index <> 0 then success := AppendInterpolation(session, data, used, capacity, separator, TextLength(separator));
            member := NewTypedInteger(session.Arena^, left^.Bytes[index], aikByte);
            if member = nil then success := false
            else if success then begin
                text := ValueText(member, @digits[0]);
                success := AppendInterpolation(session, data, used, capacity, text, TextLength(text));
            end;
            ReleaseValue(session.Arena^, member);
            inc(index);
        end;
    end else begin
        item := left^.First;
        while (item <> nil) and success do begin
            if item <> left^.First then success := AppendInterpolation(session, data, used, capacity, separator, TextLength(separator));
            text := ValueText(item^.Value, @digits[0]);
            if success then success := AppendInterpolation(session, data, used, capacity, text, TextLength(text));
            item := item^.Next;
        end;
    end;
    if success then value := NewText(session.Arena^, data);
    ArenaFree(session.Arena^, data);
    JoinValues := value <> nil;
end;

function RepeatValue(var session : TAshSession; left : PAshValue; count : sint64; var value : PAshValue) : Boolean;
var
    size    : uint64;
    length  : uint32;
    offset  : uint32;
    index   : uint32;
    data    : PChar;
    success : Boolean;

begin
    value := nil;
    if (count < 0) or (uint64(count) > High(uint32)) then exit(false);
    if left^.Kind = avText then begin
        length := TextLength(left^.Text);
        size := uint64(length) * uint64(count);
        if size >= High(uint32) then exit(false);
        data := PChar(ArenaAlloc(session.Arena^, uint32(size) + 1));
        if data = nil then exit(false);
        offset := 0;
        while offset < uint32(size) do begin
            index := 0;
            while index < length do begin
                data[offset] := left^.Text[index];
                inc(index);
                inc(offset);
            end;
        end;
        data[offset] := #0;
        value := NewText(session.Arena^, data);
        ArenaFree(session.Arena^, data);
    end else begin
        value := NewArray(session.Arena^);
        if value = nil then exit(false);
        success := true;
        while (SequenceLength(left) <> 0) and (count > 0) and success do begin
            success := AppendSequence(session.Arena^, value, left);
            dec(count);
        end;
        if not success then begin
            ReleaseValue(session.Arena^, value);
            value := nil;
        end;
    end;
    RepeatValue := value <> nil;
end;

function CompareTextSensitive(first, second : PChar) : sint32;
begin
    while first^ = second^ do begin
        if first^ = #0 then exit(0);
        inc(first);
        inc(second);
    end;
    CompareTextSensitive := Ord(first^) - Ord(second^);
end;

function EqualForOperator(left, right : PAshValue; sensitive : Boolean) : Boolean;
begin
    if sensitive and (left <> nil) and (right <> nil) and (left^.Kind = avText) and (right^.Kind = avText) then
        exit(CompareTextSensitive(left^.Text, right^.Text) = 0);
    EqualForOperator := ValuesEqual(left, right);
end;

function CollectionContains(collection, needle : PAshValue; sensitive : Boolean) : Boolean;
var
    item   : PAshValueItem;
    index  : uint32;
    number : uint8;

begin
    if (collection <> nil) and (collection^.Kind = avBytes) then begin
        if not ByteValue(needle, number) then exit(false);
        index := 0;
        while index < collection^.ByteCount do begin
            if collection^.Bytes[index] = number then exit(true);
            inc(index);
        end;
        exit(false);
    end;
    if (collection = nil) or (collection^.Kind <> avArray) then exit(EqualForOperator(collection, needle, sensitive));
    item := collection^.First;
    while item <> nil do begin
        if EqualForOperator(item^.Value, needle, sensitive) then exit(true);
        item := item^.Next;
    end;
    CollectionContains := false;
end;

function ScalarComparison(var lexer : TAshLexer; token : TAshToken; left, right : PAshValue) : Boolean;
var
    order     : sint32;
    sensitive : Boolean;
    truth     : Boolean;
    first     : array[0..20] of char;
    second    : array[0..20] of char;

begin
    sensitive := SensitiveOperator(lexer, token);
    if ComparisonMatches(lexer, token, '-eq') then exit(EqualForOperator(left, right, sensitive));
    if ComparisonMatches(lexer, token, '-ne') then exit(not EqualForOperator(left, right, sensitive));
    if ComparisonMatches(lexer, token, '-like') or ComparisonMatches(lexer, token, '-notlike') then begin
        truth := MatchWildcardMode(ValueText(left, @first[0]), ValueText(right, @second[0]), sensitive);
        if ComparisonMatches(lexer, token, '-notlike') then truth := not truth;
        exit(truth);
    end;
    if sensitive and (left <> nil) and (right <> nil) and (left^.Kind = avText) and (right^.Kind = avText) then
        order := CompareTextSensitive(left^.Text, right^.Text)
    else order := CompareValues(left, right);
    if ComparisonMatches(lexer, token, '-lt') then exit(order < 0);
    if ComparisonMatches(lexer, token, '-le') then exit(order <= 0);
    if ComparisonMatches(lexer, token, '-gt') then exit(order > 0);
    ScalarComparison := order >= 0;
end;

function RegexOperatorWithState(var session : TAshSession; var lexer : TAshLexer; token : TAshToken; left, right : PAshValue; var value : PAshValue; var regex : TAshRegex; var matched : TAshRegexMatch) : Boolean;
var
    pattern     : PAshValue;
    extra       : PAshValue;
    source      : PAshValue;
    transformed : PAshValue;
    table       : PAshValue;
    item        : PAshValueItem;
    child       : PAshValueItem;
    status      : TAshRegexResult;
    patternText : PChar;
    replacement : PChar;
    text        : PChar;
    patternBuf  : array[0..20] of char;
    replaceBuf  : array[0..20] of char;
    sourceBuf   : array[0..20] of char;
    budget      : uint32;
    limit       : uint32;
    number      : sint64;
    isReplace   : Boolean;
    isSplit     : Boolean;
    negate      : Boolean;
    collection  : Boolean;
    truth       : Boolean;
    success     : Boolean;

begin
    value := nil;
    isReplace := ComparisonMatches(lexer, token, '-replace');
    isSplit := ComparisonMatches(lexer, token, '-split');
    negate := ComparisonMatches(lexer, token, '-notmatch');
    pattern := right;
    extra := nil;
    if (isReplace or isSplit) and (right <> nil) and (right^.Kind = avArray) then begin
        pattern := ArrayItem(right, 0);
        extra := ArrayItem(right, 1);
        if right^.Count > 2 then exit(false);
    end;
    patternText := ValueText(pattern, @patternBuf[0]);
    replacement := ValueText(extra, @replaceBuf[0]);
    limit := 0;
    if isSplit and (extra <> nil) then begin
        if not ParseInteger(replacement, number) or (number < 0) or (number > High(uint32)) then exit(false);
        limit := uint32(number);
    end;
    if not CompileRegex(session.Arena^, patternText, SensitiveOperator(lexer, token), regex) then begin
        WriteError(session, 'Ash: invalid or unsupported regular expression.');
        exit(false);
    end;
    collection := (left <> nil) and (left^.Kind = avArray);
    success := true;
    item := nil;
    if collection then begin
        value := NewArray(session.Arena^);
        success := value <> nil;
        item := left^.First;
    end;
    budget := ASH_REGEX_STEPS;
    while success do begin
        source := left;
        if collection then begin
            if item = nil then break;
            source := item^.Value;
        end;
        text := ValueText(source, @sourceBuf[0]);
        transformed := nil;
        if isReplace then success := RegexReplace(session.Arena^, regex, text, replacement, transformed, budget)
        else if isSplit then success := RegexSplit(session.Arena^, regex, text, limit, transformed, budget)
        else begin
            status := FindRegexMatch(session.Arena^, regex, text, 0, matched, budget);
            success := status <> arrLimit;
            truth := status = arrMatch;
            if success and truth and not collection then begin
                table := RegexCaptureTable(session.Arena^, regex, text, matched);
                success := (table <> nil) and StoreVariable(session, '$Matches', table);
                ReleaseValue(session.Arena^, table);
            end;
            if negate then truth := not truth;
            if success then begin
                if collection then begin
                    if truth then success := AppendValue(session.Arena^, value, source);
                end else begin
                    value := NewBoolean(session.Arena^, truth);
                    success := value <> nil;
                end;
            end;
        end;
        if success and (isReplace or isSplit) then begin
            if collection then begin
                if isSplit then begin
                    child := transformed^.First;
                    while (child <> nil) and success do begin
                        success := AppendValue(session.Arena^, value, child^.Value);
                        child := child^.Next;
                    end;
                end else success := AppendValue(session.Arena^, value, transformed);
            end else begin
                value := transformed;
                transformed := nil;
            end;
        end;
        ReleaseValue(session.Arena^, transformed);
        if not collection then break;
        item := item^.Next;
    end;
    FreeRegex(session.Arena^, regex);
    if not success then begin
        ReleaseValue(session.Arena^, value);
        value := nil;
        WriteError(session, 'Ash: regular expression exceeded its limits or could not allocate its result.');
    end;
    RegexOperatorWithState := success;
end;

function RegexOperator(var session : TAshSession; var lexer : TAshLexer; token : TAshToken; left, right : PAshValue; var value : PAshValue) : Boolean;
type
    PRegexOperatorState = ^TRegexOperatorState;
    TRegexOperatorState = record
        Regex   : TAshRegex;
        Matched : TAshRegexMatch;
    end;
var
    state : PRegexOperatorState;

begin
    value := nil;
    state := PRegexOperatorState(ArenaAlloc(session.Arena^, SizeOf(TRegexOperatorState)));
    if state = nil then begin
        WriteError(session, 'Ash: insufficient arena memory for regular expression.');
        exit(false);
    end;
    RegexOperator := RegexOperatorWithState(session, lexer, token, left, right, value, state^.Regex, state^.Matched);
    ArenaFree(session.Arena^, state);
end;

function IsWideUnsigned(value : PAshValue) : Boolean;
begin
    IsWideUnsigned := (value <> nil) and ((value^.Kind = avUnsigned) or
        ((value^.Kind = avInteger) and (value^.IntegerKind = aikUInt64)));
end;

function ApplyUnsignedOperator(var session : TAshSession; var lexer : TAshLexer; token : TAshToken; left, right : PAshValue; var value : PAshValue) : Boolean;
var
    a : uint64;
    b : uint64;

begin
    value := nil;
    if not IntegerBits(left, aikUInt64, a) or not IntegerBits(right, aikUInt64, b) then exit(false);
    if TokenMatches(lexer, token, '+') then begin
        if a > High(uint64) - b then exit(false);
        a := a + b;
    end else if TokenMatches(lexer, token, '-') then begin
        if a < b then exit(false);
        a := a - b;
    end else if TokenMatches(lexer, token, '*') then begin
        if (b <> 0) and (a > High(uint64) div b) then exit(false);
        a := a * b;
    end else if TokenMatches(lexer, token, '/') then begin
        if (b = 0) or (a mod b <> 0) then exit(false);
        a := a div b;
    end else if TokenMatches(lexer, token, '%') then begin
        if b = 0 then exit(false);
        a := a mod b;
    end else if TokenMatches(lexer, token, '-band') then a := a and b
    else if TokenMatches(lexer, token, '-bor') then a := a or b
    else if TokenMatches(lexer, token, '-bxor') then a := a xor b
    else if TokenMatches(lexer, token, '-shl') then begin
        if b > 63 then exit(false);
        a := a shl uint32(b);
    end else if TokenMatches(lexer, token, '-shr') then begin
        if b > 63 then exit(false);
        a := a shr uint32(b);
    end else exit(false);
    value := NewUnsignedInteger(session.Arena^, a);
    ApplyUnsignedOperator := value <> nil;
end;

function ApplyOperator(var session : TAshSession; var lexer : TAshLexer; token : TAshToken; left, right : PAshValue; var value : PAshValue) : Boolean;
var
    truth         : Boolean;
    a             : sint64;
    b             : sint64;
    second        : array[0..20] of char;
    decimalA      : TAshDecimal;
    decimalB      : TAshDecimal;
    decimalResult : TAshDecimal;
    item          : PAshValueItem;
    success       : Boolean;
    zero          : TAshValue;

begin
    value := nil;
    ApplyOperator := false;
    if ComparisonMatches(lexer, token, '-match') or ComparisonMatches(lexer, token, '-notmatch') or
        ComparisonMatches(lexer, token, '-replace') or ComparisonMatches(lexer, token, '-split') then
        exit(RegexOperator(session, lexer, token, left, right, value));
    if TokenMatches(lexer, token, '-join') then exit(JoinValues(session, left, ValueText(right, @second[0]), value));
    if ComparisonMatches(lexer, token, '-contains') or ComparisonMatches(lexer, token, '-notcontains') then begin
        truth := CollectionContains(left, right, SensitiveOperator(lexer, token));
        if ComparisonMatches(lexer, token, '-notcontains') then truth := not truth;
        value := NewBoolean(session.Arena^, truth);
        exit(value <> nil);
    end;
    if ComparisonMatches(lexer, token, '-in') or ComparisonMatches(lexer, token, '-notin') then begin
        truth := CollectionContains(right, left, SensitiveOperator(lexer, token));
        if ComparisonMatches(lexer, token, '-notin') then truth := not truth;
        value := NewBoolean(session.Arena^, truth);
        exit(value <> nil);
    end;
    if TokenMatches(lexer, token, '-and') or TokenMatches(lexer, token, '-or') or TokenMatches(lexer, token, '-xor') then begin
        if TokenMatches(lexer, token, '-and') then truth := ValueTruthy(left) and ValueTruthy(right)
        else if TokenMatches(lexer, token, '-or') then truth := ValueTruthy(left) or ValueTruthy(right)
        else truth := ValueTruthy(left) <> ValueTruthy(right);
        value := NewBoolean(session.Arena^, truth);
        exit(value <> nil);
    end;
    if (left = nil) and TokenMatches(lexer, token, '*') then exit(true);
    if (left = nil) or (right = nil) then begin
        zero.Kind := avInteger;
        zero.TypeTag := nil;
        zero.Number := 0;
        zero.IntegerKind := aikInt32;
        zero.EnumLabel := nil;
        if TokenMatches(lexer, token, '-') or TokenMatches(lexer, token, '/') or TokenMatches(lexer, token, '%') then begin
            if left = nil then left := @zero;
            if right = nil then right := @zero;
        end else if (right = nil) and (left <> nil) and (left^.Kind in [avInteger, avUnsigned, avDecimal]) and
            (TokenMatches(lexer, token, '+') or TokenMatches(lexer, token, '*')) then right := @zero;
    end;
    if (IsWideUnsigned(left) or IsWideUnsigned(right)) and
       ((OperatorPrecedence(lexer, token) in [3, 6]) or (OperatorPrecedence(lexer, token) >= 7)) and
       (left <> nil) and (right <> nil) and (left^.Kind in [avInteger, avUnsigned]) and
       (right^.Kind in [avInteger, avUnsigned]) then
        exit(ApplyUnsignedOperator(session, lexer, token, left, right, value));
    if OperatorPrecedence(lexer, token) = 3 then begin
        if (left = nil) or (right = nil) or (left^.Kind <> avInteger) or (right^.Kind <> avInteger) then exit;
        a := left^.Number;
        b := right^.Number;
        if TokenMatches(lexer, token, '-band') then a := a and b
        else if TokenMatches(lexer, token, '-bor') then a := a or b
        else a := a xor b;
        if (left^.TypeTag <> nil) and left^.TypeTag^.IsEnum and IntegerFits(a, aikInt32) then
            value := NewEnumValue(session.Arena^, PAshTypeDefinition(left^.TypeTag^.Definition), a)
        else if (right^.TypeTag <> nil) and right^.TypeTag^.IsEnum and IntegerFits(a, aikInt32) then
            value := NewEnumValue(session.Arena^, PAshTypeDefinition(right^.TypeTag^.Definition), a)
        else value := NewInteger(session.Arena^, a);
        exit(value <> nil);
    end;
    if OperatorPrecedence(lexer, token) = 6 then begin
        if (left = nil) or (right = nil) or (left^.Kind <> avInteger) or (right^.Kind <> avInteger) then exit;
        a := left^.Number;
        b := right^.Number;
        if (b < 0) or (b > 63) then exit;
        if TokenMatches(lexer, token, '-shl') then a := sint64(uint64(a) shl uint32(b))
        else if a >= 0 then a := sint64(uint64(a) shr uint32(b))
        else a := not sint64(uint64(not a) shr uint32(b));
        value := NewInteger(session.Arena^, a);
        exit(value <> nil);
    end;
    if TokenMatches(lexer, token, '+') then begin
        if left = nil then begin
            value := RetainValue(right);
            exit(true);
        end;
        if left^.Kind in [avArray, avBytes] then exit(AddCollectionValues(session, left, right, value));
        if left^.Kind = avText then exit(AddTextValues(session, left, right, value));
    end;
    if TokenMatches(lexer, token, '*') and (left <> nil) and (right <> nil) and
        (left^.Kind in [avText, avArray, avBytes]) and (right^.Kind = avInteger) then exit(RepeatValue(session, left, right^.Number, value));
    if OperatorPrecedence(lexer, token) >= 7 then begin
        if (left <> nil) and (right <> nil) and ((left^.Kind = avDecimal) or (right^.Kind = avDecimal)) then begin
            if not NumericValue(left, decimalA) or not NumericValue(right, decimalB) or (token.Length <> 1) then exit;
            if not DecimalOperation(lexer.Source[token.Offset], decimalA, decimalB, decimalResult) then exit;
            value := NewDecimal(session.Arena^, decimalResult);
            exit(value <> nil);
        end;
        if (left = nil) or (right = nil) or (left^.Kind <> avInteger) or (right^.Kind <> avInteger) then exit;
        a := left^.Number;
        b := right^.Number;
        if TokenMatches(lexer, token, '+') then begin
            if ((b > 0) and (a > High(sint64) - b)) or ((b < 0) and (a < Low(sint64) - b)) then exit;
            value := NewInteger(session.Arena^, a + b);
        end else if TokenMatches(lexer, token, '-') then begin
            if ((b > 0) and (a < Low(sint64) + b)) or ((b < 0) and (a > High(sint64) + b)) then exit;
            value := NewInteger(session.Arena^, a - b);
        end else if TokenMatches(lexer, token, '*') then begin
            if (a > 0) and (b > 0) and (a > High(sint64) div b) then exit;
            if (a > 0) and (b < 0) and (b < Low(sint64) div a) then exit;
            if (a < 0) and (b > 0) and (a < Low(sint64) div b) then exit;
            if (a < 0) and (b < 0) and (a < High(sint64) div b) then exit;
            value := NewInteger(session.Arena^, a * b);
        end else if TokenMatches(lexer, token, '..') then begin
            exit(CreateRange(session, a, b, value));
        end else begin
            if (b = 0) or ((a = Low(sint64)) and (b = -1)) then exit;
            if TokenMatches(lexer, token, '%') then value := NewInteger(session.Arena^, a mod b)
            else begin
                if a mod b <> 0 then begin
                    if not NumericValue(left, decimalA) or not NumericValue(right, decimalB) or
                        not DecimalOperation('/', decimalA, decimalB, decimalResult) then exit;
                    value := NewDecimal(session.Arena^, decimalResult);
                end else value := NewInteger(session.Arena^, a div b);
            end;
        end;
    end else if (left <> nil) and (left^.Kind = avArray) then begin
        value := NewArray(session.Arena^);
        if value = nil then exit;
        item := left^.First;
        success := true;
        while (item <> nil) and success do begin
            if ScalarComparison(lexer, token, item^.Value, right) then success := AppendValue(session.Arena^, value, item^.Value);
            item := item^.Next;
        end;
        if not success then begin
            ReleaseValue(session.Arena^, value);
            value := nil;
        end;
    end else begin
        truth := ScalarComparison(lexer, token, left, right);
        value := NewBoolean(session.Arena^, truth);
    end;
    ApplyOperator := value <> nil;
end;

function AssignTarget(var session : TAshSession; target : PChar; value : PAshValue; assignment : TAshAssignmentKind) : Boolean;
var
    current  : PAshValue;
    combined : PAshValue;
    lexer    : TAshLexer;
    token    : TAshToken;
    symbol   : array[0..1] of char;
    success  : Boolean;

begin
    if assignment = aaSet then exit(StoreTarget(session, target, value));
    AssignTarget := false;
    if target^ = '[' then success := EvaluateExpression(session, target, current)
    else success := EvaluateReference(session, target, current);
    if not success then exit;
    case assignment of
        aaAdd: symbol[0] := '+';
        aaSubtract: symbol[0] := '-';
        aaMultiply: symbol[0] := '*';
        aaDivide: symbol[0] := '/';
        aaRemainder: symbol[0] := '%';
        else symbol[0] := #0;
    end;
    symbol[1] := #0;
    InitLexer(lexer, @symbol[0], 1);
    token := NextToken(lexer);
    success := ApplyOperator(session, lexer, token, current, value, combined);
    if success then success := StoreTarget(session, target, combined)
    else WriteError(session, 'Ash: invalid compound assignment.');
    ReleaseValue(session.Arena^, combined);
    ReleaseValue(session.Arena^, current);
    AssignTarget := success;
end;

function ReadExpressionValue(var session : TAshSession; var lexer : TAshLexer; depth : uint32; var value : PAshValue) : Boolean; forward;
function ReadOperand(var session : TAshSession; var lexer : TAshLexer; depth : uint32; var value : PAshValue) : Boolean; forward;
function ConvertScriptValue(var session : TAshSession; valueType : TAshParameterType; var value : PAshValue) : Boolean; forward;

procedure SkipExpressionNewlines(var lexer : TAshLexer);
var
    lookahead : TAshLexer;
    token     : TAshToken;

begin
    lookahead := lexer;
    token := NextToken(lookahead);
    while token.Kind = atNewLine do begin
        lexer := lookahead;
        token := NextToken(lookahead);
    end;
end;

function ReadHashtable(var session : TAshSession; var lexer : TAshLexer; depth : uint32; var value : PAshValue) : Boolean;
var
    token    : TAshToken;
    argument : PAshArgument;
    key      : PAshValue;
    member   : PAshValue;
    success  : Boolean;

begin
    ReadHashtable := false;
    value := NewHashtable(session.Arena^);
    if value = nil then exit;
    success := true;
    repeat
        repeat
            token := NextToken(lexer);
        until not (token.Kind in [atNewLine, atSemicolon]);
        if token.Kind = atCloseBrace then exit(true);
        if not (token.Kind in [atWord, atSingleQuoted, atDoubleQuoted, atVariable]) then break;
        if ParseArgument(session.Arena^, lexer, token, argument) <> apCommand then break;
        success := ArgumentValue(session, argument, key);
        FreeArguments(session.Arena^, argument);
        if success then success := (key <> nil) and (key^.Kind = avText);
        if success then begin
            token := NextToken(lexer);
            success := token.Kind = atAssignment;
        end;
        member := nil;
        if success then begin
            SkipExpressionNewlines(lexer);
            success := ReadExpressionValue(session, lexer, depth + 1, member);
        end;
        if success then begin
            if FindProperty(value, key^.Text) <> nil then begin
                WriteError(session, 'Ash: duplicate hashtable key.');
                success := false;
            end else success := AddProperty(session.Arena^, value, key^.Text, member, true);
        end;
        ReleaseValue(session.Arena^, member);
        ReleaseValue(session.Arena^, key);
        if not success then break;
        token := NextToken(lexer);
        if token.Kind = atCloseBrace then exit(true);
        if not (token.Kind in [atNewLine, atSemicolon]) then break;
    until false;
    ReleaseValue(session.Arena^, value);
    value := nil;
end;

function ReadArrayExpression(var session : TAshSession; var lexer : TAshLexer; depth : uint32; var value : PAshValue) : Boolean;
var
    lookahead : TAshLexer;
    token     : TAshToken;
    child     : PAshValue;
    success   : Boolean;

begin
    ReadArrayExpression := false;
    value := NewArray(session.Arena^);
    if value = nil then exit;
    repeat
        lookahead := lexer;
        token := NextToken(lookahead);
        while token.Kind in [atNewLine, atSemicolon] do begin
            lexer := lookahead;
            token := NextToken(lookahead);
        end;
        if token.Kind = atCloseParen then begin
            lexer := lookahead;
            exit(true);
        end;
        success := ReadExpressionValue(session, lexer, depth + 1, child);
        if success then success := AppendSequence(session.Arena^, value, child);
        ReleaseValue(session.Arena^, child);
        if not success then break;
        token := NextToken(lexer);
        if token.Kind = atCloseParen then exit(true);
        if not (token.Kind in [atNewLine, atSemicolon]) then break;
    until false;
    ReleaseValue(session.Arena^, value);
    value := nil;
end;

function RequiresStatementCapture(source : PChar; length : uint32) : Boolean;
var
    lexer          : TAshLexer;
    token          : TAshToken;
    offset         : uint32;
    blockLength    : uint32;
    statementStart : Boolean;

begin
    RequiresStatementCapture := false;
    InitLexer(lexer, source, length);
    statementStart := true;
    repeat
        token := NextToken(lexer);
        if token.Kind = atEnd then exit;
        if token.Kind in [atNewLine, atSemicolon] then begin
            statementStart := true;
            continue;
        end;
        if statementStart and not ExpressionStart(lexer, token) then exit(true);
        statementStart := false;
        if token.Kind in [atPipe, atAssignment, atRedirect, atAppend, atErrorRedirect, atErrorAppend, atMergeError, atInputRedirect] then exit(true);
        if token.Kind in [atOpenParen, atOpenBrace, atOpenBracket] then
            if not ReadBlock(lexer, token, offset, blockLength) then exit(true);
    until false;
end;

function ReadParenthesized(var session : TAshSession; var lexer : TAshLexer; opening : TAshToken; depth : uint32; asArray, forceCapture : Boolean; var value : PAshValue) : Boolean;
var
    lookahead : TAshLexer;
    token     : TAshToken;
    offset    : uint32;
    length    : uint32;

begin
    ReadParenthesized := false;
    value := nil;
    lookahead := lexer;
    if not ReadBlock(lookahead, opening, offset, length) then exit;
    if forceCapture or RequiresStatementCapture(@lexer.Source[offset], length) then begin
        lexer := lookahead;
        exit(CaptureSubexpression(session, @lexer.Source[offset], length, asArray, value));
    end;
    if asArray then exit(ReadArrayExpression(session, lexer, depth, value));
    SkipExpressionNewlines(lexer);
    if not ReadExpressionValue(session, lexer, depth + 1, value) then exit;
    SkipExpressionNewlines(lexer);
    token := NextToken(lexer);
    if token.Kind = atCloseParen then exit(true);
    ReleaseValue(session.Arena^, value);
    value := nil;
end;

function ReadReferenceCast(var session : TAshSession; var lexer : TAshLexer; depth : uint32; attach : Boolean; var value : PAshValue) : Boolean;
var
    lookahead     : TAshLexer;
    token         : TAshToken;
    name          : PChar;
    identifier    : PChar;
    scope         : PAshScope;
    variable      : PAshVariable;
    searchParents : Boolean;
    operand       : PAshValue;

begin
    value := nil;
    lookahead := lexer;
    token := NextToken(lookahead);
    if attach and (token.Kind = atVariable) and ((lookahead.Offset = lookahead.Length) or not (lookahead.Source[lookahead.Offset] in ['.', '['])) then begin
        lexer := lookahead;
        name := DecodeToken(session.Arena^, lexer.Source, token);
        if name = nil then exit(false);
        if SameName(name, '$null') or SameName(name, '$true') or SameName(name, '$false') then begin
            if EvaluateVariable(session, name, operand) then value := NewReference(session.Arena^, operand);
            ReleaseValue(session.Arena^, operand);
            ArenaFree(session.Arena^, name);
            exit(value <> nil);
        end;
        variable := nil;
        if not StartsWithName(name, '$env:', 5) and CanAssign(session, name) then begin
            scope := VariableScope(session, name, identifier, searchParents);
            if scope <> nil then variable := FindVariable(scope, identifier, searchParents);
        end;
        ArenaFree(session.Arena^, name);
        if variable = nil then begin
            WriteError(session, 'Ash: a reference requires an existing variable.');
            exit(false);
        end;
        value := RetainValue(variable^.Storage);
        exit(true);
    end;
    if not ReadOperand(session, lexer, depth + 1, operand) then exit(false);
    value := NewReference(session.Arena^, operand);
    ReleaseValue(session.Arena^, operand);
    ReadReferenceCast := value <> nil;
end;

function ReadCast(var session : TAshSession; var lexer : TAshLexer; depth : uint32; var value : PAshValue) : Boolean;
var
    token      : TAshToken;
    typeName   : PChar;
    memberName : PChar;
    staticType : PChar;
    valueType  : TAshParameterType;
    success    : Boolean;
    isArray    : Boolean;
    start      : uint32;
    index      : uint32;
    count      : uint32;
    arguments  : TAshMethodArguments;
    converted  : PAshValue;
    definition : PAshTypeDefinition;
    beforeError : uint32;

begin
    value := nil;
    ReadCast := false;
    token := NextToken(lexer);
    if token.Kind <> atWord then exit;
    typeName := DecodeToken(session.Arena^, lexer.Source, token);
    if typeName = nil then exit;
    definition := FindRuntimeType(session, typeName);
    token := NextToken(lexer);
    isArray := token.Kind = atOpenBracket;
    if isArray then begin
        token := NextToken(lexer);
        if token.Kind <> atCloseBracket then begin
            ArenaFree(session.Arena^, typeName);
            exit;
        end;
        token := NextToken(lexer);
    end;
    success := token.Kind = atCloseBracket;
    if success and (lexer.Offset + 1 < lexer.Length) and (lexer.Source[lexer.Offset] = ':') and
       (lexer.Source[lexer.Offset + 1] = ':') then begin
        beforeError := session.ErrorSerial;
        inc(lexer.Offset, 2);
        start := lexer.Offset;
        while (lexer.Offset < lexer.Length) and (lexer.Source[lexer.Offset] in ['a'..'z', 'A'..'Z', '0'..'9', '_']) do inc(lexer.Offset);
        memberName := CopySpan(session.Arena^, @lexer.Source[start], lexer.Offset - start);
        staticType := typeName;
        if isArray then begin
            if SameName(typeName, 'byte') or SameName(typeName, 'System.Byte') then staticType := 'Byte[]' else staticType := nil;
        end;
        success := (memberName <> nil) and (memberName^ <> #0) and (staticType <> nil);
        if success and (lexer.Offset < lexer.Length) and (lexer.Source[lexer.Offset] = '(') then begin
            for index := 0 to High(arguments) do arguments[index] := nil;
            success := ReadMethodArguments(session, lexer, arguments, count);
            if success then begin
                if (definition <> nil) and not isArray then success := InvokeClassMember(session, definition, nil, memberName, arguments, count, true, value)
                else if IsStreamType(staticType) then success := StreamStatic(session.Arena^, session.Host, staticType, memberName, arguments, count, value)
                else success := InvokeStaticMethod(session.Arena^, staticType, memberName, arguments, count, value);
            end;
            for index := 0 to High(arguments) do ReleaseValue(session.Arena^, arguments[index]);
        end else if success then begin
            if (definition <> nil) and not isArray then success := ReadStaticMember(session, definition, memberName, value)
            else if IsStreamType(staticType) then success := StreamStaticMember(session.Arena^, staticType, memberName, value)
            else success := ReadBuiltinStaticMember(session.Arena^, staticType, memberName, value);
        end;
        ArenaFree(session.Arena^, memberName);
        if not success and (beforeError = session.ErrorSerial) then WriteError(session, 'Ash: unsupported static member or invalid arguments.');
    end else if success and ((definition <> nil) or IsStreamType(typeName)) then begin
        success := ReadOperand(session, lexer, depth + 1, value);
        if success then success := ConvertTypeValue(session, typeName, isArray, value);
    end else if success then begin
        success := ParseParameterType(typeName, valueType);
        if success and (valueType = aptReference) and not isArray then begin
            success := SameName(typeName, 'ref');
            ArenaFree(session.Arena^, typeName);
            exit(ReadReferenceCast(session, lexer, depth, success, value));
        end;
        if success then success := ReadOperand(session, lexer, depth + 1, value);
        if success and isArray then begin
            success := valueType = aptByte;
            if success then begin
                converted := ByteArrayFromValue(session.Arena^, value);
                success := converted <> nil;
                ReleaseValue(session.Arena^, value);
                value := converted;
            end;
        end else if success then success := ConvertScriptValue(session, valueType, value);
    end;
    ArenaFree(session.Arena^, typeName);
    if not success then begin
        ReleaseValue(session.Arena^, value);
        value := nil;
    end;
    ReadCast := success;
end;

function ReadOperand(var session : TAshSession; var lexer : TAshLexer; depth : uint32; var value : PAshValue) : Boolean;
var
    token    : TAshToken;
    argument : PAshArgument;
    child    : PAshValue;
    split    : uint32;
    first    : sint64;
    last     : sint64;
    pattern  : PAshValue;
    success  : Boolean;
    fraction : TAshDecimal;
    wideNumber : uint64;

begin
    value := nil;
    ReadOperand := false;
    if depth >= 32 then exit;
    token := NextExpressionToken(lexer, true);
    if token.Kind = atOpenBracket then exit(ReadCast(session, lexer, depth, value));
    if TokenMatches(lexer, token, '@') then begin
        token := NextToken(lexer);
        if token.Kind = atOpenBrace then exit(ReadHashtable(session, lexer, depth, value));
        if token.Kind = atOpenParen then exit(ReadParenthesized(session, lexer, token, depth, true, false, value));
        exit;
    end;
    if token.Kind = atDollar then begin
        if (lexer.Offset >= lexer.Length) or (lexer.Source[lexer.Offset] <> '(') then exit;
        token := NextToken(lexer);
        exit(ReadParenthesized(session, lexer, token, depth, false, true, value));
    end;
    if token.Kind = atOpenParen then exit(ReadParenthesized(session, lexer, token, depth, false, false, value));
    if TokenMatches(lexer, token, '+') or TokenMatches(lexer, token, '-') then begin
        if not ReadOperand(session, lexer, depth + 1, child) then exit;
        success := false;
        if (child <> nil) and (child^.Kind in [avInteger, avDecimal, avUnsigned]) then begin
            if TokenMatches(lexer, token, '+') then value := RetainValue(child)
            else if child^.Kind = avInteger then begin
                if child^.Number <> Low(sint64) then value := NewInteger(session.Arena^, -child^.Number);
            end else if child^.Kind = avUnsigned then begin
                if child^.UnsignedNumber = uint64(High(sint64)) + 1 then value := NewInteger(session.Arena^, Low(sint64));
            end else begin
                fraction := child^.Fraction;
                if fraction.Coefficient <> Low(sint64) then begin
                    fraction.Coefficient := -fraction.Coefficient;
                    value := NewDecimal(session.Arena^, fraction);
                end;
            end;
            success := value <> nil;
        end;
        ReleaseValue(session.Arena^, child);
        exit(success);
    end;
    if TokenMatches(lexer, token, '-not') then begin
        if not ReadOperand(session, lexer, depth + 1, child) then exit;
        value := NewBoolean(session.Arena^, not ValueTruthy(child));
        ReleaseValue(session.Arena^, child);
        exit(value <> nil);
    end;
    if TokenMatches(lexer, token, '-bnot') or TokenMatches(lexer, token, '-join') or TokenMatches(lexer, token, '-split') then begin
        if not ReadOperand(session, lexer, depth + 1, child) then exit;
        success := false;
        if TokenMatches(lexer, token, '-join') then success := JoinValues(session, child, '', value)
        else if TokenMatches(lexer, token, '-split') then begin
            pattern := NewText(session.Arena^, '\s+');
            success := (pattern <> nil) and RegexOperator(session, lexer, token, child, pattern, value);
            ReleaseValue(session.Arena^, pattern);
        end else if IsWideUnsigned(child) then begin
            if IntegerBits(child, aikUInt64, wideNumber) then value := NewUnsignedInteger(session.Arena^, not wideNumber);
            success := value <> nil;
        end else if (child <> nil) and (child^.Kind = avInteger) then begin
            if (child^.TypeTag <> nil) and child^.TypeTag^.IsEnum then value := NewEnumValue(session.Arena^, PAshTypeDefinition(child^.TypeTag^.Definition), not child^.Number)
            else value := NewInteger(session.Arena^, not child^.Number);
            success := value <> nil;
        end;
        ReleaseValue(session.Arena^, child);
        exit(success);
    end;
    if not (token.Kind in [atVariable, atWord, atSingleQuoted, atDoubleQuoted, atOpenBrace]) then exit;
    if ParseArgument(session.Arena^, lexer, token, argument) <> apCommand then exit;
    if (token.Kind <> atWord) or argument^.IsInteger or argument^.IsDecimal then ReadOperand := ArgumentValue(session, argument, value)
    else if ParseUnsigned(argument^.Value, wideNumber) then begin
        value := NewUnsignedInteger(session.Arena^, wideNumber);
        ReadOperand := value <> nil;
    end
    else if RangeSeparator(lexer.Source, token, split) then begin
        argument^.Value[split] := #0;
        if ParseInteger(argument^.Value, first) and ParseInteger(@argument^.Value[split + 2], last) then
            ReadOperand := CreateRange(session, first, last, value);
    end;
    FreeArguments(session.Arena^, argument);
end;

function ReadBinaryExpression(var session : TAshSession; var lexer : TAshLexer; minimum, depth : uint32; var value : PAshValue) : Boolean;
var
    lookahead  : TAshLexer;
    token      : TAshToken;
    precedence : uint32;
    right      : PAshValue;
    combined   : PAshValue;
    success    : Boolean;
    key        : PAshValue;
    indexed    : Boolean;
    commaArray : Boolean;

begin
    ReadBinaryExpression := false;
    if not ReadOperand(session, lexer, depth, value) then exit;
    commaArray := false;
    while (lexer.Offset < lexer.Length) and (lexer.Source[lexer.Offset] in ['[', '.']) do begin
        if (lexer.Source[lexer.Offset] = '.') and (lexer.Offset + 1 < lexer.Length) and (lexer.Source[lexer.Offset + 1] = '.') then break;
        success := ReadReferenceKey(session, lexer, indexed, key);
        combined := nil;
        if success then begin
            if not indexed and (lexer.Offset < lexer.Length) and (lexer.Source[lexer.Offset] = '(') then
                success := InvokeMemberMethod(session, lexer, value, key, combined)
            else success := SelectReferenceKey(session, value, key, indexed, combined);
        end;
        ReleaseValue(session.Arena^, key);
        ReleaseValue(session.Arena^, value);
        value := combined;
        if not success then exit;
    end;
    while true do begin
        lookahead := lexer;
        token := NextExpressionToken(lookahead, false);
        precedence := OperatorPrecedence(lookahead, token);
        if precedence < minimum then exit(true);
        lexer := lookahead;
        if token.Kind = atComma then SkipExpressionNewlines(lexer);
        success := ReadBinaryExpression(session, lexer, precedence + 1, depth + 1, right);
        combined := nil;
        if success and (token.Kind = atComma) then begin
            if commaArray then combined := RetainValue(value)
            else begin
                combined := NewArray(session.Arena^);
                success := (combined <> nil) and AppendValue(session.Arena^, combined, value);
            end;
            if success then success := AppendValue(session.Arena^, combined, right);
        end else if success then success := ApplyOperator(session, lexer, token, value, right, combined);
        ReleaseValue(session.Arena^, right);
        ReleaseValue(session.Arena^, value);
        value := nil;
        if not success then begin
            ReleaseValue(session.Arena^, combined);
            exit;
        end;
        value := combined;
        commaArray := token.Kind = atComma;
    end;
end;

function ReadExpressionValue(var session : TAshSession; var lexer : TAshLexer; depth : uint32; var value : PAshValue) : Boolean;
begin
    ReadExpressionValue := ReadBinaryExpression(session, lexer, 1, depth, value);
end;

function EvaluateExpression(var session : TAshSession; source : PChar; var value : PAshValue) : Boolean;
var
    lexer       : TAshLexer;
    token       : TAshToken;
    beforeError : uint32;

begin
    value := nil;
    if session.ExpressionCalls >= 8 then begin
        WriteError(session, 'Ash: nested expression depth exceeded.');
        exit(false);
    end;
    inc(session.ExpressionCalls);
    beforeError := session.ErrorSerial;
    InitLexer(lexer, source, TextLength(source));
    EvaluateExpression := ReadExpressionValue(session, lexer, 0, value);
    if EvaluateExpression then begin
        repeat
            token := NextToken(lexer);
        until token.Kind <> atNewLine;
        EvaluateExpression := token.Kind = atEnd;
    end;
    if not EvaluateExpression then begin
        ReleaseValue(session.Arena^, value);
        value := nil;
        if beforeError = session.ErrorSerial then WriteError(session, 'Ash: invalid or unsupported expression.');
    end;
    dec(session.ExpressionCalls);
end;

function ExpandArguments(var session : TAshSession; arguments : PAshArgument) : Boolean;
var
    value  : PChar;
    text   : PChar;
    digits : array[0..20] of char;

begin
    ExpandArguments := false;
    while arguments <> nil do begin
        if arguments^.IsSplat then begin
            if not EvaluateVariable(session, arguments^.Value, arguments^.Resolved) then exit;
        end else if arguments^.IsVariable or arguments^.IsExpression or (arguments^.Expandable <> nil) then begin
            if not ArgumentValue(session, arguments, arguments^.Resolved) then exit;
            text := ValueText(arguments^.Resolved, @digits[0]);
            value := CopySpan(session.Arena^, text, TextLength(text));
            if value = nil then begin
                WriteError(session, 'Ash: insufficient arena memory.');
                exit;
            end;
            ArenaFree(session.Arena^, arguments^.Value);
            arguments^.Value := value;
            if (arguments^.Resolved <> nil) and (arguments^.Resolved^.Kind = avScriptBlock) then arguments^.IsScriptBlock := true;
        end else if arguments^.IsInteger or arguments^.IsDecimal or arguments^.IsScriptBlock then begin
            if not ArgumentValue(session, arguments, arguments^.Resolved) then exit;
        end;
        arguments := arguments^.Next;
    end;
    ExpandArguments := true;
end;

function EmitNativeLine(var capture : TNativeCapture; terminated : Boolean) : Boolean;
begin
    if capture.Data = nil then exit(EmitTextValue(capture.Session^, ''));
    if terminated and (capture.Length > 0) and (capture.Data[capture.Length - 1] = #13) then dec(capture.Length);
    capture.Data[capture.Length] := #0;
    EmitNativeLine := EmitTextValue(capture.Session^, capture.Data);
    capture.Length := 0;
end;

function AppendNativeByte(var capture : TNativeCapture; value : char) : Boolean;
var
    capacity : uint32;
    data     : PChar;
    index    : uint32;

begin
    AppendNativeByte := false;
    if (capture.Capacity = 0) or (capture.Length >= capture.Capacity - 1) then begin
        if capture.Capacity = 0 then capacity := 128
        else begin
            if capture.Capacity > High(uint32) div 2 then exit;
            capacity := capture.Capacity * 2;
        end;
        data := PChar(ArenaAlloc(capture.Session^.Arena^, capacity));
        if data = nil then exit;
        index := 0;
        while index < capture.Length do begin
            data[index] := capture.Data[index];
            inc(index);
        end;
        ArenaFree(capture.Session^.Arena^, capture.Data);
        capture.Data := data;
        capture.Capacity := capacity;
    end;
    capture.Data[capture.Length] := value;
    inc(capture.Length);
    AppendNativeByte := true;
end;

function CaptureNativeText(context : Pointer; buffer : Pointer; length : uint32) : uint32;
var
    capture : PNativeCapture;
    value   : char;
    offset  : uint32;

begin
    capture := PNativeCapture(context);
    offset := 0;
    while offset < length do begin
        value := PChar(buffer)[offset];
        if value = #0 then begin
            WriteError(capture^.Session^, 'Ash: native output contains a NUL byte and cannot be captured as text.');
            capture^.Failed := true;
        end else if value = #10 then capture^.Failed := not EmitNativeLine(capture^, true)
        else if not AppendNativeByte(capture^, value) then begin
            WriteError(capture^.Session^, 'Ash: insufficient arena memory for native output.');
            capture^.Failed := true;
        end;
        if capture^.Failed then break;
        inc(offset);
    end;
    CaptureNativeText := offset;
end;

function PrepareSplatArguments(var session : TAshSession; command : PAshCommand; arguments : PAshArgument; var expanded : PAshArgument) : Boolean; forward;

function PackExpandedArguments(var session : TAshSession; arguments : PAshArgument; var bytes : TAshText) : Boolean;
var
    item    : PAshArgument;
    length  : uint32;
    offset  : uint32;
    index   : uint32;

begin
    PackExpandedArguments := false;
    bytes.Data := nil;
    bytes.Length := 0;
    item := arguments;
    while item <> nil do begin
        length := TextLength(item^.Value);
        if length >= High(uint32) - bytes.Length then exit;
        inc(bytes.Length, length + 1);
        item := item^.Next;
    end;
    if bytes.Length <> 0 then begin
        bytes.Data := PChar(ArenaAlloc(session.Arena^, bytes.Length));
        if bytes.Data = nil then begin
            WriteError(session, 'Ash: insufficient arena memory for arguments.');
            exit;
        end;
        offset := 0;
        item := arguments;
        while item <> nil do begin
            index := 0;
            while item^.Value[index] <> #0 do begin
                bytes.Data[offset] := item^.Value[index];
                inc(offset);
                inc(index);
            end;
            bytes.Data[offset] := #0;
            inc(offset);
            item := item^.Next;
        end;
    end;
    PackExpandedArguments := true;
end;

function PackArguments(var session : TAshSession; arguments : PAshArgument; var bytes : TAshText) : Boolean;
var
    expanded : PAshArgument;

begin
    bytes.Data := nil;
    bytes.Length := 0;
    if not PrepareSplatArguments(session, nil, arguments, expanded) then exit(false);
    PackArguments := PackExpandedArguments(session, expanded, bytes);
    if expanded <> arguments then FreeArguments(session.Arena^, expanded);
end;

function InvokeExternal(var session : TAshSession; name : PChar; arguments : PAshArgument) : Boolean;
var
    bytes   : TAshText;
    code    : uint32;
    status  : TAshExternalResult;
    capture : TNativeCapture;
    writer  : TAshWrite;

begin
    InvokeExternal := false;
    if session.Host.ExecuteExternal = nil then begin
        UnknownCommand(session, name);
        exit;
    end;
    if not PackArguments(session, arguments, bytes) then exit;
    code := 1;
    capture.Session := @session;
    capture.Data := nil;
    capture.Length := 0;
    capture.Capacity := 0;
    capture.Failed := false;
    writer := nil;
    if session.Capturing then writer := @CaptureNativeText;
    status := session.Host.ExecuteExternal(session.Host.Context, name, bytes, session.Console and not session.Capturing, writer, @capture, session.Arena^, code);
    ArenaFree(session.Arena^, bytes.Data);
    if (status = aerCompleted) and not capture.Failed and (capture.Length > 0) then capture.Failed := not EmitNativeLine(capture, false);
    ArenaFree(session.Arena^, capture.Data);
    if status in [aerCompleted, aerCancelled] then session.LastExitCode := code;
    if capture.Failed then exit;
    case status of
        aerCompleted: InvokeExternal := true;
        aerCancelled: exit;
        aerNotFound: UnknownCommand(session, name);
        aerFailed: begin
            if session.ErrorFrame <> nil then WriteError(session, 'Ash: could not execute external application.')
            else begin
                Emit(session, true, 'Ash: could not execute: ');
                WriteError(session, name);
            end;
        end;
    end;
end;

function BindingPosition(command : PAshCommand; parameter : PAshParameter; setName : PChar) : sint32;
var
    rule : PAshParameterRule;

begin
    BindingPosition := parameter^.Position;
    if not command^.Advanced then exit;
    rule := ParameterRule(parameter, setName);
    if (parameter^.Rules <> nil) and (rule = nil) then exit(-1);
    if (rule <> nil) and (rule^.Position >= 0) then exit(rule^.Position);
    if (rule <> nil) and rule^.Remaining then exit(-1);
    if not command^.Positional then exit(-1);
end;

function ParameterAvailable(parameter : PAshParameter; setName : PChar) : Boolean;
begin
    ParameterAvailable := (parameter^.Rules = nil) or (ParameterRule(parameter, setName) <> nil);
end;

function BindingParameter(command : PAshCommand; name : PChar) : PAshParameter;
var
    index : uint32;

begin
    BindingParameter := FindParameter(command, name);
    if BindingParameter <> nil then exit;
    index := 0;
    while not (name[index] in [#0, ':']) do inc(index);
    if name[index] <> ':' then exit;
    if not SameName(@name[index + 1], '$false') and not SameName(@name[index + 1], '$true') then exit;
    name[index] := #0;
    BindingParameter := FindParameter(command, name);
    name[index] := ':';
    if (BindingParameter <> nil) and (BindingParameter^.Kind <> apkSwitch) then BindingParameter := nil;
    if (BindingParameter <> nil) and (command^.Handler <> nil) and not (SameName(BindingParameter^.Name, '-Verbose') or SameName(BindingParameter^.Name, '-Debug') or
        SameName(BindingParameter^.Name, '-WhatIf') or SameName(BindingParameter^.Name, '-Confirm')) then BindingParameter := nil;
end;

function CommonSwitchEnabled(argument : PAshArgument) : Boolean;
var
    index : uint32;

begin
    index := 0;
    while not (argument^.Value[index] in [#0, ':']) do inc(index);
    CommonSwitchEnabled := (argument^.Value[index] = #0) or SameName(@argument^.Value[index + 1], '$true');
end;

function AppendSplatArgument(var arena : TAshArena; var first, tail : PAshArgument; source : PAshArgument; text : PChar; value : PAshValue; named : Boolean) : Boolean;
var
    item : PAshArgument;

begin
    item := PAshArgument(ArenaAlloc(arena, SizeOf(TAshArgument)));
    if item = nil then exit(false);
    if source <> nil then item^ := source^ else begin
        item^.IsVariable := false;
        item^.IsInteger := false;
        item^.IsDecimal := false;
        item^.IsScriptBlock := false;
        item^.IsExpression := not named;
        item^.NamedToken := named;
        item^.CommaSeparated := false;
    end;
    item^.Next := nil;
    item^.IsSplat := false;
    item^.Binding := nil;
    item^.Expandable := nil;
    item^.Value := CopySpan(arena, text, TextLength(text));
    item^.Resolved := nil;
    if item^.Value = nil then begin
        ArenaFree(arena, item);
        exit(false);
    end;
    item^.Resolved := RetainValue(value);
    if tail = nil then first := item else tail^.Next := item;
    tail := item;
    AppendSplatArgument := true;
end;

function ExplicitSplatOverride(command : PAshCommand; arguments : PAshArgument; parameter : PAshParameter) : Boolean;
begin
    while arguments <> nil do begin
        if arguments^.NamedToken and not arguments^.IsSplat and (BindingParameter(command, arguments^.Value) = parameter) then exit(true);
        arguments := arguments^.Next;
    end;
    ExplicitSplatOverride := false;
end;

function AppendNamedSplat(var session : TAshSession; command : PAshCommand; arguments : PAshArgument; member : PAshProperty; var first, tail : PAshArgument) : Boolean;
const
    DISABLED_SUFFIX : PChar = ':$false';
var
    name      : PChar;
    length    : uint32;
    index     : uint32;
    parameter : PAshParameter;
    digits    : array[0..20] of char;
    success   : Boolean;
    enabled   : Boolean;

begin
    if command = nil then begin
        WriteError(session, 'Ash: named splats require a cmdlet, function or script.');
        exit(false);
    end;
    length := TextLength(member^.Name);
    name := PChar(ArenaAlloc(session.Arena^, length + 9));
    if name = nil then exit(false);
    name[0] := '-';
    for index := 0 to length do name[index + 1] := member^.Name[index];
    parameter := FindParameter(command, name);
    if parameter = nil then begin
        ArenaFree(session.Arena^, name);
        WriteError(session, 'Ash: unknown or ambiguous splatted parameter.');
        exit(false);
    end;
    if ExplicitSplatOverride(command, arguments, parameter) then begin
        ArenaFree(session.Arena^, name);
        exit(true);
    end;
    if not parameter^.Supported then begin
        ArenaFree(session.Arena^, name);
        WriteError(session, 'Ash: this parameter is recognized but its behavior is not implemented yet.');
        exit(false);
    end;
    if parameter^.Kind = apkSwitch then begin
        enabled := ValueTruthy(member^.Value);
        if not enabled then begin
            inc(length);
            for index := 0 to TextLength(DISABLED_SUFFIX) do name[length + index] := DISABLED_SUFFIX[index];
        end;
        { Native switches without explicit false syntax use absence as false. }
        if not enabled and (BindingParameter(command, name) = nil) then success := true
        else success := AppendSplatArgument(session.Arena^, first, tail, nil, name, nil, true);
    end else begin
        success := AppendSplatArgument(session.Arena^, first, tail, nil, name, nil, true);
        if success then success := AppendSplatArgument(session.Arena^, first, tail, nil, ValueText(member^.Value, @digits[0]), member^.Value, false);
    end;
    ArenaFree(session.Arena^, name);
    AppendNamedSplat := success;
end;

function PrepareSplatArguments(var session : TAshSession; command : PAshCommand; arguments : PAshArgument; var expanded : PAshArgument) : Boolean;
var
    argument : PAshArgument;
    tail     : PAshArgument;
    member   : PAshProperty;
    item     : PAshValueItem;
    value    : PAshValue;
    entry    : PAshValue;
    index    : uint32;
    beforeError : uint32;
    digits   : array[0..20] of char;
    success  : Boolean;

begin
    expanded := arguments;
    argument := arguments;
    while (argument <> nil) and not argument^.IsSplat do argument := argument^.Next;
    if argument = nil then exit(true);
    expanded := nil;
    tail := nil;
    argument := arguments;
    beforeError := session.ErrorSerial;
    success := true;
    while (argument <> nil) and success do begin
        value := argument^.Resolved;
        if not argument^.IsSplat then success := AppendSplatArgument(session.Arena^, expanded, tail, argument, argument^.Value, value, false)
        else if value <> nil then begin
            case value^.Kind of
                avHashtable: begin
                    member := value^.Properties;
                    while (member <> nil) and success do begin
                        success := AppendNamedSplat(session, command, arguments, member, expanded, tail);
                        member := member^.Next;
                    end;
                end;
                avArray: begin
                    item := value^.First;
                    while (item <> nil) and success do begin
                        success := AppendSplatArgument(session.Arena^, expanded, tail, nil, ValueText(item^.Value, @digits[0]), item^.Value, false);
                        item := item^.Next;
                    end;
                end;
                avBytes: begin
                    index := 0;
                    while (index < value^.ByteCount) and success do begin
                        entry := SequenceItem(session.Arena^, value, index);
                        success := (entry <> nil) and AppendSplatArgument(session.Arena^, expanded, tail, nil, ValueText(entry, @digits[0]), entry, false);
                        ReleaseValue(session.Arena^, entry);
                        inc(index);
                    end;
                end;
                else success := AppendSplatArgument(session.Arena^, expanded, tail, nil, ValueText(value, @digits[0]), value, false);
            end;
        end;
        argument := argument^.Next;
    end;
    if not success then begin
        FreeArguments(session.Arena^, expanded);
        expanded := nil;
        if beforeError = session.ErrorSerial then WriteError(session, 'Ash: could not expand splatted arguments.');
    end;
    PrepareSplatArguments := success;
end;

function ParameterIntegerKind(valueType : TAshParameterType; var kind : TAshIntegerKind) : Boolean;
begin
    case valueType of
        aptInt32: kind := aikInt32;
        aptInt64: kind := aikInt64;
        aptByte: kind := aikByte;
        aptSByte: kind := aikSByte;
        aptInt16: kind := aikInt16;
        aptUInt16: kind := aikUInt16;
        aptUInt32: kind := aikUInt32;
        aptUInt64: kind := aikUInt64;
        else exit(false);
    end;
    ParameterIntegerKind := true;
end;

function PipelineExact(var session : TAshSession; parameter : PAshParameter; value : PAshValue) : Boolean;
var
    kind : TAshIntegerKind;

begin
    if value = nil then exit(parameter^.ValueType = aptAny);
    if parameter^.IsArray and (parameter^.ValueType = aptByte) then exit(value^.Kind = avBytes);
    if parameter^.IsArray and (value^.Kind = avArray) then exit(true);
    if ParameterIntegerKind(parameter^.ValueType, kind) then begin
        if value^.Kind = avUnsigned then exit(kind = aikUInt64);
        exit((value^.Kind = avInteger) and (value^.IntegerKind = kind));
    end;
    case parameter^.ValueType of
        aptAny: PipelineExact := true;
        aptString: PipelineExact := value^.Kind = avText;
        aptDecimal: PipelineExact := value^.Kind = avDecimal;
        aptBoolean: PipelineExact := value^.Kind = avBoolean;
        aptHashtable: PipelineExact := value^.Kind = avHashtable;
        aptPSCustomObject: PipelineExact := value^.Kind = avObject;
        aptReference: PipelineExact := value^.Kind = avReference;
        aptNamed: PipelineExact := StreamTypeMatches(parameter^.NamedType, value) or IsTypeInstance(value, FindRuntimeType(session, parameter^.NamedType));
        else PipelineExact := false;
    end;
end;

function PipelineConvertible(var session : TAshSession; parameter : PAshParameter; value : PAshValue) : Boolean;
var
    bits     : uint64;
    kind     : TAshIntegerKind;
    fraction : TAshDecimal;
    item     : PAshValueItem;
    number   : uint8;
    definition : PAshTypeDefinition;
    enumValue  : sint64;

begin
    if PipelineExact(session, parameter, value) then exit(true);
    if value = nil then exit(true);
    if parameter^.IsArray and (parameter^.ValueType = aptByte) and (value^.Kind = avArray) then begin
        item := value^.First;
        while item <> nil do begin
            if not ByteValue(item^.Value, number) then exit(false);
            item := item^.Next;
        end;
        exit(true);
    end;
    if ParameterIntegerKind(parameter^.ValueType, kind) then exit(IntegerBits(value, kind, bits));
    case parameter^.ValueType of
        aptString, aptBoolean: PipelineConvertible := true;
        aptDecimal: PipelineConvertible := (value^.Kind in [avInteger, avBoolean]) or ((value^.Kind = avText) and ParseDecimal(value^.Text, fraction));
        aptPSCustomObject: PipelineConvertible := value^.Kind = avHashtable;
        aptNamed: begin
            definition := FindRuntimeType(session, parameter^.NamedType);
            PipelineConvertible := (definition <> nil) and definition^.Tag.IsEnum and EnumNumber(definition, value, enumValue);
        end;
        else PipelineConvertible := false;
    end;
end;

function PipelineParameterValue(var session : TAshSession; parameter : PAshParameter; rule : PAshParameterRule; recordValue : PAshValue; var value : PAshValue) : Boolean;
var
    member    : PAshProperty;
    aliasItem : PAshValueItem;

begin
    PipelineParameterValue := false;
    value := nil;
    if rule = nil then exit;
    member := nil;
    if rule^.FromProperty then begin
        member := FindProperty(recordValue, @parameter^.Name[1]);
        if (member = nil) and (parameter^.Aliases <> nil) then begin
            aliasItem := parameter^.Aliases^.First;
            while (aliasItem <> nil) and (member = nil) do begin
                member := FindProperty(recordValue, @aliasItem^.Value^.Text[1]);
                aliasItem := aliasItem^.Next;
            end;
        end;
    end;
    if rule^.FromPipeline and PipelineExact(session, parameter, recordValue) then value := recordValue
    else if (member <> nil) and PipelineExact(session, parameter, member^.Value) then value := member^.Value
    else if rule^.FromPipeline and PipelineConvertible(session, parameter, recordValue) then value := recordValue
    else if (member <> nil) and PipelineConvertible(session, parameter, member^.Value) then value := member^.Value
    else exit;
    PipelineParameterValue := true;
end;

function BindArgumentsForSet(var session : TAshSession; command : PAshCommand; arguments : PAshArgument; setName : PChar; report : Boolean) : Boolean;
var
    item      : PAshArgument;
    parameter : PAshParameter;
    best      : PAshParameter;
    previous  : PAshArgument;
    rule      : PAshParameterRule;
    value     : PAshValue;

begin
    BindArgumentsForSet := false;
    item := arguments;
    while item <> nil do begin
        item^.Binding := nil;
        item := item^.Next;
    end;
    item := arguments;
    while item <> nil do begin
        if item^.NamedToken then begin
            parameter := BindingParameter(command, item^.Value);
            if (parameter = nil) or not ParameterAvailable(parameter, setName) then begin
                if report then WriteError(session, 'Ash: unknown or ambiguous parameter.');
                exit;
            end;
            if not parameter^.Supported then begin
                if report then WriteError(session, 'Ash: this parameter is recognized but its behavior is not implemented yet.');
                exit;
            end;
            if BoundArgument(arguments, parameter^.Name) <> nil then begin
                if report then WriteError(session, 'Ash: parameter was supplied more than once.');
                exit;
            end;
            item^.Binding := parameter;
            if parameter^.Kind <> apkSwitch then begin
                item := item^.Next;
                if (item = nil) or item^.NamedToken then begin
                    if report then WriteError(session, 'Ash: parameter requires an argument.');
                    exit;
                end;
                if (parameter^.Kind = apkScriptBlock) and not item^.IsScriptBlock then begin
                    if report then WriteError(session, 'Ash: this parameter requires a script block.');
                    exit;
                end;
                item^.Binding := parameter;
                if parameter^.Kind in [apkList, apkRemaining] then begin
                    while (item^.Next <> nil) and item^.Next^.CommaSeparated and not item^.Next^.NamedToken do begin
                        item := item^.Next;
                        item^.Binding := parameter;
                    end;
                end;
            end;
        end;
        item := item^.Next;
    end;
    item := arguments;
    previous := nil;
    while item <> nil do begin
        if item^.Binding = nil then begin
            if item^.CommaSeparated and (previous <> nil) and (previous^.Binding <> nil) and
               (previous^.Binding^.Kind in [apkList, apkRemaining]) then begin
                item^.Binding := previous^.Binding;
                previous := item;
                item := item^.Next;
                continue;
            end;
            best := nil;
            parameter := command^.Parameters;
            while parameter <> nil do begin
                if parameter^.Supported and (BindingPosition(command, parameter, setName) >= 0) and (parameter^.Kind <> apkSwitch) and
                    ((parameter^.Kind <> apkScriptBlock) or item^.IsScriptBlock) and
                    ((parameter^.Kind = apkRemaining) or (BoundArgument(arguments, parameter^.Name) = nil)) then begin
                    if (best = nil) or (BindingPosition(command, parameter, setName) < BindingPosition(command, best, setName)) or
                        ((BindingPosition(command, parameter, setName) = BindingPosition(command, best, setName)) and (parameter^.Kind = apkScriptBlock)) then best := parameter;
                end;
                parameter := parameter^.Next;
            end;
            if best = nil then begin
                if command^.Advanced then begin
                    parameter := command^.Parameters;
                    while parameter <> nil do begin
                        rule := ParameterRule(parameter, setName);
                        if (rule <> nil) and rule^.Remaining then begin
                            best := parameter;
                            break;
                        end;
                        parameter := parameter^.Next;
                    end;
                end;
            end;
            if best = nil then begin
                if (command^.Handler = nil) and not command^.Advanced then begin
                    previous := item;
                    item := item^.Next;
                    continue;
                end;
                if report then WriteError(session, 'Ash: no positional parameter accepts this argument.');
                exit;
            end;
            item^.Binding := best;
        end;
        previous := item;
        item := item^.Next;
    end;
    if command^.Advanced then begin
        parameter := command^.Parameters;
        while parameter <> nil do begin
            rule := ParameterRule(parameter, setName);
            if (rule <> nil) and rule^.Mandatory and (BoundArgument(arguments, parameter^.Name) = nil) then begin
                if (session.PipelineInput = nil) or
                    ((session.PipelineInput^.First = nil) and not (rule^.FromPipeline or rule^.FromProperty)) or
                    ((session.PipelineInput^.First <> nil) and not PipelineParameterValue(session, parameter, rule, session.PipelineInput^.First^.Value, value)) then begin
                    if report then WriteError(session, 'Ash: a mandatory parameter is missing.');
                    exit;
                end;
            end;
            parameter := parameter^.Next;
        end;
    end;
    BindArgumentsForSet := true;
end;

function SelectParameterSet(var session : TAshSession; command : PAshCommand; arguments : PAshArgument; var setName : PChar) : Boolean;
var
    item      : PAshValueItem;
    matches   : uint32;
    preferred : PChar;
    score     : uint32;
    bestScore : uint32;
    parameter : PAshParameter;
    rule      : PAshParameterRule;
    value     : PAshValue;

begin
    setName := '__AllParameterSets';
    if command^.ParameterSets = nil then exit(BindArgumentsForSet(session, command, arguments, setName, true));
    if command^.ParameterSets^.Count = 1 then begin
        setName := command^.ParameterSets^.First^.Value^.Text;
        exit(BindArgumentsForSet(session, command, arguments, setName, true));
    end;
    matches := 0;
    bestScore := 0;
    preferred := nil;
    item := command^.ParameterSets^.First;
    while item <> nil do begin
        if BindArgumentsForSet(session, command, arguments, item^.Value^.Text, false) then begin
            score := 0;
            if (session.PipelineInput <> nil) and (session.PipelineInput^.First <> nil) then begin
                parameter := command^.Parameters;
                while parameter <> nil do begin
                    rule := ParameterRule(parameter, item^.Value^.Text);
                    if (BoundArgument(arguments, parameter^.Name) = nil) and
                        PipelineParameterValue(session, parameter, rule, session.PipelineInput^.First^.Value, value) then begin
                        if PipelineExact(session, parameter, value) then inc(score, 2) else inc(score);
                    end;
                    parameter := parameter^.Next;
                end;
            end;
            if score > bestScore then begin
                matches := 0;
                preferred := nil;
                bestScore := score;
            end;
            if score = bestScore then begin
                inc(matches);
                setName := item^.Value^.Text;
                if (command^.DefaultSet <> nil) and SameName(setName, command^.DefaultSet) then preferred := setName;
            end;
        end;
        item := item^.Next;
    end;
    if preferred <> nil then setName := preferred
    else if matches <> 1 then begin
        WriteError(session, 'Ash: parameter set cannot be resolved using the supplied arguments.');
        exit(false);
    end;
    SelectParameterSet := BindArgumentsForSet(session, command, arguments, setName, true);
end;

function InvokeScript(var session : TAshSession; command : PAshCommand; arguments : PAshArgument; setName : PChar; scriptRoot : Boolean) : Boolean; forward;

function InvokeBoundHandler(var session : TAshSession; command : PAshCommand; arguments : PAshArgument; setName : PChar; scriptRoot : Boolean) : Boolean;
begin
    if command^.Handler <> nil then exit(command^.Handler(@session, arguments));
    InvokeBoundHandler := InvokeScript(session, command, arguments, setName, scriptRoot);
end;

function InvokeWithOutputCapture(var session : TAshSession; command : PAshCommand; arguments, outVariable : PAshArgument; setName : PChar; scriptRoot : Boolean) : Boolean;
var
    name        : PChar;
    length      : uint32;
    index       : uint32;
    previous    : PAshValue;
    results     : PAshValue;
    success     : Boolean;

begin
    InvokeWithOutputCapture := false;
    length := TextLength(outVariable^.Value);
    if (length = 0) or (outVariable^.Value[0] = '+') then begin
        WriteError(session, 'Ash: OutVariable requires a variable name; append mode is not implemented yet.');
        exit;
    end;
    name := PChar(ArenaAlloc(session.Arena^, length + 2));
    if name = nil then exit;
    name[0] := '$';
    index := 0;
    while index <= length do begin
        name[index + 1] := outVariable^.Value[index];
        inc(index);
    end;
    if not CanAssign(session, name) then begin
        ArenaFree(session.Arena^, name);
        exit;
    end;
    results := NewArray(session.Arena^);
    if results = nil then begin
        ArenaFree(session.Arena^, name);
        exit;
    end;
    previous := session.Results;
    session.Results := results;
    success := InvokeBoundHandler(session, command, arguments, setName, scriptRoot);
    session.Results := previous;
    if success then success := StoreVariable(session, name, results);
    if success then success := EmitValue(session, results);
    ReleaseValue(session.Arena^, results);
    ArenaFree(session.Arena^, name);
    InvokeWithOutputCapture := success;
end;

function PrepareDiagnosticCapture(var session : TAshSession; argument : PAshArgument; var capture : PAshValue) : Boolean;
var
    name     : PChar;
    source   : PChar;
    length   : uint32;
    index    : uint32;
    append   : Boolean;
    previous : PAshValue;
    item     : PAshValueItem;
    success  : Boolean;

begin
    PrepareDiagnosticCapture := false;
    source := argument^.Value;
    append := source^ = '+';
    if append then inc(source);
    length := TextLength(source);
    if length = 0 then begin
        WriteError(session, 'Ash: a diagnostic variable name is required.');
        exit;
    end;
    name := PChar(ArenaAlloc(session.Arena^, length + 2));
    if name = nil then exit;
    name[0] := '$';
    for index := 0 to length do name[index + 1] := source[index];
    success := ReferenceBaseLength(name) = length + 1;
    if not success then WriteError(session, 'Ash: a diagnostic variable requires a variable name.');
    if success then success := CanAssign(session, name);
    if success then begin
        capture := NewArray(session.Arena^);
        success := capture <> nil;
    end;
    if success and append then begin
        previous := nil;
        success := EvaluateVariable(session, name, previous);
        if success and (previous <> nil) then begin
            if previous^.Kind = avArray then begin
                item := previous^.First;
                while (item <> nil) and success do begin
                    success := AppendValue(session.Arena^, capture, item^.Value);
                    item := item^.Next;
                end;
            end else success := AppendValue(session.Arena^, capture, previous);
        end;
        ReleaseValue(session.Arena^, previous);
    end;
    if success then success := StoreVariable(session, name, capture);
    ArenaFree(session.Arena^, name);
    PrepareDiagnosticCapture := success;
end;

function InvokePreparedBinding(var session : TAshSession; command : PAshCommand; arguments : PAshArgument; scriptRoot : Boolean) : Boolean;
const
    ACTION_PARAMETERS : array[TAshDiagnosticKind] of PChar = ('-ErrorAction', '-WarningAction', '-Verbose', '-Debug', '-InformationAction');
    CAPTURE_PARAMETERS : array[TAshDiagnosticKind] of PChar = ('-ErrorVariable', '-WarningVariable', nil, nil, '-InformationVariable');
var
    frame    : PAshDiagnosticFrame;
    kind     : TAshDiagnosticKind;
    argument : PAshArgument;
    setName  : PChar;
    success  : Boolean;

begin
    InvokePreparedBinding := false;
    if scriptRoot and (session.PipelineInput <> nil) and not command^.AcceptsPipeline then begin
        WriteError(session, 'Ash: this script does not support object pipeline input.');
        exit;
    end;
    if not SelectParameterSet(session, command, arguments, setName) then exit;
    frame := PAshDiagnosticFrame(ArenaAlloc(session.Arena^, SizeOf(TAshDiagnosticFrame)));
    if frame = nil then begin
        WriteError(session, 'Ash: insufficient arena memory for command invocation.');
        exit;
    end;
    frame^.Parent := session.Diagnostics;
    frame^.CommandName := command^.Name;
    frame^.CmdletObject := nil;
    frame^.SupportsShouldProcess := command^.SupportsShouldProcess;
    frame^.ConfirmImpact := command^.ConfirmImpact;
    frame^.WhatIfMode := aisInherited;
    frame^.ConfirmMode := aisInherited;
    frame^.PreferenceScope := nil;
    frame^.ConfirmationAll := aisInherited;
    if command^.SupportsShouldProcess then begin
        argument := BoundArgument(arguments, '-WhatIf');
        if argument <> nil then begin
            if CommonSwitchEnabled(argument) then frame^.WhatIfMode := aisEnabled else frame^.WhatIfMode := aisDisabled;
        end;
        argument := BoundArgument(arguments, '-Confirm');
        if argument <> nil then begin
            if CommonSwitchEnabled(argument) then frame^.ConfirmMode := aisEnabled else frame^.ConfirmMode := aisDisabled;
        end;
    end;
    for kind := Low(TAshDiagnosticKind) to High(TAshDiagnosticKind) do begin
        frame^.Actions[kind] := adaInherited;
        frame^.Captures[kind] := nil;
    end;
    success := true;
    if (command^.Handler <> nil) or command^.Advanced then begin
        for kind := Low(TAshDiagnosticKind) to High(TAshDiagnosticKind) do begin
            argument := BoundArgument(arguments, ACTION_PARAMETERS[kind]);
            if argument <> nil then begin
                if kind in [adVerbose, adDebug] then begin
                    if CommonSwitchEnabled(argument) then frame^.Actions[kind] := adaContinue
                    else frame^.Actions[kind] := adaSilentlyContinue;
                end
                else if not ParseDiagnosticAction(argument^.Value, frame^.Actions[kind]) then begin
                    WriteError(session, 'Ash: unsupported diagnostic action. Use Continue, SilentlyContinue, Ignore or Stop.');
                    success := false;
                    break;
                end;
            end;
        end;
        if success then
            for kind := Low(TAshDiagnosticKind) to High(TAshDiagnosticKind) do begin
                if CAPTURE_PARAMETERS[kind] = nil then continue;
                argument := BoundArgument(arguments, CAPTURE_PARAMETERS[kind]);
                if argument <> nil then success := PrepareDiagnosticCapture(session, argument, frame^.Captures[kind]);
                if not success then break;
            end;
    end;
    if success then begin
        session.Diagnostics := frame;
        argument := nil;
        if (command^.Handler <> nil) or command^.Advanced then argument := BoundArgument(arguments, '-OutVariable');
        if argument <> nil then success := InvokeWithOutputCapture(session, command, arguments, argument, setName, scriptRoot)
        else if command^.Handler <> nil then success := command^.Handler(@session, arguments)
        else success := InvokeScript(session, command, arguments, setName, scriptRoot);
        session.Diagnostics := frame^.Parent;
    end;
    for kind := Low(TAshDiagnosticKind) to High(TAshDiagnosticKind) do ReleaseValue(session.Arena^, frame^.Captures[kind]);
    ArenaFree(session.Arena^, frame);
    InvokePreparedBinding := success;
end;

function InvokeWithBinding(var session : TAshSession; command : PAshCommand; arguments : PAshArgument; scriptRoot : Boolean) : Boolean;
var
    expanded : PAshArgument;

begin
    if not PrepareSplatArguments(session, command, arguments, expanded) then exit(false);
    InvokeWithBinding := InvokePreparedBinding(session, command, expanded, scriptRoot);
    if expanded <> arguments then FreeArguments(session.Arena^, expanded);
end;

function ScriptArgumentValue(var session : TAshSession; argument : PAshArgument; var value : PAshValue) : Boolean;
begin
    value := nil;
    if argument^.IsVariable or argument^.IsExpression or (argument^.Resolved <> nil) then begin
        value := RetainValue(argument^.Resolved);
        exit(true);
    end;
    value := NewText(session.Arena^, argument^.Value);
    ScriptArgumentValue := value <> nil;
end;

function ConvertScriptValue(var session : TAshSession; valueType : TAshParameterType; var value : PAshValue) : Boolean;
var
    converted : PAshValue;
    bits      : uint64;
    kind      : TAshIntegerKind;
    digits    : array[0..20] of char;
    valid     : Boolean;
    fraction  : TAshDecimal;

begin
    if valueType = aptAny then exit(true);
    converted := nil;
    valid := true;
    if ParameterIntegerKind(valueType, kind) then begin
        if IntegerBits(value, kind, bits) then begin
            if kind = aikUInt64 then converted := NewUnsignedInteger(session.Arena^, bits)
            else converted := NewTypedInteger(session.Arena^, sint64(bits), kind);
        end;
    end else case valueType of
        aptString: converted := NewText(session.Arena^, ValueText(value, @digits[0]));
        aptBoolean: converted := NewBoolean(session.Arena^, ValueTruthy(value));
        aptHashtable: begin
            if (value = nil) or (value^.Kind = avHashtable) then exit(true);
        end;
        aptReference: begin
            if (value = nil) or (value^.Kind = avReference) then exit(true);
        end;
        aptPSCustomObject: begin
            if (value = nil) or (value^.Kind = avObject) then exit(true);
            converted := ObjectFromHashtable(session.Arena^, value);
        end;
        aptDecimal: begin
            fraction.Coefficient := 0;
            fraction.Scale := 0;
            if value <> nil then begin
                if value^.Kind = avBoolean then fraction.Coefficient := Ord(value^.Truth)
                else if value^.Kind = avText then valid := ParseDecimal(value^.Text, fraction)
                else valid := NumericValue(value, fraction);
            end;
            if valid then converted := NewDecimal(session.Arena^, fraction);
        end;
    end;
    if converted = nil then begin
        WriteError(session, 'Ash: could not convert the value to its requested type.');
        exit(false);
    end;
    ReleaseValue(session.Arena^, value);
    value := converted;
    ConvertScriptValue := true;
end;

function FindRelatedType(var session : TAshSession; context : PAshTypeDefinition; name : PChar) : PAshTypeDefinition;
var
    definition : PAshTypeDefinition;

begin
    definition := context;
    while definition <> nil do begin
        if SameName(definition^.Tag.Name, name) then exit(definition);
        definition := definition^.BaseType;
    end;
    if (context <> nil) and (context^.OwnerGroup <> 0) then begin
        definition := session.Types;
        while definition <> nil do begin
            if (definition^.OwnerGroup = context^.OwnerGroup) and SameName(definition^.Tag.Name, name) then exit(definition);
            definition := definition^.Next;
        end;
    end;
    FindRelatedType := FindType(session.Types, name);
end;

function FindRuntimeType(var session : TAshSession; name : PChar) : PAshTypeDefinition;
begin
    if session.ClassInvocation <> nil then exit(FindRelatedType(session, session.ClassInvocation^.DeclaringType, name));
    FindRuntimeType := FindType(session.Types, name);
end;

function EnumNumber(definition : PAshTypeDefinition; value : PAshValue; var number : sint64) : Boolean;
var
    member : PAshProperty;
    bits   : uint64;

begin
    if (value <> nil) and (value^.Kind = avText) then begin
        member := FindProperty(definition^.EnumValues, value^.Text);
        if member <> nil then begin
            number := member^.Value^.Number;
            exit(true);
        end;
    end;
    if not IntegerBits(value, aikInt32, bits) then exit(false);
    number := sint64(bits);
    if IsTypeInstance(value, definition) then exit(true);
    member := definition^.EnumValues^.Properties;
    while member <> nil do begin
        if member^.Value^.Number = number then exit(true);
        member := member^.Next;
    end;
    EnumNumber := false;
end;

function ConvertTypeValue(var session : TAshSession; name : PChar; isArray : Boolean; var value : PAshValue) : Boolean;
var
    valueType  : TAshParameterType;
    definition : PAshTypeDefinition;
    number     : sint64;
    converted  : PAshValue;
    item       : PAshValueItem;
    member     : PAshValue;
    index      : uint32;
    success    : Boolean;

begin
    if isArray then begin
        if value = nil then exit(true);
        if ParseParameterType(name, valueType) and (valueType = aptByte) then converted := ByteArrayFromValue(session.Arena^, value)
        else begin
            converted := NewArray(session.Arena^);
            if converted = nil then exit(false);
            success := true;
            if value^.Kind = avArray then begin
                item := value^.First;
                while (item <> nil) and success do begin
                    member := RetainValue(item^.Value);
                    success := ConvertTypeValue(session, name, false, member) and AppendValue(session.Arena^, converted, member);
                    ReleaseValue(session.Arena^, member);
                    item := item^.Next;
                end;
            end else begin
                index := 0;
                while (index < SequenceLength(value)) and success do begin
                    member := SequenceItem(session.Arena^, value, index);
                    success := ConvertTypeValue(session, name, false, member) and AppendValue(session.Arena^, converted, member);
                    ReleaseValue(session.Arena^, member);
                    inc(index);
                end;
            end;
            if not success then begin
                ReleaseValue(session.Arena^, converted);
                exit(false);
            end;
        end;
        if converted = nil then exit(false);
        ReleaseValue(session.Arena^, value);
        value := converted;
        exit(true);
    end;
    if ParseParameterType(name, valueType) then exit(ConvertScriptValue(session, valueType, value));
    if IsStreamType(name) then exit((value = nil) or StreamTypeMatches(name, value));
    definition := FindRuntimeType(session, name);
    if definition <> nil then begin
        if definition^.Tag.IsEnum then begin
            if EnumNumber(definition, value, number) then begin
                converted := NewEnumValue(session.Arena^, definition, number);
                if converted = nil then exit(false);
                ReleaseValue(session.Arena^, value);
                value := converted;
                exit(true);
            end;
        end else if (value = nil) or IsTypeInstance(value, definition) then exit(true);
    end;
    WriteError(session, 'Ash: value cannot be converted to the requested class or enum.');
    ConvertTypeValue := false;
end;

function TypeConversionScore(var session : TAshSession; context : PAshTypeDefinition; field : PAshTypeField; value : PAshValue) : sint32;
var
    valueType  : TAshParameterType;
    definition : PAshTypeDefinition;
    kind       : TAshIntegerKind;
    bits       : uint64;
    number     : sint64;
    fraction   : TAshDecimal;

begin
    if field^.IsArray then begin
        if value = nil then exit(1);
        if value^.Kind = avBytes then begin
            if ParseParameterType(field^.TypeName, valueType) and (valueType = aptByte) then exit(4);
            exit(1);
        end;
        if value^.Kind = avArray then exit(3);
        exit(1);
    end;
    if ParseParameterType(field^.TypeName, valueType) then begin
        if valueType = aptAny then exit(1);
        if value = nil then exit(1);
        if ParameterIntegerKind(valueType, kind) then begin
            if not IntegerBits(value, kind, bits) then exit(-1);
            if (value^.Kind = avInteger) and (value^.IntegerKind = kind) and (value^.TypeTag = nil) then exit(4);
            if (value^.Kind = avUnsigned) and (kind = aikUInt64) then exit(4);
            exit(2);
        end;
        case valueType of
            aptString: if value^.Kind = avText then exit(4) else exit(1);
            aptBoolean: if value^.Kind = avBoolean then exit(4) else exit(1);
            aptDecimal: begin
                if value^.Kind = avDecimal then exit(4);
                if NumericValue(value, fraction) or ((value^.Kind = avText) and ParseDecimal(value^.Text, fraction)) then exit(2);
            end;
            aptHashtable: if value^.Kind = avHashtable then exit(4);
            aptPSCustomObject: if value^.Kind = avObject then exit(4) else if value^.Kind = avHashtable then exit(2);
            aptReference: if value^.Kind = avReference then exit(4);
        end;
        exit(-1);
    end;
    if IsStreamType(field^.TypeName) then begin
        if value = nil then exit(1);
        if StreamTypeMatches(field^.TypeName, value) then exit(3);
        exit(-1);
    end;
    definition := FindRelatedType(session, context, field^.TypeName);
    if definition = nil then exit(-1);
    if IsTypeInstance(value, definition) then begin
        if value^.TypeTag = @definition^.Tag then exit(4);
        exit(3);
    end;
    if definition^.Tag.IsEnum then begin
        if EnumNumber(definition, value, number) then exit(2);
    end else if value = nil then exit(1);
    TypeConversionScore := -1;
end;

function MatchingSignature(first, second : PAshTypeMethod) : Boolean;
var
    left  : PAshTypeField;
    right : PAshTypeField;

begin
    if first^.Count <> second^.Count then exit(false);
    left := first^.Parameters;
    right := second^.Parameters;
    while left <> nil do begin
        if not SameName(left^.TypeName, right^.TypeName) or (left^.IsArray <> right^.IsArray) then exit(false);
        left := left^.Next;
        right := right^.Next;
    end;
    MatchingSignature := true;
end;

function SelectClassMethod(var session : TAshSession; definition : PAshTypeDefinition; name : PChar; var arguments : TAshMethodArguments; count : uint32; isStatic, constructorMethod : Boolean; var declaringType : PAshTypeDefinition; var ambiguous : Boolean) : PAshTypeMethod;
var
    method     : PAshTypeMethod;
    best       : PAshTypeMethod;
    field      : PAshTypeField;
    index      : uint32;
    score      : sint32;
    fieldScore : sint32;
    bestScore  : sint32;

begin
    best := nil;
    bestScore := -1;
    declaringType := nil;
    ambiguous := false;
    while definition <> nil do begin
        method := definition^.Methods;
        while method <> nil do begin
            if (method^.IsStatic = isStatic) and (method^.ConstructorMethod = constructorMethod) and (method^.Count = count) and
               (constructorMethod or SameName(method^.Name, name)) then begin
                score := 0;
                field := method^.Parameters;
                for index := 0 to count do begin
                    if index = count then break;
                    fieldScore := TypeConversionScore(session, definition, field, arguments[index]);
                    if fieldScore < 0 then begin
                        score := -1;
                        break;
                    end;
                    inc(score, fieldScore);
                    field := field^.Next;
                end;
                if score >= 0 then begin
                    if score > bestScore then begin
                        best := method;
                        bestScore := score;
                        declaringType := definition;
                        ambiguous := false;
                    end else if (score = bestScore) and not MatchingSignature(best, method) then ambiguous := true;
                end;
            end;
            method := method^.Next;
        end;
        if constructorMethod then break;
        definition := definition^.BaseType;
    end;
    if ambiguous then exit(nil);
    SelectClassMethod := best;
end;

function ConstructLevel(var session : TAshSession; definition : PAshTypeDefinition; receiver : PAshValue; var arguments : TAshMethodArguments; count : uint32) : Boolean; forward;
function InitializeClass(var session : TAshSession; definition : PAshTypeDefinition) : Boolean; forward;

function ClassParentScope(var session : TAshSession; definition : PAshTypeDefinition) : PAshScope;
begin
    if (definition^.Owner <> nil) and (definition^.Owner^.PrivateScope <> nil) then exit(PAshScope(definition^.Owner^.PrivateScope));
    ClassParentScope := RootScope(session.Scope);
end;

function DefaultFieldValue(var session : TAshSession; field : PAshTypeField; var value : PAshValue) : Boolean;
var
    valueType  : TAshParameterType;
    kind       : TAshIntegerKind;
    definition : PAshTypeDefinition;

begin
    value := nil;
    if field^.Initializer <> nil then begin
        if not EvaluateExpression(session, field^.Initializer, value) then exit(false);
        exit(ConvertTypeValue(session, field^.TypeName, field^.IsArray, value));
    end;
    if field^.IsArray then exit(true);
    if ParseParameterType(field^.TypeName, valueType) then begin
        if ParameterIntegerKind(valueType, kind) or (valueType in [aptBoolean, aptDecimal]) then
            exit(ConvertScriptValue(session, valueType, value));
        exit(true);
    end;
    definition := FindRuntimeType(session, field^.TypeName);
    if definition = nil then begin
        WriteError(session, 'Ash: unknown class property type.');
        exit(false);
    end;
    if definition^.Tag.IsEnum then begin
        value := NewEnumValue(session.Arena^, definition, 0);
        exit(value <> nil);
    end;
    DefaultFieldValue := true;
end;

function InitializeClassFields(var session : TAshSession; definition : PAshTypeDefinition; receiver : PAshValue; isStatic : Boolean) : Boolean;
var
    field         : PAshTypeField;
    value         : PAshValue;
    previousScope : PAshScope;
    frame         : TAshClassInvocation;
    success       : Boolean;

begin
    previousScope := session.Scope;
    if not PushScopeFrom(session, ClassParentScope(session, definition), false, nil) then exit(false);
    frame.Parent := session.ClassInvocation;
    frame.Scope := session.Scope;
    frame.DeclaringType := definition;
    frame.ReturnValue := nil;
    frame.HasReturn := false;
    frame.ReturnedValue := false;
    session.ClassInvocation := @frame;
    success := isStatic or StoreVariable(session, '$this', receiver);
    field := definition^.Fields;
    while (field <> nil) and success do begin
        if field^.IsStatic = isStatic then begin
            success := DefaultFieldValue(session, field, value);
            if success then success := AddProperty(session.Arena^, receiver, field^.Name, value, not field^.Hidden);
            ReleaseValue(session.Arena^, value);
        end;
        field := field^.Next;
    end;
    session.ClassInvocation := frame.Parent;
    ReleaseValue(session.Arena^, frame.ReturnValue);
    PopScope(session);
    session.Scope := previousScope;
    InitializeClassFields := success;
end;

function InvokeClassBody(var session : TAshSession; definition : PAshTypeDefinition; method : PAshTypeMethod; receiver : PAshValue; var arguments : TAshMethodArguments; var value : PAshValue) : Boolean;
var
    frame          : TAshClassInvocation;
    previousScope  : PAshScope;
    previousResult : PAshValue;
    previousInput  : PAshValue;
    previousObject : PAshValue;
    previousFlow   : TAshFlow;
    previousLoop   : uint32;
    previousCapture : Boolean;
    scratch        : PAshValue;
    parameter      : PAshTypeField;
    converted      : PAshValue;
    index          : uint32;
    baseArguments  : TAshMethodArguments;
    baseCount      : uint32;
    lexer          : TAshLexer;
    success        : Boolean;

begin
    value := nil;
    scratch := NewArray(session.Arena^);
    if scratch = nil then exit(false);
    previousScope := session.Scope;
    if not PushScopeFrom(session, ClassParentScope(session, definition), false, nil) then begin
        ReleaseValue(session.Arena^, scratch);
        exit(false);
    end;
    frame.Parent := session.ClassInvocation;
    frame.Scope := session.Scope;
    frame.DeclaringType := definition;
    frame.ReturnValue := nil;
    frame.HasReturn := false;
    frame.ReturnedValue := false;
    session.ClassInvocation := @frame;
    previousResult := session.Results;
    previousInput := session.PipelineInput;
    previousObject := session.CurrentObject;
    previousFlow := session.Flow;
    previousLoop := session.LoopDepth;
    previousCapture := session.Capturing;
    session.Results := scratch;
    session.PipelineInput := nil;
    session.CurrentObject := nil;
    session.Flow := afNone;
    session.LoopDepth := 0;
    session.Capturing := true;
    success := method^.IsStatic or StoreVariable(session, '$this', receiver);
    parameter := method^.Parameters;
    index := 0;
    while (parameter <> nil) and success do begin
        converted := RetainValue(arguments[index]);
        success := ConvertTypeValue(session, parameter^.TypeName, parameter^.IsArray, converted);
        if success then success := StoreVariable(session, parameter^.Name, converted);
        ReleaseValue(session.Arena^, converted);
        parameter := parameter^.Next;
        inc(index);
    end;
    if success and method^.ConstructorMethod and not method^.IsStatic then begin
        baseCount := 0;
        for index := 0 to High(baseArguments) do baseArguments[index] := nil;
        if method^.BaseCall <> nil then begin
            InitLexer(lexer, method^.BaseCall, TextLength(method^.BaseCall));
            success := (definition^.BaseType <> nil) and ReadMethodArguments(session, lexer, baseArguments, baseCount);
        end;
        if success and (definition^.BaseType <> nil) then success := ConstructLevel(session, definition^.BaseType, receiver, baseArguments, baseCount);
        for index := 0 to High(baseArguments) do ReleaseValue(session.Arena^, baseArguments[index]);
        if success then success := InitializeClassFields(session, definition, receiver, false);
    end;
    if success then success := ExecuteSource(session, method^.Body, TextLength(method^.Body));
    if success then begin
        if method^.ConstructorMethod or SameName(method^.ReturnType, 'void') then begin
            if frame.ReturnedValue then begin
                WriteError(session, 'Ash: void methods and constructors cannot return a value.');
                success := false;
            end;
        end else if not frame.HasReturn then begin
            WriteError(session, 'Ash: class method requires a return value.');
            success := false;
        end else begin
            value := RetainValue(frame.ReturnValue);
            success := ConvertTypeValue(session, method^.ReturnType, method^.ReturnArray, value);
        end;
    end;
    if not success then begin
        ReleaseValue(session.Arena^, value);
        value := nil;
    end;
    ReleaseValue(session.Arena^, frame.ReturnValue);
    session.Results := previousResult;
    session.PipelineInput := previousInput;
    session.CurrentObject := previousObject;
    session.Flow := previousFlow;
    session.LoopDepth := previousLoop;
    session.Capturing := previousCapture;
    session.ClassInvocation := frame.Parent;
    PopScope(session);
    session.Scope := previousScope;
    ReleaseValue(session.Arena^, scratch);
    InvokeClassBody := success;
end;

function ConstructLevel(var session : TAshSession; definition : PAshTypeDefinition; receiver : PAshValue; var arguments : TAshMethodArguments; count : uint32) : Boolean;
var
    method    : PAshTypeMethod;
    declaring : PAshTypeDefinition;
    ambiguous : Boolean;
    value     : PAshValue;

begin
    method := SelectClassMethod(session, definition, definition^.Tag.Name, arguments, count, false, true, declaring, ambiguous);
    if method <> nil then begin
        ConstructLevel := InvokeClassBody(session, definition, method, receiver, arguments, value);
        ReleaseValue(session.Arena^, value);
        exit;
    end;
    if not ambiguous and (count = 0) then begin
        method := definition^.Methods;
        while method <> nil do begin
            if method^.ConstructorMethod and not method^.IsStatic then break;
            method := method^.Next;
        end;
        if method = nil then begin
            if (definition^.BaseType <> nil) and not ConstructLevel(session, definition^.BaseType, receiver, arguments, 0) then exit(false);
            exit(InitializeClassFields(session, definition, receiver, false));
        end;
    end;
    WriteError(session, 'Ash: no unambiguous class constructor accepts those arguments.');
    ConstructLevel := false;
end;

function InitializeClass(var session : TAshSession; definition : PAshTypeDefinition) : Boolean;
var
    method    : PAshTypeMethod;
    arguments : TAshMethodArguments;
    value     : PAshValue;
    success   : Boolean;

begin
    if definition^.Tag.IsEnum or (definition^.InitState in [1, 2]) then exit(true);
    if definition^.InitState = 3 then exit(false);
    definition^.InitState := 1;
    success := (definition^.BaseType = nil) or InitializeClass(session, definition^.BaseType);
    if success then begin
        definition^.StaticValues := NewObject(session.Arena^);
        success := (definition^.StaticValues <> nil) and InitializeClassFields(session, definition, definition^.StaticValues, true);
    end;
    method := definition^.Methods;
    while (method <> nil) and success do begin
        if method^.ConstructorMethod and method^.IsStatic then begin
            success := InvokeClassBody(session, definition, method, nil, arguments, value);
            ReleaseValue(session.Arena^, value);
            break;
        end;
        method := method^.Next;
    end;
    if success then definition^.InitState := 2 else definition^.InitState := 3;
    InitializeClass := success;
end;

function InvokeClassMember(var session : TAshSession; definition : PAshTypeDefinition; receiver : PAshValue; name : PChar; var arguments : TAshMethodArguments; count : uint32; isStatic : Boolean; var value : PAshValue) : Boolean;
var
    method    : PAshTypeMethod;
    declaring : PAshTypeDefinition;
    ambiguous : Boolean;
    methodError : PChar;

begin
    value := nil;
    if definition^.Tag.IsEnum or not InitializeClass(session, definition) then exit(false);
    if isStatic and SameName(name, 'new') then begin
        value := NewObject(session.Arena^);
        if value = nil then exit(false);
        value^.TypeTag := @definition^.Tag;
        if ConstructLevel(session, definition, value, arguments, count) then exit(true);
        ReleaseValue(session.Arena^, value);
        value := nil;
        exit(false);
    end;
    method := SelectClassMethod(session, definition, name, arguments, count, isStatic, false, declaring, ambiguous);
    if method = nil then begin
        if not ambiguous and not isStatic then exit(InvokeValueMethod(session.Arena^, receiver, name, arguments, count, value, methodError));
        exit(false);
    end;
    InvokeClassMember := InvokeClassBody(session, declaring, method, receiver, arguments, value);
end;

function ReadStaticMember(var session : TAshSession; definition : PAshTypeDefinition; name : PChar; var value : PAshValue) : Boolean;
var
    field     : PAshTypeField;
    declaring : PAshTypeDefinition;
    member    : PAshProperty;

begin
    value := nil;
    if definition^.Tag.IsEnum then begin
        member := FindProperty(definition^.EnumValues, name);
        if member = nil then exit(false);
        value := NewEnumValue(session.Arena^, definition, member^.Value^.Number);
        exit(value <> nil);
    end;
    if not InitializeClass(session, definition) then exit(false);
    field := FindTypeField(definition, name, true, declaring);
    if field = nil then exit(false);
    member := FindProperty(declaring^.StaticValues, name);
    if member = nil then exit(false);
    value := RetainValue(member^.Value);
    ReadStaticMember := true;
end;

function ConvertClassField(var session : TAshSession; declaring : PAshTypeDefinition; field : PAshTypeField; var value : PAshValue) : Boolean;
var
    frame : TAshClassInvocation;

begin
    frame.Parent := session.ClassInvocation;
    frame.Scope := nil;
    frame.DeclaringType := declaring;
    frame.ReturnValue := nil;
    frame.HasReturn := false;
    frame.ReturnedValue := false;
    session.ClassInvocation := @frame;
    ConvertClassField := ConvertTypeValue(session, field^.TypeName, field^.IsArray, value);
    session.ClassInvocation := frame.Parent;
end;

function StoreClassField(var session : TAshSession; receiver : PAshValue; name : PChar; value : PAshValue) : Boolean;
var
    field     : PAshTypeField;
    declaring : PAshTypeDefinition;
    converted : PAshValue;

begin
    field := FindTypeField(PAshTypeDefinition(receiver^.TypeTag^.Definition), name, false, declaring);
    if field = nil then exit(SetProperty(session.Arena^, receiver, name, value));
    converted := RetainValue(value);
    StoreClassField := ConvertClassField(session, declaring, field, converted) and SetProperty(session.Arena^, receiver, name, converted);
    ReleaseValue(session.Arena^, converted);
end;

function AssignObjectProperty(var session : TAshSession; receiver : PAshValue; name : PChar; value : PAshValue) : Boolean;
begin
    if (receiver = nil) or not (receiver^.Kind in [avObject, avHashtable]) then exit(false);
    if receiver^.TypeTag <> nil then exit(StoreClassField(session, receiver, name, value));
    if FindProperty(receiver, name) <> nil then exit(SetProperty(session.Arena^, receiver, name, value));
    AssignObjectProperty := not ContainsReference(value, receiver, 0) and AddProperty(session.Arena^, receiver, name, value, true);
end;

function ConstructObject(var session : TAshSession; name : PChar; arguments : PAshValue; var value : PAshValue) : Boolean;
var
    definition : PAshTypeDefinition;
    members    : TAshMethodArguments;
    count      : uint32;
    index      : uint32;
    arrayLength : uint64;
    valueType  : TAshParameterType;
    success    : Boolean;

begin
    value := nil;
    count := SequenceLength(arguments);
    if count > Length(members) then exit(false);
    for index := 0 to High(members) do members[index] := nil;
    index := 0;
    while index < count do begin
        members[index] := SequenceItem(session.Arena^, arguments, index);
        inc(index);
    end;
    definition := FindRuntimeType(session, name);
    success := false;
    if definition <> nil then success := InvokeClassMember(session, definition, nil, 'new', members, count, true, value)
    else if IsStreamType(name) then success := StreamStatic(session.Arena^, session.Host, name, 'new', members, count, value)
    else if SameName(name, 'PSObject') or SameName(name, 'System.Management.Automation.PSObject') or
            SameName(name, 'PSCustomObject') or SameName(name, 'System.Management.Automation.PSCustomObject') or
            SameName(name, 'Object') or SameName(name, 'System.Object') then begin
        if count = 0 then value := NewObject(session.Arena^)
        else if (count = 1) and (members[0] <> nil) and (members[0]^.Kind = avHashtable) then value := ObjectFromHashtable(session.Arena^, members[0]);
        success := value <> nil;
    end else if SameName(name, 'Hashtable') or SameName(name, 'System.Collections.Hashtable') then begin
        if count = 0 then value := NewHashtable(session.Arena^);
        success := value <> nil;
    end else if SameName(name, 'Byte[]') or SameName(name, 'System.Byte[]') then
        success := InvokeStaticMethod(session.Arena^, 'Byte[]', 'new', members, count, value)
    else if SameName(name, 'Object[]') or SameName(name, 'System.Object[]') then begin
        if (count = 1) and IntegerBits(members[0], aikUInt32, arrayLength) then begin
            value := NewArray(session.Arena^);
            success := value <> nil;
            while (arrayLength > 0) and success do begin
                success := AppendValue(session.Arena^, value, nil);
                dec(arrayLength);
            end;
        end;
    end else if (count <= 1) and ParseParameterType(name, valueType) then begin
        value := RetainValue(members[0]);
        success := ConvertScriptValue(session, valueType, value) and (value <> nil);
    end;
    for index := 0 to High(members) do ReleaseValue(session.Arena^, members[index]);
    if not success then begin
        ReleaseValue(session.Arena^, value);
        value := nil;
    end;
    ConstructObject := success;
end;

function StoreStaticMember(var session : TAshSession; target : PChar; value : PAshValue) : Boolean;
var
    boundary   : uint32;
    typeName   : PChar;
    definition : PAshTypeDefinition;
    declaring  : PAshTypeDefinition;
    field      : PAshTypeField;
    converted  : PAshValue;
    name       : PChar;

begin
    boundary := 1;
    while not (target[boundary] in [#0, ']']) do inc(boundary);
    if target[boundary] <> ']' then exit(false);
    typeName := CopySpan(session.Arena^, @target[1], boundary - 1);
    if typeName = nil then exit(false);
    definition := FindRuntimeType(session, typeName);
    ArenaFree(session.Arena^, typeName);
    if (definition = nil) or definition^.Tag.IsEnum then begin
        WriteError(session, 'Ash: static assignment requires a class property.');
        exit(false);
    end;
    if not InitializeClass(session, definition) then exit(false);
    name := @target[boundary + 3];
    field := FindTypeField(definition, name, true, declaring);
    if field = nil then begin
        WriteError(session, 'Ash: static class property was not found.');
        exit(false);
    end;
    converted := RetainValue(value);
    StoreStaticMember := ConvertClassField(session, declaring, field, converted) and SetProperty(session.Arena^, declaring^.StaticValues, name, converted);
    ReleaseValue(session.Arena^, converted);
end;

function ConvertParameterValue(var session : TAshSession; parameter : PAshParameter; var value : PAshValue) : Boolean;
var
    converted : PAshValue;
    member    : PAshValue;
    item      : PAshValueItem;
    index     : uint32;
    valid     : Boolean;

begin
    if parameter^.ValueType = aptNamed then exit(ConvertTypeValue(session, parameter^.NamedType, parameter^.IsArray or (parameter^.Kind = apkRemaining), value));
    if not parameter^.IsArray and (parameter^.Kind <> apkRemaining) then exit(ConvertScriptValue(session, parameter^.ValueType, value));
    if value = nil then exit(true);
    if parameter^.IsArray and (parameter^.ValueType = aptByte) then begin
        converted := ByteArrayFromValue(session.Arena^, value);
        if converted = nil then exit(false);
        ReleaseValue(session.Arena^, value);
        value := converted;
        exit(true);
    end;
    converted := NewArray(session.Arena^);
    if converted = nil then exit(false);
    valid := true;
    if value^.Kind = avArray then begin
        item := value^.First;
        while (item <> nil) and valid do begin
            member := RetainValue(item^.Value);
            valid := ConvertScriptValue(session, parameter^.ValueType, member);
            if valid then valid := AppendValue(session.Arena^, converted, member);
            ReleaseValue(session.Arena^, member);
            item := item^.Next;
        end;
    end else if value^.Kind = avBytes then begin
        index := 0;
        while (index < value^.ByteCount) and valid do begin
            member := SequenceItem(session.Arena^, value, index);
            valid := (member <> nil) and ConvertScriptValue(session, parameter^.ValueType, member);
            if valid then valid := AppendValue(session.Arena^, converted, member);
            ReleaseValue(session.Arena^, member);
            inc(index);
        end;
    end else begin
        member := RetainValue(value);
        valid := ConvertScriptValue(session, parameter^.ValueType, member);
        if valid then valid := AppendValue(session.Arena^, converted, member);
        ReleaseValue(session.Arena^, member);
    end;
    if valid then begin
        ReleaseValue(session.Arena^, value);
        value := converted;
    end else ReleaseValue(session.Arena^, converted);
    ConvertParameterValue := valid;
end;

function ValidateParameterMember(rule : PAshProperty; value : PAshValue) : Boolean;
var
    item   : PAshValueItem;
    number : sint64;
    digits : array[0..20] of char;
    other  : array[0..20] of char;
    fraction : TAshDecimal;
    minimum  : TAshDecimal;
    maximum  : TAshDecimal;

begin
    if SameName(rule^.Name, 'ValidateNotNull') then exit(value <> nil);
    if SameName(rule^.Name, 'ValidateNotNullOrEmpty') then begin
        if value = nil then exit(false);
        if value^.Kind = avText then exit(value^.Text^ <> #0);
        if value^.Kind in [avArray, avBytes] then exit(SequenceLength(value) <> 0);
        exit(true);
    end;
    if SameName(rule^.Name, 'ValidateSet') then begin
        item := rule^.Value^.First;
        while item <> nil do begin
            if SameName(ValueText(value, @digits[0]), ValueText(item^.Value, @other[0])) then exit(true);
            item := item^.Next;
        end;
        exit(false);
    end;
    if value = nil then exit(false);
    if SameName(rule^.Name, 'ValidateLength') then number := TextLength(ValueText(value, @digits[0]))
    else if SameName(rule^.Name, 'ValidateCount') then begin
        number := SequenceLength(value);
    end else begin
        if not NumericValue(value, fraction) and not ParseDecimal(ValueText(value, @digits[0]), fraction) then exit(false);
        if not NumericValue(ArrayItem(rule^.Value, 0), minimum) or not NumericValue(ArrayItem(rule^.Value, 1), maximum) then exit(false);
        exit((CompareDecimal(fraction, minimum) >= 0) and (CompareDecimal(fraction, maximum) <= 0));
    end;
    ValidateParameterMember := (number >= ArrayItem(rule^.Value, 0)^.Number) and (number <= ArrayItem(rule^.Value, 1)^.Number);
end;

function ValidateParameter(var session : TAshSession; parameter : PAshParameter; value : PAshValue) : Boolean;
var
    rule  : PAshProperty;
    item  : PAshValueItem;
    valid : Boolean;
    index : uint32;
    member : PAshValue;

begin
    if parameter^.Validations = nil then exit(true);
    rule := parameter^.Validations^.Properties;
    while rule <> nil do begin
        if (value <> nil) and (value^.Kind = avBytes) and not SameName(rule^.Name, 'ValidateCount') then begin
            valid := true;
            if SameName(rule^.Name, 'ValidateNotNullOrEmpty') then valid := value^.ByteCount <> 0;
            index := 0;
            while valid and (index < value^.ByteCount) do begin
                member := NewTypedInteger(session.Arena^, value^.Bytes[index], aikByte);
                valid := (member <> nil) and ValidateParameterMember(rule, member);
                ReleaseValue(session.Arena^, member);
                inc(index);
            end;
        end else if (value <> nil) and (value^.Kind = avArray) and not SameName(rule^.Name, 'ValidateCount') then begin
            valid := true;
            if SameName(rule^.Name, 'ValidateNotNullOrEmpty') then valid := value^.Count <> 0;
            item := value^.First;
            while (item <> nil) and valid do begin
                valid := ValidateParameterMember(rule, item^.Value);
                item := item^.Next;
            end;
        end else valid := ValidateParameterMember(rule, value);
        if not valid then begin
            WriteError(session, 'Ash: parameter value failed validation.');
            exit(false);
        end;
        rule := rule^.Next;
    end;
    ValidateParameter := true;
end;

function CollectParameterValue(var session : TAshSession; parameter : PAshParameter; arguments : PAshArgument; var value : PAshValue) : Boolean;
var
    argument : PAshArgument;
    item     : PAshArgument;
    member   : PAshValue;
    valid    : Boolean;
    count    : uint32;

begin
    argument := BoundArgument(arguments, parameter^.Name);
    value := nil;
    if argument = nil then exit(true);
    if parameter^.Kind = apkSwitch then begin
        value := NewBoolean(session.Arena^, CommonSwitchEnabled(argument));
        exit(value <> nil);
    end;
    if not (parameter^.Kind in [apkList, apkRemaining]) then exit(ScriptArgumentValue(session, argument, value));
    count := 0;
    item := arguments;
    while item <> nil do begin
        if (item^.Binding = parameter) and not item^.NamedToken then inc(count);
        item := item^.Next;
    end;
    if count = 1 then exit(ScriptArgumentValue(session, argument, value));
    value := NewArray(session.Arena^);
    if value = nil then exit(false);
    valid := true;
    while (arguments <> nil) and valid do begin
        if (arguments^.Binding = parameter) and not arguments^.NamedToken then begin
            valid := ScriptArgumentValue(session, arguments, member);
            if valid then valid := AppendValue(session.Arena^, value, member);
            ReleaseValue(session.Arena^, member);
        end;
        arguments := arguments^.Next;
    end;
    CollectParameterValue := valid;
end;

function CheckMandatoryValue(var session : TAshSession; rule : PAshParameterRule; value : PAshValue) : Boolean;
begin
    if (rule = nil) or not rule^.Mandatory then exit(true);
    if (value = nil) or ((value^.Kind = avText) and (value^.Text^ = #0)) or
        ((value^.Kind in [avArray, avBytes]) and (SequenceLength(value) = 0)) then begin
        WriteError(session, 'Ash: a mandatory parameter cannot be null or empty.');
        exit(false);
    end;
    CheckMandatoryValue := true;
end;

function BindScriptVariables(var session : TAshSession; command : PAshCommand; arguments : PAshArgument; setName : PChar; bound, defaults : PAshValue) : Boolean;
var
    parameter : PAshParameter;
    argument  : PAshArgument;
    position  : sint32;
    name      : PChar;
    value     : PAshValue;
    remaining : PAshValue;
    success   : Boolean;

begin
    BindScriptVariables := false;
    remaining := NewArray(session.Arena^);
    if remaining = nil then exit;
    success := true;
    argument := arguments;
    while (argument <> nil) and success do begin
        if argument^.Binding = nil then begin
            success := ScriptArgumentValue(session, argument, value);
            if success then success := AppendValue(session.Arena^, remaining, value);
            ReleaseValue(session.Arena^, value);
        end;
        argument := argument^.Next;
    end;
    if success then success := StoreVariable(session, '$args', remaining);
    ReleaseValue(session.Arena^, remaining);
    if not success then exit;
    position := 0;
    repeat
        parameter := command^.Parameters;
        while (parameter <> nil) and (parameter^.DeclarationOrder <> position) do parameter := parameter^.Next;
        if parameter = nil then break;
        name := CopySpan(session.Arena^, parameter^.Name, TextLength(parameter^.Name));
        if name = nil then exit;
        name[0] := '$';
        success := CanAssign(session, name);
        value := nil;
        if success then begin
            argument := BoundArgument(arguments, parameter^.Name);
            if argument <> nil then success := CollectParameterValue(session, parameter, arguments, value)
            else if parameter^.DefaultExpression <> nil then success := EvaluateExpression(session, parameter^.DefaultExpression, value);
        end;
        if success and (argument <> nil) then success := CheckMandatoryValue(session, ParameterRule(parameter, setName), value);
        if success then success := ConvertParameterValue(session, parameter, value);
        if success and (argument <> nil) then success := ValidateParameter(session, parameter, value);
        if success then success := StoreVariable(session, name, value);
        if success and (bound <> nil) and (argument <> nil) then success := SetProperty(session.Arena^, bound, @parameter^.Name[1], value);
        if success and (defaults <> nil) and (argument = nil) then success := SetProperty(session.Arena^, defaults, @parameter^.Name[1], value);
        ReleaseValue(session.Arena^, value);
        ArenaFree(session.Arena^, name);
        if not success then exit;
        inc(position);
    until false;
    if bound <> nil then begin
        parameter := command^.Parameters;
        while parameter <> nil do begin
            if parameter^.DeclarationOrder < 0 then begin
                argument := BoundArgument(arguments, parameter^.Name);
                if argument <> nil then begin
                    if parameter^.Kind = apkSwitch then value := NewBoolean(session.Arena^, CommonSwitchEnabled(argument))
                    else value := NewText(session.Arena^, argument^.Value);
                    success := (value <> nil) and SetProperty(session.Arena^, bound, @parameter^.Name[1], value);
                    ReleaseValue(session.Arena^, value);
                    if not success then exit;
                end;
            end;
            parameter := parameter^.Next;
        end;
    end;
    BindScriptVariables := true;
end;

function BindPipelineRecord(var session : TAshSession; command : PAshCommand; arguments : PAshArgument; setName : PChar; recordValue, bound, defaults : PAshValue) : Boolean;
var
    parameter : PAshParameter;
    rule      : PAshParameterRule;
    value     : PAshValue;
    name      : PChar;
    success   : Boolean;
    matched   : Boolean;
    member    : PAshProperty;

begin
    parameter := command^.Parameters;
    while parameter <> nil do begin
        rule := ParameterRule(parameter, setName);
        if (rule <> nil) and (rule^.FromPipeline or rule^.FromProperty) and (BoundArgument(arguments, parameter^.Name) = nil) then begin
            matched := PipelineParameterValue(session, parameter, rule, recordValue, value);
            if not matched and rule^.Mandatory then begin
                WriteError(session, 'Ash: pipeline record could not bind a mandatory parameter.');
                exit(false);
            end;
            if matched then begin
                value := RetainValue(value);
                success := CheckMandatoryValue(session, rule, value);
                if success then success := ConvertParameterValue(session, parameter, value);
                if success then success := ValidateParameter(session, parameter, value);
            end else begin
                member := FindProperty(defaults, @parameter^.Name[1]);
                value := nil;
                if member <> nil then value := RetainValue(member^.Value);
                success := true;
            end;
            name := CopySpan(session.Arena^, parameter^.Name, TextLength(parameter^.Name));
            if name = nil then success := false
            else begin
                name[0] := '$';
                if success then success := StoreVariable(session, name, value);
                ArenaFree(session.Arena^, name);
            end;
            if success and matched then success := SetProperty(session.Arena^, bound, @parameter^.Name[1], value);
            ReleaseValue(session.Arena^, value);
            if not success then exit(false);
        end;
        parameter := parameter^.Next;
    end;
    BindPipelineRecord := true;
end;

function ExecuteBoundScript(var session : TAshSession; command : PAshCommand; arguments : PAshArgument; setName, body : PChar) : Boolean;
var
    bound          : PAshValue;
    defaults       : PAshValue;
    recordBound    : PAshValue;
    member         : PAshProperty;
    cmdlet         : PAshValue;
    input          : PAshValue;
    previousObject : PAshValue;
    item           : PAshValueItem;
    success        : Boolean;

begin
    bound := NewHashtable(session.Arena^);
    defaults := NewHashtable(session.Arena^);
    cmdlet := NewObject(session.Arena^);
    success := (bound <> nil) and (defaults <> nil) and (cmdlet <> nil);
    input := session.PipelineInput;
    previousObject := session.CurrentObject;
    session.PipelineInput := nil;
    if success then success := AddTextProperty(session.Arena^, cmdlet, 'ParameterSetName', setName, true);
    if success then success := StoreVariable(session, '$PSBoundParameters', bound);
    if success then success := StoreVariable(session, '$PSCmdlet', cmdlet);
    if success and command^.Advanced and (session.Diagnostics <> nil) then session.Diagnostics^.CmdletObject := cmdlet;
    if success then success := BindScriptVariables(session, command, arguments, setName, bound, defaults);
    if success and command^.NamedBlocks and (command^.BeginLength <> 0) then
        success := ExecuteSource(session, @body[command^.BeginOffset], command^.BeginLength);
    if success and (session.Flow = afNone) then begin
        if input <> nil then begin
            item := input^.First;
            while (item <> nil) and success and (session.Flow = afNone) do begin
                session.CurrentObject := item^.Value;
                recordBound := NewHashtable(session.Arena^);
                success := recordBound <> nil;
                member := bound^.Properties;
                while (member <> nil) and success do begin
                    success := SetProperty(session.Arena^, recordBound, member^.Name, member^.Value);
                    member := member^.Next;
                end;
                if success then success := BindPipelineRecord(session, command, arguments, setName, item^.Value, recordBound, defaults);
                if success then success := StoreVariable(session, '$PSBoundParameters', recordBound);
                if success and command^.HasProcess then success := ExecuteSource(session, @body[command^.ProcessOffset], command^.ProcessLength);
                if session.Flow = afReturn then session.Flow := afNone;
                ReleaseValue(session.Arena^, recordBound);
                item := item^.Next;
            end;
        end else if command^.HasProcess then begin
            success := ExecuteSource(session, @body[command^.ProcessOffset], command^.ProcessLength);
            if session.Flow = afReturn then session.Flow := afNone;
        end;
    end;
    session.CurrentObject := previousObject;
    if success and (session.Flow = afNone) then begin
        if not command^.NamedBlocks then success := ExecuteSource(session, body, command^.BodyLength)
        else if command^.EndLength <> 0 then success := ExecuteSource(session, @body[command^.EndOffset], command^.EndLength);
    end;
    session.CurrentObject := previousObject;
    session.PipelineInput := input;
    if session.Diagnostics <> nil then session.Diagnostics^.CmdletObject := nil;
    ReleaseValue(session.Arena^, bound);
    ReleaseValue(session.Arena^, defaults);
    ReleaseValue(session.Arena^, cmdlet);
    ExecuteBoundScript := success;
end;

function ApplyScriptConfirmationPreferences(var session : TAshSession) : Boolean;
var
    frame       : PAshDiagnosticFrame;
    value       : PAshValue;
    variable    : PAshVariable;
    whatIf      : Boolean;
    confirm     : TAshConfirmImpact;
    localImpact : TAshConfirmImpact;
    digits      : array[0..20] of char;
    success     : Boolean;

begin
    frame := session.Diagnostics;
    if frame = nil then exit(true);
    whatIf := EffectiveWhatIf(session, frame);
    confirm := EffectiveConfirm(session, frame);
    variable := FindVariable(session.Scope, 'WhatIfPreference', true);
    success := true;
    if (frame^.WhatIfMode <> aisInherited) or (whatIf <> ((variable <> nil) and ValueTruthy(variable^.Storage^.ReferencedValue))) then begin
        value := NewBoolean(session.Arena^, whatIf);
        success := (value <> nil) and StoreVariable(session, '$WhatIfPreference', value);
        ReleaseValue(session.Arena^, value);
        if whatIf then frame^.WhatIfMode := aisEnabled else frame^.WhatIfMode := aisDisabled;
    end;
    variable := FindVariable(session.Scope, 'ConfirmPreference', true);
    localImpact := aciHigh;
    if variable <> nil then ParseConfirmImpact(ValueText(variable^.Storage^.ReferencedValue, @digits[0]), localImpact);
    if success and ((frame^.ConfirmMode <> aisInherited) or (confirm <> localImpact)) then begin
        value := NewText(session.Arena^, CONFIRM_NAMES[confirm]);
        success := (value <> nil) and StoreVariable(session, '$ConfirmPreference', value);
        ReleaseValue(session.Arena^, value);
        if confirm = aciNone then frame^.ConfirmMode := aisDisabled
        else if confirm = aciLow then frame^.ConfirmMode := aisEnabled;
    end;
    if success then frame^.PreferenceScope := session.Scope;
    ApplyScriptConfirmationPreferences := success;
end;

function InvokeScript(var session : TAshSession; command : PAshCommand; arguments : PAshArgument; setName : PChar; scriptRoot : Boolean) : Boolean;
var
    body          : PChar;
    length        : uint32;
    success       : Boolean;
    previousScope : PAshScope;
    parentScope   : PAshScope;

begin
    InvokeScript := false;
    length := command^.BodyLength;
    body := CopySpan(session.Arena^, @command^.Owner^.Source.Data[command^.BodyOffset], length);
    if body = nil then exit;
    previousScope := session.Scope;
    parentScope := previousScope;
    if command^.Owner^.PrivateScope <> nil then parentScope := PAshScope(command^.Owner^.PrivateScope);
    success := PushScopeFrom(session, parentScope, scriptRoot, nil);
    if success then begin
        success := ApplyScriptConfirmationPreferences(session);
        if success then begin
            if command^.Advanced or command^.NamedBlocks then
                success := ExecuteBoundScript(session, command, arguments, setName, body)
            else begin
                success := BindScriptVariables(session, command, arguments, setName, nil, nil);
                if success then success := ExecuteSource(session, body, length);
            end;
        end;
        if session.Flow = afReturn then session.Flow := afNone;
        if session.Diagnostics <> nil then session.Diagnostics^.PreferenceScope := nil;
        PopScope(session);
        session.Scope := previousScope;
    end;
    ArenaFree(session.Arena^, body);
    InvokeScript := success;
end;

function ExecuteScriptText(var session : TAshSession; source : PChar; length : uint32; arguments : PAshArgument) : Boolean;
var
    ownerModule   : PAshModule;
    command       : PAshCommand;
    success       : Boolean;

begin
    ExecuteScriptText := false;
    ownerModule := CreateModule(session.Arena^, 'Ash.Script');
    if ownerModule = nil then exit;
    ownerModule^.Source.Data := source;
    ownerModule^.Source.Length := length;
    success := ParseScriptCommand(session.Arena^, ownerModule, 'script');
    if not success then WriteError(session, 'Ash: invalid script parameter declaration.');
    if success then begin
        command := ownerModule^.Commands;
        success := InvokeWithBinding(session, command, arguments, true);
    end;
    ownerModule^.Source.Data := nil;
    FreeModule(session.Arena^, ownerModule);
    ExecuteScriptText := success;
end;

function ExecuteScriptFile(var session : TAshSession; source : PChar; length : uint32; argumentData : PChar; argumentLength : uint32) : Boolean;
var
    arguments : PAshArgument;
    tail      : PAshArgument;
    item      : PAshArgument;
    offset    : uint32;
    start     : uint32;
    number    : sint64;
    success   : Boolean;

begin
    ExecuteScriptFile := false;
    arguments := nil;
    tail := nil;
    success := true;
    offset := 0;
    while (offset < argumentLength) and success do begin
        start := offset;
        while (offset < argumentLength) and (argumentData[offset] <> #0) do inc(offset);
        if offset >= argumentLength then begin
            success := false;
            break;
        end;
        item := PAshArgument(ArenaAlloc(session.Arena^, SizeOf(TAshArgument)));
        if item = nil then begin
            success := false;
            break;
        end;
        item^.Value := CopySpan(session.Arena^, @argumentData[start], offset - start);
        if item^.Value = nil then begin
            ArenaFree(session.Arena^, item);
            success := false;
            break;
        end;
        item^.Next := nil;
        item^.IsVariable := false;
        item^.IsInteger := ParseInteger(item^.Value, number);
        item^.IsDecimal := DecimalLiteral(item^.Value, TextLength(item^.Value));
        item^.IsScriptBlock := false;
        item^.IsExpression := false;
        item^.IsSplat := false;
        item^.Expandable := nil;
        item^.Resolved := nil;
        item^.NamedToken := not item^.IsInteger and not item^.IsDecimal and (item^.Value[0] = '-') and (item^.Value[1] <> #0);
        item^.CommaSeparated := false;
        item^.Binding := nil;
        if tail = nil then arguments := item else tail^.Next := item;
        tail := item;
        inc(offset);
    end;
    if success then success := ExpandArguments(session, arguments);
    if success then success := ExecuteScriptText(session, source, length, arguments)
    else WriteError(session, 'Ash: could not prepare script arguments.');
    FreeArguments(session.Arena^, arguments);
    ExecuteScriptFile := success;
end;

function InvokeScriptPath(var session : TAshSession; name : PChar; arguments : PAshArgument) : Boolean;
var
    text : TAshText;

begin
    InvokeScriptPath := false;
    if session.Host.LoadText = nil then exit;
    text.Data := nil;
    text.Length := 0;
    if not session.Host.LoadText(session.Host.Context, name, session.Arena^, text) then begin
        WriteError(session, 'Ash: could not open script file.');
        exit;
    end;
    InvokeScriptPath := ExecuteScriptText(session, text.Data, text.Length, arguments);
    ArenaFree(session.Arena^, text.Data);
end;

function ScopeIncludes(scope : PAshScope; owner : Pointer) : Boolean;
begin
    if owner = nil then exit(true);
    while scope <> nil do begin
        if Pointer(scope) = owner then exit(true);
        scope := scope^.Parent;
    end;
    ScopeIncludes := false;
end;

function FindNestedExport(var session : TAshSession; owner : PAshModule; name : PChar) : PAshCommand;
var
    child   : PAshModule;
    command : PAshCommand;

begin
    child := session.Modules.First;
    while child <> nil do begin
        if child^.NestedOwner = owner then begin
            command := FindModuleCommand(child, name);
            if (command <> nil) and command^.Exported then exit(command);
        end;
        child := child^.Next;
    end;
    FindNestedExport := nil;
end;

function ResolveCommand(var session : TAshSession; name : PChar) : PAshCommand;
var
    ownerModule   : PAshModule;
    command       : PAshCommand;
    moduleScope   : PAshScope;
    moduleCommand : PAshCommand;
    qualified     : Boolean;

begin
    ResolveCommand := QualifiedCommand(session.Modules, name, qualified);
    if qualified then exit;
    ownerModule := session.Modules.First;
    while ownerModule <> nil do begin
        if ScopeIncludes(session.Scope, ownerModule^.ScopeOwner) then begin
            command := FindPublishedCommand(ownerModule, name);
            if (command <> nil) and command^.Exported and command^.Unqualified then begin
                if ResolveCommand = nil then ResolveCommand := command
                else if ResolveCommand^.AliasTarget = nil then begin
                    if command^.AliasTarget <> nil then ResolveCommand := command
                    else if (command^.Handler = nil) and ((ResolveCommand^.Handler <> nil) or
                        (ownerModule^.ScopeDepth > ResolveCommand^.Owner^.ScopeDepth)) then ResolveCommand := command;
                end;
            end;
        end;
        ownerModule := ownerModule^.Next;
    end;
    moduleScope := session.Scope;
    while (moduleScope <> nil) and (moduleScope^.ModuleOwner = nil) do moduleScope := moduleScope^.Parent;
    if moduleScope <> nil then begin
        moduleCommand := FindModuleCommand(moduleScope^.ModuleOwner, name);
        if moduleCommand = nil then moduleCommand := FindNestedExport(session, moduleScope^.ModuleOwner, name);
        if (moduleCommand <> nil) and ((ResolveCommand = nil) or (ResolveCommand^.Owner^.ScopeDepth <= moduleScope^.Depth)) then ResolveCommand := moduleCommand;
    end;
end;

function ResolveAliasTarget(var session : TAshSession; command : PAshCommand) : PAshCommand;
var
    owner  : PAshModule;
    target : PChar;

begin
    command := EffectiveCommand(command);
    owner := command^.Owner;
    target := command^.AliasTarget;
    if owner^.PrivateScope <> nil then begin
        ResolveAliasTarget := FindModuleCommand(owner, target);
        if ResolveAliasTarget = nil then ResolveAliasTarget := FindNestedExport(session, owner, target);
        if ResolveAliasTarget <> nil then exit;
    end;
    ResolveAliasTarget := ResolveCommand(session, target);
end;

function InvokeCommand(var session : TAshSession; name : PChar; arguments : PAshArgument) : Boolean;
var
    command : PAshCommand;
    hops    : uint32;

begin
    InvokeCommand := false;
    command := EffectiveCommand(ResolveCommand(session, name));
    hops := 0;
    while (command <> nil) and (command^.AliasTarget <> nil) do begin
        if hops = 32 then begin
            WriteError(session, 'Ash: alias resolution depth exceeded.');
            exit;
        end;
        inc(hops);
        name := command^.AliasTarget;
        command := EffectiveCommand(ResolveAliasTarget(session, command));
    end;
    if (command <> nil) and (arguments <> nil) and
       (arguments^.Next = nil) and arguments^.NamedToken and SameName(arguments^.Value, '-?') then
        exit(ShowCommandHelp(session, command));
    if session.PipelineInput <> nil then begin
        if ((command = nil) and not IsAshScriptPath(name)) or ((command <> nil) and not command^.AcceptsPipeline) then begin
            WriteError(session, 'Ash: this command does not support object pipeline input yet.');
            exit;
        end;
    end;
    if command = nil then begin
        if IsAshScriptPath(name) then exit(InvokeScriptPath(session, name, arguments));
        exit(InvokeExternal(session, name, arguments));
    end;
    InvokeCommand := InvokeWithBinding(session, command, arguments, false);
end;

procedure FreeStatementStages(var session : TAshSession; first : PAshStatementStage);
var
    stage : PAshStatementStage;

begin
    while first <> nil do begin
        stage := first;
        first := first^.Next;
        ArenaFree(session.Arena^, stage^.Name);
        ArenaFree(session.Arena^, stage^.Target);
        FreeArguments(session.Arena^, stage^.Arguments);
        FreeRedirections(session.Arena^, stage^.Redirects);
        ArenaFree(session.Arena^, stage);
    end;
end;

function ParseStages(var session : TAshSession; var lexer : TAshLexer; var first : PAshStatementStage; var ended : Boolean) : Boolean;
var
    stage     : PAshStatementStage;
    last      : PAshStatementStage;
    piped     : Boolean;
    lookahead : TAshLexer;
    token     : TAshToken;

begin
    ParseStages := false;
    first := nil;
    last := nil;
    ended := false;
    repeat
        stage := PAshStatementStage(ArenaAlloc(session.Arena^, SizeOf(TAshStatementStage)));
        if stage = nil then begin
            WriteError(session, 'Ash: insufficient arena memory for pipeline.');
            exit;
        end;
        stage^.Next := nil;
        stage^.Resolved := false;
        stage^.NativeName := nil;
        if last = nil then first := stage else last^.Next := stage;
        stage^.Parsed := ParseCommand(session.Arena^, lexer, stage^.Name, stage^.Target, stage^.Arguments, piped, stage^.Assignment, stage^.Redirects);
        if (stage^.Parsed = apEnd) and (last = nil) then begin
            ended := true;
            exit(true);
        end;
        if not (stage^.Parsed in [apCommand, apCapture, apDynamicCommand, apExpression]) or ((last <> nil) and (stage^.Target <> nil)) then begin
            if stage^.Parsed = apOutOfMemory then WriteError(session, 'Ash: insufficient arena memory.')
            else WriteError(session, 'Ash: invalid or unsupported command syntax.');
            exit;
        end;
        last := stage;
        if piped then begin
            lookahead := lexer;
            repeat
                token := NextToken(lookahead);
            until token.Kind <> atNewLine;
            if token.Kind in [atEnd, atSemicolon, atPipe] then begin
                WriteError(session, 'Ash: expected a command after the pipeline operator.');
                exit;
            end;
        end;
    until not piped;
    ParseStages := true;
end;

function ResolveStage(var session : TAshSession; stage : PAshStatementStage) : Boolean;
var
    dynamicName : PAshValue;
    name        : PChar;
    command     : PAshCommand;
    hops        : uint32;
    loaded      : Boolean;

begin
    if stage^.Resolved then exit(true);
    if stage^.Parsed = apExpression then begin
        stage^.Resolved := true;
        exit(true);
    end;
    if stage^.Parsed = apDynamicCommand then begin
        if not EvaluateReference(session, stage^.Name, dynamicName) then exit(false);
        if (dynamicName = nil) or (dynamicName^.Kind <> avText) or (dynamicName^.Text^ = #0) then begin
            ReleaseValue(session.Arena^, dynamicName);
            WriteError(session, 'Ash: the call operator requires a command name.');
            exit(false);
        end;
        name := CopySpan(session.Arena^, dynamicName^.Text, TextLength(dynamicName^.Text));
        ReleaseValue(session.Arena^, dynamicName);
        if name = nil then exit(false);
        ArenaFree(session.Arena^, stage^.Name);
        stage^.Name := name;
    end;
    name := stage^.Name;
    command := EffectiveCommand(ResolveCommand(session, name));
    if command = nil then begin
        if not AutoLoadCommand(session, name, loaded) then exit(false);
        if loaded then command := EffectiveCommand(ResolveCommand(session, name));
    end;
    hops := 0;
    while (command <> nil) and (command^.AliasTarget <> nil) do begin
        if hops = 32 then begin
            WriteError(session, 'Ash: alias resolution depth exceeded.');
            exit(false);
        end;
        inc(hops);
        name := command^.AliasTarget;
        command := EffectiveCommand(ResolveAliasTarget(session, command));
        if command = nil then begin
            if not AutoLoadCommand(session, name, loaded) then exit(false);
            if loaded then command := EffectiveCommand(ResolveCommand(session, name));
        end;
    end;
    if (command = nil) and not IsAshScriptPath(name) then stage^.NativeName := name;
    stage^.Resolved := true;
    ResolveStage := true;
end;

function HasRedirection(var redirects : TAshRedirections) : Boolean;
begin
    HasRedirection := (redirects.Input <> nil) or (redirects.Output <> nil) or (redirects.Error <> nil) or redirects.MergeError;
end;

function OpenRedirectPath(var session : TAshSession; argument : PAshArgument; mode : TAshFileMode; var stream : TAshFileStream) : Boolean;
begin
    if argument = nil then exit(true);
    OpenRedirectPath := false;
    if (session.Host.OpenStream = nil) or (session.Host.CloseStream = nil) then begin
        WriteError(session, 'Ash: this host does not support file redirection.');
        exit;
    end;
    if not session.Host.OpenStream(session.Host.Context, argument^.Value, mode, stream) then begin
        WriteError(session, 'Ash: could not open redirection path.');
        exit;
    end;
    OpenRedirectPath := true;
end;

function OpenStageStreams(var session : TAshSession; var redirects : TAshRedirections; stage : PAshProcessStage) : Boolean;
var
    mode : TAshFileMode;

begin
    OpenStageStreams := false;
    stage^.MergeError := redirects.MergeError;
    if not ExpandArguments(session, redirects.Input) or not ExpandArguments(session, redirects.Output) or not ExpandArguments(session, redirects.Error) then exit;
    if (redirects.Output <> nil) and (redirects.Error <> nil) and SameName(redirects.Output^.Value, redirects.Error^.Value) then begin
        WriteError(session, 'Ash: use 2>&1 to redirect both streams to the same file.');
        exit;
    end;
    if (redirects.Input <> nil) and
       (((redirects.Output <> nil) and SameName(redirects.Input^.Value, redirects.Output^.Value)) or
        ((redirects.Error <> nil) and SameName(redirects.Input^.Value, redirects.Error^.Value))) then begin
        WriteError(session, 'Ash: input and output redirection require different files.');
        exit;
    end;
    if not OpenRedirectPath(session, redirects.Input, afmRead, stage^.InputFile) then exit;
    mode := afmReplace;
    if redirects.Append then mode := afmAppend;
    if not OpenRedirectPath(session, redirects.Output, mode, stage^.OutputFile) then exit;
    mode := afmReplace;
    if redirects.ErrorAppend then mode := afmAppend;
    OpenStageStreams := OpenRedirectPath(session, redirects.Error, mode, stage^.ErrorFile);
end;

procedure AppendInputText(context : Pointer; value : PChar);
var
    data     : PInputText;
    length   : uint32;
    capacity : uint32;
    index    : uint32;
    buffer   : PChar;

begin
    data := PInputText(context);
    if data^.Failed then exit;
    length := TextLength(value);
    if length > High(uint32) - data^.Text.Length then begin
        data^.Failed := true;
        exit;
    end;
    if data^.Text.Length + length > data^.Capacity then begin
        capacity := data^.Capacity;
        if capacity < 256 then capacity := 256;
        while capacity < data^.Text.Length + length do begin
            if capacity > High(uint32) div 2 then begin
                data^.Failed := true;
                exit;
            end;
            capacity := capacity * 2;
        end;
        buffer := PChar(ArenaAlloc(data^.Arena^, capacity));
        if buffer = nil then begin
            data^.Failed := true;
            exit;
        end;
        index := 0;
        while index < data^.Text.Length do begin
            buffer[index] := data^.Text.Data[index];
            inc(index);
        end;
        ArenaFree(data^.Arena^, data^.Text.Data);
        data^.Text.Data := buffer;
        data^.Capacity := capacity;
    end;
    index := 0;
    while index < length do begin
        data^.Text.Data[data^.Text.Length + index] := value[index];
        inc(index);
    end;
    inc(data^.Text.Length, length);
end;

procedure InitCapture(var session : TAshSession; var capture : TNativeCapture);
begin
    capture.Session := @session;
    capture.Data := nil;
    capture.Length := 0;
    capture.Capacity := 0;
    capture.Failed := false;
end;

function FinishCapture(var session : TAshSession; var capture : TNativeCapture) : Boolean;
begin
    if not capture.Failed and (capture.Length > 0) then capture.Failed := not EmitNativeLine(capture, false);
    ArenaFree(session.Arena^, capture.Data);
    FinishCapture := not capture.Failed;
end;

function StartBackgroundJob(var session : TAshSession; source : PChar; var value : PAshValue) : Boolean;
var
    job : PAshJob;

begin
    value := nil;
    job := LaunchJob(session.Host, session.Arena^, session.Jobs, source);
    if job = nil then begin
        WriteError(session, 'Ash: could not start background job.');
        exit(false);
    end;
    value := JobValue(session.Arena^, job);
    if value = nil then begin
        RemoveJob(session.Host, session.Arena^, session.Jobs, job, true);
        WriteError(session, 'Ash: insufficient arena memory for job.');
        exit(false);
    end;
    StartBackgroundJob := true;
end;

function ReceiveJobOutput(var session : TAshSession; job : PAshJob; keep : Boolean) : Boolean;
var
    capture : TNativeCapture;
    chunk   : PAshJobChunk;

begin
    InitCapture(session, capture);
    chunk := job^.First;
    while (chunk <> nil) and not capture.Failed do begin
        if chunk^.Error then begin
            if EmitBytes(session, true, @chunk^.Data[0], chunk^.Length) <> chunk^.Length then capture.Failed := true;
        end else CaptureNativeText(@capture, @chunk^.Data[0], chunk^.Length);
        chunk := chunk^.Next;
    end;
    ReceiveJobOutput := FinishCapture(session, capture);
    if ReceiveJobOutput and not keep then ClearJobOutput(session.Arena^, session.Jobs, job);
    if job^.Overflow then WriteError(session, 'Ash: job output exceeded its available buffer.');
end;

function NativeOutput(context : Pointer; buffer : Pointer; length : uint32) : uint32;
begin
    NativeOutput := EmitBytes(PAshSession(context)^, false, buffer, length);
end;

function NativeError(context : Pointer; buffer : Pointer; length : uint32) : uint32;
begin
    NativeError := EmitBytes(PAshSession(context)^, true, buffer, length);
end;

function RunNativeGroup(var session : TAshSession; var current : PAshStatementStage; input : PAshValue; captureRequested : Boolean) : Boolean;
var
    first      : PAshProcessStage;
    last       : PAshProcessStage;
    process    : PAshProcessStage;
    stage      : PAshStatementStage;
    source     : TInputText;
    capture    : TNativeCapture;
    writer     : TAshWrite;
    context    : Pointer;
    code       : uint32;
    status     : TAshExternalResult;
    failedName : PChar;
    success    : Boolean;
    previous   : PAshProcessStage;

begin
    RunNativeGroup := false;
    first := nil;
    last := nil;
    stage := current;
    success := true;
    while stage <> nil do begin
        if not ResolveStage(session, stage) then begin
            success := false;
            break;
        end;
        if stage^.NativeName = nil then break;
        process := NewProcessStage(session.Arena^);
        if process = nil then begin
            success := false;
            break;
        end;
        if last = nil then first := process else last^.Next := process;
        process^.Previous := last;
        last := process;
        process^.Name := stage^.NativeName;
        if not ExpandArguments(session, stage^.Arguments) or not PackArguments(session, stage^.Arguments, process^.Arguments) or not OpenStageStreams(session, stage^.Redirects, process) then begin
            success := false;
            break;
        end;
        stage := stage^.Next;
    end;
    current := stage;
    source.Arena := session.Arena;
    source.Text.Data := nil;
    source.Text.Length := 0;
    source.Capacity := 0;
    source.Failed := false;
    if success and (input <> nil) and (first^.InputFile.Handle = 0) then
        success := FormatValue(session.Arena^, input, @source, @AppendInputText) and not source.Failed;
    if success then begin
        session.Capturing := captureRequested or (current <> nil);
        if session.Console and not session.Capturing and (input = nil) and (first = last) and (first^.InputFile.Handle = 0) and (first^.ErrorFile.Handle = 0) and (first^.OutputFile.Handle = 0) and (session.ActiveRedirect = nil) then first^.MergeError := true;
        InitCapture(session, capture);
        writer := @NativeOutput;
        context := @session;
        if session.Capturing and (last^.OutputFile.Handle = 0) then begin
            writer := @CaptureNativeText;
            context := @capture;
        end;
        status := RunProcesses(session.Host, session.Arena^, session.Jobs, first, source.Text, input <> nil, session.Console, writer, context, @NativeError, @session, code, failedName);
        if status in [aerCompleted, aerCancelled] then session.LastExitCode := code;
        success := FinishCapture(session, capture) and (status = aerCompleted);
        previous := session.ActiveRedirect;
        process := first;
        if failedName <> nil then begin
            while (process <> nil) and (process^.Name <> failedName) do process := process^.Next;
            if process <> nil then begin
                process^.ParentRedirect := previous;
                session.ActiveRedirect := process;
            end;
        end;
        if status = aerNotFound then UnknownCommand(session, failedName)
        else if status = aerFailed then WriteError(session, 'Ash: external pipeline failed.');
        if capture.Failed then WriteError(session, 'Ash: external output could not be captured as text.');
        session.ActiveRedirect := previous;
    end else WriteError(session, 'Ash: could not prepare external pipeline.');
    ArenaFree(session.Arena^, source.Text.Data);
    FreeProcessStages(session.Host, session.Arena^, first);
    RunNativeGroup := success;
end;

function ReadInputObjects(var session : TAshSession; stage : PAshProcessStage; var value : PAshValue) : Boolean;
var
    capture  : TNativeCapture;
    previous : PAshValue;
    bytes    : array[0..511] of byte;
    count    : uint32;

begin
    ReadInputObjects := false;
    value := NewArray(session.Arena^);
    if value = nil then exit;
    previous := session.Results;
    session.Results := value;
    InitCapture(session, capture);
    repeat
        count := session.Host.ReadStream(session.Host.Context, stage^.InputFile, @bytes[0], SizeOf(bytes));
        if count <> 0 then CaptureNativeText(@capture, @bytes[0], count);
    until (count = 0) or capture.Failed;
    ReadInputObjects := FinishCapture(session, capture);
    session.Results := previous;
end;

function ExecuteInternalStage(var session : TAshSession; stage : PAshStatementStage; var results : PAshValue) : Boolean;
var
    redirected : PAshProcessStage;
    previous   : PAshProcessStage;
    redirectedInput : PAshValue;
    value      : PAshValue;
    success    : Boolean;

begin
    redirected := nil;
    redirectedInput := nil;
    previous := session.ActiveRedirect;
    success := true;
    if HasRedirection(stage^.Redirects) then begin
        redirected := NewProcessStage(session.Arena^);
        success := redirected <> nil;
        if success then success := OpenStageStreams(session, stage^.Redirects, redirected);
        if success then begin
            redirected^.ParentRedirect := previous;
            session.ActiveRedirect := redirected;
            if redirected^.InputFile.Handle <> 0 then begin
                success := ReadInputObjects(session, redirected, redirectedInput);
                if success then session.PipelineInput := redirectedInput;
            end;
        end;
    end;
    if success then begin
        if stage^.Parsed = apExpression then begin
            if session.PipelineInput <> nil then begin
                WriteError(session, 'Ash: a pipeline stage requires a command.');
                success := false;
            end else begin
                success := EvaluateExpression(session, stage^.Name, value);
                if success then success := EmitValue(session, value);
                ReleaseValue(session.Arena^, value);
            end;
        end else if ExpandArguments(session, stage^.Arguments) then success := InvokeCommand(session, stage^.Name, stage^.Arguments)
        else success := false;
    end;
    if (redirected <> nil) and (redirected^.OutputFile.Handle <> 0) then begin
        if not DisplayValue(session, results) then success := false;
        ReleaseValue(session.Arena^, results);
        results := NewArray(session.Arena^);
        session.Results := results;
        if results = nil then success := false;
    end;
    session.ActiveRedirect := previous;
    if (redirected <> nil) and redirected^.WriteFailed then begin
        WriteError(session, 'Ash: could not write redirection.');
        success := false;
    end;
    ReleaseValue(session.Arena^, redirectedInput);
    FreeProcessStages(session.Host, session.Arena^, redirected);
    ExecuteInternalStage := success;
end;

function ExecuteBackground(var session : TAshSession; var lexer : TAshLexer; var handled : Boolean) : Boolean;
var
    scan        : TAshLexer;
    following   : TAshLexer;
    first       : TAshToken;
    token       : TAshToken;
    next        : TAshToken;
    previous    : TAshTokenKind;
    sourceStart : uint32;
    offset      : uint32;
    length      : uint32;
    target      : PChar;
    source      : PChar;
    value       : PAshValue;

begin
    handled := false;
    ExecuteBackground := true;
    scan := lexer;
    repeat
        first := NextToken(scan);
    until not (first.Kind in [atNewLine, atSemicolon]);
    if first.Kind = atEnd then exit;
    sourceStart := first.Offset;
    token := first;
    previous := atEnd;
    repeat
        if token.Kind in [atEnd, atInvalid, atSemicolon] then exit;
        if (token.Kind = atNewLine) and (previous <> atPipe) then exit;
        if (token.Kind = atCall) and (token.Offset <> first.Offset) then begin
            following := scan;
            next := NextToken(following);
            if next.Kind in [atEnd, atNewLine, atSemicolon] then break;
        end;
        if token.Kind in [atOpenParen, atOpenBrace, atOpenBracket] then
            if not ReadBlock(scan, token, offset, length) then exit;
        if token.Kind <> atNewLine then previous := token.Kind;
        token := NextToken(scan);
    until false;
    handled := true;
    lexer := following;
    target := nil;
    if first.Kind = atVariable then begin
        scan := lexer;
        scan.Offset := first.Offset + first.Length;
        next := NextToken(scan);
        if next.Kind = atAssignment then begin
            target := CopySpan(session.Arena^, @lexer.Source[first.Offset], first.Length);
            if target = nil then exit(false);
            if not CanAssign(session, target) then begin
                ArenaFree(session.Arena^, target);
                exit(false);
            end;
            sourceStart := scan.Offset;
        end;
    end;
    source := CopySpan(session.Arena^, @lexer.Source[sourceStart], token.Offset - sourceStart);
    ExecuteBackground := false;
    if source <> nil then begin
        if StartBackgroundJob(session, source, value) then begin
            if target <> nil then ExecuteBackground := AssignTarget(session, target, value, aaSet)
            else ExecuteBackground := EmitValue(session, value);
            ReleaseValue(session.Arena^, value);
        end;
    end;
    ArenaFree(session.Arena^, target);
    ArenaFree(session.Arena^, source);
end;

function ExecuteStatement(var session : TAshSession; var lexer : TAshLexer; var ended : Boolean) : Boolean;
var
    first           : PAshStatementStage;
    stage           : PAshStatementStage;
    previous        : PAshValue;
    previousInput   : PAshValue;
    input           : PAshValue;
    results         : PAshValue;
    value           : PAshValue;
    previousCapture : Boolean;
    success         : Boolean;
    handled         : Boolean;

begin
    ExecuteStatement := false;
    ended := false;
    success := ExecuteBackground(session, lexer, handled);
    if handled then exit(success);
    success := ParseStages(session, lexer, first, ended);
    if not success or ended then begin
        FreeStatementStages(session, first);
        exit(success);
    end;
    if (first^.Target <> nil) and (first^.Target[ReferenceBaseLength(first^.Target)] = #0) then success := CanAssign(session, first^.Target);
    if success and (first^.Parsed = apExpression) and (first^.Next = nil) and not HasRedirection(first^.Redirects) then begin
        success := EvaluateExpression(session, first^.Name, value);
        if success then begin
            if first^.Target <> nil then success := AssignTarget(session, first^.Target, value, first^.Assignment)
            else success := EmitValue(session, value);
        end;
        ReleaseValue(session.Arena^, value);
        FreeStatementStages(session, first);
        exit(success);
    end;
    previous := session.Results;
    previousInput := session.PipelineInput;
    previousCapture := session.Capturing;
    input := nil;
    stage := first;
    while success and (stage <> nil) and session.Running and (session.Flow = afNone) do begin
        success := ResolveStage(session, stage);
        if not success then break;
        results := NewArray(session.Arena^);
        if results = nil then begin
            WriteError(session, 'Ash: insufficient arena memory for pipeline results.');
            success := false;
            break;
        end;
        session.Results := results;
        session.PipelineInput := input;
        session.Capturing := previousCapture or (stage^.Next <> nil) or (first^.Target <> nil) or (input <> nil) or HasRedirection(stage^.Redirects);
        if (stage^.NativeName <> nil) and (session.Host.StartExternal <> nil) then
            success := RunNativeGroup(session, stage, input, previousCapture or (first^.Target <> nil))
        else begin
            success := ExecuteInternalStage(session, stage, results);
            stage := stage^.Next;
        end;
        session.Results := previous;
        session.PipelineInput := previousInput;
        session.Capturing := previousCapture;
        ReleaseValue(session.Arena^, input);
        input := results;
    end;
    if success and (input <> nil) then begin
        if first^.Target <> nil then begin
            if input^.Count = 0 then value := nil
            else if input^.Count = 1 then value := input^.First^.Value
            else value := input;
            success := AssignTarget(session, first^.Target, value, first^.Assignment);
        end else success := EmitValue(session, input);
    end else if (input <> nil) and (first^.Target = nil) and (stage = nil) then EmitValue(session, input);
    ReleaseValue(session.Arena^, input);
    FreeStatementStages(session, first);
    ExecuteStatement := success;
end;

function EvaluateSpan(var session : TAshSession; source : PChar; offset, length : uint32; var value : PAshValue) : Boolean;
var
    expression : PChar;

begin
    value := nil;
    if RequiresStatementCapture(@source[offset], length) then
        exit(CaptureSubexpression(session, @source[offset], length, false, value));
    expression := CopySpan(session.Arena^, @source[offset], length);
    if expression = nil then exit(false);
    EvaluateSpan := EvaluateExpression(session, expression, value);
    ArenaFree(session.Arena^, expression);
end;

function ExecuteIf(var session : TAshSession; var lexer : TAshLexer) : Boolean;
var
    token      : TAshToken;
    lookahead  : TAshLexer;
    condition  : PAshValue;
    start      : uint32;
    length     : uint32;
    bodyStart  : uint32;
    bodyLength : uint32;
    taken      : Boolean;
    selected   : Boolean;
    elseBranch : Boolean;

begin
    ExecuteIf := false;
    taken := false;
    elseBranch := false;
    repeat
        selected := not taken;
        if not elseBranch then begin
            token := NextToken(lexer);
            if (token.Kind <> atOpenParen) or not ReadBlock(lexer, token, start, length) then exit;
            if selected then begin
                if not EvaluateSpan(session, lexer.Source, start, length, condition) then exit;
                selected := ValueTruthy(condition);
                ReleaseValue(session.Arena^, condition);
            end;
        end;
        repeat
            token := NextToken(lexer);
        until token.Kind <> atNewLine;
        if (token.Kind <> atOpenBrace) or not ReadBlock(lexer, token, bodyStart, bodyLength) then exit;
        if selected then begin
            taken := true;
            if not ExecuteSource(session, @lexer.Source[bodyStart], bodyLength) then exit;
        end;
        if elseBranch or not session.Running or (session.Flow <> afNone) then break;
        lookahead := lexer;
        repeat
            token := NextToken(lookahead);
        until token.Kind <> atNewLine;
        elseBranch := TokenMatches(lookahead, token, 'else');
        if not elseBranch and not TokenMatches(lookahead, token, 'elseif') then break;
        lexer := lookahead;
    until false;
    ExecuteIf := true;
end;

function ExecuteLoopBody(var session : TAshSession; source : PChar; length : uint32; var stop : Boolean) : Boolean;
begin
    inc(session.LoopDepth);
    ExecuteLoopBody := ExecuteSource(session, source, length);
    dec(session.LoopDepth);
    stop := (session.Flow = afBreak) or (session.Flow = afReturn);
    if session.Flow in [afBreak, afContinue] then session.Flow := afNone;
end;

function ExecuteForEach(var session : TAshSession; var lexer : TAshLexer) : Boolean;
var
    token      : TAshToken;
    header     : TAshLexer;
    bodyStart  : uint32;
    bodyLength : uint32;
    start      : uint32;
    length     : uint32;
    variable   : PChar;
    values     : PAshValue;
    item       : PAshValueItem;
    member     : PAshValue;
    index      : uint32;
    success    : Boolean;
    stop       : Boolean;

begin
    ExecuteForEach := false;
    token := NextToken(lexer);
    if (token.Kind <> atOpenParen) or not ReadBlock(lexer, token, start, length) then exit;
    InitLexer(header, @lexer.Source[start], length);
    token := NextToken(header);
    if token.Kind <> atVariable then exit;
    variable := DecodeToken(session.Arena^, header.Source, token);
    if variable = nil then exit;
    token := NextToken(header);
    success := TokenMatches(header, token, 'in') and CanAssign(session, variable);
    values := nil;
    if success then success := EvaluateSpan(session, header.Source, header.Offset, header.Length - header.Offset, values);
    repeat
        token := NextToken(lexer);
    until token.Kind <> atNewLine;
    if success then success := (token.Kind = atOpenBrace) and ReadBlock(lexer, token, bodyStart, bodyLength);
    if success and (values <> nil) then begin
        if values^.Kind = avBytes then begin
            index := 0;
            while (index < values^.ByteCount) and success and session.Running do begin
                member := NewTypedInteger(session.Arena^, values^.Bytes[index], aikByte);
                success := (member <> nil) and StoreVariable(session, variable, member);
                ReleaseValue(session.Arena^, member);
                if success then begin
                    success := ExecuteLoopBody(session, @lexer.Source[bodyStart], bodyLength, stop);
                    if stop then break;
                end;
                inc(index);
            end;
        end else if values^.Kind = avArray then begin
            item := values^.First;
            while (item <> nil) and success and session.Running do begin
                success := StoreVariable(session, variable, item^.Value);
                if success then begin
                    success := ExecuteLoopBody(session, @lexer.Source[bodyStart], bodyLength, stop);
                    if stop then break;
                end;
                item := item^.Next;
            end;
        end else begin
            success := StoreVariable(session, variable, values);
            if success then success := ExecuteLoopBody(session, @lexer.Source[bodyStart], bodyLength, stop);
        end;
    end;
    ReleaseValue(session.Arena^, values);
    ArenaFree(session.Arena^, variable);
    ExecuteForEach := success;
end;

function ExecuteWhile(var session : TAshSession; var lexer : TAshLexer) : Boolean;
var
    token      : TAshToken;
    start      : uint32;
    length     : uint32;
    bodyStart  : uint32;
    bodyLength : uint32;
    condition  : PAshValue;
    selected   : Boolean;
    stop       : Boolean;

begin
    ExecuteWhile := false;
    token := NextToken(lexer);
    if (token.Kind <> atOpenParen) or not ReadBlock(lexer, token, start, length) then exit;
    repeat
        token := NextToken(lexer);
    until token.Kind <> atNewLine;
    if (token.Kind <> atOpenBrace) or not ReadBlock(lexer, token, bodyStart, bodyLength) then exit;
    while session.Running do begin
        if not EvaluateSpan(session, lexer.Source, start, length, condition) then exit;
        selected := ValueTruthy(condition);
        ReleaseValue(session.Arena^, condition);
        if not selected then break;
        if not ExecuteLoopBody(session, @lexer.Source[bodyStart], bodyLength, stop) then exit;
        if stop then break;
    end;
    ExecuteWhile := true;
end;

function ExecuteFor(var session : TAshSession; var lexer : TAshLexer) : Boolean;
var
    token      : TAshToken;
    header     : TAshLexer;
    start      : uint32;
    length     : uint32;
    bodyStart  : uint32;
    bodyLength : uint32;
    separators : array[0..1] of uint32;
    count      : uint32;
    ignored    : uint32;
    span       : uint32;
    condition  : PAshValue;
    selected   : Boolean;
    stop       : Boolean;
    emptyTest  : Boolean;
    testLexer  : TAshLexer;

begin
    ExecuteFor := false;
    token := NextToken(lexer);
    if (token.Kind <> atOpenParen) or not ReadBlock(lexer, token, start, length) then exit;
    InitLexer(header, @lexer.Source[start], length);
    count := 0;
    repeat
        token := NextToken(header);
        if token.Kind = atInvalid then exit;
        if token.Kind = atSemicolon then begin
            if count = 2 then exit;
            separators[count] := token.Offset;
            inc(count);
        end else if token.Kind in [atOpenParen, atOpenBrace, atOpenBracket] then
            if not ReadBlock(header, token, ignored, span) then exit;
    until token.Kind = atEnd;
    if count <> 2 then exit;
    repeat
        token := NextToken(lexer);
    until token.Kind <> atNewLine;
    if (token.Kind <> atOpenBrace) or not ReadBlock(lexer, token, bodyStart, bodyLength) then exit;
    if not ExecuteSource(session, header.Source, separators[0]) then exit;
    start := separators[0] + 1;
    span := separators[1] - start;
    InitLexer(testLexer, @header.Source[start], span);
    SkipExpressionNewlines(testLexer);
    token := NextToken(testLexer);
    emptyTest := token.Kind = atEnd;
    while session.Running and (session.Flow = afNone) do begin
        if not emptyTest then begin
            if not EvaluateSpan(session, header.Source, start, span, condition) then exit;
            selected := ValueTruthy(condition);
            ReleaseValue(session.Arena^, condition);
            if not selected then break;
        end;
        if not ExecuteLoopBody(session, @lexer.Source[bodyStart], bodyLength, stop) then exit;
        if stop or not session.Running then break;
        if not ExecuteSource(session, @header.Source[separators[1] + 1], length - separators[1] - 1) then exit;
    end;
    ExecuteFor := true;
end;

function ExecuteDo(var session : TAshSession; var lexer : TAshLexer) : Boolean;
var
    token      : TAshToken;
    start      : uint32;
    length     : uint32;
    bodyStart  : uint32;
    bodyLength : uint32;
    condition  : PAshValue;
    stop       : Boolean;
    untilTest  : Boolean;
    selected   : Boolean;

begin
    ExecuteDo := false;
    repeat
        token := NextToken(lexer);
    until token.Kind <> atNewLine;
    if (token.Kind <> atOpenBrace) or not ReadBlock(lexer, token, bodyStart, bodyLength) then exit;
    repeat
        token := NextToken(lexer);
    until token.Kind <> atNewLine;
    untilTest := TokenMatches(lexer, token, 'until');
    if not untilTest and not TokenMatches(lexer, token, 'while') then exit;
    token := NextToken(lexer);
    if (token.Kind <> atOpenParen) or not ReadBlock(lexer, token, start, length) then exit;
    repeat
        if not ExecuteLoopBody(session, @lexer.Source[bodyStart], bodyLength, stop) then exit;
        if stop or not session.Running then break;
        if not EvaluateSpan(session, lexer.Source, start, length, condition) then exit;
        selected := ValueTruthy(condition);
        ReleaseValue(session.Arena^, condition);
        if untilTest then selected := not selected;
    until not selected;
    ExecuteDo := true;
end;

function SwitchMatches(value, pattern : PAshValue; wildcard, caseSensitive : Boolean) : Boolean;
var
    valueDigits   : array[0..20] of char;
    patternDigits : array[0..20] of char;
    left          : PChar;
    right         : PChar;

begin
    left := ValueText(value, @valueDigits[0]);
    right := ValueText(pattern, @patternDigits[0]);
    if wildcard then exit(MatchWildcardMode(left, right, caseSensitive));
    if not caseSensitive then exit(SameName(left, right));
    while left^ = right^ do begin
        if left^ = #0 then exit(true);
        inc(left);
        inc(right);
    end;
    SwitchMatches := false;
end;

function SwitchRegexMatch(var session : TAshSession; value, pattern : PAshValue; sensitive : Boolean; var selected : Boolean) : Boolean;
var
    regex      : TAshRegex;
    matched    : TAshRegexMatch;
    status     : TAshRegexResult;
    text       : PChar;
    table      : PAshValue;
    budget     : uint32;
    first      : array[0..20] of char;
    second     : array[0..20] of char;
    success    : Boolean;

begin
    selected := false;
    text := ValueText(value, @first[0]);
    if not CompileRegex(session.Arena^, ValueText(pattern, @second[0]), sensitive, regex) then begin
        WriteError(session, 'Ash: invalid or unsupported switch regular expression.');
        exit(false);
    end;
    budget := ASH_REGEX_STEPS;
    status := FindRegexMatch(session.Arena^, regex, text, 0, matched, budget);
    selected := status = arrMatch;
    success := status <> arrLimit;
    if selected then begin
        table := RegexCaptureTable(session.Arena^, regex, text, matched);
        success := (table <> nil) and StoreVariable(session, '$Matches', table);
        ReleaseValue(session.Arena^, table);
    end;
    FreeRegex(session.Arena^, regex);
    if not success then WriteError(session, 'Ash: switch regular expression exceeded its limits.');
    SwitchRegexMatch := success;
end;

function EvaluateSwitchLabel(var session : TAshSession; source : PChar; offset, length : uint32; var value : PAshValue) : Boolean;
var
    lexer : TAshLexer;
    token : TAshToken;
    next  : TAshToken;
    text  : PChar;

begin
    value := nil;
    InitLexer(lexer, @source[offset], length);
    token := NextToken(lexer);
    next := NextToken(lexer);
    if (token.Kind = atWord) and (next.Kind in [atEnd, atNewLine]) then begin
        text := DecodeToken(session.Arena^, lexer.Source, token);
        if text = nil then exit(false);
        value := NewText(session.Arena^, text);
        ArenaFree(session.Arena^, text);
        exit(value <> nil);
    end;
    EvaluateSwitchLabel := EvaluateSpan(session, source, offset, length, value);
end;

function ExecuteSwitchBranch(var session : TAshSession; source : PChar; length : uint32; var stopAll, nextItem : Boolean) : Boolean;
begin
    inc(session.LoopDepth);
    ExecuteSwitchBranch := ExecuteSource(session, source, length);
    dec(session.LoopDepth);
    stopAll := (session.Flow in [afBreak, afReturn]) or not session.Running;
    nextItem := session.Flow = afContinue;
    if session.Flow in [afBreak, afContinue] then session.Flow := afNone;
end;

function ExecuteSwitchValue(var session : TAshSession; source : PChar; length : uint32; value : PAshValue; wildcard, regex, caseSensitive : Boolean; var stopAll : Boolean) : Boolean;
var
    lexer         : TAshLexer;
    token         : TAshToken;
    labelStart    : uint32;
    labelLength   : uint32;
    bodyStart     : uint32;
    bodyLength    : uint32;
    defaultStart  : uint32;
    defaultLength : uint32;
    skipped       : uint32;
    span          : uint32;
    pattern       : PAshValue;
    predicate     : Boolean;
    isDefault     : Boolean;
    hasDefault    : Boolean;
    matched       : Boolean;
    selected      : Boolean;
    nextItem      : Boolean;
    success       : Boolean;

begin
    ExecuteSwitchValue := false;
    InitLexer(lexer, source, length);
    hasDefault := false;
    matched := false;
    nextItem := false;
    repeat
        repeat
            token := NextToken(lexer);
        until not (token.Kind in [atNewLine, atSemicolon]);
        if token.Kind = atEnd then break;
        isDefault := TokenMatches(lexer, token, 'default');
        predicate := token.Kind = atOpenBrace;
        labelStart := token.Offset;
        if predicate then begin
            if not ReadBlock(lexer, token, labelStart, labelLength) then exit;
            repeat
                token := NextToken(lexer);
            until token.Kind <> atNewLine;
        end else if isDefault then begin
            repeat
                token := NextToken(lexer);
            until token.Kind <> atNewLine;
        end else begin
            while token.Kind <> atOpenBrace do begin
                if token.Kind in [atEnd, atInvalid, atSemicolon] then exit;
                if token.Kind in [atOpenParen, atOpenBracket] then
                    if not ReadBlock(lexer, token, skipped, span) then exit;
                token := NextToken(lexer);
            end;
            labelLength := token.Offset - labelStart;
        end;
        if (token.Kind <> atOpenBrace) or not ReadBlock(lexer, token, bodyStart, bodyLength) then exit;
        if isDefault then begin
            if hasDefault then exit;
            hasDefault := true;
            defaultStart := bodyStart;
            defaultLength := bodyLength;
        end else begin
            if predicate then success := EvaluateSpan(session, source, labelStart, labelLength, pattern)
            else success := EvaluateSwitchLabel(session, source, labelStart, labelLength, pattern);
            if not success then exit;
            if predicate then selected := ValueTruthy(pattern)
            else if regex then success := SwitchRegexMatch(session, value, pattern, caseSensitive, selected)
            else selected := SwitchMatches(value, pattern, wildcard, caseSensitive);
            ReleaseValue(session.Arena^, pattern);
            if not success then exit;
            if selected then begin
                matched := true;
                if not ExecuteSwitchBranch(session, @source[bodyStart], bodyLength, stopAll, nextItem) then exit;
                if stopAll or nextItem then exit(true);
            end;
        end;
    until false;
    if hasDefault and not matched then exit(ExecuteSwitchBranch(session, @source[defaultStart], defaultLength, stopAll, nextItem));
    ExecuteSwitchValue := true;
end;

function ExecuteSwitch(var session : TAshSession; var lexer : TAshLexer) : Boolean;
var
    token         : TAshToken;
    start         : uint32;
    length        : uint32;
    bodyStart     : uint32;
    bodyLength    : uint32;
    values        : PAshValue;
    item          : PAshValueItem;
    member        : PAshValue;
    index         : uint32;
    previous      : PAshValue;
    wildcard      : Boolean;
    regex         : Boolean;
    caseSensitive : Boolean;
    stopAll       : Boolean;
    success       : Boolean;

begin
    ExecuteSwitch := false;
    wildcard := false;
    regex := false;
    caseSensitive := false;
    token := NextToken(lexer);
    while token.Kind = atWord do begin
        if TokenMatches(lexer, token, '-Wildcard') then begin
            wildcard := true;
            regex := false;
        end else if TokenMatches(lexer, token, '-Regex') then begin
            regex := true;
            wildcard := false;
        end else if TokenMatches(lexer, token, '-Exact') then begin
            wildcard := false;
            regex := false;
        end
        else if TokenMatches(lexer, token, '-CaseSensitive') then caseSensitive := true
        else exit;
        token := NextToken(lexer);
    end;
    if (token.Kind <> atOpenParen) or not ReadBlock(lexer, token, start, length) then exit;
    repeat
        token := NextToken(lexer);
    until token.Kind <> atNewLine;
    if (token.Kind <> atOpenBrace) or not ReadBlock(lexer, token, bodyStart, bodyLength) then exit;
    if not EvaluateSpan(session, lexer.Source, start, length, values) then exit;
    previous := session.CurrentObject;
    stopAll := false;
    success := true;
    if (values <> nil) and (values^.Kind = avBytes) then begin
        index := 0;
        while (index < values^.ByteCount) and success and not stopAll do begin
            member := NewTypedInteger(session.Arena^, values^.Bytes[index], aikByte);
            success := member <> nil;
            if success then begin
                session.CurrentObject := member;
                success := ExecuteSwitchValue(session, @lexer.Source[bodyStart], bodyLength, member, wildcard, regex, caseSensitive, stopAll);
                session.CurrentObject := previous;
                ReleaseValue(session.Arena^, member);
            end;
            inc(index);
        end;
    end else if (values <> nil) and (values^.Kind = avArray) then begin
        item := values^.First;
        while (item <> nil) and success and not stopAll do begin
            session.CurrentObject := item^.Value;
            success := ExecuteSwitchValue(session, @lexer.Source[bodyStart], bodyLength, item^.Value, wildcard, regex, caseSensitive, stopAll);
            item := item^.Next;
        end;
    end else begin
        session.CurrentObject := values;
        success := ExecuteSwitchValue(session, @lexer.Source[bodyStart], bodyLength, values, wildcard, regex, caseSensitive, stopAll);
    end;
    session.CurrentObject := previous;
    ReleaseValue(session.Arena^, values);
    ExecuteSwitch := success;
end;

function FrameMessage(var frame : TAshErrorFrame) : PChar;
begin
    if frame.Message <> nil then exit(frame.Message);
    FrameMessage := 'Ash: script execution failed.';
end;

function ExecuteTry(var session : TAshSession; var lexer : TAshLexer; var validSyntax : Boolean) : Boolean;
var
    token          : TAshToken;
    lookahead      : TAshLexer;
    tryStart       : uint32;
    tryLength      : uint32;
    catchStart     : uint32;
    catchLength    : uint32;
    finalStart     : uint32;
    finalLength    : uint32;
    hasCatch       : Boolean;
    hasFinally     : Boolean;
    frame          : TAshErrorFrame;
    savedMessage   : PChar;
    previousCaught : PChar;
    previousObject : PAshValue;
    errorValue     : PAshValue;
    savedRecord    : PAshValue;
    previousRecord : PAshValue;
    savedRaised    : Boolean;
    savedFlow      : TAshFlow;
    savedRunning   : Boolean;
    success        : Boolean;
    finalSuccess   : Boolean;

begin
    ExecuteTry := false;
    validSyntax := false;
    repeat
        token := NextToken(lexer);
    until token.Kind <> atNewLine;
    if (token.Kind <> atOpenBrace) or not ReadBlock(lexer, token, tryStart, tryLength) then exit;
    lookahead := lexer;
    repeat
        token := NextToken(lookahead);
    until token.Kind <> atNewLine;
    hasCatch := TokenMatches(lookahead, token, 'catch');
    if hasCatch then begin
        lexer := lookahead;
        repeat
            token := NextToken(lexer);
        until token.Kind <> atNewLine;
        if (token.Kind <> atOpenBrace) or not ReadBlock(lexer, token, catchStart, catchLength) then exit;
        lookahead := lexer;
        repeat
            token := NextToken(lookahead);
        until token.Kind <> atNewLine;
    end;
    hasFinally := TokenMatches(lookahead, token, 'finally');
    if hasFinally then begin
        lexer := lookahead;
        repeat
            token := NextToken(lexer);
        until token.Kind <> atNewLine;
        if (token.Kind <> atOpenBrace) or not ReadBlock(lexer, token, finalStart, finalLength) then exit;
    end;
    if not hasCatch and not hasFinally then exit;
    validSyntax := true;
    frame.Parent := session.ErrorFrame;
    frame.Message := nil;
    frame.ErrorRecord := nil;
    frame.Raised := false;
    session.ErrorFrame := @frame;
    success := ExecuteSource(session, @lexer.Source[tryStart], tryLength);
    if (not success or frame.Raised) and hasCatch then begin
        errorValue := RetainValue(frame.ErrorRecord);
        if errorValue = nil then begin
            errorValue := ErrorObject(session, FrameMessage(frame), 'Ash.RuntimeError', 'NotSpecified', nil);
            RememberError(session, errorValue);
            CaptureDiagnostic(session, adError, errorValue);
        end;
        if errorValue <> nil then begin
            savedMessage := frame.Message;
            previousCaught := session.CaughtMessage;
            previousRecord := session.CaughtRecord;
            previousObject := session.CurrentObject;
            session.CaughtMessage := FrameMessage(frame);
            session.CaughtRecord := errorValue;
            session.CurrentObject := errorValue;
            frame.Message := nil;
            ReleaseValue(session.Arena^, frame.ErrorRecord);
            frame.ErrorRecord := nil;
            frame.Raised := false;
            session.Flow := afNone;
            success := ExecuteSource(session, @lexer.Source[catchStart], catchLength);
            session.CurrentObject := previousObject;
            session.CaughtMessage := previousCaught;
            session.CaughtRecord := previousRecord;
            ReleaseValue(session.Arena^, errorValue);
            ArenaFree(session.Arena^, savedMessage);
        end;
    end;
    if hasFinally then begin
        savedFlow := session.Flow;
        savedRunning := session.Running;
        savedMessage := frame.Message;
        savedRecord := frame.ErrorRecord;
        savedRaised := frame.Raised;
        frame.Message := nil;
        frame.ErrorRecord := nil;
        frame.Raised := false;
        session.Flow := afNone;
        session.Running := true;
        finalSuccess := ExecuteSource(session, @lexer.Source[finalStart], finalLength);
        session.Running := savedRunning and session.Running;
        if session.Flow = afNone then session.Flow := savedFlow;
        if finalSuccess then begin
            if savedRaised then begin
                ArenaFree(session.Arena^, frame.Message);
                ReleaseValue(session.Arena^, frame.ErrorRecord);
                frame.Message := savedMessage;
                frame.ErrorRecord := savedRecord;
                frame.Raised := savedRaised;
            end else begin
                ArenaFree(session.Arena^, savedMessage);
                ReleaseValue(session.Arena^, savedRecord);
            end;
        end else begin
            ArenaFree(session.Arena^, savedMessage);
            ReleaseValue(session.Arena^, savedRecord);
        end;
        success := success and finalSuccess;
    end;
    session.ErrorFrame := frame.Parent;
    if not success or frame.Raised then begin
        if frame.ErrorRecord <> nil then RaiseRecordedError(session, FrameMessage(frame), frame.ErrorRecord)
        else WriteError(session, FrameMessage(frame));
        success := false;
    end;
    ArenaFree(session.Arena^, frame.Message);
    ReleaseValue(session.Arena^, frame.ErrorRecord);
    ExecuteTry := success;
end;

function ExecuteThrow(var session : TAshSession; var lexer : TAshLexer) : Boolean;
var
    token   : TAshToken;
    start   : uint32;
    ignored : uint32;
    span    : uint32;
    value   : PAshValue;
    digits  : array[0..20] of char;

begin
    ExecuteThrow := false;
    token := NextToken(lexer);
    if token.Kind in [atEnd, atNewLine, atSemicolon] then begin
        if session.CaughtMessage <> nil then RaiseRecordedError(session, session.CaughtMessage, session.CaughtRecord)
        else WriteError(session, 'Ash: script halted.');
        exit;
    end;
    start := token.Offset;
    while not (token.Kind in [atEnd, atNewLine, atSemicolon]) do begin
        if token.Kind = atInvalid then exit;
        if token.Kind in [atOpenBracket, atOpenBrace, atOpenParen] then
            if not ReadBlock(lexer, token, ignored, span) then exit;
        token := NextToken(lexer);
    end;
    if EvaluateSwitchLabel(session, lexer.Source, start, token.Offset - start, value) then begin
        WriteError(session, ValueText(value, @digits[0]));
        ReleaseValue(session.Arena^, value);
    end;
end;

function DefineFunction(var session : TAshSession; var lexer : TAshLexer; start : uint32) : Boolean;
var
    definition  : TAshFunctionSpan;
    ownerModule : PAshModule;
    scope       : PAshScope;
    original    : PChar;
    identifier  : PChar;
    name        : PChar;
    check       : PChar;
    offset      : PtrUInt;
    imported    : PAshModule;

begin
    DefineFunction := false;
    if not ReadFunctionDefinition(lexer, definition) then begin
        WriteError(session, 'Ash: invalid function declaration.');
        exit;
    end;
    ownerModule := CreateModule(session.Arena^, 'Ash.Functions');
    if ownerModule = nil then exit;
    ownerModule^.Source.Length := lexer.Offset - start;
    ownerModule^.Source.Data := CopySpan(session.Arena^, @lexer.Source[start], ownerModule^.Source.Length);
    if (ownerModule^.Source.Data = nil) or not ParseModule(session.Arena^, ownerModule) then begin
        WriteError(session, 'Ash: invalid function declaration or insufficient arena memory.');
        FreeModule(session.Arena^, ownerModule);
        exit;
    end;
    if ownerModule^.Commands^.HelpText = nil then begin
        ownerModule^.Commands^.HelpText := TrailingHelp(session.Arena^, lexer.Source, start);
        ownerModule^.Commands^.HelpOwned := ownerModule^.Commands^.HelpText <> nil;
    end;
    scope := session.Scope;
    original := ownerModule^.Commands^.Name;
    identifier := original;
    if StartsWithName(original, 'global:', 7) then begin
        inc(identifier, 7);
        while scope^.Parent <> nil do scope := scope^.Parent;
    end else if StartsWithName(original, 'local:', 6) then inc(identifier, 6)
    else if StartsWithName(original, 'script:', 7) then begin
        inc(identifier, 7);
        while (scope <> nil) and not scope^.ScriptRoot do scope := scope^.Parent;
    end;
    check := identifier;
    while (check^ <> #0) and (check^ <> ':') do inc(check);
    if (identifier^ = #0) or (check^ = ':') then begin
        WriteError(session, 'Ash: invalid or unsupported function scope.');
        FreeModule(session.Arena^, ownerModule);
        exit;
    end;
    if identifier <> original then begin
        name := CopySpan(session.Arena^, identifier, TextLength(identifier));
        if name = nil then begin
            FreeModule(session.Arena^, ownerModule);
            exit;
        end;
        ownerModule^.Commands^.Name := name;
        ArenaFree(session.Arena^, original);
    end;
    imported := session.ImportingModule;
    if (imported <> nil) and (session.Scope = PAshScope(imported^.PrivateScope)) then begin
        if (scope <> session.Scope) or (PtrUInt(lexer.Source) < PtrUInt(imported^.Source.Data)) then begin
            WriteError(session, 'Import-Module: invalid function scope.');
            FreeModule(session.Arena^, ownerModule);
            exit;
        end;
        offset := PtrUInt(lexer.Source) - PtrUInt(imported^.Source.Data);
        if (offset > imported^.Source.Length) or (start > imported^.Source.Length - offset) or
            not AttachScriptCommand(imported, ownerModule, uint32(offset + start)) then begin
            WriteError(session, 'Import-Module: could not register function.');
            FreeModule(session.Arena^, ownerModule);
            exit;
        end;
        FreeModule(session.Arena^, ownerModule);
    end else PublishScopedFunction(session.Arena^, session.Modules, ownerModule, scope, scope^.Depth);
    DefineFunction := true;
end;

function DefineType(var session : TAshSession; var lexer : TAshLexer; isEnum : Boolean) : Boolean;
var
    definition : PAshTypeDefinition;
    existing   : PAshTypeDefinition;
    base       : PAshTypeDefinition;
    declaring  : PAshTypeDefinition;
    field      : PAshTypeField;
    scope      : PAshScope;
    valueType  : TAshParameterType;
    depth      : uint32;
    success    : Boolean;

begin
    success := ParseTypeDeclaration(session.Arena^, lexer, isEnum, definition);
    if success then begin
        scope := session.Scope;
        while (scope <> nil) and (scope^.ModuleOwner = nil) do scope := scope^.Parent;
        if scope <> nil then definition^.Owner := scope^.ModuleOwner;
        existing := FindType(session.Types, definition^.Tag.Name);
        if existing <> nil then success := (existing^.Owner <> nil) and (definition^.Owner <> nil) and
            (existing^.Owner <> definition^.Owner) and SameName(existing^.Owner^.Name, definition^.Owner^.Name);
        if ParseParameterType(definition^.Tag.Name, valueType) or SameName(definition^.Tag.Name, 'void') or
           SameName(definition^.Tag.Name, 'BitConverter') or SameName(definition^.Tag.Name, 'Convert') then success := false;
        if success and (definition^.BaseName <> nil) then begin
            definition^.BaseType := FindRuntimeType(session, definition^.BaseName);
            base := definition^.BaseType;
            success := (base <> nil) and not base^.Tag.IsEnum and not SameName(base^.Tag.Name, definition^.Tag.Name);
            if success then begin
                definition^.Tag.Base := @base^.Tag;
                depth := 0;
                while (base <> nil) and (depth < 32) do begin
                    base := base^.BaseType;
                    inc(depth);
                end;
                success := base = nil;
            end;
            field := definition^.Fields;
            while (field <> nil) and success do begin
                if not field^.IsStatic then success := FindTypeField(definition^.BaseType, field^.Name, false, declaring) = nil;
                field := field^.Next;
            end;
        end;
    end;
    if not success then begin
        FreeTypeDefinition(session.Arena^, definition);
        WriteError(session, 'Ash: invalid, duplicate or unsupported class or enum declaration.');
        exit(false);
    end;
    if definition^.Owner <> nil then begin
        existing := session.Types;
        while existing <> nil do begin
            if existing^.Owner = definition^.Owner then begin
                definition^.OwnerGroup := existing^.OwnerGroup;
                break;
            end;
            existing := existing^.Next;
        end;
        if definition^.OwnerGroup = 0 then begin
            inc(session.NextTypeGroup);
            definition^.OwnerGroup := session.NextTypeGroup;
        end;
    end;
    definition^.Active := true;
    definition^.Next := session.Types;
    session.Types := definition;
    DefineType := true;
end;

function CaptureClassReturn(var session : TAshSession; var lexer : TAshLexer; var ended : Boolean) : Boolean;
var
    frame    : PAshClassInvocation;
    previous : PAshValue;
    values   : PAshValue;

begin
    frame := session.ClassInvocation;
    values := NewArray(session.Arena^);
    if values = nil then exit(false);
    previous := session.Results;
    session.Results := values;
    CaptureClassReturn := ExecuteStatement(session, lexer, ended);
    session.Results := previous;
    if CaptureClassReturn then begin
        ReleaseValue(session.Arena^, frame^.ReturnValue);
        frame^.HasReturn := true;
        frame^.ReturnedValue := values^.Count <> 0;
        if values^.Count = 1 then frame^.ReturnValue := RetainValue(values^.First^.Value)
        else if values^.Count > 1 then frame^.ReturnValue := RetainValue(values)
        else frame^.ReturnValue := nil;
    end;
    ReleaseValue(session.Arena^, values);
end;

function ExecuteControl(var session : TAshSession; var lexer : TAshLexer; var handled : Boolean) : Boolean;
var
    lookahead   : TAshLexer;
    token       : TAshToken;
    keyword     : TAshLexer;
    next        : TAshToken;
    ended       : Boolean;
    validSyntax : Boolean;
    beforeError : uint32;

begin
    lookahead := lexer;
    beforeError := session.ErrorSerial;
    repeat
        token := NextToken(lookahead);
    until not (token.Kind in [atNewLine, atSemicolon]);
    keyword := lookahead;
    next := NextToken(lookahead);
    if (token.Kind = atVariable) and (token.Length = 6) and StartsWithName(@lexer.Source[token.Offset], '$Error', 6) and
        (next.Kind = atWord) and (next.Length = 6) and StartsWithName(@lexer.Source[next.Offset], '.Clear', 6) then begin
        next := NextToken(lookahead);
        if next.Kind = atOpenParen then begin
            next := NextToken(lookahead);
            if next.Kind = atCloseParen then begin
                next := NextToken(lookahead);
                if next.Kind in [atEnd, atNewLine, atSemicolon] then begin
                    lexer := lookahead;
                    handled := true;
                    ClearErrorHistory(session);
                    session.LastSuccess := true;
                    exit(true);
                end;
            end;
        end;
        lookahead := keyword;
        next := NextToken(lookahead);
    end;
    if TokenMatches(keyword, token, 'function') then begin
        handled := true;
        lexer := keyword;
        exit(DefineFunction(session, lexer, token.Offset));
    end;
    if TokenMatches(keyword, token, 'class') or TokenMatches(keyword, token, 'enum') then begin
        handled := true;
        lexer := keyword;
        exit(DefineType(session, lexer, TokenMatches(keyword, token, 'enum')));
    end;
    if TokenMatches(keyword, token, 'throw') then begin
        handled := true;
        lexer := keyword;
        exit(ExecuteThrow(session, lexer));
    end;
    if TokenMatches(keyword, token, 'try') then begin
        handled := true;
        lexer := keyword;
        ExecuteControl := ExecuteTry(session, lexer, validSyntax);
        if not validSyntax then WriteError(session, 'Ash: try requires a catch or finally block.');
        exit;
    end;
    if TokenMatches(keyword, token, 'return') then begin
        handled := true;
        lexer := keyword;
        if next.Kind in [atEnd, atNewLine, atSemicolon] then begin
            lexer := lookahead;
            ExecuteControl := true;
            if (session.ClassInvocation <> nil) and (session.ClassInvocation^.Scope = session.Scope) then begin
                ReleaseValue(session.Arena^, session.ClassInvocation^.ReturnValue);
                session.ClassInvocation^.ReturnValue := nil;
                session.ClassInvocation^.HasReturn := true;
                session.ClassInvocation^.ReturnedValue := false;
            end;
        end else if (session.ClassInvocation <> nil) and (session.ClassInvocation^.Scope = session.Scope) then
            ExecuteControl := CaptureClassReturn(session, lexer, ended)
        else ExecuteControl := ExecuteStatement(session, lexer, ended);
        if ExecuteControl then session.Flow := afReturn;
        exit;
    end;
    if TokenMatches(keyword, token, 'break') or TokenMatches(keyword, token, 'continue') then begin
        handled := true;
        lexer := lookahead;
        if (session.LoopDepth = 0) or not (next.Kind in [atEnd, atNewLine, atSemicolon]) then begin
            WriteError(session, 'Ash: break and continue require an enclosing loop and take no arguments.');
            exit(false);
        end;
        if TokenMatches(keyword, token, 'break') then session.Flow := afBreak
        else session.Flow := afContinue;
        exit(true);
    end;
    handled := TokenMatches(keyword, token, 'do') or TokenMatches(keyword, token, 'switch') or
        ((next.Kind = atOpenParen) and (TokenMatches(keyword, token, 'if') or TokenMatches(keyword, token, 'foreach') or
         TokenMatches(keyword, token, 'while') or TokenMatches(keyword, token, 'for')));
    if not handled then exit(true);
    lexer := keyword;
    if TokenMatches(keyword, token, 'if') then ExecuteControl := ExecuteIf(session, lexer)
    else if TokenMatches(keyword, token, 'while') then ExecuteControl := ExecuteWhile(session, lexer)
    else if TokenMatches(keyword, token, 'for') then ExecuteControl := ExecuteFor(session, lexer)
    else if TokenMatches(keyword, token, 'do') then ExecuteControl := ExecuteDo(session, lexer)
    else if TokenMatches(keyword, token, 'switch') then ExecuteControl := ExecuteSwitch(session, lexer)
    else ExecuteControl := ExecuteForEach(session, lexer);
    if not ExecuteControl and (session.ErrorSerial = beforeError) then WriteError(session, 'Ash: invalid or failed control statement.');
end;

function ExecuteSource(var session : TAshSession; source : PChar; length : uint32) : Boolean;
var
    lexer       : TAshLexer;
    success     : Boolean;
    ended       : Boolean;
    handled     : Boolean;
    root        : Boolean;
    beforeError : uint32;

begin
    ExecuteSource := false;
    if session.Depth >= MAX_CALL_DEPTH then begin
        WriteError(session, 'Ash: function call depth exceeded.');
        exit;
    end;
    root := session.Depth = 0;
    if root then session.Flow := afNone;
    inc(session.Depth);
    InitLexer(lexer, source, length);
    success := true;
    while session.Running and (session.Flow = afNone) do begin
        PollJobs(session.Host, session.Arena^, session.Jobs);
        beforeError := session.ErrorSerial;
        success := ExecuteControl(session, lexer, handled);
        if not success then begin
            session.LastSuccess := false;
            break;
        end;
        if handled then continue;
        success := ExecuteStatement(session, lexer, ended);
        if not ended or not success then session.LastSuccess := success and (beforeError = session.ErrorSerial);
        if ended or not success then break;
    end;
    dec(session.Depth);
    if root then session.Flow := afNone;
    ExecuteSource := success;
end;

function CmdletVariableScope(var session : TAshSession; arguments : PAshArgument) : PAshScope;
var
    argument : PAshArgument;
    scope    : PAshScope;
    levels   : sint64;

begin
    scope := session.Scope;
    argument := BoundArgument(arguments, '-Scope');
    if (argument = nil) or SameName(argument^.Value, 'Local') then exit(scope);
    if SameName(argument^.Value, 'Global') then exit(RootScope(scope));
    if SameName(argument^.Value, 'Script') then begin
        while (scope <> nil) and not scope^.ScriptRoot do scope := scope^.Parent;
        exit(scope);
    end;
    if not ParseInteger(argument^.Value, levels) or (levels < 0) then exit(nil);
    while (scope <> nil) and (levels > 0) do begin
        scope := scope^.Parent;
        dec(levels);
    end;
    CmdletVariableScope := scope;
end;

function EmitVariableRecord(var session : TAshSession; name : PChar; value : PAshValue; valueOnly : Boolean) : Boolean;
var
    recordValue : PAshValue;
    success     : Boolean;

begin
    if valueOnly then exit(EmitValue(session, value));
    recordValue := NewObject(session.Arena^);
    success := (recordValue <> nil) and AddTextProperty(session.Arena^, recordValue, 'Name', name, true) and
        AddProperty(session.Arena^, recordValue, 'Value', value, true);
    if success then success := EmitSingleValue(session, recordValue);
    ReleaseValue(session.Arena^, recordValue);
    EmitVariableRecord := success;
end;

function CmdGetVariable(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session   : PAshSession;
    scope     : PAshScope;
    variable  : PAshVariable;
    name      : PAshArgument;
    success   : Boolean;
    valueOnly : Boolean;
    found     : Boolean;

begin
    session := PAshSession(context);
    scope := CmdletVariableScope(session^, arguments);
    if scope = nil then begin
        WriteError(session^, 'Get-Variable: invalid scope.');
        exit(false);
    end;
    name := BoundArgument(arguments, '-Name');
    valueOnly := BoundArgument(arguments, '-ValueOnly') <> nil;
    success := true;
    found := false;
    variable := scope^.Variables;
    while success and (variable <> nil) do begin
        if (FindVariable(scope, variable^.Name, false) = variable) and ((name = nil) or MatchWildcard(variable^.Name, name^.Value)) then begin
            found := true;
            success := EmitVariableRecord(session^, variable^.Name, variable^.Storage^.ReferencedValue, valueOnly);
        end;
        variable := variable^.Next;
    end;
    if success and (name <> nil) and not found then begin
        success := WriteNonTerminatingError(session^, 'Get-Variable: no matching variable in the requested scope.');
    end;
    CmdGetVariable := success;
end;

function CmdSetVariable(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session  : PAshSession;
    scope    : PAshScope;
    previous : PAshScope;
    name     : PAshArgument;
    argument : PAshArgument;
    fullName : PChar;
    value    : PAshValue;
    length   : uint32;
    index    : uint32;
    success  : Boolean;

begin
    session := PAshSession(context);
    name := BoundArgument(arguments, '-Name');
    scope := CmdletVariableScope(session^, arguments);
    if (name = nil) or (scope = nil) or (name^.Value^ = #0) then begin
        WriteError(session^, 'Set-Variable: Name and a valid scope are required.');
        exit(false);
    end;
    if not ShouldProcess(session^, name^.Value, nil) then exit(true);
    length := TextLength(name^.Value);
    fullName := PChar(ArenaAlloc(session^.Arena^, length + 2));
    if fullName = nil then exit(false);
    fullName[0] := '$';
    for index := 0 to length do fullName[index + 1] := name^.Value[index];
    argument := BoundArgument(arguments, '-Value');
    value := nil;
    success := true;
    if argument <> nil then begin
        if argument^.IsVariable or argument^.IsExpression or (argument^.Resolved <> nil) then value := RetainValue(argument^.Resolved)
        else begin
            value := NewText(session^.Arena^, argument^.Value);
            success := value <> nil;
        end;
    end;
    previous := session^.Scope;
    session^.Scope := scope;
    if success then success := CanAssign(session^, fullName) and StoreVariable(session^, fullName, value);
    session^.Scope := previous;
    if success and (BoundArgument(arguments, '-PassThru') <> nil) then success := EmitVariableRecord(session^, name^.Value, value, false);
    ArenaFree(session^.Arena^, fullName);
    ReleaseValue(session^.Arena^, value);
    CmdSetVariable := success;
end;

function CmdNewVariable(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session : PAshSession;
    scope   : PAshScope;
    name    : PAshArgument;

begin
    session := PAshSession(context);
    scope := CmdletVariableScope(session^, arguments);
    name := BoundArgument(arguments, '-Name');
    if (scope = nil) or (name = nil) then exit(false);
    if (FindVariable(scope, name^.Value, false) <> nil) and (BoundArgument(arguments, '-Force') = nil) then begin
        WriteError(session^, 'New-Variable: variable already exists.');
        exit(false);
    end;
    CmdNewVariable := CmdSetVariable(context, arguments);
end;

function ChangeVariables(context : Pointer; arguments : PAshArgument; remove : Boolean) : Boolean;
var
    session  : PAshSession;
    scope    : PAshScope;
    name     : PAshArgument;
    variable : PAshVariable;
    previous : PAshVariable;
    next     : PAshVariable;
    found    : Boolean;
    removed  : PAshVariable;
    prior    : PAshVariable;

begin
    session := PAshSession(context);
    name := BoundArgument(arguments, '-Name');
    scope := CmdletVariableScope(session^, arguments);
    if (name = nil) or (scope = nil) then exit(false);
    variable := scope^.Variables;
    previous := nil;
    removed := nil;
    found := false;
    while variable <> nil do begin
        next := variable^.Next;
        prior := removed;
        while (prior <> nil) and not SameName(prior^.Name, variable^.Name) do prior := prior^.Next;
        if (prior = nil) and (FindVariable(scope, variable^.Name, false) = variable) and MatchWildcard(variable^.Name, name^.Value) then begin
            found := true;
            if not ShouldProcess(session^, variable^.Name, nil) then begin
                previous := variable;
                variable := next;
                continue;
            end;
            if SameName(variable^.Name, 'Error') then begin
                if remove then begin
                    WriteError(session^, 'Ash: the Error automatic variable is read-only.');
                    FreeVariableNodes(session^.Arena^, removed);
                    exit(false);
                end;
                ClearErrorHistory(session^);
                previous := variable;
                variable := next;
                continue;
            end;
            if remove then begin
                if previous = nil then scope^.Variables := next else previous^.Next := next;
                variable^.Next := removed;
                removed := variable;
            end else begin
                SetReferenceValue(session^.Arena^, variable^.Storage, nil);
                previous := variable;
            end;
        end else previous := variable;
        variable := next;
    end;
    FreeVariableNodes(session^.Arena^, removed);
    if not found then exit(WriteNonTerminatingError(session^, 'Ash: matching variable was not found in the requested scope.'));
    ChangeVariables := found;
end;

function CmdClearVariable(context : Pointer; arguments : PAshArgument) : Boolean;
begin
    CmdClearVariable := ChangeVariables(context, arguments, false);
end;

function CmdRemoveVariable(context : Pointer; arguments : PAshArgument) : Boolean;
begin
    CmdRemoveVariable := ChangeVariables(context, arguments, true);
end;

function EmitDetailedError(var session : TAshSession; value : PAshValue) : Boolean;
var
    detailed : PAshValue;
    member   : PAshProperty;
    nested   : PAshProperty;
    success  : Boolean;

begin
    if (value = nil) or (FindProperty(value, 'Exception') = nil) then
        exit(WriteNonTerminatingError(session, 'Get-Error: input must be an error record.'));
    detailed := NewObject(session.Arena^);
    if detailed = nil then exit(false);
    detailed^.ListView := true;
    member := value^.Properties;
    success := true;
    while (member <> nil) and success do begin
        success := AddProperty(session.Arena^, detailed, member^.Name, member^.Value,
            not (SameName(member^.Name, 'Exception') or SameName(member^.Name, 'CategoryInfo') or SameName(member^.Name, 'InvocationInfo')));
        if success and SameName(member^.Name, 'CategoryInfo') then begin
            nested := FindProperty(member^.Value, 'Category');
            if nested <> nil then success := AddProperty(session.Arena^, detailed, 'Category', nested^.Value, true);
        end;
        if success and SameName(member^.Name, 'InvocationInfo') then begin
            nested := FindProperty(member^.Value, 'MyCommand');
            if nested <> nil then success := AddProperty(session.Arena^, detailed, 'CommandName', nested^.Value, true);
        end;
        member := member^.Next;
    end;
    if success then success := EmitSingleValue(session, detailed);
    ReleaseValue(session.Arena^, detailed);
    EmitDetailedError := success;
end;

function CmdGetError(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session  : PAshSession;
    newest   : PAshArgument;
    inputArg : PAshArgument;
    input    : PAshValue;
    item     : PAshValueItem;
    count    : sint64;
    success  : Boolean;

begin
    session := PAshSession(context);
    newest := BoundArgument(arguments, '-Newest');
    inputArg := BoundArgument(arguments, '-InputObject');
    input := session^.PipelineInput;
    if (inputArg <> nil) and (input <> nil) then begin
        WriteError(session^, 'Get-Error: specify InputObject or pipeline input.');
        exit(false);
    end;
    if (newest <> nil) and ((inputArg <> nil) or (input <> nil)) then begin
        WriteError(session^, 'Get-Error: Newest and InputObject are mutually exclusive.');
        exit(false);
    end;
    count := 1;
    if newest <> nil then
        if not ParseInteger(newest^.Value, count) or (count < 1) or (count > High(sint32)) then begin
            WriteError(session^, 'Get-Error: Newest requires a positive integer.');
            exit(false);
        end;
    if inputArg <> nil then begin
        input := inputArg^.Resolved;
        if input = nil then exit(WriteNonTerminatingError(session^, 'Get-Error: input must be an error record.'));
    end;
    if input <> nil then begin
        if input^.Kind <> avArray then exit(EmitDetailedError(session^, input));
        count := input^.Count;
    end else input := session^.ErrorHistory;
    if input = nil then exit(true);
    item := input^.First;
    success := true;
    while (item <> nil) and (count > 0) and success do begin
        success := EmitDetailedError(session^, item^.Value);
        item := item^.Next;
        dec(count);
    end;
    CmdGetError := success;
end;

function ModuleNameMatches(owner : PAshModule; pattern : PChar) : Boolean;
begin
    ModuleNameMatches := (pattern = nil) or MatchWildcard(owner^.Name, pattern) or
        ((owner^.Path <> nil) and MatchWildcard(owner^.Path, pattern)) or
        ((owner^.RootPath <> nil) and MatchWildcard(owner^.RootPath, pattern));
end;

function MakeModuleRecord(var session : TAshSession; name, path, rootPath, version : PChar; descriptor, names : PAshValue) : PAshValue;
var
    value : PAshValue;
    kind  : PChar;

begin
    MakeModuleRecord := nil;
    if names = nil then exit;
    value := NewObject(session.Arena^);
    if value = nil then exit;
    if descriptor <> nil then kind := 'Manifest'
    else if path <> nil then kind := 'Script'
    else kind := 'Native';
    if AddTextProperty(session.Arena^, value, 'ModuleType', kind, true) and
       AddTextProperty(session.Arena^, value, 'Version', version, true) and
       AddTextProperty(session.Arena^, value, 'Name', name, true) and
       AddIntegerProperty(session.Arena^, value, 'ExportedCommandCount', names^.Count, true) and
       AddTextProperty(session.Arena^, value, 'Path', path, false) and
       AddTextProperty(session.Arena^, value, 'RootModule', rootPath, false) and
       AddTextProperty(session.Arena^, value, 'Description', DescriptorText(descriptor, 'Description'), false) and
       AddTextProperty(session.Arena^, value, 'Author', DescriptorText(descriptor, 'Author'), false) and
       AddTextProperty(session.Arena^, value, 'GUID', DescriptorText(descriptor, 'GUID'), false) and
       AddProperty(session.Arena^, value, 'RequiredModules', DescriptorProperty(descriptor, 'RequiredModules'), false) and
       AddProperty(session.Arena^, value, 'NestedModules', DescriptorProperty(descriptor, 'NestedModules'), false) and
       AddTextProperty(session.Arena^, value, 'DefaultCommandPrefix', DescriptorText(descriptor, 'DefaultCommandPrefix'), false) and
       AddProperty(session.Arena^, value, 'AliasesToExport', DescriptorProperty(descriptor, 'AliasesToExport'), false) and
       AddProperty(session.Arena^, value, 'VariablesToExport', DescriptorProperty(descriptor, 'VariablesToExport'), false) and
       AddProperty(session.Arena^, value, 'ExportedCommands', names, false) then MakeModuleRecord := value
    else ReleaseValue(session.Arena^, value);
end;

function ModuleRecord(var session : TAshSession; owner : PAshModule) : PAshValue;
var
    names   : PAshValue;
    command : PAshCommand;
    text    : PAshValue;
    success : Boolean;
    aliases : PAshValue;
    variables : PAshValue;
    nested  : PAshValue;
    recordValue : PAshValue;
    member  : PAshProperty;
    child   : PAshModule;

begin
    ModuleRecord := nil;
    if owner = nil then exit;
    names := NewArray(session.Arena^);
    aliases := NewHashtable(session.Arena^);
    variables := NewHashtable(session.Arena^);
    nested := NewArray(session.Arena^);
    success := (names <> nil) and (aliases <> nil) and (variables <> nil) and (nested <> nil);
    command := owner^.Commands;
    while success and (command <> nil) do begin
        if command^.Exported then begin
            text := NewText(session.Arena^, PublishedCommandName(command));
            success := (text <> nil) and AppendValue(session.Arena^, names, text);
            ReleaseValue(session.Arena^, text);
            if success and (command^.AliasTarget <> nil) then success := AddTextProperty(session.Arena^, aliases, PublishedCommandName(command), command^.AliasTarget, true);
        end;
        command := command^.Next;
    end;
    if success and (owner^.ExportedVariables <> nil) then begin
        member := owner^.ExportedVariables^.Properties;
        while (member <> nil) and success do begin
            recordValue := NewObject(session.Arena^);
            success := (recordValue <> nil) and AddTextProperty(session.Arena^, recordValue, 'Name', member^.Name, true) and
                AddProperty(session.Arena^, recordValue, 'Value', member^.Value^.ReferencedValue, true) and
                AddProperty(session.Arena^, variables, member^.Name, recordValue, true);
            ReleaseValue(session.Arena^, recordValue);
            member := member^.Next;
        end;
    end;
    child := session.Modules.First;
    while (child <> nil) and success do begin
        if child^.NestedOwner = owner then begin
            recordValue := ModuleRecord(session, child);
            success := (recordValue <> nil) and AppendValue(session.Arena^, nested, recordValue);
            ReleaseValue(session.Arena^, recordValue);
        end;
        child := child^.Next;
    end;
    if success then begin
        recordValue := MakeModuleRecord(session, owner^.Name, owner^.Path, owner^.RootPath, owner^.Version, owner^.Descriptor, names);
        success := (recordValue <> nil) and AddProperty(session.Arena^, recordValue, 'ExportedAliases', aliases, false) and
            AddProperty(session.Arena^, recordValue, 'ExportedVariables', variables, false) and SetProperty(session.Arena^, recordValue, 'NestedModules', nested);
        if success then ModuleRecord := recordValue else ReleaseValue(session.Arena^, recordValue);
    end;
    ReleaseValue(session.Arena^, names);
    ReleaseValue(session.Arena^, aliases);
    ReleaseValue(session.Arena^, variables);
    ReleaseValue(session.Arena^, nested);
end;

function CmdGetModule(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session   : PAshSession;
    owner     : PAshModule;
    filter    : PAshArgument;
    pattern   : PChar;
    catalog   : PAshModuleCandidate;
    candidate : PAshModuleCandidate;
    value     : PAshValue;
    success   : Boolean;
    available : Boolean;

begin
    session := PAshSession(context);
    filter := BoundArgument(arguments, '-Name');
    pattern := nil;
    if filter <> nil then pattern := filter^.Value;
    available := BoundArgument(arguments, '-ListAvailable') <> nil;
    success := true;
    owner := session^.Modules.First;
    while success and (owner <> nil) do begin
        if (owner^.ScopeOwner = nil) and (owner^.NestedOwner = nil) and not owner^.Loading and (not available or (owner^.Path = nil)) and ModuleNameMatches(owner, pattern) then begin
            value := ModuleRecord(session^, owner);
            success := (value <> nil) and EmitSingleValue(session^, value);
            ReleaseValue(session^.Arena^, value);
        end;
        owner := owner^.Next;
    end;
    if success and available then begin
        success := DiscoverModules(session^.Host, session^.Arena^, pattern, catalog);
        candidate := catalog;
        while success and (candidate <> nil) do begin
            value := MakeModuleRecord(session^, candidate^.Name, candidate^.Path, candidate^.RootPath, candidate^.Version, candidate^.Descriptor, candidate^.ExportedNames);
            success := (value <> nil) and EmitSingleValue(session^, value);
            ReleaseValue(session^.Arena^, value);
            candidate := candidate^.Next;
        end;
        FreeModuleCandidates(session^.Arena^, catalog);
    end;
    CmdGetModule := success;
end;

function CmdRemoveModule(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session  : PAshSession;
    owner    : PAshModule;
    filter   : PAshArgument;
    found    : Boolean;
    blocked  : Boolean;
    declined : PAshValue;
    item     : PAshValueItem;
    value    : PAshValue;
    saved    : Boolean;

begin
    session := PAshSession(context);
    filter := BoundArgument(arguments, '-Name');
    if (filter = nil) or (session^.Depth > 1) or (session^.ImportingModule <> nil) or (session^.ModuleImportDepth <> 0) then begin
        WriteError(session^, 'Remove-Module: supply a name at the session scope.');
        exit(false);
    end;
    found := false;
    blocked := false;
    declined := NewArray(session^.Arena^);
    if declined = nil then exit(false);
    owner := session^.Modules.First;
    while owner <> nil do begin
        if (owner^.NestedOwner = nil) and (owner^.PrivateScope <> nil) and ModuleNameMatches(owner, filter^.Value) then begin
            if ModuleInUse(session^, owner) then blocked := true
            else begin
                found := true;
                item := declined^.First;
                while (item <> nil) and not SameName(item^.Value^.Text, owner^.Name) do item := item^.Next;
                if (item = nil) and ShouldProcess(session^, owner^.Name, nil) then begin
                    UnloadModule(session^, owner);
                    owner := session^.Modules.First;
                    blocked := false;
                    continue;
                end;
                if item = nil then begin
                    value := NewText(session^.Arena^, owner^.Name);
                    saved := (value <> nil) and AppendValue(session^.Arena^, declined, value);
                    ReleaseValue(session^.Arena^, value);
                    if not saved then begin
                        ReleaseValue(session^.Arena^, declined);
                        WriteError(session^, 'Ash: insufficient memory to retain the confirmation decision.');
                        exit(false);
                    end;
                end;
            end;
        end;
        owner := owner^.Next;
    end;
    ReleaseValue(session^.Arena^, declined);
    if blocked then WriteError(session^, 'Remove-Module: a matching module is required by another loaded module.')
    else if not found then WriteError(session^, 'Remove-Module: no matching script module.');
    CmdRemoveModule := found and not blocked;
end;

function CmdExportModuleMember(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session : PAshSession;
    owner   : PAshModule;

begin
    session := PAshSession(context);
    owner := session^.ImportingModule;
    if (owner = nil) or (session^.Scope <> PAshScope(owner^.PrivateScope)) then begin
        WriteError(session^, 'Export-ModuleMember: invoke during module initialization.');
        exit(false);
    end;
    owner^.ExportExplicit := true;
    CmdExportModuleMember := AppendModulePatterns(session^.Arena^, arguments, '-Function', owner^.ExportPatterns) and
        AppendModulePatterns(session^.Arena^, arguments, '-Alias', owner^.AliasPatterns) and
        AppendModulePatterns(session^.Arena^, arguments, '-Variable', owner^.VariablePatterns);
    if not CmdExportModuleMember then WriteError(session^, 'Export-ModuleMember: export patterns must be strings.');
end;

function RegisterSessionCommands(var arena : TAshArena; ownerModule : PAshModule) : Boolean;
begin
    RegisterSessionCommands :=
        AddNativeCommand(arena, ownerModule, 'New-Variable', @CmdNewVariable, false) and
        AddParameter(arena, ownerModule, 'New-Variable', '-Name', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'New-Variable', '-Value', apkValue, 1, true) and
        AddParameter(arena, ownerModule, 'New-Variable', '-Scope', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'New-Variable', '-PassThru', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'New-Variable', '-Force', apkSwitch, -1, true) and
        AddShouldProcessParameters(arena, FindModuleCommand(ownerModule, 'New-Variable')) and
        SetAlias(arena, ownerModule, 'nv', 'New-Variable') and
        AddNativeCommand(arena, ownerModule, 'Get-Error', @CmdGetError, true) and
        AddParameter(arena, ownerModule, 'Get-Error', '-Newest', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'Get-Error', '-InputObject', apkValue, -1, true) and
        SetAlias(arena, ownerModule, 'gerr', 'Get-Error') and
        AddNativeCommand(arena, ownerModule, 'Get-Variable', @CmdGetVariable, false) and
        AddParameter(arena, ownerModule, 'Get-Variable', '-Name', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'Get-Variable', '-Scope', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Get-Variable', '-ValueOnly', apkSwitch, -1, true) and
        SetAlias(arena, ownerModule, 'gv', 'Get-Variable') and
        AddNativeCommand(arena, ownerModule, 'Set-Variable', @CmdSetVariable, false) and
        AddParameter(arena, ownerModule, 'Set-Variable', '-Name', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'Set-Variable', '-Value', apkValue, 1, true) and
        AddParameter(arena, ownerModule, 'Set-Variable', '-Scope', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Set-Variable', '-PassThru', apkSwitch, -1, true) and
        AddShouldProcessParameters(arena, FindModuleCommand(ownerModule, 'Set-Variable')) and
        SetAlias(arena, ownerModule, 'sv', 'Set-Variable') and
        SetAlias(arena, ownerModule, 'set', 'Set-Variable') and
        AddNativeCommand(arena, ownerModule, 'Clear-Variable', @CmdClearVariable, false) and
        AddParameter(arena, ownerModule, 'Clear-Variable', '-Name', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'Clear-Variable', '-Scope', apkValue, -1, true) and
        AddShouldProcessParameters(arena, FindModuleCommand(ownerModule, 'Clear-Variable')) and
        SetAlias(arena, ownerModule, 'clv', 'Clear-Variable') and
        AddNativeCommand(arena, ownerModule, 'Remove-Variable', @CmdRemoveVariable, false) and
        AddParameter(arena, ownerModule, 'Remove-Variable', '-Name', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'Remove-Variable', '-Scope', apkValue, -1, true) and
        AddShouldProcessParameters(arena, FindModuleCommand(ownerModule, 'Remove-Variable')) and
        SetAlias(arena, ownerModule, 'rv', 'Remove-Variable') and
        AddNativeCommand(arena, ownerModule, 'Get-Module', @CmdGetModule, false) and
        AddParameter(arena, ownerModule, 'Get-Module', '-Name', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'Get-Module', '-ListAvailable', apkSwitch, -1, true) and
        SetAlias(arena, ownerModule, 'gmo', 'Get-Module') and
        AddNativeCommand(arena, ownerModule, 'Remove-Module', @CmdRemoveModule, false) and
        AddParameter(arena, ownerModule, 'Remove-Module', '-Name', apkValue, 0, true) and
        AddShouldProcessParameters(arena, FindModuleCommand(ownerModule, 'Remove-Module')) and
        SetAlias(arena, ownerModule, 'rmo', 'Remove-Module') and
        AddNativeCommand(arena, ownerModule, 'Export-ModuleMember', @CmdExportModuleMember, false) and
        AddParameter(arena, ownerModule, 'Export-ModuleMember', '-Function', apkList, 0, true) and
        AddParameter(arena, ownerModule, 'Export-ModuleMember', '-Alias', apkList, -1, true) and
        AddParameter(arena, ownerModule, 'Export-ModuleMember', '-Variable', apkList, -1, true);
end;

end.
