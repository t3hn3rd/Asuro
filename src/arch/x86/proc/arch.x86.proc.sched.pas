//  Copyright 2021 Kieron Morris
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
    ContextSwitcher - Custom IRQ0 handler for preemptive context switching.

    Replaces the default ISR_32 with a naked assembly stub that saves the
    interrupted context (PUSHAD + segment regs), calls a Pascal helper to
    dispatch timer hooks, send EOI, and run the scheduler, then restores
    the next process context (or idles) via the returned ESP.

    @author(Kieron Morris <kjm@kieronmorris.me>)
}
unit arch.x86.proc.sched;

{$ASMMODE intel}

interface

uses
    arch.x86.idt, arch.x86.isr.mgr, proc.mgr, proc.types, core.util, arch.x86.util, io.syslog, debug.tracer;

{ Initialise: overwrite IDT gate 32 with our custom ISR. }
procedure init;

{ No idle ESP variable needed — idle is now a formal process (PID 0)
  with its SavedESP managed like any other process. }

implementation

procedure dispatchProcessCallback;
var callback : TProcessEntryPoint;
begin
    if Assigned(CurrentProcess^.OpenCompletion) then
        callback := CurrentProcess^.OpenCompletion
    else begin
        callback := CurrentProcess^.ResumeCallback;
        CurrentProcess^.ResumeCallback := nil;
    end;
    if Assigned(callback) then callback(CurrentProcess);
end;

function restoreProcessStack : uint32;
begin
    restoreProcessStack := CurrentProcess^.CallbackReturnESP;
    CurrentProcess^.CallbackReturnESP := 0;
    if CurrentProcess^.PendingMsg = smKill then CurrentProcess^.State := psFinished;
end;

procedure callbackEntry; assembler; nostackframe;
asm
    { Asuro enables x87, SSE and optionally AVX in XCR0. Keep their state
      across application code just as the saved interrupt frame keeps GPRs. }
    and esp, -64
    sub esp, 832
    mov eax, cr4
    test eax, $40000
    jz @saveLegacy
    mov edi, esp
    xor eax, eax
    mov ecx, 208
    rep stosd
    xor ecx, ecx
    xgetbv
    db $0F, $AE, $24, $24  { XSAVE [ESP] }
    jmp @dispatch
@saveLegacy:
    test eax, $200
    jz @saveX87
    fxsave [esp]
    jmp @dispatch
@saveX87:
    fnsave [esp]
@dispatch:
    call dispatchProcessCallback
    cli
    mov eax, cr4
    test eax, $40000
    jz @restoreLegacy
    xor ecx, ecx
    xgetbv
    db $0F, $AE, $2C, $24  { XRSTOR [ESP] }
    jmp @resume
@restoreLegacy:
    test eax, $200
    jz @restoreX87
    fxrstor [esp]
    jmp @resume
@restoreX87:
    frstor [esp]
@resume:
    call restoreProcessStack
    mov esp, eax
    pop gs
    pop fs
    pop es
    pop ds
    popad
    iretd
end;

function resumeStack(ctx : PProcessContext) : uint32;
const
    frameSize = 60;  { four segments, pushad, EIP, CS, EFLAGS }
var frame : uint32;
begin
    resumeStack := ctx^.SavedESP;
    if (not Assigned(ctx^.ResumeCallback) and not Assigned(ctx^.OpenCompletion)) or (ctx^.CallbackStack = nil) or
       (ctx^.CallbackReturnESP <> 0) or (ctx^.PendingStorageTransfers <> 0) or
       (ctx^.State <> psRunning) or (ctx^.PendingMsg in [smKill, smTerminate]) then exit;
    frame := uint32(ctx^.CallbackStack) + PROCESS_STACK_SIZE - frameSize;
    memcpy(ctx^.SavedESP, frame, frameSize);
    PUInt32(frame + 48)^ := uint32(@callbackEntry);
    PUInt32(frame + 56)^ := $202;
    ctx^.CallbackReturnESP := ctx^.SavedESP;
    resumeStack := frame;
end;

{ -----------------------------------------------------------------------
  do_context_switch_work
  Pascal helper called from the assembly ISR.  Receives the current ESP
  (pointing to the GS..EFLAGS save area), dispatches timer hooks, sends
  EOI, runs the scheduler and returns the ESP for the next context.
  Uses register calling convention: saved_esp in EAX, result in EAX.
  ----------------------------------------------------------------------- }
function do_context_switch_work(saved_esp : uint32) : uint32;
var
    next : PProcessContext;
begin
    { 1. Save ESP into the current process }
    proc.mgr.CurrentProcess^.SavedESP := saved_esp;

    { 2. Dispatch all hooks registered on interrupt 32 (timer hooks).
         This fires TMR_0_ISR.Main which in turn fires BDA tick,
         graphics refresh, driver.bus.usb hotplug, etc. }
    arch.x86.isr.mgr.dispatchHooks(32);

    { 3. Send End-Of-Interrupt to the master PIC }
    outb($20, $20);

    { 4. Pick the next process to run (always returns non-nil; idle as fallback) }
    next := proc.mgr.scheduler_pick_next;
    proc.mgr.CurrentProcess := next;

    { 5. Return the selected process ESP }
    do_context_switch_work := resumeStack(next);
end;

{ -----------------------------------------------------------------------
  context_switch_isr
  Naked assembly ISR that replaces ISR_32 (IRQ0 / PIT timer).

  Stack on entry (pushed by CPU):
      [ESP+8] EFLAGS
      [ESP+4] CS
      [ESP+0] EIP

  We push general-purpose and segment registers, call the Pascal helper,
  switch ESP to the returned value, pop registers and IRETD.
  ----------------------------------------------------------------------- }
procedure context_switch_isr; assembler; nostackframe;
asm
    { Save all general-purpose registers (EAX,ECX,EDX,EBX,ESP,EBP,ESI,EDI) }
    pushad

    { Save segment registers }
    push ds
    push es
    push fs
    push gs

    { Load core.version data segments }
    mov ax, $10
    mov ds, ax
    mov es, ax
    mov fs, ax
    mov gs, ax

    { Call Pascal helper: EAX = current ESP (register calling convention).
      Returns new ESP in EAX. }
    mov eax, esp
    call do_context_switch_work
    mov esp, eax

    { Restore segment registers }
    pop gs
    pop fs
    pop es
    pop ds

    { Restore general-purpose registers }
    popad

    { Return from interrupt }
    iretd
end;

{ -----------------------------------------------------------------------
  init
  Override IDT gate 32 with our custom ISR.  Must be called AFTER
  arch.x86.isr.mgr.init so that the default gate has been set up first.
  ----------------------------------------------------------------------- }
procedure init;
begin
    arch.x86.idt.set_gate(32, uint32(@context_switch_isr), $08, ISR_RING_0);
    debug.tracer.push_trace('arch.x86.proc.sched.init');
end;

end.