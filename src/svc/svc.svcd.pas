unit svc.svcd;

interface

implementation

uses
    arch.x86.bda,
    core.ds.hashmap,
    core.panic,
    core.strings,
    driver.storage.filedispatch,
    driver.storage.fs.event,
    driver.storage.fs.layerfs,
    driver.storage.fs.registry,
    driver.storage.types,
    driver.storage.vfs,
    io.syslog,
    memory.heap,
    proc.mgr,
    proc.types,
    proc.virtual;

const
    CATALOG = '/cfg/asuro/services/';
    ENDPOINT = '/dev/event/svc.svcd';
    MAX_FIELD_LENGTH = 512;
    MAX_EVENT_NAME = 127;
    READY_TIMEOUT_MS = 10000;

type
    TServiceState = (ssPending, ssStarting, ssReady, ssFailed, ssDisabled);
    PService = ^TService;
    PDependency = ^TDependency;
    TDependency = record
        Next : PDependency;
        ID : PChar;
        Target : PService;
    end;
    TService = record
        Next : PService;
        ID, Path, ReadyEvent : PChar;
        Priority, PID : uint32;
        ReadyDeadline : uint64;
        State : TServiceState;
        Dependencies : PDependency;
    end;

var
    executable : TVirtualExecutable;
    services : PService;

procedure Report(service : PService; message : PChar);
begin
    io.syslog.log('svcd', service^.ID);
    io.syslog.writestring(': ');
    io.syslog.writestringln(message);
end;

procedure Fail(service : PService; message : PChar);
begin
    service^.State := ssFailed;
    Report(service, message);
end;

procedure FreeCatalog(data : void);
var
    service : PService;
    dependency : PDependency;
begin
    while services <> nil do begin
        service := services;
        services := service^.Next;
        while service^.Dependencies <> nil do begin
            dependency := service^.Dependencies;
            service^.Dependencies := dependency^.Next;
            kfree(void(dependency^.ID));
            kfree(void(dependency));
        end;
        kfree(void(service^.ID));
        kfree(void(service^.Path));
        kfree(void(service^.ReadyEvent));
        kfree(void(service));
    end;
end;

function ReadText(path : PChar; limit : uint32) : PChar;
var
    handle : TFileHandle;
    length : uint32;
    value : PChar;
begin
    ReadText := nil;
    handle := OpenFile(path, omRead, nil);
    if handle = 0 then exit;
    length := FileSizeFromHandle(handle);
    if (length <> 0) and (length <= limit) then begin
        value := stringNew(length);
        if value <> nil then begin
            if (ReadFile(handle, 0, PUInt8(value), length) = length) and
               (stringSize(value) = length) then ReadText := value
            else kfree(void(value));
        end;
    end;
    CloseFile(handle);
end;

function ReadScalar(root, name : PChar; data : PUInt8; length : uint32) : Boolean;
var
    path : PChar;
    handle : TFileHandle;
begin
    ReadScalar := false;
    path := stringConcat(root, name);
    if path = nil then exit;
    handle := OpenFile(path, omRead, nil);
    kfree(void(path));
    if handle = 0 then exit;
    ReadScalar := (FileSizeFromHandle(handle) = length) and
                  (ReadFile(handle, 0, data, length) = length);
    CloseFile(handle);
end;

function ReadField(root, name : PChar; limit : uint32) : PChar;
var
    path : PChar;
begin
    path := stringConcat(root, name);
    if path = nil then exit(nil);
    ReadField := ReadText(path, limit);
    kfree(void(path));
end;

function ValidReadyEvent(event : PChar) : Boolean;
var
    separator : sint32;
begin
    ValidReadyEvent := false;
    if event = nil then exit;
    separator := stringIndexOf(event, ':');
    if (separator <= 0) or (uint32(separator) + 1 = stringSize(event)) then exit;
    ValidReadyEvent := not stringContains(event, '*') and
                       not stringContains(event, '/');
end;

type
    PDependencyScan = ^TDependencyScan;
    TDependencyScan = record
        Service : PService;
        Root : PChar;
    end;

procedure ReadDependency(key : PChar; data, context : void);
var
    scan : PDependencyScan;
    item : PDependency;
begin
    scan := PDependencyScan(context);
    if scan^.Service^.State <> ssPending then exit;
    if stringEquals(key, '.') or stringEquals(key, '..') then exit;
    if (PVFSObject(data)^.ObjectType <> otFILE) or
       not stringEndsWith(key, '.txt') then begin
        Fail(scan^.Service, 'Invalid dependency entry.');
        exit;
    end;
    item := PDependency(kalloc(SizeOf(TDependency)));
    if item = nil then begin
        Fail(scan^.Service, 'Could not allocate dependency entry.');
        exit;
    end;
    item^.Next := scan^.Service^.Dependencies;
    scan^.Service^.Dependencies := item;
    item^.ID := ReadField(scan^.Root, key, MAX_FIELD_LENGTH);
    if item^.ID = nil then Fail(scan^.Service, 'Could not read dependency ID.');
