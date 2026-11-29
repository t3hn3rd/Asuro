// Copyright 2026 Aaron Hance
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// http://www.apache.org/licenses/LICENSE-2.0
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

{ BSP kernel mappings. Page-table frames stay below 4 GiB so the bootstrap
  identity map can access them; data frames may live above 4 GiB.
    @author(Aaron Hance <ah@aaronhance.me>)
}
unit arch.x86_64.memory.virtual;

interface
const
    ARENA_SIZE = $400000;
    ARENA_COUNT = $1000000; { virtual span from HEAP_BASE to MMIO_BASE }
    HEAP_BASE = PtrUInt($FFFF800000000000);
function allocate_region(arenas: uint32): PtrUInt;
function release_region(address: PtrUInt; arenas: uint32): boolean;
function map_page(address: PtrUInt; physical: uint64; owned: boolean): boolean;
function unmap_page(address: PtrUInt; var physical: uint64): boolean;
function translate(address: PtrUInt): uint64;
function mapDevice(address: uint64; bytes: SizeUInt): pointer;
procedure init;
procedure UnitTest;

implementation
uses arch.x86_64.memory.physical, arch.x86_64.util, memory.bitmap, debug.early;
const
    ADDRESS_MASK = uint64($000FFFFFFFFFF000);
    ARENA_METADATA = PtrUInt($FFFFE00000000000);
    MMIO_BASE = PtrUInt($FFFFC00000000000);
    MMIO_END = PtrUInt($FFFFD00000000000);
    MMIO_CACHE_FLAGS = $18; { PCD + PWT: UC in the bootstrap PAT }
    PTE_OWNED = uint64(1) shl 9;
type
    TDeviceRange = record
        first, last: uint64; { inclusive page-aligned physical bounds }
        base: PtrUInt;
    end;
    PDeviceRanges = ^TDeviceRanges;
    TDeviceRanges = record
        next: PDeviceRanges;
        count: SizeUInt;
        ranges: array[0..169] of TDeviceRange;
    end;
var
    deviceRanges: PDeviceRanges;
    nextDeviceVA: PtrUInt;
    maxPhysical: uint64;
    root: PUInt64;
    arenaCount: uint32;
    arenaBitmap, regionLengths: PUInt32;
    tablePages: uint64;
    leafFlags: uint64;
    failAfter: sint32; { deterministic OOM injection, disabled outside UnitTest }
function acquire(lowOnly: boolean): uint64;
begin
    acquire := 0;
    if failAfter = 0 then exit;
    if failAfter > 0 then dec(failAfter);
    acquire := arch.x86_64.memory.physical.alloc_page(lowOnly);
end;

