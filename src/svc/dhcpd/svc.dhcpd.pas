unit svc.dhcpd;

interface

uses
    proc.types;

implementation

uses
    arch.x86.bda,
    core.strings,
    driver.net.types,
    driver.net.config,
    driver.storage.fs.event,
    driver.storage.types,
    driver.storage.vfs,
    io.syslog,
    proc.virtual,
    svc.dhcpd.proto;

var
    executable : TVirtualExecutable;

function ReadMAC(var address : TMACAddress) : Boolean;
var
    handle : TFileHandle;
    text : array[0..16] of Char;
    pair : array[0..2] of Char;
    index, count : uint32;
begin
    handle := OpenSelectedAdapterFile('mac', omRead);
    if handle = 0 then exit(false);
    count := ReadFile(handle, 0, PUInt8(@text[0]), SizeOf(text));
    CloseFile(handle);
    if count <> SizeOf(text) then exit(false);
    pair[2] := #0;
    for index := 0 to High(address) do begin
        pair[0] := text[index * 3];
        pair[1] := text[index * 3 + 1];
        address[index] := hexStringToInt(@pair[0]);
    end;
    ReadMAC := true;
end;

procedure Run(context : PProcessContext; receive : TFileHandle);
var
    data : array[0..1479] of uint8;
    revision : uint64;
    count, index : uint32;
    status : TError;
begin
    revision := 0;
    while not (context^.PendingMsg in [smTerminate, smKill]) do begin
        svc.dhcpd.proto.Tick(Counters.c64);
        status := AwaitChange(receive, csObject, revision, svc.dhcpd.proto.Deadline);
        if (status <> eNone) and (status <> eIOTimeout) then break;
        for index := 1 to 16 do begin
            count := ReadFile(receive, 0, @data[0], SizeOf(data));
            if count = 0 then break;
            svc.dhcpd.proto.Receive(@data[0], count, Counters.c64);
        end;
    end;
end;

procedure Main(context : PProcessContext);
var
    action, receive, transmit, settings : TFileHandle;
    port : PChar;
    mac : TMACAddress;
    events : Boolean;
begin
    if not ReadMAC(mac) then exit;
    settings := OpenFile('/dev/net/protocol/dhcp/lease', omWrite, nil);
    if settings = 0 then exit;
    action := OpenFile('/dev/net/protocol/udp/bind', omWrite, nil);
    receive := 0;
    transmit := 0;
    if action <> 0 then begin
        port := '68';
        if WriteFile(action, 0, PUInt8(port), 2) = 2 then begin
            receive := OpenFile('/dev/net/protocol/udp/68/rx', omRead, nil);
            transmit := OpenFile('/dev/net/protocol/udp/68/tx', omWrite, nil);
        end;
        CloseFile(action);
    end;
    events := false;
    if (receive <> 0) and (transmit <> 0) then begin
        events := CreateDirectory(DHCP_EVENT_ENDPOINT, nil) = eNone;
        if events then
            if not (DeclareEvent(DHCP_EVENT_ENDPOINT, 'ready', false) and
                    DeclareEvent(DHCP_EVENT_ENDPOINT, 'stopped', false) and
                    DeclareEvent(DHCP_EVENT_ENDPOINT, 'dhcp.lease.acquired', false) and
                    DeclareEvent(DHCP_EVENT_ENDPOINT, 'dhcp.lease.renewed', false) and
                    DeclareEvent(DHCP_EVENT_ENDPOINT, 'dhcp.lease.lost', false)) then
                io.syslog.logln('dhcpd', 'Could not declare DHCP events.');
        svc.dhcpd.proto.Init(transmit, settings, mac);
        if events then PublishEvent(DHCP_EVENT_ENDPOINT, 'ready');
        Run(context, receive);
        svc.dhcpd.proto.Release;
    end else io.syslog.logln('dhcpd', 'Could not open UDP port 68.');
    if receive <> 0 then CloseFile(receive);
    if transmit <> 0 then CloseFile(transmit);
    CloseFile(settings);
    if events then begin
        PublishEvent(DHCP_EVENT_ENDPOINT, 'stopped');
        DeleteDirectory(DHCP_EVENT_ENDPOINT, nil);
    end;
end;

initialization
    executable.Path := '/bin/svc/dhcpd';
    executable.DisplayName := 'dhcpd';
    executable.EntryPoint := @Main;
    executable.DefaultPriority := 2;
    executable.RequiresSingleInstance := true;
    proc.virtual.RegisterExecutable(executable);

end.
