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
    Build-selected x86_64 adapter.

    @author(Aaron Hance <ah@aaronhance.me>)
}
unit arch.platform.cpu;

interface
{$i ../../common/platform.cpu.inc}

procedure initCPUClock;

implementation
uses arch.x86_64.util, arch.common.legacyirq, memory.raw;

var clockMHz: uint32;
    clockIsTSC: boolean;

function lock: PtrUInt;
begin
    lock := arch.x86_64.util.lockIRQ;
end;

procedure unlock(flags: PtrUInt);
begin
    if (flags and $200) <> 0 then asm
        sti
    end;
end;

procedure io_wait;
begin
    arch.x86_64.util.outb($80, 0);
end;

procedure idle;
begin
    asm
        hlt
    end;
end;

procedure outb(port: uint16; value: uint8);
begin
    arch.x86_64.util.outb(port, value);
end;

function inb(port: uint16): uint8;
begin
    inb := arch.x86_64.util.inb(port);
end;

function readMSR(index: uint32): uint64; assembler; nostackframe;
asm
    mov ecx, edi
    rdmsr
    shl rdx, 32
    or rax, rdx
end;

{ One-shot PIT channel 2 at boot. Channel 0 remains available to the scheduler.
  Keep the speaker muted and bound polling if the timer is absent. }
function measureTSCMHz: uint32;
const count = 11932;
var control: uint8;
    start, cycles: uint64;
    polls: uint32;
begin
    measureTSCMHz := 0;
    control := inb($61);
    outb($61, control and $FC);
    outb($43, $B0);
    outb($42, count and $FF);
    outb($42, count shr 8);
    if (inb($61) and $20) = 0 then begin
        start := readTimestamp;
        outb($61, (control and $FC) or 1);
        polls := 1000000;
        while (polls <> 0) and ((inb($61) and $20) = 0) do dec(polls);
        cycles := readTimestamp - start;
        if (polls <> 0) and (cycles <= High(uint64) div PIT_INPUT_HZ) then
            measureTSCMHz := (cycles * PIT_INPUT_HZ) div (uint64(count) * 1000000);
    end;
    outb($61, control);
end;

procedure initCPUClock;
var basic, frequency: TCPURegisters;
begin
    queryCPU(0, 0, basic);
    if basic.eax >= $16 then begin
        queryCPU($16, 0, frequency);
        clockMHz := frequency.eax and $FFFF;
        if clockMHz <> 0 then exit;
    end;
    clockIsTSC := true;
    if basic.eax >= $15 then begin
        queryCPU($15, 0, frequency);
        if (frequency.eax <> 0) and (frequency.ebx <> 0) then
            clockMHz := uint64(frequency.ecx) * frequency.ebx div frequency.eax div 1000000;
        if clockMHz <> 0 then exit;
    end;
    queryCPU(1, 0, frequency);
    if (frequency.edx and $10) <> 0 then clockMHz := measureTSCMHz;
end;

function cpuClockMHz(var tsc: boolean): uint32;
begin
    tsc := clockIsTSC;
    cpuClockMHz := clockMHz;
end;

function readTimestamp: uint64; assembler; nostackframe;
asm
    lfence
    rdtsc
    shl rdx, 32
    or rax, rdx
    lfence
end;

procedure copyBytes(source, dest: PtrUInt; bytes: SizeUInt);
begin
    memory.raw.move(pointer(source), pointer(dest), bytes);
end;

procedure zero(dest: pointer; bytes: SizeUInt);
begin
    arch.x86_64.util.zero(dest, bytes);
end;
procedure outl(port: uint16; value: uint32); assembler; nostackframe;
asm
    mov edx, edi
    mov eax, esi
    out dx, eax
end;

function inl(port: uint16): uint32; assembler; nostackframe;
asm
    mov edx, edi
    in eax, dx
end;

procedure queryCPU(leaf, subleaf: uint32; var registers: TCPURegisters); assembler; nostackframe;
asm
    push rbx
    mov r8, rdx
    mov eax, edi
    mov ecx, esi
    cpuid
    mov [r8], eax
    mov [r8 + 4], ebx
    mov [r8 + 8], ecx
    mov [r8 + 12], edx
    pop rbx
end;

procedure outw(port: uint16; value: uint16); assembler; nostackframe;
asm
    mov edx, edi
    mov eax, esi
    out dx, ax
end;

function inw(port: uint16): uint16; assembler; nostackframe;
asm
    mov edx, edi
    xor eax, eax
    in ax, dx
end;

procedure resetSystem;
begin
    asm cli end;
    while (inb($64) and 2) <> 0 do asm pause end;
    outb($64, $FE);
    while true do idle;
end;

end.
