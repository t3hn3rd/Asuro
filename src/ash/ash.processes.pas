unit ash.processes;

interface

uses
    ash.host,
    ash.memory,
    ash.jobs;

type
    PAshProcessStage = ^TAshProcessStage;
    TAshProcessStage = record
        Next          : PAshProcessStage;
        Previous      : PAshProcessStage;
        ParentRedirect : PAshProcessStage;
        Name          : PChar;
        Arguments     : TAshText;
        InputFile     : TAshFileStream;
        OutputFile    : TAshFileStream;
        ErrorFile     : TAshFileStream;
        MergeError    : Boolean;
        Child         : TAshChild;
        Exited        : Boolean;
        ExitCode      : uint32;
        InputClosed   : Boolean;
        SourceEnded   : Boolean;
        OutputEnded   : Boolean;
        ErrorEnded    : Boolean;
        WriteFailed   : Boolean;
        StopRequested : Boolean;
        InputLength   : uint32;
        InputOffset   : uint32;
        InputBuffer   : array[0..511] of byte;
    end;

function NewProcessStage(var arena : TAshArena) : PAshProcessStage;
procedure FreeProcessStages(var host : TAshHost; var arena : TAshArena; first : PAshProcessStage);
function RunProcesses(var host : TAshHost; var arena : TAshArena; var jobs : TAshJobs; first : PAshProcessStage; var input : TAshText; supplied, interactive : Boolean; writer : TAshWrite; writerContext : Pointer; errorWriter : TAshWrite; errorContext : Pointer; var code : uint32; var failedName : PChar) : TAshExternalResult;

implementation

function NewProcessStage(var arena : TAshArena) : PAshProcessStage;
var
    stage : PAshProcessStage;

begin
    stage := PAshProcessStage(ArenaAlloc(arena, SizeOf(TAshProcessStage)));
    if stage <> nil then begin
        stage^.Next := nil;
        stage^.Previous := nil;
        stage^.ParentRedirect := nil;
        stage^.Name := nil;
        stage^.Arguments.Data := nil;
        stage^.Arguments.Length := 0;
        stage^.InputFile.Handle := 0;
        stage^.OutputFile.Handle := 0;
        stage^.ErrorFile.Handle := 0;
        stage^.MergeError := false;
        stage^.Child.PID := 0;
        stage^.Exited := false;
        stage^.ExitCode := 0;
        stage^.InputClosed := false;
        stage^.SourceEnded := false;
        stage^.OutputEnded := false;
        stage^.ErrorEnded := false;
        stage^.WriteFailed := false;
        stage^.StopRequested := false;
        stage^.InputLength := 0;
        stage^.InputOffset := 0;
    end;
    NewProcessStage := stage;
end;

procedure FreeProcessStages(var host : TAshHost; var arena : TAshArena; first : PAshProcessStage);
var
    stage : PAshProcessStage;

begin
    while first <> nil do begin
        stage := first;
        first := first^.Next;
        if stage^.Child.PID <> 0 then host.ReleaseChild(host.Context, stage^.Child, not stage^.Exited);
        if stage^.InputFile.Handle <> 0 then host.CloseStream(host.Context, stage^.InputFile);
        if stage^.OutputFile.Handle <> 0 then host.CloseStream(host.Context, stage^.OutputFile);
        if stage^.ErrorFile.Handle <> 0 then host.CloseStream(host.Context, stage^.ErrorFile);
        ArenaFree(arena, stage^.Arguments.Data);
        ArenaFree(arena, stage);
    end;
end;

function WriteAll(var host : TAshHost; var fileStream : TAshFileStream; writer : TAshWrite; context, buffer : Pointer; length : uint32) : Boolean;
var
    offset : uint32;
    count  : uint32;

