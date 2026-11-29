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
    Select the BGA framebuffer mapping extent on x86_64.

    @author(Aaron Hance <ah@aaronhance.me>)
}
unit arch.video.bga;

interface

function framebufferMappingBytes(base: PtrUInt; capacity, visible: SizeUInt): SizeUInt;

implementation

function framebufferMappingBytes(base: PtrUInt; capacity, visible: SizeUInt): SizeUInt;
begin
    framebufferMappingBytes := 0;
    if (visible = 0) or (visible > capacity) or (visible - 1 > High(PtrUInt) - base) then exit;
    { The high MMIO mapping must also accommodate later display modes. }
    if (base > High(uint32)) or (capacity - 1 > High(uint32) - base) then
        framebufferMappingBytes := capacity
    else
        framebufferMappingBytes := visible;
end;

end.
