unit ash.jobs;

interface

uses
    ash.host,
    ash.memory,
    ash.values;

type
    PAshJobChunk = ^TAshJobChunk;
    TAshJobChunk = record
        Next   : PAshJobChunk;
        Error  : Boolean;
        Length : uint32;
        Data   : array[0..511] of byte;
    end;
    PAshJob = ^TAshJob;
    TAshJob = record
        Next       : PAshJob;
        Id         : uint32;
        Source     : PChar;
        Child      : TAshChild;
        ExitCode   : uint32;
        Finished   : Boolean;
        Stopped    : Boolean;
        Failed     : Boolean;
        Overflow   : Boolean;
        Stored     : uint32;
        First      : PAshJobChunk;
        Last       : PAshJobChunk;
    end;
    TAshJobs = record
        First  : PAshJob;
        NextId : uint32;
        Stored : uint32;
    end;

procedure InitJobs(var jobs : TAshJobs);
procedure FreeJobs(var host : TAshHost; var arena : TAshArena; var jobs : TAshJobs);
function LaunchJob(var host : TAshHost; var arena : TAshArena; var jobs : TAshJobs; source : PChar) : PAshJob;
procedure PollJobs(var host : TAshHost; var arena : TAshArena; var jobs : TAshJobs);
function WaitJob(var host : TAshHost; var arena : TAshArena; var jobs : TAshJobs; job : PAshJob; interactive : Boolean) : Boolean;
function StopJob(var host : TAshHost; var arena : TAshArena; var jobs : TAshJobs; job : PAshJob) : Boolean;
procedure ClearJobOutput(var arena : TAshArena; var jobs : TAshJobs; job : PAshJob);
function RemoveJob(var host : TAshHost; var arena : TAshArena; var jobs : TAshJobs; job : PAshJob; force : Boolean) : Boolean;
function JobValue(var arena : TAshArena; job : PAshJob) : PAshValue;
function ReadJobAwareInput(var host : TAshHost; var arena : TAshArena; var jobs : TAshJobs; buffer : Pointer; length : uint32) : uint32;

implementation

uses
    ash.strings;

procedure InitJobs(var jobs : TAshJobs);
begin
    jobs.First := nil;
    jobs.NextId := 1;
    jobs.Stored := 0;
end;

procedure ClearJobOutput(var arena : TAshArena; var jobs : TAshJobs; job : PAshJob);
var
    chunk : PAshJobChunk;

begin
    while job^.First <> nil do begin
        chunk := job^.First;
        job^.First := chunk^.Next;
        ArenaFree(arena, chunk);
    end;
    job^.Last := nil;
    dec(jobs.Stored, job^.Stored);
    job^.Stored := 0;
end;

function RemoveJob(var host : TAshHost; var arena : TAshArena; var jobs : TAshJobs; job : PAshJob; force : Boolean) : Boolean;
var
    current  : PAshJob;
    previous : PAshJob;

begin
    RemoveJob := false;
    if (job = nil) or (not job^.Finished and not force) then exit;
    current := jobs.First;
    previous := nil;
    while (current <> nil) and (current <> job) do begin
        previous := current;
        current := current^.Next;
    end;
    if current = nil then exit;
    if previous = nil then jobs.First := current^.Next else previous^.Next := current^.Next;
    if current^.Child.PID <> 0 then host.ReleaseChild(host.Context, current^.Child, true);
    ClearJobOutput(arena, jobs, current);
    ArenaFree(arena, current^.Source);
    ArenaFree(arena, current);
    RemoveJob := true;
end;

procedure FreeJobs(var host : TAshHost; var arena : TAshArena; var jobs : TAshJobs);
begin
    while jobs.First <> nil do RemoveJob(host, arena, jobs, jobs.First, true);
end;

function LaunchJob(var host : TAshHost; var arena : TAshArena; var jobs : TAshJobs; source : PChar) : PAshJob;
var
    job  : PAshJob;
    tail : PAshJob;

