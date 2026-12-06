# driver.storage.fdtable

Per-process file descriptor table management.

## Overview

Each process owns one `TFDTable`, allocated at process creation and freed when the process is reaped. The table holds up to `MAX_FDS` (64) file descriptor slots. File handles are 1-based indices into this table; handle 0 is always invalid.

The table manages file slot lifetime, owned path strings and provider cleanup. Directory revision watches and pending waits live in the VFS watch unit.

## Dependencies

- `memory.heap`
- `driver.storage.types`
- `core.util`, `arch.x86.util`

## Constants

### MAX_FDS

`64` — Maximum number of file descriptors a single process may have open simultaneously.

## Types

### TFileDescriptor / PFileDescriptor

One slot in the per-process FD table.

| Field | Type | Description |
|---|---|---|
| `InUse` | `boolean` | True if this slot is allocated |
| `Volume` | `PStorage_Volume` | Volume the file resides on |
| `Directory` | `pchar` | Directory path within the volume (heap-owned) |
| `FileName` | `pchar` | Filename within that directory (heap-owned) |
| `OpenMode` | `uint8` | `TOpenMode` ordinal (avoids circular VFS type dependency) |
| `VFSDir` | `pchar` | Full parent path in the VFS namespace |
| `DataSize` | `uint32` | Cached file size |
| `AsyncRefs` | `uint32` | In-flight operations on this open |
| `DeviceOps`, `DeviceData` | `pointer` | Device operations and their context |
| `FSPrivate`, `FSCloseHook` | `pointer` | Provider state and the procedure that releases it |

### TFDTable / PFDTable

The table holds `MAX_FDS` slots. Its `Reserved` set holds descriptor numbers during provider open and close. An opening descriptor becomes visible only after provider initialization succeeds. Lookup and new I/O stop as soon as close clears `InUse`. Allocation skips the reserved number until teardown finishes.

## Functions and Procedures

### fd_table_new

```pascal
function fd_table_new : PFDTable;
```

Allocates and zero-initialises a new FD table on the heap. Called once per process at creation time. Returns nil on allocation failure.

### fd_table_free

```pascal
procedure fd_table_free(table : PFDTable);
```

Closes all open descriptors in the table via `fd_close_all`, then frees the table itself. Safe to call with nil.

### fd_alloc

```pascal
function fd_alloc(table : PFDTable) : uint32;
```

Finds the first free slot in the table and returns its 1-based handle. Returns 0 if the table is full or nil. Does not mark the slot as in-use; the caller must set `InUse := true` after populating the descriptor fields.

### fd_get

```pascal
function fd_get(table : PFDTable; handle : uint32) : PFileDescriptor;
```

Returns a pointer to the descriptor for the given 1-based handle. Returns nil if the handle is out of range (0 or > `MAX_FDS`) or if the slot is not marked `InUse`.

### fd_close

```pascal
function fd_close(table : PFDTable; handle : uint32) : boolean;
```

Claims the open slot, cancels any associated VFS wait, invokes the provider close hook and frees the three owned path strings. It then releases the descriptor number. Returns true when it claimed the slot.

### fd_close_all

```pascal
procedure fd_close_all(table : PFDTable);
```

Iterates all slots and closes every in-use descriptor. Used during process cleanup before the table itself is freed.

## Notes

- Handles are 1-based so that 0 can serve as a sentinel "invalid handle" value throughout the kernel.
- The `fd_free_entry` internal procedure performs the actual resource release; it is called by both `fd_close` and `fd_close_all`.
