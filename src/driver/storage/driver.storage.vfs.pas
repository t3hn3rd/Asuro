//  Copyright 2021 Kieron Morris
//  Copyright 2026 Aaron Hance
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
    Driver->Storage->VFS - Virtual File System

    @author(Aaron Hance ah@aaronhance.me)
    @author(Kieron Morris kjm@kieronmorris.me)
}
unit driver.storage.vfs;

interface

uses
    boot.mgr,
    driver.storage.fdtable,
    core.ds.hashmap,
    core.ds.lists,
    memory.heap,
    driver.storage.types,
    core.strings,
    io.syslog,
    debug.tracer;

type
    TOpenMode       = (omRead, omWrite, omCreate, omReadWrite);
    TIsPathValid    = (pvInvalid, pvFile, pvDirectory);
    TRegError       = (pvUnknown, pvNotRegistered, pvRegistered, pvUnregistered);

    TFileHandle = uint32;

    TObjectType = (otVDIRECTORY, otDRIVE, otDEVICE, otVFILE, otMOUNT, otDIRECTORY, otFILE, otSYMLINK);
    TVFSMount = record
        Path       : pchar;
        ObjectType : TObjectType;
        Reference  : void;
    end;
    PVFSMount = ^TVFSMount;
    PVFSObject = ^TVFSObject;
    TVFSObject = record
        Parent     : PVFSObject;
        ObjectName : pchar;
        ObjectType : TObjectType;
        Reference  : void;
        FileSize   : uint32;
        Identity   : uint64;
    end;

    PDirectoryReadHeader = ^TDirectoryReadHeader;
    TDirectoryReadHeader = record
        NameLength   : uint32;
        Kind         : uint32;
        Size         : uint64;
        NextPosition : uint64;
        Flags        : uint32;
        Reserved     : uint32;
    end;

    PPHashMap = ^PHashMap;

    { Character/block device support — register virtual devices at VFS paths }
    TVFSDevReadFunc  = function(devData : pointer; offset : uint32; buffer : puint8; length : uint32) : uint32;
    TVFSDevWriteFunc = function(devData : pointer; offset : uint32; buffer : puint8; length : uint32) : uint32;
    TVFSDevSizeFunc  = function(devData : pointer) : uint32;

    PVFSDeviceOps = ^TVFSDeviceOps;
    TVFSDeviceOps = record
        Read  : TVFSDevReadFunc;
        Write : TVFSDevWriteFunc;
        Size  : TVFSDevSizeFunc;
    end;

    PVFSDevice = ^TVFSDevice;
    TVFSDevice = record
        Ops     : PVFSDeviceOps;
        DevData : pointer;
    end;

    { Watch/Notify — observe directory mutations }
    TVFSWatchEvent  = (weCreated, weDeleted, weRenamed, weModified);
    TVFSWatchCallback = procedure(event : TVFSWatchEvent; path : pchar; userdata : pointer);

procedure init();
Function OpenFile(Filename : pchar; OpenMode : TOpenMode; Error : PError) : TFileHandle;
function OpenDirectory(path : PChar; error : PError) : TFileHandle;
type
    TChangeWatch = record
        Handle : TFileHandle;
        Scope : TChangeScope;
        Revision : uint64;
    end;

function AwaitChanges(var watches : array of TChangeWatch; deadlineTicks : uint64;
                      var selected : sint32) : TError;
function GetChangeRevision(handle : TFileHandle; scope : TChangeScope; var revision : uint64) : TError;
function AwaitChange(handle : TFileHandle; scope : TChangeScope; var revision : uint64;
                     deadlineTicks : uint64) : TError;
function ChangeDeadlineAfter(milliseconds : uint32) : uint64;
procedure NotifyChange(source : Pointer);
function WriteFile(FileHandle : TFileHandle; Position : uint32; Buffer : puint8; Length : uint32) : uint32;
function ReadFile(FileHandle : TFileHandle; Position : uint32; Buffer : puint8; Length : uint32) : uint32;
function ReadFileEx(handle : TFileHandle; position : uint32; buffer : PUInt8; length : uint32; var transferred : uint32) : TError;
function WriteFileEx(handle : TFileHandle; position : uint32; buffer : PUInt8; length : uint32; var transferred : uint32) : TError;
function ReadFileCurrent(handle : TFileHandle; buffer : PUInt8; length : uint32; var transferred : uint32) : TError;
function WriteFileCurrent(handle : TFileHandle; buffer : PUInt8; length : uint32; var transferred : uint32) : TError;
function SeekFile(handle : TFileHandle; offset : sint64; origin : uint32; var position : uint64) : TError;
function TellFile(handle : TFileHandle; var position : uint64) : TError;
function GetObjectKind(handle : TFileHandle; var kind : uint32) : TError;
function GetLinkTarget(handle : TFileHandle; buffer : Pointer; capacity : uint32; var length : uint32) : TError;
function SetLinkTarget(handle : TFileHandle; data : Pointer; length : uint32) : TError;
function ClearFile(handle : TFileHandle) : TError;
function SetFileSize(handle : TFileHandle; size : uint64) : TError;
function FlushFile(handle : TFileHandle) : TError;
function PrepareFileReplacement(handle : TFileHandle) : TError;
function OpenObject(base : TFileHandle; path : PChar; access, options, disposition : uint32; var handle : TFileHandle) : TError;
function CreateObject(base : TFileHandle; path : PChar; kind, access, options, disposition : uint32; var handle : TFileHandle) : TError;
function DeleteObject(handle : TFileHandle) : TError;
function RenameObject(handle, base : TFileHandle; path : PChar; options : uint32) : TError;
function CloseFile(Filehandle : TFileHandle) : TError;
function DuplicateFile(handle : TFileHandle; var duplicateHandle : TFileHandle) : TError;

{ Async public API — return immediately, callback fires on completion.
  Callers (e.g. LVGL callbacks) must keep all buffers alive until the
  callback fires. }
procedure WriteFileAsync(FileHandle : TFileHandle; Position : uint32; Buffer : puint8; Length : uint32; BytesWritten : puint32; Callback : TIOCallback; CallbackData : pointer);
procedure ReadFileAsync(FileHandle : TFileHandle; Position : uint32; Buffer : puint8; Length : uint32; BytesRead : puint32; Callback : TIOCallback; CallbackData : pointer);
procedure OpenFileAsync(Filename : pchar; OpenMode : TOpenMode; var OutHandle : TFileHandle; Error : PError; Callback : TIOCallback; CallbackData : pointer);
procedure DeleteFileAsync(Path : pchar; Error : PError; Callback : TIOCallback; CallbackData : pointer);
procedure DeleteDirectoryAsync(Path : pchar; Error : PError; Callback : TIOCallback; CallbackData : pointer);
{ Async directory listing — callback fires when the snapshot PHashMap is ready.
  The caller must FreeDirectoryListing() the result when done.
  ResultMap^ is set before the callback fires. }
procedure GetDirectoryListingAsync(Path : pchar; ResultMap : PPHashMap; Callback : TIOCallback; CallbackData : pointer);
function FileSize(Filename : pchar; error : PError) : uint32;
function PathValid(Path : pchar) : TIsPathValid;
function ChangeDirectory(Path : pchar) : TIsPathValid;
{ Returns a heap-allocated copy of the current working directory.
  Caller must kfree() the returned pchar when done. }
function GetWorkingDirectory : pchar;
{ Releases a path returned by a VFS path allocation function. }
procedure FreePath(path : pchar);
{ Returns a heap-allocated absolute path. Caller must kfree(). }
function MakeAbsolutePathFrom(Path : pchar; BaseDir : pchar) : pchar;
function ResolvePathFrom(Path : pchar; BaseDir : pchar) : TIsPathValid;
{ Returns a caller-owned PHashMap snapshot. Caller must call FreeDirectoryListing(). }
function GetDirectoryListingFrom(Path : pchar; BaseDir : pchar) : PHashMap;
procedure FreeDirectoryListing(map : PHashMap);
function ChangeDirectoryFrom(Path : pchar; BaseDir : pchar; var NewDir : pchar) : TIsPathValid;
{ Returns a heap-allocated absolute path. Caller must kfree(). }
function MakeAbsolutePath(Path : PChar) : pchar;

{ File/Directory management }
function DeleteFile(Path : pchar; Error : PError) : TError;
function DeleteDirectory(Path : pchar; Error : PError) : TError;
function CreateDirectory(Path : pchar; Error : PError) : TError;
function RenameFile(OldPath : pchar; NewName : pchar; Error : PError) : TError;
function FileSizeFromHandle(Handle : TFileHandle) : uint32;
function GetFileSizeEx(handle : TFileHandle; var size : uint32) : TError;
function MountedFileContext(handle : TFileHandle; volume : PStorage_Volume) : Pointer;

{ Symlinks }
function CreateSymlink(LinkPath : pchar; TargetPath : pchar) : TError;

{ Register a device node at Path with the given ops table.
  Ops record is deep-copied. DevData pointer is stored as-is. }
function RegisterDevice(Path : pchar; Ops : PVFSDeviceOps; DevData : pointer) : TError;

function WatchDirectory(Path : pchar; Callback : TVFSWatchCallback; UserData : pointer) : uint32;
procedure UnwatchDirectory(WatchID : uint32);

{ Volume invalidation — must be called before freeing a volume.
  Closes all open FDs referencing the volume across all processes,
  evicts directory cache entries, and removes VFS mount points. }
function VolumeHasOpenHandles(vol : PStorage_Volume) : boolean;
function InvalidateVolume(vol : PStorage_Volume) : boolean;
function InvalidateMountedVolume(vol : PStorage_Volume; mountPath : PChar) : boolean;

{ VFS Functions }
function newVirtualDirectory(Path : pchar) : TError;
procedure RemoveVirtualTree(Path : pchar);

{ Volume Mount Functions }
function mountVolume(mountPath : pchar; volume : PStorage_Volume) : TRegError;
function mountDefaultVolume(volume : PStorage_Volume) : TError;
procedure auto_mount_volumes();
procedure UnitTest;

implementation

uses
    test.harness,
    driver.storage.fs.mgr,
    proc.mgr,
    proc.types,
    io.stdio,
    core.util,
    arch.x86.util,
    arch.x86.bda,
    arch.x86.isr.tmr0,
    driver.storage.vol.mgr,
    proc.virtual;

var
    mkdirExecutable, rmExecutable, rmdirExecutable, mountExecutable, umountExecutable : TVirtualExecutable;


{ ===================== Implementation constants ============================
  Gathered from watch, symlink, and cache subsystems.
  =========================================================================== }
const
    MAX_VFS_WATCHES   = 1024;
    MAX_SYMLINK_DEPTH = 8;    { maximum symlink hops during path resolution }
    DIR_CACHE_SLOTS   = 64;
    OBJECT_ACCESS_READ = 1;
    OBJECT_ACCESS_WRITE = 2;
    OBJECT_ACCESS_INFO = 4;
    OBJECT_ACCESS_WRITE_INFO = 8;
    OBJECT_ACCESS_DELETE = 16;
    OBJECT_ACCESS_RENAME = 32;
    OBJECT_ACCESS_ALL = 63;

{ ===================== Implementation types =================================
  Async-helper contexts, watch entries, directory-cache entries, and private
  pointer-to-pointer aliases.
  =========================================================================== }
