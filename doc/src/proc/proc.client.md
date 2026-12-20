# proc.client

VFS client helpers for launching and managing child processes. Terminal and the legacy shell use this unit to share the launch sequence without accessing the process table or child buffers directly.

`PrepareChild` opens `/dev/process/launch`, submits an executable path, reads its PID, opens the child's control, input, output, error and exit-code handles, and writes any additional NUL-separated arguments. The caller owns the resulting `TChildProcess` and can use `SendControl(child, 'resume')` once the child is configured.

`ChildExited` reads the retained exit result. `ReleaseChild` releases a completed session and closes its handles. `CancelChild` requests cancellation, waits briefly for the exit result, and closes the session. `CloseChild` closes the handles independently of process control. All handles are owned by the calling process and must be used from that process.
