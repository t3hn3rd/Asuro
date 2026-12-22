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
	VMemoryManager - Virtual Memory Management.
	
	@author(Kieron Morris <kjm@kieronmorris.me>)
}

unit arch.x86.memory.virtual;

interface

uses
    boot.mgr,
    core.util,
    arch.x86.util,
    arch.x86.memory.physical,
    io.syslog,
    debug.tracer;

type
    PPageDirEntry = ^TPageDirEntry;
    TPageDirEntry = bitpacked record
        Present, 
        Writable, 
        UserMode, 
        WriteThrough,
        NotCacheable, 
        Accessed, 
        Reserved, 
        PageSize,
        GlobalPage: Boolean;
        Available: UBit3;
        Address: UBit20;
    end;

    TPageDirectory = Array[0..1023] of TPageDirEntry;
    PPageDirectory = ^TPageDirectory;

var
    KERNEL_PAGE_DIRECTORY : PPageDirectory;
    PageDirectory : PPageDirectory;

const
    SMALL_PAGE_SIZE = 4096;
    PAGE_TABLE_WINDOW = $FFC00000;
    PAGE_TABLE_DIRECTORY_INDEX = 1023;
    STACK_RESERVATION_CEILING = $E0000000;

procedure init;
function new_small_page(address : uint32) : boolean;
function free_small_page(address : uint32) : boolean;
function try_vtop(address : uint32; var physical : uint32) : boolean;
function new_stack(reserveSize : SizeUInt; initialSize : SizeUInt; var limit, base, top : PtrUInt) : boolean;
function free_stack(limit, top : PtrUInt) : boolean;
function grow_stack(limit, base, top, target : PtrUInt) : boolean;
function vmm_operation_active : boolean;
function new_page(page_number : uint16) : boolean;
function page_mappable(page_number : uint16) : boolean;
function map_page(page_number : uint16; block : uint16) : boolean;
function map_page_ex(page_number : uint16; block : uint16; PD : PPageDirectory) : boolean;
function new_page_at_address(address : uint32) : boolean;
procedure free_page(page_number : uint16);
procedure free_page_at_address(address : uint32);
function new_page_directory : uint32;
function new_kernel_mapped_page_directory : uint32;
function vtop(address : uint32) : uint32;
function map_page_user(page_number : uint16; block : uint16) : boolean;

implementation

uses
    memory.heap;

type
    TPageTable = array[0..1023] of uint32;
    PPageTable = ^TPageTable;

const
    ENTRY_PRESENT = $001;
    ENTRY_WRITABLE = $002;
    ENTRY_OWNED_TABLE = $200;
    ENTRY_STACK_RESERVED = $400;
    ENTRY_STACK_START = $800;
    ENTRY_STACK_MASK = ENTRY_STACK_RESERVED or ENTRY_STACK_START;
    LARGE_PAGE_SIZE = $400000;
    FRAME_MASK = $FFFFF000;

var
    OperationDepth : uint32;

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

function vmm_operation_active : boolean;
begin
    vmm_operation_active := OperationDepth <> 0;
end;

procedure invalidate(address : uint32);
begin
    asm
        mov eax, address
        invlpg [eax]
    end;
end;

function table_at(index : uint32) : PPageTable; inline;
begin
    table_at := PPageTable(uint32(PAGE_TABLE_WINDOW) + index * SMALL_PAGE_SIZE);
end;

function new_page_directory : uint32;
begin
     push_trace('arch.x86.memory.virtual.new_page_directory');
     new_page_directory:= uint32(kalloc(sizeof(TPageDirectory)));
     pop_trace;
end;

function new_kernel_mapped_page_directory : uint32;
var
    PD : PPageDirectory;
    i  : uint32;

begin
    push_trace('arch.x86.memory.virtual.new_kernel_mapped_page_directory');
    PD:= PPageDirectory(new_page_directory);
    for i:=KERNEL_PAGE_NUMBER to PAGE_TABLE_DIRECTORY_INDEX - 1 do begin
        PD^[i]:= KERNEL_PAGE_DIRECTORY^[i];
    end;
    PPageTable(PD)^[PAGE_TABLE_DIRECTORY_INDEX] := 0;
    new_kernel_mapped_page_directory:= uint32(PD);
    pop_trace;
end;

function load_current_page_directory : PPageDirectory;
var
    Directory : uint32;

begin
    push_trace('arch.x86.memory.virtual.load_current_page_directory');
    asm
        MOV EAX, CR3
        MOV Directory, EAX
    end;
    Directory:= Directory + KERNEL_VIRTUAL_BASE;
    load_current_page_directory:= PPageDirectory(Directory);
    pop_trace;
