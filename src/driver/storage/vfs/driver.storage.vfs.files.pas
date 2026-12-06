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

unit driver.storage.vfs.files;

interface

uses proc.types, driver.storage.types, driver.storage.vfs.types, driver.storage.fdtable;

function PinVolumeHandle(fd : PFileDescriptor) : TError;

function OpenVolumeFile(fd : PFileDescriptor; mode : TOpenMode) : TError;

function OpenFile(Filename : pchar; OpenMode : TOpenMode; var handle : TFileHandle) : TError; overload;
function OpenFile(Filename : pchar; OpenMode : TOpenMode; Error : PError) : TFileHandle; overload;
function CloseFile(Filehandle : TFileHandle) : TError;
function WriteFile(FileHandle : TFileHandle; Position : uint32; Buffer : puint8; Length : uint32; var transferred : uint32) : TError; overload;
function WriteFile(FileHandle : TFileHandle; Position : uint32; Buffer : puint8; Length : uint32) : uint32; overload;
function ReadFile(FileHandle : TFileHandle; Position : uint32; Buffer : puint8; Length : uint32; var transferred : uint32) : TError; overload;
function ReadFile(FileHandle : TFileHandle; Position : uint32; Buffer : puint8; Length : uint32) : uint32; overload;
function FileSize(Filename : pchar; error : PError) : uint32;
function FileSizeFromHandle(Handle : TFileHandle; var size : uint32) : TError; overload;
function FileSizeFromHandle(Handle : TFileHandle) : uint32; overload;
procedure ReadFileAsync(FileHandle : TFileHandle; Position : uint32; Buffer : puint8; Length : uint32; BytesRead : puint32; Callback : TIOCallback; CallbackData : pointer);
procedure WriteFileAsync(FileHandle : TFileHandle; Position : uint32; Buffer : puint8; Length : uint32; BytesWritten : puint32; Callback : TIOCallback; CallbackData : pointer);
procedure OpenFileAsync(Filename : pchar; OpenMode : TOpenMode; var OutHandle : TFileHandle; Error : PError; Callback : TIOCallback; CallbackData : pointer);

implementation

uses svc.vfs, driver.storage.vfs.items, driver.storage.vfs.cache, arch.x86.util, driver.storage.vfs.namespace, proc.mgr, core.util, memory.heap, core.strings, debug.tracer, io.syslog;

type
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
        BytesRead : uint32;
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
        UserCallback : TIOCallback;
        UserData     : pointer;
    end;
    PVFSSyncWaitCtx = ^TVFSSyncWaitCtx;





function PinVolumeHandle(fd : PFileDescriptor) : TError;
var flags : uint32;
begin
    flags := SaveAndDisableInterrupts;
    if ((fd^.Mount <> nil) and PVFSItem(fd^.Mount)^.Detaching) or
       not VolumeCanDispatch(fd^.Volume) then PinVolumeHandle := eDeviceRemoved
    else if not fd_begin_async(fd) then PinVolumeHandle := eInvalidHandle
    else PinVolumeHandle := eNone;
    RestoreInterrupts(flags);
end;

procedure PublishFileEvent(fd : PFileDescriptor; event : TVFSWatchEvent);
var path : pchar;
begin
    if fd^.Volume^.device = nil then begin
        DirCache_Invalidate(fd^.Volume, nil);
        exit;
    end;
    path := MakeAbsolutePathFrom(fd^.FileName, fd^.VFSDir);
    VFS_OnMutation(event, path, nil, fd^.Volume);
    kfree(void(path));
end;

function OpenVolumeFile(fd : PFileDescriptor; mode : TOpenMode) : TError;
var volume : PStorage_Volume;
    fs : PFilesystem;
    createFile, created : Boolean;
    status : TError;
