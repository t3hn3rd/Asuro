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

unit driver.storage.vfs.watch;

interface

uses
    proc.types,
    driver.storage.types,
    driver.storage.vfs.types,
    driver.storage.fdtable;

function SampleDirectory(volume : PStorage_Volume; context : Pointer; scope : TChangeScope; var revision : uint64): TError;
function RegisterDirectory(owner : PFDTable; volume : PStorage_Volume; mount, context : Pointer; path : pchar; scope : TChangeScope; var revision : uint64; var handle : TWatchHandle): TError;
function ReleaseDirectory(owner : PFDTable; handle : TWatchHandle): TError;
function RegisterCallback(path : pchar; volume : PStorage_Volume; mount : pointer; scope : TChangeScope; callback : TVFSWatchCallback; callbackData : pointer; var handle : TWatchHandle): TError;
procedure Publish(event : TVFSWatchEvent; path, previousPath : pchar; volume : PStorage_Volume);
function WatchCallbackPending(process : PProcessContext): boolean;
procedure DispatchWatch(process : PProcessContext);
procedure ReleaseOwner(owner : PProcessContext);
procedure ReleaseVolume(volume : PStorage_Volume; mount : pointer);
procedure Init;
procedure NotifyChange(source : Pointer);
function ChangeDeadlineAfter(milliseconds : uint32): uint64;
function GetChangeRevision(table : PFDTable; handle : TFileHandle; scope : TChangeScope; var revision : uint64): TError;
function AwaitChanges(table : PFDTable; var watches : array of TChangeWatch; deadlineTicks : uint64; var selected : sint32): TError;

function DirectoryRevision(path : PChar; scope : TChangeScope; registerWatch : Boolean; var handle : TWatchHandle; var revision : uint64): TError;
function WatchPath(path : pchar; scope : TChangeScope; callback : TVFSWatchCallback; callbackData : pointer; var handle : TWatchHandle): TError; overload;

implementation

uses
    driver.storage.vfs.waitqueue,
    driver.storage.vfs.namespace,
    core.strings,
    memory.heap,
    svc.vfs,
    proc.mgr,
    core.util,
    arch.x86.util,
    arch.x86.bda,
    arch.x86.isr.tmr0;

type
    TDelivery = record
        Handle             : TWatchHandle;
        Event              : TVFSWatchEvent;
        Path, PreviousPath : pchar;
    end;
    PDeliveryQueue = ^TDeliveryQueue;
    TDeliveryQueue = record
        Next       : PDeliveryQueue;
        Owner      : PProcessContext;
        Watches    : uint32;
        Items      : array[0..15] of TDelivery;
        Count      : uint32;
        Pending    : boolean;
        Running    : TDelivery;
        ActiveFlag : PUInt32;
    end;
    PDirectoryWatch = ^TDirectoryWatch;
    TDirectoryWatch = record
        Next           : PDirectoryWatch;
        Owner          : PFDTable;
        Handle         : TWatchHandle;
        Volume         : PStorage_Volume;
        Mount, Context : Pointer;
        Scope          : TChangeScope;
        Path           : pchar;
        Queue          : PDeliveryQueue;
        Callback       : TVFSWatchCallback;
        CallbackData   : pointer;
        Active         : uint32;
        Rescan         : Boolean;
    end;
    TChangeTarget = record
        Identity, Context : Pointer;
        Volume            : PStorage_Volume;
        Directory         : Boolean;
        Scope             : TChangeScope;
    end;

var
    directories    : PDirectoryWatch;
    deliveryQueues : PDeliveryQueue;
    lastHandle     : TWatchHandle = FIRST_WATCH_HANDLE - 1;

function LockChangeWaits: uint32;
var
    flags : uint32;

begin
    asm
        pushfd
        cli
        pop flags
    end;
    LockChangeWaits := flags;
end;

procedure UnlockChangeWaits(flags : uint32);
begin
    asm
        push flags
        popfd
    end;
end;

function ChangeDeadlineAfter(milliseconds : uint32): uint64;
var
    flags : uint32;

