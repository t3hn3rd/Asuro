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

unit driver.storage.vfs.tests;

interface

procedure UnitTest;
procedure TestScheduledCallbacks;

implementation

uses
    driver.storage.vfs.types,
    driver.storage.vfs.cache,
    driver.storage.vfs.waitqueue,
    arch.x86.util,
    driver.storage.fdtable,
    driver.storage.vfs.namespace,
    driver.storage.vfs.files,
    driver.storage.vfs.directory,
    driver.storage.vfs.watch,
    driver.storage.vfs,
    driver.storage.types,
    driver.storage.vol.mgr,
    memory.heap,
    core.ds.hashmap,
    core.ds.lists,
    core.util,
    core.strings,
    proc.types,
    proc.mgr,
    test.harness;

type
    POwnerProbe = ^TOwnerProbe;
    TOwnerProbe = record
        Process                                       : PProcessContext;
        Registered, Delivered, Rescans, Renames, Done : uint32;
        Handle                                        : TWatchHandle;
        Hold, Entered, Finished, SelfClose            : uint32;
        CorrectOwner                                  : Boolean;
        ExitInCallback                                : boolean;
    end;

procedure ownerCallback(event : TVFSWatchEvent; path, previousPath : pchar; callbackData : pointer);
var
    probe : POwnerProbe;

begin
    probe := POwnerProbe(callbackData);
    if probe^.ExitInCallback then begin
        probe^.Entered := 1;
        proc_exit(0);
    end;
    if probe^.SelfClose <> 0 then begin
        if UnwatchDirectory(probe^.Handle) = eNone then probe^.SelfClose := 2;
        exit;
    end;
    if probe^.Hold <> 0 then begin
        probe^.Entered := 1;
        while PUInt32(@probe^.Hold)^ <> 0 do proc_yield;
        probe^.Finished := 1;
        exit;
    end;
    if event = weRescan then begin
        if CurrentProcess = probe^.Process then inc(probe^.Rescans);
        exit;
    end;
    if event = weRenamed then begin
        if stringEquals(previousPath, '/vfs_callback_test/old') and
            stringEquals(path, '/vfs_callback_test/new') then inc(probe^.Renames);
        exit;
    end;
    probe^.CorrectOwner := (CurrentProcess = probe^.Process) and
        (CurrentProcess^.PendingStorageTransfers = 0) and (event = weCreated) and
        stringEquals(path, '/vfs_callback_test/entry');
    inc(probe^.Delivered);
end;

procedure watchOwner(ctx : PProcessContext);
var
    probe  : POwnerProbe;
    handle : TWatchHandle;

begin
    probe := POwnerProbe(ctx^.Local);
    probe^.Process := ctx;
    handle := WatchDirectory('/vfs_callback_test', @ownerCallback, probe);
    probe^.Handle := handle;
    probe^.Registered := uint32(handle <> 0);
    while PUInt32(@probe^.Done)^ = 0 do proc_yield;
    UnwatchDirectory(handle);
    probe^.Done := 2;
end;

function WaitForValue(value : PUInt32; expected : uint32): Boolean;
var
    passes : uint32;

begin
    for passes := 1 to 256 do begin
        if value^ = expected then exit(true);
        proc_yield;
    end;
    WaitForValue := false;
end;

procedure releaseHeldCallback(ctx : PProcessContext);
var
    probe : POwnerProbe;

begin
    probe := POwnerProbe(ctx^.Local);
    proc_yield;
    probe^.Hold := 0;
end;

type
    POpenProbe = ^TOpenProbe;
    TOpenProbe = record
        Owner, Worker                      : PProcessContext;
        Entered, Release, Completed, Calls : uint32;
        FailedHandle                       : TFileHandle;
        Failed                             : uint32;
        Handle                             : TFileHandle;
        Error                              : TError;
        Closed, DeliveredBeforeSignal      : boolean;
        Revision, Listings                 : uint32;
        ServiceCalls, OwnerCompletions     : uint32;
    end;

function HeldOpen(volume : PStorage_Volume; directory, name : pchar; allowCreate : boolean; var size : uint32): pointer;
var
    probe : POpenProbe;

begin
    probe := POpenProbe(volume^.fsPrivate);
    if stringEquals(name, 'signal') then exit(probe);
    inc(probe^.Calls);
    if stringEquals(name, 'missing') then exit(nil);
    probe^.Worker := CurrentProcess;
    probe^.Entered := 1;
    size := 0;
    if WaitForValue(@probe^.Release, 1) then exit(probe);
    HeldOpen := nil;
end;

procedure OpenDelivered(status : TError; data : pointer);
var
    probe : POpenProbe;

begin
    probe := POpenProbe(data);
    probe^.Closed := (CurrentProcess = probe^.Owner) and (status = eNone) and
        (probe^.Handle <> 0) and (CloseFile(probe^.Handle) = eNone);
    inc(probe^.Completed);
end;

procedure FailedOpenDelivered(status : TError; data : pointer);
var
    probe : POpenProbe;

begin
    probe := POpenProbe(data);
    if (status = eFileDoesNotExist) and (probe^.FailedHandle = 0) and
        (CurrentProcess = probe^.Owner) and (probe^.Completed = 1) then inc(probe^.Failed);
end;

function HeldFileSize(volume : PStorage_Volume; directory, name : pchar): uint32;
var
    probe : POpenProbe;

begin
    probe := POpenProbe(volume^.fsPrivate);
    probe^.Worker := CurrentProcess;
    probe^.Entered := 1;
    if WaitForValue(@probe^.Release, 1) then exit(37);
    HeldFileSize := 0;
end;

procedure SizeOpenDelivered(status : TError; data : pointer);
var
    probe : POpenProbe;
    size  : uint32;

begin
    probe := POpenProbe(data);
    probe^.Closed := (status = eNone) and (CurrentProcess = probe^.Owner) and
        (FileSizeFromHandle(probe^.Handle, size) = eNone) and (size = 37);
    if CloseFile(probe^.Handle) <> eNone then probe^.Closed := false;
    inc(probe^.Completed);
end;

function OpenSignalQuery(volume : PStorage_Volume; directory : boolean; data : pointer; scope : TChangeScope; var source : pointer; var revision : uint64; var readable : boolean): TError;
begin
    source := data;
    revision := POpenProbe(data)^.Revision;
    readable := false;
    OpenSignalQuery := eNone;
end;

procedure SignalAfterOpen(ctx : PProcessContext);
var
    probe : POpenProbe;

begin
    probe := POpenProbe(ctx^.Local);
    while not probe^.Owner^.AwaitingChange do proc_yield;
    probe^.Release := 1;
    probe^.DeliveredBeforeSignal := WaitForValue(@probe^.Completed, 1);
    inc(probe^.Revision);
    NotifyChange(probe);
end;

function RetryListing(volume : PStorage_Volume; path : pchar; status : puint32): PLinkedListBase;
var
    probe : POpenProbe;
    list  : PLinkedListBase;
    entry : PDirectory_Entry;

begin
    probe := POpenProbe(volume^.fsPrivate);
    inc(probe^.Listings);
    list := LL_New(sizeof(TDirectory_Entry));
    entry := PDirectory_Entry(LL_Add(list));
    entry^.fileName := stringCopy('child');
    entry^.entryType := fileEntry;
    if probe^.Listings = 1 then status^ := ord(eIOError)
    else status^ := ord(eNone);
    RetryListing := list;
end;

function ListingDuringMutation(volume : PStorage_Volume; path : pchar; status : puint32): PLinkedListBase;
var
    probe : POpenProbe;
    list  : PLinkedListBase;
    entry : PDirectory_Entry;

begin
    probe := POpenProbe(volume^.fsPrivate);
    inc(probe^.Listings);
    list := LL_New(sizeof(TDirectory_Entry));
    entry := PDirectory_Entry(LL_Add(list));
    entry^.entryType := fileEntry;
    if probe^.Listings = 1 then begin
        entry^.fileName := stringCopy('old');
        DirCache_Invalidate(volume, nil);
    end else entry^.fileName := stringCopy('new');
    status^ := ord(eNone);
    ListingDuringMutation := list;