begin
    offset := 0;
    while offset < length do begin
        if fileStream.Handle <> 0 then count := host.WriteStream(host.Context, fileStream, Pointer(PtrUInt(buffer) + offset), length - offset)
        else count := writer(context, Pointer(PtrUInt(buffer) + offset), length - offset);
        if (count = 0) or (count > length - offset) then exit(false);
        inc(offset, count);
    end;
    WriteAll := true;
end;

function PipeConnected(stage : PAshProcessStage) : Boolean;
begin
    PipeConnected := (stage^.Next <> nil) and (stage^.OutputFile.Handle = 0);
    if PipeConnected then PipeConnected := stage^.Next^.InputFile.Handle = 0;
end;

function InputPending(stage : PAshProcessStage) : Boolean;
begin
    InputPending := stage^.InputOffset < stage^.InputLength;
end;

function ConsoleCanRead(stage : PAshProcessStage; forwardInput : Boolean) : Boolean;
begin
    ConsoleCanRead := not forwardInput or stage^.Exited or
        (stage^.InputLength - stage^.InputOffset < SizeOf(stage^.InputBuffer));
end;

function ReadOutput(var host : TAshHost; stage : PAshProcessStage; writer : TAshWrite; writerContext : Pointer; var progress : Boolean) : Boolean;
var
    bytes : array[0..511] of byte;
    count : uint32;
    next  : PAshProcessStage;

begin
    ReadOutput := true;
    if stage^.OutputEnded then exit;
    next := stage^.Next;
    if PipeConnected(stage) and not next^.Exited then begin
        if InputPending(next) then exit;
        count := host.ReadHandle(host.Context, stage^.Child.Output, @next^.InputBuffer[0], SizeOf(next^.InputBuffer));
        next^.InputOffset := 0;
        next^.InputLength := count;
    end else begin
        count := host.ReadHandle(host.Context, stage^.Child.Output, @bytes[0], SizeOf(bytes));
        if count > 0 then begin
            if stage^.OutputFile.Handle <> 0 then begin
                if not WriteAll(host, stage^.OutputFile, writer, writerContext, @bytes[0], count) then exit(false);
            end else if next = nil then begin
                if not WriteAll(host, stage^.OutputFile, writer, writerContext, @bytes[0], count) then exit(false);
            end;
        end;
    end;
    if count <> 0 then progress := true
    else if stage^.Exited then begin
        stage^.OutputEnded := true;
        progress := true;
    end;
end;

function ReadError(var host : TAshHost; stage : PAshProcessStage; writer : TAshWrite; writerContext : Pointer; var progress : Boolean) : Boolean;
var
    bytes : array[0..511] of byte;
    count : uint32;

begin
    ReadError := true;
    if stage^.ErrorEnded then exit;
    count := host.ReadHandle(host.Context, stage^.Child.Error, @bytes[0], SizeOf(bytes));
    if count > 0 then begin
        progress := true;
        ReadError := WriteAll(host, stage^.ErrorFile, writer, writerContext, @bytes[0], count);
    end else if stage^.Exited then begin
        stage^.ErrorEnded := true;
        progress := true;
    end;
end;

function SupplyInput(var host : TAshHost; stage : PAshProcessStage; var input : TAshText; var sourceOffset : uint32; supplied, consoleEnded : Boolean; var progress : Boolean) : Boolean;
var
    count : uint32;
    index : uint32;