begin
    flags := LockChangeWaits;
    ChangeDeadlineAfter := Counters.c64;
    UnlockChangeWaits(flags);
    inc(ChangeDeadlineAfter, (uint64(milliseconds) * PIT_INPUT_HZ + PIT_DIVISOR * 1000 - 1)
        div (PIT_DIVISOR * 1000));
end;

procedure CancelFileWait(fd : PFileDescriptor);
begin
    CancelWait(fd);
end;

procedure NotifyChange(source : Pointer);
begin
    driver.storage.vfs.waitqueue.NotifyChange(source);
end;

procedure ChangeWaitTick;
begin
    ExpireChangeWaits(Counters.c64);
end;

function QueryHandleChange(const target : TChangeTarget; scope : TChangeScope; var source : Pointer; var revision : uint64; var readable : Boolean): TError;
begin
    if target.Identity = nil then exit(eInvalidHandle);
    if target.Directory and (target.Scope <> scope) then exit(eNotSupported);
    if (target.Volume = nil) or (target.Volume^.filesystem = nil) or
        (target.Volume^.filesystem^.queryChangeCallback = nil) then exit(eNotSupported);
    if not VolumeCanDispatch(target.Volume) then exit(eDeviceRemoved);
    source := nil;
    revision := 0;
    readable := false;
    QueryHandleChange := target.Volume^.filesystem^.queryChangeCallback(target.Volume,
        target.Directory, target.Context, scope, source, revision, readable);
    if (QueryHandleChange = eNone) and (source = nil) then QueryHandleChange := eNotSupported;
end;

procedure ResolveTarget(owner : PFDTable; handle : uint32; var target : TChangeTarget);
var
    fd    : PFileDescriptor;
    watch : PDirectoryWatch;

begin
    target.Identity := nil;
    target.Directory := handle >= FIRST_WATCH_HANDLE;
    if target.Directory then begin
        watch := directories;
        while watch <> nil do begin
            if (watch^.Handle = handle) and (watch^.Owner = owner) and not Assigned(watch^.Callback) then begin
                target.Identity := watch;
                target.Context := watch^.Context;
                target.Volume := watch^.Volume;
                target.Scope := watch^.Scope;
                exit;
            end;
            watch := watch^.Next;
        end;
    end else begin
        fd := fd_get(owner, handle);
        if fd = nil then exit;
        target.Identity := fd;
        target.Context := fd^.FSPrivate;
        target.Volume := fd^.Volume;
    end;
end;

function SampleDirectory(volume : PStorage_Volume; context : Pointer; scope : TChangeScope; var revision : uint64): TError;
var
    flags    : uint32;
    target   : TChangeTarget;
    source   : Pointer;
    readable : Boolean;

begin
    target.Identity := volume;
    target.Directory := true;
    target.Context := context;
    target.Volume := volume;
    target.Scope := scope;
    flags := SaveAndDisableInterrupts;
    SampleDirectory := QueryHandleChange(target, scope, source, revision, readable);
    RestoreInterrupts(flags);
end;

function RegisterDirectory(owner : PFDTable; volume : PStorage_Volume; mount, context : Pointer; path : pchar; scope : TChangeScope; var revision : uint64; var handle : TWatchHandle): TError;
var
    watch : PDirectoryWatch;
    flags : uint32;

begin
    handle := 0;
    revision := 0;
    if owner = nil then exit(eInvalidArgument);
    watch := PDirectoryWatch(kalloc(SizeOf(TDirectoryWatch)));
    if watch = nil then exit(eOutOfMemory);
    memset(uint32(watch), 0, SizeOf(TDirectoryWatch));
    flags := LockChangeWaits;
    RegisterDirectory := SampleDirectory(volume, context, scope, revision);
    if (RegisterDirectory = eNone) and (lastHandle = High(uint32)) then
        RegisterDirectory := eTooManyOpenFiles;
    if RegisterDirectory = eNone then begin
        inc(lastHandle);
        watch^.Handle := lastHandle;
        watch^.Owner := owner;
        watch^.Mount := mount;
        watch^.Volume := volume;
        watch^.Context := context;
        watch^.Scope := scope;
        watch^.Path := stringCopy(path);
        watch^.Next := directories;
        directories := watch;
        handle := watch^.Handle;
    end;
    UnlockChangeWaits(flags);
    if handle = 0 then kfree(void(watch));
