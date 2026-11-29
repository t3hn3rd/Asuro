//  Copyright 2026 Kieron Morris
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
    Driver->Bus->driver.bus.usb->USBTypes - Shared driver.bus.usb Types, Constants & HC Abstraction.

    @author(Aaron Hance <ah@aaronhance.me>)
    @author(Kieron Morris <kjm@kieronmorris.me>)
}
unit driver.bus.usb.types;

interface

uses
    core.util, arch.platform.cpu, arch.platform.diagnostics,
    memory.heap,
    driver.types,
    core.ds.lists,
    debug.tracer,
    io.syslog,
    core.strings;

{ ========================= Constants ========================= }

const
    { Standard Descriptor Types }
    USB_DESC_DEVICE           = $01;
    USB_DESC_CONFIGURATION    = $02;
    USB_DESC_STRING           = $03;
    USB_DESC_INTERFACE        = $04;
    USB_DESC_ENDPOINT         = $05;
    USB_DESC_DEVICE_QUALIFIER = $06;
    USB_DESC_HUB              = $29;

    { Standard Request Codes }
    USB_REQ_GET_STATUS        = $00;
    USB_REQ_CLEAR_FEATURE     = $01;
    USB_REQ_SET_FEATURE       = $03;
    USB_REQ_SET_ADDRESS       = $05;
    USB_REQ_GET_DESCRIPTOR    = $06;
    USB_REQ_SET_DESCRIPTOR    = $07;
    USB_REQ_GET_CONFIGURATION = $08;
    USB_REQ_SET_CONFIGURATION = $09;
    USB_REQ_GET_INTERFACE     = $0A;
    USB_REQ_SET_INTERFACE     = $0B;
    USB_REQ_SYNCH_FRAME       = $0C;

    { Request Type Bit Fields }
    USB_REQTYPE_DIR_OUT       = $00;
    USB_REQTYPE_DIR_IN        = $80;
    USB_REQTYPE_TYPE_STANDARD = $00;
    USB_REQTYPE_TYPE_CLASS    = $20;
    USB_REQTYPE_TYPE_VENDOR   = $40;
    USB_REQTYPE_REC_DEVICE    = $00;
    USB_REQTYPE_REC_INTERFACE = $01;
    USB_REQTYPE_REC_ENDPOINT  = $02;
    USB_REQTYPE_REC_OTHER     = $03;

    { Endpoint Direction Mask }
    USB_EP_DIR_MASK           = $80;
    USB_EP_DIR_OUT            = $00;
    USB_EP_DIR_IN             = $80;
    USB_EP_NUM_MASK           = $0F;

    { Endpoint Transfer Type Mask (bmAttributes bits 1:0) }
    USB_EP_ATTR_TRANSFER_MASK = $03;
    USB_EP_ATTR_CONTROL       = $00;
    USB_EP_ATTR_ISOCHRONOUS   = $01;
    USB_EP_ATTR_BULK          = $02;
    USB_EP_ATTR_INTERRUPT     = $03;

    { driver.bus.usb Speeds }
    USB_SPEED_LOW             = 0;   { 1.5 Mbps  }
    USB_SPEED_FULL            = 1;   { 12 Mbps   }
    USB_SPEED_HIGH            = 2;   { 480 Mbps  }
    USB_SPEED_SUPER           = 3;   { 5 Gbps    }

    { driver.bus.usb Device Class Codes }
    USB_CLASS_PER_INTERFACE   = $00;
    USB_CLASS_HID             = $03;
    USB_CLASS_MASS_STORAGE    = $08;
    USB_CLASS_HUB             = $09;
    USB_CLASS_VENDOR_SPEC     = $FF;

    { HID Subclass / Protocol }
    USB_HID_SUBCLASS_BOOT    = $01;
    USB_HID_PROTO_KEYBOARD   = $01;
    USB_HID_PROTO_MOUSE      = $02;

    { HC Types }
    USB_HC_UHCI               = 0;
    USB_HC_OHCI               = 1;
    USB_HC_EHCI               = 2;
    USB_HC_XHCI               = 3;

    { Limits }
    USB_MAX_DEVICES           = 127;
    USB_MAX_ENDPOINTS         = 32;

    { Feature Selectors }
    USB_FEATURE_ENDPOINT_HALT = $00;
    USB_FEATURE_REMOTE_WAKEUP = $01;

