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
	ProgManager - Central initialization for terminal registered, baked-in programs.
	
	@author(Kieron Morris <kjm@kieronmorris.me>)
    @author(Aaron Hance <ah@aaronhance.me>)
}
unit app.mgr;

interface

uses
    debug.tracer, io.stdio, proc.mgr,
    //progs
    app.base64, app.md5sum, app.dhclient, app.testcmd, app.ping, app.meminfo, app.setres,
    //drivers
    driver.storage.ctl.ram, driver.mgr,
    //network
    driver.net.proto.ipv4, driver.net.proto.arp, driver.net.proto.tcp,
    //dispatch
    driver.storage.filedispatch,
    //wasm
    app.wasm.runner,
    app.vterminal;

{ Initialize all baked-in programs }
procedure init();

implementation

uses boot.mgr,
    core.version,
    //command provider units
    app.diskcmd, driver.bus.usb.core, app.diskutil, app.notepad, app.partcmd, app.volcmd,
    app.filebrowser;

procedure init();
begin
    debug.tracer.push_trace('app.mgr.init');

    { Register commands from provider units }
    io.stdio.registerCommand('DEV', @driver.mgr.terminal_command_dev, 'Driver Management Interface.');
    io.stdio.registerCommand('PS', @proc.mgr.terminal_command_ps, 'List running processes.');
    io.stdio.registerCommand('KILL', @proc.mgr.terminal_command_kill, 'Force-kill a process by PID.');
    io.stdio.registerCommand('TERMINATE', @proc.mgr.terminal_command_terminate, 'Gracefully terminate a process by PID.');
    io.stdio.registerCommand('USB', @driver.bus.usb.core.terminal_command_usb, 'driver.bus.usb subsystem information.');

    { File dispatch — must init before apps that register handlers }
    driver.storage.ctl.ram.init();
    driver.storage.filedispatch.init();

    { Initialize baked-in programs }
    app.diskcmd.init();
    app.partcmd.init();
    app.volcmd.init();
    app.diskutil.init();
    app.notepad.init();
    app.md5sum.init();
    app.base64.init();
    app.dhclient.init();
    app.testcmd.init();
    app.ping.init();
    app.meminfo.init();
    { WASM & remaining apps }
    app.wasm.runner.init();
    app.setres.init();
    app.vterminal.init;
    app.filebrowser.init();
end;


initialization
    boot.mgr.registerBoot('app.mgr', @init, 'Program Manager', BOOT_MGR_BARRIER_LATE);

end.