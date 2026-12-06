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
	Driver->Net->L1->Net - Network Card<->Driver Interface.
	
	@author(Kieron Morris <kjm@kieronmorris.me>)
}
unit driver.net;

interface

uses
    boot.mgr,
    debug.tracer,
    driver.net.types,
    driver.net.util,
    io.syslog,
    driver.timer.rtc;

procedure init;
function registerNetworkCard(name : PChar; SendCallback : TNetSendCallback; address : PUInt8) : Pointer;
procedure recv(handle : Pointer; p_data : void; p_len : uint16);
procedure notifyTransmitProgress(handle : Pointer);
procedure notifyLinkState(handle : Pointer; up : Boolean);
procedure getReceiveCounts(handle : Pointer; var queued, dropped, dispatched : uint32);
procedure writeToLog(str : pchar);
procedure writeToLogLn(str : pchar);

implementation

uses  
    driver.storage.vfs.types,
    core.ds.lists,
    core.strings,
    core.util,
    driver.storage.fs.event,
    driver.storage.types,
    driver.storage.vfs,
    memory.heap,
    proc.mgr,
    proc.types;

const
    NET_CONTROL_SIZE = 14;
    NET_CONTROL_VERSION = 1;
    NET_DISABLED = 0;
    NET_STATIC = 2;
    HEX_DIGITS = '0123456789abcdef';
    RX_QUEUE_CAPACITY = 32;
    MAX_ETHERNET_FRAME = 1514;
    EVENT_ENDPOINT = '/dev/event/driver.net';

type
    PRxFrame = ^TRxFrame;
    TRxFrame = record
        Length : uint16;
        Bytes : array[0..MAX_ETHERNET_FRAME - 1] of uint8;
    end;

type
    PAdapter = ^TAdapter;
    TAdapter = record
        Volume : TStorage_Volume;
        Next : PAdapter;
        Name, Path, Row : PChar;
        CBSend : TNetSendCallback;
        MAC : TMACAddress;
        networkEnabled, rxOpen, carrierUp, Mounted : Boolean;
        rxQueue : PRxFrame;
        rxHead, rxCount, rxQueuedTotal, rxDroppedTotal, rxReadTotal : uint32;
        txToken, macToken, configToken : uint8;
        txRevision, carrierRevision : uint64;
        publishedCarrierRevision : uint64;
        announced : Boolean;
    end;

var
    adapters, activeAdapter : PAdapter;
    linkFilesystem : TFilesystem;
    namespaceReady : Boolean;

procedure MountLink(adapter : PAdapter); forward;

function ReadMACDevice(data : Pointer; offset : uint32; buffer : PUInt8;
                       length : uint32) : uint32;
var
    adapter : PAdapter;
    text : array[0..16] of Char;
    index, count : uint32;
begin
    adapter := PAdapter(data);
    ReadMACDevice := 0;
    if (adapter^.CBSend = nil) or (offset >= SizeOf(text)) then exit;
    for index := 0 to 5 do begin
        text[index * 3] := HEX_DIGITS[(Ord(PChar(@adapter^.MAC[0])[index]) shr 4) + 1];
        text[index * 3 + 1] := HEX_DIGITS[(Ord(PChar(@adapter^.MAC[0])[index]) and $F) + 1];
        if index < 5 then text[index * 3 + 2] := ':';
    end;
    count := SizeOf(text) - offset;
    if count > length then count := length;
    if count = 0 then exit;
    for index := 0 to count - 1 do PChar(buffer)[index] := text[offset + index];
    ReadMACDevice := count;
end;

function MACDeviceSize(data : Pointer) : uint32;
var
    adapter : PAdapter;
begin
    adapter := PAdapter(data);
    if adapter^.CBSend = nil then MACDeviceSize := 0
    else MACDeviceSize := 17;
end;

function WriteNetConfig(adapter : PAdapter; offset : uint32; buffer : PUInt8; length : uint32) : uint32;
var
    mode : uint8;
    flags : uint32;
