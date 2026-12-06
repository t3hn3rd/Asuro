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

unit svc.netd.icmp;

interface

uses
    driver.net.types,
    svc.netd.arp,
    svc.netd.eth,
    svc.netd.ipv4;

type
    TICMPExpire = procedure;

procedure Init(const link : TEthernetHooks; settings : PIPv4Configuration;
               const arp : TARPHooks; const ipv4 : TIPv4Hooks; var expire : TICMPExpire);

function Shutdown : Boolean;

implementation

uses
    driver.storage.vfs.types,
    arch.x86.bda,
    core.ds.lists,
    core.strings,
    core.util,
    driver.net.util,
    driver.storage.types,
    driver.storage.vfs,
    io.syslog,
    memory.heap;

const
    SLOT_COUNT = 255;
    RESPONSE_SIZE = 32;
    TIMEOUT_MS = 5000;

type
    TEchoState = (esIdle, esPending, esReply, esTimeout, esUnreachable, esTTL);
    PEcho = ^TEcho;
    TEcho = record
        State : TEchoState;
        ID, Sequence : uint16;
        Address : TIPv4Address;
        SentAt, Deadline : uint64;
        Elapsed : uint32;
    end;

var
    ipv4Config : PIPv4Configuration;
    arpHooks : TARPHooks;
    ethernet : TEthernetHooks;
    sendIPv4 : TIPv4Send;
    pending : array[1..SLOT_COUNT] of PEcho;
    sequence : uint16;
    filesystem : TFilesystem;
    volume : TStorage_Volume;

procedure Complete(echo : PEcho; state : TEchoState);
begin
    if echo^.ID <> 0 then pending[echo^.ID] := nil;
    echo^.ID := 0;
    echo^.State := state;
    NotifyChange(echo);
end;

procedure ExpireEchoes;
var
    slot : uint32;
begin
    asm pushf; cli end;
    for slot := 1 to SLOT_COUNT do
        if (pending[slot] <> nil) and (Counters.c64 >= pending[slot]^.Deadline) then Complete(pending[slot], esTimeout);
    asm popf end;
end;

procedure Checksum(data : Pointer; length : uint16);
var
    header : PICMPHeader;
    sum : uint16;
begin
    header := PICMPHeader(data);
    header^.ICMP_CHK_Hi := 0;
    header^.ICMP_CHK_Lo := 0;
    sum := calculateChecksum(PUInt16(data), length);
    header^.ICMP_CHK_Hi := sum and $FF;
    header^.ICMP_CHK_Lo := sum shr 8;
end;

function SendEcho(echo : PEcho) : TError;
var
    slot : uint32;
    destMAC : PUInt8;
    context : TPacketContext;
    data : array[0..SizeOf(TICMPHeader) + SizeOf(ICMP_DATA_GENERIC) - 1] of uint8;
    header : PICMPHeader;
begin
    if not ipv4Config^.UP then exit(eDeviceNotReady);
    if SameSubnetIPv4(@echo^.Address[0], @ipv4Config^.Address[0], @ipv4Config^.Netmask[0]) then
        destMAC := arpHooks.Resolve(@echo^.Address[0])
    else destMAC := arpHooks.Resolve(@ipv4Config^.Gateway[0]);
    if destMAC = nil then exit(eDeviceNotReady);
    slot := 1;
    while (slot <= SLOT_COUNT) and (pending[slot] <> nil) do inc(slot);
    if slot > SLOT_COUNT then exit(eQueueFull);
    pending[slot] := echo;
    echo^.ID := slot;
    inc(sequence);
    echo^.Sequence := sequence;
    echo^.SentAt := Counters.c64;
    echo^.Deadline := ChangeDeadlineAfter(TIMEOUT_MS);
    echo^.State := esPending;
    memset(uint32(@context), 0, SizeOf(context));
    copyMAC(ethernet.AdapterMAC(), @context.MAC.Source[0]);
    copyMAC(destMAC, @context.MAC.Destination[0]);
    copyIPv4(@ipv4Config^.Address[0], @context.IP.Source[0]);
    copyIPv4(@echo^.Address[0], @context.IP.Destination[0]);
    context.Protocol.L4 := 1;
    header := PICMPHeader(@data[0]);
    header^.ICMP_Type := 8;
    header^.ICMP_Code := 0;
    header^.Identifier := switchendian16(echo^.ID);
    header^.Sequence := switchendian16(echo^.Sequence);
    memcpy(uint32(@ICMP_DATA_GENERIC[0]), uint32(@data[SizeOf(TICMPHeader)]), SizeOf(ICMP_DATA_GENERIC));
    Checksum(@data[0], SizeOf(data));
    SendEcho := sendIPv4(@data[0], SizeOf(data), @context);
    if SendEcho <> eNone then Complete(echo, esIdle);
