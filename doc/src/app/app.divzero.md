# app.divzero

This unit registers the diagnostic `/bin/cmd/fault` executable and retains the existing `div0`, `pf` and `crashgfxd` commands. These commands are intended for user-run process fault attribution and recovery verification. Eligible faults from scheduled processes now terminate the faulting process, and other origins retain the existing panic path.

| Command | Expected fault kind | Defined fault code |
| --- | --- | ---: |
| `fault divide-by-zero` | DivisionError | 4097 |
| `fault invalid-instruction` | InvalidInstruction | 4098 |
| `fault unmapped-read` | UnmappedAddress | 4099 |
| `fault protection` | ProtectionViolation | 4104 |
| `fault stack-grow` | Successful growth and retry | 0 |
| `fault stack-overflow` | StackExhausted | 4101 |

`fault` and `fault --help` display the command options. The memory-access test checks for an unmapped virtual page while interrupts are masked, then performs a read at that address. The protection test attempts to load an invalid segment selector. Stack-growth testing walks approximately 256 KiB down the stack with bounded page-size probes and restores the original ESP. Each probe attempts a nonzero register-backed store and checks the stored value, preserved registers and condition flags. The overflow command repeats the probe down to the permanent guard without deliberately accessing an address below the reservation.

For user-run verification, execute the existing fault commands, `fault stack-grow`, `fault stack-overflow` and then a normal command such as `echo alive`. The shell should display the fault diagnostic, return to its prompt and continue running. The serial log should include a `PROCFAULT` record with the process name, PID and defined exit code. The stack-grow command reports successful retry and committed stack size, and stack-overflow terminates with StackExhausted. Do not invoke `crashgfxd` as an ordinary application recovery check because the graphics service is a system dependency.
