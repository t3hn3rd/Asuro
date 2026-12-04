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
	Driver->Net->NetUtils - Helper Functions For Network Drivers. 
	
	@author(Kieron Morris <kjm@kieronmorris.me>)
}
unit driver.net.util;

interface

uses
    debug.tracer, core.util, arch.x86.util, driver.net.types, io.stdio, memory.heap, core.ds.lists, core.strings;

procedure copyMAC(src : puint8; dst : puint8);
procedure copyIPv4(src : puint8; dst : puint8);
function  stringToMAC(str : pchar) : puint8;
function  stringToIPv4(str : pchar) : puint8;
function ParseIPv4Address(text : PChar; var address : TIPv4Address) : Boolean;
function FormatIPv4Address(const address : TIPv4Address; text : PChar) : uint32;
procedure writeMACAddress(mac : puint8; outbuf : POutBuf);
procedure writeIPv4Address(ip : puint8; outbuf : POutBuf);
procedure writeMACAddressEx(mac : puint8; outbuf : POutBuf);
procedure writeIPv4AddressEx(ip : puint8; outbuf : POutBuf);
function MACEqual(mac1 : puint8; mac2 : puint8) : boolean;
function IPEqual(ip1 : puint8; ip2 : puint8) : boolean;
function newPacketContext : PPacketContext;
procedure freePacketContext(p_context : PPacketContext);
function calculateChecksum(p_data : puint16; p_len : uint16) : uint16;
function verifyChecksum(p_data : puint16; p_len : uint16) : boolean;
function sameSubnetIPv4(ip1, ip2, netmask : puint8) : boolean;
procedure contextMACSwitch(p_context : PPacketContext);
procedure contextIPv4Switch(p_context : PPacketContext);

implementation

function ParseIPv4Address(text : PChar; var address : TIPv4Address) : Boolean;
var
    field, value, digits : uint32;
begin
    if text = nil then exit(false);
    for field := 0 to 3 do begin
        digits := 0;
        value := 0;
        while text^ in ['0'..'9'] do begin
            inc(digits);
            value := value * 10 + Ord(text^) - Ord('0');
            if (digits > 3) or (value > 255) then exit(false);
            inc(text);
        end;
        if digits = 0 then exit(false);
        address[field] := value;
        if field < 3 then begin
            if text^ <> '.' then exit(false);
            inc(text);
        end;
    end;
    ParseIPv4Address := text^ = #0;
end;

function FormatIPv4Address(const address : TIPv4Address; text : PChar) : uint32;
var
    field, value, count : uint32;
begin
    count := 0;
    for field := 0 to 3 do begin
        value := address[field];
        if value >= 100 then begin
            text[count] := Char(Ord('0') + value div 100);
            inc(count);
        end;
        if value >= 10 then begin
            text[count] := Char(Ord('0') + (value div 10) mod 10);
            inc(count);
        end;
        text[count] := Char(Ord('0') + value mod 10);
        inc(count);
        if field < 3 then begin
            text[count] := '.';
            inc(count);
        end;
    end;
    text[count] := #0;
    FormatIPv4Address := count;
end;

function sameSubnetIPv4(ip1, ip2, netmask : puint8) : boolean;
var
    _ip1, _ip2, _netmask : puint32;
    c1, c2 : uint32;

begin
    _ip1:= puint32(ip1);
    _ip2:= puint32(ip2);
    _netmask:= puint32(netmask);
    c1:= _ip1^ AND _netmask^;
    c2:= _ip2^ AND _netmask^;
    sameSubnetIPv4:= c1 = c2;
end;

procedure contextMACSwitch(p_context : PPacketContext);
var
    tmp : TMACAddress;

begin
    copyMAC(@p_context^.MAC.Source[0], @tmp[0]);
    copyMAC(@p_context^.MAC.Destination[0], @p_context^.MAC.Source[0]);
    copyMAC(@tmp[0], @p_context^.MAC.Destination[0]);
end;

procedure contextIPv4Switch(p_context : PPacketContext);
var
    tmp : TIPv4Address;

begin
    copyIPv4(@p_context^.IP.Source[0], @tmp[0]);
    copyIPv4(@p_context^.IP.Destination[0], @p_context^.IP.Source[0]);
    copyIPv4(@tmp[0], @p_context^.IP.Destination[0]);
end;

function calculateChecksum(p_data : puint16; p_len : uint16) : uint16;
var
    sum   : uint32;
    dat   : puint16;
    carry : uint16;
    i     : uint32;
    l     : uint32;

begin
    dat:= p_data;
    sum:= 0;
    l:= p_len;

    while l > 1 do begin
        sum:= sum + dat^;
        inc(dat);
        l:= l - 2;
    end;
    if l > 0 then sum:= sum + puint8(dat)^;

    while (sum AND $FFFF0000) > 0 do begin
        sum:= (sum AND $FFFF) + (sum SHR 16);
    end;

    calculateChecksum:= not(sum);
