//  Copyright 2026 Aaron Hance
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

unit driver.storage.vfs.directory;

interface

uses
    driver.storage.vfs.types, driver.storage.types, core.ds.hashmap;

procedure FreeDirectoryListing(map : PHashMap);

Function GetDirectoryListing(Path : pchar) : PHashMap;
function GetDirectoryListingFrom(Path : pchar; BaseDir : pchar) : PHashMap;
procedure GetDirectoryListingAsync(Path : pchar; ResultMap : PPHashMap; Callback : TIOCallback; CallbackData : pointer);

implementation

uses
    driver.storage.vfs.cache, svc.vfs, driver.storage.vfs.namespace, core.ds.lists, core.util, core.strings, memory.heap, debug.tracer, arch.x86.util;

procedure FreeDirectoryListing(map : PHashMap);
var
    i    : uint32;
    item : PHashItem;
    next : PHashItem;
    obj  : PVFSItem;
begin
    if map = nil then exit;
    for i := 0 to map^.Size - 1 do begin
        item := map^.Table[i];
        while item <> nil do begin
            next := item^.Next;
            obj  := PVFSItem(item^.Data);
            if obj <> nil then begin
                if obj^.ItemName <> nil then kfree(void(obj^.ItemName));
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

function volumeGetDirectories(vol : PStorage_Volume; RelPath : pchar; Parent : PVFSItem) : PHashMap;
var
    dirList    : PLinkedListBase;
    resultMap  : PHashMap;
    status     : uint32;
    node       : PLinkedList;
    entry      : PDirectory_Entry;
    newObj     : PVFSItem;
    i          : uint32;
    cached     : PHashMap;
    generation : uint64;

