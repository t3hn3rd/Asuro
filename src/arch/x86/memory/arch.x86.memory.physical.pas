//  Copyright 2021 Kieron Morris
//
//  Licensed under the Apache License, Version 2.0 (the "License");
//  you may not use this file except in compliance with the License.
//  You may obtain a copy of the License at
//
//  http://www.apache.org/licenses/LICENSE-2.0
//
//  Unless required by applicable law or agreed to in writing, software
//  distributed under the License is distributed on an "AS IS" BASIS,
//  WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
//  See the License for the specific language governing permissions and
//  limitations under the License.

{
    PMemoryManager - Physical Memory Management (Bitmap Refactor)

    Manages 1024 × 4 MiB physical blocks (= 4 GiB addressable).
    Each block is tracked by a single bit in two 1024-bit bitmaps:

      PhysPresent  – bit set = block exists in physical RAM
      PhysAlloc    – bit set = block is allocated

    A free block has its PhysPresent bit set and PhysAlloc bit clear.

    @author(Kieron Morris <kjm@kieronmorris.me>)
}
unit arch.x86.memory.physical;

interface

uses
    boot.mgr,
    arch.x86.multiboot,
    io.syslog,
    debug.tracer,
    core.util,
    arch.x86.util;

{ Public interface — signatures unchanged from the original unit }
procedure init;
function alloc_block(block : uint16; caller : uint32) : boolean;
procedure force_alloc_block(block : uint16; caller : uint32);
function new_block(caller : uint32) : uint16;
procedure free_block(block : uint16; caller : uint32);

{ New: query helpers for observability }
function pmm_operation_active : boolean;
function new_frame : uint32;
function free_frame(address : uint32) : boolean;

function pmm_free_blocks : uint32;
function pmm_total_blocks : uint32;

implementation

const
    BLOCK_COUNT = 1024;         { total 4 MiB blocks (covers 4 GiB) }
    DWORD_COUNT = BLOCK_COUNT div 32;   { 32 dwords = 1024 bits }
    FRAMES_PER_BLOCK = 1024;
    FRAME_WORDS = FRAMES_PER_BLOCK div 32;
    FRAME_POOL_OWNER = $FFFFFFFF;
    RESERVED_LO = 0;           { first reserved block (inclusive) }
    RESERVED_HI = 3;           { last reserved block (inclusive) — core.version/BIOS }

var
    { Bit set = block physically present (from arch.x86.multiboot memory map) }
    PhysPresent : array[0..DWORD_COUNT-1] of uint32;
    { Bit set = block allocated }
    PhysAlloc   : array[0..DWORD_COUNT-1] of uint32;
    { Tracks which blocks have been scanned during memory map walk
      (handles overlapping/conflicting regions — first non-available wins) }
    PhysScanned : array[0..DWORD_COUNT-1] of uint32;
    { Owner tracking — only updated, never used for allocation decisions.
      Kept for diagnostic / free_block caller validation. }
    PhysOwner   : array[0..BLOCK_COUNT-1] of uint32;
    { Roving hint for new_block — start scanning from here }
    NextFreeHint : uint16;
    { Cached count of present blocks (set during init) }
    nPresent     : uint32;
    { A nonzero count means the whole block is owned by the frame allocator. }
    OperationDepth : uint32;
    FrameCounts  : array[0..BLOCK_COUNT-1] of uint16;
    FrameBits    : array[0..BLOCK_COUNT-1, 0..FRAME_WORDS-1] of uint32;

{ ---- Inline bitmap helpers ---- }

function bit_test(var bmp: array of uint32; idx: uint16): boolean; inline;
begin
    bit_test := (bmp[idx shr 5] and (uint32(1) shl (idx and 31))) <> 0;
end;

procedure bit_set(var bmp: array of uint32; idx: uint16); inline;
begin
    bmp[idx shr 5] := bmp[idx shr 5] or (uint32(1) shl (idx and 31));
end;

procedure bit_clear(var bmp: array of uint32; idx: uint16); inline;
begin
    bmp[idx shr 5] := bmp[idx shr 5] and not (uint32(1) shl (idx and 31));
end;