end;

function verifyChecksum(p_data : puint16; p_len : uint16) : boolean;
begin
    verifyChecksum:= calculateChecksum(p_data, p_len) = $0000;
end;

function  stringToMAC(str : pchar) : puint8;
var
    Mac_Delim : PLinkedListBase;
    i         : uint32;

begin
    stringToMac:= puint8(kalloc(6));
    Mac_Delim:= STRLL_FromString(str, ':');
    if STRLL_Size(Mac_Delim) >= 6 then begin
        for i:=0 to 5 do begin
            stringToMAC[i]:= stringToInt(STRLL_Get(Mac_Delim, i));
        end;
    end;
end;

function  stringToIPv4(str : pchar) : puint8;
var
    IP_Delim : PLinkedListBase;
    i        : uint32;

begin
    stringToIPv4:= puint8(kalloc(6));
    IP_Delim:= STRLL_FromString(str, '.');
    if STRLL_Size(IP_Delim) >= 4 then begin
        for i:=0 to 3 do begin
            stringToIPv4[i]:= stringToInt(STRLL_Get(IP_Delim, i));
        end;
    end;
end;

function IPEqual(ip1 : puint8; ip2 : puint8) : boolean;
var
    i : uint8;

begin
    push_trace('driver.net.util.IPEqual');
    IPEqual:= true;
    for i:=0 to 3 do begin
        if ip1[i] <> ip2[i] then begin
            IPEqual:= false;
            break;
        end;
    end;
    pop_trace;
end;

function MACEqual(mac1 : puint8; mac2 : puint8) : boolean;
var
    i : uint8;

begin
    push_trace('driver.net.util.MACEqual');
    MACEqual:= true;
    for i:=0 to 5 do begin
        if mac1[i] <> mac2[i] then begin
            MACEqual:= false;
            break;
        end;
    end;
    pop_trace;
end;

procedure writeIPv4AddressEx(ip : puint8; outbuf : POutBuf);
var
    i : integer;

begin
    push_trace('driver.net.util.writeIPv4Address');
    io.stdio.bufWriteInt(outbuf, ip[0]);
    for i:=1 to 3 do begin
        io.stdio.bufWriteStr(outbuf, '.');
        io.stdio.bufWriteInt(outbuf, ip[i]);
    end; 
end;

procedure writeMACAddressEx(mac : puint8; outbuf : POutBuf);
var
    i : integer;

begin
    push_trace('driver.net.util.writeMACAddress');
    io.stdio.bufWriteHexPair(outbuf, mac[0]);
    for i:=1 to 5 do begin
        io.stdio.bufWriteStr(outbuf, ':');
        io.stdio.bufWriteHexPair(outbuf, mac[i]);
    end;
end;

procedure writeIPv4Address(ip : puint8; outbuf : POutBuf);
var
    i : integer;

begin
    push_trace('driver.net.util.writeIPv4Address');
    io.stdio.bufWriteInt(outbuf, ip[0]);
    for i:=1 to 3 do begin
        io.stdio.bufWriteStr(outbuf, '.');
        io.stdio.bufWriteInt(outbuf, ip[i]);
    end;
    io.stdio.bufWriteStrLn(outbuf, ' ');   
    pop_trace;
end;

procedure writeMACAddress(mac : puint8; outbuf : POutBuf);
var
    i : integer;

begin
    push_trace('driver.net.util.writeMACAddress');
    io.stdio.bufWriteHexPair(outbuf, mac[0]);
    for i:=1 to 5 do begin
        io.stdio.bufWriteStr(outbuf, ':');
        io.stdio.bufWriteHexPair(outbuf, mac[i]);
    end;
    io.stdio.bufWriteStrLn(outbuf, ' ');
    pop_trace;
end;

function newPacketContext : PPacketContext;
begin
    push_trace('driver.net.util.newPacketContext');
    newPacketContext:= PPacketContext(kalloc(sizeof(TPacketContext)));
    if newPacketContext <> nil then
        memset(uint32(newPacketContext), 0, sizeof(TPacketContext));
    pop_trace;    
end;

procedure freePacketContext(p_context : PPacketContext);
begin
    push_trace('driver.net.util.freePacketContext');
    kfree(void(p_context));
    pop_trace;
end;

procedure copyMAC(src : puint8; dst : puint8);
var
    i : uint8;

begin
    push_trace('driver.net.util.copyMAC');
    for i:=0 to 5 do begin
        dst[i]:= src[i];
    end;
    pop_trace;
end;

procedure copyIPv4(src : puint8; dst : puint8);
var
    i : uint8;

begin
    push_trace('driver.net.util.copyIPv4');
    for i:=0 to 3 do begin
        dst[i]:= src[i];
    end;
    pop_trace;
end;

end.
