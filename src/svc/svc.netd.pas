unit svc.netd;

interface

implementation

uses
    boot.mgr,
    core.strings,
    driver.storage.fs.registry,
    driver.storage.types,
    driver.storage.vfs,
    io.syslog,
    memory.heap,
    proc.mgr,
    proc.types;

const
    PROFILE = '/cfg/asuro/driver/net/e1000/';
    ENDPOINT = '/dev/event/svc.netd';
    NETWORK_CONTROL = '/dev/net/e1000/config';
    NETWORK_SUBSCRIPTION = '/dev/event/svc.netd/sub/svc.cfgd:network.*';

type
    TNetworkFrame = array[0..13] of Char;

function ReadProfile(name : PChar; buffer : PUInt8; capacity : uint32) : uint32;
var
    path : PChar;
    handle : TFileHandle;
begin
    ReadProfile := 0;
    path := stringConcat(PROFILE, name);
    handle := OpenFile(path, omRead, nil);
    kfree(void(path));
    if handle = 0 then exit;
    ReadProfile := ReadFile(handle, 0, buffer, capacity);
    CloseFile(handle);
end;

function ReadFlag(name : PChar; var value : Boolean) : Boolean;
var
    bytes : array[0..1] of uint8;
begin
    ReadFlag := false;
    if (ReadProfile(name, @bytes[0], SizeOf(bytes)) <> 1) or (bytes[0] > 1) then exit;
    value := bytes[0] = 1;
    ReadFlag := true;
end;

function ReadAddress(name : PChar; var frame : TNetworkFrame; offset : uint32) : Boolean;
var
    text : array[0..15] of Char;
    index, count, field, value, digits : uint32;
begin
    ReadAddress := false;
    count := ReadProfile(name, PUInt8(@text[0]), SizeOf(text));
    if (count = 0) or (count >= SizeOf(text)) then exit;
    field := 0;
    value := 0;
    digits := 0;
    for index := 0 to count - 1 do begin
        if text[index] = '.' then begin
            if (digits = 0) or (field >= 3) then exit;
            frame[offset + field] := Char(value);
            inc(field);
            value := 0;
            digits := 0;
        end else begin
            if not (text[index] in ['0'..'9']) or (digits = 3) then exit;
            value := value * 10 + Ord(text[index]) - Ord('0');
            if value > 255 then exit;
            inc(digits);
        end;
    end;
    if (field <> 3) or (digits = 0) then exit;
    frame[offset + field] := Char(value);
    ReadAddress := true;
end;

function ValidStatic(var frame : TNetworkFrame) : Boolean;
var
    index, mask : uint32;
begin
    ValidStatic := false;
    if (frame[2] = #0) or (Ord(frame[2]) >= 224) then exit;
    mask := 0;
    for index := 6 to 9 do mask := (mask shl 8) or Ord(frame[index]);
    if mask = 0 then exit;
    mask := not mask;
    ValidStatic := (mask = High(uint32)) or ((mask and (mask + 1)) = 0);
end;

function ReadNetworkFrame(var frame : TNetworkFrame) : Boolean;
var
    enabled, dhcp : Boolean;
    index : uint32;
begin
    for index := 0 to High(frame) do frame[index] := #0;
    frame[0] := #1;
    if not ReadFlag('enabled.bool', enabled) then exit(false);
    if not enabled then exit(true);
    if not ReadFlag('dhcp.bool', dhcp) then exit(false);
    if dhcp then begin
        frame[1] := #1;
        exit(true);
    end;
    frame[1] := #2;
    ReadNetworkFrame := ReadAddress('ipv4/address.txt', frame, 2) and
        ReadAddress('ipv4/mask.txt', frame, 6) and
        ReadAddress('ipv4/gateway.txt', frame, 10) and ValidStatic(frame);
end;

procedure ApplyNetwork(registry, control : TFileHandle);
var
    frame : TNetworkFrame;
    before, after : uint64;
    attempt : uint32;
    valid : Boolean;
begin
    for attempt := 1 to 3 do begin
        if GetChangeRevision(registry, csSubtree, before) <> eNone then exit;
        valid := ReadNetworkFrame(frame);
        if GetChangeRevision(registry, csSubtree, after) <> eNone then exit;
        if before <> after then continue;
        if not valid then
            io.syslog.logln('netd', 'Invalid IPv4 profile. Current configuration kept.')
        else if WriteFile(control, 0, PUInt8(@frame[0]), SizeOf(frame)) = SizeOf(frame) then
            io.syslog.logln('netd', 'Network profile applied.')
        else
            io.syslog.logln('netd', 'Network profile could not be applied.');
        exit;
    end;
end;

procedure NetMain(context : PProcessContext);
var
    registry, control, subscription, queue, mac : TFileHandle;
    revision, registryRevision : uint64;
    buffer : array[0..127] of Char;
    status : TError;
    changed : Boolean;
begin
    mac := OpenFile('/dev/net/e1000/mac', omRead, nil);
    if mac = 0 then exit;
    changed := FileSizeFromHandle(mac) <> 0;
    CloseFile(mac);
    if not changed then exit;
    if CreateDirectory(ENDPOINT, nil) <> eNone then exit;
    if not WaitRegistryDiscovery(ENDPOINT, 0) then begin
        DeleteDirectory(ENDPOINT, nil);
        exit;
    end;

    registry := OpenDirectory('/cfg', nil);
    control := OpenFile(NETWORK_CONTROL, omWrite, nil);
    queue := OpenFile('/dev/event/svc.netd/queue', omRead, nil);
    if (registry <> 0) and (control <> 0) and (queue <> 0) then begin
        ReadFile(queue, 0, PUInt8(@buffer[0]), SizeOf(buffer));
        subscription := OpenFile(NETWORK_SUBSCRIPTION, omCreate, nil);
        if subscription <> 0 then begin
            CloseFile(subscription);
            ApplyNetwork(registry, control);
            revision := 0;
            while context^.PendingMsg <> smTerminate do begin
                if GetChangeRevision(registry, csSubtree, registryRevision) <> eNone then break;
                status := AwaitChange(queue, csObject, revision, ChangeDeadlineAfter(250));
                if status = eIOTimeout then continue;
                if status <> eNone then break;
                changed := false;
                while ReadFile(queue, 0, PUInt8(@buffer[0]), SizeOf(buffer)) <> 0 do
                    changed := true;
                if changed then ApplyNetwork(registry, control);
            end;
        end;
    end;
    if queue <> 0 then CloseFile(queue);
    if control <> 0 then CloseFile(control);
    if registry <> 0 then CloseFile(registry);
    DeleteDirectory(ENDPOINT, nil);
end;

procedure Init;
begin
    if proc.mgr.create('netd', @NetMain, nil, 2) = nil then
        io.syslog.logln('netd', 'Could not start network configuration service.');
end;

initialization
    boot.mgr.registerBoot('svc.netd', @Init, 'Network Configuration Service', 'driver.net');

end.
