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

unit driver.storage.vfs.namespace;

interface

uses core.ds.lists, driver.storage.types, driver.storage.vfs.types;

type
    PPStorage_Volume = ^PStorage_Volume;
    PPChar = ^pchar;
    PMountIdentity = ^pointer;

function ResolveItemPath(FullPath : pchar; volOut : PPStorage_Volume;
                         dirOut : PPChar; nameOut : PPChar; mountOut : PMountIdentity) : boolean;
procedure InitNamespace;
function GetItemFromPathEx(path : pchar; var volRelPath : pchar) : PVFSItem;
function GetItemFromPath(path : pchar) : PVFSItem;
function defaultVolumeName(volume : PStorage_Volume) : pchar;

function vfsParentDir(path : pchar) : pchar;
function makeRelative(Path : pchar; From : pchar) : pchar;
function CombineToAbsolutePath(List : PLinkedListBase; Count : uint32) : pchar;
function evaluatePath(Path : pchar) : pchar;
function getAbsolutePath(Obj : PVFSItem) : pchar;
function MakeAbsolutePath(Path : PChar) : pchar;
function MakeAbsolutePathFrom(Path, BaseDir : pchar) : pchar;

function newVirtualDirectory(Path : pchar) : TError;
procedure RemoveVirtualTree(Path : pchar);
function mountVolume(mountPath : pchar; volume : PStorage_Volume) : TRegError;
function mountDefaultVolume(volume : PStorage_Volume) : TError;
function VolumeHasOpenHandles(vol : PStorage_Volume) : boolean;
function InvalidateMountedVolume(vol : PStorage_Volume; mountPath : PChar) : boolean;
function InvalidateVolume(vol : PStorage_Volume) : boolean;

function PathValid(Path : pchar) : TIsPathValid;
function ChangeDirectory(Path : pchar) : TIsPathValid;
function GetWorkingDirectory : pchar;
function ResolvePathFrom(Path : pchar; BaseDir : pchar) : TIsPathValid;
function ChangeDirectoryFrom(Path : pchar; BaseDir : pchar; var NewDir : pchar) : TIsPathValid;
function CreateSymlink(LinkPath : pchar; TargetPath : pchar) : TError;
function RegisterDevice(Path : pchar; Ops : PVFSDeviceOps; DevData : pointer) : TError;
function CreateDirectory(Path : pchar; Error : PError) : TError;


function VolumeCanDispatch(volume : PStorage_Volume) : Boolean;

implementation

uses driver.storage.vfs.items, driver.storage.vfs.cache, driver.storage.vfs.directory, driver.storage.vfs.watch, driver.storage.fdtable, driver.storage.vol.mgr, proc.types, arch.x86.util, io.syslog, memory.heap, core.util, core.strings, core.ds.hashmap, debug.tracer, proc.mgr;

const MAX_SYMLINK_DEPTH = 8;
var Root : PVFSItem;

function createVirtualDirectory : PVFSItem; forward;

procedure InitNamespace;
begin
    Root := createVirtualDirectory;
    Root^.Parent := nil;
    Root^.ItemName := stringCopy('/');
end;


function MakeAbsolutePathFrom(Path, BaseDir : pchar) : pchar;
var
    prefix : pchar;
    length : uint32;
