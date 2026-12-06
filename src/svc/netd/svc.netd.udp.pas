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
	Driver->Net->L4->UDP - User Datagram Protocol Driver.
	
	@author(Kieron Morris <kjm@kieronmorris.me>)
}
unit svc.netd.udp;

interface

uses
    memory.heap,
    driver.net.types,
    driver.net.util,
    svc.netd.arp,
    svc.netd.eth,
    svc.netd.ipv4,
    debug.tracer,
    core.util,
    arch.x86.util;

procedure Init(const ipv4 : TIPv4Hooks; const link : TEthernetHooks;
               const arp : TARPHooks; settings : PIPv4Configuration);

function Shutdown : Boolean;

procedure ConfigurePorts(lowPort, highPort, depth : uint16);

implementation

uses
    driver.storage.vfs.types,
    core.ds.lists,
    core.strings,
    driver.storage.types,
    driver.storage.vfs,
    io.syslog,
    proc.mgr,
    proc.types;

var
    sendIPv4 : TIPv4Send;
    Ports : Array[0..65535] of PUDPBindContext;

const
    MAX_UDP_PAYLOAD = 1472;
    UDP_RECORD_HEADER = 8;
    UDP_RECORD_LIMIT = UDP_RECORD_HEADER + MAX_UDP_PAYLOAD;
    UDP_BIND_PATH = '/dev/net/protocol/udp/';
    UDP_PATH_LIMIT = 29;
    UDP_MAX_DEPTH = 256;

type
    PUDPRecord = ^TUDPRecord;
    TUDPRecord = record
        Next : PUDPRecord;
        Size : uint16;
        Data : array[0..UDP_RECORD_LIMIT - 1] of uint8;
    end;
    PUDPBinding = ^TUDPBinding;
    TUDPBinding = record
        Next : PUDPBinding;
        Socket : TUDPBindContext;
        Owner : PProcessContext;
        First, Last : PUDPRecord;
        Count, Depth, Drops, References, OwningHandles : uint32;
        Closed : Boolean;
    end;
    TUDPFile = (ufBind, ufRX, ufTX, ufStatus);
    PUDPFileContext = ^TUDPFileContext;
    TUDPFileContext = record
        Kind : TUDPFile;
        Binding : PUDPBinding;
        Port : uint16;
        WriteFirst : Boolean;
        WriteStatus : TError;
    end;

var
    bindings : PUDPBinding;
    ephemeralLow, ephemeralHigh, defaultDepth : uint16;
    filesystem : TFilesystem;
    socketVolume : TStorage_Volume;
    linkHooks : TEthernetHooks;
    arpHooks : TARPHooks;
    liveIPv4 : PIPv4Configuration;

function LockSockets : uint32;
var
    flags : uint32;
begin
    asm
        pushfd
        cli
        pop flags
    end;
    LockSockets := flags;
end;

procedure UnlockSockets(flags : uint32);
begin
    asm
        push flags
        popfd
    end;
end;

function CalculateChecksum(p_data : void; p_len : uint16; udpContext : PUDPSendContext) : uint16;
var
    pseudoBuffer    : void;
    pseudoBuffer32  : puint32;
    pseudoBuffer16  : puint16;
    pseudoBuffer8   : puint8;
    pseudoSize      : uint16;
    nullend         : boolean;
    pseudoHeader    : PUDPPseudoHeader;
    pseduoSrc       : uint16;
    i               : uint16;
    Checksum_u      : uint32;
    Checksum_c      : uint16;
    Checksum_f      : uint16;
    size            : uint16;

