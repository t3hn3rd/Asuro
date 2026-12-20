unit proc.loader;

interface

uses
    io.stdio,
    proc.types;

{ On success, cleanup is bound to localData for the lifetime of the process.
  On failure, the caller retains ownership of localData. }
function launch(path, name : PChar; entry : TProcessEntryPoint; localData : void; priority : uint8; params : PParamList; stdin_buf, stdout_buf, stderr_buf : POutBuf; requiresSingleInstance : Boolean; prepare : TProcessEntryPoint; cleanup : TResourceCleanup; suspended : Boolean; observer : TProcessLaunchObserver; observerData : Pointer) : uint32;

implementation

uses
    core.ds.hashmap,
    core.strings,
    driver.storage.vfs,
    memory.heap,
    proc.mgr;

const
    APP_CATALOG = '/cfg/asuro/driver/video/desktop/applications';
    SERVICE_CATALOG = '/cfg/asuro/services';

type
    PPolicyLookup = ^TPolicyLookup;
    TPolicyLookup = record
        Catalog, ExecutablePath, EntryID : PChar;
    end;

function JoinPath(root, name : PChar) : PChar;
var
    prefix : PChar;
begin
    JoinPath := nil;
    prefix := stringConcat(root, '/');
    if prefix = nil then exit;
    JoinPath := stringConcat(prefix, name);
    kfree(void(prefix));
end;

function ReadField(root, name : PChar; buffer : PUInt8; length : uint32) : Boolean;
var
    path : PChar;
    handle : TFileHandle;
begin
    ReadField := false;
    path := JoinPath(root, name);
    if path = nil then exit;
    handle := OpenFile(path, omRead, nil);
    kfree(void(path));
    if handle = 0 then exit;
    ReadField := (FileSizeFromHandle(handle) = length) and
                 (ReadFile(handle, 0, buffer, length) = length);
    CloseFile(handle);
end;

procedure FindPolicy(key : PChar; data, userdata : void);
var
    lookup : PPolicyLookup;
    root, configuredPath, id : PChar;
    length : uint32;
begin
    if (data = nil) or (PVFSObject(data)^.ObjectType <> otDIRECTORY) then exit;
    if stringEquals(key, '.') or stringEquals(key, '..') then exit;
    lookup := PPolicyLookup(userdata);
    if (lookup^.EntryID <> nil) and (stringCompare(lookup^.EntryID, key) <= 0) then exit;
    root := JoinPath(lookup^.Catalog, key);
    if root = nil then exit;
    length := stringSize(lookup^.ExecutablePath);
    configuredPath := stringNew(length);
    if configuredPath <> nil then begin
        if ReadField(root, 'path.txt', PUInt8(configuredPath), length) and
           stringEquals(lookup^.ExecutablePath, configuredPath) then begin
            id := stringCopy(key);
            if id <> nil then begin
                kfree(void(lookup^.EntryID));
                lookup^.EntryID := id;
            end;
        end;
        kfree(void(configuredPath));
    end;
    kfree(void(root));
end;

procedure ReadPolicy(path : PChar; var priority : uint8; var singleInstance : Boolean);
var
    lookup : TPolicyLookup;
    entries : PHashMap;
    root : PChar;
    value : uint8;
begin
    if stringStartsWith(path, '/bin/app/') then lookup.Catalog := APP_CATALOG
    else if stringStartsWith(path, '/bin/svc/') then lookup.Catalog := SERVICE_CATALOG
    else exit;
    if PathValid(lookup.Catalog) <> pvDirectory then exit;
    entries := GetDirectoryListingFrom(lookup.Catalog, '/');
    if entries = nil then exit;
    lookup.ExecutablePath := path;
    lookup.EntryID := nil;
    core.ds.hashmap.forEach(entries, @FindPolicy, void(@lookup));
    FreeDirectoryListing(entries);
    if lookup.EntryID = nil then exit;
    root := JoinPath(lookup.Catalog, lookup.EntryID);
    kfree(void(lookup.EntryID));
    if root = nil then exit;
    if ReadField(root, 'scheduler-priority.u8', @value, SizeOf(value)) and
       (value <> 0) then priority := value;
    if ReadField(root, 'single-instance.bool', @value, SizeOf(value)) and
       (value <= 1) then singleInstance := value <> 0;
    kfree(void(root));
end;

function CopyLaunchParams(params : PParamList) : PParamList;
var
    first, last, item : PParamList;
begin
    first := nil;
    last := nil;
    while (params <> nil) and (params^.Param <> nil) do begin
        item := PParamList(kalloc(SizeOf(TParamList)));
        if item = nil then begin
            freeParams(first);
            exit(nil);
        end;
        item^.Param := stringCopy(params^.Param);
        if item^.Param = nil then begin
            kfree(void(item));
            freeParams(first);
            exit(nil);
        end;
        item^.Next := nil;
        if last = nil then first := item
        else last^.Next := item;
        last := item;
        params := params^.Next;
    end;
    CopyLaunchParams := first;
end;

function launch(path, name : PChar; entry : TProcessEntryPoint; localData : void; priority : uint8; params : PParamList; stdin_buf, stdout_buf, stderr_buf : POutBuf; requiresSingleInstance : Boolean; prepare : TProcessEntryPoint; cleanup : TResourceCleanup; suspended : Boolean; observer : TProcessLaunchObserver; observerData : Pointer) : uint32;
var
    ctx : PProcessContext;
    arguments : PParamList;
    singleInstance : Boolean;
    flags          : uint32;
begin
    launch := 0;
    singleInstance := requiresSingleInstance;
    ReadPolicy(path, priority, singleInstance);
    singleInstance := singleInstance or requiresSingleInstance;
    arguments := CopyLaunchParams(params);
    if (params <> nil) and (params^.Param <> nil) and (arguments = nil) then exit;
    asm pushfd; cli; pop flags end;
    ctx := createSuspended(path, name, entry, localData, priority, singleInstance);
    if ctx = nil then begin
        asm push flags; popfd end;
        freeParams(arguments);
        exit;
    end;
    ctx^.LaunchParams := arguments;
    ctx^.StdIn := stdin_buf;
    ctx^.StdOut := stdout_buf;
    ctx^.StdErr := stderr_buf;
    if cleanup <> nil then bindResource(ctx, rkCustom, localData, cleanup);
    if prepare <> nil then prepare(ctx);
    if observer <> nil then observer(ctx, observerData);
    launch := ctx^.ProcessID;
    if not suspended then makeRunnable(ctx);
    asm push flags; popfd end;
end;

end.
