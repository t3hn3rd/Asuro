# Process Management — Architecture Plan

## Overview
A **preemptive** process management system for the Asuro kernel. Processes execute on the kernel's main thread (replacing the idle HLT loop). The 1024 Hz timer interrupt (IRQ0) preempts the running process, dispatches all existing kernel hooks (graphics, USB, network, BIOS tick, etc.) as normal, then the scheduler decides whether to resume the same process or context-switch to another. When no process is runnable, the CPU idles via HLT. This lays the groundwork for running WASM VM instances as first-class processes.

### Key Principle: Timer Hooks Are Untouched
All existing `TMR_0_ISR` hooks (`bios_data_area.tick_update`, `graphicsrefresh`, `usbhotplug`, TCP timers, etc.) continue to be dispatched **identically** on every IRQ0. The context switch happens **after** hooks have run, not instead of them.

## Design Decisions
| Decision | Choice | Rationale |
|---|---|---|
| Scheduling model | **Preemptive** (timer-driven context switch) | Main thread is wasted on HLT; preemption gives true concurrency; processes can run real code between interrupts |
| Context switch mechanism | IRQ0 saves/restores per-process kernel stack (ESP swap) | Single-stack-swap is the simplest correct approach for ring-0; no TSS task-switching needed |
| Per-process stack | 8 KB `kalloc`'d kernel stack per process | Large enough for nested calls + interrupt frames; small enough for many processes |
| Idle task | The original `kernel.yield()` HLT loop | When no process is runnable, scheduler returns the idle ESP; IRET resumes the HLT loop |
| Timer hooks | Unchanged — dispatched every IRQ0 before scheduling | Zero impact on existing hook-based subsystems (graphics, USB, network, BIOS) |
| Timer source | 1024 Hz TMR_0_ISR via IRQ0 (ISR_32) | Proven; all hooks already registered here |
| Process table | DList of `PProcessContext` pointers | Dynamic, contiguous; matches TCP/TCB pattern; avoids static array bloat |
| Process IDs | `rand32()` | Already used for TCP ISN; simple, collision-unlikely for ≤65535 processes |
| StdIO model | Per-process `POutBuf` triple | Extends existing stdio pattern; vterminal already knows how to render `POutBuf` |
| Resource bindings | Per-process hook DList | Allows sockets, timers, etc. to be bound to a process and cleaned up on destroy |
| Backwards compat | Legacy commands wrapped as processes | Existing `TCommandMethod` callbacks run as a process entry point, finish in one quantum |
| Re-entrancy guard | CLI/STI spinlocks on `kalloc`/`kfree` and shared state | Prevents heap corruption when process is preempted mid-allocation |
| Unit location | `src/processmanager.pas` + `src/contextswitcher.pas` | processmanager owns the table & API; contextswitcher owns the assembly stub |

## Data Structures (new `src/include/proctypes.pas`)

### Process State Enum
```pascal
TProcessState = (
    psCreated,      { Allocated, stack prepared, not yet scheduled }
    psRunning,      { Currently executing on the main thread }
    psReady,        { Runnable but not the current process }
    psSuspended,    { Paused — will not be scheduled }
    psAwaiting,     { Blocked on I/O or event — will not be scheduled }
    psFinishing,    { Marked for cleanup — destroy runs next schedule }
    psFinished,     { Terminal state — safe to reap }
    psError         { Unrecoverable error — safe to reap }
);
```

### System Message Enum
```pascal
TProcessSysMsg = (
    smNone,         { No message }
    smTerminate,    { Graceful shutdown requested }
    smKill,         { Immediate forced shutdown }
    smSuspend,      { Pause execution }
    smResume,       { Resume from suspended }
    smInput,        { New data available on stdin }
    smChildExited,  { A child process has exited }
    smCustom        { User-defined message (payload in MsgData) }
);
```

### Process Entry Point
```pascal
{ Every process is a procedure that receives its own context pointer.
  When this procedure returns, the process is automatically moved to psFinished. }
TProcessEntryPoint = procedure(ctx : PProcessContext);
```

### Resource Binding
```pascal
TResourceKind = (
    rkSocket,       { TCP/UDP socket }
    rkTimer,        { A timer hook }
    rkFileHandle,   { VFS file descriptor }
    rkCustom        { Arbitrary pointer }
);

PResourceBinding = ^TResourceBinding;
TResourceBinding = record
    Kind    : TResourceKind;
    Handle  : void;           { The resource pointer (PTCPSocket, etc.) }
    Cleanup : pointer;        { Optional cleanup procedure(handle: void) }
end;
```

### Process Context
```pascal
const
    PROCESS_STACK_SIZE = 8192;  { 8 KB per-process kernel stack }

PProcessContext = ^TProcessContext;
TProcessContext = record
    { Identity }
    ProcessID   : uint32;           { Unique ID via rand32() }
    Name        : array[0..31] of char; { Human-readable name }
    ParentID    : uint32;           { PID of parent (0 = kernel) }

    { State }
    State       : TProcessState;
    ExitCode    : uint32;

    { StdIO — per-process I/O buffers }
    StdIn       : POutBuf;          { Input buffer (written to by terminal/parent) }
    StdOut      : POutBuf;          { Output buffer (read by terminal for display) }
    StdErr      : POutBuf;          { Error buffer (read by terminal for display) }

    { Entry point }
    EntryPoint  : TProcessEntryPoint; { The procedure that IS the process }

    { Context switch state }
    SavedESP    : uint32;           { Saved stack pointer (set by context switch) }
    StackBase   : pointer;          { Base of kalloc'd stack (for kfree on reap) }
    StackTop    : uint32;           { Top of stack (StackBase + PROCESS_STACK_SIZE) }

    { Scheduling }
    Priority    : uint8;            { 1 = low, 255 = high; affects quantum length }
    Quantum     : uint16;           { Ticks before preemption (derived from Priority) }
    TicksUsed   : uint16;           { Ticks consumed this quantum }

    { System messages }
    PendingMsg  : TProcessSysMsg;   { Next message to deliver }
    MsgData     : void;             { Optional message payload }

    { Resource bindings }
    Resources   : void;             { PDList of TResourceBinding }

    { User-defined state }
    Local       : void;             { Arbitrary pointer (PWASMContext, etc.) }
end;
```

## Process Lifecycle

```
    processmanager.create()
           │
           ▼
     ┌─────────────┐
     │  psCreated   │  Context + stack allocated, fake interrupt frame pushed,
     └──────┬───────┘  added to process table as psReady
            │
            │  Scheduler selects this process → context switch
            │  IRET "returns" into process_trampoline → calls EntryPoint(ctx)
            ▼
     ┌─────────────┐
     │  psRunning   │◄──────────────────────┐
     └──────┬───────┘                       │
            │  Process code executes on      │
            │  the main thread; preempted    │
            │  by IRQ0 every quantum         │
            │                                │
            ├─ process calls proc_yield()    │
            │  → state set to psAwaiting ────┤  (resumed when smResume/smInput received)
            │                                │
            ├─ process calls proc_suspend()  │
            │  → state set to psSuspended ───┘  (resumed via smResume)
            │
            │  Process returns from EntryPoint (or calls proc_exit)
            │  → trampoline sets state to psFinished
            ▼
     ┌─────────────┐
     │  psFinished  │  Reaped by processmanager.reap():
     └─────────────┘  unbindAllResources, kfree stack, kfree context
```

### Lifecycle Rules
1. **A process is a procedure.** `EntryPoint(ctx)` runs as actual code on the main thread. When it returns, the process is done.
2. **Preemption is transparent.** The process does not need to yield or tick — IRQ0 preempts it automatically and the scheduler may switch to another process.
3. **The process can cooperate** by calling `proc_yield()` (release remaining quantum), `proc_await()` (block until event), or `proc_suspend()` (pause until explicit resume).
4. **External actors** send system messages via `processmanager.sendMessage()`. Messages are delivered as a flag check — the process can poll `ctx^.PendingMsg` or ignore it.
5. **smKill** is the exception: the process manager forcibly moves state to `psFinished` and reaps on the next scheduling pass (the process code is abandoned, stack freed).
6. **smTerminate** sets a flag the process should poll. Well-behaved processes check `ctx^.PendingMsg` periodically and return cleanly.

