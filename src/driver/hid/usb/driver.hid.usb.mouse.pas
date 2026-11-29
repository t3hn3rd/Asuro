// Copyright 2026 Aaron Hance
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// http://www.apache.org/licenses/LICENSE-2.0
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

{
    Driver->Bus->driver.bus.usb->USB_Mouse - driver.bus.usb HID Boot Mouse Class Driver.

    Registers with driver.mgr as a driver.bus.usb class driver matching
    HID boot driver.hid.mouse devices (class $03, subclass $01, protocol $02).
    Uses boot protocol with 3/4-byte reports.
    Integrates with driver.hid.mouse API for position/button/scroll state.

    @author(Kieron Morris <kjm@kieronmorris.me>)
    @author(Aaron Hance <ah@aaronhance.me>)
}
unit driver.hid.usb.mouse;

interface

uses
    driver.bus.usb.types,
    driver.bus.usb.core,
    driver.hid.mouse,
    driver.mgr,
    memory.heap,
    core.ds.lists,
    debug.tracer,
    io.syslog,
    core.strings,
    core.util, arch.platform.cpu, arch.platform.diagnostics;

procedure init;
procedure poll_mice;
procedure UnitTest;

implementation

uses boot.mgr,
    test.harness;

{ ========================= Constants ========================= }

const
    { HID Class Requests }
    HID_REQ_SET_PROTOCOL  = $0B;
    HID_REQ_SET_IDLE      = $0A;

    { HID Protocol Values }
    HID_PROTOCOL_BOOT     = 0;

    { Boot driver.hid.mouse report: at least 3 bytes, may have 4th for wheel }
    MOUSE_REPORT_SIZE     = 4;

    { Mouse button bits (byte 0 of boot report) }
    MOUSE_BTN_LEFT        = $01;
    MOUSE_BTN_RIGHT       = $02;
    MOUSE_BTN_MIDDLE      = $04;

    { Maximum simultaneous mice }
    MAX_USB_MICE          = 4; { Only used for unit test sizing }

{ ========================= Types ========================= }

type
    PUSBMouseData = ^TUSBMouseData;
    TUSBMouseData = record
        Device      : PUSBDevice;
        IntrEP      : TUSBEndpoint;
        HasIntrEP   : boolean;
        ReportBuf   : array[0..MOUSE_REPORT_SIZE-1] of uint8;
        Transfer    : PUSBTransfer;
        Active      : boolean;
        FailCount   : uint32;
        PrevLMB     : boolean;
        PrevRMB     : boolean;
        PosX        : sint32;
        PosY        : sint32;
    end;

{ ========================= Globals ========================= }

var
    MouseList : PLinkedListBase;

{ ========================= Helper Functions ========================= }

{ Extract signed X delta from boot driver.hid.mouse report byte 1. }
function mouse_delta_x(report : Pointer) : sint32;
var
    raw : uint8;
begin
    raw := PUint8(PtrUInt(report) + 1)^;
    if raw < 128 then
        mouse_delta_x := sint32(raw)
    else
        mouse_delta_x := sint32(raw) - 256;
end;

{ Extract signed Y delta from boot driver.hid.mouse report byte 2. }
function mouse_delta_y(report : Pointer) : sint32;
var
    raw : uint8;
begin
    raw := PUint8(PtrUInt(report) + 2)^;
    if raw < 128 then
        mouse_delta_y := sint32(raw)
    else
        mouse_delta_y := sint32(raw) - 256;
end;

{ Extract signed scroll delta from boot driver.hid.mouse report byte 3 (if present). }
function mouse_scroll(report : Pointer; reportLen : uint32) : sint32;
var
    raw : uint8;
begin
    mouse_scroll := 0;
    if reportLen < 4 then exit;
    raw := PUint8(PtrUInt(report) + 3)^;
    if raw < 128 then
        mouse_scroll := sint32(raw)
    else
        mouse_scroll := sint32(raw) - 256;
end;

{ Extract button state from boot driver.hid.mouse report byte 0. }
function mouse_buttons(report : Pointer) : uint8;
begin
    mouse_buttons := PUint8(report)^;
end;

{ ========================= Report Processing ========================= }

