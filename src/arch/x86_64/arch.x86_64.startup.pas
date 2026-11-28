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

unit arch.x86_64.startup;

interface

procedure kmain(info: pointer; magic: uint32); cdecl;

implementation

uses
    {$if defined(ASURO_TEST_STORAGE) and not defined(UNIT_TESTS)}arch.x86_64.regression,{$endif}
    app.wasm.runner, driver.timer.rtc, driver.video.lvgl, driver.video,
    driver.video.doublebuffer, core.gfx.color, arch.platform.cpu, arch.platform.memory,
    proc.types, arch.common.legacyirq, io.syslog, driver.io.serial,
    driver.storage.fdtable,
    arch.x86_64.proc.sched,
    proc.mgr,
    arch.x86_64.proc.context,
    arch.x86_64.irq,
    memory.heap,
    debug.early,
    arch.x86_64.debug,
    arch.x86_64.isr,
    boot.multiboot, boot.mgr, boot.services,
    arch.x86_64.memory.physical,
    arch.x86_64.memory.virtual;

var
    initializationCount: uint32;

function long_mode_active: boolean; assembler; nostackframe;
asm
    mov ecx, $C0000080
    rdmsr
    shr eax, 10
    and eax, 1
end;

procedure init_video;
var
    info: Pmultiboot_info_t;
    framebuffer: pointer;
    bytes: SizeUInt;
