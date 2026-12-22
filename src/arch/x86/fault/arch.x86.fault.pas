//  Copyright 2021 Kieron Morris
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
	Faults - Fault Registration & Detouring.
	
	@author(Kieron Morris <kjm@kieronmorris.me>)
}
unit arch.x86.fault;

interface

uses
    core.fault;

procedure init;
function IsX86Fault(vector : uint8) : Boolean;
function ClassifyX86Fault(vector : uint8; errorCode : uint32; hasErrorCode : Boolean) : TFaultKind;
procedure CaptureX86Fault(vector : uint8; var fault : TFaultDescriptor);
procedure TryTerminateX86Fault;

implementation

uses
    boot.mgr,
    proc.mgr,
    arch.x86.proc.sched,
    arch.x86.util,
    arch.x86.isr.types,
    arch.x86.fault.ace,
    arch.x86.fault.bpe,
    arch.x86.fault.btsse,
    arch.x86.fault.cfe,
    arch.x86.fault.csoe,
    arch.x86.fault.dbge,
    arch.x86.fault.dbz,
    arch.x86.fault.dfe,
    arch.x86.fault.gpf,
    arch.x86.fault.idoe,
    arch.x86.fault.iope,
    arch.x86.fault.mce,
    arch.x86.fault.nce,
    arch.x86.fault.nmie,
    arch.x86.fault.oobe,
    arch.x86.fault.pf,
    arch.x86.fault.sfe,
    arch.x86.fault.snpe,
    arch.x86.fault.uie;

function IsX86Fault(vector : uint8) : Boolean;
begin
    { NMI is an asynchronous interrupt. Other CPU exception vectors are faults. }
    IsX86Fault := (vector < 32) and (vector <> 2);
end;

function ClassifyX86Fault(vector : uint8; errorCode : uint32; hasErrorCode : Boolean) : TFaultKind;
begin
    case vector of
        0: ClassifyX86Fault := fkDivisionError;
        1: ClassifyX86Fault := fkDebugTrap;
        3: ClassifyX86Fault := fkBreakpoint;
        4, 16, 19: ClassifyX86Fault := fkNumericError;
        5: ClassifyX86Fault := fkBoundsViolation;
        6: ClassifyX86Fault := fkInvalidInstruction;
        7, 9: ClassifyX86Fault := fkProcessorState;
        8: ClassifyX86Fault := fkNestedFault;
        10, 11, 12: ClassifyX86Fault := fkSegmentAccess;
        13: ClassifyX86Fault := fkProtectionViolation;
        14: begin
            if not hasErrorCode then ClassifyX86Fault := fkUnknown
            else if (errorCode and 1) <> 0 then ClassifyX86Fault := fkMemoryPermission
            else ClassifyX86Fault := fkUnmappedAddress;
        end;
        17: ClassifyX86Fault := fkMisalignedAccess;
        18: ClassifyX86Fault := fkHardwareFailure;
        21: ClassifyX86Fault := fkControlFlowViolation;
    else
        ClassifyX86Fault := fkUnknown;
    end;
end;

procedure CaptureX86Fault(vector : uint8; var fault : TFaultDescriptor);
var
    address      : uint32;
    hasErrorCode : Boolean;

begin
    InitFault(fault, fkUnknown, vector);
    if vector = 14 then begin
        asm
            mov eax, cr2
            mov address, eax
        end;
        fault.Address := address;
        fault.HasAddress := true;
    end;
    if IntReg <> nil then begin
        hasErrorCode := vector in [8, 10, 11, 12, 13, 14, 17, 21, 29, 30];
        correctInterruptRegisters(hasErrorCode);
        if hasErrorCode and (IntErr <> nil) then begin
            fault.ErrorCode := IntErr^.Error;
            fault.HasErrorCode := true;
        end;
        if IntSpec <> nil then begin
            fault.Instruction := IntSpec^.EIP;
            fault.HasInstruction := true;
        end;
    end;
    fault.Kind := ClassifyX86Fault(vector, fault.ErrorCode, fault.HasErrorCode);
end;

procedure TryTerminateX86Fault;
begin
    if markCurrentFault(getESP) then abandon_faulted_process;
end;

procedure init;
begin
    arch.x86.fault.ace.register();
    arch.x86.fault.bpe.register();
    arch.x86.fault.btsse.register();
    arch.x86.fault.cfe.register();
    arch.x86.fault.csoe.register();
    arch.x86.fault.dbge.register();
    arch.x86.fault.dbz.register();
    arch.x86.fault.dfe.register();
    arch.x86.fault.gpf.register();
    arch.x86.fault.idoe.register();
    arch.x86.fault.iope.register();
    arch.x86.fault.mce.register();
    arch.x86.fault.nce.register();
    arch.x86.fault.nmie.register();
    arch.x86.fault.oobe.register();
    arch.x86.fault.pf.register();
    arch.x86.fault.sfe.register();
    arch.x86.fault.snpe.register();
    arch.x86.fault.uie.register();
end;

initialization
    boot.mgr.registerBoot('arch.x86.fault', @init, 'Faults', 'arch.x86.isr.mgr');

end.