begin
    WriteNetConfig := 0;
    if (offset <> 0) or (buffer = nil) or (length <> NET_CONTROL_SIZE) or (buffer^ <> NET_CONTROL_VERSION) then exit;
    mode := Ord(PChar(buffer)[1]);
    if mode > NET_STATIC then exit;
    asm pushfd; cli; pop flags end;
    if mode <> NET_DISABLED then begin
        if (activeAdapter <> nil) and (activeAdapter <> adapter) then begin
            activeAdapter^.networkEnabled := false;
            activeAdapter^.rxHead := 0;
            activeAdapter^.rxCount := 0;
        end;
        activeAdapter := adapter;
    end else if activeAdapter = adapter then activeAdapter := nil;
    adapter^.networkEnabled := mode <> NET_DISABLED;
    adapter^.rxHead := 0;
    adapter^.rxCount := 0;
    asm push flags; popfd end;
    WriteNetConfig := length;
end;

function ReadInterfaces(data : Pointer; offset : uint32; buffer : PUInt8; length : uint32) : uint32;
var
    adapter : PAdapter;
    size, count, written : uint32;
begin
    adapter := adapters;
    written := 0;
    while (adapter <> nil) and (written < length) do begin
        if adapter^.Mounted then begin
            size := stringSize(adapter^.Row);
            if offset >= size then dec(offset, size)
            else begin
                count := size - offset;
                if count > length - written then count := length - written;
                memcpy(uint32(adapter^.Row) + offset, uint32(buffer) + written, count);
                inc(written, count);
                offset := 0;
            end;
        end;
        adapter := adapter^.Next;
    end;
    ReadInterfaces := written;
end;

function InterfacesSize(data : Pointer) : uint32;
var
    adapter : PAdapter;
begin
    InterfacesSize := 0;
    adapter := adapters;
    while adapter <> nil do begin
        if adapter^.Mounted then inc(InterfacesSize, stringSize(adapter^.Row));
        adapter := adapter^.Next;
    end;
end;

procedure writeToLog(str : pchar);
var
    DateTime : TDateTime;

begin
    DateTime:= getDateTime;
    io.syslog.writestring('[');

    if DateTime.Hours < 10 then io.syslog.writeint(0);
    io.syslog.writeint(DateTime.Hours);
    io.syslog.writestring(':');
    
    if DateTime.Minutes < 10 then io.syslog.writeint(0);
    io.syslog.writeint(DateTime.Minutes);
    io.syslog.writestring(':');

    if DateTime.Seconds < 10 then io.syslog.writeint(0);
    io.syslog.writeint(DateTime.Seconds);
    io.syslog.writestring('] '); 

    io.syslog.writestring(str);
end;

procedure writeToLogLn(str : pchar);
begin
    writeToLog(str);
    io.syslog.writestringln(' ');
end;

function registerNetworkCard(name : PChar; SendCallback : TNetSendCallback; address : PUInt8) : Pointer;
var
    adapter, probe : PAdapter;
    temporary, prefix : PChar;
    index, length : uint32;
