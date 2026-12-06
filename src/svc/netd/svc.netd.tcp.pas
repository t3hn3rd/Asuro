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
	Driver->Net->L4->TCP - Transmission Control Protocol Driver.
	
	@author(Kieron Morris <kjm@kieronmorris.me>)
}
unit svc.netd.tcp;

interface

uses
    driver.net.types,
    svc.netd.eth,
    svc.netd.arp,
    svc.netd.ipv4;

type
    TTCPAdvanceTimers = procedure(elapsed : uint32);

procedure Init(const link : TEthernetHooks; settings : PIPv4Configuration;
               const arp : TARPHooks; const hooks : TIPv4Hooks; var runTimers : TTCPAdvanceTimers);

function Shutdown : Boolean;

procedure ConfigurePorts(lowPort, highPort : uint16; backlog : uint8);

implementation

uses
    driver.storage.vfs.types,
    debug.tracer,
    driver.net.util,
    memory.heap,
    core.util,
    arch.x86.util,
    io.syslog,
    core.rand,
    core.ds.lists,
    driver.storage.types,
    driver.storage.vfs,
    arch.x86.bda,
    core.strings,
    proc.mgr,
    proc.types;

const
    TCP_PROTOCOL_ID     = $06;
    TCP_DEFAULT_MSS     = 1460;
    TCP_DEFAULT_WINDOW  = 8192;
    TCP_MAX_RETRANS     = 5;
    TCP_RETRANS_TICKS   = 1024;   { 1 second at 1024 Hz }
    TCP_TIMEWAIT_TICKS  = 61440;  { ~60 seconds (2*MSL) at 1024 Hz }
    TCP_SYN_RETRANS_TICKS = 3072; { 3 seconds for SYN retransmit }

    { TCP Flags }
    TCP_FLAG_FIN = $001;
    TCP_FLAG_SYN = $002;
    TCP_FLAG_RST = $004;
    TCP_FLAG_PSH = $008;
    TCP_FLAG_ACK = $010;
    TCP_FLAG_URG = $020;

    { Phase 3 constants }
    TCP_DELAYED_ACK_TICKS = 205;     { ~200ms at 1024 Hz }
    TCP_KEEPALIVE_IDLE    = 30720;   { 30 seconds idle before first probe }
    TCP_KEEPALIVE_INTVL   = 10240;   { 10 seconds between probes }
    TCP_KEEPALIVE_PROBES  = 5;       { max probes before abort }
    TCP_ZWP_INITIAL       = 1024;    { 1 second initial zero-window probe }
    TCP_ZWP_MAX           = 61440;   { 60 second max zero-window probe }
    TCP_INITIAL_CWND_SEGS = 3;       { initial congestion window in segments }
    TCP_MIN_RTO           = 1024;    { 1 second minimum RTO }
    TCP_MAX_RTO           = 61440;   { 60 second maximum RTO }
    TCP_OOO_MAX           = 4;       { max out-of-order segment slots }
    TCP_MSS_OPT_KIND      = 2;       { TCP option kind for MSS }
    TCP_MSS_OPT_LEN       = 4;       { TCP option length for MSS }
    TCP_PATH_LIMIT = 53;
    TCP_ERROR_DEPTH       = 16;

type
    PTCPBinding = ^TTCPBinding;
    TTCPBinding = record
        Next, Parent : PTCPBinding;
        Owner : PProcessContext;
        Socket : PTCPSocket;
        Port : uint16;
        ID, NextID, References, OwningHandles, Children : uint32;
        Listener, Closed, Connected, PeerFIN, WriteClosed, Failed, Graceful : Boolean;
        Revision : uint64;
        Errors : array[0..TCP_ERROR_DEPTH - 1] of TTCPEvent;
        ErrorHead, ErrorCount : uint32;
    end;
    TTCPFileKind = (tfBind, tfConnect, tfAccept, tfRX, tfTX, tfStatus, tfError, tfShutdown);
    PTCPFile = ^TTCPFile;
    TTCPFile = record
        Kind : TTCPFileKind;
        Binding, Accepted : PTCPBinding;
        Port : uint16;
        WriteFirst : Boolean;
        WriteStatus : TError;
    end;

var
    ipv4Config : PIPv4Configuration;
    arpHooks : TARPHooks;
    ethernet : TEthernetHooks;
    sendIPv4 : TIPv4Send;
    Connections : PDList;
    Registered  : Boolean = false;
    bindings : PTCPBinding;
    ephemeralLow, ephemeralHigh : uint16;
    defaultBacklog : uint8;
    tcpFilesystem : TFilesystem;
    tcpVolume : TStorage_Volume;

function abort_connection(socket : PTCPSocket) : TTCPError; forward;
procedure SocketEvent(socket : PTCPSocket; event : TTCPEvent); forward;
procedure SocketDestroyed(socket : PTCPSocket); forward;
procedure SocketChanged(socket : PTCPSocket); forward;
function LocalPortInUse(port : uint16; reservation : PTCPBinding) : Boolean; forward;

function LockTCP : uint32;
var
    flags : uint32;
begin
    asm
        pushfd
        cli
        pop flags
    end;
    LockTCP := flags;
end;

procedure UnlockTCP(flags : uint32);
begin
    asm
        push flags
        popfd
    end;
end;

{ ============================================================================ }
{  Utility: TCP Flag Helpers                                                   }
{ ============================================================================ }

function MakeDataOffFlags(dataoff : uint8; flags : uint16) : uint16;
{ Build the DataOff_Flags field: high nibble = dataoff, lower 12 bits = flags }
begin
    MakeDataOffFlags := ((uint16(dataoff) SHL 12) AND $F000) OR (flags AND $0FFF);
end;

function GetDataOffset(dataoff_flags : uint16) : uint8;
begin
    GetDataOffset := (switchendian16(dataoff_flags) SHR 12) AND $0F;
end;

function GetFlags(dataoff_flags : uint16) : uint16;
begin
    GetFlags := switchendian16(dataoff_flags) AND $0FFF;
end;

{ ============================================================================ }
{  Utility: TCP Checksum (RFC 793 - pseudo header based)                       }
{ ============================================================================ }

function CalculateChecksum(tcpData : void; tcpLen : uint16; srcIP, dstIP : puint8) : uint16;
var
    pseudoSize   : uint16;
    pseudoBuf    : void;
    pseudoHdr    : PTCPPseudoHeader;
    sum          : uint32;
    data16       : puint16;
    remaining    : uint16;
