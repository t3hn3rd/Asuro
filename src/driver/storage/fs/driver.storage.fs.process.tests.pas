unit driver.storage.fs.process.tests;

interface

procedure Start;

implementation

uses
    arch.x86.bda,
    core.strings,
    core.util,
    driver.storage.types,
    driver.storage.vfs,
    memory.heap,
    proc.mgr,
    proc.types,
    test.harness;

const
    CAPACITY = 4096;
    TEST_WASM_PATH = '/dev/test-stream-wasm';
    ASH_PROMPT = #27'[?2004hAS /> ';
    { WASI _start reads one byte, echoes it, then reads again before returning. }
    TEST_WASM : array[0..174] of uint8 = (
        $00, $61, $73, $6D, $01, $00, $00, $00, $01, $0C, $02, $60, $04, $7F, $7F, $7F,
        $7F, $01, $7F, $60, $00, $00, $02, $44, $02, $16, $77, $61, $73, $69, $5F, $73,
        $6E, $61, $70, $73, $68, $6F, $74, $5F, $70, $72, $65, $76, $69, $65, $77, $31,
        $07, $66, $64, $5F, $72, $65, $61, $64, $00, $00, $16, $77, $61, $73, $69, $5F,
        $73, $6E, $61, $70, $73, $68, $6F, $74, $5F, $70, $72, $65, $76, $69, $65, $77,
        $31, $08, $66, $64, $5F, $77, $72, $69, $74, $65, $00, $00, $03, $02, $01, $01,
        $05, $03, $01, $00, $01, $07, $13, $02, $06, $6D, $65, $6D, $6F, $72, $79, $02,
        $00, $06, $5F, $73, $74, $61, $72, $74, $00, $02, $0A, $33, $01, $31, $00, $41,
        $00, $41, $10, $36, $02, $00, $41, $04, $41, $01, $36, $02, $00, $41, $00, $41,
        $00, $41, $01, $41, $08, $10, $00, $1A, $41, $01, $41, $00, $41, $01, $41, $0C,
        $10, $01, $1A, $41, $00, $41, $00, $41, $01, $41, $08, $10, $00, $1A, $0B
    );

function ReadFixture(data : Pointer; offset : uint32; buffer : PUInt8; length : uint32) : uint32;
begin
    if offset >= SizeOf(TEST_WASM) then exit(0);
    if length > SizeOf(TEST_WASM) - offset then length := SizeOf(TEST_WASM) - offset;
    memcpy(uint32(@TEST_WASM[offset]), uint32(buffer), length);
    ReadFixture := length;
end;

function FixtureSize(data : Pointer) : uint32;
begin
    FixtureSize := SizeOf(TEST_WASM);
end;

function Launch(path : PChar) : uint32;
var
    handle : TFileHandle;
    pid    : uint32;
    length : uint32;

begin
    Launch := 0;
    handle := OpenFile('/dev/process/launch', omReadWrite, nil);
    if handle = 0 then exit;
    length := stringSize(path);
    pid := 0;
    if WriteFile(handle, 0, PUInt8(path), length) = length then
        if ReadFile(handle, 0, PUInt8(@pid), SizeOf(pid)) <> SizeOf(pid) then pid := 0;
    CloseFile(handle);
    Launch := pid;
end;

function ChildFile(pid : uint32; name : PChar; mode : TOpenMode) : TFileHandle;
var
    number : PChar;
    root   : PChar;
    prefix : PChar;
    path   : PChar;

begin
    number := intToString(pid);
    root := stringConcat('/dev/process/', number);
    prefix := stringConcat(root, '/');
    path := stringConcat(prefix, name);
    kfree(void(number));
    kfree(void(root));
    kfree(void(prefix));
    ChildFile := OpenFile(path, mode, nil);
    kfree(void(path));
end;

function Control(handle : TFileHandle; command : PChar) : Boolean;
var
    length : uint32;

begin
    length := stringSize(command);
    Control := (handle <> 0) and (WriteFile(handle, 0, PUInt8(command), length) = length);
end;

function WaitAwaiting(pid : uint32) : Boolean;
var
    deadline : uint64;
    handle   : TFileHandle;
    buffer   : array[0..15] of char;
    count    : uint32;