{ ========================= Types ========================= }

type

    { ---- Standard Descriptors ---- }

    PUSBDeviceDescriptor = ^TUSBDeviceDescriptor;
    TUSBDeviceDescriptor = packed record
        bLength            : uint8;
        bDescriptorType    : uint8;
        bcdUSB             : uint16;
        bDeviceClass       : uint8;
        bDeviceSubClass    : uint8;
        bDeviceProtocol    : uint8;
        bMaxPacketSize0    : uint8;
        idVendor           : uint16;
        idProduct          : uint16;
        bcdDevice          : uint16;
        iManufacturer      : uint8;
        iProduct           : uint8;
        iSerialNumber      : uint8;
        bNumConfigurations : uint8;
    end;

    PUSBConfigDescriptor = ^TUSBConfigDescriptor;
    TUSBConfigDescriptor = packed record
        bLength             : uint8;
        bDescriptorType     : uint8;
        wTotalLength        : uint16;
        bNumInterfaces      : uint8;
        bConfigurationValue : uint8;
        iConfiguration      : uint8;
        bmAttributes        : uint8;
        bMaxPower           : uint8;
    end;

    PUSBInterfaceDescriptor = ^TUSBInterfaceDescriptor;
    TUSBInterfaceDescriptor = packed record
        bLength            : uint8;
        bDescriptorType    : uint8;
        bInterfaceNumber   : uint8;
        bAlternateSetting  : uint8;
        bNumEndpoints      : uint8;
        bInterfaceClass    : uint8;
        bInterfaceSubClass : uint8;
        bInterfaceProtocol : uint8;
        iInterface         : uint8;
    end;

    PUSBEndpointDescriptor = ^TUSBEndpointDescriptor;
    TUSBEndpointDescriptor = packed record
        bLength          : uint8;
        bDescriptorType  : uint8;
        bEndpointAddress : uint8;
        bmAttributes     : uint8;
        wMaxPacketSize   : uint16;
        bInterval        : uint8;
    end;

    PUSBHubDescriptor = ^TUSBHubDescriptor;
    TUSBHubDescriptor = packed record
        bDescLength         : uint8;
        bDescriptorType     : uint8;
        bNbrPorts           : uint8;
        wHubCharacteristics : uint16;
        bPwrOn2PwrGood      : uint8;
        bHubContrCurrent    : uint8;
        { Variable-length DeviceRemovable + PortPwrCtrlMask follow }
    end;

    { ---- Setup Packet ---- }

    PUSBSetupPacket = ^TUSBSetupPacket;
    TUSBSetupPacket = packed record
        bmRequestType : uint8;
        bRequest      : uint8;
        wValue        : uint16;
        wIndex        : uint16;
        wLength       : uint16;
    end;

    { ---- Transfer Status ---- }

    TUSBTransferStatus = (
        tsSuccess,
        tsStall,
        tsNAK,
        tsBabble,
        tsDataBufferError,
        tsCRCError,
        tsBitStuffError,
        tsTimeout,
        tsNotStarted,
        tsInProgress
    );

    { ---- Direction & Pipe Type ---- }

    TUSBDirection = (dirOut, dirIn, dirSetup);

    TUSBPipeType = (ptControl, ptIsochronous, ptBulk, ptInterrupt);

    { ---- Endpoint State ---- }

    PUSBEndpoint = ^TUSBEndpoint;
    TUSBEndpoint = record
        Address   : uint8;      { Endpoint number (0-15) }
        Direction : TUSBDirection;
        PipeType  : TUSBPipeType;
        MaxPacket : uint16;
        Interval  : uint8;      { Polling interval (interrupt/iso) }
        Toggle    : uint8;      { Data toggle state: 0 or 1 }
    end;

    { ---- Forward Declarations ---- }

    PUSBDevice   = ^TUSBDevice;
    PPUSBDevice  = ^PUSBDevice;
    PUSBHCDriver = ^TUSBHCDriver;
    PUSBTransfer = ^TUSBTransfer;

    { ---- Disconnect Callback ---- }
    TUSBDisconnectCallback = procedure(dev : PUSBDevice);

    { ---- Transfer Request ---- }

    TUSBTransfer = record
        Device    : PUSBDevice;
        Endpoint  : PUSBEndpoint;
        Direction : TUSBDirection;
        PipeType  : TUSBPipeType;
        Buffer    : Pointer;
        BufferLen : uint32;
        ActualLen : uint32;      { Bytes actually transferred }
        {$ifdef UNIT_TESTS_COMPLEX}
        DMA32Bytes : uint32;     { Payload bytes submitted to a 32-bit DMA controller. }
        {$endif}
        Status    : TUSBTransferStatus;
        Setup     : TUSBSetupPacket; { For control transfers }
        HCPriv    : Pointer;     { HC-specific data (TD chain, etc.) }
    end;

    { ---- driver.bus.usb Device ---- }

    TUSBDevice = record
        Address      : uint8;       { Assigned driver.bus.usb address (1-127) }
        Speed        : uint8;       { USB_SPEED_* }
        MaxPacket0   : uint8;       { EP0 max packet size }
        HC           : PUSBHCDriver;
        HCPort       : uint8;       { Root hub port (or hub port) }
        ParentHub    : PUSBDevice;  { nil for root-hub-attached devices }
        ParentPort   : uint8;       { Port on parent hub }
        DevDesc      : TUSBDeviceDescriptor;
        Endpoints    : array[0..USB_MAX_ENDPOINTS-1] of TUSBEndpoint;
        NumEndpoints : uint8;
        Configured   : boolean;
        InterfaceNumber : uint8;   { First interface, alternate setting zero }
        InterfaceCount  : uint8;   { Class drivers may reject composite devices }
        fnDisconnect : TUSBDisconnectCallback; { Called before device is freed on unplug }
    end;

    { ---- HC Driver Abstraction (Function Pointer Types) ---- }

    TUSBHCReset      = function(hc : PUSBHCDriver) : boolean;
    TUSBHCStart      = function(hc : PUSBHCDriver) : boolean;
    TUSBHCStop       = procedure(hc : PUSBHCDriver);
    TUSBHCSubmit     = function(hc : PUSBHCDriver; transfer : PUSBTransfer) : boolean;
    TUSBBulkLimit = function(hc : PUSBHCDriver; ep : PUSBEndpoint; buffer : pointer; length : uint32) : uint32;
    TUSBHCPoll       = procedure(hc : PUSBHCDriver);
    TUSBHCPortReset  = function(hc : PUSBHCDriver; port : uint8) : boolean;
    TUSBHCPortStatus = function(hc : PUSBHCDriver; port : uint8) : uint32;
    { Return USB_SPEED_* after root-port reset has completed. }
    TUSBHCPortSpeed  = function(hc : PUSBHCDriver; port : uint8) : uint8;

    { ---- HC Driver Record ---- }

    TUSBHCDriver = record
        Name         : PChar;
        HCType       : uint8;       { USB_HC_UHCI / driver.bus.usb.ohci / driver.bus.usb.ehci / driver.bus.usb.xhci }
        NumPorts     : uint8;
        PCIDev       : TPCI_Device; { Owning driver.bus.pci device }
        BaseAddr     : PtrUInt;      { I/O base (driver.bus.usb.uhci) or MMIO base (driver.bus.usb.ohci/driver.bus.usb.ehci/driver.bus.usb.xhci) }
        PrivData     : Pointer;     { HC-specific state }
        Devices      : PLinkedListBase; { List of PUSBDevice attached }
        NextAddress  : uint8;       { Next available driver.bus.usb address (1-127) }
        PortChangePending : boolean; { Set by ISR when port status changes; processed in deferred context }
        HotplugArmed : boolean;     { False during boot; set true after initial scan_ports to ignore spurious RHSC }
        { Operations }
        fnReset      : TUSBHCReset;
        fnStart      : TUSBHCStart;
        fnStop       : TUSBHCStop;
        fnSubmit     : TUSBHCSubmit;
        fnBulkLimit  : TUSBBulkLimit;
        BulkWindowBytes : uint32; { Preferred DMA window, zero uses class default. }
        fnPoll       : TUSBHCPoll;
        fnPortReset  : TUSBHCPortReset;
        fnPortStatus : TUSBHCPortStatus;
        fnPortSpeed  : TUSBHCPortSpeed;
    end;

