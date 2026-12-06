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

unit driver.storage.vfs.cache;

interface

uses driver.storage.types, driver.storage.vfs.types, core.ds.hashmap;

type
    { Directory Cache (LRU) }
    PDirCacheEntry = ^TVFSDirCacheEntry;
    TVFSDirCacheEntry = record
        References : uint32;       { one for the slot and one per active reader }
        Volume   : PStorage_Volume;
        Path     : pchar;          { heap-allocated relative path key }
        Map      : PHashMap;       { released with the last reference }
        Tick     : uint32;         { last-access tick for LRU eviction }
    end;

const
    DIR_CACHE_SLOTS = 64;

procedure DirCache_Init;
function DirCache_Lookup(vol : PStorage_Volume; relPath : pchar) : PHashMap;
function DirCache_Generation : uint64;
procedure DirCache_Store(vol : PStorage_Volume; relPath : pchar; map : PHashMap; generation : uint64);
procedure DirCache_Invalidate(vol : PStorage_Volume; dirPath : pchar);
function AcquireCacheEntry(vol : PStorage_Volume; relPath : pchar) : PDirCacheEntry;
procedure ReleaseCacheEntry(entry : PDirCacheEntry);
function CloneDirectoryListing(src : PHashMap) : PHashMap;

implementation

uses driver.storage.vfs.directory, memory.heap, core.strings, arch.x86.util;

var
    DirCache          : array[0..DIR_CACHE_SLOTS-1] of PDirCacheEntry;
    DirCacheTick      : uint32;
    DirCacheReady     : boolean;
    CacheGeneration   : uint64;

procedure DirCache_Init;
begin
    DirCacheReady := true;
end;

function DirCache_Generation : uint64;
var flags : uint32;
begin
    flags := SaveAndDisableInterrupts;
    DirCache_Generation := CacheGeneration;
    RestoreInterrupts(flags);
end;

{ Deep-copy a PHashMap directory listing (same layout as FreeDirectoryListing frees). }
function CloneDirectoryListing(src : PHashMap) : PHashMap;
var
    dst     : PHashMap;
    si      : uint32;
    srcItem : PHashItem;
    srcObj  : PVFSItem;
    dstObj  : PVFSItem;
begin
    CloneDirectoryListing := nil;
    if src = nil then exit;
    dst := core.ds.hashmap.new();
    for si := 0 to src^.Size - 1 do begin
        srcItem := src^.Table[si];
        while srcItem <> nil do begin
            srcObj := PVFSItem(srcItem^.Data);
            if srcObj <> nil then begin
                dstObj := PVFSItem(kalloc(sizeof(TVFSItem)));
                dstObj^.ItemType := srcObj^.ItemType;
                dstObj^.ItemName := stringCopy(srcItem^.Key);
                dstObj^.Reference  := srcObj^.Reference;
                dstObj^.Parent     := srcObj^.Parent;
                dstObj^.FileSize   := srcObj^.FileSize;
                core.ds.hashmap.add(dst, stringCopy(srcItem^.Key), void(dstObj));
            end;
            srcItem := srcItem^.Next;
        end;
    end;
    CloneDirectoryListing := dst;
end;

{ Entry contents are immutable after publication. Only the slot, reference
  count and LRU tick are accessed with interrupts disabled. }
function AcquireCacheEntry(vol : PStorage_Volume; relPath : pchar) : PDirCacheEntry;
var flags, i : uint32;
    entry : PDirCacheEntry;
begin
    AcquireCacheEntry := nil;
    flags := SaveAndDisableInterrupts;
    for i := 0 to DIR_CACHE_SLOTS - 1 do begin
        entry := DirCache[i];
        if (entry <> nil) and (entry^.Volume = vol) and stringEquals(entry^.Path, relPath) then begin
            inc(entry^.References);
            inc(DirCacheTick);
            entry^.Tick := DirCacheTick;
            AcquireCacheEntry := entry;
            break;
        end;
    end;
    RestoreInterrupts(flags);
end;

procedure ReleaseCacheEntry(entry : PDirCacheEntry);
var flags : uint32;
    last : boolean;
begin
    if entry = nil then exit;
    flags := SaveAndDisableInterrupts;
    dec(entry^.References);
    last := entry^.References = 0;
    RestoreInterrupts(flags);
    if last then begin
        FreeDirectoryListing(entry^.Map);
        kfree(void(entry^.Path));
        kfree(void(entry));
    end;
end;

function DirCache_Lookup(vol : PStorage_Volume; relPath : pchar) : PHashMap;
var entry : PDirCacheEntry;
begin
    entry := AcquireCacheEntry(vol, relPath);
    if entry = nil then exit(nil);
    DirCache_Lookup := CloneDirectoryListing(entry^.Map);
    ReleaseCacheEntry(entry);
end;

{ Called with interrupts disabled. Prefer the existing key, then an empty
  slot, then the least recently used entry. }
function CacheSlot(vol : PStorage_Volume; relPath : pchar) : uint32;
var i, slot : uint32;
    entry : PDirCacheEntry;
begin
    slot := 0;
    for i := 0 to DIR_CACHE_SLOTS - 1 do begin
        entry := DirCache[i];
        if entry = nil then slot := i
        else if (entry^.Volume = vol) and stringEquals(entry^.Path, relPath) then exit(i)
        else if (DirCache[slot] <> nil) and (entry^.Tick < DirCache[slot]^.Tick) then slot := i;
    end;
    CacheSlot := slot;
end;

procedure DirCache_Store(vol : PStorage_Volume; relPath : pchar; map : PHashMap; generation : uint64);
var entry, replaced : PDirCacheEntry;
    flags, slot : uint32;
begin
    if not DirCacheReady or (map = nil) then exit;
    entry := PDirCacheEntry(kalloc(sizeof(TVFSDirCacheEntry)));
    if entry = nil then exit;
    entry^.References := 1;
    entry^.Volume := vol;
    entry^.Path := stringCopy(relPath);
    entry^.Map := CloneDirectoryListing(map);

    flags := SaveAndDisableInterrupts;
    if generation <> CacheGeneration then begin
        RestoreInterrupts(flags);
        ReleaseCacheEntry(entry);
        exit;
    end;
    slot := CacheSlot(vol, relPath);
    replaced := DirCache[slot];
    inc(DirCacheTick);
    entry^.Tick := DirCacheTick;
    DirCache[slot] := entry;
    RestoreInterrupts(flags);
    ReleaseCacheEntry(replaced);
end;

procedure DirCache_Invalidate(vol : PStorage_Volume; dirPath : pchar);
var retired : array[0..DIR_CACHE_SLOTS-1] of PDirCacheEntry;
    i, count, flags : uint32;
    entry : PDirCacheEntry;
begin
    count := 0;
    flags := SaveAndDisableInterrupts;
    inc(CacheGeneration);
    for i := 0 to DIR_CACHE_SLOTS - 1 do begin
        entry := DirCache[i];
        if (entry = nil) or ((vol <> nil) and (entry^.Volume <> vol)) then continue;
        if (dirPath = nil) or stringEquals(entry^.Path, dirPath) or
           stringContains(entry^.Path, dirPath) or stringContains(dirPath, entry^.Path) then begin
            DirCache[i] := nil;
            retired[count] := entry;
            inc(count);
        end;
    end;
    RestoreInterrupts(flags);
    while count > 0 do begin
        dec(count);
        ReleaseCacheEntry(retired[count]);
    end;
end;

end.