end;

procedure ReadDependencies(service : PService; root : PChar);
var
    directory : PChar;
    entries : PHashMap;
    scan : TDependencyScan;
begin
    directory := stringConcat(root, 'dependencies/');
    if directory = nil then begin
        Fail(service, 'Could not allocate dependency path.');
        exit;
    end;
    if PathValid(directory) = pvDirectory then begin
        entries := GetDirectoryListingFrom(directory, '/');
        if entries = nil then Fail(service, 'Could not list dependencies.')
        else begin
            scan.Service := service;
            scan.Root := directory;
            core.ds.hashmap.forEach(entries, @ReadDependency, void(@scan));
            FreeDirectoryListing(entries);
        end;
    end;
    kfree(void(directory));
end;

procedure ReadService(key : PChar; data, unused : void);
var
    service : PService;
    base, root : PChar;
    enabled : uint8;
begin
    if PVFSObject(data)^.ObjectType <> otDIRECTORY then exit;
    if stringEquals(key, '.') or stringEquals(key, '..') then exit;
    service := PService(kalloc(SizeOf(TService)));
    if service = nil then begin
        io.syslog.logln('svcd', 'Could not allocate service catalog entry.');
        exit;
    end;
    service^.ID := stringCopy(key);
    service^.Next := services;
    services := service;
    base := stringConcat(CATALOG, key);
    root := nil;
    if base <> nil then root := stringConcat(base, '/');
    kfree(void(base));
    if (root = nil) or (service^.ID = nil) then
        Fail(service, 'Could not allocate service path.')
    else if not ReadScalar(root, 'enabled.bool', @enabled, SizeOf(enabled)) or
            (enabled > 1) then Fail(service, 'Invalid enabled flag.')
    else if enabled = 0 then service^.State := ssDisabled
    else begin
        service^.Path := ReadField(root, 'path.txt', MAX_FIELD_LENGTH);
        service^.ReadyEvent := ReadField(root, 'event/ready.txt', MAX_EVENT_NAME);
        if not stringStartsWith(service^.Path, '/bin/svc/') or
           not ValidReadyEvent(service^.ReadyEvent) or
           not ReadScalar(root, 'priority.u32', PUInt8(@service^.Priority),
                          SizeOf(service^.Priority)) then
            Fail(service, 'Invalid executable path, ready event, or boot priority.')
        else ReadDependencies(service, root);
    end;
    kfree(void(root));
end;

function FindService(id : PChar) : PService;
var
    service : PService;
begin
    service := services;
    while service <> nil do begin
        if stringEquals(service^.ID, id) then exit(service);
        service := service^.Next;
    end;
    FindService := nil;
end;

procedure PrepareServices;
var
    service : PService;
    dependency : PDependency;
    path : PChar;
    subscription : TFileHandle;
begin
    service := services;
    while service <> nil do begin
        if service^.State = ssPending then begin
            dependency := service^.Dependencies;
            while dependency <> nil do begin
                dependency^.Target := FindService(dependency^.ID);
                if dependency^.Target = nil then begin
                    Fail(service, 'Configured dependency is missing.');
                    break;
                end;
                dependency := dependency^.Next;
            end;
        end;
        if service^.State = ssPending then begin
            path := stringConcat(ENDPOINT + '/sub/', service^.ReadyEvent);
            subscription := 0;
            if path <> nil then subscription := OpenFile(path, omCreate, nil);
            kfree(void(path));
            if subscription = 0 then Fail(service, 'Could not subscribe to readiness.')
            else CloseFile(subscription);
        end;
        service := service^.Next;
    end;
end;

function Eligible(service : PService) : Boolean;
var
    dependency : PDependency;
    ready : Boolean;
begin
    ready := true;
    dependency := service^.Dependencies;
    while dependency <> nil do begin
        case dependency^.Target^.State of
            ssFailed, ssDisabled: begin
                Fail(service, 'Dependency failed or is disabled.');
                exit(false);
            end;
            ssPending, ssStarting: ready := false;
        end;
        dependency := dependency^.Next;
    end;
    Eligible := ready;
end;

procedure ReadReadyEvents(queue : TFileHandle);
var
    name : array[0..MAX_EVENT_NAME] of Char;
    service : PService;
    length : uint32;
