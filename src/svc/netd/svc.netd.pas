unit svc.netd;

interface

implementation

uses
    arch.x86.bda,
    core.strings,
    core.ds.lists,
    core.util,
    driver.net.types,
    driver.net.config,
    driver.net.util,
    driver.storage.filedispatch,
    driver.storage.fs.event,
    driver.storage.fs.registry,
    driver.storage.types,
    driver.storage.vfs,
    io.syslog,
    memory.heap,
    proc.mgr,
    proc.types,
    proc.virtual,
    svc.netd.arp,
    svc.netd.eth,
    svc.netd.icmp,
    svc.netd.ipv4,
    svc.netd.tcp,
    svc.netd.udp;

const 
    PROFILE =   '/cfg/asuro/net/';
    ENDPOINT =   '/dev/event/svc.netd';
    DHCP_CONTROL =   '/dev/net/protocol/dhcp';

type 
    TNetworkFrame = array[0..13] of Char;
    TNetworkPolicy = record
        TTL, TCPLow, TCPHigh, TCPBacklog, UDPLow, UDPHigh, UDPDepth : uint32;
    end;

var 
    executable : TVirtualExecutable;
    ethernet :   TEthernetHooks;
    ipv4Config :   TIPv4Configuration;
    advanceTCPTimers :   TTCPAdvanceTimers;
    expireICMPEchoes :   TICMPExpire;
    arpHooks : TARPHooks;
    appliedFrame : TNetworkFrame;
    profileApplied : Boolean;
    dhcpVolume :   TStorage_Volume;
    dhcpFilesystem :   TFilesystem;
    netdPID, dhcpPID : uint32;
    dhcpLaunching : Boolean;
    dhcpDesired, dhcpStart, dhcpStopping, leaseOpen :   Boolean;
    leaseToken, restartToken, nameserverToken :   uint8;
    nameserverRevision :   uint64;
    ipv4Changed : Boolean;
    leaseNameservers :   array[0..DHCP_MAX_NAMESERVERS * 16] of Char;

function LockNetwork : uint32;
var
    flags : uint32;
begin
    asm
        pushfd
        cli
        pop flags
    end;
    LockNetwork := flags;
end;

procedure UnlockNetwork(flags : uint32);
begin
    asm
        push flags
        popfd
    end;
end;

function ReadProfile(name : PChar; buffer : PUInt8; capacity : uint32) :   uint32;

var 
    path :   PChar;
    handle :   TFileHandle;
begin
    ReadProfile := 0;
    path := stringConcat(PROFILE, name);
    handle := OpenFile(path, omRead, nil);
    kfree(void(path));
    if handle = 0 then exit;
    ReadProfile := ReadFile(handle, 0, buffer, capacity);
    CloseFile(handle);
end;

function ReadFlag(name : PChar; var value : Boolean) :   Boolean;

var 
    bytes :   array[0..1] of uint8;
begin
    ReadFlag := false;
    if (ReadProfile(name, @bytes[0], SizeOf(bytes)) <> 1) or (bytes[0] > 1) then exit;
    value := bytes[0] = 1;
    ReadFlag := true;
end;

function ReadAddress(name : PChar; var frame : TNetworkFrame; offset : uint32) :   Boolean;

var 
    text :   array[0..15] of Char;
    index, count, field, value, digits :   uint32;
begin
    ReadAddress := false;
    count := ReadProfile(name, PUInt8(@text[0]), SizeOf(text));
    if (count = 0) or (count >= SizeOf(text)) then exit;
    field := 0;
    value := 0;
    digits := 0;
    for index := 0 to count - 1 do
        begin
            if text[index] = '.' then
                begin
                    if (digits = 0) or (field >= 3) then exit;
                    frame[offset + field] := Char(value);
                    inc(field);
                    value := 0;
                    digits := 0;
                end
            else
                begin
                    if not (text[index] In ['0'..'9']) or (digits = 3) then exit;
                    value := value * 10 + Ord(text[index]) - Ord('0');
                    if value > 255 then exit;
                    inc(digits);
                end;
        end;
    if (field <> 3) or (digits = 0) then exit;
    frame[offset + field] := Char(value);
    ReadAddress := true;
end;

function ValidStatic(var frame : TNetworkFrame) :   Boolean;