## Context Switcher (`contextswitcher.pas`)

The heart of the preemptive model. This unit replaces the generic `ISR_32` (IRQ0) handler with a custom assembly stub that performs the context switch.

### How It Works

**Current flow (unchanged for hooks):**
```
IRQ0 fires → CPU pushes EFLAGS, CS, EIP onto current stack
           → Enters ISR_32 handler
           → TMR_0_ISR hooks are dispatched (graphics, USB, BIOS tick, TCP, etc.)
```

**New flow (added after hooks):**
```
           → Save current ESP into CurrentProcess^.SavedESP
           → Call scheduler.pickNext() → returns PProcessContext (or nil for idle)
           → Load new process's SavedESP into ESP
           → EOI ($20 → port $20)
           → POPAD + POP segment regs + IRET
           → CPU resumes executing the new (or same) process
```

### Assembly Stub (pseudocode)
```nasm
context_switch_isr:
    ; --- Save interrupted process's registers ---
    pushad                          ; EAX, ECX, EDX, EBX, ESP, EBP, ESI, EDI
    push ds
    push es
    push fs
    push gs

    mov ax, $10                     ; Kernel data segment
    mov ds, ax
    mov es, ax
    mov fs, ax
    mov gs, ax

    ; --- Save current ESP ---
    mov eax, [current_process]      ; PProcessContext pointer (or nil if idle)
    test eax, eax
    jz .skip_save
    mov [eax + SavedESP_offset], esp
.skip_save:

    ; --- Dispatch all TMR_0_ISR hooks (unchanged) ---
    call tmr0_dispatch_hooks

    ; --- Ask scheduler for next process ---
    call scheduler_pick_next        ; Returns PProcessContext in EAX (nil = idle)
    mov [current_process], eax

    test eax, eax
    jz .load_idle
    mov esp, [eax + SavedESP_offset]  ; Switch to next process's stack
    jmp .restore

.load_idle:
    mov esp, [idle_esp]             ; Switch to idle task stack

.restore:
    ; --- EOI ---
    mov al, $20
    out $20, al

    ; --- Restore new process's registers ---
    pop gs
    pop fs
    pop es
    pop ds
    popad
    iret                            ; Resume (potentially different) process
```

### Idle Task
The idle task is the original `kernel.yield()` HLT loop. Its ESP is captured once during init before any process is created. When the scheduler returns `nil` (no runnable process), the context switcher loads the idle ESP. The IRET jumps back into the HLT loop. The next IRQ0 will check again.

### Stack Frame Layout (per process)
When a new process is created, its stack is initialized with a fake interrupt frame so that the first context switch "returns" into it:

```
    StackBase + PROCESS_STACK_SIZE (high addresses)
    ┌───────────────────────────┐
    │  EFLAGS ($0202 = IF set)  │  ← IRET pops this
    │  CS     ($08)             │  ← IRET pops this
    │  EIP    (→ trampoline)    │  ← IRET pops this
    │  EAX    (0)               │  ← POPAD restores
    │  ECX    (0)               │
    │  EDX    (0)               │
    │  EBX    (0)               │
    │  ESP    (ignored by POPAD)│
    │  EBP    (0)               │
    │  ESI    (0)               │
    │  EDI    (0)               │
    │  DS     ($10)             │  ← POP DS restores
    │  ES     ($10)             │
    │  FS     ($10)             │
    │  GS     ($10)             │
    └───────────────────────────┘
    ← SavedESP points here
```

The trampoline is a small Pascal procedure:
```pascal
procedure process_trampoline;
{ This is the EIP that IRET jumps to on first schedule }
begin
    STI;  { Re-enable interrupts (IRET would have set IF from EFLAGS, but be safe) }
    CurrentProcess^.State := psRunning;
    CurrentProcess^.EntryPoint(CurrentProcess);  { Run the process }
    { If EntryPoint returns, process is done }
    CurrentProcess^.State := psFinished;
    { Yield to scheduler — we can't just return, we need to wait for next IRQ0 }
    while true do HLT;
end;
```

## Process Manager Unit (`processmanager.pas`)

### Interface
```pascal
unit processmanager;

interface

uses
    proctypes,
    stdio;

{ Core API }
function  create(name : pchar;
                 entry : TProcessEntryPoint;
                 localData : void;
                 priority : uint8) : PProcessContext;

function  findByID(pid : uint32) : PProcessContext;
function  findByName(name : pchar) : PProcessContext;
procedure sendMessage(pid : uint32; msg : TProcessSysMsg; data : void);
procedure terminate(pid : uint32);           { Sends smTerminate }
procedure kill(pid : uint32);                { Forces immediate destroy + reap }

{ Process self-management (called by the running process) }
procedure proc_yield;                        { Voluntarily release remaining quantum }
procedure proc_await;                        { Block until an event/message arrives }
procedure proc_suspend;                      { Pause self until explicit resume }
procedure proc_exit(exitCode : uint32);      { Terminate self }

{ Resource binding }
procedure bindResource(ctx : PProcessContext; kind : TResourceKind; handle : void; cleanup : pointer);
procedure unbindResource(ctx : PProcessContext; handle : void);
procedure unbindAllResources(ctx : PProcessContext);

{ Legacy command wrapper }
function  runCommand(method : TCommandMethod; params : PParamList;
                     stdin_buf, stdout_buf, stderr_buf : POutBuf) : PProcessContext;

{ Query }
function  processCount : uint32;
function  getProcessByIndex(idx : uint32) : PProcessContext;

{ Init (called from kernel.pas) }
procedure init;

{ Terminal commands: PS, KILL, TERMINATE }
```

### Internal Design

**Process Table:** `Processes : PDList` — stores `uint32` pointers to `TProcessContext` (same pattern as TCP connections DList).

**Scheduler (`scheduler_pick_next`):**
Called from the context switch ISR (in `contextswitcher.pas`) after all timer hooks have run.

```
function scheduler_pick_next : PProcessContext:
    { Reap dead processes first }
    Reap all psFinished/psError (unbind resources, kfree stack, kfree context, remove from table)

    { Increment TicksUsed on current process }
    if CurrentProcess <> nil and CurrentProcess^.State = psRunning then
        CurrentProcess^.TicksUsed += 1
        if CurrentProcess^.TicksUsed < CurrentProcess^.Quantum then
            return CurrentProcess  { Same process, still has quantum left }
        else
            CurrentProcess^.State := psReady
            CurrentProcess^.TicksUsed := 0

    { Round-robin through process table looking for psReady or psCreated }
    next := pick next psReady/psCreated process (round-robin from current index)
    if next <> nil then
        next^.State := psRunning  (or psCreated → first schedule via trampoline)
        return next
    else
        return nil  { No runnable process → idle }
```

**Priority:** `Quantum = Priority * BASE_QUANTUM`. Higher priority = more ticks before preemption. `BASE_QUANTUM = 8` (~8ms at 1024 Hz). A priority-1 process gets 8 ticks; priority-10 gets 80 ticks (~78ms).

**Reaping:** Dead processes are reaped at the **start** of the scheduling pass (inside the ISR, interrupts disabled). This is safe because no process code is running at that point.

## VTerminal Refactor — Multi-Instance Terminals

The vterminal is currently a singleton with ~12 global variables (scrollback buffer, input line, history, LVGL widget pointers, focus state). This prevents opening multiple terminals and tightly couples the UI to command execution.

### Goal
Refactor vterminal into a **multi-instance** design where each `launch` allocates its own `TVTermState` and each terminal instance runs commands as preemptive processes.