procedure process_report(ms : PUSBMouseData; reportLen : uint32);
var
    btns    : uint8;
    dx, dy  : sint32;
    scroll  : sint32;
    lmb, rmb : boolean;
    lmbDown, lmbUp : boolean;
    rmbDown, rmbUp : boolean;
begin
    btns := mouse_buttons(@ms^.ReportBuf[0]);
    dx   := mouse_delta_x(@ms^.ReportBuf[0]);
    dy   := mouse_delta_y(@ms^.ReportBuf[0]);
    scroll := mouse_scroll(@ms^.ReportBuf[0], reportLen);

    lmb := (btns AND MOUSE_BTN_LEFT) <> 0;
    rmb := (btns AND MOUSE_BTN_RIGHT) <> 0;

    { Update position }
    ms^.PosX := ms^.PosX + dx;
    ms^.PosY := ms^.PosY + dy;
    driver.hid.mouse.setMousePos(ms^.PosX, ms^.PosY);
    { Re-read clamped position back }
    ms^.PosX := driver.hid.mouse.getMouseX;
    ms^.PosY := driver.hid.mouse.getMouseY;

    { Detect button transitions }
    lmbDown := lmb and (not ms^.PrevLMB);
    lmbUp   := (not lmb) and ms^.PrevLMB;
    rmbDown := rmb and (not ms^.PrevRMB);
    rmbUp   := (not rmb) and ms^.PrevRMB;

    { Update button state }
    if lmbDown then begin
        driver.hid.mouse.setMouseLMB(true);
        driver.hid.mouse.fireMouseEvent(MOUSE_DOWN_LEFT);
    end;
    if lmbUp then begin
        driver.hid.mouse.setMouseLMB(false);
        driver.hid.mouse.fireMouseEvent(MOUSE_CLICK_LEFT);
        driver.hid.mouse.fireMouseEvent(MOUSE_UP_LEFT);
    end;
    if rmbDown then begin
        driver.hid.mouse.setMouseRMB(true);
        driver.hid.mouse.fireMouseEvent(MOUSE_DOWN_RIGHT);
    end;
    if rmbUp then begin
        driver.hid.mouse.setMouseRMB(false);
        driver.hid.mouse.fireMouseEvent(MOUSE_CLICK_RIGHT);
        driver.hid.mouse.fireMouseEvent(MOUSE_UP_RIGHT);
    end;

    { Scroll wheel }
    if scroll <> 0 then begin
        driver.hid.mouse.addScroll(scroll);
    end;

    { Fire move event if there was movement }
    if (dx <> 0) or (dy <> 0) then begin
        driver.hid.mouse.fireMouseEvent(MOUSE_MOVE);
    end;

    ms^.PrevLMB := lmb;
    ms^.PrevRMB := rmb;
end;

{ ========================= Polling ========================= }

{ ========================= Disconnect Handler ========================= }

procedure unload(dev : PUSBDevice);
var
    i    : uint32;
    ms   : PUSBMouseData;
    cnt  : uint32;
begin
    if MouseList = nil then exit;
    cnt := LL_Size(MouseList);
    i := 0;
    while i < cnt do begin
        ms := PUSBMouseData(LL_Get(MouseList, i));
        if (ms <> nil) and (ms^.Device = dev) then begin
            io.syslog.logln('USBMouse', 'Device disconnected, deactivating.');
            if ms^.Transfer <> nil then begin
                kfree(void(ms^.Transfer));
                ms^.Transfer := nil;
            end;
            ms^.Device := nil;
            ms^.Active := false;
            LL_Delete(MouseList, i);
            dec(cnt);
        end else
            inc(i);
    end;
end;

procedure poll_mice;
var
    i      : uint32;
    cnt    : uint32;
    ms     : PUSBMouseData;
    repLen : uint32;
