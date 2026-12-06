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
	Driver->Net->L3->IPv4 - Internet Protocol Version 4 Driver.
	
	@author(Kieron Morris <kjm@kieronmorris.me>)
}
unit svc.netd.ipv4;

interface

uses
    debug.tracer,
    memory.heap,
    core.util,
    arch.x86.util,
    core.strings,
    driver.net.types,
    driver.net.util,
    driver.storage.types,
    core.ds.lists,
    svc.netd.eth,
    svc.netd.arp,
    driver.storage.vfs,
    driver.storage.fs.registry;

type
    TIPv4Send = function(p_data : void; p_len : uint16; p_context : PPacketContext) : TError;
    TIPv4RegisterProtocol = procedure(protocolID : uint8; receive : TRecvCallback);
    TIPv4Hooks = record
        Send : TIPv4Send;
        RegisterProtocol : TIPv4RegisterProtocol;
    end;

procedure Init(const link : TEthernetHooks; settings : PIPv4Configuration; const arp : TARPHooks; var hooks : TIPv4Hooks);

procedure ConfigureTTL(value : uint8);
function Shutdown : Boolean;

implementation

uses
    driver.storage.vfs.types,
    io.syslog;

var
    ethernet : TEthernetHooks;
    Registered : Boolean = false;
    Protocols  : Array[0..255] of TRecvCallback;
    Config     : PIPv4Configuration;
    CurrentID  : uint16 = 0;
    defaultTTL : uint8;

function send(p_data : void; p_len : uint16; p_context : PPacketContext) : TError;
var
    Header : TIPV4Header;
    Len    : uint16;
    CHK    : uint16;
    buffer : void;

begin
    if (p_len > 1480) or (p_context = nil) or ((p_len <> 0) and (p_data = nil)) then exit(eInvalidArgument);
    if defaultTTL = 0 then exit(eDeviceNotReady);
    push_trace('svc.netd.ipv4.send');
    inc(CurrentID);
    Header.version:= 4;
    Header.header_len:= 5;
    Header.ToS:= 0;
    Len:= 20 + p_len;
    Header.total_len_Hi:= Len SHR 8;
    Header.total_len_Lo:= Len AND $FF;
    Header.identifier_Hi:= CurrentID SHR 8;
    Header.identifier_Lo:= CurrentID AND $FF;
    Header.Flags:= 0;
    Header.Fragment_Off:= 0;
    Header.TTL := defaultTTL;
    Header.Protocol:= p_context^.Protocol.L4 AND $FF;
    Header.HDR_CHK_Hi:= 0;
    Header.HDR_CHK_Lo:= 0;
    CopyIPv4(@Config^.Address[0], @Header.Src[0]);
    CopyIPv4(@p_context^.IP.Destination[0], @Header.Dst[0]);
    Header.Options:= 0;
    Header.Padding:= 0;
    CHK:= calculateChecksum(puint16(@Header), sizeof(TIPV4Header));
    Header.HDR_CHK_Hi:= CHK AND $FF;//CHK SHR 8;
    Header.HDR_CHK_Lo:= CHK SHR 8;//CHK AND $FF;
    Buffer:= kalloc(Len);
    if Buffer = nil then begin
        pop_trace;
        exit(eOutOfMemory);
    end;
    memcpy(uint32(@Header), uint32(Buffer), Header.header_len * 4);
    if p_len <> 0 then memcpy(uint32(p_data), uint32(Buffer) + (Header.header_len * 4), p_len);
    send := ethernet.Send(Buffer, Len, $0800, p_context);
    kfree(Buffer);
    pop_trace;
end;

procedure recv(p_data : void; p_len : uint16; p_context : PPacketContext);
var
    Header  : PIPV4Header;
    AHeader : TIPV4AbstractHeader;
    i       : Integer;
    buf     : puint8;
    len, headerLength, fragmentation : uint16;