begin
    LaunchJob := nil;
    if (host.StartJob = nil) or (host.ReadHandle = nil) or (host.WaitHandles = nil) or (host.ControlChild = nil) or (host.ReleaseChild = nil) then exit;
    if (jobs.NextId = 0) or (source = nil) or (source^ = #0) then exit;
    job := PAshJob(ArenaAlloc(arena, SizeOf(TAshJob)));
    if job = nil then exit;
    job^.Next := nil;
    job^.Id := jobs.NextId;
    job^.Source := CopySpan(arena, source, TextLength(source));
    job^.Child.PID := 0;
    job^.ExitCode := 0;
    job^.Finished := false;
    job^.Stopped := false;
    job^.Failed := false;
    job^.Overflow := false;
    job^.Stored := 0;
    job^.First := nil;
    job^.Last := nil;
    if (job^.Source = nil) or not host.StartJob(host.Context, job^.Source, arena, job^.Child) then begin
        if job^.Child.PID <> 0 then host.ReleaseChild(host.Context, job^.Child, true);
        ArenaFree(arena, job^.Source);
        ArenaFree(arena, job);
        exit;
    end;
    inc(jobs.NextId);
    if jobs.First = nil then jobs.First := job
    else begin
        tail := jobs.First;
        while tail^.Next <> nil do tail := tail^.Next;
        tail^.Next := job;
    end;
    LaunchJob := job;
end;

function ReadJobStream(var host : TAshHost; var arena : TAshArena; var jobs : TAshJobs; job : PAshJob; handle : TAshHandle; errorStream : Boolean; var progress : Boolean) : Boolean;
const
    MAX_JOB_OUTPUT = 65536;
    MAX_TOTAL_OUTPUT = 262144;

var
    bytes : array[0..511] of byte;
    count : uint32;
    chunk : PAshJobChunk;
    index : uint32;

begin
    ReadJobStream := true;
    if handle = 0 then exit;
    count := host.ReadHandle(host.Context, handle, @bytes[0], SizeOf(bytes));
    if count = 0 then exit;
    progress := true;
    if (job^.Last <> nil) and (job^.Last^.Error = errorStream) and (count <= SizeOf(job^.Last^.Data) - job^.Last^.Length) then begin
        chunk := job^.Last;
        for index := 0 to count - 1 do chunk^.Data[chunk^.Length + index] := bytes[index];
        inc(chunk^.Length, count);
        exit(true);
    end;
    if (SizeOf(TAshJobChunk) > MAX_JOB_OUTPUT - job^.Stored) or (SizeOf(TAshJobChunk) > MAX_TOTAL_OUTPUT - jobs.Stored) then exit(false);
    chunk := PAshJobChunk(ArenaAlloc(arena, SizeOf(TAshJobChunk)));
    if chunk = nil then exit(false);
    chunk^.Next := nil;
    chunk^.Error := errorStream;
    chunk^.Length := count;
    for index := 0 to count - 1 do chunk^.Data[index] := bytes[index];
    if job^.Last = nil then job^.First := chunk else job^.Last^.Next := chunk;
    job^.Last := chunk;
    inc(job^.Stored, SizeOf(TAshJobChunk));
    inc(jobs.Stored, SizeOf(TAshJobChunk));
end;

procedure PollJob(var host : TAshHost; var arena : TAshArena; var jobs : TAshJobs; job : PAshJob);
var
    progress : Boolean;
    exited   : Boolean;
    count    : uint32;

begin
    if job^.Finished then exit;
    count := 0;
    repeat
        progress := false;
        exited := host.ReadHandle(host.Context, job^.Child.ExitCode, @job^.ExitCode, SizeOf(job^.ExitCode)) = SizeOf(job^.ExitCode);
        if not ReadJobStream(host, arena, jobs, job, job^.Child.Output, false, progress) or not ReadJobStream(host, arena, jobs, job, job^.Child.Error, true, progress) then begin
            job^.Failed := true;
            job^.Overflow := true;
            job^.ExitCode := 1;
            job^.Finished := true;
            host.ReleaseChild(host.Context, job^.Child, true);
            exit;
        end;
        if exited and not progress then begin
            job^.Finished := true;
            if not job^.Stopped then job^.Failed := job^.ExitCode <> 0;
            host.ReleaseChild(host.Context, job^.Child, false);
            exit;
        end;
        inc(count);
    until not progress or (count >= 8);
end;

procedure PollJobs(var host : TAshHost; var arena : TAshArena; var jobs : TAshJobs);
var
    job : PAshJob;

begin
    job := jobs.First;
    while job <> nil do begin
        PollJob(host, arena, jobs, job);
        job := job^.Next;
    end;
end;

procedure WatchJob(job : PAshJob; var handles : array of TAshHandle; var count : uint32);
begin
    if job^.Finished then exit;
    if count + 3 > Length(handles) then exit;
    handles[count] := job^.Child.Output;
    inc(count);
    if job^.Child.Error <> 0 then begin
        handles[count] := job^.Child.Error;
        inc(count);
    end;
    handles[count] := job^.Child.ExitCode;
    inc(count);
end;

function WaitJob(var host : TAshHost; var arena : TAshArena; var jobs : TAshJobs; job : PAshJob; interactive : Boolean) : Boolean;
var
    handles  : array[0..3] of TAshHandle;
    count    : uint32;
    selected : sint32;
    value    : byte;

begin
    WaitJob := false;
    repeat
        PollJobs(host, arena, jobs);
        if job^.Finished then exit(true);
        count := 0;
        if interactive and (host.ConsoleInput <> 0) then begin
            handles[0] := host.ConsoleInput;
            count := 1;
        end;
        WatchJob(job, handles, count);
        if not host.WaitHandles(host.Context, Slice(handles, count), selected) then exit;
        if (selected = 0) and interactive and (host.ConsoleInput <> 0) then begin
            if host.ReadHandle(host.Context, host.ConsoleInput, @value, 1) = 1 then begin
                if value = 3 then exit;
            end else interactive := false;
        end;
    until false;
end;

function StopJob(var host : TAshHost; var arena : TAshArena; var jobs : TAshJobs; job : PAshJob) : Boolean;
begin
    PollJob(host, arena, jobs, job);
    if job^.Finished then exit(true);
    job^.Stopped := true;
    if not host.ControlChild(host.Context, job^.Child, 'kill') then begin
        PollJob(host, arena, jobs, job);
        if not job^.Finished then exit(false);
    end;
    StopJob := WaitJob(host, arena, jobs, job, false);
end;

function JobValue(var arena : TAshArena; job : PAshJob) : PAshValue;
var
    value  : PAshValue;
    state  : PChar;
    name   : array[0..13] of char;
    digits : array[0..10] of char;
    text   : PChar;
    index  : uint32;

begin
    JobValue := nil;
    if job = nil then exit;
    state := 'Running';
    if job^.Finished then begin
        if job^.Stopped then state := 'Stopped'
        else if job^.Failed then state := 'Failed'
        else state := 'Completed';
    end;
    name[0] := 'J';
    name[1] := 'o';
    name[2] := 'b';
    text := UInt32Text(job^.Id, @digits[0]);
    index := 0;
    repeat
        name[index + 3] := text[index];
        inc(index);
    until text[index - 1] = #0;
    value := NewObject(arena);
    if value = nil then exit;
    if AddIntegerProperty(arena, value, 'Id', job^.Id, true) and
       AddTextProperty(arena, value, 'Name', @name[0], true) and
       AddTextProperty(arena, value, 'State', state, true) and
       AddBooleanProperty(arena, value, 'HasMoreData', job^.First <> nil, true) and
       AddTextProperty(arena, value, 'Command', job^.Source, true) and
       AddIntegerProperty(arena, value, 'ExitCode', job^.ExitCode, false) then JobValue := value
    else ReleaseValue(arena, value);
end;

function ReadJobAwareInput(var host : TAshHost; var arena : TAshArena; var jobs : TAshJobs; buffer : Pointer; length : uint32) : uint32;
var
    handles  : array[0..15] of TAshHandle;
    count    : uint32;
    selected : sint32;
    job      : PAshJob;

begin
    ReadJobAwareInput := 0;
    if (jobs.First = nil) or (host.ConsoleInput = 0) then exit(host.ReadInput(host.Context, buffer, length));
    repeat
        PollJobs(host, arena, jobs);
        count := 1;
        handles[0] := host.ConsoleInput;
        job := jobs.First;
        while job <> nil do begin
            WatchJob(job, handles, count);
            job := job^.Next;
        end;
        if count = 1 then exit(host.ReadInput(host.Context, buffer, length));
        if not host.WaitHandles(host.Context, Slice(handles, count), selected) then exit;
        if selected = 0 then exit(host.ReadInput(host.Context, buffer, length));
    until false;
end;

end.