{ ========================= Utility Functions ========================= }

{ Allocate memory with specified alignment. Returns pointer to aligned block.
  The original pointer is stored just before the aligned address for freeing. }
function kalloc_aligned(size : uint32; alignment : uint32) : Pointer;

{ Free a block allocated with kalloc_aligned. }
procedure kfree_aligned(p : Pointer);

{ Build a driver.bus.usb setup packet. Returns a filled record. }
function make_setup_packet(bmRequestType, bRequest : uint8;
                           wValue, wIndex, wLength : uint16) : TUSBSetupPacket;

{ Extract endpoint number from bEndpointAddress. }
function usb_ep_number(bEndpointAddress : uint8) : uint8;

{ Returns true if endpoint direction is IN. }
function usb_ep_is_in(bEndpointAddress : uint8) : boolean;

{ Extract transfer type from bmAttributes. }
function usb_ep_transfer_type(bmAttributes : uint8) : uint8;

{ Returns the TUSBPipeType for a given bmAttributes value. }
function usb_ep_pipe_type(bmAttributes : uint8) : TUSBPipeType;

{ Returns the TUSBDirection for a given bEndpointAddress. }
function usb_ep_direction(bEndpointAddress : uint8) : TUSBDirection;

{ Initialize a TUSBHCDriver record to safe defaults. }
procedure usb_hc_init_record(hc : PUSBHCDriver);

