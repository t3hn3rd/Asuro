//  Copyright 2021 Kieron Morris
//  Copyright 2026 Aaron Hance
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
	Driver->NetDev->driver.net.dev.e1000 - Intel driver.net.dev.e1000/I217/82577LM Network Card Driver.
	
	@author(Kieron Morris <kjm@kieronmorris.me>)
    @author(Aaron Hance <ah@aaronhance.me>)
}
unit driver.net.dev.e1000;

interface

uses
    debug.tracer,
    io.syslog,
    io.stdio,
    core.strings,
    arch.platform.memory,
    memory.heap,
    driver.mgr,
    driver.types,
    core.util, arch.platform.cpu,
    driver.bus.pci,
    driver.net,
    driver.net.types,
    driver.net.util,
    arch.platform.interrupts;

const
    INTEL_VEND      = $8086;
    E1000_DEV       = $100E;
    I217_DEV        = $153A;
    LM82577_DEV     = $10EA;

    REG_CTRL        = $0000;
    REG_STATUS      = $0008;
    REG_EEPROM      = $0014;
    REG_CTRL_EXT    = $0018;
    REG_IMASK       = $00D0;
    REG_RCTRL       = $0100;
    REG_RXDESCLO    = $2800;
    REG_RXDESCHI    = $2804;
    REG_RXDESCLEN   = $2808;
    REG_RXDESCHEAD  = $2810;
    REG_RXDESCTAIL  = $2818;
    
    REG_TCTRL       = $0400;
    REG_TXDESCLO    = $3800;
    REG_TXDESCHI    = $3804;
    REG_TXDESCLEN   = $3808;
    REG_TXDESCHEAD  = $3810;
    REG_TXDESCTAIL  = $3818;
    
    REG_RDTR         = $2820;      // RX Delay Timer Register
    REG_RXDCTL       = $3828;      // RX Descriptor Control
    REG_RADV         = $282C;      // RX Int. Absolute Delay Timer
    REG_RSRPD        = $2C00;      // RX Small Packet Detect Interrupt
       
    REG_TIPG         = $0410;      // Transmit Inter Packet Gap
    ECTRL_SLU        = $40;        //set link up
    
    RCTL_EN                 =       (1 SHL 1);    // Receiver Enable
    RCTL_SBP                =       (1 SHL 2);    // Store Bad Packets
    RCTL_UPE                =       (1 SHL 3);    // Unicast Promiscuous Enabled
    RCTL_MPE                =       (1 SHL 4);    // Multicast Promiscuous Enabled
    RCTL_LPE                =       (1 SHL 5);    // Long Packet Reception Enable
    RCTL_LBM_NONE           =       (0 SHL 6);    // No Loopback
    RCTL_LBM_PHY            =       (3 SHL 6);    // PHY or external SerDesc loopback
    RTCL_RDMTS_HALF         =       (0 SHL 8);    // Free Buffer Threshold is 1/2 of RDLEN
    RTCL_RDMTS_QUARTER      =       (1 SHL 8);    // Free Buffer Threshold is 1/4 of RDLEN
    RTCL_RDMTS_EIGHTH       =       (2 SHL 8);    // Free Buffer Threshold is 1/8 of RDLEN
    RCTL_MO_36              =       (0 SHL 12);   // Multicast Offset - bits 47:36
    RCTL_MO_35              =       (1 SHL 12);   // Multicast Offset - bits 46:35
    RCTL_MO_34              =       (2 SHL 12);   // Multicast Offset - bits 45:34
    RCTL_MO_32              =       (3 SHL 12);   // Multicast Offset - bits 43:32
    RCTL_BAM                =       (1 SHL 15);   // Broadcast Accept Mode
    RCTL_VFE                =       (1 SHL 18);   // VLAN Filter Enable
    RCTL_CFIEN              =       (1 SHL 19);   // Canonical Form Indicator Enable
    RCTL_CFI                =       (1 SHL 20);   // Canonical Form Indicator Bit Value
    RCTL_DPF                =       (1 SHL 22);   // Discard Pause Frames
    RCTL_PMCF               =       (1 SHL 23);   // Pass MAC Control Frames
    RCTL_SECRC              =       (1 SHL 26);   // Strip Ethernet CRC
    
    // Buffer Sizes
    RCTL_BSIZE_256          =       (3 SHL 16);
    RCTL_BSIZE_512          =       (2 SHL 16);
    RCTL_BSIZE_1024         =       (1 SHL 16);
    RCTL_BSIZE_2048         =       (0 SHL 16);
    RCTL_BSIZE_4096         =       ((3 SHL 16) OR (1 SHL 25));
    RCTL_BSIZE_8192         =       ((2 SHL 16) OR (1 SHL 25));
    RCTL_BSIZE_16384        =       ((1 SHL 16) OR (1 SHL 25));
    
    // Transmit Command
    CMD_EOP                 =       (1 SHL 0);    // End of Packet
    CMD_IFCS                =       (1 SHL 1);    // Insert FCS
    CMD_IC                  =       (1 SHL 2);    // Insert Checksum
    CMD_RS                  =       (1 SHL 3);    // Report Status
    CMD_RPS                 =       (1 SHL 4);    // Report Packet Sent
    CMD_VLE                 =       (1 SHL 6);    // VLAN Packet Enable
    CMD_IDE                 =       (1 SHL 7);    // Interrupt Delay Enable
       
    // TCTL Register
    TCTL_EN                 =       (1 SHL 1);    // Transmit Enable
    TCTL_PSP                =       (1 SHL 3);    // Pad Short Packets
    TCTL_CT_SHIFT           =       4;            // Collision Threshold
    TCTL_COLD_SHIFT         =       12;           // Collision Distance
    TCTL_SWXOFF             =       (1 SHL 22);   // Software XOFF Transmission
    TCTL_RTLC               =       (1 SHL 24);   // Re-transmit on Late Collision
    
    TSTA_DD                 =       (1 SHL 0);    // Descriptor Done
    TSTA_EC                 =       (1 SHL 1);    // Excess Collisions
    TSTA_LC                 =       (1 SHL 2);    // Late Collision
    LSTA_TU                 =       (1 SHL 3);    // Transmit Underrun

    E1000_NUM_RX_DESC       =       32;
    E1000_NUM_TX_DESC       =       8;