begin
    volume := fd^.Volume;
    if not VolumeCanDispatch(volume) then exit(eDeviceRemoved);
    fs := volume^.filesystem;
    fd^.OpenMode := uint8(ord(mode));
    if (fs^.openFileResultCallback <> nil) or (fs^.openFileModeCallback <> nil) or (fs^.openFileCallback <> nil) then begin
        createFile := (mode = omCreate) or ((mode = omWrite) and (volume^.device <> nil));
        if fs^.openFileResultCallback <> nil then begin
            fd^.FSPrivate := fs^.openFileResultCallback(volume, fd^.Directory, fd^.FileName,
                createFile, fd^.DataSize, created, status);
            if created then PublishFileEvent(fd, weCreated);
            if status <> eNone then exit(status);
        end
        else if fs^.openFileModeCallback <> nil then
            fd^.FSPrivate := fs^.openFileModeCallback(volume, fd^.Directory, fd^.FileName, createFile, fd^.DataSize)
        else
            fd^.FSPrivate := fs^.openFileCallback(volume, fd^.Directory, fd^.FileName, fd^.DataSize);
        if fd^.FSPrivate = nil then begin
            if mode in [omCreate, omWrite] then exit(eInvalidFileName);
            exit(eFileDoesNotExist);
        end;
        fd^.FSCloseHook := Pointer(fs^.closeFileCallback);
    end else if mode in [omRead, omReadWrite] then begin
        if fs^.fileSizeCallback <> nil then
            fd^.DataSize := fs^.fileSizeCallback(volume, fd^.Directory, fd^.FileName)
        else if mode = omRead then exit(eFileDoesNotExist);
    end;
    OpenVolumeFile := eNone;
end;

