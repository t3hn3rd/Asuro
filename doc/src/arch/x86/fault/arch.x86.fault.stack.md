# arch.x86.fault.stack

Independent x86 page fault and double fault handling stacks.

## Initialization

The generated dangling-unit include links this independently registered boot unit. The boot manager invokes `init` in the middle phase, after the primary TSS and heap are initialized. It permanently allocates two 64 KiB stacks and installs available TSS descriptors in GDT entries 6 and 7. IDT vectors 14 and 8 become ring-0 task gates. Initialization fails explicitly if the primary task register or stack allocation is invalid.

## Page fault delivery

The CPU saves the interrupted task state, switches to the page fault TSS and pushes the error code on its independent stack. The assembly trampoline captures the error code and CR2, and invokes the existing fault classification and execution-mode policy with the register state saved in the previous task.

Eligible scheduled-process faults continue to use `markCurrentFault`, with the interrupted ESP supplied for the existing stack-headroom check. Before leaving the fault task, the primary TSS receives an interrupt-disabled continuation with a valid stack. The nested-task IRET returns to the primary task and releases the page fault TSS busy state. Its continuation clears CR0.TS and enters the existing software scheduler handoff. The saved page fault task EIP points to a jump back to its entry code, ensuring that subsequent hardware task switches handle a new error code.

The assembly entry and return continuation clear the task-switched flag because normal Asuro scheduling does not use lazy FPU switching. NT is retained through nested-task IRET. Fatal faults use the existing x86 panic bridge with register snapshots from the interrupted TSS. The independent fault path supports both transparent stack growth and termination with the StackExhausted exit code.

## Stack growth and instruction retry

The page fault handler asks the process manager whether the fault represents legitimate downward stack growth. A successful commitment includes space for a complete 60-byte software interrupt frame and interrupt headroom below the original ESP. The saved TSS registers, segment selectors, EIP and EFLAGS are copied into that frame in the same order used by the software scheduler. The primary TSS returns to a continuation on the exception stack with interrupts disabled. It clears CR0.TS, restores the interrupted execution mode, switches ESP to the frame, restores registers with POPAD and executes IRET.

The restored EIP identifies the original faulting instruction and the restored ESP and general-purpose registers retain its original operands. A successful memory store is therefore performed by the restarted CPU instruction after its destination page has become present. If commitment fails or the stack reaches its guard, the fault is recorded as StackExhausted and follows the existing independent-stack termination handoff. Faults in protected memory-manager operations retain the fatal path.

## Double fault delivery

The separate double fault TSS and stack allow fatal diagnostics even when another stack cannot accept an exception frame. Double faults are always fatal, and the double fault task never returns.

## Verification

The user verifies boot, the installation log, repeated `fault unmapped-read` calls (including continued shell operation), other existing fault commands and V86-dependent graphics operation. The additional user-run commands `fault stack-grow` and `fault stack-overflow` verify transparent retry and guarded exhaustion respectively.