type
    PE1000_rx_desc = ^TE1000_rx_desc;
    TE1000_rx_desc = bitpacked record
        address  : uint64;
        length   : uint16;
        checksum : uint16;
        status   : uint8;
        errors   : uint8;
        special  : uint16;
    end;

    PE1000_tx_desc = ^TE1000_tx_desc;
    TE1000_tx_desc = bitpacked record
        address : uint64;
        length  : uint16;
        cso     : uint8;
        cmd     : uint8;
        status  : uint8;
        css     : uint8;
        special : uint16;
    end;

    TCardType = (ctUnknown, ctE1000, ctI217, ct82577LM);

procedure init();
procedure UnitTest;
function getMACAddress : puint8;
function sendPacket(p_data : void; p_len : uint16) : sint32;
function readStatus : uint32;

implementation
uses boot.mgr, test.harness;

var
    bus, slot, func : uint8;
    loaded : boolean;
    card_type : TCardType;
    mem_base: PtrUInt;
    io_base: uint16;
    eeprom_exists : boolean;
    mac: TMACAddress;
    rx_descs : array[0..E1000_NUM_RX_DESC-1] of PE1000_rx_desc;
    tx_descs : array[0..E1000_NUM_TX_DESC-1] of PE1000_tx_desc;
    rx_buffs : array[0..E1000_NUM_RX_DESC-1] of puint8;
    rx_curr  : uint16;
    tx_curr  : uint16;
    txSubmissions: array[0..E1000_NUM_TX_DESC-1] of uint32;
    dmaAllocation: void;
    dmaBase: PtrUInt;

{$ifdef UNIT_TESTS}
var
    portWrite: procedure(port: uint16; value: uint32) = @arch.platform.cpu.outl;
    portRead: function(port: uint16): uint32 = @arch.platform.cpu.inl;
{$else}
procedure portWrite(port: uint16; value: uint32); inline;
begin
    outl(port, value);
end;

function portRead(port: uint16): uint32; inline;
begin
    portRead := inl(port);
end;
{$endif}

procedure writeCommand(offset: uint16; value: uint32);
var flags: PtrUInt;
begin
    if mem_base <> 0 then PUInt32(mem_base + offset)^ := value
    else begin
        flags := arch.platform.cpu.lock;
        portWrite(io_base, offset);
        portWrite(io_base + 4, value);
        arch.platform.cpu.unlock(flags);
    end;
end;

