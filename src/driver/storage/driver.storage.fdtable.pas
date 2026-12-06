//  Copyright 2021 Aaron Hance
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
    Driver->Storage->FDTable - Per-process file descriptor table.

    Each process owns a TFDTable (allocated on process create, freed on reap).
    File handles are 1-based indices into the table (0 = invalid).
    The VFS layer calls fd_alloc / fd_get / fd_close instead of touching
    a global OpenFiles array.

    @author(Aaron Hance <ah@aaronhance.me>)
}
unit driver.storage.fdtable;

interface

uses
    memory.heap,
    driver.storage.types,
    core.util,
    arch.x86.util;

const
    MAX_FDS = 64;

type
    PFileDescriptor = ^TFileDescriptor;
    TFileDescriptor = record
        InUse       : boolean;
        AsyncRefs   : uint32;      { in-flight async ops using this descriptor }
        Mount       : pointer;
        Volume      : PStorage_Volume;
        Directory   : pchar;       { directory path within the volume }
        FileName    : pchar;       { filename within that directory }
        VFSDir      : pchar;       { full VFS parent directory path, e.g. '/sys' }
        OpenMode    : uint8;       { TOpenMode ordinal — avoids VFS type dependency }
        DataSize    : uint32;      { cached file size in bytes (from fileSizeCallback) }
        DeviceOps   : pointer;     { PVFSDeviceOps — non-nil for device FDs }
        DeviceData  : pointer;     { opaque data passed to device callbacks }
        FSPrivate   : pointer;     { opaque FS-level per-file metadata (from openFileCallback) }
        FSCloseHook : pointer;     { procedure(pointer) — frees FSPrivate on close }
    end;

    PFDTable = ^TFDTable;
    TFDTable = record
        Reserved : set of 0..MAX_FDS-1;
        Entries : array[0..MAX_FDS-1] of TFileDescriptor;
    end;
    TFDClosingCallback = procedure(entry : PFileDescriptor);

procedure fd_set_closing_callback(callback : TFDClosingCallback);

{ Allocate and zero-initialise a new FD table on the heap.
  Called once per process at creation time.
  Returns nil on out-of-memory. }
function  fd_table_new : PFDTable;

{ Free all open descriptors in the table, then free the table itself.
  Called when a process is reaped. Safe to pass nil. }
procedure fd_table_free(table : PFDTable);

{ Find the first free slot in the table.
  Returns 1-based handle (1..MAX_FDS) on success, 0 if table is full. }
function  fd_alloc(table : PFDTable) : uint32;

{ Reserve a number while the provider initializes a file. }
function fd_reserve(table : PFDTable) : uint32;
procedure fd_finish_open(table : PFDTable; handle : uint32; success : Boolean);

{ Get a pointer to the descriptor for a 1-based handle.
  Returns nil if handle is out of range or the slot is not in use. }
function  fd_get(table : PFDTable; handle : uint32) : PFileDescriptor;
function  fd_begin_async(entry : PFileDescriptor) : boolean;
procedure fd_end_async(entry : PFileDescriptor);
function  fd_has_async(entry : PFileDescriptor) : boolean;

{ Close a single file descriptor: free its buffers and core.strings,
  mark the slot as not-in-use.
  Returns true if the handle was valid and open, false otherwise. }
function fd_close_status(table : PFDTable; handle : uint32) : TError;
function  fd_close(table : PFDTable; handle : uint32) : boolean;

{ Close ALL open file descriptors in the table.
  Used during process cleanup. }
function fd_table_has_async(table : PFDTable) : Boolean;
procedure fd_close_all(table : PFDTable);

{ Close all file descriptors in the table that reference a specific volume.
  Called when a volume is removed to prevent dangling pointers. }
procedure fd_close_for_volume(table : PFDTable; vol : PStorage_Volume; mount : pointer);

function currentFDTable : PFDTable;

implementation

uses proc.mgr;

function currentFDTable : PFDTable;
begin
    currentFDTable := nil;
    if proc.mgr.CurrentProcess <> nil then
        currentFDTable := PFDTable(proc.mgr.CurrentProcess^.FDTable);
end;


function fd_table_new : PFDTable;
var
    tbl : PFDTable;
begin
    tbl := PFDTable(kalloc(SizeOf(TFDTable)));
    if tbl <> nil then
        memset(uint32(tbl), 0, SizeOf(TFDTable));
    fd_table_new := tbl;
end;

type
    TFSPrivateClose = procedure(data : pointer);

var
    closingCallback : TFDClosingCallback;

procedure fd_set_closing_callback(callback : TFDClosingCallback);
begin
    closingCallback := callback;
end;

procedure releaseResources(entry : PFileDescriptor);
begin
    { Free FS-level per-file metadata first }
    if (entry^.FSPrivate <> nil) and (entry^.FSCloseHook <> nil) then
        TFSPrivateClose(entry^.FSCloseHook)(entry^.FSPrivate);
    entry^.FSPrivate := nil;
    entry^.FSCloseHook := nil;

    if entry^.Directory <> nil then begin
        kfree(void(entry^.Directory));
        entry^.Directory := nil;
    end;
    if entry^.FileName <> nil then begin
        kfree(void(entry^.FileName));
        entry^.FileName := nil;
    end;
    if entry^.VFSDir <> nil then begin
        kfree(void(entry^.VFSDir));
        entry^.VFSDir := nil;
    end;

    entry^.AsyncRefs := 0;
    entry^.DataSize := 0;
    entry^.DeviceOps := nil;
    entry^.DeviceData := nil;
    entry^.Volume := nil;