end;

procedure FreeDelivery(var item : TDelivery);
begin
    if item.Path <> nil then kfree(void(item.Path));
    if item.PreviousPath <> nil then kfree(void(item.PreviousPath));
    memset(uint32(@item), 0, SizeOf(item));
end;

{ The VFS change lock protects the owner list, watch counts and running delivery. }
function FindQueue(owner : PProcessContext): PDeliveryQueue;
var
    queue : PDeliveryQueue;

begin
    queue := deliveryQueues;
    while (queue <> nil) and (queue^.Owner <> owner) do queue := queue^.Next;
    FindQueue := queue;
end;

function AcquireWatchQueue(owner : PProcessContext): PDeliveryQueue;
var
    queue : PDeliveryQueue;

begin
    queue := FindQueue(owner);
    if queue = nil then begin
        queue := PDeliveryQueue(kalloc(SizeOf(TDeliveryQueue)));
        if queue = nil then exit(nil);
        memset(uint32(queue), 0, SizeOf(TDeliveryQueue));
        queue^.Owner := owner;
        queue^.Next := deliveryQueues;
        deliveryQueues := queue;
    end;
    inc(queue^.Watches);
    AcquireWatchQueue := queue;
end;

procedure FreeUnusedQueue(queue : PDeliveryQueue);
var
    link : ^PDeliveryQueue;

begin
    if (queue^.Watches <> 0) or (queue^.Running.Handle <> 0) then exit;
    link := @deliveryQueues;
    while link^ <> queue do link := @link^^.Next;
    link^ := queue^.Next;
    kfree(void(queue));
end;

procedure ClearActiveWatch(queue : PDeliveryQueue);
begin
    if queue^.ActiveFlag <> nil then begin
        queue^.ActiveFlag^ := 0;
        queue^.ActiveFlag := nil;
    end;
end;

procedure FinishDelivery(queue : PDeliveryQueue);
begin
    ClearActiveWatch(queue);
    FreeDelivery(queue^.Running);
    FreeUnusedQueue(queue);
end;

procedure RemoveDelivery(queue : PDeliveryQueue; index : uint32);
begin
    dec(queue^.Count);
    while index < queue^.Count do begin
        queue^.Items[index] := queue^.Items[index + 1];
        inc(index);
    end;
    memset(uint32(@queue^.Items[index]), 0, SizeOf(TDelivery));
end;

procedure DiscardPending(watch : PDirectoryWatch);
var
    queue : PDeliveryQueue;
    i     : uint32;

begin
    queue := watch^.Queue;
    i := 0;
    while i < queue^.Count do begin
        if queue^.Items[i].Handle = watch^.Handle then begin
            FreeDelivery(queue^.Items[i]);
            RemoveDelivery(queue, i);
        end else inc(i);
    end;
end;

function WatchCallbackPending(process : PProcessContext): boolean;
var
    queue : PDeliveryQueue;

begin
    queue := FindQueue(process);
    WatchCallbackPending := (queue <> nil) and queue^.Pending;
end;

procedure DispatchWatch(process : PProcessContext);
var
    queue    : PDeliveryQueue;
    watch    : PDirectoryWatch;
    callback : TVFSWatchCallback;
    data     : pointer;
    flags    : uint32;