begin
        size:= p_len + sizeof(TUDPHeader);
        //Checksum
        if udpContext^.socket <> nil then begin
            pseduoSrc:= udpContext^.socket^.Port;
        end else begin
            pseduoSrc:= 0;
        end;
        nullend:= false;
        pseudoSize:= p_len;
        if (pseudoSize mod 2) = 1 then begin
            pseudoSize:= pseudoSize + 1;
            nullend:= true;
        end;
        pseudoBuffer:= kalloc(sizeof(TUDPPseudoHeader) + pseudoSize);
        if pseudoBuffer = nil then exit(0);
        push_trace('svc.netd.udp.CalculateChecksum');
        pseudoBuffer8:= puint8(pseudoBuffer);
        pseudoBuffer16:= puint16(pseudoBuffer);
        pseudoBuffer32:= puint32(pseudoBuffer);
        pseudoHeader:= PUDPPseudoHeader(pseudoBuffer);
        copyIPv4(puint8(@udpContext^.context^.IP.Source[0]), puint8(@pseudoBuffer8[0]));
        copyIPv4(puint8(@udpContext^.context^.IP.Destination[0]), puint8(@pseudoBuffer8[4]));
        pseudoHeader^.Protocol:= $11;
        pseudoHeader^.Length := size;
        pseudoHeader^.UDP_Source:= pseduoSrc;
        pseudoHeader^.UDP_Destination:= udpContext^.DstPort;
        pseudoHeader^.UDP_Length:= size;
        if p_len <> 0 then memcpy(uint32(p_data), uint32(pseudoBuffer) + SizeOf(TUDPPseudoHeader), p_len);
        if nullend then PUInt8(uint32(pseudoBuffer) + SizeOf(TUDPPseudoHeader) + p_len)^ := 0;
        
        pseudoHeader^.Source_IP:= switchendian32(pseudoHeader^.Source_IP);
        pseudoHeader^.Destination_IP:= switchendian32(pseudoHeader^.Destination_IP);

        Checksum_u:= 0;

        for i:=0 to (SizeOf(TUDPPseudoHeader) div 2)-1 do begin
            Checksum_u:= Checksum_u + pseudoBuffer16[i];
        end;

        for i:=(SizeOf(TUDPPseudoHeader) div 2) to ((pseudoSize + SizeOf(TUDPPseudoHeader)) div 2) - 1 do begin
            Checksum_u:= Checksum_u + switchendian16(pseudoBuffer16[i]);
        end;

        Checksum_f:= Checksum_u AND $FFFF;
        Checksum_c:= (Checksum_u AND $FFFF0000) SHR 16;
        Checksum_u := uint32(Checksum_f) + Checksum_c;
        Checksum_f := not uint16((Checksum_u and $FFFF) + (Checksum_u shr 16));
        if Checksum_f = 0 then Checksum_f := $FFFF;
        CalculateChecksum:= Checksum_f; 

        kfree(pseudoBuffer);
        pop_trace;

end;

function send(p_data : void; p_len : uint16; udpContext : PUDPSendContext) : TError;
var
    buffer : void;
    header : PUDPHeader;
    size : uint16;
begin
    if (udpContext = nil) or (udpContext^.context = nil) or (p_len > MAX_UDP_PAYLOAD) then exit(eInvalidArgument);
    if (p_len <> 0) and (p_data = nil) then exit(eInvalidArgument);
    size := p_len + SizeOf(TUDPHeader);
    buffer := kalloc(size);
    if buffer = nil then exit(eOutOfMemory);
    push_trace('svc.netd.udp.send');
    header := PUDPHeader(buffer);
    if udpContext^.socket <> nil then header^.SrcPort := switchendian16(udpContext^.socket^.Port)
    else header^.SrcPort := 0;
    header^.DstPort := switchendian16(udpContext^.DstPort);
    header^.Length := switchendian16(size);
    header^.Checksum := switchendian16(CalculateChecksum(p_data, p_len, udpContext));
    if p_len <> 0 then memcpy(uint32(p_data), uint32(buffer) + SizeOf(TUDPHeader), p_len);
    udpContext^.context^.Protocol.L4 := $11;
    send := sendIPv4(buffer, size, udpContext^.context);
    kfree(buffer);
    pop_trace;
end;

function bind(bindContext : PUDPBindContext) : TUDPError;
var
    flags : uint32;
    context : PUDPBindContext;
