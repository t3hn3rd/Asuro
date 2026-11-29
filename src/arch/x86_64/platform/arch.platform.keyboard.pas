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
uses arch.platform.cpu, arch.platform.interrupts, arch.common.legacyirq;
var scanHook: TKeyboardHook;
    registered: boolean;

procedure keyboardIRQ;
var code: uint8;
begin
    if (inb($64) and $21) <> 1 then exit;
    code := inb($60);
    if scanHook <> nil then scanHook(void(PtrUInt(code)));
end;

procedure hook(callback: TKeyboardHook);
begin
    scanHook := callback;
    if registered then exit;
    registerIRQ(33, @keyboardIRQ);
    enableLine(1);
    registered := true;
end;

procedure unhook(callback: TKeyboardHook);
begin
    if pointer(scanHook) = pointer(callback) then scanHook := nil;
end;

end.
