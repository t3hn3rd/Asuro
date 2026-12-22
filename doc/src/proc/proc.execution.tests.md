# proc.execution.tests

The suite exercises execution state transitions without generating real CPU exceptions. It uses `test.harness` and lives alongside `proc.execution`. The test runner invokes `UnitTest` during the standard test profile.

- Verify System initialization and Scheduled Process to Interrupt transitions.
- Verify direct interrupt fault attribution and System scheduler transitions.
- Verify fault metadata and nested fault detection, including an interrupt inside a fault.
- Restore interrupted states in reverse order and verify the original context.
- Check selected stable fault identifiers, exit codes and names.

The separate [fault executable](../app/app.divzero.md) is used for user-run hardware exception verification. No hardware faults are intentionally triggered by this automated suite.

The suite also checks the stable DivisionError diagnostic and bounded stderr append, including exact-fit capacity, full-buffer rejection and a missing buffer.

The merged Ash branch also verifies complete, nonblocking diagnostic appends to bounded circular streams, exact-capacity writes, rejection of full or closed streams and preserved output bytes.
