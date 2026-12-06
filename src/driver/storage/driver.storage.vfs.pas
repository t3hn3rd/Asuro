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

uses driver.storage.vfs.types, driver.storage.types, core.ds.hashmap;

{ File handles and I/O }
function OpenFile(Filename : pchar; OpenMode : TOpenMode; var handle : TFileHandle) : TError; overload;
function OpenFile(Filename : pchar; OpenMode : TOpenMode; Error : PError) : TFileHandle; overload;
function WriteFile(FileHandle : TFileHandle; Position : uint32; Buffer : puint8; Length : uint32; var transferred : uint32) : TError; overload;
function WriteFile(FileHandle : TFileHandle; Position : uint32; Buffer : puint8; Length : uint32) : uint32; overload;
function ReadFile(FileHandle : TFileHandle; Position : uint32; Buffer : puint8; Length : uint32; var transferred : uint32) : TError; overload;
function ReadFile(FileHandle : TFileHandle; Position : uint32; Buffer : puint8; Length : uint32) : uint32; overload;
function CloseFile(Filehandle : TFileHandle) : TError;
procedure WriteFileAsync(FileHandle : TFileHandle; Position : uint32; Buffer : puint8; Length : uint32; BytesWritten : puint32; Callback : TIOCallback; CallbackData : pointer);
procedure ReadFileAsync(FileHandle : TFileHandle; Position : uint32; Buffer : puint8; Length : uint32; BytesRead : puint32; Callback : TIOCallback; CallbackData : pointer);
procedure OpenFileAsync(Filename : pchar; OpenMode : TOpenMode; var OutHandle : TFileHandle; Error : PError; Callback : TIOCallback; CallbackData : pointer);
function FileSize(Filename : pchar; error : PError) : uint32;
function FileSizeFromHandle(Handle : TFileHandle; var size : uint32) : TError; overload;
function FileSizeFromHandle(Handle : TFileHandle) : uint32; overload;

{ Current directory and path resolution }
function PathValid(Path : pchar) : TIsPathValid;
function ChangeDirectory(Path : pchar) : TIsPathValid;
function GetWorkingDirectory : pchar;
function MakeAbsolutePathFrom(Path : pchar; BaseDir : pchar) : pchar;
function ResolvePathFrom(Path : pchar; BaseDir : pchar) : TIsPathValid;
function ChangeDirectoryFrom(Path : pchar; BaseDir : pchar; var NewDir : pchar) : TIsPathValid;
function MakeAbsolutePath(Path : PChar) : pchar;

{ Directory listings and namespace changes }
function GetDirectoryListingFrom(Path : pchar; BaseDir : pchar) : PHashMap;
procedure FreeDirectoryListing(map : PHashMap);
procedure DeleteItemAsync(Path : pchar; Kind : TVFSItemType; Error : PError; Callback : TIOCallback; CallbackData : pointer);
procedure GetDirectoryListingAsync(Path : pchar; ResultMap : PPHashMap; Callback : TIOCallback; CallbackData : pointer);
function DeleteItem(Path : pchar; Kind : TVFSItemType; Error : PError) : TError;
function CreateDirectory(Path : pchar; Error : PError) : TError;
function RenameItem(OldPath : pchar; NewName : pchar; Error : PError) : TError;
function CreateSymlink(LinkPath : pchar; TargetPath : pchar) : TError;

{ Watches and change waits }
function WatchDirectory(path : PChar; scope : TChangeScope; var handle : TWatchHandle; var revision : uint64) : TError; overload;
function AwaitChanges(var watches : array of TChangeWatch; deadlineTicks : uint64;
                      var selected : sint32) : TError;
function GetChangeRevision(handle : TFileHandle; scope : TChangeScope; var revision : uint64) : TError;
function AwaitChange(handle : TFileHandle; scope : TChangeScope; var revision : uint64;
                     deadlineTicks : uint64) : TError;
function GetDirectoryRevision(path : pchar; scope : TChangeScope; var revision : uint64) : TError;
function ChangeDeadlineAfter(milliseconds : uint32) : uint64;
procedure NotifyChange(source : Pointer);
function WatchDirectory(Path : pchar; Callback : TVFSWatchCallback; CallbackData : pointer) : TWatchHandle; overload;
function WatchDirectory(Path : pchar; Callback : TVFSWatchCallback; CallbackData : pointer; scope : TChangeScope) : TWatchHandle; overload;
function WatchDirectory(path : pchar; scope : TChangeScope; callback : TVFSWatchCallback;
                        callbackData : pointer; var handle : TWatchHandle) : TError; overload;
