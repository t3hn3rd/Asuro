# proc.execution

The unit maintains the execution state of the current CPU independently of process lifecycle state and the scheduled process pointer. The initial single-CPU implementation uses one allocation-free state record. Zero-initialized storage represents System mode with no active fault.

| Mode | Meaning |
| --- | --- |
| `emSystem` | Boot, idle and scheduler work. |
| `emScheduledProcess` | Scheduled application or service execution. |
| `emInterrupt` | Interrupt handler execution. |
| `emFault` | CPU fault or explicit panic handling. |

`InitExecutionState` prepares a saved continuation state. `EnterExecutionMode` saves the current state into a caller-provided record and sets the new mode. `EnterFault` captures the previous mode as the fault origin and marks an existing active fault as nested. `RecordFault` adds the decoded exception details and preserves the nested classification. `RestoreExecutionState` restores the complete interrupted state. `GetExecutionMode` and `GetExecutionState` expose the current mode and diagnostic snapshot. `ExecutionModeName` returns a static display name.

Architecture entry paths perform transitions with hardware interrupts masked; their saved states remain on the active continuation or in its process context. The scheduler saves the interrupted state on IRQ0 entry, switches to System for scheduler work, and restores the selected continuation after switching stacks. The V86 handler preserves and restores the state around exception emulation. The process identity remains independently available from `proc.mgr.CurrentProcess`.

Scheduled process faults can terminate the offending process through the fault-to-scheduler handoff. System, Interrupt and nested Fault origins continue through the existing panic mechanisms. The selected replacement continuation restores its saved execution state without resuming the faulted stack.
