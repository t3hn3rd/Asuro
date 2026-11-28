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

{ Compose shared services with the i386 boot manager and platform commands. }
unit arch.x86.startup;

interface

implementation
uses
    app.edit, app.inio, proc.testprocs, driver.storage.test, arch.x86.cpu,
    driver.video, driver.video.vesa, driver.video.doublebuffer, driver.video.lvgl,
    driver.io.serial, io.syslog, driver.timer.rtc, memory.heap, proc.mgr,
    boot.services, boot.mgr;

procedure lateInit();
begin
    driver.video.vesa.init(@driver.video.register);
    driver.video.doublebuffer.init(@driver.video.register);

    io.syslog.logln('VIDEO', 'VESA Enable.');
    driver.video.enable('VESA');

    io.syslog.logln('VIDEO', 'Double Buffer Enable.');
    driver.video.enable('BASIC_DOUBLE_BUFFER');

    { Initialize LVGL early so the boot.splash screen can use it }
    io.syslog.logln('VIDEO', 'LVGL: INIT BEGIN.');
    lvgl_init(driver.video.frontBufferWidth, driver.video.frontBufferHeight);
    io.syslog.logln('VIDEO', 'LVGL: INIT END.');
end;

initialization
    boot.mgr.registerBoot('driver.timer.rtc', @driver.timer.rtc.init, 'Real Time Clock Driver', 'arch.x86.fault');
    boot.mgr.registerBoot('driver.io.serial', @driver.io.serial.init, 'Serial Interface', 'immediate');
    boot.mgr.registerBoot('io.syslog', @io.syslog.init, 'Syslog Interface', 'driver.io.serial');
    boot.mgr.registerBoot('memory.heap', @memory.heap.init, 'Heap Memory Manager', 'arch.*.memory.*');
    boot.services.registerServices(@lateInit, @proc.mgr.init);
end.
