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
    Register and run the kernel test suites for the selected build profile.

    @author(Aaron Hance <ah@aaronhance.me>)
}
unit test;

{$if defined(CPUX86_64) and defined(UNIT_TESTS) and (defined(UNIT_TESTS_COMPLEX) or defined(ASURO_TEST_STORAGE))}
{$define SCHEDULED_STORAGE_TESTS}
{$endif}

interface

uses
    boot.mgr,
    io.syslog,
    test.harness;

procedure init();
procedure runAllTests();

implementation

uses
    proc.mgr,
    {$ifdef SCHEDULED_STORAGE_TESTS}proc.types, arch.platform.diagnostics,{$endif}
    {$IFDEF TEST_ONLY}
    arch.common.power,
    {$ENDIF}
    {$if defined(CPUX86_64) and defined(UNIT_TESTS)}arch.x86_64.regression,{$endif}
    {$if defined(CPUX86_64) and defined(UNIT_TESTS_COMPLEX)}arch.x86_64.test.storage,{$endif}
    core.strings,
    core.strings.helpers,
    core.ds.lists,
    core.ds.hashmap,
    driver.storage.iorequest, driver.storage.path, driver.storage.fs.mgr,
    driver.net.dev.e1000,
    app.diskutil, app.base64, app.filebrowser,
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
    {$ifdef UNIT_TESTS}boot.splash, core.version, io.stdio,{$endif}
    {$if defined(UNIT_TESTS) and (defined(TEST_ONLY) or not defined(CPUX86_64))}
    wasm.test, wasm.test.framework, arch.platform.memory,
    {$endif}
    core.ds.minh,
    core.ds.maxh,
    core.ds.prio,
    driver.storage.vfs,
    {$ifndef CPUX86_64}driver.storage.test,{$endif}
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
    core.enc.djb2, core.enc.sha1,
    core.ds.bloom,
    core.fmt.png,
    core.fmt.json,
    core.fmt.cbor.tests;

procedure init();
begin
    { Initialize the test harness }
    test.harness.init;
end;

{$if defined(UNIT_TESTS) and (defined(TEST_ONLY) or not defined(CPUX86_64))}
procedure runWasmTests;
var ctx: TTestContext;
begin
    {$ifdef CPUX86_64}
    { The upstream binary fixtures retain their VM stacks until shutdown. }
    if arch.platform.memory.freePhysicalBytes < (uint64(1) shl 30) then begin
        io.syslog.logln('test', 'SKIP: upstream WASM suite requires 1 GiB free');
        exit;
    end;
    {$endif}
    test.harness.Start(@ctx, 'wasm.test');
    wasm.test.run_all_tests;
    test.harness.Assert(@ctx, TotalTests > 0, 'upstream tests executed');
    test.harness.Assert(@ctx, FailedTests = 0, 'upstream tests passed');
    test.harness.Finish(@ctx);
end;
{$endif}

{$ifdef UNIT_TESTS}
function commandPrints(name, expected: pchar): boolean;
var cmd: PCommand; output: POutBuf;
begin
    commandPrints := false;
    cmd := findCommand(name);
    if cmd = nil then exit;
    output := createOutBuf(128);
    if output = nil then exit;
    cmd^.method(nil, nil, output, nil);
    commandPrints := stringContains(output^.buf, expected);
    freeOutBuf(output);
end;
{$endif}