### TVTermState Record
All former globals move into a heap-allocated record:
```pascal
PVTermState = ^TVTermState;
TVTermState = record
    { LVGL widgets }
    win_id       : uint32;
    content      : Plv_obj;
    text_label   : Plv_obj;
    focused      : boolean;

    { Scrollback text buffer }
    text_buf     : array[0..MAX_TEXT-1] of char;
    text_len     : uint32;

    { Current input line }
    line_buf     : TCommandBuffer;
    line_len     : uint32;

    { Command history ring }
    hist         : array[0..HIST_SIZE-1] of TCommandBuffer;
    hist_count   : uint32;
    hist_head    : uint32;
    hist_pos     : sint32;
    saved_line   : TCommandBuffer;
    saved_len    : uint32;

    { Process integration }
    ForegroundPID : uint32;         { PID of the running command process, or 0 }
    fg_stdout     : POutBuf;        { Shared stdout buffer for the foreground process }
    fg_stderr     : POutBuf;        { Shared stderr buffer for the foreground process }
    last_drain    : uint32;         { stdout.len at last drain — for incremental rendering }
    last_drain_err: uint32;         { stderr.len at last drain }
    fg_params     : PParamList;     { Saved params pointer for cleanup after process finishes }
end;
```

### Instance Lifecycle
1. **`launch`** — `kalloc(SizeOf(TVTermState))`, initialise all fields, create LVGL window + widgets. Pass `state` as `user_data` to all LVGL event callbacks.
2. **Event callbacks** — retrieve state via `lv_event_get_user_data(e)`. No globals referenced.
3. **`onClose`** — if `ForegroundPID <> 0`, kill foreground process. Destroy LVGL widgets. `kfree(state)`.
4. **Desktop registers `launch`** once — each click creates a new independent terminal.

### Command Execution Flow (per-instance)
1. User types command, presses Enter.
2. `processCommand(state)` looks up the command via `stdio.findCommand`.
3. Creates per-process `POutBuf` buffers: `state^.fg_stdout := createOutBuf(1024)`, etc.
4. Calls `processmanager.runCommand(cmd^.method, params, stdin_buf, fg_stdout, fg_stderr)`.
5. Stores the returned `PProcessContext^.ProcessID` in `state^.ForegroundPID`.
6. Terminal enters **busy state** — keyboard input is buffered but Enter is ignored while a foreground process is active.

### Incremental Output Rendering
The graphics refresh tick (~120 FPS) already calls `desktop.update` → LVGL handler. We add a lightweight **drain check** in the vterminal's update path:

```pascal
procedure drainOutput(state : PVTermState);
var
    ctx : PProcessContext;
begin
    if state^.ForegroundPID = 0 then exit;
    ctx := processmanager.findByID(state^.ForegroundPID);

    { Drain any new stdout content since last check }
    if (state^.fg_stdout <> nil) and (state^.fg_stdout^.len > state^.last_drain) then begin
        appendTextRange(state, state^.fg_stdout^.buf, state^.last_drain, state^.fg_stdout^.len);
        state^.last_drain := state^.fg_stdout^.len;
    end;

    { Same for stderr }
    if (state^.fg_stderr <> nil) and (state^.fg_stderr^.len > state^.last_drain_err) then begin
        appendTextRange(state, state^.fg_stderr^.buf, state^.last_drain_err, state^.fg_stderr^.len);
        state^.last_drain_err := state^.fg_stderr^.len;
    end;

    { Check if process finished }
    if (ctx = nil) or (ctx^.State = psFinished) or (ctx^.State = psError) then begin
        { Final drain already done above }
        freeOutBuf(state^.fg_stdout);  state^.fg_stdout := nil;
        freeOutBuf(state^.fg_stderr);  state^.fg_stderr := nil;
        freeParams(state^.fg_params);  state^.fg_params := nil;
        state^.ForegroundPID := 0;
        state^.last_drain := 0;
        state^.last_drain_err := 0;
        showPrompt(state);
    end;

    refreshDisplay(state);
end;
```

This is called from a lightweight LVGL timer callback registered per-instance (e.g., every 100ms). No global hooks needed — each terminal polls its own foreground process.

### Foreground / Background
- Each terminal instance tracks its own `ForegroundPID`. Only that process's output is displayed in that terminal.
- Future: `&` suffix to run in background; `FG`/`BG`/`JOBS` commands (Phase 5).
- Multiple terminals can each have their own foreground process running simultaneously — true multitasking UI.

### Benefits
- **Multiple terminals** — each `launch` creates a fully independent instance.
- **No global state** — all callbacks use `user_data` to find their instance.
- **Per-terminal foreground process** — each terminal independently tracks and renders its command's output.
- **Clean teardown** — closing a terminal kills its foreground process and frees all per-instance memory.
- **Unchanged command procedures** — `TCommandMethod` callbacks write to `POutBuf` as before; they don't know (or care) which terminal instance owns them.

## Resource Binding System

Processes need access to shared resources (TCP sockets, VFS handles, etc.). When a process dies, its resources must be cleaned up.

### Binding Flow
```
1. Process creates a TCP socket:
      sock := tcp.connect(@ctx);
      processmanager.bindResource(myProcess, rkSocket, void(sock), @tcp.abort_connection);

2. Process runs normally, using sock.

3. On process destroy (normal or kill):
      processmanager.unbindAllResources(myProcess)
        → For each binding:
            if binding.Cleanup <> nil then
                TCleanupProc(binding.Cleanup)(binding.Handle)
            kfree(binding)
```

This ensures sockets are RST'd, files are closed, timers unhooked, etc. even on abnormal termination.

## Legacy Command Wrapper

To maintain backwards compatibility, existing `TCommandMethod` procedures are wrapped as true preemptive processes:

```pascal
procedure legacy_entry(ctx : PProcessContext);
var
    method : TCommandMethod;
    params : PParamList;
begin
    method := TCommandMethod(ctx^.EntryPoint); { Overloaded — see note }
    params := PParamList(ctx^.MsgData);
    method(params, ctx^.StdIn, ctx^.StdOut, ctx^.StdErr);
    { Procedure returns → trampoline sets psFinished }
end;
```

**How it works:** The legacy command procedure runs as real code on the process's own 8 KB stack. It calls `bufWriteStr`, `bufWriteInt`, etc. as normal. It may take microseconds (MEMINFO) or milliseconds (ARP table dump). Either way, when it returns, the process is done.

**For halt-based async commands** (PING, etc.): These currently set `stdio.Halted := true` and return immediately, with a timer hook doing work. Under the preemptive model, these can be refactored to loop inside the entry point:
```pascal
procedure ping_entry(ctx : PProcessContext);
begin
    while ctx^.PendingMsg <> smTerminate do begin
        icmp.send_echo(...);
        proc_await;  { Block until reply or timeout }
        { Display result }
    end;
end;
```
Until refactored, they continue to work via the legacy wrapper (the entry point returns immediately and the timer hook runs as before).

This means **zero changes** to existing command procedures. They just work.

## Terminal Commands

### `PS` — List Processes
```
PID         NAME                 STATE       PRI   EXIT
A3F21B00    dhclient             Running       5      -
0019CC42    ping 192.168.1.1     Awaiting     10      -
```

### `KILL <pid>` — Force-kill a Process
Calls `processmanager.kill(pid)`.

### `TERMINATE <pid>` — Graceful Shutdown
Calls `processmanager.terminate(pid)`.

## Re-entrancy & Shared State

Preemptive scheduling means a process can be interrupted **at any point** — including mid-`kalloc`, mid-DList-mutation, etc. Since all processes share the kernel address space, we need guards.

### Strategy: CLI/STI Critical Sections
```pascal
procedure enter_critical;  begin CLI; end;
procedure leave_critical;  begin STI; end;
```

These are placed around:
- `kalloc()` / `kfree()` — heap metadata must not be corrupted
- DList mutations (`DL_Add`, `DL_Delete`) on shared lists
- Any global variable write that another process or a timer hook might read