end;

function ServiceListing(volume : PStorage_Volume; path : pchar; status : puint32): PLinkedListBase;
var
    probe : POpenProbe;

begin
    probe := POpenProbe(volume^.fsPrivate);
    if CurrentProcess = probe^.Worker then inc(probe^.ServiceCalls);
    status^ := ord(eNone);
    ServiceListing := LL_New(sizeof(TDirectory_Entry));
end;

procedure ServiceDelete(volume : PStorage_Volume; name : pchar; status : puint32);
var
    probe : POpenProbe;

begin
    probe := POpenProbe(volume^.fsPrivate);
    if CurrentProcess = probe^.Worker then inc(probe^.ServiceCalls);
    status^ := ord(eReadOnly);
end;

function ServiceTransfer(volume : PStorage_Volume; directory, name : pchar; offset : uint32; buffer : puint32; count : uint32; ctx : pointer): uint32;
var
    probe : POpenProbe;

begin
    probe := POpenProbe(ctx);
    if CurrentProcess = probe^.Worker then inc(probe^.ServiceCalls);
    ServiceTransfer := count;
end;

procedure ServiceCompleted(status : TError; data : pointer);
var
    probe : POpenProbe;

begin
    probe := POpenProbe(data);
    if (CurrentProcess = probe^.Owner) and (status in [eNone, eReadOnly]) then
        inc(probe^.OwnerCompletions);
end;

procedure TestSharedService(context : PTestContext; volume : PStorage_Volume; var probe : TOpenProbe);
var
    handle                     : TFileHandle;
    listing                    : PHashMap;
    status                     : TError;
    buffer, written, bytesRead : uint32;

begin
    volume^.filesystem^.readDirCallback := @ServiceListing;
    volume^.filesystem^.deleteFileCallback := @ServiceDelete;
    volume^.filesystem^.writeOffsetCallback := @ServiceTransfer;
    volume^.filesystem^.readOffsetCallback := @ServiceTransfer;
    handle := OpenFile('/vfs_open_test/signal', omReadWrite, nil);
    GetDirectoryListingAsync('/vfs_open_test', @listing, @ServiceCompleted, @probe);
    DeleteItemAsync('/vfs_open_test/test', itFile, @status, @ServiceCompleted, @probe);
    WriteFileAsync(handle, 0, @buffer, sizeof(buffer), @written, @ServiceCompleted, @probe);
    test.harness.Assert(context, WaitForValue(@probe.OwnerCompletions, 3) and
        (listing <> nil) and (status = eReadOnly) and (written = sizeof(buffer)),
        'listing, delete error and fallback write return to their owner');
    ReadFileAsync(handle, 0, @buffer, sizeof(buffer), @bytesRead, @ServiceCompleted, @probe);
    test.harness.Assert(context, WaitForValue(@probe.OwnerCompletions, 4) and
        (bytesRead = sizeof(buffer)) and (probe.ServiceCalls = 4),
        'listed, deleted and transferred on the same process as disk open');
    CloseFile(handle);
    FreeDirectoryListing(listing);
    DirCache_Invalidate(volume, nil);
end;

procedure TestDiskOpen(context : PTestContext);
var
    volume   : PStorage_Volume;
    fs       : PFilesystem;
    probe    : TOpenProbe;
    signal   : TFileHandle;
    revision : uint64;
    listing  : PHashMap;

begin
    volume := PStorage_Volume(kalloc(sizeof(TStorage_Volume)));
    fs := PFilesystem(kalloc(sizeof(TFilesystem)));
    volume^.device := PStorage_Device(kalloc(sizeof(TStorage_Device)));
    volume^.filesystem := fs;
    fs^.openFileModeCallback := @HeldOpen;
    memset(uint32(@probe), 0, sizeof(probe));
    probe.Owner := CurrentProcess;
    volume^.fsPrivate := @probe;
    mountVolume('/vfs_open_test', volume);
    OpenFileAsync('/vfs_open_test/file', omRead, probe.Handle, @probe.Error, @OpenDelivered, @probe);
    test.harness.Assert(context, WaitForValue(@probe.Entered, 1) and (probe.Worker <> probe.Owner) and
        (probe.Completed = 0) and (probe.Handle = 0), 'disk open returns while the provider is pending');
    test.harness.Assert(context, not InvalidateMountedVolume(volume, '/vfs_open_test'),
        'pending open holds its mount');
    OpenFileAsync('/vfs_open_test/missing', omRead, probe.FailedHandle, nil, @FailedOpenDelivered, @probe);
    test.harness.Assert(context, (probe.Calls = 1) and (probe.FailedHandle = 0),
        'second provider open stays queued behind the held first open');
    probe.Release := 1;
    test.harness.Assert(context, WaitForValue(@probe.Completed, 1) and probe.Closed and (probe.Error = eNone),
        'owner completion can close the published descriptor');
    test.harness.Assert(context, WaitForValue(@probe.Failed, 1) and (probe.Calls = 2),
        'second completion reports failure in FIFO order');
    TestSharedService(context, volume, probe);
    memset(uint32(@probe), 0, sizeof(probe));
    probe.Owner := CurrentProcess;
    fs^.queryChangeCallback := @OpenSignalQuery;
    signal := OpenFile('/vfs_open_test/signal', omRead, nil);
    revision := 0;
    OpenFileAsync('/vfs_open_test/file', omRead, probe.Handle, @probe.Error, @OpenDelivered, @probe);
    if (signal <> 0) and (proc.mgr.create('open-signal-test', @SignalAfterOpen, @probe, 1) <> nil) then begin
        test.harness.Assert(context, (AwaitChange(signal, csObject, revision, 0) = eNone) and
            (revision = 1) and probe.DeliveredBeforeSignal and probe.Closed,
            'open callback runs during an unrelated wait before its source signals');
    end else begin
        probe.Release := 1;
        WaitForValue(@probe.Completed, 1);
        test.harness.Assert(context, false, 'create open completion wait fixture');
    end;
    CloseFile(signal);
    fs^.queryChangeCallback := nil;
    fs^.readDirCallback := @RetryListing;
    listing := GetDirectoryListing('/vfs_open_test');
    test.harness.Assert(context, listing = nil, 'failed directory listing returns nil');
    FreeDirectoryListing(listing);
    listing := GetDirectoryListing('/vfs_open_test');
    test.harness.Assert(context, (listing <> nil) and (core.ds.hashmap.get(listing, 'child') <> nil),
        'directory listing retries after a partial provider failure');
    FreeDirectoryListing(listing);
    listing := GetDirectoryListing('/vfs_open_test');
    test.harness.Assert(context, (listing <> nil) and (core.ds.hashmap.get(listing, 'child') <> nil) and
        (probe.Listings = 2), 'successful directory retry populates the cache');
    FreeDirectoryListing(listing);
    DirCache_Invalidate(volume, nil);
    probe.Listings := 0;
    fs^.readDirCallback := @ListingDuringMutation;
    listing := GetDirectoryListing('/vfs_open_test');
    test.harness.Assert(context, (listing <> nil) and (core.ds.hashmap.get(listing, 'old') <> nil),
        'in-flight caller keeps its private listing');
    FreeDirectoryListing(listing);
    listing := GetDirectoryListing('/vfs_open_test');
    test.harness.Assert(context, (probe.Listings = 2) and (listing <> nil) and
        (core.ds.hashmap.get(listing, 'new') <> nil), 'post-mutation lookup reads the new listing');
    FreeDirectoryListing(listing);
    fs^.openFileModeCallback := nil;
    fs^.fileSizeCallback := @HeldFileSize;
    memset(uint32(@probe), 0, sizeof(probe));
    probe.Owner := CurrentProcess;
    OpenFileAsync('/vfs_open_test/legacy', omRead, probe.Handle, @probe.Error, @SizeOpenDelivered, @probe);
    test.harness.Assert(context, WaitForValue(@probe.Entered, 1) and (probe.Worker <> probe.Owner) and
        (probe.Completed = 0) and (probe.Handle = 0), 'size-only filesystem lookup runs on the disk open queue');
    probe.Release := 1;
    test.harness.Assert(context, WaitForValue(@probe.Completed, 1) and probe.Closed,
        'size-only filesystem returns its size and a usable handle in the owner');
    InvalidateVolume(volume);
    kfree(void(volume^.device));
    kfree(void(fs));
    kfree(void(volume));
