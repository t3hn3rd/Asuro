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
	ProgManager - Central initialization for terminal registered, baked-in programs.
	
	@author(Kieron Morris <kjm@kieronmorris.me>)
    @author(Aaron Hance <ah@aaronhance.me>)
}
unit app.mgr;

interface

uses
    boot.mgr,
    debug.tracer,
    io.stdio,
    proc.mgr,
    //progs
    app.base64,
    app.md5sum,
    app.dhclient,
    app.vbeinfo,
    app.testcmd,
    app.ping,
    app.netinfo,
    app.tcp,
    app.meminfo,
    app.setres,
    app.iotest,
    //drivers
    driver.mgr,
    //dispatch
    //wasm
    app.wasm.runner,
    app.divzero,
    app.bsod;

{ Initialize all baked-in programs }
procedure init();

implementation

uses
    core.version,
    //command provider units
    arch.x86.cpu,
    proc.virtual,
    app.diskcmd,
    driver.bus.usb.core,
    app.diskutil,
    app.notepad,
    app.partcmd,
    app.volcmd;

var
    cpuExecutable, psExecutable : TVirtualExecutable;
    devExecutable, killExecutable, terminateExecutable, usbExecutable : TVirtualExecutable;

procedure init();
begin
    debug.tracer.push_trace('app.mgr.init');

    { Initialize baked-in programs }
    app.diskutil.init();
    app.notepad.init();
    { WASM & remaining apps }
    app.wasm.runner.init();
end;

Initialization
    RegisterCommandExecutable(cpuExecutable, '/bin/cmd/cpu', 'cpu',
        'Usage: cpu - show processor information', @arch.x86.cpu.Terminal_Command_CPU);
    RegisterCommandExecutable(psExecutable, '/bin/cmd/ps', 'ps',
        'Usage: ps - list processes', @proc.mgr.terminal_command_ps);
    RegisterCommandExecutable(devExecutable, '/bin/cmd/dev', 'dev',
        'Usage: dev <drivers|devices|driverex>', @driver.mgr.terminal_command_dev);
    RegisterCommandExecutable(killExecutable, '/bin/cmd/kill', 'kill',
        'Usage: kill <hex PID> - force a process to exit', @proc.mgr.terminal_command_kill);
    RegisterCommandExecutable(terminateExecutable, '/bin/cmd/terminate', 'terminate',
        'Usage: terminate <hex PID> - request graceful process exit',
        @proc.mgr.terminal_command_terminate);
    RegisterCommandExecutable(usbExecutable, '/bin/cmd/usb', 'usb',
        'Usage: usb - show USB controllers and devices', @driver.bus.usb.core.terminal_command_usb);
    boot.mgr.registerBoot('app.mgr', @init, 'Program Manager', BOOT_MGR_BARRIER_LATE);

end.
