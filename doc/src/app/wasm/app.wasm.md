# app.wasm

WebAssembly VM backend initialiser.

## Overview

This unit initialises the Wasuro WebAssembly virtual machine backend. It registers Asuro's heap allocator, memory copy and free callbacks, routes Wasuro's character output to syslog, and calls `wasm_init`.

## Boot Registration

Registered with `boot.mgr` as `app.wasm` at the `final` barrier. The runner registers the executable handler at the `late` barrier. Wasuro is initialised before the kernel starts executing processes.

## Dependencies

- `boot.mgr`
- `core.util`
- `io.syslog`
- `memory.heap`
- `wasm.vm.heap`
- `wasm.vm.io`
- `wasm`

## Procedures

### init

```pascal
procedure init;
```

Registers `memory.heap.kalloc`, a wrapper around `core.util.memcpy`, and `memory.heap.kfree` before Wasuro allocates its opcode tables. On successful registration, sets the write-character callback to `io.syslog.logchar` and initialises the VM runtime.