end;

procedure init;
var
    directoryPhysical : uint32;

begin
    push_trace('arch.x86.memory.virtual.init');
    io.syslog.logln('VMM','INIT BEGIN.');
    PageDirectory:= load_current_page_directory;
    KERNEL_PAGE_DIRECTORY:= PageDirectory;
    map_page(KERNEL_PAGE_NUMBER + 0, 0);
    map_page(KERNEL_PAGE_NUMBER + 1, 1);
    map_page(KERNEL_PAGE_NUMBER + 2, 2);
    map_page(KERNEL_PAGE_NUMBER + 3, 3);    
    directoryPhysical := uint32(PageDirectory) - KERNEL_VIRTUAL_BASE;
    PPageTable(PageDirectory)^[PAGE_TABLE_DIRECTORY_INDEX] := directoryPhysical or ENTRY_PRESENT or ENTRY_WRITABLE;
    asm
        mov eax, directoryPhysical
        mov cr3, eax
    end;
    io.syslog.logln('VMM','INIT END.');
    pop_trace;
end;

function map_page_ex(page_number : uint16; block : uint16; PD : PPageDirectory) : boolean;
var
    flags : uint32;
    addr  : UBit20;

begin
    map_page_ex := false;
    if (PD = nil) or (page_number >= PAGE_TABLE_DIRECTORY_INDEX) or (block >= 1024) then
        exit;
    flags := lock_memory;
    if (PPageTable(PD)^[page_number] and ENTRY_STACK_RESERVED) = 0 then begin
        if not (PD^[page_number].Present and not PD^[page_number].PageSize) then begin
            if PD^[page_number].Present or not PD^[page_number].Reserved then begin
                addr := block;
                PD^[page_number].Address := addr shl 10;
                PD^[page_number].PageSize := true;
                PD^[page_number].Writable := true;
                PD^[page_number].Present := true;
                map_page_ex := true;
            end;
        end;
    end;
    unlock_memory(flags);
end;

function map_page(page_number : uint16; block : uint16) : boolean;
var
    rldpd : uint32;
    flags : uint32;

begin
    flags := lock_memory;
    push_trace('arch.x86.memory.virtual.map_page');
    { Delegate to map_page_ex — no redundant direct PDE writes }
    map_page := map_page_ex(page_number, block, PageDirectory);
    { Reload CR3 to flush TLB }
    rldpd := uint32(PageDirectory) - KERNEL_VIRTUAL_BASE;
    asm
        mov eax, rldpd
        mov CR3, eax
    end;
    pop_trace;
    unlock_memory(flags);
end;

function try_vtop(address : uint32; var physical : uint32) : boolean;
var
    flags : uint32;
    index : uint32;
    entry : uint32;

begin
    try_vtop := false;
    physical := 0;
    if address >= uint32(PAGE_TABLE_WINDOW) then
        exit;
    flags := lock_memory;
    index := address shr 22;
    if PageDirectory^[index].Present then begin
        if PageDirectory^[index].PageSize then begin
            physical := (uint32(PageDirectory^[index].Address) shl 12) + (address and $3FFFFF);
            try_vtop := true;
        end else begin
            entry := table_at(index)^[(address shr 12) and 1023];
            if (entry and ENTRY_PRESENT) <> 0 then begin
                physical := (entry and FRAME_MASK) + (address and $FFF);
                try_vtop := true;
            end;
        end;
    end;
    unlock_memory(flags);
end;

function vtop(address : uint32) : uint32;
var
    physical : uint32;

begin
    if try_vtop(address, physical) then
        vtop := physical
    else
        vtop := 0;
end;

function new_small_page_locked(address : uint32; stackAccess : boolean) : boolean;
var
    index       : uint32;
    slot        : uint32;
    frame       : uint32;
    tableFrame  : uint32;
    entries     : PPageTable;
    i           : uint32;
    reservation : uint32;

