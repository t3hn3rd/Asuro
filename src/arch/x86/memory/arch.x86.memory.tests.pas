unit arch.x86.memory.tests;

interface

procedure UnitTest;

implementation

uses
    arch.x86.memory.physical,
    arch.x86.memory.virtual,
    memory.heap,
    test.harness;

type
    TFrameList = array[0..1024] of uint32;
    PFrameList = ^TFrameList;

procedure test_frames(var context : TTestContext);
var
    frames     : PFrameList;
    count      : uint32;
    i          : uint32;
    address    : uint32;
    beforeFree : uint32;
    distinct   : boolean;
    released   : boolean;
    crossed    : boolean;

begin
    frames := PFrameList(kalloc(SizeOf(TFrameList)));
    test.harness.Assert(@context, frames <> nil, 'allocate frame test bookkeeping');
    if frames = nil then
        exit;

    beforeFree := pmm_free_blocks;
    count := 0;
    distinct := true;
    crossed := false;
    while count < 1025 do begin
        address := new_frame;
        if address = 0 then
            break;
        frames^[count] := address;
        if (address and $FFF) <> 0 then
            distinct := false;
        if (address shr 22) <> (frames^[0] shr 22) then
            crossed := true;
        for i := 0 to count do
            if (i <> count) and (frames^[i] = address) then
                distinct := false;
        inc(count);
    end;
    test.harness.Assert(@context, count = 1025, 'allocate more than one frame pool');
    test.harness.Assert(@context, distinct, 'physical frames are aligned and unique');
    test.harness.Assert(@context, crossed, 'allocation crosses a 4 MiB block boundary');
    if count <> 0 then begin
        address := frames^[0];
        test.harness.Assert(@context, not alloc_block(address shr 22, 0), 'whole block allocation excludes a live frame pool');
        test.harness.Assert(@context, not free_frame(address + 1), 'reject unaligned physical free');
        test.harness.Assert(@context, not free_frame(0), 'reject reserved physical frame');
    end;
    released := true;
    for i := 1 to count do
        if not free_frame(frames^[i - 1]) then
            released := false;
    test.harness.Assert(@context, released, 'release all allocated frames');
    if count <> 0 then
        test.harness.Assert(@context, not free_frame(frames^[0]), 'reject duplicate physical free');
    test.harness.Assert(@context, pmm_free_blocks = beforeFree, 'empty frame pools return to the whole block allocator');
    kfree(void(frames));
end;

procedure test_mappings(var context : TTestContext);
var
    page       : uint16;
    address    : uint32;
    first      : uint32;
    second     : uint32;
    translated : uint32;
    beforeFree : uint32;
    mapped     : boolean;
    found      : boolean;

begin
    test.harness.Assert(@context, not page_mappable(PAGE_TABLE_DIRECTORY_INDEX), 'recursive window is reserved');
    test.harness.Assert(@context, not new_small_page(PAGE_TABLE_WINDOW), 'reject mapping in recursive window');
    test.harness.Assert(@context, not map_page(PAGE_TABLE_DIRECTORY_INDEX, 0), 'reject large mapping in recursive window');
    page := 772;
    while page < PAGE_TABLE_DIRECTORY_INDEX do begin
        if page_mappable(page) then
            break;
        inc(page);
    end;
    test.harness.Assert(@context, page < PAGE_TABLE_DIRECTORY_INDEX, 'find an unused virtual directory entry');
    if page = PAGE_TABLE_DIRECTORY_INDEX then
        exit;
    address := uint32(page) shl 22;
    beforeFree := pmm_free_blocks;
    test.harness.Assert(@context, not new_small_page(address + 1), 'reject an unaligned virtual address');
    mapped := new_small_page(address);
    test.harness.Assert(@context, mapped, 'map first 4 KiB page');
    if not mapped then
        exit;
    mapped := new_small_page(address + SMALL_PAGE_SIZE);
    test.harness.Assert(@context, mapped, 'map second 4 KiB page in the same table');
    if not mapped then begin
        free_small_page(address);
        exit;
    end;

    found := try_vtop(address, first);
    test.harness.Assert(@context, found, 'translate first small page');
    found := try_vtop(address + SMALL_PAGE_SIZE, second);
    test.harness.Assert(@context, found, 'translate second small page');
    test.harness.Assert(@context, (first <> second) and (first <> 0) and (second <> 0), 'small mappings have distinct frames');
    found := try_vtop(address + 123, translated);
    test.harness.Assert(@context, found and (translated = first + 123), 'small translation preserves page offset');
    test.harness.Assert(@context, not try_vtop(address + 2 * SMALL_PAGE_SIZE, translated), 'adjacent unmapped page remains absent');
    test.harness.Assert(@context, not new_small_page(address), 'reject duplicate small mapping');
    test.harness.Assert(@context, not new_page(page), 'large allocation rejects a small page table');
    test.harness.Assert(@context, not map_page(page, 0), 'large mapping cannot replace a small page table');
    free_page(page);
    found := try_vtop(address, translated);
    test.harness.Assert(@context, found and (translated = first), 'large release preserves the first small mapping');
    if not found or (translated <> first) then begin
        free_small_page(address + SMALL_PAGE_SIZE);
        free_small_page(address);
        exit;
    end;
    found := try_vtop(address + SMALL_PAGE_SIZE, translated);
    test.harness.Assert(@context, found and (translated = second), 'large release preserves the second small mapping');
    if not found or (translated <> second) then begin
        free_small_page(address + SMALL_PAGE_SIZE);
        free_small_page(address);
        exit;
    end;
    test.harness.Assert(@context, PUint32(address)^ = 0, 'new small page is zeroed');
    PUint32(address)^ := $12345678;
    PUint32(address + SMALL_PAGE_SIZE)^ := $87654321;
    test.harness.Assert(@context, PUint32(address)^ = $12345678, 'first small page retains its own contents');
    test.harness.Assert(@context, PUint32(address + SMALL_PAGE_SIZE)^ = $87654321, 'second small page retains its own contents');

    test.harness.Assert(@context, free_small_page(address), 'release first small page');
    test.harness.Assert(@context, not try_vtop(address, translated), 'released small page is absent');
    found := try_vtop(address + SMALL_PAGE_SIZE, translated);
    test.harness.Assert(@context, found and (translated = second), 'remaining page survives release of its neighbour');
    test.harness.Assert(@context, free_small_page(address + SMALL_PAGE_SIZE), 'release last small page');
    test.harness.Assert(@context, page_mappable(page), 'empty page table is reclaimed');
    test.harness.Assert(@context, pmm_free_blocks = beforeFree, 'mapping releases backing frames and page table');

    mapped := new_page(page);
    test.harness.Assert(@context, mapped, 'legacy large page allocation reuses released directory entry');
    if mapped then begin
        found := try_vtop(address + $12345, translated);
        test.harness.Assert(@context, found and ((translated and $3FFFFF) = $12345), 'large page translation preserves offset');
        test.harness.Assert(@context, not new_small_page(address), 'small mapping cannot replace a large page');
        test.harness.Assert(@context, not free_small_page(address), 'small release cannot remove a large page');
        free_page(page);
        test.harness.Assert(@context, page_mappable(page), 'legacy large page release still works');
    end;
