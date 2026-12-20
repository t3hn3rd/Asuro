unit driver.storage.fs.layerfs;

interface

uses
    core.ds.hashmap,
    driver.storage.types,
    driver.storage.vfs;

type
    PLayerSource = ^TLayerSource;
    TLayerSource = record
        Next : PLayerSource;
        Root : PChar;
        VolumePath : PChar;
        ISO : Boolean;
        Writable : Boolean;
    end;

    PLayerFile = ^TLayerFile;
    TLayerFile = record
        Next : PLayerFile;
        Path : PChar;
        Data : PUInt8;
        Length : uint32;
        Identity : Pointer;
    end;

    TLayerView = record
        First, Last : PLayerSource;
        Priority : PLayerSource;
        VirtualFiles : PLayerFile;
    end;

{ A zero-initialized view accepts sources in lookup priority order. }
function AddSource(var view : TLayerView; root : PChar) : TError;
procedure ClearSources(var view : TLayerView);
{ Register immutable contents before publishing the view to running processes. }
function AddVirtualFile(var view : TLayerView; path : PChar; data : PUInt8;
                        length : uint32; identity : Pointer) : TError;
function VirtualFileIdentity(const view : TLayerView; path : PChar) : Pointer;

{ Paths are absolute within the view. The caller frees any returned backing path.
  Virtual files and implicit virtual directories have no backing path. }
function ResolveEntry(const view : TLayerView; path : PChar;
                      var sourcePath : PChar; var kind : TIsPathValid) : TError;
{ The caller releases a successful listing with FreeDirectoryListing. }
function ListEntries(const view : TLayerView; path : PChar;
                     var entries : PHashMap) : TError;
{ Both records must remain valid while the view is mounted. }
function MountView(path : PChar; var volume : TStorage_Volume;
                   var view : TLayerView) : TRegError;
function AddBinVirtualFile(path : PChar; data : PUInt8; length : uint32;
                           identity : Pointer) : TError;
function OpenBinVirtualIdentity(handle : TFileHandle) : Pointer;
function ConfigureView(var view : TLayerView; name, directory : PChar) : TError;
procedure ConfigureBin;
procedure UnitTest;

implementation

uses
    boot.mgr,
    core.ds.lists,
    core.strings,
    core.util,
    driver.storage.vol.mgr,
    io.syslog,
    memory.heap,
    test.harness;

var
    binView : TLayerView;
    binVolume : TStorage_Volume;
    binMounted : Boolean;
    layerFilesystem : TFilesystem;
    copySequence : uint32;

function AddSource(var view : TLayerView; root : PChar) : TError;
var
    source : PLayerSource;
begin
    if (root = nil) or (root^ <> '/') then exit(eInvalidPath);
    if PathValid(root) <> pvDirectory then exit(eDirectoryDoesNotExist);
    source := view.First;
    while source <> nil do begin
        if stringEquals(source^.Root, root) then exit(eAlreadyExists);
        source := source^.Next;
    end;
    source := PLayerSource(kalloc(SizeOf(TLayerSource)));
    if source = nil then exit(eOutOfMemory);
    source^.Root := stringCopy(root);
    if source^.Root = nil then begin
        kfree(void(source));
        exit(eOutOfMemory);
    end;
    source^.Next := nil;
    source^.ISO := false;
    source^.Writable := false;
    source^.VolumePath := nil;
    if view.Last = nil then view.First := source
    else view.Last^.Next := source;
    view.Last := source;
    AddSource := eNone;
end;

procedure ClearSources(var view : TLayerView);
var
    source : PLayerSource;
    item : PLayerFile;
begin
    while view.First <> nil do begin
        source := view.First;
        view.First := source^.Next;
        kfree(void(source^.Root));
        kfree(void(source^.VolumePath));
        kfree(void(source));
    end;
    view.Last := nil;
    view.Priority := nil;
    while view.VirtualFiles <> nil do begin
        item := view.VirtualFiles;
        view.VirtualFiles := item^.Next;
        kfree(void(item^.Path));
        kfree(void(item^.Data));
        kfree(void(item));
    end;
end;

function DescendsFrom(path, directory : PChar) : Boolean;
var
    length : uint32;
