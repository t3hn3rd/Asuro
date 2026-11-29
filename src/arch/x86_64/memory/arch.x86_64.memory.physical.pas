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

{ 4 KiB physical frames. Metadata is carved once from verified low RAM before
  the heap exists. Non-available memory-map entries always override available
  entries. Only the BSP is active; IRQ exclusion is not an SMP lock.
    @author(Aaron Hance <ah@aaronhance.me>)
}
unit arch.x86_64.memory.physical;

interface
uses boot.multiboot;
const
    FRAME_SIZE = 4096;
procedure init(info: Pmultiboot_info_t);
function alloc_page(lowOnly: boolean): uint64;
function alloc_low_run(pages: uint32): uint64;
function alloc_high: uint64;
function free_page(address: uint64): boolean;
function reserve_range(address, bytes: uint64): boolean;
function free_count: uint64;
function total_count: uint64;
{$ifdef UNIT_TESTS}
function testBootModuleGap: boolean;
function testSparseFrames: boolean;
{$endif}
procedure UnitTest(info: Pmultiboot_info_t);

implementation
uses arch.x86_64.util, debug.early;
type
    PSpan = ^TSpan;
    TSpan = record
        first, limit, slot: uint64; { physical frame interval and compact bitmap offset }
    end;
var
    spans: PSpan;
    spanCount: uint32;
    physicalLimit, descriptorBytes: uint64;
    eligible, used: PUInt32;
    frameCount, wordCount, lowHint, highHint, lowFrames: uint64;
    freeFrames, totalFrames: uint64;
    kernelEnd: uint8; external name 'kernel_end';

