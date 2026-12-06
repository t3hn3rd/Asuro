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
	Driver->Net->L2->Eth2 - Ethernet Driver.
	
	@author(Kieron Morris <kjm@kieronmorris.me>)
}
unit svc.netd.eth;

interface

uses
    driver.storage.vfs.types,
    memory.heap,
    core.util,
    arch.x86.util,
    debug.tracer,
    driver.net.types,
    driver.net.config,
    driver.net.util,
    driver.storage.types,
    driver.storage.vfs;

type
    TEthernetSend = function(data : void; length : uint16; etherType : uint16; context : PPacketContext) : TError;
    TEthernetRegister = procedure(etherType : uint16; receive : TRecvCallback);
    TEthernetReceive = procedure(data : Pointer; length : uint16);
    TEthernetLoadMAC = function(const path : TAdapterPath) : Boolean;
    TEthernetGetMAC = function : PUInt8;
    TEthernetDrain = procedure(handle : TFileHandle);
    TEthernetEnable = procedure(enabled : Boolean);
    TEthernetTXChange = procedure(var source : Pointer; var revision : uint64);
    TEthernetHooks = record
        Send : TEthernetSend;
        DrainTX : TEthernetDrain;
        EnableTX : TEthernetEnable;
        TXChange : TEthernetTXChange;
        RegisterType : TEthernetRegister;
        RegisterTypePromisc : TEthernetRegister;
        ReceiveFrame : TEthernetReceive;
        LoadAdapterMAC : TEthernetLoadMAC;
        AdapterMAC : TEthernetGetMAC;
    end;

procedure Init(var hooks : TEthernetHooks);

implementation

uses
    io.syslog;

const
    TX_QUEUE_CAPACITY = 32;
    TX_DRAIN_BUDGET = 16;

type
    TQueuedFrame = record
        Data : void;
        Size : uint32;
    end;

var
    txQueue : array[0..TX_QUEUE_CAPACITY - 1] of TQueuedFrame;
    txHead, txCount : uint32;
    txEnabled : Boolean;
    txSpaceRevision : uint64;
    txSpace : uint8;
    Registered : Boolean = false;
    EthTypes   : Array[0..65535] of TRecvCallback;
    Promisc    : Array[0..65535] of Boolean;
    MAC        : TMACAddress;
    adapterPath : TAdapterPath;

function HexDigit(value : Char) : sint32;
begin
    case value of
        '0'..'9': HexDigit := Ord(value) - Ord('0');
        'a'..'f': HexDigit := Ord(value) - Ord('a') + 10;
        'A'..'F': HexDigit := Ord(value) - Ord('A') + 10;
        else HexDigit := -1;
    end;
end;

function LoadAdapterMAC(const path : TAdapterPath) : Boolean;
var
    handle : TFileHandle;
    address : TMACAddress;
    bytes : array[0..17] of Char;
    count, index, offset : uint32;
    highNibble, lowNibble : sint32;
begin
    LoadAdapterMAC := false;
    handle := OpenAdapterFile(path, 'mac', omRead);
    if handle = 0 then exit;
    count := ReadFile(handle, 0, PUInt8(@bytes[0]), SizeOf(bytes));
    CloseFile(handle);
    if count <> 17 then exit;
    for index := 0 to High(address) do begin
        offset := index * 3;
        highNibble := HexDigit(bytes[offset]);
        lowNibble := HexDigit(bytes[offset + 1]);
        if (highNibble < 0) or (lowNibble < 0) then exit;
        if (index < High(address)) and (bytes[offset + 2] <> ':') then exit;
        address[index] := uint8(highNibble * 16 + lowNibble);
    end;
    MAC := address;
    adapterPath := path;
    LoadAdapterMAC := true;
end;

function AdapterMAC : PUInt8;
begin
    AdapterMAC := @MAC[0];
end;

procedure registerTypePromisc(eType : uint16; RecvCB : TRecvCallback);
begin
    push_trace('svc.netd.eth.registerTypePromisc');
    if EthTypes[eType] = nil then EthTypes[eType]:= RecvCB;
    Promisc[eType]:= true;
end;

procedure registerType(eType : uint16; RecvCB : TRecvCallback);
begin
    push_trace('svc.netd.eth.registerType');
    if EthTypes[eType] = nil then EthTypes[eType]:= RecvCB;
end;

procedure TransmitStatus(error : TError; context : Pointer);
begin
    PError(context)^ := error;
end;

function WriteFrame(handle : TFileHandle; buffer : void; size : uint32) : TError;
var
    status : TError;
    count : uint32;
begin
    if handle = 0 then exit(eDeviceNotReady);
    count := 0;
    status := eIOError;
    WriteFileAsync(handle, 0, PUInt8(buffer), size, @count, @TransmitStatus, @status);
    if (status = eNone) and (count <> size) then status := eIOError;
    WriteFrame := status;
end;

procedure RemoveQueuedFrame;
begin
    kfree(txQueue[txHead].Data);
    txQueue[txHead].Data := nil;
    txHead := (txHead + 1) mod TX_QUEUE_CAPACITY;
    dec(txCount);
    if txCount = TX_QUEUE_CAPACITY - 1 then begin
        inc(txSpaceRevision);
        NotifyChange(@txSpace);
    end;
end;

