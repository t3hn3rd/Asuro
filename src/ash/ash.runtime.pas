unit ash.runtime;

interface

uses
    ash.memory,
    ash.host,
    ash.modules,
    ash.history,
    ash.values,
    ash.processes,
    ash.jobs;

type
    PAshVariable = ^TAshVariable;
    TAshVariable = record
        Next  : PAshVariable;
        Name  : PChar;
        Value : PAshValue;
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
    TAshSession = record
        Arena                : PAshArena;
        Host                 : TAshHost;
        Modules              : TAshModules;
        History              : TAshHistory;
        Scope                : PAshScope;
        Results              : PAshValue;
        PipelineInput        : PAshValue;
        CurrentObject        : PAshValue;
        Capturing            : Boolean;
        Running              : Boolean;
        Console              : Boolean;
        ExecutableCacheValid : Boolean;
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
function EmitTextValue(var session : TAshSession; value : PChar) : Boolean;
function EvaluateExpression(var session : TAshSession; source : PChar; var value : PAshValue) : Boolean;
function SelectProperty(var session : TAshSession; value : PAshValue; name : PChar; var selected : PAshValue) : Boolean;
function ImportModule(var session : TAshSession; name, minimum, maximum, required : PChar; force, noClobber : Boolean; var imported : PAshModule) : Boolean;
function ModuleRecord(var session : TAshSession; owner : PAshModule) : PAshValue;
function AutoLoadCommand(var session : TAshSession; name : PChar; var found : Boolean) : Boolean;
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

function DisplayValue(var session : TAshSession; value : PAshValue) : Boolean; forward;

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
    if (variable <> nil) and ParseDiagnosticAction(ValueText(variable^.Value, @digits[0]), action) then exit(action);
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
    EffectiveWhatIf := (variable <> nil) and ValueTruthy(variable^.Value);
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
    if (variable <> nil) and ParseConfirmImpact(ValueText(variable^.Value, @digits[0]), impact) then exit(impact);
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

begin
    EmitValue := true;
    if value = nil then exit;
    if session.Results = nil then exit(DisplayValue(session, value));
    if value^.Kind = avArray then begin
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
    InitJobs(session.Jobs);
    session.Scope := nil;
    session.Results := nil;
    session.PipelineInput := nil;
    session.CurrentObject := nil;
    session.Capturing := false;
    session.Running := true;
    session.Console := false;
    session.ExecutableCacheValid := false;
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

procedure ReleaseScopeVariables(var session : TAshSession; scope : PAshScope);
var
    variable : PAshVariable;

begin
    if scope = nil then exit;
    while scope^.Variables <> nil do begin
        variable := scope^.Variables;
        scope^.Variables := variable^.Next;
        ArenaFree(session.Arena^, variable^.Name);
        ReleaseValue(session.Arena^, variable^.Value);
        ArenaFree(session.Arena^, variable);
    end;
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
    ReleaseValue(session.Arena^, session.Results);
    ReleaseValue(session.Arena^, session.ErrorHistory);
    session.ErrorHistory := nil;
    session.Results := nil;
    session.Running := false;
end;

procedure UnloadModule(var session : TAshSession; owner : PAshModule);
var
    scope : PAshScope;

begin
    if owner = nil then exit;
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

function InitializeImportedModule(var session : TAshSession; ownerModule : PAshModule; noClobber : Boolean) : Boolean;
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
    other             : PAshModule;
    existing          : PAshCommand;

begin
    InitializeImportedModule := false;
    if not session.Host.LoadText(session.Host.Context, ownerModule^.RootPath, session.Arena^, ownerModule^.Source) then begin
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
    success := ExecuteSource(session, ownerModule^.Source.Data, ownerModule^.Source.Length);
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
    command := ownerModule^.Commands;
    while command <> nil do begin
        command^.Exported := ExportMatches(ownerModule^.ExportPatterns, command^.Name) and
            ExportMatches(DescriptorProperty(ownerModule^.Descriptor, 'FunctionsToExport'), command^.Name);
        if noClobber and command^.Exported then begin
            other := session.Modules.First;
            while other <> nil do begin
                if (other <> ownerModule) and not SameName(other^.Name, ownerModule^.Name) then begin
                    existing := FindModuleCommand(other, command^.Name);
                    if (existing <> nil) and existing^.Exported and existing^.Unqualified then command^.Unqualified := false;
                end;
                other := other^.Next;
            end;
        end;
        command := command^.Next;
    end;
    InitializeImportedModule := true;
