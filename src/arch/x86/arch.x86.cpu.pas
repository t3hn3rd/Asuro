//  Copyright 2021 Kieron Morris
//  Copyright 2026 Aaron Hance
//
//  Licensed under the Apache License, Version 2.0 (the "License");
//  you may not use this file except in compliance with the License.
//  You may obtain a copy of the License at
//
//  http://www.apache.org/licenses/LICENSE-2.0
//
//  Unless required by applicable law or agreed to in writing, software
//  distributed under the License is distributed on an "AS IS" BASIS,
//  WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
//  See the License for the specific language governing permissions and
//  limitations under the License.

{ 
	CPU - CPU Structures & Utility/Capabilities Functions.
	
	@author(Kieron Morris <kjm@kieronmorris.me>)
    @author(Aaron Hance <ah@aaronhance.me>)
}
unit arch.x86.cpu;

interface

uses
    boot.mgr,
    core.util, arch.x86.util, driver.timer.rtc;

type
    PCapabilities_Old = ^TCapabilities_Old;
    TCapabilities_Old = bitpacked record
        FPU   : Boolean;  
        VME   : Boolean;  
        DE    : Boolean;  
        PSE   : Boolean;  
        TSC   : Boolean;  
        MSR   : Boolean;  
        PAE   : Boolean;  
        MCE   : Boolean;  
        CX8   : Boolean;  
        APIC  : Boolean;
        RESV0 : Boolean;  
        SEP   : Boolean; 
        MTRR  : Boolean; 
        PGE   : Boolean; 
        MCA   : Boolean; 
        CMOV  : Boolean; 
        PAT   : Boolean; 
        PSE36 : Boolean; 
        PSN   : Boolean; 
        CLF   : Boolean; 
        RESV1 : Boolean;
        DTES  : Boolean;  
        ACPI  : Boolean;  
        MMX   : Boolean;  
        FXSR  : Boolean;  
        SSE   : Boolean;  
        SSE2  : Boolean;  
        SS    : Boolean;  
        HTT   : Boolean;  
        TM1   : Boolean;  
        IA64  : Boolean; 
        PBE   : Boolean;
    end;
    PCapabilities_New = ^TCapabilities_New;
    TCapabilities_New = bitpacked record
        SSE3         : Boolean; 
        PCLMUL       : Boolean;
        DTES64       : Boolean;
        MONITOR      : Boolean;  
        DS_CPL       : Boolean;  
        VMX          : Boolean;  
        SMX          : Boolean;  
        EST          : Boolean;  
        TM2          : Boolean;  
        SSSE3        : Boolean;  
        CID          : Boolean;
        RESV0        : Boolean;
        FMA          : Boolean;
        CX16         : Boolean; 
        ETPRD        : Boolean; 
        PDCM         : Boolean;
        RESV1        : Boolean; 
        PCIDE        : Boolean; 
        DCA          : Boolean; 
        SSE4_1       : Boolean; 
        SSE4_2       : Boolean; 
        x2APIC       : Boolean; 
        MOVBE        : Boolean; 
        POPCNT       : Boolean; 
        RESV2        : Boolean;
        AES          : Boolean; 
        XSAVE        : Boolean; 
        OSXSAVE      : Boolean; 
        AVX          : Boolean;
        RESV3        : Boolean;
        RDRAND       : Boolean;
        RESV5        : Boolean;
    end;
    TClockSpeed = record
        Hz  : uint64;
        KHz : uint32;
        MHz : uint32;
        GHz : uint32;
    end;
    TCPUID = record
        ClockSpeed    : TClockSpeed;
        Identifier    : Array[0..12] of Char;
        Capabilities0 : PCapabilities_Old;
        Capabilities1 : PCapabilities_New;
    end;

var
    CPUID            : TCPUID;
    CAP_OLD, CAP_NEW : uint32;

procedure init();

implementation

uses
    io.syslog;