end;

procedure test_stacks(var context : TTestContext);
const
    RESERVE_SIZE = 8 * 1024 * 1024;
    INITIAL_SIZE = 16 * 1024;
var
    firstLimit  : PtrUInt;
    firstBase   : PtrUInt;
    firstTop    : PtrUInt;
    secondLimit : PtrUInt;
    secondBase  : PtrUInt;
    secondTop   : PtrUInt;
    reuseLimit  : PtrUInt;
    reuseBase   : PtrUInt;
    reuseTop    : PtrUInt;
    address     : PtrUInt;
    target      : PtrUInt;
    grown       : boolean;
    physical    : uint32;
    beforeFree  : uint32;
    allocated   : boolean;
    backed      : boolean;
    zeroed      : boolean;

begin
    beforeFree := pmm_free_blocks;
    test.harness.Assert(@context, not new_stack(RESERVE_SIZE, RESERVE_SIZE, firstLimit, firstBase, firstTop), 'initial backing cannot consume the permanent guard');
    test.harness.Assert(@context, (firstLimit = 0) and (firstBase = 0) and (firstTop = 0), 'failed stack allocation clears its outputs');
    allocated := new_stack(RESERVE_SIZE, INITIAL_SIZE, firstLimit, firstBase, firstTop);
    test.harness.Assert(@context, allocated, 'reserve first virtual stack');
    if not allocated then
        exit;

    test.harness.Assert(@context, (firstTop - firstLimit) = RESERVE_SIZE, 'stack reservation spans 8 MiB');
    test.harness.Assert(@context, firstTop <= uint32(STACK_RESERVATION_CEILING), 'stack reservation stays below the device mapping region');
    test.harness.Assert(@context, (firstTop - firstBase) = INITIAL_SIZE, 'initial committed stack spans 16 KiB');
    test.harness.Assert(@context, not try_vtop(firstLimit, physical), 'permanent bottom guard remains unmapped');
    test.harness.Assert(@context, not try_vtop(firstBase - SMALL_PAGE_SIZE, physical), 'page immediately below committed stack remains unmapped');
    test.harness.Assert(@context, not page_mappable(firstLimit shr 22), 'unbacked reservation excludes large allocation');
    test.harness.Assert(@context, not page_mappable(firstBase shr 22), 'backed reservation excludes large allocation');
    test.harness.Assert(@context, not new_page(firstLimit shr 22), 'large allocator cannot consume reserved directory entry');
    test.harness.Assert(@context, not map_page(firstLimit shr 22, 0), 'direct large mapping rejects reserved directory entry');
    test.harness.Assert(@context, not new_small_page(firstLimit), 'ordinary small allocation cannot map permanent guard');
    test.harness.Assert(@context, not new_small_page(firstBase - SMALL_PAGE_SIZE), 'ordinary small allocation cannot consume reserved stack growth space');
    test.harness.Assert(@context, not free_small_page(firstBase), 'ordinary small release cannot remove committed stack backing');
    free_page(firstLimit shr 22);
    test.harness.Assert(@context, not page_mappable(firstLimit shr 22), 'ordinary large release cannot remove reservation');

    backed := true;
    zeroed := true;
    address := firstBase;
    while address < firstTop do begin
        if not try_vtop(address, physical) then
            backed := false
        else if PUint32(address)^ <> 0 then
            zeroed := false;
        inc(address, SMALL_PAGE_SIZE);
    end;
    test.harness.Assert(@context, backed, 'all initial stack pages have physical backing');
    test.harness.Assert(@context, backed and zeroed, 'initial stack backing is zeroed');
    test.harness.Assert(@context, not grow_stack(firstLimit, firstBase, firstTop, firstLimit), 'stack growth cannot consume the permanent guard');
    test.harness.Assert(@context, not grow_stack(firstLimit, firstBase, firstTop, firstBase - 1), 'stack growth rejects unaligned targets');
    if backed then begin
        PUint32(firstBase)^ := $12345678;
        target := firstBase - 64 * 1024;
        grown := grow_stack(firstLimit, firstBase, firstTop, target);
        test.harness.Assert(@context, grown, 'commit a 64 KiB downward stack extension');
        if grown then begin
            test.harness.Assert(@context, PUint32(firstBase)^ = $12345678, 'growth preserves previously committed contents');
            address := target;
            backed := true;
            zeroed := true;
            while address < firstBase do begin
                if not try_vtop(address, physical) then
                    backed := false
                else if PUint32(address)^ <> 0 then
                    zeroed := false;
                inc(address, SMALL_PAGE_SIZE);
            end;
            test.harness.Assert(@context, backed and zeroed, 'extension is fully backed and zeroed');
            test.harness.Assert(@context, not try_vtop(target - SMALL_PAGE_SIZE, physical), 'space beneath extension remains unmapped');
            test.harness.Assert(@context, not try_vtop(firstLimit, physical), 'guard remains unmapped after growth');
            firstBase := target;
            target := firstLimit + $400000 - SMALL_PAGE_SIZE;
            grown := grow_stack(firstLimit, firstBase, firstTop, target);
            test.harness.Assert(@context, grown, 'growth can cross a directory entry boundary');
            if grown then begin
                test.harness.Assert(@context, try_vtop(target, physical), 'extension creates backing in the lower directory entry');
                test.harness.Assert(@context, not try_vtop(firstLimit, physical), 'guard remains absent across directory entry boundary');
                firstBase := target;
            end;
        end;
    end;
    test.harness.Assert(@context, not free_stack(firstLimit, firstLimit + $400000), 'partial reservation release is rejected');
    test.harness.Assert(@context, not free_stack(firstLimit + $400000, firstTop), 'release starting inside a reservation is rejected');

    allocated := new_stack(RESERVE_SIZE, INITIAL_SIZE, secondLimit, secondBase, secondTop);
    test.harness.Assert(@context, allocated, 'reserve second virtual stack');
    if allocated then begin
        test.harness.Assert(@context, (secondTop <= firstLimit) or (secondLimit >= firstTop), 'concurrent stack reservations do not overlap');
        test.harness.Assert(@context, secondTop <= uint32(STACK_RESERVATION_CEILING), 'second stack reservation stays below the device mapping region');
        test.harness.Assert(@context, free_stack(firstLimit, firstTop), 'release first stack reservation and backing');
        test.harness.Assert(@context, try_vtop(secondBase, physical), 'second stack backing survives first stack release');
        test.harness.Assert(@context, free_stack(secondLimit, secondTop), 'release second stack reservation and backing');
    end else
        test.harness.Assert(@context, free_stack(firstLimit, firstTop), 'release first stack after second allocation failure');
    test.harness.Assert(@context, not try_vtop(firstBase, physical), 'released stack backing is unmapped');
    test.harness.Assert(@context, page_mappable(firstLimit shr 22) and page_mappable((firstTop - SMALL_PAGE_SIZE) shr 22), 'released stack range is available for other mappings');
    test.harness.Assert(@context, not free_stack(firstLimit, firstTop), 'duplicate reservation release is rejected');
    allocated := new_stack(RESERVE_SIZE, INITIAL_SIZE, reuseLimit, reuseBase, reuseTop);
    test.harness.Assert(@context, allocated, 'allocate a stack after release');
    if allocated then begin
        test.harness.Assert(@context, reuseLimit = firstLimit, 'allocator reuses the highest available released reservation');
        test.harness.Assert(@context, free_stack(reuseLimit, reuseTop), 'release reused reservation');
    end;
    test.harness.Assert(@context, pmm_free_blocks = beforeFree, 'stack reservations release their physical frame pools');
    test.harness.Assert(@context, not pmm_operation_active and not vmm_operation_active, 'allocator operation guards are balanced');
end;

procedure UnitTest;
var
    context : TTestContext;

begin
    test.harness.Start(@context, 'arch.x86.memory.tests');
    test_frames(context);
    test_mappings(context);
    test_stacks(context);
    test.harness.Finish(@context);
end;

end.
