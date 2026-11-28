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

{ Commands extracted from io.stdio (Kieron Morris). }
unit io.console.commands;

interface
procedure init;

implementation
uses io.stdio, core.version, driver.timer.rtc, arch.platform.cpu;

procedure cmd_version(params: PParamList; stdin_buf, stdout_buf, stderr_buf: POutBuf);
begin
    bufWriteStr(stdout_buf, '  Asuro Version: ');
    bufWriteStrLn(stdout_buf, core.version.VERSION);
    bufWriteStr(stdout_buf, '  Compiled on: ');
    bufWriteStr(stdout_buf, core.version.COMPILE_DATE);
    bufWriteStr(stdout_buf, ' ');
    bufWriteStrLn(stdout_buf, core.version.COMPILE_TIME);
    bufWriteStrLn(stdout_buf, '  Compiled With: ');
    bufWriteStr(stdout_buf, '    NASM - Version: ');
    bufWriteStrLn(stdout_buf, core.version.NASM_VERSION);
    bufWriteStr(stdout_buf, '    FPC  - Version: ');
    bufWriteStrLn(stdout_buf, core.version.FPC_VERSION);
    bufWriteStr(stdout_buf, '    Ninja - Version: ');
    bufWriteStrLn(stdout_buf, core.version.NINJA_VERSION);
    bufWriteStr(stdout_buf, '  ');
    bufWriteInt(stdout_buf, core.version.LINE_COUNT);
    bufWriteStr(stdout_buf, ' lines, across ');
    bufWriteInt(stdout_buf, core.version.FILE_COUNT);
    bufWriteStrLn(stdout_buf, ' files.');
    bufWriteStr(stdout_buf, '  Baked Drivers: ');
    bufWriteIntLn(stdout_buf, core.version.DRIVER_COUNT);
    bufWriteStr(stdout_buf, '  Checksum: ');
    bufWriteStrLn(stdout_buf, core.version.CHECKSUM);
end;

procedure cmd_time(params: PParamList; stdin_buf, stdout_buf, stderr_buf: POutBuf);
var
    dt: TDateTime;
begin
    dt := getDateTime;
    if dt.Day < 10 then bufWriteChar(stdout_buf, '0');
    bufWriteInt(stdout_buf, dt.Day);
    bufWriteChar(stdout_buf, '/');
    if dt.Month < 10 then bufWriteChar(stdout_buf, '0');
    bufWriteInt(stdout_buf, dt.Month);
    bufWriteChar(stdout_buf, '/');
    bufWriteInt(stdout_buf, dt.Century);
    bufWriteInt(stdout_buf, dt.Year);
    bufWriteChar(stdout_buf, ' ');
    if dt.Hours < 10 then bufWriteChar(stdout_buf, '0');
    bufWriteInt(stdout_buf, dt.Hours);
    bufWriteChar(stdout_buf, ':');
    if dt.Minutes < 10 then bufWriteChar(stdout_buf, '0');
    bufWriteInt(stdout_buf, dt.Minutes);
    bufWriteChar(stdout_buf, ':');
    if dt.Seconds < 10 then bufWriteChar(stdout_buf, '0');
    bufWriteIntLn(stdout_buf, dt.Seconds);
    bufWriteStr(stdout_buf, 'Weekday: ');
    bufWriteStrLn(stdout_buf, WeekdayToString(dt.Weekday));
end;

procedure cmd_reboot(params: PParamList; stdin_buf, stdout_buf, stderr_buf: POutBuf);
begin
    resetSystem;
end;

procedure cmd_cpu(params: PParamList; stdin_buf, stdout_buf, stderr_buf: POutBuf);
const
    edxNames: array[0..31] of pchar = (
        'FPU','VME','DE','PSE','TSC','MSR','PAE','MCE','CX8','APIC',nil,'SEP',
        'MTRR','PGE','MCA','CMOV','PAT','PSE36','PSN','CLFSH',nil,'DS','ACPI',
        'MMX','FXSR','SSE','SSE2','SS','HTT','TM',nil,'PBE');
    ecxNames: array[0..31] of pchar = (
        'SSE3','PCLMUL','DTES64','MONITOR','DS_CPL','VMX','SMX','EST','TM2',
        'SSSE3','CID','SDBG','FMA','CX16','xTPR','PDCM',nil,'PCID','DCA',
        'SSE4_1','SSE4_2','x2APIC','MOVBE','POPCNT','TSC_DEADLINE','AES',
        'XSAVE','OSXSAVE','AVX','F16C','RDRAND','HYPERVISOR');
var
    basic, features: TCPURegisters;
    vendor: array[0..12] of char;
    mhz, i: uint32;
begin
    queryCPU(0, 0, basic);
    copyBytes(PtrUInt(@basic.ebx), PtrUInt(@vendor[0]), 4);
    copyBytes(PtrUInt(@basic.edx), PtrUInt(@vendor[4]), 4);
    copyBytes(PtrUInt(@basic.ecx), PtrUInt(@vendor[8]), 4);
    vendor[12] := #0;
    bufWriteStr(stdout_buf, 'Vendor: ');
    bufWriteStrLn(stdout_buf, @vendor[0]);
    mhz := cpuClockMHz;
    bufWriteStr(stdout_buf, 'CPU Clock: ');
    if mhz = 0 then bufWriteStrLn(stdout_buf, 'unavailable')
    else begin
        bufWriteInt(stdout_buf, mhz);
        bufWriteStrLn(stdout_buf, 'MHz');
    end;
    if basic.eax < 1 then exit;
    queryCPU(1, 0, features);
    bufWriteStr(stdout_buf, 'CPU Capabilities:');
    for i := 0 to 31 do
        if (edxNames[i] <> nil) and ((features.edx and (uint32(1) shl i)) <> 0) then begin
            bufWriteChar(stdout_buf, ' ');
            bufWriteStr(stdout_buf, edxNames[i]);
        end;
    for i := 0 to 31 do
        if (ecxNames[i] <> nil) and ((features.ecx and (uint32(1) shl i)) <> 0) then begin
            bufWriteChar(stdout_buf, ' ');
            bufWriteStr(stdout_buf, ecxNames[i]);
        end;
    bufWriteStrLn(stdout_buf, '');
end;

procedure init;
begin
    registerCommand('CPU', @cmd_cpu, 'CPU Info.');
    registerCommand('VERSION', @cmd_version, 'Display the running version of Asuro.');
    registerCommand('TIME', @cmd_time, 'Print the current time.');
    registerCommand('REBOOT', @cmd_reboot, 'Reboot the system.');
end;
end.