end;

procedure ReceiveICMP(data : void; length : uint16; context : PPacketContext);
var
    header : PICMPHeader;
    echo : PEcho;
    id, headerLength : uint32;
    quoted : PChar;
    state : TEchoState;
begin
    if (data = nil) or (length < SizeOf(TICMPHeader)) then exit;
    if not verifyChecksum(PUInt16(data), length) then exit;
    header := PICMPHeader(data);
    case header^.ICMP_Type of
        8: begin
            if header^.ICMP_Code <> 0 then exit;
            contextMACSwitch(context);
            contextIPv4Switch(context);
            header^.ICMP_Type := 0;
            Checksum(data, length);
            context^.Protocol.L4 := 1;
            sendIPv4(data, length, context);
            exit;
        end;
        0: state := esReply;
        3, 11: begin
            if header^.ICMP_Type = 3 then state := esUnreachable else state := esTTL;
            if length < SizeOf(TICMPHeader) + 20 + SizeOf(TICMPHeader) then exit;
            quoted := PChar(uint32(data) + SizeOf(TICMPHeader));
            headerLength := (Ord(quoted[0]) and $F) * 4;
            if (headerLength < 20) or (Ord(quoted[9]) <> 1) or
               (length < headerLength + 2 * SizeOf(TICMPHeader)) then exit;
            header := PICMPHeader(uint32(quoted) + headerLength);
            if header^.ICMP_Type <> 8 then exit;
        end;
        else exit;
    end;
    id := switchendian16(header^.Identifier);
    if (id = 0) or (id > SLOT_COUNT) then exit;
    asm pushf; cli end;
    echo := pending[id];
    if (echo <> nil) and (echo^.Sequence = switchendian16(header^.Sequence)) then begin
        if ((state = esReply) and IPEqual(@echo^.Address[0], @context^.IP.Source[0])) or
           ((state <> esReply) and IPEqual(@echo^.Address[0], @quoted[16])) then begin
            echo^.Elapsed := (Counters.c64 - echo^.SentAt) * 1000 div 1024;
            Complete(echo, state);
        end;
    end;
    asm popf end;
end;

function OpenEcho(mount : PStorage_Volume; directory, name : PChar;
                  allowCreate : Boolean; var size : uint32) : Pointer;
var
    echo : PEcho;
