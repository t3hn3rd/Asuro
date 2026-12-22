unit arch.x86.fault.stack;

interface

procedure init;

implementation

uses
    arch.x86.tss,
    arch.x86.idt,
    arch.x86.fault,
    arch.x86.panic,
    arch.x86.util,
    arch.x86.isr.types,
    arch.x86.proc.sched,
    boot.mgr,
    core.fault,
    io.syslog,
    memory.heap,
    proc.execution,
    proc.mgr;

const
    EXCEPTION_STACK_SIZE = 64 * 1024;
    TASK_GATE_RING_0 = $85;

type
    PResumeFrame = ^TResumeFrame;
    TResumeFrame = packed record
        GS     : uint32;
        FS     : uint32;
        ES     : uint32;
        DS     : uint32;
        EDI    : uint32;
        ESI    : uint32;
        EBP    : uint32;
        ESP    : uint32;
        EBX    : uint32;
        EDX    : uint32;
        ECX    : uint32;
        EAX    : uint32;
        EIP    : uint32;
        CS     : uint32;
        EFLAGS : uint32;
    end;

var
    PageFaultTSS      : TTSS32;
    DoubleFaultTSS    : TTSS32;
    PageFaultStackTop : uint32;

    FaultRegisters : TInterruptRegisters;
    FaultError     : TError;
    FaultSpecial   : TInterruptSpecialRegisters;
    GrowthFrame    : uint32;
    GrowthExecution : TExecutionState;

function interrupted_task(selector : uint32) : PTSS32;
begin
    case selector and $FFFF of
        PRIMARY_TSS_SELECTOR: interrupted_task := @PrimaryTSS;
        PAGE_FAULT_TSS_SELECTOR: interrupted_task := @PageFaultTSS;
        DOUBLE_FAULT_TSS_SELECTOR: interrupted_task := @DoubleFaultTSS;
    else
        interrupted_task := nil;
    end;
end;

procedure record_task_fault(vector : uint8; errorCode, address : uint32; saved : PTSS32);
var
    previous : TExecutionState;
    fault    : TFaultDescriptor;

begin
    EnterFault(vector, previous);
    InitFault(fault, ClassifyX86Fault(vector, errorCode, true), vector);
    fault.ErrorCode := errorCode;
    fault.HasErrorCode := true;
    if vector = 14 then begin
        fault.Address := address;
        fault.HasAddress := true;
    end;

    IntReg := nil;
    IntSpec := nil;
    FaultError.Error := errorCode;
    IntErr := @FaultError;
    if saved <> nil then begin
        fault.Instruction := saved^.EIP;
        fault.HasInstruction := true;
        FaultRegisters.EBP := saved^.EBP;
        FaultRegisters.EAX := saved^.EAX;
        FaultRegisters.EBX := saved^.EBX;
        FaultRegisters.ECX := saved^.ECX;
        FaultRegisters.EDX := saved^.EDX;
        FaultRegisters.ESI := saved^.ESI;
        FaultRegisters.EDI := saved^.EDI;
        FaultRegisters.DS := uint16(saved^.DS);
        FaultRegisters.ES := uint16(saved^.ES);
        FaultRegisters.FS := uint16(saved^.FS);
        FaultRegisters.GS := uint16(saved^.GS);
        FaultSpecial.EIP := saved^.EIP;
        FaultSpecial.CS := uint16(saved^.CS);
        FaultSpecial.EFLAGS := saved^.EFLAGS;
        IntReg := @FaultRegisters;
        IntSpec := @FaultSpecial;
    end;
    RecordFault(fault);
end;

{ Hardware task return sets CR0.TS again. This continuation executes in the
  primary task with interrupts disabled before handing off to the scheduler. }
procedure resume_primary_scheduler; assembler; nostackframe;
asm
    clts
    jmp abandon_faulted_process
end;

function restore_growth_execution : uint32;
begin
    RestoreExecutionState(GrowthExecution);
    restore_growth_execution := GrowthFrame;
end;

{ The restored primary task is on the independent stack until this entry
  has restored the interrupted execution state and selected its IRET frame. }
procedure resume_primary_instruction; assembler; nostackframe;
asm
    clts
    call restore_growth_execution
    mov esp, eax
    pop gs
    pop fs
    pop es
    pop ds
    popad
    iretd
end;

procedure prepare_primary_return(entry : uint32);
begin
    PrimaryTSS.EIP := entry;
    PrimaryTSS.ESP := PageFaultStackTop;
    PrimaryTSS.EBP := 0;
    PrimaryTSS.EFLAGS := $2;
    PrimaryTSS.CS := $08;
    PrimaryTSS.SS := $10;
    PrimaryTSS.DS := $10;
    PrimaryTSS.ES := $10;
    PrimaryTSS.FS := $10;
    PrimaryTSS.GS := $10;
    IntReg := nil;
    IntErr := nil;
    IntSpec := nil;
end;

procedure prepare_growth_return(saved : PTSS32; var previous : TExecutionState);
var
    frame : PResumeFrame;