procedure fail(message: pchar);
begin
    puts('FAIL: VMM ');
    puts(message);
    puts(#13#10);
    bootstrap_halt;
end;

function managed(address: PtrUInt): boolean;
begin
    managed := (address >= HEAP_BASE) and (address - HEAP_BASE < uint64(ARENA_COUNT) * ARENA_SIZE);
end;

function enableNX: boolean; assembler; nostackframe;
asm
    push rbx
    mov eax, $80000001
    cpuid
    xor eax, eax
    test edx, 1 shl 20
    jz @done
    mov ecx, $C0000080
    rdmsr
    or eax, 1 shl 11
    wrmsr
    mov eax, 1
@done:
    pop rbx
end;

function installPage(address: PtrUInt; physical, flags: uint64): boolean;
var
    table, slot: PUInt64;
    shift, created: sint32;
    frame, saved: uint64;
    parents: array[0..2] of PUInt64;
    frames: array[0..2] of uint64;
begin
    installPage := false;
    if ((address and $FFF) <> 0) or
       ((physical and not ADDRESS_MASK) <> 0) or (physical > maxPhysical) then exit;
    saved := lockIRQ;
    table := root;
    created := 0;
    shift := 39;
    while shift > 12 do begin
        slot := @table[(address shr shift) and $1FF];
        if (slot^ and 1) = 0 then begin
            frame := acquire(true);
            if frame = 0 then break;
            zero(pointer(PtrUInt(frame)), 4096);
            parents[created] := slot;
            frames[created] := frame;
            inc(created);
            inc(tablePages);
            slot^ := frame or 3;
        end;
        if (slot^ and $80) <> 0 then break;
        table := PUInt64(PtrUInt(slot^ and ADDRESS_MASK));
        dec(shift, 9);
    end;
    if shift = 12 then begin
        slot := @table[(address shr 12) and $1FF];
        if (slot^ and 1) = 0 then begin
            slot^ := physical or flags;
            invalidate(address);
            installPage := true;
        end;
    end;
    if not installPage then while created > 0 do begin
        dec(created);
        parents[created]^ := 0;
        if not arch.x86_64.memory.physical.free_page(frames[created]) then fail('table rollback');
        dec(tablePages);
    end;
    unlockIRQ(saved);
end;

function map_page(address: PtrUInt; physical: uint64; owned: boolean): boolean;
var flags: uint64;
begin
    map_page := false;
    if not managed(address) then exit;
    flags := leafFlags;
    if owned then flags := flags or PTE_OWNED;
    map_page := installPage(address, physical, flags);
end;

function leaf(address: PtrUInt): PUInt64;
var
    table: PUInt64;
    shift: sint32;
    entry: uint64;
begin
    leaf := nil;
    table := root;
    shift := 39;
    while shift > 12 do begin
        entry := table[(address shr shift) and $1FF];
        if ((entry and 1) = 0) or ((entry and $80) <> 0) then exit;
        table := PUInt64(PtrUInt(entry and ADDRESS_MASK));
        dec(shift, 9);
    end;
    leaf := @table[(address shr 12) and $1FF];
end;

function translate(address: PtrUInt): uint64;
var
    table: PUInt64;
    shift: sint32;
    entry, span: uint64;
begin
    translate := 0;
    if (address > $00007FFFFFFFFFFF) and (address < HEAP_BASE) then exit;
    table := root;
    shift := 39;
    while shift >= 12 do begin
        entry := table[(address shr shift) and $1FF];
        if (entry and 1) = 0 then exit;
        if (shift = 12) or (((entry and $80) <> 0) and (shift < 39)) then begin
            span := uint64(1) shl shift;
            translate := (entry and ADDRESS_MASK and not (span - 1)) + (address and (span - 1));
            exit;
        end;
        table := PUInt64(PtrUInt(entry and ADDRESS_MASK));
        dec(shift, 9);
    end;
end;

procedure prune(address: PtrUInt); forward;

function identityLeaf(page: PtrUInt): PUInt64;
var table: PUInt64;
begin
    table := PUInt64(PtrUInt(root[0] and ADDRESS_MASK));
    table := PUInt64(PtrUInt(table[(page shr 30) and $1FF] and ADDRESS_MASK));
    identityLeaf := @table[(page shr 21) and $1FF];
end;

procedure splitIdentity(page: PtrUInt; frame: uint64);
const LARGE_ADDRESS = uint64($000FFFFFFFE00000);
var entry, flags, physical: uint64;
    slot, table: PUInt64;
    i: uint32;
begin
    slot := identityLeaf(page);
    entry := slot^;
    table := PUInt64(PtrUInt(frame));
    physical := entry and LARGE_ADDRESS;
    flags := entry and not (LARGE_ADDRESS or $1080);
    { The large-page PAT bit moves from bit 12 to bit 7 on a 4 KiB leaf. }
    if (entry and $1000) <> 0 then flags := flags or $80;
    for i := 0 to 511 do
        table[i] := (physical + uint64(i) * 4096) or flags;
    slot^ := frame or (entry and 7);
    inc(tablePages);
    invalidate(page);
end;

function uncachedIdentity(first, last: PtrUInt): boolean;
var page, frame, frames: PtrUInt;
    table, slot: PUInt64;
begin
    uncachedIdentity := false;
    frames := 0;
    page := first and not PtrUInt($1FFFFF);
    { Preallocate all split tables. Their first words form a temporary list. }
    while page <= last do begin
        if (identityLeaf(page)^ and $80) <> 0 then begin
            frame := acquire(true);
            if frame = 0 then begin
                while frames <> 0 do begin
                    frame := frames;
                    frames := PUInt64(frame)^;
                    arch.x86_64.memory.physical.free_page(frame);
                end;
                exit;
            end;
            PUInt64(frame)^ := frames;
            frames := frame;
        end;
        inc(page, $200000);
    end;
    page := first and not PtrUInt($1FFFFF);
    while page <= last do begin
        if (identityLeaf(page)^ and $80) <> 0 then begin
            frame := frames;
            frames := PUInt64(frame)^;
            splitIdentity(page, frame);
        end;
        inc(page, $200000);
    end;
    page := first;
    while page <= last do begin
        table := PUInt64(PtrUInt(identityLeaf(page)^ and ADDRESS_MASK));
        slot := @table[(page shr 12) and $1FF];
        { Select the bootstrap UC PAT entry regardless of the old PAT bit. }
        slot^ := (slot^ and not uint64($80)) or MMIO_CACHE_FLAGS;
        invalidate(page);
        inc(page, 4096);
    end;
    uncachedIdentity := true;
end;

function mapDevice(address: uint64; bytes: SizeUInt): pointer;
var first, last, page: uint64;
    base, va, saved: PtrUInt;
    block: PDeviceRanges;
    i: SizeInt;
    region: ^TDeviceRange;
    slot: PUInt64;
begin
    mapDevice := nil;
    if (address = 0) or (bytes = 0) or (address > maxPhysical) then exit;
    if bytes - 1 > maxPhysical - address then exit;
    first := address and ADDRESS_MASK;
    last := (address + bytes - 1) and ADDRESS_MASK;
    saved := lockIRQ;
    if last < $100000000 then begin
        if uncachedIdentity(first, last) then mapDevice := pointer(PtrUInt(address));
        unlockIRQ(saved);
        exit;
    end;
    { Permanent device mappings. Reuse subranges of already mapped BARs. }
    block := deviceRanges;
    while block <> nil do begin
        for i := 0 to SizeInt(block^.count) - 1 do begin
            region := @block^.ranges[i];
            if (first >= region^.first) and (last <= region^.last) then begin
                mapDevice := pointer(region^.base + (address - region^.first));
                unlockIRQ(saved);
                exit;
            end;
        end;
        block := block^.next;
    end;
    base := nextDeviceVA;
    if last - first + 4096 > MMIO_END - base then begin
        unlockIRQ(saved);
        exit;
    end;
    block := deviceRanges;
    if (block = nil) or (block^.count = 170) then begin
        block := PDeviceRanges(PtrUInt(acquire(true)));
        if block = nil then begin
            unlockIRQ(saved);
            exit;
        end;
        block^.next := deviceRanges;
        block^.count := 0;
    end;
    va := base;
    page := first;
    while page <= last do begin
        if not installPage(va, page, leafFlags or MMIO_CACHE_FLAGS) then break;
        inc(va, 4096);
        inc(page, 4096);
    end;
    if (page > last) and ((first >= $100000000) or uncachedIdentity(first, $FFFFFFFF)) then begin
        block^.ranges[block^.count].first := first;
        block^.ranges[block^.count].last := last;
        block^.ranges[block^.count].base := base;
        inc(block^.count);
        deviceRanges := block;
        nextDeviceVA := va;
        mapDevice := pointer(base + (address - first));
    end else begin
        while va > base do begin
            dec(va, 4096);
            slot := leaf(va);
            slot^ := 0;
            invalidate(va);
            if ((va and $1FFFFF) = 0) or (va = base) then prune(va);
        end;
        if block <> deviceRanges then arch.x86_64.memory.physical.free_page(PtrUInt(block));
    end;
    unlockIRQ(saved);
end;

procedure prune(address: PtrUInt);
var
    parents: array[0..2] of PUInt64;
    tables: array[0..2] of PUInt64;
    table, slot: PUInt64;
    shift, level: sint32;
    i: uint32;
    empty: boolean;
begin
    table := root;
    shift := 39;
    level := 0;
    while shift > 12 do begin
        slot := @table[(address shr shift) and $1FF];
        if ((slot^ and 1) = 0) or ((slot^ and $80) <> 0) then exit;
        parents[level] := slot;
        table := PUInt64(PtrUInt(slot^ and ADDRESS_MASK));
        tables[level] := table;
        inc(level);
        dec(shift, 9);
    end;
    while level > 0 do begin
        dec(level);
        empty := true;
        for i := 0 to 511 do if (tables[level][i] and 1) <> 0 then begin
            empty := false;
            break;
        end;
        if not empty then exit;
        parents[level]^ := 0;
        if not arch.x86_64.memory.physical.free_page(PtrUInt(tables[level])) then fail('table release');
        dec(tablePages);
    end;
end;

function unmap_page(address: PtrUInt; var physical: uint64): boolean;
var
    slot: PUInt64;
    saved: PtrUInt;
begin
    unmap_page := false;
    physical := 0;
    if not managed(address) or ((address and $FFF) <> 0) then exit;
    saved := lockIRQ;
    slot := leaf(address);
    if slot <> nil then if (slot^ and 1) <> 0 then begin
        physical := slot^ and ADDRESS_MASK;
        slot^ := 0;
        invalidate(address);
        prune(address);
        unmap_page := true;
    end;
    unlockIRQ(saved);
end;

procedure releaseMapped(address: PtrUInt; pages: uint64);
var
    i: uint64;
    slot: PUInt64;
    physical: uint64;
    flags: PtrUInt;
begin
    if pages = 0 then exit;
    for i := 0 to pages - 1 do begin
        flags := lockIRQ;
        slot := leaf(address + uint64(i) * 4096);
        if slot = nil then fail('missing owned mapping');
        physical := slot^ and ADDRESS_MASK;
        slot^ := 0;
        invalidate(address + uint64(i) * 4096);
        if not arch.x86_64.memory.physical.free_page(physical) then fail('data frame release');
        unlockIRQ(flags);
    end;
    { Scan empty tables once per 2 MiB span, not once per 4 KiB page. }
    i := 0;
    while i < pages do begin
        flags := lockIRQ;
        prune(address + uint64(i) * 4096);
        unlockIRQ(flags);
        inc(i, 512);
    end;
end;

function allocate_region(arenas: uint32): PtrUInt;
var
    idx: sint32;
    i, pages: uint64;
    base, saved: PtrUInt;
    physical: uint64;
begin
    allocate_region := 0;
    if (arenas = 0) or (arenas > arenaCount) or (arenaBitmap = nil) then exit;
    saved := lockIRQ;
    idx := find_free_run(arenaBitmap, 0, arenas, arenaCount);
    if idx < 0 then begin
        unlockIRQ(saved);
        exit;
    end;
    bitmap_set_range(arenaBitmap, idx, arenas);
    unlockIRQ(saved);
    base := HEAP_BASE + uint64(idx) * ARENA_SIZE;
    pages := uint64(arenas) * (ARENA_SIZE div 4096);
    i := 0;
    while i < pages do begin
        physical := acquire(false);
        if physical = 0 then break;
        if not map_page(base + uint64(i) * 4096, physical, true) then begin
            if not arch.x86_64.memory.physical.free_page(physical) then fail('allocation rollback');
            break;
        end;
        inc(i);
    end;
    if i <> pages then begin
        releaseMapped(base, i);
        saved := lockIRQ;
        bitmap_clear_range(arenaBitmap, idx, arenas);
    end else begin
        saved := lockIRQ;
        regionLengths[idx] := arenas;
        allocate_region := base;
    end;
    unlockIRQ(saved);
end;

function release_region(address: PtrUInt; arenas: uint32): boolean;
var
    idx: uint32;
    i, pages: uint64;
    saved: PtrUInt;
    slot: PUInt64;
begin
    release_region := false;
    if not managed(address) or ((address and (ARENA_SIZE - 1)) <> 0) or
       (arenas = 0) or (arenas > arenaCount) then exit;
    idx := (address - HEAP_BASE) div ARENA_SIZE;
    if (idx >= arenaCount) or (arenas > arenaCount - idx) then exit;
    saved := lockIRQ;
    { Only a completed allocation publishes its length at its first arena. }
    if regionLengths[idx] <> arenas then begin
        unlockIRQ(saved);
        exit;
    end;
    regionLengths[idx] := 0;
    unlockIRQ(saved);
    pages := uint64(arenas) * (ARENA_SIZE div 4096);
    for i := 0 to pages - 1 do begin
        slot := leaf(address + uint64(i) * 4096);
        if (slot = nil) or ((slot^ and (PTE_OWNED or 1)) <> (PTE_OWNED or 1)) then begin
            saved := lockIRQ;
            regionLengths[idx] := arenas;
            unlockIRQ(saved);
            exit;
        end;
    end;
    releaseMapped(address, pages);
    saved := lockIRQ;
    bitmap_clear_range(arenaBitmap, idx, arenas);
    release_region := true;
    unlockIRQ(saved);
end;

procedure init;
var
    storage, capacity, offset, bytes: uint64;
    words: uint32;
begin
    root := PUInt64(PtrUInt(pageRoot and ADDRESS_MASK));
    nextDeviceVA := MMIO_BASE;
    maxPhysical := (uint64(1) shl physicalBits) - 1;
    leafFlags := 3;
    if enableNX then leafFlags := leafFlags or (uint64(1) shl 63);
    tablePages := 0;
    failAfter := -1;
    capacity := (total_count + 1023) div 1024;
    if capacity > ARENA_COUNT then capacity := ARENA_COUNT;
    arenaCount := capacity;
    words := (arenaCount + 31) div 32;
    bytes := (uint64(words) + arenaCount) * sizeof(uint32);
    offset := 0;
    while offset < bytes do begin
        storage := acquire(false);
        if (storage = 0) or not installPage(ARENA_METADATA + offset, storage, leafFlags) then
            fail('arena metadata allocation');
        zero(pointer(ARENA_METADATA + offset), 4096);
        inc(offset, 4096);
    end;
    arenaBitmap := PUInt32(ARENA_METADATA);
    regionLengths := arenaBitmap + words;
end;

procedure UnitTest;
const TEST_ADDRESS = HEAP_BASE + $800000;
      TEST_PATTERN = uint64($FEDCBA9876543210);
var
    before, initialTables, frame, removed, highFrame, originalIdentity: uint64;
    adjacent: PtrUInt;
    region: PtrUInt;
    passed, failed: uint32;

    procedure Assert(condition: boolean; name: pchar);
    begin
        if condition then begin
            inc(passed);
            puts('PASS: ');
        end
        else begin
            inc(failed);
            puts('FAIL: ');
        end;
        puts(name);
        puts(#13#10);
        if not condition then bootstrap_halt;
    end;
begin
    passed := 0;
    failed := 0;
    initialTables := tablePages;
    before := free_count;
    Assert(not map_page(TEST_ADDRESS, maxPhysical + 1, false), 'VMM rejects frames beyond CPU physical width');
    frame := arch.x86_64.memory.physical.alloc_page(true);
    Assert(frame <> 0, 'VMM test frame allocation');
    Assert(map_page(TEST_ADDRESS, frame, false), 'VMM high virtual mapping');
    Assert(not map_page(TEST_ADDRESS, frame, false) and
        not map_page(TEST_ADDRESS + 1, frame, false), 'VMM rejects duplicate/unaligned mapping');
    Assert(translate(TEST_ADDRESS + 123) = frame + 123, 'VMM translation includes page offset');
    PUInt64(TEST_ADDRESS)^ := TEST_PATTERN;
    Assert(PUInt64(PtrUInt(frame))^ = TEST_PATTERN, 'VMM aliases the expected physical frame');
    Assert(unmap_page(TEST_ADDRESS, removed) and (removed = frame) and
        (translate(TEST_ADDRESS) = 0), 'VMM unmap invalidates translation');
    Assert(arch.x86_64.memory.physical.free_page(frame), 'VMM returns backing frame');
    Assert((free_count = before) and (tablePages = initialTables), 'VMM prunes empty tables without leaks');
    failAfter := 2;
    region := allocate_region(1);
    failAfter := -1;
    Assert((region = 0) and (free_count = before) and (tablePages = initialTables), 'VMM rolls back partial table allocation on OOM');
    failAfter := 12;
    region := allocate_region(1);
    failAfter := -1;
    Assert((region = 0) and (free_count = before) and (tablePages = initialTables), 'VMM rolls back partially populated arenas on OOM');
    highFrame := alloc_high;
    if highFrame <> 0 then begin
        Assert(map_page(TEST_ADDRESS, highFrame, false), 'VMM maps physical RAM above 4 GiB');
        PUInt64(TEST_ADDRESS)^ := $123456789ABCDEF0;
        Assert((PUInt64(TEST_ADDRESS)^ = $123456789ABCDEF0) and
            (translate(TEST_ADDRESS) = highFrame), 'VMM reads and writes physical RAM above 4 GiB');
        Assert(unmap_page(TEST_ADDRESS, removed) and
            arch.x86_64.memory.physical.free_page(highFrame), 'VMM releases high physical RAM');
    end else puts('SKIP: no available physical RAM above 4 GiB'#13#10);
    region := allocate_region(1);
    Assert(region <> 0, 'VMM contiguous arena backed by 4 KiB frames');
    PUInt64(region)^ := 1;
    PUInt64(region + ARENA_SIZE - 8)^ := 2;
    Assert((PUInt64(region)^ = 1) and (PUInt64(region + ARENA_SIZE - 8)^ = 2), 'VMM first/last arena pages writable');
    adjacent := allocate_region(2);
    Assert((adjacent = region + ARENA_SIZE) and not release_region(region, 3)
        and not release_region(adjacent, 1) and not release_region(adjacent + ARENA_SIZE, 1),
        'VMM rejects combined and partial regions');
    Assert(release_region(adjacent, 2), 'VMM releases second allocation');
    Assert(release_region(region, 1), 'VMM releases complete arena');
    Assert((free_count = before) and (tablePages = initialTables), 'VMM final frame accounting restored');
    if arenaCount > 4096 then begin
        bitmap_set_range(arenaBitmap, 0, 4096);
        region := allocate_region(1);
        bitmap_clear_range(arenaBitmap, 0, 4096);
        Assert((region <> 0) and ((region - HEAP_BASE) shr 22 = 4096),
               'VMM allocates beyond the first 16 GiB of heap');
        Assert(release_region(region, 1), 'VMM releases the high-index arena');
    end;
    Assert(mapDevice(maxPhysical, 2) = nil, 'MMIO rejects unsupported physical extent');
    failAfter := 1;
    region := PtrUInt(mapDevice($80000000, $201000));
    failAfter := -1;
    Assert((region = 0) and (free_count = before) and (tablePages = initialTables)
        and ((identityLeaf($80000000)^ and $80) <> 0), 'MMIO split OOM preserves identity leaves');
    failAfter := 4; { metadata and the three table levels for the first 2 MiB }
    region := PtrUInt(mapDevice($100000000, $201000));
    failAfter := -1;
    Assert((region = 0) and (translate(MMIO_BASE) = 0) and (free_count = before)
           and (tablePages = initialTables), 'MMIO rolls back a partially installed device range');
    originalIdentity := identityLeaf($FFFFFFFC)^;
    region := PtrUInt(mapDevice($FFFFFFFC, 8));
    Assert((region <> 0) and (translate(region) = $FFFFFFFC) and
           (translate(region + 4) = $100000000), 'MMIO preserves offsets across 4 GiB');
    Assert((leaf(region)^ and MMIO_CACHE_FLAGS = MMIO_CACHE_FLAGS) and
           (leaf(region + 4)^ and MMIO_CACHE_FLAGS = MMIO_CACHE_FLAGS),
           'MMIO sets uncached attributes on both device pages');
    Assert(PtrUInt(mapDevice($100000001, 2)) = region + 5, 'MMIO reuses a mapped subrange');
    { Drop the two synthetic mappings before PCI enumeration. The test does
      not own or access their physical pages. }
    region := region and not PtrUInt($FFF);
    leaf(region)^ := 0;
    leaf(region + 4096)^ := 0;
    invalidate(region);
    invalidate(region + 4096);
    prune(region);
    Assert((translate($FFFFE000) = $FFFFE000) and
           ((PUInt64(PtrUInt(identityLeaf($FFFFFFFC)^ and ADDRESS_MASK))[510] and MMIO_CACHE_FLAGS) =
            (originalIdentity and MMIO_CACHE_FLAGS)), 'MMIO preserves neighboring identity page cache flags');
    removed := identityLeaf($FFFFFFFC)^ and ADDRESS_MASK;
    identityLeaf($FFFFFFFC)^ := originalIdentity;
    Assert(arch.x86_64.memory.physical.free_page(removed), 'MMIO test frees split identity table');
    dec(tablePages);
    invalidate($FFFFE000);
    invalidate($FFFFFFFC);
    arch.x86_64.memory.physical.free_page(PtrUInt(deviceRanges));
    deviceRanges := nil;
    nextDeviceVA := MMIO_BASE;
    Assert((tablePages = initialTables) and (free_count = before), 'MMIO test releases its page tables');
    field('VMM_TESTS_FAILED', failed);
end;
end.