begin
    flags := LockChangeWaits;
    queue := FindQueue(process);
    if queue = nil then begin
        UnlockChangeWaits(flags);
        exit;
    end;
    queue^.Pending := false;
    if queue^.Count > 0 then begin
        queue^.Running := queue^.Items[0];
        RemoveDelivery(queue, 0);
        watch := directories;
        while (watch <> nil) and (watch^.Handle <> queue^.Running.Handle) do watch := watch^.Next;
    end else begin
        watch := directories;
        while (watch <> nil) and ((watch^.Queue <> queue) or not watch^.Rescan) do watch := watch^.Next;
        if watch <> nil then begin
            watch^.Rescan := false;
            queue^.Running.Path := stringCopy(watch^.Path);
            queue^.Running.Event := weRescan;
            queue^.Running.Handle := watch^.Handle;
        end;
    end;
    if watch <> nil then begin
        watch^.Active := 1;
        queue^.ActiveFlag := @watch^.Active;
        callback := watch^.Callback;
        data := watch^.CallbackData;
        queue^.Pending := true;
        ScheduleVFSCallback(process);
        UnlockChangeWaits(flags);
        callback(queue^.Running.Event, queue^.Running.Path, queue^.Running.PreviousPath, data);
        flags := LockChangeWaits;
        FinishDelivery(queue);
        UnlockChangeWaits(flags);
    end else UnlockChangeWaits(flags);
end;

function RegisterCallback(path : pchar; volume : PStorage_Volume; mount : pointer; scope : TChangeScope; callback : TVFSWatchCallback; callbackData : pointer; var handle : TWatchHandle): TError;
var
    watch : PDirectoryWatch;
    owner : PProcessContext;
    flags : uint32;

begin
    handle := 0;
    owner := CurrentProcess;
    if (owner = nil) or (path = nil) or not Assigned(callback) then exit(eInvalidArgument);
    if not (scope in [csChildren, csSubtree]) then exit(eNotSupported);
    if owner^.CallbackStack = nil then owner^.CallbackStack := kalloc(PROCESS_STACK_SIZE);
    if owner^.CallbackStack = nil then exit(eOutOfMemory);
    watch := PDirectoryWatch(kalloc(SizeOf(TDirectoryWatch)));
    if watch = nil then exit(eOutOfMemory);
    memset(uint32(watch), 0, SizeOf(TDirectoryWatch));
    watch^.Path := stringCopy(path);
    watch^.Mount := mount;
    watch^.Volume := volume;
    watch^.Owner := PFDTable(owner^.FDTable);
    watch^.Scope := scope;
    watch^.Callback := callback;
    watch^.CallbackData := callbackData;
    flags := LockChangeWaits;
    if lastHandle = High(uint32) then RegisterCallback := eTooManyOpenFiles
    else begin
        watch^.Queue := AcquireWatchQueue(owner);
        if watch^.Queue = nil then RegisterCallback := eOutOfMemory
        else begin
            inc(lastHandle);
            watch^.Handle := lastHandle;
            handle := lastHandle;
            watch^.Next := directories;
            directories := watch;
            RegisterCallback := eNone;
        end;
    end;
    UnlockChangeWaits(flags);
    if handle = 0 then begin
        kfree(void(watch^.Path));
        kfree(void(watch));
    end;
end;

function Below(path, directory : pchar): pchar;
var
    length : uint32;

begin
    Below := nil;
    if (path = nil) or not stringStartsWith(path, directory) then exit;
    length := stringSize(directory);
    if length > 1 then begin
        if path[length] <> '/' then exit;
        inc(length);
    end;
    if path[length] <> #0 then Below := @path[length];
end;

function Matches(watch : PDirectoryWatch; path : pchar): Boolean;
var
    relative : pchar;