function readCommand(offset: uint16): uint32;
var flags: PtrUInt;
begin
    if mem_base <> 0 then readCommand := PUInt32(mem_base + offset)^
    else begin
        flags := arch.platform.cpu.lock;
        portWrite(io_base, offset);
        readCommand := portRead(io_base + 4);
        arch.platform.cpu.unlock(flags);
    end;
end;

function readReceiveAddress(var address: TMACAddress): boolean;
var low, high: uint32;
begin
    low := readCommand($5400);
    high := readCommand($5404) and $FFFF;
    address[0] := uint8(low);
    address[1] := uint8(low shr 8);
    address[2] := uint8(low shr 16);
    address[3] := uint8(low shr 24);
    address[4] := uint8(high);
    address[5] := uint8(high shr 8);
    readReceiveAddress := low <> 0;
end;

function readStatus : uint32;
begin
    readStatus:= readCommand(REG_STATUS);
end;

function detectEEPROM() : boolean;
var
    val, i : uint32;

begin
    val:= 0;
    writeCommand(REG_EEPROM, $1);
    for i:=0 to 1000 do begin
        if eeprom_exists then break;
        val:= readCommand(REG_EEPROM);
        if (val and $10) > 0 then eeprom_exists:= true else eeprom_exists:= false;
    end;
    detectEEPROM:= eeprom_exists;
end;

function EEPROMRead( address : uint8 ) : uint32;
var
    value, mask: uint32;
begin
    if eeprom_exists then begin
        writeCommand(REG_EEPROM, 1 or (uint32(address) shl 8));
        mask := 1 shl 4;
    end else begin
        writeCommand(REG_EEPROM, 1 or (uint32(address) shl 2));
        mask := 1 shl 1;
    end;
    repeat
        value := readCommand(REG_EEPROM);
    until (value and mask) <> 0;
    EEPROMRead := value shr 16;
end;

function readMACAddress() : boolean;
var
    temp : uint32;
    res : boolean;

begin
    push_trace('driver.net.dev.e1000.readMACAddress');
    res:= true;
    if (eeprom_exists) then begin
        temp:= EEPROMRead(0);
        mac[0]:= temp AND $FF;
        mac[1]:= temp SHR 8;
        temp:= EEPROMRead(1);
        mac[2]:= temp AND $FF;
        mac[3]:= temp SHR 8;
        temp:= EEPROMRead(2);
        mac[4]:= temp AND $FF;
        mac[5]:= temp SHR 8;
    end else res := readReceiveAddress(mac);
    readMACAddress:= res;
end;

procedure startLink();
var
    val : uint32;

begin
    val:= readCommand(REG_CTRL);
    writeCommand(REG_CTRL, val OR ECTRL_SLU);
end;

procedure logRingAddress(labelText: pchar; address: uint64);
var i: sint32;
begin
    io.syslog.log('driver.net.dev.e1000 Driver', labelText);
    io.syslog.writestring('0x');
    for i := sizeof(PtrUInt) - 1 downto 0 do
        io.syslog.writehexpair(uint8(address shr (i * 8)));
    io.syslog.writestringln('');
end;

{ Each DMA object fits within one aligned 4 KiB page. The heap allocation
  remains owned by the loaded driver; physical pages need not be adjacent. }
procedure rxinit;
var
    physical: uint64;
    descs: PE1000_rx_desc;
    i: uint32;
begin
    descs := PE1000_rx_desc(dmaBase);
    for i := 0 to E1000_NUM_RX_DESC - 1 do begin
        rx_descs[i] := @descs[i];
        rx_buffs[i] := puint8(dmaBase + (2 + i) * 4096);
        rx_descs[i]^.address := vtop(PtrUInt(rx_buffs[i]));
        rx_descs[i]^.status := 0;
    end;
    physical := vtop(dmaBase);
    logRingAddress('RX VMem: ', dmaBase);
    logRingAddress('RX Mem: ', physical);
    writeCommand(REG_RXDESCLO, uint32(physical));
    writeCommand(REG_RXDESCHI, uint32(physical shr 32));
    writeCommand(REG_RXDESCLEN, E1000_NUM_RX_DESC * sizeof(TE1000_rx_desc));
    writeCommand(REG_RXDESCHEAD, 0);
    writeCommand(REG_RXDESCTAIL, E1000_NUM_RX_DESC - 1);
    rx_curr := 0;
    writeCommand(REG_RCTRL, RCTL_EN or RCTL_SBP or RCTL_UPE or RCTL_MPE or
        RCTL_LBM_NONE or RTCL_RDMTS_HALF or RCTL_BAM or RCTL_SECRC or RCTL_BSIZE_2048);