{ Unit Tests }
procedure UnitTest;

implementation

uses
    test.harness;

{ ========================= Alignment Helpers ========================= }

function kalloc_aligned(size : uint32; alignment : uint32) : Pointer;
type
    PAllocation = ^PtrUInt;
var
    raw, aligned, overhead: PtrUInt;
begin
    kalloc_aligned := nil;
    if (size = 0) or (alignment = 0) or
       ((alignment and (alignment - 1)) <> 0) then exit;
    if alignment < sizeof(PtrUInt) then alignment := sizeof(PtrUInt);
    overhead := PtrUInt(alignment) - 1 + sizeof(PtrUInt);
    if PtrUInt(size) > High(PtrUInt) - overhead then exit;
    raw := PtrUInt(kalloc(PtrUInt(size) + overhead));
    if raw = 0 then exit;
    aligned := (raw + sizeof(PtrUInt) + alignment - 1) and
        not (PtrUInt(alignment) - 1);
    PAllocation(aligned - sizeof(PtrUInt))^ := raw;
    kalloc_aligned := pointer(aligned);
end;

procedure kfree_aligned(p : Pointer);
type
    PAllocation = ^PtrUInt;
begin
    if p <> nil then
        kfree(void(PAllocation(PtrUInt(p) - sizeof(PtrUInt))^));