begin
    relative := Below(path, watch^.Path);
    if relative = nil then exit(false);
    if watch^.Scope = csSubtree then exit(true);
    while (relative^ <> #0) and (relative^ <> '/') do inc(relative);
    Matches := relative^ = #0;
end;

procedure QueueEvent(watch : PDirectoryWatch; event : TVFSWatchEvent; path, previousPath : pchar);
var
    queue : PDeliveryQueue;
    index : uint32;

begin
    queue := watch^.Queue;
    if not watch^.Rescan then begin
        index := queue^.Count;
        if index = Length(queue^.Items) then begin
            DiscardPending(watch);
            watch^.Rescan := true;
        end else begin
            queue^.Items[index].Handle := watch^.Handle;
            queue^.Items[index].Event := event;
            queue^.Items[index].Path := stringCopy(path);
            if previousPath <> nil then queue^.Items[index].PreviousPath := stringCopy(previousPath);
            inc(queue^.Count);
        end;
    end;
    queue^.Pending := true;
    ScheduleVFSCallback(queue^.Owner);
end;

procedure DetachWatch(var link : PDirectoryWatch; watch : PDirectoryWatch);
begin
    link := watch^.Next;
    CancelWait(watch);
    if Assigned(watch^.Callback) then begin
        DiscardPending(watch);
        if (watch^.Active <> 0) and (watch^.Queue^.Owner = CurrentProcess) then
            ClearActiveWatch(watch^.Queue);
        dec(watch^.Queue^.Watches);
        FreeUnusedQueue(watch^.Queue);
        watch^.Queue := nil;
    end;
end;

procedure FreeWatch(watch : PDirectoryWatch);
begin
    while PUInt32(@watch^.Active)^ <> 0 do proc_yield;
    if watch^.Path <> nil then kfree(void(watch^.Path));
    if (watch^.Context <> nil) and (watch^.Volume^.filesystem^.closeDirectoryCallback <> nil) then
        watch^.Volume^.filesystem^.closeDirectoryCallback(watch^.Context);
    kfree(void(watch));
end;

procedure Publish(event : TVFSWatchEvent; path, previousPath : pchar; volume : PStorage_Volume);
var
    watch, removed  : PDirectoryWatch;
    link            : ^PDirectoryWatch;
    suffix, updated : pchar;
    flags           : uint32;

begin
    removed := nil;
    flags := LockChangeWaits;
    link := @directories;
    while link^ <> nil do begin
        watch := link^;
        if (event = weDeleted) and (watch^.Volume = volume) and
            (stringEquals(watch^.Path, path) or (Below(watch^.Path, path) <> nil)) then begin
            DetachWatch(link^, watch);
            watch^.Next := removed;
            removed := watch;
            continue;
        end;
        if Assigned(watch^.Callback) and (Matches(watch, path) or Matches(watch, previousPath)) then
            QueueEvent(watch, event, path, previousPath);
        if (event = weRenamed) and (previousPath <> nil) and (watch^.Volume = volume) then begin
            suffix := Below(watch^.Path, previousPath);
            if stringEquals(watch^.Path, previousPath) or (suffix <> nil) then begin
                if suffix = nil then updated := stringCopy(path)
                else updated := stringConcat(path, suffix - 1);
                kfree(void(watch^.Path));
                watch^.Path := updated;
            end;
        end;
        link := @watch^.Next;
    end;
    UnlockChangeWaits(flags);
    while removed <> nil do begin
        watch := removed;
        removed := watch^.Next;
        FreeWatch(watch);
    end;
end;

function ReleaseMatching(owner : PFDTable; volume : PStorage_Volume; mount : pointer; handle : TWatchHandle): Boolean;
var
    link  : ^PDirectoryWatch;
    watch : PDirectoryWatch;
    flags : uint32;

begin
    flags := LockChangeWaits;
    link := @directories;
    while link^ <> nil do begin
        watch := link^;
        if ((owner = nil) or (watch^.Owner = owner)) and
            ((handle = 0) or (watch^.Handle = handle)) and
            ((volume = nil) or (watch^.Volume = volume)) and
            ((mount = nil) or (watch^.Mount = mount)) then break;
        link := @watch^.Next;
    end;
    watch := link^;
    if watch <> nil then DetachWatch(link^, watch);
    UnlockChangeWaits(flags);
    ReleaseMatching := watch <> nil;
    if watch <> nil then FreeWatch(watch);
end;

function ReleaseDirectory(owner : PFDTable; handle : TWatchHandle): TError;
begin
    if (owner = nil) or (handle < FIRST_WATCH_HANDLE) then exit(eInvalidHandle);
    if ReleaseMatching(owner, nil, nil, handle) then exit(eNone);
    ReleaseDirectory := eInvalidHandle;
end;

procedure ReleaseOwner(owner : PProcessContext);
var
    queue : PDeliveryQueue;
    flags : uint32;

begin
    { A terminal process may have exited from inside its callback. }
    flags := LockChangeWaits;
    queue := FindQueue(owner);
    if queue <> nil then FinishDelivery(queue);
    UnlockChangeWaits(flags);
    if owner^.FDTable <> nil then
        while ReleaseMatching(PFDTable(owner^.FDTable), nil, nil, 0) do ;
end;

procedure ReleaseVolume(volume : PStorage_Volume; mount : pointer);
begin
    if volume <> nil then while ReleaseMatching(nil, volume, mount, 0) do ;
end;

function GetChangeRevision(table : PFDTable; handle : TFileHandle; scope : TChangeScope; var revision : uint64): TError;
var
    flags    : uint32;
    source   : Pointer;
    current  : uint64;
    readable : Boolean;
    target   : TChangeTarget;

begin
    flags := LockChangeWaits;
    ResolveTarget(table, handle, target);
    GetChangeRevision := QueryHandleChange(target, scope, source, current, readable);
    if GetChangeRevision = eNone then revision := current;
    UnlockChangeWaits(flags);
end;

function AwaitChanges(table : PFDTable; var watches : array of TChangeWatch; deadlineTicks : uint64; var selected : sint32): TError;
const
    MAX_CHANGE_WATCHES = 16;

var
    flags, i, bound : uint32;
    targets         : array[0..MAX_CHANGE_WATCHES - 1] of TChangeTarget;
    waits           : array[0..MAX_CHANGE_WATCHES - 1] of TChangeWait;
    process         : proc.types.PProcessContext;
    current         : uint64;
    readable        : Boolean;
    status          : TError;

begin
    selected := -1;
    if (Length(watches) = 0) or (Length(watches) > MAX_CHANGE_WATCHES) then exit(eInvalidArgument);
    flags := LockChangeWaits;
    process := CurrentProcess;
    bound := 0;
    status := eNone;
    for i := 0 to High(watches) do begin
        ResolveTarget(table, watches[i].Handle, targets[i]);
        if targets[i].Identity = nil then status := eInvalidHandle
        else if FindBinding(targets[i].Identity)^ <> nil then status := eFileInUse;
        if status <> eNone then begin
            selected := sint32(i);
            break;
        end;
        memset(uint32(@waits[i]), 0, SizeOf(TChangeWait));
        waits[i].Process := process;
        waits[i].Deadline := deadlineTicks;
        waits[i].Identity := targets[i].Identity;
        BindWait(@waits[i]);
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
            status := QueryHandleChange(targets[i], watches[i].Scope, waits[i].Source, current, readable);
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
            if process^.CallbackReturnESP = 0 then process^.AwaitingChange := true;
            if Assigned(process^.ResumeCallback) and
                (process^.CallbackReturnESP = 0) and (process^.PendingStorageTransfers = 0) then begin
            UnlockChangeWaits(flags);
            proc_yield;
        end else begin
            process^.State := psAwaiting;
            UnlockChangeWaits(flags);
            proc_await;
        end;
            flags := LockChangeWaits;
            if process^.CallbackReturnESP = 0 then process^.AwaitingChange := false;
        until false;
    end;
    while bound > 0 do begin
        dec(bound);
        if not waits[bound].Closed then
            FindBinding(targets[bound].Identity)^ := waits[bound].NextBinding;
    end;
    UnlockChangeWaits(flags);
    AwaitChanges := status;
end;

procedure Init;
begin
    fd_set_closing_callback(@CancelFileWait);
    arch.x86.isr.tmr0.hook(uint32(@ChangeWaitTick));
end;

function DirectoryRevision(path : PChar; scope : TChangeScope; registerWatch : Boolean; var handle : TWatchHandle; var revision : uint64): TError;
var
    flags                        : uint32;
    absolute, resolved, relative : PChar;
    obj                          : PVFSItem;
    volume                       : PStorage_Volume;
    context                      : Pointer;
    status                       : TError;

begin
    handle := 0;
    revision := 0;
    if path = nil then exit(eInvalidArgument);
    absolute := MakeAbsolutePath(path);
    resolved := evaluatePath(absolute);
    kfree(void(absolute));
    context := nil;
    status := eDirectoryDoesNotExist;
    flags := SaveAndDisableInterrupts;
    obj := GetItemFromPathEx(resolved, relative);
    volume := nil;
    if obj <> nil then begin
        if obj^.ItemType = itDrive then begin
            volume := PStorage_Volume(obj^.Reference);
            if not obj^.Detaching and VolumeCanDispatch(volume) then begin
                inc(obj^.Registrations);
                inc(volume^.VFSRegistrations);
                status := eNone;
            end else begin
                volume := nil;
                status := eDeviceRemoved;
            end;
        end else if obj^.ItemType = itVirtualDirectory then status := eNotSupported
        else status := eNotADirectory;
    end;
    RestoreInterrupts(flags);
    if volume <> nil then begin
        if volume^.filesystem^.openDirectoryCallback = nil then status := eNotSupported
        else status := volume^.filesystem^.openDirectoryCallback(volume, relative, context);
    end;
    if (status = eNone) and not registerWatch then
        status := SampleDirectory(volume, context, scope, revision)
    else if status = eNone then
        status := RegisterDirectory(currentFDTable, volume, obj, context, resolved, scope, revision, handle);
    if (handle = 0) and (context <> nil) and (volume^.filesystem^.closeDirectoryCallback <> nil) then
        volume^.filesystem^.closeDirectoryCallback(context);
    if volume <> nil then begin
        flags := SaveAndDisableInterrupts;
        dec(obj^.Registrations);
        dec(volume^.VFSRegistrations);
        RestoreInterrupts(flags);
    end;
    kfree(void(relative));
    kfree(void(resolved));
    DirectoryRevision := status;
end;
function WatchPath(path : pchar; scope : TChangeScope; callback : TVFSWatchCallback; callbackData : pointer; var handle : TWatchHandle): TError; overload;
var
    absolute, normalized, relative : pchar;
    obj                            : PVFSItem;
    flags                          : uint32;
    volume                         : PStorage_Volume;

begin
    handle := 0;
    if (path = nil) or not Assigned(callback) then exit(eInvalidArgument);
    absolute := MakeAbsolutePath(path);
    normalized := evaluatePath(absolute);
    kfree(void(absolute));
    flags := SaveAndDisableInterrupts;
    obj := GetItemFromPathEx(normalized, relative);
    if relative <> nil then kfree(void(relative));
    volume := nil;
    if (obj <> nil) and (obj^.ItemType = itDrive) then begin
        volume := PStorage_Volume(obj^.Reference);
        if obj^.Detaching or not VolumeCanDispatch(volume) then begin
            RestoreInterrupts(flags);
            kfree(void(normalized));
            exit(eDeviceRemoved);
        end;
        inc(obj^.Registrations);
        inc(volume^.VFSRegistrations);
    end;
    RestoreInterrupts(flags);
    if obj = nil then WatchPath := eDirectoryDoesNotExist
    else begin
        if (volume <> nil) and not VolumeCanDispatch(volume) then WatchPath := eDeviceRemoved
        else if (volume <> nil) and (volume^.device = nil) then WatchPath := eNotSupported
        else if PathValid(normalized) <> pvDirectory then WatchPath := eNotADirectory
        else WatchPath := RegisterCallback(normalized, volume, obj, scope, callback, callbackData, handle);
    end;
    if volume <> nil then begin
        flags := SaveAndDisableInterrupts;
        dec(obj^.Registrations);
        dec(volume^.VFSRegistrations);
        RestoreInterrupts(flags);
    end;
    kfree(void(normalized));
end;

end.