function UnwatchDirectory(WatchID : TWatchHandle) : TError;

{ Devices, mounts and initialization }
function RegisterDevice(Path : pchar; Ops : PVFSDeviceOps; DevData : pointer) : TError;
function VolumeHasOpenHandles(vol : PStorage_Volume) : boolean;
function InvalidateVolume(vol : PStorage_Volume) : boolean;
function InvalidateMountedVolume(vol : PStorage_Volume; mountPath : PChar) : boolean;
function newVirtualDirectory(Path : pchar) : TError;
procedure RemoveVirtualTree(Path : pchar);
function mountVolume(mountPath : pchar; volume : PStorage_Volume) : TRegError;
function mountDefaultVolume(volume : PStorage_Volume) : TError;
procedure auto_mount_volumes();
procedure init();

implementation

uses driver.storage.vfs.items, boot.mgr, driver.storage.vfs.cache, driver.storage.vfs.files, driver.storage.vfs.directory, driver.storage.vfs.namespace,
    driver.storage.vfs.watch, driver.storage.vfs.commands, driver.storage.vfs.mounts, driver.storage.fdtable,
    core.util, debug.tracer;

function newVirtualDirectory(Path : pchar) : TError;
begin
    newVirtualDirectory := driver.storage.vfs.namespace.newVirtualDirectory(Path);
end;

procedure RemoveVirtualTree(Path : pchar);
begin
    driver.storage.vfs.namespace.RemoveVirtualTree(Path);
end;

function mountVolume(mountPath : pchar; volume : PStorage_Volume) : TRegError;
begin
    mountVolume := driver.storage.vfs.namespace.mountVolume(mountPath, volume);
end;

function mountDefaultVolume(volume : PStorage_Volume) : TError;
begin
    mountDefaultVolume := driver.storage.vfs.namespace.mountDefaultVolume(volume);
end;

function VolumeHasOpenHandles(vol : PStorage_Volume) : boolean;
begin
    VolumeHasOpenHandles := driver.storage.vfs.namespace.VolumeHasOpenHandles(vol);
end;

function InvalidateMountedVolume(vol : PStorage_Volume; mountPath : PChar) : boolean;
begin
    InvalidateMountedVolume := driver.storage.vfs.namespace.InvalidateMountedVolume(vol, mountPath);
end;

function InvalidateVolume(vol : PStorage_Volume) : boolean;
begin
    InvalidateVolume := driver.storage.vfs.namespace.InvalidateVolume(vol);
end;

function MakeAbsolutePath(Path : PChar) : pchar;
begin
    MakeAbsolutePath := driver.storage.vfs.namespace.MakeAbsolutePath(Path);
end;

function WatchDirectory(path : PChar; scope : TChangeScope; var handle : TWatchHandle; var revision : uint64) : TError; overload;
begin
    WatchDirectory := DirectoryRevision(path, scope, true, handle, revision);
end;

function GetDirectoryRevision(path : pchar; scope : TChangeScope; var revision : uint64) : TError;
var handle : TWatchHandle;
begin
    GetDirectoryRevision := DirectoryRevision(path, scope, false, handle, revision);
end;

function ChangeDeadlineAfter(milliseconds : uint32) : uint64;
begin
    ChangeDeadlineAfter := driver.storage.vfs.watch.ChangeDeadlineAfter(milliseconds);
end;

procedure NotifyChange(source : Pointer);
begin
    driver.storage.vfs.watch.NotifyChange(source);
end;

function GetChangeRevision(handle : TFileHandle; scope : TChangeScope; var revision : uint64) : TError;
begin
    GetChangeRevision := driver.storage.vfs.watch.GetChangeRevision(currentFDTable, handle, scope, revision);
end;

function AwaitChanges(var watches : array of TChangeWatch; deadlineTicks : uint64; var selected : sint32) : TError;
begin
    AwaitChanges := driver.storage.vfs.watch.AwaitChanges(currentFDTable, watches, deadlineTicks, selected);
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