end;

function LoadCandidate(var session : TAshSession; candidate : PAshModuleCandidate; previous : PAshModule; noClobber : Boolean; var imported : PAshModule) : Boolean;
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
    if (owner^.Path = nil) or (owner^.RootPath = nil) or (owner^.Version = nil) then begin
        FreeModule(session.Arena^, owner);
        exit;
    end;
    owner^.Loading := true;
    PublishModule(session.Modules, owner);
    if not LoadDependencies(session, owner) or not InitializeImportedModule(session, owner, noClobber) then exit;
    owner^.Loading := false;
    if previous <> nil then UnloadModule(session, previous);
    imported := owner;
    LoadCandidate := true;
end;

function ImportModule(var session : TAshSession; name, minimum, maximum, required : PChar; force, noClobber : Boolean; var imported : PAshModule) : Boolean;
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
    ImportModule := false;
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
        success := LoadCandidate(session, candidate, existing, noClobber, imported);
        dec(session.ModuleImportDepth);
        if not success then
            while (session.Modules.First <> nil) and (session.Modules.First <> checkpoint) do UnloadModule(session, session.Modules.First);
    end else if candidate = nil then WriteError(session, 'Import-Module: no valid module matched the requested name or version.')
    else if not VersionMatches(candidate^.Version, constraint) then WriteError(session, 'Import-Module: the module version does not satisfy the request.');
    FreeModuleCandidates(session.Arena^, catalog);
    ImportModule := success;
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
            if (exportedNames <> nil) and ExportMatches(exportedNames, command) then begin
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
        if variable <> nil then value := RetainValue(variable^.Value);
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
    if value^.Kind = avArray then begin
        count := value^.Count;
        if index < 0 then index := index + count;
        if (index >= 0) and (index < count) then selected := RetainValue(ArrayItem(value, uint32(index)));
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
    TAshMethodArguments = array[0..2] of PAshValue;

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
        success := InvokeValueMethod(session.Arena^, receiver, key^.Text, arguments, count, value);
        if not success then WriteError(session, 'Ash: unsupported method, invalid arguments or insufficient memory.');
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
            success := (value <> nil) and (key <> nil) and (key^.Kind = avText) and
                ((not indexed) or (value^.Kind = avHashtable)) and SetProperty(session.Arena^, value, key^.Text, replacement);
            ReleaseValue(session.Arena^, key);
            ReleaseValue(session.Arena^, value);
            value := nil;
            if not success then WriteError(session, 'Ash: cannot assign this member (missing property, invalid key or cyclic reference).');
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
        variable^.Value := nil;
        variable^.Next := scope^.Variables;
        scope^.Variables := variable;
    end;
    RetainValue(value);
    ReleaseValue(session.Arena^, variable^.Value);
    variable^.Value := value;
    StoreVariable := true;
end;

function StoreTarget(var session : TAshSession; target : PChar; value : PAshValue) : Boolean;
var
    ignored : PAshValue;

begin
    if target[ReferenceBaseLength(target)] = #0 then exit(StoreVariable(session, target, value));
    StoreTarget := AccessReference(session, target, true, value, ignored);
    ReleaseValue(session.Arena^, ignored);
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
    fraction : TAshDecimal;

begin
    ArgumentValue := false;
    value := nil;
    if argument^.IsExpression then exit(EvaluateExpression(session, argument^.Value, value));
    if argument^.IsVariable then begin
        exit(EvaluateReference(session, argument^.Value, value));
    end else if argument^.Expandable <> nil then begin
        exit(Interpolate(session, argument^.Expandable, value));
    end else begin
        if argument^.IsInteger then begin
            if not ParseInteger(argument^.Value, number) then begin
                WriteError(session, 'Ash: integer literal is out of range.');
                exit;
            end;
            value := NewInteger(session.Arena^, number);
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
    item    : PAshValueItem;
    success : Boolean;

