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

{ Shared contract; implemented by each build-selected adapter. }
function lock: PtrUInt;
procedure unlock(flags: PtrUInt);
procedure outb(port: uint16; value: uint8);
function inb(port: uint16): uint8;
procedure outw(port: uint16; value: uint16);
function inw(port: uint16): uint16;
procedure copyBytes(source, dest: PtrUInt; bytes: SizeUInt);
procedure zero(dest: pointer; bytes: SizeUInt);
procedure idle;
procedure outl(port: uint16; value: uint32);
function inl(port: uint16): uint32;

type
    TCPURegisters = record
        eax, ebx, ecx, edx: uint32;
    end;
procedure queryCPU(leaf, subleaf: uint32; var registers: TCPURegisters);
function readMSR(index: uint32): uint64;
function cpuClockMHz: uint32;
function readTimestamp: uint64;

procedure resetSystem;