begin
    registerNetworkCard := nil;
    length := stringSize(name);
    if (length = 0) or (length > 63) or not Assigned(SendCallback) or (address = nil) then exit;
    for index := 0 to length - 1 do
        if not (name[index] in ['a'..'z', '0'..'9', '-']) then exit;
    probe := adapters;
    while probe <> nil do begin
        if stringEquals(probe^.Name, name) then exit;
        probe := probe^.Next;
    end;
    adapter := PAdapter(kalloc(SizeOf(TAdapter)));
    if adapter = nil then exit;
    memset(uint32(adapter), 0, SizeOf(TAdapter));
    adapter^.Name := stringCopy(name);
    adapter^.Path := stringConcat('/dev/net/interface/', name);
    prefix := stringConcat(name, ' ');
    temporary := stringConcat(prefix, adapter^.Path);
    adapter^.Row := stringConcat(temporary, '/'#10);
    kfree(void(prefix));
    kfree(void(temporary));
    adapter^.CBSend := SendCallback;
    copyMAC(address, @adapter^.MAC[0]);
    adapter^.Next := adapters;
    adapters := adapter;
    if namespaceReady then MountLink(adapter);
    registerNetworkCard := adapter;
end;

procedure recv(handle : Pointer; p_data : void; p_len : uint16);
var
    adapter : PAdapter;
    slot : PRxFrame;
    flags, index : uint32;
begin
    adapter := PAdapter(handle);
    if adapter = nil then exit;
    if (p_data = nil) or (p_len < 14) or (p_len > MAX_ETHERNET_FRAME) then exit;
    asm
        pushfd
        cli
        pop flags
    end;
    if adapter^.networkEnabled and adapter^.carrierUp and (adapter^.rxQueue <> nil) and (adapter^.rxCount < RX_QUEUE_CAPACITY) then begin
        index := (adapter^.rxHead + adapter^.rxCount) mod RX_QUEUE_CAPACITY;
        slot := PRxFrame(uint32(adapter^.rxQueue) + index * SizeOf(TRxFrame));
        memcpy(uint32(p_data), uint32(@slot^.Bytes[0]), p_len);
        slot^.Length := p_len;
        inc(adapter^.rxCount);
        inc(adapter^.rxQueuedTotal);
        NotifyChange(adapter);
    end else if adapter^.networkEnabled and adapter^.carrierUp then inc(adapter^.rxDroppedTotal);
    asm
        push flags
        popfd
    end;
end;

procedure getReceiveCounts(handle : Pointer; var queued, dropped, dispatched : uint32);
var
    adapter : PAdapter;
begin
    adapter := PAdapter(handle);
    if adapter = nil then begin
        queued := 0;
        dropped := 0;
        dispatched := 0;
        exit;
    end;
    queued := adapter^.rxQueuedTotal;
    dropped := adapter^.rxDroppedTotal;
    dispatched := adapter^.rxReadTotal;
end;

function OpenLink(volume : PStorage_Volume; directory, name : PChar;
                  allowCreate : Boolean; var size : uint32) : Pointer;
var
    adapter : PAdapter;
    flags : uint32;
begin
    adapter := PAdapter(volume);
    OpenLink := nil;
    if (directory <> nil) and (directory^ <> #0) and not stringEquals(directory, '/') then exit;
    asm
        pushfd
        cli
        pop flags
    end;
    if stringEquals(name, 'rx') and not adapter^.rxOpen then begin
        adapter^.rxOpen := true;
        size := MAX_ETHERNET_FRAME;
        OpenLink := adapter;
    end else if stringEquals(name, 'config') then begin
        size := 0;
        OpenLink := @adapter^.configToken;
    end else if stringEquals(name, 'tx') then begin
        size := 0;
        OpenLink := @adapter^.txToken;
    end else if stringEquals(name, 'mac') and (adapter^.CBSend <> nil) then begin
        size := MACDeviceSize(adapter);
        OpenLink := @adapter^.macToken;
    end else if stringEquals(name, 'link') and (adapter^.CBSend <> nil) then begin
        size := 4;
        OpenLink := @adapter^.carrierUp;
    end;
    asm
        push flags
        popfd
    end;
end;

procedure CloseLink(context : Pointer);
var
    adapter : PAdapter;
begin
    adapter := adapters;
    while adapter <> nil do begin
        if context = adapter then begin
            adapter^.rxOpen := false;
            exit;
        end;
        adapter := adapter^.Next;
    end;
end;

procedure AddLinkEntry(entries : PLinkedListBase; name : PChar);
var
    entry : PDirectory_Entry;
begin
    entry := PDirectory_Entry(LL_Add(entries));
    memset(uint32(entry), 0, SizeOf(TDirectory_Entry));
    entry^.entryType := fileEntry;
    entry^.fileName := stringCopy(name);
end;

function ListLink(volume : PStorage_Volume; directory : PChar; status : PUInt32) : PLinkedListBase;
var
    adapter : PAdapter;
    entries : PLinkedListBase;
begin
    adapter := PAdapter(volume);
    ListLink := nil;
    if (directory <> nil) and (directory^ <> #0) and not stringEquals(directory, '/') then begin
        if status <> nil then status^ := Ord(eDirectoryDoesNotExist);
        exit;
    end;
    entries := LL_New(SizeOf(TDirectory_Entry));
    if entries = nil then begin
        if status <> nil then status^ := Ord(eOutOfMemory);
        exit;
    end;
    AddLinkEntry(entries, 'rx');
    AddLinkEntry(entries, 'tx');
    AddLinkEntry(entries, 'config');
    if adapter^.CBSend <> nil then begin
        AddLinkEntry(entries, 'mac');
        AddLinkEntry(entries, 'link');
    end;
    if status <> nil then status^ := Ord(eNone);
    ListLink := entries;
end;

function QueryLink(volume : PStorage_Volume; directory : Boolean; context : Pointer;
                   scope : TChangeScope; var source : Pointer; var revision : uint64;
                   var readable : Boolean) : TError;
var
    adapter : PAdapter;
begin
    adapter := PAdapter(volume);
    if directory or (scope <> csObject) then exit(eNotSupported);
    if context = adapter then begin
        revision := 0;
        readable := adapter^.rxCount <> 0;
    end else if context = @adapter^.txToken then begin
        revision := adapter^.txRevision;
        readable := false;
    end else if context = @adapter^.carrierUp then begin
        revision := adapter^.carrierRevision;
        readable := false;
    end else exit(eNotSupported);
    source := context;
    QueryLink := eNone;
end;

procedure notifyTransmitProgress(handle : Pointer);
var
    adapter : PAdapter;
begin
    adapter := PAdapter(handle);
    if adapter = nil then exit;
    inc(adapter^.txRevision);
    NotifyChange(@adapter^.txToken);
end;

procedure notifyLinkState(handle : Pointer; up : Boolean);
var
    adapter : PAdapter;
begin
    adapter := PAdapter(handle);
    if adapter = nil then exit;
    if adapter^.carrierUp = up then exit;
    adapter^.carrierUp := up;
    if not up then begin
        adapter^.rxHead := 0;
        adapter^.rxCount := 0;
    end;
    inc(adapter^.carrierRevision);
    NotifyChange(@adapter^.carrierUp);
    notifyTransmitProgress(adapter);
end;

procedure ReadLink(volume : PStorage_Volume; directory, name : PChar;
                     offset : uint32; buffer : PUInt32; length : uint32;
                     context : Pointer; bytesRead : PUInt32; callback : TIOCallback; callbackData : Pointer);
var
    adapter : PAdapter;
    slot : PRxFrame;
    flags, count, textSize : uint32;
    linkText : PChar;
    status : TError;
begin
    adapter := PAdapter(volume);
    count := 0;
    status := eNone;
    asm
        pushfd
        cli
        pop flags
    end;
    if context = @adapter^.macToken then count := ReadMACDevice(adapter, offset, PUInt8(buffer), length)
    else if context = @adapter^.carrierUp then begin
        if adapter^.carrierUp then linkText := 'up' else linkText := 'down';
        textSize := stringSize(linkText);
        if offset < textSize then begin
            count := textSize - offset;
            if count > length then count := length;
            if count <> 0 then memcpy(uint32(linkText) + offset, uint32(buffer), count);
        end;
    end else if context <> adapter then status := eWriteOnly
    else if offset <> 0 then status := eInvalidArgument
    else if adapter^.rxCount <> 0 then begin
        slot := PRxFrame(uint32(adapter^.rxQueue) + adapter^.rxHead * SizeOf(TRxFrame));
        if length < slot^.Length then status := eInvalidArgument
        else begin
            count := slot^.Length;
            memcpy(uint32(@slot^.Bytes[0]), uint32(buffer), count);
            adapter^.rxHead := (adapter^.rxHead + 1) mod RX_QUEUE_CAPACITY;
            dec(adapter^.rxCount);
            inc(adapter^.rxReadTotal);
        end;
    end;
    asm
        push flags
        popfd
    end;
    if bytesRead <> nil then bytesRead^ := count;
    if callback <> nil then callback(status, callbackData);
end;

procedure WriteLinkTx(volume : PStorage_Volume; directory, name : PChar;
                      offset : uint32; buffer : PUInt32; length : uint32;
                      context : Pointer; bytesWritten : PUInt32;
                      callback : TIOCallback; callbackData : Pointer);
var
    adapter : PAdapter;
    status : TError;
begin
    adapter := PAdapter(volume);
    if bytesWritten <> nil then bytesWritten^ := 0;
    if context = @adapter^.configToken then begin
        if (length = NET_CONTROL_SIZE) and (WriteNetConfig(adapter, offset, PUInt8(buffer), length) = length) then begin
            status := eNone;
            if bytesWritten <> nil then bytesWritten^ := length;
        end else status := eInvalidArgument;
    end else if context <> @adapter^.txToken then status := eReadOnly
    else if (offset <> 0) or (buffer = nil) or (length < 14) or (length > MAX_ETHERNET_FRAME) then status := eInvalidArgument
    else if not adapter^.networkEnabled or not adapter^.carrierUp or (adapter^.CBSend = nil) then status := eDeviceNotReady
    else if adapter^.CBSend(void(buffer), uint16(length)) <> 0 then status := eQueueFull
    else begin
        status := eNone;
        if bytesWritten <> nil then bytesWritten^ := length;
    end;
    if callback <> nil then callback(status, callbackData);
end;

procedure MountLink(adapter : PAdapter);
begin
    adapter^.rxQueue := PRxFrame(kalloc(RX_QUEUE_CAPACITY * SizeOf(TRxFrame)));
    if adapter^.rxQueue = nil then exit;
    linkFilesystem.sName := 'ethernet';
    linkFilesystem.readDirCallback := @ListLink;
    linkFilesystem.openFileModeCallback := @OpenLink;
    linkFilesystem.closeFileCallback := @CloseLink;
    linkFilesystem.queryChangeCallback := @QueryLink;
    linkFilesystem.readOffsetAsyncCallback := @ReadLink;
    linkFilesystem.writeOffsetAsyncCallback := @WriteLinkTx;
    adapter^.Volume.filesystem := @linkFilesystem;
    adapter^.Volume.lifecycleFlags := STORAGE_VOLUME_FLAG_DEVICELESS;
    if mountVolume(adapter^.Path, @adapter^.Volume) <> pvRegistered then begin
        kfree(void(adapter^.rxQueue));
        adapter^.rxQueue := nil;
        io.syslog.logln('net', 'Could not mount the Ethernet link.');
        exit;
    end;
    adapter^.Mounted := true;
end;

procedure PublishCarrier(up : Boolean);
begin
    if up then PublishEvent(EVENT_ENDPOINT, 'net.adapter.up')
    else PublishEvent(EVENT_ENDPOINT, 'net.adapter.down');
end;

procedure PublishAdapterEvents(context : PProcessContext);
var
    adapter : PAdapter;
    flags : uint32;
    revision, changes : uint64;
    up, listed : Boolean;
begin
    if CreateDirectory(EVENT_ENDPOINT, nil) <> eNone then exit;
    if not (DeclareEvent(EVENT_ENDPOINT, 'ready', true) and
            DeclareEvent(EVENT_ENDPOINT, 'net.adapters.changed', false) and
            DeclareEvent(EVENT_ENDPOINT, 'net.adapter.up', false) and
            DeclareEvent(EVENT_ENDPOINT, 'net.adapter.down', false)) then begin
        io.syslog.logln('net', 'Could not declare adapter events.');
        exit;
    end;
    PublishEvent(EVENT_ENDPOINT, 'ready');
    while not (context^.PendingMsg in [smTerminate, smKill]) do begin
        listed := false;
        adapter := adapters;
        while adapter <> nil do begin
            if adapter^.Mounted then begin
                if not adapter^.announced then begin
                    adapter^.announced := true;
                    listed := true;
                end;
                asm
                    pushfd
                    cli
                    pop flags
                end;
                revision := adapter^.carrierRevision;
                up := adapter^.carrierUp;
                asm
                    push flags
                    popfd
                end;
                changes := revision - adapter^.publishedCarrierRevision;
                adapter^.publishedCarrierRevision := revision;
                { Coalesce bursts but preserve the final carrier direction. }
                if changes > 1 then PublishCarrier(not up);
                if changes <> 0 then PublishCarrier(up);
            end;
            adapter := adapter^.Next;
        end;
        if listed then PublishEvent(EVENT_ENDPOINT, 'net.adapters.changed');
        proc_sleep_ms(25);
    end;
    DeleteItem(EVENT_ENDPOINT, itDirectory, nil);
end;

procedure init;
var
    ops : TVFSDeviceOps;
    adapter : PAdapter;
    listReady : Boolean;
begin
    if newVirtualDirectory('/dev/net') <> eNone then
        if PathValid('/dev/net') <> pvDirectory then exit;
    if newVirtualDirectory('/dev/net/interface') <> eNone then exit;
    if newVirtualDirectory('/dev/net/protocol') <> eNone then exit;
    ops.Read := @ReadInterfaces;
    ops.Write := nil;
    ops.Size := @InterfacesSize;
    listReady := RegisterDevice('/dev/net/interfaces', @ops, nil) = eNone;
    if not listReady then
        io.syslog.logln('net', 'Could not expose the interface list.');
    namespaceReady := true;
    adapter := adapters;
    while adapter <> nil do begin
        MountLink(adapter);
        adapter := adapter^.Next;
    end;
    if listReady then
        if proc.mgr.create('net-events', @PublishAdapterEvents, nil, 2) = nil then
            io.syslog.logln('net', 'Could not start adapter event publisher.');
end;

initialization
    boot.mgr.registerBoot('driver.net', @Init, 'Net Driver', BOOT_MGR_BARRIER_LATE)

end.
