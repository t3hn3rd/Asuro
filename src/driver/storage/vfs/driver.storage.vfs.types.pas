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

unit driver.storage.vfs.types;

interface

uses core.ds.hashmap;

type
    PPHashMap = ^PHashMap;
    TChangeScope = (csObject, csChildren, csSubtree);
    TOpenMode       = (omRead, omWrite, omCreate, omReadWrite);
    TIsPathValid    = (pvInvalid, pvFile, pvDirectory);
    TRegError       = (pvUnknown, pvNotRegistered, pvRegistered, pvUnregistered);

    TFileHandle = uint32;
    TWatchHandle = uint32;

    TVFSItemType = (itVirtualDirectory, itDrive, itDevice, itVirtualFile, itMount, itDirectory, itFile, itSymlink);
    TVFSMount = record
        Path       : pchar;
        ItemType : TVFSItemType;
        Reference  : void;
    end;
    PVFSMount = ^TVFSMount;
    PVFSItem = ^TVFSItem;
    TVFSItem = record
        NextMount  : PVFSItem;
        Registrations : uint32;
        Detaching : boolean;
        Parent     : PVFSItem;
        ItemName : pchar;
        ItemType : TVFSItemType;
        Reference  : void;
        FileSize   : uint32;
    end;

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
    TVFSWatchEvent  = (weCreated, weDeleted, weRenamed, weModified, weRescan);
    TVFSWatchCallback = procedure(event : TVFSWatchEvent; path, previousPath : pchar; CallbackData : pointer);

    TChangeWatch = record
        Handle : TFileHandle;
        Scope : TChangeScope;
        Revision : uint64;
    end;

const
    FIRST_WATCH_HANDLE = $80000000;

implementation

end.