begin
    if (directory <> nil) and (directory^ <> #0) and not stringEquals(directory, '/') then exit(nil);
    if not stringEquals(name, 'echo') then exit(nil);
    echo := PEcho(kalloc(SizeOf(TEcho)));
    if echo = nil then exit(nil);
    memset(uint32(echo), 0, SizeOf(TEcho));
    size := RESPONSE_SIZE;
    OpenEcho := echo;
end;

procedure CloseEcho(context : Pointer);
var
    echo : PEcho;
begin
    echo := PEcho(context);
    asm pushf; cli end;
    Complete(echo, esIdle);
    asm popf end;
    kfree(void(echo));
end;

function ListICMP(mount : PStorage_Volume; directory : PChar; status : PUInt32) : PLinkedListBase;
var
    entries : PLinkedListBase;
    entry : PDirectory_Entry;
begin
    if status <> nil then status^ := Ord(eDirectoryDoesNotExist);
    if (directory <> nil) and (directory^ <> #0) and not stringEquals(directory, '/') then exit(nil);
    entries := LL_New(SizeOf(TDirectory_Entry));
    if entries = nil then begin
        if status <> nil then status^ := Ord(eOutOfMemory);
        exit(nil);
    end;
    entry := PDirectory_Entry(LL_Add(entries));
    if entry <> nil then begin
        memset(uint32(entry), 0, SizeOf(TDirectory_Entry));
        entry^.fileName := stringCopy('echo');
        entry^.entryType := fileEntry;
        entry^.fileSize := RESPONSE_SIZE;
    end;
    if status <> nil then status^ := Ord(eNone);
    ListICMP := entries;
end;

procedure WriteEcho(mount : PStorage_Volume; directory, name : PChar;
                    offset : uint32; buffer : PUInt32; length : uint32; context : Pointer;
                    bytesWritten : PUInt32; callback : TIOCallback; callbackData : Pointer);
var
    echo : PEcho;
    text : array[0..19] of Char;
    address : TIPv4Address;
    size, index : uint32;
    status : TError;
begin
    echo := PEcho(context);
    status := eInvalidArgument;
    if (offset = 0) and (buffer <> nil) and (length > 0) and (length < SizeOf(text)) then begin
        size := 0;
        for index := 0 to length - 1 do begin
            if PChar(buffer)[index] = #0 then break;
            text[size] := PChar(buffer)[index];
            inc(size);
        end;
        if size = length then begin
            while (size > 0) and (text[size - 1] in [' ', #9, #10, #13]) do dec(size);
            text[size] := #0;
            if ParseIPv4Address(@text[0], address) then begin
                asm pushf; cli end;
                if echo^.State <> esIdle then status := eFileInUse
                else begin
                    echo^.Address := address;
                    status := SendEcho(echo);
                end;
                asm popf end;
            end;
        end;
    end;
    if bytesWritten <> nil then begin
        bytesWritten^ := 0;
        if status = eNone then bytesWritten^ := length;
    end;
    if callback <> nil then callback(status, callbackData);
end;

procedure ReadEcho(mount : PStorage_Volume; directory, name : PChar;
                   offset : uint32; buffer : PUInt32; length : uint32; context : Pointer;
                   bytesRead : PUInt32; callback : TIOCallback; callbackData : Pointer);
var
    echo : PEcho;
    number, resultText : PChar;
    count : uint32;
    status : TError;
begin
    echo := PEcho(context);
    count := 0;
    status := eNone;
    resultText := nil;
    if (offset <> 0) or (buffer = nil) then status := eInvalidArgument
    else case echo^.State of
        esIdle, esPending: status := eNoFreeSlot;
        esReply: begin
            number := intToString(echo^.Elapsed);
            resultText := stringConcat('reply ', number);
            kfree(void(number));
        end;
        esTimeout: resultText := stringCopy('timeout');
        esUnreachable: resultText := stringCopy('unreachable');
        esTTL: resultText := stringCopy('ttl expired');
    end;
    if resultText <> nil then begin
        count := stringSize(resultText);
        if count > length then begin
            count := 0;
            status := eInvalidArgument;
        end else begin
            memcpy(uint32(resultText), uint32(buffer), count);
            echo^.State := esIdle;
        end;
        kfree(void(resultText));
    end;
    if bytesRead <> nil then bytesRead^ := count;
    if callback <> nil then callback(status, callbackData);
end;

function QueryEcho(mount : PStorage_Volume; directory : Boolean; context : Pointer;
                   scope : TChangeScope; var source : Pointer; var revision : uint64;
                   var readable : Boolean) : TError;
begin
    if directory or (context = nil) or (scope <> csObject) then exit(eNotSupported);
    source := context;
    revision := 0;
    readable := PEcho(context)^.State in [esReply, esTimeout, esUnreachable, esTTL];
    QueryEcho := eNone;
end;

procedure Init(const link : TEthernetHooks; settings : PIPv4Configuration;
               const arp : TARPHooks; const ipv4 : TIPv4Hooks; var expire : TICMPExpire);
begin
    ethernet := link;
    ipv4Config := settings;
    arpHooks := arp;
    sendIPv4 := ipv4.Send;
    expire := @ExpireEchoes;
    ipv4.RegisterProtocol(1, @ReceiveICMP);
    filesystem.sName := 'icmp';
    filesystem.readDirCallback := @ListICMP;
    filesystem.openFileModeCallback := @OpenEcho;
    filesystem.closeFileCallback := @CloseEcho;
    filesystem.readOffsetAsyncCallback := @ReadEcho;
    filesystem.writeOffsetAsyncCallback := @WriteEcho;
    filesystem.queryChangeCallback := @QueryEcho;
    volume.filesystem := @filesystem;
    volume.lifecycleFlags := STORAGE_VOLUME_FLAG_DEVICELESS;
    if mountVolume('/dev/net/protocol/icmp', @volume) <> pvRegistered then
        io.syslog.logln('netd', 'Could not mount ICMP controls.');
end;

function Shutdown : Boolean;
begin
    asm pushf; cli end;
    Shutdown := InvalidateMountedVolume(@volume, '/dev/net/protocol/icmp');
    asm popf end;
end;

end.
