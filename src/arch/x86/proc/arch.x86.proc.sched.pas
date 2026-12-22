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

{ Initialise: overwrite IDT gate 32 with our custom ISR. }
procedure init;
procedure abandon_faulted_process;

{ No idle ESP variable needed — idle is now a formal process (PID 0)
  with its SavedESP managed like any other process. }

implementation

uses
    arch.x86.idt,
    arch.x86.isr.mgr,
    proc.mgr,
    proc.types,
    core.util,
    arch.x86.util,
    io.syslog,
    debug.tracer,
    proc.execution;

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
    EnterExecutionMode(emInterrupt, proc.mgr.CurrentProcess^.SavedExecutionState);
    proc.mgr.CurrentProcess^.SavedESP := saved_esp;

    { 2. Dispatch all hooks registered on interrupt 32 (timer hooks).
         This fires TMR_0_ISR.Main which in turn fires BDA tick,
         graphics refresh, driver.bus.usb hotplug, etc. }
    arch.x86.isr.mgr.dispatchHooks(32);

    { 3. Send End-Of-Interrupt to the master PIC }
    outb($20, $20);

    { 4. Pick the next process to run (always returns non-nil; idle as fallback) }
    SetExecutionMode(emSystem);
    next := proc.mgr.scheduler_pick_next;
    proc.mgr.CurrentProcess := next;

    { 5. Return the selected process ESP }
    do_context_switch_work := next^.SavedESP;
end;

procedure resume_execution;
begin
    RestoreExecutionState(proc.mgr.CurrentProcess^.SavedExecutionState);
end;

function select_fault_replacement : uint32;
var
    next : PProcessContext;

begin
    SetExecutionMode(emSystem);
    next := proc.mgr.scheduler_pick_runnable;
    proc.mgr.CurrentProcess := next;
    select_fault_replacement := next^.SavedESP;
end;

procedure restore_scheduled_context; assembler; nostackframe;
asm
    mov esp, eax
    call resume_execution
    pop gs
    pop fs
    pop es
    pop ds
    popad
    iretd
end;

procedure abandon_faulted_process; assembler; nostackframe;
asm
    cli
    { The faulted stack cannot be reaped until another stack is active. }
    call select_fault_replacement
    jmp restore_scheduled_context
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
    jmp restore_scheduled_context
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
