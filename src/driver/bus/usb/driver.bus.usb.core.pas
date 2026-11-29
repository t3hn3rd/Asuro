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
    Driver->Bus->driver.bus.usb->USBCore - driver.bus.usb Core Enumeration, Transfer API & HC Management.

    @author(Aaron Hance <ah@aaronhance.me>)
    @author(Kieron Morris <kjm@kieronmorris.me>)
}
unit driver.bus.usb.core;

interface

uses
    driver.bus.usb.types,
    core.util, arch.platform.cpu, arch.platform.diagnostics,
    memory.heap,
    core.ds.lists,
    driver.types,
    driver.mgr,
    debug.tracer,
    io.syslog,
    core.strings,
    io.stdio,
    arch.platform.process;

{ ========================= HC Management ========================= }

{ Register a host controller with the driver.bus.usb core. Called by each HC driver after init.
  Returns the stable heap-allocated pointer to the HC record (not the caller's stack copy). }
function register_hc(hc : PUSBHCDriver) : PUSBHCDriver;

{ Unregister an empty host controller. Remove attached devices first. }
procedure unregister_hc(hc : PUSBHCDriver);

{ Get the number of registered host controllers. }
function get_hc_count : uint32;

{ ========================= Port Scanning ========================= }

{ Scan all ports on a host controller for connected devices. }
procedure scan_ports(hc : PUSBHCDriver);

{ ========================= Polling ========================= }

{ Poll all registered host controllers. Called from timer/scheduler. }
procedure poll_all;

{ ========================= Completion Hooks ========================= }

type
    TUSBCompletionHook = procedure;

{ Register a completion hook — called by HC ISRs after processing completions.
  HID drivers (driver.hid.keyboard, driver.hid.mouse) use this to get notified without polling. }
procedure register_completion_hook(hook : TUSBCompletionHook);

{ Fire all registered completion hooks. Called from HC ISR context. }
procedure fire_completion_hooks;

{ ========================= Transfer API ========================= }

{ Submit a control transfer. Blocking-style (polls until complete or timeout). }
function usb_control_msg(dev : PUSBDevice;
                         bmRequestType, bRequest : uint8;
                         wValue, wIndex : uint16;
                         buffer : Pointer;
                         wLength : uint16) : TUSBTransferStatus;

{ Convenience: GET_DESCRIPTOR }
function usb_get_descriptor(dev : PUSBDevice;
                            descType, descIndex : uint8;
                            buffer : Pointer;
                            wLength : uint16) : TUSBTransferStatus;

{ Convenience: SET_ADDRESS }
function usb_set_address(dev : PUSBDevice; addr : uint8) : TUSBTransferStatus;

{ Convenience: SET_CONFIGURATION }
function usb_set_configuration(dev : PUSBDevice; config : uint8) : TUSBTransferStatus;

{ Submit an interrupt transfer (non-blocking, must poll for completion). }
function usb_interrupt_transfer(dev : PUSBDevice;
                                ep : PUSBEndpoint;
                                buffer : Pointer;
                                len : uint16) : PUSBTransfer;

{ Submit a bulk transfer (non-blocking, must poll for completion). }
function usb_bulk_transfer(dev : PUSBDevice;
                           ep : PUSBEndpoint;
                           buffer : Pointer;
                           len : uint32) : PUSBTransfer;

{ Submit a bulk transfer and block until complete or timeout (in ms).
  Frees the transfer record and returns the status & actual bytes. }
function usb_bulk_transfer_wait(dev : PUSBDevice;
                                ep : PUSBEndpoint;
                                buffer : Pointer;
                                len : uint32;
                                timeoutMs : uint32;
                                actualLen : puint32) : TUSBTransferStatus;

{ ========================= Descriptor Parsing ========================= }

{ Find the first interface descriptor in a raw config descriptor buffer.
  configBuf: pointer to the full config descriptor data.
  totalLen:  wTotalLength from the config descriptor header.
  Returns nil if no interface descriptor found. }
function usb_find_interface(configBuf : Pointer; totalLen : uint16) : PUSBInterfaceDescriptor;

{ Find the Nth interface descriptor (0-based index) in a raw config descriptor buffer. }
function usb_find_interface_n(configBuf : Pointer; totalLen : uint16; index : uint8) : PUSBInterfaceDescriptor;

{ Count the number of endpoint descriptors following an interface descriptor
  until the next interface descriptor or end of buffer. 
  ifaceOffset: byte offset of the interface descriptor within configBuf. }
function usb_count_endpoints(configBuf : Pointer; totalLen : uint16; ifaceOffset : uint32) : uint8;

{ Find the Nth endpoint descriptor (0-based) following an interface descriptor.
  ifaceOffset: byte offset of the interface descriptor within configBuf. }
function usb_find_endpoint(configBuf : Pointer; totalLen : uint16; ifaceOffset : uint32; index : uint8) : PUSBEndpointDescriptor;

{ ========================= Stall Recovery ========================= }

{ Clear a HALT condition on an endpoint. Sends CLEAR_FEATURE(ENDPOINT_HALT)
  and resets the data toggle to 0. Returns the transfer status. }
function usb_clear_halt(dev : PUSBDevice; ep : PUSBEndpoint) : TUSBTransferStatus;

{ ========================= Device Removal ========================= }

{ Remove a device: free endpoints, remove from HC device list, kfree device record. }
procedure usb_remove_device(dev : PUSBDevice);

{ ========================= Device Enumeration ========================= }

{ Enumerate a newly connected device on the given HC and port.
  speed: USB_SPEED_LOW / USB_SPEED_FULL / etc.
  parentHub: nil for root-hub attached devices.
  parentPort: port number on parent hub (or root hub port). }
function enumerate_device(hc : PUSBHCDriver;
                          port : uint8;
                          speed : uint8;
                          parentHub : PUSBDevice;
                          parentPort : uint8) : PUSBDevice;

{ ========================= Device Query ========================= }

{ Get a host controller by index (0-based). Returns nil if out of range. }
function get_hc(index : uint32) : PUSBHCDriver;

{ Hotplug: rescan a specific port. If a device was detached, remove it.
  If a new device appeared, enumerate it. }
procedure usb_rescan_port(hc : PUSBHCDriver; port : uint8);

{ Check all HCs for pending port changes and process them.
  Must be called from non-ISR context (e.g. main loop). }
procedure usb_check_hotplug;

{ Initialize the driver.bus.usb core. }
procedure init;

{ Unit Tests }
procedure UnitTest;

{ Terminal command }
procedure terminal_command_usb(params : PParamList; stdin_buf, stdout_buf, stderr_buf : POutBuf);

implementation

uses
    test.harness;

{ ========================= Globals ========================= }

const
    MAX_COMPLETION_HOOKS = 8;

var
    HCList : PLinkedListBase;
    CompletionHooks : array[0..MAX_COMPLETION_HOOKS-1] of TUSBCompletionHook;
    CompletionHookCount : uint32;

{ ========================= HC Management ========================= }

function register_hc(hc : PUSBHCDriver) : PUSBHCDriver;
var
    entry : PUSBHCDriver;
begin
    push_trace('driver.bus.usb.core.register_hc');
    register_hc := nil;
    if (hc <> nil) and (HCList <> nil) then begin
        entry := PUSBHCDriver(LL_Add(HCList));
        if entry <> nil then begin
            memcpy(PtrUInt(hc), PtrUInt(entry), sizeof(TUSBHCDriver));
            { Initialize per-HC device list }
            entry^.Devices := LL_New(sizeof(PUSBDevice));
            if entry^.Devices = nil then begin
                LL_Delete(HCList, LL_Size(HCList) - 1);
                pop_trace;
                exit;
            end;
            entry^.HotplugArmed := false;
            entry^.PortChangePending := false;
            io.syslog.log('driver.bus.usb Core', 'Registered HC: ');
            io.syslog.writestringln(hc^.Name);
            register_hc := entry;
        end;
    end;
    pop_trace;
end;

procedure unregister_hc(hc : PUSBHCDriver);
var
    i     : uint32;
    entry : PUSBHCDriver;
begin
    push_trace('driver.bus.usb.core.unregister_hc');
    if (hc <> nil) and (HCList <> nil) then begin
        if LL_Size(HCList) > 0 then
            for i := 0 to LL_Size(HCList) - 1 do begin
                entry := PUSBHCDriver(LL_Get(HCList, i));
                if (entry <> nil) and (entry^.BaseAddr = hc^.BaseAddr) and (entry^.HCType = hc^.HCType) then begin
                    if entry^.Devices <> nil then begin
                        if LL_Size(entry^.Devices) <> 0 then break;
                        LL_Free(entry^.Devices);
                    end;
                    io.syslog.log('driver.bus.usb Core', 'Unregistered HC: ');
                    io.syslog.writestringln(hc^.Name);
                    LL_Delete(HCList, i);
                    break;
                end;
            end;
    end;
    pop_trace;
end;

function get_hc_count : uint32;
begin
    if HCList <> nil then
        get_hc_count := LL_Size(HCList)
    else
        get_hc_count := 0;
end;

{ ========================= Port Scanning ========================= }

procedure scan_ports(hc : PUSBHCDriver);
var
    port     : uint8;
    status   : uint32;
    speed    : uint8;
begin
    push_trace('driver.bus.usb.core.scan_ports');
    if hc = nil then begin
        pop_trace;
        exit;
    end;
    io.syslog.log('driver.bus.usb Core', 'Scanning ports on HC: ');
    io.syslog.writestringln(hc^.Name);
    for port := 0 to hc^.NumPorts - 1 do begin
        if hc^.fnPortStatus <> nil then begin
            status := hc^.fnPortStatus(hc, port);
            { Bit 0 = connected (convention across all HCs) }
            if (status AND $01) <> 0 then begin
                io.syslog.log('driver.bus.usb Core', 'Device detected on port ');
                io.syslog.writeintln(port);
                { Root-port speed is resolved by enumerate_device after reset. }
                speed := USB_SPEED_FULL;
                enumerate_device(hc, port, speed, nil, port);
            end;
        end;
    end;
    { Arm hotplug now that initial scan is complete;
      clear any spurious RHSC/PCD from port resets during scan. }
    hc^.PortChangePending := false;
    hc^.HotplugArmed := true;
    pop_trace;
end;

{ ========================= Polling ========================= }

procedure poll_all;
var
    i     : uint32;
    entry : PUSBHCDriver;
begin
    push_trace('driver.bus.usb.core.poll_all');
    if HCList = nil then begin pop_trace; exit; end;
    if LL_Size(HCList) = 0 then begin pop_trace; exit; end;
    for i := 0 to LL_Size(HCList) - 1 do begin
        entry := PUSBHCDriver(LL_Get(HCList, i));
        if (entry <> nil) and (entry^.fnPoll <> nil) then
            entry^.fnPoll(entry);
    end;
    pop_trace;
end;

{ ========================= Completion Hooks ========================= }

procedure register_completion_hook(hook : TUSBCompletionHook);
begin
    if CompletionHookCount < MAX_COMPLETION_HOOKS then begin
        CompletionHooks[CompletionHookCount] := hook;
        inc(CompletionHookCount);
    end;
end;

procedure fire_completion_hooks;
var
    i : uint32;
begin
    if CompletionHookCount = 0 then exit;
    for i := 0 to CompletionHookCount - 1 do begin
        if CompletionHooks[i] <> nil then
            CompletionHooks[i]();
    end;
end;

{ ========================= Transfer API ========================= }

function usb_control_msg(dev : PUSBDevice;
                         bmRequestType, bRequest : uint8;
                         wValue, wIndex : uint16;
                         buffer : Pointer;
                         wLength : uint16) : TUSBTransferStatus;
var
    transfer : TUSBTransfer;
    ep0      : TUSBEndpoint;
    polls    : uint32;
begin
    push_trace('driver.bus.usb.core.usb_control_msg');
    usb_control_msg := tsTimeout;

    if (dev = nil) or (dev^.HC = nil) or (dev^.HC^.fnSubmit = nil) then begin
        pop_trace;
        exit;
    end;

    { Setup EP0 }
    ep0.Address   := 0;
    ep0.Direction := dirSetup;
    ep0.PipeType  := ptControl;
    ep0.MaxPacket := dev^.MaxPacket0;
    ep0.Interval  := 0;
    ep0.Toggle    := 0;

    { Build transfer }
    transfer.Device    := dev;
    transfer.Endpoint  := @ep0;
    transfer.Direction := dirSetup;
    transfer.PipeType  := ptControl;
    transfer.Buffer    := buffer;
    transfer.BufferLen := wLength;
    transfer.ActualLen := 0;
    transfer.Status    := tsNotStarted;
    transfer.Setup     := make_setup_packet(bmRequestType, bRequest, wValue, wIndex, wLength);
    transfer.HCPriv    := nil;

    { Submit }
    if not dev^.HC^.fnSubmit(dev^.HC, @transfer) then begin
        usb_control_msg := tsTimeout;
        pop_trace;
        exit;
    end;

    { Poll until complete (with real-time timeout: 5 seconds at 1024 Hz) }
    polls := arch.platform.process.timerTicks;
    while (transfer.Status = tsInProgress) or (transfer.Status = tsNotStarted) do begin
        if dev^.HC^.fnPoll <> nil then
            dev^.HC^.fnPoll(dev^.HC);
        if (arch.platform.process.timerTicks - polls) > 5120 then begin
            usb_control_msg := tsTimeout;
            pop_trace;
            exit;
        end;
    end;

    usb_control_msg := transfer.Status;
    pop_trace;
end;

function usb_get_descriptor(dev : PUSBDevice;
                            descType, descIndex : uint8;
                            buffer : Pointer;
                            wLength : uint16) : TUSBTransferStatus;
begin
    push_trace('driver.bus.usb.core.usb_get_descriptor');
    usb_get_descriptor := usb_control_msg(
        dev,
        USB_REQTYPE_DIR_IN OR USB_REQTYPE_TYPE_STANDARD OR USB_REQTYPE_REC_DEVICE,
        USB_REQ_GET_DESCRIPTOR,
        (uint16(descType) SHL 8) OR descIndex,
        0,
        buffer,
        wLength
    );
    pop_trace;
end;

function usb_set_address(dev : PUSBDevice; addr : uint8) : TUSBTransferStatus;
begin
    push_trace('driver.bus.usb.core.usb_set_address');
    usb_set_address := usb_control_msg(
        dev,
        USB_REQTYPE_DIR_OUT OR USB_REQTYPE_TYPE_STANDARD OR USB_REQTYPE_REC_DEVICE,
        USB_REQ_SET_ADDRESS,
        addr,
        0,
        nil,
        0
    );
    pop_trace;
end;

function usb_set_configuration(dev : PUSBDevice; config : uint8) : TUSBTransferStatus;
begin
    push_trace('driver.bus.usb.core.usb_set_configuration');
    usb_set_configuration := usb_control_msg(
        dev,
        USB_REQTYPE_DIR_OUT OR USB_REQTYPE_TYPE_STANDARD OR USB_REQTYPE_REC_DEVICE,
        USB_REQ_SET_CONFIGURATION,
        config,
        0,
        nil,
        0
    );
    pop_trace;
end;

function usb_interrupt_transfer(dev : PUSBDevice;
                                ep : PUSBEndpoint;
                                buffer : Pointer;
                                len : uint16) : PUSBTransfer;
var
    transfer : PUSBTransfer;
begin
    push_trace('driver.bus.usb.core.usb_interrupt_transfer');
    usb_interrupt_transfer := nil;

    if (dev = nil) or (ep = nil) or (dev^.HC = nil) or (dev^.HC^.fnSubmit = nil) then begin
        pop_trace;
        exit;
    end;

    transfer := PUSBTransfer(kalloc(sizeof(TUSBTransfer)));

    transfer^.Device    := dev;
    transfer^.Endpoint  := ep;
    transfer^.Direction := ep^.Direction;
    transfer^.PipeType  := ptInterrupt;
    transfer^.Buffer    := buffer;
    transfer^.BufferLen := len;
    transfer^.ActualLen := 0;
    transfer^.Status    := tsNotStarted;
    transfer^.HCPriv    := nil;

    if dev^.HC^.fnSubmit(dev^.HC, transfer) then
        usb_interrupt_transfer := transfer
    else begin
        kfree(void(transfer));
        usb_interrupt_transfer := nil;
    end;
    pop_trace;
end;

function usb_bulk_transfer(dev : PUSBDevice;
                           ep : PUSBEndpoint;
                           buffer : Pointer;
                           len : uint32) : PUSBTransfer;
var
    transfer : PUSBTransfer;
begin
    push_trace('driver.bus.usb.core.usb_bulk_transfer');
    usb_bulk_transfer := nil;

    if (dev = nil) or (ep = nil) or (dev^.HC = nil) or (dev^.HC^.fnSubmit = nil) then begin
        pop_trace;
        exit;
    end;

    transfer := PUSBTransfer(kalloc(sizeof(TUSBTransfer)));
    transfer^.Device    := dev;
    transfer^.Endpoint  := ep;
    transfer^.Direction := ep^.Direction;
    transfer^.PipeType  := ptBulk;
    transfer^.Buffer    := buffer;
    transfer^.BufferLen := len;
    transfer^.ActualLen := 0;
    transfer^.Status    := tsNotStarted;
    transfer^.HCPriv    := nil;

    if dev^.HC^.fnSubmit(dev^.HC, transfer) then
        usb_bulk_transfer := transfer
    else begin
        kfree(void(transfer));
        usb_bulk_transfer := nil;
    end;
    pop_trace;
end;

function usb_bulk_transfer_wait(dev : PUSBDevice;
                                ep : PUSBEndpoint;
                                buffer : Pointer;
                                len : uint32;
                                timeoutMs : uint32;
                                actualLen : puint32) : TUSBTransferStatus;
var
    transfer  : PUSBTransfer;
    startTick : uint32;
    ticks     : uint32;
begin
    push_trace('driver.bus.usb.core.usb_bulk_transfer_wait');
    usb_bulk_transfer_wait := tsTimeout;
    if actualLen <> nil then actualLen^ := 0;

    transfer := usb_bulk_transfer(dev, ep, buffer, len);
    if transfer = nil then begin
        pop_trace;
        exit;
    end;

    { Convert ms to ticks: 1024 ticks/sec ≈ 1 tick/ms }
    ticks := timeoutMs;
    if ticks = 0 then ticks := 5120; { default 5 seconds }

    startTick := arch.platform.process.timerTicks;
    while (transfer^.Status = tsInProgress) or (transfer^.Status = tsNotStarted) do begin
        if dev^.HC^.fnPoll <> nil then
            dev^.HC^.fnPoll(dev^.HC);
        if (arch.platform.process.timerTicks - startTick) > ticks then begin
            kfree(void(transfer));
            usb_bulk_transfer_wait := tsTimeout;
            pop_trace;
            exit;
        end;
    end;

    usb_bulk_transfer_wait := transfer^.Status;
    if actualLen <> nil then
        actualLen^ := transfer^.ActualLen;
    kfree(void(transfer));
    pop_trace;
end;

{ ========================= Descriptor Parsing ========================= }

function usb_find_interface(configBuf : Pointer; totalLen : uint16) : PUSBInterfaceDescriptor;
begin
    usb_find_interface := usb_find_interface_n(configBuf, totalLen, 0);
end;

function usb_find_interface_n(configBuf : Pointer; totalLen : uint16; index : uint8) : PUSBInterfaceDescriptor;
var
    offset : uint32;
    bLen   : uint8;
    bType  : uint8;
    count  : uint8;
begin
    usb_find_interface_n := nil;
    if configBuf = nil then exit;
    offset := sizeof(TUSBConfigDescriptor);
    count := 0;
    while offset < totalLen do begin
        bLen := PUint8(PtrUInt(configBuf) + offset)^;
        if bLen = 0 then exit; { corrupt }
        bType := PUint8(PtrUInt(configBuf) + offset + 1)^;
        if bType = USB_DESC_INTERFACE then begin
            if count = index then begin
                usb_find_interface_n := PUSBInterfaceDescriptor(PtrUInt(configBuf) + offset);
                exit;
            end;
            inc(count);
        end;
        offset := offset + bLen;
    end;
end;

function usb_count_endpoints(configBuf : Pointer; totalLen : uint16; ifaceOffset : uint32) : uint8;
var
    offset : uint32;
    bLen   : uint8;
    bType  : uint8;
    count  : uint8;
begin
    usb_count_endpoints := 0;
    if configBuf = nil then exit;
    { Skip past the interface descriptor itself }
    bLen := PUint8(PtrUInt(configBuf) + ifaceOffset)^;
    if bLen = 0 then exit;
    offset := ifaceOffset + bLen;
    count := 0;
    while offset < totalLen do begin
        bLen := PUint8(PtrUInt(configBuf) + offset)^;
        if bLen = 0 then break;
        bType := PUint8(PtrUInt(configBuf) + offset + 1)^;
        { Stop at next interface descriptor }
        if bType = USB_DESC_INTERFACE then break;
        if bType = USB_DESC_ENDPOINT then
            inc(count);
        offset := offset + bLen;
    end;
    usb_count_endpoints := count;
end;

function usb_find_endpoint(configBuf : Pointer; totalLen : uint16; ifaceOffset : uint32; index : uint8) : PUSBEndpointDescriptor;
var
    offset : uint32;
    bLen   : uint8;
    bType  : uint8;
    count  : uint8;
begin
    usb_find_endpoint := nil;
    if configBuf = nil then exit;
    { Skip past the interface descriptor itself }
    bLen := PUint8(PtrUInt(configBuf) + ifaceOffset)^;
    if bLen = 0 then exit;
    offset := ifaceOffset + bLen;
    count := 0;
    while offset < totalLen do begin
        bLen := PUint8(PtrUInt(configBuf) + offset)^;
        if bLen = 0 then break;
        bType := PUint8(PtrUInt(configBuf) + offset + 1)^;
        if bType = USB_DESC_INTERFACE then break;
        if bType = USB_DESC_ENDPOINT then begin
            if count = index then begin
                usb_find_endpoint := PUSBEndpointDescriptor(PtrUInt(configBuf) + offset);
                exit;
            end;
            inc(count);
        end;
        offset := offset + bLen;
    end;
end;

{ ========================= Device Enumeration ========================= }

function enumerate_device(hc : PUSBHCDriver;
                          port : uint8;
                          speed : uint8;
                          parentHub : PUSBDevice;
                          parentPort : uint8) : PUSBDevice;
var
    dev      : PUSBDevice;
    status   : TUSBTransferStatus;
    devDesc  : TUSBDeviceDescriptor;
    cfgDesc  : TUSBConfigDescriptor;
    cfgBuf   : Pointer;
    ifDesc   : PUSBInterfaceDescriptor;
    epDesc   : PUSBEndpointDescriptor;
    offset   : uint32;
    totalLen : uint16;
    addr     : uint8;
    i        : uint32;
    DevID    : PDeviceIdentifier;
    deviceSlot: PPUSBDevice;
begin
    push_trace('driver.bus.usb.core.enumerate_device');
    enumerate_device := nil;

    if hc = nil then begin
        pop_trace;
        exit;
    end;

    { Step 1: Port reset (skip for hub-attached devices — hub already did the reset) }
    if parentHub = nil then begin
        if hc^.fnPortReset <> nil then begin
            if not hc^.fnPortReset(hc, port) then begin
                io.syslog.logln('driver.bus.usb Core', 'Port reset failed.');
                pop_trace;
                exit;
            end;
        end;
    end;

    { Speed is valid after reset. Hub children retain the hub-reported speed. }
    if (parentHub = nil) and (hc^.fnPortSpeed <> nil) then
        speed := hc^.fnPortSpeed(hc, port);

    { Step 2: Create device at address 0 }
    dev := PUSBDevice(kalloc(sizeof(TUSBDevice)));
    if dev = nil then begin pop_trace; exit; end;
    dev^.Address     := 0;
    dev^.Speed       := speed;
    dev^.MaxPacket0  := 8;  { Default, will be updated from descriptor }
    dev^.HC          := hc;
    dev^.HCPort      := port;
    dev^.ParentHub   := parentHub;
    dev^.ParentPort  := parentPort;
    dev^.NumEndpoints := 0;
    dev^.Configured  := false;
    dev^.InterfaceNumber := 0;
    dev^.InterfaceCount := 0;
    dev^.fnDisconnect := nil;

    { Step 3: Get first 8 bytes of device descriptor to learn MaxPacketSize0 }
    status := usb_get_descriptor(dev, USB_DESC_DEVICE, 0, @devDesc, 8);
    if status <> tsSuccess then begin
        io.syslog.logln('driver.bus.usb Core', 'Failed to get device descriptor (8 bytes).');
        kfree(void(dev));
        pop_trace;
        exit;
    end;
    dev^.MaxPacket0 := devDesc.bMaxPacketSize0;

    { Step 4: Assign address }
    addr := hc^.NextAddress;
    if addr > USB_MAX_DEVICES then begin
        io.syslog.logln('driver.bus.usb Core', 'No available driver.bus.usb addresses.');
        kfree(void(dev));
        pop_trace;
        exit;
    end;

    status := usb_set_address(dev, addr);
    if status <> tsSuccess then begin
        io.syslog.logln('driver.bus.usb Core', 'SET_ADDRESS failed.');
        kfree(void(dev));
        pop_trace;
        exit;
    end;
    dev^.Address := addr;
    hc^.NextAddress := hc^.NextAddress + 1;

    { Small delay after SET_ADDRESS (spec says 2ms recovery) }
    { TODO: proper delay mechanism }

    { Step 5: Get full device descriptor }
    status := usb_get_descriptor(dev, USB_DESC_DEVICE, 0, @devDesc, sizeof(TUSBDeviceDescriptor));
    if status <> tsSuccess then begin
        io.syslog.logln('driver.bus.usb Core', 'Failed to get full device descriptor.');
        kfree(void(dev));
        pop_trace;
        exit;
    end;
    dev^.DevDesc := devDesc;

    io.syslog.log('driver.bus.usb Core', 'Device: VID=');
    io.syslog.writehex(devDesc.idVendor);
    io.syslog.writestring(' PID=');
    io.syslog.writehex(devDesc.idProduct);
    io.syslog.writestring(' Class=');
    io.syslog.writehex(devDesc.bDeviceClass);
    io.syslog.writestring(' Addr=');
    io.syslog.writeintln(addr);

    { Step 6: Get configuration descriptor (header first, then full) }
    status := usb_get_descriptor(dev, USB_DESC_CONFIGURATION, 0, @cfgDesc, sizeof(TUSBConfigDescriptor));
    if status <> tsSuccess then begin
        io.syslog.logln('driver.bus.usb Core', 'Failed to get config descriptor.');
        kfree(void(dev));
        pop_trace;
        exit;
    end;

    totalLen := cfgDesc.wTotalLength;
    if totalLen < sizeof(TUSBConfigDescriptor) then begin
        kfree(void(dev));
        pop_trace;
        exit;
    end;
    dev^.InterfaceCount := cfgDesc.bNumInterfaces;
    cfgBuf := Pointer(kalloc(totalLen));
    if cfgBuf = nil then begin kfree(void(dev)); pop_trace; exit; end;

    status := usb_get_descriptor(dev, USB_DESC_CONFIGURATION, 0, cfgBuf, totalLen);
    if status <> tsSuccess then begin
        io.syslog.logln('driver.bus.usb Core', 'Failed to get full config descriptor.');
        kfree(void(cfgBuf));
        kfree(void(dev));
        pop_trace;
        exit;
    end;

    { Step 7: Parse interface and endpoint descriptors }
    offset := sizeof(TUSBConfigDescriptor);
    dev^.NumEndpoints := 0;
    while offset + 2 <= totalLen do begin
        { Read descriptor length and type }
        if PUint8(PtrUInt(cfgBuf) + offset)^ < 2 then break;
        if offset + PUint8(PtrUInt(cfgBuf) + offset)^ > totalLen then break;

        if PUint8(PtrUInt(cfgBuf) + offset + 1)^ = USB_DESC_ENDPOINT then begin
            if (PUint8(PtrUInt(cfgBuf) + offset)^ >= sizeof(TUSBEndpointDescriptor)) and
               (dev^.NumEndpoints < USB_MAX_ENDPOINTS) then begin
                epDesc := PUSBEndpointDescriptor(PtrUInt(cfgBuf) + offset);
                dev^.Endpoints[dev^.NumEndpoints].Address   := usb_ep_number(epDesc^.bEndpointAddress);
                dev^.Endpoints[dev^.NumEndpoints].Direction  := usb_ep_direction(epDesc^.bEndpointAddress);
                dev^.Endpoints[dev^.NumEndpoints].PipeType   := usb_ep_pipe_type(epDesc^.bmAttributes);
                dev^.Endpoints[dev^.NumEndpoints].MaxPacket  := epDesc^.wMaxPacketSize;
                dev^.Endpoints[dev^.NumEndpoints].Interval   := epDesc^.bInterval;
                dev^.Endpoints[dev^.NumEndpoints].Toggle     := 0;
                dev^.NumEndpoints := dev^.NumEndpoints + 1;
            end;
        end;

        { Advance by bLength }
        offset := offset + PUint8(PtrUInt(cfgBuf) + offset)^;
    end;

    { Step 8: SET_CONFIGURATION }
    status := usb_set_configuration(dev, cfgDesc.bConfigurationValue);
    if status <> tsSuccess then begin
        io.syslog.logln('driver.bus.usb Core', 'SET_CONFIGURATION failed.');
        kfree(void(cfgBuf));
        kfree(void(dev));
        pop_trace;
        exit;
    end;
    dev^.Configured := true;

    { Step 9: Register with driver.mgr using biUSB }
    { Find the first interface descriptor for class/subclass/protocol }
    offset := sizeof(TUSBConfigDescriptor);
    ifDesc := nil;
    while offset + 2 <= totalLen do begin
        if PUint8(PtrUInt(cfgBuf) + offset)^ < 2 then break;
        if offset + PUint8(PtrUInt(cfgBuf) + offset)^ > totalLen then break;
        if (PUint8(PtrUInt(cfgBuf) + offset + 1)^ = USB_DESC_INTERFACE) and
           (PUint8(PtrUInt(cfgBuf) + offset)^ >= sizeof(TUSBInterfaceDescriptor)) then begin
            ifDesc := PUSBInterfaceDescriptor(PtrUInt(cfgBuf) + offset);
            dev^.InterfaceNumber := ifDesc^.bInterfaceNumber;
            break;
        end;
        offset := offset + PUint8(PtrUInt(cfgBuf) + offset)^;
    end;

    DevID := PDeviceIdentifier(kalloc(sizeof(TDeviceIdentifier)));
    if DevID = nil then begin
        kfree(void(cfgBuf));
        kfree(void(dev));
        pop_trace;
        exit;
    end;
    DevID^.Bus := biUSB;
    DevID^.id0 := (uint32(devDesc.idVendor) SHL 16) OR devDesc.idProduct;
    DevID^.id1 := devDesc.bDeviceClass;
    if ifDesc <> nil then begin
        DevID^.id2 := ifDesc^.bInterfaceClass;
        DevID^.id3 := ifDesc^.bInterfaceSubClass;
        DevID^.id4 := ifDesc^.bInterfaceProtocol;
    end else begin
        DevID^.id2 := 0;
        DevID^.id3 := 0;
        DevID^.id4 := 0;
    end;
    DevID^.ex := nil;

    deviceSlot := nil;
    if hc^.Devices <> nil then deviceSlot := PPUSBDevice(LL_Add(hc^.Devices));
    if deviceSlot = nil then begin
        kfree(void(DevID));
        kfree(void(cfgBuf));
        kfree(void(dev));
        pop_trace;
        exit;
    end;
    deviceSlot^ := dev;
    driver.mgr.register_device('driver.bus.usb Device', DevID, void(dev));
    kfree(void(DevID));

    kfree(void(cfgBuf));


    io.syslog.log('driver.bus.usb Core', 'Device enumerated at address ');
    io.syslog.writeintln(addr);

    enumerate_device := dev;
    pop_trace;
end;

{ ========================= Stall Recovery ========================= }

function usb_clear_halt(dev : PUSBDevice; ep : PUSBEndpoint) : TUSBTransferStatus;
var
    epAddr : uint16;
begin
    push_trace('driver.bus.usb.core.usb_clear_halt');
    usb_clear_halt := tsStall;
    if (dev = nil) or (ep = nil) then begin
        pop_trace;
        exit;
    end;
    { Build endpoint address: number + direction bit }
    epAddr := ep^.Address;
    if ep^.Direction = driver.bus.usb.types.dirIn then
        epAddr := epAddr OR $80;

    usb_clear_halt := usb_control_msg(
        dev,
        USB_REQTYPE_DIR_OUT OR USB_REQTYPE_TYPE_STANDARD OR USB_REQTYPE_REC_ENDPOINT,
        USB_REQ_CLEAR_FEATURE,
        USB_FEATURE_ENDPOINT_HALT,
        epAddr,
        nil,
        0
    );

    { Reset data toggle after clearing halt }
    if usb_clear_halt = tsSuccess then begin
        ep^.Toggle := 0;
        io.syslog.log('driver.bus.usb Core', 'Cleared halt on EP');
        io.syslog.writeintln(ep^.Address);
    end else begin
        io.syslog.log('driver.bus.usb Core', 'Failed to clear halt on EP');
        io.syslog.writeintln(ep^.Address);
    end;
    pop_trace;
end;

{ ========================= Device Removal ========================= }

procedure usb_remove_device(dev : PUSBDevice);
var
    hc   : PUSBHCDriver;
    i    : uint32;
    dptr : PUSBDevice;
begin
    push_trace('driver.bus.usb.core.usb_remove_device');
    if dev = nil then begin
        pop_trace;
        exit;
    end;

    hc := dev^.HC;

    { Notify class driver before freeing }
    if dev^.fnDisconnect <> nil then
        dev^.fnDisconnect(dev);

    { Remove from HC's device list }
    if (hc <> nil) and (hc^.Devices <> nil) then begin
        if LL_Size(hc^.Devices) > 0 then
            for i := 0 to LL_Size(hc^.Devices) - 1 do begin
                dptr := PPUSBDevice(LL_Get(hc^.Devices, i))^;
                if dptr = dev then begin
                    LL_Delete(hc^.Devices, i);
                    break;
                end;
            end;
    end;

    io.syslog.log('driver.bus.usb Core', 'Removed device at address ');
    io.syslog.writeintln(dev^.Address);

    kfree(void(dev));
    pop_trace;
end;

{ ========================= Device Query ========================= }

function get_hc(index : uint32) : PUSBHCDriver;
begin
    if (HCList <> nil) and (index < LL_Size(HCList)) then
        get_hc := PUSBHCDriver(LL_Get(HCList, index))
    else
        get_hc := nil;
end;

{ ========================= Hotplug ========================= }

procedure usb_rescan_port(hc : PUSBHCDriver; port : uint8);
var
    status : uint32;
    i      : uint32;
    dev    : PUSBDevice;
    found  : boolean;
begin
    push_trace('driver.bus.usb.core.usb_rescan_port');
    if (hc = nil) or (hc^.fnPortStatus = nil) then begin
        pop_trace;
        exit;
    end;

    status := hc^.fnPortStatus(hc, port);

    { Check if a device is currently tracked on this port }
    found := false;
    if hc^.Devices <> nil then begin
        if LL_Size(hc^.Devices) > 0 then
            for i := 0 to LL_Size(hc^.Devices) - 1 do begin
                dev := PPUSBDevice(LL_Get(hc^.Devices, i))^;
                if (dev <> nil) and (dev^.HCPort = port) then begin
                    found := true;
                    break;
                end;
            end;
    end;

    if (status AND $01) <> 0 then begin
        { Device connected }
        if not found then begin
            io.syslog.log('driver.bus.usb Core', 'Hotplug: new device on port ');
            io.syslog.writeintln(port);
            enumerate_device(hc, port, USB_SPEED_FULL, nil, port);
        end;
    end else begin
        { Device disconnected }
        if found and (dev <> nil) and (dev^.Address > 0) then begin
            io.syslog.log('driver.bus.usb Core', 'Hotplug: device removed from port ');
            io.syslog.writeintln(port);
            usb_remove_device(dev);
        end;
    end;
    pop_trace;
end;

procedure usb_check_hotplug;
var
    i    : uint32;
    count: uint32;
    hc   : PUSBHCDriver;
    port : uint8;
begin
    if HCList = nil then exit;
    count := LL_Size(HCList);
    if count = 0 then exit;
    for i := 0 to count - 1 do begin
        hc := PUSBHCDriver(LL_Get(HCList, i));
        if (hc <> nil) and hc^.PortChangePending then begin
            hc^.PortChangePending := false;
            if hc^.NumPorts > 0 then
            for port := 0 to hc^.NumPorts - 1 do
                usb_rescan_port(hc, port);
        end;
    end;
end;

{ ========================= driver.bus.usb Terminal Command ========================= }

procedure terminal_command_usb(params : PParamList; stdin_buf, stdout_buf, stderr_buf : POutBuf);
var
    hcCount   : uint32;
    hc        : PUSBHCDriver;
    dev       : PUSBDevice;
    devCount  : uint32;
    i, j, k   : uint32;
    hcName    : pchar;
    totalDevs : uint32;
begin
    hcCount := get_hc_count;
    totalDevs := 0;

    io.stdio.bufWriteStrLn(stdout_buf, 'driver.bus.usb Subsystem Information');
    io.stdio.bufWriteStrLn(stdout_buf, '=========================');
    io.stdio.bufWriteStr(stdout_buf, 'Host Controllers: ');
    io.stdio.bufWriteIntLn(stdout_buf, hcCount);
    io.stdio.bufWriteNewLine(stdout_buf);

    if hcCount > 0 then
    for i := 0 to hcCount - 1 do begin
        hc := get_hc(i);
        if hc = nil then continue;

        { HC header }
        case hc^.HCType of
            USB_HC_UHCI: hcName := 'driver.bus.usb.uhci';
            USB_HC_OHCI: hcName := 'driver.bus.usb.ohci';
            USB_HC_EHCI: hcName := 'driver.bus.usb.ehci';
            USB_HC_XHCI: hcName := 'driver.bus.usb.xhci';
        else
            hcName := '????';
        end;

        io.stdio.bufWriteStr(stdout_buf, 'HC ');
        io.stdio.bufWriteInt(stdout_buf, i);
        io.stdio.bufWriteStr(stdout_buf, ': ');
        io.stdio.bufWriteStr(stdout_buf, hcName);
        io.stdio.bufWriteStr(stdout_buf, ' @ 0x');
        io.stdio.bufWriteHex(stdout_buf, hc^.BaseAddr);
        io.stdio.bufWriteStr(stdout_buf, ' (IRQ ');
        io.stdio.bufWriteInt(stdout_buf, hc^.PCIDev.interrupt_line);
        io.stdio.bufWriteStr(stdout_buf, ', ');
        io.stdio.bufWriteInt(stdout_buf, hc^.NumPorts);
        io.stdio.bufWriteStrLn(stdout_buf, ' ports)');

        { Device list }
        if hc^.Devices <> nil then
            devCount := LL_Size(hc^.Devices)
        else
            devCount := 0;

        if devCount = 0 then begin
            io.stdio.bufWriteStrLn(stdout_buf, '  (no devices)');
        end else begin
            for j := 0 to devCount - 1 do begin
                dev := PPUSBDevice(LL_Get(hc^.Devices, j))^;
                if dev = nil then continue;

                io.stdio.bufWriteStr(stdout_buf, '  Dev ');
                io.stdio.bufWriteInt(stdout_buf, dev^.Address);
                io.stdio.bufWriteStr(stdout_buf, ': VID=0x');
                io.stdio.bufWriteHex(stdout_buf, dev^.DevDesc.idVendor);
                io.stdio.bufWriteStr(stdout_buf, ' PID=0x');
                io.stdio.bufWriteHex(stdout_buf, dev^.DevDesc.idProduct);

                { Speed }
                io.stdio.bufWriteStr(stdout_buf, ' [');
                case dev^.Speed of
                    USB_SPEED_LOW:   io.stdio.bufWriteStr(stdout_buf, 'Low');
                    USB_SPEED_FULL:  io.stdio.bufWriteStr(stdout_buf, 'Full');
                    USB_SPEED_HIGH:  io.stdio.bufWriteStr(stdout_buf, 'High');
                    USB_SPEED_SUPER: io.stdio.bufWriteStr(stdout_buf, 'Super');
                else
                    io.stdio.bufWriteStr(stdout_buf, '?');
                end;
                io.stdio.bufWriteStrLn(stdout_buf, ' Speed]');

                { Class info }
                io.stdio.bufWriteStr(stdout_buf, '    Class=0x');
                io.stdio.bufWriteHex(stdout_buf, dev^.DevDesc.bDeviceClass);
                io.stdio.bufWriteStr(stdout_buf, ' Sub=0x');
                io.stdio.bufWriteHex(stdout_buf, dev^.DevDesc.bDeviceSubClass);
                io.stdio.bufWriteStr(stdout_buf, ' Proto=0x');
                io.stdio.bufWriteHex(stdout_buf, dev^.DevDesc.bDeviceProtocol);
                io.stdio.bufWriteStr(stdout_buf, ' MaxPkt0=');
                io.stdio.bufWriteIntLn(stdout_buf, dev^.MaxPacket0);

                { Endpoints }
                if dev^.NumEndpoints > 0 then begin
                    io.stdio.bufWriteStr(stdout_buf, '    Endpoints: ');
                    io.stdio.bufWriteIntLn(stdout_buf, dev^.NumEndpoints);
                    for k := 0 to dev^.NumEndpoints - 1 do begin
                        io.stdio.bufWriteStr(stdout_buf, '      EP');
                        io.stdio.bufWriteInt(stdout_buf, dev^.Endpoints[k].Address);
                        if dev^.Endpoints[k].Direction = driver.bus.usb.types.dirIn then
                            io.stdio.bufWriteStr(stdout_buf, ' IN  ')
                        else
                            io.stdio.bufWriteStr(stdout_buf, ' OUT ');
                        case dev^.Endpoints[k].PipeType of
                            ptControl:     io.stdio.bufWriteStr(stdout_buf, 'Control');
                            ptIsochronous: io.stdio.bufWriteStr(stdout_buf, 'Isoch');
                            ptBulk:        io.stdio.bufWriteStr(stdout_buf, 'Bulk');
                            ptInterrupt:   io.stdio.bufWriteStr(stdout_buf, 'Interrupt');
                        end;
                        io.stdio.bufWriteStr(stdout_buf, ' MaxPkt=');
                        io.stdio.bufWriteIntLn(stdout_buf, dev^.Endpoints[k].MaxPacket);
                    end;
                end;
            end;
        end;
        totalDevs := totalDevs + devCount;
        io.stdio.bufWriteNewLine(stdout_buf);
    end;

    io.stdio.bufWriteStr(stdout_buf, 'Total devices: ');
    io.stdio.bufWriteIntLn(stdout_buf, totalDevs);
end;

{ ========================= Init ========================= }

procedure init;
var
    i : uint32;
begin
    push_trace('driver.bus.usb.core.init');
    io.syslog.logln('driver.bus.usb Core', 'INIT BEGIN.');
    HCList := LL_New(sizeof(TUSBHCDriver));
    CompletionHookCount := 0;
    for i := 0 to MAX_COMPLETION_HOOKS - 1 do
        CompletionHooks[i] := nil;
    io.syslog.logln('driver.bus.usb Core', 'INIT END.');
    pop_trace;
end;

{ ========================= Unit Tests ========================= }

procedure UnitTest;
var
    savedList: PLinkedListBase;
    fixture, registered: PUSBHCDriver;
    device: PUSBDevice;
    slot: PPUSBDevice;
    beforeFree: SizeUInt;
    savedIRQ: PtrUInt;
    context : TTestContext;
    setup  : TUSBSetupPacket;
    cfgBuf : Pointer;
    ifDesc : PUSBInterfaceDescriptor;
    epDesc : PUSBEndpointDescriptor;

begin
    test.harness.Start(@context, 'driver.bus.usb.core');

    savedIRQ := arch.platform.cpu.lock;
    savedList := HCList;
    beforeFree := lmm_total_free;
    HCList := LL_New(sizeof(TUSBHCDriver));
    fixture := PUSBHCDriver(kalloc(sizeof(TUSBHCDriver)));
    device := PUSBDevice(kalloc(sizeof(TUSBDevice)));
    if (HCList <> nil) and (fixture <> nil) and (device <> nil) then begin
        fixture^.Name := 'USB native-pointer fixture';
        registered := register_hc(fixture);
        test.harness.Assert(@context, registered <> nil, 'register heap-backed controller');
        if registered <> nil then begin
            test.harness.Assert(@context, (registered <> fixture) and (get_hc(0) = registered), 'stable controller copy');
            slot := PPUSBDevice(LL_Add(registered^.Devices));
            test.harness.Assert(@context, slot <> nil, 'allocate native device slot');
            if slot <> nil then begin
                slot^ := device;
                device^.HC := registered;
                test.harness.Assert(@context, PPUSBDevice(LL_Get(registered^.Devices, 0))^ = device, 'device slot preserves native pointer');
                usb_remove_device(device);
                device := nil;
                test.harness.Assert(@context, LL_Size(registered^.Devices) = 0, 'device removal detaches slot');
            end;
            unregister_hc(registered);
            test.harness.Assert(@context, get_hc_count = 0, 'controller removal releases registration');
        end;
        unregister_hc(fixture);
        poll_all;
        usb_check_hotplug;
        test.harness.Assert(@context, get_hc(0) = nil, 'empty controller list is safe');
    end else test.harness.Assert(@context, false, 'allocate controller fixture');
    if device <> nil then kfree(void(device));
    if fixture <> nil then kfree(void(fixture));
    if HCList <> nil then LL_Free(HCList);
    HCList := savedList;
    test.harness.Assert(@context, lmm_total_free = beforeFree, 'controller fixture releases owned memory');
    arch.platform.cpu.unlock(savedIRQ);

    { === HC list management === }
    test.harness.Assert(@context, get_hc_count >= 0, 'hc_count non-negative');

    { === Control message setup packet building (via make_setup_packet) === }
    { GET_DESCRIPTOR for device descriptor }
    setup := make_setup_packet(
        USB_REQTYPE_DIR_IN OR USB_REQTYPE_TYPE_STANDARD OR USB_REQTYPE_REC_DEVICE,
        USB_REQ_GET_DESCRIPTOR,
        (uint16(USB_DESC_DEVICE) SHL 8) OR 0,
        0,
        18
    );
    test.harness.Assert(@context, setup.bmRequestType = $80, 'get_desc bmRequestType=$80');
    test.harness.Assert(@context, setup.bRequest = $06, 'get_desc bRequest=$06');
    test.harness.Assert(@context, setup.wValue = $0100, 'get_desc wValue=$0100');
    test.harness.Assert(@context, setup.wIndex = 0, 'get_desc wIndex=0');
    test.harness.Assert(@context, setup.wLength = 18, 'get_desc wLength=18');

    { GET_DESCRIPTOR for configuration descriptor }
    setup := make_setup_packet(
        USB_REQTYPE_DIR_IN OR USB_REQTYPE_TYPE_STANDARD OR USB_REQTYPE_REC_DEVICE,
        USB_REQ_GET_DESCRIPTOR,
        (uint16(USB_DESC_CONFIGURATION) SHL 8) OR 0,
        0,
        9
    );
    test.harness.Assert(@context, setup.wValue = $0200, 'get_config_desc wValue=$0200');

    { SET_ADDRESS }
    setup := make_setup_packet(
        USB_REQTYPE_DIR_OUT OR USB_REQTYPE_TYPE_STANDARD OR USB_REQTYPE_REC_DEVICE,
        USB_REQ_SET_ADDRESS,
        5,
        0,
        0
    );
    test.harness.Assert(@context, setup.bmRequestType = $00, 'set_addr bmRequestType=$00');
    test.harness.Assert(@context, setup.bRequest = $05, 'set_addr bRequest=$05');
    test.harness.Assert(@context, setup.wValue = 5, 'set_addr wValue=5');

    { SET_CONFIGURATION }
    setup := make_setup_packet(
        USB_REQTYPE_DIR_OUT OR USB_REQTYPE_TYPE_STANDARD OR USB_REQTYPE_REC_DEVICE,
        USB_REQ_SET_CONFIGURATION,
        1,
        0,
        0
    );
    test.harness.Assert(@context, setup.bmRequestType = $00, 'set_config bmRequestType=$00');
    test.harness.Assert(@context, setup.bRequest = $09, 'set_config bRequest=$09');
    test.harness.Assert(@context, setup.wValue = 1, 'set_config wValue=1');

    { HID SET_PROTOCOL (class request to interface) }
    setup := make_setup_packet(
        USB_REQTYPE_DIR_OUT OR USB_REQTYPE_TYPE_CLASS OR USB_REQTYPE_REC_INTERFACE,
        $0B, { SET_PROTOCOL }
        0,   { Boot protocol }
        0,   { Interface 0 }
        0
    );
    test.harness.Assert(@context, setup.bmRequestType = $21, 'set_protocol bmRequestType=$21');
    test.harness.Assert(@context, setup.bRequest = $0B, 'set_protocol bRequest=$0B');
    test.harness.Assert(@context, setup.wValue = 0, 'set_protocol wValue=0 (boot)');

    { CLEAR_FEATURE ENDPOINT_HALT }
    setup := make_setup_packet(
        USB_REQTYPE_DIR_OUT OR USB_REQTYPE_TYPE_STANDARD OR USB_REQTYPE_REC_ENDPOINT,
        USB_REQ_CLEAR_FEATURE,
        USB_FEATURE_ENDPOINT_HALT,
        $81, { EP1 IN }
        0
    );
    test.harness.Assert(@context, setup.bmRequestType = $02, 'clear_halt bmRequestType=$02');
    test.harness.Assert(@context, setup.bRequest = $01, 'clear_halt bRequest=$01');
    test.harness.Assert(@context, setup.wValue = 0, 'clear_halt wValue=0 (ENDPOINT_HALT)');
    test.harness.Assert(@context, setup.wIndex = $81, 'clear_halt wIndex=$81 (EP1 IN)');

    { === Descriptor Parsing Helpers === }
    { Build a synthetic config descriptor buffer:
      Config(9) + Interface(9, class=$03, 2 EPs) + Endpoint(7, EP1 IN INT) + Endpoint(7, EP2 OUT BULK)
      + Interface(9, class=$08, 1 EP) + Endpoint(7, EP3 IN BULK) = 48 bytes total }
    cfgBuf := Pointer(kalloc(48));
    memset(PtrUInt(cfgBuf), 0, 48);

    { Config descriptor header at offset 0 }
    PUint8(PtrUInt(cfgBuf) + 0)^ := 9;  { bLength }
    PUint8(PtrUInt(cfgBuf) + 1)^ := USB_DESC_CONFIGURATION; { bDescriptorType }
    PUint8(PtrUInt(cfgBuf) + 2)^ := 48; { wTotalLength low }
    PUint8(PtrUInt(cfgBuf) + 3)^ := 0;  { wTotalLength high }
    PUint8(PtrUInt(cfgBuf) + 4)^ := 2;  { bNumInterfaces }
    PUint8(PtrUInt(cfgBuf) + 5)^ := 1;  { bConfigurationValue }

    { Interface 0 at offset 9: class=$03 (HID), 2 endpoints }
    PUint8(PtrUInt(cfgBuf) + 9)^  := 9;  { bLength }
    PUint8(PtrUInt(cfgBuf) + 10)^ := USB_DESC_INTERFACE;
    PUint8(PtrUInt(cfgBuf) + 11)^ := 0;  { bInterfaceNumber }
    PUint8(PtrUInt(cfgBuf) + 13)^ := 2;  { bNumEndpoints }
    PUint8(PtrUInt(cfgBuf) + 14)^ := USB_CLASS_HID; { bInterfaceClass }
    PUint8(PtrUInt(cfgBuf) + 15)^ := $01; { bInterfaceSubClass (boot) }
    PUint8(PtrUInt(cfgBuf) + 16)^ := $01; { bInterfaceProtocol (driver.hid.keyboard) }

    { Endpoint at offset 18: EP1 IN Interrupt, maxpacket=8, interval=10 }
    PUint8(PtrUInt(cfgBuf) + 18)^ := 7;  { bLength }
    PUint8(PtrUInt(cfgBuf) + 19)^ := USB_DESC_ENDPOINT;
    PUint8(PtrUInt(cfgBuf) + 20)^ := $81; { bEndpointAddress: EP1 IN }
    PUint8(PtrUInt(cfgBuf) + 21)^ := USB_EP_ATTR_INTERRUPT; { bmAttributes }
    PUint8(PtrUInt(cfgBuf) + 22)^ := 8;  { wMaxPacketSize low }
    PUint8(PtrUInt(cfgBuf) + 23)^ := 0;  { wMaxPacketSize high }
    PUint8(PtrUInt(cfgBuf) + 24)^ := 10; { bInterval }

    { Endpoint at offset 25: EP2 OUT Bulk, maxpacket=64 }
    PUint8(PtrUInt(cfgBuf) + 25)^ := 7;  { bLength }
    PUint8(PtrUInt(cfgBuf) + 26)^ := USB_DESC_ENDPOINT;
    PUint8(PtrUInt(cfgBuf) + 27)^ := $02; { bEndpointAddress: EP2 OUT }
    PUint8(PtrUInt(cfgBuf) + 28)^ := USB_EP_ATTR_BULK; { bmAttributes }
    PUint8(PtrUInt(cfgBuf) + 29)^ := 64; { wMaxPacketSize low }
    PUint8(PtrUInt(cfgBuf) + 30)^ := 0;  { wMaxPacketSize high }
    PUint8(PtrUInt(cfgBuf) + 31)^ := 0;  { bInterval }

    { Interface 1 at offset 32: class=$08 (mass storage), 1 endpoint }
    PUint8(PtrUInt(cfgBuf) + 32)^ := 9;  { bLength }
    PUint8(PtrUInt(cfgBuf) + 33)^ := USB_DESC_INTERFACE;
    PUint8(PtrUInt(cfgBuf) + 34)^ := 1;  { bInterfaceNumber }
    PUint8(PtrUInt(cfgBuf) + 36)^ := 1;  { bNumEndpoints }
    PUint8(PtrUInt(cfgBuf) + 37)^ := USB_CLASS_MASS_STORAGE; { bInterfaceClass }

    { Endpoint at offset 41: EP3 IN Bulk, maxpacket=512 }
    PUint8(PtrUInt(cfgBuf) + 41)^ := 7;  { bLength }
    PUint8(PtrUInt(cfgBuf) + 42)^ := USB_DESC_ENDPOINT;
    PUint8(PtrUInt(cfgBuf) + 43)^ := $83; { bEndpointAddress: EP3 IN }
    PUint8(PtrUInt(cfgBuf) + 44)^ := USB_EP_ATTR_BULK; { bmAttributes }
    PUint8(PtrUInt(cfgBuf) + 45)^ := 0;  { wMaxPacketSize low = 512 = $0200 }
    PUint8(PtrUInt(cfgBuf) + 46)^ := 2;  { wMaxPacketSize high }
    PUint8(PtrUInt(cfgBuf) + 47)^ := 0;  { bInterval }

    { --- usb_find_interface (first interface) --- }
    ifDesc := usb_find_interface(cfgBuf, 48);
    test.harness.Assert(@context, ifDesc <> nil, 'find_iface not nil');
    test.harness.Assert(@context, ifDesc^.bInterfaceNumber = 0, 'find_iface num=0');
    test.harness.Assert(@context, ifDesc^.bInterfaceClass = USB_CLASS_HID, 'find_iface class=HID');
    test.harness.Assert(@context, ifDesc^.bNumEndpoints = 2, 'find_iface numEPs=2');

    { --- usb_find_interface_n (second interface) --- }
    ifDesc := usb_find_interface_n(cfgBuf, 48, 1);
    test.harness.Assert(@context, ifDesc <> nil, 'find_iface_n(1) not nil');
    test.harness.Assert(@context, ifDesc^.bInterfaceNumber = 1, 'find_iface_n(1) num=1');
    test.harness.Assert(@context, ifDesc^.bInterfaceClass = USB_CLASS_MASS_STORAGE, 'find_iface_n(1) class=MSC');

    { --- usb_find_interface_n out of range --- }
    ifDesc := usb_find_interface_n(cfgBuf, 48, 2);
    test.harness.Assert(@context, ifDesc = nil, 'find_iface_n(2) nil (OOB)');

    { --- usb_count_endpoints for interface 0 at offset 9 --- }
    test.harness.Assert(@context, usb_count_endpoints(cfgBuf, 48, 9) = 2, 'count_eps iface0=2');

    { --- usb_count_endpoints for interface 1 at offset 32 --- }
    test.harness.Assert(@context, usb_count_endpoints(cfgBuf, 48, 32) = 1, 'count_eps iface1=1');

    { --- usb_find_endpoint: iface 0, EP index 0 (EP1 IN INT) --- }
    epDesc := usb_find_endpoint(cfgBuf, 48, 9, 0);
    test.harness.Assert(@context, epDesc <> nil, 'find_ep(0,0) not nil');
    test.harness.Assert(@context, epDesc^.bEndpointAddress = $81, 'find_ep(0,0) addr=$81');
    test.harness.Assert(@context, epDesc^.bmAttributes = USB_EP_ATTR_INTERRUPT, 'find_ep(0,0) attr=INT');
    test.harness.Assert(@context, epDesc^.wMaxPacketSize = 8, 'find_ep(0,0) maxpkt=8');
    test.harness.Assert(@context, epDesc^.bInterval = 10, 'find_ep(0,0) interval=10');

    { --- usb_find_endpoint: iface 0, EP index 1 (EP2 OUT BULK) --- }
    epDesc := usb_find_endpoint(cfgBuf, 48, 9, 1);
    test.harness.Assert(@context, epDesc <> nil, 'find_ep(0,1) not nil');
    test.harness.Assert(@context, epDesc^.bEndpointAddress = $02, 'find_ep(0,1) addr=$02');
    test.harness.Assert(@context, epDesc^.bmAttributes = USB_EP_ATTR_BULK, 'find_ep(0,1) attr=BULK');
    test.harness.Assert(@context, epDesc^.wMaxPacketSize = 64, 'find_ep(0,1) maxpkt=64');

    { --- usb_find_endpoint: iface 0, EP index 2 (out of range) --- }
    epDesc := usb_find_endpoint(cfgBuf, 48, 9, 2);
    test.harness.Assert(@context, epDesc = nil, 'find_ep(0,2) nil (OOB)');

    { --- usb_find_endpoint: iface 1, EP index 0 (EP3 IN BULK) --- }
    epDesc := usb_find_endpoint(cfgBuf, 48, 32, 0);
    test.harness.Assert(@context, epDesc <> nil, 'find_ep(1,0) not nil');
    test.harness.Assert(@context, epDesc^.bEndpointAddress = $83, 'find_ep(1,0) addr=$83');
    test.harness.Assert(@context, epDesc^.bmAttributes = USB_EP_ATTR_BULK, 'find_ep(1,0) attr=BULK');
    test.harness.Assert(@context, epDesc^.wMaxPacketSize = 512, 'find_ep(1,0) maxpkt=512');

    { --- nil buffer safety --- }
    test.harness.Assert(@context, usb_find_interface(nil, 48) = nil, 'find_iface nil buf');
    test.harness.Assert(@context, usb_count_endpoints(nil, 48, 9) = 0, 'count_eps nil buf');
    test.harness.Assert(@context, usb_find_endpoint(nil, 48, 9, 0) = nil, 'find_ep nil buf');

    kfree(void(cfgBuf));

    { Print summary }
    test.harness.Finish(@context);
end;

end.