Timer hooks already run with interrupts disabled (TMR_0_ISR calls `CLI` first), so they are inherently safe.

**Cost:** ~2 instructions per critical section. At 1024 Hz interrupt rate, the window where we might preempt mid-critical-section is tiny. The guards just prevent the rare unlucky case.

### What Does NOT Need Guards
- Per-process `StdOut`/`StdErr` writes — only the owning process writes, terminal reads asynchronously (read-only is safe)
- Process-local data (`ctx^.Local`) — owned by one process
- `TProcessContext` fields modified only by the scheduler (which runs with interrupts disabled in the ISR)

## Memory Management Strategy
- `TProcessContext` allocated via `kalloc(SizeOf(TProcessContext))`, freed on reap.
- Per-process stack: `kalloc(PROCESS_STACK_SIZE)`, freed on reap. Stack grows downward from `StackBase + PROCESS_STACK_SIZE`.
- Per-process `StdIn`/`StdOut`/`StdErr` allocated via `stdio.createOutBuf()`, freed by the caller (vterminal or parent process).
- Resource bindings stored in a `PDList` per-process, each entry `kalloc`'d, freed on unbind.
- Process table is a single `PDList` storing `uint32` pointers to contexts.
- `Local` data is owned by the process — must be `kfree`'d before the entry point returns (or in a cleanup wrapper).

## Implementation Phases

### Phase 1: Core Infrastructure — Types & Process Manager
- [x] Create `src/include/proctypes.pas` with all type definitions (`TProcessState`, `TProcessSysMsg`, `TProcessEntryPoint`, `TProcessContext`, `TResourceBinding`, etc.)
- [x] Create `src/processmanager.pas` with: process table (DList), `create`, `findByID`, `findByName`, `sendMessage`, `terminate`, `kill`, `proc_yield`, `proc_await`, `proc_suspend`, `proc_exit`, `reap`
- [x] `PS` terminal command
- [x] `KILL` / `TERMINATE` commands
- [x] Register in `kernel.pas` init sequence (after stdio, before progmanager)
- [x] Compilation verification (no context switching yet — processes created but not run)

### Phase 2: Context Switcher & Preemption
- [x] Implement `contextswitcher.pas` with the assembly ISR stub
- [x] Capture idle ESP from `kernel.yield()` before entering the HLT loop
- [x] Replace ISR_32's IDT entry with the custom context switch stub
- [x] Implement `scheduler_pick_next` (round-robin with priority quantum)
- [x] Implement `process_trampoline` (entry/exit wrapper)
- [x] Fake interrupt frame construction in `processmanager.create`
- [x] PUSHF/CLI...POPF guards on `kalloc`/`kfree` in `lmemorymanager.pas`
- [x] Create two trivial test processes (print "Hello from program 1/2" once per second)
- [x] Boot-test: verify timer hooks (graphics, USB, BIOS tick) still fire
- [x] Boot-test: verify test processes run, interleave correctly, ~1 msg/sec each

### Phase 3: VTerminal Multi-Instance + Legacy Command Integration
- [x] `runCommand` wrapper for existing `TCommandMethod` commands (as `legacy_entry` process) — already implemented in `processmanager.pas`
- [x] Define `PVTermState`/`TVTermState` record containing all current vterminal globals
- [x] Refactor `launch` to `kalloc` a new `TVTermState` per invocation
- [x] Pass `state` as `user_data` to all LVGL event callbacks (`content_click_cb`, `content_key_cb`, `content_defocus_cb`)
- [x] Refactor all internal procedures (`appendText`, `refreshDisplay`, `showPrompt`, `processCommand`) to take `state : PVTermState` parameter
- [x] Refactor `onClose` to kill foreground process (if any) and `kfree(state)`
- [x] Modify `processCommand` to call `processmanager.runCommand` instead of calling `cmd^.method` directly
- [x] Implement `drainOutput(state)` — incremental stdout/stderr rendering via LVGL timer callback per-instance
- [x] Per-instance `ForegroundPID` tracking: block Enter while process is running, restore prompt on finish
- [x] Build + boot-test: zero panics, clean boot, test processes still interleaving at ~1 msg/sec
- [x] CTRL+C terminal interrupt — `LV_KEY_CTRLC` via keyboard hook, `killForeground` in vterminal
- [x] Per-terminal CWD and dir stack — CD/LS/PUSHD/POPD as vterminal builtins
- [ ] Verify all existing commands still work identically (MEMINFO, CPU, ARP, LS, etc.) — requires manual UI testing

### Phase 4: Resource Binding & Cleanup
- [x] `bindResource` / `unbindResource` / `unbindAllResources` — implemented in processmanager.pas (Phase 1)
- [x] `unbindResourceNoCleanup` — removes binding without invoking cleanup callback (prevents re-entrancy)
- [x] Re-entrancy safety — `unbindAllResources` detaches resource list before iterating
- [x] `OwnerPID` field on `TTCPSocket` — tracks owning process
- [x] `socket_cleanup` wrapper in tcp.pas — calls `abort_connection` to RST and destroy
- [x] TCP `connect` / `listen` auto-bind socket to `CurrentProcess`
- [x] TCP `DestroySocket` auto-unbinds from owning process (no cleanup, prevents infinite recursion)
- [x] Build + boot-test: clean boot, no crashes
- [ ] Integrate with VFS (file handles auto-bound) — N/A, VFS file operations are stubs
- [ ] Verify cleanup on kill (RST sockets, close files) — requires manual network testing

### Phase 5: Process-Aware Async Commands & Command Consolidation
- [x] Refactor PING to be a proper looping process — `src/prog/ping.pas`, heap-allocated state, 5s timeout
- [x] `proc_sleep_ms` universal sleep in processmanager.pas
- [x] Parent-child process relationship — `reapFinished` sends `smChildExited` to parent before reaping
- [x] Centralize all scattered `registerCommand` calls into `progmanager.pas` — 14 commands moved from 9 units (kernel, cpu, drivermanagement, processmanager, arp, ipv4, tcp, storagemanagement, usbcore)
- [x] Export command procedures in host unit interfaces — procedures remain with their data but registration is centralized
- [x] Add `&` background suffix support in vterminal — `TBackgroundJob` record, `bg_jobs` PDList per terminal
- [x] `JOBS` command — lists background jobs with status
- [x] `FG` command — brings first background job to foreground
- [ ] Refactor dhclient to be a background process (can already be launched with `&` suffix)

**Kept as-is (not moved):**
- E1000/MAC commands — conditionally registered in `load()` callback (hardware-dependent)
- TRACER command — circular dependency prevents export (stdio↔tracer)
- stdio builtins (VERSION, CLEAR, HELP, ECHO, TIME, REBOOT) — intrinsic shell commands

### Phase 6: WASM Integration (future)
- [ ] `PWASMContext` as `Local` data
- [ ] EntryPoint loads WASM module, enters execution loop
- [ ] Loop calls `wasm.vm.execute(N_INSTRUCTIONS)` per iteration, checks `PendingMsg`
- [ ] `smTerminate` breaks the loop → returns → psFinished
- [ ] Terminal command: `WASM <file.wasm>` → creates WASM process