begin
    deadline := ChangeDeadlineAfter(5000);
    WaitAwaiting := false;
    repeat
        handle := ChildFile(pid, 'status', omRead);
        if handle = 0 then exit;
        count := ReadFile(handle, 0, PUInt8(@buffer[0]), 15);
        buffer[count] := #0;
        CloseFile(handle);
        if stringEquals(@buffer[0], 'awaiting') then exit(true);
        if stringEquals(@buffer[0], 'finished') or stringEquals(@buffer[0], 'error') then exit;
        proc.mgr.proc_sleep_ms(5);
    until Counters.c64 >= deadline;
end;

function WaitExit(handle : TFileHandle; var code : uint32) : Boolean;
var
    deadline : uint64;
    revision : uint64;

begin
    WaitExit := false;
    if handle = 0 then exit;
    revision := 0;
    deadline := ChangeDeadlineAfter(5000);
    repeat
        if ReadFile(handle, 0, PUInt8(@code), SizeOf(code)) = SizeOf(code) then exit(true);
        if AwaitChange(handle, csObject, revision, deadline) <> eNone then exit;
    until Counters.c64 >= deadline;
end;

procedure EndSession(pid : uint32; controlFile, exitFile : TFileHandle);
var
    code : uint32;

begin
    if controlFile <> 0 then begin
        Control(controlFile, 'kill');
        if exitFile <> 0 then WaitExit(exitFile, code);
        Control(controlFile, 'release');
        CloseFile(controlFile);
    end else proc.mgr.kill(pid);
    if exitFile <> 0 then CloseFile(exitFile);
end;

procedure TestNativeOutput(context : PTestContext);
var
    pid      : uint32;
    args     : TFileHandle;
    output   : TFileHandle;
    controlFile : TFileHandle;
    exitFile : TFileHandle;
    payload  : PChar;
    buffer   : array[0..511] of char;
    expected : uint32;
    total    : uint32;
    count    : uint32;
    index    : uint32;
    correct  : Boolean;
    revision : uint64;
    deadline : uint64;
    code     : uint32;