begin
    value := NewArray(session.Arena^);
    if value = nil then exit(false);
    success := true;
    item := left^.First;
    while (item <> nil) and success do begin
        success := AppendValue(session.Arena^, value, item^.Value);
        item := item^.Next;
    end;
    if success then begin
        if (right <> nil) and (right^.Kind = avArray) then begin
            item := right^.First;
            while (item <> nil) and success do begin
                success := AppendValue(session.Arena^, value, item^.Value);
                item := item^.Next;
            end;
        end else success := AppendValue(session.Arena^, value, right);
    end;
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
    digits   : array[0..20] of char;
    success  : Boolean;

begin
    value := nil;
    if (left = nil) or (left^.Kind <> avArray) then begin
        value := NewText(session.Arena^, ValueText(left, @digits[0]));
        exit(value <> nil);
    end;
    data := nil;
    used := 0;
    capacity := 0;
    success := AppendInterpolation(session, data, used, capacity, '', 0);
    item := left^.First;
    while (item <> nil) and success do begin
        if item <> left^.First then success := AppendInterpolation(session, data, used, capacity, separator, TextLength(separator));
        text := ValueText(item^.Value, @digits[0]);
        if success then success := AppendInterpolation(session, data, used, capacity, text, TextLength(text));
        item := item^.Next;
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
    item    : PAshValueItem;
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
        while (left^.First <> nil) and (count > 0) and success do begin
            item := left^.First;
            while (item <> nil) and success do begin
                success := AppendValue(session.Arena^, value, item^.Value);
                item := item^.Next;
            end;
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
    item : PAshValueItem;

begin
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

function RegexOperator(var session : TAshSession; var lexer : TAshLexer; token : TAshToken; left, right : PAshValue; var value : PAshValue) : Boolean;
var
    regex       : TAshRegex;
    matched     : TAshRegexMatch;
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
    RegexOperator := success;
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
    if OperatorPrecedence(lexer, token) = 3 then begin
        if (left = nil) or (right = nil) or (left^.Kind <> avInteger) or (right^.Kind <> avInteger) then exit;
        a := left^.Number;
        b := right^.Number;
        if TokenMatches(lexer, token, '-band') then a := a and b
        else if TokenMatches(lexer, token, '-bor') then a := a or b
        else a := a xor b;
        value := NewInteger(session.Arena^, a);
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
        if left^.Kind = avArray then exit(AddCollectionValues(session, left, right, value));
        if left^.Kind = avText then exit(AddTextValues(session, left, right, value));
    end;
    if TokenMatches(lexer, token, '*') and (left <> nil) and (right <> nil) and
        (left^.Kind in [avText, avArray]) and (right^.Kind = avInteger) then exit(RepeatValue(session, left, right^.Number, value));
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
    if not EvaluateReference(session, target, current) then exit;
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
    item      : PAshValueItem;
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
        if success then begin
            if (child <> nil) and (child^.Kind = avArray) then begin
                item := child^.First;
                while (item <> nil) and success do begin
                    success := AppendValue(session.Arena^, value, item^.Value);
                    item := item^.Next;
                end;
            end else success := AppendValue(session.Arena^, value, child);
        end;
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

function ReadCast(var session : TAshSession; var lexer : TAshLexer; depth : uint32; var value : PAshValue) : Boolean;
var
    token     : TAshToken;
    typeName  : PChar;
    valueType : TAshParameterType;
    success   : Boolean;