{ Return the current process's FD table, or nil if no process is running. }


procedure vfs_write_complete(error : TError; userdata : pointer);
var
    ctx : PVFSWriteAsyncCtx;
begin
    ctx := PVFSWriteAsyncCtx(userdata);
    if ctx = nil then exit;

    if (ctx^.BytesWritten > 0) and (ctx^.FD <> nil) then begin
        if ctx^.Position + ctx^.BytesWritten > ctx^.FD^.DataSize then
            ctx^.FD^.DataSize := ctx^.Position + ctx^.BytesWritten;
        if error = eNone then PublishFileEvent(ctx^.FD, weModified);
    end;
    if ctx^.BytesWrittenPtr <> nil then
        ctx^.BytesWrittenPtr^ := ctx^.BytesWritten;

    if ctx^.FD <> nil then
        fd_end_async(ctx^.FD);
    if ctx^.UserCallback <> nil then
        ctx^.UserCallback(error, ctx^.UserData);
    kfree(void(ctx));
end;

procedure vfs_read_complete(error : TError; userdata : pointer);
var
    ctx : PVFSReadAsyncCtx;
begin
    ctx := PVFSReadAsyncCtx(userdata);
    if ctx = nil then exit;
    if ctx^.BytesReadPtr <> nil then ctx^.BytesReadPtr^ := ctx^.BytesRead;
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
    flags := SaveAndDisableInterrupts;
    ctx^.Error := error;
    puint32(@ctx^.Done)^ := 1;
    if ctx^.Process <> nil then begin
        if ctx^.PinsProcess then dec(ctx^.Process^.PendingStorageTransfers);
        if (ctx^.Process^.PendingMsg = smKill) and (ctx^.Process^.PendingStorageTransfers = 0) and
           (ctx^.Process^.CallbackReturnESP = 0) then
            ctx^.Process^.State := psFinished
        else if ctx^.Process^.State = psAwaiting then
            ctx^.Process^.State := psReady;
    end;
    RestoreInterrupts(flags);
end;

function OpenDeviceFile(filename : PChar; mode : TOpenMode;
                        fd : PFileDescriptor) : Boolean;
var
    path : PChar;
    obj : PVFSItem;
    device : PVFSDevice;
begin
    path := MakeAbsolutePath(filename);
    obj := GetItemFromPath(path);
    kfree(void(path));
    OpenDeviceFile := false;
    if (obj = nil) or (obj^.ItemType <> itDevice) or (obj^.Reference = nil) then exit;
    device := PVFSDevice(obj^.Reference);
    fd^.Volume := nil;
    fd^.Directory := nil;
    fd^.FileName := stringCopy(obj^.ItemName);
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

function OpenFile(Filename : pchar; OpenMode : TOpenMode; var handle : TFileHandle) : TError; overload;
var status : TError;
begin
    handle := OpenFile(Filename, OpenMode, @status);
    OpenFile := status;
end;

{ Reserve and resolve in the caller's namespace. The slot protects the mount
  during provider open and stays private until fd_finish_open publishes it. }
function PrepareOpen(filename : pchar; mode : TOpenMode; table : PFDTable;
                     var slot : uint32; var fd : PFileDescriptor) : TError;
begin
    slot := 0;
    fd := nil;
    if (filename = nil) or (filename[0] = #0) then exit(eInvalidPath);
    if table = nil then exit(eUnknown);
    slot := fd_reserve(table);
    if slot = 0 then exit(eTooManyOpenFiles);
    fd := @table^.Entries[slot - 1];
    if OpenDeviceFile(filename, mode, fd) then exit(eNone);
    if not ResolveItemPath(filename, @fd^.Volume, @fd^.Directory, @fd^.FileName, @fd^.Mount) then
        exit(eFileDoesNotExist);
    if (fd^.FileName = nil) or (fd^.FileName[0] = #0) then exit(eInvalidFileName);
    fd^.VFSDir := vfsParentDir(filename);
    PrepareOpen := eNone;
end;

function OpenFile(Filename : pchar; OpenMode : TOpenMode; Error : PError) : TFileHandle; overload;
var table : PFDTable;
    fd : PFileDescriptor;
    slot : uint32;
    status : TError;
begin
    OpenFile := 0;
    table := currentFDTable;
    status := PrepareOpen(Filename, OpenMode, table, slot, fd);
    if (status = eNone) and (fd^.Volume <> nil) then status := OpenVolumeFile(fd, OpenMode);
    if slot <> 0 then fd_finish_open(table, slot, status = eNone);
    if status = eNone then OpenFile := slot;
    if Error <> nil then Error^ := status;
end;

{ One blocking bridge for both directions. The async callback owns completion;
  check Done with interrupts masked before parking to avoid a lost wakeup. }
procedure StartRead(FileHandle : TFileHandle; Position : uint32; Buffer : puint8; Length : uint32; BytesRead : puint32; Callback : TIOCallback; CallbackData : pointer; queueFallback : boolean); forward;

procedure StartWrite(FileHandle : TFileHandle; Position : uint32; Buffer : puint8; Length : uint32; BytesWritten : puint32; Callback : TIOCallback; CallbackData : pointer; queueFallback : boolean); forward;

function TransferFileSync(FileHandle : TFileHandle; Position : uint32;
                          Buffer : puint8; Length : uint32; Writing : boolean; var transferred : uint32) : TError;
var
    flags : uint32; wait : TVFSSyncWaitCtx;
    fd : PFileDescriptor;
begin
    transferred := 0;
    memset(uint32(@wait), 0, sizeof(wait));
    wait.Error := eUnknown;
    wait.Process := CurrentProcess;
    fd := fd_get(currentFDTable, FileHandle);
    if (wait.Process <> nil) and (fd <> nil) and (fd^.Volume <> nil) and
       (fd^.Volume^.device <> nil) and (fd^.Volume^.filesystem <> nil) then begin
        wait.PinsProcess := (Writing and (fd^.Volume^.filesystem^.writeOffsetAsyncCallback <> nil)) or
            (not Writing and (fd^.Volume^.filesystem^.readOffsetAsyncCallback <> nil));
        if wait.PinsProcess then begin
            flags := SaveAndDisableInterrupts;
            inc(wait.Process^.PendingStorageTransfers);
            RestoreInterrupts(flags);
        end;
    end;
    if Writing then
        StartWrite(FileHandle, Position, Buffer, Length, @wait.BytesDone, @vfs_sync_complete, @wait, false)
    else
        StartRead(FileHandle, Position, Buffer, Length, @wait.BytesDone, @vfs_sync_complete, @wait, false);

    flags := SaveAndDisableInterrupts;
    if puint32(@wait.Done)^ = 0 then
        if wait.Process <> nil then wait.Process^.State := psAwaiting;
    RestoreInterrupts(flags);
    while puint32(@wait.Done)^ = 0 do asm hlt end;
    if (wait.Process <> nil) and (wait.Process^.PendingMsg = smKill) then proc.mgr.proc_exit(High(uint32));
    TransferFileSync := wait.Error;
    transferred := wait.BytesDone;
    if Writing and (wait.Error <> eNone) then begin
        io.syslog.log('VFS', 'Write failed: error='); io.syslog.writeint(ord(wait.Error));
        io.syslog.writestring(' bytes='); io.syslog.writeintln(wait.BytesDone);
    end;
end;

function WriteFile(FileHandle : TFileHandle; Position : uint32; Buffer : puint8; Length : uint32; var transferred : uint32) : TError; overload;
begin
    WriteFile := TransferFileSync(FileHandle, Position, Buffer, Length, true, transferred);
end;

function WriteFile(FileHandle : TFileHandle; Position : uint32; Buffer : puint8; Length : uint32) : uint32; overload;
var transferred : uint32;
begin
    TransferFileSync(FileHandle, Position, Buffer, Length, true, transferred);
    WriteFile := transferred;
end;

function ReadFile(FileHandle : TFileHandle; Position : uint32; Buffer : puint8; Length : uint32; var transferred : uint32) : TError; overload;
begin
    ReadFile := TransferFileSync(FileHandle, Position, Buffer, Length, false, transferred);
end;

function ReadFile(FileHandle : TFileHandle; Position : uint32; Buffer : puint8; Length : uint32) : uint32; overload;
var transferred : uint32;
begin
    TransferFileSync(FileHandle, Position, Buffer, Length, false, transferred);
    ReadFile := transferred;
end;

function CloseFile(FileHandle : TFileHandle) : TError;
begin
    CloseFile := fd_close_status(currentFDTable, FileHandle);
end;

function FileSize(Filename : pchar; error : PError) : uint32;
var
    fError  : TError;
    fHandle : TFileHandle;
    fd      : PFileDescriptor;
begin
    debug.tracer.push_trace('driver.storage.vfs.FileSize.enter');
    FileSize := 0;
    fHandle := OpenFile(Filename, omRead, @fError);
    if error <> nil then error^ := fError;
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
type
    PTransferJob = ^TTransferJob;
    TTransferJob = record
        Request : TVFSRequest;
        FD : PFileDescriptor;
        Buffer : puint8;
        Position, Length, Transferred : uint32;
        BytesOut : puint32;
        Writing : boolean;
    end;

function TransferAtOffset(fd : PFileDescriptor; writing : boolean; position : uint32;
    buffer : puint8; length : uint32) : uint32;
var volume : PStorage_Volume;
    count : uint32;
begin
    volume := fd^.Volume;
    if writing then begin
        count := volume^.filesystem^.writeOffsetCallback(volume, fd^.Directory, fd^.FileName,
            position, puint32(buffer), length, fd^.FSPrivate);
        if count > 0 then begin
            if position + count > fd^.DataSize then fd^.DataSize := position + count;
            PublishFileEvent(fd, weModified);
        end;
    end else
        count := volume^.filesystem^.readOffsetCallback(volume, fd^.Directory, fd^.FileName,
            position, puint32(buffer), length, fd^.FSPrivate);
    TransferAtOffset := count;
end;

function RunTransfer(request : PVFSRequest) : TError;
var job : PTransferJob;
begin
    job := PTransferJob(request);
    if not VolumeCanDispatch(job^.FD^.Volume) then exit(eDeviceRemoved);
    job^.Transferred := TransferAtOffset(job^.FD, job^.Writing, job^.Position, job^.Buffer, job^.Length);
    RunTransfer := eNone;
end;

procedure FinishTransfer(request : PVFSRequest; deliver : boolean);
var job : PTransferJob;
begin
    job := PTransferJob(request);
    fd_end_async(job^.FD);
    if deliver and (job^.BytesOut <> nil) then job^.BytesOut^ := job^.Transferred;
end;

{ Consumes the descriptor pin taken by the caller. }
procedure QueueTransfer(fd : PFileDescriptor; writing : boolean; position, length : uint32;
    buffer : puint8; bytesOut : puint32; callback : TIOCallback; data : pointer);
var job : PTransferJob;
    status : TError;
begin
    status := eOutOfMemory;
    job := PTransferJob(kalloc(sizeof(TTransferJob)));
    if job <> nil then begin
        job^.FD := fd;
        job^.Writing := writing;
        job^.Position := position;
        job^.Length := length;
        job^.Transferred := 0;
        job^.Buffer := buffer;
        job^.BytesOut := bytesOut;
        job^.Request.Run := @RunTransfer;
        job^.Request.Finish := @FinishTransfer;
        job^.Request.ErrorOut := nil;
        job^.Request.Callback := callback;
        job^.Request.Data := data;
        status := QueueIO(@job^.Request);
        if status = eNone then exit;
        kfree(void(job));
    end;
    fd_end_async(fd);
    if Assigned(callback) then callback(status, data);
end;

procedure StartWrite(FileHandle : TFileHandle; Position : uint32; Buffer : puint8; Length : uint32; BytesWritten : puint32; Callback : TIOCallback; CallbackData : pointer; queueFallback : boolean);
var
    fd       : PFileDescriptor;
    vol      : PStorage_Volume;
    status   : TError;
    padSize  : uint32;
    ctx      : PVFSWriteAsyncCtx;
begin
    debug.tracer.push_trace('driver.storage.vfs.WriteFileAsync.enter');
    if BytesWritten <> nil then BytesWritten^ := 0;

    fd := fd_get(currentFDTable, FileHandle);
    if fd = nil then begin
        if Callback <> nil then Callback(eInvalidHandle, CallbackData);
        exit;
    end;

    if (TOpenMode(fd^.OpenMode) <> omWrite) and (TOpenMode(fd^.OpenMode) <> omCreate) and (TOpenMode(fd^.OpenMode) <> omReadWrite) then begin
        if Callback <> nil then Callback(eReadOnly, CallbackData);
        exit;
    end;

    if Buffer = nil then begin
        if Callback <> nil then Callback(eInvalidArgument, CallbackData);
        exit;
    end;

    { Device dispatch: sync call + immediate callback }
    if fd^.DeviceOps <> nil then begin
        if PVFSDeviceOps(fd^.DeviceOps)^.Write <> nil then
            padSize := PVFSDeviceOps(fd^.DeviceOps)^.Write(fd^.DeviceData, Position, Buffer, Length)
        else begin
            if Callback <> nil then Callback(eNotSupported, CallbackData);
            exit;
        end;

        if BytesWritten <> nil then BytesWritten^ := padSize;
        if Callback <> nil then Callback(eNone, CallbackData);
        debug.tracer.push_trace('driver.storage.vfs.WriteFileAsync.exit');
        exit;
    end;

    vol := fd^.Volume;
    if (vol = nil) or (vol^.filesystem = nil) then begin
        if Callback <> nil then Callback(eInvalidArgument, CallbackData);
        exit;
    end;

    if vol^.filesystem^.writeOffsetAsyncCallback <> nil then begin
        status := PinVolumeHandle(fd);
        if status <> eNone then begin
            if Callback <> nil then Callback(status, CallbackData);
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
        status := PinVolumeHandle(fd);
        if status <> eNone then begin
            if Callback <> nil then Callback(status, CallbackData);
            exit;
        end;
        if queueFallback and (vol^.device <> nil) then begin
            QueueTransfer(fd, true, Position, Length, Buffer, BytesWritten, Callback, CallbackData);
            exit;
        end;
        padSize := TransferAtOffset(fd, true, Position, Buffer, Length);
        fd_end_async(fd);
        if BytesWritten <> nil then BytesWritten^ := padSize;
        if Callback <> nil then Callback(eNone, CallbackData);
    end else begin
        if Callback <> nil then Callback(eNotSupported, CallbackData);
    end;

    debug.tracer.push_trace('driver.storage.vfs.WriteFileAsync.exit');
end;

type
    POpenJob = ^TOpenJob;
    TOpenJob = record
        Request : TVFSRequest;
        FD : PFileDescriptor;
        Slot : TFileHandle;
        Mode : TOpenMode;
        HandleOut : ^TFileHandle;
    end;

function RunOpen(request : PVFSRequest) : TError;
var job : POpenJob;
begin
    job := POpenJob(request);
    RunOpen := OpenVolumeFile(job^.FD, job^.Mode);
end;

procedure FinishOpen(request : PVFSRequest; deliver : boolean);
var job : POpenJob;
    success : boolean;
begin
    job := POpenJob(request);
    success := deliver and (request^.Status = eNone);
    fd_finish_open(PFDTable(request^.Owner^.FDTable), job^.Slot, success);
    if success then job^.HandleOut^ := job^.Slot;
end;

procedure OpenFileAsync(Filename : pchar; OpenMode : TOpenMode; var OutHandle : TFileHandle; Error : PError; Callback : TIOCallback; CallbackData : pointer);
var table : PFDTable;
    slot : uint32;
    fd : PFileDescriptor;
    job : POpenJob;
    status : TError;
begin
    OutHandle := 0;
    table := currentFDTable;
    status := PrepareOpen(Filename, OpenMode, table, slot, fd);
    if (status = eNone) and (fd^.Volume <> nil) then begin
        if fd^.Volume^.device = nil then status := OpenVolumeFile(fd, OpenMode)
        else begin
            job := POpenJob(kalloc(sizeof(TOpenJob)));
            if job = nil then status := eOutOfMemory
            else begin
                job^.FD := fd;
                job^.Slot := slot;
                job^.Mode := OpenMode;
                job^.HandleOut := @OutHandle;
                job^.Request.Run := @RunOpen;
                job^.Request.Finish := @FinishOpen;
                job^.Request.ErrorOut := Error;
                job^.Request.Callback := Callback;
                job^.Request.Data := CallbackData;
                status := QueueIO(@job^.Request);
                if status = eNone then exit;
                kfree(void(job));
            end;
        end;
    end;
    if slot <> 0 then fd_finish_open(table, slot, status = eNone);
    if status = eNone then OutHandle := slot;
    if Error <> nil then Error^ := status;
    if Assigned(Callback) then Callback(status, CallbackData);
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

function FileSizeFromHandle(Handle : TFileHandle; var size : uint32) : TError; overload;
var fd : PFileDescriptor;
    status : TError;
begin
    size := 0;
    fd := fd_get(currentFDTable, Handle);
    if fd = nil then exit(eInvalidHandle);
    if fd^.DeviceOps <> nil then begin
        if PVFSDeviceOps(fd^.DeviceOps)^.Size = nil then exit(eNotSupported);
        if not fd_begin_async(fd) then exit(eInvalidHandle);
        size := PVFSDeviceOps(fd^.DeviceOps)^.Size(fd^.DeviceData);
    end else begin
        status := PinVolumeHandle(fd);
        if status <> eNone then exit(status);
        RefreshHandleSize(fd);
        size := fd^.DataSize;
    end;
    fd_end_async(fd);
    FileSizeFromHandle := eNone;
end;

function FileSizeFromHandle(Handle : TFileHandle) : uint32; overload;
var size : uint32;
begin
    FileSizeFromHandle(Handle, size);
    FileSizeFromHandle := size;
end;

{ ===================== Async Read ========================================== }

procedure StartRead(FileHandle : TFileHandle; Position : uint32; Buffer : puint8; Length : uint32; BytesRead : puint32; Callback : TIOCallback; CallbackData : pointer; queueFallback : boolean);
var
    fd       : PFileDescriptor;
    status   : TError;
    copyLen  : uint32;
    ctx      : PVFSReadAsyncCtx;
begin
    debug.tracer.push_trace('driver.storage.vfs.ReadFileAsync.enter');
    if BytesRead <> nil then BytesRead^ := 0;

    fd := fd_get(currentFDTable, FileHandle);
    if fd = nil then begin
        if BytesRead <> nil then BytesRead^ := 0;
        if Callback <> nil then Callback(eInvalidHandle, CallbackData);
        exit;
    end;

    if TOpenMode(fd^.OpenMode) in [omCreate, omWrite] then begin
        if Callback <> nil then Callback(eWriteOnly, CallbackData);
        exit;
    end;

    if Buffer = nil then begin
        if BytesRead <> nil then BytesRead^ := 0;
        if Callback <> nil then Callback(eInvalidArgument, CallbackData);
        exit;
    end;

    { Device dispatch: sync call + immediate callback }
    if fd^.DeviceOps <> nil then begin
        if PVFSDeviceOps(fd^.DeviceOps)^.Read <> nil then begin
            copyLen := PVFSDeviceOps(fd^.DeviceOps)^.Read(fd^.DeviceData, Position, Buffer, Length);
            if BytesRead <> nil then BytesRead^ := copyLen;
        end else begin
            if Callback <> nil then Callback(eNotSupported, CallbackData);
            exit;
        end;
        if Callback <> nil then Callback(eNone, CallbackData);
        debug.tracer.push_trace('driver.storage.vfs.ReadFileAsync.exit');
        exit;
    end;

    { On-demand read via readOffsetCallback }
    if (fd^.Volume = nil) or (fd^.Volume^.filesystem = nil)
       or ((fd^.Volume^.filesystem^.readOffsetAsyncCallback = nil)
           and (fd^.Volume^.filesystem^.readOffsetCallback = nil)) then begin
        if BytesRead <> nil then BytesRead^ := 0;
        if Callback <> nil then Callback(eNotSupported, CallbackData);
        exit;
    end;

    status := PinVolumeHandle(fd);
    if status <> eNone then begin
        if BytesRead <> nil then BytesRead^ := 0;
        if Callback <> nil then Callback(status, CallbackData);
        exit;
    end;
    if (fd^.Volume^.device = nil) and (fd^.FSPrivate <> nil) and
       Assigned(fd^.Volume^.filesystem^.queryChangeCallback) then begin
        { The endpoint owns its live readable length and bounds the transfer
          using the context acquired at open. A path size lookup can reopen it. }
        copyLen := Length;
    end else begin
        RefreshHandleSize(fd);
        copyLen := 0;
        if Position < fd^.DataSize then begin
            copyLen := fd^.DataSize - Position;
            if Length < copyLen then copyLen := Length;
        end;
    end;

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
            Position, puint32(Buffer), copyLen, fd^.FSPrivate, @ctx^.BytesRead,
            @vfs_read_complete, ctx);
    end else begin
        if queueFallback and (copyLen > 0) and (fd^.Volume^.device <> nil) then begin
            QueueTransfer(fd, false, Position, copyLen, Buffer, BytesRead, Callback, CallbackData);
            exit;
        end;
        if copyLen > 0 then
            copyLen := TransferAtOffset(fd, false, Position, Buffer, copyLen);
        fd_end_async(fd);

        if BytesRead <> nil then BytesRead^ := copyLen;
        if Callback <> nil then Callback(eNone, CallbackData);
    end;
    debug.tracer.push_trace('driver.storage.vfs.ReadFileAsync.exit');
end;

procedure ReadFileAsync(FileHandle : TFileHandle; Position : uint32; Buffer : puint8; Length : uint32; BytesRead : puint32; Callback : TIOCallback; CallbackData : pointer);
begin
    StartRead(FileHandle, Position, Buffer, Length, BytesRead, Callback, CallbackData, true);
end;

procedure WriteFileAsync(FileHandle : TFileHandle; Position : uint32; Buffer : puint8; Length : uint32; BytesWritten : puint32; Callback : TIOCallback; CallbackData : pointer);
begin
    StartWrite(FileHandle, Position, Buffer, Length, BytesWritten, Callback, CallbackData, true);
end;

end.