begin
    new_small_page_locked := false;
    index := address shr 22;
    slot := (address shr 12) and 1023;
    entries := table_at(index);
    reservation := PPageTable(PageDirectory)^[index] and ENTRY_STACK_MASK;
    if stackAccess <> ((reservation and ENTRY_STACK_RESERVED) <> 0) then
        exit;
    if PageDirectory^[index].Present then begin
        if PageDirectory^[index].PageSize then
            exit;
        if (PPageTable(PageDirectory)^[index] and ENTRY_OWNED_TABLE) = 0 then
            exit;
        if entries^[slot] <> 0 then
            exit;
    end else if PageDirectory^[index].Reserved then
        exit;

    frame := arch.x86.memory.physical.new_frame;
    if frame = 0 then
        exit;
    if not PageDirectory^[index].Present then begin
        tableFrame := arch.x86.memory.physical.new_frame;
        if tableFrame = 0 then begin
            arch.x86.memory.physical.free_frame(frame);
            exit;
        end;
        PPageTable(PageDirectory)^[index] := tableFrame or ENTRY_PRESENT or ENTRY_WRITABLE or ENTRY_OWNED_TABLE or reservation;
        invalidate(uint32(entries));
        for i := 0 to 1023 do
            entries^[i] := 0;
    end;
    entries^[slot] := frame or ENTRY_PRESENT or ENTRY_WRITABLE;
    invalidate(address);
    for i := 0 to 1023 do
        PPageTable(address)^[i] := 0;
    new_small_page_locked := true;
end;

function new_small_page(address : uint32) : boolean;
var
    flags : uint32;

begin
    new_small_page := false;
    if ((address and $FFF) <> 0) or (address >= uint32(PAGE_TABLE_WINDOW)) then
        exit;
    flags := lock_memory;
    new_small_page := new_small_page_locked(address, false);
    unlock_memory(flags);
end;

function free_small_page_locked(address : uint32; stackAccess : boolean) : boolean;
var
    index       : uint32;
    slot        : uint32;
    frame       : uint32;
    tableFrame  : uint32;
    entries     : PPageTable;
    i           : uint32;
    reservation : uint32;

begin
    free_small_page_locked := false;
    index := address shr 22;
    reservation := PPageTable(PageDirectory)^[index] and ENTRY_STACK_MASK;
    if stackAccess <> ((reservation and ENTRY_STACK_RESERVED) <> 0) then
        exit;
    if not PageDirectory^[index].Present or PageDirectory^[index].PageSize then
        exit;
    if (PPageTable(PageDirectory)^[index] and ENTRY_OWNED_TABLE) = 0 then
        exit;
    entries := table_at(index);
    slot := (address shr 12) and 1023;
    if (entries^[slot] and ENTRY_PRESENT) = 0 then
        exit;
    frame := entries^[slot] and FRAME_MASK;
    entries^[slot] := 0;
    invalidate(address);
    if not arch.x86.memory.physical.free_frame(frame) then begin
        GPF;
        exit;
    end;
    free_small_page_locked := true;
    for i := 0 to 1023 do
        if entries^[i] <> 0 then
            exit;
    tableFrame := uint32(PageDirectory^[index].Address) shl 12;
    PPageTable(PageDirectory)^[index] := reservation;
    invalidate(uint32(entries));
    if not arch.x86.memory.physical.free_frame(tableFrame) then
        GPF;
end;

function free_small_page(address : uint32) : boolean;
var
    flags : uint32;

begin
    free_small_page := false;
    if ((address and $FFF) <> 0) or (address >= uint32(PAGE_TABLE_WINDOW)) then
        exit;
    flags := lock_memory;
    free_small_page := free_small_page_locked(address, false);
    unlock_memory(flags);
end;

{ Caller holds the VMM interrupt lock. Each reserved directory range
  has a start marker followed by zero or more continuation entries. }
function stack_range_valid(limit, top : PtrUInt) : boolean;
var
    first     : uint32;
    last      : uint32;
    index     : uint32;
    marker    : uint32;

begin
    stack_range_valid := false;
    if (limit < KERNEL_VIRTUAL_BASE) or (top > uint32(STACK_RESERVATION_CEILING)) or (top <= limit) then
        exit;
    if ((limit and (LARGE_PAGE_SIZE - 1)) <> 0) or ((top and (LARGE_PAGE_SIZE - 1)) <> 0) then
        exit;
    first := limit shr 22;
    last := (top shr 22) - 1;
    if (PPageTable(PageDirectory)^[first] and ENTRY_STACK_MASK) <> ENTRY_STACK_MASK then
        exit;
    for index := first to last do begin
        marker := PPageTable(PageDirectory)^[index] and ENTRY_STACK_MASK;
        if index = first then begin
            if marker <> ENTRY_STACK_MASK then
                exit;
        end else if marker <> ENTRY_STACK_RESERVED then
            exit;
        if PageDirectory^[index].Present then begin
            if PageDirectory^[index].PageSize then
                exit;
            if (PPageTable(PageDirectory)^[index] and ENTRY_OWNED_TABLE) = 0 then
                exit;
        end;
    end;
    if last + 1 < PAGE_TABLE_DIRECTORY_INDEX then
        if (PPageTable(PageDirectory)^[last + 1] and ENTRY_STACK_MASK) = ENTRY_STACK_RESERVED then
            exit;

    stack_range_valid := true;