begin
    length := stringSize(directory);
    if stringEquals(directory, '/') then exit(path[1] <> #0);
    DescendsFrom := stringStartsWith(path, directory) and (path[length] = '/');
end;

function FindVirtualFile(const view : TLayerView; path : PChar) : PLayerFile;
var
    item : PLayerFile;
begin
    item := view.VirtualFiles;
    while item <> nil do begin
        if stringEquals(item^.Path, path) then exit(item);
        item := item^.Next;
    end;
    FindVirtualFile := nil;
end;

function VirtualFileIdentity(const view : TLayerView; path : PChar) : Pointer;
var
    item : PLayerFile;
begin
    item := FindVirtualFile(view, path);
    if item = nil then exit(nil);
    VirtualFileIdentity := item^.Identity;
end;

function BackingPath(source : PLayerSource; path : PChar) : PChar;
begin
    if path[1] = #0 then exit(stringCopy(source^.Root));
    if stringEndsWith(source^.Root, '/') then
        path := PChar(uint32(path) + 1);
    BackingPath := stringConcat(source^.Root, path);
end;

function AddVirtualFile(var view : TLayerView; path : PChar; data : PUInt8;
                        length : uint32; identity : Pointer) : TError;
var
    item : PLayerFile;
    source : PLayerSource;
    candidate : PChar;
    index, start : uint32;
    kind : TIsPathValid;
begin
    if (path = nil) or (path^ <> '/') then exit(eInvalidPath);
    if (length <> 0) and (data = nil) then exit(eInvalidArgument);
    start := 1;
    index := start;
    repeat
        if path[index] in ['/', #0] then begin
            if (index = start) or
               ((path[start] = '.') and ((index - start = 1) or
                ((index - start = 2) and (path[start + 1] = '.')))) then exit(eInvalidPath);
            start := index + 1;
        end;
        if path[index] = #0 then break;
        Inc(index);
    until false;
    item := view.VirtualFiles;
    while item <> nil do begin
        if stringEquals(item^.Path, path) or DescendsFrom(item^.Path, path) or
           DescendsFrom(path, item^.Path) then exit(eAlreadyExists);
        item := item^.Next;
    end;

    source := view.First;
    while source <> nil do begin
        candidate := BackingPath(source, path);
        if candidate = nil then exit(eOutOfMemory);
        kind := PathValid(candidate);
        kfree(void(candidate));
        if kind <> pvInvalid then begin
            if source^.ISO then begin
                io.syslog.logln('layerfs', path);
                exit(eAlreadyExists);
            end;
            io.syslog.logln('layerfs', 'A backing entry is hidden by a virtual file.');
            io.syslog.logln('layerfs', path);
        end;
        source := source^.Next;
    end;

    item := PLayerFile(kalloc(SizeOf(TLayerFile)));
    if item = nil then exit(eOutOfMemory);
    item^.Path := stringCopy(path);
    if item^.Path = nil then begin
        kfree(void(item));
        exit(eOutOfMemory);
    end;
    if length <> 0 then begin
        item^.Data := PUInt8(kalloc(length));
        if item^.Data = nil then begin
            kfree(void(item^.Path));
            kfree(void(item));
            exit(eOutOfMemory);
        end;
        memcpy(uint32(data), uint32(item^.Data), length);
    end;
    item^.Length := length;
    item^.Identity := identity;
    item^.Next := view.VirtualFiles;
    view.VirtualFiles := item;
    AddVirtualFile := eNone;
end;

function FindEntry(const view : TLayerView; path : PChar;
                   var sourcePath : PChar; var kind : TIsPathValid) : TError;
var
    source : PLayerSource;
    item : PLayerFile;
begin
    sourcePath := nil;
    kind := pvInvalid;
    item := view.VirtualFiles;
    while item <> nil do begin
        if stringEquals(item^.Path, path) then begin
            kind := pvFile;
            exit(eNone);
        end;
        if DescendsFrom(item^.Path, path) then begin
            kind := pvDirectory;
            exit(eNone);
        end;
        item := item^.Next;
    end;
    source := view.First;
    while source <> nil do begin
        sourcePath := BackingPath(source, path);
        if sourcePath = nil then exit(eOutOfMemory);
        kind := PathValid(sourcePath);
        if kind <> pvInvalid then exit(eNone);
        kfree(void(sourcePath));
        sourcePath := nil;
        source := source^.Next;
    end;
    FindEntry := eFileDoesNotExist;
end;

function ResolveEntry(const view : TLayerView; path : PChar;
                      var sourcePath : PChar; var kind : TIsPathValid) : TError;
var
    prefix : PChar;
    index, start : uint32;
    status : TError;
begin
    sourcePath := nil;
    kind := pvInvalid;
    if (path = nil) or (path^ <> '/') then exit(eInvalidPath);
    if path[1] = #0 then exit(FindEntry(view, path, sourcePath, kind));
    prefix := stringCopy(path);
    if prefix = nil then exit(eOutOfMemory);
    start := 1;
    index := start;
    status := eNone;
    while path[index] <> #0 do begin
        if path[index] = '/' then begin
            if (index = start) or
               ((path[start] = '.') and ((index - start = 1) or
                ((index - start = 2) and (path[start + 1] = '.')))) then begin
                status := eInvalidPath;
                break;
            end;
            prefix[index] := #0;
            status := FindEntry(view, prefix, sourcePath, kind);
            prefix[index] := '/';
            kfree(void(sourcePath));
            sourcePath := nil;
            if status <> eNone then break;
            if kind <> pvDirectory then begin
                status := eNotADirectory;
                break;
            end;
            start := index + 1;
        end;
        Inc(index);
    end;
    kfree(void(prefix));
    if status <> eNone then begin
        kind := pvInvalid;
        exit(status);
    end;
    if (index = start) or
       ((path[start] = '.') and ((index - start = 1) or
        ((index - start = 2) and (path[start + 1] = '.')))) then begin
        kind := pvInvalid;
        exit(eInvalidPath);
    end;
    ResolveEntry := FindEntry(view, path, sourcePath, kind);
end;

type
    PMergeContext = ^TMergeContext;
    TMergeContext = record
        Entries : PHashMap;
        Status : TError;
    end;

procedure MergeEntry(key : PChar; data, context : void);
var
    merge           : PMergeContext;
    original, entry : PVFSObject;
    targetSize      : uint32;

begin
    merge := PMergeContext(context);
    if (merge^.Status <> eNone) or (data = nil) or
       (core.ds.hashmap.get(merge^.Entries, key) <> nil) then exit;
    original := PVFSObject(data);
    entry := PVFSObject(kalloc(SizeOf(TVFSObject)));
    if entry = nil then begin
        merge^.Status := eOutOfMemory;
        exit;
    end;
    entry^ := original^;
    entry^.ObjectName := PChar(kalloc(stringSize(key) + 1));
    if entry^.ObjectName = nil then begin
        kfree(void(entry));
        merge^.Status := eOutOfMemory;
        exit;
    end;
    memcpy(uint32(key), uint32(entry^.ObjectName), stringSize(key) + 1);
    { A listing owns its symbolic link target. The source listing is released
      immediately after merging, so the merged entry must own a separate copy. }
    if (original^.ObjectType = otSYMLINK) and (original^.Reference <> nil) then begin
        targetSize := stringSize(PChar(original^.Reference)) + 1;
        entry^.Reference := void(kalloc(targetSize));
        if entry^.Reference = nil then begin
            kfree(void(entry^.ObjectName));
            kfree(void(entry));
            merge^.Status := eOutOfMemory;
            exit;
        end;
        memcpy(uint32(original^.Reference), uint32(entry^.Reference), targetSize);
    end;
    core.ds.hashmap.add(merge^.Entries, key, void(entry));
end;

procedure MergeVirtualEntries(const view : TLayerView; path : PChar;
                              var merge : TMergeContext);
var
    item : PLayerFile;
    start, finish : uint32;
    name : PChar;
    entry : TVFSObject;
begin
    start := stringSize(path);
    if start > 1 then Inc(start);
    item := view.VirtualFiles;
    while (item <> nil) and (merge.Status = eNone) do begin
        if DescendsFrom(item^.Path, path) then begin
            finish := start;
            while not (item^.Path[finish] in ['/', #0]) do Inc(finish);
            name := stringSub(item^.Path, start, finish - start);
            if name = nil then begin
                merge.Status := eOutOfMemory;
                exit;
            end;
            memset(uint32(@entry), 0, SizeOf(entry));
            if item^.Path[finish] = '/' then entry.ObjectType := otDIRECTORY
            else begin
                entry.ObjectType := otFILE;
                entry.FileSize := item^.Length;
            end;
            MergeEntry(name, void(@entry), void(@merge));
            kfree(void(name));
        end;
        item := item^.Next;
    end;
end;

function ListEntries(const view : TLayerView; path : PChar;
                     var entries : PHashMap) : TError;
var
    merge : TMergeContext;
    source : PLayerSource;
    sourcePath : PChar;
    kind : TIsPathValid;
    listing : PHashMap;
    status : TError;
begin
    entries := nil;
    status := ResolveEntry(view, path, sourcePath, kind);
    kfree(void(sourcePath));
    if status <> eNone then exit(status);
    if kind <> pvDirectory then exit(eNotADirectory);
    merge.Entries := core.ds.hashmap.new;
    if merge.Entries = nil then exit(eOutOfMemory);
    merge.Status := eNone;
    MergeVirtualEntries(view, path, merge);
    source := view.First;
    while (source <> nil) and (merge.Status = eNone) do begin
        sourcePath := BackingPath(source, path);
        if sourcePath = nil then begin
            merge.Status := eOutOfMemory;
            break;
        end;
        if PathValid(sourcePath) = pvDirectory then begin
            listing := GetDirectoryListingFrom(sourcePath, '/');
            if listing = nil then merge.Status := eIOError
            else core.ds.hashmap.forEach(listing, @MergeEntry, void(@merge));
            FreeDirectoryListing(listing);
        end;
        kfree(void(sourcePath));
        source := source^.Next;
    end;
    if merge.Status = eNone then entries := merge.Entries
    else FreeDirectoryListing(merge.Entries);
    ListEntries := merge.Status;
end;

type
    PLayerView = ^TLayerView;
    PListingContext = ^TListingContext;
    TListingContext = record
        List : PLinkedListBase;
        Status : TError;
    end;
    PLayerHandle = ^TLayerHandle;
    TLayerHandle = record
        Backing : PChar;
        VirtualFile : PLayerFile;
    end;

function ViewPath(directory, name : PChar) : PChar;
var
    path, prefix : PChar;
begin
    ViewPath := nil;
    if (directory = nil) or (directory^ = #0) then path := stringCopy('/')
    else if directory^ = '/' then path := stringCopy(directory)
    else path := stringConcat('/', directory);
    if (path = nil) or (name = nil) then exit(path);
    if stringEndsWith(path, '/') then prefix := path
    else begin
        prefix := stringConcat(path, '/');
        kfree(void(path));
        if prefix = nil then exit;
    end;
    ViewPath := stringConcat(prefix, name);
    kfree(void(prefix));
end;

procedure AddDirectoryEntry(key : PChar; data, context : void);
var
    listing : PListingContext;
    obj : PVFSObject;
    entry : PDirectory_Entry;
    name : PChar;
begin
    listing := PListingContext(context);
    if listing^.Status <> eNone then exit;
    if stringEquals(key, '.') or stringEquals(key, '..') then exit;
    obj := PVFSObject(data);
    name := stringCopy(key);
    if name = nil then begin
        listing^.Status := eOutOfMemory;
        exit;
    end;
    entry := PDirectory_Entry(LL_Add(listing^.List));
    if entry = nil then begin
        kfree(void(name));
        listing^.Status := eOutOfMemory;
        exit;
    end;
    entry^.fileName := name;
    entry^.fileSize := obj^.FileSize;
    if obj^.ObjectType in [otVDIRECTORY, otDIRECTORY, otMOUNT, otDRIVE] then
        entry^.entryType := directoryEntry
    else entry^.entryType := fileEntry;
    entry^.modifiedDate := 0;
    entry^.modifiedTime := 0;
    entry^.attributes := 0;
end;

function ReadDirectory(volume : PStorage_Volume; directory : PChar;
                       status : PUInt32) : PLinkedListBase;
var
    path : PChar;
    entries : PHashMap;
    listing : TListingContext;
    index : uint32;
    entry : PDirectory_Entry;
begin
    ReadDirectory := nil;
    path := ViewPath(directory, nil);
    if path = nil then begin
        status^ := Ord(eOutOfMemory);
        exit;
    end;
    listing.Status := ListEntries(PLayerView(volume^.fsPrivate)^, path, entries);
    kfree(void(path));
    if listing.Status <> eNone then begin
        status^ := Ord(listing.Status);
        exit;
    end;
    listing.List := LL_New(SizeOf(TDirectory_Entry));
    if listing.List = nil then listing.Status := eOutOfMemory
    else core.ds.hashmap.forEach(entries, @AddDirectoryEntry, void(@listing));
    FreeDirectoryListing(entries);
    if listing.Status = eNone then ReadDirectory := listing.List
    else if listing.List <> nil then begin
        index := 0;
        while index < LL_Size(listing.List) do begin
            entry := PDirectory_Entry(LL_Get(listing.List, index));
            kfree(void(entry^.fileName));
            Inc(index);
        end;
        LL_Free(listing.List);
    end;
    status^ := Ord(listing.Status);
end;
function EnsureBackingParents(path : PChar) : TError;
var
    index : uint32;
    kind : TIsPathValid;
    status : TError;
begin
    index := 1;
    while path[index] <> #0 do begin
        if path[index] = '/' then begin
            path[index] := #0;
            kind := PathValid(path);
            status := eNone;
            if kind = pvInvalid then begin
                status := CreateDirectory(path, nil);
                if (status <> eNone) and (PathValid(path) = pvDirectory) then
                    status := eNone;
            end else if kind <> pvDirectory then status := eNotADirectory;
            path[index] := '/';
            if status <> eNone then exit(status);
        end;
        Inc(index);
    end;
    EnsureBackingParents := eNone;
end;

function OpenCopyFile(target : PChar; var temporary, leaf : PChar;
                      var output : TFileHandle) : TError;
const
    HEX_DIGITS : PChar = '0123456789ABCDEF';
var
    name : array[0..12] of Char;
    prefix : PChar;
    index, separator, sequence : uint32;
    status : TError;
    first : Char;
begin
    temporary := nil;
    output := 0;
    separator := 0;
    index := 0;
    while target[index] <> #0 do begin
        if target[index] = '/' then separator := index;
        Inc(index);
    end;
    leaf := PChar(uint32(target) + separator + 1);
    first := leaf^;
    leaf^ := #0;
    prefix := stringCopy(target);
    leaf^ := first;
    if prefix = nil then exit(eOutOfMemory);

    name[0] := 'L';
    name[8] := '.';
    name[9] := 'T';
    name[10] := 'M';
    name[11] := 'P';
    name[12] := #0;
    repeat
        asm pushf; cli end;
        Inc(copySequence);
        sequence := copySequence;
        asm popf end;
        for index := 1 to 7 do begin
            name[index] := HEX_DIGITS[sequence and $F];
            sequence := sequence shr 4;
        end;
        kfree(void(temporary));
        temporary := stringConcat(prefix, @name[0]);
        if temporary = nil then break;
    until (PathValid(temporary) = pvInvalid) and not stringEqualsCI(temporary, target);
    kfree(void(prefix));
    if temporary = nil then exit(eOutOfMemory);
    output := OpenFile(temporary, omCreate, @status);
    OpenCopyFile := status;
end;

function CopyBackingFile(backing, target : PChar) : TError;
const
    COPY_BUFFER_SIZE = 4096;
var
    input, output : TFileHandle;
    size, offset, chunk : uint32;
    buffer : PUInt8;
    temporary, leaf : PChar;
    status : TError;
begin
    input := OpenFile(backing, omRead, @status);
    if input = 0 then exit(status);
    buffer := PUInt8(kalloc(COPY_BUFFER_SIZE));
    if buffer = nil then begin
        CloseFile(input);
        exit(eOutOfMemory);
    end;
    status := OpenCopyFile(target, temporary, leaf, output);
    if output <> 0 then begin
        size := FileSizeFromHandle(input);
        offset := 0;
        if size = 0 then WriteFile(output, 0, buffer, 0);
        while (status = eNone) and (offset < size) do begin
            chunk := size - offset;
            if chunk > COPY_BUFFER_SIZE then chunk := COPY_BUFFER_SIZE;
            if (ReadFile(input, offset, buffer, chunk) <> chunk) or
               (WriteFile(output, offset, buffer, chunk) <> chunk) then status := eIOError
            else Inc(offset, chunk);
        end;
        CloseFile(output);
        if status = eNone then begin
            if PathValid(target) = pvFile then status := eAlreadyExists
            else status := RenameFile(temporary, leaf, nil);
        end;
        if status <> eNone then DeleteFile(temporary, nil);
        if status = eAlreadyExists then status := eNone;
    end;
    kfree(void(temporary));
    kfree(void(buffer));
    CloseFile(input);
    CopyBackingFile := status;
end;

function SelectWriteBacking(const view : TLayerView; path : PChar;
                            var backing : PChar) : TError;
var
    source : PLayerSource;
    target : PChar;
    status : TError;
begin
    if backing <> nil then begin
        source := view.First;
        while source <> nil do begin
            if DescendsFrom(backing, source^.Root) then begin
                if source^.Writable then exit(eNone);
                break;
            end;
            source := source^.Next;
        end;
    end;
    if (view.Priority = nil) or not view.Priority^.Writable then exit(eReadOnly);
    target := BackingPath(view.Priority, path);
    if target = nil then exit(eOutOfMemory);
    status := EnsureBackingParents(target);
    if (status = eNone) and (backing <> nil) then
        status := CopyBackingFile(backing, target);
    if status = eNone then begin
        kfree(void(backing));
        backing := target;
    end else kfree(void(target));
    SelectWriteBacking := status;
end;

function OpenLayerFile(volume : PStorage_Volume; directory, name : PChar;
                       writable, allowCreate : Boolean; var size : uint32;
                       var status : TError) : Pointer;
var
    path, backing : PChar;
    kind : TIsPathValid;
    handle : TFileHandle;
    context : PLayerHandle;
    item : PLayerFile;
    view : PLayerView;
    empty : uint8;
begin
    OpenLayerFile := nil;
    size := 0;
    status := eOutOfMemory;
    path := ViewPath(directory, name);
    if path = nil then exit;
    view := PLayerView(volume^.fsPrivate);
    status := ResolveEntry(view^, path, backing, kind);
    item := FindVirtualFile(view^, path);
    if status = eNone then begin
        if kind <> pvFile then status := eInvalidFileName
        else if writable and (item <> nil) then status := eReadOnly;
    end else if (status = eFileDoesNotExist) and allowCreate then status := eNone;

    context := nil;
    if status = eNone then begin
        context := PLayerHandle(kalloc(SizeOf(TLayerHandle)));
        if context = nil then status := eOutOfMemory;
    end;
    if (status = eNone) and writable then
        status := SelectWriteBacking(view^, path, backing);
    kfree(void(path));
    if (status = eNone) and (item <> nil) then size := item^.Length;
    if (status = eNone) and (item = nil) then begin
        if kind = pvFile then handle := OpenFile(backing, omRead, @status)
        else begin
            handle := OpenFile(backing, omCreate, @status);
            if handle <> 0 then begin
                empty := 0;
                WriteFile(handle, 0, @empty, 0);
                if PathValid(backing) <> pvFile then status := eIOError;
            end;
        end;
        if handle <> 0 then begin
            size := FileSizeFromHandle(handle);
            CloseFile(handle);
        end;
    end;
    if status <> eNone then begin
        kfree(void(context));
        kfree(void(backing));
        exit;
    end;
    context^.Backing := backing;
    context^.VirtualFile := item;
    OpenLayerFile := context;
end;

procedure CloseLayerFile(context : Pointer);
begin
    if context = nil then exit;
    kfree(void(PLayerHandle(context)^.Backing));
    kfree(void(context));
end;

function ReadLayerFileStatus(volume : PStorage_Volume; directory, name : PChar; offset : uint32; buffer : PUInt32; length : uint32; context : Pointer; var transferred : uint32) : TError;
var
    handle : TFileHandle;
    state  : PLayerHandle;
    item   : PLayerFile;
    status : TError;

begin
    transferred := 0;
    if context = nil then exit(eInvalidHandle);
    state := PLayerHandle(context);
    item := state^.VirtualFile;
    if item <> nil then begin
        if length = 0 then exit(eNone);
        if offset >= item^.Length then exit(eEndOfData);
        if length > item^.Length - offset then length := item^.Length - offset;
        memcpy(uint32(item^.Data) + offset, uint32(buffer), length);
        transferred := length;
        exit(eNone);
    end;
    handle := OpenFile(state^.Backing, omRead, @status);
    if handle = 0 then exit(status);
    ReadLayerFileStatus := ReadFileEx(handle, offset, PUInt8(buffer), length, transferred);
    CloseFile(handle);
end;

function ReadLayerFile(volume : PStorage_Volume; directory, name : PChar; offset : uint32; buffer : PUInt32; length : uint32; context : Pointer) : uint32;
var
    transferred : uint32;

begin
    ReadLayerFile := 0;
    if ReadLayerFileStatus(volume, directory, name, offset, buffer, length, context, transferred) = eNone then ReadLayerFile := transferred;
end;

function WriteLayerFileStatus(volume : PStorage_Volume; directory, name : PChar; offset : uint32; buffer : PUInt32; length : uint32; context : Pointer; var transferred : uint32) : TError;
var
    handle : TFileHandle;
    status : TError;

begin
    transferred := 0;
    if context = nil then exit(eInvalidHandle);
    if PLayerHandle(context)^.Backing = nil then exit(eReadOnly);
    handle := OpenFile(PLayerHandle(context)^.Backing, omReadWrite, @status);
    if handle = 0 then exit(status);
    WriteLayerFileStatus := WriteFileEx(handle, offset, PUInt8(buffer), length, transferred);
    CloseFile(handle);
end;

function WriteLayerFile(volume : PStorage_Volume; directory, name : PChar; offset : uint32; buffer : PUInt32; length : uint32; context : Pointer) : uint32;
var
    transferred : uint32;

begin
    WriteLayerFile := 0;
    if WriteLayerFileStatus(volume, directory, name, offset, buffer, length, context, transferred) = eNone then WriteLayerFile := transferred;
end;

function LayerFileSize(volume : PStorage_Volume; directory, name : PChar) : uint32;
var
    context : Pointer;
    size : uint32;
    status : TError;
begin
    context := OpenLayerFile(volume, directory, name, false, false, size, status);
    CloseLayerFile(context);
    LayerFileSize := size;
end;

function LayerFileSizeStatus(volume : PStorage_Volume; directory, name : PChar; context : Pointer; var size : uint32) : TError;
var
    state  : PLayerHandle;
    handle : TFileHandle;
    status : TError;

begin
    size := 0;
    if context = nil then exit(eInvalidHandle);
    state := PLayerHandle(context);
    if state^.VirtualFile <> nil then begin
        size := state^.VirtualFile^.Length;
        exit(eNone);
    end;
    handle := OpenFile(state^.Backing, omRead, @status);
    if handle = 0 then exit(status);
    LayerFileSizeStatus := GetFileSizeEx(handle, size);
    CloseFile(handle);
end;

function ClearLayerFile(volume : PStorage_Volume; directory, name : PChar; context : Pointer) : TError;
var
    handle : TFileHandle;
    status : TError;

begin
    if context = nil then exit(eInvalidHandle);
    if PLayerHandle(context)^.Backing = nil then exit(eReadOnly);
    handle := OpenFile(PLayerHandle(context)^.Backing, omReadWrite, @status);
    if handle = 0 then exit(status);
    ClearLayerFile := ClearFile(handle);
    CloseFile(handle);
end;

function FlushLayerFile(volume : PStorage_Volume; directory, name : PChar; context : Pointer) : TError;
var
    handle : TFileHandle;
    status : TError;

begin
    if context = nil then exit(eInvalidHandle);
    if PLayerHandle(context)^.Backing = nil then exit(eReadOnly);
    handle := OpenFile(PLayerHandle(context)^.Backing, omReadWrite, @status);
    if handle = 0 then exit(status);
    FlushLayerFile := FlushFile(handle);
    CloseFile(handle);
end;

function MountView(path : PChar; var volume : TStorage_Volume;
                   var view : TLayerView) : TRegError;
begin
    layerFilesystem.sName := 'layerfs';
    layerFilesystem.readDirCallback := @ReadDirectory;
    layerFilesystem.openFileAccessCallback := @OpenLayerFile;
    layerFilesystem.closeFileCallback := @CloseLayerFile;
    layerFilesystem.readOffsetCallback := @ReadLayerFile;
    layerFilesystem.writeOffsetCallback := @WriteLayerFile;
    layerFilesystem.readOffsetStatusCallback := @ReadLayerFileStatus;
    layerFilesystem.writeOffsetStatusCallback := @WriteLayerFileStatus;
    layerFilesystem.fileSizeCallback := @LayerFileSize;
    layerFilesystem.fileSizeStatusCallback := @LayerFileSizeStatus;
    layerFilesystem.positionedIO := true;
    layerFilesystem.clearFileCallback := @ClearLayerFile;
    layerFilesystem.flushFileCallback := @FlushLayerFile;
    volume.filesystem := @layerFilesystem;
    volume.lifecycleFlags := STORAGE_VOLUME_FLAG_DEVICELESS;
    volume.fsPrivate := @view;
    MountView := mountVolume(path, @volume);
end;

function AddVolumeSource(var view : TLayerView; listing : PHashMap;
                         volume : PStorage_Volume; directory : PChar) : TError;
var
    index : uint32;
    item : PHashItem;
    obj : PVFSObject;
    root, path : PChar;
    status : TError;
begin
    AddVolumeSource := eNone;
    index := 0;
    while index < listing^.Size do begin
        item := listing^.Table[index];
        while item <> nil do begin
            obj := PVFSObject(item^.Data);
            if (obj^.ObjectType = otDRIVE) and
               (obj^.Reference = void(volume)) then begin
                root := stringConcat('/disk/', item^.Key);
                if root = nil then exit(eOutOfMemory);
                path := stringConcat(root, directory);
                if path = nil then begin
                    kfree(void(root));
                    exit(eOutOfMemory);
                end;
                status := AddSource(view, path);
                kfree(void(path));
                if status = eNone then begin
                    view.Last^.VolumePath := root;
                    view.Last^.ISO := stringEqualsCI(volume^.filesystem^.sName, 'ISO9660');
                    view.Last^.Writable := (volume^.filesystem^.writeOffsetCallback <> nil) or
                                           (volume^.filesystem^.writeOffsetAsyncCallback <> nil);
                    if (view.Priority = nil) and
                       (volume^.isBootDrive or volume^.device^.isBootDevice) then
                        view.Priority := view.Last;
                end else kfree(void(root));
                if status = eDirectoryDoesNotExist then exit(eNone);
                exit(status);
            end;
            item := item^.Next;
        end;
        Inc(index);
    end;
end;

function DiscoverSources(var view : TLayerView; directory : PChar) : TError;
var
    listing : PHashMap;
    volume : PStorage_Volume;
    index, count : uint32;
    bootPass : Boolean;
    status : TError;
begin
    listing := GetDirectoryListingFrom('/disk', '/');
    if listing = nil then exit(eDirectoryDoesNotExist);
    status := eNone;
    count := get_volume_count;
    bootPass := true;
    repeat
        index := 0;
        while (index < count) and (status = eNone) do begin
            volume := get_volume(index);
            if (volume <> nil) and (volume^.device <> nil) and
               ((volume^.isBootDrive or volume^.device^.isBootDevice) = bootPass) then
                status := AddVolumeSource(view, listing, volume, directory);
            Inc(index);
        end;
        if not bootPass then break;
        bootPass := false;
    until status <> eNone;
    FreeDirectoryListing(listing);
    DiscoverSources := status;
end;

function ReadConfigText(root, key : PChar) : PChar;
var
    path, value : PChar;
    handle : TFileHandle;
    length : uint32;
begin
    ReadConfigText := nil;
    path := stringConcat(root, key);
    if path = nil then exit;
    handle := OpenFile(path, omRead, nil);
    kfree(void(path));
    if handle = 0 then exit;
    length := FileSizeFromHandle(handle);
    if (length > 0) and (length <= 512) then begin
        value := stringNew(length);
        if value <> nil then begin
            if (ReadFile(handle, 0, PUInt8(value), length) = length) and
               (stringSize(value) = length) then ReadConfigText := value
            else kfree(void(value));
        end;
    end;
    CloseFile(handle);
end;

function VolumeSelected(directory, volume : PChar; var hasEntries : Boolean) : Boolean;
var
    entries : PHashMap;
    item : PHashItem;
    value : PChar;
    index : uint32;
begin
    VolumeSelected := false;
    hasEntries := false;
    entries := GetDirectoryListingFrom(directory, '/');
    if entries = nil then exit;
    index := 0;
    while (index < entries^.Size) and not VolumeSelected do begin
        item := entries^.Table[index];
        while item <> nil do begin
            if (PVFSObject(item^.Data)^.ObjectType = otFILE) and
               stringEndsWith(item^.Key, '.txt') then begin
                hasEntries := true;
                value := ReadConfigText(directory, item^.Key);
                if value <> nil then begin
                    VolumeSelected := stringEqualsCI(value, volume);
                    kfree(void(value));
                    if VolumeSelected then break;
                end;
            end;
            item := item^.Next;
        end;
        Inc(index);
    end;
    FreeDirectoryListing(entries);
end;

procedure FilterSources(var view : TLayerView; includes, excludes, priority : PChar);
var
    source, next, previous, selected : PLayerSource;
    included, excluded, hasIncludes, hasExcludes : Boolean;
begin
    source := view.First;
    previous := nil;
    selected := nil;
    while source <> nil do begin
        next := source^.Next;
        included := VolumeSelected(includes, source^.VolumePath, hasIncludes);
        excluded := VolumeSelected(excludes, source^.VolumePath, hasExcludes);
        if excluded or (hasIncludes and not included) then begin
            if source = view.Priority then view.Priority := nil;
            if previous = nil then view.First := next
            else previous^.Next := next;
            kfree(void(source^.VolumePath));
            kfree(void(source^.Root));
            kfree(void(source));
        end else begin
            if (priority <> nil) and stringEqualsCI(priority, source^.VolumePath) then
                selected := source;
            previous := source;
        end;
        source := next;
    end;
    view.Last := previous;
    if selected <> nil then view.Priority := selected;
    if (view.Priority = nil) or (view.Priority = view.First) then exit;
    source := view.First;
    while source^.Next <> view.Priority do source := source^.Next;
    source^.Next := view.Priority^.Next;
    if view.Last = view.Priority then view.Last := source;
    view.Priority^.Next := view.First;
    view.First := view.Priority;
end;

function ConfigureView(var view : TLayerView; name, directory : PChar) : TError;
const
    CONFIG_ROOT = '/cfg/asuro/driver/storage/fs/layerfs/';
var
    root, path, includes, excludes, priority : PChar;
    replacement, old : TLayerView;
    status : TError;
begin
    path := stringConcat(CONFIG_ROOT, name);
    if path = nil then exit(eOutOfMemory);
    root := stringConcat(path, '/');
    kfree(void(path));
    if root = nil then exit(eOutOfMemory);
    if PathValid(root) <> pvDirectory then begin
        kfree(void(root));
        exit(eNone);
    end;
    includes := stringConcat(root, 'include/');
    excludes := stringConcat(root, 'exclude/');
    priority := ReadConfigText(root, 'priority.txt');
    kfree(void(root));

    memset(uint32(@replacement), 0, SizeOf(replacement));
    if (includes = nil) or (excludes = nil) then status := eOutOfMemory
    else status := DiscoverSources(replacement, directory);
    if status = eNone then begin
        FilterSources(replacement, includes, excludes, priority);
        old := view;
        old.VirtualFiles := nil;
        replacement.VirtualFiles := view.VirtualFiles;
        view := replacement;
        ClearSources(old);
    end else ClearSources(replacement);
    kfree(void(includes));
    kfree(void(excludes));
    kfree(void(priority));
    ConfigureView := status;
end;

procedure ConfigureBin;
begin
    if binMounted and (ConfigureView(binView, 'bin', '/bin') <> eNone) then
        io.syslog.logln('layerfs', 'Could not apply /bin registry configuration.');
end;

procedure MountBin;
begin
    if DiscoverSources(binView, '/bin') = eNone then
        if MountView('/bin', binVolume, binView) = pvRegistered then begin
            binMounted := true;
            exit;
        end;
    ClearSources(binView);
    io.syslog.logln('layerfs', 'Could not mount /bin.');
end;

function AddBinVirtualFile(path : PChar; data : PUInt8; length : uint32;
                           identity : Pointer) : TError;
begin
    if not binMounted then exit(eNotMounted);
    if not stringStartsWith(path, '/bin/') then exit(eInvalidPath);
    AddBinVirtualFile := AddVirtualFile(binView, PChar(uint32(path) + 4),
                                       data, length, identity);
end;

function OpenBinVirtualIdentity(handle : TFileHandle) : Pointer;
var
    context : PLayerHandle;
begin
    OpenBinVirtualIdentity := nil;
    context := PLayerHandle(MountedFileContext(handle, @binVolume));
    if (context <> nil) and (context^.VirtualFile <> nil) then
        OpenBinVirtualIdentity := context^.VirtualFile^.Identity;
end;

procedure UnitTest;
var
    testContext : TTestContext;
    view : TLayerView;
    selected : PChar;
    kind : TIsPathValid;
    entries : PHashMap;
    linkEntry : PVFSObject;
    createdLink : Boolean;
    status : TError;
begin
    Start(@testContext, 'driver.storage.fs.layerfs');
    view.First := nil;
    view.Last := nil;
    view.VirtualFiles := nil;
    Assert(@testContext, AddSource(view, '/dev') = eNone, 'add the first backing directory');
    Assert(@testContext, AddSource(view, '/') = eNone, 'add a second backing directory');
    status := ResolveEntry(view, '/null', selected, kind);
    Assert(@testContext, (status = eNone) and (kind = pvFile) and
        stringEquals(selected, '/dev/null'), 'resolve a virtual backing file');
    kfree(void(selected));
    createdLink := CreateSymlink('/utest_layerfs_link', '/dev') = eNone;
    Assert(@testContext, createdLink, 'create a symbolic link backing entry');
    status := ListEntries(view, '/', entries);
    Assert(@testContext, (status = eNone) and
        (core.ds.hashmap.get(entries, 'null') <> nil) and
        (core.ds.hashmap.get(entries, 'dev') <> nil), 'merge both backing directory listings');
    if createdLink then begin
        RemoveVirtualTree('/utest_layerfs_link');
        linkEntry := nil;
        if entries <> nil then
            linkEntry := PVFSObject(core.ds.hashmap.get(entries, 'utest_layerfs_link'));
        Assert(@testContext, (linkEntry <> nil) and (linkEntry^.ObjectType = otSYMLINK) and
            (linkEntry^.Reference <> nil) and stringEquals(PChar(linkEntry^.Reference), '/dev'),
            'merged listing owns the symbolic link target after backing listings are freed');
    end;
    FreeDirectoryListing(entries);
    status := ResolveEntry(view, '/null/child', selected, kind);
    Assert(@testContext, (status = eNotADirectory) and (selected = nil),
        'reject descent through a visible file');
    status := ResolveEntry(view, '/../cfg', selected, kind);
    Assert(@testContext, (status = eInvalidPath) and (selected = nil),
        'keep lookup within the backing roots');
    Assert(@testContext, AddVirtualFile(view, '/app/example', nil, 0,
        @view) = eNone, 'register a virtual entry inside the view');
    Assert(@testContext, VirtualFileIdentity(view, '/app/example') = @view,
        'resolve the virtual entry identity');
    status := ListEntries(view, '/app', entries);
    Assert(@testContext, (status = eNone) and
        (core.ds.hashmap.get(entries, 'example') <> nil), 'list virtual children');
    FreeDirectoryListing(entries);
    ClearSources(view);
    Finish(@testContext);
end;

initialization
    { The process manager waits on driver.storage.fs*, before volume mounting. }
    boot.mgr.registerBoot('driver.layerfs.bin', @MountBin,
                          'Mount Executable Namespace', 'driver.storage.vol.mount');

end.