begin
    if (p_data = nil) or (p_context = nil) or (p_len < 20) then exit;
    Header := PIPV4Header(p_data);
    headerLength := Header^.header_len * 4;
    len := (Header^.total_len_Hi shl 8) + Header^.total_len_Lo;
    if (Header^.version <> 4) or (headerLength < 20) or (len < headerLength) or (len > p_len) then exit;
    fragmentation := (Ord(PChar(p_data)[6]) shl 8) or Ord(PChar(p_data)[7]);
    if (fragmentation and $3FFF) <> 0 then exit;
    push_trace('svc.netd.ipv4.recv');
    AHeader.version:= Header^.version;
    AHeader.header_len:= Header^.header_len;
    AHeader.ToS:= Header^.ToS;
    AHeader.total_len:= (Header^.total_len_Hi SHL 8) + Header^.total_len_Lo;
    AHeader.identifier:= (Header^.identifier_Hi SHL 8) + Header^.identifier_Lo;
    AHeader.Flags.RS:= false;
    AHeader.Flags.DF := (fragmentation and $4000) <> 0;
    AHeader.Flags.MF := false;
    AHeader.Fragment_Off := 0;
    AHeader.TTL:= Header^.TTL;
    AHeader.Protocol:= Header^.Protocol;
    AHeader.HDR_CHK:= (Header^.HDR_CHK_Hi SHL 8) + Header^.HDR_CHK_Lo;
    for i:=0 to 3 do begin
        AHeader.Src[i]:= Header^.Src[i];
        AHeader.Dst[i]:= Header^.Dst[i];
    end;

    buf:= puint8(p_data);
    buf:= buf + headerLength;
    dec(len, headerLength);

    copyIPv4(@AHeader.Src[0], @p_context^.IP.Source[0]);
    copyIPv4(@AHeader.Dst[0], @p_context^.IP.Destination[0]);

    if not Config^.UP and (AHeader.Protocol = $11) and (len >= 8) and
       (PChar(buf)[0] = #0) and (PChar(buf)[1] = #67) and
       (PChar(buf)[2] = #0) and (PChar(buf)[3] = #68) then begin
        if Assigned(Protocols[$11]) then Protocols[$11](void(buf), len, p_context);
    end else if Config^.UP then begin
        if (IPEqual(@Config^.Address[0], @AHeader.Dst[0])) OR (AHeader.Dst[3] = 255) OR (IPEqual(@Config^.Address[0], @NULL_IP[0])) then begin
            if Protocols[AHeader.Protocol] <> nil then begin
                Protocols[AHeader.Protocol](void(buf), len, p_context);
            end;
        end;
    end;
    pop_trace;
end;

type
    TIPv4Field = (ipAddress, ipGateway, ipNetmask, ipUp, ipConfig);

const
    FIELD_NAMES : array[TIPv4Field] of PChar = ('address', 'gateway', 'netmask', 'up', 'config');

var
    filesystem : TFilesystem;
    volume : TStorage_Volume;

function ReadConfigField(data : Pointer; offset : uint32; buffer : PUInt8; length : uint32) : uint32;
var
    value : TIPv4Address;
    address : array[0..15] of Char;
    text : PChar;
    count : uint32;
begin
    asm pushf; cli end;
    case TIPv4Field(uint32(data) - 1) of
        ipAddress: value := Config^.Address;
        ipGateway: value := Config^.Gateway;
        ipNetmask: value := Config^.Netmask;
        ipUp: if Config^.UP then text := 'true' else text := 'false';
    end;
    asm popf end;
    if TIPv4Field(uint32(data) - 1) <> ipUp then begin
        FormatIPv4Address(value, @address[0]);
        text := @address[0];
    end;
    count := stringSize(text);
    if offset >= count then exit(0);
    dec(count, offset);
    if count > length then count := length;
    if count <> 0 then memcpy(uint32(text) + offset, uint32(buffer), count);
    ReadConfigField := count;
end;

function ConfigFieldSize(data : Pointer) : uint32;
var
    text : array[0..15] of uint8;
begin
    ConfigFieldSize := ReadConfigField(data, 0, @text[0], SizeOf(text));
end;

function WriteConfig(offset : uint32; buffer : PUInt8; length : uint32) : uint32;
var
    text : array[0..63] of Char;
    size, index, maskBits : uint32;
    fields : PLinkedListBase;
    address, gateway, netmask : TIPv4Address;
    changes : array[0..3] of TRegistryFileChange;
    flag : uint8;
    valid : Boolean;
begin
    WriteConfig := 0;
    if (offset <> 0) or (buffer = nil) or (length = 0) or (length >= SizeOf(text)) then exit;
    for index := 0 to length - 1 do begin
        text[index] := PChar(buffer)[index];
        if text[index] = #0 then exit;
    end;
    size := length;
    while (size > 0) and (text[size - 1] in [' ', #9, #10, #13]) do dec(size);
    text[size] := #0;
    changes[0].Next := nil;
    if stringEquals(@text[0], 'up') or stringEquals(@text[0], 'down') then begin
        flag := Ord(stringEquals(@text[0], 'up'));
        changes[0].Path := '/cfg/asuro/net/enabled.bool';
        changes[0].Bytes := @flag;
        changes[0].Length := 1;
        if ApplyFileChanges(@changes[0]) then WriteConfig := length;
        exit;
    end;
    fields := STRLL_FromString(@text[0], ' ');
    if fields = nil then exit;
    valid := (STRLL_Size(fields) = 4) and stringEquals(STRLL_Get(fields, 0), 'set') and
             ParseIPv4Address(STRLL_Get(fields, 1), address) and
             ParseIPv4Address(STRLL_Get(fields, 2), gateway) and
             ParseIPv4Address(STRLL_Get(fields, 3), netmask);
    if valid then begin
        maskBits := 0;
        for index := 0 to 3 do maskBits := (maskBits shl 8) or netmask[index];
        valid := (address[0] > 0) and (address[0] < 224) and (maskBits <> 0);
        maskBits := not maskBits;
        if valid then valid := (maskBits and (maskBits + 1)) = 0;
    end;
    if valid then begin
        changes[0].Path := '/cfg/asuro/net/protocol/ipv4/address.txt';
        changes[1].Path := '/cfg/asuro/net/protocol/ipv4/gateway.txt';
        changes[2].Path := '/cfg/asuro/net/protocol/ipv4/netmask.txt';
        for index := 0 to 2 do begin
            changes[index].Next := @changes[index + 1];
            changes[index].Bytes := PUInt8(STRLL_Get(fields, index + 1));
            changes[index].Length := stringSize(PChar(changes[index].Bytes));
        end;
        flag := 0;
        changes[3].Next := nil;
        changes[3].Path := '/cfg/asuro/net/protocol/dhcp/enabled.bool';
        changes[3].Bytes := @flag;
        changes[3].Length := 1;
        if ApplyFileChanges(@changes[0]) then WriteConfig := length;
    end;
    STRLL_Free(fields);
end;

function RootDirectory(path : PChar) : Boolean;
begin
    RootDirectory := (path = nil) or (path^ = #0) or stringEquals(path, '/');
end;

function ListIPv4(mount : PStorage_Volume; directory : PChar; status : PUInt32) : PLinkedListBase;
var
    entries : PLinkedListBase;
    entry : PDirectory_Entry;
    field : TIPv4Field;
begin
    if status <> nil then status^ := Ord(eDirectoryDoesNotExist);
    if not RootDirectory(directory) then exit(nil);
    entries := LL_New(SizeOf(TDirectory_Entry));
    if entries = nil then begin
        if status <> nil then status^ := Ord(eOutOfMemory);
        exit(nil);
    end;
    for field := Low(TIPv4Field) to High(TIPv4Field) do begin
        entry := PDirectory_Entry(LL_Add(entries));
        if entry = nil then break;
        memset(uint32(entry), 0, SizeOf(TDirectory_Entry));
        entry^.fileName := stringCopy(FIELD_NAMES[field]);
        entry^.entryType := fileEntry;
        if field <> ipConfig then entry^.fileSize := ConfigFieldSize(Pointer(Ord(field) + 1));
    end;
    if status <> nil then status^ := Ord(eNone);
    ListIPv4 := entries;
end;

function OpenIPv4(mount : PStorage_Volume; directory, name : PChar;
                   allowCreate : Boolean; var size : uint32) : Pointer;
var
    field : TIPv4Field;
    token : Pointer;
begin
    if not RootDirectory(directory) then exit(nil);
    for field := Low(TIPv4Field) to High(TIPv4Field) do begin
        if not stringEquals(name, FIELD_NAMES[field]) then continue;
        token := Pointer(Ord(field) + 1);
        size := 0;
        if field <> ipConfig then size := ConfigFieldSize(token);
        exit(token);
    end;
    OpenIPv4 := nil;
end;

function ReadIPv4(mount : PStorage_Volume; directory, name : PChar;
                  offset : uint32; buffer : PUInt32; length : uint32; context : Pointer) : uint32;
begin
    if (context = Pointer(Ord(ipConfig) + 1)) or (buffer = nil) then exit(0);
    ReadIPv4 := ReadConfigField(context, offset, PUInt8(buffer), length);
end;

function IPv4FileSize(mount : PStorage_Volume; directory, name : PChar) : uint32;
var
    size : uint32;
begin
    size := 0;
    OpenIPv4(mount, directory, name, false, size);
    IPv4FileSize := size;
end;

function WriteIPv4(mount : PStorage_Volume; directory, name : PChar;
                   offset : uint32; buffer : PUInt32; length : uint32; context : Pointer) : uint32;
begin
    if context <> Pointer(Ord(ipConfig) + 1) then exit(0);
    WriteIPv4 := WriteConfig(offset, PUInt8(buffer), length);
end;

procedure RegisterConfigFiles;
begin
    filesystem.sName := 'ipv4';
    filesystem.readDirCallback := @ListIPv4;
    filesystem.openFileModeCallback := @OpenIPv4;
    filesystem.fileSizeCallback := @IPv4FileSize;
    filesystem.readOffsetCallback := @ReadIPv4;
    filesystem.writeOffsetCallback := @WriteIPv4;
    volume.filesystem := @filesystem;
    volume.lifecycleFlags := STORAGE_VOLUME_FLAG_DEVICELESS;
    if mountVolume('/dev/net/protocol/ipv4', @volume) <> pvRegistered then
        io.syslog.logln('netd', 'Could not mount IPv4 configuration.');
end;

procedure ConfigureTTL(value : uint8);
begin
    defaultTTL := value;
end;

function Shutdown : Boolean;
begin
    asm pushf; cli end;
    Shutdown := InvalidateMountedVolume(@volume, '/dev/net/protocol/ipv4');
    asm popf end;
end;

procedure register;
var
    i : uint8;

begin
    push_trace('svc.netd.ipv4.register');
    if not Registered then begin
        io.syslog.logln('netd', '      L3/IPv4: register');
        for i:=0 to 255 do begin
            Protocols[i]:= nil;
        end;
        for i:=0 to 3 do begin
            Config^.Address[i]:= 0;
            Config^.Gateway[i]:= 0;
            Config^.Netmask[i]:= 0;
        end;
        Config^.UP:= false;
        ethernet.registerType($0800, @recv);
        RegisterConfigFiles;
        Registered:= true;
    end;
    pop_trace;
end;

procedure registerProtocol(Protocol_ID : uint8; recv_callback : TRecvCallback);
begin
    push_trace('svc.netd.ipv4.registerProtocol');
    if Protocols[Protocol_ID] = nil then Protocols[Protocol_ID]:= recv_callback;
    pop_trace;
end;

procedure Init(const link : TEthernetHooks; settings : PIPv4Configuration; const arp : TARPHooks; var hooks : TIPv4Hooks);
begin
    ethernet := link;
    Config := settings;
    register;
    hooks.Send := @send;
    hooks.RegisterProtocol := @registerProtocol;
end;

end.