procedure fail(message: pchar);
begin
    puts('FAIL: PMM ');
    puts(message);
    puts(#13#10);
    bootstrap_halt;
end;

function regionEnd(base, bytes: uint64): uint64;
begin
    if (base >= physicalLimit) or (bytes > physicalLimit - base) then
        regionEnd := physicalLimit
    else regionEnd := base + bytes;
end;

function nextEntry(entry: Pmemory_map_t): Pmemory_map_t;
begin
    nextEntry := Pmemory_map_t(PtrUInt(entry) + entry^.size + 4);
end;

{ Return the bitmap offset of the first managed frame at or above frame. }
function slotAt(frame: uint64): uint64;
var lo, hi, mid: uint32;
begin
    lo := 0;
    hi := spanCount;
    while lo < hi do begin
        mid := (lo + hi) div 2;
        if spans[mid].limit <= frame then lo := mid + 1 else hi := mid;
    end;
    if lo = spanCount then slotAt := frameCount
    else if frame <= spans[lo].first then slotAt := spans[lo].slot
    else slotAt := spans[lo].slot + (frame - spans[lo].first);
end;

function spanForSlot(slot: uint64): uint32;
var lo, hi, mid: uint32;
begin
    lo := 0;
    hi := spanCount - 1;
    while lo < hi do begin
        mid := (lo + hi + 1) div 2;
        if spans[mid].slot <= slot then lo := mid else hi := mid - 1;
    end;
    spanForSlot := lo;
end;

function physicalFrame(slot: uint64): uint64;
var span: PSpan;
begin
    span := @spans[spanForSlot(slot)];
    physicalFrame := span^.first + (slot - span^.slot);
end;

{ Boot-only insertion into a sorted union of available frame intervals.
  Adjacent entries share one span so DMA runs may cross their boundary. }
procedure addSpan(base, bytes: uint64);
var first, finish: uint64;
    i, j, k: uint32;
begin
    finish := regionEnd(base, bytes) div FRAME_SIZE;
    if base >= physicalLimit then exit;
    first := (base + FRAME_SIZE - 1) div FRAME_SIZE;
    if first >= finish then exit;
    i := 0;
    while (i < spanCount) and (spans[i].limit < first) do inc(i);
    j := i;
    while (j < spanCount) and (spans[j].first <= finish) do begin
        if spans[j].first < first then first := spans[j].first;
        if spans[j].limit > finish then finish := spans[j].limit;
        inc(j);
    end;
    if i = j then begin
        k := spanCount;
        while k > i do begin
            spans[k] := spans[k - 1];
            dec(k);
        end;
        inc(spanCount);
    end else begin
        k := i + 1;
        while j < spanCount do begin
            spans[k] := spans[j];
            inc(k);
            inc(j);
        end;
        spanCount := k;
    end;
    spans[i].first := first;
    spans[i].limit := finish;
end;

procedure indexSpans;
var i: uint32;
begin
    frameCount := 0;
    if spanCount > 0 then for i := 0 to spanCount - 1 do begin
        spans[i].slot := frameCount;
        inc(frameCount, spans[i].limit - spans[i].first);
    end;
    lowFrames := slotAt($100000);
end;

procedure setAvailable(base, bytes: uint64; available: boolean);
var
    first, last, i: uint64;
    mask: uint32;
    finish: uint64;
begin
    finish := regionEnd(base, bytes);
    if base >= finish then exit;
    if available then begin
        first := (base + FRAME_SIZE - 1) div FRAME_SIZE;
        last := finish div FRAME_SIZE;
    end else begin
        first := base div FRAME_SIZE;
        last := (finish + FRAME_SIZE - 1) div FRAME_SIZE;
    end;
    first := slotAt(first);
    last := slotAt(last);
    if first >= last then exit;
    for i := first to last - 1 do begin
        mask := uint32(1) shl (i and 31);
        if available then begin
            if (eligible[i shr 5] and mask) = 0 then begin
                eligible[i shr 5] := eligible[i shr 5] or mask;
                inc(freeFrames);
            end;
        end else if (eligible[i shr 5] and mask) <> 0 then begin
            eligible[i shr 5] := eligible[i shr 5] and not mask;
            dec(freeFrames);
        end;
    end;
end;

{ Page-align the end only when skipping a range during metadata placement.
  setAvailable rounds both edges outward when excluding physical frames. }
procedure excludePhysical(address, length, candidate, bytes: uint64; var next: uint64);
var finish: uint64;
begin
    finish := regionEnd(address, length);
    if address >= finish then exit;
    if bytes = 0 then setAvailable(address, length, false)
    else if (address < candidate + bytes) and (finish > next) then
        next := (finish + FRAME_SIZE - 1) and not uint64(FRAME_SIZE - 1);
end;

procedure excludeFramebuffer(info: Pmultiboot_info_t; candidate, bytes: uint64; var next: uint64);
begin
    if (info^.flags and (1 shl 12)) <> 0 then
        excludePhysical(info^.framebuffer_addr, uint64(info^.framebuffer_pitch) * info^.framebuffer_height,
                        candidate, bytes, next);
end;

function bootStringBytes(address, limit: uint64): uint64;
var cursor: uint64;
begin
    cursor := address;
    while cursor < limit do begin
        if PUInt8(PtrUInt(cursor))^ = 0 then begin
            bootStringBytes := cursor - address + 1;
            exit;
        end;
        inc(cursor);
    end;
    bootStringBytes := 0;
end;

{ Replay the bootloader's range descriptions in place before heap startup.
  A nonempty query returns the next page after any intersecting boot range.
  A zero-length query commits the same ranges to the eligibility bitmap. }
function bootRanges(info: Pmultiboot_info_t; candidate, bytes: uint64): uint64;
var
    next: uint64;
    i: uint32;
    modules: Pmodule_t;
    sections: PtrUInt;
    sectionAddress, sectionBytes: uint64;

    procedure preserve(address, length: uint64);
    begin
        if length = 0 then exit;
        if (address >= $100000000) or (length > $100000000 - address) then
            fail('boot data outside initial mapping');
        excludePhysical(address, length, candidate, bytes, next);
    end;
    procedure preserveString(address: uint32);
    var length: uint64;
    begin
        if address = 0 then exit;
        length := bootStringBytes(address, $100000000);
        if length = 0 then fail('unterminated boot string');
        preserve(address, length);
    end;

begin
    next := candidate;
    excludeFramebuffer(info, candidate, bytes, next);
    if spans <> nil then preserve(PtrUInt(spans), descriptorBytes);
    preserve(0, $1000000); { legacy low-memory devices and firmware }
    preserve(0, PtrUInt(@kernelEnd));
    preserve(PtrUInt(info), sizeof(info^));
    preserve(info^.mmap_addr, info^.mmap_length);
    if (info^.flags and (1 shl 2)) <> 0 then preserveString(info^.cmdline);
    if (info^.flags and (1 shl 9)) <> 0 then preserveString(info^.boot_loader_name);
    if (info^.flags and (1 shl 3)) <> 0 then begin
        if info^.mods_count > 4096 then fail('too many boot modules');
        preserve(info^.mods_addr, uint64(info^.mods_count) * sizeof(module_t));
        modules := Pmodule_t(PtrUInt(info^.mods_addr));
        if info^.mods_count > 0 then for i := 0 to info^.mods_count - 1 do begin
            if modules[i].mod_end < modules[i].mod_start then fail('invalid module range');
            preserve(modules[i].mod_start, modules[i].mod_end - modules[i].mod_start);
            if modules[i].name <> 0 then preserveString(modules[i].name);
        end;
    end;
    if (info^.flags and (1 shl 4)) <> 0 then
        preserve(info^.elf_sec.addr, uint64(info^.elf_sec.num) + info^.elf_sec.size);
    if (info^.flags and (1 shl 5)) <> 0 then begin
        if (info^.elf_sec.num > 4096) or
           ((info^.elf_sec.size <> 40) and (info^.elf_sec.size <> 64)) then fail('invalid ELF sections');
        preserve(info^.elf_sec.addr, uint64(info^.elf_sec.num) * info^.elf_sec.size);
        sections := info^.elf_sec.addr;
        if info^.elf_sec.num > 0 then for i := 0 to info^.elf_sec.num - 1 do begin
            if info^.elf_sec.size = 64 then begin
                sectionAddress := PUInt64(sections + 16)^;
                sectionBytes := PUInt64(sections + 32)^;
            end else begin
                sectionAddress := PUInt32(sections + 12)^;
                sectionBytes := PUInt32(sections + 20)^;
            end;
            if (sectionAddress <> 0) and (sectionBytes <> 0) then preserve(sectionAddress, sectionBytes);
            inc(sections, info^.elf_sec.size);
        end;
    end;
    bootRanges := next;
end;

function findMetadata(info: Pmultiboot_info_t; bytes, minimum, limit: uint64): uint64;
var
    mapEnd: PtrUInt;
    e, other: Pmemory_map_t;
    candidate, finish, nextCandidate: uint64;
begin
    findMetadata := 0;
    mapEnd := PtrUInt(info^.mmap_addr) + info^.mmap_length;
    e := Pmemory_map_t(PtrUInt(info^.mmap_addr));
    while PtrUInt(e) < mapEnd do begin
        if (e^.mtype = 1) and (e^.base_addr < limit) and (e^.length <> 0) then begin
            candidate := (e^.base_addr + FRAME_SIZE - 1) and not uint64(FRAME_SIZE - 1);
            finish := regionEnd(e^.base_addr, e^.length);
            if candidate < minimum then candidate := minimum;
            if finish > limit then finish := limit;
            while (candidate < finish) and (bytes <= finish - candidate) do begin
                nextCandidate := bootRanges(info, candidate, bytes);
                other := Pmemory_map_t(PtrUInt(info^.mmap_addr));
                while PtrUInt(other) < mapEnd do begin
                    if (other^.mtype <> 1) and (other^.base_addr < candidate + bytes) and
                       (regionEnd(other^.base_addr, other^.length) > candidate) then begin
                        if regionEnd(other^.base_addr, other^.length) > nextCandidate then
                            nextCandidate := (regionEnd(other^.base_addr, other^.length) + FRAME_SIZE - 1) and not uint64(FRAME_SIZE - 1);
                        break;
                    end;
                    other := nextEntry(other);
                end;
                if nextCandidate = candidate then begin
                    if (findMetadata = 0) or (candidate < findMetadata) then findMetadata := candidate;
                    break;
                end;
                candidate := nextCandidate; { strictly advances across a reserved interval }
            end;
        end;
        e := nextEntry(e);
    end;
end;

function metadataAddress(info: Pmultiboot_info_t; bytes: uint64): uint64;
begin
    metadataAddress := findMetadata(info, bytes, 0, $100000000);
end;

const BITMAP_BASE = PtrUInt($FFFFD00000000000);
      TABLE_ADDRESS = uint64($000FFFFFFFFFF000);

function takeRun(info: Pmultiboot_info_t; var cursor: uint64; limit: uint64; var length: uint64): uint64;
var address: uint64;
begin
    takeRun := 0;
    if cursor >= limit then exit;
    address := findMetadata(info, FRAME_SIZE, cursor, limit);
    if address = 0 then begin
        cursor := limit;
        exit;
    end;
    { Take a run from the lowest free page. Keep short holes available
      even when a larger run could be found farther up the map. }
    while length > FRAME_SIZE do begin
        if (length <= limit - address) and
           (findMetadata(info, length, address, address + length) = address) then break;
        length := (length div 2) and not uint64(FRAME_SIZE - 1);
    end;
    cursor := address + length;
    takeRun := address;
end;

{ Bootstrap access to the bitmaps uses a dedicated virtual window. Only its
  page tables require low memory. Populate leaves in runs, reducing the run
  length down to one frame when firmware has fragmented the available RAM. }
procedure mapBitmaps(info: Pmultiboot_info_t; bytes: uint64);
var lowCursor, highCursor, data, remaining, run, offset, va, frame: uint64;
    table, slot: PUInt64;
    shift: uint32;


begin
    lowCursor := 0;
    highCursor := $100000000;
    va := BITMAP_BASE;
    remaining := bytes;
    while remaining <> 0 do begin
        run := remaining;
        if run > $200000 then run := $200000;
        data := takeRun(info, highCursor, physicalLimit, run);
        if data = 0 then begin
            run := remaining;
            if run > $200000 then run := $200000;
            data := takeRun(info, lowCursor, $100000000, run);
        end;
        if data = 0 then fail('no RAM for frame metadata');
        offset := 0;
        while offset < run do begin
            table := PUInt64(PtrUInt(pageRoot and TABLE_ADDRESS));
            shift := 39;
            while shift > 12 do begin
                slot := @table[(va shr shift) and 511];
                if slot^ = 0 then begin
                    frame := findMetadata(info, FRAME_SIZE, lowCursor, $100000000);
                    if frame = 0 then fail('no low RAM for metadata table');
                    lowCursor := frame + FRAME_SIZE;
                    zero(pointer(PtrUInt(frame)), FRAME_SIZE);
                    slot^ := frame or 3;
                end;
                table := PUInt64(PtrUInt(slot^ and TABLE_ADDRESS));
                dec(shift, 9);
            end;
            table[(va shr 12) and 511] := (data + offset) or 3;
            invalidate(va);
            inc(offset, FRAME_SIZE);
            inc(va, FRAME_SIZE);
        end;
        dec(remaining, run);
    end;
end;

{ Walk only the newly populated subtree, reserving each backing frame once. }
procedure reserveBitmapTable(frame: uint64; level: uint32);
var table: PUInt64; i: uint32; child: uint64;
begin
    setAvailable(frame, FRAME_SIZE, false);
    table := PUInt64(PtrUInt(frame));
    for i := 0 to 511 do if (table[i] and 1) <> 0 then begin
        child := table[i] and TABLE_ADDRESS;
        if level = 1 then setAvailable(child, FRAME_SIZE, false)
        else reserveBitmapTable(child, level - 1);
    end;
end;

procedure init(info: Pmultiboot_info_t);
var
    e: Pmemory_map_t;
    bytes, storage: uint64;
    entries: uint32;
    mapStart, mapEnd: PtrUInt;
begin
    if (info = nil) or ((info^.flags and (1 shl 6)) = 0) then fail('memory map missing');
    if (info^.mmap_length = 0) or (info^.mmap_length > $100000) or
       (uint64(info^.mmap_addr) + info^.mmap_length > $100000000) then fail('invalid map length');
    mapStart := info^.mmap_addr;
    mapEnd := mapStart + info^.mmap_length;
    physicalLimit := uint64(1) shl physicalBits;
    entries := 0;
    e := Pmemory_map_t(mapStart);
    while PtrUInt(e) < mapEnd do begin
        if (mapEnd - PtrUInt(e) < 24) or (e^.size < 20) or
           (uint64(e^.size) + 4 > mapEnd - PtrUInt(e)) then fail('malformed map entry');
        inc(entries);
        if entries > 4096 then fail('too many map entries');
        e := nextEntry(e);
    end;
    descriptorBytes := (uint64(entries) * sizeof(TSpan) + FRAME_SIZE - 1) and not uint64(FRAME_SIZE - 1);
    storage := metadataAddress(info, descriptorBytes);
    if storage = 0 then fail('no low RAM for frame spans');
    spans := PSpan(PtrUInt(storage));
    spanCount := 0;
    e := Pmemory_map_t(mapStart);
    while PtrUInt(e) < mapEnd do begin
        if e^.mtype = 1 then addSpan(e^.base_addr, e^.length);
        e := nextEntry(e);
    end;
    indexSpans;
    if frameCount = 0 then fail('no usable RAM');
    wordCount := (frameCount + 31) div 32;
    bytes := (uint64(wordCount) * 8 + FRAME_SIZE - 1) and not uint64(FRAME_SIZE - 1);
    mapBitmaps(info, bytes);
    eligible := PUInt32(BITMAP_BASE);
    used := eligible + wordCount;
    zero(eligible, bytes);
    freeFrames := 0;
    e := Pmemory_map_t(mapStart);
    while PtrUInt(e) < mapEnd do begin
        if e^.mtype = 1 then setAvailable(e^.base_addr, e^.length, true);
        e := nextEntry(e);
    end;
    e := Pmemory_map_t(mapStart);
    while PtrUInt(e) < mapEnd do begin
        if e^.mtype <> 1 then setAvailable(e^.base_addr, e^.length, false);
        e := nextEntry(e);
    end;
    totalFrames := freeFrames;
    bootRanges(info, 0, 0);
    reserveBitmapTable(PUInt64(PtrUInt(pageRoot and TABLE_ADDRESS))[(BITMAP_BASE shr 39) and 511] and TABLE_ADDRESS, 3);
    lowHint := 0;
    highHint := lowFrames;
    field('PMM_FREE_FRAMES', freeFrames);
    field('PMM_MANAGED_LIMIT', spans[spanCount - 1].limit * FRAME_SIZE);
    field('PMM_BITMAP_VA', BITMAP_BASE);
end;

function allocateBetween(first, last: uint64; var hint: uint64): uint64;
var
    saved: PtrUInt;
    start, finish, idx: uint64;
    pass, bits, mask, bit: uint32;
begin
    allocateBetween := 0;
    saved := lockIRQ;
    if last > frameCount then last := frameCount;
    if (first < last) and (hint <> High(uint64)) then begin
        start := hint;
        if (start < first) or (start >= last) then start := first;
        finish := last;
        for pass := 0 to 1 do begin
            idx := start;
            while idx < finish do begin
                bits := eligible[idx shr 5] and not used[idx shr 5];
                bits := bits and ($FFFFFFFF shl (idx and 31));
                if bits <> 0 then begin
                    bit := 0;
                    while (bits and (uint32(1) shl bit)) = 0 do inc(bit);
                    idx := (idx and not uint64(31)) + bit;
                    if idx >= finish then break;
                    mask := uint32(1) shl bit;
                    used[idx shr 5] := used[idx shr 5] or mask;
                    dec(freeFrames);
                    hint := idx + 1;
                    allocateBetween := physicalFrame(idx) * FRAME_SIZE;
                    unlockIRQ(saved);
                    exit;
                end;
                idx := (idx and not uint64(31)) + 32;
            end;
            finish := start;
            start := first;
        end;
        hint := High(uint64); { exhausted until a frame in this range is freed }
    end;
    unlockIRQ(saved);
end;

function alloc_page(lowOnly: boolean): uint64;
begin
    if not lowOnly then begin
        alloc_page := alloc_high;
        if alloc_page <> 0 then exit;
    end;
    alloc_page := allocateBetween(0, lowFrames, lowHint);
end;

function findLowRun(first, limit, pages: uint32): uint32;
var i, run, bits, span: uint32;
begin
    findLowRun := High(uint32);
    if first >= limit then exit;
    span := spanForSlot(first);
    run := 0;
    i := first;
    while i < limit do begin
        while (span + 1 < spanCount) and (spans[span + 1].slot <= i) do begin
            inc(span);
            run := 0;
        end;
        bits := eligible[i shr 5] and not used[i shr 5];
        if bits = 0 then begin
            i := (i and not uint32(31)) + 32;
            run := 0;
            continue;
        end;
        if (bits and (uint32(1) shl (i and 31))) <> 0 then inc(run)
        else run := 0;
        inc(i);
        if run = pages then begin
            findLowRun := i - pages;
            exit;
        end;
    end;
end;

{ A DMA32 staging run is owned until the transfer retires. The second search
  includes runs straddling the hint; neither search crosses the DMA ceiling. }
function alloc_low_run(pages: uint32): uint64;
var saved: PtrUInt;
    i, start, limit, first, endOfPrefix: uint32;
begin
    alloc_low_run := 0;
    if pages = 1 then begin
        alloc_low_run := alloc_page(true);
        exit;
    end;
    limit := lowFrames;
    if (pages = 0) or (pages > limit) then exit;
    saved := lockIRQ;
    first := 0;
    if lowHint < limit then first := lowHint;
    start := findLowRun(first, limit, pages);
    if (start = High(uint32)) and (first > 0) then begin
        endOfPrefix := first + pages - 1;
        if endOfPrefix > limit then endOfPrefix := limit;
        start := findLowRun(0, endOfPrefix, pages);
    end;
    if start <> High(uint32) then begin
        for i := start to start + pages - 1 do
            used[i shr 5] := used[i shr 5] or (uint32(1) shl (i and 31));
        dec(freeFrames, pages);
        lowHint := start + pages;
        alloc_low_run := physicalFrame(start) * FRAME_SIZE;
    end;
    unlockIRQ(saved);
end;

function alloc_high: uint64;
begin
    alloc_high := allocateBetween(lowFrames, frameCount, highHint);
end;

function free_page(address: uint64): boolean;
var
    idx: uint64;
    mask: uint32;
    saved: PtrUInt;
begin
    free_page := false;
    if (address and (FRAME_SIZE - 1) <> 0) or (address >= physicalLimit) then exit;
    saved := lockIRQ;
    idx := slotAt(address div FRAME_SIZE);
    if (idx = frameCount) or (physicalFrame(idx) <> address div FRAME_SIZE) then begin
        unlockIRQ(saved);
        exit;
    end;
    mask := uint32(1) shl (idx and 31);
    if ((eligible[idx shr 5] and used[idx shr 5]) and mask) <> 0 then begin
        used[idx shr 5] := used[idx shr 5] and not mask;
        inc(freeFrames);
        if idx < lowFrames then begin
            if idx < lowHint then lowHint := idx;
        end else if idx < highHint then highHint := idx;
        free_page := true;
    end;
    unlockIRQ(saved);
end;

function reserve_range(address, bytes: uint64): boolean;
var
    first, last, i: uint64;
    saved: PtrUInt;
begin
    reserve_range := false;
    if (bytes = 0) or (address >= physicalLimit) or (bytes > physicalLimit - address) then exit;
    first := slotAt(address div FRAME_SIZE);
    last := slotAt((address + bytes + FRAME_SIZE - 1) div FRAME_SIZE);
    saved := lockIRQ;
    if first < last then for i := first to last - 1 do
        if (used[i shr 5] and (uint32(1) shl (i and 31))) <> 0 then begin
            unlockIRQ(saved);
            exit;
        end;
    setAvailable(address, bytes, false);
    reserve_range := true;
    unlockIRQ(saved);
end;

function free_count: uint64;
begin
    free_count := freeFrames;
end;

function total_count: uint64;
begin
    total_count := totalFrames;
end;

{$ifdef UNIT_TESTS}
{ Exercise the real PMM on a private bitmap with interrupts masked. Only
  metadata is accessed; fixture frame addresses never enter a page table. }
function testSparseFrames: boolean;
const
    boundary = uint64(64) shl 30;
    distant = uint64(1) shl 46;
var
    localSpans: array[0..3] of TSpan;
    localEligible, localUsed: uint32;
    saved: PtrUInt;
    priorSpans: PSpan;
    priorCount: uint32;
    priorEligible, priorUsed: PUInt32;
    priorLimit, priorFrames, priorLow, priorFree, priorLowHint, priorHighHint: uint64;
    a, b, c, fallback, tableFrame, next: uint64;
    info: multiboot_info_t;
begin
    saved := lockIRQ;
    priorSpans := spans;
    priorCount := spanCount;
    priorEligible := eligible;
    priorUsed := used;
    priorLimit := physicalLimit;
    priorFrames := frameCount;
    priorLow := lowFrames;
    priorFree := freeFrames;
    priorLowHint := lowHint;
    priorHighHint := highHint;
    spans := @localSpans[0];
    spanCount := 0;
    physicalLimit := distant * 2;
    addSpan(distant, FRAME_SIZE);
    addSpan(boundary, FRAME_SIZE * 2);
    addSpan(boundary - FRAME_SIZE, FRAME_SIZE * 2);
    addSpan($1000000, FRAME_SIZE);
    addSpan($2000000, FRAME_SIZE);
    indexSpans;
    eligible := @localEligible;
    used := @localUsed;
    localEligible := 0;
    localUsed := 0;
    freeFrames := 0;
    lowHint := 0;
    highHint := lowFrames;
    setAvailable(0, physicalLimit, true);
    zero(@info, sizeof(info));
    info.flags := 1 shl 12;
    { The final byte of one frame and a pitch * height of exactly 4 GiB
      exercise outward rounding and 64-bit length arithmetic together. }
    info.framebuffer_addr := boundary - 1;
    info.framebuffer_pitch := $80000000;
    info.framebuffer_height := 2;
    next := 0;
    excludeFramebuffer(@info, 0, 0, next);
    a := alloc_high;
    testSparseFrames := (a = distant) and (alloc_high = 0) and (freeFrames = 2);
    if a <> 0 then free_page(a);
    setAvailable(0, physicalLimit, true);
    highHint := lowFrames;
    testSparseFrames := testSparseFrames and (frameCount = 6) and (alloc_low_run(2) = 0)
        and reserve_range(boundary + FRAME_SIZE + 1, 1);
    a := alloc_page(false);
    b := alloc_page(false);
    c := alloc_high;
    fallback := alloc_page(false);
    tableFrame := alloc_page(true);
    testSparseFrames := testSparseFrames and (a = boundary - FRAME_SIZE)
        and (b = boundary) and (c = distant) and (alloc_high = 0)
        and (fallback = $1000000) and (tableFrame = $2000000)
        and free_page(fallback) and free_page(tableFrame)
        and not reserve_range(b, 1) and not free_page(distant - FRAME_SIZE)
        and free_page(b) and (alloc_page(false) = b) and free_page(a)
        and free_page(b) and free_page(c) and (freeFrames = 5);
    spans := priorSpans;
    spanCount := priorCount;
    eligible := priorEligible;
    used := priorUsed;
    physicalLimit := priorLimit;
    frameCount := priorFrames;
    lowFrames := priorLow;
    freeFrames := priorFree;
    lowHint := priorLowHint;
    highHint := priorHighHint;
    unlockIRQ(saved);
end;

function testBootModuleGap: boolean;
type
    PFixture = ^TFixture;
    TFixture = record
        info: multiboot_info_t;
        map: array[0..1] of memory_map_t;
        modules: array[0..1] of module_t;
    end;
var
    fixture: PFixture;
    base: uint32;
    cursor, length: uint64;
    name: array[0..1] of char;
begin
    testBootModuleGap := false;
    fixture := PFixture(PtrUInt(alloc_page(true)));
    if fixture = nil then exit;
    zero(fixture, sizeof(TFixture));
    base := $E0000000;
    if (PtrUInt(fixture) >= base) and (PtrUInt(fixture) < base + 8 * FRAME_SIZE) then
        base := $D0000000;
    fixture^.info.flags := (1 shl 3) or (1 shl 6);
    fixture^.info.mmap_addr := PtrUInt(@fixture^.map[0]);
    fixture^.info.mmap_length := sizeof(fixture^.map);
    fixture^.info.mods_addr := PtrUInt(@fixture^.modules[0]);
    fixture^.info.mods_count := 2;
    fixture^.map[0].size := sizeof(memory_map_t) - 4;
    fixture^.map[0].mtype := 1;
    fixture^.map[0].base_addr := base;
    fixture^.map[0].length := 8 * FRAME_SIZE;
    fixture^.map[1].size := sizeof(memory_map_t) - 4;
    fixture^.map[1].mtype := 2;
    fixture^.map[1].base_addr := base + 2 * FRAME_SIZE;
    fixture^.map[1].length := 1;
    fixture^.modules[0].mod_start := base + 7 * FRAME_SIZE;
    fixture^.modules[0].mod_end := base + 8 * FRAME_SIZE;
    fixture^.modules[1].mod_start := base + 1;
    fixture^.modules[1].mod_end := base + FRAME_SIZE + 1;
    testBootModuleGap := (metadataAddress(@fixture^.info, 4 * FRAME_SIZE) = base + 3 * FRAME_SIZE)
        and (metadataAddress(@fixture^.info, 5 * FRAME_SIZE) = 0);
    { An unaligned one-row framebuffer occupies the first two pages of the gap. }
    fixture^.info.flags := fixture^.info.flags or (1 shl 12);
    fixture^.info.framebuffer_addr := base + 3 * FRAME_SIZE + 1;
    fixture^.info.framebuffer_pitch := FRAME_SIZE;
    fixture^.info.framebuffer_height := 1;
    testBootModuleGap := testBootModuleGap and
        (metadataAddress(@fixture^.info, 2 * FRAME_SIZE) = base + 5 * FRAME_SIZE);
    { The remaining two-page hole cannot hold a three-page bitmap. The
      bootstrap iterator must return the available run instead of failing. }
    cursor := base;
    length := 4 * FRAME_SIZE;
    testBootModuleGap := testBootModuleGap and
        (takeRun(@fixture^.info, cursor, base + 8 * FRAME_SIZE, length) = base + 5 * FRAME_SIZE)
        and (length = 2 * FRAME_SIZE);
    name[0] := 'x'; name[1] := #0;
    testBootModuleGap := testBootModuleGap and
        (bootStringBytes(PtrUInt(@name[0]), PtrUInt(@name[0]) + 2) = 2) and
        (bootStringBytes(PtrUInt(@name[0]), PtrUInt(@name[0]) + 1) = 0);
    if not free_page(PtrUInt(fixture)) then fail('module gap fixture release');
end;
{$endif}

procedure UnitTest(info: Pmultiboot_info_t);
var
    before, a, b: uint64;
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
    end;
begin
    passed := 0;
    failed := 0;
    before := free_count;
    a := alloc_page(true);
    b := alloc_page(true);
    Assert((a <> 0) and (b <> 0) and (a <> b) and (bootRanges(info, a, FRAME_SIZE) = a) and
        (bootRanges(info, b, FRAME_SIZE) = b), 'PMM unique usable frames exclude boot reservations');
    Assert(not free_page(0) and not free_page(a + 1), 'PMM rejects reserved/unaligned frees');
    Assert(free_page(a) and free_page(b), 'PMM releases owned frames');
    Assert(not free_page(a), 'PMM rejects double free');
    Assert(free_count = before, 'PMM free-frame accounting restored');
    field('PMM_TESTS_FAILED', failed);
    if failed <> 0 then bootstrap_halt;
end;
end.
