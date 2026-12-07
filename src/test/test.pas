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
    @author(Aaron Hance <ah@aaronhance.me>)
}
unit test;

interface

uses
    boot.mgr,
    io.syslog,
    test.harness;

procedure init();
procedure runAllTests();

implementation

uses
    {$IFDEF TEST_ONLY}
    arch.x86.power, proc.mgr, proc.types,
    {$ENDIF}
    core.strings,
    core.strings.helpers,
    app.diskutil,
    app.filebrowser.bookmarks,
    app.filebrowser.preview,
    app.filebrowser,
    driver.bus.usb.types,
    driver.bus.usb.core,
    driver.bus.usb.uhci,
    driver.bus.usb.ohci,
    driver.bus.usb.ehci,
    driver.bus.usb.xhci,
    driver.bus.usb.hub,
    driver.hid.usb.keyboard,
    driver.hid.usb.mouse,
    core.ds.fifo,
    core.ds.cfifo,
    core.ds.cfifols,
    core.ds.lifo,
    core.ds.circ,
    wasm.test,
    core.ds.minh,
    core.ds.maxh,
    core.ds.prio,
    driver.storage.vfs.tests,
    driver.storage.test,
    driver.storage.bench,
    driver.storage.bench.clock,
    driver.storage.metatest,
    driver.storage.perftest,
    driver.storage.ctl.ahci,
    driver.storage.ctl.usb,
    core.comp.lzw,
    core.comp.lz4,
    core.comp.deflate,
    core.enc.fnv1a,
    core.enc.djb2,
    core.ds.bloom,
    core.fmt.png,
    core.fmt.targa,
    core.fmt.json,
    core.fmt.cbor.tests,
    driver.storage.fs.event,
    driver.storage.fs.registry,
    svc.cfgd,
    svc.regd;

procedure init();
begin
    { Initialize the test harness }
    test.harness.init;
end;

procedure runAllTests();
begin
    io.syslog.logln('test', 'Running all standard unit tests...');

    { Run unit tests }
    core.strings.UnitTest;
    core.strings.helpers.UnitTest;
    app.diskutil.UnitTest;
    app.filebrowser.bookmarks.UnitTest;
    app.filebrowser.UnitTest;
    app.filebrowser.preview.UnitTest;
    driver.bus.usb.types.UnitTest;
    driver.bus.usb.core.UnitTest;
    driver.bus.usb.uhci.UnitTest;
    driver.bus.usb.ohci.UnitTest;
    driver.bus.usb.ehci.UnitTest;
    driver.bus.usb.xhci.UnitTest;
    driver.bus.usb.hub.UnitTest;
    driver.hid.usb.keyboard.UnitTest;
    driver.hid.usb.mouse.UnitTest;
    core.ds.fifo.UnitTest;
    core.ds.cfifo.UnitTest;
    core.ds.cfifols.UnitTest;
    core.ds.lifo.UnitTest;
    core.ds.circ.UnitTest;
    wasm.test.run_all_tests;
    core.ds.minh.UnitTest;
    core.ds.maxh.UnitTest;
    core.ds.prio.UnitTest;
    driver.storage.vfs.tests.UnitTest;
    driver.storage.test.UnitTest;
    driver.storage.ctl.ahci.UnitTest;
    driver.storage.ctl.usb.UnitTest;
    core.comp.lzw.UnitTest;
    core.comp.lz4.UnitTest;
    core.comp.deflate.UnitTest;
    core.fmt.png.UnitTest;
    core.fmt.targa.UnitTest;
    core.enc.fnv1a.UnitTest;
    core.enc.djb2.UnitTest;
    core.ds.bloom.UnitTest;
    driver.storage.fs.event.UnitTest;
    svc.cfgd.UnitTest;
end;

procedure runComplexTests();
begin
    io.syslog.logln('test', 'Running complex unit tests...');

    { Run complex unit tests }
    core.fmt.json.UnitTest;
    core.fmt.cbor.tests.UnitTest;
    svc.regd.UnitTest;
    driver.storage.fs.registry.UnitTest;
    driver.storage.bench.clock.UnitTest;
    driver.storage.bench.UnitTest;
    driver.storage.metatest.UnitTest;
    driver.storage.perftest.UnitTest;
end;

{$IFDEF TEST_ONLY}
procedure finishScheduledTests(ctx : PProcessContext);
begin
    driver.storage.vfs.tests.TestScheduledCallbacks;
    driver.storage.metatest.TestWatchVolume;
    io.syslog.logln('test', 'Unit tests finished.');
    test.harness.print;
    arch.x86.power.powerOff;
end;
{$ENDIF}

procedure finish();
begin
    {$IFDEF TEST_ONLY}
    if proc.mgr.create('scheduled-tests', @finishScheduledTests, nil, 1) <> nil then exit;
    io.syslog.logln('test', 'Failed to create scheduled test process.');
    arch.x86.power.powerOff;
    {$ELSE}
    io.syslog.logln('test', 'Unit tests finished.');
    test.harness.print;
    {$ENDIF}
end;

initialization
    {$IFDEF UNIT_TESTS}
        boot.mgr.registerBoot('asuro.test.init', @init, 'Initialize Test Framework', BOOT_MGR_BARRIER_MID);
        boot.mgr.registerBoot('asuro.test.run.standard', @runAllTests, 'Run Unit Tests', BOOT_MGR_BARRIER_LATE);
        {$IFDEF UNIT_TESTS_COMPLEX}
            boot.mgr.registerBoot('asuro.test.run.complex', @runComplexTests, 'Run Complex Unit Tests', 'asuro.test.run.standard');
        {$ENDIF}
        boot.mgr.registerBoot('asuro.test.finish', @finish, 'Finish Unit Tests', 'asuro.test.run.*');
    {$ENDIF}

end.
