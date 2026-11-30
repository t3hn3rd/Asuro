unit svc.cfgd;

interface

procedure UnitTest;

implementation

uses
    core.ds.hashmap,
    core.strings,
    driver.storage.fs.service,
    driver.storage.fs.event,
    driver.storage.vfs,
    driver.storage.types,
    io.syslog,
    memory.heap,
    proc.types,
    proc.virtual,
    test.harness;

const
    SETTINGS_ROOT = '/cfg/settings';
    EVENT_ROOT = '/dev/event/svc.cfgd';
    TOPIC_LIMIT = 63;
    HEX_DIGITS = '0123456789ABCDEF';

var
    executable : TVirtualExecutable;

function AppendID(id : PChar; var buffer : array of Char; var length : uint32) : Boolean;
var
    value : Char;
begin
    if (id = nil) or (id^ = #0) then exit(false);
    while id^ <> #0 do begin
        value := id^;
        if value in ['A'..'Z', 'a'..'z', '0'..'9', '-'] then begin
            if length >= TOPIC_LIMIT then exit(false);
            buffer[length] := value;
            inc(length);
        end else begin
            if length + 3 > TOPIC_LIMIT then exit(false);
            buffer[length] := '_';
            buffer[length + 1] := HEX_DIGITS[(ord(value) shr 4) + 1];
            buffer[length + 2] := HEX_DIGITS[(ord(value) and $F) + 1];
            inc(length, 3);
        end;
        inc(id);
    end;
    AppendID := true;
end;

function TopicName(sectionID, itemID : PChar; var buffer : array of Char) : Boolean;
var
    length, index : uint32;
    suffix : PChar;
begin
    length := 0;
    if not AppendID(sectionID, buffer, length) or (length = TOPIC_LIMIT) then exit(false);
    buffer[length] := '.';
    inc(length);
    if not AppendID(itemID, buffer, length) then exit(false);
    suffix := '.changed';
    if length + stringSize(suffix) > TOPIC_LIMIT then exit(false);
    index := 0;
    while suffix[index] <> #0 do begin
        buffer[length] := suffix[index];
        inc(length);
        inc(index);
    end;
    buffer[length] := #0;
    TopicName := true;
end;

function WriteText(handle : TFileHandle; value : PChar) : Boolean;
var
    length : uint32;
begin
    length := stringSize(value);
    WriteText := WriteFile(handle, 0, PUInt8(value), length) = length;
end;

function IsDirectory(data : void) : Boolean;
var
    entry : PVFSObject;
begin
    entry := PVFSObject(data);
    IsDirectory := (entry <> nil) and (entry^.ObjectType in [otDIRECTORY, otVDIRECTORY]);
end;

procedure RegisterItem(key : PChar; data : void; context : void);
var
    name : array[0..TOPIC_LIMIT] of Char;
    declaration : TFileHandle;
    path, sectionID : PChar;

    active : Boolean;
begin
    if not IsDirectory(data) then exit;
    sectionID := PChar(context);
    if not TopicName(sectionID, key, name) then begin
        io.syslog.logln('settings', 'Setting ID does not fit in an event topic.');
        exit;
    end;
    path := stringConcat('/dev/event/svc.cfgd/pub/', @name[0]);
    declaration := OpenFile(path, omCreate, nil);
    active := false;
    if declaration <> 0 then begin
        active := WriteText(declaration, 'transient');
        CloseFile(declaration);
        if not active then DeleteFile(path, nil);
    end;
    kfree(void(path));
    if not active then begin
        io.syslog.log('settings', 'Could not declare setting topic ');
        io.syslog.writestringln(@name[0]);
        exit;
    end;
end;

procedure RegisterSection(key : PChar; data : void; context : void);
var
    section, path : PChar;
    entries : PHashMap;
begin
    if not IsDirectory(data) then exit;
    section := stringConcat('/cfg/settings/', key);
    path := stringConcat(section, '/items');
    entries := GetDirectoryListingFrom(path, '/');
    if entries <> nil then
        core.ds.hashmap.forEach(entries, @RegisterItem, void(key));
    FreeDirectoryListing(entries);
    kfree(void(path));
    kfree(void(section));
end;

procedure PublishApplied(queue : TFileHandle; var payload : array of Char; count : uint32);
var
    separator, index : uint32;
    name : array[0..TOPIC_LIMIT] of Char;
begin
    if (count < 3) or (count >= SETTINGS_MESSAGE_SIZE) then exit;
    separator := 0;
    while (separator < count) and (payload[separator] <> #0) do inc(separator);
    if (separator = 0) or (separator >= count - 1) then exit;
    for index := separator + 1 to count - 1 do
        if payload[index] = #0 then exit;
    payload[count] := #0;
    if not TopicName(@payload[0], @payload[separator + 1], name) then exit;
    if not WriteText(queue, @name[0]) then
        io.syslog.logln('settings', 'Could not publish setting change.');
end;

function WaitForRegistry : Boolean;
const
    DISCOVERY_SUBSCRIPTION = '/dev/event/svc.cfgd/sub/svc.regd:discoveryComplete';
var
    subscription, queue : TFileHandle;
    revision : uint64;
begin
    WaitForRegistry := false;
    queue := OpenFile('/dev/event/svc.cfgd/queue', omRead, nil);
    if queue = 0 then exit;
    subscription := OpenFile(DISCOVERY_SUBSCRIPTION, omCreate, nil);
    if subscription <> 0 then begin
        CloseFile(subscription);
        revision := 0;
        WaitForRegistry := AwaitChange(queue, csObject, revision, 0) = eNone;
        DeleteFile(DISCOVERY_SUBSCRIPTION, nil);
    end;
    CloseFile(queue);
end;

procedure SettingsMain(context : PProcessContext);
const
    REGISTRY_CHECK_MS = 250;
var
    inbox, queue, registry : TFileHandle;
    entries : PHashMap;
    payload : array[0..SETTINGS_MESSAGE_SIZE - 1] of Char;
    count : uint32;
    revision, registryRevision : uint64;
    status : TError;
begin

    if context^.PendingMsg = smTerminate then exit;
    if CreateDirectory(EVENT_ROOT, nil) <> eNone then exit;
    if not WaitForRegistry then begin
        DeleteDirectory(EVENT_ROOT, nil);
        exit;
    end;
    registry := OpenDirectory('/cfg', nil);
    if registry = 0 then begin
        DeleteDirectory(EVENT_ROOT, nil);
        exit;
    end;
    queue := OpenFile('/dev/event/svc.cfgd/queue', omWrite, nil);
    if queue <> 0 then begin
        entries := GetDirectoryListingFrom(SETTINGS_ROOT, '/');
        if entries <> nil then core.ds.hashmap.forEach(entries, @RegisterSection, nil);
        FreeDirectoryListing(entries);
        inbox := OpenFile(SETTINGS_INBOX, omRead, nil);
        if (inbox <> 0) and DeclareEvent(EVENT_ROOT, 'ready', true) and
           PublishEvent(EVENT_ROOT, 'ready') then begin
            revision := 0;
            while context^.PendingMsg <> smTerminate do begin
                if GetChangeRevision(registry, csSubtree, registryRevision) <> eNone then begin
                    io.syslog.logln('settings', 'Registry offline. Stopping Settings publisher.');
                    break;
                end;
                status := AwaitChange(inbox, csObject, revision, ChangeDeadlineAfter(REGISTRY_CHECK_MS));
                if status = eIOTimeout then continue;
                if status <> eNone then break;
                if GetChangeRevision(registry, csSubtree, registryRevision) <> eNone then continue;
                count := ReadFile(inbox, 0, PUInt8(@payload[0]), SizeOf(payload));
                if count > 0 then PublishApplied(queue, payload, count);
            end;
        end else
            io.syslog.logln('settings', 'Could not initialize the Settings publisher.');
        if inbox <> 0 then CloseFile(inbox);
        CloseFile(queue);
    end;
    CloseFile(registry);
    DeleteDirectory(EVENT_ROOT, nil);
end;

procedure UnitTest;
var
    context : TTestContext;
    name : array[0..TOPIC_LIMIT] of Char;
begin
    test.harness.Start(@context, 'svc.cfgd');
    test.harness.Assert(@context, TopicName('display', 'resolution', name) and stringEquals(@name[0], 'display.resolution.changed'), 'name settings event by menu item');
    test.harness.Assert(@context, TopicName('display.extra', 'mode_1', name) and stringEquals(@name[0], 'display_2Eextra.mode_5F1.changed'), 'escape topic separators and escapes');
    test.harness.Assert(@context, not TopicName('', 'resolution', name), 'reject empty section ID');
    test.harness.Finish(@context);
end;

initialization
    executable.Path := '/bin/svc/cfgd';
    executable.DisplayName := 'cfgd';
    executable.EntryPoint := @SettingsMain;
    executable.DefaultPriority := 2;
    executable.RequiresSingleInstance := true;
    proc.virtual.RegisterExecutable(executable);

end.
