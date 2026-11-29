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
function allocateHeapPage: PtrUInt;
function allocateLarge(pages: uint32): PtrUInt;
{ Contiguous 4 KiB pages below 4 GiB. Zero means the run is unavailable. }
function allocateLowRun(pages: uint32): PtrUInt;
procedure releaseLowRun(address: PtrUInt; pages: uint32);
procedure release(address: PtrUInt; pages: uint32);
function identityReserve(address: PtrUInt): pointer;
function freePhysicalBytes: uint64;
function totalPhysicalBytes: uint64;
function vtop(address: PtrUInt): uint64;
function mapDevice(address: uint64; bytes: SizeUInt): pointer;
