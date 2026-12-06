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

unit driver.storage.vfs.commands;

interface

procedure RegisterCommands;

implementation

uses driver.storage.vfs.types, driver.storage.vfs, driver.storage.vfs.namespace, driver.storage.vfs.directory, driver.storage.vol.mgr, driver.storage.fs.mgr, driver.storage.types, io.stdio, core.ds.hashmap, core.ds.lists, core.strings, core.util, memory.heap, io.syslog, debug.tracer;

var PushPopDirectory : PLinkedListBase;

procedure VFS_COMMAND_PUSHD(params : PParamList; stdin_buf, stdout_buf, stderr_buf: POutBuf);
var
    Output : pchar;
    WD     : pchar;

begin
    WD:= GetWorkingDirectory;
    if WD = nil then exit;
    STRLL_Add(PushPopDirectory, WD);
    Output:= StringConcat(WD, ' saved to stack.');
    io.stdio.bufWriteStrLn(stdout_buf, Output);
    kfree(void(Output));
end;

procedure VFS_COMMAND_POPD(params : PParamList; stdin_buf, stdout_buf, stderr_buf: POutBuf);
var
    Output : pchar;
    WD     : pchar;

begin
    if STRLL_Size(PushPopDirectory) > 0 then begin
        WD:= STRLL_Get(PushPopDirectory, STRLL_Size(PushPopDirectory)-1);
        if ChangeDirectory(WD) = pvDirectory then begin
            Output:= StringConcat(WD, ' popped from the stack.');
            io.stdio.bufWriteStrLn(stdout_buf, Output);
            kfree(void(Output));
        end else begin
            Output:= StringConcat(WD, ' popped, but was invalid!');
            io.stdio.bufWriteStrLn(stdout_buf, Output);
            kfree(void(Output));
        end;
        STRLL_Delete(PushPopDirectory, STRLL_Size(PushPopDirectory)-1);
    end else begin
        io.stdio.bufWriteStrLn(stdout_buf, 'No working directory in the stack!');
    end;
end;

procedure VFS_COMMAND_LS(params : PParamList; stdin_buf, stdout_buf, stderr_buf: POutBuf);
var
    Map      : PHashMap;
    Item     : PHashItem;
    obj      : PVFSItem;
    i        : uint32;
    wd       : pchar;
    sizeStr  : pchar;
    line     : pchar;
    tmp      : pchar;

begin
    debug.tracer.push_trace('driver.storage.vfs.VFS_COMMAND_LS.enter');
    wd := GetWorkingDirectory;
    Map := GetDirectoryListing(wd);
    kfree(void(wd));
    if Map <> nil then begin
        for i:=0 to Map^.Size-1 do begin
            Item:= Map^.Table[i];
            while Item <> nil do begin
                obj:= PVFSItem(Item^.Data);
                case obj^.ItemType of
                    itVirtualDirectory,
                    itDirectory,
                    itMount,
                    itDrive: begin
                        line := stringConcat(' <DIR>   ', Item^.Key);
                        io.stdio.bufWriteStrLn(stdout_buf, line);
                        kfree(void(line));
                    end;
                    itDevice: begin
                        line := stringConcat(' <DEV>   ', Item^.Key);
                        io.stdio.bufWriteStrLn(stdout_buf, line);
                        kfree(void(line));
                    end;
                    itVirtualFile: begin
                        line := stringConcat(' <VFL>   ', Item^.Key);
                        io.stdio.bufWriteStrLn(stdout_buf, line);
                        kfree(void(line));
                    end;
                    itSymlink: begin
                        tmp := stringConcat(' <LNK>   ', Item^.Key);
                        line := stringConcat(tmp, ' -> ');
                        kfree(void(tmp));
                        if obj^.Reference <> nil then begin
                            tmp := stringConcat(line, pchar(obj^.Reference));
                            kfree(void(line));
                            line := tmp;
                        end;
                        io.stdio.bufWriteStrLn(stdout_buf, line);
                        kfree(void(line));
                    end;
                else begin
                        sizeStr := intToString(obj^.FileSize);
                        tmp := stringConcat(' ', sizeStr);
                        kfree(void(sizeStr));
                        line := stringConcat(tmp, '  ');
                        kfree(void(tmp));
                        tmp := stringConcat(line, Item^.Key);
                        kfree(void(line));
                        io.stdio.bufWriteStrLn(stdout_buf, tmp);
                        kfree(void(tmp));
                    end;
                end;
                Item:= Item^.Next;
            end;
        end;
        { All maps returned by GetDirectoryListing are now caller-owned snapshots }
        FreeDirectoryListing(Map);
    end else begin
        io.stdio.bufWriteStrLn(stdout_buf, 'An internal error occured!');
    end;
    debug.tracer.push_trace('driver.storage.vfs.VFS_COMMAND_LS.exit');
end;