begin
    if (Path = nil) or (Path[0] = #0) then exit(stringCopy('/'));
    if Path[0] = '/' then exit(stringCopy(Path));
    if (BaseDir = nil) or (BaseDir[0] = #0) then exit(stringConcat('/', Path));
    length := stringSize(BaseDir);
    if BaseDir[length - 1] = '/' then exit(stringConcat(BaseDir, Path));
    prefix := stringConcat(BaseDir, '/');
    MakeAbsolutePathFrom := stringConcat(prefix, Path);
    kfree(void(prefix));
end;

function MakeAbsolutePath(Path : PChar) : pchar;
var cwd : pchar;
begin
    cwd := nil;
    if proc.mgr.CurrentProcess <> nil then cwd := proc.mgr.CurrentProcess^.Cwd;
    MakeAbsolutePath := MakeAbsolutePathFrom(Path, cwd);
end;

{ Return a heap-allocated copy of the parent directory portion of an
  absolute VFS path.  '/sys/hello.txt' -> '/sys', '/hello.txt' -> '/'. }
function vfsParentDir(path : pchar) : pchar;
var
    abs  : pchar;
    len  : uint32;
    last : uint32;
    i    : uint32;
begin
    abs := MakeAbsolutePath(path);
    len := stringSize(abs);
    last := 0;
    if len > 0 then
        for i := 0 to len - 1 do
            if abs[i] = '/' then last := i;
    if last = 0 then begin
        vfsParentDir := stringNew(1);
        vfsParentDir[0] := '/';
    end else begin
        vfsParentDir := stringNew(last);
        core.util.memcpy(uint32(abs), uint32(vfsParentDir), last);
    end;
    kfree(void(abs));
end;

function makeRelative(Path : pchar; From : pchar) : pchar;
var
    Result : pchar;
    Tmp    : pchar;

begin
    debug.tracer.push_trace('driver.storage.vfs.makeRelative.enter');
    Result:= nil;
    if (Path = nil) or (From = nil) then begin
        makeRelative:= nil;
        debug.tracer.push_trace('driver.storage.vfs.makeRelative.exit');
        exit;
    end;
    if StringEquals(Path, From) then begin
        Result:= stringNew(1);
        Result[0]:= '/';
    end else begin
        if (StringSize(From) > 0) and StringContains(Path, From) then begin
            Tmp:= Path;
            inc(tmp, StringSize(From));
            Result:= stringCopy(tmp);
        end;
    end;
    makeRelative:= Result;
    debug.tracer.push_trace('driver.storage.vfs.makeRelative.exit');
end;

function CombineToAbsolutePath(List : PLinkedListBase; Count : uint32) : pchar;
var
    new, old : pchar;
    i : uint32;

begin
    debug.tracer.push_trace('driver.storage.vfs.CombineToAbsolutePath.enter');
    CombineToAbsolutePath:= nil;
    if (Count > 0) and (STRLL_Size(List) < (Count - 1)) then begin
        debug.tracer.push_trace('driver.storage.vfs.CombineToAbsolutePath.shortexit');
        exit;
    end;
    new:= stringNew(1);
    new[0]:= '/';
    If Count > 0 then begin
        for i:=0 to Count-1 do begin
            if i = 0 then begin
                old:= StringConcat(new, STRLL_Get(List, i));
            end else begin
                old:= StringConcat(new, '/');
                kfree(void(new));
                new:= old;
                old:= StringConcat(new, STRLL_Get(List, i));
            end;
            kfree(void(new));
            new:= old;
        end;
    end;
    CombineToAbsolutePath:= new;
    debug.tracer.push_trace('driver.storage.vfs.CombineToAbsolutePath.exit');
end;

function evaluatePath(Path : pchar) : pchar;
var
    List : PLinkedListBase;
    i : uint32;
    elm : pchar;

begin
    debug.tracer.push_trace('driver.storage.vfs.evaluatePath.enter');
    List:= STRLL_FromString(Path, '/');
    { Forward-scan with stack semantics: safe for consecutive '..' sequences }
    i := 0;
    while i < STRLL_Size(List) do begin
        elm := STRLL_Get(List, i);
        if (elm <> nil) and StringEquals(elm, '..') then begin
            STRLL_Delete(List, i);        { remove '..' }
            if i > 0 then begin
                STRLL_Delete(List, i - 1);  { remove preceding segment }
                if i > 0 then i := i - 1;  { rewind }
            end;
        end else if (elm <> nil) and StringEquals(elm, '.') then begin
            STRLL_Delete(List, i);        { remove '.' — index stays }
        end else begin
            i := i + 1;
        end;
    end;
    evaluatePath:= CombineToAbsolutePath(List, STRLL_Size(List));
    STRLL_Free(List);
    debug.tracer.push_trace('driver.storage.vfs.evaluatePath.exit');
end;

function getAbsolutePath(Obj : PVFSItem) : pchar;
var
    buf, new, old : pchar;
    iter : PVFSItem;

begin
    debug.tracer.push_trace('driver.storage.vfs.getAbsolutePath.enter');

    buf:= nil;

    iter:= Obj;
    if iter <> nil then begin
        if iter^.Parent = nil then buf:= stringCopy(iter^.ItemName);
        while iter^.Parent <> nil do begin
            new:= StringConcat('/', iter^.ItemName);
            if buf = nil then
                buf:= stringCopy(new)
            else begin
                old:= buf;
                buf:= StringConcat(new, buf);
                kfree(void(old));
            end;
            kfree(void(new));
            iter:= iter^.Parent;
        end;
    end;

    getAbsolutePath:= buf;

    debug.tracer.push_trace('driver.storage.vfs.getAbsolutePath.exit');
end;

function GetItemFromPathEx(path : pchar; var volRelPath : pchar) : PVFSItem;

    function Depth(path : pchar; dpth : uint32; var vRel : pchar) : PVFSItem;
    var
        Obj         : PVFSItem;
        NewObj      : PVFSItem;
        SplitPath   : PLinkedListBase;
        ht          : PHashMap;
        i           : uint32;
        item        : pchar;
        linkTarget  : pchar;
        resolved    : PVFSItem;
        remainPath  : pchar;
        tmpConcat   : pchar;
        tmpConcat2  : pchar;
        j           : uint32;
        hitDrive    : boolean;
        driveIdx    : uint32;

    begin
        debug.tracer.push_trace('driver.storage.vfs.GetItemFromPath.enter');
        vRel := nil;
        if dpth > MAX_SYMLINK_DEPTH then begin
            Depth := nil;
            exit;
        end;
        hitDrive := false;
        driveIdx := 0;
        SplitPath:= STRLL_FromString(path, '/');                                                        
        Obj:= Root;                                                                                     
        if STRLL_Size(SplitPath) > 0 then begin                                                         
            for i:=0 to STRLL_Size(SplitPath)-1 do begin                                                
                { Only itVirtualDirectory objects carry a core.ds.hashmap in Reference }
                if Obj^.ItemType <> itVirtualDirectory then begin
                    break;
                end;
                ht:= PHashMap(Obj^.Reference);
                if ht = nil then begin
                    Depth:= nil;
                    STRLL_Free(SplitPath);
                    debug.tracer.push_trace('driver.storage.vfs.GetItemFromPath.shortexit_nil_ref');
                    exit;
                end;
                item:= STRLL_Get(SplitPath, i);
                { Handle dot/dotdot traversal }
                if stringEquals(item, '.') then
                    continue;
                if stringEquals(item, '..') then begin
                    if Obj^.Parent <> nil then
                        Obj := Obj^.Parent;
                    continue;
                end;
                NewObj:= PVFSItem(core.ds.hashmap.get(ht, item));                                            
                if NewObj = nil then begin                                                              
                    Depth:= nil;
                    STRLL_Free(SplitPath);
                    debug.tracer.push_trace('driver.storage.vfs.GetItemFromPath.shortexit_1');
                    exit;
                end;
                { Follow symlinks transparently }
                if NewObj^.ItemType = itSymlink then begin
                    linkTarget := pchar(NewObj^.Reference);
                    if linkTarget = nil then begin
                        Depth := nil;
                        STRLL_Free(SplitPath);
                        exit;
                    end;
                    { Build remaining path: linkTarget + rest of segments }
                    remainPath := stringCopy(linkTarget);
                    if i + 1 < STRLL_Size(SplitPath) then begin
                        for j := i + 1 to STRLL_Size(SplitPath) - 1 do begin
                            tmpConcat := stringConcat(remainPath, '/');
                            tmpConcat2 := stringConcat(tmpConcat, STRLL_Get(SplitPath, j));
                            kfree(void(tmpConcat));
                            kfree(void(remainPath));
                            remainPath := tmpConcat2;
                        end;
                    end;
                    resolved := Depth(remainPath, dpth + 1, vRel);
                    kfree(void(remainPath));
                    STRLL_Free(SplitPath);
                    Depth := resolved;
                    exit;
                end;
                Case NewObj^.ItemType of
                    itVirtualDirectory,itMount:begin                                                          
                        Obj:= NewObj;
                    end;
                    else begin                                                                         
                        Obj:= NewObj;
                        if NewObj^.ItemType = itDrive then begin
                            hitDrive := true;
                            driveIdx := i;
                        end;
                        debug.tracer.push_trace('driver.storage.vfs.GetItemFromPath.shortexit_2');
                        Break;
                    end;
                end;
            end;
        end;
        { Build volume-relative path from unconsumed segments after DRIVE }
        if hitDrive and (vRel = nil) then begin
            if driveIdx + 1 < STRLL_Size(SplitPath) then begin
                vRel := stringNew(0);
                for j := driveIdx + 1 to STRLL_Size(SplitPath) - 1 do begin
                    tmpConcat := stringConcat(vRel, '/');
                    kfree(void(vRel));
                    tmpConcat2 := stringConcat(tmpConcat, STRLL_Get(SplitPath, j));
                    kfree(void(tmpConcat));
                    vRel := tmpConcat2;
                end;
            end else begin
                vRel := stringNew(1);
                vRel[0] := '/';
            end;
        end;
        STRLL_Free(SplitPath);
        Depth:= Obj;
        debug.tracer.push_trace('driver.storage.vfs.GetItemFromPath.exit');
    end;

begin
    volRelPath := nil;
    GetItemFromPathEx := Depth(path, 0, volRelPath);
end;

function GetItemFromPath(path : pchar) : PVFSItem;
var
    dummy : pchar;
begin
    dummy := nil;
    GetItemFromPath := GetItemFromPathEx(path, dummy);
    if dummy <> nil then kfree(void(dummy));
end;

{ Caller owns the returned name. Keep labels as one path component. }
function defaultVolumeName(volume : PStorage_Volume) : pchar;
var name : array[0..32] of char; n : uint32; number : pchar;
begin
    n := 0;
    while (n < 32) and (volume^.labelText[n] <> #0) do begin
        name[n] := volume^.labelText[n];
        if (ord(name[n]) < 32) or (name[n] = '/') or (name[n] = '\') then name[n] := '_';
        Inc(n);
    end;
    while (n > 0) and (name[n-1] = ' ') do Dec(n);
    name[n] := #0;
    if (n = 0) or stringEquals(@name[0],'.') or stringEquals(@name[0],'..') then begin
        number := intToString(volume^.id);
        defaultVolumeName := stringConcat('vol',number); kfree(void(number));
    end else defaultVolumeName := stringCopy(@name[0]);
end;

function ResolveItemPath(FullPath : pchar; volOut : PPStorage_Volume;
                         dirOut : PPChar; nameOut : PPChar; mountOut : PMountIdentity) : boolean;
var
    flags      : uint32;
    AbsPath    : pchar;
    EvalPath   : pchar;
    Obj        : PVFSItem;
    volRel     : pchar;
    SplitRel   : PLinkedListBase;
    relCount   : uint32;
    j          : uint32;
    dirBuf     : pchar;
    tmpBuf     : pchar;
begin
    debug.tracer.push_trace('driver.storage.vfs.ResolveItemPath.enter');
    ResolveItemPath := false;
    volOut^ := nil;
    dirOut^ := nil;
    nameOut^ := nil;

    { Make absolute and evaluate . / .. }
    AbsPath := MakeAbsolutePath(FullPath);
    EvalPath := evaluatePath(AbsPath);
    kfree(void(AbsPath));

    { Resolve path through VFS (follows symlinks), get remaining in-volume path }
    flags := SaveAndDisableInterrupts;
    Obj := GetItemFromPathEx(EvalPath, volRel);
    if (Obj <> nil) and (Obj^.ItemType = itDrive) and not Obj^.Detaching then begin
        volOut^ := PStorage_Volume(Obj^.Reference);
        if not VolumeCanDispatch(volOut^) then volOut^ := nil
        else if mountOut <> nil then mountOut^ := Obj;
    end;
    RestoreInterrupts(flags);
    kfree(void(EvalPath));
    if volOut^ = nil then begin
        if volRel <> nil then kfree(void(volRel));
        exit;
    end;

    { volRel is the path within the volume, e.g. '/mydir/myfile.txt' }
    if (volRel = nil) or StringEquals(volRel, '/') then begin
        { Path points to volume root - no file specified }
        if volRel <> nil then kfree(void(volRel));
        debug.tracer.push_trace('driver.storage.vfs.ResolveItemPath.exit');
        exit;
    end;

    { Split volRel to extract dir + filename }
    SplitRel := STRLL_FromString(volRel, '/');
    kfree(void(volRel));
    relCount := STRLL_Size(SplitRel);

    if relCount = 0 then begin
        STRLL_Free(SplitRel);
        debug.tracer.push_trace('driver.storage.vfs.ResolveItemPath.exit');
        exit;
    end;

    { Last segment is the filename }
    nameOut^ := stringCopy(STRLL_Get(SplitRel, relCount - 1));

    { Build directory path from preceding segments }
    if relCount <= 1 then begin
        dirOut^ := stringNew(0);
    end else begin
        dirBuf := stringNew(0);
        for j := 0 to relCount - 2 do begin
            if stringSize(dirBuf) > 0 then begin
                tmpBuf := stringConcat(dirBuf, '/');
                kfree(void(dirBuf));
                dirBuf := tmpBuf;
            end;
            tmpBuf := stringConcat(dirBuf, STRLL_Get(SplitRel, j));
            kfree(void(dirBuf));
            dirBuf := tmpBuf;
        end;
        dirOut^ := dirBuf;
    end;

    ResolveItemPath := true;
    STRLL_Free(SplitRel);
    debug.tracer.push_trace('driver.storage.vfs.ResolveItemPath.exit');
end;

function  createVirtualDirectory : PVFSItem;
begin
    debug.tracer.push_trace('driver.storage.vfs.createVirtualDirectory.enter');
    createVirtualDirectory:= PVFSItem(kalloc(sizeof(TVFSItem)));
    createVirtualDirectory^.ItemType:= itVirtualDirectory;
    createVirtualDirectory^.Reference:= void(core.ds.hashmap.newEx(512, 0.5));
    createVirtualDirectory^.FileSize:= 0;
    debug.tracer.push_trace('driver.storage.vfs.createVirtualDirectory.exit');
end;

var mounts : PVFSItem;

function volumeHasHandles(vol : PStorage_Volume; mount : pointer; asyncOnly : boolean) : boolean;
var
    pCount  : uint32;
    pi      : uint32;
    fi      : uint32;
    pCtx    : proc.types.PProcessContext;
    tbl     : PFDTable;
begin
    volumeHasHandles := false;
    if vol = nil then exit;

    pCount := proc.mgr.processCount();
    if pCount = 0 then exit;

    for pi := 0 to pCount - 1 do begin
        pCtx := proc.mgr.getProcessByIndex(pi);
        if pCtx = nil then continue;
        tbl := PFDTable(pCtx^.FDTable);
        if tbl = nil then continue;
        for fi := 0 to MAX_FDS - 1 do begin
            if ((mount = nil) or (tbl^.Entries[fi].Mount = mount)) and (tbl^.Entries[fi].Volume = vol) and ((fi in tbl^.Reserved) or
               (tbl^.Entries[fi].InUse and ((not asyncOnly) or (tbl^.Entries[fi].AsyncRefs > 0)))) then begin
                volumeHasHandles := true;
                exit;
            end;
        end;
    end;
end;

function VolumeHasOpenHandles(vol : PStorage_Volume) : boolean;
begin VolumeHasOpenHandles := volumeHasHandles(vol,nil,false); end;

function InvalidateMountedVolume(vol : PStorage_Volume; mountPath : PChar) : boolean;
var
    flags : uint32;
    pCount  : uint32;
    pi      : uint32;
    pCtx    : proc.types.PProcessContext;
    tbl     : PFDTable;
    target, node : PVFSItem;
    link : ^PVFSItem;
    otherMount, hadContext : boolean;
    relative : pchar;
begin
    InvalidateMountedVolume := false;
    if vol = nil then exit;
    flags := SaveAndDisableInterrupts;
    target := nil;
    if mountPath <> nil then begin
        target := GetItemFromPathEx(mountPath, relative);
        if relative <> nil then begin
            if not stringEquals(relative, '/') then target := nil;
            kfree(void(relative));
        end;
        if (target = nil) or (target^.ItemType <> itDrive) or (target^.Reference <> void(vol)) then begin
            RestoreInterrupts(flags);
            exit;
        end;
    end;
    otherMount := false;
    node := mounts;
    while node <> nil do begin
        if node^.Reference = void(vol) then begin
            if node^.Detaching then begin
                RestoreInterrupts(flags);
                exit;
            end;
            if (target <> nil) and (node <> target) then otherMount := true;
        end;
        node := node^.NextMount;
    end;
    if vol^.VFSDetaching or ((target = nil) and (vol^.VFSRegistrations <> 0)) or
       ((target <> nil) and (target^.Registrations <> 0)) or volumeHasHandles(vol,target,true) then begin
        RestoreInterrupts(flags);
        exit;
    end;
    if target <> nil then target^.Detaching := true;
    if not otherMount then vol^.VFSDetaching := true;
    RestoreInterrupts(flags);
    driver.storage.vfs.watch.ReleaseVolume(vol, target);

    { 1. Evict all directory cache entries for this volume }
    if not otherMount then DirCache_Invalidate(vol, nil);

    { 2. Close all FDs referencing this volume across every process }
    pCount := proc.mgr.processCount();
    if pCount > 0 then begin
        for pi := 0 to pCount - 1 do begin
            pCtx := proc.mgr.getProcessByIndex(pi);
            if pCtx = nil then continue;
            tbl := PFDTable(pCtx^.FDTable);
            fd_close_for_volume(tbl, vol, target);
        end;
    end;

    flags := SaveAndDisableInterrupts;
    link := @mounts;
    while link^ <> nil do begin
        node := link^;
        if (node^.Reference = void(vol)) and ((target = nil) or (node = target)) then begin
            link^ := node^.NextMount;
            core.ds.hashmap.delete(PHashMap(node^.Parent^.Reference), node^.ItemName, false);
            kfree(void(node^.ItemName));
            kfree(void(node));
        end else link := @node^.NextMount;
    end;
    RestoreInterrupts(flags);
    if not otherMount then begin
        driver.storage.vol.mgr.volume_set_mounted(vol, false);
        if (vol^.filesystem <> nil) and (vol^.filesystem^.releaseVolumeCallback <> nil) then begin
            hadContext := vol^.fsPrivate <> nil;
            vol^.filesystem^.releaseVolumeCallback(vol);
            vol^.VFSNeedsIdentify := (mountPath <> nil) and hadContext and (vol^.fsPrivate = nil)
                and Assigned(vol^.filesystem^.identifyCallback);
        end;
        vol^.VFSDetaching := false;
    end;
    InvalidateMountedVolume := true;
    debug.tracer.push_trace('driver.storage.vfs.InvalidateMountedVolume.exit');
end;

function InvalidateVolume(vol : PStorage_Volume) : boolean;
begin
    InvalidateVolume := InvalidateMountedVolume(vol, nil);
end;

{ =========================================================================== }

function PublishMount(mountPath : pchar; volume : PStorage_Volume) : TRegError;
var
    parentObj   : PVFSItem;
    flags : uint32;
    mountObj    : PVFSItem;
    ht          : PHashMap;
    splitPath   : PLinkedListBase;
    mountName   : pchar;
    parentPath  : pchar;

begin
    debug.tracer.push_trace('driver.storage.vfs.mountVolume.enter');
    PublishMount := pvUnknown;

    splitPath := STRLL_FromString(mountPath, '/');
    if STRLL_Size(splitPath) = 0 then begin
        STRLL_Free(splitPath);
        exit;
    end;

    mountName := STRLL_Get(splitPath, STRLL_Size(splitPath) - 1);
    parentPath := CombineToAbsolutePath(splitPath, STRLL_Size(splitPath) - 1);

    { Ensure parent directory exists }
    parentObj := GetItemFromPath(parentPath);
    if parentObj = nil then begin
        newVirtualDirectory(parentPath);
        parentObj := GetItemFromPath(parentPath);
    end;

    if parentObj = nil then begin
        kfree(void(parentPath));
        STRLL_Free(splitPath);
        exit;
    end;

    if parentObj^.ItemType <> itVirtualDirectory then begin
        kfree(void(parentPath));
        STRLL_Free(splitPath);
        exit;
    end;

    ht := PHashMap(parentObj^.Reference);
    if ht = nil then begin
        kfree(void(parentPath));
        STRLL_Free(splitPath);
        exit;
    end;

    flags := SaveAndDisableInterrupts;
    if volume^.VFSDetaching then begin
        RestoreInterrupts(flags);
        kfree(void(parentPath));
        STRLL_Free(splitPath);
        exit;
    end;
    mountObj := PVFSItem(core.ds.hashmap.get(ht, mountName));
    if mountObj <> nil then begin
        if not mountObj^.Detaching and (mountObj^.ItemType = itDrive) and (mountObj^.Reference = void(volume)) then begin
            PublishMount := pvRegistered;
            driver.storage.vol.mgr.volume_set_mounted(volume, true);
        end;
        RestoreInterrupts(flags);
        kfree(void(parentPath)); STRLL_Free(splitPath); exit;
    end;

    { Create the mount object storing the volume pointer }
    mountObj := PVFSItem(kalloc(sizeof(TVFSItem)));

    mountObj^.Parent := parentObj;
    mountObj^.ItemName := stringCopy(mountName);
    mountObj^.ItemType := itDrive;
    mountObj^.Reference := void(volume);
    mountObj^.FileSize := 0;

    mountObj^.NextMount := mounts;
    mounts := mountObj;
    core.ds.hashmap.add(ht, stringCopy(mountName), void(mountObj));
    PublishMount := pvRegistered;
    driver.storage.vol.mgr.volume_set_mounted(volume, true);

    RestoreInterrupts(flags);
    kfree(void(parentPath));
    STRLL_Free(splitPath);
    debug.tracer.push_trace('driver.storage.vfs.mountVolume.exit');
end;

function mountVolume(mountPath : pchar; volume : PStorage_Volume) : TRegError;
var flags : uint32;
    identified : boolean;
begin
    mountVolume := pvUnknown;
    if (volume = nil) or (mountPath = nil) then exit;
    flags := SaveAndDisableInterrupts;
    if volume^.VFSDetaching then begin
        RestoreInterrupts(flags);
        exit;
    end;
    if volume^.VFSNeedsIdentify then begin
        { No aliases remain. Exclude another probe or teardown across disk I/O. }
        volume^.VFSDetaching := true;
        RestoreInterrupts(flags);
        identified := (volume^.filesystem <> nil) and Assigned(volume^.filesystem^.identifyCallback)
            and volume^.filesystem^.identifyCallback(volume);
        flags := SaveAndDisableInterrupts;
        volume^.VFSDetaching := false;
        volume^.VFSNeedsIdentify := not identified;
        if not identified then begin
            RestoreInterrupts(flags);
            exit;
        end;
    end;
    inc(volume^.VFSRegistrations);
    RestoreInterrupts(flags);
    mountVolume := PublishMount(mountPath,volume);
    flags := SaveAndDisableInterrupts;
    dec(volume^.VFSRegistrations);
    RestoreInterrupts(flags);
end;

function mountDefaultVolume(volume : PStorage_Volume) : TError;
var base, name, path, number, suffix, tmp : pchar; obj : PVFSItem; attempt : uint32;
begin
    mountDefaultVolume := eInvalidArgument;
    if volume = nil then exit;
    if volume^.filesystem = nil then begin mountDefaultVolume := eUnsupportedFilesystem; exit; end;
    base := defaultVolumeName(volume);
    number := intToString(volume^.id); suffix := stringConcat('-vol',number); kfree(void(number));
    mountDefaultVolume := eAlreadyExists;
    for attempt := 0 to 1023 do begin
        if attempt = 0 then name := stringCopy(base)
        else begin
            name := stringConcat(base,suffix);
            if attempt > 1 then begin
                number := intToString(attempt); tmp := stringConcat(name,'-'); kfree(void(name));
                name := stringConcat(tmp,number); kfree(void(tmp)); kfree(void(number));
            end;
        end;
        path := stringConcat('/disk/',name); kfree(void(name));
        obj := GetItemFromPath(path);
        if (obj = nil) or ((obj^.ItemType = itDrive) and (obj^.Reference = void(volume))) then begin
            mountDefaultVolume := eDeviceNotReady;
            if mountVolume(path,volume) = pvRegistered then begin
                mountDefaultVolume := eNone;
                io.syslog.writestring('VFS: Mounted '); io.syslog.writestring(volume^.filesystem^.sName);
                io.syslog.writestring(' volume at '); io.syslog.writestringln(path);
                if volume^.isBootDrive then
                    if mountVolume('/boot',volume) <> pvRegistered then mountDefaultVolume := eDeviceNotReady;
            end;
            kfree(void(path)); break;
        end;
        kfree(void(path));
    end;
    kfree(void(base)); kfree(void(suffix));
end;

function newVirtualDirectory(Path : pchar) : TError;
var
    AbsPath               : pchar;
    SplitPath             : PLinkedListBase;
    ParentDirectoryPath   : pchar;
    ItemName            : pchar;
    splitSize             : uint32;
    Obj                   : PVFSItem;
    Map                   : PHashMap;
    Entry                 : PVFSItem;
    Key                   : pchar;

begin
    debug.tracer.push_trace('driver.storage.vfs.newVirtualDirectory.enter');
    newVirtualDirectory := eUnknown;

    AbsPath := MakeAbsolutePath(Path);
    SplitPath := STRLL_FromString(AbsPath, '/');
    kfree(void(AbsPath));

    splitSize := STRLL_Size(SplitPath);
    if splitSize = 0 then begin
        STRLL_Free(SplitPath);
        newVirtualDirectory := eInvalidPath;
        debug.tracer.push_trace('driver.storage.vfs.newVirtualDirectory.exit');
        exit;
    end;

    ItemName := STRLL_Get(SplitPath, splitSize - 1);
    ParentDirectoryPath := CombineToAbsolutePath(SplitPath, splitSize - 1);
    Obj := GetItemFromPath(ParentDirectoryPath);
    kfree(void(ParentDirectoryPath));

    if Obj = nil then begin
        newVirtualDirectory := eDirectoryDoesNotExist;
    end else begin
        Case Obj^.ItemType of
            itDrive, itDevice, itVirtualFile:begin
                newVirtualDirectory := eNotADirectory;
                STRLL_Free(SplitPath);
                debug.tracer.push_trace('driver.storage.vfs.newVirtualDirectory.shortexit');
                exit;
            end;
        end;
        Map := PHashMap(Obj^.Reference);
        Key := STRLL_Get(SplitPath, STRLL_Size(SplitPath) - 1);
        Entry := PVFSItem(core.ds.hashmap.get(Map, Key));
        If Entry = nil then begin
            Entry := createVirtualDirectory();
            Entry^.ItemName := stringCopy(ItemName);
            Entry^.Parent := Obj;
            core.ds.hashmap.add(Map, stringCopy(Key), void(Entry));
            newVirtualDirectory := eNone;
            VFS_OnMutation(weCreated, Path, nil, nil);
        end else begin
            newVirtualDirectory := eDirectoryAlreadyExists;
        end;
    end;

    STRLL_Free(SplitPath);
    debug.tracer.push_trace('driver.storage.vfs.newVirtualDirectory.exit');
end;

{ Recursively free a VFS object tree (vdirs + symlinks).
  Does NOT remove the object from its parent hashmap — caller must do that. }
procedure FreeVFSItemTree(obj : PVFSItem);
var
    ht    : PHashMap;
    i     : uint32;
    item  : PHashItem;
    next  : PHashItem;
    child : PVFSItem;
begin
    if obj = nil then exit;
    if (obj^.ItemType = itVirtualDirectory) and (obj^.Reference <> nil) then begin
        ht := PHashMap(obj^.Reference);
        if (ht <> nil) and (ht^.Table <> nil) and (ht^.Size > 0) then begin
            for i := 0 to ht^.Size - 1 do begin
                item := ht^.Table[i];
                while item <> nil do begin
                    next := item^.Next;
                    child := PVFSItem(item^.Data);
                    if child <> nil then
                        FreeVFSItemTree(child);
                    if item^.Key <> nil then kfree(void(item^.Key));
                    kfree(void(item));
                    item := next;
                end;
            end;
        end;
        if ht <> nil then begin
            if ht^.Table <> nil then kfree(void(ht^.Table));
            kfree(void(ht));
        end;
    end else if obj^.ItemType = itSymlink then begin
        if obj^.Reference <> nil then kfree(void(obj^.Reference));
    end;
    if obj^.ItemName <> nil then kfree(void(obj^.ItemName));
    kfree(void(obj));
end;

procedure RemoveVirtualTree(Path : pchar);
var
    splitPath  : PLinkedListBase;
    parentPath : pchar;
    leafName   : pchar;
    leafCopy   : pchar;
    parentObj  : PVFSItem;
    mountNode, ancestor : PVFSItem;
    childObj   : PVFSItem;
    ht         : PHashMap;
begin
    if Path = nil then exit;
    splitPath := STRLL_FromString(Path, '/');
    if STRLL_Size(splitPath) = 0 then begin
        STRLL_Free(splitPath);
        exit;
    end;
    leafName := STRLL_Get(splitPath, STRLL_Size(splitPath) - 1);
    leafCopy := stringCopy(leafName);
    parentPath := CombineToAbsolutePath(splitPath, STRLL_Size(splitPath) - 1);
    STRLL_Free(splitPath);

    parentObj := GetItemFromPath(parentPath);
    kfree(void(parentPath));

    if parentObj = nil then begin
        kfree(void(leafCopy));
        exit;
    end;
    if parentObj^.ItemType <> itVirtualDirectory then begin
        kfree(void(leafCopy));
        exit;
    end;
    ht := PHashMap(parentObj^.Reference);
    if ht = nil then begin
        kfree(void(leafCopy));
        exit;
    end;

    childObj := PVFSItem(core.ds.hashmap.get(ht, leafCopy));
    if childObj = nil then begin
        kfree(void(leafCopy));
        exit;
    end;

    mountNode := mounts;
    while mountNode <> nil do begin
        ancestor := mountNode;
        while ancestor <> nil do begin
            if ancestor = childObj then begin
                kfree(void(leafCopy));
                exit;
            end;
            ancestor := ancestor^.Parent;
        end;
        mountNode := mountNode^.NextMount;
    end;
    { Remove from parent hashmap (frees the hashmap's key copy) }
    core.ds.hashmap.delete(ht, leafCopy, false);
    kfree(void(leafCopy));

    { Recursively free the object tree }
    FreeVFSItemTree(childObj);
    VFS_OnMutation(weDeleted, Path, nil, nil);
end;

Procedure ChangeCurrentDirectoryValue(new : pchar);
var
    ctx : proc.types.PProcessContext;
begin
    debug.tracer.push_trace('driver.storage.vfs.ChangeCurrentDirectoryValue.enter');
    ctx := proc.mgr.CurrentProcess;
    if ctx <> nil then begin
        if ctx^.Cwd <> nil then kfree(void(ctx^.Cwd));
        ctx^.Cwd := stringCopy(new);
    end;
    debug.tracer.push_trace('driver.storage.vfs.ChangeCurrentDirectoryValue.exit');
end;
function PathValid(Path : pchar) : TIsPathValid;
var
    Obj : PVFSItem;
    ObjPath : pchar;
    RelPath : pchar;
    AbsPath : pchar;
    CopyPath : pchar;
    MntPath  : pchar;
    volRel   : pchar;
    pvVol    : PStorage_Volume;
    pvStatus : puint32;
    pvDirList: PLinkedListBase;
    pvSplitRel  : PLinkedListBase;
    pvSegCount  : uint32;
    pvIdx       : uint32;
    pvLeafName  : pchar;
    pvParentDir : pchar;
    pvTmpConcat : pchar;
    pvEntry     : PDirectory_Entry;

begin
    debug.tracer.push_trace('driver.storage.vfs.PathValid.enter');
    PathValid:= pvInvalid;
    volRel := nil;
    Obj:= GetItemFromPathEx(Path, volRel);
    if Obj <> nil then begin
        Case Obj^.ItemType of
            itVirtualDirectory:begin
                PathValid:= pvDirectory;
            end;
            itDrive:begin
                RelPath := volRel;
                volRel := nil; { ownership transferred to RelPath }
                if RelPath = nil then begin
                    RelPath := stringNew(1);
                    RelPath[0] := '/';
                end;
                pvVol := PStorage_Volume(Obj^.Reference);
                if StringEquals(RelPath, '/') then
                    PathValid := pvDirectory
                else if (pvVol^.filesystem <> nil) and (pvVol^.filesystem^.readDirCallback <> nil) then begin
                        { Split RelPath into parent directory and leaf name,
                          then list the parent and look for the leaf entry. }
                        pvSplitRel := STRLL_FromString(RelPath, '/');
                        pvSegCount := STRLL_Size(pvSplitRel);
                        if pvSegCount = 0 then begin
                            PathValid := pvInvalid;
                        end else begin
                            pvLeafName := STRLL_Get(pvSplitRel, pvSegCount - 1);
                            { Build parent directory path from all segments except the last }
                            if pvSegCount <= 1 then begin
                                pvParentDir := stringNew(1);
                                pvParentDir[0] := '/';
                            end else begin
                                pvParentDir := stringNew(0);
                                for pvIdx := 0 to pvSegCount - 2 do begin
                                    if stringSize(pvParentDir) > 0 then begin
                                        pvTmpConcat := stringConcat(pvParentDir, '/');
                                        kfree(void(pvParentDir));
                                        pvParentDir := pvTmpConcat;
                                    end;
                                    pvTmpConcat := stringConcat(pvParentDir, STRLL_Get(pvSplitRel, pvIdx));
                                    kfree(void(pvParentDir));
                                    pvParentDir := pvTmpConcat;
                                end;
                            end;
                            { List parent directory }
                            pvStatus := puint32(kalloc(4));
                            pvStatus^ := 0;
                            pvDirList := pvVol^.filesystem^.readDirCallback(pvVol, pvParentDir, pvStatus);
                            PathValid := pvInvalid;
                            if (pvDirList <> nil) and (pvStatus^ = 0) and (LL_Size(pvDirList) > 0) then begin
                                for pvIdx := 0 to LL_Size(pvDirList) - 1 do begin
                                    pvEntry := PDirectory_Entry(LL_Get(pvDirList, pvIdx));
                                    if (pvEntry <> nil) and (pvEntry^.fileName <> nil) then begin
                                        if stringEquals(pvEntry^.fileName, pvLeafName) then begin
                                            case pvEntry^.entryType of
                                                fileEntry:      PathValid := pvFile;
                                                directoryEntry: PathValid := pvDirectory;
                                                mountEntry:     PathValid := pvDirectory;
                                            end;
                                            break;
                                        end;
                                    end;
                                end;
                                { Free entry file names and list }
                                for pvIdx := 0 to LL_Size(pvDirList) - 1 do begin
                                    pvEntry := PDirectory_Entry(LL_Get(pvDirList, pvIdx));
                                    if (pvEntry <> nil) and (pvEntry^.fileName <> nil) then
                                        kfree(void(pvEntry^.fileName));
                                end;
                                LL_Free(pvDirList);
                            end else if pvDirList <> nil then
                                LL_Free(pvDirList);
                            kfree(puint32(pvStatus));
                            kfree(void(pvParentDir));
                        end;
                        STRLL_Free(pvSplitRel);
                end else
                    PathValid := pvInvalid;
                kfree(void(RelPath));
            end; 
            itDevice:begin
                PathValid:= pvFile;
            end;
            itFile, itVirtualFile:begin
                PathValid:= pvFile;
            end; 
            itMount:begin
                { Get the absolute path of this object, i.e. /mnt/mount1 }
                ObjPath:= getAbsolutePath(Obj);                      
                { Make our path relative, i.e. /mnt/mount1/myfile becomes /myfile }
                RelPath:= makeRelative(Path, ObjPath);
                if RelPath = nil then begin
                    kfree(void(ObjPath));
                    PathValid:= pvInvalid;
                    debug.tracer.push_trace('driver.storage.vfs.PathValid.exit');
                    exit;
                end;
                { Grab the Redirect Path i.e. /disk/disk1 }
                MntPath:= PVFSMount(Obj^.Reference)^.Path;
                if MntPath = nil then begin
                    kfree(void(RelPath));
                    kfree(void(ObjPath));
                    PathValid := pvInvalid;
                    debug.tracer.push_trace('driver.storage.vfs.PathValid.exit');
                    exit;
                end;
                { Ensure that if there isn't a '/' between the RelPath & MntPath we add one }
                If (StringSize(MntPath) > 0) and
                   (MntPath[StringSize(MntPath)-1] <> '/') and (RelPath[0] <> '/') then
                    CopyPath:= StringConcat(MntPath, '/')
                else
                    CopyPath:= StringCopy(MntPath);
                { Concat CopyPath + RelPath, i.e. above examples would become /disk/disk1/myfile }
                AbsPath:= StringConcat(CopyPath, RelPath);
                { Recursively call PathValid on our new path }
                PathValid:= PathValid(AbsPath);
                { Free everything we allocated }
                kfree(void(AbsPath));
                kfree(void(RelPath));
                kfree(void(CopyPath));
                kfree(void(ObjPath));
            end;
        end;
    end;
    if volRel <> nil then kfree(void(volRel));
    debug.tracer.push_trace('driver.storage.vfs.PathValid.exit');
end;

function ChangeDirectory(Path : pchar) : TIsPathValid;
var
    TempPath : pchar;
    AbsPath : pchar;
    Validity : TIsPathValid;

begin
    debug.tracer.push_trace('driver.storage.vfs.ChangeDirectory.enter');
    TempPath:= MakeAbsolutePath(Path);
    AbsPath:= evaluatePath(TempPath);
    kfree(void(TempPath));
    Validity:= PathValid(AbsPath);
    if (Validity = pvDirectory) then begin
        ChangeCurrentDirectoryValue(AbsPath);
    end;
    ChangeDirectory:= Validity;
    kfree(void(AbsPath));
    debug.tracer.push_trace('driver.storage.vfs.ChangeDirectory.exit');
end;
function GetWorkingDirectory : pchar;
var
    cwd : pchar;
begin
    debug.tracer.push_trace('driver.storage.vfs.GetWorkingDirectory.enter');
    { Return a heap-allocated copy so callers cannot hold a dangling pointer after a cd.
      Caller must kfree() the returned pchar when done. }
    cwd := nil;
    if (proc.mgr.CurrentProcess <> nil) and
       (proc.mgr.CurrentProcess^.Cwd <> nil) then
        cwd := proc.mgr.CurrentProcess^.Cwd;
    if cwd <> nil then
        GetWorkingDirectory := stringCopy(cwd)
    else
        GetWorkingDirectory := nil;
    debug.tracer.push_trace('driver.storage.vfs.GetWorkingDirectory.exit');
end;
function ResolvePathFrom(Path : pchar; BaseDir : pchar) : TIsPathValid;
var
    TempPath : pchar;
    AbsPath  : pchar;
begin
    TempPath := MakeAbsolutePathFrom(Path, BaseDir);
    AbsPath := evaluatePath(TempPath);
    kfree(void(TempPath));
    ResolvePathFrom := PathValid(AbsPath);
    kfree(void(AbsPath));
end;
function ChangeDirectoryFrom(Path : pchar; BaseDir : pchar; var NewDir : pchar) : TIsPathValid;
var
    TempPath : pchar;
    AbsPath  : pchar;
    Validity : TIsPathValid;
begin
    TempPath := MakeAbsolutePathFrom(Path, BaseDir);
    AbsPath := evaluatePath(TempPath);
    kfree(void(TempPath));
    Validity := PathValid(AbsPath);
    if Validity = pvDirectory then
        NewDir := AbsPath
    else begin
        NewDir := nil;
        kfree(void(AbsPath));
    end;
    ChangeDirectoryFrom := Validity;
end;

function CreateSymlink(LinkPath : pchar; TargetPath : pchar) : TError;
var
    parentObj   : PVFSItem;
    linkObj     : PVFSItem;
    ht          : PHashMap;
    splitPath   : PLinkedListBase;
    linkName    : pchar;
    parentPath  : pchar;
    targetCopy  : pchar;
begin
    debug.tracer.push_trace('driver.storage.vfs.CreateSymlink.enter');
    CreateSymlink := eUnknown;

    if (LinkPath = nil) or (TargetPath = nil) then begin
        CreateSymlink := eInvalidArgument;
        exit;
    end;

    { Split link path into parent + leaf name }
    splitPath := STRLL_FromString(LinkPath, '/');
    if STRLL_Size(splitPath) = 0 then begin
        STRLL_Free(splitPath);
        CreateSymlink := eInvalidPath;
        exit;
    end;

    linkName := STRLL_Get(splitPath, STRLL_Size(splitPath) - 1);
    parentPath := CombineToAbsolutePath(splitPath, STRLL_Size(splitPath) - 1);

    parentObj := GetItemFromPath(parentPath);
    if parentObj = nil then begin
        kfree(void(parentPath));
        STRLL_Free(splitPath);
        CreateSymlink := eInvalidPath;
        exit;
    end;

    if parentObj^.ItemType <> itVirtualDirectory then begin
        kfree(void(parentPath));
        STRLL_Free(splitPath);
        CreateSymlink := eNotADirectory;
        exit;
    end;

    ht := PHashMap(parentObj^.Reference);
    if ht = nil then begin
        kfree(void(parentPath));
        STRLL_Free(splitPath);
        CreateSymlink := eUnknown;
        exit;
    end;

    { Check for existing entry with same name }
    if core.ds.hashmap.get(ht, linkName) <> nil then begin
        kfree(void(parentPath));
        STRLL_Free(splitPath);
        CreateSymlink := eAlreadyExists;
        exit;
    end;

    targetCopy := stringCopy(TargetPath);

    linkObj := PVFSItem(kalloc(sizeof(TVFSItem)));
    linkObj^.Parent     := parentObj;
    linkObj^.ItemName := stringCopy(linkName);
    linkObj^.ItemType := itSymlink;
    linkObj^.Reference  := void(targetCopy);
    linkObj^.FileSize   := 0;

    core.ds.hashmap.add(ht, stringCopy(linkName), void(linkObj));
    CreateSymlink := eNone;

    VFS_OnMutation(weCreated, LinkPath, nil, nil);

    kfree(void(parentPath));
    STRLL_Free(splitPath);
    debug.tracer.push_trace('driver.storage.vfs.CreateSymlink.exit');
end;

{ ===================== Device Nodes ======================================== }

function RegisterDevice(Path : pchar; Ops : PVFSDeviceOps; DevData : pointer) : TError;
var
    parentObj  : PVFSItem;
    devObj     : PVFSItem;
    devInfo    : PVFSDevice;
    opsCopy    : PVFSDeviceOps;
    ht         : PHashMap;
    splitPath  : PLinkedListBase;
    devName    : pchar;
    parentPath : pchar;
begin
    debug.tracer.push_trace('driver.storage.vfs.RegisterDevice.enter');
    RegisterDevice := eUnknown;

    if (Path = nil) or (Ops = nil) then begin
        RegisterDevice := eInvalidArgument;
        exit;
    end;

    splitPath := STRLL_FromString(Path, '/');
    if STRLL_Size(splitPath) = 0 then begin
        STRLL_Free(splitPath);
        RegisterDevice := eInvalidPath;
        exit;
    end;

    devName := STRLL_Get(splitPath, STRLL_Size(splitPath) - 1);
    parentPath := CombineToAbsolutePath(splitPath, STRLL_Size(splitPath) - 1);

    parentObj := GetItemFromPath(parentPath);
    if parentObj = nil then begin
        kfree(void(parentPath));
        STRLL_Free(splitPath);
        RegisterDevice := eDirectoryDoesNotExist;
        exit;
    end;

    if parentObj^.ItemType <> itVirtualDirectory then begin
        kfree(void(parentPath));
        STRLL_Free(splitPath);
        RegisterDevice := eNotADirectory;
        exit;
    end;

    ht := PHashMap(parentObj^.Reference);
    if ht = nil then begin
        kfree(void(parentPath));
        STRLL_Free(splitPath);
        exit;
    end;

    { Duplicate check }
    if core.ds.hashmap.get(ht, devName) <> nil then begin
        kfree(void(parentPath));
        STRLL_Free(splitPath);
        RegisterDevice := eAlreadyExists;
        exit;
    end;

    { Deep-copy the ops table so caller's record lifetime doesn't matter }
    opsCopy := PVFSDeviceOps(kalloc(sizeof(TVFSDeviceOps)));
    opsCopy^.Read  := Ops^.Read;
    opsCopy^.Write := Ops^.Write;
    opsCopy^.Size  := Ops^.Size;

    { Create the device info record }
    devInfo := PVFSDevice(kalloc(sizeof(TVFSDevice)));
    devInfo^.Ops     := opsCopy;
    devInfo^.DevData := DevData;

    { Create the VFS node }
    devObj := PVFSItem(kalloc(sizeof(TVFSItem)));
    devObj^.Parent     := parentObj;
    devObj^.ItemName := stringCopy(devName);
    devObj^.ItemType := itDevice;
    devObj^.Reference  := void(devInfo);
    devObj^.FileSize   := 0;

    core.ds.hashmap.add(ht, stringCopy(devName), void(devObj));
    RegisterDevice := eNone;

    kfree(void(parentPath));
    STRLL_Free(splitPath);
    debug.tracer.push_trace('driver.storage.vfs.RegisterDevice.exit');
end;

function CreateDirectory(Path : pchar; Error : PError) : TError;
var
    vol      : PStorage_Volume;
    dir      : pchar;
    dirName  : pchar;
    status   : puint32;
    errCode  : TError;
begin
    debug.tracer.push_trace('driver.storage.vfs.CreateDirectory.enter');
    CreateDirectory := eUnknown;
    if Error <> nil then Error^ := eUnknown;

    if Path = nil then begin
        CreateDirectory := eInvalidArgument;
        if Error <> nil then Error^ := eInvalidArgument;
        debug.tracer.push_trace('driver.storage.vfs.CreateDirectory.exit');
        exit;
    end;

    if not ResolveItemPath(Path, PPStorage_Volume(@vol), PPChar(@dir), PPChar(@dirName), nil) then begin
        CreateDirectory := eInvalidPath;
        if Error <> nil then Error^ := eInvalidPath;
        debug.tracer.push_trace('driver.storage.vfs.CreateDirectory.exit');
        exit;
    end;

    if (vol^.filesystem = nil) or (vol^.filesystem^.createDirCallback = nil) then begin
        CreateDirectory := eNotSupported;
        if Error <> nil then Error^ := eNotSupported;
        kfree(void(dir));
        kfree(void(dirName));
        debug.tracer.push_trace('driver.storage.vfs.CreateDirectory.exit');
        exit;
    end;

    status := puint32(kalloc(4));
    status^ := 0;

    vol^.filesystem^.createDirCallback(vol, dir, dirName, $10, status);
    errCode := TError(status^);

    CreateDirectory := errCode;
    if Error <> nil then Error^ := errCode;

    if errCode = eNone then
        VFS_OnMutation(weCreated, Path, nil, vol);

    kfree(puint32(status));
    kfree(void(dir));
    kfree(void(dirName));
    debug.tracer.push_trace('driver.storage.vfs.CreateDirectory.exit');
end;

function VolumeCanDispatch(volume : PStorage_Volume) : Boolean;
begin
    VolumeCanDispatch := False;
    if (volume = nil) or (volume^.filesystem = nil) then exit;
    if volume^.VFSDetaching or driver.storage.vol.mgr.volume_is_busy(volume) then exit;
    if volume^.device <> nil then
        VolumeCanDispatch := not volume^.device^.metadataBusy
    else
        VolumeCanDispatch :=
            (volume^.lifecycleFlags and STORAGE_VOLUME_FLAG_DEVICELESS) <> 0;
end;

end.
