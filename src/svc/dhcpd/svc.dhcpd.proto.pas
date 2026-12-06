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

unit svc.dhcpd.proto;

interface

uses
    driver.storage.vfs.types,
    driver.net.types,
    driver.storage.vfs;

const
    DHCP_EVENT_ENDPOINT = '/dev/event/svc.dhcpd';

procedure Init(transmit, settings : TFileHandle; const mac : TMACAddress);
procedure Receive(recordData : PUInt8; length : uint32; now : uint64);
procedure Tick(now : uint64);
function Deadline : uint64;
procedure Release;

implementation

uses
    core.rand,
    core.util,
    driver.net.util,
    driver.storage.fs.event,
    io.syslog;

const
    RECORD_HEADER = 8;
    CLOCK_HZ = 1024;
    RETRY_TICKS = 4 * CLOCK_HZ;
    DISCOVER = 1;
    OFFER = 2;
    REQUEST = 3;
    ACK = 5;
    NAK = 6;
    RELEASE_MESSAGE = 7;
    DHCP_MASK = 1;
    DHCP_ROUTER = 3;
    DHCP_DNS = 6;
    DHCP_REQUESTED_IP = 50;
    DHCP_LEASE_TIME = 51;
    DHCP_MESSAGE = 53;
    DHCP_SERVER = 54;
    DHCP_PARAMETERS = 55;
    DHCP_T1 = 58;
    DHCP_T2 = 59;

type
    TDHCPPhase = (dpDiscover, dpRequest, dpBound, dpRenew, dpRebind);
    TDHCPReply = record
        MessageType : uint8;
        Mask, Gateway, Server : TIPv4Address;
        Lifetime, Renewal, Rebinding : uint32;
        Nameservers : TDHCPNameservers;
        NameserverCount : uint32;
    end;

var
    transmitHandle, settingsHandle : TFileHandle;
    adapterMAC : TMACAddress;
    phase : TDHCPPhase;
    transaction : uint32;
    address, mask, gateway, server : TIPv4Address;
    nameservers : TDHCPNameservers;
    nameserverCount : uint32;
    retryAt, renewAt, rebindAt, expireAt : uint64;
    leased : Boolean;

function Network32(data : PChar) : uint32;
begin
    Network32 := (uint32(Ord(data[0])) shl 24) or (uint32(Ord(data[1])) shl 16) or
                 (uint32(Ord(data[2])) shl 8) or Ord(data[3]);
end;

function ParseReply(data : PChar; length : uint32; var reply : TDHCPReply) : Boolean;
var
    index, option, size : uint32;
begin
    memset(uint32(@reply), 0, SizeOf(reply));
    index := SizeOf(TDHCPHeader);
    while index < length do begin
        option := Ord(data[index]);
        inc(index);
        if option = 255 then exit(reply.MessageType <> 0);
        if option = 0 then continue;
        if index >= length then exit(false);
        size := Ord(data[index]);
        inc(index);
        if size > length - index then exit(false);
        case option of
            DHCP_MESSAGE: if size = 1 then reply.MessageType := Ord(data[index]);
            DHCP_MASK: if size = 4 then copyIPv4(@data[index], @reply.Mask[0]);
            DHCP_ROUTER: if size >= 4 then copyIPv4(@data[index], @reply.Gateway[0]);
            DHCP_DNS: if (size <> 0) and (size mod 4 = 0) then begin
                reply.NameserverCount := size div 4;
                memcpy(uint32(@data[index]), uint32(@reply.Nameservers[0]), size);
            end;
            DHCP_SERVER: if size = 4 then copyIPv4(@data[index], @reply.Server[0]);
            DHCP_LEASE_TIME: if size = 4 then reply.Lifetime := Network32(@data[index]);
            DHCP_T1: if size = 4 then reply.Renewal := Network32(@data[index]);
            DHCP_T2: if size = 4 then reply.Rebinding := Network32(@data[index]);
        end;
        inc(index, size);
    end;
    ParseReply := false;
end;

procedure AppendOption(var target : PChar; tag, length : uint8; data : Pointer);
begin
    target[0] := Char(tag);
    target[1] := Char(length);
    inc(target, 2);
    memcpy(uint32(data), uint32(target), length);
    inc(target, length);
end;