end;

type
    PMixedProbe = ^TMixedProbe;
    TMixedProbe = record
        Revision, Opens, DirOpens, SizeCalls, Queries, Reads : uint32;
    end;
    PMixedReader = ^TMixedReader;
    TMixedReader = record
        FileHandle        : TFileHandle;
        Stage             : uint32;
        Error             : TError;
        Index, FirstIndex : sint32;
        StaleStatus       : TError;
        Revision          : uint64;
        Bytes             : uint32;
    end;

function MixedOpen(volume : PStorage_Volume; directory, name : pchar; createFile : boolean; var size : uint32): pointer;
begin
    inc(PMixedProbe(volume^.fsPrivate)^.Opens);
    size := 0;
    MixedOpen := volume^.fsPrivate;
end;

function MixedDirectory(volume : PStorage_Volume; path : pchar; var data : pointer): TError;
begin
    inc(PMixedProbe(volume^.fsPrivate)^.DirOpens);
    data := volume;
    MixedDirectory := eNone;
end;

function MixedQuery(volume : PStorage_Volume; directory : boolean; data : pointer; scope : TChangeScope; var source : pointer; var revision : uint64; var readable : boolean): TError;
begin
    readable := false;
    source := data;
    revision := 0;
    if directory then begin
        if data <> pointer(volume) then exit(eInvalidHandle);
    end else begin
        if data <> volume^.fsPrivate then exit(eInvalidHandle);
        inc(PMixedProbe(data)^.Queries);
        revision := PMixedProbe(data)^.Revision;
    end;
    MixedQuery := eNone;
end;

function MixedSize(volume : PStorage_Volume; directory, name : pchar): uint32;
begin
    inc(PMixedProbe(volume^.fsPrivate)^.SizeCalls);
    MixedSize := 1;
end;

function MixedRead(volume : PStorage_Volume; directory, name : pchar; offset : uint32; buffer : puint32; count : uint32; data : pointer): uint32;
begin
    if (data <> volume^.fsPrivate) or (count = 0) then exit(0);
    inc(PMixedProbe(data)^.Reads);
    puint8(buffer)^ := 42;
    MixedRead := 1;
end;

procedure MixedReader(ctx : PProcessContext);
var
    reader               : PMixedReader;
    entries              : array[0..1] of TChangeWatch;
    watch                : TWatchHandle;
    round, buffer, bytes : uint32;

begin
    reader := PMixedReader(ctx^.Local);
    memset(uint32(@entries), 0, sizeof(entries));
    entries[0].Scope := csSubtree;
    entries[1].Scope := csObject;
    reader^.FileHandle := OpenFile('/vfs_ipc_test/inbox', omRead, @reader^.Error);
    entries[1].Handle := reader^.FileHandle;
    reader^.Error := WatchDirectory('/vfs_ipc_test', csSubtree, watch, entries[0].Revision);
    entries[0].Handle := watch;
    for round := 1 to 2 do begin
        reader^.Stage := round;
        reader^.Error := AwaitChanges(entries, ChangeDeadlineAfter(5000), reader^.Index);
        if reader^.Error <> eNone then break;
        if round = 1 then reader^.FirstIndex := reader^.Index;
        reader^.Revision := entries[1].Revision;
        if ReadFile(reader^.FileHandle, 0, puint8(@buffer), 1, bytes) = eNone then
            if (bytes = 1) and (puint8(@buffer)^ = 42) then inc(reader^.Bytes);
    end;
    UnwatchDirectory(watch);
    CloseFile(reader^.FileHandle);
    reader^.Stage := 3;
end;

function WaitUntilParked(reader : PMixedReader; owner : PProcessContext; stage : uint32): boolean;
var
    i : uint32;

begin
    for i := 1 to 256 do begin
        if (reader^.Stage = stage) and (owner^.State = psAwaiting) then exit(true);
        proc_yield;
    end;
    WaitUntilParked := false;
end;

procedure DirectoryWaiter(ctx : PProcessContext);
var
    reader  : PMixedReader;
    watch   : TWatchHandle;
    entries : array[0..0] of TChangeWatch;

begin
    reader := PMixedReader(ctx^.Local);
    entries[0].Scope := csSubtree;
    reader^.Error := WatchDirectory('/vfs_ipc_test/item', csSubtree, watch, entries[0].Revision);
    entries[0].Handle := watch;
    reader^.Stage := 1;
    if reader^.Error = eNone then
        reader^.Error := AwaitChanges(entries, ChangeDeadlineAfter(5000), reader^.Index);
    reader^.StaleStatus := UnwatchDirectory(watch);
    reader^.Stage := 3;
end;

procedure RemoveTestDirectory(volume : PStorage_Volume; path : pchar; status : puint32);
begin
    status^ := ord(eNone);
end;

procedure TestDirectoryCancellation(context : PTestContext; volume : PStorage_Volume);
var
    reader : TMixedReader;
    owner  : PProcessContext;
    pass   : uint32;

begin
    for pass := 1 to 2 do begin
        memset(uint32(@reader), 0, sizeof(reader));
        owner := proc.mgr.create('directory-wait-test', @DirectoryWaiter, void(@reader), 1);
        test.harness.Assert(context, WaitUntilParked(@reader, owner, 1), 'directory waiter is parked before invalidation');
        if pass = 1 then
            test.harness.Assert(context, DeleteItem('/vfs_ipc_test/item', itDirectory, nil)=eNone, 'remove observed directory')
        else
            test.harness.Assert(context, InvalidateMountedVolume(volume, '/vfs_ipc_test'), 'detach observed mount');
        test.harness.Assert(context, WaitForValue(@reader.Stage, 3) and (reader.Error=eIOCancelled) and
            (reader.Index=0) and (reader.StaleStatus=eInvalidHandle),
            'directory invalidation cancels the parked wait and retires its handle');
    end;
end;

procedure TestMixedIPC(context : PTestContext);
var
    volume  : PStorage_Volume;
    fs      : PFilesystem;
    probe   : TMixedProbe;
    readers : array[0..1] of TMixedReader;
    owners  : array[0..1] of PProcessContext;
    i       : uint32;