end;

procedure configureTransmit(model: TCardType);
begin
    writeCommand(REG_TCTRL, TCTL_EN or TCTL_PSP or
        (15 shl TCTL_CT_SHIFT) or (64 shl TCTL_COLD_SHIFT) or TCTL_RTLC);
    if model in [ct82577LM, ctI217] then begin
        writeCommand(REG_TCTRL, $3003F0FA);
        writeCommand(REG_TIPG, $0060200A);
    end;
end;

procedure txinit;
var
    physical: uint64;
    descs: PE1000_tx_desc;
    i: uint32;
begin
    descs := PE1000_tx_desc(dmaBase + 4096);
    for i := 0 to E1000_NUM_TX_DESC - 1 do begin
        tx_descs[i] := @descs[i];
        tx_descs[i]^.address := vtop(dmaBase +
            (2 + E1000_NUM_RX_DESC + i) * 4096);
        tx_descs[i]^.cmd := 0;
        tx_descs[i]^.status := TSTA_DD;
    end;
    physical := vtop(PtrUInt(descs));
    logRingAddress('TX VMem: ', PtrUInt(descs));
    logRingAddress('TX Mem: ', physical);
    writeCommand(REG_TXDESCLO, uint32(physical));
    writeCommand(REG_TXDESCHI, uint32(physical shr 32));
    writeCommand(REG_TXDESCLEN, E1000_NUM_TX_DESC * sizeof(TE1000_tx_desc));
    writeCommand(REG_TXDESCHEAD, 0);
    writeCommand(REG_TXDESCTAIL, 0);
    tx_curr := 0;
    configureTransmit(card_type);
end;
procedure enableInturrupt();
begin
    writeCommand(REG_IMASK, $1F6DC);
    writeCommand(REG_IMASK, $FF and not 4);
    readCommand($C0);
end;

procedure handleReceive();
var
    old_cur : uint16;
    got_packet : boolean;
    buf        : puint8;
    len        : uint16;
    i          : uint16;
    
begin
    while (rx_descs[rx_curr]^.status and $1) <> 0 do begin
        got_packet:= true;
        buf:= rx_buffs[rx_curr];
        len:= rx_descs[rx_curr]^.length;

        //Inject Packet into Network Stack
        if len <= 2048 then
            driver.net.recv(void(buf), len);

        rx_descs[rx_curr]^.status:= 0;
        old_cur:= rx_curr;
        rx_curr:= (rx_curr + 1) mod E1000_NUM_RX_DESC;
        writeCommand(REG_RXDESCTAIL, old_cur);
    end;
end;

procedure writeCardType();
begin
    io.syslog.log('driver.net.dev.e1000 Driver', 'Card Type: ');
    case card_type of
        ctUnknown:io.syslog.writestringln('Unknown');
        ct82577LM:io.syslog.writestringln('82577LM');
        ctE1000:io.syslog.writestringln('Generic driver.net.dev.e1000');
        ctI217:io.syslog.writestringln('I217');
    end;
end;

procedure fire();
var
    status : uint32;
    data     : uint32;

begin
    status:= readCommand($C0);
    if (status AND $04) > 0 then begin
        startLink();
    end;
    if (Status AND $10) > 0 then begin
        //Good Threshold
    end;
    if (Status AND $80) > 0 then begin
        handleReceive();
    end; 
    writeCommand(REG_IMASK, 1);
end;

procedure console_command_mac(params : PParamList; stdin_buf, stdout_buf, stderr_buf : POutBuf);
begin
    writeMACAddress(@mac[0], stdout_buf);
end;

procedure console_command_sendtest(params : PParamList; stdin_buf, stdout_buf, stderr_buf : POutBuf);
var
    TestPacket : Array[0..41] of uint8 = (  $ff, $ff, $ff, $ff, $ff, $ff, { eth dest (broadcast) }
                                            $52, $54, $00, $12, $34, $56, { eth source }
                                            $08, $06,                     { eth type }
                                            $00, $01,                     { ARP htype }
                                            $08, $00,                     { ARP ptype }
                                            $06,                          { ARP hlen }
                                            $04,                          { ARP plen }
                                            $00, $01,                     { ARP opcode: ARP_REQUEST }
                                            $52, $54, $00, $12, $34, $56, { ARP hsrc }
                                            169, 254, 13, 37,             { ARP psrc }
                                            $00, $00, $00, $00, $00, $00, { ARP hdst }
                                            192, 168, 0, 128              { ARP pdst }
                                         );

