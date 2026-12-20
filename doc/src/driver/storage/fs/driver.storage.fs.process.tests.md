# driver.storage.fs.process.tests

Post-boot integration tests for the bounded process streams provided by the process filesystem. The standard test profile schedules a worker through the test orchestrator after its boot-time tests have completed. The worker uses the real process filesystem and scheduler, reporting its assertions through `test.harness` and printing updated aggregate totals.

The native producer test launches the built-in echo executable with an argument larger than twice the stream capacity. It checks that the child parks when its output buffer fills, that consuming output resumes it, and that every byte arrives in FIFO order before the child exits.

The WASM tests register a test-only read-only executable device containing a small WASI binary. The binary reads one byte from stdin, writes it to stdout and reads again. The tests verify that a real WASM process waits for input, wakes and echoes the byte, waits for EOF, and exits after input closes. A separate launch verifies cancellation of a blocked WASM reader. The fixture is available only when the test worker runs.

The legacy shell test launches `/bin/app/lesh` through VFS, sends terminal keyboard bytes and verifies prompt generation, command execution, history, working directory changes, ANSI clear, background jobs, foreground input forwarding, Ctrl+C cancellation and independent shell exit.

The Ash integration test launches `/bin/app/ash` through VFS with merged console output, verifies the prompt, Up and Down command history navigation, restoration of unfinished input and the `Get-History` alias and result capture, diagnostic ordering, `Get-ChildItem` alias, captured file metadata and hidden `FullName` member access, native executable argument forwarding and standalone exit status, then runs the WASM fixture through Ash to verify stdin, stdout, EOF, Ctrl+C cancellation and the returning prompt.

Test-only profiles that power off before starting the scheduler finish the boot-time suites without running this worker. Use the normal standard test profile to exercise runtime blocking and wakeups.

Interactive integration cases cover PATH assignment, executable and parameter completion, and environment inheritance across Ash process launches.

The Ash console assertions include the ANSI bracketed-paste enable sequence preceding the interactive prompt. This checks the raw stream protocol used by Terminal alongside command results and prompt ordering.

Additional Ash integration cases send cmdlet output into a WASM reader, chain a native echo process and WASM reader into a cmdlet, cancel a two-stage blocking pipeline, launch a background statement, receive its output and remove its completed job. A separate job runs a script until stopped and verifies that the job can be removed.