procedure VFS_COMMAND_CD(params : PParamList; stdin_buf, stdout_buf, stderr_buf: POutBuf);
var
    Path : pchar;
    Temp1, Temp2 : pchar;
    Result : TIsPathValid;
    i : uint32;

begin
    debug.tracer.push_trace('driver.storage.vfs.VFS_COMMAND_CD.enter');
    if ParamCount(Params) > 0 then begin
        for i:=0 to ParamCount(Params)-1 do begin
            if i = 0 then begin
                Temp1:= StringCopy(GetParam(i, params));
                Path:= StringCopy(Temp1);
                kfree(void(Temp1));
            end else begin
                Temp1:= StringConcat(' ', GetParam(i, Params));
                Temp2:= StringConcat(Path, Temp1);
                kfree(void(Temp1));
                kfree(void(Path));
                Path:= Temp2;
            end;
        end;
        Result:= ChangeDirectory(Path);
        case Result of
            pvInvalid:begin
                io.stdio.bufWriteStr(stdout_buf, '"');
                io.stdio.bufWriteStr(stdout_buf, Path);
                io.stdio.bufWriteStrLn(stdout_buf, '" is not a valid path.');
            end;
            pvFile:begin
                io.stdio.bufWriteStr(stdout_buf, '"');
                io.stdio.bufWriteStr(stdout_buf, Path);
                io.stdio.bufWriteStrLn(stdout_buf, '" is not a directory.');
            end;
        end;
        kfree(void(Path));
    end;
    debug.tracer.push_trace('driver.storage.vfs.VFS_COMMAND_CD.exit');
end;

{ MKDIR command: delegates to CreateDirectory public API }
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

{ RM command: deletes file items }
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
    errCode := DeleteItem(Path, itFile, nil);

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

{ RMDIR command: deletes directory items }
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
    errCode := DeleteItem(Path, itDirectory, nil);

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
    path    : pchar;
    obj     : PVFSItem;
    parentObj : PVFSItem;
    ht      : PHashMap;

begin
    debug.tracer.push_trace('driver.storage.vfs.VFS_COMMAND_UMOUNT.enter');
    if ParamCount(params) < 1 then begin
        io.stdio.bufWriteStrLn(stdout_buf, 'Usage: UMOUNT <path>');
        debug.tracer.push_trace('driver.storage.vfs.VFS_COMMAND_UMOUNT.exit');
        exit;
    end;

    path := StringCopy(GetParam(0, params));

    obj := GetItemFromPath(path);
    if obj = nil then begin
        io.stdio.bufWriteStr(stdout_buf, 'Path not found: ');
        io.stdio.bufWriteStrLn(stdout_buf, path);
        kfree(void(path));
        debug.tracer.push_trace('driver.storage.vfs.VFS_COMMAND_UMOUNT.exit');
        exit;
    end;

    if obj^.ItemType <> itDrive then begin
        io.stdio.bufWriteStrLn(stdout_buf, 'Path is not a mount point.');
        kfree(void(path));
        debug.tracer.push_trace('driver.storage.vfs.VFS_COMMAND_UMOUNT.exit');
        exit;
    end;

    { Remove from parent core.ds.hashmap (freeItem=false so we control freeing) }
    parentObj := obj^.Parent;
    if parentObj <> nil then begin
        ht := PHashMap(parentObj^.Reference);
        core.ds.hashmap.delete(ht, obj^.ItemName, false);
    end;

    { Free the object }
    kfree(void(obj^.ItemName));
    kfree(void(obj));

    io.stdio.bufWriteStr(stdout_buf, 'Unmounted ');
    io.stdio.bufWriteStrLn(stdout_buf, path);

    kfree(void(path));
    debug.tracer.push_trace('driver.storage.vfs.VFS_COMMAND_UMOUNT.exit');
end;

procedure RegisterCommands;
begin
    PushPopDirectory := STRLL_New;
    io.stdio.registerCommand('LS',      @VFS_COMMAND_LS,    'List directory contents.');
    io.stdio.registerCommand('CD',      @VFS_COMMAND_CD,    'Set working directory.');
    io.stdio.registerCommand('PUSHD',   @VFS_COMMAND_PUSHD, 'Push the working directory.');
    io.stdio.registerCommand('POPD',    @VFS_COMMAND_POPD,  'Pop the working directory.');
    io.stdio.registerCommand('MKDIR',   @VFS_COMMAND_MKDIR, 'Create a directory.');
    io.stdio.registerCommand('RM',      @VFS_COMMAND_RM,    'Delete a file.');
    io.stdio.registerCommand('RMDIR',   @VFS_COMMAND_RMDIR, 'Delete a directory.');
    io.stdio.registerCommand('MOUNT',   @VFS_COMMAND_MOUNT, 'Mount a volume at a path.');
    io.stdio.registerCommand('UMOUNT',  @VFS_COMMAND_UMOUNT,'Unmount a mounted path.');
end;

end.
