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

{ 
	Driver->Net->L3->ARP - Address Resolution Protocol Driver.
	
	@author(Kieron Morris <kjm@kieronmorris.me>)
}
unit svc.netd.arp;

interface

uses
    debug.tracer,
    memory.heap,
    core.util,
    arch.x86.util,
    core.ds.lists,
    driver.net.types,
    driver.net.util,
    svc.netd.eth;

type
    PARPCacheRecord = ^TARPCacheRecord;
    TARPCacheRecord = record
        MAC : TMACAddress;
        IP  : TIPv4Address;
    end;

type
    TARPAnnounce = procedure;
    TARPRequest = procedure(ip : PUInt8);
    TARPResolve = function(ip : PUInt8) : PUInt8;
    TARPHooks = record
        Announce : TARPAnnounce;
        Request : TARPRequest;
        Resolve : TARPResolve;
    end;

procedure Init(const link : TEthernetHooks; settings : PIPv4Configuration; var hooks : TARPHooks);

function Shutdown : Boolean;

implementation

uses
    driver.storage.vfs.types,
    io.syslog,
    core.strings,
    driver.storage.types,
    driver.storage.vfs;

var
    ipv4Config : PIPv4Configuration;
    ethernet : TEthernetHooks;
    Registered : Boolean = false;
    Cache : PLinkedListBase;
    filesystem : TFilesystem;
    arpVolume : TStorage_Volume;
    requestToken : uint8;

function findCacheRecordByMAC(mac : puint8) : PARPCacheRecord;
var
    i : uint32;
    r : PARPCacheRecord;

begin
    push_trace('svc.netd.arp.findCacheRecordByMAC');
    findCacheRecordByMAC:= nil;
    if LL_Size(Cache) > 0 then begin
        for i:=0 to LL_Size(Cache)-1 do begin
            r:= PARPCacheRecord(LL_Get(Cache, i));
            if MACEqual(mac, @r^.MAC[0]) then begin
                findCacheRecordByMAC:= r;
                break;
            end;
        end;
    end;
end;

function findCacheRecordByIP(ip : puint8) : PARPCacheRecord;
var
    i : uint32;
    r : PARPCacheRecord;

begin
    push_trace('svc.netd.arp.findCacheRecordByIP');
    findCacheRecordByIP:= nil;
    if LL_Size(Cache) > 0 then begin
        for i:=0 to LL_Size(Cache)-1 do begin
            r:= PARPCacheRecord(LL_Get(Cache, i));
            if IPEqual(ip, @r^.IP[0]) then begin
                findCacheRecordByIP:= r;
                break;
            end;
        end;
    end;
end;

procedure send(hType : uint16; pType : uint16; op : uint16; p_context : PPacketContext);
var
    buf : void;
    hdr : PARPHeader;
    hSize, pSize : uint8;

begin
    push_trace('svc.netd.arp.send');
    if p_context <> nil then begin
        buf:= kalloc(sizeof(TARPHeader));
        hdr:= PARPHeader(buf);
        case hType of
            $1 : hSize:= 6;
            else hSize:= 0;
        end;
        case pType of
            $0800 : pSize:= 4;
            else pSize:= 0;
        end;
        if (hSize > 0) and (pSize > 0) then begin
            hdr^.Hardware_Type_Hi:= hType SHR 8;
            hdr^.Hardware_Type_Lo:= hType AND $FF;
            hdr^.Protocol_Type_Hi:= pType SHR 8;
            hdr^.Protocol_Type_Lo:= pType AND $FF;
            hdr^.Hardware_Address_Length:= hSize;
            hdr^.Protocol_Address_Length:= pSize;
            hdr^.Operation_Hi:= op SHR 8;
            hdr^.Operation_Lo:= op AND $FF;
            copyMAC(@p_context^.MAC.Source[0], @hdr^.Source_Hardware[0]);
            //copyMAC(@FORCE_MAC[0], @hdr^.Source_Hardware[0]);
            copyIPv4(@p_context^.IP.Source[0], @hdr^.Source_Protocol[0]);
            copyMAC(@p_context^.MAC.Destination[0], @hdr^.Destination_Hardware[0]);
            copyIPv4(@p_context^.IP.Destination[0], @hdr^.Destination_Protocol[0]);
            if MACEqual(@p_context^.MAC.Destination[0], @NULL_MAC[0]) then begin
                CopyMAC(@BROADCAST_MAC[0], @p_context^.MAC.Destination[0]);
            end;
            ethernet.send(buf, sizeof(TARPHeader), $0806, p_context);
        end;
        kfree(buf);
    end;
end;

procedure sendGratuitous;
var
    context : PPacketContext;