begin
    if MouseList = nil then exit;
    cnt := LL_Size(MouseList);
    i := 0;
    while i < cnt do begin
        ms := PUSBMouseData(LL_Get(MouseList, i));
        if (ms = nil) or (not ms^.Active) or (not ms^.HasIntrEP) or (ms^.Device = nil) then begin
            inc(i);
            continue;
        end;

        if ms^.Transfer <> nil then begin
            if ms^.Transfer^.Status = tsSuccess then begin
                { Determine actual report length }
                ms^.FailCount := 0;
                repLen := ms^.Transfer^.ActualLen;
                if repLen < 3 then repLen := 3;
                if repLen > MOUSE_REPORT_SIZE then repLen := MOUSE_REPORT_SIZE;
                process_report(ms, repLen);
                { Free old transfer and resubmit }
                kfree(void(ms^.Transfer));
                ms^.Transfer := usb_interrupt_transfer(
                    ms^.Device, @ms^.IntrEP,
                    @ms^.ReportBuf[0], MOUSE_REPORT_SIZE);
            end else if (ms^.Transfer^.Status <> tsInProgress) and
                        (ms^.Transfer^.Status <> tsNotStarted) then begin
                { Transfer failed }
                inc(ms^.FailCount);
                kfree(void(ms^.Transfer));
                if ms^.FailCount >= 3 then begin
                    io.syslog.logln('USBMouse', 'Too many failures, deactivating.');
                    ms^.Transfer := nil;
                    ms^.Active := false;
                    ms^.Device := nil;
                    LL_Delete(MouseList, i);
                    dec(cnt);
                    continue;
                end else begin
                    ms^.Transfer := usb_interrupt_transfer(
                        ms^.Device, @ms^.IntrEP,
                        @ms^.ReportBuf[0], MOUSE_REPORT_SIZE);
                end;
            end;
        end;
        inc(i);
    end;
end;

{ ========================= Driver Load ========================= }

function load(ptr : void) : boolean;
var
    dev    : PUSBDevice;
    ms     : PUSBMouseData;
    status : TUSBTransferStatus;
    i      : uint32;
begin
    push_trace('driver.hid.usb.mouse.load');
    load := false;

    dev := PUSBDevice(ptr);
    if dev = nil then begin
        pop_trace;
        exit;
    end;

    io.syslog.logln('USBMouse', 'Configuring driver.bus.usb mouse...');

    ms := PUSBMouseData(LL_Add(MouseList));
    ms^.Device    := dev;
    ms^.HasIntrEP := false;
    ms^.Active    := false;
    ms^.Transfer  := nil;
    ms^.FailCount := 0;
    ms^.PrevLMB   := false;
    ms^.PrevRMB   := false;
    ms^.PosX      := driver.hid.mouse.getMouseX;
    ms^.PosY      := driver.hid.mouse.getMouseY;

    { Clear report buffer }
    for i := 0 to MOUSE_REPORT_SIZE - 1 do
        ms^.ReportBuf[i] := 0;

    { SET_PROTOCOL(Boot) }
    status := usb_control_msg(dev,
        USB_REQTYPE_DIR_OUT OR USB_REQTYPE_TYPE_CLASS OR USB_REQTYPE_REC_INTERFACE,
        HID_REQ_SET_PROTOCOL,
        HID_PROTOCOL_BOOT,
        0,
        nil, 0);
    if status <> tsSuccess then begin
        io.syslog.logln('USBMouse', 'SET_PROTOCOL(Boot) failed, continuing anyway.');
    end;

    { SET_IDLE(0) }
    status := usb_control_msg(dev,
        USB_REQTYPE_DIR_OUT OR USB_REQTYPE_TYPE_CLASS OR USB_REQTYPE_REC_INTERFACE,
        HID_REQ_SET_IDLE,
        0,
        0,
        nil, 0);
    if status <> tsSuccess then begin
        io.syslog.logln('USBMouse', 'SET_IDLE failed, continuing anyway.');
    end;

    { Find the interrupt IN endpoint }
    for i := 0 to dev^.NumEndpoints - 1 do begin
        if (dev^.Endpoints[i].PipeType = ptInterrupt) and
           (dev^.Endpoints[i].Direction = dirIn) then begin
            ms^.IntrEP    := dev^.Endpoints[i];
            ms^.HasIntrEP := true;
            break;
        end;
    end;

    if not ms^.HasIntrEP then begin
        io.syslog.logln('USBMouse', 'No interrupt IN endpoint found.');
        pop_trace;
        exit;
    end;

    { Start first interrupt transfer }
    ms^.Transfer := usb_interrupt_transfer(
        dev, @ms^.IntrEP,
        @ms^.ReportBuf[0], MOUSE_REPORT_SIZE);

    { Register disconnect callback }
    dev^.fnDisconnect := TUSBDisconnectCallback(@unload);

    ms^.Active := true;

    io.syslog.log('USBMouse', 'Mouse ready (EP');
    io.syslog.writeint(ms^.IntrEP.Address);
    io.syslog.writestring(', MaxPkt=');
    io.syslog.writeint(ms^.IntrEP.MaxPacket);
    io.syslog.writestringln(').');
    load := true;
    pop_trace;