## Files Modified/Created
| File | Changes |
|---|---|
| `src/include/proctypes.pas` | **New** — all process type definitions |
| `src/processmanager.pas` | **New** — core process management unit, scheduler, reaper, resource binding, `proc_sleep_ms` |
| `src/contextswitcher.pas` | **Rewritten** — custom ISR_32 assembly stub, idle ESP capture, trampoline |
| `src/kernel.pas` | Add `processmanager.init`, `contextswitcher.init`; modify `yield()` to capture idle ESP |
| `src/lmemorymanager.pas` | Add CLI/STI guards around `kalloc`/`kfree` |
| `src/prog/vterminal.pas` | **Major refactor** — multi-instance, CTRL+C (`killForeground`), per-terminal CWD/dir stack, FS builtins (CD/LS/PUSHD/POPD) |
| `src/prog/ping.pas` | **New** — standalone ICMP ping process with heap-allocated state, 5s timeout, concurrency-safe |
| `src/prog/testcmd.pas` | **New** — TEST command (5 lines with 1s delays via `proc_sleep_ms`) |
| `src/driver/video/lvgl.pas` | `LV_KEY_CTRLC` constant + Ctrl+C interception in keyboard hook |
| `src/driver/storage/vfs.pas` | Per-terminal VFS helpers (`makeAbsolutePathFrom`, `changeDirectoryFrom`, `GetDirectoryListingFrom`); removed FS command registrations |
| `src/driver/net/include/nettypes.pas` | `OwnerPID` field on `TTCPSocket` (Phase 4) |
| `src/driver/net/l4/tcp.pas` | Auto-bind sockets to calling process; `socket_cleanup` + `DestroySocket` unbind (Phase 4) |
| `src/driver/net/l4/icmp.pas` | `UserData` parameter on ICMP callbacks for ping concurrency |
| `src/progmanager.pas` | Central command registration + register testcmd, ping, and 14 commands from provider units |
| `src/stdio.pas` | Minor: expose halt state for legacy wrapper (Phase 3) |
| `src/isr/isrmanager.pas` | Minor: allow ISR_32 IDT gate to be overridden (Phase 2) |
| `src/vmemorymanager.pas` | Bugfix: `vtop` mask `$FFFFFF` → `$3FFFFF` (22-bit offset for 4MB pages) |