begin
    SupplyInput := true;
    if stage^.Exited or stage^.InputClosed then exit;
    if not InputPending(stage) and not stage^.SourceEnded then begin
        stage^.InputOffset := 0;
        stage^.InputLength := 0;
        if stage^.InputFile.Handle <> 0 then begin
            count := host.ReadStream(host.Context, stage^.InputFile, @stage^.InputBuffer[0], SizeOf(stage^.InputBuffer));
            stage^.InputLength := count;
            stage^.SourceEnded := count = 0;
        end else if stage^.Previous <> nil then begin
            stage^.SourceEnded := (stage^.Previous^.OutputFile.Handle <> 0) or stage^.Previous^.OutputEnded;
        end else if supplied then begin
            count := input.Length - sourceOffset;
            if count > SizeOf(stage^.InputBuffer) then count := SizeOf(stage^.InputBuffer);
            index := 0;
            while index < count do begin
                stage^.InputBuffer[index] := Ord(input.Data[sourceOffset + index]);
                inc(index);
            end;
            inc(sourceOffset, count);
            stage^.InputLength := count;
            stage^.SourceEnded := sourceOffset = input.Length;
        end else stage^.SourceEnded := consoleEnded;
    end;
    if InputPending(stage) then begin
        count := host.WriteHandle(host.Context, stage^.Child.Input, @stage^.InputBuffer[stage^.InputOffset], stage^.InputLength - stage^.InputOffset);
        if count > 0 then begin
            inc(stage^.InputOffset, count);
            progress := true;
        end;
    end;
    if not InputPending(stage) and stage^.SourceEnded then begin
        if not host.ControlChild(host.Context, stage^.Child, 'close-stdin') then
            if host.ReadHandle(host.Context, stage^.Child.ExitCode, @stage^.ExitCode, SizeOf(stage^.ExitCode)) <> SizeOf(stage^.ExitCode) then exit(false);
        stage^.InputClosed := true;
        progress := true;
    end;
end;

procedure AddWatch(var handles : array of TAshHandle; var count : uint32; handle : TAshHandle);
begin
    if (handle = 0) or (count >= Length(handles)) then exit;
    handles[count] := handle;
    inc(count);
end;

function WaitForProgress(var host : TAshHost; first : PAshProcessStage; watchConsole : Boolean; var consoleReady : Boolean) : Boolean;
var
    handles  : array[0..15] of TAshHandle;
    count    : uint32;
    selected : sint32;
    stage    : PAshProcessStage;

begin
    count := 0;
    if watchConsole then AddWatch(handles, count, host.ConsoleInput);
    stage := first;
    while stage <> nil do begin
        if not stage^.Exited then begin
            AddWatch(handles, count, stage^.Child.ExitCode);
            if InputPending(stage) then AddWatch(handles, count, stage^.Child.Input);
        end;
        if not stage^.OutputEnded then begin
            if not PipeConnected(stage) or stage^.Next^.Exited or not InputPending(stage^.Next) then AddWatch(handles, count, stage^.Child.Output);
        end;
        if not stage^.ErrorEnded then AddWatch(handles, count, stage^.Child.Error);
        stage := stage^.Next;
    end;
    if count = 0 then exit(false);
    WaitForProgress := host.WaitHandles(host.Context, Slice(handles, count), selected);
    consoleReady := watchConsole and (selected = 0);
end;

function RunProcesses(var host : TAshHost; var arena : TAshArena; var jobs : TAshJobs; first : PAshProcessStage; var input : TAshText; supplied, interactive : Boolean; writer : TAshWrite; writerContext : Pointer; errorWriter : TAshWrite; errorContext : Pointer; var code : uint32; var failedName : PChar) : TAshExternalResult;
var
    stage         : PAshProcessStage;
    status        : TAshExternalResult;
    progress      : Boolean;
    completed     : Boolean;
    consoleEnded  : Boolean;
    consoleReady  : Boolean;
    forwardInput  : Boolean;
    watchConsole  : Boolean;
    sourceOffset  : uint32;
    value         : byte;
    count         : uint32;
    running       : Boolean;
    index         : uint32;
    remaining     : uint32;