end;

function fd_free_entry(table : PFDTable; index : uint32) : TError;
var
    flags : uint32;
    entry : PFileDescriptor;
begin
    entry := @table^.Entries[index];
    asm
        pushfd
        cli
        pop flags
    end;
    if not entry^.InUse then fd_free_entry := eInvalidHandle
    else if entry^.AsyncRefs > 0 then fd_free_entry := eFileInUse
    else begin
        fd_free_entry := eNone;
        Include(table^.Reserved, index);
        entry^.InUse := false;
        if Assigned(closingCallback) then closingCallback(entry);
    end;
    asm
        push flags
        popfd
    end;
    if fd_free_entry <> eNone then exit;

    releaseResources(entry);
    asm
        pushfd
        cli
        pop flags
    end;
    Exclude(table^.Reserved, index);
    asm
        push flags
        popfd
    end;
end;

procedure fd_table_free(table : PFDTable);
begin
    if table = nil then exit;
    fd_close_all(table);
    kfree(puint32(table));
end;

function fd_alloc(table : PFDTable) : uint32;
var
    i : uint32;
begin
    fd_alloc := 0;
    if table = nil then exit;
    for i := 0 to MAX_FDS - 1 do begin
        if not table^.Entries[i].InUse and not (i in table^.Reserved) then begin
            fd_alloc := i + 1;  { 1-based }
            exit;
        end;
    end;
end;

function fd_reserve(table : PFDTable) : uint32;
var
    flags : uint32; handle : uint32;
begin
    flags := SaveAndDisableInterrupts;
    handle := fd_alloc(table);
    if handle <> 0 then Include(table^.Reserved, handle - 1);
    RestoreInterrupts(flags);
    fd_reserve := handle;
end;

procedure fd_finish_open(table : PFDTable; handle : uint32; success : Boolean);
var
    flags : uint32; entry : PFileDescriptor;
begin
    entry := @table^.Entries[handle - 1];
    if not success then releaseResources(entry);
    flags := SaveAndDisableInterrupts;
    entry^.InUse := success;
    Exclude(table^.Reserved, handle - 1);
    RestoreInterrupts(flags);
end;

function fd_get(table : PFDTable; handle : uint32) : PFileDescriptor;
begin
    fd_get := nil;
    if table = nil then exit;
    if (handle = 0) or (handle > MAX_FDS) then exit;
    if not table^.Entries[handle - 1].InUse then exit;
    fd_get := @table^.Entries[handle - 1];
end;

function fd_begin_async(entry : PFileDescriptor) : boolean;
var flags : uint32;
begin
    fd_begin_async := false;
    if entry = nil then exit;
    flags := SaveAndDisableInterrupts;
    if entry^.InUse then begin
        entry^.AsyncRefs := entry^.AsyncRefs + 1;
        fd_begin_async := true;
    end;
    RestoreInterrupts(flags);
end;

procedure fd_end_async(entry : PFileDescriptor);
var flags : uint32;
begin
    if entry = nil then exit;
    flags := SaveAndDisableInterrupts;
    if entry^.AsyncRefs > 0 then
        entry^.AsyncRefs := entry^.AsyncRefs - 1;
    RestoreInterrupts(flags);
end;

function fd_has_async(entry : PFileDescriptor) : boolean;
begin
    fd_has_async := false;
    if entry = nil then exit;
    fd_has_async := entry^.AsyncRefs > 0;
end;

function fd_close_status(table : PFDTable; handle : uint32) : TError;
begin
    if (table = nil) or (handle = 0) or (handle > MAX_FDS) then exit(eInvalidHandle);
    fd_close_status := fd_free_entry(table, handle - 1);
end;

function fd_close(table : PFDTable; handle : uint32) : boolean;
begin
    fd_close := fd_close_status(table, handle) = eNone;
end;

function fd_table_has_async(table : PFDTable) : Boolean;
var i : uint32;
begin
    fd_table_has_async := false;
    if table = nil then exit;
    for i := 0 to MAX_FDS - 1 do
        if table^.Entries[i].AsyncRefs <> 0 then exit(true);
end;

procedure fd_close_all(table : PFDTable);
var
    i : uint32;
begin
    if table = nil then exit;
    for i := 0 to MAX_FDS - 1 do begin
        if table^.Entries[i].InUse then
            fd_free_entry(table, i);
    end;
end;

procedure fd_close_for_volume(table : PFDTable; vol : PStorage_Volume; mount : pointer);
var
    i : uint32;
begin
    if table = nil then exit;
    if vol = nil then exit;
    for i := 0 to MAX_FDS - 1 do begin
        if table^.Entries[i].InUse and (table^.Entries[i].Volume = vol) and
           ((mount = nil) or (table^.Entries[i].Mount = mount)) then
            fd_free_entry(table, i);
    end;
end;

end.