end;

function release_stack_locked(limit, top : PtrUInt) : boolean;
var
    first   : uint32;
    last    : uint32;
    index   : uint32;
    slot    : uint32;
    address : uint32;
    entries : PPageTable;

begin
    release_stack_locked := false;
    if not stack_range_valid(limit, top) then
        exit;
    first := limit shr 22;
    last := (top shr 22) - 1;
    for index := first to last do begin
        entries := table_at(index);
        slot := 0;
        while PageDirectory^[index].Present and (slot < 1024) do begin
            if (entries^[slot] and ENTRY_PRESENT) <> 0 then begin
                address := (index shl 22) or (slot shl 12);
                if not free_small_page_locked(address, true) then begin
                    GPF;
                    exit;
                end;
            end;
            inc(slot);
        end;
        if PageDirectory^[index].Present then begin
            GPF;
            exit;
        end;
        PPageTable(PageDirectory)^[index] := 0;
    end;
    release_stack_locked := true;
end;

function free_stack(limit, top : PtrUInt) : boolean;
var
    flags : uint32;

begin
    flags := lock_memory;
    free_stack := release_stack_locked(limit, top);
    unlock_memory(flags);
end;

{ Commit a contiguous downward extension; undo only pages acquired here
  if any allocation fails. The reservation remains owned throughout. }
function commit_stack_locked(base, target : PtrUInt) : boolean;
var
    committed : PtrUInt;
    address   : PtrUInt;

begin
    commit_stack_locked := false;
    committed := base;
    while committed > target do begin
        address := committed - SMALL_PAGE_SIZE;
        if not new_small_page_locked(address, true) then begin
            while committed < base do begin
                if not free_small_page_locked(committed, true) then begin
                    GPF;
                    exit;
                end;
                inc(committed, SMALL_PAGE_SIZE);
            end;
            exit;
        end;
        committed := address;
    end;
    commit_stack_locked := true;
end;

function grow_stack_locked(limit, base, top, target : PtrUInt) : boolean;
var
    physical : uint32;

begin
    grow_stack_locked := false;
    if not stack_range_valid(limit, top) then
        exit;
    if (target < limit + SMALL_PAGE_SIZE) or (target >= base) or (base >= top) then
        exit;
    if ((target and (SMALL_PAGE_SIZE - 1)) <> 0) or ((base and (SMALL_PAGE_SIZE - 1)) <> 0) then
        exit;
    if not try_vtop(base, physical) then
        exit;
    grow_stack_locked := commit_stack_locked(base, target);
end;

function grow_stack(limit, base, top, target : PtrUInt) : boolean;
var
    flags : uint32;

begin
    flags := lock_memory;
    grow_stack := grow_stack_locked(limit, base, top, target);
    unlock_memory(flags);
end;

function new_stack_locked(reserveSize : SizeUInt; initialSize : SizeUInt; var limit, base, top : PtrUInt) : boolean;
var
    count     : uint32;
    run       : uint32;
    index     : uint32;
    first     : uint32;
    last      : uint32;

begin
    new_stack_locked := false;
    count := reserveSize shr 22;
    run := 0;
    first := 0;
    index := (uint32(STACK_RESERVATION_CEILING) shr 22) - 1;
    while index >= KERNEL_PAGE_NUMBER do begin
        if page_mappable(index) then begin
            inc(run);
            if run = count then begin
                first := index;
                break;
            end;
        end else
            run := 0;
        dec(index);
    end;
    if first = 0 then
        exit;

    last := first + count - 1;
    PPageTable(PageDirectory)^[first] := ENTRY_STACK_MASK;
    for index := first + 1 to last do
        PPageTable(PageDirectory)^[index] := ENTRY_STACK_RESERVED;
    limit := first shl 22;
    top := (last + 1) shl 22;
    base := top - initialSize;
    if not commit_stack_locked(top, base) then begin
        if not release_stack_locked(limit, top) then
            GPF;
        limit := 0;
        base := 0;
        top := 0;
        exit;
    end;
    new_stack_locked := true;
end;

function new_stack(reserveSize : SizeUInt; initialSize : SizeUInt; var limit, base, top : PtrUInt) : boolean;
var
    flags : uint32;