begin
    RunProcesses := aerFailed;
    code := 1;
    failedName := nil;
    if (first = nil) or (host.StartExternal = nil) or (host.ReadHandle = nil) or (host.WriteHandle = nil) or (host.WaitHandles = nil) or (host.ControlChild = nil) or (host.ReleaseChild = nil) then exit;
    if writer = nil then begin
        writer := host.WriteOutput;
        writerContext := host.Context;
    end;
    if errorWriter = nil then begin
        errorWriter := host.WriteError;
        errorContext := host.Context;
    end;
    stage := first;
    while stage <> nil do begin
        status := host.StartExternal(host.Context, stage^.Name, stage^.Arguments, stage^.MergeError, arena, stage^.Child);
        if status <> aerCompleted then begin
            failedName := stage^.Name;
            exit(status);
        end;
        stage^.ErrorEnded := stage^.Child.Error = 0;
        stage := stage^.Next;
    end;
    sourceOffset := 0;
    consoleEnded := host.ConsoleInput = 0;
    consoleReady := false;
    forwardInput := not supplied and (first^.InputFile.Handle = 0);
    repeat
        PollJobs(host, arena, jobs);
        progress := false;
        completed := true;
        running := false;
        stage := first;
        while stage <> nil do begin
            if not stage^.Exited then begin
                if host.ReadHandle(host.Context, stage^.Child.ExitCode, @stage^.ExitCode, SizeOf(stage^.ExitCode)) = SizeOf(stage^.ExitCode) then begin
                    stage^.Exited := true;
                    progress := true;
                end;
            end;
            if not stage^.Exited then running := true;
            stage := stage^.Next;
        end;
        watchConsole := running and not consoleEnded and (interactive or (forwardInput and not first^.Exited));
        if watchConsole and ConsoleCanRead(first, forwardInput) then begin
            remaining := first^.InputLength - first^.InputOffset;
            if forwardInput and not first^.Exited then begin
                index := 0;
                while index < remaining do begin
                    first^.InputBuffer[index] := first^.InputBuffer[first^.InputOffset + index];
                    inc(index);
                end;
                first^.InputOffset := 0;
                first^.InputLength := remaining;
            end;
            if not interactive and forwardInput and not first^.Exited then begin
                count := host.ReadHandle(host.Context, host.ConsoleInput, @first^.InputBuffer[remaining], SizeOf(first^.InputBuffer) - remaining);
                inc(first^.InputLength, count);
                if count > 0 then progress := true
                else if consoleReady then consoleEnded := true;
            end else begin
                count := host.ReadHandle(host.Context, host.ConsoleInput, @value, 1);
                if count = 1 then begin
                    progress := true;
                    if interactive and (value = 3) then begin
                        code := 130;
                        host.WriteOutput(host.Context, PChar('^C'#10), 3);
                        exit(aerCancelled);
                    end;
                    if interactive and (value = 4) then consoleEnded := true
                    else if forwardInput and not first^.Exited then begin
                        first^.InputBuffer[remaining] := value;
                        inc(first^.InputLength);
                    end;
                end else if consoleReady then consoleEnded := true;
            end;
            consoleReady := false;
        end;
        stage := first;
        while stage <> nil do begin
            if not stage^.Exited and not stage^.StopRequested and PipeConnected(stage) and stage^.Next^.Exited then begin
                if host.ControlChild(host.Context, stage^.Child, 'kill') then begin
                    stage^.StopRequested := true;
                    progress := true;
                end;
            end;
            if not SupplyInput(host, stage, input, sourceOffset, supplied, consoleEnded, progress) then exit;
            if not ReadOutput(host, stage, writer, writerContext, progress) then exit;
            if not ReadError(host, stage, errorWriter, errorContext, progress) then exit;
            if not stage^.Exited or not stage^.OutputEnded or not stage^.ErrorEnded then completed := false;
            if stage^.Next = nil then code := stage^.ExitCode;
            stage := stage^.Next;
        end;
        if completed then exit(aerCompleted);
        if not progress then begin
            watchConsole := running and not consoleEnded and (interactive or (forwardInput and not first^.Exited)) and ConsoleCanRead(first, forwardInput);
            if not WaitForProgress(host, first, watchConsole, consoleReady) then exit;
        end;
    until false;
end;

end.