end;

{ ========================= Init ========================= }

procedure init;
var
    MouseID : TDeviceIdentifier;
begin
    push_trace('driver.hid.usb.mouse.init');
    io.syslog.logln('USBMouse', 'INIT BEGIN.');

    MouseList := LL_New(sizeof(TUSBMouseData));

    { Register as a driver.bus.usb class driver matching HID boot driver.hid.mouse }
    { id2 = bInterfaceClass = $03 (HID) }
    { id3 = bInterfaceSubClass = $01 (Boot) }
    { id4 = bInterfaceProtocol = $02 (Mouse) }
    MouseID.Bus := biUSB;
    MouseID.id0 := idANY;                 { Any VID:PID }
    MouseID.id1 := $FFFFFFFF;             { Any device class }
    MouseID.id2 := USB_CLASS_HID;         { bInterfaceClass = $03 }
    MouseID.id3 := USB_HID_SUBCLASS_BOOT; { bInterfaceSubClass = $01 }
    MouseID.id4 := USB_HID_PROTO_MOUSE;   { bInterfaceProtocol = $02 }
    MouseID.ex  := nil;

    driver.mgr.register_driver('driver.bus.usb Mouse Driver', @MouseID, @load);

    { Register completion hook so HC ISRs trigger driver.hid.mouse polling }
    driver.bus.usb.core.register_completion_hook(driver.bus.usb.core.TUSBCompletionHook(@poll_mice));

    io.syslog.logln('USBMouse', 'INIT END.');
    pop_trace;
end;

{ ========================= Unit Tests ========================= }

procedure UnitTest;
var
    context : TTestContext;
    report : array[0..3] of uint8;
    dx, dy, sc : sint32;
    btns   : uint8;

