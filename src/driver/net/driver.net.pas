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
    driver.net.types, driver.net.util,
    io.syslog,
    driver.timer.rtc;

procedure init;
procedure registerNetworkCard(SendCallback : TNetSendCallback; _MAC : puint8);
procedure registerNextLayer(RecvCallback : TRecvCallback);
procedure send(p_data : void; p_len : uint16);
procedure recv(p_data : void; p_len : uint16);
function  getMAC : puint8;
procedure writeToLog(str : pchar);
procedure writeToLogLn(str : pchar);

implementation

uses  
    driver.storage.types,
    driver.storage.vfs,
    driver.net.dev.e1000,              //dev
    driver.net.proto.eth2,               //L2
    driver.net.proto.arp, driver.net.proto.ipv4,          //L3
    driver.net.proto.icmp, driver.net.proto.tcp, driver.net.proto.udp,     //L4
    driver.net.proto.dhcp;               //L5

var
    CBSend : TNetSendCallback = nil;
    CBNext : TRecvCallback    = nil;
    MAC    : puint8           = @NULL_MAC[0];
    networkEnabled : Boolean = true;

const
    NET_CONTROL_SIZE = 14;
    NET_CONTROL_VERSION = 1;
    NET_DISABLED = 0;
    NET_DHCP = 1;
    NET_STATIC = 2;
    HEX_DIGITS = '0123456789abcdef';

var
    currentMode : uint8;

function ReadMACDevice(data : Pointer; offset : uint32; buffer : PUInt8;
                       length : uint32) : uint32;
var
    text : array[0..16] of Char;
    index, count : uint32;
begin
    ReadMACDevice := 0;
    if (CBSend = nil) or (offset >= SizeOf(text)) then exit;
    for index := 0 to 5 do begin
        text[index * 3] := HEX_DIGITS[(Ord(PChar(MAC)[index]) shr 4) + 1];
        text[index * 3 + 1] := HEX_DIGITS[(Ord(PChar(MAC)[index]) and $F) + 1];
        if index < 5 then text[index * 3 + 2] := ':';
    end;
    count := SizeOf(text) - offset;
    if count > length then count := length;
    if count = 0 then exit;
    for index := 0 to count - 1 do PChar(buffer)[index] := text[offset + index];
    ReadMACDevice := count;
end;

function MACDeviceSize(data : Pointer) : uint32;
begin
    if CBSend = nil then MACDeviceSize := 0
    else MACDeviceSize := 17;
end;

function ReadNetConfig(data : Pointer; offset : uint32; buffer : PUInt8;
                       length : uint32) : uint32;
var
    frame : array[0..NET_CONTROL_SIZE - 1] of uint8;
    config : PIPv4Configuration;
    count, index : uint32;
begin
    ReadNetConfig := 0;
    if (CBSend = nil) or (offset >= SizeOf(frame)) then exit;
    asm pushf; cli end;
    config := getIPv4Config;
    frame[0] := NET_CONTROL_VERSION;
    frame[1] := currentMode;
    copyIPv4(@config^.Address[0], @frame[2]);
    copyIPv4(@config^.Netmask[0], @frame[6]);
    copyIPv4(@config^.Gateway[0], @frame[10]);
    asm popf end;
    count := SizeOf(frame) - offset;
    if count > length then count := length;
    if count = 0 then exit;
    for index := 0 to count - 1 do PChar(buffer)[index] := Char(frame[offset + index]);
    ReadNetConfig := count;
end;

function NetConfigSize(data : Pointer) : uint32;
begin
    NetConfigSize := NET_CONTROL_SIZE;
end;

function WriteNetConfig(data : Pointer; offset : uint32; buffer : PUInt8;
                        length : uint32) : uint32;
var
    config : PIPv4Configuration;
    mode, index : uint8;
