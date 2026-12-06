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

{ @author(Aaron Hance <ah@aaronhance.me>) }
unit driver.storage.fs.fat32;

interface

uses
    boot.mgr,
    driver.storage.fs.mgr,
    driver.storage.types;

procedure init;

implementation

uses
    io.syslog,
    core.util,
    driver.storage.fs.fat32.vol,
    driver.storage.fs.fat32.labels,
    driver.storage.fs.fat32.core,
    driver.storage.fs.fat32.transfer;

var
    filesystem : TFilesystem;

procedure init;
begin
    io.syslog.logln('FAT32', 'init: registering FAT32 filesystem');
    memset(uint32(@filesystem), 0, sizeof(TFilesystem));
    filesystem.sName := 'FAT32';
    filesystem.releaseVolumeCallback := @FAT32ReleaseVolumeCtx;
    filesystem.system_id := $0B;
    filesystem.readDirCallback := @FAT32ReadDirectory;
    filesystem.createDirCallback := @FAT32CreateDirectory;
    filesystem.createCallback := @create_volume;
    filesystem.validateFormat := @validate_format;
    filesystem.createAsyncCallback := nil; { volume manager runs checked formatter in a worker }
    filesystem.detectCallback := @detect_volumes;
    filesystem.readOffsetCallback := @FAT32ReadFileAtOffset;
    filesystem.writeOffsetCallback := @FAT32WriteFileAtOffset;
    filesystem.readOffsetAsyncCallback := @FAT32ReadFileAtOffsetAsync;
    filesystem.writeOffsetAsyncCallback := @FAT32WriteFileAtOffsetAsync;
    filesystem.fileSizeCallback := @FAT32GetFileSize;
    filesystem.identifyCallback := @identify_volume;
    filesystem.deleteFileCallback := @FAT32DeleteFile;
    filesystem.deleteDirCallback := @FAT32DeleteDir;
    filesystem.reportsVFSMutations := true;
    filesystem.renameItemCallback := @FAT32RenameItem;
    filesystem.openFileNotifyCallback := @FAT32OpenFileNotify;
    filesystem.openFileCallback := @FAT32OpenFile;
    filesystem.closeFileCallback := @FAT32CloseFile;
    filesystem.createDirAsyncCallback := nil;
    filesystem.readDirAsyncCallback := nil;
    filesystem.formatParamFlags := FS_FORMAT_PARAM_CLUSTER_SIZE or FS_FORMAT_PARAM_LABEL;
    filesystem.validateLabelCallback := @normalize_label;
    filesystem.setLabelCallback := @write_label;

    FAT32VolInit(@filesystem);
    driver.storage.fs.mgr.register_filesystem(@filesystem);
end;

initialization
    boot.mgr.registerBoot('driver.storage.fs.fat32', @init, 'FAT32 Filesystem', 'driver.storage.fs.mgr');

end.
