unit ash.modules.jobs;

interface

uses
    ash.memory,
    ash.modules;

function RegisterJobCommands(var arena : TAshArena; ownerModule : PAshModule) : Boolean;

implementation

uses
    ash.runtime,
    ash.jobs,
    ash.values,
    ash.strings;

type
    TAshJobAction = (
        jaGet,
        jaReceive,
        jaWait,
        jaStop,
        jaRemove
    );

function MatchesJobValue(value : PAshValue; id : uint32) : Boolean;
var
    item     : PAshValueItem;
    member   : PAshProperty;
    number   : sint64;

begin
    MatchesJobValue := false;
    if value = nil then exit;
    case value^.Kind of
        avInteger: MatchesJobValue := value^.Number = id;
        avText: if ParseInteger(value^.Text, number) then MatchesJobValue := number = id;
        avObject, avHashtable: begin
            member := FindProperty(value, 'Id');
            if member <> nil then MatchesJobValue := MatchesJobValue(member^.Value, id);
        end;
        avArray: begin
            item := value^.First;
            while item <> nil do begin
                if MatchesJobValue(item^.Value, id) then exit(true);
                item := item^.Next;
            end;
        end;
    end;
end;

function EmitJob(var session : TAshSession; job : PAshJob) : Boolean;
var
    value : PAshValue;

begin
    value := JobValue(session.Arena^, job);
    EmitJob := (value <> nil) and EmitValue(session, value);
    ReleaseValue(session.Arena^, value);
end;