type
    PChangeWait = ^TChangeWait;
    PPChangeWait = ^PChangeWait;
    TChangeWait = record
        Next : PChangeWait;
        Process : PProcessContext;
        Source : Pointer;
        Deadline : uint64;
        Closed : Boolean;
        TimedOut : Boolean;
    end;

    { GetDirectoryListingAsync context }
    TVFSDirAsyncCtx = record
        Path         : pchar;     { absolute path to list (freed by completion) }
        ResultMap    : PPHashMap;  { caller's pointer — written before callback }
        UserCallback : TIOCallback;
        UserData     : pointer;
    end;
    PVFSDirAsyncCtx = ^TVFSDirAsyncCtx;

    TVFSPathAsyncCtx = record
        Path         : pchar;
        ErrorPtr     : PError;
        IsDirectory  : boolean;
        UserCallback : TIOCallback;
        UserData     : pointer;
    end;
    PVFSPathAsyncCtx = ^TVFSPathAsyncCtx;

    TVFSWriteAsyncCtx = record
        FD           : PFileDescriptor;
        Position     : uint32;
        BytesWritten : uint32;
        BytesWrittenPtr : puint32;
        UserCallback : TIOCallback;
        UserData     : pointer;
    end;
    PVFSWriteAsyncCtx = ^TVFSWriteAsyncCtx;

    TVFSReadAsyncCtx = record
        FD           : PFileDescriptor;
        BytesReadPtr : puint32;
        UserCallback : TIOCallback;
        UserData     : pointer;
    end;
    PVFSReadAsyncCtx = ^TVFSReadAsyncCtx;

    TVFSSyncWaitCtx = record
        Done         : uint32;
        Error        : TError;
        BytesDone    : uint32;
        Process      : proc.types.PProcessContext;
        PinsProcess  : Boolean;
        Cursor       : PFileDescriptor;
        UserCallback : TIOCallback;
        UserData     : pointer;
    end;
    PVFSSyncWaitCtx = ^TVFSSyncWaitCtx;

    { Watch/Notify infrastructure }
    TVFSWatch = record
        Active     : boolean;
        Path       : pchar;      { absolute watched path }
        Callback   : TVFSWatchCallback;
        UserData   : pointer;
    end;
    PVFSWatch = ^TVFSWatch;

    { Directory Cache (LRU) }
    TVFSDirCacheEntry = record
        Active   : boolean;
        Volume   : PStorage_Volume;
        Path     : pchar;          { heap-allocated relative path key }
        Map      : PHashMap;       { deep-owned snapshot — freed on evict }
        Tick     : uint32;         { last-access tick for LRU eviction }
    end;

    PPStorage_Volume = ^PStorage_Volume;
    PPChar = ^pchar;

var
    Root              : PVFSObject;
    NextNamespaceIdentity : uint64;
    changeWaits       : PChangeWait;
    WatchTable        : array[0..MAX_VFS_WATCHES-1] of TVFSWatch;
    WatchInited       : boolean;
    DirCache          : array[0..DIR_CACHE_SLOTS-1] of TVFSDirCacheEntry;
    DirCacheTick      : uint32;
    DirCacheReady     : boolean;

procedure VFS_OnMutation(event : TVFSWatchEvent; dirPath : pchar; itemPath : pchar; vol : PStorage_Volume; relPath : pchar); forward;

{ Keep the saved EFLAGS in a Pascal local across critical sections. }
function LockVFS : uint32; forward;
procedure UnlockVFS(flags : uint32); forward;

procedure vfs_write_complete(error : TError; userdata : pointer);
var
    ctx : PVFSWriteAsyncCtx;
begin
    ctx := PVFSWriteAsyncCtx(userdata);
    if ctx = nil then exit;

    if (error = eNone) and (ctx^.FD <> nil) then begin
        if ctx^.Position + ctx^.BytesWritten > ctx^.FD^.DataSize then
            ctx^.FD^.DataSize := ctx^.Position + ctx^.BytesWritten;
        if (ctx^.FD^.Volume <> nil) and (ctx^.FD^.Volume^.device = nil) then
            VFS_OnMutation(weModified, ctx^.FD^.VFSDir, ctx^.FD^.VFSDir,
                           ctx^.FD^.Volume, ctx^.FD^.Directory);
    end;
    if ctx^.BytesWrittenPtr <> nil then
        ctx^.BytesWrittenPtr^ := ctx^.BytesWritten;

    if ctx^.FD <> nil then
        fd_end_async(ctx^.FD);
    if ctx^.UserCallback <> nil then
        ctx^.UserCallback(error, ctx^.UserData);
    kfree(void(ctx));
end;

procedure vfs_pathop_worker(pctx : proc.types.PProcessContext); forward;

procedure vfs_read_complete(error : TError; userdata : pointer);
var
    ctx : PVFSReadAsyncCtx;
begin
    ctx := PVFSReadAsyncCtx(userdata);
    if ctx = nil then exit;
    if ctx^.FD <> nil then
        fd_end_async(ctx^.FD);
    if ctx^.UserCallback <> nil then
        ctx^.UserCallback(error, ctx^.UserData);
    kfree(void(ctx));
end;

procedure vfs_sync_complete(error : TError; userdata : pointer);
var
    flags : uint32;
    ctx : PVFSSyncWaitCtx;
begin
    ctx := PVFSSyncWaitCtx(userdata);
    if ctx = nil then exit;
    flags := LockVFS;
    ctx^.Error := error;
    if ctx^.Cursor <> nil then begin
        inc(ctx^.Cursor^.Position, ctx^.BytesDone);
        ctx^.Cursor^.PositionBusy := false;
        fd_end_async(ctx^.Cursor);
        ctx^.Cursor := nil;
    end;
    puint32(@ctx^.Done)^ := 1;
    if ctx^.Process <> nil then begin
        if ctx^.PinsProcess then dec(ctx^.Process^.PendingStorageTransfers);
        if (ctx^.Process^.PendingMsg = smKill) and (ctx^.Process^.PendingStorageTransfers = 0) then
            ctx^.Process^.State := psFinished
        else if ctx^.Process^.State = psAwaiting then
            ctx^.Process^.State := psReady;
    end;
    UnlockVFS(flags);
end;

{ ===================== Watch/Notify infrastructure ========================= }

procedure InitWatchTable;
var
    i : uint32;
begin
    if WatchInited then exit;
    for i := 0 to MAX_VFS_WATCHES - 1 do begin
        WatchTable[i].Active   := false;
        WatchTable[i].Path     := nil;
        WatchTable[i].Callback := nil;
        WatchTable[i].UserData := nil;
    end;
    WatchInited := true;
end;

{ Fire all matching watch callbacks for a given directory path }
procedure FireWatchEvent(event : TVFSWatchEvent; dirPath : pchar; itemPath : pchar);
var
    i : uint32;
begin
    if not WatchInited then exit;
    for i := 0 to MAX_VFS_WATCHES - 1 do begin
        if WatchTable[i].Active and (WatchTable[i].Path <> nil)
           and StringEquals(WatchTable[i].Path, dirPath) then begin
            WatchTable[i].Callback(event, itemPath, WatchTable[i].UserData);
        end;
    end;
end;

{ Internal Functions }

{ ===================== Directory Cache (16-slot LRU) ======================= }

procedure DirCache_Init;
var
    i : uint32;
begin
    if DirCacheReady then exit;
    for i := 0 to DIR_CACHE_SLOTS - 1 do begin
        DirCache[i].Active := false;
        DirCache[i].Volume := nil;
        DirCache[i].Path   := nil;
        DirCache[i].Map    := nil;
        DirCache[i].Tick   := 0;
    end;
    DirCacheTick  := 0;
    DirCacheReady := true;
end;

{ Deep-copy a PHashMap directory listing (same layout as FreeDirectoryListing frees). }
function CloneDirectoryListing(src : PHashMap) : PHashMap;
var
    dst     : PHashMap;
    si      : uint32;
    srcItem : PHashItem;
    srcObj  : PVFSObject;
    dstObj  : PVFSObject;
begin
    CloneDirectoryListing := nil;
    if src = nil then exit;
    dst := core.ds.hashmap.new();
    for si := 0 to src^.Size - 1 do begin
        srcItem := src^.Table[si];
        while srcItem <> nil do begin
            srcObj := PVFSObject(srcItem^.Data);
            if srcObj <> nil then begin
                dstObj := PVFSObject(kalloc(sizeof(TVFSObject)));
                dstObj^.ObjectType := srcObj^.ObjectType;
                dstObj^.ObjectName := stringCopy(srcItem^.Key);
                dstObj^.Reference  := srcObj^.Reference;
                if (srcObj^.ObjectType = otSYMLINK) and (srcObj^.Reference <> nil) then
                    dstObj^.Reference := void(stringCopy(PChar(srcObj^.Reference)));
                dstObj^.Parent     := srcObj^.Parent;
                dstObj^.FileSize   := srcObj^.FileSize;
                core.ds.hashmap.add(dst, stringCopy(srcItem^.Key), void(dstObj));
            end;
            srcItem := srcItem^.Next;
        end;
    end;
    CloneDirectoryListing := dst;
end;

{ Lookup a cached directory listing. Returns a deep copy (caller owns) or nil on miss. }
function DirCache_Lookup(vol : PStorage_Volume; relPath : pchar) : PHashMap;
var
    i : uint32;
begin
    DirCache_Lookup := nil;
    if not DirCacheReady then exit;
    for i := 0 to DIR_CACHE_SLOTS - 1 do begin
        if DirCache[i].Active and (DirCache[i].Volume = vol)
           and StringEquals(DirCache[i].Path, relPath) then begin
            inc(DirCacheTick);
            DirCache[i].Tick := DirCacheTick;
            debug.tracer.push_trace('DirCache_Lookup.HIT');
            DirCache_Lookup := CloneDirectoryListing(DirCache[i].Map);
            exit;
        end;
    end;
    debug.tracer.push_trace('DirCache_Lookup.MISS');
end;

{ Evict a single cache entry, freeing its owned map. }
procedure DirCache_EvictSlot(idx : uint32);
begin
    if not DirCache[idx].Active then exit;
    if DirCache[idx].Path <> nil then begin
        kfree(void(DirCache[idx].Path));
        DirCache[idx].Path := nil;
    end;
    if DirCache[idx].Map <> nil then begin
        FreeDirectoryListing(DirCache[idx].Map);
        DirCache[idx].Map := nil;
    end;
    DirCache[idx].Active := false;
    DirCache[idx].Volume := nil;
    DirCache[idx].Tick   := 0;
end;

{ Store a directory listing in the cache. Takes a deep copy of map (caller still owns original). }
procedure DirCache_Store(vol : PStorage_Volume; relPath : pchar; map : PHashMap);
var
    i       : uint32;
    minTick : uint32;
    minIdx  : uint32;
begin
    if not DirCacheReady then exit;
    if map = nil then exit;

    { First pass: find an empty slot }
    for i := 0 to DIR_CACHE_SLOTS - 1 do begin
        if not DirCache[i].Active then begin
            inc(DirCacheTick);
            DirCache[i].Active := true;
            DirCache[i].Volume := vol;
            DirCache[i].Path   := stringCopy(relPath);
            DirCache[i].Map    := CloneDirectoryListing(map);
            DirCache[i].Tick   := DirCacheTick;
            debug.tracer.push_trace('DirCache_Store.NEW');
            exit;
        end;
    end;

    { All slots full — evict LRU (lowest Tick) }
    minTick := DirCache[0].Tick;
    minIdx  := 0;
    for i := 1 to DIR_CACHE_SLOTS - 1 do begin
        if DirCache[i].Tick < minTick then begin
            minTick := DirCache[i].Tick;
            minIdx  := i;
        end;
    end;

    DirCache_EvictSlot(minIdx);
    inc(DirCacheTick);
    DirCache[minIdx].Active := true;
    DirCache[minIdx].Volume := vol;
    DirCache[minIdx].Path   := stringCopy(relPath);
    DirCache[minIdx].Map    := CloneDirectoryListing(map);
    DirCache[minIdx].Tick   := DirCacheTick;
    debug.tracer.push_trace('DirCache_Store.EVICT');
end;

{ Invalidate all cache entries for a given volume whose path matches or is
  a prefix of dirPath. E.g. invalidating '/foo' also invalidates '/foo/bar'. }
procedure DirCache_Invalidate(vol : PStorage_Volume; dirPath : pchar);
var
    i : uint32;
begin
    if not DirCacheReady then exit;
    for i := 0 to DIR_CACHE_SLOTS - 1 do begin
        if DirCache[i].Active then begin
            { Match entries for the same volume where the cached path is a
              prefix of the invalidated path, or vice versa, or exact match.
              This ensures parent directories are also invalidated when a
              child is mutated. }
            if (vol = nil) or (DirCache[i].Volume = vol) then begin
                if (dirPath = nil)
                   or StringEquals(DirCache[i].Path, dirPath)
                   or StringContains(DirCache[i].Path, dirPath)
                   or StringContains(dirPath, DirCache[i].Path) then begin
                    debug.tracer.push_trace('DirCache_Invalidate.HIT');
                    DirCache_EvictSlot(i);
                end;
            end;
        end;
    end;
end;

{ ===================== Consolidated Mutation Hook =========================== }
{ Called on every VFS mutation. Invalidates directory cache, then fires
  watch notifications. All mutation call sites should use this instead of
  calling FireWatchEvent directly. }
procedure VFS_OnMutation(event : TVFSWatchEvent; dirPath : pchar; itemPath : pchar; vol : PStorage_Volume; relPath : pchar);
begin
    { Invalidate ALL cache entries for the volume.  relPath is a file-level
      path (e.g. 'test.txt') whose format differs from the directory-level
      keys stored in the cache (e.g. '/'), so targeted matching fails.
      Passing nil evicts every entry for the volume — safe and correct. }
    DirCache_Invalidate(vol, nil);
    { Fire watch callbacks }
    FireWatchEvent(event, dirPath, itemPath);
end;

{ =========================================================================== }

{ ===================== Volume Invalidation ================================= }
{ Called before a volume is freed. Closes all open FDs referencing the volume
  across every process, evicts directory cache entries, and removes VFS mount
  point(s) so no dangling pointers remain. }

{ Forward declarations }
function GetObjectFromPath(path : pchar) : PVFSObject; forward;
function GetObjectFromPathEx(path : pchar; var volRelPath : pchar) : PVFSObject; forward;
procedure FreeVFSObjTree(obj : PVFSObject); forward;

function volumeHasHandles(vol : PStorage_Volume; asyncOnly : boolean) : boolean;
var
    pCount  : uint32;
    pi      : uint32;
    fi      : uint32;
    pCtx    : proc.types.PProcessContext;
    tbl     : PFDTable;
begin
    volumeHasHandles := false;
    if vol = nil then exit;

    pCount := proc.mgr.processCount();
    if pCount = 0 then exit;

    for pi := 0 to pCount - 1 do begin
        pCtx := proc.mgr.getProcessByIndex(pi);
        if pCtx = nil then continue;
        tbl := PFDTable(pCtx^.FDTable);
        if tbl = nil then continue;
        for fi := 0 to MAX_FDS - 1 do begin
            if tbl^.Entries[fi].InUse and (tbl^.Entries[fi].Volume = vol)
               and ((not asyncOnly) or (tbl^.Entries[fi].AsyncRefs > 0)) then begin
                volumeHasHandles := true;
                exit;
            end;
        end;
    end;
end;

function VolumeHasOpenHandles(vol : PStorage_Volume) : boolean;
begin VolumeHasOpenHandles := volumeHasHandles(vol,false); end;

function InvalidateMountedVolume(vol : PStorage_Volume; mountPath : PChar) : boolean;
var
    flags   : uint32;
    pCount  : uint32;
    pi      : uint32;
    pCtx    : proc.types.PProcessContext;
    tbl     : PFDTable;
    diskObj : PVFSObject;
    bootObj : PVFSObject;
    ht      : PHashMap;
    si      : uint32;
    item    : PHashItem;
    child   : PVFSObject;
begin
    debug.tracer.push_trace('driver.storage.vfs.InvalidateMountedVolume.enter');
    InvalidateMountedVolume := false;
    if vol = nil then exit;
    if volumeHasHandles(vol,true) then begin
        debug.tracer.push_trace('driver.storage.vfs.InvalidateMountedVolume.busy');
        exit;
    end;
    driver.storage.vol.mgr.volume_set_mounted(vol, false);

    { 1. Evict all directory cache entries for this volume }
    DirCache_Invalidate(vol, nil);

    { 2. Close all FDs referencing this volume across every process }
    pCount := proc.mgr.processCount();
    if pCount > 0 then begin
        for pi := 0 to pCount - 1 do begin
            pCtx := proc.mgr.getProcessByIndex(pi);
            if pCtx = nil then continue;
            tbl := PFDTable(pCtx^.FDTable);
            fd_close_for_volume(tbl, vol);
        end;
    end;

    { 3. Remove VFS mount objects referencing this volume.
      Volumes are mounted as otDRIVE children of /disk/ and optionally /boot. }
    flags := LockVFS;
    diskObj := GetObjectFromPath('/disk');
    if (diskObj <> nil) and (diskObj^.ObjectType = otVDIRECTORY) then begin
        ht := PHashMap(diskObj^.Reference);
        if (ht <> nil) and (ht^.Size > 0) and (ht^.Table <> nil) then begin
            for si := 0 to ht^.Size - 1 do begin
                item := ht^.Table[si];
                while item <> nil do begin
                    child := PVFSObject(item^.Data);
                    if (child <> nil) and (child^.ObjectType = otDRIVE)
                       and (PStorage_Volume(child^.Reference) = vol) then begin
                        core.ds.hashmap.delete(ht, item^.Key, false);
                        kfree(void(child^.ObjectName));
                        kfree(void(child));
                        break; { hashmap modified, stop iterating }
                    end;
                    item := item^.Next;
                end;
            end;
        end;
    end;

    { Remove the root mount or an explicitly named mount. }
    if mountPath = nil then mountPath := '/boot';
    bootObj := GetObjectFromPath(mountPath);
    if (bootObj <> nil) and (bootObj^.ObjectType = otDRIVE)
       and (PStorage_Volume(bootObj^.Reference) = vol) then begin
        diskObj := bootObj^.Parent;
        if diskObj <> nil then begin
            ht := PHashMap(diskObj^.Reference);
            if ht <> nil then
                core.ds.hashmap.delete(ht, bootObj^.ObjectName, false);
        end;
        kfree(void(bootObj^.ObjectName));
        kfree(void(bootObj));
    end;
    UnlockVFS(flags);

    if vol^.filesystem <> nil then begin
        if vol^.filesystem^.releaseVolumeCallback <> nil then
            vol^.filesystem^.releaseVolumeCallback(vol);
    end;

    InvalidateMountedVolume := true;
    debug.tracer.push_trace('driver.storage.vfs.InvalidateMountedVolume.exit');
end;

function InvalidateVolume(vol : PStorage_Volume) : boolean;
begin
    InvalidateVolume := InvalidateMountedVolume(vol, '/boot');
end;

{ =========================================================================== }

{ Return a heap-allocated copy of the parent directory portion of an
  absolute VFS path.  '/sys/hello.txt' -> '/sys', '/hello.txt' -> '/'. }
function vfsParentDir(path : pchar) : pchar;
var
    abs  : pchar;
    len  : uint32;
    last : uint32;
    i    : uint32;
begin
    abs := MakeAbsolutePath(path);
    len := stringSize(abs);
    last := 0;
    if len > 0 then
        for i := 0 to len - 1 do
            if abs[i] = '/' then last := i;
    if last = 0 then begin
        vfsParentDir := stringNew(1);
        vfsParentDir[0] := '/';
    end else begin
        vfsParentDir := stringNew(last);
        core.util.memcpy(uint32(abs), uint32(vfsParentDir), last);
    end;
    kfree(void(abs));
end;

function makeRelative(Path : pchar; From : pchar) : pchar;
var
    Result : pchar;
    Tmp    : pchar;

begin
    debug.tracer.push_trace('driver.storage.vfs.makeRelative.enter');
    Result:= nil;
    if (Path = nil) or (From = nil) then begin
        makeRelative:= nil;
        debug.tracer.push_trace('driver.storage.vfs.makeRelative.exit');
        exit;
    end;
    if StringEquals(Path, From) then begin
        Result:= stringNew(1);
        Result[0]:= '/';
    end else begin
        if (StringSize(From) > 0) and StringContains(Path, From) then begin
            Tmp:= Path;
            inc(tmp, StringSize(From));
            Result:= stringCopy(tmp);
        end;
    end;
    makeRelative:= Result;
    debug.tracer.push_trace('driver.storage.vfs.makeRelative.exit');
end;

function createDummyObject(ObjType : TObjectType) : PVFSObject;
begin
    debug.tracer.push_trace('driver.storage.vfs.createDummyObject.enter');
    createDummyObject:= PVFSObject(kalloc(sizeof(TVFSObject)));
    createDummyObject^.ObjectType:= ObjType;
    createDummyObject^.FileSize:= 0;
    debug.tracer.push_trace('driver.storage.vfs.createDummyObject.exit');
end;

function  createVirtualDirectory : PVFSObject;
var
    flags : uint32;

begin
    debug.tracer.push_trace('driver.storage.vfs.createVirtualDirectory.enter');
    createVirtualDirectory:= PVFSObject(kalloc(sizeof(TVFSObject)));
    createVirtualDirectory^.ObjectType:= otVDIRECTORY;
    createVirtualDirectory^.Reference:= void(core.ds.hashmap.newEx(512, 0.5));
    createVirtualDirectory^.FileSize:= 0;
    flags := LockVFS;
    inc(NextNamespaceIdentity);
    createVirtualDirectory^.Identity := NextNamespaceIdentity;
    UnlockVFS(flags);
    debug.tracer.push_trace('driver.storage.vfs.createVirtualDirectory.exit');
end;

function CombineToAbsolutePath(List : PLinkedListBase; Count : uint32) : pchar;
var
    new, old : pchar;
    i : uint32;

begin
    debug.tracer.push_trace('driver.storage.vfs.CombineToAbsolutePath.enter');
    CombineToAbsolutePath:= nil;
    if (Count > 0) and (STRLL_Size(List) < (Count - 1)) then begin
        debug.tracer.push_trace('driver.storage.vfs.CombineToAbsolutePath.shortexit');
        exit;
    end;
    new:= stringNew(1);
    new[0]:= '/';
    If Count > 0 then begin
        for i:=0 to Count-1 do begin
            if i = 0 then begin
                old:= StringConcat(new, STRLL_Get(List, i));
            end else begin
                old:= StringConcat(new, '/');
                kfree(void(new));
                new:= old;
                old:= StringConcat(new, STRLL_Get(List, i));
            end;
            kfree(void(new));
            new:= old;
        end;
    end;
    CombineToAbsolutePath:= new;
    debug.tracer.push_trace('driver.storage.vfs.CombineToAbsolutePath.exit');
end;

function evaluatePath(Path : pchar) : pchar;
var
    List : PLinkedListBase;
    i : uint32;
    elm : pchar;

begin
    debug.tracer.push_trace('driver.storage.vfs.evaluatePath.enter');
    List:= STRLL_FromString(Path, '/');
    { Forward-scan with stack semantics: safe for consecutive '..' sequences }
    i := 0;
    while i < STRLL_Size(List) do begin
        elm := STRLL_Get(List, i);
        if (elm <> nil) and StringEquals(elm, '..') then begin
            STRLL_Delete(List, i);        { remove '..' }
            if i > 0 then begin
                STRLL_Delete(List, i - 1);  { remove preceding segment }
                if i > 0 then i := i - 1;  { rewind }
            end;
        end else if (elm <> nil) and StringEquals(elm, '.') then begin
            STRLL_Delete(List, i);        { remove '.' — index stays }
        end else begin
            i := i + 1;
        end;
    end;
    evaluatePath:= CombineToAbsolutePath(List, STRLL_Size(List));
    STRLL_Free(List);
    debug.tracer.push_trace('driver.storage.vfs.evaluatePath.exit');
end;

function getAbsolutePath(Obj : PVFSObject) : pchar;
var
    buf, new, old : pchar;
    iter : PVFSObject;

begin
    debug.tracer.push_trace('driver.storage.vfs.getAbsolutePath.enter');

    buf:= nil;

    iter:= Obj;
    if iter <> nil then begin
        if iter^.Parent = nil then buf:= stringCopy(iter^.ObjectName);
        while iter^.Parent <> nil do begin
            new:= StringConcat('/', iter^.ObjectName);
            if buf = nil then
                buf:= stringCopy(new)
            else begin
                old:= buf;
                buf:= StringConcat(new, buf);
                kfree(void(old));
            end;
            kfree(void(new));
            iter:= iter^.Parent;
        end;
    end;

    getAbsolutePath:= buf;

    debug.tracer.push_trace('driver.storage.vfs.getAbsolutePath.exit');
end;

function MakeAbsolutePath(Path : PChar) : pchar;
var
    AbsPath : pchar;
    TempPath : pchar;
    cwd : pchar;

begin
    debug.tracer.push_trace('driver.storage.vfs.MakeAbsolutePath.enter');
    if (Path = nil) or (Path[0] = char(0)) then begin
        MakeAbsolutePath := stringNew(1);
        MakeAbsolutePath[0] := '/';
        debug.tracer.push_trace('driver.storage.vfs.MakeAbsolutePath.exit');
        exit;
    end;
    if Path[0] = '/' then AbsPath:= stringCopy(Path) else begin
        { Get per-process working directory }
        cwd := nil;
        if (proc.mgr.CurrentProcess <> nil) and
           (proc.mgr.CurrentProcess^.Cwd <> nil) then
            cwd := proc.mgr.CurrentProcess^.Cwd;
        if (cwd = nil) or (StringSize(cwd) = 0) then begin
            TempPath := stringNew(1);
            TempPath[0] := '/';
        end else begin
            if cwd[StringSize(cwd)-1] <> '/' then
                TempPath:= StringConcat(cwd, '/')
            else
                TempPath:= stringCopy(cwd);
        end;
        AbsPath:= StringConcat(TempPath, Path);
        kfree(void(TempPath));
    end;
    MakeAbsolutePath:= AbsPath;
    debug.tracer.push_trace('driver.storage.vfs.MakeAbsolutePath.exit');
end;

function GetObjectFromPathEx(path : pchar; var volRelPath : pchar) : PVFSObject;
var
    flags : uint32;

    function Depth(path : pchar; dpth : uint32; var vRel : pchar) : PVFSObject;
    var
        Obj         : PVFSObject;
        NewObj      : PVFSObject;
        SplitPath   : PLinkedListBase;
        ht          : PHashMap;
        i           : uint32;
        item        : pchar;
        linkTarget  : pchar;
        resolved    : PVFSObject;
        remainPath  : pchar;
        linkParent  : pchar;
        tmpConcat   : pchar;
        tmpConcat2  : pchar;
        j           : uint32;
        hitDrive    : boolean;
        driveIdx    : uint32;

    begin
        debug.tracer.push_trace('driver.storage.vfs.GetObjectFromPath.enter');
        vRel := nil;
        if dpth > MAX_SYMLINK_DEPTH then begin
            Depth := nil;
            exit;
        end;
        hitDrive := false;
        driveIdx := 0;
        SplitPath:= STRLL_FromString(path, '/');                                                        
        Obj:= Root;                                                                                     
        if STRLL_Size(SplitPath) > 0 then begin                                                         
            for i:=0 to STRLL_Size(SplitPath)-1 do begin                                                
                { Only otVDIRECTORY objects carry a core.ds.hashmap in Reference }
                if Obj^.ObjectType <> otVDIRECTORY then begin
                    break;
                end;
                ht:= PHashMap(Obj^.Reference);
                if ht = nil then begin
                    Depth:= nil;
                    STRLL_Free(SplitPath);
                    debug.tracer.push_trace('driver.storage.vfs.GetObjectFromPath.shortexit_nil_ref');
                    exit;
                end;
                item:= STRLL_Get(SplitPath, i);
                { Handle dot/dotdot traversal }
                if stringEquals(item, '.') then
                    continue;
                if stringEquals(item, '..') then begin
                    if Obj^.Parent <> nil then
                        Obj := Obj^.Parent;
                    continue;
                end;
                NewObj:= PVFSObject(core.ds.hashmap.get(ht, item));                                            
                if NewObj = nil then begin                                                              
                    Depth:= nil;
                    STRLL_Free(SplitPath);
                    debug.tracer.push_trace('driver.storage.vfs.GetObjectFromPath.shortexit_1');
                    exit;
                end;
                { Follow symlinks transparently }
                if NewObj^.ObjectType = otSYMLINK then begin
                    linkTarget := pchar(NewObj^.Reference);
                    if linkTarget = nil then begin
                        Depth := nil;
                        STRLL_Free(SplitPath);
                        exit;
                    end;
                    { Build remaining path: linkTarget + rest of segments }
                    if linkTarget^ = '/' then remainPath := stringCopy(linkTarget)
                    else begin
                        linkParent := getAbsolutePath(NewObj^.Parent);
                        remainPath := MakeAbsolutePathFrom(linkTarget, linkParent);
                        kfree(void(linkParent));
                    end;
                    if remainPath = nil then begin
                        STRLL_Free(SplitPath);
                        exit(nil);
                    end;
                    if i + 1 < STRLL_Size(SplitPath) then begin
                        for j := i + 1 to STRLL_Size(SplitPath) - 1 do begin
                            tmpConcat := stringConcat(remainPath, '/');
                            tmpConcat2 := stringConcat(tmpConcat, STRLL_Get(SplitPath, j));
                            kfree(void(tmpConcat));
                            kfree(void(remainPath));
                            remainPath := tmpConcat2;
                        end;
                    end;
                    resolved := Depth(remainPath, dpth + 1, vRel);
                    kfree(void(remainPath));
                    STRLL_Free(SplitPath);
                    Depth := resolved;
                    exit;
                end;
                Case NewObj^.ObjectType of
                    otVDIRECTORY,otMOUNT:begin                                                          
                        Obj:= NewObj;
                    end;
                    else begin                                                                         
                        Obj:= NewObj;
                        if NewObj^.ObjectType = otDRIVE then begin
                            hitDrive := true;
                            driveIdx := i;
                        end;
                        debug.tracer.push_trace('driver.storage.vfs.GetObjectFromPath.shortexit_2');
                        Break;
                    end;
                end;
            end;
        end;
        { Build volume-relative path from unconsumed segments after DRIVE }
        if hitDrive and (vRel = nil) then begin
            if driveIdx + 1 < STRLL_Size(SplitPath) then begin
                vRel := stringNew(0);
                for j := driveIdx + 1 to STRLL_Size(SplitPath) - 1 do begin
                    tmpConcat := stringConcat(vRel, '/');
                    kfree(void(vRel));
                    tmpConcat2 := stringConcat(tmpConcat, STRLL_Get(SplitPath, j));
                    kfree(void(tmpConcat));
                    vRel := tmpConcat2;
                end;
            end else begin
                vRel := stringNew(1);
                vRel[0] := '/';
            end;
        end;
        STRLL_Free(SplitPath);
        Depth:= Obj;
        debug.tracer.push_trace('driver.storage.vfs.GetObjectFromPath.exit');
    end;

begin
    volRelPath := nil;
    flags := LockVFS;
    GetObjectFromPathEx := Depth(path, 0, volRelPath);
    UnlockVFS(flags);
end;

function GetObjectFromPath(path : pchar) : PVFSObject;
var
    dummy : pchar;
begin
    dummy := nil;
    GetObjectFromPath := GetObjectFromPathEx(path, dummy);
    if dummy <> nil then kfree(void(dummy));
end;

Procedure ChangeCurrentDirectoryValue(new : pchar);
var
    ctx : proc.types.PProcessContext;
begin
    debug.tracer.push_trace('driver.storage.vfs.ChangeCurrentDirectoryValue.enter');
    ctx := proc.mgr.CurrentProcess;
    if ctx <> nil then begin
        if ctx^.Cwd <> nil then kfree(void(ctx^.Cwd));
        ctx^.Cwd := stringCopy(new);
    end;
    debug.tracer.push_trace('driver.storage.vfs.ChangeCurrentDirectoryValue.exit');
end;

{ Volume helper: convert readDirCallback results to a VFS core.ds.hashmap }

function VolumeCanDispatch(volume : PStorage_Volume) : Boolean;
begin
    VolumeCanDispatch := False;
    if (volume = nil) or (volume^.filesystem = nil) then exit;
    if driver.storage.vol.mgr.volume_is_busy(volume) then exit;
    if volume^.device <> nil then
        VolumeCanDispatch := not volume^.device^.metadataBusy
    else
        VolumeCanDispatch :=
            (volume^.lifecycleFlags and STORAGE_VOLUME_FLAG_DEVICELESS) <> 0;
end;

function PinVolumeHandle(fd : PFileDescriptor) : Boolean;
var
    flags : uint32;

begin
    flags := LockVFS;
    PinVolumeHandle := VolumeCanDispatch(fd^.Volume) and fd_begin_async(fd);
    UnlockVFS(flags);
end;

function volumeGetDirectories(vol : PStorage_Volume; RelPath : pchar; Parent : PVFSObject) : PHashMap;
var
    dirList    : PLinkedListBase;
    resultMap  : PHashMap;
    status     : puint32;
    entry      : PDirectory_Entry;
    newObj     : PVFSObject;
    i          : uint32;
    cached     : PHashMap;

begin
    debug.tracer.push_trace('driver.storage.vfs.volumeGetDirectories.enter');
    volumeGetDirectories := nil;

    if not VolumeCanDispatch(vol) then exit;
    if vol^.filesystem^.readDirCallback = nil then exit;

    { --- Cache lookup --- }
    cached := nil;
    if vol^.device <> nil then cached := DirCache_Lookup(vol, RelPath);
    if cached <> nil then begin
        volumeGetDirectories := cached;
        debug.tracer.push_trace('driver.storage.vfs.volumeGetDirectories.cacheHit');
        exit;
    end;

    status := puint32(kalloc(4));
    status^ := 0;
    dirList := vol^.filesystem^.readDirCallback(vol, RelPath, status);

    resultMap := core.ds.hashmap.new();

    if (dirList <> nil) and (status^ = 0) and (LL_Size(dirList) > 0) then begin
        for i := 0 to LL_Size(dirList) - 1 do begin
            entry := PDirectory_Entry(LL_Get(dirList, i));
            if (entry = nil) or (entry^.fileName = nil) then continue;
            newObj := PVFSObject(kalloc(sizeof(TVFSObject)));
            newObj^.Parent := Parent;
            newObj^.Reference := nil;
            newObj^.FileSize := entry^.fileSize;

            case entry^.entryType of
                directoryEntry: newObj^.ObjectType := otDIRECTORY;
                fileEntry:      newObj^.ObjectType := otFILE;
                mountEntry:     newObj^.ObjectType := otMOUNT;
            end;

            { Filesystem provides the display name directly in entry^.fileName }
            newObj^.ObjectName := stringCopy(entry^.fileName);
            core.ds.hashmap.add(resultMap, stringCopy(entry^.fileName), void(newObj));
            { Free the fileName allocated by the filesystem's readDirCallback }
            kfree(void(entry^.fileName));
            entry^.fileName := nil;
        end;
        LL_Free(dirList);
    end else if dirList <> nil then
        LL_Free(dirList);

    { --- Cache store (deep copy kept in cache, caller owns resultMap) --- }
    if vol^.device <> nil then DirCache_Store(vol, RelPath, resultMap);

    volumeGetDirectories := resultMap;
    kfree(puint32(status));
    debug.tracer.push_trace('driver.storage.vfs.volumeGetDirectories.exit');
end;

Function GetDirectoryListing(Path : pchar) : PHashMap;
var
    flags    : uint32;
    Obj      : PVFSObject;
    volRel   : pchar;
    liveMap  : PHashMap;
    snap     : PHashMap;
    si       : uint32;
    liveItem : PHashItem;
    liveObj  : PVFSObject;
    snapObj  : PVFSObject;

begin
    debug.tracer.push_trace('driver.storage.vfs.GetDirectoryListing.enter');
    volRel := nil;
    flags := LockVFS;
    Obj:= GetObjectFromPathEx(Path, volRel);
    if (Obj = nil) or (Obj^.ObjectType <> otVDIRECTORY) then UnlockVFS(flags);
    if Obj <> nil then begin
        Case Obj^.ObjectType of
            otVDIRECTORY:begin
                { Return a snapshot copy — FreeDirectoryListing owns the
                  returned map and must NOT free live-tree VFSObjects. }
                liveMap := PHashMap(Obj^.Reference);
                snap    := core.ds.hashmap.new();
                if liveMap <> nil then begin
                    for si := 0 to liveMap^.Size - 1 do begin
                        liveItem := liveMap^.Table[si];
                        while liveItem <> nil do begin
                            liveObj := PVFSObject(liveItem^.Data);
                            if liveObj <> nil then begin
                                snapObj := PVFSObject(kalloc(sizeof(TVFSObject)));
                                snapObj^.ObjectType := liveObj^.ObjectType;
                                snapObj^.ObjectName := stringCopy(liveItem^.Key);
                                snapObj^.Reference  := liveObj^.Reference;
                                if (liveObj^.ObjectType = otSYMLINK) and (liveObj^.Reference <> nil) then
                                    snapObj^.Reference := void(stringCopy(PChar(liveObj^.Reference)));
                                snapObj^.Parent     := liveObj^.Parent;
                                snapObj^.FileSize   := liveObj^.FileSize;
                                core.ds.hashmap.add(snap, stringCopy(liveItem^.Key), void(snapObj));
                            end;
                            liveItem := liveItem^.Next;
                        end;
                    end;
                end;
                GetDirectoryListing := snap;
                UnlockVFS(flags);
            end;
            otDRIVE:begin
                if volRel = nil then begin
                    volRel := stringNew(1);
                    volRel[0] := '/';
                end;
                GetDirectoryListing:= volumeGetDirectories(PStorage_Volume(Obj^.Reference), volRel, Obj);
            end; 
            otDEVICE:begin
                GetDirectoryListing:= nil;
            end;
            otFILE, otDIRECTORY, otVFILE:begin
                GetDirectoryListing:= nil;
            end; 
            otMOUNT:begin
                GetDirectoryListing:= GetDirectoryListing(PVFSMount(Obj^.Reference)^.Path);
            end;
        end;
    end else begin
        GetDirectoryListing:= nil;
    end;
    if volRel <> nil then kfree(void(volRel));
    debug.tracer.push_trace('driver.storage.vfs.GetDirectoryListing.exit');
end;

{ Volume Mount Functions }

function mountVolume(mountPath : pchar; volume : PStorage_Volume) : TRegError;
var
    flags       : uint32;
    parentObj   : PVFSObject;
    mountObj    : PVFSObject;
    ht          : PHashMap;
    splitPath   : PLinkedListBase;
    mountName   : pchar;
    parentPath  : pchar;

begin
    debug.tracer.push_trace('driver.storage.vfs.mountVolume.enter');
    mountVolume := pvUnknown;

    splitPath := STRLL_FromString(mountPath, '/');
    if STRLL_Size(splitPath) = 0 then begin
        STRLL_Free(splitPath);
        exit;
    end;

    mountName := STRLL_Get(splitPath, STRLL_Size(splitPath) - 1);
    parentPath := CombineToAbsolutePath(splitPath, STRLL_Size(splitPath) - 1);

    { Ensure parent directory exists }
    flags := LockVFS;
    parentObj := GetObjectFromPath(parentPath);
    if parentObj = nil then begin
        newVirtualDirectory(parentPath);
        parentObj := GetObjectFromPath(parentPath);
    end;

    if parentObj = nil then begin
        UnlockVFS(flags);
        kfree(void(parentPath));
        STRLL_Free(splitPath);
        exit;
    end;

    if parentObj^.ObjectType <> otVDIRECTORY then begin
        UnlockVFS(flags);
        kfree(void(parentPath));
        STRLL_Free(splitPath);
        exit;
    end;

    ht := PHashMap(parentObj^.Reference);
    if ht = nil then begin
        UnlockVFS(flags);
        kfree(void(parentPath));
        STRLL_Free(splitPath);
        exit;
    end;

    mountObj := PVFSObject(core.ds.hashmap.get(ht, mountName));
    if mountObj <> nil then begin
        if (mountObj^.ObjectType = otDRIVE) and (mountObj^.Reference = void(volume)) then begin
            mountVolume := pvRegistered;
            UnlockVFS(flags);
            driver.storage.vol.mgr.volume_set_mounted(volume, true);
        end else UnlockVFS(flags);
        kfree(void(parentPath)); STRLL_Free(splitPath); exit;
    end;

    { Create the mount object storing the volume pointer }
    mountObj := PVFSObject(kalloc(sizeof(TVFSObject)));

    mountObj^.Parent := parentObj;
    mountObj^.ObjectName := stringCopy(mountName);
    mountObj^.ObjectType := otDRIVE;
    mountObj^.Reference := void(volume);
    mountObj^.FileSize := 0;

    core.ds.hashmap.add(ht, stringCopy(mountName), void(mountObj));
    UnlockVFS(flags);
    mountVolume := pvRegistered;
    driver.storage.vol.mgr.volume_set_mounted(volume, true);

    kfree(void(parentPath));
    STRLL_Free(splitPath);
    debug.tracer.push_trace('driver.storage.vfs.mountVolume.exit');
end;

{ Caller owns the returned name. Keep labels as one path component. }
function defaultVolumeName(volume : PStorage_Volume) : pchar;
var name : array[0..32] of char; n : uint32; number : pchar;
begin
    n := 0;
    while (n < 32) and (volume^.labelText[n] <> #0) do begin
        name[n] := volume^.labelText[n];
        if (ord(name[n]) < 32) or (name[n] = '/') or (name[n] = '\') then name[n] := '_';
        Inc(n);
    end;
    while (n > 0) and (name[n-1] = ' ') do Dec(n);
    name[n] := #0;
    if (n = 0) or stringEquals(@name[0],'.') or stringEquals(@name[0],'..') then begin
        number := intToString(volume^.id);
        defaultVolumeName := stringConcat('vol',number); kfree(void(number));
    end else defaultVolumeName := stringCopy(@name[0]);
end;

function mountDefaultVolume(volume : PStorage_Volume) : TError;
var base, name, path, number, suffix, tmp : pchar; obj : PVFSObject; attempt : uint32;
begin
    mountDefaultVolume := eInvalidArgument;
    if volume = nil then exit;
    if volume^.filesystem = nil then begin mountDefaultVolume := eUnsupportedFilesystem; exit; end;
    base := defaultVolumeName(volume);
    number := intToString(volume^.id); suffix := stringConcat('-vol',number); kfree(void(number));
    mountDefaultVolume := eAlreadyExists;
    for attempt := 0 to 1023 do begin
        if attempt = 0 then name := stringCopy(base)
        else begin
            name := stringConcat(base,suffix);
            if attempt > 1 then begin
                number := intToString(attempt); tmp := stringConcat(name,'-'); kfree(void(name));
                name := stringConcat(tmp,number); kfree(void(tmp)); kfree(void(number));
            end;
        end;
        path := stringConcat('/disk/',name); kfree(void(name));
        obj := GetObjectFromPath(path);
        if (obj = nil) or ((obj^.ObjectType = otDRIVE) and (obj^.Reference = void(volume))) then begin
            mountDefaultVolume := eDeviceNotReady;
            if mountVolume(path,volume) = pvRegistered then begin
                mountDefaultVolume := eNone;
                io.syslog.writestring('VFS: Mounted '); io.syslog.writestring(volume^.filesystem^.sName);
                io.syslog.writestring(' volume at '); io.syslog.writestringln(path);
                if volume^.isBootDrive then
                    if mountVolume('/boot',volume) <> pvRegistered then mountDefaultVolume := eDeviceNotReady;
            end;
            kfree(void(path)); break;
        end;
        kfree(void(path));
    end;
    kfree(void(base)); kfree(void(suffix));
end;

{ Filesystem Functions }

{ Return the current process's FD table, or nil if no process is running. }
function currentFDTable : PFDTable;
begin
    currentFDTable := nil;
    if proc.mgr.CurrentProcess <> nil then
        currentFDTable := PFDTable(proc.mgr.CurrentProcess^.FDTable);
end;

{ Resolve a full VFS path into a volume + relative dir + filename.
  Returns true if successful.
  dirOut, nameOut are allocated on the heap — caller must free them. }
function OpenDirectory(path : PChar; error : PError) : TFileHandle;
var
    flags                        : uint32;
    absolute, resolved, relative : PChar;
    obj : PVFSObject;
    volume : PStorage_Volume;
    context : Pointer;
    table : PFDTable;
    fd : PFileDescriptor;
    slot : uint32;
    status : TError;
begin
    OpenDirectory := 0;
    if error <> nil then error^ := eInvalidArgument;
    if path = nil then exit;
    table := currentFDTable;
    slot := fd_alloc(table);
    if slot = 0 then begin
        if error <> nil then error^ := eTooManyOpenFiles;
        exit;
    end;
    absolute := MakeAbsolutePath(path);
    resolved := evaluatePath(absolute);
    kfree(void(absolute));
    obj := GetObjectFromPathEx(resolved, relative);
    volume := nil;
    context := nil;
    status := eDirectoryDoesNotExist;
    if obj <> nil then begin
        case obj^.ObjectType of
            otVDIRECTORY: status := eNone;
            otDRIVE: begin
                volume := PStorage_Volume(obj^.Reference);
                if not VolumeCanDispatch(volume) then status := eDeviceNotReady
                else if volume^.filesystem^.openDirectoryCallback <> nil then
                    status := volume^.filesystem^.openDirectoryCallback(volume, relative, context)
                else if PathValid(resolved) = pvDirectory then status := eNone;
            end;
        else
            status := eNotADirectory;
        end;
    end;
    if error <> nil then error^ := status;
    if status <> eNone then begin
        kfree(void(resolved));
        kfree(void(relative));
        exit;
    end;
    flags := LockVFS;
    if (volume <> nil) and not VolumeCanDispatch(volume) then begin
        UnlockVFS(flags);
        if (context <> nil) and (volume^.filesystem^.closeDirectoryCallback <> nil) then
            volume^.filesystem^.closeDirectoryCallback(context);
        if error <> nil then error^ := eDeviceRemoved;
        kfree(void(resolved));
        kfree(void(relative));
        exit;
    end;
    fd := @table^.Entries[slot - 1];
    memset(uint32(fd), 0, SizeOf(TFileDescriptor));
    fd^.Volume := volume;
    fd^.Directory := relative;
    fd^.VFSDir := resolved;
    fd^.FSPrivate := context;
    if volume <> nil then fd^.FSCloseHook := Pointer(volume^.filesystem^.closeDirectoryCallback);
    fd^.IsDirectory := true;
    fd^.InUse := true;
    UnlockVFS(flags);
    OpenDirectory := slot;
end;

function LockVFS : uint32;
var
    flags : uint32;
begin
    asm
        pushfd
        cli
        pop flags
    end;
    LockVFS := flags;
end;

procedure UnlockVFS(flags : uint32);
begin
    asm
        push flags
        popfd
    end;
end;

function ChangeDeadlineAfter(milliseconds : uint32) : uint64;
var
    flags : uint32;
begin
    flags := LockVFS;
    ChangeDeadlineAfter := Counters.c64;
    UnlockVFS(flags);
    inc(ChangeDeadlineAfter, (uint64(milliseconds) * PIT_INPUT_HZ + PIT_DIVISOR * 1000 - 1)
        div (PIT_DIVISOR * 1000));
end;

{ Keep finite waits in deadline order so the timer can stop at the head. }
procedure InsertChangeWait(wait : PChangeWait);
var
    link : PPChangeWait;
begin
    link := @changeWaits;
    if wait^.Deadline <> 0 then
        while (link^ <> nil) and (link^^.Deadline <> 0) and
              (link^^.Deadline <= wait^.Deadline) do
            link := @link^^.Next
    else
        while (link^ <> nil) and (link^^.Deadline <> 0) do link := @link^^.Next;
    wait^.Next := link^;
    link^ := wait;
end;

procedure RemoveChangeWait(wait : PChangeWait);
var
    link : PPChangeWait;
begin
    link := @changeWaits;
    while (link^ <> nil) and (link^ <> wait) do link := @link^^.Next;
    if link^ = wait then link^ := wait^.Next;
end;

procedure WakeChangeWait(wait : PChangeWait);
begin
    if wait^.Process^.State = psAwaiting then wait^.Process^.State := psReady;
end;

procedure CancelChangeWait(context : Pointer);
var
    wait : PChangeWait;
    flags : uint32;
begin
    flags := LockVFS;
    wait := PChangeWait(context);
    RemoveChangeWait(wait);
    wait^.Closed := true;
    WakeChangeWait(wait);
    UnlockVFS(flags);
end;

procedure NotifyChange(source : Pointer);
var
    flags : uint32;
    link : PPChangeWait;
    wait : PChangeWait;
begin
    if source = nil then exit;
    flags := LockVFS;
    link := @changeWaits;
    while link^ <> nil do begin
        wait := link^;
        if wait^.Source = source then begin
            link^ := wait^.Next;
            WakeChangeWait(wait);
        end else link := @wait^.Next;
    end;
    UnlockVFS(flags);
end;

procedure ExpireChangeWaits(now : uint64);
var
    wait : PChangeWait;
begin
    while (changeWaits <> nil) and (changeWaits^.Deadline <> 0) and
          (changeWaits^.Deadline <= now) do begin
        wait := changeWaits;
        changeWaits := wait^.Next;
        wait^.TimedOut := true;
        WakeChangeWait(wait);
    end;
end;

procedure ChangeWaitTick;
begin
    ExpireChangeWaits(Counters.c64);
end;

function QueryHandleChange(fd : PFileDescriptor; scope : TChangeScope;
                           var source : Pointer; var revision : uint64; var readable : Boolean) : TError;
begin
    if (fd = nil) or fd^.ObjectDeleted then exit(eInvalidHandle);
    if (fd^.Volume = nil) or (fd^.Volume^.filesystem = nil) or
       (fd^.Volume^.filesystem^.queryChangeCallback = nil) then exit(eNotSupported);
    if not VolumeCanDispatch(fd^.Volume) then exit(eDeviceRemoved);
    source := nil;
    revision := 0;
    readable := false;
    QueryHandleChange := fd^.Volume^.filesystem^.queryChangeCallback(fd^.Volume,
        fd^.IsDirectory, fd^.FSPrivate, scope, source, revision, readable);
    if (QueryHandleChange = eNone) and (source = nil) then QueryHandleChange := eNotSupported;
end;

function GetChangeRevision(handle : TFileHandle; scope : TChangeScope; var revision : uint64) : TError;
var
    flags : uint32;
    source : Pointer;
    current : uint64;
    readable : Boolean;
begin
    flags := LockVFS;
    GetChangeRevision := QueryHandleChange(fd_get(currentFDTable, handle), scope, source, current, readable);
    if GetChangeRevision = eNone then revision := current;
    UnlockVFS(flags);
end;

function AwaitChanges(var watches : array of TChangeWatch; deadlineTicks : uint64;
                      var selected : sint32) : TError;
const
    MAX_CHANGE_WATCHES = 16;
var
    flags, i, bound : uint32;
    fds : array[0..MAX_CHANGE_WATCHES - 1] of PFileDescriptor;
    waits : array[0..MAX_CHANGE_WATCHES - 1] of TChangeWait;
    process : proc.types.PProcessContext;
    current : uint64;
    readable : Boolean;
    status : TError;
begin
    selected := -1;
    if (Length(watches) = 0) or (Length(watches) > MAX_CHANGE_WATCHES) then exit(eInvalidArgument);
    flags := LockVFS;
    process := CurrentProcess;
    bound := 0;
    status := eNone;
    for i := 0 to High(watches) do begin
        fds[i] := fd_get(currentFDTable, watches[i].Handle);
        if fds[i] = nil then status := eInvalidHandle
        else if fds[i]^.ChangeWait <> nil then status := eFileInUse;
        if status <> eNone then begin
            selected := sint32(i);
            break;
        end;
        memset(uint32(@waits[i]), 0, SizeOf(TChangeWait));
        waits[i].Process := process;
        waits[i].Deadline := deadlineTicks;
        fds[i]^.ChangeWait := @waits[i];
        fds[i]^.CloseWait := @CancelChangeWait;
        inc(bound);
    end;
    if status = eNone then begin
        repeat
            for i := 0 to bound - 1 do begin
                RemoveChangeWait(@waits[i]);
                if waits[i].Closed and (status = eNone) then begin
                    status := eIOCancelled;
                    selected := sint32(i);
                end;
            end;
            if status <> eNone then break;
            if waits[0].TimedOut then begin
                status := eIOTimeout;
                break;
            end;
            for i := 0 to bound - 1 do begin
                status := QueryHandleChange(fds[i], watches[i].Scope, waits[i].Source, current, readable);
                if status <> eNone then begin
                    selected := sint32(i);
                    break;
                end;
                if readable or (current <> watches[i].Revision) then begin
                    watches[i].Revision := current;
                    selected := sint32(i);
                    break;
                end;
            end;
            if selected >= 0 then break;
            if (deadlineTicks <> 0) and (Counters.c64 >= deadlineTicks) then begin
                status := eIOTimeout;
                break;
            end;
            if (process = nil) or (process^.ProcessID = 0) or ((flags and $200) = 0) then begin
                status := eNotSupported;
                break;
            end;
            if process^.PendingMsg in [smTerminate, smKill] then begin
                status := eIOCancelled;
                break;
            end;
            for i := 0 to bound - 1 do InsertChangeWait(@waits[i]);
            process^.State := psAwaiting;
            UnlockVFS(flags);
            proc.mgr.proc_await;
            flags := LockVFS;
        until false;
    end;
    while bound > 0 do begin
        dec(bound);
        if not waits[bound].Closed then begin
            fds[bound]^.ChangeWait := nil;
            fds[bound]^.CloseWait := nil;
        end;
    end;
    UnlockVFS(flags);
    AwaitChanges := status;
end;

function AwaitChange(handle : TFileHandle; scope : TChangeScope; var revision : uint64;
                     deadlineTicks : uint64) : TError;
var
    watch : array[0..0] of TChangeWatch;
    selected : sint32;
begin
    watch[0].Handle := handle;
    watch[0].Scope := scope;
    watch[0].Revision := revision;
    AwaitChange := AwaitChanges(watch, deadlineTicks, selected);
    revision := watch[0].Revision;
end;

function ResolveFilePath(FullPath : pchar; volOut : PPStorage_Volume;
                         dirOut : PPChar; nameOut : PPChar) : boolean;
var
    AbsPath    : pchar;
    EvalPath   : pchar;
    Obj        : PVFSObject;
    volRel     : pchar;
    SplitRel   : PLinkedListBase;
    relCount   : uint32;
    j          : uint32;
    dirBuf     : pchar;
    tmpBuf     : pchar;
begin
    debug.tracer.push_trace('driver.storage.vfs.ResolveFilePath.enter');
    ResolveFilePath := false;
    volOut^ := nil;
    dirOut^ := nil;
    nameOut^ := nil;

    { Make absolute and evaluate . / .. }
    AbsPath := MakeAbsolutePath(FullPath);
    EvalPath := evaluatePath(AbsPath);
    kfree(void(AbsPath));

    { Resolve path through VFS (follows symlinks), get remaining in-volume path }
    Obj := GetObjectFromPathEx(EvalPath, volRel);
    kfree(void(EvalPath));

    if (Obj = nil) or (Obj^.ObjectType <> otDRIVE) then begin
        if volRel <> nil then kfree(void(volRel));
        debug.tracer.push_trace('driver.storage.vfs.ResolveFilePath.exit');
        exit;
    end;

    volOut^ := PStorage_Volume(Obj^.Reference);
    if not VolumeCanDispatch(volOut^) then begin
        if volRel <> nil then kfree(void(volRel));
        volOut^ := nil;
        debug.tracer.push_trace('driver.storage.vfs.ResolveFilePath.exit');
        exit;
    end;

    { volRel is the path within the volume, e.g. '/mydir/myfile.txt' }
    if (volRel = nil) or StringEquals(volRel, '/') then begin
        { Path points to volume root - no file specified }
        if volRel <> nil then kfree(void(volRel));
        debug.tracer.push_trace('driver.storage.vfs.ResolveFilePath.exit');
        exit;
    end;

    { Split volRel to extract dir + filename }
    SplitRel := STRLL_FromString(volRel, '/');
    kfree(void(volRel));
    relCount := STRLL_Size(SplitRel);

    if relCount = 0 then begin
        STRLL_Free(SplitRel);
        debug.tracer.push_trace('driver.storage.vfs.ResolveFilePath.exit');
        exit;
    end;

    { Last segment is the filename }
    nameOut^ := stringCopy(STRLL_Get(SplitRel, relCount - 1));

    { Build directory path from preceding segments }
    if relCount <= 1 then begin
        dirOut^ := stringNew(0);
    end else begin
        dirBuf := stringNew(0);
        for j := 0 to relCount - 2 do begin
            if stringSize(dirBuf) > 0 then begin
                tmpBuf := stringConcat(dirBuf, '/');
                kfree(void(dirBuf));
                dirBuf := tmpBuf;
            end;
            tmpBuf := stringConcat(dirBuf, STRLL_Get(SplitRel, j));
            kfree(void(dirBuf));
            dirBuf := tmpBuf;
        end;
        dirOut^ := dirBuf;
    end;

    ResolveFilePath := true;
    STRLL_Free(SplitRel);
    debug.tracer.push_trace('driver.storage.vfs.ResolveFilePath.exit');
end;

function OpenDeviceFile(filename : PChar; mode : TOpenMode;
                        fd : PFileDescriptor) : Boolean;
var
    path : PChar;
    obj : PVFSObject;
    device : PVFSDevice;
begin
    path := MakeAbsolutePath(filename);
    obj := GetObjectFromPath(path);
    kfree(void(path));
    OpenDeviceFile := false;
    if (obj = nil) or (obj^.ObjectType <> otDEVICE) or (obj^.Reference = nil) then exit;
    device := PVFSDevice(obj^.Reference);
    fd^.InUse := true;
    fd^.Volume := nil;
    fd^.Directory := nil;
    fd^.FileName := stringCopy(obj^.ObjectName);
    fd^.VFSDir := nil;
    fd^.OpenMode := uint8(Ord(mode));
    fd^.DataSize := 0;
    fd^.DeviceOps := Pointer(device^.Ops);
    fd^.DeviceData := device^.DevData;
    fd^.FSPrivate := nil;
    fd^.FSCloseHook := nil;
    if (device^.Ops <> nil) and (device^.Ops^.Size <> nil) then
        fd^.DataSize := device^.Ops^.Size(device^.DevData);
    OpenDeviceFile := true;
end;

Function OpenFile(Filename : pchar; OpenMode : TOpenMode; Error : PError) : TFileHandle;
var
    tbl      : PFDTable;
    slot     : uint32;
    fd       : PFileDescriptor;
    vol      : PStorage_Volume;
    dir      : pchar;
    fname    : pchar;
    openError : TError;
begin
    debug.tracer.push_trace('driver.storage.vfs.OpenFile.enter');
    OpenFile := 0;
    if Error <> nil then Error^ := eUnknown;

    { Validate input }
    if (Filename = nil) or (Filename[0] = char(0)) then begin
        if Error <> nil then Error^ := eInvalidPath;
        exit;
    end;

    { Get per-process FD table }
    tbl := currentFDTable;
    if tbl = nil then begin
        if Error <> nil then Error^ := eUnknown;
        exit;
    end;

    { Find a free slot }
    slot := fd_alloc(tbl);
    if slot = 0 then begin
        if Error <> nil then Error^ := eTooManyOpenFiles;
        exit;
    end;

    if OpenDeviceFile(Filename, OpenMode, @tbl^.Entries[slot - 1]) then begin
        if Error <> nil then Error^ := eNone;
        OpenFile := slot;
        debug.tracer.push_trace('driver.storage.vfs.OpenFile.exit');
        exit;
    end;

    { Resolve path — filesystem handles name/extension splitting }
    if not ResolveFilePath(Filename, PPStorage_Volume(@vol), PPChar(@dir), PPChar(@fname)) then begin
        if Error <> nil then Error^ := eFileDoesNotExist;
        exit;
    end;

    { Validate resolved filename }
    if (fname = nil) or (fname[0] = char(0)) then begin
        if Error <> nil then Error^ := eInvalidFileName;
        if dir <> nil then kfree(void(dir));
        if fname <> nil then kfree(void(fname));
        exit;
    end;

    { Set up the descriptor }
    fd := @tbl^.Entries[slot - 1];
    fd^.InUse := true;
    fd^.Volume := vol;
    fd^.Directory := dir;
    fd^.FileName := fname;
    fd^.VFSDir := vfsParentDir(Filename);
    fd^.OpenMode := uint8(ord(OpenMode));
    fd^.DataSize := 0;
    fd^.FSPrivate := nil;
    fd^.FSCloseHook := nil;

    { Cache per-file metadata and populate DataSize via FS open hook }
    if (vol^.filesystem <> nil) and ((vol^.filesystem^.openFileCallback <> nil) or
       (vol^.filesystem^.openFileModeCallback <> nil) or
       (vol^.filesystem^.openFileAccessCallback <> nil)) then begin
        if not PinVolumeHandle(fd) then begin
            fd_close(tbl, slot);
            if Error <> nil then Error^ := eDeviceRemoved;
            exit;
        end;
        if (OpenMode = omCreate) or (OpenMode = omWrite) then
            openError := eInvalidFileName
        else openError := eFileDoesNotExist;
        if vol^.filesystem^.openFileAccessCallback <> nil then
            fd^.FSPrivate := vol^.filesystem^.openFileAccessCallback(vol, dir, fname,
                OpenMode <> omRead, (OpenMode = omCreate) or (OpenMode = omWrite),
                fd^.DataSize, openError)
        else if vol^.filesystem^.openFileModeCallback <> nil then
            fd^.FSPrivate := vol^.filesystem^.openFileModeCallback(vol, dir, fname,
                (OpenMode = omCreate) or ((OpenMode = omWrite) and (vol^.device <> nil)),
                fd^.DataSize)
        else fd^.FSPrivate := vol^.filesystem^.openFileCallback(vol, dir, fname, fd^.DataSize);
        if fd^.FSPrivate = nil then begin
            fd_end_async(fd);
            if Error <> nil then Error^ := openError;
            fd_close(tbl, slot);
            debug.tracer.push_trace('driver.storage.vfs.OpenFile.exit');
            exit;
        end;
        if vol^.filesystem^.closeFileCallback <> nil then
            fd^.FSCloseHook := pointer(vol^.filesystem^.closeFileCallback);
        fd_end_async(fd);
        if Error <> nil then Error^ := eNone;
    end else if (OpenMode = omRead) or (OpenMode = omReadWrite) then begin
        { Fallback: query file size for read modes }
        if vol^.filesystem <> nil then begin
            if vol^.filesystem^.fileSizeCallback <> nil then begin
                fd^.DataSize := vol^.filesystem^.fileSizeCallback(vol, dir, fname);
                if Error <> nil then Error^ := eNone;
            end else begin
                { No fileSizeCallback — treat as file-not-found for read-only }
                if OpenMode = omReadWrite then begin
                    if Error <> nil then Error^ := eNone;
                end else begin
                    if Error <> nil then Error^ := eFileDoesNotExist;
                    fd^.InUse := false;
                    kfree(void(dir));
                    kfree(void(fname));
                    fd^.Directory := nil;
                    fd^.FileName := nil;
                    exit;
                end;
            end;
        end;
    end else begin
        if Error <> nil then Error^ := eNone;
    end;

    OpenFile := slot; { Handle is 1-based from fd_alloc }
    debug.tracer.push_trace('driver.storage.vfs.OpenFile.exit');
end;

procedure ReadFileAsyncInternal(handle : TFileHandle; position : uint32; buffer : PUInt8; length : uint32; bytesRead : PUInt32; callback : TIOCallback; callbackData : Pointer; strict : Boolean); forward;
procedure WriteFileAsyncInternal(handle : TFileHandle; position : uint32; buffer : PUInt8; length : uint32; bytesWritten : PUInt32; callback : TIOCallback; callbackData : Pointer; strict : Boolean); forward;

function SupportsPosition(fd : PFileDescriptor) : Boolean;
begin
    SupportsPosition := (fd <> nil) and not fd^.IsDirectory and (fd^.Volume <> nil) and
        (fd^.Volume^.filesystem <> nil) and fd^.Volume^.filesystem^.positionedIO;
end;

function CheckObjectAccess(fd : PFileDescriptor; rights : uint32) : TError;
begin
    if (fd = nil) or fd^.ObjectDeleted then exit(eInvalidHandle);
    if fd^.PublicHandle and ((fd^.PublicAccess and rights) = 0) then exit(ePermissionDenied);
    CheckObjectAccess := eNone;
end;

{ One blocking bridge for both directions. The async callback owns completion;
  check Done with interrupts masked before parking to avoid a lost wakeup. }
function TransferFileSync(handle : TFileHandle; position : uint32; buffer : PUInt8; length : uint32; writing, strict, sequential : Boolean; var transferred : uint32) : TError;
var
    flags  : uint32;
    wait   : TVFSSyncWaitCtx;
    fd     : PFileDescriptor;
    status : TError;

begin
    transferred := 0;
    memset(uint32(@wait), 0, sizeof(wait));
    wait.Error := eUnknown;
    wait.Process := CurrentProcess;
    fd := fd_get(currentFDTable, handle);
    if sequential then begin
        status := eNone;
        flags := LockVFS;
        if (fd = nil) or fd^.ObjectDeleted then status := eInvalidHandle
        else if not SupportsPosition(fd) then status := eNotSupported
        else if fd^.PositionBusy then status := eFileInUse
        else if (fd^.Position > High(uint32)) or (uint64(length) + fd^.Position > High(uint32)) then status := eOutOfRange
        else if not PinVolumeHandle(fd) then status := eDeviceRemoved
        else begin
            fd^.PositionBusy := true;
            position := uint32(fd^.Position);
            wait.Cursor := fd;
        end;
        UnlockVFS(flags);
        if status <> eNone then exit(status);
    end;
    if (wait.Process <> nil) and (fd <> nil) and (fd^.Volume <> nil) and
       (fd^.Volume^.device <> nil) and (fd^.Volume^.filesystem <> nil) then begin
        wait.PinsProcess := (Writing and (fd^.Volume^.filesystem^.writeOffsetAsyncCallback <> nil)) or
            (not Writing and (fd^.Volume^.filesystem^.readOffsetAsyncCallback <> nil));
        if wait.PinsProcess then begin
            flags := LockVFS;
            inc(wait.Process^.PendingStorageTransfers);
            UnlockVFS(flags);
        end;
    end;
    if writing then
        WriteFileAsyncInternal(handle, position, buffer, length, @wait.BytesDone, @vfs_sync_complete, @wait, strict)
    else
        ReadFileAsyncInternal(handle, position, buffer, length, @wait.BytesDone, @vfs_sync_complete, @wait, strict);

    flags := LockVFS;
    if puint32(@wait.Done)^ = 0 then
        if wait.Process <> nil then wait.Process^.State := psAwaiting;
    UnlockVFS(flags);
    while puint32(@wait.Done)^ = 0 do asm hlt end;
    if (wait.Process <> nil) and (wait.Process^.PendingMsg = smKill) then proc.mgr.proc_exit(High(uint32));
    transferred := wait.BytesDone;
    if strict and (length <> 0) and (transferred = 0) and (wait.Error = eNone) then wait.Error := eTransferUnknown;
    TransferFileSync := wait.Error;
    if writing and not strict and (wait.Error <> eNone) then begin
        io.syslog.log('VFS', 'Write failed: error='); io.syslog.writeint(ord(wait.Error));
        io.syslog.writestring(' bytes='); io.syslog.writeintln(wait.BytesDone);
    end;
end;

function WriteFile(FileHandle : TFileHandle; Position : uint32; Buffer : puint8; Length : uint32) : uint32;
var
    transferred : uint32;

begin
    WriteFile := 0;
    if TransferFileSync(FileHandle, Position, Buffer, Length, true, false, false, transferred) = eNone then WriteFile := transferred;
end;

function ReadFile(FileHandle : TFileHandle; Position : uint32; Buffer : puint8; Length : uint32) : uint32;
var
    transferred : uint32;

begin
    ReadFile := 0;
    if TransferFileSync(FileHandle, Position, Buffer, Length, false, false, false, transferred) = eNone then ReadFile := transferred;
end;

function ReadFileEx(handle : TFileHandle; position : uint32; buffer : PUInt8; length : uint32; var transferred : uint32) : TError;
begin
    ReadFileEx := TransferFileSync(handle, position, buffer, length, false, true, false, transferred);
end;

function WriteFileEx(handle : TFileHandle; position : uint32; buffer : PUInt8; length : uint32; var transferred : uint32) : TError;
begin
    WriteFileEx := TransferFileSync(handle, position, buffer, length, true, true, false, transferred);
end;

type
    PDirectoryReadItem = ^TDirectoryReadItem;
    TDirectoryReadItem = record
        Name  : PChar;
        Kind  : uint32;
        Size  : uint64;
        Flags : uint32;
    end;
    PDirectorySnapshot = ^TDirectorySnapshot;
    TDirectorySnapshot = record
        Count : uint32;
        Items : PDirectoryReadItem;
    end;

function SnapshotItem(snapshot : PDirectorySnapshot; index : uint32) : PDirectoryReadItem;
begin
    SnapshotItem := PDirectoryReadItem(uint32(snapshot^.Items) + index * SizeOf(TDirectoryReadItem));
end;

procedure ReleaseDirectorySnapshot(context : Pointer);
var
    snapshot : PDirectorySnapshot;
    index    : uint32;

begin
    snapshot := PDirectorySnapshot(context);
    if snapshot = nil then exit;
    if snapshot^.Items <> nil then begin
        if snapshot^.Count > 0 then
            for index := 0 to snapshot^.Count - 1 do
                if SnapshotItem(snapshot, index)^.Name <> nil then kfree(void(SnapshotItem(snapshot, index)^.Name));
        kfree(void(snapshot^.Items));
    end;
    kfree(void(snapshot));
end;

function AllocateDirectorySnapshot(count : uint32) : PDirectorySnapshot;
var
    snapshot : PDirectorySnapshot;

begin
    AllocateDirectorySnapshot := nil;
    if count > High(uint32) div SizeOf(TDirectoryReadItem) then exit;
    snapshot := PDirectorySnapshot(kalloc(SizeOf(TDirectorySnapshot)));
    if snapshot = nil then exit;
    snapshot^.Count := 0;
    snapshot^.Items := nil;
    if count <> 0 then begin
        snapshot^.Items := PDirectoryReadItem(kalloc(count * SizeOf(TDirectoryReadItem)));
        if snapshot^.Items = nil then begin
            kfree(void(snapshot));
            exit;
        end;
    end;
    AllocateDirectorySnapshot := snapshot;
end;

function MakeDirectorySnapshot(fd : PFileDescriptor) : TError;
var
    snapshot   : PDirectorySnapshot;
    entries    : PLinkedListBase;
    node       : PLinkedList;
    entry      : PDirectory_Entry;
    map        : PHashMap;
    hashItem   : PHashItem;
    obj        : PVFSObject;
    item       : PDirectoryReadItem;
    count      : uint32;
    bucket     : uint32;
    rawStatus  : uint32;
    status     : TError;

begin
    if fd^.DirectorySnapshot <> nil then exit(eNone);
    entries := nil;
    map := nil;
    if fd^.Volume <> nil then begin
        if (fd^.Volume^.filesystem^.readDirCallback = nil) and (fd^.Volume^.filesystem^.readDirectoryHandleCallback = nil) then exit(eNotSupported);
        rawStatus := Ord(eUnknown);
        if fd^.Volume^.filesystem^.readDirectoryHandleCallback <> nil then
            entries := fd^.Volume^.filesystem^.readDirectoryHandleCallback(fd^.Volume, fd^.Directory, fd^.FSPrivate, @rawStatus)
        else entries := fd^.Volume^.filesystem^.readDirCallback(fd^.Volume, fd^.Directory, @rawStatus);
        count := 0;
        if entries <> nil then count := entries^.Count;
        if rawStatus <= Ord(High(TError)) then status := TError(rawStatus)
        else status := eUnknown;
    end else begin
        map := GetDirectoryListing(fd^.VFSDir);
        if map = nil then exit(eDirectoryDoesNotExist);
        count := map^.Count;
        status := eNone;
    end;
    snapshot := nil;
    if status = eNone then begin
        snapshot := AllocateDirectorySnapshot(count);
        if snapshot = nil then status := eOutOfMemory;
    end;
    if entries <> nil then begin
        node := entries^.Head;
        while node <> nil do begin
            entry := PDirectory_Entry(node^.Data);
            if (entry <> nil) and (entry^.fileName <> nil) then begin
                if (status = eNone) and (snapshot^.Count < count) then begin
                    item := SnapshotItem(snapshot, snapshot^.Count);
                    item^.Name := entry^.fileName;
                    entry^.fileName := nil;
                    item^.Size := entry^.fileSize;
                    item^.Flags := 0;
                    if entry^.entryType = fileEntry then begin
                        item^.Kind := 1;
                        item^.Flags := 1;
                    end else item^.Kind := 2;
                    inc(snapshot^.Count);
                end;
                if entry^.fileName <> nil then kfree(void(entry^.fileName));
            end;
            node := node^.Next;
        end;
        LL_Free(entries);
    end;
    if map <> nil then begin
        if (status = eNone) and (map^.Size <> 0) then begin
            for bucket := 0 to map^.Size - 1 do begin
                hashItem := map^.Table[bucket];
                while (hashItem <> nil) and (status = eNone) do begin
                    obj := PVFSObject(hashItem^.Data);
                    if (obj <> nil) and (obj^.ObjectName <> nil) and (snapshot^.Count < count) then begin
                        item := SnapshotItem(snapshot, snapshot^.Count);
                        item^.Name := stringCopy(obj^.ObjectName);
                        if item^.Name = nil then status := eOutOfMemory
                        else begin
                            item^.Size := obj^.FileSize;
                            item^.Flags := 0;
                            case obj^.ObjectType of
                                otFILE, otVFILE: begin item^.Kind := 1; item^.Flags := 1; end;
                                otSYMLINK: item^.Kind := 3;
                                otDEVICE: item^.Kind := 4;
                                else item^.Kind := 2;
                            end;
                            inc(snapshot^.Count);
                        end;
                    end;
                    hashItem := hashItem^.Next;
                end;
            end;
        end;
        FreeDirectoryListing(map);
    end;
    if status = eNone then begin
        fd^.DirectorySnapshot := snapshot;
        fd^.DirectorySnapshotClose := Pointer(@ReleaseDirectorySnapshot);
    end else ReleaseDirectorySnapshot(snapshot);
    MakeDirectorySnapshot := status;
end;

function BeginDirectoryAccess(handle : TFileHandle; var fd : PFileDescriptor) : TError;
var
    flags  : uint32;
    status : TError;

begin
    status := eNone;
    flags := LockVFS;
    fd := fd_get(currentFDTable, handle);
    if (fd = nil) or fd^.ObjectDeleted then status := eInvalidHandle
    else if not fd^.IsDirectory then status := eNotADirectory
    else if CheckObjectAccess(fd, OBJECT_ACCESS_READ) <> eNone then status := ePermissionDenied
    else if fd^.PositionBusy then status := eFileInUse
    else if (fd^.Volume <> nil) and not VolumeCanDispatch(fd^.Volume) then status := eDeviceRemoved
    else if not fd_begin_async(fd) then status := eInvalidHandle
    else begin
        fd^.PositionBusy := true;
        inc(CurrentProcess^.PendingStorageTransfers);
    end;
    UnlockVFS(flags);
    BeginDirectoryAccess := status;
end;

procedure EndDirectoryAccess(fd : PFileDescriptor);
var
    flags : uint32;

begin
    flags := LockVFS;
    fd^.PositionBusy := false;
    fd_end_async(fd);
    dec(CurrentProcess^.PendingStorageTransfers);
    UnlockVFS(flags);
    if CurrentProcess^.PendingMsg = smKill then proc.mgr.proc_exit(High(uint32));
end;

function ReadDirectoryCurrent(handle : TFileHandle; buffer : PUInt8; length : uint32; var transferred : uint32) : TError;
var
    fd         : PFileDescriptor;
    snapshot   : PDirectorySnapshot;
    item       : PDirectoryReadItem;
    header     : TDirectoryReadHeader;
    recordSize : uint32;
    status     : TError;

begin
    transferred := 0;
    if (buffer = nil) and (length <> 0) then exit(eInvalidArgument);
    status := BeginDirectoryAccess(handle, fd);
    if status <> eNone then exit(status);
    status := MakeDirectorySnapshot(fd);
    if status = eNone then begin
        snapshot := PDirectorySnapshot(fd^.DirectorySnapshot);
        if fd^.Position >= snapshot^.Count then status := eEndOfData
        else begin
            while fd^.Position < snapshot^.Count do begin
                item := SnapshotItem(snapshot, uint32(fd^.Position));
                header.NameLength := stringSize(item^.Name);
                recordSize := SizeOf(header) + header.NameLength;
                if recordSize > length - transferred then begin
                    if transferred = 0 then begin
                        status := eBufferTooSmall;
                        transferred := recordSize;
                    end;
                    break;
                end;
                header.Kind := item^.Kind;
                header.Size := item^.Size;
                header.NextPosition := fd^.Position + 1;
                header.Flags := item^.Flags;
                header.Reserved := 0;
                memcpy(uint32(@header), uint32(buffer) + transferred, SizeOf(header));
                memcpy(uint32(item^.Name), uint32(buffer) + transferred + SizeOf(header), header.NameLength);
                inc(transferred, recordSize);
                inc(fd^.Position);
            end;
        end;
    end;
    EndDirectoryAccess(fd);
    ReadDirectoryCurrent := status;
end;

function SeekDirectory(handle : TFileHandle; offset : sint64; origin : uint32; var position : uint64) : TError;
var
    fd        : PFileDescriptor;
    snapshot  : PDirectorySnapshot;
    base      : uint64;
    magnitude : uint64;
    status    : TError;

begin
    position := 0;
    status := BeginDirectoryAccess(handle, fd);
    if status <> eNone then exit(status);
    status := MakeDirectorySnapshot(fd);
    if status = eNone then begin
        snapshot := PDirectorySnapshot(fd^.DirectorySnapshot);
        case origin of
            0: base := 0;
            1: base := fd^.Position;
            2: base := snapshot^.Count;
            else status := eInvalidArgument;
        end;
        if status = eNone then begin
            if offset < 0 then begin
                magnitude := uint64(-(offset + 1)) + 1;
                if magnitude > base then status := eOutOfRange
                else position := base - magnitude;
            end else if uint64(offset) > uint64(snapshot^.Count) - base then status := eOutOfRange
            else position := base + uint64(offset);
            if status = eNone then fd^.Position := position;
        end;
    end;
    EndDirectoryAccess(fd);
    SeekDirectory := status;
end;

function ReadFileCurrent(handle : TFileHandle; buffer : PUInt8; length : uint32; var transferred : uint32) : TError;
var
    fd : PFileDescriptor;

begin
    fd := fd_get(currentFDTable, handle);
    if (fd <> nil) and fd^.IsDirectory then exit(ReadDirectoryCurrent(handle, buffer, length, transferred));
    ReadFileCurrent := TransferFileSync(handle, 0, buffer, length, false, true, true, transferred);
end;

function WriteFileCurrent(handle : TFileHandle; buffer : PUInt8; length : uint32; var transferred : uint32) : TError;
begin
    WriteFileCurrent := TransferFileSync(handle, 0, buffer, length, true, true, true, transferred);
end;

function SeekFile(handle : TFileHandle; offset : sint64; origin : uint32; var position : uint64) : TError;
var
    flags      : uint32;
    fd         : PFileDescriptor;
    base       : uint64;
    magnitude  : uint64;
    status     : TError;
    size       : uint32;

begin
    position := 0;
    status := eNone;
    fd := fd_get(currentFDTable, handle);
    if (fd <> nil) and fd^.IsDirectory then exit(SeekDirectory(handle, offset, origin, position));
    size := 0;
    if origin = 2 then begin
        status := GetFileSizeEx(handle, size);
        if status <> eNone then exit(status);
    end;
    flags := LockVFS;
    fd := fd_get(currentFDTable, handle);
    if (fd = nil) or fd^.ObjectDeleted then status := eInvalidHandle
    else if CheckObjectAccess(fd, OBJECT_ACCESS_READ or OBJECT_ACCESS_WRITE) <> eNone then status := ePermissionDenied
    else if not fd^.IsDirectory and not SupportsPosition(fd) then status := eNotSupported
    else if (fd^.Volume <> nil) and not VolumeCanDispatch(fd^.Volume) then status := eDeviceRemoved
    else if fd^.PositionBusy then status := eFileInUse
    else begin
        case origin of
            0: base := 0;
            1: base := fd^.Position;
            2: base := size;
            else status := eInvalidArgument;
        end;
        if status = eNone then begin
            if offset < 0 then begin
                magnitude := uint64(-(offset + 1)) + 1;
                if magnitude > base then status := eOutOfRange
                else position := base - magnitude;
            end else if uint64(offset) > uint64(High(uint32)) - base then status := eOutOfRange
            else position := base + uint64(offset);
            if status = eNone then fd^.Position := position;
        end;
    end;
    UnlockVFS(flags);
    SeekFile := status;
end;

function TellFile(handle : TFileHandle; var position : uint64) : TError;
var
    flags  : uint32;
    fd     : PFileDescriptor;
    status : TError;

begin
    position := 0;
    status := eNone;
    flags := LockVFS;
    fd := fd_get(currentFDTable, handle);
    if (fd = nil) or fd^.ObjectDeleted then status := eInvalidHandle
    else if CheckObjectAccess(fd, OBJECT_ACCESS_READ or OBJECT_ACCESS_WRITE) <> eNone then status := ePermissionDenied
    else if not fd^.IsDirectory and not SupportsPosition(fd) then status := eNotSupported
    else if (fd^.Volume <> nil) and not VolumeCanDispatch(fd^.Volume) then status := eDeviceRemoved
    else if fd^.PositionBusy then status := eFileInUse
    else position := fd^.Position;
    UnlockVFS(flags);
    TellFile := status;
end;

{ These namespace helpers run with interrupts masked. Only virtual directory
  and link nodes carry a namespace identity. }
function FindNamespaceIdentity(node : PVFSObject; identity : uint64; kind : TObjectType) : PVFSObject;
var
    map   : PHashMap;
    index : uint32;
    item  : PHashItem;
    found : PVFSObject;

begin
    if (node = nil) or (identity = 0) then exit(nil);
    if (node^.ObjectType = kind) and (node^.Identity = identity) then exit(node);
    if node^.ObjectType <> otVDIRECTORY then exit(nil);
    map := PHashMap(node^.Reference);
    if (map = nil) or (map^.Size = 0) then exit(nil);
    for index := 0 to map^.Size - 1 do begin
        item := map^.Table[index];
        while item <> nil do begin
            found := FindNamespaceIdentity(PVFSObject(item^.Data), identity, kind);
            if found <> nil then exit(found);
            item := item^.Next;
        end;
    end;
    FindNamespaceIdentity := nil;
end;

function ResolveVirtualLeaf(absolute : PChar; var parent, leaf : PVFSObject; var name : PChar) : TError;
var
    parentPath : PChar;
    index      : uint32;
    last       : uint32;

begin
    parent := nil;
    leaf := nil;
    name := nil;
    last := 0;
    index := 0;
    while absolute[index] <> #0 do begin
        if absolute[index] = '/' then last := index;
        inc(index);
    end;
    if index <= last + 1 then exit(eInvalidPath);
    name := @absolute[last + 1];
    parentPath := vfsParentDir(absolute);
    if parentPath = nil then exit(eOutOfMemory);
    parent := GetObjectFromPath(parentPath);
    kfree(void(parentPath));
    if parent = nil then exit(eDirectoryDoesNotExist);
    if parent^.ObjectType <> otVDIRECTORY then exit(eNotSupported);
    leaf := PVFSObject(core.ds.hashmap.get(PHashMap(parent^.Reference), name));
    ResolveVirtualLeaf := eNone;
end;

function PublishVirtualLink(parent : PVFSObject; name, target : PChar; var link : PVFSObject) : TError;
begin
    link := PVFSObject(kalloc(SizeOf(TVFSObject)));
    if link = nil then exit(eOutOfMemory);
    link^.ObjectName := PChar(kalloc(stringSize(name) + 1));
    if link^.ObjectName = nil then begin
        kfree(void(link));
        link := nil;
        exit(eOutOfMemory);
    end;
    memcpy(uint32(name), uint32(link^.ObjectName), stringSize(name) + 1);
    link^.Parent := parent;
    link^.ObjectType := otSYMLINK;
    link^.Reference := void(target);
    link^.FileSize := 0;
    inc(NextNamespaceIdentity);
    link^.Identity := NextNamespaceIdentity;
    core.ds.hashmap.add(PHashMap(parent^.Reference), name, void(link));
    PublishVirtualLink := eNone;
end;

function OpenVirtualLink(absolute : PChar; access, disposition : uint32; creating : Boolean; var handle : TFileHandle) : TError;
var
    flags  : uint32;
    parent : PVFSObject;
    leaf   : PVFSObject;
    name   : PChar;
    table  : PFDTable;
    fd     : PFileDescriptor;
    status : TError;
    slot   : uint32;

begin
    handle := 0;
    flags := LockVFS;
    status := ResolveVirtualLeaf(absolute, parent, leaf, name);
    if status = eNone then begin
        if leaf <> nil then begin
            if creating and (disposition = 2) then status := eAlreadyExists
            else if leaf^.ObjectType <> otSYMLINK then status := eNotSupported;
        end else if not creating then status := eFileDoesNotExist;
    end;
    if status = eNone then begin
        table := currentFDTable;
        slot := fd_alloc(table);
        if slot = 0 then status := eTooManyOpenFiles
        else begin
            fd := @table^.Entries[slot - 1];
            memset(uint32(fd), 0, SizeOf(TFileDescriptor));
            fd^.FileName := PChar(kalloc(stringSize(name) + 1));
            if fd^.FileName = nil then status := eOutOfMemory
            else begin
                memcpy(uint32(name), uint32(fd^.FileName), stringSize(name) + 1);
                fd^.LinkParentIdentity := parent^.Identity;
                if leaf <> nil then fd^.LinkIdentity := leaf^.Identity;
                fd^.LinkPending := creating and ((leaf = nil) or (disposition = 4));
                fd^.IsSymbolicLink := true;
                fd^.PublicHandle := true;
                fd^.PublicAccess := access;
                fd^.InUse := true;
                handle := slot;
            end;
        end;
    end;
    UnlockVFS(flags);
    OpenVirtualLink := status;
end;

function GetLinkTarget(handle : TFileHandle; buffer : Pointer; capacity : uint32; var length : uint32) : TError;
var
    flags  : uint32;
    fd     : PFileDescriptor;
    link   : PVFSObject;
    status : TError;

begin
    length := 0;
    flags := LockVFS;
    fd := fd_get(currentFDTable, handle);
    status := CheckObjectAccess(fd, OBJECT_ACCESS_INFO);
    if status = eNone then begin
        if not fd^.IsSymbolicLink then status := eNotSupported
        else if fd^.LinkPending then status := eDeviceNotReady
        else begin
            link := FindNamespaceIdentity(Root, fd^.LinkIdentity, otSYMLINK);
            if link = nil then status := eInvalidHandle
            else begin
                length := stringSize(PChar(link^.Reference));
                if (buffer = nil) and (capacity = 0) then status := eNone
                else if capacity < length then status := eBufferTooSmall
                else memcpy(uint32(link^.Reference), uint32(buffer), length);
            end;
        end;
    end;
    UnlockVFS(flags);
    GetLinkTarget := status;
end;

function SetLinkTarget(handle : TFileHandle; data : Pointer; length : uint32) : TError;
var
    flags      : uint32;
    fd         : PFileDescriptor;
    parent     : PVFSObject;
    link       : PVFSObject;
    target     : PChar;
    oldTarget  : PChar;
    parentPath : PChar;
    linkPath   : PChar;
    event      : TVFSWatchEvent;
    index      : uint32;
    status     : TError;

begin
    if (data = nil) or (length = 0) or (length > 4096) then exit(eInvalidArgument);
    for index := 0 to length - 1 do
        if PChar(data)[index] = #0 then exit(eInvalidArgument);
    target := PChar(kalloc(length + 1));
    if target = nil then exit(eOutOfMemory);
    memcpy(uint32(data), uint32(target), length);
    target[length] := #0;
    parentPath := nil;
    linkPath := nil;
    event := weModified;
    flags := LockVFS;
    fd := fd_get(currentFDTable, handle);
    status := CheckObjectAccess(fd, OBJECT_ACCESS_WRITE_INFO);
    if status = eNone then begin
        link := nil;
        if not fd^.IsSymbolicLink then status := eNotSupported
        else if fd^.LinkPending then begin
            parent := FindNamespaceIdentity(Root, fd^.LinkParentIdentity, otVDIRECTORY);
            if parent = nil then status := eInvalidHandle
            else begin
                link := PVFSObject(core.ds.hashmap.get(PHashMap(parent^.Reference), fd^.FileName));
                if link = nil then begin
                    if fd^.LinkIdentity <> 0 then status := eInvalidHandle
                    else begin
                        status := PublishVirtualLink(parent, fd^.FileName, target, link);
                        if status = eNone then begin
                            target := nil;
                            event := weCreated;
                        end;
                    end;
                end else if (link^.ObjectType <> otSYMLINK) or (link^.Identity <> fd^.LinkIdentity) then status := eAlreadyExists;
            end;
        end else begin
            link := FindNamespaceIdentity(Root, fd^.LinkIdentity, otSYMLINK);
            if link = nil then status := eInvalidHandle;
        end;
        if status = eNone then begin
            if target <> nil then begin
                oldTarget := PChar(link^.Reference);
                link^.Reference := void(target);
                target := nil;
                kfree(void(oldTarget));
            end;
            fd^.LinkIdentity := link^.Identity;
            fd^.LinkPending := false;
            parentPath := getAbsolutePath(link^.Parent);
            linkPath := getAbsolutePath(link);
        end;
    end;
    UnlockVFS(flags);
    if target <> nil then kfree(void(target));
    if status = eNone then VFS_OnMutation(event, parentPath, linkPath, nil, nil);
    if parentPath <> nil then kfree(void(parentPath));
    if linkPath <> nil then kfree(void(linkPath));
    SetLinkTarget := status;
end;

function GetObjectKind(handle : TFileHandle; var kind : uint32) : TError;
var
    flags  : uint32;
    fd     : PFileDescriptor;
    status : TError;

begin
    kind := 0;
    flags := LockVFS;
    fd := fd_get(currentFDTable, handle);
    status := CheckObjectAccess(fd, OBJECT_ACCESS_INFO or OBJECT_ACCESS_READ or OBJECT_ACCESS_WRITE);
    if status = eNone then begin
        if fd^.IsSymbolicLink then begin
            if fd^.LinkPending or (FindNamespaceIdentity(Root, fd^.LinkIdentity, otSYMLINK) <> nil) then kind := 3
            else status := eInvalidHandle;
        end else if fd^.IsDirectory then kind := 2
        else if fd^.DeviceOps <> nil then kind := 4
        else kind := 1;
    end;
    UnlockVFS(flags);
    GetObjectKind := status;
end;

function BeginVolumeMutation(fd : PFileDescriptor) : TError;
var
    flags  : uint32;
    status : TError;

begin
    status := eNone;
    flags := LockVFS;
    if (fd = nil) or fd^.ObjectDeleted then status := eInvalidHandle
    else if fd^.PositionBusy or fd_has_async(fd) then status := eFileInUse
    else if not PinVolumeHandle(fd) then status := eDeviceRemoved
    else begin
        fd^.PositionBusy := true;
        inc(CurrentProcess^.PendingStorageTransfers);
    end;
    UnlockVFS(flags);
    BeginVolumeMutation := status;
end;

procedure EndVolumeMutation(fd : PFileDescriptor);
begin
    EndDirectoryAccess(fd);
end;

function ResizeFileInternal(handle : TFileHandle; size : uint64; resetPosition : Boolean) : TError;
var
    fd     : PFileDescriptor;
    status : TError;

begin
    if size <> 0 then exit(eNotSupported);
    fd := fd_get(currentFDTable, handle);
    status := CheckObjectAccess(fd, OBJECT_ACCESS_WRITE);
    if status <> eNone then exit(status);
    if fd^.IsDirectory then exit(eNotSupported);
    if TOpenMode(fd^.OpenMode) = omRead then exit(eReadOnly);
    if (fd^.Volume = nil) or (fd^.Volume^.filesystem = nil) or
        (fd^.Volume^.filesystem^.clearFileCallback = nil) then exit(eNotSupported);
    status := BeginVolumeMutation(fd);
    if status <> eNone then exit(status);
    status := fd^.Volume^.filesystem^.clearFileCallback(fd^.Volume, fd^.Directory, fd^.FileName, fd^.FSPrivate);
    if status = eNone then begin
        fd^.DataSize := 0;
        if resetPosition then fd^.Position := 0;
        VFS_OnMutation(weModified, fd^.VFSDir, fd^.VFSDir, fd^.Volume, fd^.Directory);
    end else DirCache_Invalidate(fd^.Volume, nil);
    EndVolumeMutation(fd);
    ResizeFileInternal := status;
end;

function ClearFile(handle : TFileHandle) : TError;
begin
    ClearFile := ResizeFileInternal(handle, 0, true);
end;

function SetFileSize(handle : TFileHandle; size : uint64) : TError;
begin
    SetFileSize := ResizeFileInternal(handle, size, false);
end;

function FlushFile(handle : TFileHandle) : TError;
var
    fd     : PFileDescriptor;
    status : TError;

begin
    fd := fd_get(currentFDTable, handle);
    status := CheckObjectAccess(fd, OBJECT_ACCESS_WRITE);
    if status <> eNone then exit(status);
    if TOpenMode(fd^.OpenMode) = omRead then exit(eReadOnly);
    if (fd^.Volume = nil) or (fd^.Volume^.filesystem = nil) or (fd^.Volume^.filesystem^.flushFileCallback = nil) then exit(eNotSupported);
    status := BeginVolumeMutation(fd);
    if status <> eNone then exit(status);
    status := fd^.Volume^.filesystem^.flushFileCallback(fd^.Volume, fd^.Directory, fd^.FileName, fd^.FSPrivate);
    EndVolumeMutation(fd);
    FlushFile := status;
end;

function PrepareFileReplacement(handle : TFileHandle) : TError;
var
    fd     : PFileDescriptor;
    status : TError;

begin
    fd := fd_get(currentFDTable, handle);
    status := CheckObjectAccess(fd, OBJECT_ACCESS_WRITE);
    if status <> eNone then exit(status);
    if TOpenMode(fd^.OpenMode) = omRead then exit(eReadOnly);
    if (fd^.Volume <> nil) and (fd^.Volume^.filesystem <> nil) and fd^.Volume^.filesystem^.wholeValueReplacement then exit(eNone);
    PrepareFileReplacement := ClearFile(handle);
end;

function ResolveObjectPath(base : TFileHandle; path : PChar; var absolute : PChar) : TError;
var
    fd        : PFileDescriptor;
    temporary : PChar;

begin
    absolute := nil;
    if (path = nil) or (path^ = #0) then exit(eInvalidPath);
    if (base = 0) or (path^ = '/') then temporary := MakeAbsolutePath(path)
    else begin
        fd := fd_get(currentFDTable, base);
        if (fd = nil) or fd^.ObjectDeleted then exit(eInvalidHandle);
        if not fd^.IsDirectory then exit(eNotADirectory);
        if fd^.VFSDir = nil then exit(eInvalidPath);
        temporary := MakeAbsolutePathFrom(path, fd^.VFSDir);
    end;
    if temporary = nil then exit(eOutOfMemory);
    absolute := evaluatePath(temporary);
    kfree(void(temporary));
    if absolute = nil then exit(eOutOfMemory);
    ResolveObjectPath := eNone;
end;

function ResolveObjectParent(absolute : PChar; var volume : PStorage_Volume; var directory, name : PChar) : TError;
var
    index    : uint32;
    last     : uint32;
    parent   : PChar;
    relative : PChar;
    obj      : PVFSObject;

begin
    volume := nil;
    directory := nil;
    name := nil;
    last := 0;
    index := 0;
    while absolute[index] <> #0 do begin
        if absolute[index] = '/' then last := index;
        inc(index);
    end;
    if index <= last + 1 then exit(eInvalidPath);
    parent := vfsParentDir(absolute);
    if parent = nil then exit(eOutOfMemory);
    relative := nil;
    obj := GetObjectFromPathEx(parent, relative);
    kfree(void(parent));
    if (obj = nil) or (obj^.ObjectType <> otDRIVE) then begin
        if relative <> nil then kfree(void(relative));
        exit(eNotSupported);
    end;
    volume := PStorage_Volume(obj^.Reference);
    if not VolumeCanDispatch(volume) then begin
        if relative <> nil then kfree(void(relative));
        exit(eDeviceRemoved);
    end;
    if relative = nil then directory := stringCopy('')
    else begin
        index := 0;
        while relative[index] = '/' do inc(index);
        directory := stringCopy(@relative[index]);
        kfree(void(relative));
    end;
    name := stringCopy(@absolute[last + 1]);
    if (directory = nil) or (name = nil) then begin
        if directory <> nil then kfree(void(directory));
        if name <> nil then kfree(void(name));
        directory := nil;
        name := nil;
        exit(eOutOfMemory);
    end;
    ResolveObjectParent := eNone;
end;

procedure BindObjectAccess(handle : TFileHandle; access : uint32);
var
    fd : PFileDescriptor;

begin
    fd := fd_get(currentFDTable, handle);
    if fd = nil then exit;
    fd^.PublicHandle := true;
    fd^.PublicAccess := access;
end;

function OpenObject(base : TFileHandle; path : PChar; access, options, disposition : uint32; var handle : TFileHandle) : TError;
var
    absolute : PChar;
    status   : TError;
    mode     : TOpenMode;

begin
    handle := 0;
    if (access = 0) or ((access and not uint32(OBJECT_ACCESS_ALL)) <> 0) then exit(eInvalidArgument);
    if options > 2 then exit(eNotSupported);
    if (disposition <> 0) and (disposition <> 1) then exit(eNotSupported);
    if (disposition = 1) and ((access and OBJECT_ACCESS_WRITE) = 0) then exit(ePermissionDenied);
    status := ResolveObjectPath(base, path, absolute);
    if status <> eNone then exit(status);
    if options = 1 then begin
        if disposition <> 0 then status := eNotSupported
        else status := OpenVirtualLink(absolute, access, disposition, false, handle);
        kfree(void(absolute));
        exit(status);
    end;
    handle := OpenDirectory(absolute, @status);
    if (handle = 0) and (options = 0) and ((status = eNotADirectory) or (status = eDirectoryDoesNotExist) or (status = eFileDoesNotExist)) then begin
        mode := omRead;
        if (access and OBJECT_ACCESS_WRITE) <> 0 then mode := omReadWrite;
        handle := OpenFile(absolute, mode, @status);
    end;
    kfree(void(absolute));
    if handle = 0 then begin
        if status = eNone then status := eUnknown;
        exit(status);
    end;
    BindObjectAccess(handle, access);
    if disposition = 1 then status := PrepareFileReplacement(handle);
    if status <> eNone then begin
        CloseFile(handle);
        handle := 0;
    end;
    OpenObject := status;
end;

function CreateDirectoryObject(absolute : PChar; access : uint32; var handle : TFileHandle) : TError;
var
    flags    : uint32;
    table    : PFDTable;
    fd       : PFileDescriptor;
    volume   : PStorage_Volume;
    dir      : PChar;
    name     : PChar;
    relative : PChar;
    prefix   : PChar;
    fullPath : PChar;
    context  : Pointer;
    status   : TError;
    rawError : uint32;
    slot     : uint32;

begin
    handle := 0;
    status := ResolveObjectParent(absolute, volume, dir, name);
    if status <> eNone then exit(status);
    table := currentFDTable;
    slot := fd_alloc(table);
    if slot = 0 then status := eTooManyOpenFiles
    else if (volume^.filesystem^.createDirectoryHandleCallback = nil) and
        ((volume^.filesystem^.createDirCallback = nil) or (volume^.filesystem^.openDirectoryCallback <> nil)) then status := eNotSupported;
    relative := nil;
    fullPath := nil;
    if status = eNone then begin
        fullPath := stringCopy(absolute);
        if dir^ = #0 then relative := stringCopy(name)
        else begin
            prefix := stringConcat(dir, '/');
            if prefix <> nil then begin
                relative := stringConcat(prefix, name);
                kfree(void(prefix));
            end;
        end;
        if (relative = nil) or (fullPath = nil) then status := eOutOfMemory;
    end;
    if status <> eNone then begin
        if relative <> nil then kfree(void(relative));
        if fullPath <> nil then kfree(void(fullPath));
        kfree(void(dir));
        kfree(void(name));
        exit(status);
    end;
    fd := @table^.Entries[slot - 1];
    memset(uint32(fd), 0, SizeOf(TFileDescriptor));
    fd^.Volume := volume;
    fd^.Directory := relative;
    fd^.VFSDir := fullPath;
    fd^.IsDirectory := true;
    fd^.PublicHandle := true;
    fd^.PublicAccess := access;
    fd^.InUse := true;
    if not PinVolumeHandle(fd) then status := eDeviceRemoved
    else begin
        context := nil;
        flags := LockVFS;
        inc(CurrentProcess^.PendingStorageTransfers);
        UnlockVFS(flags);
        if volume^.filesystem^.createDirectoryHandleCallback <> nil then
            status := volume^.filesystem^.createDirectoryHandleCallback(volume, dir, name, context)
        else begin
            rawError := Ord(eUnknown);
            volume^.filesystem^.createDirCallback(volume, dir, name, $10, @rawError);
            if rawError <= Ord(High(TError)) then status := TError(rawError) else status := eUnknown;
        end;
        fd^.FSPrivate := context;
        fd^.FSCloseHook := Pointer(volume^.filesystem^.closeDirectoryCallback);
        if status = eNone then VFS_OnMutation(weCreated, absolute, absolute, volume, dir);
        fd_end_async(fd);
        flags := LockVFS;
        dec(CurrentProcess^.PendingStorageTransfers);
        UnlockVFS(flags);
    end;
    kfree(void(dir));
    kfree(void(name));
    if status = eNone then handle := slot else fd_close(table, slot);
    if CurrentProcess^.PendingMsg = smKill then proc.mgr.proc_exit(High(uint32));
    CreateDirectoryObject := status;
end;

function CreateObject(base : TFileHandle; path : PChar; kind, access, options, disposition : uint32; var handle : TFileHandle) : TError;
var
    absolute : PChar;
    status   : TError;
    volume   : PStorage_Volume;
    dir      : PChar;
    name     : PChar;
    fd       : PFileDescriptor;
    pending  : Boolean;

begin
    handle := 0;
    if (access = 0) or ((access and not uint32(OBJECT_ACCESS_ALL)) <> 0) then exit(eInvalidArgument);
    if (options <> 0) and (options <> 2) and not ((kind = 3) and (options = 1)) then exit(eNotSupported);
    if (disposition < 2) or (disposition > 4) then exit(eInvalidArgument);
    if (kind <> 1) and (kind <> 2) and (kind <> 3) then exit(eNotSupported);
    if (kind = 1) and ((access and OBJECT_ACCESS_WRITE) = 0) then exit(ePermissionDenied);
    if (kind = 1) and (options = 2) then exit(eNotADirectory);
    if (kind = 2) and (disposition = 4) then exit(eNotSupported);
    status := ResolveObjectPath(base, path, absolute);
    if status <> eNone then exit(status);
    if kind = 3 then begin
        if options = 2 then status := eNotADirectory
        else if (access and OBJECT_ACCESS_WRITE_INFO) = 0 then status := ePermissionDenied
        else status := OpenVirtualLink(absolute, access, disposition, true, handle);
    end else if kind = 2 then begin
        status := CreateDirectoryObject(absolute, access, handle);
        if (status = eAlreadyExists) or (status = eDirectoryAlreadyExists) then
            if disposition = 3 then begin
                handle := OpenDirectory(absolute, @status);
                if handle <> 0 then BindObjectAccess(handle, access);
            end;
    end else begin
        status := ResolveObjectParent(absolute, volume, dir, name);
        if status = eNone then begin
            if (disposition = 2) and (volume^.filesystem^.createExclusiveCallback = nil) then status := eNotSupported;
            kfree(void(dir));
            kfree(void(name));
        end;
        if status = eNone then begin
            handle := OpenFile(absolute, omCreate, @status);
            if handle <> 0 then begin
                BindObjectAccess(handle, access);
                fd := fd_get(currentFDTable, handle);
                if (fd = nil) or (fd^.Volume <> volume) then status := eInvalidPath
                else if disposition = 2 then status := volume^.filesystem^.createExclusiveCallback(volume, fd^.FSPrivate)
                else if disposition = 4 then begin
                    pending := false;
                    if volume^.filesystem^.pendingCreateCallback <> nil then pending := volume^.filesystem^.pendingCreateCallback(volume, fd^.FSPrivate);
                    if not pending then status := PrepareFileReplacement(handle);
                end;
            end else if status = eNone then status := eUnknown;
        end;
    end;
    kfree(void(absolute));
    if (status <> eNone) and (handle <> 0) then begin
        CloseFile(handle);
        handle := 0;
    end;
    CreateObject := status;
end;

function DeleteVirtualLink(handle : TFileHandle) : TError;
var
    flags      : uint32;
    fd         : PFileDescriptor;
    link       : PVFSObject;
    parentPath : PChar;
    linkPath   : PChar;
    status     : TError;

begin
    parentPath := nil;
    linkPath := nil;
    flags := LockVFS;
    fd := fd_get(currentFDTable, handle);
    status := CheckObjectAccess(fd, OBJECT_ACCESS_DELETE);
    if status = eNone then begin
        if fd^.LinkPending then fd^.ObjectDeleted := true
        else begin
            link := FindNamespaceIdentity(Root, fd^.LinkIdentity, otSYMLINK);
            if link = nil then status := eInvalidHandle
            else begin
                parentPath := getAbsolutePath(link^.Parent);
                linkPath := getAbsolutePath(link);
                core.ds.hashmap.delete(PHashMap(link^.Parent^.Reference), link^.ObjectName, false);
                FreeVFSObjTree(link);
                fd^.ObjectDeleted := true;
            end;
        end;
    end;
    UnlockVFS(flags);
    if linkPath <> nil then begin
        VFS_OnMutation(weDeleted, parentPath, linkPath, nil, nil);
        kfree(void(linkPath));
    end;
    if parentPath <> nil then kfree(void(parentPath));
    DeleteVirtualLink := status;
end;

function RenameVirtualLink(handle, base : TFileHandle; path : PChar; options : uint32) : TError;
var
    flags      : uint32;
    fd         : PFileDescriptor;
    link       : PVFSObject;
    parent     : PVFSObject;
    destination : PVFSObject;
    name       : PChar;
    nameCopy   : PChar;
    absolute   : PChar;
    oldParent  : PChar;
    oldPath    : PChar;
    newParent  : PChar;
    status     : TError;

begin
    status := ResolveObjectPath(base, path, absolute);
    if status <> eNone then exit(status);
    oldParent := nil;
    oldPath := nil;
    newParent := nil;
    flags := LockVFS;
    fd := fd_get(currentFDTable, handle);
    status := CheckObjectAccess(fd, OBJECT_ACCESS_RENAME);
    if status = eNone then begin
        if fd^.LinkPending then status := eDeviceNotReady
        else begin
            link := FindNamespaceIdentity(Root, fd^.LinkIdentity, otSYMLINK);
            if link = nil then status := eInvalidHandle
            else status := ResolveVirtualLeaf(absolute, parent, destination, name);
            if (status = eNone) and (destination <> link) then begin
                if (destination <> nil) and ((options = 0) or (destination^.ObjectType <> otSYMLINK)) then status := eAlreadyExists
                else begin
                    nameCopy := PChar(kalloc(stringSize(name) + 1));
                    if nameCopy = nil then status := eOutOfMemory
                    else begin
                        memcpy(uint32(name), uint32(nameCopy), stringSize(name) + 1);
                        oldParent := getAbsolutePath(link^.Parent);
                        oldPath := getAbsolutePath(link);
                        newParent := getAbsolutePath(parent);
                        if destination <> nil then begin
                            core.ds.hashmap.delete(PHashMap(parent^.Reference), name, false);
                            FreeVFSObjTree(destination);
                        end;
                        core.ds.hashmap.add(PHashMap(parent^.Reference), name, void(link));
                        core.ds.hashmap.delete(PHashMap(link^.Parent^.Reference), link^.ObjectName, false);
                        kfree(void(link^.ObjectName));
                        link^.ObjectName := nameCopy;
                        link^.Parent := parent;
                    end;
                end;
            end;
        end;
    end;
    UnlockVFS(flags);
    if oldPath <> nil then begin
        VFS_OnMutation(weRenamed, oldParent, oldPath, nil, nil);
        VFS_OnMutation(weRenamed, newParent, absolute, nil, nil);
        kfree(void(oldPath));
    end;
    if oldParent <> nil then kfree(void(oldParent));
    if newParent <> nil then kfree(void(newParent));
    kfree(void(absolute));
    RenameVirtualLink := status;
end;

function DeleteObject(handle : TFileHandle) : TError;
var
    fd     : PFileDescriptor;
    status : TError;

begin
    fd := fd_get(currentFDTable, handle);
    if (fd = nil) or fd^.ObjectDeleted then exit(eInvalidHandle);
    if not fd^.PublicHandle or ((fd^.PublicAccess and OBJECT_ACCESS_DELETE) = 0) then exit(ePermissionDenied);
    if fd^.IsSymbolicLink then exit(DeleteVirtualLink(handle));
    if (fd^.Volume = nil) or (fd^.Volume^.filesystem = nil) or (fd^.Volume^.filesystem^.deleteHandleCallback = nil) then exit(eNotSupported);
    status := BeginVolumeMutation(fd);
    if status <> eNone then exit(status);
    status := fd^.Volume^.filesystem^.deleteHandleCallback(fd^.Volume, fd^.FSPrivate);
    if status = eNone then begin
        fd^.ObjectDeleted := true;
        VFS_OnMutation(weDeleted, fd^.VFSDir, fd^.VFSDir, fd^.Volume, fd^.Directory);
    end;
    EndVolumeMutation(fd);
    DeleteObject := status;
end;

function RenameObject(handle, base : TFileHandle; path : PChar; options : uint32) : TError;
var
    fd       : PFileDescriptor;
    absolute : PChar;
    volume   : PStorage_Volume;
    dir      : PChar;
    name     : PChar;
    newDir   : PChar;
    newPath  : PChar;
    prefix   : PChar;
    status   : TError;

begin
    if options > 1 then exit(eInvalidArgument);
    fd := fd_get(currentFDTable, handle);
    if (fd = nil) or fd^.ObjectDeleted then exit(eInvalidHandle);
    if not fd^.PublicHandle or ((fd^.PublicAccess and OBJECT_ACCESS_RENAME) = 0) then exit(ePermissionDenied);
    if fd^.IsSymbolicLink then exit(RenameVirtualLink(handle, base, path, options));
    if (fd^.Volume = nil) or (fd^.Volume^.filesystem = nil) or (fd^.Volume^.filesystem^.renameHandleCallback = nil) then exit(eNotSupported);
    status := BeginVolumeMutation(fd);
    if status <> eNone then exit(status);
    status := ResolveObjectPath(base, path, absolute);
    if status <> eNone then begin
        EndVolumeMutation(fd);
        exit(status);
    end;
    status := ResolveObjectParent(absolute, volume, dir, name);
    newDir := nil;
    newPath := nil;
    if (status = eNone) and (volume <> fd^.Volume) then status := eNotSupported;
    if status = eNone then begin
        if fd^.IsDirectory then begin
            newPath := stringCopy(absolute);
            if dir^ = #0 then newDir := stringCopy(name)
            else begin
                prefix := stringConcat(dir, '/');
                if prefix <> nil then begin
                    newDir := stringConcat(prefix, name);
                    kfree(void(prefix));
                end;
            end;
        end else begin
            newDir := stringCopy(dir);
            newPath := vfsParentDir(absolute);
        end;
        if (newDir = nil) or (newPath = nil) then status := eOutOfMemory;
    end;
    if status = eNone then begin
            status := volume^.filesystem^.renameHandleCallback(volume, dir, name, fd^.FSPrivate, options = 1);
            if status = eNone then begin
                VFS_OnMutation(weRenamed, fd^.VFSDir, fd^.VFSDir, volume, fd^.Directory);
                kfree(void(fd^.Directory));
                kfree(void(fd^.VFSDir));
                fd^.Directory := newDir;
                fd^.VFSDir := newPath;
                newDir := nil;
                newPath := nil;
                if not fd^.IsDirectory then begin
                    kfree(void(fd^.FileName));
                    fd^.FileName := name;
                    name := nil;
                end;
                VFS_OnMutation(weRenamed, absolute, absolute, volume, dir);
            end;
    end;
    if newDir <> nil then kfree(void(newDir));
    if newPath <> nil then kfree(void(newPath));
    if dir <> nil then kfree(void(dir));
    if name <> nil then kfree(void(name));
    kfree(void(absolute));
    EndVolumeMutation(fd);
    RenameObject := status;
end;

function CloseFile(Filehandle : TFileHandle) : TError;
var
    fd : PFileDescriptor;
begin
    debug.tracer.push_trace('driver.storage.vfs.CloseFile.enter');
    fd := fd_get(currentFDTable, FileHandle);
    if fd = nil then
        CloseFile := eInvalidHandle
    else if fd_has_async(fd) and (fd^.HandleRefs <= 1) then
        CloseFile := eFileInUse
    else if fd_close(currentFDTable, FileHandle) then
        CloseFile := eNone
    else
        CloseFile := eInvalidHandle;
    debug.tracer.push_trace('driver.storage.vfs.CloseFile.exit');
end;

function DuplicateFile(handle : TFileHandle; var duplicateHandle : TFileHandle) : TError;
begin
    DuplicateFile := fd_duplicate(currentFDTable, handle, duplicateHandle);
end;

function FileSize(Filename : pchar; error : PError) : uint32;
var
    fError  : TError;
    fHandle : TFileHandle;
    fd      : PFileDescriptor;
begin
    debug.tracer.push_trace('driver.storage.vfs.FileSize.enter');
    FileSize := 0;
    if error <> nil then error^ := eUnknown;

    fHandle := OpenFile(Filename, omRead, @fError);
    if (fHandle <> 0) and (fError = eNone) then begin
        fd := fd_get(currentFDTable, fHandle);
        if fd <> nil then
            FileSize := fd^.DataSize;
        if error <> nil then error^ := eNone;
        CloseFile(fHandle);
    end;
    debug.tracer.push_trace('driver.storage.vfs.FileSize.exit');
end;

{ === Async public API === }

{ WriteFileAsync — set up a write and return immediately.
  Callers must keep Buffer alive until Callback fires.
  BytesWritten may be nil; when provided it is filled before Callback. }
procedure WriteFileAsyncInternal(handle : TFileHandle; position : uint32; buffer : PUInt8; length : uint32; bytesWritten : PUInt32; callback : TIOCallback; callbackData : Pointer; strict : Boolean);
var
    fd       : PFileDescriptor;
    vol      : PStorage_Volume;
    padSize  : uint32;
    ctx      : PVFSWriteAsyncCtx;
    status   : TError;
    empty    : uint8;
begin
    debug.tracer.push_trace('driver.storage.vfs.WriteFileAsync.enter');
    if BytesWritten <> nil then BytesWritten^ := 0;

    fd := fd_get(currentFDTable, handle);
    if strict then begin
        status := CheckObjectAccess(fd, OBJECT_ACCESS_WRITE);
        if status <> eNone then begin
            if callback <> nil then callback(status, callbackData);
            exit;
        end;
    end;
    if fd = nil then begin
        if Callback <> nil then Callback(eInvalidHandle, CallbackData);
        exit;
    end;
    if fd^.IsDirectory or fd^.IsSymbolicLink then begin
        if Callback <> nil then Callback(eNotSupported, CallbackData);
        exit;
    end;

    if (TOpenMode(fd^.OpenMode) <> omWrite) and (TOpenMode(fd^.OpenMode) <> omCreate) and (TOpenMode(fd^.OpenMode) <> omReadWrite) then begin
        if Callback <> nil then Callback(eReadOnly, CallbackData);
        exit;
    end;

    if (buffer = nil) and (not strict or (length <> 0)) then begin
        if Callback <> nil then Callback(eInvalidArgument, CallbackData);
        exit;
    end;
    if strict and (uint64(position) + length > High(uint32)) then begin
        if callback <> nil then callback(eOutOfRange, callbackData);
        exit;
    end;
    if buffer = nil then begin
        empty := 0;
        buffer := @empty;
    end;

    { Device dispatch: sync call + immediate callback }
    if fd^.DeviceOps <> nil then begin
        if strict and (PVFSDeviceOps(fd^.DeviceOps)^.Write = nil) then begin
            if callback <> nil then callback(eNotSupported, callbackData);
            exit;
        end;
        if PVFSDeviceOps(fd^.DeviceOps)^.Write <> nil then
            padSize := PVFSDeviceOps(fd^.DeviceOps)^.Write(fd^.DeviceData, Position, Buffer, Length)
        else
            padSize := 0;

        if BytesWritten <> nil then BytesWritten^ := padSize;
        status := eNone;
        if strict and (padSize = 0) then status := eTransferUnknown;
        if Callback <> nil then Callback(status, CallbackData);
        debug.tracer.push_trace('driver.storage.vfs.WriteFileAsync.exit');
        exit;
    end;

    vol := fd^.Volume;
    if (vol = nil) or (vol^.filesystem = nil) then begin
        if Callback <> nil then Callback(eInvalidArgument, CallbackData);
        exit;
    end;
    if strict and (length = 0) and (vol^.filesystem^.writeOffsetStatusCallback = nil) then begin
        status := eNotSupported;
        if vol^.filesystem^.positionedIO and (vol^.device <> nil) then status := eNone;
        if callback <> nil then callback(status, callbackData);
        exit;
    end;

    { Invalidate directory cache before dispatching the write.  The file
      browser (and any other caller) only re-reads directory listings after
      the completion callback fires, by which time the disk write has
      finished and the fresh read will return the updated listing. }
    if vol^.device <> nil then
        VFS_OnMutation(weModified, fd^.VFSDir, fd^.VFSDir, vol, fd^.Directory);

    if strict and (vol^.filesystem^.writeOffsetStatusCallback <> nil) then begin
        if not PinVolumeHandle(fd) then begin
            if callback <> nil then callback(eDeviceRemoved, callbackData);
            exit;
        end;
        padSize := 0;
        status := vol^.filesystem^.writeOffsetStatusCallback(vol, fd^.Directory, fd^.FileName,
            position, PUInt32(buffer), length, fd^.FSPrivate, padSize);
        if (status = eNone) and (vol^.device = nil) then
            VFS_OnMutation(weModified, fd^.VFSDir, fd^.VFSDir, vol, fd^.Directory);
        if (padSize > 0) and (position + padSize > fd^.DataSize) then fd^.DataSize := position + padSize;
        fd_end_async(fd);
        if bytesWritten <> nil then bytesWritten^ := padSize;
        if callback <> nil then callback(status, callbackData);
    end else if vol^.filesystem^.writeOffsetAsyncCallback <> nil then begin
        if not PinVolumeHandle(fd) then begin
            if Callback <> nil then Callback(eInvalidHandle, CallbackData);
            debug.tracer.push_trace('driver.storage.vfs.WriteFileAsync.exit');
            exit;
        end;
        ctx := PVFSWriteAsyncCtx(kalloc(sizeof(TVFSWriteAsyncCtx)));
        if ctx = nil then begin
            fd_end_async(fd);
            if Callback <> nil then Callback(eOutOfMemory, CallbackData);
            debug.tracer.push_trace('driver.storage.vfs.WriteFileAsync.exit');
            exit;
        end;
        memset(uint32(ctx), 0, sizeof(TVFSWriteAsyncCtx));
        ctx^.FD              := fd;
        ctx^.Position        := Position;
        ctx^.BytesWrittenPtr := BytesWritten;
        ctx^.UserCallback    := Callback;
        ctx^.UserData        := CallbackData;
        vol^.filesystem^.writeOffsetAsyncCallback(
            vol, fd^.Directory, fd^.FileName,
            Position, puint32(Buffer), Length, fd^.FSPrivate, @ctx^.BytesWritten,
            @vfs_write_complete, ctx);
    end else if vol^.filesystem^.writeOffsetCallback <> nil then begin
        if not PinVolumeHandle(fd) then begin
            if Callback <> nil then Callback(eDeviceRemoved, CallbackData);
            exit;
        end;
        padSize := vol^.filesystem^.writeOffsetCallback(
            vol, fd^.Directory, fd^.FileName,
            Position, puint32(Buffer), Length, fd^.FSPrivate);
        if (vol^.device = nil) and (padSize = Length) then
            VFS_OnMutation(weModified, fd^.VFSDir, fd^.VFSDir, vol, fd^.Directory);
        if padSize > 0 then begin
            if Position + padSize > fd^.DataSize then
                fd^.DataSize := Position + padSize;
        end;
        fd_end_async(fd);
        if BytesWritten <> nil then BytesWritten^ := padSize;
        status := eNone;
        if strict and (padSize = 0) and (length <> 0) then status := eTransferUnknown;
        if Callback <> nil then Callback(status, CallbackData);
    end else begin
        if Callback <> nil then Callback(eNotSupported, CallbackData);
    end;

    debug.tracer.push_trace('driver.storage.vfs.WriteFileAsync.exit');
end;

procedure WriteFileAsync(FileHandle : TFileHandle; Position : uint32; Buffer : puint8; Length : uint32; BytesWritten : puint32; Callback : TIOCallback; CallbackData : pointer);
begin
    WriteFileAsyncInternal(FileHandle, Position, Buffer, Length, BytesWritten, Callback, CallbackData, false);
end;

{ OpenFileAsync — resolve the path, allocate an FD, query file size.
  OutHandle is set before returning; the FD is not usable until Callback fires.
  If OpenMode is write-only, Callback fires immediately (no disk read). }
procedure OpenFileAsync(Filename : pchar; OpenMode : TOpenMode; var OutHandle : TFileHandle; Error : PError; Callback : TIOCallback; CallbackData : pointer);
var
    tbl     : PFDTable;
    slot    : uint32;
    fd      : PFileDescriptor;
    vol     : PStorage_Volume;
    dir     : pchar;
    fname   : pchar;
    openError : TError;
begin
    debug.tracer.push_trace('driver.storage.vfs.OpenFileAsync.enter');
    OutHandle := 0;
    if Error <> nil then Error^ := eUnknown;

    if (Filename = nil) or (Filename[0] = char(0)) then begin
        if Error <> nil then Error^ := eInvalidPath;
        if Callback <> nil then Callback(eInvalidPath, CallbackData);
        exit;
    end;

    tbl := currentFDTable;
    if tbl = nil then begin
        if Callback <> nil then Callback(eUnknown, CallbackData);
        exit;
    end;

    slot := fd_alloc(tbl);
    if slot = 0 then begin
        if Error <> nil then Error^ := eTooManyOpenFiles;
        if Callback <> nil then Callback(eTooManyOpenFiles, CallbackData);
        exit;
    end;

    if OpenDeviceFile(Filename, OpenMode, @tbl^.Entries[slot - 1]) then begin
        OutHandle := slot;
        if Error <> nil then Error^ := eNone;
        if Callback <> nil then Callback(eNone, CallbackData);
        debug.tracer.push_trace('driver.storage.vfs.OpenFileAsync.exit');
        exit;
    end;

    if not ResolveFilePath(Filename, PPStorage_Volume(@vol), PPChar(@dir), PPChar(@fname)) then begin
        if Error <> nil then Error^ := eFileDoesNotExist;
        if Callback <> nil then Callback(eFileDoesNotExist, CallbackData);
        exit;
    end;

    if (fname = nil) or (fname[0] = char(0)) then begin
        if Error <> nil then Error^ := eInvalidFileName;
        if Callback <> nil then Callback(eInvalidFileName, CallbackData);
        if dir <> nil then kfree(void(dir));
        if fname <> nil then kfree(void(fname));
        exit;
    end;

    fd := @tbl^.Entries[slot - 1];
    fd^.InUse     := true;
    fd^.Volume    := vol;
    fd^.Directory := dir;
    fd^.FileName  := fname;
    fd^.VFSDir    := vfsParentDir(Filename);
    fd^.OpenMode  := uint8(ord(OpenMode));
    fd^.DataSize  := 0;
    fd^.FSPrivate   := nil;
    fd^.FSCloseHook := nil;
    OutHandle := slot;

    if (vol^.filesystem <> nil) and ((vol^.filesystem^.openFileCallback <> nil) or
       (vol^.filesystem^.openFileModeCallback <> nil) or
       (vol^.filesystem^.openFileAccessCallback <> nil)) then begin
        if not PinVolumeHandle(fd) then begin
            fd_close(tbl, slot);
            if Error <> nil then Error^ := eDeviceRemoved;
            OutHandle := 0;
            if Callback <> nil then Callback(eDeviceRemoved, CallbackData);
            exit;
        end;
        if (OpenMode = omCreate) or (OpenMode = omWrite) then
            openError := eInvalidFileName
        else openError := eFileDoesNotExist;
        if vol^.filesystem^.openFileAccessCallback <> nil then
            fd^.FSPrivate := vol^.filesystem^.openFileAccessCallback(vol, dir, fname,
                OpenMode <> omRead, (OpenMode = omCreate) or (OpenMode = omWrite),
                fd^.DataSize, openError)
        else if vol^.filesystem^.openFileModeCallback <> nil then
            fd^.FSPrivate := vol^.filesystem^.openFileModeCallback(vol, dir, fname,
                (OpenMode = omCreate) or ((OpenMode = omWrite) and (vol^.device <> nil)),
                fd^.DataSize)
        else fd^.FSPrivate := vol^.filesystem^.openFileCallback(vol, dir, fname, fd^.DataSize);
        if fd^.FSPrivate = nil then begin
            fd_end_async(fd);
            if Error <> nil then Error^ := openError;
            fd_close(tbl, slot);
            OutHandle := 0;
            if Callback <> nil then Callback(openError, CallbackData);
            debug.tracer.push_trace('driver.storage.vfs.OpenFileAsync.exit');
            exit;
        end;
        if vol^.filesystem^.closeFileCallback <> nil then
            fd^.FSCloseHook := pointer(vol^.filesystem^.closeFileCallback);
        fd_end_async(fd);
        if Error <> nil then Error^ := eNone;
        if Callback <> nil then Callback(eNone, CallbackData);
    end else if (OpenMode = omRead) or (OpenMode = omReadWrite) then begin
        if (vol^.filesystem <> nil) and (vol^.filesystem^.fileSizeCallback <> nil) then begin
            fd^.DataSize := vol^.filesystem^.fileSizeCallback(vol, dir, fname);
            if Error <> nil then Error^ := eNone;
        end else begin
            if OpenMode = omReadWrite then begin
                if Error <> nil then Error^ := eNone;
            end else begin
                if Error <> nil then Error^ := eFileDoesNotExist;
                fd^.InUse := false;
                kfree(void(dir));
                kfree(void(fname));
                fd^.Directory := nil;
                fd^.FileName  := nil;
                OutHandle := 0;
            end;
        end;
        if Callback <> nil then Callback(Error^, CallbackData);
    end else begin
        if Error <> nil then Error^ := eNone;
        if Callback <> nil then Callback(eNone, CallbackData);
    end;

    debug.tracer.push_trace('driver.storage.vfs.OpenFileAsync.exit');
end;

function PathValid(Path : pchar) : TIsPathValid;
var
    Obj : PVFSObject;
    ObjPath : pchar;
    RelPath : pchar;
    AbsPath : pchar;
    CopyPath : pchar;
    MntPath  : pchar;
    volRel   : pchar;
    pvVol    : PStorage_Volume;
    pvStatus : puint32;
    pvDirList: PLinkedListBase;
    pvSplitRel  : PLinkedListBase;
    pvSegCount  : uint32;
    pvIdx       : uint32;
    pvLeafName  : pchar;
    pvParentDir : pchar;
    pvTmpConcat : pchar;
    pvEntry     : PDirectory_Entry;

begin
    debug.tracer.push_trace('driver.storage.vfs.PathValid.enter');
    PathValid:= pvInvalid;
    volRel := nil;
    Obj:= GetObjectFromPathEx(Path, volRel);
    if Obj <> nil then begin
        Case Obj^.ObjectType of
            otVDIRECTORY:begin
                PathValid:= pvDirectory;
            end;
            otDRIVE:begin
                RelPath := volRel;
                volRel := nil; { ownership transferred to RelPath }
                if RelPath = nil then begin
                    RelPath := stringNew(1);
                    RelPath[0] := '/';
                end;
                pvVol := PStorage_Volume(Obj^.Reference);
                { Verify the path exists on the volume }
                if (pvVol^.filesystem <> nil) and (pvVol^.filesystem^.readDirCallback <> nil) then begin
                    { If RelPath is just '/' we're at volume root — always valid }
                    if StringEquals(RelPath, '/') then begin
                        PathValid := pvDirectory;
                    end else begin
                        { Split RelPath into parent directory and leaf name,
                          then list the parent and look for the leaf entry. }
                        pvSplitRel := STRLL_FromString(RelPath, '/');
                        pvSegCount := STRLL_Size(pvSplitRel);
                        if pvSegCount = 0 then begin
                            PathValid := pvInvalid;
                        end else begin
                            pvLeafName := STRLL_Get(pvSplitRel, pvSegCount - 1);
                            { Build parent directory path from all segments except the last }
                            if pvSegCount <= 1 then begin
                                pvParentDir := stringNew(1);
                                pvParentDir[0] := '/';
                            end else begin
                                pvParentDir := stringNew(0);
                                for pvIdx := 0 to pvSegCount - 2 do begin
                                    if stringSize(pvParentDir) > 0 then begin
                                        pvTmpConcat := stringConcat(pvParentDir, '/');
                                        kfree(void(pvParentDir));
                                        pvParentDir := pvTmpConcat;
                                    end;
                                    pvTmpConcat := stringConcat(pvParentDir, STRLL_Get(pvSplitRel, pvIdx));
                                    kfree(void(pvParentDir));
                                    pvParentDir := pvTmpConcat;
                                end;
                            end;
                            { List parent directory }
                            pvStatus := puint32(kalloc(4));
                            pvStatus^ := 0;
                            pvDirList := pvVol^.filesystem^.readDirCallback(pvVol, pvParentDir, pvStatus);
                            PathValid := pvInvalid;
                            if (pvDirList <> nil) and (pvStatus^ = 0) and (LL_Size(pvDirList) > 0) then begin
                                for pvIdx := 0 to LL_Size(pvDirList) - 1 do begin
                                    pvEntry := PDirectory_Entry(LL_Get(pvDirList, pvIdx));
                                    if (pvEntry <> nil) and (pvEntry^.fileName <> nil) then begin
                                        if stringEquals(pvEntry^.fileName, pvLeafName) then begin
                                            case pvEntry^.entryType of
                                                fileEntry:      PathValid := pvFile;
                                                directoryEntry: PathValid := pvDirectory;
                                                mountEntry:     PathValid := pvDirectory;
                                            end;
                                            break;
                                        end;
                                    end;
                                end;
                                { Free entry file names and list }
                                for pvIdx := 0 to LL_Size(pvDirList) - 1 do begin
                                    pvEntry := PDirectory_Entry(LL_Get(pvDirList, pvIdx));
                                    if (pvEntry <> nil) and (pvEntry^.fileName <> nil) then
                                        kfree(void(pvEntry^.fileName));
                                end;
                                LL_Free(pvDirList);
                            end else if pvDirList <> nil then
                                LL_Free(pvDirList);
                            kfree(puint32(pvStatus));
                            kfree(void(pvParentDir));
                        end;
                        STRLL_Free(pvSplitRel);
                    end;
                end else
                    PathValid := pvInvalid;
                kfree(void(RelPath));
            end; 
            otDEVICE:begin
                PathValid:= pvFile;
            end;
            otFILE, otVFILE:begin
                PathValid:= pvFile;
            end; 
            otMOUNT:begin
                { Get the absolute path of this object, i.e. /mnt/mount1 }
                ObjPath:= getAbsolutePath(Obj);                      
                { Make our path relative, i.e. /mnt/mount1/myfile becomes /myfile }
                RelPath:= makeRelative(Path, ObjPath);
                if RelPath = nil then begin
                    kfree(void(ObjPath));
                    PathValid:= pvInvalid;
                    debug.tracer.push_trace('driver.storage.vfs.PathValid.exit');
                    exit;
                end;
                { Grab the Redirect Path i.e. /disk/disk1 }
                MntPath:= PVFSMount(Obj^.Reference)^.Path;
                if MntPath = nil then begin
                    kfree(void(RelPath));
                    kfree(void(ObjPath));
                    PathValid := pvInvalid;
                    debug.tracer.push_trace('driver.storage.vfs.PathValid.exit');
                    exit;
                end;
                { Ensure that if there isn't a '/' between the RelPath & MntPath we add one }
                If (StringSize(MntPath) > 0) and
                   (MntPath[StringSize(MntPath)-1] <> '/') and (RelPath[0] <> '/') then
                    CopyPath:= StringConcat(MntPath, '/')
                else
                    CopyPath:= StringCopy(MntPath);
                { Concat CopyPath + RelPath, i.e. above examples would become /disk/disk1/myfile }
                AbsPath:= StringConcat(CopyPath, RelPath);
                { Recursively call PathValid on our new path }
                PathValid:= PathValid(AbsPath);
                { Free everything we allocated }
                kfree(void(AbsPath));
                kfree(void(RelPath));
                kfree(void(CopyPath));
                kfree(void(ObjPath));
            end;
        end;
    end;
    if volRel <> nil then kfree(void(volRel));
    debug.tracer.push_trace('driver.storage.vfs.PathValid.exit');
end;

function ChangeDirectory(Path : pchar) : TIsPathValid;
var
    TempPath : pchar;
    AbsPath : pchar;
    Validity : TIsPathValid;

begin
    debug.tracer.push_trace('driver.storage.vfs.ChangeDirectory.enter');
    TempPath:= MakeAbsolutePath(Path);
    AbsPath:= evaluatePath(TempPath);
    kfree(void(TempPath));
    Validity:= PathValid(AbsPath);
    if (Validity = pvDirectory) then begin
        ChangeCurrentDirectoryValue(AbsPath);
    end;
    ChangeDirectory:= Validity;
    kfree(void(AbsPath));
    debug.tracer.push_trace('driver.storage.vfs.ChangeDirectory.exit');
end;

{ VFS Functions }

function NewVirtualDirectoryLocked(Path : pchar) : TError;
var
    AbsPath               : pchar;
    SplitPath             : PLinkedListBase;
    ParentDirectoryPath   : pchar;
    ObjectName            : pchar;
    splitSize             : uint32;
    Obj                   : PVFSObject;
    Map                   : PHashMap;
    Entry                 : PVFSObject;
    Key                   : pchar;

begin
    debug.tracer.push_trace('driver.storage.vfs.NewVirtualDirectoryLocked.enter');
    NewVirtualDirectoryLocked := eUnknown;

    AbsPath := MakeAbsolutePath(Path);
    SplitPath := STRLL_FromString(AbsPath, '/');
    kfree(void(AbsPath));

    splitSize := STRLL_Size(SplitPath);
    if splitSize = 0 then begin
        STRLL_Free(SplitPath);
        NewVirtualDirectoryLocked := eInvalidPath;
        debug.tracer.push_trace('driver.storage.vfs.NewVirtualDirectoryLocked.exit');
        exit;
    end;

    ObjectName := STRLL_Get(SplitPath, splitSize - 1);
    ParentDirectoryPath := CombineToAbsolutePath(SplitPath, splitSize - 1);
    Obj := GetObjectFromPath(ParentDirectoryPath);
    kfree(void(ParentDirectoryPath));

    if Obj = nil then begin
        NewVirtualDirectoryLocked := eDirectoryDoesNotExist;
    end else begin
        Case Obj^.ObjectType of
            otDRIVE, otDEVICE, otVFILE:begin
                NewVirtualDirectoryLocked := eNotADirectory;
                STRLL_Free(SplitPath);
                debug.tracer.push_trace('driver.storage.vfs.NewVirtualDirectoryLocked.shortexit');
                exit;
            end;
        end;
        Map := PHashMap(Obj^.Reference);
        Key := STRLL_Get(SplitPath, STRLL_Size(SplitPath) - 1);
        Entry := PVFSObject(core.ds.hashmap.get(Map, Key));
        If Entry = nil then begin
            Entry := createVirtualDirectory();
            Entry^.ObjectName := stringCopy(ObjectName);
            Entry^.Parent := Obj;
            core.ds.hashmap.add(Map, stringCopy(Key), void(Entry));
            NewVirtualDirectoryLocked := eNone;
        end else begin
            NewVirtualDirectoryLocked := eDirectoryAlreadyExists;
        end;
    end;

    STRLL_Free(SplitPath);
    debug.tracer.push_trace('driver.storage.vfs.NewVirtualDirectoryLocked.exit');
end;

function newVirtualDirectory(Path : pchar) : TError;
var
    flags : uint32;

begin
    flags := LockVFS;
    newVirtualDirectory := NewVirtualDirectoryLocked(Path);
    UnlockVFS(flags);
end;

{ Recursively free a VFS object tree (vdirs + symlinks).
  Does NOT remove the object from its parent hashmap — caller must do that. }
procedure FreeVFSObjTree(obj : PVFSObject);
var
    ht    : PHashMap;
    i     : uint32;
    item  : PHashItem;
    next  : PHashItem;
    child : PVFSObject;
begin
    if obj = nil then exit;
    if (obj^.ObjectType = otVDIRECTORY) and (obj^.Reference <> nil) then begin
        ht := PHashMap(obj^.Reference);
        if (ht <> nil) and (ht^.Table <> nil) and (ht^.Size > 0) then begin
            for i := 0 to ht^.Size - 1 do begin
                item := ht^.Table[i];
                while item <> nil do begin
                    next := item^.Next;
                    child := PVFSObject(item^.Data);
                    if child <> nil then
                        FreeVFSObjTree(child);
                    if item^.Key <> nil then kfree(void(item^.Key));
                    kfree(void(item));
                    item := next;
                end;
            end;
        end;
        if ht <> nil then begin
            if ht^.Table <> nil then kfree(void(ht^.Table));
            kfree(void(ht));
        end;
    end else if obj^.ObjectType = otSYMLINK then begin
        if obj^.Reference <> nil then kfree(void(obj^.Reference));
    end;
    if obj^.ObjectName <> nil then kfree(void(obj^.ObjectName));
    kfree(void(obj));
end;

procedure RemoveVirtualTreeLocked(Path : pchar);
var
    splitPath  : PLinkedListBase;
    parentPath : pchar;
    leafName   : pchar;
    leafCopy   : pchar;
    parentObj  : PVFSObject;
    childObj   : PVFSObject;
    ht         : PHashMap;
begin
    if Path = nil then exit;
    splitPath := STRLL_FromString(Path, '/');
    if STRLL_Size(splitPath) = 0 then begin
        STRLL_Free(splitPath);
        exit;
    end;
    leafName := STRLL_Get(splitPath, STRLL_Size(splitPath) - 1);
    leafCopy := stringCopy(leafName);
    parentPath := CombineToAbsolutePath(splitPath, STRLL_Size(splitPath) - 1);
    STRLL_Free(splitPath);

    parentObj := GetObjectFromPath(parentPath);
    kfree(void(parentPath));

    if parentObj = nil then begin
        kfree(void(leafCopy));
        exit;
    end;
    if parentObj^.ObjectType <> otVDIRECTORY then begin
        kfree(void(leafCopy));
        exit;
    end;
    ht := PHashMap(parentObj^.Reference);
    if ht = nil then begin
        kfree(void(leafCopy));
        exit;
    end;

    childObj := PVFSObject(core.ds.hashmap.get(ht, leafCopy));
    if childObj = nil then begin
        kfree(void(leafCopy));
        exit;
    end;

    { Remove from parent hashmap (frees the hashmap's key copy) }
    core.ds.hashmap.delete(ht, leafCopy, false);
    kfree(void(leafCopy));

    { Recursively free the object tree }
    FreeVFSObjTree(childObj);
end;

procedure RemoveVirtualTree(Path : pchar);
var
    flags : uint32;

begin
    flags := LockVFS;
    RemoveVirtualTreeLocked(Path);
    UnlockVFS(flags);
end;

function GetWorkingDirectory : pchar;
var
    cwd : pchar;
begin
    debug.tracer.push_trace('driver.storage.vfs.GetWorkingDirectory.enter');
    { Return a heap-allocated copy so callers cannot hold a dangling pointer after a cd.
      Caller must kfree() the returned pchar when done. }
    cwd := nil;
    if (proc.mgr.CurrentProcess <> nil) and
       (proc.mgr.CurrentProcess^.Cwd <> nil) then
        cwd := proc.mgr.CurrentProcess^.Cwd;
    if cwd <> nil then
        GetWorkingDirectory := stringCopy(cwd)
    else
        GetWorkingDirectory := nil;
    debug.tracer.push_trace('driver.storage.vfs.GetWorkingDirectory.exit');
end;

procedure FreePath(path : pchar);
begin
    if path <> nil then kfree(void(path));
end;

function MakeAbsolutePathFrom(Path : pchar; BaseDir : pchar) : pchar;
var
    AbsPath  : pchar;
    TempPath : pchar;
begin
    if Path[0] = '/' then
        AbsPath := stringCopy(Path)
    else begin
        if BaseDir[StringSize(BaseDir)-1] <> '/' then
            TempPath := StringConcat(BaseDir, '/')
        else
            TempPath := stringCopy(BaseDir);
        AbsPath := StringConcat(TempPath, Path);
        kfree(void(TempPath));
    end;
    MakeAbsolutePathFrom := AbsPath;
end;

function ResolvePathFrom(Path : pchar; BaseDir : pchar) : TIsPathValid;
var
    TempPath : pchar;
    AbsPath  : pchar;
begin
    TempPath := MakeAbsolutePathFrom(Path, BaseDir);
    AbsPath := evaluatePath(TempPath);
    kfree(void(TempPath));
    ResolvePathFrom := PathValid(AbsPath);
    kfree(void(AbsPath));
end;

function GetDirectoryListingFrom(Path : pchar; BaseDir : pchar) : PHashMap;
var
    TempPath : pchar;
    AbsPath  : pchar;
begin
    TempPath := MakeAbsolutePathFrom(Path, BaseDir);
    AbsPath := evaluatePath(TempPath);
    kfree(void(TempPath));
    GetDirectoryListingFrom := GetDirectoryListing(AbsPath);
    kfree(void(AbsPath));
end;

{ Free a caller-owned directory listing snapshot returned by
  GetDirectoryListing / GetDirectoryListingFrom. Always safe to call. }
procedure FreeDirectoryListing(map : PHashMap);
var
    i    : uint32;
    item : PHashItem;
    next : PHashItem;
    obj  : PVFSObject;
begin
    if map = nil then exit;
    for i := 0 to map^.Size - 1 do begin
        item := map^.Table[i];
        while item <> nil do begin
            next := item^.Next;
            obj  := PVFSObject(item^.Data);
            if obj <> nil then begin
                if obj^.ObjectName <> nil then kfree(void(obj^.ObjectName));
                if (obj^.ObjectType = otSYMLINK) and (obj^.Reference <> nil) then kfree(void(obj^.Reference));
                kfree(void(obj));
            end;
            if item^.Key <> nil then kfree(void(item^.Key));
            kfree(void(item));
            item := next;
        end;
    end;
    if map^.Table <> nil then kfree(void(map^.Table));
    kfree(void(map));
end;

function ChangeDirectoryFrom(Path : pchar; BaseDir : pchar; var NewDir : pchar) : TIsPathValid;
var
    TempPath : pchar;
    AbsPath  : pchar;
    Validity : TIsPathValid;
begin
    TempPath := MakeAbsolutePathFrom(Path, BaseDir);
    AbsPath := evaluatePath(TempPath);
    kfree(void(TempPath));
    Validity := PathValid(AbsPath);
    if Validity = pvDirectory then
        NewDir := AbsPath
    else begin
        NewDir := nil;
        kfree(void(AbsPath));
    end;
    ChangeDirectoryFrom := Validity;
end;

{ ===================== Public File/Directory Management API ================ }

{ Synchronous filesystem hooks consume the local status before returning.
  This helper owns both resolved path strings and the joined relative path. }
function DeletePath(Path : pchar; IsDirectory : boolean) : TError;
var
    vol : PStorage_Volume;
    dir, name, fullPath, prefix : pchar;
    status : uint32;
    supported : boolean;
begin
    DeletePath := eInvalidArgument;
    if Path = nil then exit;
    DeletePath := eInvalidPath;
    if not ResolveFilePath(Path, PPStorage_Volume(@vol), PPChar(@dir), PPChar(@name)) then exit;

    supported := false;
    if vol^.filesystem <> nil then begin
        if IsDirectory then supported := vol^.filesystem^.deleteDirCallback <> nil
        else supported := vol^.filesystem^.deleteFileCallback <> nil;
    end;
    DeletePath := eNotSupported;
    if supported then begin
        if (dir <> nil) and (stringSize(dir) > 0) then begin
            prefix := stringConcat(dir, '/');
            fullPath := stringConcat(prefix, name);
            kfree(void(prefix));
        end else fullPath := stringCopy(name);
        DeletePath := eOutOfMemory;
        if fullPath <> nil then begin
            status := 0;
            if IsDirectory then vol^.filesystem^.deleteDirCallback(vol, fullPath, @status)
            else vol^.filesystem^.deleteFileCallback(vol, fullPath, @status);
            DeletePath := TError(status);
            if TError(status) = eNone then
                VFS_OnMutation(weDeleted, Path, Path, vol, fullPath);
            kfree(void(fullPath));
        end;
    end;
    kfree(void(dir));
    kfree(void(name));
end;

function DeleteFile(Path : pchar; Error : PError) : TError;
begin
    DeleteFile := DeletePath(Path, false);
    if Error <> nil then Error^ := DeleteFile;
end;

function DeleteDirectory(Path : pchar; Error : PError) : TError;
begin
    DeleteDirectory := DeletePath(Path, true);
    if Error <> nil then Error^ := DeleteDirectory;
end;

function CreateDirectory(Path : pchar; Error : PError) : TError;
var
    vol      : PStorage_Volume;
    dir      : pchar;
    dirName  : pchar;
    status   : puint32;
    errCode  : TError;
begin
    debug.tracer.push_trace('driver.storage.vfs.CreateDirectory.enter');
    CreateDirectory := eUnknown;
    if Error <> nil then Error^ := eUnknown;

    if Path = nil then begin
        CreateDirectory := eInvalidArgument;
        if Error <> nil then Error^ := eInvalidArgument;
        debug.tracer.push_trace('driver.storage.vfs.CreateDirectory.exit');
        exit;
    end;

    if not ResolveFilePath(Path, PPStorage_Volume(@vol), PPChar(@dir), PPChar(@dirName)) then begin
        CreateDirectory := eInvalidPath;
        if Error <> nil then Error^ := eInvalidPath;
        debug.tracer.push_trace('driver.storage.vfs.CreateDirectory.exit');
        exit;
    end;

    if (vol^.filesystem = nil) or (vol^.filesystem^.createDirCallback = nil) then begin
        CreateDirectory := eNotSupported;
        if Error <> nil then Error^ := eNotSupported;
        kfree(void(dir));
        kfree(void(dirName));
        debug.tracer.push_trace('driver.storage.vfs.CreateDirectory.exit');
        exit;
    end;

    status := puint32(kalloc(4));
    status^ := 0;

    vol^.filesystem^.createDirCallback(vol, dir, dirName, $10, status);
    errCode := TError(status^);

    CreateDirectory := errCode;
    if Error <> nil then Error^ := errCode;

    if errCode = eNone then
        VFS_OnMutation(weCreated, Path, Path, vol, dir);

    kfree(puint32(status));
    kfree(void(dir));
    kfree(void(dirName));
    debug.tracer.push_trace('driver.storage.vfs.CreateDirectory.exit');
end;

procedure RefreshHandleSize(fd : PFileDescriptor);
var
    volume : PStorage_Volume;
begin
    volume := fd^.Volume;
    if VolumeCanDispatch(volume) and (volume^.device = nil)
        and (volume^.filesystem^.fileSizeCallback <> nil) then
        fd^.DataSize := volume^.filesystem^.fileSizeCallback(
            volume, fd^.Directory, fd^.FileName);
end;

function MountedFileContext(handle : TFileHandle; volume : PStorage_Volume) : Pointer;
var
    fd : PFileDescriptor;
begin
    MountedFileContext := nil;
    if volume = nil then exit;
    fd := fd_get(currentFDTable, handle);
    if (fd <> nil) and (fd^.Volume = volume) and not fd^.IsDirectory then
        MountedFileContext := fd^.FSPrivate;
end;

function FileSizeFromHandle(Handle : TFileHandle) : uint32;
var
    fd : PFileDescriptor;
begin
    debug.tracer.push_trace('driver.storage.vfs.FileSizeFromHandle.enter');
    FileSizeFromHandle := 0;

    fd := fd_get(currentFDTable, Handle);
    if (fd = nil) or fd^.IsDirectory then begin
        debug.tracer.push_trace('driver.storage.vfs.FileSizeFromHandle.exit');
        exit;
    end;

    { Device nodes: query size callback if available }
    if (fd^.DeviceOps <> nil) and (PVFSDeviceOps(fd^.DeviceOps)^.Size <> nil) then begin
        FileSizeFromHandle := PVFSDeviceOps(fd^.DeviceOps)^.Size(fd^.DeviceData);
        debug.tracer.push_trace('driver.storage.vfs.FileSizeFromHandle.exit');
        exit;
    end;

    if PinVolumeHandle(fd) then begin
        RefreshHandleSize(fd);
        FileSizeFromHandle := fd^.DataSize;
        fd_end_async(fd);
    end;
    debug.tracer.push_trace('driver.storage.vfs.FileSizeFromHandle.exit');
end;

function GetFileSizeEx(handle : TFileHandle; var size : uint32) : TError;
var
    fd     : PFileDescriptor;
    status : TError;

begin
    size := 0;
    fd := fd_get(currentFDTable, handle);
    status := CheckObjectAccess(fd, OBJECT_ACCESS_INFO or OBJECT_ACCESS_READ or OBJECT_ACCESS_WRITE);
    if status <> eNone then exit(status);
    if fd^.IsDirectory or fd^.IsSymbolicLink then exit(eNotSupported);
    if fd^.DeviceOps <> nil then begin
        if PVFSDeviceOps(fd^.DeviceOps)^.Size = nil then exit(eNotSupported);
        size := PVFSDeviceOps(fd^.DeviceOps)^.Size(fd^.DeviceData);
        exit(eNone);
    end;
    if not PinVolumeHandle(fd) then exit(eDeviceRemoved);
    status := eNone;
    if fd^.Volume^.filesystem^.fileSizeStatusCallback <> nil then begin
        status := fd^.Volume^.filesystem^.fileSizeStatusCallback(fd^.Volume, fd^.Directory, fd^.FileName, fd^.FSPrivate, size);
        if status = eNone then fd^.DataSize := size;
    end else begin
        RefreshHandleSize(fd);
        size := fd^.DataSize;
        if (size = 0) and not (SupportsPosition(fd) and (fd^.Volume^.device <> nil)) then status := eTransferUnknown;
    end;
    fd_end_async(fd);
    GetFileSizeEx := status;
end;

{ ===================== Async Read ========================================== }

procedure ReadFileAsyncInternal(handle : TFileHandle; position : uint32; buffer : PUInt8; length : uint32; bytesRead : PUInt32; callback : TIOCallback; callbackData : Pointer; strict : Boolean);
var
    fd       : PFileDescriptor;
    copyLen  : uint32;
    ctx      : PVFSReadAsyncCtx;
    status   : TError;
begin
    debug.tracer.push_trace('driver.storage.vfs.ReadFileAsync.enter');

    fd := fd_get(currentFDTable, handle);
    if strict then begin
        status := CheckObjectAccess(fd, OBJECT_ACCESS_READ);
        if status <> eNone then begin
            if bytesRead <> nil then bytesRead^ := 0;
            if callback <> nil then callback(status, callbackData);
            exit;
        end;
    end;
    if fd = nil then begin
        if BytesRead <> nil then BytesRead^ := 0;
        if Callback <> nil then Callback(eInvalidHandle, CallbackData);
        exit;
    end;
    if fd^.IsDirectory or fd^.IsSymbolicLink then begin
        if BytesRead <> nil then BytesRead^ := 0;
        if Callback <> nil then Callback(eNotSupported, CallbackData);
        exit;
    end;
    if strict and (TOpenMode(fd^.OpenMode) = omWrite) then begin
        if bytesRead <> nil then bytesRead^ := 0;
        if callback <> nil then callback(eWriteOnly, callbackData);
        exit;
    end;
    if strict and (length = 0) then begin
        if bytesRead <> nil then bytesRead^ := 0;
        if callback <> nil then callback(eNone, callbackData);
        exit;
    end;

    if Buffer = nil then begin
        if BytesRead <> nil then BytesRead^ := 0;
        if Callback <> nil then Callback(eInvalidArgument, CallbackData);
        exit;
    end;

    { Device dispatch: sync call + immediate callback }
    if fd^.DeviceOps <> nil then begin
        if strict and (PVFSDeviceOps(fd^.DeviceOps)^.Read = nil) then begin
            if bytesRead <> nil then bytesRead^ := 0;
            if callback <> nil then callback(eNotSupported, callbackData);
            exit;
        end;
        copyLen := 0;
        if PVFSDeviceOps(fd^.DeviceOps)^.Read <> nil then begin
            copyLen := PVFSDeviceOps(fd^.DeviceOps)^.Read(fd^.DeviceData, Position, Buffer, Length);
            if BytesRead <> nil then BytesRead^ := copyLen;
        end else begin
            if BytesRead <> nil then BytesRead^ := 0;
        end;
        status := eNone;
        if strict and (copyLen = 0) then status := eTransferUnknown;
        if Callback <> nil then Callback(status, CallbackData);
        debug.tracer.push_trace('driver.storage.vfs.ReadFileAsync.exit');
        exit;
    end;

    { On-demand read via readOffsetCallback }
    if (fd^.Volume = nil) or (fd^.Volume^.filesystem = nil)
       or ((fd^.Volume^.filesystem^.readOffsetAsyncCallback = nil)
           and (fd^.Volume^.filesystem^.readOffsetCallback = nil)
           and (not strict or (fd^.Volume^.filesystem^.readOffsetStatusCallback = nil))) then begin
        if BytesRead <> nil then BytesRead^ := 0;
        if Callback <> nil then Callback(eNotSupported, CallbackData);
        exit;
    end;

    if not PinVolumeHandle(fd) then begin
        if BytesRead <> nil then BytesRead^ := 0;
        if Callback <> nil then Callback(eDeviceRemoved, CallbackData);
        exit;
    end;
    if strict and (fd^.Volume^.filesystem^.readOffsetStatusCallback <> nil) then begin
        copyLen := 0;
        status := fd^.Volume^.filesystem^.readOffsetStatusCallback(fd^.Volume, fd^.Directory, fd^.FileName,
            position, PUInt32(buffer), length, fd^.FSPrivate, copyLen);
        fd_end_async(fd);
        if bytesRead <> nil then bytesRead^ := copyLen;
        if callback <> nil then callback(status, callbackData);
        exit;
    end;
    if strict and (fd^.Volume^.filesystem^.fileSizeStatusCallback <> nil) then begin
        status := fd^.Volume^.filesystem^.fileSizeStatusCallback(fd^.Volume, fd^.Directory, fd^.FileName, fd^.FSPrivate, copyLen);
        if status <> eNone then begin
            fd_end_async(fd);
            if bytesRead <> nil then bytesRead^ := 0;
            if callback <> nil then callback(status, callbackData);
            exit;
        end;
        fd^.DataSize := copyLen;
    end else RefreshHandleSize(fd);
    if Position >= fd^.DataSize then begin
        status := eNone;
        if strict then begin
            if SupportsPosition(fd) then status := eEndOfData
            else status := eTransferUnknown;
        end;
        fd_end_async(fd);
        if BytesRead <> nil then BytesRead^ := 0;
        if Callback <> nil then Callback(status, CallbackData);
        exit;
    end;

    copyLen := fd^.DataSize - Position;
    if Length < copyLen then
        copyLen := Length;

    if (copyLen > 0) and (fd^.Volume^.filesystem^.readOffsetAsyncCallback <> nil) then begin
        ctx := PVFSReadAsyncCtx(kalloc(sizeof(TVFSReadAsyncCtx)));
        if ctx = nil then begin
            fd_end_async(fd);
            if BytesRead <> nil then BytesRead^ := 0;
            if Callback <> nil then Callback(eOutOfMemory, CallbackData);
            exit;
        end;
        memset(uint32(ctx), 0, sizeof(TVFSReadAsyncCtx));
        ctx^.FD           := fd;
        ctx^.BytesReadPtr := BytesRead;
        ctx^.UserCallback := Callback;
        ctx^.UserData     := CallbackData;
        fd^.Volume^.filesystem^.readOffsetAsyncCallback(
            fd^.Volume, fd^.Directory, fd^.FileName,
            Position, puint32(Buffer), copyLen, fd^.FSPrivate, BytesRead,
            @vfs_read_complete, ctx);
    end else begin
        if copyLen > 0 then
            copyLen := fd^.Volume^.filesystem^.readOffsetCallback(
                fd^.Volume, fd^.Directory, fd^.FileName,
                Position, puint32(Buffer), copyLen, fd^.FSPrivate);
        fd_end_async(fd);

        if BytesRead <> nil then BytesRead^ := copyLen;
        status := eNone;
        if strict and (copyLen = 0) then status := eTransferUnknown;
        if Callback <> nil then Callback(status, CallbackData);
    end;
    debug.tracer.push_trace('driver.storage.vfs.ReadFileAsync.exit');
end;

procedure ReadFileAsync(FileHandle : TFileHandle; Position : uint32; Buffer : puint8; Length : uint32; BytesRead : puint32; Callback : TIOCallback; CallbackData : pointer);
begin
    ReadFileAsyncInternal(FileHandle, Position, Buffer, Length, BytesRead, Callback, CallbackData, false);
end;

{ ===================== Async Delete ======================================== }

procedure CompletePathOperation(Error : PError; ResultCode : TError;
                                Callback : TIOCallback; CallbackData : pointer);
begin
    if Error <> nil then Error^ := ResultCode;
    if Callback <> nil then Callback(ResultCode, CallbackData);
end;

procedure DeletePathAsync(Path : pchar; IsDirectory : boolean; Error : PError;
                          Callback : TIOCallback; CallbackData : pointer);
var
    ctx : PVFSPathAsyncCtx;
    worker : proc.types.PProcessContext;
    workerName : pchar;
begin
    if Error <> nil then Error^ := eUnknown;
    if Path = nil then begin
        CompletePathOperation(Error, eInvalidArgument, Callback, CallbackData);
        exit;
    end;
    ctx := PVFSPathAsyncCtx(kalloc(sizeof(TVFSPathAsyncCtx)));
    if ctx = nil then begin
        CompletePathOperation(Error, eOutOfMemory, Callback, CallbackData);
        exit;
    end;
    memset(uint32(ctx), 0, sizeof(TVFSPathAsyncCtx));
    ctx^.Path := stringCopy(Path);
    if ctx^.Path = nil then begin
        kfree(void(ctx));
        CompletePathOperation(Error, eOutOfMemory, Callback, CallbackData);
        exit;
    end;
    ctx^.ErrorPtr := Error;
    ctx^.IsDirectory := IsDirectory;
    ctx^.UserCallback := Callback;
    ctx^.UserData := CallbackData;
    if IsDirectory then workerName := 'vfs.deld' else workerName := 'vfs.delf';
    worker := proc.mgr.create(workerName, @vfs_pathop_worker, void(ctx), 1);
    { A published worker owns ctx and may already have freed it. }
    if worker = nil then begin
        kfree(void(ctx^.Path));
        kfree(void(ctx));
        CompletePathOperation(Error, eOutOfMemory, Callback, CallbackData);
    end;
end;

procedure DeleteFileAsync(Path : pchar; Error : PError; Callback : TIOCallback; CallbackData : pointer);
begin
    DeletePathAsync(Path, false, Error, Callback, CallbackData);
end;

procedure DeleteDirectoryAsync(Path : pchar; Error : PError; Callback : TIOCallback; CallbackData : pointer);
begin
    DeletePathAsync(Path, true, Error, Callback, CallbackData);
end;

{ ===================== Async Directory Listing ============================= }

{ Worker process for async directory listing }
procedure vfs_dirlist_worker(pctx : proc.types.PProcessContext);
var
    ctx  : PVFSDirAsyncCtx;
    map  : PHashMap;
begin
    ctx := PVFSDirAsyncCtx(pctx^.Local);
    if ctx = nil then begin
        proc.mgr.proc_exit(1);
        exit;
    end;

    { GetDirectoryListing is sync and may block on disk I/O — safe in a
      dedicated worker process. The result is a caller-owned snapshot. }
    map := GetDirectoryListing(ctx^.Path);
    ctx^.ResultMap^ := map;

    if ctx^.Path <> nil then kfree(void(ctx^.Path));
    if ctx^.UserCallback <> nil then begin
        if map <> nil then
            ctx^.UserCallback(eNone, ctx^.UserData)
        else
            ctx^.UserCallback(eInvalidPath, ctx^.UserData);
    end;
    kfree(void(ctx));
    proc.mgr.proc_exit(0);
end;

procedure vfs_pathop_worker(pctx : proc.types.PProcessContext);
var
    ctx : PVFSPathAsyncCtx;
    err : TError;
begin
    ctx := PVFSPathAsyncCtx(pctx^.Local);
    if ctx = nil then begin
        proc.mgr.proc_exit(1);
        exit;
    end;

    if ctx^.IsDirectory then
        err := DeleteDirectory(ctx^.Path, ctx^.ErrorPtr)
    else
        err := DeleteFile(ctx^.Path, ctx^.ErrorPtr);

    if ctx^.UserCallback <> nil then
        ctx^.UserCallback(err, ctx^.UserData);
    if ctx^.Path <> nil then
        kfree(void(ctx^.Path));
    kfree(void(ctx));
    proc.mgr.proc_exit(0);
end;

procedure GetDirectoryListingAsync(Path : pchar; ResultMap : PPHashMap; Callback : TIOCallback; CallbackData : pointer);
var
    ctx     : PVFSDirAsyncCtx;
    absPath : pchar;
    worker  : proc.types.PProcessContext;
begin
    debug.tracer.push_trace('driver.storage.vfs.GetDirectoryListingAsync.enter');
    if ResultMap <> nil then ResultMap^ := nil;

    if (Path = nil) or (ResultMap = nil) then begin
        if Callback <> nil then Callback(eInvalidArgument, CallbackData);
        exit;
    end;

    absPath := MakeAbsolutePath(Path);

    ctx := PVFSDirAsyncCtx(kalloc(sizeof(TVFSDirAsyncCtx)));
    if ctx = nil then begin
        if absPath <> nil then
            kfree(void(absPath));
        if Callback <> nil then Callback(eOutOfMemory, CallbackData);
        exit;
    end;
    memset(uint32(ctx), 0, sizeof(TVFSDirAsyncCtx));
    ctx^.Path         := absPath;
    ctx^.ResultMap    := ResultMap;
    ctx^.UserCallback := Callback;
    ctx^.UserData     := CallbackData;

    worker := proc.mgr.create('vfs.dirls', @vfs_dirlist_worker, void(ctx), 1);
    if worker = nil then begin
        if ctx^.Path <> nil then
            kfree(void(ctx^.Path));
        kfree(void(ctx));
        if Callback <> nil then Callback(eOutOfMemory, CallbackData);
        exit;
    end;
    debug.tracer.push_trace('driver.storage.vfs.GetDirectoryListingAsync.exit');
end;

{ ===================== Rename ============================================== }

function RenameFile(OldPath : pchar; NewName : pchar; Error : PError) : TError;
var
    vol      : PStorage_Volume;
    dir      : pchar;
    fname    : pchar;
    fullPath : pchar;
    tmpPath  : pchar;
    status   : puint32;
    errCode  : TError;
begin
    debug.tracer.push_trace('driver.storage.vfs.RenameFile.enter');
    RenameFile := eUnknown;
    if Error <> nil then Error^ := eUnknown;

    if (OldPath = nil) or (NewName = nil) then begin
        RenameFile := eInvalidArgument;
        if Error <> nil then Error^ := eInvalidArgument;
        debug.tracer.push_trace('driver.storage.vfs.RenameFile.exit');
        exit;
    end;

    if not ResolveFilePath(OldPath, PPStorage_Volume(@vol), PPChar(@dir), PPChar(@fname)) then begin
        RenameFile := eInvalidPath;
        if Error <> nil then Error^ := eInvalidPath;
        debug.tracer.push_trace('driver.storage.vfs.RenameFile.exit');
        exit;
    end;

    if (vol^.filesystem = nil) or (vol^.filesystem^.renameFileCallback = nil) then begin
        RenameFile := eNotSupported;
        if Error <> nil then Error^ := eNotSupported;
        kfree(void(dir));
        kfree(void(fname));
        debug.tracer.push_trace('driver.storage.vfs.RenameFile.exit');
        exit;
    end;

    { Build full relative path within volume: dir/fname }
    if (dir <> nil) and (stringSize(dir) > 0) then begin
        tmpPath := stringConcat(dir, '/');
        fullPath := stringConcat(tmpPath, fname);
        kfree(void(tmpPath));
        kfree(void(dir));
        dir := nil;
    end else begin
        if dir <> nil then kfree(void(dir));
        fullPath := stringCopy(fname);
    end;

    status := puint32(kalloc(4));
    status^ := 0;

    vol^.filesystem^.renameFileCallback(vol, fullPath, NewName, status);
    errCode := TError(status^);

    RenameFile := errCode;
    if Error <> nil then Error^ := errCode;

    { Fire watch notification on success }
    if errCode = eNone then
        VFS_OnMutation(weRenamed, OldPath, OldPath, vol, fullPath);

    kfree(puint32(status));
    kfree(void(fullPath));
    kfree(void(fname));
    debug.tracer.push_trace('driver.storage.vfs.RenameFile.exit');
end;

{ ===================== Symlinks ============================================ }

function CreateSymlink(LinkPath : pchar; TargetPath : pchar) : TError;
var
    flags      : uint32;
    parent     : PVFSObject;
    link       : PVFSObject;
    name       : PChar;
    absolute   : PChar;
    parentPath : PChar;
    target     : PChar;
    status     : TError;

begin
    if (LinkPath = nil) or (TargetPath = nil) then exit(eInvalidArgument);
    if TargetPath^ = #0 then exit(eInvalidArgument);
    absolute := MakeAbsolutePath(LinkPath);
    if absolute = nil then exit(eOutOfMemory);
    target := PChar(kalloc(stringSize(TargetPath) + 1));
    if target = nil then begin
        kfree(void(absolute));
        exit(eOutOfMemory);
    end;
    memcpy(uint32(TargetPath), uint32(target), stringSize(TargetPath) + 1);
    parentPath := nil;
    flags := LockVFS;
    status := ResolveVirtualLeaf(absolute, parent, link, name);
    if status = eDirectoryDoesNotExist then status := eInvalidPath
    else if status = eNotSupported then status := eNotADirectory;
    if status = eNone then begin
        if link <> nil then status := eAlreadyExists
        else begin
            status := PublishVirtualLink(parent, name, target, link);
            if status = eNone then parentPath := getAbsolutePath(parent);
        end;
    end;
    UnlockVFS(flags);
    if status = eNone then VFS_OnMutation(weCreated, parentPath, absolute, nil, nil)
    else kfree(void(target));
    if parentPath <> nil then kfree(void(parentPath));
    kfree(void(absolute));
    CreateSymlink := status;
end;

{ ===================== Device Nodes ======================================== }

function RegisterDeviceLocked(Path : pchar; Ops : PVFSDeviceOps; DevData : pointer) : TError;
var
    parentObj  : PVFSObject;
    devObj     : PVFSObject;
    devInfo    : PVFSDevice;
    opsCopy    : PVFSDeviceOps;
    ht         : PHashMap;
    splitPath  : PLinkedListBase;
    devName    : pchar;
    parentPath : pchar;
begin
    debug.tracer.push_trace('driver.storage.vfs.RegisterDeviceLocked.enter');
    RegisterDeviceLocked := eUnknown;

    if (Path = nil) or (Ops = nil) then begin
        RegisterDeviceLocked := eInvalidArgument;
        exit;
    end;

    splitPath := STRLL_FromString(Path, '/');
    if STRLL_Size(splitPath) = 0 then begin
        STRLL_Free(splitPath);
        RegisterDeviceLocked := eInvalidPath;
        exit;
    end;

    devName := STRLL_Get(splitPath, STRLL_Size(splitPath) - 1);
    parentPath := CombineToAbsolutePath(splitPath, STRLL_Size(splitPath) - 1);

    parentObj := GetObjectFromPath(parentPath);
    if parentObj = nil then begin
        kfree(void(parentPath));
        STRLL_Free(splitPath);
        RegisterDeviceLocked := eDirectoryDoesNotExist;
        exit;
    end;

    if parentObj^.ObjectType <> otVDIRECTORY then begin
        kfree(void(parentPath));
        STRLL_Free(splitPath);
        RegisterDeviceLocked := eNotADirectory;
        exit;
    end;

    ht := PHashMap(parentObj^.Reference);
    if ht = nil then begin
        kfree(void(parentPath));
        STRLL_Free(splitPath);
        exit;
    end;

    { Duplicate check }
    if core.ds.hashmap.get(ht, devName) <> nil then begin
        kfree(void(parentPath));
        STRLL_Free(splitPath);
        RegisterDeviceLocked := eAlreadyExists;
        exit;
    end;

    { Deep-copy the ops table so caller's record lifetime doesn't matter }
    opsCopy := PVFSDeviceOps(kalloc(sizeof(TVFSDeviceOps)));
    opsCopy^.Read  := Ops^.Read;
    opsCopy^.Write := Ops^.Write;
    opsCopy^.Size  := Ops^.Size;

    { Create the device info record }
    devInfo := PVFSDevice(kalloc(sizeof(TVFSDevice)));
    devInfo^.Ops     := opsCopy;
    devInfo^.DevData := DevData;

    { Create the VFS node }
    devObj := PVFSObject(kalloc(sizeof(TVFSObject)));
    devObj^.Parent     := parentObj;
    devObj^.ObjectName := stringCopy(devName);
    devObj^.ObjectType := otDEVICE;
    devObj^.Reference  := void(devInfo);
    devObj^.FileSize   := 0;

    core.ds.hashmap.add(ht, stringCopy(devName), void(devObj));
    RegisterDeviceLocked := eNone;

    kfree(void(parentPath));
    STRLL_Free(splitPath);
    debug.tracer.push_trace('driver.storage.vfs.RegisterDeviceLocked.exit');
end;

function RegisterDevice(Path : pchar; Ops : PVFSDeviceOps; DevData : pointer) : TError;
var
    flags : uint32;

begin
    flags := LockVFS;
    RegisterDevice := RegisterDeviceLocked(Path, Ops, DevData);
    UnlockVFS(flags);
end;

{ ---- Built-in device callbacks ---- }

{ /dev/null — reads return 0 bytes (EOF), writes are silently discarded }
function DevNull_Read(devData : pointer; offset : uint32; buffer : puint8; length : uint32) : uint32;
begin
    DevNull_Read := 0;
end;

function DevNull_Write(devData : pointer; offset : uint32; buffer : puint8; length : uint32) : uint32;
begin
    DevNull_Write := length;
end;

function DevNull_Size(devData : pointer) : uint32;
begin
    DevNull_Size := 0;
end;

{ /dev/zero — reads return zeroed bytes, writes are silently discarded }
function DevZero_Read(devData : pointer; offset : uint32; buffer : puint8; length : uint32) : uint32;
begin
    if (buffer <> nil) and (length > 0) then
        core.util.memset(uint32(buffer), 0, length);
    DevZero_Read := length;
end;

function DevZero_Write(devData : pointer; offset : uint32; buffer : puint8; length : uint32) : uint32;
begin
    DevZero_Write := length;
end;

function DevZero_Size(devData : pointer) : uint32;
begin
    DevZero_Size := 0;
end;

{ ===================== Watch/Notify ======================================== }

function WatchDirectory(Path : pchar; Callback : TVFSWatchCallback; UserData : pointer) : uint32;
var
    i : uint32;
begin
    debug.tracer.push_trace('driver.storage.vfs.WatchDirectory.enter');
    WatchDirectory := 0;
    InitWatchTable;

    if (Path = nil) or (Callback = nil) then exit;

    for i := 0 to MAX_VFS_WATCHES - 1 do begin
        if not WatchTable[i].Active then begin
            WatchTable[i].Active   := true;
            WatchTable[i].Path     := stringCopy(Path);
            WatchTable[i].Callback := Callback;
            WatchTable[i].UserData := UserData;
            WatchDirectory := i + 1;  { 1-based ID; 0 = failure }
            debug.tracer.push_trace('driver.storage.vfs.WatchDirectory.exit');
            exit;
        end;
    end;

    debug.tracer.push_trace('driver.storage.vfs.WatchDirectory.exit');
end;

procedure UnwatchDirectory(WatchID : uint32);
var
    idx : uint32;
begin
    debug.tracer.push_trace('driver.storage.vfs.UnwatchDirectory.enter');
    InitWatchTable;

    if (WatchID = 0) or (WatchID > MAX_VFS_WATCHES) then exit;
    idx := WatchID - 1;

    if WatchTable[idx].Active then begin
        WatchTable[idx].Active := false;
        if WatchTable[idx].Path <> nil then begin
            kfree(void(WatchTable[idx].Path));
            WatchTable[idx].Path := nil;
        end;
        WatchTable[idx].Callback := nil;
        WatchTable[idx].UserData := nil;
    end;

    debug.tracer.push_trace('driver.storage.vfs.UnwatchDirectory.exit');
end;

{ Terminal Commands }

procedure VFS_COMMAND_MKDIR(params : PParamList; stdin_buf, stdout_buf, stderr_buf: POutBuf);
var
    Path    : pchar;
    errCode : TError;
begin
    debug.tracer.push_trace('driver.storage.vfs.VFS_COMMAND_MKDIR.enter');
    if ParamCount(params) < 1 then begin
        io.stdio.bufWriteStrLn(stdout_buf, 'Usage: MKDIR <path>');
        debug.tracer.push_trace('driver.storage.vfs.VFS_COMMAND_MKDIR.exit');
        exit;
    end;

    Path := StringCopy(GetParam(0, params));
    errCode := CreateDirectory(Path, nil);

    case errCode of
        eNone:
            io.stdio.bufWriteStrLn(stdout_buf, 'Directory created.');
        eInvalidPath: begin
            io.stdio.bufWriteStr(stdout_buf, 'Invalid path: ');
            io.stdio.bufWriteStrLn(stdout_buf, Path);
        end;
        eNotSupported:
            io.stdio.bufWriteStrLn(stdout_buf, 'Filesystem does not support creating directories.');
        eDirectoryDoesNotExist:
            io.stdio.bufWriteStrLn(stdout_buf, 'Parent directory does not exist.');
        eDirectoryAlreadyExists:
            io.stdio.bufWriteStrLn(stdout_buf, 'Directory already exists.');
        eInvalidFileName:
            io.stdio.bufWriteStrLn(stdout_buf, 'Invalid directory name.');
        eDiskFull:
            io.stdio.bufWriteStrLn(stdout_buf, 'Disk is full.');
        eDirectoryFull:
            io.stdio.bufWriteStrLn(stdout_buf, 'Parent directory is full.');
    else
        io.stdio.bufWriteStrLn(stdout_buf, 'Failed to create directory.');
    end;

    kfree(void(Path));
    debug.tracer.push_trace('driver.storage.vfs.VFS_COMMAND_MKDIR.exit');
end;

{ RM command: delegates to DeleteFile public API }
procedure VFS_COMMAND_RM(params : PParamList; stdin_buf, stdout_buf, stderr_buf: POutBuf);
var
    Path    : pchar;
    errCode : TError;
begin
    debug.tracer.push_trace('driver.storage.vfs.VFS_COMMAND_RM.enter');
    if ParamCount(params) < 1 then begin
        io.stdio.bufWriteStrLn(stdout_buf, 'Usage: RM <file_path>');
        debug.tracer.push_trace('driver.storage.vfs.VFS_COMMAND_RM.exit');
        exit;
    end;

    Path := StringCopy(GetParam(0, params));
    errCode := DeleteFile(Path, nil);

    case errCode of
        eNone: begin
            io.stdio.bufWriteStr(stdout_buf, 'Deleted: ');
            io.stdio.bufWriteStrLn(stdout_buf, Path);
        end;
        eInvalidPath: begin
            io.stdio.bufWriteStr(stdout_buf, 'Invalid path: ');
            io.stdio.bufWriteStrLn(stdout_buf, Path);
        end;
        eNotSupported:
            io.stdio.bufWriteStrLn(stdout_buf, 'Filesystem does not support file deletion.');
        eFileDoesNotExist:
            io.stdio.bufWriteStrLn(stdout_buf, 'File not found.');
        ePermissionDenied:
            io.stdio.bufWriteStrLn(stdout_buf, 'Permission denied.');
        eNotADirectory:
            io.stdio.bufWriteStrLn(stdout_buf, 'Is a directory. Use RMDIR instead.');
    else
        io.stdio.bufWriteStrLn(stdout_buf, 'Failed to delete file.');
    end;

    kfree(void(Path));
    debug.tracer.push_trace('driver.storage.vfs.VFS_COMMAND_RM.exit');
end;

{ RMDIR command: delegates to DeleteDirectory public API }
procedure VFS_COMMAND_RMDIR(params : PParamList; stdin_buf, stdout_buf, stderr_buf: POutBuf);
var
    Path    : pchar;
    errCode : TError;
begin
    debug.tracer.push_trace('driver.storage.vfs.VFS_COMMAND_RMDIR.enter');
    if ParamCount(params) < 1 then begin
        io.stdio.bufWriteStrLn(stdout_buf, 'Usage: RMDIR <path>');
        debug.tracer.push_trace('driver.storage.vfs.VFS_COMMAND_RMDIR.exit');
        exit;
    end;

    Path := StringCopy(GetParam(0, params));
    errCode := DeleteDirectory(Path, nil);

    case errCode of
        eNone: begin
            io.stdio.bufWriteStr(stdout_buf, 'Removed directory: ');
            io.stdio.bufWriteStrLn(stdout_buf, Path);
        end;
        eInvalidPath: begin
            io.stdio.bufWriteStr(stdout_buf, 'Invalid path: ');
            io.stdio.bufWriteStrLn(stdout_buf, Path);
        end;
        eNotSupported:
            io.stdio.bufWriteStrLn(stdout_buf, 'Filesystem does not support directory deletion.');
        eDirectoryDoesNotExist:
            io.stdio.bufWriteStrLn(stdout_buf, 'Directory not found.');
        eNotADirectory:
            io.stdio.bufWriteStrLn(stdout_buf, 'Not a directory.');
        eDirectoryNotEmpty:
            io.stdio.bufWriteStrLn(stdout_buf, 'Directory is not empty.');
        ePermissionDenied:
            io.stdio.bufWriteStrLn(stdout_buf, 'Permission denied.');
    else
        io.stdio.bufWriteStrLn(stdout_buf, 'Failed to remove directory.');
    end;

    kfree(void(Path));
    debug.tracer.push_trace('driver.storage.vfs.VFS_COMMAND_RMDIR.exit');
end;

{ MOUNT command: MOUNT <vol_index> <path> [p] }
procedure VFS_COMMAND_MOUNT(params : PParamList; stdin_buf, stdout_buf, stderr_buf: POutBuf);
var
    volIdx    : uint32;
    volIdxStr : pchar;
    vol       : PStorage_Volume;
    path      : pchar;
    res       : TRegError;

begin
    debug.tracer.push_trace('driver.storage.vfs.VFS_COMMAND_MOUNT.enter');
    if ParamCount(params) < 2 then begin
        io.stdio.bufWriteStrLn(stdout_buf, 'Usage: MOUNT <vol_index> <path>');
        io.stdio.bufWriteStrLn(stdout_buf, '  vol_index  Volume number (see VOL LIST)');
        io.stdio.bufWriteStrLn(stdout_buf, '  path       VFS mount point, e.g. /mnt/data');
        debug.tracer.push_trace('driver.storage.vfs.VFS_COMMAND_MOUNT.exit');
        exit;
    end;

    volIdx := stringToInt(GetParam(0, params));
    if volIdx >= driver.storage.vol.mgr.get_volume_count() then begin
        io.stdio.bufWriteStrLn(stdout_buf, 'Invalid volume index.');
        debug.tracer.push_trace('driver.storage.vfs.VFS_COMMAND_MOUNT.exit');
        exit;
    end;

    vol := driver.storage.vol.mgr.get_volume(volIdx);
    if vol = nil then begin
        io.stdio.bufWriteStrLn(stdout_buf, 'Volume not found.');
        debug.tracer.push_trace('driver.storage.vfs.VFS_COMMAND_MOUNT.exit');
        exit;
    end;

    if vol^.filesystem = nil then begin
        { Try probing as a last resort }
        driver.storage.fs.mgr.probe_volume(vol);
    end;

    if vol^.filesystem = nil then begin
        io.stdio.bufWriteStrLn(stdout_buf, 'Volume has no detected filesystem. Format it first.');
        debug.tracer.push_trace('driver.storage.vfs.VFS_COMMAND_MOUNT.exit');
        exit;
    end;

    path := StringCopy(GetParam(1, params));

    res := mountVolume(path, vol);
    case res of
        pvRegistered: begin
            io.stdio.bufWriteStr(stdout_buf, 'Mounted volume ');
            volIdxStr := intToString(volIdx);
            io.stdio.bufWriteStr(stdout_buf, volIdxStr);
            kfree(void(volIdxStr));
            io.stdio.bufWriteStr(stdout_buf, ' (');
            io.stdio.bufWriteStr(stdout_buf, vol^.filesystem^.sName);
            io.stdio.bufWriteStr(stdout_buf, ') at ');
            io.stdio.bufWriteStrLn(stdout_buf, path);
        end;
    else
        io.stdio.bufWriteStrLn(stdout_buf, 'Failed to mount volume.');
    end;

    kfree(void(path));
    debug.tracer.push_trace('driver.storage.vfs.VFS_COMMAND_MOUNT.exit');
end;

{ UMOUNT command: UMOUNT <path> }
procedure VFS_COMMAND_UMOUNT(params : PParamList; stdin_buf, stdout_buf, stderr_buf: POutBuf);
var
    flags   : uint32;
    path    : pchar;
    obj     : PVFSObject;
    parentObj : PVFSObject;
    ht      : PHashMap;

begin
    debug.tracer.push_trace('driver.storage.vfs.VFS_COMMAND_UMOUNT.enter');
    if ParamCount(params) < 1 then begin
        io.stdio.bufWriteStrLn(stdout_buf, 'Usage: UMOUNT <path>');
        debug.tracer.push_trace('driver.storage.vfs.VFS_COMMAND_UMOUNT.exit');
        exit;
    end;

    path := StringCopy(GetParam(0, params));

    flags := LockVFS;
    obj := GetObjectFromPath(path);
    if obj = nil then begin
        UnlockVFS(flags);
        io.stdio.bufWriteStr(stdout_buf, 'Path not found: ');
        io.stdio.bufWriteStrLn(stdout_buf, path);
        kfree(void(path));
        debug.tracer.push_trace('driver.storage.vfs.VFS_COMMAND_UMOUNT.exit');
        exit;
    end;

    if obj^.ObjectType <> otDRIVE then begin
        UnlockVFS(flags);
        io.stdio.bufWriteStrLn(stdout_buf, 'Path is not a mount point.');
        kfree(void(path));
        debug.tracer.push_trace('driver.storage.vfs.VFS_COMMAND_UMOUNT.exit');
        exit;
    end;

    { Remove from parent core.ds.hashmap (freeItem=false so we control freeing) }
    parentObj := obj^.Parent;
    if parentObj <> nil then begin
        ht := PHashMap(parentObj^.Reference);
        core.ds.hashmap.delete(ht, obj^.ObjectName, false);
    end;

    { Free the object }
    kfree(void(obj^.ObjectName));
    kfree(void(obj));
    UnlockVFS(flags);

    io.stdio.bufWriteStr(stdout_buf, 'Unmounted ');
    io.stdio.bufWriteStrLn(stdout_buf, path);

    kfree(void(path));
    debug.tracer.push_trace('driver.storage.vfs.VFS_COMMAND_UMOUNT.exit');
end;

{ Installed at the boot mount phase, after the VFS is ready. Registration
  happens in the discovery task (usb.attach for USB), not an IRQ or UI callback.
  Mounting only creates VFS objects; filesystem probing has already completed. }
var autoMountWatch : uint32 = 0;

procedure mount_added_volume(event : TStorageLifecycleEvent; device : PStorage_Device;
                             volume : PStorage_Volume; error : TError; userdata : pointer);
begin
    if (event <> sleVolumeAdded) or (error <> eNone) then exit;
    if (device = nil) or (volume = nil) then exit;
    if device^.removed or (volume^.filesystem = nil) then exit;
    if driver.storage.vol.mgr.volume_is_busy(volume) then exit;
    if mountDefaultVolume(volume) <> eNone then
        io.syslog.logln('VFS','Could not automatically mount newly discovered volume.');
end;

{ Auto-mount all discovered volumes into /disk/ and honour persistent mounts }

procedure auto_mount_volumes();
var
    i         : uint32;
    vol       : PStorage_Volume;
    volName   : pchar;
    readErr   : uint32;
    mntPath   : pchar;
    mntLen    : uint32;
    volCount  : uint32;
    { mount.asr parsing vars }
    lineStart : uint32;
    lineEnd   : uint32;
    lineLen   : uint32;
    lineBuf   : pchar;
    expanded  : pchar;
    argStart  : uint32;
    spacePos  : uint32;
    srcPath   : pchar;
    tgtPath   : pchar;
begin
    debug.tracer.push_trace('driver.storage.vfs.auto_mount_volumes.enter');

    { Subscribe even when no disks were present at boot. Avoid duplicate watches
      if the boot mount pass is invoked again. }
    if autoMountWatch = 0 then
        autoMountWatch := driver.storage.vol.mgr.watch_lifecycle(@mount_added_volume, nil);

    volCount := driver.storage.vol.mgr.get_volume_count();
    if volCount = 0 then begin
        debug.tracer.push_trace('driver.storage.vfs.auto_mount_volumes.exit');
        exit;
    end;

    if volCount > 256 then volCount := 256; { sanity cap }

    for i := 0 to volCount - 1 do begin
        vol := driver.storage.vol.mgr.get_volume(i);
        if vol = nil then continue;
        if vol^.filesystem = nil then continue;


        if mountDefaultVolume(vol) <> eNone then
            io.syslog.logln('VFS','Could not allocate a default mount name for volume.');
    end;

    { Process mount.asr from the boot volume.
      Each line has the form:  mnt {device}<source> <target>
      {device} uses the stable /boot alias, including when labels contain spaces.
      A symlink is created: target -> expanded_source. }
    for i := 0 to volCount - 1 do begin
        vol := driver.storage.vol.mgr.get_volume(i);
        if vol = nil then continue;
        if vol^.filesystem = nil then continue;
        if not vol^.isBootDrive then continue;
        if vol^.filesystem^.fileSizeCallback = nil then continue;
        if vol^.filesystem^.readOffsetCallback = nil then continue;

        { Stable across label changes; safe in the space-delimited mount script. }
        volName := stringCopy('/boot');

        mntLen := vol^.filesystem^.fileSizeCallback(vol, '', 'MOUNT.ASR');

        if mntLen > 0 then begin
            mntPath := pchar(kalloc(mntLen + 1));
            readErr := vol^.filesystem^.readOffsetCallback(vol, '', 'MOUNT.ASR', 0, puint32(mntPath), mntLen, nil);
            mntPath[mntLen] := char(0);

            if readErr > 0 then begin

            lineStart := 0;
            while lineStart < mntLen do begin
                { Find end of line }
                lineEnd := lineStart;
                while (lineEnd < mntLen) and (mntPath[lineEnd] <> char(10)) and (mntPath[lineEnd] <> char(13)) do
                    lineEnd := lineEnd + 1;

                lineLen := lineEnd - lineStart;
                if lineLen > 0 then begin
                    lineBuf := pchar(kalloc(lineLen + 1));
                    core.util.memcpy(uint32(mntPath) + lineStart, uint32(lineBuf), lineLen);
                    lineBuf[lineLen] := char(0);

                    { Check for 'mnt ' prefix }
                    if (lineLen > 4) and
                       (lineBuf[0] = 'm') and (lineBuf[1] = 'n') and
                       (lineBuf[2] = 't') and (lineBuf[3] = ' ') then begin
                        { Replace {device} with actual boot volume path }
                        expanded := stringReplace(lineBuf, '{device}', volName);

                        { Find the two space-separated arguments after 'mnt ' }
                        argStart := 4;
                        { Skip leading spaces }
                        while (argStart < stringSize(expanded)) and (expanded[argStart] = ' ') do
                            argStart := argStart + 1;
                        { Find the space between source and target }
                        spacePos := argStart;
                        while (spacePos < stringSize(expanded)) and (expanded[spacePos] <> ' ') do
                            spacePos := spacePos + 1;

                        if spacePos < stringSize(expanded) then begin
                            srcPath := stringSub(expanded, argStart, spacePos - argStart);
                            { Skip spaces before target }
                            argStart := spacePos + 1;
                            while (argStart < stringSize(expanded)) and (expanded[argStart] = ' ') do
                                argStart := argStart + 1;
                            { Target runs to end of line (strip trailing spaces) }
                            spacePos := stringSize(expanded);
                            while (spacePos > argStart) and (expanded[spacePos - 1] = ' ') do
                                spacePos := spacePos - 1;

                            if spacePos > argStart then begin
                                tgtPath := stringSub(expanded, argStart, spacePos - argStart);

                                CreateSymlink(tgtPath, srcPath);

                                io.syslog.writestring('VFS: mount.asr symlink ');
                                io.syslog.writestring(tgtPath);
                                io.syslog.writestring(' -> ');
                                io.syslog.writestringln(srcPath);

                                kfree(void(tgtPath));
                            end;
                            kfree(void(srcPath));
                        end;
                        kfree(void(expanded));
                    end;
                    kfree(void(lineBuf));
                end;

                { Advance past line ending (handle CR, LF, CRLF) }
                if (lineEnd < mntLen) and (mntPath[lineEnd] = char(13)) then
                    lineEnd := lineEnd + 1;
                if (lineEnd < mntLen) and (mntPath[lineEnd] = char(10)) then
                    lineEnd := lineEnd + 1;
                lineStart := lineEnd;
            end;

            end; { readErr > 0 }

            kfree(void(mntPath));
        end;

        kfree(void(volName));
        break; { only one boot volume }
    end;

    debug.tracer.push_trace('driver.storage.vfs.auto_mount_volumes.exit');
end;

{ Init }

procedure init();
var
    ht : PHashMap;
    obj : PVFSObject;
    nullOps : TVFSDeviceOps;
    zeroOps : TVFSDeviceOps;

begin
    debug.tracer.push_trace('driver.storage.vfs.init.enter');

    { Init watch table }
    WatchInited := false;
    InitWatchTable;
    arch.x86.isr.tmr0.hook(uint32(@ChangeWaitTick));

    { Init directory cache }
    DirCacheReady := false;
    DirCache_Init;

    { VFS Root Creation }
    Root:= createVirtualDirectory();
    Root^.Parent:= nil;
    Root^.ObjectName:= stringNew(1);
    Root^.ObjectName[0]:= '/';

    { Init Push/Pop Stack for PUSHD & POPD }

    { Per-process Cwd is initialised to '/' by proc.mgr.create }

    { Create the Default VFS Directories }
    newVirtualDirectory('/dev');
    newVirtualDirectory('/disk');
    newVirtualDirectory('/mnt');

    { Register built-in device nodes }
    nullOps.Read  := @DevNull_Read;
    nullOps.Write := @DevNull_Write;
    nullOps.Size  := @DevNull_Size;
    RegisterDevice('/dev/null', @nullOps, nil);

    zeroOps.Read  := @DevZero_Read;
    zeroOps.Write := @DevZero_Write;
    zeroOps.Size  := @DevZero_Size;
    RegisterDevice('/dev/zero', @zeroOps, nil);










    debug.tracer.push_trace('driver.storage.vfs.init.exit');
end;

{ ---- VFS Unit Tests ---- }

{ Watch test callback — increments the uint32 pointed to by userdata }
procedure UTestWatchCb(event : TVFSWatchEvent; path : pchar; userdata : pointer);
begin
    if userdata <> nil then
        inc(puint32(userdata)^);
end;

type
    PDeleteTest = ^TDeleteTest;
    TDeleteTest = record
        Files, Directories, Completions : uint32;
        ExpectedPath : pchar;
        ResultCode, CompletedError : TError;
        PathMatches : boolean;
    end;

procedure UTestDeleteFile(vol : PStorage_Volume; path : pchar; status : puint32);
var state : PDeleteTest;
begin
    state := PDeleteTest(vol^.fsPrivate);
    inc(state^.Files);
    state^.PathMatches := stringEquals(path, state^.ExpectedPath);
    status^ := uint32(state^.ResultCode);
end;

procedure UTestDeleteDirectory(vol : PStorage_Volume; path : pchar; status : puint32);
begin
    UTestDeleteFile(vol, path, status);
    dec(PDeleteTest(vol^.fsPrivate)^.Files);
    inc(PDeleteTest(vol^.fsPrivate)^.Directories);
end;

procedure UTestDeleteComplete(error : TError; userdata : pointer);
begin
    inc(PDeleteTest(userdata)^.Completions);
    PDeleteTest(userdata)^.CompletedError := error;
end;

procedure TestChangeWaits(context : PTestContext);
var
    queueWait, timedWait : TChangeWait;
    queueProcess, timedProcess : TProcessContext;
    flags : uint32;
    wokeQueue, waitedUntilDeadline, wokeTimed, cancelled : Boolean;
    handle : TFileHandle;
    revision : uint64;
    watches : array[0..1] of TChangeWatch;
    selected : sint32;
    error : TError;
begin
    memset(uint32(@queueWait), 0, SizeOf(queueWait));
    memset(uint32(@timedWait), 0, SizeOf(timedWait));
    queueProcess.State := psAwaiting;
    timedProcess.State := psAwaiting;
    queueWait.Process := @queueProcess;
    queueWait.Source := @queueProcess;
    timedWait.Process := @timedProcess;
    timedWait.Source := @timedProcess;
    timedWait.Deadline := 100;
    flags := LockVFS;
    InsertChangeWait(@queueWait);
    InsertChangeWait(@timedWait);
    NotifyChange(queueWait.Source);
    wokeQueue := queueProcess.State = psReady;
    ExpireChangeWaits(99);
    waitedUntilDeadline := timedProcess.State = psAwaiting;
    ExpireChangeWaits(100);
    wokeTimed := timedWait.TimedOut and (timedProcess.State = psReady);
    queueProcess.State := psAwaiting;
    InsertChangeWait(@queueWait);
    CancelChangeWait(@queueWait);
    cancelled := queueWait.Closed and (queueProcess.State = psReady);
    RemoveChangeWait(@queueWait);
    RemoveChangeWait(@timedWait);
    UnlockVFS(flags);
    test.harness.Assert(context, wokeQueue, 'publication wakes the matching waiter');
    test.harness.Assert(context, waitedUntilDeadline, 'unrelated publication leaves timed wait parked');
    test.harness.Assert(context, wokeTimed, 'deadline wakes the timed waiter');
    test.harness.Assert(context, cancelled, 'closing a wait wakes it with cancellation');

    handle := OpenDirectory('/dev', @error);
    test.harness.Assert(context, (handle <> 0) and (error = eNone), 'open a directory in the VFS handle table');
    if handle <> 0 then begin
        revision := 0;
        watches[0].Handle := handle;
        watches[0].Scope := csChildren;
        watches[0].Revision := 0;
        watches[1] := watches[0];
        test.harness.Assert(context, (AwaitChanges(watches, 0, selected) = eFileInUse) and (selected = 1), 'a duplicate watch fails at the second entry');
        test.harness.Assert(context, AwaitChange(handle, csChildren, revision, 0) = eNotSupported, 'directory wait requires a filesystem opt-in');
        test.harness.Assert(context, CloseFile(handle) = eNone, 'close a directory descriptor');
    end;
end;

procedure TestVirtualLinkHandles(context : PTestContext);
var
    handle    : TFileHandle;
    duplicate : TFileHandle;
    observer  : TFileHandle;
    length    : uint32;
    kind      : uint32;
    status    : TError;
    target    : array[0..15] of Char;

begin
    status := CreateObject(0, '/utest_vfs/pending-link', 3, OBJECT_ACCESS_INFO or OBJECT_ACCESS_WRITE_INFO, 0, 2, handle);
    test.harness.Assert(context, status = eNone, 'create pending symbolic link');
    if status = eNone then begin
        test.harness.Assert(context, GetObjectFromPath('/utest_vfs/pending-link') = nil, 'pending symbolic link is invisible');
        test.harness.Assert(context, CloseFile(handle) = eNone, 'close discards pending symbolic link');
        test.harness.Assert(context, GetObjectFromPath('/utest_vfs/pending-link') = nil, 'discarded symbolic link remains invisible');
    end;
    status := CreateObject(0, '/utest_vfs/public-link', 3, OBJECT_ACCESS_INFO or OBJECT_ACCESS_WRITE_INFO or OBJECT_ACCESS_DELETE or OBJECT_ACCESS_RENAME, 0, 2, handle);
    test.harness.Assert(context, status = eNone, 'reserve public symbolic link');
    if status <> eNone then exit;
    test.harness.Assert(context, SetLinkTarget(handle, PChar('/dev'), 4) = eNone, 'setting target publishes symbolic link');
    test.harness.Assert(context, GetObjectFromPath('/utest_vfs/public-link') = GetObjectFromPath('/dev'), 'normal lookup follows published target');
    test.harness.Assert(context, GetObjectKind(handle, kind) = eNone, 'query public link type');
    test.harness.Assert(context, kind = 3, 'no-follow handle has symbolic link kind');
    test.harness.Assert(context, GetLinkTarget(handle, nil, 0, length) = eNone, 'query link target length');
    test.harness.Assert(context, length = 4, 'target length excludes terminator');
    test.harness.Assert(context, GetLinkTarget(handle, @target[0], 2, length) = eBufferTooSmall, 'short target buffer is reported');
    status := DuplicateFile(handle, duplicate);
    test.harness.Assert(context, status = eNone, 'duplicate symbolic link descriptor');
    if status = eNone then begin
        test.harness.Assert(context, CloseFile(handle) = eNone, 'closing primary retains duplicate');
        handle := duplicate;
    end;
    status := OpenObject(0, '/utest_vfs/public-link', OBJECT_ACCESS_INFO, 1, 0, observer);
    test.harness.Assert(context, status = eNone, 'open published link without following');
    test.harness.Assert(context, RenameObject(handle, 0, '/utest_vfs/public-link-moved', 0) = eNone, 'rename link by identity');
    test.harness.Assert(context, SetLinkTarget(handle, PChar('/mnt'), 4) = eNone, 'replace target through moved link');
    if observer <> 0 then begin
        test.harness.Assert(context, GetLinkTarget(observer, @target[0], SizeOf(target), length) = eNone, 'other handle retains renamed link identity');
        target[4] := #0;
        test.harness.Assert(context, (length = 4) and stringEquals(@target[0], '/mnt'), 'observer sees updated metadata');
    end;
    test.harness.Assert(context, DeleteObject(handle) = eNone, 'delete symbolic link without deleting target');
    test.harness.Assert(context, GetObjectFromPath('/mnt') <> nil, 'link destination survives deletion');
    if observer <> 0 then begin
        test.harness.Assert(context, GetLinkTarget(observer, nil, 0, length) = eInvalidHandle, 'deleted link identity is invalid');
        CloseFile(observer);
    end;
    CloseFile(handle);
end;

procedure TestDirectoryHandleCursor(context : PTestContext);
var
    handle      : TFileHandle;
    duplicate   : TFileHandle;
    position    : uint64;
    required    : uint32;
    transferred : uint32;
    buffer      : PUInt8;
    status      : TError;

begin
    status := OpenObject(0, '/utest_vfs', OBJECT_ACCESS_READ, 2, 0, handle);
    test.harness.Assert(context, status = eNone, 'open public directory handle');
    if status <> eNone then exit;
    status := DuplicateFile(handle, duplicate);
    test.harness.Assert(context, status = eNone, 'duplicate directory handle');
    if status = eNone then begin
        status := ReadFileCurrent(handle, nil, 0, required);
        test.harness.Assert(context, (status = eBufferTooSmall) and (required >= SizeOf(TDirectoryReadHeader)), 'directory read reports next record capacity');
        if (status = eBufferTooSmall) and (required >= SizeOf(TDirectoryReadHeader)) then begin
            buffer := PUInt8(kalloc(required));
            if buffer <> nil then begin
                test.harness.Assert(context, ReadFileCurrent(handle, buffer, required, transferred) = eNone, 'read one whole directory record');
                test.harness.Assert(context, (transferred = required) and (PDirectoryReadHeader(buffer)^.NextPosition = 1), 'directory record contains next position');
                test.harness.Assert(context, (TellFile(duplicate, position) = eNone) and (position = 1), 'duplicate shares directory cursor');
                test.harness.Assert(context, CloseFile(handle) = eNone, 'close primary directory handle');
                handle := duplicate;
                duplicate := 0;
                test.harness.Assert(context, (SeekFile(handle, 0, 0, position) = eNone) and (position = 0), 'remaining duplicate can seek directory');
                kfree(void(buffer));
            end;
        end;
        if duplicate <> 0 then CloseFile(duplicate);
    end;
    CloseFile(handle);
end;

procedure UnitTest;
var
    mountVolA, mountVolB : PStorage_Volume;
    mountFS : PFilesystem;
    mountDevice : PStorage_Device;
    deleteState : TDeleteTest;
    context : TTestContext;
    result         : TIsPathValid;
    errCode        : TError;
    absPath        : pchar;
    map            : PHashMap;
    map2           : PHashMap;
    obj            : PVFSObject;
    watchId        : uint32;
    watchFired     : uint32;
    watchEvt       : TVFSWatchEvent;
    i              : uint32;
    tmpKey         : pchar;
    devHandle      : TFileHandle;
    devErr         : TError;
    devBuf         : puint8;
    devRead        : uint32;
    devBytesRead   : uint32;
    devCallbackOk  : boolean;
    devOps         : TVFSDeviceOps;

begin
    test.harness.Start(@context, 'driver.storage.vfs');
    TestChangeWaits(@context);
    { Synthetic mount objects only: no filesystem callback performs disk I/O. }
    mountVolA := PStorage_Volume(kalloc(sizeof(TStorage_Volume)));
    mountVolB := PStorage_Volume(kalloc(sizeof(TStorage_Volume)));
    mountFS := PFilesystem(kalloc(sizeof(TFilesystem)));
    mountFS^.sName := 'MOUNTTEST';
    mountVolA^.filesystem := mountFS; mountVolB^.filesystem := mountFS;
    test.harness.Assert(@context, not VolumeCanDispatch(mountVolA), 'A volume with a missing device requires explicit opt-in');
    mountVolA^.lifecycleFlags := STORAGE_VOLUME_FLAG_DEVICELESS;
    test.harness.Assert(@context, VolumeCanDispatch(mountVolA), 'An intentionally device-less volume can dispatch');
    mountVolA^.lifecycleFlags := STORAGE_VOLUME_FLAG_DEVICELESS or STORAGE_VOLUME_FLAG_REMOVED;
    test.harness.Assert(@context, not VolumeCanDispatch(mountVolA), 'A removed device-less volume cannot dispatch');
    mountVolA^.lifecycleFlags := 0;
    mountVolA^.id := $FFFFFFFE; mountVolB^.id := $FFFFFFFD;
    tmpKey := defaultVolumeName(mountVolA);
    test.harness.Assert(@context, stringEquals(tmpKey,'vol4294967294'),'unlabelled default mount name'); kfree(void(tmpKey));
    memcpy(uint32(pchar('MY DATA')),uint32(@mountVolA^.labelText[0]),8);
    tmpKey := defaultVolumeName(mountVolA);
    test.harness.Assert(@context, stringEquals(tmpKey,'MY DATA'),'label spaces preserved'); kfree(void(tmpKey));
    memset(uint32(@mountVolA^.labelText[0]),0,sizeof(mountVolA^.labelText));
    memcpy(uint32(pchar('A/B')),uint32(@mountVolA^.labelText[0]),4);
    tmpKey := defaultVolumeName(mountVolA);
    test.harness.Assert(@context, stringEquals(tmpKey,'A_B'),'label cannot create nested mount paths'); kfree(void(tmpKey));
    memset(uint32(@mountVolA^.labelText[0]),0,sizeof(mountVolA^.labelText));
    memcpy(uint32(pchar('..')),uint32(@mountVolA^.labelText[0]),3);
    tmpKey := defaultVolumeName(mountVolA);
    test.harness.Assert(@context, stringEquals(tmpKey,'vol4294967294'),'dot-dot label falls back safely'); kfree(void(tmpKey));
    memcpy(uint32(pchar('__MOUNT_TEST__')),uint32(@mountVolA^.labelText[0]),15);
    mountVolB^.labelText := mountVolA^.labelText;
    test.harness.Assert(@context, mountDefaultVolume(mountVolA) = eNone,'label mount succeeds');
    obj := GetObjectFromPath('/disk/__MOUNT_TEST__');
    test.harness.Assert(@context, (obj <> nil) and (obj^.Reference = void(mountVolA)),'label mount points to correct volume');
    { Exercise shared deletion against a memory-only filesystem. }
    mountDevice := PStorage_Device(kalloc(sizeof(TStorage_Device)));
    memset(uint32(mountDevice), 0, sizeof(TStorage_Device));
    memset(uint32(@deleteState), 0, sizeof(deleteState));
    mountVolA^.device := mountDevice;
    mountVolA^.fsPrivate := @deleteState;
    test.harness.Assert(@context, DeleteFile(nil, @errCode)=eInvalidArgument, 'delete nil path');
    test.harness.Assert(@context, errCode=eInvalidArgument, 'delete error output matches result');
    test.harness.Assert(@context, DeleteDirectory('/disk/__MOUNT_TEST__/entry', nil)=eNotSupported, 'delete missing directory hook');
    mountFS^.deleteFileCallback := @UTestDeleteFile;
    mountFS^.deleteDirCallback := @UTestDeleteDirectory;
    deleteState.ExpectedPath := 'entry';
    deleteState.ResultCode := eNone;
    test.harness.Assert(@context, DeleteFile('/disk/__MOUNT_TEST__/entry', @errCode)=eNone, 'delete root file succeeds');
    test.harness.Assert(@context, (deleteState.Files=1) and (deleteState.Directories=0) and deleteState.PathMatches, 'delete routes file hook with relative path');
    deleteState.ExpectedPath := 'nested/entry';
    deleteState.ResultCode := eReadOnly;
    test.harness.Assert(@context, DeleteDirectory('/disk/__MOUNT_TEST__/nested/entry', @errCode)=eReadOnly, 'delete directory propagates filesystem failure');
    test.harness.Assert(@context, (errCode=eReadOnly) and (deleteState.Directories=1) and deleteState.PathMatches, 'delete directory hook receives nested path');
    DeleteFileAsync(nil, @errCode, @UTestDeleteComplete, @deleteState);
    test.harness.Assert(@context, (deleteState.Completions=1) and (deleteState.CompletedError=eInvalidArgument) and (errCode=eInvalidArgument), 'async file rejection completes exactly once');
    DeleteDirectoryAsync(nil, nil, @UTestDeleteComplete, @deleteState);
    test.harness.Assert(@context, (deleteState.Completions=2) and (deleteState.CompletedError=eInvalidArgument), 'async directory rejection supports nil error output');
    mountVolA^.fsPrivate := nil;
    mountVolA^.device := nil;
    kfree(void(mountDevice));
    test.harness.Assert(@context, mountDefaultVolume(mountVolB) = eNone,'duplicate labels both mount');
    obj := GetObjectFromPath('/disk/__MOUNT_TEST__-vol4294967293');
    test.harness.Assert(@context, (obj <> nil) and (obj^.Reference = void(mountVolB)),'duplicate label gets ID suffix');
    test.harness.Assert(@context, mountDefaultVolume(mountVolB) = eNone,'duplicate mount is idempotent');
    test.harness.Assert(@context, InvalidateVolume(mountVolA),'remove old label mount');
    memset(uint32(@mountVolA^.labelText[0]),0,sizeof(mountVolA^.labelText));
    memcpy(uint32(pchar('__RENAMED_TEST__')),uint32(@mountVolA^.labelText[0]),17);
    test.harness.Assert(@context, mountDefaultVolume(mountVolA) = eNone,'renamed volume remounts');
    test.harness.Assert(@context, GetObjectFromPath('/disk/__MOUNT_TEST__') = nil,'old label mount removed');
    obj := GetObjectFromPath('/disk/__RENAMED_TEST__');
    test.harness.Assert(@context, (obj <> nil) and (obj^.Reference = void(mountVolA)),'renamed mount points to same volume');
    InvalidateVolume(mountVolA); InvalidateVolume(mountVolB);
    { Exercise real registration notifications after the boot mount pass. }
    mountDevice := PStorage_Device(kalloc(sizeof(TStorage_Device)));
    memset(uint32(mountDevice),0,sizeof(TStorage_Device));
    mountDevice^.writable := true;
    mountVolA^.device := mountDevice; mountVolB^.device := mountDevice;
    memcpy(uint32(pchar('__HOTPLUG_TEST__')),uint32(@mountVolA^.labelText[0]),17);
    mountVolB^.labelText := mountVolA^.labelText;
    mountVolA^.filesystem := nil;
    driver.storage.vol.mgr.register_volume(mountDevice,mountVolA);
    test.harness.Assert(@context, GetObjectFromPath('/disk/__HOTPLUG_TEST__') = nil,'unrecognized hotplug volume is not mounted');
    mountVolB^.filesystem := mountFS;
    driver.storage.vol.mgr.register_volume(mountDevice,mountVolB);
    obj := GetObjectFromPath('/disk/__HOTPLUG_TEST__');
    test.harness.Assert(@context, (obj <> nil) and (obj^.Reference = void(mountVolB)),'registration automatically mounts recognized volume');
    test.harness.Assert(@context, (mountVolB^.lifecycleFlags and STORAGE_VOLUME_FLAG_MOUNTED) <> 0,'hotplug mount publishes mounted state');
    driver.storage.vol.mgr.delete_volume(mountVolA);
    driver.storage.vol.mgr.delete_volume(mountVolB);
    test.harness.Assert(@context, GetObjectFromPath('/disk/__HOTPLUG_TEST__') = nil,'hotplug removal clears mount');
    kfree(void(mountDevice)); kfree(void(mountFS));

    watchFired := 0;

    { ======================================================================= }
    { Phase 1 — PathValid: virtual directories created at init                }
    { ======================================================================= }
    test.harness.Assert(@context, PathValid('/')      = pvDirectory, 'PathValid(/) = dir');
    test.harness.Assert(@context, PathValid('/dev')   = pvDirectory, 'PathValid(/dev) = dir');
    test.harness.Assert(@context, PathValid('/disk')  = pvDirectory, 'PathValid(/disk) = dir');
    test.harness.Assert(@context, PathValid('/mnt')   = pvDirectory, 'PathValid(/mnt) = dir');

    { PathValid: non-existent paths }
    test.harness.Assert(@context, PathValid('/doesnotexist999') = pvInvalid, 'PathValid(nonexistent) = invalid');
    test.harness.Assert(@context, PathValid('/dev/fakefile')    = pvInvalid, 'PathValid(dev/fake) = invalid');

    { ======================================================================= }
    { Phase 1 — MakeAbsolutePath                                             }
    { ======================================================================= }
    absPath := MakeAbsolutePath('/already/abs');
    test.harness.Assert(@context, stringEquals(absPath, '/already/abs'), 'MakeAbsolutePath absolute passthrough');
    kfree(void(absPath));

    absPath := MakeAbsolutePath('/');
    test.harness.Assert(@context, stringEquals(absPath, '/'), 'MakeAbsolutePath root');
    kfree(void(absPath));

    absPath := MakeAbsolutePath('');
    test.harness.Assert(@context, absPath <> nil, 'MakeAbsolutePath empty not nil');
    test.harness.Assert(@context, absPath[0] = '/', 'MakeAbsolutePath empty returns /');
    kfree(void(absPath));

    { ======================================================================= }
    { Phase 1 — newVirtualDirectory + duplicate detection                     }
    { ======================================================================= }
    errCode := newVirtualDirectory('/utest_vfs');
    test.harness.Assert(@context, errCode = eNone, 'newVirtualDirectory /utest_vfs = eNone');
    test.harness.Assert(@context, PathValid('/utest_vfs') = pvDirectory, 'PathValid /utest_vfs after create');

    errCode := newVirtualDirectory('/utest_vfs/sub');
    test.harness.Assert(@context, errCode = eNone, 'newVirtualDirectory /utest_vfs/sub = eNone');
    test.harness.Assert(@context, PathValid('/utest_vfs/sub') = pvDirectory, 'PathValid /utest_vfs/sub');

    errCode := newVirtualDirectory('/utest_vfs');
    test.harness.Assert(@context, errCode <> eNone, 'newVirtualDirectory duplicate fails');

    { ======================================================================= }
    { Phase 1 — GetDirectoryListingFrom: root + subdir                        }
    { ======================================================================= }
    map := GetDirectoryListingFrom('/', '/');
    test.harness.Assert(@context, map <> nil, 'GetDirListingFrom(/) not nil');
    FreeDirectoryListing(map);

    map := GetDirectoryListingFrom('/utest_vfs', '/');
    test.harness.Assert(@context, map <> nil, 'GetDirListingFrom(/utest_vfs) not nil');
    { Verify snapshot contains 'sub' entry }
    obj := PVFSObject(core.ds.hashmap.get(map, 'sub'));
    test.harness.Assert(@context, obj <> nil, 'listing /utest_vfs has sub entry');
    if obj <> nil then
        test.harness.Assert(@context, obj^.ObjectType = otVDIRECTORY, 'sub entry is otVDIRECTORY');
    FreeDirectoryListing(map);

    { Snapshot independence: two listings don't alias }
    map  := GetDirectoryListingFrom('/utest_vfs', '/');
    map2 := GetDirectoryListingFrom('/utest_vfs', '/');
    test.harness.Assert(@context, map <> map2, 'two snapshots are distinct pointers');
    FreeDirectoryListing(map);
    FreeDirectoryListing(map2);
    TestDirectoryHandleCursor(@context);

    { ======================================================================= }
    { Phase 4 — CreateSymlink                                                 }
    { ======================================================================= }
    TestVirtualLinkHandles(@context);
    { Nil args }
    test.harness.Assert(@context, CreateSymlink(nil, '/dev') = eInvalidArgument, 'Symlink nil link = eInvalidArgument');
    test.harness.Assert(@context, CreateSymlink('/utest_vfs/sl', nil) = eInvalidArgument, 'Symlink nil target = eInvalidArgument');

    { Create symlink pointing to /dev }
    errCode := CreateSymlink('/utest_vfs/devlink', '/dev');
    test.harness.Assert(@context, errCode = eNone, 'CreateSymlink /utest_vfs/devlink = eNone');

    { Symlink resolves: PathValid through symlink to /dev which is a directory }
    test.harness.Assert(@context, PathValid('/utest_vfs/devlink') = pvDirectory, 'PathValid through symlink = dir');

    { Duplicate symlink name }
    test.harness.Assert(@context, CreateSymlink('/utest_vfs/devlink', '/mnt') = eAlreadyExists, 'Symlink duplicate = eAlreadyExists');

    { Symlink in non-existent parent }
    test.harness.Assert(@context, CreateSymlink('/utest_vfs/nosuchdir/link', '/dev') = eInvalidPath, 'Symlink bad parent = eInvalidPath');

    { Verify symlink appears in listing }
    map := GetDirectoryListingFrom('/utest_vfs', '/');
    test.harness.Assert(@context, map <> nil, 'listing after symlink not nil');
    obj := PVFSObject(core.ds.hashmap.get(map, 'devlink'));
    test.harness.Assert(@context, obj <> nil, 'listing has devlink entry');
    if obj <> nil then
        test.harness.Assert(@context, obj^.ObjectType = otSYMLINK, 'devlink entry is otSYMLINK');
    FreeDirectoryListing(map);

    { ======================================================================= }
    { Phase 4b — Symlink path traversal (subdirectory after symlink)          }
    { ======================================================================= }
    { Setup: create /utest_vfs/deep/child so we can symlink to /utest_vfs/deep
      and verify traversal into child works through the symlink. }
    errCode := newVirtualDirectory('/utest_vfs/deep');
    test.harness.Assert(@context, errCode = eNone, 'newVDir /utest_vfs/deep = eNone');
    errCode := newVirtualDirectory('/utest_vfs/deep/child');
    test.harness.Assert(@context, errCode = eNone, 'newVDir /utest_vfs/deep/child = eNone');
    errCode := newVirtualDirectory('/utest_vfs/deep/child/leaf');
    test.harness.Assert(@context, errCode = eNone, 'newVDir /utest_vfs/deep/child/leaf = eNone');

    { Symlink /utest_vfs/sdeep -> /utest_vfs/deep }
    errCode := CreateSymlink('/utest_vfs/sdeep', '/utest_vfs/deep');
    test.harness.Assert(@context, errCode = eNone, 'CreateSymlink sdeep -> deep = eNone');

    { PathValid: symlink target is a directory }
    test.harness.Assert(@context, PathValid('/utest_vfs/sdeep') = pvDirectory, 'PathValid symlink sdeep = dir');

    { PathValid: traverse INTO symlink target's children }
    test.harness.Assert(@context, PathValid('/utest_vfs/sdeep/child') = pvDirectory, 'PathValid sdeep/child = dir');
    test.harness.Assert(@context, PathValid('/utest_vfs/sdeep/child/leaf') = pvDirectory, 'PathValid sdeep/child/leaf = dir');

    { PathValid: non-existent child after symlink }
    test.harness.Assert(@context, PathValid('/utest_vfs/sdeep/nope') = pvInvalid, 'PathValid sdeep/nope = invalid');

    { GetDirectoryListing through symlink shows children }
    map := GetDirectoryListing('/utest_vfs/sdeep');
    test.harness.Assert(@context, map <> nil, 'GetDirListing through symlink not nil');
    if map <> nil then begin
        obj := PVFSObject(core.ds.hashmap.get(map, 'child'));
        test.harness.Assert(@context, obj <> nil, 'symlink listing has child entry');
        if obj <> nil then
            test.harness.Assert(@context, obj^.ObjectType = otVDIRECTORY, 'child entry through symlink is vdir');
        FreeDirectoryListing(map);
    end;

    { GetDirectoryListing deeper through symlink }
    map := GetDirectoryListing('/utest_vfs/sdeep/child');
    test.harness.Assert(@context, map <> nil, 'GetDirListing sdeep/child not nil');
    if map <> nil then begin
        obj := PVFSObject(core.ds.hashmap.get(map, 'leaf'));
        test.harness.Assert(@context, obj <> nil, 'sdeep/child listing has leaf entry');
        FreeDirectoryListing(map);
    end;

    { ======================================================================= }
    { Phase 4c — Chained symlinks (symlink -> symlink -> vdir)                }
    { ======================================================================= }
    { /utest_vfs/chain1 -> /utest_vfs/sdeep (which -> /utest_vfs/deep) }
    errCode := CreateSymlink('/utest_vfs/chain1', '/utest_vfs/sdeep');
    test.harness.Assert(@context, errCode = eNone, 'CreateSymlink chain1 -> sdeep = eNone');

    { Double-hop: chain1 -> sdeep -> deep, should resolve to /utest_vfs/deep }
    test.harness.Assert(@context, PathValid('/utest_vfs/chain1') = pvDirectory, 'PathValid chain1 = dir');
    test.harness.Assert(@context, PathValid('/utest_vfs/chain1/child') = pvDirectory, 'PathValid chain1/child = dir');

    { GetDirectoryListing through chained symlink }
    map := GetDirectoryListing('/utest_vfs/chain1');
    test.harness.Assert(@context, map <> nil, 'GetDirListing chain1 not nil');
    if map <> nil then begin
        obj := PVFSObject(core.ds.hashmap.get(map, 'child'));
        test.harness.Assert(@context, obj <> nil, 'chain1 listing has child');
        FreeDirectoryListing(map);
    end;

    { ======================================================================= }
    { Phase 4d — Symlink cycle detection (max depth guard)                    }
    { ======================================================================= }
    { Create a cycle: /utest_vfs/cyc_a -> /utest_vfs/cyc_b
                      /utest_vfs/cyc_b -> /utest_vfs/cyc_a }
    errCode := CreateSymlink('/utest_vfs/cyc_a', '/utest_vfs/cyc_b');
    test.harness.Assert(@context, errCode = eNone, 'CreateSymlink cyc_a -> cyc_b = eNone');
    errCode := CreateSymlink('/utest_vfs/cyc_b', '/utest_vfs/cyc_a');
    test.harness.Assert(@context, errCode = eNone, 'CreateSymlink cyc_b -> cyc_a = eNone');

    { PathValid on a cycle should return pvInvalid (not hang or crash) }
    test.harness.Assert(@context, PathValid('/utest_vfs/cyc_a') = pvInvalid, 'PathValid symlink cycle = invalid');

    { GetDirectoryListing on a cycle returns nil }
    map := GetDirectoryListing('/utest_vfs/cyc_a');
    test.harness.Assert(@context, map = nil, 'GetDirListing symlink cycle = nil');

    { ======================================================================= }
    { Phase 4e — Symlink to root (/) }
    { ======================================================================= }
    errCode := CreateSymlink('/utest_vfs/rootlink', '/');
    test.harness.Assert(@context, errCode = eNone, 'CreateSymlink rootlink -> / = eNone');
    test.harness.Assert(@context, PathValid('/utest_vfs/rootlink') = pvDirectory, 'PathValid rootlink = dir');
    test.harness.Assert(@context, PathValid('/utest_vfs/rootlink/dev') = pvDirectory, 'PathValid rootlink/dev = dir');
    test.harness.Assert(@context, PathValid('/utest_vfs/rootlink/dev/null') = pvFile, 'PathValid rootlink/dev/null = file');

    map := GetDirectoryListing('/utest_vfs/rootlink');
    test.harness.Assert(@context, map <> nil, 'GetDirListing rootlink not nil');
    if map <> nil then begin
        obj := PVFSObject(core.ds.hashmap.get(map, 'dev'));
        test.harness.Assert(@context, obj <> nil, 'rootlink listing has dev');
        FreeDirectoryListing(map);
    end;

    { ======================================================================= }
    { Phase 4 — WatchDirectory / UnwatchDirectory                             }
    { ======================================================================= }
    { Nil/invalid args return 0 }
    test.harness.Assert(@context, WatchDirectory(nil, @UTestWatchCb, nil) = 0, 'WatchDir nil path = 0');
    test.harness.Assert(@context, WatchDirectory('/dev', nil, nil) = 0, 'WatchDir nil callback = 0');

    { Register a watch on /utest_vfs }
    watchFired := 0;
    watchId := WatchDirectory('/utest_vfs', @UTestWatchCb, @watchFired);
    test.harness.Assert(@context, watchId <> 0, 'WatchDir /utest_vfs returns nonzero ID');

    { Trigger mutation: create a symlink in watched dir }
    errCode := CreateSymlink('/utest_vfs/watchtest', '/cfg');
    test.harness.Assert(@context, errCode = eNone, 'CreateSymlink for watch test = eNone');

    { Verify callback was called }
    test.harness.Assert(@context, watchFired = 1, 'Watch callback fired once');

    { Unwatch and trigger another mutation — should NOT fire }
    UnwatchDirectory(watchId);
    errCode := CreateSymlink('/utest_vfs/watchtest2', '/cfg');
    test.harness.Assert(@context, errCode = eNone, 'CreateSymlink after unwatch = eNone');
    test.harness.Assert(@context, watchFired = 1, 'Watch callback not fired after unwatch');

    { Unwatch with invalid IDs — no crash }
    UnwatchDirectory(0);
    UnwatchDirectory(9999);

    { ======================================================================= }
    { Phase 5 — Directory Cache (DirCache)                                    }
    { ======================================================================= }
    { Build a small test map to exercise the cache }
    map := core.ds.hashmap.new();
    obj := PVFSObject(kalloc(sizeof(TVFSObject)));
    obj^.ObjectType := otVDIRECTORY;
    obj^.ObjectName := stringCopy('ctest');
    obj^.Parent := nil;
    obj^.Reference := nil;
    obj^.FileSize := 0;
    core.ds.hashmap.add(map, stringCopy('ctest'), void(obj));

    { Store into cache with nil volume }
    DirCache_Store(nil, '/cachetest', map);

    { Lookup should return a valid deep copy }
    map2 := DirCache_Lookup(nil, '/cachetest');
    test.harness.Assert(@context, map2 <> nil, 'DirCache_Lookup hit after store');
    if map2 <> nil then begin
        obj := PVFSObject(core.ds.hashmap.get(map2, 'ctest'));
        test.harness.Assert(@context, obj <> nil, 'Cache clone has ctest entry');
        if obj <> nil then
            test.harness.Assert(@context, obj^.ObjectType = otVDIRECTORY, 'Cache ctest is otVDIRECTORY');
        FreeDirectoryListing(map2);
    end;

    { Clone is independent — freeing it doesn't break a second lookup }
    map2 := DirCache_Lookup(nil, '/cachetest');
    test.harness.Assert(@context, map2 <> nil, 'DirCache_Lookup second hit still valid');
    if map2 <> nil then
        FreeDirectoryListing(map2);

    { Invalidate and verify miss }
    DirCache_Invalidate(nil, '/cachetest');
    map2 := DirCache_Lookup(nil, '/cachetest');
    test.harness.Assert(@context, map2 = nil, 'DirCache_Lookup miss after invalidate');

    { LRU eviction: fill all 16 slots + 1 to force eviction }
    for i := 0 to DIR_CACHE_SLOTS do begin
        tmpKey := intToString(i);
        DirCache_Store(nil, tmpKey, map);
        kfree(void(tmpKey));
    end;
    { First entry (key '0') should have been evicted since it had lowest tick }
    map2 := DirCache_Lookup(nil, '0');
    test.harness.Assert(@context, map2 = nil, 'DirCache LRU evicted oldest slot');
    { Last entry should still be cached }
    tmpKey := intToString(DIR_CACHE_SLOTS);
    map2 := DirCache_Lookup(nil, tmpKey);
    test.harness.Assert(@context, map2 <> nil, 'DirCache LRU newest slot still cached');
    if map2 <> nil then
        FreeDirectoryListing(map2);
    kfree(void(tmpKey));

    { Clean up: invalidate all test entries }
    DirCache_Invalidate(nil, nil);
    { Free the test source map }
    FreeDirectoryListing(map);

    { ======================================================================= }
    { Phase 6 — Device Nodes (/dev/null, /dev/zero, RegisterDevice)           }
    { ======================================================================= }

    { PathValid: device nodes are files }
    test.harness.Assert(@context, PathValid('/dev/null') = pvFile, 'PathValid /dev/null = pvFile');
    test.harness.Assert(@context, PathValid('/dev/zero') = pvFile, 'PathValid /dev/zero = pvFile');

    { RegisterDevice: duplicate detection }
    devOps.Read  := @DevNull_Read;
    devOps.Write := @DevNull_Write;
    devOps.Size  := @DevNull_Size;
    test.harness.Assert(@context, RegisterDevice('/dev/null', @devOps, nil) = eAlreadyExists, 'RegisterDevice dup = eAlreadyExists');

    { RegisterDevice: nil args }
    test.harness.Assert(@context, RegisterDevice(nil, @devOps, nil) = eInvalidArgument, 'RegisterDevice nil path');
    test.harness.Assert(@context, RegisterDevice('/dev/test', nil, nil) = eInvalidArgument, 'RegisterDevice nil ops');

    { RegisterDevice: bad parent }
    test.harness.Assert(@context, RegisterDevice('/nosuchdir/dev', @devOps, nil) = eDirectoryDoesNotExist, 'RegisterDevice bad parent');

    { /dev/null — open + read returns 0 bytes (EOF) }
    devHandle := OpenFile('/dev/null', omRead, @devErr);
    test.harness.Assert(@context, (devHandle <> 0) and (devErr = eNone), 'OpenFile /dev/null ok');
    devBuf := puint8(kalloc(64));
    core.util.memset(uint32(devBuf), $FF, 64);
    devRead := ReadFile(devHandle, 0, devBuf, 64);
    test.harness.Assert(@context, devRead = 0, '/dev/null read returns 0');
    test.harness.Assert(@context, FileSizeFromHandle(devHandle) = 0, '/dev/null size = 0');
    CloseFile(devHandle);

    { /dev/null — open write mode, write is accepted }
    devHandle := OpenFile('/dev/null', omWrite, @devErr);
    test.harness.Assert(@context, (devHandle <> 0) and (devErr = eNone), 'OpenFile /dev/null write ok');
    devRead := WriteFile(devHandle, 0, devBuf, 32);
    test.harness.Assert(@context, devRead = 32, '/dev/null write returns length');
    CloseFile(devHandle);

    { /dev/zero — open + read fills buffer with zeroes }
    core.util.memset(uint32(devBuf), $FF, 64);
    devHandle := OpenFile('/dev/zero', omRead, @devErr);
    test.harness.Assert(@context, (devHandle <> 0) and (devErr = eNone), 'OpenFile /dev/zero ok');
    devRead := ReadFile(devHandle, 0, devBuf, 64);
    test.harness.Assert(@context, devRead = 64, '/dev/zero read returns length');
    test.harness.Assert(@context, devBuf[0] = 0, '/dev/zero byte 0 = 0');
    test.harness.Assert(@context, devBuf[63] = 0, '/dev/zero byte 63 = 0');
    CloseFile(devHandle);

    { /dev/zero — two reads at different offsets }
    devHandle := OpenFile('/dev/zero', omRead, @devErr);
    test.harness.Assert(@context, (devHandle <> 0) and (devErr = eNone), 'OpenFile /dev/zero read2 ok');
    core.util.memset(uint32(devBuf), $FF, 64);
    devRead := ReadFile(devHandle, 0, devBuf, 16);
    test.harness.Assert(@context, devRead = 16, '/dev/zero read at 0 = 16');
    test.harness.Assert(@context, devBuf[0] = 0, '/dev/zero read at 0 byte 0 = 0');
    devRead := ReadFile(devHandle, 16, devBuf, 16);
    test.harness.Assert(@context, devRead = 16, '/dev/zero read at 16 = 16');
    CloseFile(devHandle);

    { /dev/zero — ReadFileAsync device dispatch }
    devHandle := OpenFile('/dev/zero', omRead, @devErr);
    test.harness.Assert(@context, (devHandle <> 0) and (devErr = eNone), 'OpenFile /dev/zero for async ok');
    core.util.memset(uint32(devBuf), $FF, 64);
    devBytesRead := 0;
    devCallbackOk := false;
    ReadFileAsync(devHandle, 0, devBuf, 32, @devBytesRead, nil, nil);
    test.harness.Assert(@context, devBytesRead = 32, '/dev/zero ReadFileAsync bytesRead = 32');
    test.harness.Assert(@context, devBuf[0] = 0, '/dev/zero ReadFileAsync byte 0 = 0');
    CloseFile(devHandle);

    { /dev/null appears in /dev listing }
    map := GetDirectoryListingFrom('/dev', '/');
    test.harness.Assert(@context, map <> nil, 'listing /dev not nil');
    if map <> nil then begin
        obj := PVFSObject(core.ds.hashmap.get(map, 'null'));
        test.harness.Assert(@context, obj <> nil, 'listing /dev has null entry');
        if obj <> nil then
            test.harness.Assert(@context, obj^.ObjectType = otDEVICE, '/dev/null entry is otDEVICE');
        obj := PVFSObject(core.ds.hashmap.get(map, 'zero'));
        test.harness.Assert(@context, obj <> nil, 'listing /dev has zero entry');
        if obj <> nil then
            test.harness.Assert(@context, obj^.ObjectType = otDEVICE, '/dev/zero entry is otDEVICE');
        FreeDirectoryListing(map);
    end;

    { /dev/null — write: accepted }
    devHandle := OpenFile('/dev/null', omWrite, @devErr);
    test.harness.Assert(@context, (devHandle <> 0) and (devErr = eNone), 'OpenFile /dev/null write ok');
    core.util.memset(uint32(devBuf), $AA, 64);
    devRead := WriteFile(devHandle, 0, devBuf, 20);
    test.harness.Assert(@context, devRead = 20, '/dev/null write1 = 20');
    devRead := WriteFile(devHandle, 20, devBuf, 12);
    test.harness.Assert(@context, devRead = 12, '/dev/null write2 = 12');
    CloseFile(devHandle);

    { /dev/null — write via WriteFileAsync }
    devHandle := OpenFile('/dev/null', omWrite, @devErr);
    test.harness.Assert(@context, (devHandle <> 0) and (devErr = eNone), 'OpenFile /dev/null write async ok');
    WriteFileAsync(devHandle, 0, devBuf, 16, nil, nil, nil);
    CloseFile(devHandle);

    { /dev/zero — write: accepted (discards data) }
    devHandle := OpenFile('/dev/zero', omWrite, @devErr);
    test.harness.Assert(@context, (devHandle <> 0) and (devErr = eNone), 'OpenFile /dev/zero write ok');
    core.util.memset(uint32(devBuf), $BB, 64);
    devRead := WriteFile(devHandle, 0, devBuf, 24);
    test.harness.Assert(@context, devRead = 24, '/dev/zero write = 24');
    CloseFile(devHandle);

    kfree(puint32(devBuf));

    { --- Cleanup: remove all test objects from VFS tree --- }
    RemoveVirtualTree('/utest_vfs');

    test.harness.Finish(@context);
end;

initialization
    RegisterCommandExecutable(mkdirExecutable, '/bin/cmd/mkdir', 'mkdir',
        'Usage: mkdir <path> - create a directory', @VFS_COMMAND_MKDIR);
    RegisterCommandExecutable(rmExecutable, '/bin/cmd/rm', 'rm',
        'Usage: rm <path> - delete a file', @VFS_COMMAND_RM);
    RegisterCommandExecutable(rmdirExecutable, '/bin/cmd/rmdir', 'rmdir',
        'Usage: rmdir <path> - delete a directory', @VFS_COMMAND_RMDIR);
    RegisterCommandExecutable(mountExecutable, '/bin/cmd/mount', 'mount',
        'Usage: mount <volume index> <path> - mount a volume', @VFS_COMMAND_MOUNT);
    RegisterCommandExecutable(umountExecutable, '/bin/cmd/umount', 'umount',
        'Usage: umount <path> - unmount a mounted path', @VFS_COMMAND_UMOUNT);
    boot.mgr.registerBoot('driver.storage.vfs', @init, 'Virtual File System', BOOT_MGR_BARRIER_STORAGE);
    boot.mgr.registerBoot('driver.storage.vol.mount', @auto_mount_volumes, 'Mount Storage Volumes', BOOT_MGR_BARRIER_LATE);

end.