begin
    TestPacket[6]:= mac[0];
    TestPacket[7]:= mac[1];
    TestPacket[8]:= mac[2];
    TestPacket[9]:= mac[3];
    TestPacket[10]:= mac[4];
    TestPacket[11]:= mac[5];

    TestPacket[22]:= mac[0];
    TestPacket[23]:= mac[1];
    TestPacket[24]:= mac[2];
    TestPacket[25]:= mac[3];
    TestPacket[26]:= mac[4];
    TestPacket[27]:= mac[5];
    sendPacket(void(@TestPacket[0]), 42);
    io.stdio.bufWriteStrLn(stdout_buf, 'driver.net.dev.e1000 ARP Testpacket Sent.');
    pop_trace;
end;

procedure terminal_command_e1000status(Params : PParamList; stdin_buf, stdout_buf, stderr_buf : POutBuf);
    procedure writeRingAddress(labelText: pchar; address: PtrUInt);
    begin
        io.stdio.bufWriteStr(stdout_buf, labelText);
        io.stdio.bufWriteAddress(stdout_buf, address);
        io.stdio.bufWriteNewLine(stdout_buf);
    end;

begin
    io.stdio.bufWriteStr(stdout_buf, 'Card: ');
    case card_type of
        ctUnknown:io.stdio.bufWriteStrLn(stdout_buf, 'Unknown');
        ctE1000:io.stdio.bufWriteStrLn(stdout_buf, 'driver.net.dev.e1000 Generic');
        ct82577LM:io.stdio.bufWriteStrLn(stdout_buf, '82577LM');
        ctI217:io.stdio.bufWriteStrLn(stdout_buf, 'I217');
        else io.stdio.bufWriteStrLn(stdout_buf, 'UNIDENTIFIED!!!');
    end;

    io.stdio.bufWriteStr(stdout_buf, 'Status: ');
    io.stdio.bufWriteHexLn(stdout_buf, readStatus);

    io.stdio.bufWriteStr(stdout_buf, 'CTRL: ');
    io.stdio.bufWriteHexLn(stdout_buf, readCommand(REG_CTRL));

    io.stdio.bufWriteStr(stdout_buf, 'TX Curr: ');
    io.stdio.bufWriteInt(stdout_buf, tx_curr);
    io.stdio.bufWriteStr(stdout_buf, '/');
    io.stdio.bufWriteIntLn(stdout_buf, E1000_NUM_TX_DESC);

    io.stdio.bufWriteStr(stdout_buf, 'RX Curr: ');
    io.stdio.bufWriteInt(stdout_buf, rx_curr);
    io.stdio.bufWriteStr(stdout_buf, '/');
    io.stdio.bufWriteIntLn(stdout_buf, E1000_NUM_RX_DESC);

    if loaded then begin
        writeRingAddress('RX ring virtual address: ', PtrUInt(rx_descs[0]));
        writeRingAddress('TX ring virtual address: ', PtrUInt(tx_descs[0]));
    end;
end;

function load(ptr : void) : boolean;
var
    PCI_Info : PPCI_Device;
    i        : uint32;
    data     : uint32;
    iline    : uint8;