begin
    debug.tracer.push_trace('driver.storage.vfs.volumeGetDirectories.enter');
    volumeGetDirectories := nil;

    if not VolumeCanDispatch(vol) then exit;
    if vol^.filesystem^.readDirCallback = nil then exit;

    { --- Cache lookup --- }
    cached := nil;
    if vol^.device <> nil then begin
        generation := DirCache_Generation;
        cached := DirCache_Lookup(vol, RelPath);
    end;
    if cached <> nil then begin
        volumeGetDirectories := cached;
        debug.tracer.push_trace('driver.storage.vfs.volumeGetDirectories.cacheHit');
        exit;
    end;

    status := ord(eNone);
    dirList := vol^.filesystem^.readDirCallback(vol, RelPath, @status);
    if status <> ord(eNone) then begin
        if dirList <> nil then begin
            node := dirList^.Head;
            while node <> nil do begin
                entry := PDirectory_Entry(node^.Data);
                if (entry <> nil) and (entry^.fileName <> nil) then kfree(void(entry^.fileName));
                node := node^.Next;
            end;
            LL_Free(dirList);
        end;
        exit;
    end;

    resultMap := core.ds.hashmap.new();

    if (dirList <> nil) and (LL_Size(dirList) > 0) then begin
        for i := 0 to LL_Size(dirList) - 1 do begin
            entry := PDirectory_Entry(LL_Get(dirList, i));
            if (entry = nil) or (entry^.fileName = nil) then continue;
            newObj := PVFSItem(kalloc(sizeof(TVFSItem)));
            newObj^.Parent := Parent;
            newObj^.Reference := nil;
            newObj^.FileSize := entry^.fileSize;

            case entry^.entryType of
                directoryEntry: newObj^.ItemType := itDirectory;
                fileEntry:      newObj^.ItemType := itFile;
                mountEntry:     newObj^.ItemType := itMount;
            end;

            { Filesystem provides the display name directly in entry^.fileName }
            newObj^.ItemName := stringCopy(entry^.fileName);
            core.ds.hashmap.add(resultMap, stringCopy(entry^.fileName), void(newObj));
            { Free the fileName allocated by the filesystem's readDirCallback }
            kfree(void(entry^.fileName));
            entry^.fileName := nil;
        end;
        LL_Free(dirList);
    end else if dirList <> nil then
        LL_Free(dirList);

    { --- Cache store (deep copy kept in cache, caller owns resultMap) --- }
    if vol^.device <> nil then DirCache_Store(vol, RelPath, resultMap, generation);

    volumeGetDirectories := resultMap;
    debug.tracer.push_trace('driver.storage.vfs.volumeGetDirectories.exit');
end;

Function GetDirectoryListing(Path : pchar) : PHashMap;
var
    Obj      : PVFSItem;
    volRel   : pchar;
    liveMap  : PHashMap;
    snap     : PHashMap;
    si       : uint32;
    liveItem : PHashItem;
    liveObj  : PVFSItem;
    snapObj  : PVFSItem;

begin
    debug.tracer.push_trace('driver.storage.vfs.GetDirectoryListing.enter');
    volRel := nil;
    Obj:= GetItemFromPathEx(Path, volRel);
    if Obj <> nil then begin
        Case Obj^.ItemType of
            itVirtualDirectory:begin
                { Return a snapshot copy — FreeDirectoryListing owns the
                  returned map and must NOT free live-tree VFSObjects. }
                liveMap := PHashMap(Obj^.Reference);
                snap    := core.ds.hashmap.new();
                if liveMap <> nil then begin
                    for si := 0 to liveMap^.Size - 1 do begin
                        liveItem := liveMap^.Table[si];
                        while liveItem <> nil do begin
                            liveObj := PVFSItem(liveItem^.Data);
                            if liveObj <> nil then begin
                                snapObj := PVFSItem(kalloc(sizeof(TVFSItem)));
                                snapObj^.ItemType := liveObj^.ItemType;
                                snapObj^.ItemName := stringCopy(liveItem^.Key);
                                snapObj^.Reference  := liveObj^.Reference;
                                snapObj^.Parent     := liveObj^.Parent;
                                snapObj^.FileSize   := liveObj^.FileSize;
                                core.ds.hashmap.add(snap, stringCopy(liveItem^.Key), void(snapObj));
                            end;
                            liveItem := liveItem^.Next;
                        end;
                    end;
                end;
                GetDirectoryListing := snap;
            end;
            itDrive:begin
                if volRel = nil then begin
                    volRel := stringNew(1);
                    volRel[0] := '/';
                end;
                GetDirectoryListing:= volumeGetDirectories(PStorage_Volume(Obj^.Reference), volRel, Obj);
            end; 
            itDevice:begin
                GetDirectoryListing:= nil;
            end;
            itFile, itDirectory, itVirtualFile:begin
                GetDirectoryListing:= nil;
            end; 
            itMount:begin
                GetDirectoryListing:= GetDirectoryListing(PVFSMount(Obj^.Reference)^.Path);
            end;
        end;
    end else begin
        GetDirectoryListing:= nil;
    end;
    if volRel <> nil then kfree(void(volRel));
    debug.tracer.push_trace('driver.storage.vfs.GetDirectoryListing.exit');
end;

type
    TVFSDirAsyncCtx = record
        Request      : TVFSRequest;
        Map          : PHashMap;
        Path         : pchar;     { absolute path to list (freed by completion) }
        ResultMap    : PPHashMap;  { caller's pointer — written before callback }
    end;
    PVFSDirAsyncCtx = ^TVFSDirAsyncCtx;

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
function RunListing(request : PVFSRequest) : TError;
var ctx : PVFSDirAsyncCtx;
begin
    ctx := PVFSDirAsyncCtx(request);
    ctx^.Map := GetDirectoryListing(ctx^.Path);
    if ctx^.Map = nil then exit(eInvalidPath);
    RunListing := eNone;
end;

procedure FinishListing(request : PVFSRequest; deliver : boolean);
var ctx : PVFSDirAsyncCtx;
begin
    ctx := PVFSDirAsyncCtx(request);
    if deliver then ctx^.ResultMap^ := ctx^.Map
    else FreeDirectoryListing(ctx^.Map);
    kfree(void(ctx^.Path));
end;

procedure GetDirectoryListingAsync(Path : pchar; ResultMap : PPHashMap; Callback : TIOCallback; CallbackData : pointer);
var
    ctx     : PVFSDirAsyncCtx;
    absPath : pchar;
    status  : TError;
begin
    debug.tracer.push_trace('driver.storage.vfs.GetDirectoryListingAsync.enter');
    if ResultMap <> nil then ResultMap^ := nil;

    if (Path = nil) or (ResultMap = nil) then begin
        if Callback <> nil then Callback(eInvalidArgument, CallbackData);
        exit;
    end;

    absPath := MakeAbsolutePath(Path);

    if absPath = nil then begin
        if Assigned(Callback) then Callback(eOutOfMemory, CallbackData);
        exit;
    end;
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
    ctx^.Request.Run := @RunListing;
    ctx^.Request.Finish := @FinishListing;
    ctx^.Request.Callback := Callback;
    ctx^.Request.Data := CallbackData;
    status := QueueIO(@ctx^.Request);
    if status <> eNone then begin
        kfree(void(ctx^.Path));
        kfree(void(ctx));
        if Assigned(Callback) then Callback(status, CallbackData);
    end;
    debug.tracer.push_trace('driver.storage.vfs.GetDirectoryListingAsync.exit');
end;

end.