end;

{ ========================= Setup Packet Builder ========================= }

function make_setup_packet(bmRequestType, bRequest : uint8;
                           wValue, wIndex, wLength : uint16) : TUSBSetupPacket;
begin
    make_setup_packet.bmRequestType := bmRequestType;
    make_setup_packet.bRequest      := bRequest;
    make_setup_packet.wValue        := wValue;
    make_setup_packet.wIndex        := wIndex;
    make_setup_packet.wLength       := wLength;
end;

{ ========================= Endpoint Helpers ========================= }

function usb_ep_number(bEndpointAddress : uint8) : uint8;
begin
    usb_ep_number := bEndpointAddress AND USB_EP_NUM_MASK;
end;

function usb_ep_is_in(bEndpointAddress : uint8) : boolean;
begin
    usb_ep_is_in := (bEndpointAddress AND USB_EP_DIR_MASK) = USB_EP_DIR_IN;
end;

function usb_ep_transfer_type(bmAttributes : uint8) : uint8;
begin
    usb_ep_transfer_type := bmAttributes AND USB_EP_ATTR_TRANSFER_MASK;
end;

function usb_ep_pipe_type(bmAttributes : uint8) : TUSBPipeType;
var
    tt : uint8;
begin
    tt := bmAttributes AND USB_EP_ATTR_TRANSFER_MASK;
    case tt of
        USB_EP_ATTR_CONTROL:     usb_ep_pipe_type := ptControl;
        USB_EP_ATTR_ISOCHRONOUS: usb_ep_pipe_type := ptIsochronous;
        USB_EP_ATTR_BULK:        usb_ep_pipe_type := ptBulk;
        USB_EP_ATTR_INTERRUPT:   usb_ep_pipe_type := ptInterrupt;
    else
        usb_ep_pipe_type := ptControl;
    end;
end;

function usb_ep_direction(bEndpointAddress : uint8) : TUSBDirection;
begin
    if (bEndpointAddress AND USB_EP_DIR_MASK) = USB_EP_DIR_IN then
        usb_ep_direction := dirIn
    else
        usb_ep_direction := dirOut;
end;

{ ========================= HC Init Helper ========================= }

procedure usb_hc_init_record(hc : PUSBHCDriver);
begin
    push_trace('driver.bus.usb.types.usb_hc_init_record');
    if hc <> nil then begin
        hc^.Name        := nil;
        hc^.HCType      := 0;
        hc^.NumPorts    := 0;
        hc^.BaseAddr    := 0;
        hc^.PrivData    := nil;
        hc^.Devices     := nil;
        hc^.NextAddress := 1;
        hc^.fnReset     := nil;
        hc^.fnStart     := nil;
        hc^.fnStop      := nil;
        hc^.fnSubmit    := nil;
        hc^.fnBulkLimit := nil;
        hc^.BulkWindowBytes := 0;
        hc^.fnPoll      := nil;
        hc^.fnPortReset := nil;
        hc^.fnPortStatus := nil;
        hc^.fnPortSpeed := nil;
    end;
    pop_trace;
end;

{ ========================= Unit Tests ========================= }

procedure UnitTest;
var
    context : TTestContext;
    p     : Pointer;
    setup : TUSBSetupPacket;
    beforeFree: SizeUInt;