begin
    volume := PStorage_Volume(kalloc(sizeof(TStorage_Volume)));
    fs := PFilesystem(kalloc(sizeof(TFilesystem)));
    memset(uint32(@probe), 0, sizeof(probe));
    memset(uint32(@readers), 0, sizeof(readers));
    volume^.filesystem := fs;
    volume^.lifecycleFlags := STORAGE_VOLUME_FLAG_DEVICELESS;
    volume^.fsPrivate := @probe;
    fs^.openFileModeCallback := @MixedOpen;
    fs^.openDirectoryCallback := @MixedDirectory;
    fs^.queryChangeCallback := @MixedQuery;
    fs^.fileSizeCallback := @MixedSize;
    fs^.readOffsetCallback := @MixedRead;
    mountVolume('/vfs_ipc_test', volume);
    for i := 0 to 1 do begin
        owners[i] := proc.mgr.create('ipc-wait-test', @MixedReader, void(@readers[i]), 1);
        test.harness.Assert(context, WaitUntilParked(@readers[i], owners[i], 1), 'independent mixed waiter parks');
    end;
    probe.Revision := 1;
    NotifyChange(@probe);
    for i := 0 to 1 do
        test.harness.Assert(context, WaitUntilParked(@readers[i], owners[i], 2) and
            (readers[i].Revision = 1) and (readers[i].FirstIndex = 1) and (readers[i].Bytes = 1),
            'one endpoint publication wakes both independent file opens at index one');
    fd_close(PFDTable(owners[0]^.FDTable), readers[0].FileHandle);
    test.harness.Assert(context, WaitForValue(@readers[0].Stage, 3) and (readers[0].Error = eIOCancelled)
        and (readers[0].Index = 1) and (readers[1].Stage = 2), 'closing one open cancels only its file entry');
    probe.Revision := 2;
    NotifyChange(@probe);
    test.harness.Assert(context, WaitForValue(@readers[1].Stage, 3) and (readers[1].Error = eNone)
        and (readers[1].Index = 1) and (readers[1].Revision = 2), 'surviving open observes the second revision');
    test.harness.Assert(context, (probe.Opens = 2) and (probe.DirOpens = 2) and (probe.SizeCalls = 0)
        and (probe.Queries >= 4) and (probe.Reads = 3), 'repeated IPC waits and reads reuse their open contexts');
    fs^.deleteDirCallback := @RemoveTestDirectory;
    TestDirectoryCancellation(context, volume);
    kfree(void(fs));
    kfree(void(volume));
end;

procedure CountPriorityIO(status : TError; data : pointer);
begin
    if status = eNone then inc(PUInt32(data)^);
end;

procedure RecordPriorityWatch(event : TVFSWatchEvent; path, previousPath : pchar; data : pointer);
begin
    { A value of 21 requires both completions to have run first. }
    PUInt32(data)^ := PUInt32(data)^ * 10 + 1;
end;

procedure TestCallbackPriority(context : PTestContext);
var
    handle        : TWatchHandle;
    first, second : PHashMap;
    sequence      : uint32;

begin
    sequence := 0;
    handle := WatchDirectory('/vfs_callback_test', @RecordPriorityWatch, @sequence);
    test.harness.Assert(context, handle <> 0, 'register priority test watch');
    if handle = 0 then exit;
    inc(CurrentProcess^.PendingStorageTransfers);
    Publish(weCreated, '/vfs_callback_test/entry', nil, nil);
    GetDirectoryListingAsync('/vfs_callback_test', @first, @CountPriorityIO, @sequence);
    GetDirectoryListingAsync('/vfs_callback_test', @second, @CountPriorityIO, @sequence);
    test.harness.Assert(context, WaitForValue(@CurrentProcess^.PendingIORequests, 0) and
        (sequence = 0), 'pending transfer holds queued completions and watch');
    dec(CurrentProcess^.PendingStorageTransfers);
    test.harness.Assert(context, WaitForValue(@sequence, 21) and (first <> nil) and (second <> nil),
        'both completions run before an earlier watch notification');
    UnwatchDirectory(handle);
    FreeDirectoryListing(first);
    FreeDirectoryListing(second);
end;

procedure TestSharedWatchQueue(context : PTestContext);
var
    first, second : TOwnerProbe;
    i             : uint32;