begin
    test.harness.Start(@context, 'driver.hid.usb.mouse');

    { === Constants === }
    test.harness.Assert(@context, MOUSE_BTN_LEFT = $01, 'BTN_LEFT bit');
    test.harness.Assert(@context, MOUSE_BTN_RIGHT = $02, 'BTN_RIGHT bit');
    test.harness.Assert(@context, MOUSE_BTN_MIDDLE = $04, 'BTN_MIDDLE bit');
    test.harness.Assert(@context, MOUSE_REPORT_SIZE = 4, 'report size');
    test.harness.Assert(@context, HID_REQ_SET_PROTOCOL = $0B, 'SET_PROTOCOL code');
    test.harness.Assert(@context, HID_PROTOCOL_BOOT = 0, 'BOOT protocol');

    { === Delta X extraction === }
    { Positive X }
    report[0] := 0; report[1] := 10; report[2] := 0; report[3] := 0;
    dx := mouse_delta_x(@report[0]);
    test.harness.Assert(@context, dx = 10, 'delta_x positive 10');

    { Negative X (-5 = 251 unsigned) }
    report[1] := 251;
    dx := mouse_delta_x(@report[0]);
    test.harness.Assert(@context, dx = -5, 'delta_x negative -5');

    { Zero X }
    report[1] := 0;
    dx := mouse_delta_x(@report[0]);
    test.harness.Assert(@context, dx = 0, 'delta_x zero');

    { Max positive X (127) }
    report[1] := 127;
    dx := mouse_delta_x(@report[0]);
    test.harness.Assert(@context, dx = 127, 'delta_x max positive');

    { Max negative X (-128 = 128 unsigned) }
    report[1] := 128;
    dx := mouse_delta_x(@report[0]);
    test.harness.Assert(@context, dx = -128, 'delta_x max negative');

    { === Delta Y extraction === }
    report[1] := 0;

    { Positive Y }
    report[2] := 20;
    dy := mouse_delta_y(@report[0]);
    test.harness.Assert(@context, dy = 20, 'delta_y positive 20');

    { Negative Y (-10 = 246 unsigned) }
    report[2] := 246;
    dy := mouse_delta_y(@report[0]);
    test.harness.Assert(@context, dy = -10, 'delta_y negative -10');

    { Zero Y }
    report[2] := 0;
    dy := mouse_delta_y(@report[0]);
    test.harness.Assert(@context, dy = 0, 'delta_y zero');

    { === Scroll extraction === }
    { Scroll up (+1) }
    report[3] := 1;
    sc := mouse_scroll(@report[0], 4);
    test.harness.Assert(@context, sc = 1, 'scroll up +1');

    { Scroll down (-1 = 255 unsigned) }
    report[3] := 255;
    sc := mouse_scroll(@report[0], 4);
    test.harness.Assert(@context, sc = -1, 'scroll down -1');

    { No scroll byte (3-byte report) }
    sc := mouse_scroll(@report[0], 3);
    test.harness.Assert(@context, sc = 0, 'scroll 3-byte report = 0');

    { Zero scroll }
    report[3] := 0;
    sc := mouse_scroll(@report[0], 4);
    test.harness.Assert(@context, sc = 0, 'scroll zero');

    { === Button extraction === }
    report[0] := MOUSE_BTN_LEFT;
    btns := mouse_buttons(@report[0]);
    test.harness.Assert(@context, (btns AND MOUSE_BTN_LEFT) <> 0, 'LMB set');
    test.harness.Assert(@context, (btns AND MOUSE_BTN_RIGHT) = 0, 'RMB clear');
    test.harness.Assert(@context, (btns AND MOUSE_BTN_MIDDLE) = 0, 'MMB clear');

    report[0] := MOUSE_BTN_LEFT OR MOUSE_BTN_RIGHT;
    btns := mouse_buttons(@report[0]);
    test.harness.Assert(@context, (btns AND MOUSE_BTN_LEFT) <> 0, 'LMB+RMB: LMB set');
    test.harness.Assert(@context, (btns AND MOUSE_BTN_RIGHT) <> 0, 'LMB+RMB: RMB set');

    report[0] := MOUSE_BTN_MIDDLE;
    btns := mouse_buttons(@report[0]);
    test.harness.Assert(@context, (btns AND MOUSE_BTN_MIDDLE) <> 0, 'MMB set');
    test.harness.Assert(@context, (btns AND MOUSE_BTN_LEFT) = 0, 'MMB: LMB clear');

    report[0] := $07; { all buttons }
    btns := mouse_buttons(@report[0]);
    test.harness.Assert(@context, (btns AND MOUSE_BTN_LEFT) <> 0, 'all: LMB set');
    test.harness.Assert(@context, (btns AND MOUSE_BTN_RIGHT) <> 0, 'all: RMB set');
    test.harness.Assert(@context, (btns AND MOUSE_BTN_MIDDLE) <> 0, 'all: MMB set');

    report[0] := 0;
    btns := mouse_buttons(@report[0]);
    test.harness.Assert(@context, btns = 0, 'no buttons');

    { === Combined report === }
    report[0] := MOUSE_BTN_LEFT; report[1] := 5; report[2] := 250; report[3] := 1;
    btns := mouse_buttons(@report[0]);
    dx := mouse_delta_x(@report[0]);
    dy := mouse_delta_y(@report[0]);
    sc := mouse_scroll(@report[0], 4);
    test.harness.Assert(@context, (btns AND MOUSE_BTN_LEFT) <> 0, 'combined: LMB');
    test.harness.Assert(@context, dx = 5, 'combined: dx=5');
    test.harness.Assert(@context, dy = -6, 'combined: dy=-6');
    test.harness.Assert(@context, sc = 1, 'combined: scroll=1');

    test.harness.Finish(@context);
end;

initialization
    boot.mgr.registerBoot('driver.hid.usb.mouse', @init, 'USB Mouse Driver', BOOT_MGR_BARRIER_DEVICE);

end.