begin
     push_trace('svc.netd.arp.sendGratuitous');
     io.syslog.logln('netd', '      L3/ARP: sendGratuitous');
     context:= newPacketContext;
     CopyIPv4(@ipv4Config^.Address[0], @context^.IP.Destination[0]);
     CopyIPv4(@ipv4Config^.Address[0], @context^.IP.Source[0]);
     CopyMAC(ethernet.AdapterMAC(), @context^.MAC.Source[0]);
     CopyMAC(@NULL_MAC[0], @context^.MAC.Destination[0]);
     send($1, $0800, $1, context);
     freePacketContext(context);
end;

procedure sendRequestGateway(ip : puint8);
var
    context : PPacketContext;
    CacheRecord : PARPCacheRecord;

begin
     push_trace('svc.netd.arp.sendRequestGateway');
     context:= newPacketContext;
     CacheRecord:= findCacheRecordByIP(@ipv4Config^.Gateway[0]);
     if CacheRecord <> nil then begin
        CopyMAC(@CacheRecord^.MAC[0], @context^.MAC.Destination[0]);
        CopyIPv4(ip, @context^.IP.Destination[0]);
        CopyIPv4(@ipv4Config^.Address[0], @context^.IP.Source[0]);
        CopyMAC(ethernet.AdapterMAC(), @context^.MAC.Source[0]);
        send($1, $0800, $1, context);
     end;
     freePacketContext(context);
end;

procedure sendRequest(ip : puint8);
var
    context : PPacketContext;
    CacheRecord : PARPCacheRecord;

begin
     push_trace('svc.netd.arp.sendRequest');
     io.syslog.logln('netd', '      L3/ARP: sendRequest');
     context:= newPacketContext;
     CopyIPv4(ip, @context^.IP.Destination[0]);
     CopyIPv4(@ipv4Config^.Address[0], @context^.IP.Source[0]);
     CopyMAC(ethernet.AdapterMAC(), @context^.MAC.Source[0]);
     CacheRecord:= findCacheRecordByIP(@ipv4Config^.Gateway[0]);
     CopyMAC(@NULL_MAC[0], @context^.MAC.Destination[0]);
     send($1, $0800, $1, context);
     freePacketContext(context);
     sendRequestGateway(ip);
end;

function resolveIP(ip : puint8) : puint8;
var
    CacheRecord : PARPCacheRecord;

begin
    push_trace('svc.netd.arp.resolveIP');
    CacheRecord:= findCacheRecordByIP(ip);
    resolveIP:= nil;
    if CacheRecord = nil then begin
        sendRequest(ip);
        sendRequestGateway(ip);
    end else begin
        resolveIP:= @CacheRecord^.MAC[0];
    end;
end;

procedure recv(p_data : void; p_len : uint16; p_context : PPacketContext);
var
    Header       : PARPHeader;
    AHeader      : TARPAbstractHeader;
    CacheElement : PARPCacheRecord;
    Merge        : boolean;
    context      : PPacketContext;

begin
    push_trace('svc.netd.arp.recv');
    { Get our converted Header }
    Header:= PARPHeader(p_data);
    AHeader.Hardware_Type:= (Header^.Hardware_Type_Hi SHL 8) + Header^.Hardware_Type_Lo;
    AHeader.Protocol_Type:= (Header^.Protocol_Type_Hi SHL 8) + Header^.Protocol_Type_Lo;
    AHeader.Hardware_Address_Length:= Header^.Hardware_Address_Length;
    AHeader.Protocol_Address_Length:= Header^.Protocol_Address_Length;
    AHeader.Operation:= (Header^.Operation_Hi SHL 8) + Header^.Operation_Lo;
    copyMAC(@Header^.Source_Hardware[0], @AHeader.Source_Hardware[0]);
    copyIPv4(@Header^.Source_Protocol[0], @AHeader.Source_Protocol[0]);
    copyMAC(@Header^.Destination_Hardware[0], @AHeader.Destination_Hardware[0]);
    copyIPv4(@Header^.Destination_Protocol[0], @AHeader.Destination_Protocol[0]);
    
    { Process ARP Packet }
    CacheElement:= findCacheRecordByIP(@AHeader.Source_Protocol[0]);
    if CacheElement = nil then CacheElement:= findCacheRecordByMAC(@AHeader.Source_Hardware[0]);
    if CacheElement <> nil then begin
        copyMAC(@AHeader.Source_Hardware[0], @CacheElement^.MAC[0]);
        copyIPv4(@AHeader.Source_Protocol[0], @CacheElement^.IP[0]);
    end else begin
        CacheElement:= PARPCacheRecord(LL_Add(Cache));
        CopyMAC(@AHeader.Source_Hardware[0], @CacheElement^.MAC[0]);
        copyIPv4(@AHeader.Source_Protocol[0], @CacheElement^.IP[0]);
    end;
    if IPEqual(@AHeader.Destination_Protocol[0], @ipv4Config^.Address[0]) then begin
        case AHeader.Operation of
            $1:begin { ARP Request }
                io.syslog.logln('netd', '      L3/ARP: reply to local address query');
                context:= newPacketContext;
                copyMAC(@AHeader.Source_Hardware[0], @context^.MAC.Destination[0]);
                copyIPv4(@AHeader.Source_Protocol[0], @context^.IP.Destination[0]);
                copyMAC(ethernet.AdapterMAC(), @context^.MAC.Source[0]);
                copyIPv4(@ipv4Config^.Address[0], @context^.IP.Source[0]);
                send($1, $0800, $2, context);
                freePacketContext(context);
            end;
            $2:begin { ARP Reply }
                
            end;
            $3:begin { RARP Request }
                
            end;
            $4:begin { RARP Reply }
                
            end;
            $5:begin { DRARP Request }
                
            end;
            $6:begin { DRARP Reply }
                
            end;
            $7:begin { DRARP Error }
                
            end;
            $8:begin { InARP Request }
                
            end;
            $9:begin { InARP Reply }
                
            end;
        end;
    end;