function CmdStartJob(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session : PAshSession;
    script  : PAshArgument;
    value   : PAshValue;

begin
    session := PAshSession(context);
    script := BoundArgument(arguments, '-ScriptBlock');
    if script = nil then begin
        WriteError(session^, 'Start-Job requires a script block.');
        exit(false);
    end;
    if not StartBackgroundJob(session^, script^.Value, value) then exit(false);
    CmdStartJob := EmitValue(session^, value);
    ReleaseValue(session^.Arena^, value);
end;

function ManageJobs(var session : TAshSession; arguments : PAshArgument; action : TAshJobAction) : Boolean;
var
    selector : PAshArgument;
    job      : PAshJob;
    next     : PAshJob;
    number   : sint64;
    matches  : Boolean;
    found    : Boolean;
    success  : Boolean;
    digits   : array[0..10] of char;

begin
    ManageJobs := false;
    selector := BoundArgument(arguments, '-Id');
    if selector = nil then selector := BoundArgument(arguments, '-Job');
    if (selector = nil) and (session.PipelineInput = nil) and (action <> jaGet) then begin
        WriteError(session, 'Ash: a job ID or job object is required.');
        exit;
    end;
    PollJobs(session.Host, session.Arena^, session.Jobs);
    job := session.Jobs.First;
    found := false;
    while job <> nil do begin
        next := job^.Next;
        if selector <> nil then begin
            if selector^.Resolved <> nil then matches := MatchesJobValue(selector^.Resolved, job^.Id)
            else matches := ParseInteger(selector^.Value, number) and (number = job^.Id);
        end else if session.PipelineInput <> nil then matches := MatchesJobValue(session.PipelineInput, job^.Id)
        else matches := true;
        if matches then begin
            found := true;
            success := false;
            case action of
                jaGet: success := EmitJob(session, job);
                jaReceive: begin
                    success := (BoundArgument(arguments, '-Wait') = nil) or WaitJob(session.Host, session.Arena^, session.Jobs, job, session.Console);
                    if success then success := ReceiveJobOutput(session, job, BoundArgument(arguments, '-Keep') <> nil);
                end;
                jaWait:
                    if WaitJob(session.Host, session.Arena^, session.Jobs, job, session.Console) then success := EmitJob(session, job);
                jaStop: begin
                    success := true;
                    if ShouldProcess(session, UInt32Text(job^.Id, @digits[0]), nil) then begin
                        success := StopJob(session.Host, session.Arena^, session.Jobs, job);
                        if success and (BoundArgument(arguments, '-PassThru') <> nil) then success := EmitJob(session, job);
                    end;
                end;
                jaRemove: begin
                    success := true;
                    if ShouldProcess(session, UInt32Text(job^.Id, @digits[0]), nil) then
                        success := RemoveJob(session.Host, session.Arena^, session.Jobs, job, BoundArgument(arguments, '-Force') <> nil);
                end;
            end;
            if not success then begin
                WriteError(session, 'Ash: job operation failed or was cancelled.');
                exit;
            end;
        end;
        job := next;
    end;
    if not found and ((selector <> nil) or (session.PipelineInput <> nil)) then begin
        WriteError(session, 'Ash: job ID was not found.');
        exit;
    end;
    ManageJobs := true;
end;

function CmdGetJob(context : Pointer; arguments : PAshArgument) : Boolean;
begin
    CmdGetJob := ManageJobs(PAshSession(context)^, arguments, jaGet);
end;

function CmdReceiveJob(context : Pointer; arguments : PAshArgument) : Boolean;
begin
    CmdReceiveJob := ManageJobs(PAshSession(context)^, arguments, jaReceive);
end;

function CmdWaitJob(context : Pointer; arguments : PAshArgument) : Boolean;
begin
    CmdWaitJob := ManageJobs(PAshSession(context)^, arguments, jaWait);
end;

function CmdStopJob(context : Pointer; arguments : PAshArgument) : Boolean;
begin
    CmdStopJob := ManageJobs(PAshSession(context)^, arguments, jaStop);
end;

function CmdRemoveJob(context : Pointer; arguments : PAshArgument) : Boolean;
begin
    CmdRemoveJob := ManageJobs(PAshSession(context)^, arguments, jaRemove);
end;

function RegisterJobCommands(var arena : TAshArena; ownerModule : PAshModule) : Boolean;
const
    COMMANDS : array[0..4] of PChar = ('Get-Job', 'Receive-Job', 'Wait-Job', 'Stop-Job', 'Remove-Job');

var
    index : uint32;

begin
    RegisterJobCommands := false;
    if not AddNativeCommand(arena, ownerModule, 'Start-Job', @CmdStartJob, false) or
       not AddNativeCommand(arena, ownerModule, 'Get-Job', @CmdGetJob, true) or
       not AddNativeCommand(arena, ownerModule, 'Receive-Job', @CmdReceiveJob, true) or
       not AddNativeCommand(arena, ownerModule, 'Wait-Job', @CmdWaitJob, true) or
       not AddNativeCommand(arena, ownerModule, 'Stop-Job', @CmdStopJob, true) or
       not AddNativeCommand(arena, ownerModule, 'Remove-Job', @CmdRemoveJob, true) then exit;
    for index := 0 to High(COMMANDS) do begin
        if not AddParameter(arena, ownerModule, COMMANDS[index], '-Id', apkValue, 0, true) then exit;
        if not AddParameter(arena, ownerModule, COMMANDS[index], '-Job', apkValue, -1, true) then exit;
    end;
    RegisterJobCommands :=
        AddParameter(arena, ownerModule, 'Start-Job', '-ScriptBlock', apkScriptBlock, 0, true) and
        AddParameter(arena, ownerModule, 'Receive-Job', '-Wait', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Receive-Job', '-Keep', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Stop-Job', '-PassThru', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Remove-Job', '-Force', apkSwitch, -1, true) and
        AddShouldProcessParameters(arena, FindModuleCommand(ownerModule, 'Stop-Job')) and
        AddShouldProcessParameters(arena, FindModuleCommand(ownerModule, 'Remove-Job')) and
        SetAlias(arena, ownerModule, 'sajb', 'Start-Job') and
        SetAlias(arena, ownerModule, 'gjb', 'Get-Job') and
        SetAlias(arena, ownerModule, 'rcjb', 'Receive-Job') and
        SetAlias(arena, ownerModule, 'wjb', 'Wait-Job') and
        SetAlias(arena, ownerModule, 'spjb', 'Stop-Job') and
        SetAlias(arena, ownerModule, 'rjb', 'Remove-Job');
end;

end.
