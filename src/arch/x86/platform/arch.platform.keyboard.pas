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
    Connect keyboard scan-code callbacks to the architecture IRQ handler.

    @author(Aaron Hance <ah@aaronhance.me>)
}
unit arch.platform.keyboard;

interface
type TKeyboardHook = procedure(scanCode: void);
procedure hook(callback: TKeyboardHook);
procedure unhook(callback: TKeyboardHook);

implementation
uses arch.x86.isr.ps2keyboard;

procedure hook(callback: TKeyboardHook);
begin
    arch.x86.isr.ps2keyboard.register;
    arch.x86.isr.ps2keyboard.hook(PtrUInt(callback));
end;

procedure unhook(callback: TKeyboardHook);
begin
    arch.x86.isr.ps2keyboard.unhook(PtrUInt(callback));
end;

end.
