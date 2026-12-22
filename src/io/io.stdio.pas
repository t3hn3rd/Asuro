{
    Stdio - Standard I/O abstraction for command-line programs.

    Provides:
    - Buffer-based output (POutBuf) with ANSI escape support
    - Dynamic command registry (replaces terminal.pas static array)
    - Parameter parsing (moved from terminal.pas)
    - Working directory delegation
    - Halt/resume mechanism for async commands (e.g. PING)

    @author(Kieron Morris <kjm@kieronmorris.me>)
}
unit io.stdio;

interface

uses
    boot.mgr,
    memory.heap,
    core.strings,
    core.util,
    arch.x86.util,
    debug.tracer,
    core.ds.types;

type
    { Output buffer — kalloc'd, growable }
    POutBuf = ^TOutBuf;
    TOutBuf = record
        buf           : pchar;
        len           : uint32;
        cap           : uint32;
        ReadOffset    : uint32;
        NotifyChanges : Boolean;
        Queue         : PCircularQueue;
        Closed        : Boolean;
        Revision      : uint64;
        ReadWaiter    : Pointer;
        WriteWaiter   : Pointer;
    end;

    { Parameter linked list }
    PParamList = ^TParamList;
    TParamList = record
        Param : pchar;
        Next  : PParamList;
    end;

    { Command buffer type }
    TCommandBuffer = array[0..1023] of byte;

    { Command method — receives params plus stdin (read), stdout (write), stderr (write) }
    TCommandMethod = procedure(params: PParamList; stdin_buf, stdout_buf, stderr_buf: POutBuf);

    { Halt callback }
    THaltCallback = procedure();

{ Output buffer management }
function  createOutBuf(initial_cap: uint32): POutBuf;
function createStreamBuf(capacity : uint32) : POutBuf;
procedure freeOutBuf(buf: POutBuf);
procedure bufClear(buf: POutBuf);
procedure bufClose(buf : POutBuf);
function bufTryWriteBytes(buf : POutBuf; data : Pointer; length : uint32) : uint32;
function bufWriteBytes(buf : POutBuf; data : Pointer; length : uint32) : uint32;
function bufReadInput(buf : POutBuf; data : Pointer; length : uint32) : uint32;
function bufReadBlocking(buf : POutBuf; data : Pointer; length : uint32) : uint32;

{ Buffer write helpers }
procedure bufWriteChar(buf: POutBuf; c: char);
procedure bufWriteStr(buf: POutBuf; s: pchar);
procedure bufWriteStrLn(buf: POutBuf; s: pchar);
function bufTryWriteStrLn(buf : POutBuf; s : PChar) : Boolean;
procedure bufWriteInt(buf: POutBuf; i: integer);
procedure bufWriteIntLn(buf: POutBuf; i: integer);
procedure bufWriteHexPair(buf: POutBuf; b: uint8);
procedure bufWriteHex(buf: POutBuf; i: uint32);
procedure bufWriteHexLn(buf: POutBuf; i: uint32);
procedure bufWriteBin8(buf: POutBuf; b: uint8);
procedure bufWriteBin8Ln(buf: POutBuf; b: uint8);
procedure bufWriteBin16(buf: POutBuf; b: uint16);
procedure bufWriteBin16Ln(buf: POutBuf; b: uint16);
procedure bufWriteBin32(buf: POutBuf; b: uint32);
procedure bufWriteBin32Ln(buf: POutBuf; b: uint32);
procedure bufWriteNewLine(buf: POutBuf);

{ ANSI core.gfx.color helpers }
procedure bufSetColor(buf: POutBuf; fg: uint8);
procedure bufResetColor(buf: POutBuf);

{ Parameter parsing }
function getParams(var buf : TCommandBuffer) : PParamList;
procedure freeParams(params: PParamList);
function  paramCount(params: PParamList): uint32;
function  getParam(index: uint32; params: PParamList): pchar;

{ Working directory }
function  getWorkingDirectory: pchar;
procedure setWorkingDirectory(str: pchar);

{ Halt mechanism for async commands }
function  halt(id: uint32; cb: THaltCallback): boolean;
function  done(id: uint32): boolean;

var
    Halted   : boolean;
    HaltID   : uint32;
    HaltCB   : THaltCallback;

{ Initialization }
procedure init;

implementation

uses
    core.version,
    core.ds.circ,
    driver.timer.rtc,
    driver.io.serial,
    driver.storage.vfs,
    io.syslog,
    proc.virtual,
    proc.mgr,
    proc.types;

var
    echoExecutable, versionExecutable, timeExecutable, rebootExecutable : TVirtualExecutable;

{ ---- Output buffer ---- }

function createOutBuf(initial_cap: uint32): POutBuf;
var
    ob: POutBuf;
    cap: uint32;
begin
    if initial_cap = 0 then cap := 1 else cap := initial_cap;
    ob := POutBuf(kalloc(SizeOf(TOutBuf)));
    if ob = nil then exit(nil);
    memset(uint32(ob), 0, SizeOf(TOutBuf));
    ob^.buf := pchar(kalloc(cap));
    if ob^.buf = nil then begin
        kfree(void(ob));
        exit(nil);
    end;
    ob^.len := 0;
    ob^.cap := cap;
    ob^.ReadOffset := 0;
    ob^.NotifyChanges := false;
    memset(uint32(ob^.buf), 0, cap);
    createOutBuf := ob;
end;

function createStreamBuf(capacity : uint32) : POutBuf;
var
    stream : POutBuf;

begin
    createStreamBuf := nil;
    stream := POutBuf(kalloc(SizeOf(TOutBuf)));
    if stream = nil then exit;
    memset(uint32(stream), 0, SizeOf(TOutBuf));
    stream^.Queue := circ_New(capacity, 1);
    if stream^.Queue = nil then begin
        kfree(void(stream));
        exit;
    end;
    stream^.cap := capacity;
    stream^.NotifyChanges := true;
    createStreamBuf := stream;
end;

procedure freeOutBuf(buf: POutBuf);
begin
    if buf = nil then exit;
    if buf^.Queue <> nil then circ_Free(buf^.Queue);
    if buf^.buf <> nil then kfree(void(buf^.buf));
    kfree(void(buf));
end;

procedure WakeWaiter(var waiter : Pointer);
var
    process : PProcessContext;

begin
    process := PProcessContext(waiter);
    waiter := nil;
    if (process <> nil) and (process^.State = psAwaiting) then process^.State := psReady;
end;

procedure BufferChanged(buf : POutBuf);
begin
    inc(buf^.Revision);
    if buf^.Queue <> nil then begin
        if (buf^.len > 0) or buf^.Closed then WakeWaiter(buf^.ReadWaiter);
        if (buf^.len < buf^.cap) or buf^.Closed then WakeWaiter(buf^.WriteWaiter);
    end;
    if buf^.NotifyChanges then driver.storage.vfs.NotifyChange(buf);
end;

procedure bufClose(buf : POutBuf);
var
    flags : uint32;

begin
    if buf = nil then exit;
    asm pushfd; cli; pop flags end;
    if not buf^.Closed then begin
        buf^.Closed := true;
        BufferChanged(buf);
    end;
    asm push flags; popfd end;
end;

procedure bufClear(buf : POutBuf);
var
    flags : uint32;

begin
    if buf = nil then exit;
    asm pushfd; cli; pop flags end;
    buf^.len := 0;
    buf^.ReadOffset := 0;
    if buf^.Queue <> nil then circ_Clear(buf^.Queue);
    if buf^.buf <> nil then
        buf^.buf[0] := #0;
    BufferChanged(buf);
    asm push flags; popfd end;
end;

function bufGrow(buf : POutBuf; needed : uint32) : Boolean;
var
    newCap: uint32;
    newBuf: pchar;
begin
    bufGrow := false;
    if needed >= High(uint32) - buf^.len then exit;
    if buf^.len + needed < buf^.cap then exit(true);
    newCap := buf^.cap;
    if newCap = 0 then newCap := 64;
    while newCap <= buf^.len + needed do begin
        if newCap > High(uint32) div 2 then exit;
        newCap := newCap * 2;
    end;
    newBuf := pchar(kalloc(newCap));
    if newBuf = nil then exit;
    memset(uint32(newBuf), 0, newCap);
    if buf^.len > 0 then
        memcpy(uint32(buf^.buf), uint32(newBuf), buf^.len);
    kfree(void(buf^.buf));
    buf^.buf := newBuf;
    buf^.cap := newCap;
    bufGrow := true;
end;

function bufTryWriteBytes(buf : POutBuf; data : Pointer; length : uint32) : uint32;
var
    flags : uint32;
    count : uint32;

begin
    bufTryWriteBytes := 0;
    if (buf = nil) or (data = nil) or (length = 0) then exit;
    asm pushfd; cli; pop flags end;
    count := 0;
    if not buf^.Closed then begin
        if buf^.Queue <> nil then begin
            count := circ_EnqueueMany(buf^.Queue, void(data), length);
            buf^.len := circ_Size(buf^.Queue);
        end else if bufGrow(buf, length) then begin
            memcpy(uint32(data), uint32(buf^.buf) + buf^.len, length);
            inc(buf^.len, length);
            buf^.buf[buf^.len] := #0;
            count := length;
        end;
    end;
    if count <> 0 then BufferChanged(buf);
    bufTryWriteBytes := count;
    asm push flags; popfd end;
end;

function WaitForBuffer(buf : POutBuf; writing : Boolean) : Boolean;
var
    flags   : uint32;
    process : PProcessContext;
    ready   : Boolean;

begin
    WaitForBuffer := false;
    asm pushfd; cli; pop flags end;
    process := CurrentProcess;
    if buf^.Closed or ((process <> nil) and (process^.PendingMsg in [smTerminate, smKill])) then begin
        asm push flags; popfd end;
        exit;
    end;
    if writing then ready := buf^.len < buf^.cap else ready := buf^.len > 0;
    if ready then begin
        asm push flags; popfd end;
        exit(true);
    end;
    if (process = nil) or (process^.ProcessID = 0) or ((flags and $200) = 0) then begin
        asm push flags; popfd end;
        exit;
    end;
    if writing then buf^.WriteWaiter := process else buf^.ReadWaiter := process;
    process^.State := psAwaiting;
    asm push flags; popfd end;
    proc.mgr.proc_await;
    asm pushfd; cli; pop flags end;
    if writing then begin
        if buf^.WriteWaiter = Pointer(process) then buf^.WriteWaiter := nil;
    end else if buf^.ReadWaiter = Pointer(process) then buf^.ReadWaiter := nil;
    asm push flags; popfd end;
    WaitForBuffer := true;
end;

function bufWriteBytes(buf : POutBuf; data : Pointer; length : uint32) : uint32;
var
    count : uint32;
    total : uint32;

begin
    if (buf = nil) or (data = nil) or (length = 0) then exit(0);
    if buf^.Queue = nil then exit(bufTryWriteBytes(buf, data, length));
    total := 0;
    while total < length do begin
        if not WaitForBuffer(buf, true) then break;
        count := bufTryWriteBytes(buf, Pointer(uint32(data) + total), length - total);
        inc(total, count);
    end;
    bufWriteBytes := total;
end;

function bufReadInput(buf : POutBuf; data : Pointer; length : uint32) : uint32;
var
    flags : uint32;
    count : uint32;

begin
    bufReadInput := 0;
    if (buf = nil) or (data = nil) or (length = 0) then exit;
    asm pushfd; cli; pop flags end;
    if buf^.Queue <> nil then begin
        count := circ_DequeueMany(buf^.Queue, void(data), length);
        buf^.len := circ_Size(buf^.Queue);
        if count <> 0 then BufferChanged(buf);
        bufReadInput := count;
    end else if buf^.ReadOffset < buf^.len then begin
        count := buf^.len - buf^.ReadOffset;
        if count > length then count := length;
        memcpy(uint32(buf^.buf) + buf^.ReadOffset, uint32(data), count);
        inc(buf^.ReadOffset, count);
        bufReadInput := count;
    end;
    asm push flags; popfd end;
end;

function bufReadBlocking(buf : POutBuf; data : Pointer; length : uint32) : uint32;
begin
    bufReadBlocking := 0;
    if (buf = nil) or (data = nil) or (length = 0) then exit;
    repeat
        bufReadBlocking := bufReadInput(buf, data, length);
        if (bufReadBlocking <> 0) or (buf^.Queue = nil) then exit;
    until not WaitForBuffer(buf, false);
end;

procedure bufWriteChar(buf : POutBuf; c : char);
begin
    bufWriteBytes(buf, @c, 1);
end;

procedure bufWriteStr(buf: POutBuf; s: pchar);
begin
    if (buf = nil) or (s = nil) then exit;
    bufWriteBytes(buf, s, stringSize(s));
end;

procedure bufWriteStrLn(buf: POutBuf; s: pchar);
begin
    bufWriteStr(buf, s);
    bufWriteChar(buf, #10);
end;

function bufTryWriteStrLn(buf : POutBuf; s : PChar) : Boolean;
var
    flags   : uint32;
    length  : uint32;
    space   : uint32;
    newline : char;
    written : Boolean;

begin
    bufTryWriteStrLn := false;
    if (buf = nil) or (s = nil) then exit;
    asm pushfd; cli; pop flags end;
    written := false;
    if not buf^.Closed then begin
        length := stringSize(s);
        if buf^.Queue <> nil then begin
            space := buf^.Queue^.Capacity - circ_Size(buf^.Queue);
            if length < space then begin
                circ_EnqueueMany(buf^.Queue, void(s), length);
                newline := #10;
                circ_Enqueue(buf^.Queue, void(@newline));
                buf^.len := circ_Size(buf^.Queue);
                written := true;
            end;
        end else if (buf^.buf <> nil) and (buf^.len < buf^.cap) then begin
            space := buf^.cap - buf^.len;
            if (space >= 2) and (length <= space - 2) then begin
                memcpy(uint32(s), uint32(buf^.buf) + buf^.len, length);
                inc(buf^.len, length);
                buf^.buf[buf^.len] := #10;
                inc(buf^.len);
                buf^.buf[buf^.len] := #0;
                written := true;
            end;
        end;
    end;
    if written then BufferChanged(buf);
    bufTryWriteStrLn := written;
    asm push flags; popfd end;
end;

procedure bufWriteNewLine(buf: POutBuf);
begin
    bufWriteChar(buf, #10);
end;

procedure bufWriteInt(buf: POutBuf; i: integer);
var
    buffer: array[0..11] of char;
    p: uint32;
    digit: uint32;
    minus: boolean;
begin
    if buf = nil then exit;
    p := 11;
    buffer[11] := #0;
    if i < 0 then begin
        digit := uint32(-i);
        minus := true;
    end else begin
        digit := uint32(i);
        minus := false;
    end;
    repeat
        Dec(p);
        buffer[p] := char((digit mod 10) + uint32(byte('0')));
        digit := digit div 10;
    until digit = 0;
    if minus then begin
        Dec(p);
        buffer[p] := '-';
    end;
    bufWriteStr(buf, @buffer[p]);
end;

procedure bufWriteIntLn(buf: POutBuf; i: integer);
begin
    bufWriteInt(buf, i);
    bufWriteChar(buf, #10);
end;

procedure bufWriteHexPair(buf: POutBuf; b: uint8);
const
    HexDigits: array[0..15] of char = ('0','1','2','3','4','5','6','7','8','9','A','B','C','D','E','F');
begin
    if buf = nil then exit;
    bufWriteChar(buf, HexDigits[b SHR 4]);
    bufWriteChar(buf, HexDigits[b AND $0F]);
end;

procedure bufWriteHex(buf: POutBuf; i: uint32);
begin
    if buf = nil then exit;
    bufWriteStr(buf, '0x');
    bufWriteHexPair(buf, uint8(i SHR 24));
    bufWriteHexPair(buf, uint8((i SHR 16) AND $FF));
    bufWriteHexPair(buf, uint8((i SHR 8) AND $FF));
    bufWriteHexPair(buf, uint8(i AND $FF));
end;

procedure bufWriteHexLn(buf: POutBuf; i: uint32);
begin
    bufWriteHex(buf, i);
    bufWriteChar(buf, #10);
end;

procedure bufWriteBin8(buf: POutBuf; b: uint8);
var
    i: uint8;
begin
    if buf = nil then exit;
    for i := 7 downto 0 do begin
        if (b AND (1 SHL i)) <> 0 then
            bufWriteChar(buf, '1')
        else
            bufWriteChar(buf, '0');
    end;
end;

procedure bufWriteBin8Ln(buf: POutBuf; b: uint8);
begin
    bufWriteBin8(buf, b);
    bufWriteChar(buf, #10);
end;

procedure bufWriteBin16(buf: POutBuf; b: uint16);
begin
    bufWriteBin8(buf, uint8(b SHR 8));
    bufWriteBin8(buf, uint8(b AND $FF));
end;

procedure bufWriteBin16Ln(buf: POutBuf; b: uint16);
begin
    bufWriteBin16(buf, b);
    bufWriteChar(buf, #10);
end;

procedure bufWriteBin32(buf: POutBuf; b: uint32);
begin
    bufWriteBin16(buf, uint16(b SHR 16));
    bufWriteBin16(buf, uint16(b AND $FFFF));
end;

procedure bufWriteBin32Ln(buf: POutBuf; b: uint32);
begin
    bufWriteBin32(buf, b);
    bufWriteChar(buf, #10);
end;

{ ---- ANSI core.gfx.color helpers ---- }

procedure bufSetColor(buf: POutBuf; fg: uint8);
begin
    { ESC[38;5;<n>m }
    bufWriteChar(buf, #27);
    bufWriteChar(buf, '[');
    bufWriteChar(buf, '3');
    bufWriteChar(buf, '8');
    bufWriteChar(buf, ';');
    bufWriteChar(buf, '5');
    bufWriteChar(buf, ';');
    bufWriteInt(buf, fg);
    bufWriteChar(buf, 'm');
end;

procedure bufResetColor(buf: POutBuf);
begin
    { ESC[0m }
    bufWriteChar(buf, #27);
    bufWriteChar(buf, '[');
    bufWriteChar(buf, '0');
    bufWriteChar(buf, 'm');
end;

function getParams(var buf : TCommandBuffer) : PParamList;
var
    start   : uint32;
    finish  : uint32;
    size    : uint32;
    ptr     : uint32;
    root    : PParamList;
    current : PParamList;

begin
    root := PParamList(kalloc(SizeOf(TParamList)));
    if root = nil then exit(nil);
    current := root;
    current^.next := nil;
    current^.Param := nil;
    start := 0;
    finish := 0;
    while (start <= High(buf)) and (buf[start] <> 0) do begin
        while (finish <= High(buf)) and (char(buf[finish]) <> ' ') and (buf[finish] <> 0) do
            inc(finish);
        size := finish - start;
        if size > 0 then begin
            ptr := uint32(@buf[start]);
            current^.Param := pchar(kalloc(size + 2));
            if current^.Param = nil then begin
                freeParams(root);
                exit(nil);
            end;
            memset(uint32(current^.Param), 0, size + 2);
            memcpy(uint32(ptr), uint32(current^.Param), size);
            current^.next := PParamList(kalloc(SizeOf(TParamList)));
            if current^.next = nil then begin
                freeParams(root);
                exit(nil);
            end;
            current := current^.next;
            current^.next := nil;
            current^.Param := nil;
        end;
        { A NUL ends the command. Bytes after it may belong to an earlier line. }
        if (finish > High(buf)) or (buf[finish] = 0) then break;
        start := finish + 1;
        inc(finish);
    end;
    getParams := root;
end;

procedure freeParams(params: PParamList);
var
    p, next: PParamList;
begin
    p := params;
    while p <> nil do begin
        next := p^.next;
        if p^.param <> nil then kfree(void(p^.param));
        kfree(void(p));
        p := next;
    end;
end;

function paramCount(params: PParamList): uint32;
var
    current: PParamList;
    i: uint32;
begin
    current := params;
    i := 0;
    while (current <> nil) and (current^.param <> nil) do begin
        Inc(i);
        current := current^.next;
    end;
    if i > 0 then
        paramCount := i - 1
    else
        paramCount := 0;
end;

function getParam(index: uint32; params: PParamList): pchar;
var
    search: PParamList;
    i: uint32;
begin
    search := params;
    for i := 0 to index do begin
        if search = nil then begin
            getParam := nil;
            exit;
        end;
        if search^.next = nil then begin
            getParam := nil;
            exit;
        end;
        search := search^.next;
    end;
    getParam := search^.param;
end;

{ ---- Working directory ---- }

function getWorkingDirectory: pchar;
begin
    getWorkingDirectory := driver.storage.vfs.GetWorkingDirectory;
end;

procedure setWorkingDirectory(str: pchar);
begin
    if str <> nil then
        driver.storage.vfs.ChangeDirectory(str);
end;

{ ---- Halt mechanism ---- }

function halt(id: uint32; cb: THaltCallback): boolean;
begin
    halt := false;
    if not Halted then begin
        Halted := true;
        halt := true;
        HaltID := id;
        HaltCB := cb;
    end;
end;

function done(id: uint32): boolean;
begin
    done := false;
    if Halted then begin
        if id = HaltID then begin
            if HaltCB <> nil then HaltCB();
            HaltCB := nil;
            Halted := false;
            HaltID := 0;
            done := true;
        end;
    end;
end;

{ ---- Built-in commands ---- }

procedure cmd_version(params: PParamList; stdin_buf, stdout_buf, stderr_buf: POutBuf);
begin
    bufWriteStr(stdout_buf, '  Asuro Version: ');
    bufWriteStrLn(stdout_buf, core.version.VERSION);
    bufWriteStr(stdout_buf, '  Compiled on: ');
    bufWriteStr(stdout_buf, core.version.COMPILE_DATE);
    bufWriteStr(stdout_buf, ' ');
    bufWriteStrLn(stdout_buf, core.version.COMPILE_TIME);
    bufWriteStrLn(stdout_buf, '  Compiled With: ');
    bufWriteStr(stdout_buf, '    NASM - Version: ');
    bufWriteStrLn(stdout_buf, core.version.NASM_VERSION);
    bufWriteStr(stdout_buf, '    FPC  - Version: ');
    bufWriteStrLn(stdout_buf, core.version.FPC_VERSION);
    bufWriteStr(stdout_buf, '    MAKE - Version: ');
    bufWriteStrLn(stdout_buf, core.version.MAKE_VERSION);
    bufWriteStr(stdout_buf, '  ');
    bufWriteInt(stdout_buf, core.version.LINE_COUNT);
    bufWriteStr(stdout_buf, ' lines, across ');
    bufWriteInt(stdout_buf, core.version.FILE_COUNT);
    bufWriteStrLn(stdout_buf, ' files.');
    bufWriteStr(stdout_buf, '  Baked Drivers: ');
    bufWriteIntLn(stdout_buf, core.version.DRIVER_COUNT);
    bufWriteStr(stdout_buf, '  Checksum: ');
    bufWriteStrLn(stdout_buf, core.version.CHECKSUM);
end;

procedure cmd_echo(params: PParamList; stdin_buf, stdout_buf, stderr_buf: POutBuf);
var
    current: PParamList;
begin
    if params = nil then begin
        bufWriteNewLine(stdout_buf);
        exit;
    end;
    current := params^.next;
    while (current <> nil) and (current^.param <> nil) do begin
        bufWriteStr(stdout_buf, current^.param);
        bufWriteChar(stdout_buf, ' ');
        current := current^.next;
    end;
    bufWriteNewLine(stdout_buf);
end;

procedure cmd_time(params: PParamList; stdin_buf, stdout_buf, stderr_buf: POutBuf);
var
    dt: TDateTime;
begin
    dt := getDateTime;
    if dt.Day < 10 then bufWriteChar(stdout_buf, '0');
    bufWriteInt(stdout_buf, dt.Day);
    bufWriteChar(stdout_buf, '/');
    if dt.Month < 10 then bufWriteChar(stdout_buf, '0');
    bufWriteInt(stdout_buf, dt.Month);
    bufWriteChar(stdout_buf, '/');
    bufWriteInt(stdout_buf, dt.Century);
    bufWriteInt(stdout_buf, dt.Year);
    bufWriteChar(stdout_buf, ' ');
    if dt.Hours < 10 then bufWriteChar(stdout_buf, '0');
    bufWriteInt(stdout_buf, dt.Hours);
    bufWriteChar(stdout_buf, ':');
    if dt.Minutes < 10 then bufWriteChar(stdout_buf, '0');
    bufWriteInt(stdout_buf, dt.Minutes);
    bufWriteChar(stdout_buf, ':');
    if dt.Seconds < 10 then bufWriteChar(stdout_buf, '0');
    bufWriteIntLn(stdout_buf, dt.Seconds);
    bufWriteStr(stdout_buf, 'Weekday: ');
    bufWriteStrLn(stdout_buf, WeekdayToString(dt.Weekday));
end;

procedure cmd_reboot(params: PParamList; stdin_buf, stdout_buf, stderr_buf: POutBuf);
begin
    resetSystem;
end;

{ ---- Initialization ---- }

procedure init;
begin
    Halted := false;
    HaltID := 0;
    HaltCB := nil;

    io.syslog.logln('STDIO', 'Initialized.');
end;

initialization
    RegisterCommandExecutable(echoExecutable, '/bin/cmd/echo', 'echo',
        'Usage: echo [text] - print text', @cmd_echo);
    RegisterCommandExecutable(versionExecutable, '/bin/cmd/version', 'version',
        'Usage: version - show the Asuro version and build information', @cmd_version);
    RegisterCommandExecutable(timeExecutable, '/bin/cmd/time', 'time',
        'Usage: time - show the current date and time', @cmd_time);
    RegisterCommandExecutable(rebootExecutable, '/bin/cmd/reboot', 'reboot',
        'Usage: reboot - restart Asuro', @cmd_reboot);

    boot.mgr.registerBoot('io.stdio', @init, 'Standard I/O Abstraction', BOOT_MGR_BARRIER_EARLY);

end.