function OpenFile(Filename : pchar; OpenMode : TOpenMode; var handle : TFileHandle) : TError; overload;
var status : TError;
begin
    handle := OpenFile(Filename, OpenMode, @status);
    OpenFile := status;
end;

function OpenFile(Filename : pchar; OpenMode : TOpenMode; Error : PError) : TFileHandle; overload;
begin
    OpenFile := driver.storage.vfs.files.OpenFile(Filename, OpenMode, Error);
end;

function CloseFile(Filehandle : TFileHandle) : TError;
begin
    CloseFile := driver.storage.vfs.files.CloseFile(Filehandle);
end;

function WriteFile(FileHandle : TFileHandle; Position : uint32; Buffer : puint8; Length : uint32; var transferred : uint32) : TError; overload;
begin
    WriteFile := driver.storage.vfs.files.WriteFile(FileHandle, Position, Buffer, Length, transferred);
end;

function WriteFile(FileHandle : TFileHandle; Position : uint32; Buffer : puint8; Length : uint32) : uint32; overload;
begin
    WriteFile := driver.storage.vfs.files.WriteFile(FileHandle, Position, Buffer, Length);
end;

function ReadFile(FileHandle : TFileHandle; Position : uint32; Buffer : puint8; Length : uint32; var transferred : uint32) : TError; overload;
begin
    ReadFile := driver.storage.vfs.files.ReadFile(FileHandle, Position, Buffer, Length, transferred);
end;

function ReadFile(FileHandle : TFileHandle; Position : uint32; Buffer : puint8; Length : uint32) : uint32; overload;
begin
    ReadFile := driver.storage.vfs.files.ReadFile(FileHandle, Position, Buffer, Length);
end;

function FileSize(Filename : pchar; error : PError) : uint32;
begin
    FileSize := driver.storage.vfs.files.FileSize(Filename, error);
end;

function FileSizeFromHandle(Handle : TFileHandle; var size : uint32) : TError; overload;
begin
    FileSizeFromHandle := driver.storage.vfs.files.FileSizeFromHandle(Handle, size);
end;

function FileSizeFromHandle(Handle : TFileHandle) : uint32; overload;
begin
    FileSizeFromHandle := driver.storage.vfs.files.FileSizeFromHandle(Handle);
end;

procedure ReadFileAsync(FileHandle : TFileHandle; Position : uint32; Buffer : puint8; Length : uint32; BytesRead : puint32; Callback : TIOCallback; CallbackData : pointer);
begin
    driver.storage.vfs.files.ReadFileAsync(FileHandle, Position, Buffer, Length, BytesRead, Callback, CallbackData);
end;

procedure WriteFileAsync(FileHandle : TFileHandle; Position : uint32; Buffer : puint8; Length : uint32; BytesWritten : puint32; Callback : TIOCallback; CallbackData : pointer);
begin
    driver.storage.vfs.files.WriteFileAsync(FileHandle, Position, Buffer, Length, BytesWritten, Callback, CallbackData);
end;

procedure OpenFileAsync(Filename : pchar; OpenMode : TOpenMode; var OutHandle : TFileHandle; Error : PError; Callback : TIOCallback; CallbackData : pointer);
begin
    driver.storage.vfs.files.OpenFileAsync(Filename, OpenMode, OutHandle, Error, Callback, CallbackData);
end;

function PathValid(Path : pchar) : TIsPathValid;
begin
    PathValid := driver.storage.vfs.namespace.PathValid(Path);
end;

function ChangeDirectory(Path : pchar) : TIsPathValid;
begin
    ChangeDirectory := driver.storage.vfs.namespace.ChangeDirectory(Path);
end;

function GetWorkingDirectory : pchar;
begin
    GetWorkingDirectory := driver.storage.vfs.namespace.GetWorkingDirectory;
end;

function ResolvePathFrom(Path : pchar; BaseDir : pchar) : TIsPathValid;
begin
    ResolvePathFrom := driver.storage.vfs.namespace.ResolvePathFrom(Path, BaseDir);
end;

function ChangeDirectoryFrom(Path : pchar; BaseDir : pchar; var NewDir : pchar) : TIsPathValid;
begin
    ChangeDirectoryFrom := driver.storage.vfs.namespace.ChangeDirectoryFrom(Path, BaseDir, NewDir);
end;