procedure getCPUIdentifier;
var
    id0, id1, id2 : uint32;
    id : pchar;
    i : uint32;

begin
    asm
        PUSH EAX
        PUSH EBX
        PUSH ECX
        PUSH EDX
        MOV EAX, 0
        CPUID
        MOV id0, EBX
        MOV id1, EDX
        MOV id2, ECX
        POP EDX
        POP ECX
        POP EBX
        POP EAX
    end;
    CPUID.Identifier[12]:= char(0);
    id:= pchar(@id0);
    for i:=0 to 3 do begin
        CPUID.Identifier[0+i]:= id[i];
    end;
    id:= pchar(@id1);
    for i:=0 to 3 do begin
        CPUID.Identifier[4+i]:= id[i];
    end;
    id:= pchar(@id2);
    for i:=0 to 3 do begin
        CPUID.Identifier[8+i]:= id[i];
    end;
end;

procedure getCPUCapabilities;
begin
    asm
        PUSH EAX
        PUSH EBX
        PUSH ECX
        PUSH EDX
        MOV EAX, 1
        CPUID
        MOV CAP_OLD, EDX
        MOV CAP_NEW, ECX
        POP EDX
        POP ECX
        POP EBX
        POP EAX
    end;
end;

procedure getCPUClockSpeed;
var
    t1, t2 : TDateTime;
    c1, c2 : uint64;
    c : uint64;
    
begin
    c:= 0;
    if CPUID.Capabilities0^.TSC then begin
        t1:= getDateTime;
        t2:= getDateTime;
        c1:= getTSC;
        while (t1.Seconds = t2.Seconds) do begin
            t2:= getDateTime;
            c1:= getTSC;
        end;
        t1:= getDateTime;
        t2:= getDateTime;
        while (t1.Seconds = t2.Seconds) do begin
            t2:= getDateTime;
        end;
        c2:= getTSC;
        c:= c2 - c1;
    end;
    CPUID.ClockSpeed.Hz:= c;
    CPUID.ClockSpeed.KHz:= CPUID.ClockSpeed.Hz div 1000;
    CPUID.ClockSpeed.MHz:= CPUID.ClockSpeed.KHz div 1000;
    CPUID.ClockSpeed.GHz:= CPUID.ClockSpeed.MHz div 1000;
end;

procedure enableSSE();
begin
    If CPUID.Capabilities0^.SSE then begin
        asm
            MOV EAX, CR0
            AND AX, $FFFB
            OR AX, $2
            MOV CR0, EAX
            MOV EAX, CR4
            OR AX, 3 shl 9
            MOV CR4, EAX
        end;
    end;
end;

procedure enableAVX();
begin
    if CPUID.Capabilities1^.AVX and CPUID.Capabilities1^.XSAVE then begin
        { Enable OSXSAVE in CR4 (bit 18) - required before XGETBV/XSETBV }
        asm
            MOV EAX, CR4
            OR EAX, (1 shl 18)
            MOV CR4, EAX
        end;
        { Set XCR0 bits: x87 (0) + SSE (1) + AVX (2) }
        asm
            PUSH EAX
            PUSH ECX
            PUSH EDX
            XOR ECX, ECX
            db $0F
            db $01
            db $D0
            OR EAX, 7
            db $0F
            db $01
            db $D1
            POP EDX
            POP ECX
            POP EAX
        end;
    end;
end;

procedure init();
begin
    io.syslog.logln('CPU', 'Init begin');
    CPUID.Capabilities0:= PCapabilities_Old(@CAP_OLD);
    CPUID.Capabilities1:= PCapabilities_New(@CAP_NEW); 
    getCPUIdentifier;
    getCPUCapabilities;
    getCPUClockSpeed;
    enableSSE;
    enableAVX;
    io.syslog.logln('CPU', 'Init end');
end;

initialization
    boot.mgr.registerBoot('arch.x86.cpu', @init, 'x86 CPU Initialization', BOOT_MGR_BARRIER_EARLY);

end.