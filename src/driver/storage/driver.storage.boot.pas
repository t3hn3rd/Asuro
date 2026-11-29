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
    Record the boot drive supplied by Multiboot.

    @author(Aaron Hance <ah@aaronhance.me>)
}
unit driver.storage.boot;

interface

uses
    boot.mgr,
    driver.storage.mgr,
    boot.multiboot;

implementation

procedure init();
begin
    driver.storage.mgr.set_boot_drive_byte((multibootinfo^.boot_device shr 24) and $FF);   
end;

initialization
    boot.mgr.registerBoot('driver.storage.boot', @init, 'Setup Boot Drive', 'driver.storage.mgr');

end.