{ popcount32 — count set bits in a 32-bit word (Hamming weight) }
function popcount32(x: uint32): uint32;
begin
    x := x - ((x shr 1) and $55555555);
    x := (x and $33333333) + ((x shr 2) and $33333333);
    x := (x + (x shr 4)) and $0F0F0F0F;
    x := x + (x shr 8);
    x := x + (x shr 16);
    popcount32 := x and $3F;
end;

{ Preserve the caller's interrupt state, including calls from an interrupt. }
function lock_memory : uint32;
var
    saved_flags : uint32;

begin
    asm
        pushfd
        cli
        pop saved_flags
    end;
    inc(OperationDepth);
    lock_memory := saved_flags;
end;

procedure unlock_memory(flags : uint32); inline;
begin
    dec(OperationDepth);
    if (flags and $200) <> 0 then
        asm sti end;
end;

function pmm_operation_active : boolean;
begin
    pmm_operation_active := OperationDepth <> 0;
end;

{ ---- Memory map walking ---- }

procedure set_memory_area_present(base: uint64; len: uint64; present: boolean);
var
    first, last, i: uint32;
begin
    push_trace('arch.x86.memory.physical.set_memory_area_present');
    if (len = 0) or (base >= (uint64(1) shl 32)) then begin
        pop_trace;
        exit;
    end;
    if len > (uint64(1) shl 32) - base then
        len := (uint64(1) shl 32) - base;
    { Available blocks must be fully covered; unavailable ranges exclude
      every block they touch. The end of the memory-map range is exclusive. }
    if present then begin
        first := (base + $3FFFFF) shr 22;
        if ((base + len) shr 22) <= first then begin
            pop_trace;
            exit;
        end;
        last := ((base + len) shr 22) - 1;
    end else begin
        first := base shr 22;
        last := (base + len - 1) shr 22;
    end;
    { Clamp to valid range }
    if first > (BLOCK_COUNT - 1) then begin pop_trace; exit; end;
    if last  > (BLOCK_COUNT - 1) then last := BLOCK_COUNT - 1;
    for i := first to last do begin
        if not present then begin
            { Non-available region always wins — mark scanned + not present }
            bit_set(PhysScanned, i);
            bit_clear(PhysPresent, i);
        end else begin
            { Available region only applies if not already scanned }
            if not bit_test(PhysScanned, i) then begin
                bit_set(PhysScanned, i);
                bit_set(PhysPresent, i);
            end;
        end;
    end;
    pop_trace;
end;

procedure walk_memory_map;
var
    mmap    : Pmemory_map_t;
    address : uint32;
    len     : uint32;
    i       : uint16;
begin
    push_trace('arch.x86.memory.physical.walk_memory_map');
    address := multibootinfo^.mmap_addr + KERNEL_VIRTUAL_BASE;
    len     := multibootinfo^.mmap_length;
    mmap    := Pmemory_map_t(address);

    { Clear all bitmaps }
    for i := 0 to DWORD_COUNT - 1 do begin
        PhysPresent[i] := 0;
        PhysAlloc[i]   := 0;
        PhysScanned[i] := 0;
    end;
    for i := 0 to BLOCK_COUNT - 1 do begin
        PhysOwner[i] := 0;
        FrameCounts[i] := 0;
    end;

    { Walk arch.x86.multiboot memory map entries }
    while uint32(mmap) < (address + len) do begin
        if mmap^.mtype = $01 then
            set_memory_area_present(mmap^.base_addr, mmap^.length, true)
        else
            set_memory_area_present(mmap^.base_addr, mmap^.length, false);
        mmap := Pmemory_map_t(uint32(mmap) + mmap^.size + sizeof(mmap^.size));
    end;

    { Count present blocks }
    nPresent := 0;
    for i := 0 to DWORD_COUNT - 1 do
        nPresent := nPresent + popcount32(PhysPresent[i]);

    pop_trace;
end;

{ ---- Public API ---- }

procedure force_alloc_block(block: uint16; caller: uint32);
var
    flags : uint32;

begin
    flags := lock_memory;
    push_trace('arch.x86.memory.physical.force_alloc_block');
    if block < BLOCK_COUNT then begin
        if FrameCounts[block] <> 0 then
            GPF
        else begin
            bit_set(PhysAlloc, block);
            PhysOwner[block] := caller;
        end;
    end;
    pop_trace;
    unlock_memory(flags);
end;

procedure init;
begin
    push_trace('arch.x86.memory.physical.init');
    io.syslog.logln('PMM', 'INIT BEGIN.');
    walk_memory_map;
    { Reserve first 16 MiB for core.version / BIOS }
    force_alloc_block(0, 0);
    force_alloc_block(1, 0);
    force_alloc_block(2, 0);
    force_alloc_block(3, 0);
    { Start scanning from block 4 (first potentially free block) }
    NextFreeHint := RESERVED_HI + 1;
    io.syslog.log('PMM', ' ');
    io.syslog.writeint(nPresent);
    io.syslog.writestringln('/1024 Blocks Available for Allocation.');
    io.syslog.log('PMM', ' Free: ');
    io.syslog.writeint(pmm_free_blocks);
    io.syslog.writestringln(' blocks.');
    io.syslog.logln('PMM', 'INIT END.');
    pop_trace;
end;

function alloc_block_locked(block: uint16; caller: uint32): boolean;
begin
    push_trace('arch.x86.memory.physical.alloc_block');
    alloc_block_locked := false;
    if block >= BLOCK_COUNT then begin
        GPF;
        pop_trace;
        exit;
    end;
    if not bit_test(PhysPresent, block) then begin
        GPF;
        pop_trace;
        exit;
    end;
    if bit_test(PhysAlloc, block) then begin
        { Already allocated }
        pop_trace;
        exit;
    end;
    bit_set(PhysAlloc, block);
    PhysOwner[block] := caller;
    alloc_block_locked := true;
    pop_trace;
end;

function new_block_locked(caller: uint32): uint16;
var
    i      : uint16;
    dw     : uint16;
    bits   : uint32;
    bit    : uint16;
    idx    : uint16;
begin
    push_trace('arch.x86.memory.physical.new_block');
    new_block_locked := 0;

    { Scan from NextFreeHint, wrapping around once }
    i := NextFreeHint;
    if i < (RESERVED_HI + 1) then i := RESERVED_HI + 1;

    while i < BLOCK_COUNT do begin
        { Skip to the dword containing bit i and scan at dword granularity }
        dw := i shr 5;
        { Free & present bits: present AND (NOT alloc) }
        bits := PhysPresent[dw] and (not PhysAlloc[dw]);
        { Mask out bits below our starting position within this dword }
        bits := bits and (not ((uint32(1) shl (i and 31)) - 1));
        if bits <> 0 then begin
            { Find lowest set bit — manual bit scan forward }
            bit := 0;
            while (bits and (uint32(1) shl bit)) = 0 do
                inc(bit);
            idx := (dw shl 5) or bit;
            if idx >= (RESERVED_HI + 1) then begin
                bit_set(PhysAlloc, idx);
                PhysOwner[idx] := caller;
                NextFreeHint := idx + 1;
                new_block_locked := idx;
                pop_trace;
                exit;
            end;
        end;
        { Advance to next dword boundary }
        i := ((i shr 5) + 1) shl 5;
    end;

    { Wrap around: scan from first non-reserved block to original hint }
    i := RESERVED_HI + 1;
    while i < NextFreeHint do begin
        dw := i shr 5;
        bits := PhysPresent[dw] and (not PhysAlloc[dw]);
        bits := bits and (not ((uint32(1) shl (i and 31)) - 1));
        if bits <> 0 then begin
            bit := 0;
            while (bits and (uint32(1) shl bit)) = 0 do
                inc(bit);
            idx := (dw shl 5) or bit;
            if (idx >= (RESERVED_HI + 1)) and (idx < NextFreeHint) then begin
                bit_set(PhysAlloc, idx);
                PhysOwner[idx] := caller;
                NextFreeHint := idx + 1;
                new_block_locked := idx;
                pop_trace;
                exit;
            end;
        end;
        i := ((i shr 5) + 1) shl 5;
    end;

    { OOM — no free block found. Return 0 as sentinel. }
    pop_trace;
end;

procedure free_block_locked(block: uint16; caller: uint32);
begin
    push_trace('arch.x86.memory.physical.free_block');
    if block >= BLOCK_COUNT then begin
        GPF;
        pop_trace;
        exit;
    end;
    if block <= RESERVED_HI then begin
        GPF;
        pop_trace;
        exit;
    end;
    if not bit_test(PhysPresent, block) then begin
        GPF;
        pop_trace;
        exit;
    end;
    if not bit_test(PhysAlloc, block) then begin
        { Double-free detected }
        io.syslog.logln('PMM', 'WARNING: Double-free on block!');
        GPF;
        pop_trace;
        exit;
    end;
    if (FrameCounts[block] <> 0) or (PhysOwner[block] <> caller) then begin
        GPF;
        pop_trace;
        exit;
    end;
    bit_clear(PhysAlloc, block);
    PhysOwner[block] := 0;
    { Update hint if this freed block is earlier }
    if block < NextFreeHint then
        NextFreeHint := block;
    pop_trace;
end;

function alloc_block(block : uint16; caller : uint32) : boolean;
var
    flags : uint32;

begin
    flags := lock_memory;
    alloc_block := alloc_block_locked(block, caller);
    unlock_memory(flags);
end;

function new_block(caller : uint32) : uint16;
var
    flags : uint32;
    block : uint16;

begin
    flags := lock_memory;
    block := new_block_locked(caller);
    unlock_memory(flags);
    if block = 0 then
        io.syslog.logln('PMM', 'ERROR: Out of physical memory!');
    new_block := block;
end;

procedure free_block(block : uint16; caller : uint32);
var
    flags : uint32;

begin
    flags := lock_memory;
    free_block_locked(block, caller);
    unlock_memory(flags);
end;

function new_frame : uint32;
var
    flags     : uint32;
    block     : uint16;
    wordIndex : uint16;
    bitIndex  : uint16;
    mask      : uint32;

begin
    new_frame := 0;
    flags := lock_memory;
    block := RESERVED_HI + 1;
    while block < BLOCK_COUNT do begin
        if (FrameCounts[block] > 0) and (FrameCounts[block] < FRAMES_PER_BLOCK) then
            break;
        inc(block);
    end;
    if block = BLOCK_COUNT then begin
        block := new_block_locked(FRAME_POOL_OWNER);
        if block <> 0 then
            for wordIndex := 0 to FRAME_WORDS - 1 do
                FrameBits[block, wordIndex] := 0;
    end;
    if block <> 0 then begin
        wordIndex := 0;
        while FrameBits[block, wordIndex] = $FFFFFFFF do
            inc(wordIndex);
        bitIndex := 0;
        mask := 1;
        while (FrameBits[block, wordIndex] and mask) <> 0 do begin
            inc(bitIndex);
            mask := mask shl 1;
        end;
        FrameBits[block, wordIndex] := FrameBits[block, wordIndex] or mask;
        inc(FrameCounts[block]);
        new_frame := (uint32(block) shl 22) or (uint32(wordIndex) shl 17) or (uint32(bitIndex) shl 12);
    end;
    unlock_memory(flags);
end;

function free_frame(address : uint32) : boolean;
var
    flags     : uint32;
    block     : uint16;
    wordIndex : uint16;
    mask      : uint32;

begin
    free_frame := false;
    if (address and $FFF) <> 0 then
        exit;
    block := address shr 22;
    if block <= RESERVED_HI then
        exit;
    flags := lock_memory;
    wordIndex := (address shr 17) and 31;
    mask := uint32(1) shl ((address shr 12) and 31);
    if FrameCounts[block] <> 0 then begin
        if (FrameBits[block, wordIndex] and mask) <> 0 then begin
            FrameBits[block, wordIndex] := FrameBits[block, wordIndex] and not mask;
            dec(FrameCounts[block]);
            if FrameCounts[block] = 0 then
                free_block_locked(block, FRAME_POOL_OWNER);
            free_frame := true;
        end;
    end;
    unlock_memory(flags);
end;

{ ---- Statistics ---- }

function pmm_free_blocks: uint32;
var
    i: uint16;
begin
    pmm_free_blocks := 0;
    for i := 0 to DWORD_COUNT - 1 do
        pmm_free_blocks := pmm_free_blocks + popcount32(PhysPresent[i] and (not PhysAlloc[i]));
end;

function pmm_total_blocks: uint32;
begin
    pmm_total_blocks := nPresent;
end;

initialization
    boot.mgr.registerBoot('arch.x86.memory.physical', @init, 'Physical Memory Manager', 'arch.x86.idt');

end.