procedure SendMessage(messageType : uint8);
var
    recordData : array[0..307] of uint8;
    header : PDHCPHeader;
    option : PChar;
    parameters : array[0..5] of uint8;
begin
    memset(uint32(@recordData[0]), 0, SizeOf(recordData));
    recordData[0] := 1;
    recordData[7] := 67;
    if (phase = dpRenew) or (messageType = RELEASE_MESSAGE) then
        copyIPv4(@server[0], @recordData[2])
    else copyIPv4(@BROADCAST_IP[0], @recordData[2]);
    header := PDHCPHeader(@recordData[RECORD_HEADER]);
    header^.Message_Type := 1;
    header^.Hardware_Type := 1;
    header^.Hardware_Address_Length := 6;
    header^.Transaction_ID := switchendian32(transaction);
    if phase in [dpDiscover, dpRequest] then header^.Bootp_Flags := switchendian16($8000)
    else copyIPv4(@address[0], @header^.Client_IP[0]);
    copyMAC(@adapterMAC[0], @header^.Client_MAC[0]);
    memcpy(uint32(@DHCP_MAGIC[0]), uint32(@header^.Magic_Cookie[0]), 4);
    option := PChar(uint32(header) + SizeOf(TDHCPHeader));
    AppendOption(option, DHCP_MESSAGE, 1, @messageType);
    if (phase = dpRequest) and (messageType = REQUEST) then
        AppendOption(option, DHCP_REQUESTED_IP, 4, @address[0]);
    if ((phase = dpRequest) and (messageType = REQUEST)) or (messageType = RELEASE_MESSAGE) then
        AppendOption(option, DHCP_SERVER, 4, @server[0]);
    if messageType <> RELEASE_MESSAGE then begin
        parameters[0] := DHCP_MASK;
        parameters[1] := DHCP_ROUTER;
        parameters[2] := DHCP_DNS;
        parameters[3] := DHCP_LEASE_TIME;
        parameters[4] := DHCP_T1;
        parameters[5] := DHCP_T2;
        AppendOption(option, DHCP_PARAMETERS, SizeOf(parameters), @parameters[0]);
    end;
    option^ := Char(255);
    if WriteFile(transmitHandle, 0, @recordData[0], SizeOf(recordData)) <> SizeOf(recordData) then
        io.syslog.logln('dhcpd', 'UDP transmit unavailable.');
end;

function PublishLease(active : Boolean) : Boolean;
var
    recordData : array[0..13 + SizeOf(TDHCPNameservers)] of uint8;
    length : uint32;
begin
    memset(uint32(@recordData[0]), 0, SizeOf(recordData));
    recordData[0] := 1;
    length := 14;
    if active then begin
        recordData[1] := 1;
        copyIPv4(@address[0], @recordData[2]);
        copyIPv4(@mask[0], @recordData[6]);
        copyIPv4(@gateway[0], @recordData[10]);
        if nameserverCount <> 0 then begin
            memcpy(uint32(@nameservers[0]), uint32(@recordData[14]), nameserverCount * 4);
            inc(length, nameserverCount * 4);
        end;
    end;
    PublishLease := WriteFile(settingsHandle, 0, @recordData[0], length) = length;
end;

procedure ClearLease;
begin
    if PublishLease(false) and leased then
        PublishEvent(DHCP_EVENT_ENDPOINT, 'dhcp.lease.lost');
end;

procedure StartDiscovery(now : uint64);
begin
    transaction := rand32;
    phase := dpDiscover;
    leased := false;
    retryAt := now + RETRY_TICKS;
    nameserverCount := 0;
    io.syslog.logln('dhcpd', 'DHCPDiscover');
    SendMessage(DISCOVER);
end;

procedure Init(transmit, settings : TFileHandle; const mac : TMACAddress);
begin
    transmitHandle := transmit;
    settingsHandle := settings;
    adapterMAC := mac;
    phase := dpDiscover;
    leased := false;
    retryAt := 0;
end;

procedure Receive(recordData : PUInt8; length : uint32; now : uint64);
var
    header : PDHCPHeader;
    reply : TDHCPReply;
