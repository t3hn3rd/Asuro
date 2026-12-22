{ Fault generation commands for user-run process recovery diagnostics. }
unit app.divzero;

interface

uses
    io.stdio;

implementation

uses
    core.strings,
    arch.x86.memory.virtual,
    arch.x86.util,
    proc.mgr,
    svc.gfxd,
    proc.virtual;

const
    FAULT_USAGE : PChar = 'Usage: fault <divide-by-zero|invalid-instruction|unmapped-read|protection|stack-grow|stack-overflow>';

var
    div0Executable, pfExecutable, crashgfxdExecutable, faultExecutable : TVirtualExecutable;


{ ---- Command entry point (runs as a process) ---- }

procedure run_div0(Params : PParamList; stdin_buf, stdout_buf, stderr_buf : POutBuf);
begin
    asm
        XOR EAX, EAX
        DIV EAX  { this will trigger a divide by zero exception (interrupt 0) }
    end;
end;

procedure run_pf(Params : PParamList; stdin_buf, stdout_buf, stderr_buf : POutBuf);
var
    page       : uint32;
    address    : uint32;
    savedFlags : uint32;

begin
    { Keep the mapping check and faulting read in the same execution context. }
    asm
        pushfd
        cli
        pop savedFlags
    end;
    page := 1;
    while page < 1024 do begin
        if page_mappable(uint16(page)) then break;
        inc(page);
    end;
    if page < 1024 then begin
        address := page shl 22;
        asm
            mov eax, address
            mov eax, [eax]
        end;
    end;
    asm
        push savedFlags
        popfd
    end;
    if page = 1024 then bufWriteStrLn(stderr_buf, 'fault: no unmapped address could be tested.')
    else bufWriteStrLn(stderr_buf, 'fault: execution resumed after the requested memory fault.');
    if CurrentProcess <> nil then CurrentProcess^.ExitCode := 1;
end;

{ Probe from the current ESP downward one page at a time. The original
  ESP and nonvolatile registers are restored if the probe returns.
  The faulting MOV must retain its value, flags and register state. }
function probe_stack(target : PtrUInt) : Boolean; assembler; nostackframe;
asm
    push ebx
    push esi
    push edi
    mov ebx, eax
    mov edx, esp
    mov esi, $13579BDF
    mov edi, $2468ACE0
@@probe:
    mov ecx, esp
    sub ecx, 4096
    cmp ecx, ebx
    jb @@success
    mov esp, ecx
    cmp esi, $13579BDF
    mov dword ptr [esp], esi
    jne @@failure
    cmp dword ptr [esp], $13579BDF
    jne @@failure
    cmp edi, $2468ACE0
    jne @@failure
    cmp esp, ecx
    jne @@failure
    jmp @@probe
@@success:
    mov eax, 1
    jmp @@restore
@@failure:
    xor eax, eax
@@restore:
    mov esp, edx
    pop edi
    pop esi
    pop ebx
    ret
end;

procedure run_stack_grow(stdout_buf, stderr_buf : POutBuf);
var
    initialBase : PtrUInt;
    target      : PtrUInt;
    committed   : uint32;

begin
    if (CurrentProcess = nil) or (CurrentProcess^.StackLimit = 0) then begin
        bufWriteStrLn(stderr_buf, 'fault: no owned stack reservation.');
        exit;
    end;
    initialBase := PtrUInt(CurrentProcess^.StackBase);
    target := getESP - 256 * 1024;
    if target < CurrentProcess^.StackLimit + SMALL_PAGE_SIZE then begin
        bufWriteStrLn(stderr_buf, 'fault: insufficient stack reservation for growth test.');
        CurrentProcess^.ExitCode := 1;
        exit;
    end;
    if not probe_stack(target) then begin
        bufWriteStrLn(stderr_buf, 'fault: stack probe failed to preserve state or stored value.');
        CurrentProcess^.ExitCode := 1;
        exit;
    end;
    if PtrUInt(CurrentProcess^.StackBase) >= initialBase then begin
        bufWriteStrLn(stderr_buf, 'fault: stack backing did not grow.');
        CurrentProcess^.ExitCode := 1;
        exit;
    end;
    committed := (CurrentProcess^.StackTop - PtrUInt(CurrentProcess^.StackBase)) div 1024;
    bufWriteStr(stdout_buf, 'Stack growth succeeded. Committed stack: ');
    bufWriteInt(stdout_buf, committed);
    bufWriteStrLn(stdout_buf, ' KiB. Stored values and registers verified.');
end;

procedure run_stack_overflow(stderr_buf : POutBuf);
begin
    if (CurrentProcess = nil) or (CurrentProcess^.StackLimit = 0) then begin
        bufWriteStrLn(stderr_buf, 'fault: no owned stack reservation.');
        exit;
    end;
    { Never deliberately probe below the reserved bottom guard. }
    probe_stack(CurrentProcess^.StackLimit);
    bufWriteStrLn(stderr_buf, 'fault: stack overflow unexpectedly returned.');
    CurrentProcess^.ExitCode := 1;
end;

procedure run_fault(Params : PParamList; stdin_buf, stdout_buf, stderr_buf : POutBuf);
var
    kind : PChar;

begin
    if paramCount(Params) = 0 then begin
        bufWriteStrLn(stdout_buf, FAULT_USAGE);
        exit;
    end;
    if paramCount(Params) = 1 then begin
        kind := getParam(0, Params);
        if stringEquals(kind, 'divide-by-zero') then begin
            run_div0(Params, stdin_buf, stdout_buf, stderr_buf);
            exit;
        end;
        if stringEquals(kind, 'unmapped-read') then begin
            run_pf(Params, stdin_buf, stdout_buf, stderr_buf);
            exit;
        end;
        if stringEquals(kind, 'invalid-instruction') then begin
            asm
                ud2
            end;
            exit;
        end;
        if stringEquals(kind, 'protection') then begin
            asm
                mov ax, $FFFF
                mov ds, ax
            end;
            exit;
        end;
        if stringEquals(kind, 'stack-grow') then begin
            run_stack_grow(stdout_buf, stderr_buf);
            exit;
        end;
        if stringEquals(kind, 'stack-overflow') then begin
            run_stack_overflow(stderr_buf);
            exit;
        end;
    end;
    bufWriteStrLn(stderr_buf, FAULT_USAGE);
    if CurrentProcess <> nil then CurrentProcess^.ExitCode := 1;
end;

procedure run_div0_gfxd(Params : PParamList; stdin_buf, stdout_buf, stderr_buf : POutBuf);
begin
    svc.gfxd.SHOULD_CRASH := true;  { set flag to trigger crash in graphics service }
end;

initialization
    RegisterCommandExecutable(faultExecutable, '/bin/cmd/fault', 'fault', FAULT_USAGE, @run_fault);
    RegisterCommandExecutable(div0Executable, '/bin/cmd/div0', 'div0',
        'Usage: div0 - trigger a divide-by-zero test fault', @run_div0);
    RegisterCommandExecutable(pfExecutable, '/bin/cmd/pf', 'pf',
        'Usage: pf - trigger a page-fault test', @run_pf);
    RegisterCommandExecutable(crashgfxdExecutable, '/bin/cmd/crashgfxd', 'crashgfxd',
        'Usage: crashgfxd - trigger a test fault in the graphics service', @run_div0_gfxd);

end.
