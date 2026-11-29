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
    Implement PC reset and power-off operations.

    @author(Aaron Hance <ah@aaronhance.me>)
}
unit arch.common.power;

interface

{ Power off a QEMU PC with SeaBIOS. Halt if the machine stays on. }
procedure powerOff;

implementation

uses
    arch.platform.cpu;

const
    QEMU_PM1_CONTROL = $604;
    ACPI_SLEEP_ENABLE = $2000;

procedure powerOff;
begin
    outw(QEMU_PM1_CONTROL, ACPI_SLEEP_ENABLE);
    asm
        cli
    @halt:
        hlt
        jmp @halt
    end;
end;

end.
