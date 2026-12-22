# arch.x86.memory.virtual

Virtual memory manager supporting 4 MiB PSE mappings and 4 KiB page-table mappings.

## Overview

This unit manages the kernel's virtual address space using the x86 Page Size Extension (PSE) feature, where a page directory entry (PDE) either maps a 4 MiB physical block directly or references a table of 1,024 independently mapped 4 KiB pages. The page directory contains 1024 entries, giving a 4 GiB virtual address space. The kernel occupies the upper 1 GiB (page directory indices 768–1023, virtual addresses `$C0000000`–`$FFFFFFFF`).

During `init`, the current page directory loaded by the bootloader is adopted as the kernel page directory, and the first four kernel pages are mapped to physical blocks 0–3. New pages are allocated on demand by obtaining a physical block from `arch.x86.memory.physical` and mapping it. TLB invalidation is performed via CR3 reload or `INVLPG` as appropriate.

The final directory entry (1023) recursively references the active page directory, reserving `$FFC00000-$FFFFFFFF` for paging structures. The directory itself is accessible at `$FFFFF000`, and a 4 KiB page table at directory index N can be accessed at `$FFC00000 + N * 4096`. Only present PDEs with PageSize clear may be accessed as page tables. The recursive window is supervisor-only.

| Virtual address range | Purpose |
| --- | --- |
| `$00000000-$BFFFFFFF` | Lower address space |
| `$C0000000-$FFBFFFFF` | Higher-half kernel mappings |
| `$FFC00000-$FFFFFFFF` | Recursive paging window |

Small-page allocation creates a page table only when required and zeroes both newly allocated tables and mapped data. The VMM records ownership using a software-available directory bit, removes empty owned tables, and invalidates affected virtual addresses before returning frames to the PMM. It rejects collisions between page sizes and excludes the recursive window from public mapping operations. Existing device mappings and kernel heap allocations continue to use large pages.

## Dependencies

- `core.util`
- `arch.x86.util`
- `arch.x86.memory.physical`
- `io.syslog`
- `debug.tracer`
- `memory.heap` (implementation)

## Boot Registration

Registered with `boot.mgr` as `arch.x86.memory.virtual`, depending on `arch.x86.memory.physical`.

## Types

### TPageDirEntry / PPageDirEntry

```pascal
TPageDirEntry = bitpacked record
    Present, Writable, UserMode, WriteThrough,
    NotCacheable, Accessed, Reserved, PageSize,
    GlobalPage : Boolean;
    Available  : UBit3;
    Address    : UBit20;
end;
```

A single 32-bit page directory entry in PSE mode.

| Field        | Description |
|--------------|-------------|
| Present      | Set if the mapping is valid |
| Writable     | Allows write access |
| UserMode     | Allows access from CPL 3 (ring 3 / V86) |
| WriteThrough | Enables write-through caching |
| NotCacheable | Disables caching for this region |
| Accessed     | Set by CPU on access |
| Reserved     | Must be zero |
| PageSize     | Must be set for 4 MiB PSE pages |
| GlobalPage   | Marks a global page (not flushed on CR3 reload) |
| Available    | Three bits available for OS use |
| Address      | Upper 20 bits of the 4 MiB physical block address (block index shifted left by 10) |

### TPageDirectory / PPageDirectory

```pascal
TPageDirectory = Array[0..1023] of TPageDirEntry;
```

An array of 1024 page directory entries covering the full 4 GiB address space.

## Variables

### KERNEL_PAGE_DIRECTORY

```pascal
var KERNEL_PAGE_DIRECTORY : PPageDirectory;
```

Pointer to the global kernel page directory. Set during `init` to the page directory active at kernel entry.

### PageDirectory

```pascal
var PageDirectory : PPageDirectory;
```

Pointer to the currently active page directory. Initially identical to `KERNEL_PAGE_DIRECTORY`; may differ for process-private address spaces.

## Functions and Procedures

### init

```pascal
procedure init;
```

Reads the current CR3 value to obtain the physical address of the boot page directory, adjusts it by `KERNEL_VIRTUAL_BASE` to get the virtual address, and stores it in both `PageDirectory` and `KERNEL_PAGE_DIRECTORY`. Maps kernel pages 0–3 to physical blocks 0–3.

### new_page

```pascal
function new_page(page_number : uint16) : boolean;
```

Allocates a new physical block and maps it to page directory entry `page_number`. Returns `false` if the page is already present, the entry is reserved, or the PMM has no free blocks.

### page_mappable

```pascal
function page_mappable(page_number : uint16) : boolean;
```

Returns `true` if `page_number` is neither present nor reserved in the current page directory. Stack reservations and the recursive window are excluded.

### map_page

```pascal
function map_page(page_number : uint16; block : uint16) : boolean;
```

Maps page directory entry `page_number` to physical block `block` in the current `PageDirectory`. Reloads CR3 to flush the TLB.

### map_page_ex