function MakeAbsolutePathFrom(Path : pchar; BaseDir : pchar) : pchar;
begin
    MakeAbsolutePathFrom := driver.storage.vfs.namespace.MakeAbsolutePathFrom(Path, BaseDir);
end;

function GetDirectoryListingFrom(Path : pchar; BaseDir : pchar) : PHashMap;
begin
    GetDirectoryListingFrom := driver.storage.vfs.directory.GetDirectoryListingFrom(Path, BaseDir);
end;

procedure FreeDirectoryListing(map : PHashMap);
begin
    driver.storage.vfs.directory.FreeDirectoryListing(map);
end;

function DeleteItem(Path : pchar; Kind : TVFSItemType; Error : PError) : TError;
begin
    DeleteItem := driver.storage.vfs.items.DeleteItem(Path, Kind, Error);
end;


function CreateDirectory(Path : pchar; Error : PError) : TError;
begin
    CreateDirectory := driver.storage.vfs.namespace.CreateDirectory(Path, Error);
end;

function RenameItem(OldPath : pchar; NewName : pchar; Error : PError) : TError;
begin
    RenameItem := driver.storage.vfs.items.RenameItem(OldPath, NewName, Error);
end;

procedure DeleteItemAsync(Path : pchar; Kind : TVFSItemType; Error : PError; Callback : TIOCallback; CallbackData : pointer);
begin
    driver.storage.vfs.items.DeleteItemAsync(Path, Kind, Error, Callback, CallbackData);
end;


procedure GetDirectoryListingAsync(Path : pchar; ResultMap : PPHashMap; Callback : TIOCallback; CallbackData : pointer);
begin
    driver.storage.vfs.directory.GetDirectoryListingAsync(Path, ResultMap, Callback, CallbackData);
end;

function CreateSymlink(LinkPath : pchar; TargetPath : pchar) : TError;
begin
    CreateSymlink := driver.storage.vfs.namespace.CreateSymlink(LinkPath, TargetPath);
end;

function RegisterDevice(Path : pchar; Ops : PVFSDeviceOps; DevData : pointer) : TError;
begin
    RegisterDevice := driver.storage.vfs.namespace.RegisterDevice(Path, Ops, DevData);
end;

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

function WatchDirectory(Path : pchar; Callback : TVFSWatchCallback; CallbackData : pointer) : TWatchHandle; overload;
begin
    WatchDirectory := WatchDirectory(Path, Callback, CallbackData, csChildren);
end;

function WatchDirectory(Path : pchar; Callback : TVFSWatchCallback; CallbackData : pointer;
                        scope : TChangeScope) : TWatchHandle; overload;
var handle : TWatchHandle;
begin
    WatchDirectory(Path, scope, Callback, CallbackData, handle);
    WatchDirectory := handle;
end;

function WatchDirectory(path : pchar; scope : TChangeScope; callback : TVFSWatchCallback;
                        callbackData : pointer; var handle : TWatchHandle) : TError; overload;
begin
    WatchDirectory := WatchPath(path, scope, callback, callbackData, handle);
end;

function UnwatchDirectory(WatchID : TWatchHandle) : TError;
begin
    UnwatchDirectory := ReleaseDirectory(currentFDTable, WatchID);
end;
procedure auto_mount_volumes();
begin
    driver.storage.vfs.mounts.auto_mount_volumes;
end;

procedure init();
var
    nullOps : TVFSDeviceOps;
    zeroOps : TVFSDeviceOps;

begin
    debug.tracer.push_trace('driver.storage.vfs.init.enter');

    { Init watch table }
    driver.storage.vfs.watch.Init;

    { Init directory cache }
    DirCache_Init;

    InitNamespace;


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

    { Register Terminal Commands }
    driver.storage.vfs.commands.RegisterCommands;

    debug.tracer.push_trace('driver.storage.vfs.init.exit');
end;

initialization
    boot.mgr.registerBoot('driver.storage.vfs', @init, 'Virtual File System', BOOT_MGR_BARRIER_STORAGE);
    boot.mgr.registerBoot('driver.storage.vfs.open', @StartOpenWorker, 'VFS open queue', 'proc.mgr');
    boot.mgr.registerBoot('driver.storage.vol.mount', @auto_mount_volumes, 'Mount Storage Volumes', BOOT_MGR_BARRIER_LATE);

end.