var 
    index, mask :   uint32;
begin
    ValidStatic := false;
    if (frame[2] = #0) or (Ord(frame[2]) >= 224) then exit;
    mask := 0;
    for index := 6 to 9 do
        mask := (mask shl 8) or Ord(frame[index]);
    if mask = 0 then exit;
    mask := not mask;
    ValidStatic := (mask = High(uint32)) or ((mask and (mask + 1)) = 0);
end;

function ReadNetworkFrame(var frame : TNetworkFrame) :   Boolean;

var 
    enabled, dhcp :   Boolean;
    index :   uint32;
begin
    for index := 0 to High(frame) do
        frame[index] := #0;
    frame[0] := #1;
    if not ReadFlag('enabled.bool', enabled) then exit(false);
    if not enabled then exit(true);
    if not ReadFlag('protocol/dhcp/enabled.bool', dhcp) then exit(false);
    if dhcp then
        begin
            frame[1] := #1;
            exit(true);
        end;
    frame[1] := #2;
    ReadNetworkFrame := ReadAddress('protocol/ipv4/address.txt', frame, 2) and
                        ReadAddress('protocol/ipv4/netmask.txt', frame, 6) and
                        ReadAddress('protocol/ipv4/gateway.txt', frame, 10) and ValidStatic(frame);
end;

procedure SetIPv4(var frame : TNetworkFrame; up : Boolean);

var 
    index :   uint32;
begin
    if ipv4Config.UP <> up then ipv4Changed := true;
    for index := 0 to 3 do
        begin
            if (ipv4Config.Address[index] <> Ord(frame[2 + index])) or
               (ipv4Config.Netmask[index] <> Ord(frame[6 + index])) or
               (ipv4Config.Gateway[index] <> Ord(frame[10 + index])) then
                ipv4Changed := true;
            ipv4Config.Address[index] := Ord(frame[2 + index]);
            ipv4Config.Netmask[index] := Ord(frame[6 + index]);
            ipv4Config.Gateway[index] := Ord(frame[10 + index]);
        end;
    ipv4Config.UP := up;
end;

procedure SetLeaseNameservers(data : PUInt8; length : uint32);

var 
    text :   array[0..DHCP_MAX_NAMESERVERS * 16] of Char;
    cursor :   PChar;
    address :   TIPv4Address;
    count :   uint32;
begin
    cursor := @text[0];
    while length <> 0 do
        begin
            copyIPv4(data, @address[0]);
            count := FormatIPv4Address(address, cursor);
            inc(cursor, count);
            cursor^ := #10;
            inc(cursor);
            data := PUInt8(uint32(data) + 4);
            dec(length, 4);
        end;
    cursor^ := #0;
    if stringEquals(@leaseNameservers[0], @text[0]) then exit;
    memcpy(uint32(@text[0]), uint32(@leaseNameservers[0]), uint32(cursor) - uint32(@text[0]) + 1);
    inc(nameserverRevision);
    NotifyChange(@nameserverToken);
end;

procedure WithdrawLease;
var
    frame : TNetworkFrame;
begin
    memset(uint32(@frame[0]), 0, SizeOf(frame));
    SetIPv4(frame, false);
    SetLeaseNameservers(nil, 0);
end;

procedure PublishIPv4Change;
var
    flags : uint32;
    changed : Boolean;
begin
    flags := LockNetwork;
    changed := ipv4Changed;
    ipv4Changed := false;
    UnlockNetwork(flags);
    if changed then PublishEvent(ENDPOINT, 'net.ipv4.changed');
end;

procedure ApplyIPv4(var frame : TNetworkFrame);
var
    flags : uint32;
begin
    flags := LockNetwork;
dhcpDesired := frame[1] = #1;
dhcpStart := dhcpDesired;
if dhcpPID <> 0 then
    begin
        dhcpStopping := true;
        proc.mgr.terminate(dhcpPID);
    end;
SetIPv4(frame, frame[1] = #2);
SetLeaseNameservers(nil, 0);
UnlockNetwork(flags);
end;

procedure SuperviseDHCP;
var
    flags, pid : uint32;
    daemon : PProcessContext;
    launch : Boolean;
begin
    flags := LockNetwork;
    if dhcpPID <> 0 then begin
        daemon := findByID(dhcpPID);
        if daemon = nil then begin
            dhcpPID := 0;
            dhcpStopping := false;
            if dhcpDesired then WithdrawLease;
        end else if (daemon^.State in [psFinished, psError]) and dhcpDesired then
            WithdrawLease;
    end;
    launch := dhcpDesired and dhcpStart and (dhcpPID = 0);
    if launch then begin
        dhcpStart := false;
        dhcpLaunching := true;
    end;
    UnlockNetwork(flags);
    if not launch then exit;

    pid := driver.storage.filedispatch.dispatch('/bin/svc/dhcpd', nil,
                                              nil, nil, nil);
    flags := LockNetwork;
    dhcpPID := pid;
    dhcpLaunching := false;
    if (pid <> 0) and dhcpStart then begin
        dhcpStopping := true;
        proc.mgr.terminate(pid);
    end;
    UnlockNetwork(flags);
    if pid = 0 then io.syslog.logln('netd', 'Could not start dhcpd.');
end;

function IsDHCPChild : Boolean;
begin
    IsDHCPChild := false;
    if not dhcpDesired or dhcpStopping or (CurrentProcess = nil) then exit;
    if dhcpPID <> 0 then exit(CurrentProcess^.ProcessID = dhcpPID);
    { The child can open the lease before dispatch returns its PID to netd. }
    IsDHCPChild := dhcpLaunching and (CurrentProcess^.ParentID = netdPID) and
                   stringEquals(@CurrentProcess^.Name[0], 'dhcpd');
end;

function OpenDHCPControl(volume : PStorage_Volume; directory, name : PChar;
                         allowCreate : Boolean; var size : uint32) :   Pointer;
begin
    size := 0;
    if (directory <> nil) and (directory^ <> #0) and not stringEquals(directory, '/') then exit(nil);
    if stringEquals(name, 'renew') then exit(@restartToken);
    if stringEquals(name, 'nameservers') then
        begin
            size := SizeOf(leaseNameservers) - 1;
            exit(@nameserverToken);
        end;
    if not stringEquals(name, 'lease') or not IsDHCPChild or leaseOpen then exit(nil);
    leaseOpen := true;
    OpenDHCPControl := @leaseToken;
end;

procedure CloseDHCPControl(context : Pointer);
var
    flags : uint32;
begin
    if context <> @leaseToken then exit;
    flags := LockNetwork;
leaseOpen := false;
if dhcpDesired and not dhcpStopping then WithdrawLease;
UnlockNetwork(flags);
end;

function ApplyLease(buffer : PUInt8; length : uint32) :   TError;

var 
    frame :   TNetworkFrame;
begin
    if not IsDHCPChild or not leaseOpen then exit(ePermissionDenied);
    if (length < SizeOf(frame)) or (length > SizeOf(frame) + SizeOf(TDHCPNameservers)) then exit(eInvalidArgument);
    if (length - SizeOf(frame)) Mod 4 <> 0 then exit(eInvalidArgument);
    memcpy(uint32(buffer), uint32(@frame[0]), SizeOf(frame));
    if frame[0] <> #1 then exit(eInvalidArgument);
    case frame[1] of 
        #0:
              begin
                  if length <> SizeOf(frame) then exit(eInvalidArgument);
                  WithdrawLease;
              end;
        #1:
              begin
                  if not ValidStatic(frame) then exit(eInvalidArgument);
                  SetIPv4(frame, true);
                  SetLeaseNameservers(PUInt8(uint32(buffer) + SizeOf(frame)), length - SizeOf(frame));
              end;
        else exit(eInvalidArgument);
    end;
    ApplyLease := eNone;
end;

function ReadDHCPControl(volume : PStorage_Volume; directory, name : PChar;
                         offset : uint32; buffer : PUInt32; length : uint32; context : Pointer) :   uint32;

var
    flags : uint32;
    count :   uint32;
begin
    if (context <> @nameserverToken) or (buffer = nil) then exit(0);
    flags := LockNetwork;
count := stringSize(@leaseNameservers[0]);
if offset >= count then count := 0
else
    begin
        dec(count, offset);
        if count > length then count := length;
        if count <> 0 then memcpy(uint32(@leaseNameservers[0]) + offset, uint32(buffer), count);
    end;
UnlockNetwork(flags);
ReadDHCPControl := count;
end;

function QueryDHCPControl(volume : PStorage_Volume; directory : Boolean; context : Pointer;
                          scope : TChangeScope; var source : Pointer; var revision : uint64;
                          var readable : Boolean) :   TError;
begin
    if directory or (scope <> csObject) or (context <> @nameserverToken) then exit(eNotSupported);
    source := @nameserverToken;
    revision := nameserverRevision;
    readable := false;
    QueryDHCPControl := eNone;
end;

procedure WriteDHCPControl(volume : PStorage_Volume; directory, name : PChar;
                           offset : uint32; buffer : PUInt32; length : uint32;
                           context : Pointer; bytesWritten : PUInt32; callback : TIOCallback; callbackData : Pointer);

var
    flags : uint32;
    status :   TError;
    announce :   Boolean;
begin
    announce := false;
    status := eInvalidArgument;
    if (offset = 0) and (buffer <> nil) then
        begin
            flags := LockNetwork;
    if context = @leaseToken then
        begin
            status := ApplyLease(PUInt8(buffer), length);
            if status = eNone then announce := ipv4Config.UP;
        end
    else if (context = @restartToken) and (length = 1) and (PChar(buffer)^ = '1') then
             begin
                 if not dhcpDesired then status := eDeviceNotReady
                 else
                     begin
                         dhcpStart := true;
                         if dhcpPID <> 0 then
                             begin
                                 dhcpStopping := true;
                                 proc.mgr.terminate(dhcpPID);
                             end;
                         status := eNone;
                     end;
             end;
    UnlockNetwork(flags);
end;
if announce then
    begin
        arpHooks.Announce;
        if (ipv4Config.Gateway[0] <> 0) then arpHooks.Request(@ipv4Config.Gateway[0]);
    end;
if bytesWritten <> nil then
    begin
        bytesWritten^ := 0;
        if status = eNone then bytesWritten^ := length;
    end;
if callback <> nil then callback(status, callbackData);
end;

procedure AddControlEntry(entries : PLinkedListBase; name : PChar);

var 
    entry :   PDirectory_Entry;
begin
    entry := PDirectory_Entry(LL_Add(entries));
    if entry = nil then exit;
    memset(uint32(entry), 0, SizeOf(TDirectory_Entry));
    entry^.entryType := fileEntry;
    entry^.fileName := stringCopy(name);
end;

function ListDHCPControl(volume : PStorage_Volume; directory : PChar; status : PUInt32) :   PLinkedListBase;

var 
    entries :   PLinkedListBase;
begin
    if status <> nil then status^ := Ord(eDirectoryDoesNotExist);
    if (directory <> nil) and (directory^ <> #0) and not stringEquals(directory, '/') then exit(nil);
    entries := LL_New(SizeOf(TDirectory_Entry));
    if entries = nil then
        begin
            if status <> nil then status^ := Ord(eOutOfMemory);
            exit(nil);
        end;
    AddControlEntry(entries, 'lease');
    AddControlEntry(entries, 'renew');
    AddControlEntry(entries, 'nameservers');
    if status <> nil then status^ := Ord(eNone);
    ListDHCPControl := entries;
end;

procedure MountDHCPControl;
begin
    dhcpFilesystem.sName := 'dhcp';
    dhcpFilesystem.readDirCallback := @ListDHCPControl;
    dhcpFilesystem.openFileModeCallback := @OpenDHCPControl;
    dhcpFilesystem.closeFileCallback := @CloseDHCPControl;
    dhcpFilesystem.readOffsetCallback := @ReadDHCPControl;
    dhcpFilesystem.queryChangeCallback := @QueryDHCPControl;
    dhcpFilesystem.writeOffsetAsyncCallback := @WriteDHCPControl;
    dhcpVolume.filesystem := @dhcpFilesystem;
    dhcpVolume.lifecycleFlags := STORAGE_VOLUME_FLAG_DEVICELESS;
    if mountVolume(DHCP_CONTROL, @dhcpVolume) <> pvRegistered then
        io.syslog.logln('netd', 'Could not mount DHCP controls.');
end;

function ReadPolicy(var policy : TNetworkPolicy) : Boolean;
begin
    ReadPolicy := ReadNetworkNumber('/cfg/asuro/net/protocol/ipv4/default-ttl.u8', 1, policy.TTL) and
                  ReadNetworkNumber('/cfg/asuro/net/protocol/tcp/ephemeral-low.u16', 2, policy.TCPLow) and
                  ReadNetworkNumber('/cfg/asuro/net/protocol/tcp/ephemeral-high.u16', 2, policy.TCPHigh) and
                  ReadNetworkNumber('/cfg/asuro/net/protocol/tcp/default-listen-backlog.u8', 1, policy.TCPBacklog) and
                  ReadNetworkNumber('/cfg/asuro/net/protocol/udp/ephemeral-low.u16', 2, policy.UDPLow) and
                  ReadNetworkNumber('/cfg/asuro/net/protocol/udp/ephemeral-high.u16', 2, policy.UDPHigh) and
                  ReadNetworkNumber('/cfg/asuro/net/protocol/udp/default-rx-depth.u16', 2, policy.UDPDepth) and
                  (policy.TTL <> 0) and (policy.TCPLow <> 0) and (policy.TCPHigh >= policy.TCPLow) and
                  (policy.TCPBacklog <> 0) and (policy.UDPLow <> 0) and (policy.UDPHigh >= policy.UDPLow) and
                  (policy.UDPDepth <> 0) and (policy.UDPDepth <= 256);
end;

function SameProfile(var frame : TNetworkFrame) : Boolean;
var
    index : uint32;
begin
    if not profileApplied then exit(false);
    for index := 0 to High(frame) do
        if frame[index] <> appliedFrame[index] then exit(false);
    SameProfile := true;
end;

procedure ApplyNetwork(registry, control : TFileHandle; carrier : Boolean);
var
    frame : TNetworkFrame;
    policy : TNetworkPolicy;
    before, after : uint64;
    attempt : uint32;
    valid : Boolean;
begin
    for attempt := 1 to 3 do begin
        if GetChangeRevision(registry, csSubtree, before) <> eNone then exit;
        valid := ReadPolicy(policy) and ReadNetworkFrame(frame);
        if GetChangeRevision(registry, csSubtree, after) <> eNone then exit;
        if before <> after then continue;
        if not valid then begin
            io.syslog.logln('netd', 'Missing or invalid network settings.');
            exit;
        end;
        svc.netd.ipv4.ConfigureTTL(policy.TTL);
        svc.netd.tcp.ConfigurePorts(policy.TCPLow, policy.TCPHigh, policy.TCPBacklog);
        svc.netd.udp.ConfigurePorts(policy.UDPLow, policy.UDPHigh, policy.UDPDepth);
        if not carrier or SameProfile(frame) then exit;
        if WriteFile(control, 0, PUInt8(@frame[0]), SizeOf(frame)) <> SizeOf(frame) then begin
            io.syslog.logln('netd', 'Network profile could not be applied.');
            exit;
        end;
        ethernet.EnableTX(false);
        ApplyIPv4(frame);
        ethernet.EnableTX(frame[1] <> #0);
        if frame[1] = #2 then begin
            arpHooks.Announce;
            if not IPEqual(@ipv4Config.Gateway[0], @NULL_IP[0]) then arpHooks.Request(@ipv4Config.Gateway[0]);
        end;
        appliedFrame := frame;
        profileApplied := true;
        case frame[1] of
            #0: io.syslog.logln('netd', 'Ethernet disabled.');
            #1: io.syslog.logln('netd', 'Ethernet enabled with DHCP.');
            #2: io.syslog.logln('netd', 'Ethernet enabled with static IPv4.');
        end;
        exit;
    end;
end;

procedure DisableNetwork(control : TFileHandle);

var 
    frame :   TNetworkFrame;
begin
    profileApplied := false;
    ethernet.EnableTX(false);
    memset(uint32(@frame[0]), 0, SizeOf(frame));
    frame[0] := #1;
    if control <> 0 then WriteFile(control, 0, PUInt8(@frame[0]), SizeOf(frame));
    ApplyIPv4(frame);
end;

function CarrierUp(link : TFileHandle) :   Boolean;

var 
    text :   array[0..3] of Char;
    count :   uint32;
begin
    count := ReadFile(link, 0, PUInt8(@text[0]), SizeOf(text));
    CarrierUp := (count = 2) and (text[0] = 'u') and (text[1] = 'p');
end;

procedure RunNetworkLoop(context : PProcessContext; const adapter : TAdapterPath;
                         registry, control, receive, link, transmit : TFileHandle);
const
    TIMER_INTERVAL_MS = 10;
var
    frame : array[0..1513] of uint8;
    watches : array[0..3] of TChangeWatch;
    deadline : uint64;
    selected : sint32;
    lastTick, tick, count : uint32;
    status : TError;
    carrier, timerDue : Boolean;
    current : TAdapterPath;
begin
    watches[0].Handle := link;
    watches[0].Scope := csObject;
    watches[1].Handle := registry;
    watches[1].Scope := csSubtree;
    watches[2].Handle := receive;
    watches[2].Scope := csObject;
    watches[2].Revision := 0;
    watches[3].Handle := transmit;
    watches[3].Scope := csObject;
    if GetChangeRevision(link, csObject, watches[0].Revision) <> eNone then exit;
    if GetChangeRevision(registry, csSubtree, watches[1].Revision) <> eNone then exit;
    if GetChangeRevision(transmit, csObject, watches[3].Revision) <> eNone then exit;
    carrier := CarrierUp(link);
    ApplyNetwork(registry, control, carrier);
    PublishEvent(ENDPOINT, 'net.adapter.selected');
    PublishIPv4Change;
    lastTick := Counters.c32;
    deadline := ChangeDeadlineAfter(TIMER_INTERVAL_MS);
    while context^.PendingMsg <> smTerminate do begin
        status := AwaitChanges(watches, deadline, selected);
        if (status <> eNone) and (status <> eIOTimeout) then break;
        timerDue := Counters.c64 >= deadline;
        if selected = 0 then begin
            if CarrierUp(link) <> carrier then begin
                carrier := not carrier;
                if carrier then ApplyNetwork(registry, control, true)
                else DisableNetwork(control);
            end;
        end else if selected = 1 then begin
            if not ReadAdapterPath(current) or not stringEquals(@current[0], @adapter[0]) then break;
            ApplyNetwork(registry, control, carrier);
        end;
        if timerDue then begin
            tick := Counters.c32;
            advanceTCPTimers(tick - lastTick);
            expireICMPEchoes;
            lastTick := tick;
            deadline := ChangeDeadlineAfter(TIMER_INTERVAL_MS);
        end;
        if (selected = 3) or timerDue then ethernet.DrainTX(transmit);
        if status = eNone then begin
            count := ReadFile(receive, 0, @frame[0], SizeOf(frame));
            if count <> 0 then ethernet.ReceiveFrame(@frame[0], uint16(count));
        end;
        SuperviseDHCP;
        PublishIPv4Change;
    end;
end;

procedure ServeNetwork(context : PProcessContext);
var
    registry, control, receive, link, transmit : TFileHandle;
    adapter : TAdapterPath;
    revision : uint64;
    status : TError;
    missing : Boolean;
begin
    if CreateDirectory(ENDPOINT, nil) <> eNone then exit;
    if not (DeclareEvent(ENDPOINT, 'ready', true) and
            DeclareEvent(ENDPOINT, 'net.adapter.selected', false) and
            DeclareEvent(ENDPOINT, 'net.ipv4.changed', false)) then
        io.syslog.logln('netd', 'Could not declare network events.');
    if WaitRegistryDiscovery(ENDPOINT, 0) then begin
        registry := OpenDirectory('/cfg', nil);
        if registry <> 0 then begin
            if (PathValid('/dev/net/protocol/arp') = pvDirectory) and
               (PathValid('/dev/net/protocol/ipv4') = pvDirectory) and
               (PathValid('/dev/net/protocol/icmp') = pvDirectory) and
               (PathValid('/dev/net/protocol/tcp') = pvDirectory) and
               (PathValid('/dev/net/protocol/udp') = pvDirectory) and
               (PathValid(DHCP_CONTROL) = pvDirectory) then
                PublishEvent(ENDPOINT, 'ready');
            missing := false;
            while context^.PendingMsg <> smTerminate do begin
                if GetChangeRevision(registry, csSubtree, revision) <> eNone then break;
                if ReadAdapterPath(adapter) and ethernet.LoadAdapterMAC(adapter) then begin
                    control := OpenAdapterFile(adapter, 'config', omWrite);
                    receive := OpenAdapterFile(adapter, 'rx', omRead);
                    link := OpenAdapterFile(adapter, 'link', omRead);
                    transmit := OpenAdapterFile(adapter, 'tx', omWrite);
                    if (control <> 0) and (receive <> 0) and (link <> 0) and (transmit <> 0) then begin
                        missing := false;
                        RunNetworkLoop(context, adapter, registry, control, receive, link, transmit);
                    end;
                    DisableNetwork(control);
                    PublishIPv4Change;
                    if transmit <> 0 then CloseFile(transmit);
                    if link <> 0 then CloseFile(link);
                    if receive <> 0 then CloseFile(receive);
                    if control <> 0 then CloseFile(control);
                    if GetChangeRevision(registry, csSubtree, revision) <> eNone then break;
                    if context^.PendingMsg = smTerminate then break;
                    if ReadAdapterPath(adapter) and ethernet.LoadAdapterMAC(adapter) then begin
                        status := AwaitChange(registry, csSubtree, revision, ChangeDeadlineAfter(250));
                        if (status <> eNone) and (status <> eIOTimeout) then break;
                        continue;
                    end;
                end;
                if not missing then io.syslog.logln('netd', 'Selected network adapter is missing or invalid.');
                missing := true;
                status := AwaitChange(registry, csSubtree, revision, ChangeDeadlineAfter(250));
                if (status <> eNone) and (status <> eIOTimeout) then break;
            end;
            CloseFile(registry);
        end;
    end;
    DeleteDirectory(ENDPOINT, nil);
end;

function UnmountDHCPControl :   Boolean;
var
    flags : uint32;
begin
    flags := LockNetwork;
UnmountDHCPControl := InvalidateMountedVolume(@dhcpVolume, DHCP_CONTROL);
UnlockNetwork(flags);
end;

procedure StopEndpoints;
begin
    while not svc.netd.tcp.Shutdown do
        proc_sleep_ms(1);
    while not svc.netd.udp.Shutdown do
        proc_sleep_ms(1);
    while not svc.netd.icmp.Shutdown do
        proc_sleep_ms(1);
    while not svc.netd.arp.Shutdown do
        proc_sleep_ms(1);
    while not svc.netd.ipv4.Shutdown do
        proc_sleep_ms(1);
    while not UnmountDHCPControl do
        proc_sleep_ms(1);
end;

procedure InitEndpoints; forward;

procedure NetMain(context : PProcessContext);

var 
    deadline :   uint64;
begin
    netdPID := context^.ProcessID;
    InitEndpoints;
    ServeNetwork(context);
    deadline := ChangeDeadlineAfter(250);
    while (dhcpPID <> 0) and (Counters.c64 < deadline) do
        begin
            SuperviseDHCP;
            if dhcpPID <> 0 then proc_sleep_ms(1);
        end;
    if dhcpPID <> 0 then proc.mgr.kill(dhcpPID);
    StopEndpoints;
    io.syslog.logln('netd', 'Network service stopped.');
end;

procedure InitEndpoints;

var 
    ipv4Hooks :   TIPv4Hooks;
begin
    svc.netd.eth.Init(ethernet);
    svc.netd.arp.Init(ethernet, @ipv4Config, arpHooks);
    svc.netd.ipv4.Init(ethernet, @ipv4Config, arpHooks, ipv4Hooks);
    svc.netd.icmp.Init(ethernet, @ipv4Config, arpHooks, ipv4Hooks, expireICMPEchoes);
    svc.netd.tcp.Init(ethernet, @ipv4Config, arpHooks, ipv4Hooks, advanceTCPTimers);
    svc.netd.udp.Init(ipv4Hooks, ethernet, arpHooks, @ipv4Config);
    MountDHCPControl;
end;

initialization
    executable.Path := '/bin/svc/netd';
    executable.DisplayName := 'netd';
    executable.EntryPoint := @NetMain;
    executable.DefaultPriority := 2;
    executable.RequiresSingleInstance := true;
    proc.virtual.RegisterExecutable(executable);

end.
