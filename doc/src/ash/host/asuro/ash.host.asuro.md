# ash.host.asuro

Implements Ash's host contract using VFS. The adapter opens the managed process's `stdin`, `stdout`, `stderr` and `args` endpoints under `/dev/process/<pid>/`. Stream operations wait for data or capacity through VFS change notifications and respect EOF and partial writes. Script and module text is read through VFS into the interpreter arena.

The Asuro bootstrap supplies the PID and arena separately. The host closes its VFS handles on normal interpreter shutdown.

Working directory operations use `GetWorkingDirectory` and `ChangeDirectory` from VFS. The adapter copies the working directory into the Ash arena and releases the VFS-owned path through `FreePath`.

External command execution resolves bare names against `/bin/cmd/` and `/bin/app/` using lowercase executable names, then tries the current working directory. Explicit absolute and relative paths are also supported. The adapter writes the executable path to `/dev/process/launch`, reads the PID, configures the suspended process with its NUL-separated arguments and resumes it through `control`.

The portable process pump coordinates foreground pipelines using the adapter's existing VFS-backed child controls and nonblocking stream operations. The adapter can request merged console output before resume so direct interactive commands and nested shell diagnostics retain their order. Readiness waits use the VFS change-notification API with bounded deadlines so groups larger than the maximum watch set can still make progress. Completed or cancelled children have their process sessions and file handles released by the adapter.

`ListItems` resolves the requested path through VFS, copies directory snapshot entries or individual file metadata into the arena, and releases the VFS-owned snapshot and paths. VFS object kinds are translated into portable directory, file, link and device kinds.

Redirection opens paths through VFS and tracks byte offsets for reads and writes. Append starts at the existing file size. Asuro's current VFS has no truncate operation; replacing a nonempty regular file uses deletion and recreation, so replacement is not atomic and file identity or metadata may change. Device nodes retain their own write semantics and use offset zero. This implementation uses existing VFS calls exclusively and requires no VFS changes.

Background jobs start `/bin/app/ash -Command <source>` through the same process interface with stdin closed. The child inherits the process environment and working directory through the usual launch lifecycle.

The Asuro adapter accesses its environment through `/dev/process/<pid>/env`. Bare executable resolution and completion search the colon-separated `PATH` directories, validating native and WASM executable headers through the VFS. Explicit executable paths are resolved relative to the current working directory.

The Asuro adapter implements item metadata, file and directory creation, deletion and rename via existing VFS APIs. The Ash clock, monotonic time and sleep callbacks are left unavailable until a VFS time provider exists.