begin
    repeat
        length := ReadFile(queue, 0, PUInt8(@name[0]), MAX_EVENT_NAME);
        if length = 0 then exit;
        name[length] := #0;
        service := services;
        while service <> nil do begin
            if (service^.State = ssStarting) and
               stringEquals(service^.ReadyEvent, @name[0]) then begin
                service^.State := ssReady;
                Report(service, 'Ready.');
            end;
            service := service^.Next;
        end;
    until false;
end;

procedure StartServices(context : PProcessContext; queue : TFileHandle);
var
    service, next : PService;
    revision : uint64;
    starting, pending, changed : Boolean;
    status : TError;
begin
    revision := 0;
    while not (context^.PendingMsg in [smTerminate, smKill]) do begin
        ReadReadyEvents(queue);
        service := services;
        next := nil;
        starting := false;
        pending := false;
        changed := false;
        while service <> nil do begin
            if service^.State = ssStarting then begin
                if findByID(service^.PID) = nil then begin
                    Fail(service, 'Process exited before readiness.');
                    changed := true;
                end else if Counters.c64 >= service^.ReadyDeadline then begin
                    proc.mgr.kill(service^.PID);
                    Fail(service, 'Readiness timed out. Process killed.');
                    changed := true;
                end else starting := true;
            end else if service^.State = ssPending then begin
                if Eligible(service) then begin
                    if (next = nil) or (service^.Priority < next^.Priority) or
                       ((service^.Priority = next^.Priority) and
                        (stringCompare(service^.ID, next^.ID) < 0)) then next := service;
                end;
                if service^.State = ssPending then pending := true
                else changed := true;
            end;
            service := service^.Next;
        end;
        if next <> nil then begin
            next^.PID := driver.storage.filedispatch.dispatch(next^.Path, nil, nil, nil, nil);
            if next^.PID = 0 then Fail(next, 'Could not launch executable.')
            else begin
                next^.State := ssStarting;
                next^.ReadyDeadline := ChangeDeadlineAfter(READY_TIMEOUT_MS);
                Report(next, 'Started.');
            end;
            continue;
        end;
        if changed then continue;
        if not starting then begin
            if pending then begin
                service := services;
                while service <> nil do begin
                    if service^.State = ssPending then Fail(service, 'Dependency cycle or blocked dependency.');
                    service := service^.Next;
                end;
            end;
            exit;
        end;
        status := AwaitChange(queue, csObject, revision, ChangeDeadlineAfter(250));
        if (status <> eNone) and (status <> eIOTimeout) then begin
            io.syslog.logln('svcd', 'Readiness event wait failed.');
            exit;
        end;
    end;
end;

procedure Main(context : PProcessContext);
var
    queue, registry : TFileHandle;
    entries : PHashMap;
    revision : uint64;
    status : TError;
begin
    if CreateDirectory(ENDPOINT, nil) <> eNone then begin
        panic('svc.svcd', 'Could not create the controller event endpoint.', nil);
        exit;
    end;
    if not WaitRegistryDiscovery(ENDPOINT, 0) then begin
        panic('svc.svcd', 'Could not await registry discovery.', nil);
        exit;
    end;
    registry := OpenDirectory('/cfg', nil);
    if registry = 0 then begin
        panic('svc.svcd', 'Registry mount is unavailable.', nil);
        exit;
    end;
    CloseFile(registry);
    ConfigureBin;

    queue := OpenFile(ENDPOINT + '/queue', omRead, nil);
    if queue = 0 then begin
        panic('svc.svcd', 'Could not open the controller event queue.', nil);
        exit;
    end;
    if not DeclareEvent(ENDPOINT, 'ready', true) then begin
        panic('svc.svcd', 'Could not declare controller readiness.', nil);
        exit;
    end;
    bindResource(context, rkCustom, @services, @FreeCatalog);
    entries := GetDirectoryListingFrom(CATALOG, '/');
    if entries = nil then io.syslog.logln('svcd', 'Service catalog is unavailable.')
    else begin
        core.ds.hashmap.forEach(entries, @ReadService, nil);
        FreeDirectoryListing(entries);
        PrepareServices;
    end;
    if not PublishEvent(ENDPOINT, 'ready') then begin
        panic('svc.svcd', 'Could not publish controller readiness.', nil);
        exit;
    end;
    StartServices(context, queue);
    revision := 0;
    while not (context^.PendingMsg in [smTerminate, smKill]) do begin
        ReadReadyEvents(queue);
        status := AwaitChange(queue, csObject, revision, ChangeDeadlineAfter(250));
        if (status <> eNone) and (status <> eIOTimeout) then break;
    end;
    CloseFile(queue);
end;

initialization
    executable.Path := '/bin/svc/svcd';
    executable.DisplayName := 'svcd';
    executable.EntryPoint := @Main;
    executable.DefaultPriority := 2;
    executable.RequiresSingleInstance := true;
    proc.virtual.RegisterExecutable(executable);

end.