begin
    push_trace('svc.netd.tcp.CalculateChecksum');
    pseudoSize := sizeof(TTCPPseudoHeader) + tcpLen;
    { Pad to even length for checksum }
    if (pseudoSize mod 2) = 1 then
        pseudoSize := pseudoSize + 1;

    pseudoBuf := kalloc(pseudoSize);
    memset(uint32(pseudoBuf), 0, pseudoSize);

    pseudoHdr := PTCPPseudoHeader(pseudoBuf);
    memcpy(uint32(srcIP), uint32(@pseudoHdr^.Source_IP), 4);
    memcpy(uint32(dstIP), uint32(@pseudoHdr^.Destination_IP), 4);
    pseudoHdr^.Reserved := 0;
    pseudoHdr^.Protocol := TCP_PROTOCOL_ID;
    pseudoHdr^.TCP_Length := switchendian16(tcpLen);

    memcpy(uint32(tcpData), uint32(pseudoBuf) + sizeof(TTCPPseudoHeader), tcpLen);

    { Compute one's complement sum }
    sum := 0;
    data16 := puint16(pseudoBuf);
    remaining := pseudoSize;
    while remaining > 1 do begin
        sum := sum + data16^;
        inc(data16);
        remaining := remaining - 2;
    end;

    { Fold carries }
    while (sum AND $FFFF0000) <> 0 do
        sum := (sum AND $FFFF) + (sum SHR 16);

    CalculateChecksum := uint16(NOT sum);
    kfree(pseudoBuf);
end;

{ ============================================================================ }
{  TCB Management                                                              }
{ ============================================================================ }

function CreateTCB : PTCB;
var
    tcb : PTCB;
    i   : uint32;
begin
    push_trace('svc.netd.tcp.CreateTCB');
    tcb := PTCB(kalloc(sizeof(TTCB)));
    memset(uint32(tcb), 0, sizeof(TTCB));
    tcb^.State := tssClosed;
    tcb^.RCV_WND := TCP_DEFAULT_WINDOW;
    tcb^.SendBufSize := TCP_DEFAULT_WINDOW;
    tcb^.RecvBufSize := TCP_DEFAULT_WINDOW;
    tcb^.SendBuf := kalloc(TCP_DEFAULT_WINDOW);
    tcb^.RecvBuf := kalloc(TCP_DEFAULT_WINDOW);
    tcb^.SendBufLen := 0;
    tcb^.RecvBufLen := 0;
    tcb^.Active := true;

    { Phase 2: Backlog }
    tcb^.BacklogQueue := nil;
    tcb^.BacklogMax := 0;
    tcb^.BacklogCount := 0;

    { Phase 3: Delayed ACK }
    tcb^.DelayedAckPending := false;
    tcb^.DelayedAckTimer := 0;

    { Phase 3: Nagle (enabled by default) }
    tcb^.NagleEnabled := true;

    { Phase 3: RTT estimation }
    tcb^.SRTT := 0;
    tcb^.RTTVAR := 0;
    tcb^.RTO := TCP_RETRANS_TICKS;  { default 1 second }
    tcb^.RTTMeasuring := false;
    tcb^.RTTSeqNum := 0;
    tcb^.RTTStartTime := 0;

    { Phase 3: Congestion control }
    tcb^.CongWnd := TCP_INITIAL_CWND_SEGS * TCP_DEFAULT_MSS;
    tcb^.SSThresh := 65535;

    { Phase 3: Zero-window probing }
    tcb^.ZWPTimer := 0;
    tcb^.ZWPCount := 0;

    { Phase 3: MSS }
    tcb^.RemoteMSS := TCP_DEFAULT_MSS;

    { Phase 3: Keep-alive }
    tcb^.KeepAliveEnabled := true;
    tcb^.KeepAliveTimer := 0;
    tcb^.KeepAliveCount := 0;
    tcb^.KeepAliveIdle := TCP_KEEPALIVE_IDLE;

    { Phase 3: Out-of-order }
    for i := 0 to TCP_OOO_MAX - 1 do begin
        tcb^.OOOSegments[i].Valid := false;
        tcb^.OOOSegments[i].Data := nil;
        tcb^.OOOSegments[i].DataLen := 0;
        tcb^.OOOSegments[i].SeqNum := 0;
    end;

    CreateTCB := tcb;
end;

function CreateSocket(tcb : PTCB; onRecv : TTCPReceiveCallback; onEvt : TTCPEventCallback; userData : void) : PTCPSocket;
var
    sock : PTCPSocket;
begin
    push_trace('svc.netd.tcp.CreateSocket');
    sock := PTCPSocket(kalloc(sizeof(TTCPSocket)));
    if sock = nil then exit(nil);
    sock^.TCB := tcb;
    sock^.OnReceive := onRecv;
    sock^.OnEvent := onEvt;
    sock^.UserData := userData;
    sock^.OwnerPID := 0;
    tcb^.Socket := sock;
    CreateSocket := sock;
end;

procedure DestroyTCB(tcb : PTCB);
var
    i : uint32;
begin
    push_trace('svc.netd.tcp.DestroyTCB');
    if tcb <> nil then begin
        if tcb^.SendBuf <> nil then kfree(tcb^.SendBuf);
        if tcb^.RecvBuf <> nil then kfree(tcb^.RecvBuf);
        if tcb^.RetransBuf <> nil then kfree(tcb^.RetransBuf);
        { Free OOO segment data }
        for i := 0 to TCP_OOO_MAX - 1 do begin
            if tcb^.OOOSegments[i].Valid and (tcb^.OOOSegments[i].Data <> nil) then
                kfree(tcb^.OOOSegments[i].Data);
        end;
        { Free backlog queue if listen socket }
        if tcb^.BacklogQueue <> nil then
            DL_Free(PDList(tcb^.BacklogQueue));
        tcb^.Active := false;
        kfree(void(tcb));
    end;
end;

procedure socket_cleanup(handle : void);
var
    sock : PTCPSocket;
begin
    sock := PTCPSocket(handle);
    if sock = nil then exit;
    sock^.OwnerPID := 0;  { Prevent DestroySocket from trying to unbind again }
    abort_connection(sock);
end;

procedure DestroySocket(sock : PTCPSocket);
var
    owner : PProcessContext;
begin
    push_trace('svc.netd.tcp.DestroySocket');
    if sock <> nil then begin
        SocketDestroyed(sock);
        { Remove resource binding from owning process }
        if sock^.OwnerPID <> 0 then begin
            owner := proc.mgr.findByID(sock^.OwnerPID);
            sock^.OwnerPID := 0;
            if owner <> nil then
                proc.mgr.unbindResourceNoCleanup(owner, void(sock));
        end;
        if sock^.TCB <> nil then begin
            sock^.TCB^.Socket := nil;
            DestroyTCB(sock^.TCB);
        end;
        kfree(void(sock));
    end;
end;

function FindTCB(localPort, remotePort : uint16; remoteIP : puint8) : PTCB;
var
    i    : sint32;
    tcb  : PTCB;
    p    : void;
begin
    push_trace('svc.netd.tcp.FindTCB');
    FindTCB := nil;
    if Connections = nil then exit;
    for i := 0 to sint32(DL_Size(Connections)) - 1 do begin
        p := DL_Get(Connections, i);
        if p <> nil then begin
            tcb := PTCB(puint32(p)^);
            if tcb <> nil then begin
                if tcb^.Active then begin
                    if (tcb^.LocalPort = localPort) and
                       (tcb^.RemotePort = remotePort) and
                       IPEqual(@tcb^.RemoteIP[0], remoteIP) then begin
                        FindTCB := tcb;
                        exit;
                    end;
                end;
            end;
        end;
    end;
end;

function FindListenTCB(localPort : uint16) : PTCB;
var
    i    : sint32;
    tcb  : PTCB;
    p    : void;
begin
    push_trace('svc.netd.tcp.FindListenTCB');
    FindListenTCB := nil;
    if Connections = nil then exit;
    for i := 0 to sint32(DL_Size(Connections)) - 1 do begin
        p := DL_Get(Connections, i);
        if p <> nil then begin
            tcb := PTCB(puint32(p)^);
            if tcb <> nil then begin
                if tcb^.Active and (tcb^.State = tssListen) and (tcb^.LocalPort = localPort) then begin
                    FindListenTCB := tcb;
                    exit;
                end;
            end;
        end;
    end;
end;

procedure AddTCB(tcb : PTCB);
var
    p : puint32;
begin
    push_trace('svc.netd.tcp.AddTCB');
    if Connections = nil then
        Connections := DL_New(sizeof(uint32));
    p := puint32(DL_Add(Connections));
    p^ := uint32(tcb);
end;

procedure RemoveTCB(tcb : PTCB);
var
    i   : sint32;
    p   : void;
    cur : PTCB;
begin
    push_trace('svc.netd.tcp.RemoveTCB');
    if Connections = nil then exit;
    for i := 0 to sint32(DL_Size(Connections)) - 1 do begin
        p := DL_Get(Connections, i);
        if p <> nil then begin
            cur := PTCB(puint32(p)^);
            if cur = tcb then begin
                DL_Delete(Connections, i);
                exit;
            end;
        end;
    end;
end;

function GenerateISN : uint32;
begin
    GenerateISN := rand32();
end;

function AllocEphemeralPort : uint16;
var
    port : uint16;
    i    : uint32;
begin
    push_trace('svc.netd.tcp.AllocEphemeralPort');
    { Try random ports in ephemeral range 49152-65535 }
    for i := 0 to 1000 do begin
        port := ephemeralLow + (rand16 mod (uint32(ephemeralHigh) - ephemeralLow + 1));
        if not LocalPortInUse(port, nil) then begin
            AllocEphemeralPort := port;
            exit;
        end;
    end;
    AllocEphemeralPort := 0; { failed }
end;

{ ============================================================================ }
{  Phase 2: Backlog Helpers                                                    }
{ ============================================================================ }

function CountPendingForPort(localPort : uint16) : uint32;
var
    i   : sint32;
    tcb : PTCB;
    p   : void;
begin
    push_trace('svc.netd.tcp.CountPendingForPort');
    CountPendingForPort := 0;
    if Connections = nil then exit;
    for i := 0 to sint32(DL_Size(Connections)) - 1 do begin
        p := DL_Get(Connections, i);
        if p <> nil then begin
            tcb := PTCB(puint32(p)^);
            if (tcb <> nil) and tcb^.Active and
               (tcb^.LocalPort = localPort) and
               ((tcb^.State = tssSynReceived) or
                ((tcb^.State in [tssEstablished, tssCloseWait]) and (tcb^.Socket <> nil) and
                 (Pointer(tcb^.Socket^.OnEvent) = Pointer(@SocketEvent)) and
                 (tcb^.Socket^.UserData <> nil) and
                 (PTCPBinding(tcb^.Socket^.UserData)^.Listener))) then
                CountPendingForPort := CountPendingForPort + 1;
        end;
    end;
end;

function FindAcceptable(listener : PTCPBinding) : PTCPSocket;
var
    i   : sint32;
    tcb : PTCB;
    p   : void;
begin
    push_trace('svc.netd.tcp.FindAcceptable');
    FindAcceptable := nil;
    if Connections = nil then exit;
    for i := 0 to sint32(DL_Size(Connections)) - 1 do begin
        p := DL_Get(Connections, i);
        if p <> nil then begin
            tcb := PTCB(puint32(p)^);
            if (tcb <> nil) and tcb^.Active and
               (tcb^.LocalPort = listener^.Port) and
               (tcb^.State in [tssEstablished, tssCloseWait]) and
               (tcb^.Socket <> nil) and (tcb^.Socket^.UserData = void(listener)) then begin
                FindAcceptable := tcb^.Socket;
                exit;
            end;
        end;
    end;
end;

{ ============================================================================ }
{  Phase 3: MSS Option Helpers                                                 }
{ ============================================================================ }

function ParseMSSOption(opts : puint8; optsLen : uint16) : uint16;
{ Parse TCP options to find MSS value. Returns 0 if not found. }
var
    idx    : uint16;
    kind   : uint8;
    optLen : uint8;
begin
    push_trace('svc.netd.tcp.ParseMSSOption');
    ParseMSSOption := 0;
    idx := 0;
    while idx < optsLen do begin
        kind := opts[idx];
        if kind = 0 then exit;  { End of options }
        if kind = 1 then begin  { NOP }
            inc(idx);
            continue;
        end;
        if (idx + 1) >= optsLen then exit;
        optLen := opts[idx + 1];
        if optLen < 2 then exit; { malformed }
        if (kind = TCP_MSS_OPT_KIND) and (optLen = TCP_MSS_OPT_LEN) and ((idx + 3) < optsLen) then begin
            ParseMSSOption := (uint16(opts[idx + 2]) SHL 8) OR uint16(opts[idx + 3]);
            exit;
        end;
        idx := idx + optLen;
    end;
end;

{ ============================================================================ }
{  Phase 3: RTT Estimation (Jacobson/Karels)                                   }
{ ============================================================================ }

procedure UpdateRTT(tcb : PTCB; measured : uint32);
var
    delta : sint32;
    rto   : uint32;
begin
    push_trace('svc.netd.tcp.UpdateRTT');
    if tcb^.SRTT = 0 then begin
        { First measurement }
        tcb^.SRTT := measured SHL 3;     { SRTT = R * 8 }
        tcb^.RTTVAR := measured SHL 1;   { RTTVAR = R * 2 }
    end else begin
        { Subsequent measurement }
        delta := sint32(tcb^.SRTT SHR 3) - sint32(measured);
        if delta < 0 then delta := -delta;
        tcb^.RTTVAR := tcb^.RTTVAR - (tcb^.RTTVAR SHR 2) + uint32(delta);
        tcb^.SRTT := tcb^.SRTT - (tcb^.SRTT SHR 3) + measured;
    end;
    { RTO = SRTT/8 + max(1, RTTVAR) }
    rto := (tcb^.SRTT SHR 3) + tcb^.RTTVAR;
    if rto < TCP_MIN_RTO then rto := TCP_MIN_RTO;
    if rto > TCP_MAX_RTO then rto := TCP_MAX_RTO;
    tcb^.RTO := rto;
end;

{ ============================================================================ }
{  Phase 3: Out-of-Order Segment Helpers                                       }
{ ============================================================================ }

procedure InsertOOOSegment(tcb : PTCB; seqNum : uint32; payload : void; payloadLen : uint16);
var
    i     : uint32;
    oldest: uint32;
    oldIdx: uint32;
begin
    push_trace('svc.netd.tcp.InsertOOOSegment');
    { Check for duplicate }
    for i := 0 to TCP_OOO_MAX - 1 do begin
        if tcb^.OOOSegments[i].Valid and (tcb^.OOOSegments[i].SeqNum = seqNum) then
            exit; { already buffered }
    end;
    { Find empty slot }
    for i := 0 to TCP_OOO_MAX - 1 do begin
        if not tcb^.OOOSegments[i].Valid then begin
            tcb^.OOOSegments[i].SeqNum := seqNum;
            tcb^.OOOSegments[i].Data := kalloc(payloadLen);
            memcpy(uint32(payload), uint32(tcb^.OOOSegments[i].Data), payloadLen);
            tcb^.OOOSegments[i].DataLen := payloadLen;
            tcb^.OOOSegments[i].Valid := true;
            exit;
        end;
    end;
    { All slots full - evict the one with the highest seq (farthest ahead) }
    oldest := 0;
    oldIdx := 0;
    for i := 0 to TCP_OOO_MAX - 1 do begin
        if tcb^.OOOSegments[i].SeqNum > oldest then begin
            oldest := tcb^.OOOSegments[i].SeqNum;
            oldIdx := i;
        end;
    end;
    if tcb^.OOOSegments[oldIdx].Data <> nil then
        kfree(tcb^.OOOSegments[oldIdx].Data);
    tcb^.OOOSegments[oldIdx].SeqNum := seqNum;
    tcb^.OOOSegments[oldIdx].Data := kalloc(payloadLen);
    memcpy(uint32(payload), uint32(tcb^.OOOSegments[oldIdx].Data), payloadLen);
    tcb^.OOOSegments[oldIdx].DataLen := payloadLen;
    tcb^.OOOSegments[oldIdx].Valid := true;
end;

function FlushOOOSegments(tcb : PTCB) : boolean;
{ Try to deliver buffered OOO segments that are now in-order.
  Returns true if any segments were flushed. }
var
    i       : uint32;
    flushed : boolean;
    found   : boolean;
    copyLen : uint16;
begin
    push_trace('svc.netd.tcp.FlushOOOSegments');
    flushed := false;
    repeat
        found := false;
        for i := 0 to TCP_OOO_MAX - 1 do begin
            if tcb^.OOOSegments[i].Valid and (tcb^.OOOSegments[i].SeqNum = tcb^.RCV_NXT) then begin
                { This segment is now in-order }
                copyLen := tcb^.OOOSegments[i].DataLen;
                if copyLen > (tcb^.RecvBufSize - tcb^.RecvBufLen) then
                    copyLen := tcb^.RecvBufSize - tcb^.RecvBufLen;
                if copyLen > 0 then begin
                    memcpy(uint32(tcb^.OOOSegments[i].Data),
                           uint32(tcb^.RecvBuf) + tcb^.RecvBufLen, copyLen);
                    tcb^.RecvBufLen := tcb^.RecvBufLen + copyLen;
                    tcb^.RCV_NXT := tcb^.RCV_NXT + copyLen;
                    tcb^.RCV_WND := tcb^.RecvBufSize - tcb^.RecvBufLen;
                end;
                { Free OOO slot }
                if tcb^.OOOSegments[i].Data <> nil then
                    kfree(tcb^.OOOSegments[i].Data);
                tcb^.OOOSegments[i].Data := nil;
                tcb^.OOOSegments[i].Valid := false;
                flushed := true;
                found := true;
            end;
        end;
    until not found;
    FlushOOOSegments := flushed;
end;

{ ============================================================================ }
{  Segment Sending                                                             }
{ ============================================================================ }

procedure SendSegment(tcb : PTCB; flags : uint16; payload : void; payloadLen : uint16);
var
    hdr      : PTCPHeader;
    buffer   : void;
    totalLen : uint16;
    hdrLen   : uint16;
    context  : PPacketContext;
    chk      : uint16;
    opts     : puint8;
    isSYN    : boolean;
begin
    push_trace('svc.netd.tcp.SendSegment');
    isSYN := (flags AND TCP_FLAG_SYN) <> 0;

    { Header size: 24 bytes if SYN (with MSS option), 20 otherwise }
    if isSYN then
        hdrLen := 24
    else
        hdrLen := sizeof(TTCPHeader);

    totalLen := hdrLen + payloadLen;
    buffer := kalloc(totalLen);
    memset(uint32(buffer), 0, totalLen);

    hdr := PTCPHeader(buffer);
    hdr^.SrcPort := switchendian16(tcb^.LocalPort);
    hdr^.DstPort := switchendian16(tcb^.RemotePort);
    hdr^.SeqNum  := switchendian32(tcb^.SND_NXT);
    hdr^.AckNum  := switchendian32(tcb^.RCV_NXT);

    if isSYN then begin
        { Data offset = 6 (24 bytes), includes MSS option }
        hdr^.DataOff_Flags := switchendian16(MakeDataOffFlags(6, flags));
        { Write MSS option after 20-byte header: Kind=2, Len=4, MSS }
        opts := puint8(uint32(buffer) + sizeof(TTCPHeader));
        opts[0] := TCP_MSS_OPT_KIND;
        opts[1] := TCP_MSS_OPT_LEN;
        opts[2] := uint8(TCP_DEFAULT_MSS SHR 8);
        opts[3] := uint8(TCP_DEFAULT_MSS AND $FF);
    end else begin
        hdr^.DataOff_Flags := switchendian16(MakeDataOffFlags(5, flags));
    end;

    hdr^.Window    := switchendian16(tcb^.RCV_WND);
    hdr^.Checksum  := 0;
    hdr^.UrgentPtr := 0;

    if (payload <> nil) and (payloadLen > 0) then
        memcpy(uint32(payload), uint32(buffer) + hdrLen, payloadLen);

    { Calculate checksum }
    chk := CalculateChecksum(buffer, totalLen, @tcb^.LocalIP[0], @tcb^.RemoteIP[0]);
    hdr^.Checksum := chk;

    { Build IPv4 context }
    context := newPacketContext;
    copyIPv4(@tcb^.LocalIP[0], @context^.IP.Source[0]);
    copyIPv4(@tcb^.RemoteIP[0], @context^.IP.Destination[0]);
    context^.Protocol.L4 := TCP_PROTOCOL_ID;

    { Resolve MAC via ARP - use source MAC from NIC }
    copyMAC(ethernet.AdapterMAC(), @context^.MAC.Source[0]);
    copyMAC(@tcb^.RemoteMAC[0], @context^.MAC.Destination[0]);

    { Clear delayed ACK if we're sending (piggyback) }
    if (flags AND TCP_FLAG_ACK) <> 0 then begin
        tcb^.DelayedAckPending := false;
        tcb^.DelayedAckTimer := 0;
    end;

    { Start RTT measurement if not already measuring and this carries data/SYN }
    if (not tcb^.RTTMeasuring) and
       ((payloadLen > 0) or isSYN) then begin
        tcb^.RTTMeasuring := true;
        tcb^.RTTSeqNum := tcb^.SND_NXT + payloadLen;
        if isSYN then tcb^.RTTSeqNum := tcb^.SND_NXT + 1;
        tcb^.RTTStartTime := Counters.c32;
    end;

    { Reset keep-alive timer on any send }
    if tcb^.KeepAliveEnabled and (tcb^.State = tssEstablished) then begin
        tcb^.KeepAliveTimer := tcb^.KeepAliveIdle;
        tcb^.KeepAliveCount := 0;
    end;

    sendIPv4(buffer, totalLen, context);

    { Save retransmission buffer if this is a data or SYN/FIN segment }
    if ((flags AND (TCP_FLAG_SYN OR TCP_FLAG_FIN)) <> 0) or (payloadLen > 0) then begin
        if tcb^.RetransBuf <> nil then kfree(tcb^.RetransBuf);
        tcb^.RetransBuf := kalloc(totalLen);
        memcpy(uint32(buffer), uint32(tcb^.RetransBuf), totalLen);
        tcb^.RetransBufLen := totalLen;
        tcb^.RetransTimer := tcb^.RTO;  { Use adaptive RTO }
        tcb^.RetransCount := 0;
        tcb^.LastSendTime := Counters.c32;
    end;

    freePacketContext(context);
    kfree(buffer);
end;

procedure SendRST(localPort, remotePort : uint16; localIP, remoteIP : puint8; seqNum, ackNum : uint32);
var
    hdr     : TTCPHeader;
    buffer  : void;
    context : PPacketContext;
    chk     : uint16;
begin
    push_trace('svc.netd.tcp.SendRST');
    buffer := kalloc(sizeof(TTCPHeader));
    memset(uint32(buffer), 0, sizeof(TTCPHeader));

    hdr.SrcPort := switchendian16(localPort);
    hdr.DstPort := switchendian16(remotePort);
    hdr.SeqNum  := switchendian32(seqNum);
    hdr.AckNum  := switchendian32(ackNum);
    hdr.DataOff_Flags := switchendian16(MakeDataOffFlags(5, TCP_FLAG_RST OR TCP_FLAG_ACK));
    hdr.Window    := 0;
    hdr.Checksum  := 0;
    hdr.UrgentPtr := 0;

    memcpy(uint32(@hdr), uint32(buffer), sizeof(TTCPHeader));

    chk := CalculateChecksum(buffer, sizeof(TTCPHeader), localIP, remoteIP);
    PTCPHeader(buffer)^.Checksum := chk;

    context := newPacketContext;
    copyIPv4(localIP, @context^.IP.Source[0]);
    copyIPv4(remoteIP, @context^.IP.Destination[0]);
    context^.Protocol.L4 := TCP_PROTOCOL_ID;
    copyMAC(ethernet.AdapterMAC(), @context^.MAC.Source[0]);
    { RST has no TCB; resolve destination MAC via ARP }
    if sameSubnetIPv4(remoteIP, @ipv4Config^.Address[0], @ipv4Config^.Netmask[0]) then
        copyMAC(arpHooks.Resolve(remoteIP), @context^.MAC.Destination[0])
    else
        copyMAC(arpHooks.Resolve(@ipv4Config^.Gateway[0]), @context^.MAC.Destination[0]);

    sendIPv4(buffer, sizeof(TTCPHeader), context);
    freePacketContext(context);
    kfree(buffer);
end;

{ ============================================================================ }
{  State Machine: Process Incoming Segment                                     }
{ ============================================================================ }

procedure ProcessSegment(tcb : PTCB; hdr : PTCPHeader; payload : void; payloadLen : uint16);
var
    flags    : uint16;
    seqNum   : uint32;
    ackNum   : uint32;
    copyLen  : uint16;
    dataOff  : uint8;
    optsPtr  : puint8;
    optsLen  : uint16;
    mss      : uint16;
    rttSample: uint32;
    acked    : uint32;
    effMSS   : uint16;
begin
    push_trace('svc.netd.tcp.ProcessSegment');
    flags  := GetFlags(hdr^.DataOff_Flags);
    seqNum := switchendian32(hdr^.SeqNum);
    ackNum := switchendian32(hdr^.AckNum);
    dataOff := GetDataOffset(hdr^.DataOff_Flags);

    if (tcb^.State in [tssFinWait1, tssFinWait2]) and (payloadLen <> 0) then begin
        if seqNum = tcb^.RCV_NXT then begin
            copyLen := payloadLen;
            if copyLen > tcb^.RecvBufSize - tcb^.RecvBufLen then copyLen := tcb^.RecvBufSize - tcb^.RecvBufLen;
            if copyLen <> 0 then begin
                memcpy(uint32(payload), uint32(tcb^.RecvBuf) + tcb^.RecvBufLen, copyLen);
                inc(tcb^.RecvBufLen, copyLen);
                inc(tcb^.RCV_NXT, copyLen);
                tcb^.RCV_WND := tcb^.RecvBufSize - tcb^.RecvBufLen;
                SocketChanged(tcb^.Socket);
            end;
        end;
        SendSegment(tcb, TCP_FLAG_ACK, nil, 0);
    end;
    if (tcb^.State in [tssEstablished, tssFinWait1, tssFinWait2]) and ((flags and TCP_FLAG_FIN) <> 0) and
       (tcb^.State <> tssEstablished) then begin
        if seqNum + payloadLen <> tcb^.RCV_NXT then flags := flags and not TCP_FLAG_FIN
        else if (tcb^.Socket <> nil) and Assigned(tcb^.Socket^.OnEvent) then
            tcb^.Socket^.OnEvent(tcb^.Socket, tteDisconnected);
    end;

    { Parse options pointer }
    if dataOff > 5 then begin
        optsPtr := puint8(uint32(hdr) + sizeof(TTCPHeader));
        optsLen := (dataOff - 5) * 4;
    end else begin
        optsPtr := nil;
        optsLen := 0;
    end;

    { RST handling - applies to all states }
    if (flags AND TCP_FLAG_RST) <> 0 then begin
        tcb^.State := tssClosed;
        if (tcb^.Socket <> nil) and (tcb^.Socket^.OnEvent <> nil) then
            tcb^.Socket^.OnEvent(tcb^.Socket, tteReset);
        RemoveTCB(tcb);
        DestroySocket(tcb^.Socket);
        exit;
    end;

    case tcb^.State of
        tssSynSent: begin
            { Expecting SYN+ACK }
            if ((flags AND TCP_FLAG_SYN) <> 0) and ((flags AND TCP_FLAG_ACK) <> 0) then begin
                { Verify ACK number }
                if ackNum = tcb^.SND_NXT then begin
                    tcb^.IRS := seqNum;
                    tcb^.RCV_NXT := seqNum + 1;
                    tcb^.SND_UNA := ackNum;
                    tcb^.SND_WND := switchendian16(hdr^.Window);

                    { Parse MSS option from SYN-ACK }
                    if (optsPtr <> nil) and (optsLen > 0) then begin
                        mss := ParseMSSOption(optsPtr, optsLen);
                        if mss > 0 then
                            tcb^.RemoteMSS := mss;
                    end;

                    { RTT measurement complete }
                    if tcb^.RTTMeasuring then begin
                        rttSample := Counters.c32 - tcb^.RTTStartTime;
                        if rttSample > 0 then
                            UpdateRTT(tcb, rttSample);
                        tcb^.RTTMeasuring := false;
                    end;

                    { Initialize congestion window based on remote MSS }
                    effMSS := tcb^.RemoteMSS;
                    if effMSS > TCP_DEFAULT_MSS then effMSS := TCP_DEFAULT_MSS;
                    tcb^.CongWnd := TCP_INITIAL_CWND_SEGS * effMSS;
                    tcb^.SSThresh := 65535;

                    { Clear retransmission }
                    if tcb^.RetransBuf <> nil then begin
                        kfree(tcb^.RetransBuf);
                        tcb^.RetransBuf := nil;
                        tcb^.RetransBufLen := 0;
                    end;
                    tcb^.RetransTimer := 0;
                    tcb^.RetransCount := 0;

                    { Send ACK, transition to ESTABLISHED }
                    tcb^.State := tssEstablished;
                    SendSegment(tcb, TCP_FLAG_ACK, nil, 0);

                    { Start keep-alive timer }
                    if tcb^.KeepAliveEnabled then
                        tcb^.KeepAliveTimer := tcb^.KeepAliveIdle;

                    if (tcb^.Socket <> nil) and (tcb^.Socket^.OnEvent <> nil) then
                        tcb^.Socket^.OnEvent(tcb^.Socket, tteConnected);
                end;
            end else if (flags AND TCP_FLAG_SYN) <> 0 then begin
                { Simultaneous open: received SYN without ACK }
                tcb^.IRS := seqNum;
                tcb^.RCV_NXT := seqNum + 1;

                { Parse MSS option }
                if (optsPtr <> nil) and (optsLen > 0) then begin
                    mss := ParseMSSOption(optsPtr, optsLen);
                    if mss > 0 then
                        tcb^.RemoteMSS := mss;
                end;

                tcb^.State := tssSynReceived;
                SendSegment(tcb, TCP_FLAG_SYN OR TCP_FLAG_ACK, nil, 0);
            end;
        end;

        tssSynReceived: begin
            if (flags AND TCP_FLAG_ACK) <> 0 then begin
                if ackNum = tcb^.SND_NXT then begin
                    tcb^.SND_UNA := ackNum;
                    tcb^.SND_WND := switchendian16(hdr^.Window);

                    { RTT measurement }
                    if tcb^.RTTMeasuring then begin
                        rttSample := Counters.c32 - tcb^.RTTStartTime;
                        if rttSample > 0 then
                            UpdateRTT(tcb, rttSample);
                        tcb^.RTTMeasuring := false;
                    end;

                    if tcb^.RetransBuf <> nil then begin
                        kfree(tcb^.RetransBuf);
                        tcb^.RetransBuf := nil;
                        tcb^.RetransBufLen := 0;
                    end;
                    tcb^.RetransTimer := 0;
                    tcb^.RetransCount := 0;

                    tcb^.State := tssEstablished;

                    { Start keep-alive }
                    if tcb^.KeepAliveEnabled then
                        tcb^.KeepAliveTimer := tcb^.KeepAliveIdle;

                    if (tcb^.Socket <> nil) and (tcb^.Socket^.OnEvent <> nil) then
                        tcb^.Socket^.OnEvent(tcb^.Socket, tteConnected);
                end;
            end;
        end;

        tssEstablished: begin
            { Process ACK }
            if (flags AND TCP_FLAG_ACK) <> 0 then begin
                if (ackNum > tcb^.SND_UNA) and (ackNum <= tcb^.SND_NXT) then begin
                    acked := ackNum - tcb^.SND_UNA;
                    tcb^.SND_UNA := ackNum;
                    tcb^.SND_WND := switchendian16(hdr^.Window);

                    { RTT measurement: complete if ACK covers timed segment }
                    if tcb^.RTTMeasuring and (ackNum >= tcb^.RTTSeqNum) then begin
                        rttSample := Counters.c32 - tcb^.RTTStartTime;
                        if rttSample > 0 then
                            UpdateRTT(tcb, rttSample);
                        tcb^.RTTMeasuring := false;
                    end;

                    { Congestion control: advance window }
                    effMSS := tcb^.RemoteMSS;
                    if effMSS > TCP_DEFAULT_MSS then effMSS := TCP_DEFAULT_MSS;
                    if tcb^.CongWnd < tcb^.SSThresh then begin
                        { Slow start: increase by MSS for each ACK }
                        tcb^.CongWnd := tcb^.CongWnd + effMSS;
                    end else begin
                        { Congestion avoidance: increase by MSS*MSS/CongWnd }
                        if tcb^.CongWnd > 0 then
                            tcb^.CongWnd := tcb^.CongWnd + (uint32(effMSS) * uint32(effMSS)) div tcb^.CongWnd;
                    end;

                    { Clear zero-window probe state if window opened }
                    if tcb^.SND_WND > 0 then begin
                        tcb^.ZWPTimer := 0;
                        tcb^.ZWPCount := 0;
                    end;

                    { If all data acknowledged, clear retransmission }
                    if tcb^.SND_UNA = tcb^.SND_NXT then begin
                        if tcb^.RetransBuf <> nil then begin
                            kfree(tcb^.RetransBuf);
                            tcb^.RetransBuf := nil;
                            tcb^.RetransBufLen := 0;
                        end;
                        tcb^.RetransTimer := 0;
                        tcb^.RetransCount := 0;
                    end;

                    { Nagle: if we have buffered data and ACK arrived, flush }
                    if tcb^.NagleEnabled and (tcb^.SendBufLen > 0) and
                       (tcb^.SND_UNA = tcb^.SND_NXT) then begin
                        { All previous data ACKed - send buffered data }
                        effMSS := tcb^.RemoteMSS;
                        if effMSS > TCP_DEFAULT_MSS then effMSS := TCP_DEFAULT_MSS;
                        copyLen := tcb^.SendBufLen;
                        if copyLen > effMSS then copyLen := effMSS;
                        if (tcb^.SND_WND > 0) and (copyLen > tcb^.SND_WND) then
                            copyLen := tcb^.SND_WND;
                        SendSegment(tcb, TCP_FLAG_ACK OR TCP_FLAG_PSH, tcb^.SendBuf, copyLen);
                        tcb^.SND_NXT := tcb^.SND_NXT + copyLen;
                        { Shift remaining data in send buffer }
                        if copyLen < tcb^.SendBufLen then begin
                            memcpy(uint32(tcb^.SendBuf) + copyLen,
                                   uint32(tcb^.SendBuf),
                                   tcb^.SendBufLen - copyLen);
                        end;
                        tcb^.SendBufLen := tcb^.SendBufLen - copyLen;
                    end;

                    { Reset keep-alive on activity }
                    if tcb^.KeepAliveEnabled then begin
                        tcb^.KeepAliveTimer := tcb^.KeepAliveIdle;
                        tcb^.KeepAliveCount := 0;
                    end;
                end;
            end;

            { Process incoming data }
            if payloadLen > 0 then begin
                if seqNum = tcb^.RCV_NXT then begin
                    { In-order data }
                    copyLen := payloadLen;
                    if copyLen > (tcb^.RecvBufSize - tcb^.RecvBufLen) then
                        copyLen := tcb^.RecvBufSize - tcb^.RecvBufLen;

                    if copyLen > 0 then begin
                        memcpy(uint32(payload), uint32(tcb^.RecvBuf) + tcb^.RecvBufLen, copyLen);
                        tcb^.RecvBufLen := tcb^.RecvBufLen + copyLen;
                        tcb^.RCV_NXT := tcb^.RCV_NXT + copyLen;
                        tcb^.RCV_WND := tcb^.RecvBufSize - tcb^.RecvBufLen;
                    end;

                    { Flush any OOO segments that are now contiguous }
                    FlushOOOSegments(tcb);

                    { Delayed ACK: schedule ACK instead of sending immediately }
                    if tcb^.DelayedAckPending then begin
                        { Second segment arrived before ACK - send immediately }
                        tcb^.DelayedAckPending := false;
                        tcb^.DelayedAckTimer := 0;
                        SendSegment(tcb, TCP_FLAG_ACK, nil, 0);
                    end else begin
                        tcb^.DelayedAckPending := true;
                        tcb^.DelayedAckTimer := TCP_DELAYED_ACK_TICKS;
                    end;

                    { Deliver to user callback }
                    if (tcb^.Socket <> nil) and (tcb^.Socket^.OnReceive <> nil) then begin
                        tcb^.Socket^.OnReceive(tcb^.Socket, tcb^.RecvBuf, tcb^.RecvBufLen);
                        tcb^.RecvBufLen := 0;
                        tcb^.RCV_WND := tcb^.RecvBufSize;
                    end;
                    SocketChanged(tcb^.Socket);

                    { Reset keep-alive on data received }
                    if tcb^.KeepAliveEnabled then begin
                        tcb^.KeepAliveTimer := tcb^.KeepAliveIdle;
                        tcb^.KeepAliveCount := 0;
                    end;
                end else if seqNum > tcb^.RCV_NXT then begin
                    { Out-of-order segment - buffer it }
                    InsertOOOSegment(tcb, seqNum, payload, payloadLen);
                    { Send duplicate ACK (signals sender about gap) }
                    SendSegment(tcb, TCP_FLAG_ACK, nil, 0);
                end;
                { Segments with seqNum < RCV_NXT are old duplicates - ignore }
            end;

            { Process FIN }
            if ((flags and TCP_FLAG_FIN) <> 0) and (seqNum + payloadLen = tcb^.RCV_NXT) then begin
                tcb^.RCV_NXT := tcb^.RCV_NXT + 1;
                tcb^.State := tssCloseWait;
                tcb^.DelayedAckPending := false;
                tcb^.DelayedAckTimer := 0;
                SendSegment(tcb, TCP_FLAG_ACK, nil, 0);
                if (tcb^.Socket <> nil) and (tcb^.Socket^.OnEvent <> nil) then
                    tcb^.Socket^.OnEvent(tcb^.Socket, tteDisconnected);
            end;
        end;

        tssFinWait1: begin
            if (flags AND TCP_FLAG_ACK) <> 0 then begin
                if ackNum = tcb^.FIN_Seq + 1 then begin
                    { Our FIN has been ACKed }
                    if tcb^.RetransBuf <> nil then begin
                        kfree(tcb^.RetransBuf);
                        tcb^.RetransBuf := nil;
                        tcb^.RetransBufLen := 0;
                    end;
                    tcb^.RetransTimer := 0;

                    if (flags AND TCP_FLAG_FIN) <> 0 then begin
                        { Simultaneous close }
                        inc(tcb^.RCV_NXT);
                        tcb^.State := tssTimeWait;
                        tcb^.TimeWaitTimer := TCP_TIMEWAIT_TICKS;
                        SendSegment(tcb, TCP_FLAG_ACK, nil, 0);
                    end else begin
                        tcb^.State := tssFinWait2;
                    end;
                end;
            end;
            if ((flags AND TCP_FLAG_FIN) <> 0) and (tcb^.State = tssFinWait1) then begin
                { FIN received but our FIN not yet ACKed }
                inc(tcb^.RCV_NXT);
                tcb^.State := tssClosing;
                SendSegment(tcb, TCP_FLAG_ACK, nil, 0);
            end;
        end;

        tssFinWait2: begin
            if (flags AND TCP_FLAG_FIN) <> 0 then begin
                inc(tcb^.RCV_NXT);
                tcb^.State := tssTimeWait;
                tcb^.TimeWaitTimer := TCP_TIMEWAIT_TICKS;
                SendSegment(tcb, TCP_FLAG_ACK, nil, 0);
            end;
        end;

        tssClosing: begin
            if (flags AND TCP_FLAG_ACK) <> 0 then begin
                if ackNum = tcb^.FIN_Seq + 1 then begin
                    tcb^.State := tssTimeWait;
                    tcb^.TimeWaitTimer := TCP_TIMEWAIT_TICKS;
                end;
            end;
        end;

        tssLastAck: begin
            if (flags AND TCP_FLAG_ACK) <> 0 then begin
                if ackNum = tcb^.FIN_Seq + 1 then begin
                    tcb^.State := tssClosed;
                    RemoveTCB(tcb);
                    DestroySocket(tcb^.Socket);
                end;
            end;
        end;

        tssTimeWait: begin
            { If we receive a retransmitted FIN, re-ACK it }
            if (flags AND TCP_FLAG_FIN) <> 0 then begin
                SendSegment(tcb, TCP_FLAG_ACK, nil, 0);
                tcb^.TimeWaitTimer := TCP_TIMEWAIT_TICKS;
            end;
        end;

        tssListen: begin
            { Handled in ProcessPacket directly }
        end;

        tssClosed: begin
            { Ignore }
        end;
    end;
end;

{ ============================================================================ }
{  Incoming Packet Processing (called by IPv4)                                 }
{ ============================================================================ }

procedure DispatchTCPPacket(p_data : void; p_len : uint16; p_context : PPacketContext);
var
    hdr        : PTCPHeader;
    dataOff    : uint8;
    payload    : void;
    payloadLen : uint16;
    tcb        : PTCB;
    listenTcb  : PTCB;
    newTcb     : PTCB;
    localPort  : uint16;
    remotePort : uint16;
    flags      : uint16;
    seqNum     : uint32;
    optsPtr    : puint8;
    optsLen    : uint16;
    mss        : uint16;
begin
    push_trace('svc.netd.tcp.ProcessPacket');
    if p_len < sizeof(TTCPHeader) then exit;

    hdr := PTCPHeader(p_data);
    localPort  := switchendian16(hdr^.DstPort);
    remotePort := switchendian16(hdr^.SrcPort);

    dataOff := GetDataOffset(hdr^.DataOff_Flags);
    if dataOff < 5 then exit;

    payload := void(puint8(p_data) + (dataOff * 4));
    payloadLen := p_len - (dataOff * 4);

    flags := GetFlags(hdr^.DataOff_Flags);
    seqNum := switchendian32(hdr^.SeqNum);

    { Look up existing connection }
    tcb := FindTCB(localPort, remotePort, @p_context^.IP.Source[0]);
    if tcb <> nil then begin
        ProcessSegment(tcb, hdr, payload, payloadLen);
        exit;
    end;

    { Check for listening socket (passive OPEN) }
    if (flags AND TCP_FLAG_SYN) <> 0 then begin
        listenTcb := FindListenTCB(localPort);
        if listenTcb <> nil then begin
            { Phase 2: Backlog enforcement }
            if (listenTcb^.BacklogMax > 0) and
               (CountPendingForPort(localPort) >= listenTcb^.BacklogMax) then
                exit; { drop SYN - backlog full }

            { Create new TCB for incoming connection }
            newTcb := CreateTCB;
            copyIPv4(@ipv4Config^.Address[0], @newTcb^.LocalIP[0]);
            copyIPv4(@p_context^.IP.Source[0], @newTcb^.RemoteIP[0]);
            newTcb^.LocalPort := localPort;
            newTcb^.RemotePort := remotePort;
            newTcb^.IRS := seqNum;
            newTcb^.RCV_NXT := seqNum + 1;
            newTcb^.ISS := GenerateISN;
            newTcb^.SND_NXT := newTcb^.ISS;
            newTcb^.SND_UNA := newTcb^.ISS;
            newTcb^.SND_WND := switchendian16(hdr^.Window);
            newTcb^.State := tssSynReceived;

            { Copy remote MAC from incoming packet context }
            copyMAC(@p_context^.MAC.Source[0], @newTcb^.RemoteMAC[0]);

            { Parse MSS option from SYN }
            if dataOff > 5 then begin
                optsPtr := puint8(uint32(p_data) + sizeof(TTCPHeader));
                optsLen := (dataOff - 5) * 4;
                mss := ParseMSSOption(optsPtr, optsLen);
                if mss > 0 then
                    newTcb^.RemoteMSS := mss;
            end;

            { Initialize congestion window based on remote MSS }
            mss := newTcb^.RemoteMSS;
            if mss > TCP_DEFAULT_MSS then mss := TCP_DEFAULT_MSS;
            newTcb^.CongWnd := TCP_INITIAL_CWND_SEGS * mss;

            { Inherit callbacks from listen socket }
            if CreateSocket(newTcb, listenTcb^.Socket^.OnReceive, listenTcb^.Socket^.OnEvent, listenTcb^.Socket^.UserData) = nil then begin
                DestroyTCB(newTcb);
                exit;
            end;

            AddTCB(newTcb);

            { Send SYN+ACK (includes MSS option via SendSegment) }
            SendSegment(newTcb, TCP_FLAG_SYN OR TCP_FLAG_ACK, nil, 0);
            newTcb^.SND_NXT := newTcb^.SND_NXT + 1;
            exit;
        end;
    end;

    { No matching connection or listener - send RST }
    if (flags AND TCP_FLAG_RST) = 0 then begin
        if (flags AND TCP_FLAG_ACK) <> 0 then begin
            SendRST(localPort, remotePort,
                    @p_context^.IP.Destination[0], @p_context^.IP.Source[0],
                    switchendian32(hdr^.AckNum), 0);
        end else begin
            SendRST(localPort, remotePort,
                    @p_context^.IP.Destination[0], @p_context^.IP.Source[0],
                    0, seqNum + payloadLen);
        end;
    end;
end;

{ ============================================================================ }
{  Timer advancement in the scheduled network receive loop                              }
{ ============================================================================ }

procedure DecrementTimer(var timer : uint32; elapsed : uint32);
begin
    if elapsed >= timer then timer := 0
    else dec(timer, elapsed);
end;

procedure TickTCP(elapsed : uint32);
var
    i        : uint32;
    tcb      : PTCB;
    p        : void;
    context  : PPacketContext;
    count    : uint32;
    effMSS   : uint16;
begin
    if Connections = nil then exit;
    count := DL_Size(Connections);
    if count = 0 then exit;

    i := 0;
    while i < count do begin
        p := DL_Get(Connections, i);
        if p <> nil then begin
            tcb := PTCB(puint32(p)^);
            if (tcb <> nil) and tcb^.Active then begin

                { Delayed ACK timer }
                if tcb^.DelayedAckPending and (tcb^.State = tssEstablished) then begin
                    if tcb^.DelayedAckTimer > 0 then
                        DecrementTimer(tcb^.DelayedAckTimer, elapsed);
                    if tcb^.DelayedAckTimer = 0 then begin
                        tcb^.DelayedAckPending := false;
                        SendSegment(tcb, TCP_FLAG_ACK, nil, 0);
                    end;
                end;

                { Retransmission timer }
                if (tcb^.RetransTimer > 0) and (tcb^.RetransBuf <> nil) then begin
                    DecrementTimer(tcb^.RetransTimer, elapsed);
                    if tcb^.RetransTimer = 0 then begin
                        if tcb^.RetransCount < TCP_MAX_RETRANS then begin
                            { Congestion: on timeout, reduce window }
                            effMSS := tcb^.RemoteMSS;
                            if effMSS > TCP_DEFAULT_MSS then effMSS := TCP_DEFAULT_MSS;
                            tcb^.SSThresh := tcb^.CongWnd SHR 1;
                            if tcb^.SSThresh < (uint32(effMSS) * 2) then
                                tcb^.SSThresh := uint32(effMSS) * 2;
                            tcb^.CongWnd := effMSS; { reset to 1 segment }

                            { Retransmit }
                            tcb^.RetransCount := tcb^.RetransCount + 1;
                            context := newPacketContext;
                            copyIPv4(@tcb^.LocalIP[0], @context^.IP.Source[0]);
                            copyIPv4(@tcb^.RemoteIP[0], @context^.IP.Destination[0]);
                            context^.Protocol.L4 := TCP_PROTOCOL_ID;
                            copyMAC(ethernet.AdapterMAC(), @context^.MAC.Source[0]);
                            copyMAC(@tcb^.RemoteMAC[0], @context^.MAC.Destination[0]);
                            sendIPv4(tcb^.RetransBuf, tcb^.RetransBufLen, context);
                            freePacketContext(context);

                            { Invalidate RTT measurement (Karn's algorithm) }
                            tcb^.RTTMeasuring := false;

                            { Exponential backoff on RTO }
                            tcb^.RetransTimer := tcb^.RTO * (uint32(1) SHL tcb^.RetransCount);
                            if tcb^.RetransTimer > TCP_MAX_RTO then
                                tcb^.RetransTimer := TCP_MAX_RTO;
                        end else begin
                            { Max retransmissions reached - timeout }
                            tcb^.State := tssClosed;
                            if (tcb^.Socket <> nil) and (tcb^.Socket^.OnEvent <> nil) then
                                tcb^.Socket^.OnEvent(tcb^.Socket, tteTimeout);
                            RemoveTCB(tcb);
                            DestroySocket(tcb^.Socket);
                            count := DL_Size(Connections);
                            i := 0;
                            continue;
                        end;
                    end;
                end;

                { TIME_WAIT timer }
                if (tcb^.State = tssTimeWait) and (tcb^.TimeWaitTimer > 0) then begin
                    DecrementTimer(tcb^.TimeWaitTimer, elapsed);
                    if tcb^.TimeWaitTimer = 0 then begin
                        tcb^.State := tssClosed;
                        RemoveTCB(tcb);
                        DestroySocket(tcb^.Socket);
                        count := DL_Size(Connections);
                        i := 0;
                        continue;
                    end;
                end;

                { Zero-window probing }
                if (tcb^.State = tssEstablished) and (tcb^.SND_WND = 0) and
                   (tcb^.SendBufLen > 0) then begin
                    if tcb^.ZWPTimer = 0 then
                        tcb^.ZWPTimer := TCP_ZWP_INITIAL;
                    DecrementTimer(tcb^.ZWPTimer, elapsed);
                    if tcb^.ZWPTimer = 0 then begin
                        { Send 1-byte probe }
                        SendSegment(tcb, TCP_FLAG_ACK, tcb^.SendBuf, 1);
                        tcb^.ZWPCount := tcb^.ZWPCount + 1;
                        { Exponential backoff capped at max }
                        tcb^.ZWPTimer := TCP_ZWP_INITIAL * (uint32(1) SHL tcb^.ZWPCount);
                        if tcb^.ZWPTimer > TCP_ZWP_MAX then
                            tcb^.ZWPTimer := TCP_ZWP_MAX;
                    end;
                end;

                { Keep-alive timer }
                if tcb^.KeepAliveEnabled and (tcb^.State = tssEstablished) then begin
                    if tcb^.KeepAliveTimer > 0 then begin
                        DecrementTimer(tcb^.KeepAliveTimer, elapsed);
                        if tcb^.KeepAliveTimer = 0 then begin
                            if tcb^.KeepAliveCount < TCP_KEEPALIVE_PROBES then begin
                                { Send keep-alive probe: ACK with SeqNum = SND_UNA - 1 }
                                { We do this by temporarily adjusting SND_NXT }
                                tcb^.SND_NXT := tcb^.SND_UNA - 1;
                                SendSegment(tcb, TCP_FLAG_ACK, nil, 0);
                                tcb^.SND_NXT := tcb^.SND_UNA;
                                tcb^.KeepAliveCount := tcb^.KeepAliveCount + 1;
                                tcb^.KeepAliveTimer := TCP_KEEPALIVE_INTVL;
                            end else begin
                                { No response after max probes - abort }
                                tcb^.State := tssClosed;
                                if (tcb^.Socket <> nil) and (tcb^.Socket^.OnEvent <> nil) then
                                    tcb^.Socket^.OnEvent(tcb^.Socket, tteTimeout);
                                RemoveTCB(tcb);
                                DestroySocket(tcb^.Socket);
                                count := DL_Size(Connections);
                                i := 0;
                                continue;
                            end;
                        end;
                    end;
                end;

            end;
        end;
        inc(i);
    end;
end;

{ ============================================================================ }
{  Public API                                                                  }
{ ============================================================================ }

function connect(context : PTCPConnectContext; reservation : PTCPBinding) : PTCPSocket;
var
    tcb    : PTCB;
    sock   : PTCPSocket;
begin
    push_trace('svc.netd.tcp.connect');
    connect := nil;
    if context = nil then exit;
    if (context^.LocalPort <> 0) and LocalPortInUse(context^.LocalPort, reservation) then exit;

    tcb := CreateTCB;
    if tcb = nil then exit;

    { Assign local address }
    copyIPv4(@ipv4Config^.Address[0], @tcb^.LocalIP[0]);
    copyIPv4(@context^.RemoteIP[0], @tcb^.RemoteIP[0]);

    if context^.LocalPort <> 0 then
        tcb^.LocalPort := context^.LocalPort
    else
        tcb^.LocalPort := AllocEphemeralPort;

    if tcb^.LocalPort = 0 then begin
        DestroyTCB(tcb);
        exit;
    end;

    tcb^.RemotePort := context^.RemotePort;

    { Resolve destination MAC }
    if sameSubnetIPv4(@context^.RemoteIP[0], @ipv4Config^.Address[0], @ipv4Config^.Netmask[0]) then
        copyMAC(arpHooks.Resolve(@context^.RemoteIP[0]), @tcb^.RemoteMAC[0])
    else
        copyMAC(arpHooks.Resolve(@ipv4Config^.Gateway[0]), @tcb^.RemoteMAC[0]);

    { Generate ISN }
    tcb^.ISS := GenerateISN;
    tcb^.SND_NXT := tcb^.ISS;
    tcb^.SND_UNA := tcb^.ISS;

    sock := CreateSocket(tcb, context^.OnReceive, context^.OnEvent, context^.UserData);
    if sock = nil then begin
        DestroyTCB(tcb);
        exit;
    end;
    if reservation <> nil then reservation^.Socket := sock;

    { Auto-bind socket to calling process for cleanup on process death }
    if (reservation = nil) and (proc.mgr.CurrentProcess <> nil) then begin
        sock^.OwnerPID := proc.mgr.CurrentProcess^.ProcessID;
        proc.mgr.bindResource(proc.mgr.CurrentProcess, rkSocket, void(sock), @socket_cleanup);
    end;

    AddTCB(tcb);

    { Send SYN (includes MSS option via SendSegment) }
    tcb^.State := tssSynSent;
    SendSegment(tcb, TCP_FLAG_SYN, nil, 0);
    tcb^.SND_NXT := tcb^.SND_NXT + 1;

    connect := sock;
end;

function listen(context : PTCPListenContext; reservation : PTCPBinding) : PTCPSocket;
var
    tcb  : PTCB;
    sock : PTCPSocket;
begin
    push_trace('svc.netd.tcp.listen');
    listen := nil;
    if context = nil then exit;
    if LocalPortInUse(context^.LocalPort, reservation) then exit;

    tcb := CreateTCB;
    if tcb = nil then exit;

    copyIPv4(@ipv4Config^.Address[0], @tcb^.LocalIP[0]);
    memset(uint32(@tcb^.RemoteIP[0]), 0, 4);
    tcb^.LocalPort := context^.LocalPort;
    tcb^.RemotePort := 0;
    tcb^.State := tssListen;

    { Phase 2: Listen backlog }
    tcb^.BacklogMax := context^.Backlog;

    sock := CreateSocket(tcb, context^.OnReceive, context^.OnEvent, context^.UserData);
    if sock = nil then begin
        DestroyTCB(tcb);
        exit;
    end;
    if reservation <> nil then reservation^.Socket := sock;

    { Auto-bind socket to calling process for cleanup on process death }
    if (reservation = nil) and (proc.mgr.CurrentProcess <> nil) then begin
        sock^.OwnerPID := proc.mgr.CurrentProcess^.ProcessID;
        proc.mgr.bindResource(proc.mgr.CurrentProcess, rkSocket, void(sock), @socket_cleanup);
    end;

    AddTCB(tcb);

    listen := sock;
end;

function SendPartial(socket : PTCPSocket; p_data : void; p_len : uint16; var accepted : uint32) : TTCPError;
var
    tcb     : PTCB;
    sendLen : uint16;
    effWnd  : uint32;
    effMSS  : uint16;
    canSend : boolean;
    copyLen : uint16;
begin
    push_trace('svc.netd.tcp.send');
    accepted := 0;
    SendPartial := tteGenericError;
    if socket = nil then exit;
    if socket^.TCB = nil then exit;

    tcb := socket^.TCB;
    if not (tcb^.State in [tssEstablished, tssCloseWait]) then begin
        SendPartial := tteInvalidState;
        exit;
    end;

    if (p_data = nil) or (p_len = 0) then begin
        SendPartial := tteOK;
        exit;
    end;

    effMSS := tcb^.RemoteMSS;
    if effMSS > TCP_DEFAULT_MSS then effMSS := TCP_DEFAULT_MSS;

    { Effective send window = min(SND_WND, CongWnd) }
    effWnd := tcb^.SND_WND;
    if tcb^.CongWnd < effWnd then
        effWnd := tcb^.CongWnd;

    { Nagle's algorithm: if enabled and there's unACKed data and data < MSS, buffer it }
    if tcb^.NagleEnabled and (tcb^.SND_UNA < tcb^.SND_NXT) and (p_len < effMSS) then begin
        { Buffer the data in the send buffer }
        copyLen := p_len;
        if copyLen > (tcb^.SendBufSize - tcb^.SendBufLen) then
            copyLen := tcb^.SendBufSize - tcb^.SendBufLen;
        if copyLen > 0 then begin
            memcpy(uint32(p_data), uint32(tcb^.SendBuf) + tcb^.SendBufLen, copyLen);
            tcb^.SendBufLen := tcb^.SendBufLen + copyLen;
        end;
        accepted := copyLen;
        SendPartial := tteOK;
        exit;
    end;

    { Determine how much to send }
    sendLen := p_len;
    if sendLen > effMSS then
        sendLen := effMSS;
    if (effWnd > 0) and (sendLen > uint16(effWnd)) then
        sendLen := uint16(effWnd);

    { If window is zero, buffer data for later (zero-window probing will handle it) }
    if effWnd = 0 then begin
        copyLen := p_len;
        if copyLen > (tcb^.SendBufSize - tcb^.SendBufLen) then
            copyLen := tcb^.SendBufSize - tcb^.SendBufLen;
        if copyLen > 0 then begin
            memcpy(uint32(p_data), uint32(tcb^.SendBuf) + tcb^.SendBufLen, copyLen);
            tcb^.SendBufLen := tcb^.SendBufLen + copyLen;
        end;
        accepted := copyLen;
        SendPartial := tteOK;
        exit;
    end;

    SendSegment(tcb, TCP_FLAG_ACK OR TCP_FLAG_PSH, p_data, sendLen);
    tcb^.SND_NXT := tcb^.SND_NXT + sendLen;

    accepted := sendLen;
    SendPartial := tteOK;
end;

function close(socket : PTCPSocket) : TTCPError;
var
    tcb : PTCB;
begin
    push_trace('svc.netd.tcp.close');
    close := tteGenericError;
    if socket = nil then exit;
    if socket^.TCB = nil then exit;

    tcb := socket^.TCB;

    { Flush any buffered send data before closing }
    if (tcb^.State = tssEstablished) and (tcb^.SendBufLen > 0) then begin
        SendSegment(tcb, TCP_FLAG_ACK OR TCP_FLAG_PSH, tcb^.SendBuf, tcb^.SendBufLen);
        tcb^.SND_NXT := tcb^.SND_NXT + tcb^.SendBufLen;
        tcb^.SendBufLen := 0;
    end;

    case tcb^.State of
        tssEstablished: begin
            { Active close: send FIN }
            tcb^.FIN_Seq := tcb^.SND_NXT;
            SendSegment(tcb, TCP_FLAG_FIN OR TCP_FLAG_ACK, nil, 0);
            tcb^.SND_NXT := tcb^.SND_NXT + 1;
            tcb^.State := tssFinWait1;
            close := tteOK;
        end;

        tssCloseWait: begin
            { Passive close response: send our FIN }
            tcb^.FIN_Seq := tcb^.SND_NXT;
            SendSegment(tcb, TCP_FLAG_FIN OR TCP_FLAG_ACK, nil, 0);
            tcb^.SND_NXT := tcb^.SND_NXT + 1;
            tcb^.State := tssLastAck;
            close := tteOK;
        end;

        tssSynSent, tssSynReceived: begin
            tcb^.State := tssClosed;
            RemoveTCB(tcb);
            DestroySocket(socket);
            close := tteOK;
        end;

        tssClosed: begin
            close := tteOK;
        end;
    else
        close := tteConnectionClosing;
    end;
end;

function abort_connection(socket : PTCPSocket) : TTCPError;
var
    tcb : PTCB;
begin
    push_trace('svc.netd.tcp.abort_connection');
    abort_connection := tteGenericError;
    if socket = nil then exit;
    if socket^.TCB = nil then exit;

    tcb := socket^.TCB;
    if not (tcb^.State in [tssClosed, tssListen]) then begin
        SendRST(tcb^.LocalPort, tcb^.RemotePort,
                @tcb^.LocalIP[0], @tcb^.RemoteIP[0],
                tcb^.SND_NXT, tcb^.RCV_NXT);
    end;

    tcb^.State := tssClosed;
    RemoveTCB(tcb);
    DestroySocket(socket);
    abort_connection := tteOK;
end;

function FindBinding(port : uint16; id : uint32) : PTCPBinding;
var
    node : PTCPBinding;
begin
    node := bindings;
    while node <> nil do begin
        if (node^.Port = port) and (node^.ID = id) then exit(node);
        node := node^.Next;
    end;
    FindBinding := nil;
end;

function LocalPortInUse(port : uint16; reservation : PTCPBinding) : Boolean;
var
    node : PTCPBinding;
    index : sint32;
    tcb : PTCB;
begin
    node := FindBinding(port, 0);
    if (node <> nil) and (node <> reservation) then exit(true);
    if Connections <> nil then
        for index := 0 to sint32(DL_Size(Connections)) - 1 do begin
            tcb := PTCB(PUInt32(DL_Get(Connections, index))^);
            if tcb^.Active and (tcb^.LocalPort = port) then exit(true);
        end;
    LocalPortInUse := false;
end;

procedure SignalBinding(node : PTCPBinding);
begin
    inc(node^.Revision);
    NotifyChange(node);
end;

function SocketBinding(socket : PTCPSocket) : PTCPBinding;
begin
    if (socket = nil) or (Pointer(socket^.OnEvent) <> Pointer(@SocketEvent)) then exit(nil);
    SocketBinding := PTCPBinding(socket^.UserData);
end;

procedure SocketChanged(socket : PTCPSocket);
var
    node : PTCPBinding;
begin
    node := SocketBinding(socket);
    if node <> nil then SignalBinding(node);
end;

procedure SocketEvent(socket : PTCPSocket; event : TTCPEvent);
var
    node : PTCPBinding;
begin
    node := SocketBinding(socket);
    if node = nil then exit;
    if node^.Listener then begin
        if (event in [tteReset, tteTimeout]) and (node^.ErrorCount < TCP_ERROR_DEPTH) then begin
            node^.Errors[(node^.ErrorHead + node^.ErrorCount) mod TCP_ERROR_DEPTH] := event;
            inc(node^.ErrorCount);
        end;
    end else case event of
        tteConnected: node^.Connected := true;
        tteDisconnected: node^.PeerFIN := true;
        tteReset, tteTimeout: node^.Failed := true;
    end;
    SignalBinding(node);
end;

procedure SocketDestroyed(socket : PTCPSocket);
var
    node : PTCPBinding;
begin
    node := SocketBinding(socket);
    if (node <> nil) and (node^.Socket = socket) then begin
        node^.Socket := nil;
        node^.PeerFIN := true;
        SignalBinding(node);
    end;
end;

procedure RemoveBinding(node : PTCPBinding);
var
    link : ^PTCPBinding;
begin
    link := @bindings;
    while link^ <> node do link := @link^^.Next;
    link^ := node^.Next;
    if node^.References = 0 then kfree(void(node));
end;

procedure ReleaseTCP(handle : void);
var
    flags : uint32;
    node, parent : PTCPBinding;
    tcb : PTCB;
    index : sint32;
    socket : PTCPSocket;
begin
    flags := LockTCP;
    node := PTCPBinding(handle);
    node^.Closed := true;
    SignalBinding(node);
    if node^.Listener then
        for index := sint32(DL_Size(Connections)) - 1 downto 0 do begin
            tcb := PTCB(PUInt32(DL_Get(Connections, index))^);
            if (tcb^.Socket <> node^.Socket) and (SocketBinding(tcb^.Socket) = node) then
                abort_connection(tcb^.Socket);
        end;
    socket := node^.Socket;
    if socket <> nil then begin
        node^.Socket := nil;
        socket^.UserData := nil;
        if node^.Graceful and not node^.Listener then close(socket)
        else abort_connection(socket);
    end;
    parent := node^.Parent;
    if node^.Children = 0 then RemoveBinding(node);
    if parent <> nil then begin
        dec(parent^.Children);
        if parent^.Closed and (parent^.Children = 0) then RemoveBinding(parent);
    end;
    UnlockTCP(flags);
end;

function NewBinding(port : uint16; parent : PTCPBinding) : PTCPBinding;
var
    node : PTCPBinding;
begin
    NewBinding := nil;
    if (CurrentProcess = nil) or (CurrentProcess^.Resources = nil) then exit;
    node := PTCPBinding(kalloc(SizeOf(TTCPBinding)));
    if node = nil then exit;
    memset(uint32(node), 0, SizeOf(TTCPBinding));
    node^.Port := port;
    node^.Owner := CurrentProcess;
    node^.Parent := parent;
    if parent <> nil then begin
        inc(parent^.NextID);
        node^.ID := parent^.NextID;
        inc(parent^.Children);
    end;
    bindResource(node^.Owner, rkCustom, void(node), @ReleaseTCP);
    node^.Next := bindings;
    bindings := node;
    NewBinding := node;
end;

function ReadNumber(var cursor : PChar; limit : uint32; var value : uint32) : Boolean;
var
    digit : uint32;
begin
    if not (cursor^ in ['0'..'9']) then exit(false);
    value := 0;
    while cursor^ in ['0'..'9'] do begin
        digit := Ord(cursor^) - Ord('0');
        if (value > limit div 10) or ((value = limit div 10) and (digit > limit mod 10)) then exit(false);
        value := value * 10 + digit;
        inc(cursor);
    end;
    ReadNumber := true;
end;

function RelativePath(path : PChar) : PChar;
begin
    if path = nil then exit('');
    while path^ = '/' do inc(path);
    RelativePath := path;
end;

function DecodePath(path : PChar; var node : PTCPBinding; var children : Boolean) : Boolean;
var
    port, id : uint32;
    prefix : PChar;
begin
    node := nil;
    children := false;
    path := RelativePath(path);
    if path^ = #0 then exit(true);
    if not ReadNumber(path, High(uint16), port) or (port = 0) then exit(false);
    node := FindBinding(port, 0);
    if node = nil then exit(false);
    if path^ = '/' then inc(path);
    if path^ = #0 then exit(true);
    prefix := 'connections';
    while (prefix^ <> #0) and (path^ = prefix^) do begin
        inc(path);
        inc(prefix);
    end;
    if (prefix^ <> #0) or not node^.Listener then exit(false);
    if path^ = '/' then inc(path)
    else if path^ <> #0 then exit(false);
    if path^ = #0 then begin
        children := true;
        exit(true);
    end;
    if not ReadNumber(path, High(uint32), id) or (id = 0) then exit(false);
    if path^ = '/' then inc(path);
    node := FindBinding(port, id);
    DecodePath := (path^ = #0) and (node <> nil) and not node^.Closed;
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

procedure AddNumberEntry(list : PLinkedListBase; value : uint32);
var
    name : PChar;
begin
    name := intToString(value);
    AddEntry(list, name, directoryEntry);
    kfree(void(name));
end;

function ListTCPUnlocked(volume : PStorage_Volume; path : PChar; status : PUInt32) : PLinkedListBase;
var
    directory, node : PTCPBinding;
    children : Boolean;
    list : PLinkedListBase;
begin
    if status <> nil then status^ := Ord(eDirectoryDoesNotExist);
    if not DecodePath(path, directory, children) then exit(nil);
    list := LL_New(SizeOf(TDirectory_Entry));
    if list = nil then begin
        if status <> nil then status^ := Ord(eOutOfMemory);
        exit(nil);
    end;
    if (directory = nil) or children then begin
        if directory = nil then AddEntry(list, 'bind', fileEntry);
        node := bindings;
        while node <> nil do begin
            if node^.Parent = directory then begin
                if node^.ID = 0 then AddNumberEntry(list, node^.Port)
                else AddNumberEntry(list, node^.ID);
            end;
            node := node^.Next;
        end;
    end else if directory^.Listener then begin
        AddEntry(list, 'connections', directoryEntry);
        if not directory^.Closed then begin
            AddEntry(list, 'accept', fileEntry);
            AddEntry(list, 'error', fileEntry);
            AddEntry(list, 'status', fileEntry);
        end;
    end else begin
        AddEntry(list, 'status', fileEntry);
        if (directory^.ID = 0) and (directory^.Socket = nil) and not directory^.Connected and not directory^.Failed then
            AddEntry(list, 'connect', fileEntry);
        if directory^.Connected then begin
            AddEntry(list, 'rx', fileEntry);
            AddEntry(list, 'tx', fileEntry);
            AddEntry(list, 'shutdown', fileEntry);
        end;
    end;
    if status <> nil then status^ := Ord(eNone);
    ListTCPUnlocked := list;
end;

function OpenTCPUnlocked(volume : PStorage_Volume; directory, name : PChar;
                 allowCreate : Boolean; var size : uint32) : Pointer;
var
    node : PTCPBinding;
    children : Boolean;
    fileContext : PTCPFile;
    kind : TTCPFileKind;
begin
    if not DecodePath(directory, node, children) or children then exit(nil);
    size := 0;
    if node = nil then begin
        if not stringEquals(name, 'bind') then exit(nil);
        kind := tfBind;
        size := 29;
    end else begin
        if node^.Closed then exit(nil);
        if stringEquals(name, 'status') then begin
            kind := tfStatus;
            size := 16;
        end else begin
            if node^.Owner <> CurrentProcess then exit(nil);
            if node^.Listener then begin
                if stringEquals(name, 'accept') then begin
                    kind := tfAccept;
                    size := TCP_PATH_LIMIT;
                end else if stringEquals(name, 'error') then begin
                    kind := tfError;
                    size := 8;
                end else exit(nil);
            end else if stringEquals(name, 'connect') and (node^.ID = 0) and not node^.Connected and not node^.Failed then
                kind := tfConnect
            else if node^.Connected then begin
                if stringEquals(name, 'rx') then begin
                    kind := tfRX;
                    size := TCP_DEFAULT_WINDOW;
                end else if stringEquals(name, 'tx') then kind := tfTX
                else if stringEquals(name, 'shutdown') then kind := tfShutdown
                else exit(nil);
            end else exit(nil);
        end;
    end;
    fileContext := PTCPFile(kalloc(SizeOf(TTCPFile)));
    if fileContext = nil then exit(nil);
    memset(uint32(fileContext), 0, SizeOf(TTCPFile));
    fileContext^.Kind := kind;
    fileContext^.Binding := node;
    if node <> nil then begin
        inc(node^.References);
        if kind <> tfStatus then inc(node^.OwningHandles);
    end;
    OpenTCPUnlocked := fileContext;
end;

function ListTCP(volume : PStorage_Volume; path : PChar; status : PUInt32) : PLinkedListBase;
var
    flags : uint32;
begin
    flags := LockTCP;
    ListTCP := ListTCPUnlocked(volume, path, status);
    UnlockTCP(flags);
end;

function OpenTCP(volume : PStorage_Volume; directory, name : PChar;
                 allowCreate : Boolean; var size : uint32) : Pointer;
var
    flags : uint32;
begin
    flags := LockTCP;
    OpenTCP := OpenTCPUnlocked(volume, directory, name, allowCreate, size);
    UnlockTCP(flags);
end;

procedure DropTCPReference(node : PTCPBinding; owning : Boolean);
begin
    if node = nil then exit;
    dec(node^.References);
    if owning then dec(node^.OwningHandles);
    if node^.Closed then begin
        if (node^.References = 0) and (node^.Children = 0) then kfree(void(node));
    end else if node^.OwningHandles = 0 then begin
        node^.Graceful := (CurrentProcess = node^.Owner) and (node^.Owner^.PendingMsg <> smKill);
        unbindResource(node^.Owner, void(node));
    end;
end;

procedure CloseTCP(context : Pointer);
var
    fileContext : PTCPFile;
    flags : uint32;
begin
    fileContext := PTCPFile(context);
    flags := LockTCP;
    DropTCPReference(fileContext^.Accepted, true);
    DropTCPReference(fileContext^.Binding, fileContext^.Kind <> tfStatus);
    UnlockTCP(flags);
    kfree(void(context));
end;

procedure DeleteTCP(volume : PStorage_Volume; path : PChar; status : PUInt32);
var
    flags : uint32;
    node : PTCPBinding;
    children : Boolean;
    error : TError;
begin
    error := eDirectoryDoesNotExist;
    flags := LockTCP;
    if DecodePath(path, node, children) and (node <> nil) and not node^.Closed and not children then begin
        if node^.Owner <> CurrentProcess then error := ePermissionDenied
        else begin
            node^.Graceful := true;
            unbindResource(node^.Owner, void(node));
            error := eNone;
        end;
    end;
    UnlockTCP(flags);
    if status <> nil then status^ := Ord(error);
end;

function ReserveTCP(requested, backlog : uint32; fileContext : PTCPFile) : TError;
var
    candidate : uint32;
    node : PTCPBinding;
    configuration : TTCPListenContext;
begin
    if (CurrentProcess = nil) or (CurrentProcess^.Resources = nil) then exit(ePermissionDenied);
    candidate := requested;
    if candidate = 0 then begin
        if ephemeralLow = 0 then exit(eDeviceNotReady);
        candidate := ephemeralLow;
        while (candidate <= ephemeralHigh) and LocalPortInUse(candidate, nil) do inc(candidate);
        if candidate > ephemeralHigh then exit(eDirectoryFull);
    end;
    if candidate > High(uint16) then exit(eDirectoryFull);
    if LocalPortInUse(candidate, nil) then exit(eAlreadyExists);
    node := NewBinding(candidate, nil);
    if node = nil then exit(eOutOfMemory);
    if requested <> 0 then begin
        node^.Listener := true;
        memset(uint32(@configuration), 0, SizeOf(configuration));
        configuration.LocalPort := candidate;
        configuration.Backlog := backlog;
        configuration.OnEvent := @SocketEvent;
        configuration.UserData := void(node);
        if listen(@configuration, node) = nil then begin
            unbindResource(node^.Owner, void(node));
            exit(eDeviceNotReady);
        end;
    end;
    fileContext^.Port := candidate;
    fileContext^.Binding := node;
    node^.References := 1;
    node^.OwningHandles := 1;
    ReserveTCP := eNone;
end;

function CopyAction(buffer : PUInt8; length : uint32; text : PChar; capacity : uint32) : Boolean;
var
    index : uint32;
begin
    if (length = 0) or (length >= capacity) then exit(false);
    for index := 0 to length - 1 do begin
        if PChar(buffer)[index] = #0 then exit(false);
        text[index] := PChar(buffer)[index];
    end;
    while (length > 0) and (text[length - 1] in [' ', #9, #10, #13]) do dec(length);
    text[length] := #0;
    CopyAction := length <> 0;
end;

function WriteBinding(fileContext : PTCPFile; buffer : PUInt8; length : uint32) : TError;
var
    text : array[0..31] of Char;
    cursor : PChar;
    port, backlog : uint32;
begin
    if fileContext^.Port <> 0 then exit(eAlreadyExists);
    fileContext^.WriteFirst := true;
    fileContext^.WriteStatus := eInvalidArgument;
    if not CopyAction(buffer, length, @text[0], SizeOf(text)) then exit(eInvalidArgument);
    cursor := @text[0];
    if not ReadNumber(cursor, High(uint16), port) or (port = 0) then exit(eInvalidArgument);
    backlog := defaultBacklog;
    if (cursor^ <> #0) and not (cursor^ in [' ', #9]) then exit(eInvalidArgument);
    while cursor^ in [' ', #9] do inc(cursor);
    if (cursor^ <> #0) and not ReadNumber(cursor, High(uint8), backlog) then exit(eInvalidArgument);
    if (backlog = 0) or (cursor^ <> #0) then exit(eInvalidArgument);
    fileContext^.WriteStatus := ReserveTCP(port, backlog, fileContext);
    WriteBinding := fileContext^.WriteStatus;
end;

procedure AppendText(var cursor : PChar; value : PChar);
begin
    while value^ <> #0 do begin
        cursor^ := value^;
        inc(cursor);
        inc(value);
    end;
end;

procedure AppendNumber(var cursor : PChar; value : uint32);
var
    digits : array[0..9] of Char;
    index : sint32;
begin
    index := 0;
    repeat
        digits[index] := Char(Ord('0') + (value mod 10));
        value := value div 10;
        inc(index);
    until value = 0;
    for index := index - 1 downto 0 do begin
        cursor^ := digits[index];
        inc(cursor);
    end;
end;

function WritePath(port : uint16; id : uint32; buffer : PUInt8) : uint32;
var
    cursor : PChar;
begin
    cursor := PChar(buffer);
    AppendText(cursor, '/dev/net/protocol/tcp/');
    AppendNumber(cursor, port);
    if id <> 0 then begin
        AppendText(cursor, '/connections/');
        AppendNumber(cursor, id);
    end;
    AppendText(cursor, '/');
    cursor^ := #10;
    WritePath := uint32(cursor) - uint32(buffer) + 1;
end;

function ReadBindPath(fileContext : PTCPFile; buffer : PUInt8;
                      length : uint32; var count : uint32) : TError;
var
    error : TError;
begin
    if fileContext^.WriteFirst and (fileContext^.WriteStatus <> eNone) then exit(fileContext^.WriteStatus);
    if (fileContext^.Binding <> nil) and fileContext^.Binding^.Closed then exit(eFileDoesNotExist);
    if length < 29 then exit(eInvalidArgument);
    if fileContext^.Port = 0 then begin
        error := ReserveTCP(0, 0, fileContext);
        if error <> eNone then exit(error);
    end;
    count := WritePath(fileContext^.Port, 0, buffer);
    ReadBindPath := eNone;
end;

function AcceptTCP(fileContext : PTCPFile; buffer : PUInt8;
                   length : uint32; var count : uint32) : TError;
var
    socket : PTCPSocket;
    child, listener : PTCPBinding;
begin
    if length < TCP_PATH_LIMIT then exit(eInvalidArgument);
    listener := fileContext^.Binding;
    socket := FindAcceptable(listener);
    if socket = nil then exit(eNone);
    child := NewBinding(listener^.Port, listener);
    if child = nil then exit(eOutOfMemory);
    child^.Socket := socket;
    child^.Connected := true;
    child^.PeerFIN := socket^.TCB^.State = tssCloseWait;
    socket^.UserData := void(child);
    child^.References := 1;
    child^.OwningHandles := 1;
    DropTCPReference(fileContext^.Accepted, true);
    fileContext^.Accepted := child;
    count := WritePath(child^.Port, child^.ID, buffer);
    AcceptTCP := eNone;
end;

function TCPStatus(node : PTCPBinding) : PChar;
begin
    if node^.Listener then exit('listening');
    if node^.Failed then exit('failed');
    if node^.Socket = nil then begin
        if node^.Connected then exit('closed');
        exit('idle');
    end;
    if not node^.Connected then exit('connecting');
    TCPStatus := 'connected';
end;

function ReadStream(node : PTCPBinding; buffer : PUInt8; length : uint32; var count : uint32) : TError;
var
    tcb : PTCB;
    index : uint32;
    data : PChar;
    wasFull : Boolean;
begin
    if node^.Failed then exit(eIOError);
    tcb := nil;
    if node^.Socket <> nil then tcb := node^.Socket^.TCB;
    if (tcb = nil) or (tcb^.RecvBufLen = 0) then begin
        if node^.PeerFIN then exit(eNone);
        exit(eNoFreeSlot);
    end;
    count := length;
    if count > tcb^.RecvBufLen then count := tcb^.RecvBufLen;
    if count = 0 then exit(eNone);
    wasFull := tcb^.RCV_WND = 0;
    data := PChar(tcb^.RecvBuf);
    memcpy(uint32(data), uint32(buffer), count);
    dec(tcb^.RecvBufLen, count);
    if tcb^.RecvBufLen <> 0 then
        for index := 0 to tcb^.RecvBufLen - 1 do data[index] := data[index + count];
    tcb^.RCV_WND := tcb^.RecvBufSize - tcb^.RecvBufLen;
    if wasFull then SendSegment(tcb, TCP_FLAG_ACK, nil, 0);
    ReadStream := eNone;
end;

function ReadTCPData(fileContext : PTCPFile; buffer : PUInt8;
                     offset, length : uint32; var count : uint32) : TError;
var
    node : PTCPBinding;
    line : PChar;
    size : uint32;
begin
    if fileContext^.Kind = tfBind then begin
        if offset <> 0 then exit(eInvalidArgument);
        exit(ReadBindPath(fileContext, buffer, length, count));
    end;
    node := fileContext^.Binding;
    if node^.Closed then exit(eFileDoesNotExist);
    if fileContext^.Kind <> tfStatus then begin
        if node^.Owner <> CurrentProcess then exit(ePermissionDenied);
        if offset <> 0 then exit(eInvalidArgument);
    end;
    case fileContext^.Kind of
        tfAccept: exit(AcceptTCP(fileContext, buffer, length, count));
        tfRX: exit(ReadStream(node, buffer, length, count));
        tfStatus: line := TCPStatus(node);
        tfError: begin
            if node^.ErrorCount = 0 then exit(eNone);
            if node^.Errors[node^.ErrorHead] = tteReset then line := 'reset'
            else line := 'timeout';
            if length < stringSize(line) then exit(eInvalidArgument);
            node^.ErrorHead := (node^.ErrorHead + 1) mod TCP_ERROR_DEPTH;
            dec(node^.ErrorCount);
        end;
        else exit(eWriteOnly);
    end;
    size := stringSize(line);
    if offset < size then begin
        count := size - offset;
        if count > length then count := length;
        if count <> 0 then memcpy(uint32(line) + offset, uint32(buffer), count);
    end;
    ReadTCPData := eNone;
end;

procedure ReadTCP(volume : PStorage_Volume; directory, name : PChar;
                  offset : uint32; buffer : PUInt32; length : uint32;
                  context : Pointer; bytesRead : PUInt32; callback : TIOCallback; callbackData : Pointer);
var
    error : TError;
    count, flags : uint32;
begin
    count := 0;
    flags := LockTCP;
    if buffer = nil then error := eInvalidArgument
    else error := ReadTCPData(PTCPFile(context), PUInt8(buffer), offset, length, count);
    UnlockTCP(flags);
    if bytesRead <> nil then bytesRead^ := count;
    if callback <> nil then callback(error, callbackData);
end;

function StartConnection(node : PTCPBinding; buffer : PUInt8; length : uint32) : TError;
var
    text : array[0..31] of Char;
    cursor : PChar;
    index, value : uint32;
    request : TTCPConnectContext;
    mac : PUInt8;
begin
    if node^.Socket <> nil then exit(eAlreadyExists);
    if node^.Connected or node^.Failed then exit(eDeviceNotReady);
    if not CopyAction(buffer, length, @text[0], SizeOf(text)) then exit(eInvalidArgument);
    memset(uint32(@request), 0, SizeOf(request));
    cursor := @text[0];
    for index := 0 to 3 do begin
        if not ReadNumber(cursor, 255, value) then exit(eInvalidArgument);
        request.RemoteIP[index] := value;
        if index < 3 then begin
            if cursor^ <> '.' then exit(eInvalidArgument);
            inc(cursor);
        end;
    end;
    if not (cursor^ in [' ', #9]) then exit(eInvalidArgument);
    while cursor^ in [' ', #9] do inc(cursor);
    if not ReadNumber(cursor, High(uint16), value) or (value = 0) or (cursor^ <> #0) then exit(eInvalidArgument);
    if not ipv4Config^.UP then exit(eDeviceNotReady);
    if sameSubnetIPv4(@request.RemoteIP[0], @ipv4Config^.Address[0], @ipv4Config^.Netmask[0]) then
        mac := arpHooks.Resolve(@request.RemoteIP[0])
    else mac := arpHooks.Resolve(@ipv4Config^.Gateway[0]);
    if mac = nil then exit(eDeviceNotReady);
    request.RemotePort := value;
    request.LocalPort := node^.Port;
    request.OnEvent := @SocketEvent;
    request.UserData := void(node);
    if connect(@request, node) = nil then exit(eOutOfMemory);
    SignalBinding(node);
    StartConnection := eNone;
end;

function WriteTCPData(fileContext : PTCPFile; buffer : PUInt8;
                      offset, length : uint32; var count : uint32) : TError;
var
    node : PTCPBinding;
    error : TError;
    requested : uint32;
    text : array[0..7] of Char;
begin
    if (offset <> 0) or (buffer = nil) then begin
        if (fileContext^.Kind = tfBind) and (fileContext^.Port = 0) then begin
            fileContext^.WriteFirst := true;
            fileContext^.WriteStatus := eInvalidArgument;
        end;
        exit(eInvalidArgument);
    end;
    if fileContext^.Kind = tfBind then begin
        error := WriteBinding(fileContext, buffer, length);
        if error = eNone then count := length;
        exit(error);
    end;
    node := fileContext^.Binding;
    if node^.Closed then exit(eFileDoesNotExist);
    if node^.Owner <> CurrentProcess then exit(ePermissionDenied);
    case fileContext^.Kind of
        tfConnect: error := StartConnection(node, buffer, length);
        tfTX: begin
            if (node^.Socket = nil) or node^.WriteClosed then exit(eDeviceNotReady);
            requested := length;
            if requested > High(uint16) then requested := High(uint16);
            if SendPartial(node^.Socket, void(buffer), requested, count) <> tteOK then exit(eDeviceNotReady);
            if (count = 0) and (length <> 0) then exit(eNoFreeSlot);
            exit(eNone);
        end;
        tfShutdown: begin
            if not CopyAction(buffer, length, @text[0], SizeOf(text)) or not stringEquals(@text[0], 'write') then
                exit(eInvalidArgument);
            if node^.Socket = nil then exit(eDeviceNotReady);
            if not node^.WriteClosed then begin
                if close(node^.Socket) <> tteOK then exit(eDeviceNotReady);
                node^.WriteClosed := true;
                SignalBinding(node);
            end;
            error := eNone;
        end;
        else exit(eReadOnly);
    end;
    if error = eNone then count := length;
    WriteTCPData := error;
end;

procedure WriteTCP(volume : PStorage_Volume; directory, name : PChar;
                   offset : uint32; buffer : PUInt32; length : uint32;
                   context : Pointer; bytesWritten : PUInt32; callback : TIOCallback; callbackData : Pointer);
var
    error : TError;
    count, flags : uint32;
begin
    count := 0;
    flags := LockTCP;
    error := WriteTCPData(PTCPFile(context), PUInt8(buffer), offset, length, count);
    UnlockTCP(flags);
    if bytesWritten <> nil then bytesWritten^ := count;
    if callback <> nil then callback(error, callbackData);
end;

function QueryTCP(volume : PStorage_Volume; directory : Boolean; context : Pointer;
                  scope : TChangeScope; var source : Pointer; var revision : uint64;
                  var readable : Boolean) : TError;
var
    fileContext : PTCPFile;
    node : PTCPBinding;
begin
    if directory or (scope <> csObject) or (context = nil) then exit(eNotSupported);
    fileContext := PTCPFile(context);
    node := fileContext^.Binding;
    if node = nil then exit(eNotSupported);
    if node^.Closed then exit(eFileDoesNotExist);
    source := node;
    revision := node^.Revision;
    readable := false;
    case fileContext^.Kind of
        tfAccept: readable := FindAcceptable(node) <> nil;
        tfRX: readable := node^.PeerFIN or node^.Failed or ((node^.Socket <> nil) and (node^.Socket^.TCB^.RecvBufLen <> 0));
        tfError: readable := node^.ErrorCount <> 0;
    end;
    QueryTCP := eNone;
end;

procedure ProcessPacket(data : void; length : uint16; context : PPacketContext);
var
    flags : uint32;
begin
    flags := LockTCP;
    DispatchTCPPacket(data, length, context);
    UnlockTCP(flags);
end;

procedure AdvanceTimers(elapsed : uint32);
var
    flags : uint32;
begin
    flags := LockTCP;
    TickTCP(elapsed);
    UnlockTCP(flags);
end;

procedure Init(const link : TEthernetHooks; settings : PIPv4Configuration;
               const arp : TARPHooks; const hooks : TIPv4Hooks; var runTimers : TTCPAdvanceTimers);
begin
    ethernet := link;
    ipv4Config := settings;
    arpHooks := arp;
    sendIPv4 := hooks.Send;
    runTimers := @AdvanceTimers;
    if not Registered then begin
        Connections := DL_New(sizeof(uint32));
        hooks.RegisterProtocol(TCP_PROTOCOL_ID, @ProcessPacket);
        tcpFilesystem.sName := 'tcp';
        tcpFilesystem.readDirCallback := @ListTCP;
        tcpFilesystem.deleteDirCallback := @DeleteTCP;
        tcpFilesystem.openFileModeCallback := @OpenTCP;
        tcpFilesystem.closeFileCallback := @CloseTCP;
        tcpFilesystem.readOffsetAsyncCallback := @ReadTCP;
        tcpFilesystem.writeOffsetAsyncCallback := @WriteTCP;
        tcpFilesystem.queryChangeCallback := @QueryTCP;
        tcpVolume.filesystem := @tcpFilesystem;
        tcpVolume.lifecycleFlags := STORAGE_VOLUME_FLAG_DEVICELESS;
        if mountVolume('/dev/net/protocol/tcp', @tcpVolume) <> pvRegistered then
            io.syslog.logln('netd', 'Could not mount TCP sockets.');
        Registered := true;
        io.syslog.logln('TCP', 'TCP registered.');
    end;
end;

function Shutdown : Boolean;
var
    tcb : PTCB;
begin
    asm pushf; cli end;
    Shutdown := InvalidateMountedVolume(@tcpVolume, '/dev/net/protocol/tcp');
    if Shutdown and (Connections <> nil) then begin
        while DL_Size(Connections) <> 0 do begin
            tcb := PTCB(PUInt32(DL_Get(Connections, 0))^);
            RemoveTCB(tcb);
            if tcb^.Socket <> nil then DestroySocket(tcb^.Socket)
            else DestroyTCB(tcb);
        end;
    end;
    asm popf end;
end;

procedure ConfigurePorts(lowPort, highPort : uint16; backlog : uint8);
var
    flags : uint32;
begin
    flags := LockTCP;
    ephemeralLow := lowPort;
    ephemeralHigh := highPort;
    defaultBacklog := backlog;
    UnlockTCP(flags);
end;

end.