begin
    new_stack := false;
    limit := 0;
    base := 0;
    top := 0;
    if (reserveSize < LARGE_PAGE_SIZE) or ((reserveSize and (LARGE_PAGE_SIZE - 1)) <> 0) then
        exit;
    if (initialSize = 0) or ((initialSize and (SMALL_PAGE_SIZE - 1)) <> 0) then
        exit;
    if initialSize > reserveSize - SMALL_PAGE_SIZE then
        exit;
    flags := lock_memory;
    new_stack := new_stack_locked(reserveSize, initialSize, limit, base, top);
    unlock_memory(flags);
end;

function new_page(page_number : uint16) : boolean;
var
    block : uint16;
    flags : uint32;

begin
    if page_number >= PAGE_TABLE_DIRECTORY_INDEX then begin
        new_page := false;
        exit;
    end;
    flags := lock_memory;
    push_trace('arch.x86.memory.virtual.new_page');
    new_page := false;
    if page_mappable(page_number) then begin
        block := arch.x86.memory.physical.new_block(uint32(PageDirectory));
        if block = 0 then begin
            { OOM — PMM has no free blocks. Return false gracefully. }
            io.syslog.logln('VMM', 'ERROR: new_page failed — PMM OOM.');
        end else begin
            if map_page(page_number, block) then
                new_page := true
            else
                arch.x86.memory.physical.free_block(block, uint32(PageDirectory));
        end;
    end;
    pop_trace;
    unlock_memory(flags);
end;

function page_mappable(page_number : uint16) : boolean;
begin
    push_trace('arch.x86.memory.virtual.page_mappable');
    page_mappable := false;
    if page_number >= PAGE_TABLE_DIRECTORY_INDEX then begin
        pop_trace;
        exit;
    end;
    if (PPageTable(PageDirectory)^[page_number] and ENTRY_STACK_RESERVED) = 0 then
        if not PageDirectory^[page_number].Present and not PageDirectory^[page_number].Reserved then
            page_mappable := true;
    pop_trace;
end;

function new_page_at_address(address : uint32) : boolean;
var
    page_number : uint16;

begin
    push_trace('arch.x86.memory.virtual.new_page_at_address');
    page_number:= address SHR 22;
    new_page_at_address:= new_page(page_number);
    pop_trace;
end;

procedure free_page(page_number : uint16);
var
    block : uint16;
    vaddr : uint32;
    flags : uint32;

begin
    if page_number >= PAGE_TABLE_DIRECTORY_INDEX then
        exit;
    flags := lock_memory;
    push_trace('arch.x86.memory.virtual.free_page');
    if PageDirectory^[page_number].Present and PageDirectory^[page_number].PageSize then begin
        { Recover block index: Address stores (block SHL 10), so SHR 10 gives block }
        block := PageDirectory^[page_number].Address SHR 10;
        { Clear the PDE before invalidating }
        PPageTable(PageDirectory)^[page_number] := 0;
        { Invalidate TLB for this virtual address (invlpg needs a virtual addr) }
        vaddr := uint32(page_number) SHL 22;
        asm
            mov eax, vaddr
            invlpg [eax]
        end;
        { Return physical block to PMM }
        arch.x86.memory.physical.free_block(block, uint32(PageDirectory));
    end else if not PageDirectory^[page_number].Present then begin
        if (PPageTable(PageDirectory)^[page_number] and ENTRY_STACK_RESERVED) = 0 then
            GPF;
    end;
    pop_trace;
    unlock_memory(flags);
end;

procedure free_page_at_address(address : uint32);
var
    page_number : uint16;

begin
    push_trace('arch.x86.memory.virtual.free_page_at_address');
    page_number:= address SHR 22;
    free_page(page_number);
    pop_trace;
end;

function map_page_user(page_number : uint16; block : uint16) : boolean;
var
    rldpd : uint32;
    flags : uint32;

begin
    flags := lock_memory;
    push_trace('arch.x86.memory.virtual.map_page_user');
    { Map a page with User bit set (needed for V86 mode access) }
    if not map_page_ex(page_number, block, PageDirectory) then begin
        map_page_user := false;
        pop_trace;
        unlock_memory(flags);
        exit;
    end;
    map_page_user := true;
    PageDirectory^[page_number].UserMode := true;
    { Reload CR3 to flush TLB }
    rldpd := uint32(PageDirectory) - KERNEL_VIRTUAL_BASE;
    asm
        mov eax, rldpd
        mov CR3, eax
    end;
    pop_trace;
    unlock_memory(flags);
end;

initialization
    boot.mgr.registerBoot('arch.x86.memory.virtual', @init, 'Virtual Memory Manager', 'arch.x86.memory.physical');

end.