begin
    push_trace('driver.net.dev.e1000.load');
    load := false;

    io.syslog.logln('driver.net.dev.e1000 Driver', 'Load Start.');

    writeCardType();

    PCI_Info:= PPCI_Device(ptr);
    if (PCI_Info = nil) or
       not arch.platform.interrupts.supportsPCILine(PCI_Info^.interrupt_line) then begin
        io.syslog.logln('E1000', 'Missing device or unsupported PCI interrupt line.');
        exit;
    end;
    mem_base := 0;
    if (PCI_Info^.address0 and 1) = 0 then begin
        mem_base := PtrUInt(mapDevice(driver.bus.pci.memoryBAR(PCI_Info^.address0, PCI_Info^.address1), $20000));
        if mem_base = 0 then exit;
    end else begin
        data := PCI_Info^.address0 and $FFFFFFFC;
        if (data = 0) or (data > $FFF8) then exit;
        io_base := uint16(data);
    end;
    writeCommand($D8, $FFFFFFFF);
    
    bus:= PCI_Info^.bus;
    slot:= PCI_Info^.slot;
    func:= PCI_Info^.func;
    setBusMaster(PCI_Info^.bus, PCI_Info^.slot, PCI_Info^.func, true);
    eeprom_exists:= false;
    
    detectEEPROM();
    if eeprom_exists then io.syslog.logln('driver.net.dev.e1000 Driver', 'EEPROM Exists: YES.') else io.syslog.logln('driver.net.dev.e1000 Driver', 'EEPROM Exists: NO.');
    if not readMACAddress() then begin
        io.syslog.logln('driver.net.dev.e1000 Driver', 'MAC Read Failed.');
        load:= false;
    end else begin
        io.syslog.log('driver.net.dev.e1000 Driver', 'MAC Address: ');
        io.syslog.writehexpair(mac[0]); io.syslog.writestring(':');
        io.syslog.writehexpair(mac[1]); io.syslog.writestring(':');
        io.syslog.writehexpair(mac[2]); io.syslog.writestring(':');
        io.syslog.writehexpair(mac[3]); io.syslog.writestring(':');
        io.syslog.writehexpair(mac[4]); io.syslog.writestring(':');
        io.syslog.writehexpair(mac[5]); io.syslog.writestringln('');

        startLink();

        for i:=0 to $7F do begin
            writeCommand($5200 + i*4, 0);
        end; 

        dmaAllocation := kalloc((2 + E1000_NUM_RX_DESC + E1000_NUM_TX_DESC) * 4096 + 4095);
        if dmaAllocation = nil then exit;
        dmaBase := (PtrUInt(dmaAllocation) + 4095) and not PtrUInt(4095);
        rxinit();
        txinit();
        loaded := true;
        driver.net.registerNetworkCard(@sendPacket, getMACAddress());
        arch.platform.interrupts.registerIRQ(32 + PCI_Info^.interrupt_line, @fire);
        arch.platform.interrupts.routePCI(PCI_Info^.interrupt_line, 32 + PCI_Info^.interrupt_line);
        enableInturrupt();
        load:= true;   

        if load then registercommand('E1000', @terminal_command_e1000status, 'driver.net.dev.e1000 Information.');
        if load then registercommand('MAC', @console_command_mac, 'Print MAC Address.');
    end;

    io.syslog.logln('driver.net.dev.e1000 Driver', 'Load Finish.');

    pop_trace;
end;

function loadE1000(ptr : void) : boolean;
begin
    loadE1000:= false;
    if not Loaded then begin
        card_type:= ctE1000;
        loadE1000:= load(ptr);
    end;
end;

function load82577LM(ptr : void) : boolean;
begin
    load82577LM:= false;
    if not Loaded then begin
        card_type:= ct82577LM;
        load82577LM:= load(ptr);
    end;
end;

function loadI217(ptr : void) : boolean;
begin
    loadI217:= false;
    if not Loaded then begin
        card_type:= ctI217;
        loadI217:= load(ptr);
    end;
end;

procedure init();
var
    dev : TDeviceIdentifier;

begin
    push_trace('driver.net.dev.e1000.init');
    card_type:= ctUnknown;
    dev.Bus:= biPCI;
    dev.id0:= INTEL_VEND;
    dev.id1:= idANY;
    dev.id2:= idANY;
    dev.id3:= idANY;
    dev.id4:= E1000_DEV;
    dev.ex:= nil;
    driver.mgr.register_driver('driver.net.dev.e1000 Ethernet Driver', @dev, @loadE1000);
    dev.id4:= I217_DEV;
    driver.mgr.register_driver('I217 Ethernet Driver', @dev, @loadI217);
    dev.id4:= LM82577_DEV;
    driver.mgr.register_driver('82577LM Ethernet Driver', @dev, @load82577LM);
    pop_trace;
end;

function getMACAddress : puint8;
begin
    getMACAddress:= puint8(@mac[0]);
end; 

function sendPacket(p_data : void; p_len : uint16) : sint32;
var
    flags, buffer: PtrUInt;
    slot: uint16;
    descriptor: PE1000_tx_desc;
    submission, remaining: uint32;