begin
    if (length < RECORD_HEADER + SizeOf(TDHCPHeader)) or (PChar(recordData)[0] <> #1) or
       (PChar(recordData)[6] <> #0) or (PChar(recordData)[7] <> #67) then exit;
    header := PDHCPHeader(uint32(recordData) + RECORD_HEADER);
    if (header^.Message_Type <> 2) or (header^.Hardware_Type <> 1) or (header^.Hardware_Address_Length <> 6) then exit;
    if (switchendian32(header^.Transaction_ID) <> transaction) or not MACEqual(@header^.Client_MAC[0], @adapterMAC[0]) then exit;
    if (Network32(@header^.Magic_Cookie[0]) <> $63825363) or
       not ParseReply(PChar(header), length - RECORD_HEADER, reply) then exit;
    if phase = dpDiscover then begin
        if (reply.MessageType <> OFFER) or IPEqual(@reply.Server[0], @NULL_IP[0]) then exit;
        copyIPv4(@header^.Your_IP[0], @address[0]);
        server := reply.Server;
        phase := dpRequest;
        retryAt := now + RETRY_TICKS;
        io.syslog.logln('dhcpd', 'Process OFFER.');
        SendMessage(REQUEST);
        exit;
    end;
    if not (phase in [dpRequest, dpRenew, dpRebind]) then exit;
    if (phase <> dpRebind) and not IPEqual(@reply.Server[0], @server[0]) then exit;
    if reply.MessageType = NAK then begin
        ClearLease;
        StartDiscovery(now);
        exit;
    end;
    if (reply.MessageType <> ACK) or (reply.Lifetime = 0) then exit;
    if not IPEqual(@header^.Your_IP[0], @NULL_IP[0]) then copyIPv4(@header^.Your_IP[0], @address[0]);
    if (phase = dpRequest) or not IPEqual(@reply.Mask[0], @NULL_IP[0]) then mask := reply.Mask;
    if (phase = dpRequest) or not IPEqual(@reply.Gateway[0], @NULL_IP[0]) then gateway := reply.Gateway;
    if not IPEqual(@reply.Server[0], @NULL_IP[0]) then server := reply.Server;
    if (phase = dpRequest) or (reply.NameserverCount <> 0) then begin
        nameserverCount := reply.NameserverCount;
        nameservers := reply.Nameservers;
    end;
    if not PublishLease(true) then exit;
    if leased then PublishEvent(DHCP_EVENT_ENDPOINT, 'dhcp.lease.renewed')
    else PublishEvent(DHCP_EVENT_ENDPOINT, 'dhcp.lease.acquired');
    leased := true;
    phase := dpBound;
    expireAt := now + uint64(reply.Lifetime) * CLOCK_HZ;
    if (reply.Renewal = 0) or (reply.Renewal >= reply.Lifetime) then reply.Renewal := reply.Lifetime div 2;
    if (reply.Rebinding <= reply.Renewal) or (reply.Rebinding >= reply.Lifetime) then
        reply.Rebinding := reply.Lifetime - reply.Lifetime div 8;
    renewAt := now + uint64(reply.Renewal) * CLOCK_HZ;
    rebindAt := now + uint64(reply.Rebinding) * CLOCK_HZ;
    io.syslog.logln('dhcpd', 'Process ACK.');
end;

procedure Tick(now : uint64);
begin
    if leased and (now >= expireAt) then begin
        ClearLease;
        StartDiscovery(now);
    end else if (phase = dpBound) and (now >= renewAt) then begin
        phase := dpRenew;
        transaction := rand32;
        retryAt := now + RETRY_TICKS;
        SendMessage(REQUEST);
    end else if (phase = dpRenew) and (now >= rebindAt) then begin
        phase := dpRebind;
        retryAt := now + RETRY_TICKS;
        SendMessage(REQUEST);
    end else if (phase <> dpBound) and (now >= retryAt) then begin
        if leased then begin
            retryAt := now + RETRY_TICKS;
            SendMessage(REQUEST);
        end else StartDiscovery(now);
    end;
end;

function Deadline : uint64;
begin
    case phase of
        dpBound: Deadline := renewAt;
        dpRenew: if rebindAt < retryAt then Deadline := rebindAt else Deadline := retryAt;
        dpRebind: if expireAt < retryAt then Deadline := expireAt else Deadline := retryAt;
        else Deadline := retryAt;
    end;
end;

procedure Release;
begin
    if leased then begin
        SendMessage(RELEASE_MESSAGE);
        ClearLease;
        leased := false;
    end;
end;

end.
