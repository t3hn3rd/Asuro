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

unit driver.storage.vfs.items;

interface

uses driver.storage.types, driver.storage.vfs.types;

function DeleteItem(Path : pchar; Kind : TVFSItemType; Error : PError) : TError;
procedure DeleteItemAsync(Path : pchar; Kind : TVFSItemType; Error : PError; Callback : TIOCallback; CallbackData : pointer);
function RenameItem(OldPath : pchar; NewName : pchar; Error : PError) : TError;
procedure VFS_OnMutation(event : TVFSWatchEvent; path, previousPath : pchar; vol : PStorage_Volume);

implementation

uses driver.storage.vfs.namespace, driver.storage.vfs.cache, driver.storage.vfs.watch,
    core.util, core.strings, memory.heap, proc.types, proc.mgr, debug.tracer;

procedure VFS_OnMutation(event : TVFSWatchEvent; path, previousPath : pchar; vol : PStorage_Volume);
var absolute, normalized : pchar;
begin
    DirCache_Invalidate(vol, nil);
    absolute := MakeAbsolutePath(path);
    normalized := evaluatePath(absolute);
    Publish(event, normalized, previousPath, vol);
    kfree(void(normalized));
    kfree(void(absolute));
end;


{ File and directory mutations }
function DeleteByKind(Path : pchar; Kind : TVFSItemType) : TError;
var
    vol : PStorage_Volume;
    dir, name, fullPath, prefix : pchar;
    status : uint32;
    supported : boolean;
begin
    DeleteByKind := eInvalidArgument;
    if (Path = nil) or not (Kind in [itFile, itDirectory]) then exit;
    DeleteByKind := eInvalidPath;
    if not ResolveItemPath(Path, PPStorage_Volume(@vol), PPChar(@dir), PPChar(@name), nil) then exit;

    supported := false;
    if vol^.filesystem <> nil then begin
        if Kind = itDirectory then supported := vol^.filesystem^.deleteDirCallback <> nil
        else supported := vol^.filesystem^.deleteFileCallback <> nil;
    end;
    DeleteByKind := eNotSupported;
    if supported then begin
        if (dir <> nil) and (stringSize(dir) > 0) then begin
            prefix := stringConcat(dir, '/');
            fullPath := stringConcat(prefix, name);
            kfree(void(prefix));
        end else fullPath := stringCopy(name);
        DeleteByKind := eOutOfMemory;
        if fullPath <> nil then begin
            status := 0;
            if Kind = itDirectory then vol^.filesystem^.deleteDirCallback(vol, fullPath, @status)
            else vol^.filesystem^.deleteFileCallback(vol, fullPath, @status);
            DeleteByKind := TError(status);
            if TError(status) = eNone then
                VFS_OnMutation(weDeleted, Path, nil, vol);
            kfree(void(fullPath));
        end;
    end;
    kfree(void(dir));
    kfree(void(name));
end;

function DeleteItem(Path : pchar; Kind : TVFSItemType; Error : PError) : TError;
begin
    DeleteItem := DeleteByKind(Path, Kind);
    if Error <> nil then Error^ := DeleteItem;
end;

function RenameItem(OldPath : pchar; NewName : pchar; Error : PError) : TError;
var
    vol      : PStorage_Volume;
    dir      : pchar;
    fname    : pchar;
    fullPath : pchar;
    tmpPath  : pchar;
    status   : puint32;
    errCode  : TError;
    fnameOld : pchar;
begin
    debug.tracer.push_trace('driver.storage.vfs.RenameItem.enter');
    RenameItem := eUnknown;
    if Error <> nil then Error^ := eUnknown;

    if (OldPath = nil) or (NewName = nil) then begin
        RenameItem := eInvalidArgument;
        if Error <> nil then Error^ := eInvalidArgument;
        debug.tracer.push_trace('driver.storage.vfs.RenameItem.exit');
        exit;
    end;

    if not ResolveItemPath(OldPath, PPStorage_Volume(@vol), PPChar(@dir), PPChar(@fname), nil) then begin
        RenameItem := eInvalidPath;
        if Error <> nil then Error^ := eInvalidPath;
        debug.tracer.push_trace('driver.storage.vfs.RenameItem.exit');
        exit;
    end;

    if (vol^.filesystem = nil) or (vol^.filesystem^.renameItemCallback = nil) then begin
        RenameItem := eNotSupported;
        if Error <> nil then Error^ := eNotSupported;
        kfree(void(dir));
        kfree(void(fname));
        debug.tracer.push_trace('driver.storage.vfs.RenameItem.exit');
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

    vol^.filesystem^.renameItemCallback(vol, fullPath, NewName, status);
    errCode := TError(status^);

    RenameItem := errCode;
    if Error <> nil then Error^ := errCode;

    { Fire watch notification on success }
    if errCode = eNone then begin
        tmpPath := vfsParentDir(OldPath);
        dir := MakeAbsolutePathFrom(NewName, tmpPath);
        kfree(void(tmpPath));
        tmpPath := MakeAbsolutePath(OldPath);
        fnameOld := evaluatePath(tmpPath);
        kfree(void(tmpPath));
        VFS_OnMutation(weRenamed, dir, fnameOld, vol);
        kfree(void(dir));
        kfree(void(fnameOld));
    end;

    kfree(puint32(status));
    kfree(void(fullPath));
    kfree(void(fname));
    debug.tracer.push_trace('driver.storage.vfs.RenameItem.exit');
end;


type
    TVFSPathAsyncCtx = record
        Path         : pchar;
        ErrorPtr     : PError;
        Kind         : TVFSItemType;
        UserCallback : TIOCallback;
        UserData     : pointer;
    end;
    PVFSPathAsyncCtx = ^TVFSPathAsyncCtx;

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

    err := DeleteItem(ctx^.Path, ctx^.Kind, ctx^.ErrorPtr);

    if ctx^.UserCallback <> nil then
        ctx^.UserCallback(err, ctx^.UserData);
    if ctx^.Path <> nil then
        kfree(void(ctx^.Path));
    kfree(void(ctx));
    proc.mgr.proc_exit(0);
end;
procedure CompletePathOperation(Error : PError; ResultCode : TError;
                                Callback : TIOCallback; CallbackData : pointer);
begin
    if Error <> nil then Error^ := ResultCode;
    if Callback <> nil then Callback(ResultCode, CallbackData);
end;

procedure DeleteItemAsync(Path : pchar; Kind : TVFSItemType; Error : PError; Callback : TIOCallback; CallbackData : pointer);
var
    ctx : PVFSPathAsyncCtx;
    worker : proc.types.PProcessContext;
begin
    if Error <> nil then Error^ := eUnknown;
    if (Path = nil) or not (Kind in [itFile, itDirectory]) then begin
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
    ctx^.Kind := Kind;
    ctx^.UserCallback := Callback;
    ctx^.UserData := CallbackData;
    worker := proc.mgr.create('vfs.delete', @vfs_pathop_worker, void(ctx), 1);
    { A published worker owns ctx and may already have freed it. }
    if worker = nil then begin
        kfree(void(ctx^.Path));
        kfree(void(ctx));
        CompletePathOperation(Error, eOutOfMemory, Callback, CallbackData);
    end;
end;

end.