## Risk Considerations
| Risk | Mitigation |
|---|---|
| Triple-fault on bad ESP swap | Extensive serial logging in context switch; test with single trivial process first |
| Re-entrancy in `kalloc`/`kfree` | CLI/STI guards around all allocator calls |
| Timer hooks disrupted | Hooks dispatched **before** context switch — identical to today; test first |
| Process crash = kernel crash | Ring-0 limitation — processes share address space. Future: per-process fault handler |
| DList mutation during ISR reap | Reaping runs in ISR with interrupts disabled — no concurrent mutation possible |
| Memory leaks on process death | `unbindAllResources` + `kfree(stack)` + `kfree(ctx)` in reap |
| Legacy command compatibility | Legacy wrapper is a real process — runs the exact same code on its own stack |
| FPC runtime hidden globals | Avoid `Str()`, dynamic strings etc. in process code; use `bufWrite*` helpers |
| Stack overflow (8 KB limit) | Sufficient for typical commands; future: guard page at stack base (unmapped page → #PF → kill process) |
| WASM VM infinite loop | Preemption handles this naturally — VM process is preempted like any other |
| VTerminal multi-instance memory | Each instance is ~10 KB (4 KB scrollback + 1 KB input + 5 KB history). 10 terminals = ~100 KB — acceptable |
| LVGL user_data lifetime | State pointer must outlive the LVGL objects — guaranteed by `kfree` only in `onClose` after widget destruction |

## Process recovery and dynamically backed stacks

The `feature/process-recovery` branch starts from `feature/app-svc-execution-rework`. User testing on `feature/ash` identified corruption of a process stack allocation header following nested network diagnostics. Increasing the stack allocation from 8,192 to 8,000,000 bytes resolved the reproduction. The temporary allocation increase and allocator diagnostic were discarded from Ash, with the investigation and interpreter improvements retained in commit `81ac43be`. The earlier 8 KiB stack assumption in this document requires revision as part of the recovery milestone.

This branch implements fault attribution, best-effort process recovery and dynamically backed stacks on the existing x86 architecture. Keep process policy independent of CPU register layouts where practical and use native-width pointer and size types in new interfaces. The multi-architecture directory restructuring, shared public includes, broad pointer-width migration and additional architecture targets remain independent work. They are not prerequisites for this branch.

### Execution context and fault attribution

The agreed execution model has four modes, Scheduled Process, System, Interrupt and Fault. The execution mode belongs to the CPU, independently of `CurrentProcess` and the process lifecycle state. Preserve the previous mode on entry to each interrupt or exception and restore it on normal return. A fault must record the mode it interrupted before entering Fault mode. The CPU starts in System mode during boot and uses System mode for idle execution and scheduler decisions. IRQ0 runs its timer hooks in Interrupt mode, enters System mode for scheduling and cleanup, then restores the selected execution context at the context-switch boundary. The scheduled process identity remains separately available for diagnostics.

In a future branch, a dedicated System process will consume queued system work. Interrupt handlers can defer suitable work to this process to reduce interrupt latency. The worker will execute in System mode even though it has a process identity and is scheduled like other processes. The same mode tracking and fault attribution will apply. The queued system worker is deferred beyond this branch.

| Origin | Initial disposition |
| --- | --- |
| Scheduled process | Resolve known recoverable faults, such as legitimate stack growth. For an unrecoverable application fault, attempt process termination when the existing resource and execution state permit it. |
| System | Escalate scheduler, idle, boot or future system-worker faults to the existing kernel panic path unless an explicitly supported recovery mechanism is available. |
| Interrupt | Escalate to the existing kernel panic path unless the fault has an explicitly supported recovery path. |
| Fault | Treat as a nested exception and escalate through the emergency fault path. |

Ring 0 process execution can invoke shared kernel routines directly. The initial fault recovery policy is best effort, using known protections and preserving the panic path if recovery is unsafe. Comprehensive auditing of every kernel operation for safe abandonment is deferred. The base branch has `PendingStorageTransfers` and resource cleanup callbacks. The later `DeferKill` mechanism exists on the Ash branch and must be reconciled during integration. Fault disposition must never free a process stack or asynchronous buffers while another execution context still owns them.

### Initial implementation review

| Unit | Required consideration |
| --- | --- |
| `arch.x86.isr.mgr` | Ordinary interrupt vectors share `ISR_N`, which also currently dispatches CPU exception hooks and sends interrupt-controller acknowledgements. Separate context classification and ensure equivalent acknowledgement for hardware IRQs. |
| `arch.x86.proc.sched` | The custom IRQ0 assembly handler bypasses ordinary ISR dispatch and must enter Interrupt mode before timer hooks, then System mode before scheduler work. Restore the resumed execution mode at the actual context-switch boundary. |
| `arch.x86.v86` | V86 replaces the general protection fault IDT gate with its own assembly handler. Include that entry path in fault context tracking and retain the existing V86 emulation behaviour. |
| `arch.x86.isr.types` | Saved interrupt registers currently use global pointers. Capture the interrupted execution context and fault metadata before another nested entry can overwrite the diagnostic information. |
| `arch.x86.fault.*` and `arch.x86.panic` | Initially report origin context and process identity. Fault recovery and termination become enabled after safe return and scheduling paths are established. |
| `proc.mgr` and `proc.types` | Keep scheduling policy, process state, resource cleanup and deferred exit ownership portable. Reuse `psError` where safe for faulted processes. |

### Proposed files for execution mode tracking

| Action | File | Scope |
| --- | --- | --- |
| Add | `src/proc/proc.execution.pas` | Define `TExecutionMode`, the current CPU execution state, previous-state capture and restoration, fault origin attribution and mode names. Use allocation-free state, initialized to System before boot work, with an interface suitable for future CPU-local storage. |
| Modify | `src/proc/proc.types.pas` | Store the saved execution state alongside each process's saved CPU context so resumed continuations retain the correct mode. |
| Modify | `src/proc/proc.mgr.pas` | Initialize newly created processes as Scheduled Process and the idle process as System. Preserve the existing scheduler and lifecycle policy during the tracking milestone. |
| Modify | `src/arch/x86/isr/arch.x86.isr.mgr.pas` | Track interrupt and exception entry in the common `ISR_N` dispatch path, and restore the interrupted state on return. Distinguish CPU exceptions from hardware IRQs, including NMI handling. Preserve existing interrupt acknowledgement behaviour. |
| Modify | `src/arch/x86/proc/arch.x86.proc.sched.pas` | Track the separate IRQ0 entry path, run hooks in Interrupt mode, run scheduler and reaper work in System mode, and save and restore the execution state of the selected continuation. |
| Modify | `src/arch/x86/arch.x86.v86.pas` | Track the overridden GPF entry path, including successful V86 emulation and the special return to the caller, as well as the fatal non-V86 GPF path. |
| Modify | `src/core/core.panic.pas` | Include current execution mode and captured fault origin in panic reports, alongside the scheduled process identity. Direct kernel panic calls must obtain their attribution from the same shared state. |
| Add | `src/proc/proc.execution.tests.pas` | Test nested mode transitions, original fault attribution, and restoration of the interrupted state through the existing `test.harness`. |
| Modify | `src/test/test.pas` | Register the adjacent execution mode test suite with the existing test orchestrator. |
| Add | `doc/src/proc/proc.execution.md` and `doc/src/proc/proc.execution.tests.md` | Document the new unit and its test suite. |
| Modify | Mirroring Markdown pages for the changed Pascal units and `mkdocs.yml` | Document the entry paths and expose the new unit pages in the documentation navigation. |

This first change does not require rewriting every individual CPU fault handler. The common dispatch path and the two custom IDT overrides cover the active entry points. The existing x86 panic bridge and interrupt-register record layout can be retained as long as the shared mode state supplies the origin. Changes to `arch.x86.isr.types`, individual fault handlers, physical and virtual memory managers, heap allocation, and emergency stack/TSS infrastructure belong to subsequent recovery and stack-growth milestones. The unfinished legacy IDE unit contains old IRQ registration calls for vectors 14 and 15, but is excluded from the active boot-unit graph. Its legacy migration is outside the execution mode work.

### Fault taxonomy and process diagnostics (proposed)

Use a common Asuro `TFaultKind` enumeration with descriptive, stable names. CPU exception numbers and architecture-specific error details are retained separately in the fault record for diagnostics and recovery. The common kind describes the condition that the kernel understands, so a recoverable missing stack page can be classified differently from an exhausted stack after the growth decision. Reserve exit codes `$1000`–`$10FF` (4096–4351) for operating-system fault termination. Assign the enum members their exit-code values explicitly and store `uint32(Ord(kind))` as the process exit code when a fault terminates the process. These assignments remain stable across architectures. The existing success code `0`, ordinary application exit codes, and forced-kill status `$FFFFFFFF` retain their existing semantics. `fkNone` denotes the absence of a fault.

| Fault kind | Exit code (hex) | Exit code (decimal) | Meaning |
| --- | ---: | ---: | --- |
| `fkNone` | `$0000` | 0 | No fault recorded. |
| `fkUnknown` | `$1000` | 4096 | Unrecognized or unclassified processor exception. |
| `fkDivisionError` | `$1001` | 4097 | Integer division could not complete, including division by zero. |
| `fkInvalidInstruction` | `$1002` | 4098 | The processor rejected an instruction. |
| `fkUnmappedAddress` | `$1003` | 4099 | Access to an address that has no valid mapping. |
| `fkMemoryPermission` | `$1004` | 4100 | A mapped address was accessed in a way prohibited by its protection. |
| `fkStackExhausted` | `$1005` | 4101 | The process stack has reached its growth limit or cannot be backed with more memory. |
| `fkMisalignedAccess` | `$1006` | 4102 | A memory access violates alignment requirements. |
| `fkBoundsViolation` | `$1007` | 4103 | A processor bounds check failed. |
| `fkProtectionViolation` | `$1008` | 4104 | Another processor privilege or protection rule was violated. |
| `fkSegmentAccess` | `$1009` | 4105 | A segment, stack segment or descriptor could not be accessed. |
| `fkNumericError` | `$100A` | 4106 | A numeric processor exception, such as a floating-point error or arithmetic overflow. |
| `fkProcessorState` | `$100B` | 4107 | Required processor state or facility is unavailable or invalid. |
| `fkBreakpoint` | `$100C` | 4108 | An explicit breakpoint instruction was executed. |
| `fkDebugTrap` | `$100D` | 4109 | A processor debugging condition was raised. |
| `fkControlFlowViolation` | `$100E` | 4110 | A processor control-flow protection rule was violated. |
| `fkHardwareFailure` | `$100F` | 4111 | A processor or platform hardware error was reported. |
| `fkNestedFault` | `$1010` | 4112 | A new fault occurred during fault handling. |

For an unrecoverable Scheduled Process fault, the eventual recovery dispatcher should emit a concise diagnostic to that process's existing stderr before changing its state to `psError` and transferring execution to a safe scheduler context. For example, `Asuro: DivisionError (integer division failed).` The message uses the common fault name, with additional details such as an address where available. Recovered faults produce no process error output. Fault handling must use a bounded, allocation-free, nonblocking stderr append and also retain a system log record. If stderr is absent, full or unsafe to access, the system log remains the fallback. The base branch's growable `io.stdio` buffer helpers require a safe append operation during the termination milestone. The later bounded process stream implementation can supply its equivalent when integrated.

### Fault generation executable

Add `/bin/cmd/fault` using the existing diagnostic command registration in `src/app/app.divzero.pas`, retaining `div0`, `pf` and `crashgfxd` for compatibility. The executable accepts one named fault operation and executes it in its own scheduled process. An empty invocation or `--help` lists the available operations.

| Command | Expected fault kind |
| --- | --- |
| `fault divide-by-zero` | `fkDivisionError` |
| `fault invalid-instruction` | `fkInvalidInstruction` |
| `fault unmapped-read` | `fkUnmappedAddress` |
| `fault protection` | `fkProtectionViolation` |
| `fault stack-overflow` | `fkStackExhausted`, after guarded stacks are implemented. |

Generate actual processor exceptions, using an address verified to be unmapped for the memory-access test and avoiding a write to an arbitrary address. The stack exhaustion case is enabled only when protected stack mappings and recovery are available. Before recovery is implemented, deliberate faults will exercise the panic attribution output. After recovery is implemented, the same commands should print the expected fault on stderr, terminate only the test process with its defined exit code and return the parent shell to its prompt. For example, `fault divide-by-zero` must return 4097, which Ash can expose through `$LASTEXITCODE` when the branches are integrated. The user will perform the fault reproduction and reboot testing.

| Action | Additional file | Scope |
| --- | --- | --- |
| Add | `src/core/core.fault.pas` | Own the common fault enumeration, stable names and fault descriptor used by all execution modes. |
| Modify | `src/arch/x86/fault/arch.x86.fault.pas` | Translate x86 exception vectors and error data into the common fault kinds through the shared exception path, including the custom GPF entry. |
| Modify | `src/app/app.divzero.pas` | Register the new `fault` command, reuse existing fault generators and add controlled exception cases. |
| Modify later | `src/io/io.stdio.pas` | Provide the safe diagnostic append used before terminating a process. |
| Add | `doc/src/core/core.fault.md`, `doc/src/app/app.divzero.md` | Describe the fault model, executable arguments and user-run verification. Add both pages to the documentation navigation. |

The first implementation milestone should be execution context tracking and diagnostic attribution while retaining current panic behaviour. The next milestones are safe fault disposition, 4 KiB physical and virtual page support alongside existing large pages, virtual stack reservation and automatic growth through validated page faults. An independent exception stack is required for reliable recovery when the interrupted ring 0 stack is exhausted. The [multi-architecture proposal](architecture-portability.md) provides context for future portability work and informs the boundaries of newly implemented code.

### Implementation status

The initial tracking implementation introduces `proc.execution` and `core.fault`, saves execution state alongside each scheduled continuation, and tracks the common ISR path, IRQ0 scheduler and V86 GPF override. Panic output reports execution mode, fault origin, common kind and code, and available raw exception data. The `fault` executable and adjacent execution-state unit test suite are registered. The user built and booted the kernel on 22 December 2026, and `fault divide-by-zero` correctly reported Fault mode, Scheduled Process origin, DivisionError and `$1001`. The serial log records 19 execution-state assertions passing and all 2,735 assertions across 43 units passing. The existing fault handlers retain their panic behaviour while process termination and guarded stack recovery are developed.

### Process fault termination

Eligible synchronous faults with Scheduled Process origin are now offered to `proc.mgr.markCurrentFault` before the legacy panic handler runs. The process must be running, have no pending storage transfers, own the current stack with at least 1 KiB of remaining stack space, and have a valid idle scheduler continuation available. Division, invalid instruction, unmapped address, memory protection, alignment, bounds, genuine general protection, numeric and control-flow faults are eligible. Hardware failures, nested faults, processor-state/segment failures, debugging traps, stack exhaustion and unknown faults retain the panic path initially.

The process diagnostic is appended to the existing stderr buffer using the allocation-free `bufTryWriteStrLn` helper when capacity permits. A `PROCFAULT` serial record includes the process identity and defined exit code. The process is marked `psError` and its exit code cannot be overwritten by a subsequent kill request. The immediate scheduler handoff selects another saved continuation and restores it with the same IRET path used for IRQ0, without dispatching timer hooks or reaping the old stack. The next regular scheduling pass reaps the faulted process through existing resource cleanup and parent notification.

The V86 GPF override distinguishes the hardware exception frame from the legacy higher-half software `INT 13` panic request before examining the V86 flag. Genuine scheduled-process protection faults can use the same termination path. Deliberate memory-manager GPF calls retain their kernel panic behaviour so that existing allocator invariant checks cannot be reinterpreted as ordinary application faults. No change to `arch.x86.util` or the underlying memory managers is required for this distinction. An explicit invariant-failure API and finer-grained recovery remain subject to separate review.

The user built and booted the second milestone on 22 December 2026 and successfully exercised `fault divide-by-zero`, `fault invalid-instruction`, `fault unmapped-read` and `fault protection`, followed by `echo alive`. The serial log confirms the corresponding `PROCFAULT` exit codes `$1001`, `$1002`, `$1003` and `$1008`. All 24 execution-state assertions and all 2,740 assertions across 43 units passed. The second milestone is verified for these scheduled-process faults. Guarded-stack recovery remains outstanding.


### Mixed 4 KiB and 4 MiB memory management

The approved third milestone introduces a physical frame allocator and 4 KiB virtual mappings within the existing shared x86 address space. The physical manager exclusively acquires existing 4 MiB blocks as frame pools. Its fixed 128 KiB frame bitmap and 2 KiB allocation-count table remove the need for heap-backed metadata during future stack growth. An empty pool returns to the existing whole-block allocator. Physical allocation operations preserve interrupt state and serialize access on the current single CPU. The Multiboot range calculation admits only complete available blocks and treats their end addresses as exclusive.

The x86 VMM reserves directory entry 1023 for recursive page-table access, reducing the ordinary higher-half kernel mapping range to `$C0000000-$FFBFFFFF`. The uppermost 4 MiB are for paging structures. Page tables are accessible through the recursive window only when their directory entry is present and uses 4 KiB pages. Existing 4 MiB mappings remain supported, with allocation and mapping operations rejecting collisions with owned page tables and the recursive entry. New small data pages and page tables are zeroed, and empty owned tables return their frames to the physical allocator. Recursive mapping remains internal to the x86 VMM implementation.

The user approved the following file scope.

| Action | File | Scope |
| --- | --- | --- |
| Modify | `src/arch/x86/memory/arch.x86.memory.physical.pas` | Physical frame pools and serialized allocation operations. |
| Modify | `src/arch/x86/memory/arch.x86.memory.virtual.pas` | Recursive window, small-page lifecycle, mixed-size translation and collision checks. |
| Add | `src/arch/x86/memory/arch.x86.memory.tests.pas` | Adjacent frame and virtual mapping tests. |
| Modify | `src/test/test.pas` | Register the test suite. |
| Add or modify | Mirrored unit documentation, `mkdocs.yml`, this planning document | Public contracts, implementation notes and test registration. |

The heap and scheduler continue using their existing interfaces. The 4 KiB APIs are implemented. The user reported successful boot and verification of the memory and process recovery milestone. Future milestones will reserve stack address ranges, commit initial stack backing, introduce a reliable exception stack and implement validated stack-growth faults. PCI/MMIO mappings must avoid the paging window, and future independent address spaces must provide their own recursive entry and account for page-table ownership.

### Virtual stack reservation and initial backing (implemented)

The approved fourth milestone reserves an 8 MiB virtual range for each non-idle process, comprising two adjacent 4 MiB directory regions wholly within free higher-half address space. The lowest 4 KiB remains permanently unmapped as a guard, and the highest 16 KiB is initially backed by zeroed physical frames. The intervening address space is reserved for later growth. Allocation scans downward from the approved stack ceiling at `$E0000000`, avoiding existing mappings and reservations. This leaves a theoretical maximum of 64 simultaneous 8 MiB reservations within the lower 512 MiB of the higher half, reduced further by kernel, heap and device mappings.

The VMM owns reservation metadata through software-available directory bits. Both legacy large-page mapping and ordinary small-page allocation must exclude reserved stack ranges. Stack-specific allocation and release retain the reservation marker as page tables are created and reclaimed. A failed allocation rolls back every committed frame and releases its virtual range. Release occurs only when the process is unpublished or eligible for reaping, after its resource cleanup and after another stack is active.

`StackLimit` records the lowest address of the reservation and identifies the permanent guard. `StackBase` remains the lowest committed address and `StackTop` remains the exclusive upper boundary. Existing task display and fault headroom checks therefore continue using the committed stack size. The idle process retains its boot stack. Automatic growth, exhausted-stack fault disposition and the independent exception stack remain the following milestone.

| Action | File | Scope |
| --- | --- | --- |
| Modify | `src/arch/x86/memory/arch.x86.memory.virtual.pas` | Reserve, back and release stack ranges, protecting reservations from other mapping operations. |
| Modify | `src/arch/x86/memory/arch.x86.memory.tests.pas` | Verify reservation isolation, initial physical backing, unmapped guard, release and reuse. |
| Modify | `src/proc/proc.types.pas` | Define initial and reserved stack sizes and store the reservation boundary. |
| Modify | `src/proc/proc.mgr.pas` | Integrate the stack lifecycle into creation, failure cleanup and reaping. |
| Modify | Mirrored documentation and this planning document | Document the new APIs, process lifecycle and milestone status. |

The reservation and initial backing implementation is integrated with process creation, failure cleanup and reaping. Adjacent memory tests exercise the reservation lifecycle, including collision and partial-release rejection. The user confirmed successful verification after the stack-ceiling correction described below.

The first boot with stack reservations failed during AHCI initialization when the IOAPIC driver attempted to identity-map physical address `$FEC00000` (directory entry 1019, also covering the LAPIC at `$FEE00000`). The serial log shows that `ext2.io`, `usb.storage` and `usb.attach` were created before this mapping. Their top-down stack reservations occupied the entry, so the VMM correctly rejected the device mapping, and the IOAPIC's first register write produced an UnmappedAddress fault in System mode. The approved correction constrains the stack search to addresses below `$E0000000`, leaving the observed high PCI and APIC mappings available. The user confirmed successful boot and verification after this correction. This is a temporary layout policy for the current architecture pending a general device-address reservation mechanism.

### Independent exception stacks (implemented, verification pending)

The user verified successful boot after the stack-ceiling correction. The next milestone addresses exception delivery when the interrupted ring-0 stack cannot accept an interrupt frame. A conventional interrupt gate pushes the exception frame onto the current stack before executing software, even if the handler subsequently switches ESP. On 32-bit x86, a task gate can instead load a separate Task State Segment (TSS) and stack before pushing the exception's error code. The task-gate implementation is specific to IA-32, with the scheduling and stack-growth policy remaining independent of its register layout. See the [Intel System Programming Guide, task management chapter](https://cdrdv2-public.intel.com/835754/253668-sdm-vol-3a.pdf#page=279).

The existing primary TSS at GDT entry 5, currently owned by the V86 monitor, becomes a shared architecture-owned TSS. V86 continues to temporarily set its ESP0 and restore it on return. GDT entries 6 and 7 host independent page fault and double fault tasks. Each uses a permanently allocated 64 KiB exception stack, acquired during normal boot after heap initialization. IDT vectors 14 and 8 switch to their respective tasks, while other exception and interrupt gates retain their current handling. Existing early-boot fault handling remains until these stacks and descriptors are ready.

The page fault task captures CR2, the hardware error code and the register state hardware saved into the interrupted TSS. This supplies the existing fault taxonomy, execution-origin attribution and panic diagnostics. For the initial verification milestone, ordinary eligible page faults retain the existing process termination policy, using the interrupted ESP for headroom validation. The handler exits through a nested-task IRET to the primary TSS with a safe continuation and interrupt delivery disabled. The primary continuation invokes the existing scheduler handoff, ensuring the exception task is no longer busy before another process resumes. The task entry is rearmed for repeated faults. Faults that are ineligible for process termination retain the fatal path. The independent double fault task always panics and is never resumed.

Hardware task switching sets CR0.TS and EFLAGS.NT. The exception entry and primary return continuation must explicitly handle TS so that the current non-lazy FPU behaviour remains usable, and nested-task return must keep NT intact until the hardware task return. The return continuation runs with interrupts disabled until the existing software context restore executes IRET. This does not introduce hardware scheduling of normal processes. A later milestone will validate stack growth against the interrupted process reservation, commit the necessary pages, restore the original CPU state and retry the faulting instruction. Exhaustion and allocation failure will be handled from the independent exception stack under the agreed recovery policy.

| Action | File | Scope |
| --- | --- | --- |
| Add | `src/arch/x86/arch.x86.tss.pas` | Own the packed 32-bit TSS layout, primary TSS and task descriptors. |
| Modify | `src/arch/x86/arch.x86.v86.pas` | Use the shared primary TSS while preserving V86 ESP0 behaviour and GPF emulation. |
| Add | `src/arch/x86/fault/arch.x86.fault.stack.pas` | Allocate independent exception stacks, install task gates, capture saved state and return through the primary task. |
| Modify | `src/arch/x86/fault/arch.x86.fault.pas` | Link and initialize the new fault-stack mechanism at the appropriate boot phase. |
| Add or modify | Mirrored unit documentation, `mkdocs.yml`, this planning document | Document the x86-specific mechanism and verification. |

Verification starts with successful boot and repeated `fault unmapped-read` executions, confirming that page fault task return rearms the task gate and the software scheduler resumes normally. The other existing fault commands and V86-dependent graphics path are regression checks. Deliberate stack exhaustion and growth tests follow once the growth policy is implemented.

The approved first stage installs the two task-gate handlers during the middle boot phase. The V86 monitor initializes the shared primary TSS and continues to redirect ESP0 for BIOS calls. The primary TSS and both exception TSSs use an I/O bitmap offset beyond the segment limit. The page fault task records the interrupted hardware state, then returns to an interrupt-disabled primary-task continuation on its permanently backed exception stack before the software scheduler handoff. Build and runtime verification remain pending the user's test run.

The first page fault task test reached the independent stack, captured the fault address `$00400000` and marked the process for termination with exit code `$1003`. VirtualBox then reported a triple fault on task return, with TR restored to `$28` but CR3 equal to zero. CR3 is loaded from the task's static TSS field and is not saved there automatically when switching away from it. The primary TSS now initializes CR3 explicitly from the current page directory, as the exception TSSs already do. The user confirmed successful verification after this correction.

### Automatic stack growth and exhaustion (verified)

The user confirmed successful boot and repeated page fault recovery after the primary CR3 correction. The next milestone handles legitimate stack-growth faults from the independent page fault stack. A recoverable request must originate from a running scheduled process with an owned stack reservation, be a supervisor non-present data access, and have an interrupted stack pointer and fault address consistent with downward stack growth. An access below the committed base must be within the reservation and close to the interrupted ESP; a large local allocation can also place ESP farther below the faulting access. The lowest reserved 4 KiB remain a permanent guard.

The process manager validates the fault and requests contiguous commitment downwards through the VMM. The approved increment is 64 KiB, increased as necessary to cover the faulting address, interrupted ESP and space for a saved interrupt frame and initial interrupt headroom. Growth is capped at the first usable page above the permanent guard. Each page is zeroed on commitment. If allocation fails, any newly committed pages from the attempt are rolled back and the old committed boundary is preserved. The process manager updates StackBase only after successful commitment. Ordinary mappings remain excluded from the reserved range.

After commitment, the page fault handler reconstructs the interrupted register and IRET frame below the original ESP in the newly backed stack. Hardware task return runs an interrupt-disabled primary-task continuation, clears CR0.TS, restores the interrupted execution mode, then restores the saved registers and EFLAGS through a normal IRET. Execution retries the original instruction with its original ESP. A genuine guard or commitment failure is classified as StackExhausted (`$1005`). The independent-stack termination path may terminate an otherwise eligible process even when its interrupted ESP lacks committed stack headroom; previous fatal conditions and pending-storage-transfer protections remain applicable.

The physical and virtual memory allocators maintain allocation-free modification-depth counters. The independent fault path checks those counters before attempting growth or termination; a fault during modification of allocator metadata remains fatal, avoiding allocation re-entry or abandonment of an inconsistent operation. This focuses on the two memory managers used by the growth path. Comprehensive critical-region tracking remains future work.

| Action | File | Scope |
| --- | --- | --- |
| Modify | `src/arch/x86/memory/arch.x86.memory.physical.pas` | Track active physical-memory operations to guard against fault-time allocator re-entry. |
| Modify | `src/arch/x86/memory/arch.x86.memory.virtual.pas` | Commit contiguous pages within an existing stack reservation, roll back failures and track active VMM operations. |
| Modify | `src/arch/x86/memory/arch.x86.memory.tests.pas` | Verify commitment, guard protection, preservation of existing backing and reclamation. |
| Modify | `src/proc/proc.mgr.pas` | Attribute stack faults, update committed bounds and support independent-stack termination with the existing fault code. |
| Modify | `src/arch/x86/fault/arch.x86.fault.stack.pas` | Retry a grown stack fault or terminate the exhausted process through the verified task return. |
| Modify | `src/app/app.divzero.pas` | Add `fault stack-grow` and enable guarded `fault stack-overflow` using bounded page-by-page stack probes. |
| Modify | Mirrored unit documentation and this planning document | Document the policies and verification. |

The user-run verification will check successful growth, preservation of the original registers and stack after retry, the reported committed size, StackExhausted termination at the permanent guard and continued shell operation after repeated growth and exhaustion tests.

The approved growth path now commits pages transactionally and preserves the original hardware-saved EIP, EFLAGS, ESP and general-purpose registers through the reconstructed IRET frame. A faulting data store retries as a CPU instruction after the destination is backed. The new stack probe checks this explicitly by storing a nonzero register value and verifying both its contents and the condition flags after each retry. The adjacent memory suite exercises growth across two directory entries, and the fault executable supports bounded growth and exhaustion probes. The user reported successful growth, exhaustion and ordinary fault recovery. The serial log confirms all 2,825 assertions across 44 units passed, along with process termination codes `$1005` for stack exhaustion and `$1003` for an unrelated unmapped-address fault.

### Ash integration

The process-recovery branch was merged into feature/ash with its existing bounded FIFO stdin/stdout/stderr implementation and per-process environments retained. Fault diagnostics now append atomically to either existing FIFO capacity or preallocated linear buffer storage, without allocation or waiting, and notify the existing stream readers. The existing DeferKill flag excludes protected operations from fault termination alongside pending storage transfers. The merged execution test suite covers bounded diagnostic writes and closed/full stream rejection. Verification of the merged build is pending.
