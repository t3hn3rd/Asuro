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

{
    Mapping policy extracted from memory.heap (Kieron Morris).

    @author(Aaron Hance <ah@aaronhance.me>)
}
unit arch.platform.memory;

interface
const MAX_HEAP_REGIONS = 256;
{$i ../../common/platform.memory.inc}

implementation
uses arch.platform.cpu, arch.x86.memory.virtual, arch.x86.memory.physical, arch.platform.diagnostics;

function allocateLowRun(pages: uint32): PtrUInt;
begin
    { i386 DMA uses the heap; it has no separate low-page pool. }
    allocateLowRun := 0;
end;

procedure releaseLowRun(address: PtrUInt; pages: uint32);
begin
    { allocateLowRun never returns an owned run on this target. }
end;

function allocateHeapPageLocked: PtrUInt;
var
    i: uint32;
begin
    allocateHeapPageLocked := 0;
    i := KERNEL_PAGE_NUMBER + 4;
    while i < 1024 do begin
        if arch.x86.memory.virtual.new_page(i) then begin
            allocateHeapPageLocked := i shl 22;
            exit;
        end;
        inc(i);
    end;
end;

function allocateLargeLocked(pages: uint32): PtrUInt;
var
    curr_page, i: uint16;
    miss: boolean;
begin
    allocateLargeLocked := 0;
    if (pages = 0) or (pages > MAX_HEAP_REGIONS) then exit;
    curr_page := 5;
    while uint32(curr_page) + pages - 1 < KERNEL_PAGE_NUMBER do begin
        miss := false;
        for i := 0 to pages - 1 do begin
            if not page_mappable(curr_page + i) then begin
                miss := true;
                curr_page := curr_page + i;
                break;
            end;
        end;
        if not miss then begin
            i := 0;
            while i < pages do begin
                if not arch.x86.memory.virtual.new_page(curr_page + i) then begin
                    while i > 0 do begin
                        dec(i);
                        arch.x86.memory.virtual.free_page(curr_page + i);
                    end;
                    exit;
                end;
                inc(i);
            end;
            allocateLargeLocked := uint32(curr_page) shl 22;
            exit;
        end;
        inc(curr_page);
    end;
end;

procedure releaseLocked(address: PtrUInt; pages: uint32);
var
    i: uint32;
    page_num: uint16;
begin
    if (pages = 0) or (pages > MAX_HEAP_REGIONS) then begin
        fatal('LMM', 'Invalid heap region release');
        exit;
    end;
    page_num := address shr 22;
    for i := 0 to pages - 1 do arch.x86.memory.virtual.free_page(page_num + uint16(i));
end;


function allocateHeapPage: PtrUInt;
var flags: PtrUInt;
begin
    flags := arch.platform.cpu.lock;
    allocateHeapPage := allocateHeapPageLocked;
    arch.platform.cpu.unlock(flags);
end;

function allocateLarge(pages: uint32): PtrUInt;
var flags: PtrUInt;
begin
    flags := arch.platform.cpu.lock;
    allocateLarge := allocateLargeLocked(pages);
    arch.platform.cpu.unlock(flags);
end;

procedure release(address: PtrUInt; pages: uint32);
var flags: PtrUInt;
begin
    flags := arch.platform.cpu.lock;
    releaseLocked(address, pages);
    arch.platform.cpu.unlock(flags);
end;

function identityReserve(address: PtrUInt): pointer;
var
    block: uint16;
begin
    block := address shr 22;
    force_alloc_block(block, 0);
    map_page(block, block);
    identityReserve := pointer(uint32(block) shl 22);
end;

function freePhysicalBytes: uint64;
begin
    freePhysicalBytes := uint64(pmm_free_blocks) * $400000;
end;

function totalPhysicalBytes: uint64;
begin
    totalPhysicalBytes := uint64(pmm_total_blocks) * $400000;
end;
function vtop(address: PtrUInt): uint64;
begin
    vtop := arch.x86.memory.virtual.vtop(address);
end;

function mapDevice(address: uint64; bytes: SizeUInt): pointer;
var
    page, last: uint32;
begin
    mapDevice := nil;
    if (bytes = 0) or (address > $FFFFFFFF) or (bytes - 1 > $FFFFFFFF - address) then exit;
    page := uint32(address) shr 22;
    last := uint32(address + bytes - 1) shr 22;
    while page <= last do begin
        identityReserve(page shl 22);
        inc(page);
    end;
    mapDevice := pointer(PtrUInt(address));
end;

end.
