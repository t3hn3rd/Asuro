# core.fault

`core.fault` defines the common Asuro fault taxonomy and diagnostic record. It has no architecture-specific dependencies. The architecture translates CPU exceptions into `TFaultKind` values and supplies available raw details separately.

## Fault codes

`TFaultKind` has explicit values that also serve as the process exit codes for the future process termination handler. `fkNone` has value zero, and the range `$1000`–`$10FF` is reserved for Asuro fault termination. `FaultName` returns a static diagnostic string and `FaultExitCode` returns the corresponding unsigned 32-bit value without allocating. See the [fault taxonomy and exit code table](../../planning/processmanagement.md#fault-taxonomy-and-process-diagnostics-proposed).

`TFaultDescriptor` carries the common kind, raw exception vector, optional architecture error code, optional faulting address and optional instruction address. Addresses use `PtrUInt`. `FAULT_VECTOR_UNKNOWN` represents a direct panic without a CPU exception vector. `InitFault` clears optional fields and sets the kind and vector.

`FaultMessage` supplies static diagnostic lines for process stderr. Eligible process faults store their defined exit code before handing execution to the scheduler. Faults that require a kernel panic continue to report the common fault kind and code in the panic diagnostics.