begin
    pid := Launch('/bin/cmd/echo');
    test.harness.Assert(context, pid <> 0, 'launch native producer');
    if pid = 0 then exit;
    args := ChildFile(pid, 'args', omWrite);
    output := ChildFile(pid, 'stdout', omRead);
    controlFile := ChildFile(pid, 'control', omWrite);
    exitFile := ChildFile(pid, 'exitcode', omRead);
    expected := CAPACITY * 2 + 17;
    payload := PChar(kalloc(expected + 1));
    test.harness.Assert(context, (args <> 0) and (output <> 0) and (controlFile <> 0) and (exitFile <> 0) and (payload <> nil), 'open producer streams');
    if (args <> 0) and (output <> 0) and (controlFile <> 0) and (exitFile <> 0) and (payload <> nil) then begin
        memset(uint32(payload), Ord('X'), expected);
        payload[expected] := #0;
        test.harness.Assert(context, WriteFile(args, 0, PUInt8(payload), expected + 1) = expected + 1, 'configure output larger than stream capacity');
        test.harness.Assert(context, Control(controlFile, 'resume'), 'resume native producer');
        test.harness.Assert(context, WaitAwaiting(pid), 'native writer parks on full output');
        total := 0;
        correct := true;
        revision := 0;
        deadline := ChangeDeadlineAfter(5000);
        repeat
            count := ReadFile(output, 0, PUInt8(@buffer[0]), SizeOf(buffer));
            if count <> 0 then begin
                for index := 0 to count - 1 do begin
                    if total < expected then correct := correct and (buffer[index] = 'X')
                    else if total = expected then correct := correct and (buffer[index] = ' ')
                    else if total = expected + 1 then correct := correct and (buffer[index] = #10)
                    else correct := false;
                    inc(total);
                end;
            end else if AwaitChange(output, csObject, revision, deadline) <> eNone then break;
        until (total >= expected + 2) or (Counters.c64 >= deadline);
        test.harness.Assert(context, (total = expected + 2) and correct, 'draining resumes writer without loss');
        test.harness.Assert(context, WaitExit(exitFile, code) and (code = 0), 'native producer exits after draining');
    end;
    if payload <> nil then kfree(void(payload));
    if args <> 0 then CloseFile(args);
    if output <> 0 then CloseFile(output);
    EndSession(pid, controlFile, exitFile);
end;

procedure TestWasmInput(context : PTestContext; cancel : Boolean);
var
    pid         : uint32;
    input       : TFileHandle;
    output      : TFileHandle;
    controlFile : TFileHandle;
    exitFile    : TFileHandle;
    code        : uint32;
    revision    : uint64;
    byteValue   : char;

begin
    pid := Launch(TEST_WASM_PATH);
    test.harness.Assert(context, pid <> 0, 'launch WASM reader');
    if pid = 0 then exit;
    input := ChildFile(pid, 'stdin', omWrite);
    output := ChildFile(pid, 'stdout', omRead);
    controlFile := ChildFile(pid, 'control', omWrite);
    exitFile := ChildFile(pid, 'exitcode', omRead);
    test.harness.Assert(context, (input <> 0) and (output <> 0) and (controlFile <> 0) and (exitFile <> 0), 'open WASM streams');
    if (input <> 0) and (output <> 0) and (controlFile <> 0) and (exitFile <> 0) then begin
        test.harness.Assert(context, Control(controlFile, 'resume'), 'resume WASM reader');
        test.harness.Assert(context, WaitAwaiting(pid), 'WASM fd_read parks on empty input');
        if cancel then begin
            test.harness.Assert(context, Control(controlFile, 'kill'), 'kill blocked WASM reader');
            test.harness.Assert(context, WaitExit(exitFile, code) and (code = High(uint32)), 'blocked WASM reader unwinds and exits');
        end else begin
            byteValue := 'Q';
            test.harness.Assert(context, WriteFile(input, 0, PUInt8(@byteValue), 1) = 1, 'deliver input to blocked WASM reader');
            revision := 0;
            test.harness.Assert(context, AwaitChange(output, csObject, revision, ChangeDeadlineAfter(5000)) = eNone, 'WASM reader wakes and writes output');
            byteValue := #0;
            test.harness.Assert(context, (ReadFile(output, 0, PUInt8(@byteValue), 1) = 1) and (byteValue = 'Q'), 'WASM echoes received input');
            test.harness.Assert(context, WaitAwaiting(pid), 'WASM reader parks again before EOF');
            test.harness.Assert(context, Control(controlFile, 'close-stdin'), 'signal EOF to WASM reader');
            test.harness.Assert(context, WaitExit(exitFile, code) and (code = 0), 'WASM reader exits on EOF');
        end;
    end;
    if input <> 0 then CloseFile(input);
    if output <> 0 then CloseFile(output);
    EndSession(pid, controlFile, exitFile);
end;

function SendText(handle : TFileHandle; value : PChar) : Boolean;
var
    length : uint32;

begin
    length := stringSize(value);
    SendText := WriteFile(handle, 0, PUInt8(value), length) = length;
end;

function WaitText(handle : TFileHandle; expected : PChar) : Boolean;
var
    text     : array[0..1023] of char;
    chunk    : array[0..255] of char;
    length   : uint32;
    count    : uint32;
    revision : uint64;
    deadline : uint64;

begin
    WaitText := false;
    length := 0;
    revision := 0;
    deadline := ChangeDeadlineAfter(5000);
    repeat
        count := ReadFile(handle, 0, PUInt8(@chunk[0]), SizeOf(chunk));
        if count <> 0 then begin
            if length + count >= SizeOf(text) then begin
                memcpy(uint32(@text[512]), uint32(@text[0]), length - 512);
                dec(length, 512);
            end;
            memcpy(uint32(@chunk[0]), uint32(@text[length]), count);
            inc(length, count);
            text[length] := #0;
            if stringContains(@text[0], expected) then exit(true);
        end else if AwaitChange(handle, csObject, revision, deadline) <> eNone then exit;
    until Counters.c64 >= deadline;
end;

procedure TestLegacyShell(context : PTestContext);
var
    pid         : uint32;
    input       : TFileHandle;
    output      : TFileHandle;
    controlFile : TFileHandle;
    exitFile    : TFileHandle;
    code        : uint32;

begin
    pid := Launch('/bin/app/lesh');
    test.harness.Assert(context, pid <> 0, 'launch independent lesh process');
    if pid = 0 then exit;
    input := ChildFile(pid, 'stdin', omWrite);
    output := ChildFile(pid, 'stdout', omRead);
    controlFile := ChildFile(pid, 'control', omWrite);
    exitFile := ChildFile(pid, 'exitcode', omRead);
    test.harness.Assert(context, (input <> 0) and (output <> 0) and (controlFile <> 0) and (exitFile <> 0), 'open shell console streams');
    if (input <> 0) and (output <> 0) and (controlFile <> 0) and (exitFile <> 0) then begin
        test.harness.Assert(context, Control(controlFile, 'resume'), 'resume lesh');
        test.harness.Assert(context, WaitText(output, 'asuro:/> '), 'shell generates its own prompt');
        test.harness.Assert(context, SendText(input, 'echo one'#10), 'send keyboard bytes to shell');
        test.harness.Assert(context, WaitText(output, 'one '#10 + 'asuro:/> '), 'shell executes native command');
        test.harness.Assert(context, SendText(input, #27'[A'#10), 'send standard history key');
        test.harness.Assert(context, WaitText(output, 'one '#10 + 'asuro:/> '), 'shell recalls command history');
        test.harness.Assert(context, SendText(input, 'cd /bin'#10), 'send directory command');
        test.harness.Assert(context, WaitText(output, 'asuro:/bin> '), 'shell owns working directory');
        test.harness.Assert(context, SendText(input, 'clear'#10), 'send clear command');
        test.harness.Assert(context, WaitText(output, #27'[2J' + #27'[H' + 'asuro:/bin> '), 'shell emits ANSI screen control');
        test.harness.Assert(context, SendText(input, 'echo background &'#10), 'launch background command');
        test.harness.Assert(context, WaitText(output, 'Done  echo'#10#13#27'[2K' + 'asuro:/bin> '), 'shell tracks background child');
        test.harness.Assert(context, SendText(input, '/bin/app/lesh'#10), 'launch interactive foreground executable');
        test.harness.Assert(context, WaitText(output, 'Asuro Legacy Shell'), 'foreground executable receives console');
        test.harness.Assert(context, SendText(input, 'echo nested'#10), 'forward input to foreground executable');
        test.harness.Assert(context, WaitText(output, 'nested '#10 + 'asuro:/bin> '), 'foreground executable receives input');
        test.harness.Assert(context, SendText(input, #3), 'send Ctrl+C byte');
        test.harness.Assert(context, WaitText(output, '^C'#10 + 'asuro:/bin> '), 'Ctrl+C terminates foreground command and restores shell prompt');
        test.harness.Assert(context, SendText(input, 'echo nested'#10), 'execute a shorter command after cancelling the nested shell');
        test.harness.Assert(context, WaitText(output, 'nested '#10 + 'asuro:/bin> '), 'ignore leftover bytes after command terminator');
        test.harness.Assert(context, SendText(input, 'exit'#10), 'request shell exit');
        test.harness.Assert(context, WaitExit(exitFile, code) and (code = 0), 'shell exits independently');
    end;
    if input <> 0 then CloseFile(input);
    if output <> 0 then CloseFile(output);
    EndSession(pid, controlFile, exitFile);
end;

procedure TestAshShell(context : PTestContext);
var
    pid         : uint32;
    input       : TFileHandle;
    output      : TFileHandle;
    controlFile : TFileHandle;
    exitFile    : TFileHandle;
    code        : uint32;

begin
    pid := Launch('/bin/app/ash');
    test.harness.Assert(context, pid <> 0, 'launch Ash interpreter');
    if pid = 0 then exit;
    input := ChildFile(pid, 'stdin', omWrite);
    output := ChildFile(pid, 'stdout', omRead);
    controlFile := ChildFile(pid, 'control', omWrite);
    exitFile := ChildFile(pid, 'exitcode', omRead);
    test.harness.Assert(context, (input <> 0) and (output <> 0) and (controlFile <> 0) and (exitFile <> 0), 'open Ash console streams');
    if (input <> 0) and (output <> 0) and (controlFile <> 0) and (exitFile <> 0) then begin
        test.harness.Assert(context, Control(controlFile, 'merge-stderr'), 'configure merged console output');
        test.harness.Assert(context, Control(controlFile, 'resume'), 'resume Ash interpreter');
        test.harness.Assert(context, WaitText(output, ASH_PROMPT), 'Ash generates its own prompt and enables bracketed paste');
        test.harness.Assert(context, SendText(input, 'Write-Output first'#10), 'submit first Ash history command');
        test.harness.Assert(context, WaitText(output, 'first'#10 + ASH_PROMPT), 'first history command executes');
        test.harness.Assert(context, SendText(input, 'Write-Output second'#10), 'submit second Ash history command');
        test.harness.Assert(context, WaitText(output, 'second'#10 + ASH_PROMPT), 'second history command executes');
        test.harness.Assert(context, SendText(input, #27'[A' + #27'[A' + #27'[B'#10), 'navigate backward and forward through history');
        test.harness.Assert(context, WaitText(output, 'second'#10 + ASH_PROMPT), 'Down selects the newer command');
        test.harness.Assert(context, SendText(input, 'Write-Output draft' + #27'[A' + #27'[B'#10), 'recall history while editing an unfinished command');
        test.harness.Assert(context, WaitText(output, 'draft'#10 + ASH_PROMPT), 'history navigation restores the unfinished input');
        test.harness.Assert(context, SendText(input, '$last = ghy -Count 1; $last.CommandLine'#10), 'capture the latest completed history entry');
        test.harness.Assert(context, WaitText(output, 'Write-Output draft'#10 + ASH_PROMPT), 'history cmdlet reads the same entries as arrow navigation');
        test.harness.Assert(context, SendText(input, '$env:PATH = ''/bin/cmd:/bin/app''; $env:PATH'#10), 'set and read process PATH');
        test.harness.Assert(context, WaitText(output, '/bin/cmd:/bin/app'#10 + ASH_PROMPT), 'Ash uses the VFS environment');
        test.harness.Assert(context, SendText(input, 'pi'#9#10), 'complete an executable from PATH');
        test.harness.Assert(context, WaitText(output, 'Usage: PING <IPv4 address or hostname>'#10 + ASH_PROMPT), 'PATH completion executes the selected native command');
        test.harness.Assert(context, SendText(input, 'Get-History -Cou'#9' 1'#10), 'complete a cmdlet parameter');
        test.harness.Assert(context, WaitText(output, 'ping'#10#10 + ASH_PROMPT), 'completed parameter binds to Count');
        test.harness.Assert(context, SendText(input, '$env:ASURO_TEST = ''inherited''; /bin/app/ash -Command ''$env:ASURO_TEST'''#10), 'launch a process with an inherited environment');
        test.harness.Assert(context, WaitText(output, 'inherited'#10 + ASH_PROMPT), 'child interpreter inherits the parent environment');
        test.harness.Assert(context, SendText(input, 'no-such-command'#10), 'send an unknown command');
        test.harness.Assert(context, WaitText(output, 'try again.'#10 + ASH_PROMPT), 'unknown command diagnostic precedes the next prompt');
        test.harness.Assert(context, SendText(input, 'ls /bin/cmd/echo -Name'#10), 'request file metadata through Get-ChildItem alias');
        test.harness.Assert(context, WaitText(output, 'echo'#10 + ASH_PROMPT), 'Get-ChildItem displays the requested file');
        test.harness.Assert(context, SendText(input, '$test = Get-ChildItem /bin/cmd/echo; $test[0].FullName'#10), 'capture VFS file metadata and read an object member');
        test.harness.Assert(context, WaitText(output, '/bin/cmd/echo'#10 + ASH_PROMPT), 'stored file object retains its hidden full path');
        test.harness.Assert(context, SendText(input, '/bin/cmd/echo "hello from native"'#10), 'send native executable command');
        test.harness.Assert(context, WaitText(output, 'hello from native '#10 + ASH_PROMPT), 'Ash forwards native executable output');
        test.harness.Assert(context, SendText(input, '$LASTEXITCODE'#10), 'request native exit status as a standalone expression');
        test.harness.Assert(context, WaitText(output, '0'#10 + ASH_PROMPT), 'Ash reports native exit status');
        test.harness.Assert(context, SendText(input, TEST_WASM_PATH + #10 + 'Q'), 'launch WASM reader and supply input');
        test.harness.Assert(context, WaitText(output, 'Q'), 'Ash forwards WASM input and output');
        test.harness.Assert(context, SendText(input, #4), 'send EOF to active WASM reader');
        test.harness.Assert(context, WaitText(output, ASH_PROMPT), 'EOF ends the foreground WASM command');
        test.harness.Assert(context, SendText(input, TEST_WASM_PATH + #10 + 'Q'), 'launch another WASM reader');
        test.harness.Assert(context, WaitText(output, 'Q'), 'second WASM reader receives input');
        test.harness.Assert(context, SendText(input, #3), 'cancel foreground WASM reader');
        test.harness.Assert(context, WaitText(output, '^C'#10 + ASH_PROMPT), 'Ash restores its prompt after cancellation');
        test.harness.Assert(context, SendText(input, 'Write-Output $LASTEXITCODE'#10), 'request cancellation status');
        test.harness.Assert(context, WaitText(output, '130'#10 + ASH_PROMPT), 'Ash reports interrupted command status');
        test.harness.Assert(context, SendText(input, 'Write-Output Q | ' + TEST_WASM_PATH + #10), 'pipe a cmdlet value to a WASM executable');
        test.harness.Assert(context, WaitText(output, 'Q' + ASH_PROMPT), 'object to native pipeline supplies stdin and closes it');
        test.harness.Assert(context, SendText(input, '/bin/cmd/echo Q | ' + TEST_WASM_PATH + ' | Write-Output'#10), 'chain native and WASM executables into a cmdlet');
        test.harness.Assert(context, WaitText(output, 'Q'#10 + ASH_PROMPT), 'native pipeline preserves bytes and converts output at the object boundary');
        test.harness.Assert(context, SendText(input, TEST_WASM_PATH + ' | ' + TEST_WASM_PATH + #10 + 'Q'), 'start two connected blocking readers');
        test.harness.Assert(context, WaitText(output, 'Q'), 'bytes pass through both readers');
        test.harness.Assert(context, SendText(input, #3), 'cancel both pipeline stages');
        test.harness.Assert(context, WaitText(output, '^C'#10 + ASH_PROMPT), 'pipeline cancellation restores the prompt');
        test.harness.Assert(context, SendText(input, '$job = Write-Output background-result &'#10), 'start a background statement');
        test.harness.Assert(context, WaitText(output, ASH_PROMPT), 'background statement returns the prompt');
        test.harness.Assert(context, SendText(input, 'Receive-Job -Id $job.Id -Wait'#10), 'wait for and receive job output');
        test.harness.Assert(context, WaitText(output, 'background-result'#10 + ASH_PROMPT), 'background job returns its output');
        test.harness.Assert(context, SendText(input, 'Remove-Job -Id $job.Id'#10), 'remove completed job');
        test.harness.Assert(context, WaitText(output, ASH_PROMPT), 'job removal returns the prompt');
        test.harness.Assert(context, SendText(input, '$job = Start-Job { while ($true) { } }'#10), 'start a long-running script job');
        test.harness.Assert(context, WaitText(output, ASH_PROMPT), 'script job runs independently');
        test.harness.Assert(context, SendText(input, '$stopped = Stop-Job -Id $job.Id -PassThru; $stopped.State'#10), 'stop the running job');
        test.harness.Assert(context, WaitText(output, 'Stopped'#10 + ASH_PROMPT), 'job reports stopped state');
        test.harness.Assert(context, SendText(input, 'Remove-Job -Id $job.Id'#10), 'remove stopped job');
        test.harness.Assert(context, WaitText(output, ASH_PROMPT), 'stopped job resources are released');
        test.harness.Assert(context, SendText(input, 'exit'#10), 'request Ash exit');
        test.harness.Assert(context, WaitExit(exitFile, code) and (code = 0), 'Ash exits independently');
    end;
    if input <> 0 then CloseFile(input);
    if output <> 0 then CloseFile(output);
    EndSession(pid, controlFile, exitFile);
end;

procedure Run(context : PProcessContext);
var
    tests : TTestContext;
    ops   : TVFSDeviceOps;

begin
    test.harness.Start(@tests, 'driver.storage.fs.process.tests');
    TestNativeOutput(@tests);
    TestLegacyShell(@tests);
    ops.Read := @ReadFixture;
    ops.Write := nil;
    ops.Size := @FixtureSize;
    if RegisterDevice(TEST_WASM_PATH, @ops, nil) = eNone then begin
        TestWasmInput(@tests, false);
        TestWasmInput(@tests, true);
        TestAshShell(@tests);
    end else test.harness.Assert(@tests, false, 'register WASM fixture');
    test.harness.Finish(@tests);
    test.harness.Print;
end;

procedure Start;
begin
    proc.mgr.create('stream-tests', @Run, nil, 1);
end;

end.
