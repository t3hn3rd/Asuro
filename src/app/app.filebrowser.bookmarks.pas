unit app.filebrowser.bookmarks;

interface

uses
    driver.storage.types;

const MAX_BOOKMARKS = 16;

type
    TBookmarks = record
        Count : uint32;
        Paths : array[0..MAX_BOOKMARKS - 1] of pchar;
    end;

procedure FreeBookmarks(var list : TBookmarks);
function EditBookmark(var list : TBookmarks; path : pchar; adding : boolean): TError;
procedure DefaultBookmarks(var list : TBookmarks);
function LoadBookmarks(var list : TBookmarks): TError;
function SaveBookmarks(var list : TBookmarks): TError;
procedure UnitTest;

implementation

uses
    driver.storage.vfs,
    driver.storage.vfs.types,
    core.strings,
    core.util,
    memory.heap,
    test.harness;

const
    BOOKMARK_DIR = '/cfg/asuro/files';
    BOOKMARK_KEY = '/cfg/asuro/files/bookmarks';

procedure FreeBookmarks(var list : TBookmarks);
begin
    while list.Count > 0 do begin
        dec(list.Count);
        kfree(void(list.Paths[list.Count]));
        list.Paths[list.Count] := nil;
    end;
end;

function EditBookmark(var list : TBookmarks; path : pchar; adding : boolean): TError;
var
    index : uint32;

begin
    if (path = nil) or (path^ <> '/') then exit(eInvalidPath);
    index := 0;
    while (index < list.Count) and not stringEquals(list.Paths[index], path) do inc(index);
    if adding then begin
        if index < list.Count then exit(eNone);
        if list.Count = MAX_BOOKMARKS then exit(eNoFreeSlot);
        list.Paths[index] := stringCopy(path);
        if list.Paths[index] = nil then exit(eOutOfMemory);
        inc(list.Count);
    end else if index < list.Count then begin
        kfree(void(list.Paths[index]));
        dec(list.Count);
        while index < list.Count do begin
            list.Paths[index] := list.Paths[index + 1];
            inc(index);
        end;
        list.Paths[index] := nil;
    end;
    EditBookmark := eNone;
end;

procedure DefaultBookmarks(var list : TBookmarks);
begin
    EditBookmark(list, '/', true);
    EditBookmark(list, '/sys', true);
    EditBookmark(list, '/boot', true);
end;

{ Paths are NUL-terminated so all legal path bytes survive, including newlines.
  A single NUL represents a saved empty list. }
function DecodeBookmarks(data : pchar; size : uint32; var list : TBookmarks): TError;
var
    first, last : uint32;
    status      : TError;

begin
    if (size = 1) and (data[0] = #0) then exit(eNone);
    first := 0;
    while first < size do begin
        last := first;
        while (last < size) and (data[last] <> #0) do inc(last);
        if (last = size) or (data[first] <> '/') then exit(eInvalidPath);
        status := EditBookmark(list, @data[first], true);
        if status <> eNone then exit(status);
        first := last + 1;
    end;
    DecodeBookmarks := eNone;
end;

function LoadBookmarks(var list : TBookmarks): TError;
var
    handle         : TFileHandle;
    status         : TError;
    data           : pchar;
    size, received : uint32;

begin
    handle := OpenFile(BOOKMARK_KEY, omRead, @status);
    if handle = 0 then begin
        if status <> eFileDoesNotExist then exit(status);
        DefaultBookmarks(list);
        exit(eNone);
    end;
    status := FileSizeFromHandle(handle, size);
    if status = eNone then begin
        if size = 0 then status := eInvalidPath
        else begin
            data := pchar(kalloc(size));
            if data = nil then status := eOutOfMemory
            else begin
                status := ReadFile(handle, 0, puint8(data), size, received);
                if (status = eNone) and (received <> size) then status := eIOError;
                if status = eNone then status := DecodeBookmarks(data, size, list);
                kfree(void(data));
            end;
        end;
    end;
    CloseFile(handle);
    if status <> eNone then FreeBookmarks(list);
    LoadBookmarks := status;
end;

function SaveBookmarks(var list : TBookmarks): TError;
var
    handle                               : TFileHandle;
    status                               : TError;
    size, index, length, offset, written : uint32;
    data                                 : pchar;

begin
    handle := OpenFile(BOOKMARK_KEY, omCreate, @status);
    if handle = 0 then begin
        CreateDirectory('/cfg/asuro', nil);
        CreateDirectory(BOOKMARK_DIR, nil);
        handle := OpenFile(BOOKMARK_KEY, omCreate, @status);
        if handle = 0 then exit(status);
    end;
    size := 0;
    index := 0;
    while index < list.Count do begin
        length := stringSize(list.Paths[index]);
        if length >= high(uint32) - size then begin
            CloseFile(handle);
            exit(eOutOfMemory);
        end;
        inc(size, length + 1);
        inc(index);
    end;
    if size = 0 then size := 1;
    data := pchar(kalloc(size));
    if data = nil then status := eOutOfMemory
    else begin
        data[0] := #0;
        index := 0;
        offset := 0;
        while index < list.Count do begin
            length := stringSize(list.Paths[index]) + 1;
            memcpy(uint32(list.Paths[index]), uint32(@data[offset]), length);
            inc(offset, length);
            inc(index);
        end;
        status := WriteFile(handle, 0, puint8(data), size, written);
        if (status = eNone) and (written <> size) then status := eIOError;
        kfree(void(data));
    end;
    CloseFile(handle);
    SaveBookmarks := status;
end;

procedure UnitTest;
var
    context : TTestContext;
    list    : TBookmarks;

begin
    test.harness.Start(@context, 'app.filebrowser.bookmarks');
    list.Count := 0;
    test.harness.Assert(@context, (DecodeBookmarks('/a'#0'/b'#10'c'#0, 8, list) = eNone)
        and (list.Count = 2) and stringEquals(list.Paths[1], '/b'#10'c'), 'restore ordered absolute paths including newline');
    EditBookmark(list, '/a', true);
    EditBookmark(list, '/a', false);
    test.harness.Assert(@context, (list.Count = 1) and stringEquals(list.Paths[0], '/b'#10'c'), 'duplicate pins and removal preserve order');
    FreeBookmarks(list);
    test.harness.Assert(@context, (DecodeBookmarks('', 1, list) = eNone) and (list.Count = 0), 'empty sidebar stays empty');
    test.harness.Assert(@context, DecodeBookmarks('/broken', 7, list) = eInvalidPath, 'reject unterminated saved path');
    test.harness.Finish(@context);
end;

end.