begin
    test.harness.Start(@context, 'driver.bus.usb.types');

    { === Descriptor Size Constants === }
    test.harness.Assert(@context, sizeof(TUSBDeviceDescriptor) = 18, 'sizeof DeviceDescriptor=18');
    test.harness.Assert(@context, sizeof(TUSBConfigDescriptor) = 9, 'sizeof ConfigDescriptor=9');
    test.harness.Assert(@context, sizeof(TUSBInterfaceDescriptor) = 9, 'sizeof InterfaceDescriptor=9');
    test.harness.Assert(@context, sizeof(TUSBEndpointDescriptor) = 7, 'sizeof EndpointDescriptor=7');
    test.harness.Assert(@context, sizeof(TUSBSetupPacket) = 8, 'sizeof SetupPacket=8');
    test.harness.Assert(@context, sizeof(TUSBHubDescriptor) = 7, 'sizeof HubDescriptor=7');

    beforeFree := lmm_total_free;
    test.harness.Assert(@context, kalloc_aligned(0, 16) = nil, 'zero allocation rejected');
    test.harness.Assert(@context, kalloc_aligned(16, 0) = nil, 'zero alignment rejected');
    test.harness.Assert(@context, kalloc_aligned(16, 24) = nil, 'non-power-of-two alignment rejected');
    { === kalloc_aligned / kfree_aligned === }
    { 16-byte alignment }
    p := kalloc_aligned(32, 16);
    test.harness.Assert(@context, p <> nil, 'kalloc_aligned(32,16) not nil');
    test.harness.Assert(@context, (PtrUInt(p) AND $0F) = 0, 'kalloc_aligned(32,16) aligned to 16');
    kfree_aligned(p);

    { 256-byte alignment (HCCA) }
    p := kalloc_aligned(256, 256);
    test.harness.Assert(@context, p <> nil, 'kalloc_aligned(256,256) not nil');
    test.harness.Assert(@context, (PtrUInt(p) AND $FF) = 0, 'kalloc_aligned(256,256) aligned to 256');
    kfree_aligned(p);

    { 4096-byte alignment (frame list) }
    p := kalloc_aligned(4096, 4096);
    test.harness.Assert(@context, p <> nil, 'kalloc_aligned(4096,4096) not nil');
    test.harness.Assert(@context, (PtrUInt(p) AND $FFF) = 0, 'kalloc_aligned(4096,4096) aligned to 4096');
    kfree_aligned(p);

    { 32-byte alignment (qTD) }
    p := kalloc_aligned(32, 32);
    test.harness.Assert(@context, p <> nil, 'kalloc_aligned(32,32) not nil');
    test.harness.Assert(@context, (PtrUInt(p) AND $1F) = 0, 'kalloc_aligned(32,32) aligned to 32');
    kfree_aligned(p);

    { kfree_aligned(nil) should not crash }
    kfree_aligned(nil);
    test.harness.Assert(@context, true, 'kfree_aligned(nil) no crash');

    test.harness.Assert(@context, lmm_total_free = beforeFree, 'aligned allocations release native base pointers');

    { === make_setup_packet === }
    setup := make_setup_packet($80, USB_REQ_GET_DESCRIPTOR, $0100, $0000, 18);
    test.harness.Assert(@context, setup.bmRequestType = $80, 'setup bmRequestType=$80');
    test.harness.Assert(@context, setup.bRequest = USB_REQ_GET_DESCRIPTOR, 'setup bRequest=GET_DESCRIPTOR');
    test.harness.Assert(@context, setup.wValue = $0100, 'setup wValue=$0100');
    test.harness.Assert(@context, setup.wIndex = $0000, 'setup wIndex=$0000');
    test.harness.Assert(@context, setup.wLength = 18, 'setup wLength=18');

    { SET_ADDRESS setup packet }
    setup := make_setup_packet($00, USB_REQ_SET_ADDRESS, 5, 0, 0);
    test.harness.Assert(@context, setup.bmRequestType = $00, 'setaddr bmRequestType=$00');
    test.harness.Assert(@context, setup.bRequest = USB_REQ_SET_ADDRESS, 'setaddr bRequest=SET_ADDRESS');
    test.harness.Assert(@context, setup.wValue = 5, 'setaddr wValue=5');
    test.harness.Assert(@context, setup.wLength = 0, 'setaddr wLength=0');

    { SET_CONFIGURATION setup packet }
    setup := make_setup_packet($00, USB_REQ_SET_CONFIGURATION, 1, 0, 0);
    test.harness.Assert(@context, setup.bRequest = USB_REQ_SET_CONFIGURATION, 'setconfig bRequest=SET_CONFIG');
    test.harness.Assert(@context, setup.wValue = 1, 'setconfig wValue=1');

    { === Endpoint Helpers === }
    { EP1 IN }
    test.harness.Assert(@context, usb_ep_number($81) = 1, 'ep_number($81)=1');
    test.harness.Assert(@context, usb_ep_is_in($81) = true, 'ep_is_in($81)=true');
    test.harness.Assert(@context, usb_ep_direction($81) = dirIn, 'ep_direction($81)=dirIn');

    { EP2 OUT }
    test.harness.Assert(@context, usb_ep_number($02) = 2, 'ep_number($02)=2');
    test.harness.Assert(@context, usb_ep_is_in($02) = false, 'ep_is_in($02)=false');
    test.harness.Assert(@context, usb_ep_direction($02) = dirOut, 'ep_direction($02)=dirOut');

    { EP0 (control, both directions) }
    test.harness.Assert(@context, usb_ep_number($00) = 0, 'ep_number($00)=0');
    test.harness.Assert(@context, usb_ep_number($80) = 0, 'ep_number($80)=0');

    { EP15 IN (max endpoint) }
    test.harness.Assert(@context, usb_ep_number($8F) = 15, 'ep_number($8F)=15');

    { Transfer type extraction }
    test.harness.Assert(@context, usb_ep_transfer_type($00) = USB_EP_ATTR_CONTROL, 'transfer_type($00)=CONTROL');
    test.harness.Assert(@context, usb_ep_transfer_type($01) = USB_EP_ATTR_ISOCHRONOUS, 'transfer_type($01)=ISO');
    test.harness.Assert(@context, usb_ep_transfer_type($02) = USB_EP_ATTR_BULK, 'transfer_type($02)=BULK');
    test.harness.Assert(@context, usb_ep_transfer_type($03) = USB_EP_ATTR_INTERRUPT, 'transfer_type($03)=INT');

    { Pipe type extraction }
    test.harness.Assert(@context, usb_ep_pipe_type($00) = ptControl, 'pipe_type($00)=ptControl');
    test.harness.Assert(@context, usb_ep_pipe_type($01) = ptIsochronous, 'pipe_type($01)=ptIsochronous');
    test.harness.Assert(@context, usb_ep_pipe_type($02) = ptBulk, 'pipe_type($02)=ptBulk');
    test.harness.Assert(@context, usb_ep_pipe_type($03) = ptInterrupt, 'pipe_type($03)=ptInterrupt');

    { Transfer type with upper bits set (sync/usage for iso) }
    test.harness.Assert(@context, usb_ep_transfer_type($0D) = USB_EP_ATTR_ISOCHRONOUS, 'transfer_type($0D)=ISO with flags');

    { === Constant sanity checks === }
    test.harness.Assert(@context, USB_DESC_DEVICE = $01, 'USB_DESC_DEVICE=$01');
    test.harness.Assert(@context, USB_DESC_CONFIGURATION = $02, 'USB_DESC_CONFIGURATION=$02');
    test.harness.Assert(@context, USB_DESC_INTERFACE = $04, 'USB_DESC_INTERFACE=$04');
    test.harness.Assert(@context, USB_DESC_ENDPOINT = $05, 'USB_DESC_ENDPOINT=$05');
    test.harness.Assert(@context, USB_CLASS_HID = $03, 'USB_CLASS_HID=$03');
    test.harness.Assert(@context, USB_CLASS_HUB = $09, 'USB_CLASS_HUB=$09');
    test.harness.Assert(@context, USB_CLASS_MASS_STORAGE = $08, 'USB_CLASS_MASS_STORAGE=$08');

    { Print summary }
    test.harness.Finish(@context);
end;

end.