begin
    sendPacket := 1;
    if (not loaded) or (p_data = nil) or (p_len = 0) or (p_len > 2048) then exit;
    flags := arch.platform.cpu.lock;
    slot := tx_curr;
    descriptor := tx_descs[slot];
    if (descriptor^.status and TSTA_DD) = 0 then begin
        arch.platform.cpu.unlock(flags);
        exit;
    end;
    buffer := dmaBase + (2 + E1000_NUM_RX_DESC + slot) * 4096;
    memcpy(PtrUInt(p_data), buffer, p_len);
    descriptor^.length := p_len;
    descriptor^.cmd := CMD_EOP or CMD_IFCS or CMD_RS or CMD_RPS;
    descriptor^.status := 0;
    inc(txSubmissions[slot]);
    submission := txSubmissions[slot];
    tx_curr := (slot + 1) mod E1000_NUM_TX_DESC;
    writeCommand(REG_TXDESCTAIL, tx_curr);
    arch.platform.cpu.unlock(flags);

    { Reuse also proves completion if another sender wrapped the ring while
      this caller was preempted. The NIC owns the buffer even on timeout. }
    remaining := 1000000;
    while remaining > 0 do begin
        if ((puint8(@descriptor^.status)^ and TSTA_DD) <> 0) or
           (puint32(@txSubmissions[slot])^ <> submission) then begin
            sendPacket := 0;
            exit;
        end;
        dec(remaining);
    end;
end;

{$ifdef UNIT_TESTS}
const TEST_PORT = $1230;
var testIndex, testData, testTctl, testTipg: uint32;

procedure testOut(port: uint16; value: uint32);
begin
    if port = TEST_PORT then testIndex := value
    else if port = TEST_PORT + 4 then begin
        testData := value;
        case testIndex of
            REG_TCTRL: testTctl := value;
            REG_TIPG: testTipg := value;
        end;
    end;
end;

function testIn(port: uint16): uint32;
begin
    testIn := 0;
    if port <> TEST_PORT + 4 then exit;
    case testIndex of
        $5400: testIn := $33221102;
        $5404: testIn := $80005544;
    end;
end;
{$endif}

procedure UnitTest;
{$ifdef UNIT_TESTS}
var ctx: TTestContext;
    savedBase, flags: PtrUInt;
    savedPort: uint16;
    address: TMACAddress;
{$endif}
begin
    {$ifdef UNIT_TESTS}
    test.harness.Start(@ctx, 'driver.net.dev.e1000');
    flags := arch.platform.cpu.lock;
    savedBase := mem_base;
    savedPort := io_base;
    mem_base := 0;
    io_base := TEST_PORT;
    portWrite := @testOut;
    portRead := @testIn;
    testIndex := 0;
    testData := 0;
    writeCommand(REG_TXDESCLO, $89ABCDF0);
    test.harness.Assert(@ctx, (testIndex = REG_TXDESCLO) and (testData = $89ABCDF0),
        'indexed register write sends distinct address and data');
    test.harness.Assert(@ctx, readReceiveAddress(address) and
        (address[0] = $02) and (address[1] = $11) and (address[2] = $22) and
        (address[3] = $33) and (address[4] = $44) and (address[5] = $55),
        'indexed receive address uses both MAC registers');
    testTipg := $FFFFFFFF;
    configureTransmit(ctE1000);
    test.harness.Assert(@ctx, (testTctl = (TCTL_EN or TCTL_PSP or
        (15 shl TCTL_CT_SHIFT) or (64 shl TCTL_COLD_SHIFT) or TCTL_RTLC)) and
        (testTipg = $FFFFFFFF), '82540EM keeps its default inter-packet gap');
    configureTransmit(ctI217);
    test.harness.Assert(@ctx, (testTctl = $3003F0FA) and (testTipg = $0060200A),
        'I217 transmit configuration');
    testTctl := 0;
    testTipg := 0;
    configureTransmit(ct82577LM);
    test.harness.Assert(@ctx, (testTctl = $3003F0FA) and (testTipg = $0060200A),
        '82577LM transmit configuration');
    portWrite := @arch.platform.cpu.outl;
    portRead := @arch.platform.cpu.inl;
    mem_base := savedBase;
    io_base := savedPort;
    arch.platform.cpu.unlock(flags);
    test.harness.Finish(@ctx);
    {$endif}
end;

initialization
    boot.mgr.registerBoot('driver.net.dev.e1000', @init, 'E1000 Network Card Driver', BOOT_MGR_BARRIER_DEVICE);

end.