begin
    value := nil;
    ReadCast := false;
    token := NextToken(lexer);
    if token.Kind <> atWord then exit;
    typeName := DecodeToken(session.Arena^, lexer.Source, token);
    if typeName = nil then exit;
    token := NextToken(lexer);
    success := token.Kind = atCloseBracket;
    if success then success := ReadOperand(session, lexer, depth + 1, value);
    if success then begin
        valueType := aptAny;
        if SameName(typeName, 'string') then valueType := aptString
        else if SameName(typeName, 'int') or SameName(typeName, 'int32') then valueType := aptInt32
        else if SameName(typeName, 'long') or SameName(typeName, 'int64') then valueType := aptInt64
        else if SameName(typeName, 'decimal') or SameName(typeName, 'double') or SameName(typeName, 'float') or SameName(typeName, 'single') then valueType := aptDecimal
        else if SameName(typeName, 'bool') or SameName(typeName, 'boolean') then valueType := aptBoolean
        else if SameName(typeName, 'hashtable') then valueType := aptHashtable
        else if SameName(typeName, 'PSCustomObject') then valueType := aptPSCustomObject
        else if not SameName(typeName, 'object') then success := false;
        if success then success := ConvertScriptValue(session, valueType, value);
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
        if (child <> nil) and (child^.Kind in [avInteger, avDecimal]) then begin
            if TokenMatches(lexer, token, '+') then value := RetainValue(child)
            else if child^.Kind = avInteger then begin
                if child^.Number <> Low(sint64) then value := NewInteger(session.Arena^, -child^.Number);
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
        end else if (child <> nil) and (child^.Kind = avInteger) then begin
            value := NewInteger(session.Arena^, not child^.Number);
            success := value <> nil;
        end;
        ReleaseValue(session.Arena^, child);
        exit(success);
    end;
    if not (token.Kind in [atVariable, atWord, atSingleQuoted, atDoubleQuoted]) then exit;
    if ParseArgument(session.Arena^, lexer, token, argument) <> apCommand then exit;
    if (token.Kind <> atWord) or argument^.IsInteger or argument^.IsDecimal then ReadOperand := ArgumentValue(session, argument, value)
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
        if arguments^.IsVariable or arguments^.IsExpression or (arguments^.Expandable <> nil) then begin
            if not ArgumentValue(session, arguments, arguments^.Resolved) then exit;
            text := ValueText(arguments^.Resolved, @digits[0]);
            value := CopySpan(session.Arena^, text, TextLength(text));
            if value = nil then begin
                WriteError(session, 'Ash: insufficient arena memory.');
                exit;
            end;
            ArenaFree(session.Arena^, arguments^.Value);
            arguments^.Value := value;
        end else if arguments^.IsInteger or arguments^.IsDecimal then begin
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

function PackArguments(var session : TAshSession; arguments : PAshArgument; var bytes : TAshText) : Boolean;
var
    item    : PAshArgument;
    length  : uint32;
    offset  : uint32;
    index   : uint32;