begin
    WriteNetConfig := 0;
    if (CBSend = nil) or (offset <> 0) or (length <> NET_CONTROL_SIZE) or
       (Ord(PChar(buffer)[0]) <> NET_CONTROL_VERSION) then exit;
    mode := Ord(PChar(buffer)[1]);
    if mode > NET_STATIC then exit;
    asm pushf; cli end;
    SetDHCPAllowed(false);
    config := getIPv4Config;
    config^.UP := false;
    currentMode := mode;
    networkEnabled := mode <> NET_DISABLED;
    if mode = NET_STATIC then begin
        copyIPv4(PUInt8(@PChar(buffer)[2]), @config^.Address[0]);
        copyIPv4(PUInt8(@PChar(buffer)[6]), @config^.Netmask[0]);
        copyIPv4(PUInt8(@PChar(buffer)[10]), @config^.Gateway[0]);
        config^.UP := true;
    end else begin
        for index := 0 to 3 do begin
            config^.Address[index] := 0;
            config^.Netmask[index] := 0;
            config^.Gateway[index] := 0;
        end;
        SetDHCPAllowed(mode = NET_DHCP);
    end;
    asm popf end;
    if mode = NET_DHCP then DHCPDiscover;
    WriteNetConfig := length;
end;

procedure RegisterNetworkDevices;
var
    ops : TVFSDeviceOps;
begin
    if PathValid('/dev/net') <> pvDirectory then
        if newVirtualDirectory('/dev/net') <> eNone then begin
            io.syslog.logln('net', 'Could not create /dev/net.');
            exit;
        end;
    if PathValid('/dev/net/e1000') <> pvDirectory then
        if newVirtualDirectory('/dev/net/e1000') <> eNone then begin
            io.syslog.logln('net', 'Could not create /dev/net/e1000.');
            exit;
        end;
    ops.Read := @ReadMACDevice;
    ops.Write := nil;
    ops.Size := @MACDeviceSize;
    if RegisterDevice('/dev/net/e1000/mac', @ops, nil) <> eNone then
        io.syslog.logln('net', 'Could not expose the MAC address.');
    ops.Read := @ReadNetConfig;
    ops.Write := @WriteNetConfig;
    ops.Size := @NetConfigSize;
    if RegisterDevice('/dev/net/e1000/config', @ops, nil) <> eNone then
        io.syslog.logln('net', 'Could not expose network configuration.');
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

procedure registerNetworkCard(SendCallback : TNetSendCallback; _MAC : puint8);
begin
    push_trace('driver.net.registerNetworkCard');
    if CBSend = nil then begin
        CBSend:= SendCallback;
        MAC:= _MAC;
    end;    
    pop_trace;
end;

procedure registerNextLayer(RecvCallback : TRecvCallback);
begin
    push_trace('driver.net.registerNextLayer');
    if CBNext = nil then begin
        CBNext:= RecvCallback;
    end;
    pop_trace;
end;

procedure send(p_data : void; p_len : uint16);
begin
    if not networkEnabled then exit;
    push_trace('driver.net.send');
    writeToLogLn('L1/NET: send');
    if CBSend <> nil then CBSend(p_data, p_len);
    pop_trace;
end;

procedure recv(p_data : void; p_len : uint16);
var
    context : PPacketContext;

begin
    if not networkEnabled then exit;
    push_trace('driver.net.recv');
    context:= newPacketContext;
    if CBNext <> nil then CBNext(p_data, p_len, context);
    freePacketContext(context);
    pop_trace;
end;

function getMAC : puint8;
begin
    push_trace('driver.net.getMAC');
    getMAC:= MAC;
    pop_trace;
end;

procedure init;
begin
    push_trace('driver.net.init');
    writeToLogLn('L1/NET: init');
    //l2
    driver.net.proto.eth2.register;
    //l3
    driver.net.proto.arp.register;
    driver.net.proto.ipv4.register;
    //l4
    driver.net.proto.icmp.register;
    driver.net.proto.tcp.register;
    driver.net.proto.udp.register;
    //l5
    driver.net.proto.dhcp.register;
    RegisterNetworkDevices;
    pop_trace;
end;

initialization
    boot.mgr.registerBoot('driver.net', @Init, 'Net Driver', BOOT_MGR_BARRIER_LATE)

end.
