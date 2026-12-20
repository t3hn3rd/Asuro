unit app.lesh;

interface

implementation

uses
    core.ds.lists,
    core.ds.hashmap,
    core.ds.circ,
    core.ds.types,
    core.strings,
    core.util,
    driver.storage.vfs,
    driver.storage.filedispatch,
    io.stdio,
    memory.heap,
    proc.client,
    proc.env,
    proc.mgr,
    proc.types,
    proc.virtual;

const
    MAX_LINE = 1024;
    HIST_SIZE = 10;
    FORWARD_CAPACITY = 4096;

type
    PJob = ^TJob;
    TJob = record
        Child    : TChildProcess;
        Number   : uint32;
        Name     : array[0..31] of char;
        IsDocument : Boolean;
        Document : PProcessContext;
    end;

    PShellState = ^TShellState;
    TShellState = record
        Context     : PProcessContext;
        Line        : TCommandBuffer;
        LineLength  : uint32;
        Caret       : uint32;
        History     : array[0..HIST_SIZE - 1] of TCommandBuffer;
        HistoryHead : uint32;
        HistoryCount : uint32;
        HistoryPos  : sint32;
        SavedLine   : TCommandBuffer;
        SavedLength : uint32;
        EscapeState : uint8;
        CSIParam    : uint32;
        DirectoryStack : PLinkedListBase;
        Jobs        : PDList;
        Foreground  : PJob;
        NextJob     : uint32;
        Running     : Boolean;
        PendingInput : Boolean;
        InputByte   : char;
        ForwardInput : PCircularQueue;
        CloseInputPending : Boolean;
    end;

var
    executable : TVirtualExecutable;

procedure Print(state : PShellState; text : PChar);
begin
    bufWriteStr(state^.Context^.StdOut, text);
end;

procedure PrintChar(state : PShellState; value : char);
begin
    bufWriteChar(state^.Context^.StdOut, value);
end;

procedure Prompt(state : PShellState);
var
    cwd : PChar;

begin
    cwd := GetWorkingDirectory;
    Print(state, 'asuro:');
    if cwd <> nil then Print(state, cwd) else Print(state, '/');
    Print(state, '> ');
    if cwd <> nil then kfree(void(cwd));
end;

procedure ResetLine(state : PShellState);
begin
    state^.LineLength := 0;
    state^.Caret := 0;
    state^.Line[0] := 0;
    state^.HistoryPos := -1;
    state^.EscapeState := 0;
end;

procedure MoveCaret(state : PShellState; count : uint32; direction : char);
var
    digits : PChar;

