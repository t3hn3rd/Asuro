# driver.storage.fs.process

Exposes process information through a device-less filesystem mounted at `/dev/process` after VFS initialisation. The provider uses the kernel process table internally and exposes process information through existing VFS operations.

## Namespace

| Path | Contents |
| --- | --- |
| `/dev/process/` | Directories named after the decimal IDs of currently registered processes. |
| `/dev/process/launch` | Open read/write, write an absolute executable path at offset zero, then read a four-byte little-endian PID at offset zero. |
| `/dev/process/<pid>/name` | Process name as text. |
| `/dev/process/<pid>/status` | Process state as text (`created`, `running`, `ready`, `suspended`, `awaiting`, `finished`, or `error`). |
| `/dev/process/<pid>/control` | Write `resume`, `merge-stderr`, `close-stdin`, `terminate`, `kill` or `release` at offset zero. PID zero has no control file. |
| `/dev/process/<pid>/args` | NUL-separated argument strings. The launching process may replace arguments before resuming the child. |
| `/dev/process/<pid>/stdin` | Raw bytes appended by the launcher and consumed by the child. |
| `/dev/process/<pid>/stdout` | Child standard output, consumed by the launcher in FIFO order. |
| `/dev/process/<pid>/stderr` | Child standard error, consumed by the launcher in FIFO order. |
| `/dev/process/<pid>/exitcode` | Four-byte little-endian exit code, available after reaping. |

The metadata files are read-only. Opening a file captures a snapshot while the process table is protected from scheduler changes. Subsequent reads use the snapshot, including offset-based reads, and closing the handle releases it. An open metadata file remains readable after the process exits. Reopening the file obtains a fresh snapshot if the process still exists.

Control handles are write-only and bind to the process present when opened. Existing processes support `terminate` and `kill`. Processes created through `launch` additionally support the configuration, stream and exit-code files and the `resume`, `close-stdin` and `release` controls. The launching process owns the managed session. The child may read its own arguments and stdin and write its own stdout and stderr through VFS.

For console output, the owner may write `merge-stderr` before resuming the suspended child. The provider joins stderr and stdout into a single bounded FIFO, preserving their write order after configuration. The owner should consume stdout only and close its redundant stderr read handle. The command is rejected if the child has already started or its separate stderr FIFO contains data. Ordinary launches retain independent output streams.

## Launch sequence

1. Open `/dev/process/launch` with `omReadWrite`. Write the executable's absolute path as raw text, without a terminating NUL, at offset zero.
2. Read exactly four bytes at offset zero into a `uint32`. A PID of zero means executable dispatch failed. Each handle accepts one launch request and stores its own result.
3. Open `/dev/process/<pid>/args` and write a complete sequence of NUL-terminated argument strings at offset zero, excluding the executable path. The provider automatically supplies the executable path as argument zero. Consecutive NUL bytes preserve empty arguments. A replacement write replaces the complete argument list. Reading `args` returns the complete list including argument zero.
4. Open `stdin`, `stdout`, `stderr` and `exitcode` as needed. Feed any initial input by writing raw bytes to `stdin`. Write `resume` to `control` when configuration is complete. The child becomes runnable and argument replacement is disabled.
5. Continue feeding stdin as required. Stream operations consume or append raw bytes in FIFO order and use offset zero. Write `close-stdin` to signal the end of input. Use `AwaitChange` or `AwaitChanges` with `csObject` to wait for readable output, writable input or child completion. The exit-code file becomes readable on child completion.
6. After consuming the output and exit status, write `release` to `control` to remove the retained session, then close remaining handles. The owner may close its launch handle immediately after reading the PID. If the owner exits without releasing its sessions, the provider releases them and cancels unfinished children.

The provider dispatches executable formats through `dispatchDeferred`, leaving the child suspended until the caller explicitly resumes it. Children inherit the launching process's working directory. Completed managed processes retain their metadata, unread standard output and error bytes, and exit code after their kernel process context has been reaped. Their PIDs remain reserved while the session is visible. Open handles retain references to their session until closed.

## Bounded streams and backpressure

Each process stream is a 4 KiB dynamically allocated circular FIFO using `core.ds.circ`. Reading removes bytes from the queue and frees space. Stream file offsets have no effect on the FIFO position; callers should use zero for both reads and writes. VFS writes are nonblocking and return the number of bytes accepted, which may be less than requested or zero when full. Retry the remaining bytes after writable readiness. Initial input supplied before resume must fit in the queue, with remaining input sent after the process starts.

VFS reads are nonblocking and return the bytes available, or zero when the queue is empty. `AwaitChange` and `AwaitChanges` use each handle's read or write direction and wake when data, space, or closure becomes available. Both stream mutations and closure advance the change revision. A caller should drain stdout and stderr while the child runs, because a native or WASM writer parks when its output queue fills. WASM stdin parks while its managed input queue is empty and open, and wakes on new input, closure or cancellation. Once stdin is closed, any queued bytes remain readable before EOF and further writes fail.

Child exit closes all three queues and retains unread output until consumed or released. Closing or releasing a session wakes waiters and prevents further production. Existing immediate-launch clients continue to use their growable compatibility buffers until migrated to the process-stream interface.

## Tests

The standard boot unit test suite verifies PID parsing, VFS file opening, name snapshots, offset reads, EOF, unknown-file rejection, read-only metadata, idle-process protection, and termination of a suspended test process through VFS using `test.harness`. The launch suite runs after native executable publication and verifies independent launch results, suspended creation, argument replacement, binary stdin, bounded partial writes, FIFO wraparound, writable readiness, resume, input closure, retained output and exit status, and release. The [post-boot stream suite](driver.storage.fs.process.tests.md) exercises actual scheduler blocking, output backpressure, WASM input, EOF, cancellation and shell integration.

The `env` file exposes a live process's environment as NUL-terminated `NAME=VALUE` records. A process may read and replace its own block, and the launching process may configure its suspended child before resume. Writes replace the complete environment at offset zero, with a single NUL byte representing an empty environment. Reads support offsets and EOF. Changes are inherited by subsequent children.
