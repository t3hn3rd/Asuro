# proc.loader

`proc.loader.launch` is the common launch preamble for built-in and WASM executables. The format handler supplies a process entry point, its prepared state, scheduler priority, standard I/O buffers, and optional preparation and cleanup callbacks.

The loader copies any supplied generic arguments and asks `proc.mgr` to create a suspended process. It attaches the arguments and I/O buffers, binds cleanup to the prepared state, runs the preparation callback, and invokes the optional launch observer before the process can execute. Ordinary launches make the process runnable immediately. Deferred launches leave it suspended for configuration through `/dev/process/<pid>`. A successful launch returns the PID. A failed launch returns zero, frees the argument copy, and leaves ownership of the prepared state with the caller.

WASM serializes the final argument list at process entry, allowing a deferred launcher to replace its arguments before resume. Its preparation callback connects the WASM shim to the process context before the process can run. The process manager retains lifecycle, scheduling, and the existing architecture-specific stack setup.

For an executable under `/bin/app/` or `/bin/svc/`, the loader looks for a catalog entry whose `path.txt` matches the executable path. `scheduler-priority.u8` controls its scheduler priority. It is separate from the service controller's `priority.u32`, which orders boot launches. `single-instance.bool` requests one running process for the executable path. Built-ins that rely on shared process state require one instance even when the registry flag is false. The loader reads these settings on each launch. Missing or invalid settings use the launcher's defaults, including when the registry is unavailable during bootstrap.