begin
    if count = 0 then exit;
    digits := intToString(count);
    Print(state, #27'[');
    Print(state, digits);
    PrintChar(state, direction);
    kfree(void(digits));
end;

procedure RedrawLine(state : PShellState);
begin
    Print(state, #13#27'[2K');
    Prompt(state);
    Print(state, PChar(@state^.Line[0]));
    MoveCaret(state, state^.LineLength - state^.Caret, 'D');
end;

procedure HistoryMove(state : PShellState; older : Boolean);
var
    index : uint32;

begin
    if older then begin
        if state^.HistoryCount = 0 then exit;
        if state^.HistoryPos = -1 then begin
            state^.SavedLength := state^.LineLength;
            memcpy(uint32(@state^.Line[0]), uint32(@state^.SavedLine[0]), state^.LineLength + 1);
        end;
        if state^.HistoryPos + 1 >= sint32(state^.HistoryCount) then exit;
        inc(state^.HistoryPos);
    end else begin
        if state^.HistoryPos < 0 then exit;
        dec(state^.HistoryPos);
    end;
    if state^.HistoryPos < 0 then begin
        state^.LineLength := state^.SavedLength;
        memcpy(uint32(@state^.SavedLine[0]), uint32(@state^.Line[0]), state^.LineLength + 1);
    end else begin
        index := (state^.HistoryHead + HIST_SIZE - 1 - uint32(state^.HistoryPos)) mod HIST_SIZE;
        state^.LineLength := stringSize(PChar(@state^.History[index][0]));
        memcpy(uint32(@state^.History[index][0]), uint32(@state^.Line[0]), state^.LineLength + 1);
    end;
    state^.Caret := state^.LineLength;
    RedrawLine(state);
end;

function PathArgument(params : PParamList) : PChar;
var
    item : PParamList;
    path : PChar;
    part : PChar;
    next : PChar;

begin
    PathArgument := nil;
    if (params = nil) or (params^.Next = nil) or (params^.Next^.Param = nil) then exit;
    item := params^.Next;
    path := stringCopy(item^.Param);
    item := item^.Next;
    while (item <> nil) and (item^.Param <> nil) do begin
        part := stringConcat(' ', item^.Param);
        next := stringConcat(path, part);
        kfree(void(part));
        kfree(void(path));
        path := next;
        item := item^.Next;
    end;
    PathArgument := path;
end;

function ChangePath(state : PShellState; path : PChar) : Boolean;
var
    resultCode : TIsPathValid;

begin
    resultCode := ChangeDirectory(path);
    ChangePath := resultCode = pvDirectory;
    if resultCode = pvDirectory then exit;
    Print(state, '"');
    Print(state, path);
    if resultCode = pvFile then Print(state, '" is not a directory.'#10)
    else Print(state, '" is not a valid path.'#10);
end;

procedure ListDirectory(state : PShellState; params : PParamList);
var
    path : PChar;
    cwd  : PChar;
    map  : PHashMap;
    item : PHashItem;
    i    : uint32;

begin
    path := PathArgument(params);
    if path = nil then path := stringCopy('.');
    cwd := GetWorkingDirectory;
    map := GetDirectoryListingFrom(path, cwd);
    if map = nil then Print(state, 'Could not list directory.'#10)
    else begin
        i := 0;
        while i < map^.Size do begin
            item := map^.Table[i];
            while item <> nil do begin
                Print(state, ' ');
                Print(state, item^.Key);
                PrintChar(state, #10);
                item := item^.Next;
            end;
            inc(i);
        end;
        FreeDirectoryListing(map);
    end;
    kfree(void(path));
    kfree(void(cwd));
end;

procedure PushDirectory(state : PShellState; params : PParamList);
var
    cwd  : PChar;
    path : PChar;

begin
    cwd := GetWorkingDirectory;
    if cwd = nil then exit;
    path := PathArgument(params);
    if (path = nil) or ChangePath(state, path) then begin
        STRLL_Add(state^.DirectoryStack, cwd);
        Print(state, cwd);
        Print(state, ' saved to stack.'#10);
    end else kfree(void(cwd));
    if path <> nil then kfree(void(path));
end;

procedure PopDirectory(state : PShellState);
var
    index : uint32;
    cwd   : PChar;

begin
    if STRLL_Size(state^.DirectoryStack) = 0 then begin
        Print(state, 'No working directory in the stack!'#10);
        exit;
    end;
    index := STRLL_Size(state^.DirectoryStack) - 1;
    cwd := STRLL_Get(state^.DirectoryStack, index);
    if ChangePath(state, cwd) then begin
        Print(state, cwd);
        Print(state, ' popped from the stack.'#10);
    end;
    STRLL_Delete(state^.DirectoryStack, index);
end;

function JobAt(state : PShellState; index : uint32) : PJob;
var
    slot : ^uint32;

begin
    JobAt := nil;
    slot := DL_Get(state^.Jobs, index);
    if slot <> nil then JobAt := PJob(slot^);
end;

procedure PrintJobNumber(state : PShellState; job : PJob);
var
    value : PChar;

begin
    PrintChar(state, '[');
    value := intToString(job^.Number);
    Print(state, value);
    kfree(void(value));
    Print(state, '] ');
end;

procedure ListJobs(state : PShellState);
var
    index : uint32;
    job   : PJob;
    handle : TFileHandle;
    status : array[0..15] of char;
    count  : uint32;

begin
    if DL_Size(state^.Jobs) = 0 then Print(state, 'No background jobs.'#10);
    index := 0;
    while index < DL_Size(state^.Jobs) do begin
        job := JobAt(state, index);
        PrintJobNumber(state, job);
        handle := OpenProcessFile(job^.Child.PID, 'status', omRead);
        if handle <> 0 then begin
            count := ReadFile(handle, 0, PUInt8(@status[0]), 15);
            status[count] := #0;
            CloseFile(handle);
            Print(state, @status[0]);
        end else Print(state, 'Done');
        Print(state, '  ');
        Print(state, @job^.Name[0]);
        PrintChar(state, #10);
        inc(index);
    end;
end;

procedure BringForeground(state : PShellState);
begin
    if DL_Size(state^.Jobs) = 0 then begin
        Print(state, 'No background jobs.'#10);
        exit;
    end;
    state^.Foreground := JobAt(state, 0);
    DL_Delete(state^.Jobs, 0);
    Print(state, @state^.Foreground^.Name[0]);
    PrintChar(state, #10);
end;

function Builtin(state : PShellState; params : PParamList) : Boolean;
var
    name : PChar;
    path : PChar;

begin
    name := params^.Param;
    Builtin := true;
    if stringEqualsCI(name, 'help') then begin
        Print(state, 'Shell built-ins:'#10'  help          Show this list'#10'  clear         Clear the screen'#10'  cd <path>     Change directory'#10);
        Print(state, '  ls [path]     List a directory'#10'  pushd [path]  Save and change directory'#10'  popd          Restore the saved directory'#10);
        Print(state, '  jobs          List background jobs'#10'  fg            Bring a job to the foreground'#10'  exit          Exit the shell'#10);
        Print(state, 'Use <command> --help for an executable command.'#10);
    end else if stringEqualsCI(name, 'clear') then Print(state, #27'[2J'#27'[H')
    else if stringEqualsCI(name, 'cd') then begin
        path := PathArgument(params);
        if path <> nil then begin
            ChangePath(state, path);
            kfree(void(path));
        end;
    end else if stringEqualsCI(name, 'ls') then ListDirectory(state, params)
    else if stringEqualsCI(name, 'pushd') then PushDirectory(state, params)
    else if stringEqualsCI(name, 'popd') then PopDirectory(state)
    else if stringEqualsCI(name, 'jobs') then ListJobs(state)
    else if stringEqualsCI(name, 'fg') then BringForeground(state)
    else if stringEqualsCI(name, 'exit') then state^.Running := false
    else Builtin := false;
end;

function ResolveCommand(name : PChar) : PChar;
var
    lowered : PChar;
    path    : PChar;
    search  : PChar;
    cursor  : PChar;
    segment : PChar;
    cwd     : PChar;
    directory : PChar;

begin
    if not stringContains(name, '/') and not stringEquals(name, '.') and not stringEquals(name, '..') then begin
        lowered := stringToLower(name);
        search := GetEnvironmentVariable(CurrentProcess, 'PATH');
        if search <> nil then search := stringCopy(search);
        cwd := GetWorkingDirectory;
        cursor := search;
        while (cursor <> nil) and (cwd <> nil) do begin
            segment := cursor;
            while not (cursor^ in [':', #0]) do inc(cursor);
            if cursor^ = #0 then cursor := nil
            else begin
                cursor^ := #0;
                inc(cursor);
            end;
            directory := nil;
            if (segment^ <> #0) and (ChangeDirectoryFrom(segment, cwd, directory) = pvDirectory) then begin
                path := MakeAbsolutePathFrom(name, directory);
                if (path = nil) or (PathValid(path) <> pvFile) then begin
                    FreePath(path);
                    path := nil;
                    if lowered <> nil then path := MakeAbsolutePathFrom(lowered, directory);
                end;
                FreePath(directory);
                if (path <> nil) and (PathValid(path) = pvFile) then begin
                    kfree(void(lowered));
                    kfree(void(search));
                    FreePath(cwd);
                    exit(path);
                end;
                FreePath(path);
            end;
        end;
        if search <> nil then kfree(void(search));
        FreePath(cwd);
        kfree(void(lowered));
    end;
    ResolveCommand := MakeAbsolutePath(name);
end;

function RemoveBackgroundMarker(params : PParamList) : Boolean;
var
    previous : PParamList;
    item     : PParamList;

begin
    RemoveBackgroundMarker := false;
    previous := params;
    item := params^.Next;
    while (item <> nil) and (item^.Param <> nil) do begin
        if (item^.Next = nil) or (item^.Next^.Param = nil) then begin
            if stringEquals(item^.Param, '&') then begin
                previous^.Next := nil;
                freeParams(item);
                RemoveBackgroundMarker := true;
            end;
            exit;
        end;
        previous := item;
        item := item^.Next;
    end;
end;

procedure ExecuteCommand(state : PShellState; params : PParamList);
var
    path       : PChar;
    background : Boolean;
    job        : PJob;
    slot       : ^uint32;
    length     : uint32;
    pidText    : PChar;

begin
    background := RemoveBackgroundMarker(params);
    path := ResolveCommand(params^.Param);
    if path = nil then exit;
    job := PJob(kalloc(SizeOf(TJob)));
    if job = nil then begin
        kfree(void(path));
        exit;
    end;
    memset(uint32(job), 0, SizeOf(TJob));
    length := stringSize(params^.Param);
    if length > 31 then length := 31;
    memcpy(uint32(params^.Param), uint32(@job^.Name[0]), length);
    if PrepareChild(path, params, job^.Child) then begin
        if not SendControl(job^.Child, 'merge-stderr') then CancelChild(job^.Child)
        else begin
            CloseFile(job^.Child.StdErr);
            job^.Child.StdErr := 0;
            if background then SendControl(job^.Child, 'close-stdin');
            if not SendControl(job^.Child, 'resume') then CancelChild(job^.Child);
        end;
    end else if PathValid(path) = pvFile then begin
        { Preserve the legacy document-opening behaviour for extension handlers. }
        job^.Child.PID := driver.storage.filedispatch.dispatchDocument(path, params);
        if job^.Child.PID <> 0 then begin
            job^.IsDocument := true;
            job^.Document := findByID(job^.Child.PID);
        end;
    end;
    kfree(void(path));
    if job^.Child.PID = 0 then begin
        Print(state, 'Unknown command or executable.'#10);
        kfree(void(job));
        exit;
    end;
    if background then begin
        inc(state^.NextJob);
        job^.Number := state^.NextJob;
        slot := DL_Add(state^.Jobs);
        slot^ := uint32(job);
        PrintJobNumber(state, job);
        pidText := intToString(job^.Child.PID);
        Print(state, pidText);
        kfree(void(pidText));
        PrintChar(state, #10);
    end else state^.Foreground := job;
end;

procedure ExecuteLine(state : PShellState);
var
    params : PParamList;

begin
    PrintChar(state, #10);
    if state^.LineLength > 0 then begin
        memcpy(uint32(@state^.Line[0]), uint32(@state^.History[state^.HistoryHead][0]), state^.LineLength + 1);
        state^.HistoryHead := (state^.HistoryHead + 1) mod HIST_SIZE;
        if state^.HistoryCount < HIST_SIZE then inc(state^.HistoryCount);
        params := getParams(state^.Line);
        if (params <> nil) and (params^.Param <> nil) then
            if not Builtin(state, params) then ExecuteCommand(state, params);
        freeParams(params);
    end;
    ResetLine(state);
    if state^.Running and (state^.Foreground = nil) then Prompt(state);
end;

function DrainStream(handle : TFileHandle; target : POutBuf) : uint32;
var
    bytes : array[0..511] of byte;
    count : uint32;

begin
    DrainStream := 0;
    if handle = 0 then exit;
    count := ReadFile(handle, 0, @bytes[0], SizeOf(bytes));
    if count <> 0 then bufWriteBytes(target, @bytes[0], count);
    DrainStream := count;
end;

function PumpJob(state : PShellState; job : PJob) : Boolean;
var
    code   : uint32;
    output : uint32;
    errors : uint32;

begin
    if job^.IsDocument then exit((job^.Document = nil) or (findByID(job^.Child.PID) <> job^.Document));
    output := DrainStream(job^.Child.StdOut, state^.Context^.StdOut);
    errors := DrainStream(job^.Child.StdErr, state^.Context^.StdErr);
    if not ChildExited(job^.Child, code) then exit(false);
    { Check both queues again after observing completion. }
    output := DrainStream(job^.Child.StdOut, state^.Context^.StdOut);
    errors := DrainStream(job^.Child.StdErr, state^.Context^.StdErr);
    PumpJob := (output < 512) and (errors < 512);
end;

procedure FreeJob(job : PJob);
begin
    if job = nil then exit;
    if not job^.IsDocument then ReleaseChild(job^.Child);
    kfree(void(job));
end;

procedure PumpJobs(state : PShellState);
var
    index : sint32;
    job   : PJob;

begin
    if (state^.Foreground <> nil) and PumpJob(state, state^.Foreground) then begin
        FreeJob(state^.Foreground);
        state^.Foreground := nil;
        state^.PendingInput := false;
        state^.CloseInputPending := false;
        circ_Clear(state^.ForwardInput);
        Prompt(state);
    end;
    for index := sint32(DL_Size(state^.Jobs)) - 1 downto 0 do begin
        job := JobAt(state, uint32(index));
        if PumpJob(state, job) then begin
            PrintChar(state, #10);
            PrintJobNumber(state, job);
            Print(state, 'Done  ');
            Print(state, @job^.Name[0]);
            PrintChar(state, #10);
            FreeJob(job);
            DL_Delete(state^.Jobs, uint32(index));
            if state^.Foreground = nil then RedrawLine(state);
        end;
    end;
end;

procedure InterruptForeground(state : PShellState);
begin
    if state^.Foreground^.IsDocument then proc.mgr.kill(state^.Foreground^.Child.PID)
    else SendControl(state^.Foreground^.Child, 'kill');
    state^.PendingInput := false;
    state^.CloseInputPending := false;
    circ_Clear(state^.ForwardInput);
    Print(state, '^C'#10);
end;

procedure DeleteCharacter(state : PShellState);
begin
    if state^.Caret >= state^.LineLength then exit;
    memcpy(uint32(@state^.Line[state^.Caret + 1]), uint32(@state^.Line[state^.Caret]), state^.LineLength - state^.Caret);
    dec(state^.LineLength);
    Print(state, #27'[K');
    Print(state, PChar(@state^.Line[state^.Caret]));
    MoveCaret(state, state^.LineLength - state^.Caret, 'D');
end;

procedure ShellKey(state : PShellState; value : char);
var
    index : uint32;

begin
    if state^.Foreground <> nil then begin
        if value = #3 then InterruptForeground(state)
        else if not state^.Foreground^.IsDocument then begin
            if value = #4 then state^.CloseInputPending := true
            else if not state^.CloseInputPending then circ_Enqueue(state^.ForwardInput, @value);
        end;
        exit;
    end;
    if state^.EscapeState = 1 then begin
        state^.EscapeState := 0;
        if value = '[' then begin
            state^.EscapeState := 2;
            state^.CSIParam := 0;
        end;
        exit;
    end;
    if state^.EscapeState = 2 then begin
        if value in ['0'..'9'] then begin
            if state^.CSIParam < 10000 then state^.CSIParam := state^.CSIParam * 10 + Ord(value) - Ord('0');
            exit;
        end;
        state^.EscapeState := 0;
        case value of
            'A': HistoryMove(state, true);
            'B': HistoryMove(state, false);
            'D': if state^.Caret > 0 then begin
                dec(state^.Caret);
                Print(state, #27'[D');
            end;
            'C': if state^.Caret < state^.LineLength then begin
                inc(state^.Caret);
                Print(state, #27'[C');
            end;
            'H': begin
                MoveCaret(state, state^.Caret, 'D');
                state^.Caret := 0;
            end;
            'F': begin
                MoveCaret(state, state^.LineLength - state^.Caret, 'C');
                state^.Caret := state^.LineLength;
            end;
            '~': if state^.CSIParam = 3 then DeleteCharacter(state);
        end;
        exit;
    end;
    case value of
        #27: state^.EscapeState := 1;
        #3: begin
            MoveCaret(state, state^.LineLength - state^.Caret, 'C');
            ResetLine(state);
            Print(state, '^C'#10);
            Prompt(state);
        end;
        #4: if state^.LineLength = 0 then state^.Running := false;
        #10, #13: begin
            MoveCaret(state, state^.LineLength - state^.Caret, 'C');
            ExecuteLine(state);
        end;
        #8, #127: if state^.Caret > 0 then begin
            dec(state^.Caret);
            Print(state, #27'[D');
            DeleteCharacter(state);
        end;
        ' '..'~': if state^.LineLength < MAX_LINE - 1 then begin
            index := state^.LineLength;
            while index > state^.Caret do begin
                state^.Line[index] := state^.Line[index - 1];
                dec(index);
            end;
            state^.Line[state^.Caret] := byte(value);
            inc(state^.LineLength);
            state^.Line[state^.LineLength] := 0;
            Print(state, PChar(@state^.Line[state^.Caret]));
            inc(state^.Caret);
            MoveCaret(state, state^.LineLength - state^.Caret, 'D');
        end;
    end;
end;

procedure FlushInput(state : PShellState);
var
    index : uint32;

begin
    if (state^.Foreground = nil) or state^.Foreground^.IsDocument then exit;
    for index := 0 to 63 do begin
        if not state^.PendingInput then state^.PendingInput := circ_Dequeue(state^.ForwardInput, @state^.InputByte);
        if not state^.PendingInput then break;
        if WriteFile(state^.Foreground^.Child.StdIn, 0, PUInt8(@state^.InputByte), 1) <> 1 then break;
        state^.PendingInput := false;
    end;
    if state^.CloseInputPending and not state^.PendingInput and circ_IsEmpty(state^.ForwardInput) then begin
        SendControl(state^.Foreground^.Child, 'close-stdin');
        state^.CloseInputPending := false;
    end;
end;

procedure CleanupJob(job : PJob);
begin
    if job = nil then exit;
    if (job^.Document <> nil) and (findByID(job^.Child.PID) = job^.Document) then proc.mgr.kill(job^.Child.PID);
    kfree(void(job));
end;

procedure Cleanup(handle : void);
var
    state : PShellState;
    index : uint32;

begin
    state := PShellState(handle);
    CleanupJob(state^.Foreground);
    if state^.Jobs <> nil then begin
        index := 0;
        while index < DL_Size(state^.Jobs) do begin
            CleanupJob(JobAt(state, index));
            inc(index);
        end;
        DL_Free(state^.Jobs);
    end;
    if state^.DirectoryStack <> nil then STRLL_Free(state^.DirectoryStack);
    circ_Free(state^.ForwardInput);
    kfree(void(state));
end;

procedure Main(ctx : PProcessContext);
var
    state : PShellState;
    value : char;
    count : uint32;
    index : uint32;

begin
    if (ctx^.StdIn = nil) or (ctx^.StdOut = nil) then exit;
    state := PShellState(kalloc(SizeOf(TShellState)));
    if state = nil then exit;
    memset(uint32(state), 0, SizeOf(TShellState));
    state^.Context := ctx;
    state^.DirectoryStack := STRLL_New;
    state^.Jobs := DL_New(SizeOf(uint32));
    state^.ForwardInput := circ_New(FORWARD_CAPACITY, 1);
    if (state^.DirectoryStack = nil) or (state^.Jobs = nil) or (state^.ForwardInput = nil) then begin
        Cleanup(void(state));
        exit;
    end;
    proc.mgr.bindResource(ctx, rkCustom, void(state), @Cleanup);
    ResetLine(state);
    state^.Running := true;
    Print(state, 'Asuro Legacy Shell'#10'Type HELP for shell built-ins.'#10#10);
    Prompt(state);
    while state^.Running and not (ctx^.PendingMsg in [smTerminate, smKill]) do begin
        PumpJobs(state);
        FlushInput(state);
        for index := 0 to 63 do begin
            count := bufReadInput(ctx^.StdIn, @value, 1);
            if count = 0 then break;
            ShellKey(state, value);
            if not state^.Running then break;
        end;
        FlushInput(state);
        if not state^.Running then break;
        if (state^.Foreground = nil) and (DL_Size(state^.Jobs) = 0) then begin
            if bufReadBlocking(ctx^.StdIn, @value, 1) <> 0 then ShellKey(state, value)
            else if ctx^.StdIn^.Closed then state^.Running := false;
        end else proc.mgr.proc_sleep_ms(10);
    end;
end;

initialization
    executable.Path := '/bin/app/lesh';
    executable.DisplayName := 'lesh';
    executable.EntryPoint := @Main;
    executable.DefaultPriority := 1;
    proc.virtual.RegisterExecutable(executable);

end.