procedure EnableTX(enabled : Boolean);
begin
    asm pushf; cli end;
    if txEnabled <> enabled then begin
        inc(txSpaceRevision);
        NotifyChange(@txSpace);
    end;
    txEnabled := enabled;
    if not enabled then
        while txCount <> 0 do RemoveQueuedFrame;
    asm popf end;
end;

procedure TXChange(var source : Pointer; var revision : uint64);
begin
    source := @txSpace;
    revision := txSpaceRevision;
end;

procedure DrainTX(handle : TFileHandle);
var
    index : uint32;
    status : TError;
begin
    for index := 1 to TX_DRAIN_BUDGET do begin
        asm pushf; cli end;
        if (not txEnabled) or (txCount = 0) then begin
            asm popf end;
            exit;
        end;
        status := WriteFrame(handle, txQueue[txHead].Data, txQueue[txHead].Size);
        if status <> eQueueFull then RemoveQueuedFrame;
        asm popf end;
        if status = eQueueFull then break;
    end;
end;

function SubmitFrame(buffer : void; size : uint32; var owned : Boolean) : TError;
var
    handle : TFileHandle;
    status : TError;
    tail : uint32;
begin
    owned := false;
    if not txEnabled then exit(eDeviceNotReady);
    if txCount = 0 then begin
        handle := OpenAdapterFile(adapterPath, 'tx', omWrite);
        status := WriteFrame(handle, buffer, size);
        if handle <> 0 then CloseFile(handle);
        if status <> eQueueFull then exit(status);
    end;
    if txCount = TX_QUEUE_CAPACITY then exit(eQueueFull);
    tail := (txHead + txCount) mod TX_QUEUE_CAPACITY;
    txQueue[tail].Data := buffer;
    txQueue[tail].Size := size;
    inc(txCount);
    owned := true;
    SubmitFrame := eNone;
end;

function send(p_data : void; p_len : uint16; eth_type : uint16; p_context : PPacketContext) : TError;
var
    buffer : void;
    hdr : TEthernetHeader;
    pad : sint32;
    size : uint32;
    queued : Boolean;
begin
    if (p_context = nil) or (p_len > 1500) or ((p_len <> 0) and (p_data = nil)) then exit(eInvalidArgument);
    pad := 46 - p_len;
    if pad < 0 then pad := 0;
    size := SizeOf(TEthernetHeader) + p_len + pad;
    buffer := kalloc(size);
    if buffer = nil then exit(eOutOfMemory);
    copyMAC(@p_context^.MAC.Source[0], @hdr.src[0]);
    copyMAC(@p_context^.MAC.Destination[0], @hdr.dst[0]);
    hdr.EthTypeHi := eth_type shr 8;
    hdr.EthTypeLo := eth_type and $FF;
    memcpy(uint32(@hdr), uint32(buffer), SizeOf(TEthernetHeader));
    if p_len <> 0 then memcpy(uint32(p_data), uint32(buffer) + SizeOf(TEthernetHeader), p_len);
    if pad <> 0 then memset(uint32(buffer) + SizeOf(TEthernetHeader) + p_len, 0, pad);
    asm pushf; cli end;
    send := SubmitFrame(buffer, size, queued);
    asm popf end;
    if not queued then kfree(buffer);
end;

procedure recv(p_data : void; p_len : uint16; p_context : PPacketContext);
var
    Header     : PEthernetHeader;
    proto_type : uint16;
    buf        : puint8;

begin
    push_trace('svc.netd.eth.recv');
    buf:= puint8(p_data);
    
    Header:= PEthernetHeader(buf);
    proto_type:= Header^.EthTypeHi SHL 8;
    proto_type:= proto_type + Header^.EthTypeLo;
    buf:= buf + 14;

    copyMAC(@Header^.src[0], @p_context^.MAC.Source[0]);
    copyMAC(@Header^.dst[0], @p_context^.MAC.Destination[0]);

    if MACEqual(@Header^.dst[0], AdapterMAC) or
       MACEqual(@Header^.dst[0], @BROADCAST_MAC[0]) or
       Promisc[proto_type] then begin
        if EthTypes[proto_type] <> nil then begin
            EthTypes[proto_type](void(buf), p_len - 14, p_context);
        end;    
    end;
end;

procedure register;

var
    i : uint16;

begin
    push_trace('svc.netd.eth.register');
    if not Registered then begin
        io.syslog.logln('netd', '    L2/ETH: register');
        for i:=0 to 65535 do begin
            EthTypes[i]:= nil;
            Promisc[i]:= false;
        end;
        Registered:= true;
    end;
    pop_trace;
end;

procedure ReceiveFrame(data : Pointer; length : uint16);
var
    context : PPacketContext;
begin
    if (data = nil) or (length < SizeOf(TEthernetHeader)) then exit;
    context := newPacketContext;
    if context = nil then exit;
    recv(data, length, context);
    freePacketContext(context);
end;

procedure Init(var hooks : TEthernetHooks);
begin
    register;
    hooks.Send := @send;
    hooks.DrainTX := @DrainTX;
    hooks.EnableTX := @EnableTX;
    hooks.TXChange := @TXChange;
    hooks.RegisterType := @registerType;
    hooks.RegisterTypePromisc := @registerTypePromisc;
    hooks.ReceiveFrame := @ReceiveFrame;
    hooks.LoadAdapterMAC := @LoadAdapterMAC;
    hooks.AdapterMAC := @AdapterMAC;
end;

end.