begin
    if (bindContext = nil) or not Assigned(bindContext^.Callback) then exit(tueGenericError);
    context := PUDPBindContext(kalloc(SizeOf(TUDPBindContext)));
    if context = nil then exit(tueGenericError);
    context^ := bindContext^;
    asm
        pushfd
        cli
        pop flags
    end;
    if Ports[context^.Port] = nil then begin
        Ports[context^.Port] := context;
        bind := tueOK;
    end else bind := tuePortInUse;
    asm
        push flags
        popfd
    end;
    if bind <> tueOK then kfree(void(context));
end;

function unbind(bindContext : PUDPBindContext) : TUDPError;
var
    flags : uint32;
    context : PUDPBindContext;
begin
    if bindContext = nil then exit(tueGenericError);
    asm
        pushfd
        cli
        pop flags
    end;
    context := Ports[bindContext^.Port];
    if context = nil then unbind := tuePortNotFound
    else if context^.UID <> bindContext^.UID then unbind := tueInvalidUID
    else begin
        Ports[bindContext^.Port] := nil;
        unbind := tueOK;
    end;
    asm
        push flags
        popfd
    end;
    if unbind = tueOK then kfree(void(context));
end;

procedure ProcessPacket(p_data : void; p_len : uint16; p_context : PPacketContext);
var
    header : PUDPHeader;
    context : TUDPPacketContext;
    binding : PUDPBindContext;
    receive : TUDPRecieveCallback;
    flags : uint32;
    payload : PUInt8;
begin
    if (p_data = nil) or (p_context = nil) or (p_len < SizeOf(TUDPHeader)) then exit;
    header := PUDPHeader(p_data);
    context.Length := switchendian16(header^.Length);
    if (context.Length < SizeOf(TUDPHeader)) or (context.Length > p_len) then exit;
    context.DstPort := switchendian16(header^.DstPort);
    receive := nil;
    asm
        pushfd
        cli
        pop flags
    end;
    binding := Ports[context.DstPort];
    if binding <> nil then receive := binding^.Callback;
    asm
        push flags
        popfd
    end;
    if not Assigned(receive) then exit;
    context.PacketContext := p_context;
    context.SrcPort := switchendian16(header^.SrcPort);
    context.ChecksumValid := false;
    payload := PUInt8(uint32(p_data) + SizeOf(TUDPHeader));
    push_trace('svc.netd.udp.ProcessPacket');
    receive(void(payload), context.Length - SizeOf(TUDPHeader), @context);
    pop_trace;
end;

function FindBinding(port : uint16) : PUDPBinding;
begin
    FindBinding := bindings;
    while (FindBinding <> nil) and (FindBinding^.Socket.Port <> port) do
        FindBinding := FindBinding^.Next;
end;

procedure QueueDatagram(data : void; length : uint16; context : PUDPPacketContext);
var
    socket : PUDPBinding;
    packet : PUDPRecord;
    flags : uint32;
begin
    if length > MAX_UDP_PAYLOAD then exit;
    flags := LockSockets;
    socket := FindBinding(context^.DstPort);
    if socket <> nil then begin
        packet := nil;
        if socket^.Count < socket^.Depth then packet := PUDPRecord(kalloc(SizeOf(TUDPRecord)));
        if packet = nil then inc(socket^.Drops)
        else begin
            packet^.Next := nil;
            packet^.Size := UDP_RECORD_HEADER + length;
            packet^.Data[0] := 1;
            packet^.Data[1] := 0;
            copyIPv4(@context^.PacketContext^.IP.Source[0], @packet^.Data[2]);
            packet^.Data[6] := context^.SrcPort shr 8;
            packet^.Data[7] := context^.SrcPort and $FF;
            if length <> 0 then memcpy(uint32(data), uint32(@packet^.Data[UDP_RECORD_HEADER]), length);
            if socket^.Last = nil then socket^.First := packet
            else socket^.Last^.Next := packet;
            socket^.Last := packet;
            inc(socket^.Count);
            NotifyChange(socket);
        end;
    end;
    UnlockSockets(flags);
