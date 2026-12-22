//  Copyright 2026 Kieron Morris
//
//  Licensed under the Apache License, Version 2.0 (the "License");
//  you may not use this file except in compliance with the License.
//  You may obtain a copy of the License at
//
//  http://www.apache.org/licenses/LICENSE-2.0
//
//  Unless required by applicable law or agreed to in writing, software
//  distributed under the License is distributed on an "AS IS" BASIS,
//  WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
//  See the License for the specific language governing permissions and
//  limitations under the License.

{
    ProcessManager - Preemptive process management for the Asuro kernel.

    Manages a process table (DList), creates processes with per-process
    core.version stacks, provides find/send/terminate/kill APIs, and implements
    the round-robin scheduler called from the context switch ISR.

    @author(Kieron Morris <kjm@kieronmorris.me>)
    @author(Aaron Hance <ah@aaronhance.me>)
}
unit proc.mgr;

interface

uses
    boot.mgr,
    arch.x86.bda,
    driver.storage.fdtable,
    core.ds.lists,
    memory.heap,
    proc.execution,
    proc.types,
    core.rand,
    io.stdio,
    core.strings,
    io.syslog,
    debug.tracer,
    core.util,
    arch.x86.util;

type
    TStackGrowthResult = (
        sgNotStack,
        sgGrown,
        sgExhausted
    );

{ Core API }
function  create(name : pchar;
                 entry : TProcessEntryPoint;
                 localData : void;
                 priority : uint8) : PProcessContext;
function createSuspended(path, name : PChar; entry : TProcessEntryPoint;
                         localData : void; priority : uint8;
                         singleInstance : Boolean) : PProcessContext;
procedure makeRunnable(ctx : PProcessContext);

function  findByID(pid : uint32) : PProcessContext;
function  findByName(name : pchar) : PProcessContext;
procedure sendMessage(pid : uint32; msg : TProcessSysMsg; data : void);
procedure terminate(pid : uint32);
procedure kill(pid : uint32);

{ Process self-management (called by the running process) }
procedure proc_yield;
procedure proc_sleep_ms(ms : uint32);
procedure proc_await;
procedure proc_suspend;
procedure proc_exit(exitCode : uint32);
function markCurrentFault(stackPointer : PtrUInt) : Boolean;
function markCurrentFaultOnExceptionStack(stackPointer : PtrUInt) : Boolean;
function growCurrentStack(stackPointer : PtrUInt) : TStackGrowthResult;

{ Resource binding }
procedure bindResource(ctx : PProcessContext; kind : TResourceKind; handle : void; cleanup : TResourceCleanup);
procedure unbindResource(ctx : PProcessContext; handle : void);
procedure unbindResourceNoCleanup(ctx : PProcessContext; handle : void);
procedure unbindAllResources(ctx : PProcessContext);

{ Query }
function  processCount : uint32;
function  getProcessByIndex(idx : uint32) : PProcessContext;
procedure reserveProcessID(var reservation : TProcessIDReservation; pid : uint32);
procedure releaseProcessID(var reservation : TProcessIDReservation);

{ Scheduler - called from context switch ISR }
function  scheduler_pick_next : PProcessContext;
function  scheduler_pick_runnable : PProcessContext;

{ Reap dead processes - called from scheduler }
procedure reapFinished;

{ Init (called from kernel.pas) }
procedure init;

{ Terminal command procedures }
procedure terminal_command_ps(params : PParamList; stdin_buf, stdout_buf, stderr_buf : POutBuf);
procedure terminal_command_kill(params : PParamList; stdin_buf, stdout_buf, stderr_buf : POutBuf);
procedure terminal_command_terminate(params : PParamList; stdin_buf, stdout_buf, stderr_buf : POutBuf);

var
    { Currently executing process (never nil — at minimum the idle process) }
    CurrentProcess : PProcessContext;

    { The idle process — PID 0, unkillable, runs kernel.yield HLT loop }
    IdleProcess : PProcessContext;

    { Process table }
    Processes : PDList;

    { Round-robin index for scheduling }
    SchedulerIndex : uint32;

implementation

uses
    proc.env,
    core.fault,
    arch.x86.memory.virtual,
    arch.x86.memory.physical;

const
    FAULT_STACK_HEADROOM = 1024;
    STACK_GROWTH_INCREMENT = 64 * 1024;

var
    reservedPIDs : PProcessIDReservation;

{ Callers hold the scheduler lock while changing reservations. }
procedure reserveProcessID(var reservation : TProcessIDReservation; pid : uint32);
begin
    reservation.PID := pid;
    reservation.Next := reservedPIDs;
    reservedPIDs := @reservation;
end;

procedure releaseProcessID(var reservation : TProcessIDReservation);
var
    link : ^PProcessIDReservation;