end;

procedure FormatMAC(const mac : TMACAddress; text : PChar);
const
    HEX = '0123456789abcdef';
var
    index : uint32;
begin
    for index := 0 to 5 do begin
        text[index * 3] := HEX[(mac[index] shr 4) + 1];
        text[index * 3 + 1] := HEX[(mac[index] and $F) + 1];
        if index < 5 then text[index * 3 + 2] := ':';
    end;
    text[17] := #0;
end;

procedure AddEntry(entries : PLinkedListBase; name : PChar; size : uint32);
var
    entry : PDirectory_Entry;
begin
    entry := PDirectory_Entry(LL_Add(entries));
    if entry = nil then exit;
    memset(uint32(entry), 0, SizeOf(TDirectory_Entry));
    entry^.fileName := stringCopy(name);
    entry^.entryType := fileEntry;
    entry^.fileSize := size;
end;

function RootDirectory(path : PChar) : Boolean;
begin
    RootDirectory := (path = nil) or (path^ = #0) or stringEquals(path, '/');
end;

function ListARP(volume : PStorage_Volume; directory : PChar; status : PUInt32) : PLinkedListBase;
var
    flags : uint32;
    entries : PLinkedListBase;
    entry : PARPCacheRecord;
    mac : array[0..17] of Char;
    ip : array[0..15] of Char;
    index : sint32;
begin
    if status <> nil then status^ := Ord(eDirectoryDoesNotExist);
    if not RootDirectory(directory) then exit(nil);
    entries := LL_New(SizeOf(TDirectory_Entry));
    if entries = nil then begin
        if status <> nil then status^ := Ord(eOutOfMemory);
        exit(nil);
    end;
    AddEntry(entries, 'request', 0);
    asm pushfd; cli; pop flags end;
    for index := 0 to sint32(LL_Size(Cache)) - 1 do begin
        entry := PARPCacheRecord(LL_Get(Cache, index));
        FormatMAC(entry^.MAC, @mac[0]);
        AddEntry(entries, @mac[0], FormatIPv4Address(entry^.IP, @ip[0]));
    end;
    asm push flags; popfd end;
    if status <> nil then status^ := Ord(eNone);
    ListARP := entries;
end;

function OpenARP(volume : PStorage_Volume; directory, name : PChar;
                 allowCreate : Boolean; var size : uint32) : Pointer;
var
    flags : uint32;
    entry : PARPCacheRecord;
    mac : array[0..17] of Char;
    ip : TIPv4Address;
    snapshot : PChar;
    index : sint32;
    found : Boolean;
begin
    if not RootDirectory(directory) then exit(nil);
    size := 0;
    if stringEquals(name, 'request') then exit(@requestToken);
    found := false;
    asm pushfd; cli; pop flags end;
    for index := 0 to sint32(LL_Size(Cache)) - 1 do begin
        entry := PARPCacheRecord(LL_Get(Cache, index));
        FormatMAC(entry^.MAC, @mac[0]);
        if stringEquals(name, @mac[0]) then begin
            ip := entry^.IP;
            found := true;
            break;
        end;
    end;
    asm push flags; popfd end;
    if not found then exit(nil);
    snapshot := PChar(kalloc(16));
    if snapshot = nil then exit(nil);
    size := FormatIPv4Address(ip, snapshot);
    OpenARP := snapshot;
end;

procedure CloseARP(context : Pointer);
begin
    if context <> @requestToken then kfree(void(context));
end;

procedure ReadARP(volume : PStorage_Volume; directory, name : PChar;
                  offset : uint32; buffer : PUInt32; length : uint32; context : Pointer;
                  bytesRead : PUInt32; callback : TIOCallback; callbackData : Pointer);
var
    count : uint32;
    status : TError;
begin
    count := 0;
    status := eNone;
    if context = @requestToken then status := eWriteOnly
    else if buffer = nil then status := eInvalidArgument
    else if offset < stringSize(PChar(context)) then begin
        count := stringSize(PChar(context)) - offset;
        if count > length then count := length;
        if count <> 0 then memcpy(uint32(context) + offset, uint32(buffer), count);
    end;
    if bytesRead <> nil then bytesRead^ := count;
    if callback <> nil then callback(status, callbackData);
end;

function RequestARP(offset : uint32; buffer : PUInt32; length : uint32) : TError;
var
    text : array[0..19] of Char;
    size, index : uint32;
    address : TIPv4Address;
begin
    if (offset <> 0) or (buffer = nil) or (length = 0) or (length >= SizeOf(text)) then exit(eInvalidArgument);
    for index := 0 to length - 1 do begin
        text[index] := PChar(buffer)[index];
        if text[index] = #0 then exit(eInvalidArgument);
    end;
    size := length;
    while (size > 0) and (text[size - 1] in [' ', #9, #10, #13]) do dec(size);
    text[size] := #0;
    if not ParseIPv4Address(@text[0], address) then exit(eInvalidArgument);
    if not ipv4Config^.UP then exit(eDeviceNotReady);
    sendRequest(@address[0]);
    RequestARP := eNone;
end;

procedure WriteARP(volume : PStorage_Volume; directory, name : PChar;
                   offset : uint32; buffer : PUInt32; length : uint32; context : Pointer;
                   bytesWritten : PUInt32; callback : TIOCallback; callbackData : Pointer);
var
    status : TError;
begin
    if context <> @requestToken then status := eReadOnly
    else status := RequestARP(offset, buffer, length);
    if bytesWritten <> nil then begin
        bytesWritten^ := 0;
        if status = eNone then bytesWritten^ := length;
    end;
    if callback <> nil then callback(status, callbackData);
end;

procedure MountARP;
begin
    filesystem.sName := 'arp';
    filesystem.readDirCallback := @ListARP;
    filesystem.openFileModeCallback := @OpenARP;
    filesystem.closeFileCallback := @CloseARP;
    filesystem.readOffsetAsyncCallback := @ReadARP;
    filesystem.writeOffsetAsyncCallback := @WriteARP;
    arpVolume.filesystem := @filesystem;
    arpVolume.lifecycleFlags := STORAGE_VOLUME_FLAG_DEVICELESS;
    if mountVolume('/dev/net/protocol/arp', @arpVolume) <> pvRegistered then
        io.syslog.logln('netd', 'Could not mount the ARP cache.');
end;

procedure Init(const link : TEthernetHooks; settings : PIPv4Configuration; var hooks : TARPHooks);
begin
    ethernet := link;
    ipv4Config := settings;
    hooks.Announce := @sendGratuitous;
    hooks.Request := @sendRequest;
    hooks.Resolve := @resolveIP;
    push_trace('svc.netd.arp.register');
    if not Registered then begin
        io.syslog.logln('netd', '      L3/ARP: register');
        Cache:= LL_New(sizeof(TARPCacheRecord));
        ethernet.registerTypePromisc($0806, @recv);
        MountARP;
        Registered:= true;
    end;
    pop_trace;
end;

function IPv4ToMAC(ip : puint8) : puint8;
var
     r : PARPCacheRecord;

begin
    push_trace('svc.netd.arp.IPv4ToMAC');
    IPv4ToMAC:= nil;
    r:= findCacheRecordByIP(ip);
    if r <> nil then begin
        IPv4ToMAC:= @r^.MAC[0];
    end;
    pop_trace;
end;

function MACToIIPv4(mac : puint8) : puint8;
var
     r : PARPCacheRecord;

begin
    push_trace('svc.netd.arp.MACToIPv4');
    MACToIIPv4:= nil;
    r:= findCacheRecordByMAC(mac);
    if r <> nil then begin
        MACToIIPv4:= @r^.IP[0];
    end;
    pop_trace;
end;

function Shutdown : Boolean;
var
    flags : uint32;
begin
    asm pushfd; cli; pop flags end;
    Shutdown := InvalidateMountedVolume(@arpVolume, '/dev/net/protocol/arp');
    asm push flags; popfd end;
end;

end.