end;

procedure ReleaseBinding(handle : void);
var
    socket : PUDPBinding;
    entry : ^PUDPBinding;
    packet : PUDPRecord;
    flags : uint32;
begin
    socket := PUDPBinding(handle);
    flags := LockSockets;
    entry := @bindings;
    while entry^ <> socket do entry := @entry^^.Next;
    entry^ := socket^.Next;
    unbind(@socket^.Socket);
    socket^.Closed := true;
    NotifyChange(socket);
    while socket^.First <> nil do begin
        packet := socket^.First;
        socket^.First := packet^.Next;
        kfree(void(packet));
    end;
    if socket^.References = 0 then kfree(handle);
    UnlockSockets(flags);
end;

function ReservePort(requested, depth : uint32; fileContext : PUDPFileContext) : TError;
var
    socket : PUDPBinding;
    candidate : uint32;
    flags : uint32;
begin
    if (CurrentProcess = nil) or (CurrentProcess^.Resources = nil) then exit(ePermissionDenied);
    if (depth = 0) or ((requested = 0) and (ephemeralLow = 0)) then exit(eDeviceNotReady);
    socket := PUDPBinding(kalloc(SizeOf(TUDPBinding)));
    if socket = nil then exit(eOutOfMemory);
    memset(uint32(socket), 0, SizeOf(TUDPBinding));
    socket^.Owner := CurrentProcess;
    socket^.Depth := depth;
    socket^.Socket.Callback := @QueueDatagram;
    socket^.Socket.UID := uint32(socket);
    flags := LockSockets;
    candidate := requested;
    if candidate = 0 then begin
        candidate := ephemeralLow;
        while (candidate <= ephemeralHigh) and (Ports[candidate] <> nil) do inc(candidate);
    end;
    if (requested = 0) and (candidate > ephemeralHigh) then ReservePort := eDirectoryFull
    else if Ports[candidate] <> nil then ReservePort := eAlreadyExists
    else begin
        socket^.Socket.Port := uint16(candidate);
        if bind(@socket^.Socket) <> tueOK then ReservePort := eOutOfMemory
        else begin
            bindResource(socket^.Owner, rkCustom, void(socket), @ReleaseBinding);
            socket^.Next := bindings;
            bindings := socket;
            fileContext^.Port := socket^.Socket.Port;
            fileContext^.Binding := socket;
            socket^.References := 1;
            socket^.OwningHandles := 1;
            ReservePort := eNone;
        end;
    end;
    UnlockSockets(flags);
    if ReservePort <> eNone then kfree(void(socket));
end;

function ReadNumber(var cursor : PChar; limit : uint32; var value : uint32) : Boolean;
begin
    if not (cursor^ in ['0'..'9']) then exit(false);
    value := 0;
    while cursor^ in ['0'..'9'] do begin
        value := value * 10 + Ord(cursor^) - Ord('0');
        if value > limit then exit(false);
        inc(cursor);
    end;
    ReadNumber := value <> 0;
end;

function RelativePath(path : PChar) : PChar;
begin
    if path = nil then exit('');
    while path^ = '/' do inc(path);
    RelativePath := path;
end;

function PathPort(path : PChar; var port : uint32) : Boolean;
begin
    path := RelativePath(path);
    if not ReadNumber(path, High(uint16), port) then exit(false);
    if path^ = '/' then inc(path);
    PathPort := path^ = #0;
end;

procedure AddEntry(list : PLinkedListBase; name : PChar; kind : TDirectory_Entry_Type);
var
    entry : PDirectory_Entry;
begin
    entry := PDirectory_Entry(LL_Add(list));
    if entry = nil then exit;
    memset(uint32(entry), 0, SizeOf(TDirectory_Entry));
    entry^.entryType := kind;
    entry^.fileName := stringCopy(name);
end;

