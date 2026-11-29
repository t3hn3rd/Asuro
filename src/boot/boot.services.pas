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
    Link the built-in services for both x86 targets.

    @author(Aaron Hance <ah@aaronhance.me>)
}
unit boot.services;

interface

implementation
uses app.mgr, app.divzero, app.bsod, {$ifndef CPUX86_64}app.vbeinfo,{$endif}
     driver.bus.usb, driver.bus.pci, driver.mgr, driver.storage.ctl.ahci, driver.storage.boot,
     driver.storage.vfs, driver.storage.mgr, driver.storage.vol.mgr, driver.storage.fs.mgr,
     driver.storage.fs.ext2, driver.storage.fs.iso9660, driver.storage.fs.fat32, proc.mgr,
     driver.video, driver.video.gpu, driver.video.bga, driver.video.lvgl, driver.video.desktop,
     app.uidebug, svc.gfxd, debug.tracer, io.stdio, io.console.commands, driver.net, driver.hid.ps2.keyboard, driver.hid.ps2.mouse,
     driver.hid.usb.keyboard, driver.hid.usb.mouse, driver.storage.ctl.usb,
     driver.storage.bench, driver.storage.perftest, driver.storage.metatest, driver.storage.fs.flatfs;

end.