begin
    { growCurrentStack has committed space for this complete frame below
      the original ESP. IRET consumes it and restores the original ESP. }
    frame := PResumeFrame(saved^.ESP - SizeOf(TResumeFrame));
    frame^.GS := uint16(saved^.GS);
    frame^.FS := uint16(saved^.FS);
    frame^.ES := uint16(saved^.ES);
    frame^.DS := uint16(saved^.DS);
    frame^.EDI := saved^.EDI;
    frame^.ESI := saved^.ESI;
    frame^.EBP := saved^.EBP;
    frame^.ESP := saved^.ESP;
    frame^.EBX := saved^.EBX;
    frame^.EDX := saved^.EDX;
    frame^.ECX := saved^.ECX;
    frame^.EAX := saved^.EAX;
    frame^.EIP := saved^.EIP;
    frame^.CS := uint16(saved^.CS);
    frame^.EFLAGS := saved^.EFLAGS;
    GrowthFrame := uint32(frame);
    GrowthExecution := previous;
    prepare_primary_return(uint32(@resume_primary_instruction));
end;

procedure page_fault_work(errorCode, address : uint32);
var
    saved     : PTSS32;
    previous  : TExecutionState;
    execution : TExecutionState;
    growth    : TStackGrowthResult;

begin
    GetExecutionState(previous);
    saved := interrupted_task(PageFaultTSS.PreviousTask);
    record_task_fault(14, errorCode, address, saved);
    if saved = @PrimaryTSS then begin
        if (uint16(saved^.CS) = $08) and (uint16(saved^.SS) = $10) and ((saved^.EFLAGS and $24000) = 0) then begin
            growth := growCurrentStack(saved^.ESP);
            if growth = sgGrown then begin
                prepare_growth_return(saved, previous);
                exit;
            end;
            if growth = sgExhausted then begin
                GetExecutionState(execution);
                execution.Fault.Kind := fkStackExhausted;
                RecordFault(execution.Fault);
            end;
            if markCurrentFaultOnExceptionStack(saved^.ESP) then begin
                { The faulted stack remains owned until the software reaper runs. }
                prepare_primary_return(uint32(@resume_primary_scheduler));
                exit;
            end;
        end;
    end;
    x86_panic('arch.x86.fault.pf', 'Page Fault.');
    halt_and_catch_fire;
end;

{ The processor pushes the error code onto this task's independent stack.
  On nested-task IRET, the outgoing EIP points to the jump below. A later
  invocation therefore re-enters the same handler with a fresh error code,
  after hardware cleared this task descriptor's busy bit on return. }
procedure page_fault_entry; assembler; nostackframe;
asm
@@entry:
    cli
    clts
    cld
    pop eax
    mov edx, cr2
    call page_fault_work
    { Restore NT explicitly before task return. EFLAGS.IF remains clear. }
    pushfd
    or dword ptr [esp], $4000
    popfd
    iretd
    jmp @@entry
end;

procedure double_fault_work(errorCode : uint32);
var
    saved : PTSS32;

begin
    saved := interrupted_task(DoubleFaultTSS.PreviousTask);
    record_task_fault(8, errorCode, 0, saved);
    x86_panic('arch.x86.fault.dfe', 'Double Fault.');
    halt_and_catch_fire;
end;

procedure double_fault_entry; assembler; nostackframe;
asm
    cli
    clts
    cld
    pop eax
    call double_fault_work
@@halt:
    cli
    hlt
    jmp @@halt
end;

procedure init;
var
    pageStack   : void;
    doubleStack : void;

begin
    { The primary TSS has already been loaded by V86 initialization. }
    if (SizeOf(TTSS32) <> 104) or (current_task_selector <> PRIMARY_TSS_SELECTOR) then begin
        io.syslog.logln('FAULTSTACK', 'Invalid primary TSS.');
        GPF;
        exit;
    end;
    pageStack := kalloc(EXCEPTION_STACK_SIZE);
    if pageStack = nil then begin
        io.syslog.logln('FAULTSTACK', 'Failed to allocate page fault stack.');
        GPF;
        exit;
    end;
    doubleStack := kalloc(EXCEPTION_STACK_SIZE);
    if doubleStack = nil then begin
        kfree(pageStack);
        io.syslog.logln('FAULTSTACK', 'Failed to allocate double fault stack.');
        GPF;
        exit;
    end;

    { The stacks remain backed for the lifetime of the kernel. }
    PageFaultStackTop := (uint32(pageStack) + EXCEPTION_STACK_SIZE) and $FFFFFFF0;
    init_exception_task(DoubleFaultTSS, DOUBLE_FAULT_TSS_GATE, uint32(@double_fault_entry), (uint32(doubleStack) + EXCEPTION_STACK_SIZE) and $FFFFFFF0);
    init_exception_task(PageFaultTSS, PAGE_FAULT_TSS_GATE, uint32(@page_fault_entry), PageFaultStackTop);

    arch.x86.idt.set_gate(8, 0, DOUBLE_FAULT_TSS_SELECTOR, TASK_GATE_RING_0);
    arch.x86.idt.set_gate(14, 0, PAGE_FAULT_TSS_SELECTOR, TASK_GATE_RING_0);
    io.syslog.logln('FAULTSTACK', 'Independent page fault and double fault stacks installed.');
end;

initialization
    boot.mgr.registerBoot('arch.x86.fault.stack', @init, 'Exception Stacks', BOOT_MGR_BARRIER_MID);

end.