function ListUDP(volume : PStorage_Volume; directory : PChar; status : PUInt32) : PLinkedListBase;
var
    entries : PLinkedListBase;
    socket : PUDPBinding;
    path, name : PChar;
    flags, port : uint32;
    error : TError;
begin
    path := RelativePath(directory);
    entries := nil;
    error := eDirectoryDoesNotExist;
    flags := LockSockets;
    if (path^ = #0) or (PathPort(path, port) and (FindBinding(port) <> nil)) then begin
        entries := LL_New(SizeOf(TDirectory_Entry));
        error := eOutOfMemory;
        if entries <> nil then begin
            error := eNone;
            if path^ = #0 then begin
                AddEntry(entries, 'bind', fileEntry);
                socket := bindings;
                while socket <> nil do begin
                    name := intToString(socket^.Socket.Port);
                    AddEntry(entries, name, directoryEntry);
                    kfree(void(name));
                    socket := socket^.Next;
                end;
            end else begin
                AddEntry(entries, 'rx', fileEntry);
                AddEntry(entries, 'tx', fileEntry);
                AddEntry(entries, 'status', fileEntry);
            end;
        end;
    end;
    UnlockSockets(flags);
    if status <> nil then status^ := Ord(error);
    ListUDP := entries;
end;

function OpenUDP(volume : PStorage_Volume; directory, name : PChar;
                 allowCreate : Boolean; var size : uint32) : Pointer;
var
    fileContext : PUDPFileContext;
    socket : PUDPBinding;
    port, flags : uint32;
    kind : TUDPFile;
begin
    size := 0;
    directory := RelativePath(directory);
    if (directory^ = #0) and stringEquals(name, 'bind') then begin
        kind := ufBind;
        size := UDP_PATH_LIMIT;
    end else begin
        if not PathPort(directory, port) then exit(nil);
        if stringEquals(name, 'rx') then begin
            kind := ufRX;
            size := UDP_RECORD_LIMIT;
        end else if stringEquals(name, 'tx') then kind := ufTX
        else if stringEquals(name, 'status') then begin
            kind := ufStatus;
            size := 32;
        end else exit(nil);
    end;
    fileContext := PUDPFileContext(kalloc(SizeOf(TUDPFileContext)));
    if fileContext = nil then exit(nil);
    memset(uint32(fileContext), 0, SizeOf(TUDPFileContext));
    fileContext^.Kind := kind;
    if kind <> ufBind then begin
        flags := LockSockets;
        socket := FindBinding(port);
        if (socket <> nil) and ((kind = ufStatus) or (socket^.Owner = CurrentProcess)) then begin
            fileContext^.Binding := socket;
            inc(socket^.References);
            if kind <> ufStatus then inc(socket^.OwningHandles);
        end;
        UnlockSockets(flags);
        if fileContext^.Binding = nil then begin
            kfree(void(fileContext));
            exit(nil);
        end;
    end;
    OpenUDP := fileContext;
end;

procedure CloseUDP(context : Pointer);
var
    socket : PUDPBinding;
    flags : uint32;
begin
    socket := PUDPFileContext(context)^.Binding;
    if socket <> nil then begin
        flags := LockSockets;
        dec(socket^.References);
        if PUDPFileContext(context)^.Kind <> ufStatus then dec(socket^.OwningHandles);
        if socket^.Closed then begin
            if socket^.References = 0 then kfree(void(socket));
        end else if socket^.OwningHandles = 0 then unbindResource(socket^.Owner, void(socket));
        UnlockSockets(flags);
    end;
    kfree(void(context));
end;

procedure DeleteUDP(volume : PStorage_Volume; path : PChar; status : PUInt32);
var
    port, flags : uint32;
    socket : PUDPBinding;
    error : TError;
begin
    error := eDirectoryDoesNotExist;
    if PathPort(path, port) then begin
        flags := LockSockets;
        socket := FindBinding(port);
        if socket <> nil then begin
            if socket^.Owner <> CurrentProcess then error := ePermissionDenied
            else begin
                unbindResource(socket^.Owner, void(socket));
                error := eNone;
            end;
        end;
        UnlockSockets(flags);
    end;
    if status <> nil then status^ := Ord(error);
end;

function ReadBinding(fileContext : PUDPFileContext; buffer : PUInt8;
                     length : uint32; var count : uint32) : TError;
var
    path, number : PChar;
    error : TError;
begin
    if fileContext^.WriteFirst then begin
        if fileContext^.WriteStatus <> eNone then exit(fileContext^.WriteStatus);
    end;
    if length < UDP_PATH_LIMIT then exit(eInvalidArgument);
    if (fileContext^.Binding <> nil) and fileContext^.Binding^.Closed then exit(eFileDoesNotExist);
    if fileContext^.Port = 0 then begin
        error := ReservePort(0, defaultDepth, fileContext);
        if error <> eNone then exit(error);
    end;
    number := intToString(fileContext^.Port);
    path := stringConcat(UDP_BIND_PATH, number);
    kfree(void(number));
    count := stringSize(path);
    memcpy(uint32(path), uint32(buffer), count);
    kfree(void(path));
    PChar(buffer)[count] := '/';
    PChar(buffer)[count + 1] := #10;
    inc(count, 2);
    ReadBinding := eNone;
end;

function ReadSocket(fileContext : PUDPFileContext; buffer : PUInt8;
                    offset, length : uint32; var count : uint32) : TError;
var
    socket : PUDPBinding;
    packet : PUDPRecord;
    flags, drops, size : uint32;
    number, line : PChar;
begin
    socket := fileContext^.Binding;
    flags := LockSockets;
    if socket^.Closed then ReadSocket := eFileDoesNotExist
    else if fileContext^.Kind = ufStatus then begin
        drops := socket^.Drops;
        UnlockSockets(flags);
        number := intToString(drops);
        line := stringConcat('dropped=', number);
        kfree(void(number));
        size := stringSize(line);
        if offset < size then begin
            count := size - offset;
            if count > length then count := length;
            memcpy(uint32(line) + offset, uint32(buffer), count);
        end;
        kfree(void(line));
        exit(eNone);
    end else if socket^.Owner <> CurrentProcess then ReadSocket := ePermissionDenied
    else if fileContext^.Kind <> ufRX then ReadSocket := eWriteOnly
    else if offset <> 0 then ReadSocket := eInvalidArgument
    else begin
        ReadSocket := eNone;
        packet := socket^.First;
        if packet <> nil then begin
            if length < packet^.Size then ReadSocket := eInvalidArgument
            else begin
                count := packet^.Size;
                memcpy(uint32(@packet^.Data[0]), uint32(buffer), count);
                socket^.First := packet^.Next;
                if socket^.First = nil then socket^.Last := nil;
                dec(socket^.Count);
                kfree(void(packet));
            end;
        end;
    end;
    UnlockSockets(flags);
end;

procedure ReadUDP(volume : PStorage_Volume; directory, name : PChar;
                  offset : uint32; buffer : PUInt32; length : uint32;
                  context : Pointer; bytesRead : PUInt32; callback : TIOCallback; callbackData : Pointer);
var
    count : uint32;
    error : TError;
begin
    count := 0;
    if buffer = nil then error := eInvalidArgument
    else if PUDPFileContext(context)^.Kind <> ufBind then
        error := ReadSocket(PUDPFileContext(context), PUInt8(buffer), offset, length, count)
    else if offset <> 0 then error := eInvalidArgument
    else error := ReadBinding(PUDPFileContext(context), PUInt8(buffer), length, count);
    if bytesRead <> nil then bytesRead^ := count;
    if callback <> nil then callback(error, callbackData);
end;

function WriteBinding(fileContext : PUDPFileContext; buffer : PUInt8; length : uint32) : TError;
var
    text : array[0..31] of Char;
    cursor : PChar;
    requested, depth, index : uint32;
begin
    if fileContext^.Port <> 0 then exit(eAlreadyExists);
    fileContext^.WriteFirst := true;
    fileContext^.WriteStatus := eInvalidArgument;
    WriteBinding := eInvalidArgument;
    if (length = 0) or (length >= SizeOf(text)) then exit;
    for index := 0 to length - 1 do begin
        text[index] := PChar(buffer)[index];
        if text[index] = #0 then exit;
    end;
    text[length] := #0;
    cursor := @text[0];
    while cursor^ in [' ', #9] do inc(cursor);
    if not ReadNumber(cursor, High(uint16), requested) then exit;
    depth := defaultDepth;
    if cursor^ in [' ', #9] then begin
        while cursor^ in [' ', #9] do inc(cursor);
        if (cursor^ in ['0'..'9']) and not ReadNumber(cursor, UDP_MAX_DEPTH, depth) then exit;
    end;
    while cursor^ in [' ', #9, #10, #13] do inc(cursor);
    if cursor^ <> #0 then exit;
    fileContext^.WriteStatus := ReservePort(requested, depth, fileContext);
    WriteBinding := fileContext^.WriteStatus;
end;

function SendRecord(socket : PUDPBinding; buffer : PUInt8; length : uint32) : TError;
var
    packet : TPacketContext;
    udp : TUDPSendContext;
    destination, mac : PUInt8;
begin
    if socket^.Closed then exit(eFileDoesNotExist);
    if socket^.Owner <> CurrentProcess then exit(ePermissionDenied);
    if (length < UDP_RECORD_HEADER) or (length > UDP_RECORD_LIMIT) then exit(eInvalidArgument);
    if (PChar(buffer)[0] <> #1) or (PChar(buffer)[1] <> #0) then exit(eInvalidArgument);
    udp.DstPort := (Ord(PChar(buffer)[6]) shl 8) or Ord(PChar(buffer)[7]);
    if udp.DstPort = 0 then exit(eInvalidArgument);
    destination := PUInt8(uint32(buffer) + 2);
    memset(uint32(@packet), 0, SizeOf(packet));
    copyIPv4(@liveIPv4^.Address[0], @packet.IP.Source[0]);
    copyIPv4(destination, @packet.IP.Destination[0]);
    copyMAC(linkHooks.AdapterMAC(), @packet.MAC.Source[0]);
    if IPEqual(destination, @BROADCAST_IP[0]) then mac := @BROADCAST_MAC[0]
    else if sameSubnetIPv4(destination, @liveIPv4^.Address[0], @liveIPv4^.Netmask[0]) then mac := arpHooks.Resolve(destination)
    else mac := arpHooks.Resolve(@liveIPv4^.Gateway[0]);
    if mac = nil then exit(eDeviceNotReady);
    copyMAC(mac, @packet.MAC.Destination[0]);
    udp.Socket := @socket^.Socket;
    udp.Context := @packet;
    SendRecord := send(void(uint32(buffer) + UDP_RECORD_HEADER), length - UDP_RECORD_HEADER, @udp);
end;

procedure WriteUDP(volume : PStorage_Volume; directory, name : PChar;
                   offset : uint32; buffer : PUInt32; length : uint32;
                   context : Pointer; bytesWritten : PUInt32; callback : TIOCallback; callbackData : Pointer);
var
    fileContext : PUDPFileContext;
    error : TError;
begin
    fileContext := PUDPFileContext(context);
    if (offset <> 0) or (buffer = nil) then begin
        error := eInvalidArgument;
        if (fileContext^.Kind = ufBind) and (fileContext^.Port = 0) then begin
            fileContext^.WriteFirst := true;
            fileContext^.WriteStatus := error;
        end;
    end else case fileContext^.Kind of
        ufBind: error := WriteBinding(fileContext, PUInt8(buffer), length);
        ufTX: error := SendRecord(fileContext^.Binding, PUInt8(buffer), length);
        else error := eReadOnly;
    end;
    if bytesWritten <> nil then begin
        bytesWritten^ := 0;
        if error = eNone then bytesWritten^ := length;
    end;
    if callback <> nil then callback(error, callbackData);
end;

function QueryUDP(volume : PStorage_Volume; directory : Boolean; context : Pointer;
                  scope : TChangeScope; var source : Pointer; var revision : uint64;
                  var readable : Boolean) : TError;
var
    socket : PUDPBinding;
begin
    if directory or (scope <> csObject) or (context = nil) then exit(eNotSupported);
    if not (PUDPFileContext(context)^.Kind in [ufRX, ufTX]) then exit(eNotSupported);
    socket := PUDPFileContext(context)^.Binding;
    if socket^.Closed then exit(eFileDoesNotExist);
    if PUDPFileContext(context)^.Kind = ufTX then begin
        linkHooks.TXChange(source, revision);
        readable := false;
    end else begin
        source := socket;
        revision := 0;
        readable := socket^.Count <> 0;
    end;
    QueryUDP := eNone;
end;

procedure Init(const ipv4 : TIPv4Hooks; const link : TEthernetHooks;
               const arp : TARPHooks; settings : PIPv4Configuration);
var
    i       : uint16;
    context : PUDPBindContext;
    r       : TUDPError;
    
    SendContext   : PUDPSendContext;
    BindContext   : PUDPBindContext;
    PacketContext : PPacketContext;
    Checksum      : uint32;

begin
    sendIPv4 := ipv4.Send;
    linkHooks := link;
    arpHooks := arp;
    liveIPv4 := settings;
    push_trace('svc.netd.udp.register');
    io.syslog.logln('netd', '        L4/UDP: register');
    for i:=0 to 65535 do begin
        Ports[i]:= nil;
    end;
    //writestring('[TestBind] ');
    //SendContext:= PUDPSendContext(kalloc(SizeOf(TUDPSendContext)));
    //BindContext:= PUDPBindContext(kalloc(SizeOf(TUDPBindContext)));
    //PacketContext:= PPacketContext(kalloc(SizeOf(TPacketContext)));
    //SendContext^.DstPort:= 10;
    //SendContext^.Socket:= BindContext;
    //SendContext^.Context:= PacketContext;
    //BindContext^.Port:= 20;
    //copyIPv4(puint8(@UDPT_S_IP[0]), puint8(@PacketContext^.IP.Source[0]));
    //copyIPv4(puint8(@UDPT_D_IP[0]), puint8(@PacketContext^.IP.Destination[0]));
    //Checksum:= CalculateChecksum(void(@UDPT_DATA[0]), 2, SendContext);
    //writehexln(Checksum);
    //while true do begin end;

    ipv4.RegisterProtocol($11, @ProcessPacket);
    filesystem.sName := 'udp';
    filesystem.readDirCallback := @ListUDP;
    filesystem.deleteDirCallback := @DeleteUDP;
    filesystem.openFileModeCallback := @OpenUDP;
    filesystem.closeFileCallback := @CloseUDP;
    filesystem.readOffsetAsyncCallback := @ReadUDP;
    filesystem.writeOffsetAsyncCallback := @WriteUDP;
    filesystem.queryChangeCallback := @QueryUDP;
    socketVolume.filesystem := @filesystem;
    socketVolume.lifecycleFlags := STORAGE_VOLUME_FLAG_DEVICELESS;
    if mountVolume('/dev/net/protocol/udp', @socketVolume) <> pvRegistered then
        io.syslog.logln('netd', 'Could not mount UDP sockets.');
    pop_trace;
end;

function Shutdown : Boolean;
begin
    asm pushf; cli end;
    Shutdown := InvalidateMountedVolume(@socketVolume, '/dev/net/protocol/udp');
    asm popf end;
end;

procedure ConfigurePorts(lowPort, highPort, depth : uint16);
var
    flags : uint32;
begin
    flags := LockSockets;
    ephemeralLow := lowPort;
    ephemeralHigh := highPort;
    defaultDepth := depth;
    UnlockSockets(flags);
end;

end.