begin
    info := boot.multiboot.multibootinfo;
    if (info^.flags and (1 shl 12) = 0) or
       (info^.framebuffer_bpp <> 32) or
       (info^.framebuffer_width = 0) or (info^.framebuffer_height = 0) or
       (info^.framebuffer_pitch < uint64(info^.framebuffer_width) * 4) then begin
        puts('FAIL: boot framebuffer geometry'#13#10);
        exit;
    end;
    bytes := SizeUInt(info^.framebuffer_pitch) * info^.framebuffer_height;
    framebuffer := arch.platform.memory.mapDevice(info^.framebuffer_addr, bytes);
    if framebuffer = nil then begin
        puts('FAIL: boot framebuffer mapping'#13#10);
        exit;
    end;
    driver.video.doublebuffer.init(@driver.video.register);
    driver.video.reinit(PtrUInt(framebuffer), info^.framebuffer_width,
        info^.framebuffer_height, info^.framebuffer_pitch, info^.framebuffer_bpp);
    driver.video.DrawString(32, 32, 'Asuro x86-64', core.gfx.color.white);
    driver.video.Flush;
    driver.video.lvgl.lvgl_init(info^.framebuffer_width, info^.framebuffer_height);
    driver.video.lvgl.lvgl_handler;
    driver.video.Flush;
    puts('PASS: native framebuffer and double buffer initialized'#13#10);
end;

procedure finishDesktop;
begin
    {$ifdef UNIT_TESTS}
    app.wasm.runner.UnitTest;
    {$endif}
    driver.video.lvgl.lvgl_handler;
    driver.video.Flush;
    {$ifdef ASURO_TEST_UD}
    arch.x86_64.isr.testFatal(6);
    {$endif}
    {$ifdef ASURO_TEST_PF}
    arch.x86_64.isr.testFatal(14);
    {$endif}
    {$ifdef ASURO_TEST_DF}
    arch.x86_64.isr.testFatal(8);
    {$endif}
end;

{$if defined(ASURO_TEST_STORAGE) and not defined(UNIT_TESTS)}
procedure verifyStorage(ctx: PProcessContext);
begin
    arch.x86_64.regression.validateStorage;
end;
{$endif}

procedure finish_boot;
begin
    if not boot.mgr.runChecked then begin
        puts('FAIL: unresolved native boot dependency'#13#10);
        bootstrap_halt;
    end;
    {$ifndef TEST_ONLY}
    finishDesktop;
    puts('ASURO x86_64: desktop ready'#13#10);
    {$endif}
end;

procedure initProcesses;
{$ifdef UNIT_TESTS}
var flags: PtrUInt;
    masterMask, slaveMask: uint8;
{$endif}
begin
    proc.mgr.init;
    {$ifdef UNIT_TESTS}
    flags := arch.platform.cpu.lock;
    masterMask := arch.platform.cpu.inb($21);
    slaveMask := arch.platform.cpu.inb($A1);
    arch.x86_64.proc.sched.init;
    arch.x86_64.proc.sched.UnitTest;
    arch.x86_64.proc.context.setSelector(nil, 0);
    arch.common.legacyirq.masks(masterMask, slaveMask);
    arch.platform.cpu.unlock(flags);
    {$endif}
end;

procedure kmain(info: pointer; magic: uint32); cdecl; [public, alias: 'kmain'];
var
    wide: PtrUInt;
begin
    boot.multiboot.multibootinfo := Pmultiboot_info_t(info);
    arch.x86_64.debug.init;
    driver.io.serial.initSecondaryPorts;
    arch.x86_64.isr.init;
    io.syslog.init;
    system.init;
    system.init;
    if initializationCount <> 1 then begin
        puts('FAIL: unit initialization dispatch'#13#10);
        bootstrap_halt;
    end;
    puts('PASS: native unit initialization runs once'#13#10);
    puts('ASURO x86_64: entered Pascal'#13#10);
    if (magic <> $2BADB002) or (info = nil) then begin
        puts('FAIL: Multiboot handoff'#13#10);
        bootstrap_halt;
    end;
    if (sizeof(pointer) <> 8) or (sizeof(PtrUInt) <> 8) or
       (sizeof(SizeUInt) <> 8) or (sizeof(uint32) <> 4) then begin
        puts('FAIL: native type widths'#13#10);
        bootstrap_halt;
    end;
    wide := PtrUInt($100000000) + PtrUInt(magic);
    if (wide shr 32 <> 1) or not long_mode_active then begin
        puts('FAIL: long mode or 64-bit arithmetic'#13#10);
        bootstrap_halt;
    end;
    puts('PASS: long mode, Multiboot handoff, 64-bit Pascal types'#13#10);
    {$ifdef UNIT_TESTS}
    arch.x86_64.isr.UnitTest;
    {$endif}
    arch.x86_64.memory.physical.init(Pmultiboot_info_t(info));
    {$ifdef UNIT_TESTS}
    arch.x86_64.memory.physical.UnitTest(Pmultiboot_info_t(info));
    {$endif}
    arch.x86_64.memory.virtual.init;
    {$ifdef UNIT_TESTS}
    arch.x86_64.memory.virtual.UnitTest;
    {$endif}
    memory.heap.init;
    {$ifdef UNIT_TESTS}
    memory.heap.UnitTest;
    {$endif}
    arch.platform.cpu.initCPUClock;
    arch.x86_64.irq.init;
    {$ifdef UNIT_TESTS}
    arch.x86_64.irq.UnitTest;
    arch.x86_64.proc.context.UnitTest;
    driver.storage.fdtable.UnitTest;
    {$endif}
    { Device initialization needs IRQ delivery. Install the process selector
      only after the boot graph returns, just as i386 does. }
    arch.common.legacyirq.masks($FE, $FF);
    asm
        sti
    end;
    finish_boot;
    {$if defined(ASURO_TEST_STORAGE) and not defined(UNIT_TESTS)}
    if proc.mgr.create('storage.verify', @verifyStorage, nil, 1) = nil then begin
        puts('FAIL: storage test process allocation'#13#10);
        bootstrap_halt;
    end;
    {$endif}
    asm
        cli
    end;
    arch.x86_64.proc.sched.init;
    asm
        sti
    end;
    while true do begin
        asm
            hlt
        end;
    end;
end;

initialization
    inc(initializationCount);
    boot.mgr.registerBoot('memory.heap', nil, 'Heap ready', BOOT_MGR_BARRIER_EARLY);
    boot.mgr.registerBoot('io.syslog', nil, 'Early serial ready', nil);
    boot.mgr.registerBoot('driver.timer.rtc', @driver.timer.rtc.init, 'Real Time Clock Driver', BOOT_MGR_BARRIER_EARLY);

    boot.services.registerServices(@init_video, @initProcesses);
end.
