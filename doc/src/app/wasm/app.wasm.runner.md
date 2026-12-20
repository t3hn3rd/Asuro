# app.wasm.runner

WASM binary file handler and process launcher for the Asuro WASM runtime.

## Overview

`app.wasm.runner` bridges the Asuro file dispatch system and the WASURO WebAssembly interpreter. At initialization it registers the WASM magic bytes (`\0asm`) with `driver.storage.filedispatch` so that any `.wasm` file executed from the terminal is routed to the `wasm_file_handler` function.

When a WASM file is dispatched, the handler reads the executable through VFS, parses it, sets up the WASI hooks, and passes the prepared shim and launch arguments to the shared executable loader. The loader attaches standard I/O, connects the shim to the process context, and binds cleanup while the process is suspended. Immediate launches become runnable once setup is complete; deferred launches await resume. The process entry serializes the final argument list into the shim before executing WASM.

## Dependencies

- `io.stdio`, `debug.tracer`
- `driver.storage.vfs`, `driver.storage.types`
- `memory.heap`, `core.strings`, `io.syslog`
- `core.util`, `arch.x86.util`
- `proc.mgr`, `proc.types`
- `driver.storage.filedispatch`
- `app.wasm.shim`, `app.wasm.io`, `app.wasm.cleanup`
- `wasm`, `wasm.types.builtin`, `wasm.types.context`, `wasm.types.constants`

## Constants

### WASM_TICK_BUDGET
`1024` — Number of WASM opcodes executed per scheduler yield iteration.

### WASI_MODULE
`'wasi_snapshot_preview1'` — WASI module name used when registering host functions.

## Functions and Procedures

### init

```pascal
procedure init;
```

Calls `wasm_init` to initialize the WASURO VM, then registers `wasm_file_handler` with `driver.storage.filedispatch` for the 4-byte WASM magic signature (`$00 $61 $73 $6D`).

### wasm_file_handler (internal)

```pascal
function wasm_file_handler(path : pchar; params : PParamList; stdin_buf, stdout_buf, stderr_buf : POutBuf; suspended : Boolean; observer : TProcessLaunchObserver; observerData : Pointer) : uint32;
```

File dispatch callback. Performs the following steps:

1. Opens the executable, checks its size can contain a WASM header, and reads the complete file into an owned buffer.
2. Allocates the shim and parses the binary with `wasm_load`.
3. Wires the WASI hooks through `app.wasm.io`. It registers the direct `args_get` override before bulk WASI preview1 registration.
4. Passes the entry point, shim, I/O buffers, and cleanup callback to the shared loader at priority 5.

Returns the new process ID on success, or 0 on any failure.

### wasm_entry (internal)

```pascal
procedure wasm_entry(ctx: PProcessContext);
```

Process entry point for WASM execution. Calls `wasm_prepare_start` to set up the `_start` export frame. Executes `WASM_TICK_BUDGET` opcodes per loop iteration via `wasm_tick`, yielding to the scheduler between batches. Checks for `smTerminate` and `smKill` messages. On completion propagates the VM exit code to the process context.

### serializeParams (internal)

Flattens a `PParamList` into a contiguous null-terminated argument buffer stored in the shim. Sets `ArgCount` and `ArgBufSize` for use by `asuro_args_sizes_get` and `asuro_wasi_args_get`.

## Notes

The shim retains the file buffer for the lifetime of the VM because parser state may point into it. `wasm_resource_cleanup` releases the shim and its owned state on launch failure or when the process is reaped.

The runner registers the Asuro WASI `environ_get` implementation so guests receive their inherited environment.
