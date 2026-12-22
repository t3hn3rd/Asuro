unit ash.history;

interface

uses
    ash.memory;

const
    HISTORY_LIMIT = 128;
    HISTORY_BYTES = 64 * 1024;

type
    PAshHistoryEntry = ^TAshHistoryEntry;
    TAshHistoryEntry = record
        Id          : sint64;
        CommandLine : PChar;
        Completed   : Boolean;
    end;
    PAshHistoryEntries = ^TAshHistoryEntries;
    TAshHistoryEntries = array[0..HISTORY_LIMIT - 1] of TAshHistoryEntry;
    TAshHistory = record
        Entries : PAshHistoryEntries;
        Head    : uint32;
        Count   : uint32;
        Bytes   : uint32;
        NextId  : sint64;
    end;

procedure InitHistory(var history : TAshHistory);
procedure FreeHistory(var arena : TAshArena; var history : TAshHistory);
procedure SaveHistory(var arena : TAshArena; var history : TAshHistory; line : PChar; length : uint32; completed : Boolean);
function HistoryAt(var history : TAshHistory; index : uint32) : PAshHistoryEntry;
procedure RemoveHistoryAt(var arena : TAshArena; var history : TAshHistory; index : uint32);

implementation

uses
    ash.strings;

procedure InitHistory(var history : TAshHistory);
begin
    history.Entries := nil;
    history.Head := 0;
    history.Count := 0;
    history.Bytes := 0;
    history.NextId := 1;
end;

function HistoryAt(var history : TAshHistory; index : uint32) : PAshHistoryEntry;
begin
    HistoryAt := nil;
    if (history.Entries = nil) or (index >= history.Count) then exit;
    HistoryAt := @history.Entries^[(history.Head + HISTORY_LIMIT - history.Count + index) mod HISTORY_LIMIT];
end;

procedure DropOldest(var arena : TAshArena; var history : TAshHistory);
var
    entry : PAshHistoryEntry;

begin
    entry := HistoryAt(history, 0);
    if entry = nil then exit;
    dec(history.Bytes, TextLength(entry^.CommandLine) + 1);
    ArenaFree(arena, entry^.CommandLine);
    entry^.CommandLine := nil;
    dec(history.Count);
end;

procedure FreeHistory(var arena : TAshArena; var history : TAshHistory);
begin
    while history.Count > 0 do DropOldest(arena, history);
    ArenaFree(arena, history.Entries);
    InitHistory(history);
end;

procedure RemoveHistoryAt(var arena : TAshArena; var history : TAshHistory; index : uint32);
var
    entry : PAshHistoryEntry;
    next  : PAshHistoryEntry;

begin
    entry := HistoryAt(history, index);
    if entry = nil then exit;
    dec(history.Bytes, TextLength(entry^.CommandLine) + 1);
    ArenaFree(arena, entry^.CommandLine);
    inc(index);
    while index < history.Count do begin
        next := HistoryAt(history, index);
        entry^ := next^;
        entry := next;
        inc(index);
    end;
    entry^.CommandLine := nil;
    history.Head := (history.Head + HISTORY_LIMIT - 1) mod HISTORY_LIMIT;
    dec(history.Count);
end;

procedure SaveHistory(var arena : TAshArena; var history : TAshHistory; line : PChar; length : uint32; completed : Boolean);
var
    index : uint32;
    text  : PChar;
    entry : PAshHistoryEntry;

begin
    if (line = nil) or (length >= HISTORY_BYTES) or (history.NextId = High(sint64)) then exit;
    index := 0;
    while (index < length) and (line[index] in [' ', #9]) do inc(index);
    if index = length then exit;
    if history.Entries = nil then begin
        history.Entries := PAshHistoryEntries(ArenaAlloc(arena, SizeOf(TAshHistoryEntries)));
        if history.Entries = nil then exit;
    end;
    while (history.Count = HISTORY_LIMIT) or (history.Bytes + length + 1 > HISTORY_BYTES) do
        DropOldest(arena, history);
    text := CopySpan(arena, line, length);
    while (text = nil) and (history.Count > 0) do begin
        DropOldest(arena, history);
        text := CopySpan(arena, line, length);
    end;
    if text = nil then exit;
    entry := @history.Entries^[history.Head];
    entry^.Id := history.NextId;
    entry^.CommandLine := text;
    entry^.Completed := completed;
    inc(history.NextId);
    history.Head := (history.Head + 1) mod HISTORY_LIMIT;
    inc(history.Count);
    inc(history.Bytes, length + 1);
end;

end.