begin
    PackArguments := false;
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
    PackArguments := true;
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
    if (BindingParameter <> nil) and not (SameName(BindingParameter^.Name, '-Verbose') or SameName(BindingParameter^.Name, '-Debug') or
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

function PipelineExact(parameter : PAshParameter; value : PAshValue) : Boolean;
begin
    if value = nil then exit(parameter^.ValueType = aptAny);
    if parameter^.IsArray and (value^.Kind = avArray) then exit(true);
    case parameter^.ValueType of
        aptAny: PipelineExact := true;
        aptString: PipelineExact := value^.Kind = avText;
        aptInt32: PipelineExact := (value^.Kind = avInteger) and (value^.Number >= Low(sint32)) and (value^.Number <= High(sint32));
        aptInt64: PipelineExact := value^.Kind = avInteger;
        aptDecimal: PipelineExact := value^.Kind = avDecimal;
        aptBoolean: PipelineExact := value^.Kind = avBoolean;
        aptHashtable: PipelineExact := value^.Kind = avHashtable;
        aptPSCustomObject: PipelineExact := value^.Kind = avObject;
    end;
end;

function PipelineConvertible(parameter : PAshParameter; value : PAshValue) : Boolean;
var
    number   : sint64;
    fraction : TAshDecimal;

begin
    if PipelineExact(parameter, value) then exit(true);
    if value = nil then exit(true);
    case parameter^.ValueType of
        aptString, aptBoolean: PipelineConvertible := true;
        aptInt32, aptInt64: begin
            if value^.Kind = avBoolean then exit(true);
            if value^.Kind = avDecimal then begin
                fraction := value^.Fraction;
                if not DecimalInteger(fraction, number) then exit(false);
            end else if value^.Kind = avText then begin
                if not ParseDecimal(value^.Text, fraction) or not DecimalInteger(fraction, number) then exit(false);
            end else exit(false);
            PipelineConvertible := (parameter^.ValueType = aptInt64) or ((number >= Low(sint32)) and (number <= High(sint32)));
        end;
        aptDecimal: PipelineConvertible := (value^.Kind in [avInteger, avBoolean]) or ((value^.Kind = avText) and ParseDecimal(value^.Text, fraction));
        aptPSCustomObject: PipelineConvertible := value^.Kind = avHashtable;
        else PipelineConvertible := false;
    end;
end;

function PipelineParameterValue(parameter : PAshParameter; rule : PAshParameterRule; recordValue : PAshValue; var value : PAshValue) : Boolean;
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
    if rule^.FromPipeline and PipelineExact(parameter, recordValue) then value := recordValue
    else if (member <> nil) and PipelineExact(parameter, member^.Value) then value := member^.Value
    else if rule^.FromPipeline and PipelineConvertible(parameter, recordValue) then value := recordValue
    else if (member <> nil) and PipelineConvertible(parameter, member^.Value) then value := member^.Value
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
                    ((session.PipelineInput^.First <> nil) and not PipelineParameterValue(parameter, rule, session.PipelineInput^.First^.Value, value)) then begin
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
                        PipelineParameterValue(parameter, rule, session.PipelineInput^.First^.Value, value) then begin
                        if PipelineExact(parameter, value) then inc(score, 2) else inc(score);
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

function InvokeWithOutputCapture(var session : TAshSession; command : PAshCommand; arguments : PAshArgument; setName : PChar; scriptRoot : Boolean) : Boolean;
var
    outVariable : PAshArgument;
    name        : PChar;
    length      : uint32;
    index       : uint32;
    previous    : PAshValue;
    results     : PAshValue;
    success     : Boolean;

begin
    InvokeWithOutputCapture := false;
    outVariable := BoundArgument(arguments, '-OutVariable');
    if (command^.Handler = nil) and not command^.Advanced then outVariable := nil;
    if outVariable = nil then exit(InvokeBoundHandler(session, command, arguments, setName, scriptRoot));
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

function InvokeWithBinding(var session : TAshSession; command : PAshCommand; arguments : PAshArgument; scriptRoot : Boolean) : Boolean;
const
    ACTION_PARAMETERS : array[TAshDiagnosticKind] of PChar = ('-ErrorAction', '-WarningAction', '-Verbose', '-Debug', '-InformationAction');
    CAPTURE_PARAMETERS : array[TAshDiagnosticKind] of PChar = ('-ErrorVariable', '-WarningVariable', nil, nil, '-InformationVariable');
var
    frame    : TAshDiagnosticFrame;
    kind     : TAshDiagnosticKind;
    argument : PAshArgument;
    setName  : PChar;
    success  : Boolean;

begin
    InvokeWithBinding := false;
    if scriptRoot and (session.PipelineInput <> nil) and not command^.AcceptsPipeline then begin
        WriteError(session, 'Ash: this script does not support object pipeline input.');
        exit;
    end;
    if not SelectParameterSet(session, command, arguments, setName) then exit;
    frame.Parent := session.Diagnostics;
    frame.CommandName := command^.Name;
    frame.CmdletObject := nil;
    frame.SupportsShouldProcess := command^.SupportsShouldProcess;
    frame.ConfirmImpact := command^.ConfirmImpact;
    frame.WhatIfMode := aisInherited;
    frame.ConfirmMode := aisInherited;
    frame.PreferenceScope := nil;
    frame.ConfirmationAll := aisInherited;
    if command^.SupportsShouldProcess then begin
        argument := BoundArgument(arguments, '-WhatIf');
        if argument <> nil then begin
            if CommonSwitchEnabled(argument) then frame.WhatIfMode := aisEnabled else frame.WhatIfMode := aisDisabled;
        end;
        argument := BoundArgument(arguments, '-Confirm');
        if argument <> nil then begin
            if CommonSwitchEnabled(argument) then frame.ConfirmMode := aisEnabled else frame.ConfirmMode := aisDisabled;
        end;
    end;
    for kind := Low(TAshDiagnosticKind) to High(TAshDiagnosticKind) do begin
        frame.Actions[kind] := adaInherited;
        frame.Captures[kind] := nil;
    end;
    success := true;
    if (command^.Handler <> nil) or command^.Advanced then begin
        for kind := Low(TAshDiagnosticKind) to High(TAshDiagnosticKind) do begin
            argument := BoundArgument(arguments, ACTION_PARAMETERS[kind]);
            if argument <> nil then begin
                if kind in [adVerbose, adDebug] then begin
                    if CommonSwitchEnabled(argument) then frame.Actions[kind] := adaContinue
                    else frame.Actions[kind] := adaSilentlyContinue;
                end
                else if not ParseDiagnosticAction(argument^.Value, frame.Actions[kind]) then begin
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
                if argument <> nil then success := PrepareDiagnosticCapture(session, argument, frame.Captures[kind]);
                if not success then break;
            end;
    end;
    if success then begin
        session.Diagnostics := @frame;
        success := InvokeWithOutputCapture(session, command, arguments, setName, scriptRoot);
        session.Diagnostics := frame.Parent;
    end;
    for kind := Low(TAshDiagnosticKind) to High(TAshDiagnosticKind) do ReleaseValue(session.Arena^, frame.Captures[kind]);
    InvokeWithBinding := success;
end;

function ScriptArgumentValue(var session : TAshSession; argument : PAshArgument; var value : PAshValue) : Boolean;
begin
    value := nil;
    if argument^.IsScriptBlock then begin
        WriteError(session, 'Ash: script blocks as function parameter values are not supported yet.');
        exit(false);
    end;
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
    number    : sint64;
    digits    : array[0..20] of char;
    valid     : Boolean;
    fraction  : TAshDecimal;

begin
    if valueType = aptAny then exit(true);
    converted := nil;
    valid := true;
    case valueType of
        aptString: converted := NewText(session.Arena^, ValueText(value, @digits[0]));
        aptBoolean: converted := NewBoolean(session.Arena^, ValueTruthy(value));
        aptHashtable: begin
            if (value = nil) or (value^.Kind = avHashtable) then exit(true);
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
        aptInt32, aptInt64: begin
            number := 0;
            if value <> nil then begin
                case value^.Kind of
                    avInteger: number := value^.Number;
                    avBoolean: number := Ord(value^.Truth);
                    avDecimal: begin
                        fraction := value^.Fraction;
                        valid := DecimalInteger(fraction, number);
                    end;
                    avText: valid := ParseDecimal(value^.Text, fraction) and DecimalInteger(fraction, number);
                    else valid := false;
                end;
            end;
            if (valueType = aptInt32) and ((number < Low(sint32)) or (number > High(sint32))) then valid := false;
            if valid then converted := NewInteger(session.Arena^, number);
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

function ConvertParameterValue(var session : TAshSession; parameter : PAshParameter; var value : PAshValue) : Boolean;
var
    converted : PAshValue;
    member    : PAshValue;
    item      : PAshValueItem;
    valid     : Boolean;

begin
    if not parameter^.IsArray and (parameter^.Kind <> apkRemaining) then exit(ConvertScriptValue(session, parameter^.ValueType, value));
    if value = nil then exit(true);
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
        if value^.Kind = avArray then exit(value^.Count <> 0);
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
        if value^.Kind = avArray then number := value^.Count else number := 1;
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

begin
    if parameter^.Validations = nil then exit(true);
    rule := parameter^.Validations^.Properties;
    while rule <> nil do begin
        if (value <> nil) and (value^.Kind = avArray) and not SameName(rule^.Name, 'ValidateCount') then begin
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
        value := NewBoolean(session.Arena^, true);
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
        ((value^.Kind = avArray) and (value^.Count = 0)) then begin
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
            matched := PipelineParameterValue(parameter, rule, recordValue, value);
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
    if not command^.Advanced and not command^.NamedBlocks then begin
        if not BindScriptVariables(session, command, arguments, setName, nil, nil) then exit(false);
        exit(ExecuteSource(session, body, command^.BodyLength));
    end;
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
    if (frame^.WhatIfMode <> aisInherited) or (whatIf <> ((variable <> nil) and ValueTruthy(variable^.Value))) then begin
        value := NewBoolean(session.Arena^, whatIf);
        success := (value <> nil) and StoreVariable(session, '$WhatIfPreference', value);
        ReleaseValue(session.Arena^, value);
        if whatIf then frame^.WhatIfMode := aisEnabled else frame^.WhatIfMode := aisDisabled;
    end;
    variable := FindVariable(session.Scope, 'ConfirmPreference', true);
    localImpact := aciHigh;
    if variable <> nil then ParseConfirmImpact(ValueText(variable^.Value, @digits[0]), localImpact);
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
        if success then success := ExecuteBoundScript(session, command, arguments, setName, body);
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
            command := FindModuleCommand(ownerModule, name);
            if (command <> nil) and command^.Exported and command^.Unqualified then begin
                if command^.AliasTarget <> nil then exit(command);
                if ResolveCommand = nil then ResolveCommand := command
                else if (command^.Handler = nil) and ((ResolveCommand^.Handler <> nil) or
                    (ownerModule^.ScopeDepth > ResolveCommand^.Owner^.ScopeDepth)) then ResolveCommand := command;
            end;
        end;
        ownerModule := ownerModule^.Next;
    end;
    moduleScope := session.Scope;
    while (moduleScope <> nil) and (moduleScope^.ModuleOwner = nil) do moduleScope := moduleScope^.Parent;
    if moduleScope <> nil then begin
        moduleCommand := FindModuleCommand(moduleScope^.ModuleOwner, name);
        if (moduleCommand <> nil) and ((ResolveCommand = nil) or (ResolveCommand^.Owner^.ScopeDepth <= moduleScope^.Depth)) then ResolveCommand := moduleCommand;
    end;
end;

function InvokeCommand(var session : TAshSession; name : PChar; arguments : PAshArgument) : Boolean;
var
    command : PAshCommand;
    hops    : uint32;

begin
    InvokeCommand := false;
    command := ResolveCommand(session, name);
    hops := 0;
    while (command <> nil) and (command^.AliasTarget <> nil) do begin
        if hops = 32 then begin
            WriteError(session, 'Ash: alias resolution depth exceeded.');
            exit;
        end;
        inc(hops);
        name := command^.AliasTarget;
        command := ResolveCommand(session, name);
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
    command := ResolveCommand(session, name);
    if command = nil then begin
        if not AutoLoadCommand(session, name, loaded) then exit(false);
        if loaded then command := ResolveCommand(session, name);
    end;
    hops := 0;
    while (command <> nil) and (command^.AliasTarget <> nil) do begin
        if hops = 32 then begin
            WriteError(session, 'Ash: alias resolution depth exceeded.');
            exit(false);
        end;
        inc(hops);
        name := command^.AliasTarget;
        command := ResolveCommand(session, name);
        if command = nil then begin
            if not AutoLoadCommand(session, name, loaded) then exit(false);
            if loaded then command := ResolveCommand(session, name);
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
        if values^.Kind = avArray then begin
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
    if (values <> nil) and (values^.Kind = avArray) then begin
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
        end else ExecuteControl := ExecuteStatement(session, lexer, ended);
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
        if (name = nil) or MatchWildcard(variable^.Name, name^.Value) then begin
            found := true;
            success := EmitVariableRecord(session^, variable^.Name, variable^.Value, valueOnly);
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

function ChangeVariables(context : Pointer; arguments : PAshArgument; remove : Boolean) : Boolean;
var
    session  : PAshSession;
    scope    : PAshScope;
    name     : PAshArgument;
    variable : PAshVariable;
    previous : PAshVariable;
    next     : PAshVariable;
    found    : Boolean;

begin
    session := PAshSession(context);
    name := BoundArgument(arguments, '-Name');
    scope := CmdletVariableScope(session^, arguments);
    if (name = nil) or (scope = nil) then exit(false);
    variable := scope^.Variables;
    previous := nil;
    found := false;
    while variable <> nil do begin
        next := variable^.Next;
        if MatchWildcard(variable^.Name, name^.Value) then begin
            found := true;
            if not ShouldProcess(session^, variable^.Name, nil) then begin
                previous := variable;
                variable := next;
                continue;
            end;
            if SameName(variable^.Name, 'Error') then begin
                if remove then begin
                    WriteError(session^, 'Ash: the Error automatic variable is read-only.');
                    exit(false);
                end;
                ClearErrorHistory(session^);
                previous := variable;
                variable := next;
                continue;
            end;
            ReleaseValue(session^.Arena^, variable^.Value);
            variable^.Value := nil;
            if remove then begin
                if previous = nil then scope^.Variables := next else previous^.Next := next;
                ArenaFree(session^.Arena^, variable^.Name);
                ArenaFree(session^.Arena^, variable);
            end else previous := variable;
        end else previous := variable;
        variable := next;
    end;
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
       AddProperty(session.Arena^, value, 'ExportedCommands', names, false) then MakeModuleRecord := value
    else ReleaseValue(session.Arena^, value);
end;

function ModuleRecord(var session : TAshSession; owner : PAshModule) : PAshValue;
var
    names   : PAshValue;
    command : PAshCommand;
    text    : PAshValue;
    success : Boolean;

begin
    ModuleRecord := nil;
    if owner = nil then exit;
    names := NewArray(session.Arena^);
    if names = nil then exit;
    success := true;
    command := owner^.Commands;
    while success and (command <> nil) do begin
        if command^.Exported and (command^.AliasTarget = nil) then begin
            text := NewText(session.Arena^, command^.Name);
            success := (text <> nil) and AppendValue(session.Arena^, names, text);
            ReleaseValue(session.Arena^, text);
        end;
        command := command^.Next;
    end;
    if success then ModuleRecord := MakeModuleRecord(session, owner^.Name, owner^.Path, owner^.RootPath, owner^.Version, owner^.Descriptor, names);
    ReleaseValue(session.Arena^, names);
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
        if (owner^.ScopeOwner = nil) and not owner^.Loading and (not available or (owner^.Path = nil)) and ModuleNameMatches(owner, pattern) then begin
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
        if (owner^.PrivateScope <> nil) and ModuleNameMatches(owner, filter^.Value) then begin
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
    item    : PAshArgument;
    pattern : PAshValueItem;
    value   : PAshValue;
    success : Boolean;

begin
    session := PAshSession(context);
    owner := session^.ImportingModule;
    if (owner = nil) or (session^.Scope <> PAshScope(owner^.PrivateScope)) then begin
        WriteError(session^, 'Export-ModuleMember: invoke during module initialization.');
        exit(false);
    end;
    if owner^.ExportPatterns = nil then owner^.ExportPatterns := NewArray(session^.Arena^);
    success := owner^.ExportPatterns <> nil;
    item := arguments;
    while success and (item <> nil) do begin
        if not item^.NamedToken and (item^.Binding <> nil) and SameName(item^.Binding^.Name, '-Function') then begin
            if (item^.Resolved <> nil) and (item^.Resolved^.Kind = avArray) then begin
                pattern := item^.Resolved^.First;
                while success and (pattern <> nil) do begin
                    success := (pattern^.Value <> nil) and (pattern^.Value^.Kind = avText) and
                        AppendValue(session^.Arena^, owner^.ExportPatterns, pattern^.Value);
                    pattern := pattern^.Next;
                end;
            end else begin
                value := NewText(session^.Arena^, item^.Value);
                success := (value <> nil) and AppendValue(session^.Arena^, owner^.ExportPatterns, value);
                ReleaseValue(session^.Arena^, value);
            end;
        end;
        item := item^.Next;
    end;
    CmdExportModuleMember := success;
end;

function RegisterSessionCommands(var arena : TAshArena; ownerModule : PAshModule) : Boolean;
begin
    RegisterSessionCommands :=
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
        AddParameter(arena, ownerModule, 'Export-ModuleMember', '-Function', apkList, 0, true);
end;

end.