procedure runAllTests();
{$ifdef UNIT_TESTS}var ctx: TTestContext;{$endif}
begin
    io.syslog.logln('test', 'Running all standard unit tests...');

    { Run unit tests }
    {$if defined(CPUX86_64) and defined(UNIT_TESTS)}arch.x86_64.regression.UnitTest;{$endif}
    core.strings.UnitTest;
    core.strings.helpers.UnitTest;
    core.ds.lists.TestAllLists;
    core.ds.hashmap.UnitTest;
    driver.storage.iorequest.UnitTest;
    driver.storage.path.UnitTest;
    driver.storage.fs.mgr.UnitTest;
    driver.net.dev.e1000.UnitTest;
    app.diskutil.UnitTest;
    app.base64.UnitTest;
    app.filebrowser.UnitTest;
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
    {$ifdef UNIT_TESTS}
    boot.splash.UnitTest;
    test.harness.Start(@ctx, 'boot.services');
    test.harness.Assert(@ctx, (findCommand('PS') <> nil) and (proc.mgr.findByName('gfxd') <> nil),
                        'application commands and graphics process are ready during late boot');
    test.harness.Finish(@ctx);
    test.harness.Start(@ctx, 'io.console.commands');
    test.harness.Assert(@ctx, commandPrints('VERSION', 'Asuro Version:'), 'VERSION output');
    test.harness.Assert(@ctx, stringContains(core.version.NASM_VERSION, '.') and
        commandPrints('VERSION', 'NASM - Version: ' + core.version.NASM_VERSION), 'VERSION prints complete NASM version');
    test.harness.Assert(@ctx, commandPrints('VERSION', 'Ninja - Version: ' + core.version.NINJA_VERSION), 'VERSION prints build runner');
    test.harness.Assert(@ctx, commandPrints('CPU', ' MHz ('), 'CPU prints clock frequency and source');
    test.harness.Assert(@ctx, commandPrints('TIME', 'Weekday:'), 'TIME output');
    test.harness.Assert(@ctx, findCommand('REBOOT') <> nil, 'REBOOT registered');
    test.harness.Assert(@ctx, commandPrints('CPU', 'CPU Capabilities:'), 'CPU output');
    test.harness.Finish(@ctx);

    {$endif}
    core.ds.minh.UnitTest;
    core.ds.maxh.UnitTest;
    core.ds.prio.UnitTest;
    driver.storage.vfs.UnitTest;
    {$ifndef CPUX86_64}driver.storage.test.UnitTest;{$endif}
    driver.storage.ctl.ahci.UnitTest;
    driver.storage.ctl.usb.UnitTest;
    core.comp.lzw.UnitTest;
    core.comp.lz4.UnitTest;
    core.comp.deflate.UnitTest;
    core.fmt.png.UnitTest;
    core.enc.fnv1a.UnitTest;
    core.enc.djb2.UnitTest;
    core.enc.sha1.UnitTest;
    core.ds.bloom.UnitTest;
end;

procedure runComplexTests();
begin
    io.syslog.logln('test', 'Running complex unit tests...');

    { Run complex unit tests }
    core.fmt.json.UnitTest;
    core.fmt.cbor.tests.UnitTest;
    driver.storage.bench.clock.UnitTest;
    driver.storage.bench.UnitTest;
    {$ifndef SCHEDULED_STORAGE_TESTS}driver.storage.metatest.UnitTest;{$endif}
    driver.storage.perftest.UnitTest;
end;

procedure finish();
begin
    {$if defined(UNIT_TESTS) and (defined(TEST_ONLY) or not defined(CPUX86_64))}runWasmTests;{$endif}
    { Finished }
    io.syslog.logln('test', 'Unit tests finished.');

    { Print the test harness results }
    test.harness.print;
    {$IFDEF TEST_ONLY}
        arch.common.power.powerOff;
    {$ENDIF}
end;

{$ifdef SCHEDULED_STORAGE_TESTS}
procedure runStorageTests(ctx: PProcessContext);
{$ifdef UNIT_TESTS_COMPLEX}var commandContext: TTestContext;{$endif}
begin
    {$ifdef ASURO_TEST_STORAGE}
    arch.x86_64.regression.validateStorage;
    {$endif}
    {$ifdef UNIT_TESTS_COMPLEX}
    test.harness.Start(@commandContext, 'storage.commands');
    test.harness.Assert(@commandContext, commandPrints('STORMETA', 'results written to serial log'),
                        'registered STORMETA command runs the storage metadata suite');
    test.harness.Finish(@commandContext);
    arch.x86_64.test.storage.run;
    {$endif}
    finish;
end;

procedure queueStorageTests;
begin
    if proc.mgr.create('storage tests', @runStorageTests, nil, 1) = nil then
        arch.platform.diagnostics.fatal('TEST', 'Cannot start scheduled storage tests');
end;
{$endif}

initialization
    {$IFDEF UNIT_TESTS}
        boot.mgr.registerBoot('asuro.test.init', @init, 'Initialize Test Framework', BOOT_MGR_BARRIER_MID);
        boot.mgr.registerBoot('asuro.test.run.standard', @runAllTests, 'Run Unit Tests', 'svc.gfxd');
        {$IFDEF UNIT_TESTS_COMPLEX}
            boot.mgr.registerBoot('asuro.test.run.complex', @runComplexTests, 'Run Complex Unit Tests', 'asuro.test.run.standard');
        {$ENDIF}
        {$ifdef SCHEDULED_STORAGE_TESTS}
        boot.mgr.registerBoot('asuro.test.finish', @queueStorageTests, 'Queue storage tests', 'app.wasm.runner');
        {$else}
        boot.mgr.registerBoot('asuro.test.finish', @finish, 'Finish Unit Tests', 'app.wasm.runner');
        {$endif}
    {$ENDIF}

end.
