unit ash.memory;

interface

const
    ASH_ALIGNMENT = 16;

type
    PAshArena = ^TAshArena;
    TAshArena = record
        Memory   : Pointer;
        Capacity : PtrUInt;
    end;

function InitArena(var arena : TAshArena; memory : Pointer; capacity : PtrUInt) : Boolean;
function ArenaAlloc(var arena : TAshArena; size : PtrUInt) : Pointer;
function ArenaFree(var arena : TAshArena; address : Pointer) : Boolean;

implementation

type
    PAshBlock = ^TAshBlock;
    TAshBlock = record
        Size : PtrUInt;
        Used : Boolean;
    end;

const
    HEADER_SIZE = ((SizeOf(TAshBlock) + ASH_ALIGNMENT - 1) div ASH_ALIGNMENT) * ASH_ALIGNMENT;

function BlockAt(var arena : TAshArena; offset : PtrUInt) : PAshBlock;
var
    block : PAshBlock;

begin
    BlockAt := nil;
    if (arena.Memory = nil) or (arena.Capacity < HEADER_SIZE) then exit;
    if (offset > arena.Capacity - HEADER_SIZE) or (offset mod ASH_ALIGNMENT <> 0) then exit;
    block := PAshBlock(PtrUInt(arena.Memory) + offset);
    if (block^.Size < ASH_ALIGNMENT) or (block^.Size mod ASH_ALIGNMENT <> 0) then exit;
    if block^.Size > arena.Capacity - offset - HEADER_SIZE then exit;
    BlockAt := block;
end;

function InitArena(var arena : TAshArena; memory : Pointer; capacity : PtrUInt) : Boolean;
var
    padding : PtrUInt;
    block   : PAshBlock;

begin
    InitArena := false;
    arena.Memory := nil;
    arena.Capacity := 0;
    if memory = nil then exit;
    if capacity > High(PtrUInt) - PtrUInt(memory) then exit;
    padding := (ASH_ALIGNMENT - (PtrUInt(memory) mod ASH_ALIGNMENT)) mod ASH_ALIGNMENT;
    if capacity <= padding then exit;
    capacity := ((capacity - padding) div ASH_ALIGNMENT) * ASH_ALIGNMENT;
    if capacity < HEADER_SIZE + ASH_ALIGNMENT then exit;
    arena.Memory := Pointer(PtrUInt(memory) + padding);
    arena.Capacity := capacity;
    block := PAshBlock(arena.Memory);
    block^.Size := capacity - HEADER_SIZE;
    block^.Used := false;
    InitArena := true;
end;

function ArenaAlloc(var arena : TAshArena; size : PtrUInt) : Pointer;
var
    offset : PtrUInt;
    block  : PAshBlock;
    tail   : PAshBlock;

begin
    ArenaAlloc := nil;
    if (size = 0) or (size > High(PtrUInt) - (ASH_ALIGNMENT - 1)) then exit;
    size := ((size + (ASH_ALIGNMENT - 1)) div ASH_ALIGNMENT) * ASH_ALIGNMENT;
    offset := 0;
    while offset < arena.Capacity do begin
        block := BlockAt(arena, offset);
        if block = nil then exit;
        if not block^.Used and (block^.Size >= size) then begin
            if block^.Size - size >= HEADER_SIZE + ASH_ALIGNMENT then begin
                tail := PAshBlock(PtrUInt(block) + HEADER_SIZE + size);
                tail^.Size := block^.Size - size - HEADER_SIZE;
                tail^.Used := false;
                block^.Size := size;
            end;
            block^.Used := true;
            exit(Pointer(PtrUInt(block) + HEADER_SIZE));
        end;
        inc(offset, HEADER_SIZE + block^.Size);
    end;
end;

function ArenaFree(var arena : TAshArena; address : Pointer) : Boolean;
var
    offset   : PtrUInt;
    block    : PAshBlock;
    previous : PAshBlock;
    next     : PAshBlock;

begin
    ArenaFree := false;
    if address = nil then exit(true);
    if arena.Memory = nil then exit;
    if PtrUInt(address) < PtrUInt(arena.Memory) then exit;
    if PtrUInt(address) - PtrUInt(arena.Memory) >= arena.Capacity then exit;
    if PtrUInt(address) mod ASH_ALIGNMENT <> 0 then exit;
    offset := 0;
    previous := nil;
    while offset < arena.Capacity do begin
        block := BlockAt(arena, offset);
        if block = nil then exit;
        if PtrUInt(address) = PtrUInt(block) + HEADER_SIZE then begin
            if not block^.Used then exit;
            inc(offset, HEADER_SIZE + block^.Size);
            if offset < arena.Capacity then begin
                next := BlockAt(arena, offset);
                if next = nil then exit;
                if not next^.Used then inc(block^.Size, HEADER_SIZE + next^.Size);
            end;
            block^.Used := false;
            if (previous <> nil) and not previous^.Used then inc(previous^.Size, HEADER_SIZE + block^.Size);
            exit(true);
        end;
        previous := block;
        inc(offset, HEADER_SIZE + block^.Size);
    end;
end;

end.