begin
    link := @reservedPIDs;
    while (link^ <> nil) and (link^ <> @reservation) do link := @link^^.Next;
    if link^ = @reservation then link^ := reservation.Next;
    reservation.Next := nil;
end;

function PIDReserved(pid : uint32) : Boolean;
var
    reservation : PProcessIDReservation;

begin
    reservation := reservedPIDs;
    while reservation <> nil do begin
        if reservation^.PID = pid then exit(true);
        reservation := reservation^.Next;
    end;
    PIDReserved := false;
end;

{ ---- Internal helpers ---- }

procedure copyName(dest : pchar; src : pchar; maxLen : uint32);
var
    i : uint32;
begin
    i := 0;
    while (i < maxLen - 1) and (src[i] <> #0) do begin
        dest[i] := src[i];
        i := i + 1;
    end;
    dest[i] := #0;
end;

{ Called only for an unpublished process or an inactive, reapable process. }
procedure releaseProcessStack(ctx : PProcessContext);
begin
    if ctx^.StackLimit = 0 then
        exit;
    if not arch.x86.memory.virtual.free_stack(ctx^.StackLimit, ctx^.StackTop) then begin
        GPF;
        exit;
    end;
    ctx^.StackLimit := 0;
    ctx^.StackBase := nil;
    ctx^.StackTop := 0;
end;

{ Only for unpublished contexts: release each successfully acquired allocation. }
procedure failProcessCreation(ctx : PProcessContext; message : pchar);
begin
    io.syslog.logln('PROCMGR', message);
    if ctx <> nil then begin
        releaseProcessStack(ctx);
        if ctx^.Cwd <> nil then
            kfree(void(ctx^.Cwd));
        FreeEnvironment(ctx);
        if ctx^.FDTable <> nil then
            fd_table_free(PFDTable(ctx^.FDTable));
        if ctx^.ExecutablePath <> nil then
            kfree(void(ctx^.ExecutablePath));
        if ctx^.Resources <> nil then
            DL_Free(PDList(ctx^.Resources));
        kfree(void(ctx));
    end;
    pop_trace;
end;

{ Forward declaration for process_trampoline (used in create) }
procedure process_trampoline; forward;

{ ---- Process creation ---- }

function ExecutableRunning(path : PChar) : Boolean;
var
    index : uint32;
    slot : ^uint32;
    context : PProcessContext;
begin
    ExecutableRunning := false;
    index := 0;
    while index < DL_Size(Processes) do begin
        slot := DL_Get(Processes, index);
        context := PProcessContext(slot^);
        if (context^.ExecutablePath <> nil) and
           stringEquals(context^.ExecutablePath, path) then exit(true);
        Inc(index);
    end;
end;

function createInternal(path, name : pchar;
                entry : TProcessEntryPoint;
                localData : void; priority : uint8;
                runnable, singleInstance : Boolean) : PProcessContext;
var
    ctx        : PProcessContext;
    slotPtr    : ^uint32;
    stackLimit : PtrUInt;
    stackBase  : PtrUInt;
    stackTop   : PtrUInt;
    sp         : uint32;
    prio       : uint8;
begin
    push_trace('proc.mgr.create');
    createInternal := nil;

    if priority = 0 then prio := 1 else prio := priority;

    { Allocate process context }
    ctx := PProcessContext(kalloc(SizeOf(TProcessContext)));
    if ctx = nil then begin
        failProcessCreation(ctx, 'Failed to allocate process context.');
        exit;
    end;
    memset(uint32(ctx), 0, SizeOf(TProcessContext));
    InitExecutionState(ctx^.SavedExecutionState, emScheduledProcess);
    if path <> nil then begin
        ctx^.ExecutablePath := stringCopy(path);
        if ctx^.ExecutablePath = nil then begin
            failProcessCreation(ctx, 'Failed to allocate executable path.');
            exit;
        end;
    end;

    { Identity }
    copyName(@ctx^.Name[0], name, 32);
    ctx^.ParentID := 0;
    if CurrentProcess <> nil then
        ctx^.ParentID := CurrentProcess^.ProcessID;

    { State }
    ctx^.State := psSuspended;
    ctx^.ExitCode := 0;

    { Entry point }
    ctx^.EntryPoint := entry;

    { Local data }
    ctx^.Local := localData;

    { Scheduling }
    ctx^.Priority := prio;
    ctx^.Quantum := prio * BASE_QUANTUM;
    ctx^.TicksUsed := 0;

    { Messages }
    ctx^.PendingMsg := smNone;
    ctx^.MsgData := nil;

    { Resources }
    ctx^.Resources := void(DL_New(SizeOf(TResourceBinding)));
    if ctx^.Resources = nil then begin
        failProcessCreation(ctx, 'Failed to allocate resource list.');
        exit;
    end;

    { Per-process file descriptor table }
    ctx^.FDTable := void(fd_table_new);
    if ctx^.FDTable = nil then begin
        failProcessCreation(ctx, 'Failed to allocate FD table.');
        exit;
    end;

    { Per-process working directory }
    ctx^.Cwd := stringCopy('/');
    if ctx^.Cwd = nil then begin
        failProcessCreation(ctx, 'Failed to allocate working directory.');
        exit;
    end;
    if not InheritEnvironment(CurrentProcess, ctx) then begin
        failProcessCreation(ctx, 'Failed to inherit process environment.');
        exit;
    end;

    { Reserve virtual stack space and commit its initial backing. }
    if not arch.x86.memory.virtual.new_stack(PROCESS_STACK_RESERVE_SIZE, PROCESS_STACK_SIZE, stackLimit, stackBase, stackTop) then begin
        failProcessCreation(ctx, 'Failed to allocate process stack.');
        exit;
    end;
    ctx^.StackLimit := stackLimit;
    ctx^.StackBase := void(stackBase);
    ctx^.StackTop := stackTop;

    { Build fake interrupt frame on the stack so the first context switch
      IRET's into process_trampoline.

      Stack layout (growing downward):
        [StackTop - 4]   EFLAGS  ($0202 = IF set)
        [StackTop - 8]   CS      ($08 = core.version code)
        [StackTop - 12]  EIP     (-> process_trampoline)
        [StackTop - 16]  EAX     (0)
        [StackTop - 20]  ECX     (0)
        [StackTop - 24]  EDX     (0)
        [StackTop - 28]  EBX     (0)
        [StackTop - 32]  ESP     (ignored by POPAD)
        [StackTop - 36]  EBP     (0)
        [StackTop - 40]  ESI     (0)
        [StackTop - 44]  EDI     (0)
        [StackTop - 48]  DS      ($10 = core.version data, padded to 32-bit)
        [StackTop - 52]  ES      ($10)
        [StackTop - 56]  FS      ($10)
        [StackTop - 60]  GS      ($10)
      SavedESP = StackTop - 60
    }
    sp := ctx^.StackTop;

    { IRET frame }
    sp := sp - 4; PuInt32(sp)^ := $0202;                       { EFLAGS: IF=1 }
    sp := sp - 4; PuInt32(sp)^ := $08;                         { CS }
    sp := sp - 4; PuInt32(sp)^ := uint32(@process_trampoline); { EIP }

    { POPAD frame (8 registers) }
    sp := sp - 4; PuInt32(sp)^ := 0;  { EAX }
    sp := sp - 4; PuInt32(sp)^ := 0;  { ECX }
    sp := sp - 4; PuInt32(sp)^ := 0;  { EDX }
    sp := sp - 4; PuInt32(sp)^ := 0;  { EBX }
    sp := sp - 4; PuInt32(sp)^ := 0;  { ESP (ignored by POPAD) }
    sp := sp - 4; PuInt32(sp)^ := 0;  { EBP }
    sp := sp - 4; PuInt32(sp)^ := 0;  { ESI }
    sp := sp - 4; PuInt32(sp)^ := 0;  { EDI }

    { Segment registers (pushed as 32-bit values) }
    sp := sp - 4; PuInt32(sp)^ := $10; { DS }
    sp := sp - 4; PuInt32(sp)^ := $10; { ES }
    sp := sp - 4; PuInt32(sp)^ := $10; { FS }
    sp := sp - 4; PuInt32(sp)^ := $10; { GS }

    ctx^.SavedESP := sp;

    { Add to process table }
    asm pushf; cli end;
    if singleInstance and ExecutableRunning(ctx^.ExecutablePath) then begin
        asm popf end;
        failProcessCreation(ctx, 'Executable already has a process.');
        exit;
    end;
    repeat
        ctx^.ProcessID := rand32;
    until (ctx^.ProcessID <> 0) and (findByID(ctx^.ProcessID) = nil) and not PIDReserved(ctx^.ProcessID);
    slotPtr := DL_Add(Processes);
    if slotPtr = nil then begin
        asm popf end;
        failProcessCreation(ctx, 'Failed to allocate process table slot.');
        exit;
    end;
    slotPtr^ := uint32(ctx);

    { Mark as ready for scheduling }
    if runnable then ctx^.State := psReady;
    asm popf end;

    io.syslog.log('PROCMGR', 'Created process: ');
    io.syslog.writestringln(name);

    pop_trace;
    createInternal := ctx;
end;

{ Public creation retains its ready-on-return behavior. Commands need their
  arguments and streams installed before the scheduler may enter them. }
function create(name : pchar; entry : TProcessEntryPoint;
                localData : void; priority : uint8) : PProcessContext;
begin
    create := createInternal(nil, name, entry, localData, priority, true, false);
end;

function createSuspended(path, name : PChar; entry : TProcessEntryPoint;
                         localData : void; priority : uint8;
                         singleInstance : Boolean) : PProcessContext;
begin
    createSuspended := createInternal(path, name, entry, localData, priority, false,
                                      singleInstance);
end;

procedure makeRunnable(ctx : PProcessContext);
begin
    ctx^.State := psReady;
end;

{ ---- Process trampoline ---- }
{ This is the EIP that IRET jumps to on the first schedule of a process.
  It calls the process entry point, and when it returns, marks the process
  as finished and halts until reaped. }
procedure process_trampoline;
begin
    { Interrupts are enabled by IRET restoring EFLAGS with IF=1 }
    if CurrentProcess <> nil then begin
        CurrentProcess^.EntryPoint(CurrentProcess);
        { Entry point returned - process is done }
        CurrentProcess^.State := psFinished;
    end;
    { Wait for the scheduler to reap us }
    while true do begin
        asm
            hlt
        end;
    end;
end;

{ ---- Find ---- }

function findByID(pid : uint32) : PProcessContext;
var
    i      : uint32;
    slotPtr : ^uint32;
    ctx    : PProcessContext;
begin
    findByID := nil;
    if Processes = nil then exit;
    for i := 0 to DL_Size(Processes) - 1 do begin
        slotPtr := DL_Get(Processes, i);
        if slotPtr <> nil then begin
            ctx := PProcessContext(slotPtr^);
            if ctx^.ProcessID = pid then begin
                findByID := ctx;
                exit;
            end;
        end;
    end;
end;

function findByName(name : pchar) : PProcessContext;
var
    i      : uint32;
    slotPtr : ^uint32;
    ctx    : PProcessContext;
begin
    findByName := nil;
    if Processes = nil then exit;
    for i := 0 to DL_Size(Processes) - 1 do begin
        slotPtr := DL_Get(Processes, i);
        if slotPtr <> nil then begin
            ctx := PProcessContext(slotPtr^);
            if stringEquals(@ctx^.Name[0], name) then begin
                findByName := ctx;
                exit;
            end;
        end;
    end;
end;

{ ---- Messaging ---- }

procedure sendMessage(pid : uint32; msg : TProcessSysMsg; data : void);
var
    ctx : PProcessContext;
begin
    ctx := findByID(pid);
    if (ctx <> nil) and (ctx^.PendingMsg <> smKill) then begin
        ctx^.PendingMsg := msg;
        ctx^.MsgData := data;
        { If the process is awaiting, wake it up on any message }
        if ctx^.State = psAwaiting then
            ctx^.State := psReady;
        { If suspended and receiving smResume, wake it }
        if (ctx^.State = psSuspended) and (msg = smResume) then
            ctx^.State := psReady;
    end;
end;

procedure terminate(pid : uint32);
begin
    if pid = 0 then exit;  { Cannot terminate idle }
    sendMessage(pid, smTerminate, nil);
end;

procedure kill(pid : uint32);
var
    ctx : PProcessContext;
begin
    if pid = 0 then exit;  { Cannot kill idle }
    asm pushf; cli end;
    ctx := findByID(pid);
    if (ctx <> nil) and not (ctx^.State in [psFinished, psError]) then begin
        ctx^.PendingMsg := smKill;
        { A device callback can still own pointers into this process's stack. }
        if ctx^.DeferKill then begin
            { Let the blocking runtime operation unwind its temporary state. }
            if ctx^.State in [psAwaiting, psSuspended] then ctx^.State := psReady;
        end else if ctx^.PendingStorageTransfers = 0 then ctx^.State := psFinished;
        ctx^.ExitCode := $FFFFFFFF;
    end;
    asm popf end;
end;

{ ---- Process self-management ---- }

procedure proc_yield;
begin
    if CurrentProcess <> nil then begin
        asm pushf; cli end;
        CurrentProcess^.TicksUsed := CurrentProcess^.Quantum;
        asm popf end;
        { Next timer tick will preempt us }
        asm
            hlt
        end;
    end;
end;

procedure proc_sleep_ms(ms : uint32);
var
    ticks : uint32;
    start, now, elapsed : uint32;
begin
    ticks := (ms * 1024) div 1000;
    if ticks = 0 then ticks := 1;
    start := Counters.c32;
    repeat
        proc_yield;
        now := Counters.c32;
        if now >= start then
            elapsed := now - start
        else
            elapsed := ($FFFFFFFF - start) + now + 1;
    until elapsed >= ticks;
end;

procedure proc_await;
begin
    { Caller must set CurrentProcess^.State := psAwaiting before calling.
      This procedure just spin-waits until an ISR sets the state back
      to something other than psAwaiting. }
    if CurrentProcess <> nil then begin
        while CurrentProcess^.State = psAwaiting do
            asm hlt end;
    end;
end;

procedure proc_suspend;
begin
    if CurrentProcess <> nil then begin
        asm pushf; cli end;
        CurrentProcess^.State := psSuspended;
        asm popf end;
        asm
            hlt
        end;
    end;
end;

procedure proc_exit(exitCode : uint32);
begin
    if CurrentProcess <> nil then begin
        CurrentProcess^.ExitCode := exitCode;
        CurrentProcess^.State := psFinished;
        while true do begin
            asm
                hlt
            end;
        end;
    end;
end;

function growCurrentStack(stackPointer : PtrUInt) : TStackGrowthResult;
var
    execution   : TExecutionState;
    ctx         : PProcessContext;
    address     : PtrUInt;
    base        : PtrUInt;
    usableLimit : PtrUInt;
    required    : PtrUInt;
    target      : PtrUInt;

begin
    growCurrentStack := sgNotStack;
    if pmm_operation_active or vmm_operation_active then exit;
    GetExecutionState(execution);
    if (execution.Mode <> emFault) or (execution.FaultOrigin <> emScheduledProcess) then exit;
    if execution.Fault.Kind <> fkUnmappedAddress then exit;
    if not execution.Fault.HasAddress or not execution.Fault.HasErrorCode then exit;
    { Only a non-present supervisor data read or write may grow a stack. }
    if (execution.Fault.ErrorCode and not uint32($2)) <> 0 then exit;
    ctx := CurrentProcess;
    if (ctx = nil) or (ctx = IdleProcess) then exit;
    if (ctx^.State <> psRunning) or (ctx^.StackLimit = 0) or (ctx^.StackBase = nil) then exit;
    base := PtrUInt(ctx^.StackBase);
    address := execution.Fault.Address;
    if (stackPointer < ctx^.StackLimit) or (stackPointer >= ctx^.StackTop) then exit;
    if (address < ctx^.StackLimit) or (address >= base) then exit;
    { PUSH/CALL and interrupt-frame delivery can access below saved ESP.
      Large local allocations can place ESP below the fault address. }
    if address < stackPointer then
        if stackPointer - address > SMALL_PAGE_SIZE then exit;

    usableLimit := ctx^.StackLimit + SMALL_PAGE_SIZE;
    growCurrentStack := sgExhausted;
    if (address < usableLimit) or (stackPointer < usableLimit + FAULT_STACK_HEADROOM) then exit;
    required := stackPointer - FAULT_STACK_HEADROOM;
    if address < required then
        required := address;
    required := required and not PtrUInt(SMALL_PAGE_SIZE - 1);

    target := usableLimit;
    if base - usableLimit > STACK_GROWTH_INCREMENT then
        target := base - STACK_GROWTH_INCREMENT;
    if required < target then
        target := required;
    if not arch.x86.memory.virtual.grow_stack(ctx^.StackLimit, base, ctx^.StackTop, target) then exit;
    ctx^.StackBase := void(target);
    growCurrentStack := sgGrown;
end;

function markCurrentFaultInternal(stackPointer : PtrUInt; independentStack : Boolean) : Boolean;
var
    execution : TExecutionState;
    ctx       : PProcessContext;
    stackBase : PtrUInt;
    message   : PChar;
    written   : Boolean;

begin
    markCurrentFaultInternal := false;
    if pmm_operation_active or vmm_operation_active then exit;
    GetExecutionState(execution);
    if (execution.Mode <> emFault) or (execution.FaultOrigin <> emScheduledProcess) then exit;
    case execution.Fault.Kind of
        fkDivisionError, fkInvalidInstruction, fkUnmappedAddress, fkMemoryPermission,
        fkMisalignedAccess, fkBoundsViolation, fkProtectionViolation, fkNumericError,
        fkControlFlowViolation: message := FaultMessage(execution.Fault.Kind);
        fkStackExhausted: begin
            if not independentStack then exit;
            message := FaultMessage(execution.Fault.Kind);
        end;
    else
        exit;
    end;
    if (execution.Fault.Kind = fkProtectionViolation) and not execution.Fault.HasErrorCode then exit;
    ctx := CurrentProcess;
    if (ctx = nil) or (IdleProcess = nil) or (Processes = nil) then exit;
    if (ctx = IdleProcess) or (ctx^.ProcessID = 0) or (ctx^.State <> psRunning) then exit;
    if (IdleProcess^.SavedESP = 0) or (ctx^.PendingStorageTransfers <> 0) or ctx^.DeferKill then exit;
    if ctx^.StackBase = nil then exit;
    stackBase := PtrUInt(ctx^.StackBase);
    if stackPointer >= ctx^.StackTop then exit;
    if execution.Fault.Kind = fkStackExhausted then begin
        if (ctx^.StackLimit = 0) or (stackPointer < ctx^.StackLimit) then exit;
    end else begin
        if stackPointer < stackBase then exit;
        if not independentStack and (stackPointer - stackBase < FAULT_STACK_HEADROOM) then exit;
    end;

    written := bufTryWriteStrLn(ctx^.StdErr, message);
    ctx^.ExitCode := FaultExitCode(execution.Fault.Kind);
    ctx^.State := psError;

    io.syslog.log('PROCFAULT', 'Terminating ');
    io.syslog.writestring(@ctx^.Name[0]);
    io.syslog.writestring(' PID=');
    io.syslog.writehex(ctx^.ProcessID);
    io.syslog.writestring(' code=');
    io.syslog.writehexln(ctx^.ExitCode);
    io.syslog.logln('PROCFAULT', message);
    if execution.Fault.HasAddress then begin
        io.syslog.log('PROCFAULT', 'Address=');
        io.syslog.writehexln(execution.Fault.Address);
    end;
    if execution.Fault.HasInstruction then begin
        io.syslog.log('PROCFAULT', 'Instruction=');
        io.syslog.writehexln(execution.Fault.Instruction);
    end;
    if not written then io.syslog.logln('PROCFAULT', 'Process stderr did not accept the diagnostic.');
    markCurrentFaultInternal := true;
end;

function markCurrentFault(stackPointer : PtrUInt) : Boolean;
begin
    markCurrentFault := markCurrentFaultInternal(stackPointer, false);
end;

function markCurrentFaultOnExceptionStack(stackPointer : PtrUInt) : Boolean;
begin
    markCurrentFaultOnExceptionStack := markCurrentFaultInternal(stackPointer, true);
end;

{ ---- Resource binding ---- }

procedure bindResource(ctx : PProcessContext; kind : TResourceKind; handle : void; cleanup : TResourceCleanup);
var
    resList : PDList;
    binding : PResourceBinding;
begin
    if ctx = nil then exit;
    resList := PDList(ctx^.Resources);
    if resList = nil then exit;
    binding := PResourceBinding(DL_Add(resList));
    binding^.Kind := kind;
    binding^.Handle := handle;
    binding^.Cleanup := cleanup;
end;

procedure unbindResource(ctx : PProcessContext; handle : void);
var
    resList : PDList;
    binding : PResourceBinding;
    i       : uint32;
begin
    if ctx = nil then exit;
    resList := PDList(ctx^.Resources);
    if resList = nil then exit;
    for i := 0 to DL_Size(resList) - 1 do begin
        binding := PResourceBinding(DL_Get(resList, i));
        if binding^.Handle = handle then begin
            if binding^.Cleanup <> nil then
                binding^.Cleanup(binding^.Handle);
            DL_Delete(resList, i);
            exit;
        end;
    end;
end;

procedure unbindResourceNoCleanup(ctx : PProcessContext; handle : void);
var
    resList : PDList;
    binding : PResourceBinding;
    i       : uint32;
begin
    if ctx = nil then exit;
    resList := PDList(ctx^.Resources);
    if resList = nil then exit;
    for i := 0 to DL_Size(resList) - 1 do begin
        binding := PResourceBinding(DL_Get(resList, i));
        if binding^.Handle = handle then begin
            DL_Delete(resList, i);
            exit;
        end;
    end;
end;

procedure unbindAllResources(ctx : PProcessContext);
var
    resList : PDList;
    binding : PResourceBinding;
    i       : sint32;
begin
    if ctx = nil then exit;
    resList := PDList(ctx^.Resources);
    if resList = nil then exit;
    { Detach early so cleanup callbacks that re-enter find nothing }
    ctx^.Resources := nil;
    for i := sint32(DL_Size(resList)) - 1 downto 0 do begin
        binding := PResourceBinding(DL_Get(resList, uint32(i)));
        if binding <> nil then begin
            if binding^.Cleanup <> nil then
                binding^.Cleanup(binding^.Handle);
        end;
    end;
    DL_Free(resList);
end;

{ ---- Query ---- }

function processCount : uint32;
begin
    if Processes = nil then
        processCount := 0
    else
        processCount := DL_Size(Processes);
end;

function getProcessByIndex(idx : uint32) : PProcessContext;
var
    slotPtr : ^uint32;
begin
    getProcessByIndex := nil;
    if Processes = nil then exit;
    if idx >= DL_Size(Processes) then exit;
    slotPtr := DL_Get(Processes, idx);
    if slotPtr <> nil then
        getProcessByIndex := PProcessContext(slotPtr^);
end;

{ ---- Reaping ---- }

procedure reapFinished;
var
    i       : sint32;
    slotPtr : ^uint32;
    ctx     : PProcessContext;
    parent  : PProcessContext;
begin
    if Processes = nil then exit;
    { Iterate in reverse so index shifting from DL_Delete is safe }
    for i := sint32(DL_Size(Processes)) - 1 downto 0 do begin
        slotPtr := DL_Get(Processes, uint32(i));
        if slotPtr = nil then continue;
        ctx := PProcessContext(slotPtr^);
        if (ctx^.State = psFinished) or (ctx^.State = psError) then begin
            { Don't reap the currently running process }
            if ctx = CurrentProcess then continue;
            if ctx^.PendingStorageTransfers <> 0 then continue;
            { Never reap the idle process }
            if ctx^.ProcessID = 0 then continue;
            { Notify parent (if it exists) that a child has exited }
            if ctx^.ParentID <> 0 then begin
                parent := findByID(ctx^.ParentID);
                if parent <> nil then
                    sendMessage(parent^.ProcessID, smChildExited, void(ctx^.ProcessID));
            end;
            { Clean up file descriptors }
            if ctx^.FDTable <> nil then begin
                fd_table_free(PFDTable(ctx^.FDTable));
                ctx^.FDTable := nil;
            end;
            { Free per-process CWD }
            if ctx^.Cwd <> nil then begin
                kfree(void(ctx^.Cwd));
                ctx^.Cwd := nil;
            end;
            FreeEnvironment(ctx);
            { Clean up resources }
            unbindAllResources(ctx);
            freeParams(ctx^.LaunchParams);
            if ctx^.ExecutablePath <> nil then
                kfree(void(ctx^.ExecutablePath));
            { Free stack }
            releaseProcessStack(ctx);
            { Remove from table }
            DL_Delete(Processes, uint32(i));
            { Free context }
            kfree(void(ctx));
        end;
    end;
end;

{ ---- Scheduler ---- }

function scheduler_pick_next : PProcessContext;
begin
    inc(CurrentProcess^.CpuTicks);
    { Reap dead processes first }
    reapFinished;

    { Check if current process still has quantum left }
    if CurrentProcess^.State = psRunning then begin
        CurrentProcess^.TicksUsed := CurrentProcess^.TicksUsed + 1;
        if CurrentProcess^.TicksUsed < CurrentProcess^.Quantum then begin
            scheduler_pick_next := CurrentProcess;
            exit;
        end;
        { Quantum expired, move to ready }
        CurrentProcess^.State := psReady;
        CurrentProcess^.TicksUsed := 0;
    end;

    scheduler_pick_next := scheduler_pick_runnable;
end;

function scheduler_pick_runnable : PProcessContext;
var
    count   : uint32;
    i       : uint32;
    idx     : uint32;
    slotPtr : ^uint32;
    ctx     : PProcessContext;

begin
    count := DL_Size(Processes);

    { Round-robin: scan from SchedulerIndex, skipping idle }
    if SchedulerIndex >= count then
        SchedulerIndex := 0;

    for i := 0 to count - 1 do begin
        idx := (SchedulerIndex + i) mod count;
        slotPtr := DL_Get(Processes, idx);
        if slotPtr = nil then continue;
        ctx := PProcessContext(slotPtr^);
        if ctx^.ProcessID = 0 then continue;  { Skip idle in round-robin }
        if (ctx^.State = psReady) or (ctx^.State = psCreated) then begin
            ctx^.State := psRunning;
            ctx^.TicksUsed := 0;
            SchedulerIndex := (idx + 1) mod count;
            scheduler_pick_runnable := ctx;
            exit;
        end;
    end;

    { No runnable process found — fall back to idle }
    IdleProcess^.State := psRunning;
    IdleProcess^.TicksUsed := 0;
    scheduler_pick_runnable := IdleProcess;
end;

{ ---- Terminal commands ---- }

{ Write a string padded with spaces to exactly 'width' characters }
procedure bufWritePadded(buf : POutBuf; s : pchar; width : uint32);
var
    len, j : uint32;
begin
    len := stringSize(s);
    bufWriteStr(buf, s);
    if len < width then
        for j := 1 to width - len do
            bufWriteChar(buf, ' ');
end;

procedure terminal_command_ps(params : PParamList; stdin_buf, stdout_buf, stderr_buf : POutBuf);
var
    i       : uint32;
    slotPtr : ^uint32;
    ctx     : PProcessContext;
    stStr   : pchar;
begin
    push_trace('proc.mgr.terminal_command_ps');

    bufWriteStrLn(stdout_buf, 'PID        NAME                      STATE       PRI');
    bufWriteStrLn(stdout_buf, '---------- ------------------------- ----------- ---');

    if Processes <> nil then begin
        for i := 0 to DL_Size(Processes) - 1 do begin
            slotPtr := DL_Get(Processes, i);
            if slotPtr = nil then continue;
            ctx := PProcessContext(slotPtr^);

            { PID — bufWriteHex writes exactly 10 chars, pad 1 space }
            bufWriteHex(stdout_buf, ctx^.ProcessID);
            bufWriteChar(stdout_buf, ' ');

            { Name — pad to 26 chars (25 + 1 separator) }
            bufWritePadded(stdout_buf, @ctx^.Name[0], 26);

            { State — pad to 12 chars (11 + 1 separator) }
            case ctx^.State of
                psCreated:    stStr := 'Created';
                psRunning:    stStr := 'Running';
                psReady:      stStr := 'Ready';
                psSuspended:  stStr := 'Suspended';
                psAwaiting:   stStr := 'Awaiting';
                psFinished:   stStr := 'Finished';
                psError:      stStr := 'Error';
            else
                stStr := 'Unknown';
            end;
            bufWritePadded(stdout_buf, stStr, 12);

            { Priority }
            bufWriteIntLn(stdout_buf, ctx^.Priority);
        end;
    end;

    pop_trace;
end;

procedure terminal_command_kill(params : PParamList; stdin_buf, stdout_buf, stderr_buf : POutBuf);
var
    pidStr : pchar;
    pid    : uint32;
begin
    push_trace('proc.mgr.terminal_command_kill');

    if paramCount(params) < 1 then begin
        bufWriteStrLn(stderr_buf, 'Usage: KILL <pid_hex>');
        pop_trace;
        exit;
    end;

    pidStr := getParam(0, params);
    pid := hexStringToInt(pidStr);
    if findByID(pid) = nil then begin
        bufWriteStrLn(stderr_buf, 'Process not found.');
        pop_trace;
        exit;
    end;

    kill(pid);
    bufWriteStr(stdout_buf, 'Killed process ');
    bufWriteHexLn(stdout_buf, pid);

    pop_trace;
end;

procedure terminal_command_terminate(params : PParamList; stdin_buf, stdout_buf, stderr_buf : POutBuf);
var
    pidStr : pchar;
    pid    : uint32;
begin
    push_trace('proc.mgr.terminal_command_terminate');

    if paramCount(params) < 1 then begin
        bufWriteStrLn(stderr_buf, 'Usage: TERMINATE <pid_hex>');
        pop_trace;
        exit;
    end;

    pidStr := getParam(0, params);
    pid := hexStringToInt(pidStr);
    if findByID(pid) = nil then begin
        bufWriteStrLn(stderr_buf, 'Process not found.');
        pop_trace;
        exit;
    end;

    terminate(pid);
    bufWriteStr(stdout_buf, 'Sent terminate to ');
    bufWriteHexLn(stdout_buf, pid);

    pop_trace;
end;

{ ---- Init ---- }

procedure init;
var
    slotPtr : ^uint32;
begin
    push_trace('proc.mgr.init');
    io.syslog.logln('PROCMGR', 'INIT BEGIN.');

    { Create process table }
    Processes := DL_New(SizeOf(uint32));
    SchedulerIndex := 0;

    { Create idle process — PID 0, unkillable, uses core.version main stack }
    IdleProcess := PProcessContext(kalloc(SizeOf(TProcessContext)));
    memset(uint32(IdleProcess), 0, SizeOf(TProcessContext));
    InitExecutionState(IdleProcess^.SavedExecutionState, emSystem);
    IdleProcess^.ProcessID := 0;
    copyName(@IdleProcess^.Name[0], 'Idle', 32);
    IdleProcess^.State := psRunning;
    IdleProcess^.Priority := 0;
    IdleProcess^.Quantum := 1;  { Yield to real processes ASAP }
    IdleProcess^.PendingMsg := smNone;
    IdleProcess^.Resources := void(DL_New(SizeOf(TResourceBinding)));
    IdleProcess^.FDTable := void(fd_table_new);
    IdleProcess^.Cwd := stringCopy('/');
    { No stack allocation — idle runs on the core.version's original stack }
    slotPtr := DL_Add(Processes);
    slotPtr^ := uint32(IdleProcess);
    CurrentProcess := IdleProcess;

    io.syslog.logln('PROCMGR', 'Idle process created (PID 0).');

    io.syslog.logln('PROCMGR', 'INIT END.');
    pop_trace;
end;

initialization
    boot.mgr.registerBoot('proc.mgr', @Init, 'Process Manager', 'driver.storage.fs*');

end.