begin
    memset(uint32(@first), 0, SizeOf(first));
    memset(uint32(@second), 0, SizeOf(second));
    first.Process := CurrentProcess;
    second.Process := CurrentProcess;
    first.Handle := WatchDirectory('/vfs_callback_test', @ownerCallback, @first);
    second.Handle := WatchDirectory('/vfs_callback_test', @ownerCallback, @second);
    test.harness.Assert(context, (first.Handle <> 0) and (second.Handle <> 0), 'register two watches on one owner');
    if (first.Handle <> 0) and (second.Handle <> 0) then begin
        inc(CurrentProcess^.PendingStorageTransfers);
        { Each publication matches both watches. The ninth overflows the
          shared 16 slots, leaving the other watch's queued events intact. }
        for i := 1 to 9 do Publish(weCreated, '/vfs_callback_test/entry', nil, nil);
        dec(CurrentProcess^.PendingStorageTransfers);
        for i := 1 to 256 do begin
            if (first.Rescans + second.Rescans = 1) and (first.Delivered + second.Delivered = 9) then break;
            proc_yield;
        end;
        test.harness.Assert(context, ((first.Rescans = 1) and (second.Delivered = 9)) or
            ((second.Rescans = 1) and (first.Delivered = 9)), 'two watches share one delivery limit and rescan only the overflowing watch');
        inc(CurrentProcess^.PendingStorageTransfers);
        Publish(weCreated, '/vfs_callback_test/entry', nil, nil);
        UnwatchDirectory(first.Handle);
        first.Handle := 0;
        i := second.Delivered + 1;
        dec(CurrentProcess^.PendingStorageTransfers);
        test.harness.Assert(context, WaitForValue(@second.Delivered, i) and second.CorrectOwner,
            'removing one watch preserves pending delivery for its sibling');
    end;
    if first.Handle <> 0 then UnwatchDirectory(first.Handle);
    if second.Handle <> 0 then UnwatchDirectory(second.Handle);
end;

procedure TestWatchOwnerExit(context : PTestContext);
var
    probe  : TOwnerProbe;
    owner  : PProcessContext;
    pid, i : uint32;

begin
    memset(uint32(@probe), 0, SizeOf(probe));
    probe.ExitInCallback := true;
    owner := proc.mgr.create('watch-exit', @watchOwner, void(@probe), 1);
    if owner = nil then begin
        test.harness.Assert(context, false, 'create watch exit fixture');
        exit;
    end;
    pid := owner^.ProcessID;
    if WaitForValue(@probe.Registered, 1) then
        Publish(weCreated, '/vfs_callback_test/entry', nil, nil);
    for i := 1 to 256 do begin
        if findByID(pid) = nil then break;
        proc_yield;
    end;
    test.harness.Assert(context, (probe.Entered = 1) and (findByID(pid) = nil),
        'owner can exit from an active callback without blocking watch cleanup');
    if findByID(pid) <> nil then proc.mgr.kill(pid);
end;

procedure TestScheduledCallbacks;
var
    context : TTestContext;
    probes  : array[0..1] of TOwnerProbe;
    owners  : array[0..1] of PProcessContext;
    i       : uint32;

begin
    test.harness.Start(@context, 'driver.storage.vfs.scheduled');
    TestDiskOpen(@context);
    TestMixedIPC(@context);
    memset(uint32(@probes), 0, SizeOf(probes));
    newVirtualDirectory('/vfs_callback_test');
    TestCallbackPriority(@context);
    TestSharedWatchQueue(@context);
    TestWatchOwnerExit(@context);
    for i := 0 to 1 do begin
        owners[i] := proc.mgr.create('watch-test', @watchOwner, void(@probes[i]), 1);
        test.harness.Assert(@context, (owners[i] <> nil) and WaitForValue(@probes[i].Registered, 1),
            'scheduled owner registers its callback');
    end;
    if (probes[0].Registered <> 0) and (probes[1].Registered <> 0) then begin
        inc(owners[0]^.PendingStorageTransfers);
        CreateSymlink('/vfs_callback_test/entry', '/');
        test.harness.Assert(@context, WaitForValue(@probes[1].Delivered, 1) and probes[1].CorrectOwner,
            'scheduler delivers to the second owner while the first has outstanding disk I/O');
        test.harness.Assert(@context, probes[0].Delivered = 0, 'pending disk I/O defers callback delivery');
        dec(owners[0]^.PendingStorageTransfers);
        test.harness.Assert(@context, WaitForValue(@probes[0].Delivered, 1) and probes[0].CorrectOwner,
            'scheduler delivers the queued callback to its original owner after I/O completes');
        inc(owners[0]^.PendingStorageTransfers);
        for i := 1 to 17 do Publish(weCreated, '/vfs_callback_test/entry', nil, nil);
        dec(owners[0]^.PendingStorageTransfers);
        test.harness.Assert(@context, WaitForValue(@probes[0].Rescans, 1),
            'a full owner queue signals a rescan');
        Publish(weRenamed, '/vfs_callback_test/new', '/vfs_callback_test/old', nil);
        test.harness.Assert(@context, WaitForValue(@probes[0].Renames, 1),
            'rename delivers both paths in one callback');
        probes[0].SelfClose := 1;
        probes[1].Hold := 1;
        Publish(weCreated, '/vfs_callback_test/entry', nil, nil);
        test.harness.Assert(@context, WaitForValue(@probes[0].SelfClose, 2),
            'callback unregisters itself without waiting on its own return');
        test.harness.Assert(@context, WaitForValue(@probes[1].Entered, 1),
            'second owner is inside its callback before external teardown');
        if proc.mgr.create('watch-release', @releaseHeldCallback, void(@probes[1]), 1) = nil then
            probes[1].Hold := 0;
        ReleaseDirectory(PFDTable(owners[1]^.FDTable), probes[1].Handle);
        test.harness.Assert(@context, probes[1].Finished = 1,
            'external teardown returns after the callback finishes');
    end;
    for i := 0 to 1 do begin
        probes[i].Done := 1;
        if owners[i] <> nil then
            if not WaitForValue(@probes[i].Done, 2) then proc.mgr.kill(owners[i]^.ProcessID);
    end;
    RemoveVirtualTree('/vfs_callback_test');
    test.harness.Finish(@context);
end;

{ ---- VFS Unit Tests ---- }

{ Watch test callback — increments the uint32 pointed to by userdata }
procedure UTestWatchCb(event : TVFSWatchEvent; path, previousPath : pchar; CallbackData : pointer);
begin
    if CallbackData <> nil then
        inc(puint32(CallbackData)^);
end;

type
    PDeleteTest = ^TDeleteTest;
    TDeleteTest = record
        Files, Directories, Completions : uint32;
        ExpectedPath                    : pchar;
        ResultCode, CompletedError      : TError;
        PathMatches                     : boolean;
    end;

procedure UTestDeleteFile(vol : PStorage_Volume; path : pchar; status : puint32);
var
    state : PDeleteTest;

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

type
    PCloseProbe = ^TCloseProbe;
    TCloseProbe = record
        Table                                       : PFDTable;
        Hidden, RejectedIO, Reserved, RejectedClose : Boolean;
    end;

procedure TestProviderClose(data : Pointer);
var
    probe : PCloseProbe;

begin
    probe := PCloseProbe(data);
    probe^.Hidden := fd_get(probe^.Table, 1) = nil;
    probe^.RejectedIO := not fd_begin_async(@probe^.Table^.Entries[0]);
    probe^.Reserved := fd_alloc(probe^.Table) = 2;
    probe^.RejectedClose := not fd_close(probe^.Table, 1);
end;

function TestDirectoryRevision(volume : PStorage_Volume; directory : Boolean; data : Pointer; scope : TChangeScope; var source : Pointer; var revision : uint64; var readable : Boolean): TError;
begin
    if not directory or (scope <> csSubtree) then exit(eNotSupported);
    source := volume;
    revision := 7;
    readable := false;
    TestDirectoryRevision := eNone;
end;

procedure TestCacheReader(context : PTestContext; map : PHashMap);
var
    reader : PDirCacheEntry;
    copy   : PHashMap;

begin
    DirCache_Store(nil, '/pinned', map, DirCache_Generation);
    reader := AcquireCacheEntry(nil, '/pinned');
    test.harness.Assert(context, reader <> nil, 'reader acquires the cached snapshot');
    if reader = nil then exit;
    DirCache_Invalidate(nil, '/pinned');
    copy := DirCache_Lookup(nil, '/pinned');
    test.harness.Assert(context, copy = nil, 'invalidation hides the snapshot from new readers');
    FreeDirectoryListing(copy);
    DirCache_Store(nil, '/pinned', map, DirCache_Generation);
    copy := CloneDirectoryListing(reader^.Map);
    test.harness.Assert(context, (reader^.References = 1) and
        (core.ds.hashmap.get(copy, 'ctest') <> nil), 'earlier reader can finish copying after replacement');
    FreeDirectoryListing(copy);
    ReleaseCacheEntry(reader);
end;

procedure TestWaitQueue(context : PTestContext);
var
    queueWait, timedWait                                 : TChangeWait;
    queueProcess, timedProcess                           : TProcessContext;
    flags                                                : uint32;
    wokeQueue, waitedUntilDeadline, wokeTimed, cancelled : Boolean;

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
    flags := SaveAndDisableInterrupts;
    InsertChangeWait(@queueWait);
    InsertChangeWait(@timedWait);
    driver.storage.vfs.waitqueue.NotifyChange(queueWait.Source);
    wokeQueue := queueProcess.State = psReady;
    ExpireChangeWaits(99);
    waitedUntilDeadline := timedProcess.State = psAwaiting;
    ExpireChangeWaits(100);
    wokeTimed := timedWait.TimedOut and (timedProcess.State = psReady);
    queueProcess.State := psAwaiting;
    InsertChangeWait(@queueWait);
    queueWait.Identity := PFileDescriptor(@queueProcess);
    BindWait(@queueWait);
    CancelWait(queueWait.Identity);
    cancelled := queueWait.Closed and (queueProcess.State = psReady);
    RemoveChangeWait(@queueWait);
    RemoveChangeWait(@timedWait);
    RestoreInterrupts(flags);
    test.harness.Assert(context, wokeQueue, 'publication wakes the matching waiter');
    test.harness.Assert(context, waitedUntilDeadline, 'unrelated publication leaves timed wait parked');
    test.harness.Assert(context, wokeTimed, 'deadline wakes the timed waiter');
    test.harness.Assert(context, cancelled, 'closing a wait wakes it with cancellation');

end;

procedure TestChangeWaits(context : PTestContext);
var
    handle, replacement : TWatchHandle;
    revision            : uint64;
    watches             : array[0..1] of TChangeWatch;
    selected            : sint32;
    error               : TError;
    volume              : TStorage_Volume;
    filesystem          : TFilesystem;
    owner, other        : PFDTable;
    probe               : TCloseProbe;

begin
    TestWaitQueue(context);
    error := WatchDirectory('/dev', csChildren, handle, revision);
    test.harness.Assert(context, (handle = 0) and (error = eNotSupported),
        'unsupported directory revisions fail at registration');

    memset(uint32(@volume), 0, SizeOf(volume));
    memset(uint32(@filesystem), 0, SizeOf(filesystem));
    volume.lifecycleFlags := STORAGE_VOLUME_FLAG_DEVICELESS;
    volume.filesystem := @filesystem;
    filesystem.queryChangeCallback := @TestDirectoryRevision;
    owner := PFDTable(proc.mgr.CurrentProcess^.FDTable);
    other := fd_table_new;
    error := RegisterDirectory(owner, @volume, nil, nil, '/cfg', csSubtree, revision, handle);
    test.harness.Assert(context, (error = eNone) and (revision = 7), 'registration samples provider revision');
    test.harness.Assert(context, CloseFile(handle) = eInvalidHandle, 'file close rejects a watch handle');
    test.harness.Assert(context, ReleaseDirectory(other, handle) = eInvalidHandle, 'another owner cannot close a watch');
    watches[0].Handle := handle;
    watches[0].Scope := csSubtree;
    watches[0].Revision := revision;
    watches[1] := watches[0];
    test.harness.Assert(context, (AwaitChanges(watches, 0, selected) = eFileInUse) and (selected = 1),
        'duplicate watch identifies the second entry');
    revision := 6;
    test.harness.Assert(context, (AwaitChange(handle, csSubtree, revision, 0) = eNone) and (revision = 7),
        'watch observes revision changes without reopening the directory');
    UnwatchDirectory(handle);
    RegisterDirectory(owner, @volume, nil, nil, '/cfg', csSubtree, revision, replacement);
    test.harness.Assert(context, GetChangeRevision(handle, csSubtree, revision) = eInvalidHandle,
        'closed watch stays invalid after registration on the same source');
    ReleaseVolume(@volume, nil);
    test.harness.Assert(context, GetChangeRevision(replacement, csSubtree, revision) = eInvalidHandle,
        'unmount invalidates the replacement watch');
    if other <> nil then begin
        memset(uint32(@probe), 0, SizeOf(probe));
        probe.Table := other;
        other^.Entries[0].FSPrivate := @probe;
        other^.Entries[0].FSCloseHook := @TestProviderClose;
        other^.Entries[0].InUse := true;
        fd_close(other, 1);
        test.harness.Assert(context, probe.Hidden and probe.RejectedIO and probe.RejectedClose,
            'provider close cannot reopen the retiring descriptor for I/O or close it twice');
        test.harness.Assert(context, probe.Reserved and (fd_alloc(other) = 1),
            'descriptor number becomes reusable after the provider close returns');
        fd_table_free(other);
    end;
end;

procedure PartialTransfer(volume : PStorage_Volume; directory, name : pchar; offset : uint32; buffer : puint32; count : uint32; ctx : pointer; transferred : puint32; callback : TIOCallback; data : pointer);
begin
    transferred^ := count div 2;
    callback(eIOError, data);
end;

procedure TestPartialTransfers(context : PTestContext; fs : PFilesystem);
var
    handle        : TFileHandle;
    status        : TError;
    bytes, buffer : uint32;
    result        : TDeleteTest;

begin
    fs^.readOffsetAsyncCallback := @PartialTransfer;
    fs^.writeOffsetAsyncCallback := @PartialTransfer;
    handle := OpenFile('/disk/__MOUNT_TEST__/partial', omReadWrite, @status);
    buffer := 0;
    status := WriteFile(handle, 2, puint8(@buffer), 4, bytes);
    test.harness.Assert(context, (status = eIOError) and (bytes = 2) and (FileSizeFromHandle(handle) = 4),
        'partial sync write reports the committed prefix and updates the open size');
    status := ReadFile(handle, 0, puint8(@buffer), 4, bytes);
    test.harness.Assert(context, (status = eIOError) and (bytes = 2), 'partial sync read preserves byte count');
    result.Completions := 0;
    WriteFileAsync(handle, 0, puint8(@buffer), 4, @bytes, @UTestDeleteComplete, @result);
    test.harness.Assert(context, (result.CompletedError = eIOError) and (bytes = 2) and (result.Completions = 1),
        'partial async write reports count and error once');
    ReadFileAsync(handle, 0, puint8(@buffer), 4, @bytes, @UTestDeleteComplete, @result);
    test.harness.Assert(context, (result.CompletedError = eIOError) and (bytes = 2) and (result.Completions = 2),
        'partial async read reports count and error once');
    CloseFile(handle);
    fs^.readOffsetAsyncCallback := nil;
    fs^.writeOffsetAsyncCallback := nil;
end;

procedure UnitTest;
var
    mountVolA, mountVolB      : PStorage_Volume;
    mountFS                   : PFilesystem;
    mountDevice               : PStorage_Device;
    deleteState               : TDeleteTest;
    context                   : TTestContext;
    result                    : TIsPathValid;
    errCode                   : TError;
    absPath                   : pchar;
    map                       : PHashMap;
    map2                      : PHashMap;
    obj                       : PVFSItem;
    watchId                   : uint32;
    watchFired                : uint32;
    watchEvt                  : TVFSWatchEvent;
    i                         : uint32;
    tmpKey                    : pchar;
    devHandle                 : TFileHandle;
    devErr                    : TError;
    devBuf                    : puint8;
    devRead                   : uint32;
    devBytesRead              : uint32;
    devCallbackOk             : boolean;
    aliasFile, originalFile   : TFileHandle;
    aliasWatch, originalWatch : TWatchHandle;
    devOps                    : TVFSDeviceOps;

begin
    test.harness.Start(@context, 'driver.storage.vfs');
    TestChangeWaits(@context);
    { Synthetic mount objects only: no filesystem callback performs disk I/O. }
    mountVolA := PStorage_Volume(kalloc(sizeof(TStorage_Volume)));
    mountVolB := PStorage_Volume(kalloc(sizeof(TStorage_Volume)));
    mountFS := PFilesystem(kalloc(sizeof(TFilesystem)));
    mountFS^.sName := 'MOUNTTEST';
    mountVolA^.filesystem := mountFS;
    mountVolB^.filesystem := mountFS;
    test.harness.Assert(@context, not VolumeCanDispatch(mountVolA), 'A volume with a missing device requires explicit opt-in');
    mountVolA^.lifecycleFlags := STORAGE_VOLUME_FLAG_DEVICELESS;
    test.harness.Assert(@context, VolumeCanDispatch(mountVolA), 'An intentionally device-less volume can dispatch');
    mountVolA^.lifecycleFlags := STORAGE_VOLUME_FLAG_DEVICELESS or STORAGE_VOLUME_FLAG_REMOVED;
    test.harness.Assert(@context, not VolumeCanDispatch(mountVolA), 'A removed device-less volume cannot dispatch');
    mountVolA^.lifecycleFlags := 0;
    mountVolA^.id := $FFFFFFFE;
    mountVolB^.id := $FFFFFFFD;
    tmpKey := defaultVolumeName(mountVolA);
    test.harness.Assert(@context, stringEquals(tmpKey, 'vol4294967294'), 'unlabelled default mount name');
    kfree(void(tmpKey));
    memcpy(uint32(pchar('MY DATA')), uint32(@mountVolA^.labelText[0]), 8);
    tmpKey := defaultVolumeName(mountVolA);
    test.harness.Assert(@context, stringEquals(tmpKey, 'MY DATA'), 'label spaces preserved');
    kfree(void(tmpKey));
    memset(uint32(@mountVolA^.labelText[0]), 0, sizeof(mountVolA^.labelText));
    memcpy(uint32(pchar('A/B')), uint32(@mountVolA^.labelText[0]), 4);
    tmpKey := defaultVolumeName(mountVolA);
    test.harness.Assert(@context, stringEquals(tmpKey, 'A_B'), 'label cannot create nested mount paths');
    kfree(void(tmpKey));
    memset(uint32(@mountVolA^.labelText[0]), 0, sizeof(mountVolA^.labelText));
    memcpy(uint32(pchar('..')), uint32(@mountVolA^.labelText[0]), 3);
    tmpKey := defaultVolumeName(mountVolA);
    test.harness.Assert(@context, stringEquals(tmpKey, 'vol4294967294'), 'dot-dot label falls back safely');
    kfree(void(tmpKey));
    memcpy(uint32(pchar('__MOUNT_TEST__')), uint32(@mountVolA^.labelText[0]), 15);
    mountVolB^.labelText := mountVolA^.labelText;
    test.harness.Assert(@context, mountDefaultVolume(mountVolA) = eNone, 'label mount succeeds');
    obj := GetItemFromPath('/disk/__MOUNT_TEST__');
    test.harness.Assert(@context, (obj <> nil) and (obj^.Reference = void(mountVolA)), 'label mount points to correct volume');
    { Exercise shared deletion against a memory-only filesystem. }
    mountDevice := PStorage_Device(kalloc(sizeof(TStorage_Device)));
    memset(uint32(mountDevice), 0, sizeof(TStorage_Device));
    memset(uint32(@deleteState), 0, sizeof(deleteState));
    mountVolA^.device := mountDevice;
    mountVolA^.fsPrivate := @deleteState;
    test.harness.Assert(@context, DeleteItem(nil, itFile, @errCode)=eInvalidArgument, 'delete nil path');
    test.harness.Assert(@context, errCode=eInvalidArgument, 'delete error output matches result');
    test.harness.Assert(@context, DeleteItem('/disk/__MOUNT_TEST__/entry', itDirectory, nil)=eNotSupported, 'delete missing directory hook');
    test.harness.Assert(@context, DeleteItem('/disk/__MOUNT_TEST__', itDrive, @errCode) = eInvalidArgument,
        'delete rejects a mount item before provider dispatch');
    mountFS^.deleteFileCallback := @UTestDeleteFile;
    mountFS^.deleteDirCallback := @UTestDeleteDirectory;
    deleteState.ExpectedPath := 'entry';
    deleteState.ResultCode := eNone;
    test.harness.Assert(@context, DeleteItem('/disk/__MOUNT_TEST__/entry', itFile, @errCode)=eNone, 'delete root file succeeds');
    test.harness.Assert(@context, (deleteState.Files=1) and (deleteState.Directories=0) and deleteState.PathMatches, 'delete routes file hook with relative path');
    deleteState.ExpectedPath := 'nested/entry';
    deleteState.ResultCode := eReadOnly;
    test.harness.Assert(@context, DeleteItem('/disk/__MOUNT_TEST__/nested/entry', itDirectory, @errCode)=eReadOnly, 'delete directory propagates filesystem failure');
    test.harness.Assert(@context, (errCode=eReadOnly) and (deleteState.Directories=1) and deleteState.PathMatches, 'delete directory hook receives nested path');
    DeleteItemAsync(nil, itFile, @errCode, @UTestDeleteComplete, @deleteState);
    test.harness.Assert(@context, (deleteState.Completions=1) and (deleteState.CompletedError=eInvalidArgument) and (errCode=eInvalidArgument), 'async file rejection completes exactly once');
    DeleteItemAsync(nil, itDirectory, nil, @UTestDeleteComplete, @deleteState);
    test.harness.Assert(@context, (deleteState.Completions=2) and (deleteState.CompletedError=eInvalidArgument), 'async directory rejection supports nil error output');
    TestPartialTransfers(@context, mountFS);
    mountVolume('/vfs_mount_alias', mountVolA);
    aliasFile := OpenFile('/vfs_mount_alias/test', omWrite, @errCode);
    originalFile := OpenFile('/disk/__MOUNT_TEST__/test', omWrite, @errCode);
    aliasWatch := WatchDirectory('/vfs_mount_alias', @UTestWatchCb, nil);
    originalWatch := WatchDirectory('/disk/__MOUNT_TEST__', @UTestWatchCb, nil);
    test.harness.Assert(@context, (aliasFile <> 0) and (originalFile <> 0) and
        (aliasWatch <> 0) and (originalWatch <> 0), 'two mounts acquire independent files and watches');
    test.harness.Assert(@context, not InvalidateMountedVolume(mountVolA, '/vfs_mount_alias/test'),
        'a file path cannot unmount its containing mount');
    test.harness.Assert(@context, InvalidateMountedVolume(mountVolA, '/vfs_mount_alias'),
        'named unmount removes the alias');
    test.harness.Assert(@context, (CloseFile(aliasFile) = eInvalidHandle) and
        (UnwatchDirectory(aliasWatch) = eInvalidHandle), 'detached mount invalidates its files and watches');
    test.harness.Assert(@context, (CloseFile(originalFile) = eNone) and
        (UnwatchDirectory(originalWatch) = eNone), 'other mount retains its files and watches');
    mountVolA^.fsPrivate := nil;
    mountVolA^.device := nil;
    kfree(void(mountDevice));
    test.harness.Assert(@context, mountDefaultVolume(mountVolB) = eNone, 'duplicate labels both mount');
    obj := GetItemFromPath('/disk/__MOUNT_TEST__-vol4294967293');
    test.harness.Assert(@context, (obj <> nil) and (obj^.Reference = void(mountVolB)), 'duplicate label gets ID suffix');
    test.harness.Assert(@context, mountDefaultVolume(mountVolB) = eNone, 'duplicate mount is idempotent');
    test.harness.Assert(@context, InvalidateVolume(mountVolA), 'remove old label mount');
    memset(uint32(@mountVolA^.labelText[0]), 0, sizeof(mountVolA^.labelText));
    memcpy(uint32(pchar('__RENAMED_TEST__')), uint32(@mountVolA^.labelText[0]), 17);
    test.harness.Assert(@context, mountDefaultVolume(mountVolA) = eNone, 'renamed volume remounts');
    test.harness.Assert(@context, GetItemFromPath('/disk/__MOUNT_TEST__') = nil, 'old label mount removed');
    obj := GetItemFromPath('/disk/__RENAMED_TEST__');
    test.harness.Assert(@context, (obj <> nil) and (obj^.Reference = void(mountVolA)), 'renamed mount points to same volume');
    InvalidateVolume(mountVolA);
    InvalidateVolume(mountVolB);
    { Exercise real registration notifications after the boot mount pass. }
    mountDevice := PStorage_Device(kalloc(sizeof(TStorage_Device)));
    memset(uint32(mountDevice), 0, sizeof(TStorage_Device));
    mountDevice^.writable := true;
    mountVolA^.device := mountDevice;
    mountVolB^.device := mountDevice;
    memcpy(uint32(pchar('__HOTPLUG_TEST__')), uint32(@mountVolA^.labelText[0]), 17);
    mountVolB^.labelText := mountVolA^.labelText;
    mountVolA^.filesystem := nil;
    driver.storage.vol.mgr.register_volume(mountDevice, mountVolA);
    test.harness.Assert(@context, GetItemFromPath('/disk/__HOTPLUG_TEST__') = nil, 'unrecognized hotplug volume is not mounted');
    mountVolB^.filesystem := mountFS;
    driver.storage.vol.mgr.register_volume(mountDevice, mountVolB);
    obj := GetItemFromPath('/disk/__HOTPLUG_TEST__');
    test.harness.Assert(@context, (obj <> nil) and (obj^.Reference = void(mountVolB)), 'registration automatically mounts recognized volume');
    test.harness.Assert(@context, (mountVolB^.lifecycleFlags and STORAGE_VOLUME_FLAG_MOUNTED) <> 0, 'hotplug mount publishes mounted state');
    driver.storage.vol.mgr.delete_volume(mountVolA);
    driver.storage.vol.mgr.delete_volume(mountVolB);
    test.harness.Assert(@context, GetItemFromPath('/disk/__HOTPLUG_TEST__') = nil, 'hotplug removal clears mount');
    kfree(void(mountDevice));
    kfree(void(mountFS));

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
    obj := PVFSItem(core.ds.hashmap.get(map, 'sub'));
    test.harness.Assert(@context, obj <> nil, 'listing /utest_vfs has sub entry');
    if obj <> nil then
        test.harness.Assert(@context, obj^.ItemType = itVirtualDirectory, 'sub entry is itVirtualDirectory');
    FreeDirectoryListing(map);

    { Snapshot independence: two listings don't alias }
    map := GetDirectoryListingFrom('/utest_vfs', '/');
    map2 := GetDirectoryListingFrom('/utest_vfs', '/');
    test.harness.Assert(@context, map <> map2, 'two snapshots are distinct pointers');
    FreeDirectoryListing(map);
    FreeDirectoryListing(map2);

    { ======================================================================= }
    { Phase 4 — CreateSymlink                                                 }
    { ======================================================================= }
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
    obj := PVFSItem(core.ds.hashmap.get(map, 'devlink'));
    test.harness.Assert(@context, obj <> nil, 'listing has devlink entry');
    if obj <> nil then
        test.harness.Assert(@context, obj^.ItemType = itSymlink, 'devlink entry is itSymlink');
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
    map := GetDirectoryListingFrom('/utest_vfs/sdeep', '/');
    test.harness.Assert(@context, map <> nil, 'GetDirListing through symlink not nil');
    if map <> nil then begin
        obj := PVFSItem(core.ds.hashmap.get(map, 'child'));
        test.harness.Assert(@context, obj <> nil, 'symlink listing has child entry');
        if obj <> nil then
            test.harness.Assert(@context, obj^.ItemType = itVirtualDirectory, 'child entry through symlink is vdir');
        FreeDirectoryListing(map);
    end;

    { GetDirectoryListing deeper through symlink }
    map := GetDirectoryListingFrom('/utest_vfs/sdeep/child', '/');
    test.harness.Assert(@context, map <> nil, 'GetDirListing sdeep/child not nil');
    if map <> nil then begin
        obj := PVFSItem(core.ds.hashmap.get(map, 'leaf'));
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
    map := GetDirectoryListingFrom('/utest_vfs/chain1', '/');
    test.harness.Assert(@context, map <> nil, 'GetDirListing chain1 not nil');
    if map <> nil then begin
        obj := PVFSItem(core.ds.hashmap.get(map, 'child'));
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
    map := GetDirectoryListingFrom('/utest_vfs/cyc_a', '/');
    test.harness.Assert(@context, map = nil, 'GetDirListing symlink cycle = nil');

    { ======================================================================= }
    { Phase 4e — Symlink to root (/) }
    { ======================================================================= }
    errCode := CreateSymlink('/utest_vfs/rootlink', '/');
    test.harness.Assert(@context, errCode = eNone, 'CreateSymlink rootlink -> / = eNone');
    test.harness.Assert(@context, PathValid('/utest_vfs/rootlink') = pvDirectory, 'PathValid rootlink = dir');
    test.harness.Assert(@context, PathValid('/utest_vfs/rootlink/dev') = pvDirectory, 'PathValid rootlink/dev = dir');
    test.harness.Assert(@context, PathValid('/utest_vfs/rootlink/dev/null') = pvFile, 'PathValid rootlink/dev/null = file');

    map := GetDirectoryListingFrom('/utest_vfs/rootlink', '/');
    test.harness.Assert(@context, map <> nil, 'GetDirListing rootlink not nil');
    if map <> nil then begin
        obj := PVFSItem(core.ds.hashmap.get(map, 'dev'));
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

    test.harness.Assert(@context, watchFired = 0, 'publication queues callbacks during boot');

    { Unwatch and trigger another mutation — should NOT fire }
    UnwatchDirectory(watchId);
    errCode := CreateSymlink('/utest_vfs/watchtest2', '/cfg');
    test.harness.Assert(@context, errCode = eNone, 'CreateSymlink after unwatch = eNone');
    test.harness.Assert(@context, watchFired = 0, 'Watch callback not fired after unwatch');

    { Unwatch with invalid IDs — no crash }
    UnwatchDirectory(0);
    UnwatchDirectory(9999);

    { ======================================================================= }
    { Phase 5 — Directory Cache (DirCache)                                    }
    { ======================================================================= }
    { Build a small test map to exercise the cache }
    map := core.ds.hashmap.new();
    obj := PVFSItem(kalloc(sizeof(TVFSItem)));
    obj^.ItemType := itVirtualDirectory;
    obj^.ItemName := stringCopy('ctest');
    obj^.Parent := nil;
    obj^.Reference := nil;
    obj^.FileSize := 0;
    core.ds.hashmap.add(map, stringCopy('ctest'), void(obj));

    { Store into cache with nil volume }
    TestCacheReader(@context, map);
    DirCache_Store(nil, '/cachetest', map, DirCache_Generation);

    { Lookup should return a valid deep copy }
    map2 := DirCache_Lookup(nil, '/cachetest');
    test.harness.Assert(@context, map2 <> nil, 'DirCache_Lookup hit after store');
    if map2 <> nil then begin
        obj := PVFSItem(core.ds.hashmap.get(map2, 'ctest'));
        test.harness.Assert(@context, obj <> nil, 'Cache clone has ctest entry');
        if obj <> nil then
            test.harness.Assert(@context, obj^.ItemType = itVirtualDirectory, 'Cache ctest is itVirtualDirectory');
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
        DirCache_Store(nil, tmpKey, map, DirCache_Generation);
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
    memset(uint32(@devOps), 0, SizeOf(devOps));
    test.harness.Assert(@context, RegisterDevice('/dev/null', @devOps, nil) = eAlreadyExists, 'RegisterDevice dup = eAlreadyExists');

    { RegisterDevice: nil args }
    test.harness.Assert(@context, RegisterDevice(nil, @devOps, nil) = eInvalidArgument, 'RegisterDevice nil path');
    test.harness.Assert(@context, RegisterDevice('/dev/test', nil, nil) = eInvalidArgument, 'RegisterDevice nil ops');

    { RegisterDevice: bad parent }
    test.harness.Assert(@context, RegisterDevice('/nosuchdir/dev', @devOps, nil) = eDirectoryDoesNotExist, 'RegisterDevice bad parent');

    deleteState.Completions := 0;
    devBuf := puint8(kalloc(64));
    OpenFileAsync(nil, omRead, devHandle, nil, @UTestDeleteComplete, @deleteState);
    test.harness.Assert(@context, (devHandle = 0) and (deleteState.Completions = 1) and
        (deleteState.CompletedError = eInvalidPath), 'async open reports validation failure without an error pointer');
    OpenFileAsync('/dev/null', omRead, devHandle, nil, @UTestDeleteComplete, @deleteState);
    test.harness.Assert(@context, (devHandle <> 0) and (deleteState.Completions = 2) and
        (deleteState.CompletedError = eNone), 'async device open returns a usable file handle');
    CloseFile(devHandle);

    test.harness.Assert(@context, (ReadFile(0, 0, devBuf, 1, devRead) = eInvalidHandle) and
        (devRead = 0), 'invalid read returns its error and initializes the count');
    test.harness.Assert(@context, (FileSizeFromHandle(0, devRead) = eInvalidHandle) and
        (devRead = 0), 'invalid size query clears the output');
    test.harness.Assert(@context, OpenFile('/dev/null', omWrite, devHandle) = eNone,
        'status-returning open publishes a file handle');
    test.harness.Assert(@context, (ReadFile(devHandle, 0, devBuf, 1, devRead) = eWriteOnly) and
        (devRead = 0), 'byte read enforces write-only mode');
    CloseFile(devHandle);
    newVirtualDirectory('/vfs_device_error_test');
    RegisterDevice('/vfs_device_error_test/empty', @devOps, nil);
    devHandle := OpenFile('/vfs_device_error_test/empty', omReadWrite, @devErr);
    test.harness.Assert(@context, (ReadFile(devHandle, 0, devBuf, 1, devRead) = eNotSupported) and
        (devRead = 0), 'missing device read hook reports unsupported');
    deleteState.Completions := 0;
    WriteFileAsync(devHandle, 0, devBuf, 1, @devRead, @UTestDeleteComplete, @deleteState);
    test.harness.Assert(@context, (deleteState.Completions = 1) and
        (deleteState.CompletedError = eNotSupported) and (devRead = 0), 'missing device write hook completes with unsupported');
    CloseFile(devHandle);
    RemoveVirtualTree('/vfs_device_error_test');

    { /dev/null — open + read returns 0 bytes (EOF) }
    devHandle := OpenFile('/dev/null', omRead, @devErr);
    test.harness.Assert(@context, (devHandle <> 0) and (devErr = eNone), 'OpenFile /dev/null ok');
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
        obj := PVFSItem(core.ds.hashmap.get(map, 'null'));
        test.harness.Assert(@context, obj <> nil, 'listing /dev has null entry');
        if obj <> nil then
            test.harness.Assert(@context, obj^.ItemType = itDevice, '/dev/null entry is itDevice');
        obj := PVFSItem(core.ds.hashmap.get(map, 'zero'));
        test.harness.Assert(@context, obj <> nil, 'listing /dev has zero entry');
        if obj <> nil then
            test.harness.Assert(@context, obj^.ItemType = itDevice, '/dev/zero entry is itDevice');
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

end.