```pascal
function map_page_ex(page_number : uint16; block : uint16; PD : PPageDirectory) : boolean;
```

Maps page directory entry `page_number` to physical block `block` in the specified page directory `PD`. Does not reload CR3. Used internally and by `arch.x86.v86.init`.

### map_page_user

```pascal
function map_page_user(page_number : uint16; block : uint16) : boolean;
```

Maps a page directory entry with the UserMode bit set, allowing CPL 3 (V86) access. Reloads CR3 after mapping.

### new_page_at_address

```pascal
function new_page_at_address(address : uint32) : boolean;
```

Convenience wrapper. Derives the page directory index from `address` (top 10 bits) and calls `new_page`.

### free_page

```pascal
procedure free_page(page_number : uint16);
```

Clears a large-page directory entry, invalidates its TLB translation and returns the physical block to the PMM. Triggers `GPF` for an absent entry. Requests targeting a page table or the recursive window are rejected.

### free_page_at_address

```pascal
procedure free_page_at_address(address : uint32);
```

Convenience wrapper. Derives the page directory index from `address` and calls `free_page`.

### new_page_directory

```pascal
function new_page_directory : uint32;
```

Allocates a new blank page directory from the kernel heap and returns its virtual address.

### new_kernel_mapped_page_directory

```pascal
function new_kernel_mapped_page_directory : uint32;
```

Allocates a new page directory and copies kernel-space PDE entries (indices `KERNEL_PAGE_NUMBER` through 1022) from `KERNEL_PAGE_DIRECTORY`. Returns its virtual address. Entry 1023 is left empty because each future independent address space must install its own recursive mapping. Separate active address spaces and shared small-table lifetime management are deferred.

### vtop

```pascal
function vtop(address : uint32) : uint32;
```

Translates an existing 4 MiB or 4 KiB mapping to its physical address. Returns zero if the address is unmapped or belongs to the reserved recursive window. Use `try_vtop` when physical address zero must be distinguished from failure.

### new_small_page

```pascal
function new_small_page(address : uint32) : boolean;
```

Allocates a zeroed 4 KiB page at an aligned virtual address. Returns false on conflicting, reserved or unaligned addresses or allocation failure. The backing frame is returned to the PMM if allocation of a required page table fails.

### free_small_page

```pascal
function free_small_page(address : uint32) : boolean;
```

Releases an owned small-page mapping and its physical frame. An empty owned page table is also reclaimed. Invalid requests return false.

### try_vtop

```pascal
function try_vtop(address : uint32; var physical : uint32) : boolean;
```

Returns whether an ordinary virtual address is currently mapped and writes its physical address including the page offset. Supports both page sizes.

### new_stack

```pascal
function new_stack(reserveSize : SizeUInt; initialSize : SizeUInt; var limit, base, top : PtrUInt) : boolean;
```

Reserves contiguous higher-half virtual directory regions by scanning downward from `STACK_RESERVATION_CEILING` (`$E0000000`). The ceiling excludes the high device mapping region, including the IOAPIC and LAPIC, which may be identity-mapped after early process creation. The reservation size must be a multiple of 4 MiB, and initial backing must be a positive multiple of 4 KiB leaving at least one unmapped guard page at the bottom. On success, `limit` is the reservation start, `base` the lowest committed address and `top` the exclusive end. Failed allocation rolls back physical frames, page tables and the entire reservation, and clears the output addresses.

Software-available directory bits identify the start and continuation of a stack reservation. Ordinary large and small mapping operations reject these ranges, including unbacked directory entries. The reservation marker survives creation and reclamation of a page table until the whole reservation is released.

### free_stack

```pascal
function free_stack(limit, top : PtrUInt) : boolean;
```

Releases an entire stack reservation, including committed pages and page tables. The exact original reservation boundaries are required. Partial, duplicate or invalid releases return false. The caller must ensure execution and asynchronous resource access using the stack have ended before release.

### grow_stack

```pascal
function grow_stack(limit, base, top, target : PtrUInt) : boolean;
```

Commits a contiguous downward extension from the current committed lower boundary `base` to the aligned address `target` in the reservation identified by `limit` and `top`. The permanent bottom guard is excluded, and existing pages are preserved. Every new page is zeroed. If commitment fails, only the pages acquired by the attempt are released. The caller updates its committed boundary after success.

### vmm_operation_active

```pascal
function vmm_operation_active : boolean;
```

Reports whether the current CPU is within a protected VMM operation. Fault recovery uses this check to retain the panic path if a fault interrupted memory-manager activity.

## Notes

- PageSize distinguishes direct large-page mappings from second-level page tables. The current implementation operates on the active shared kernel address space.
- For 4 MiB mappings the `Address` field stores the block index shifted left by 10. For 4 KiB mappings it stores the physical page-table frame address shifted right by 12.
- `KERNEL_PAGE_NUMBER` is `KERNEL_VIRTUAL_BASE shr 22 = 768`, meaning the first 3 GiB of virtual space is available for user/process mappings.
