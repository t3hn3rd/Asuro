unit core.fault;

interface

const
    FAULT_VECTOR_UNKNOWN = High(uint32);

type
    TFaultKind = (
        fkNone                 = $0000,
        fkUnknown              = $1000,
        fkDivisionError        = $1001,
        fkInvalidInstruction   = $1002,
        fkUnmappedAddress      = $1003,
        fkMemoryPermission     = $1004,
        fkStackExhausted       = $1005,
        fkMisalignedAccess     = $1006,
        fkBoundsViolation      = $1007,
        fkProtectionViolation  = $1008,
        fkSegmentAccess        = $1009,
        fkNumericError         = $100A,
        fkProcessorState       = $100B,
        fkBreakpoint           = $100C,
        fkDebugTrap            = $100D,
        fkControlFlowViolation = $100E,
        fkHardwareFailure      = $100F,
        fkNestedFault          = $1010
    );

    TFaultDescriptor = record
        Kind           : TFaultKind;
        Vector         : uint32;
        ErrorCode      : uint32;
        HasErrorCode   : Boolean;
        Address        : PtrUInt;
        HasAddress     : Boolean;
        Instruction    : PtrUInt;
        HasInstruction : Boolean;
    end;

procedure InitFault(var fault : TFaultDescriptor; kind : TFaultKind; vector : uint32);
function FaultName(kind : TFaultKind) : PChar;
function FaultMessage(kind : TFaultKind) : PChar;
function FaultExitCode(kind : TFaultKind) : uint32;

implementation

procedure InitFault(var fault : TFaultDescriptor; kind : TFaultKind; vector : uint32);
begin
    fault.Kind := kind;
    fault.Vector := vector;
    fault.ErrorCode := 0;
    fault.HasErrorCode := false;
    fault.Address := 0;
    fault.HasAddress := false;
    fault.Instruction := 0;
    fault.HasInstruction := false;
end;

function FaultName(kind : TFaultKind) : PChar;
begin
    case kind of
        fkNone: FaultName := 'None';
        fkDivisionError: FaultName := 'DivisionError';
        fkInvalidInstruction: FaultName := 'InvalidInstruction';
        fkUnmappedAddress: FaultName := 'UnmappedAddress';
        fkMemoryPermission: FaultName := 'MemoryPermission';
        fkStackExhausted: FaultName := 'StackExhausted';
        fkMisalignedAccess: FaultName := 'MisalignedAccess';
        fkBoundsViolation: FaultName := 'BoundsViolation';
        fkProtectionViolation: FaultName := 'ProtectionViolation';
        fkSegmentAccess: FaultName := 'SegmentAccess';
        fkNumericError: FaultName := 'NumericError';
        fkProcessorState: FaultName := 'ProcessorState';
        fkBreakpoint: FaultName := 'Breakpoint';
        fkDebugTrap: FaultName := 'DebugTrap';
        fkControlFlowViolation: FaultName := 'ControlFlowViolation';
        fkHardwareFailure: FaultName := 'HardwareFailure';
        fkNestedFault: FaultName := 'NestedFault';
    else
        FaultName := 'Unknown';
    end;
end;

function FaultMessage(kind : TFaultKind) : PChar;
begin
    case kind of
        fkNone: FaultMessage := nil;
        fkDivisionError: FaultMessage := 'Asuro: DivisionError (integer division failed).';
        fkInvalidInstruction: FaultMessage := 'Asuro: InvalidInstruction (the processor rejected an instruction).';
        fkUnmappedAddress: FaultMessage := 'Asuro: UnmappedAddress (the address is not mapped).';
        fkMemoryPermission: FaultMessage := 'Asuro: MemoryPermission (the memory access is prohibited).';
        fkStackExhausted: FaultMessage := 'Asuro: StackExhausted (the stack could not grow).';
        fkMisalignedAccess: FaultMessage := 'Asuro: MisalignedAccess (the address is improperly aligned).';
        fkBoundsViolation: FaultMessage := 'Asuro: BoundsViolation (a processor bounds check failed).';
        fkProtectionViolation: FaultMessage := 'Asuro: ProtectionViolation (a processor protection rule was violated).';
        fkSegmentAccess: FaultMessage := 'Asuro: SegmentAccess (a segment or descriptor could not be accessed).';
        fkNumericError: FaultMessage := 'Asuro: NumericError (a processor arithmetic exception occurred).';
        fkProcessorState: FaultMessage := 'Asuro: ProcessorState (required processor state is unavailable or invalid).';
        fkBreakpoint: FaultMessage := 'Asuro: Breakpoint (a breakpoint instruction was executed).';
        fkDebugTrap: FaultMessage := 'Asuro: DebugTrap (a processor debugging condition was raised).';
        fkControlFlowViolation: FaultMessage := 'Asuro: ControlFlowViolation (a control-flow protection rule was violated).';
        fkHardwareFailure: FaultMessage := 'Asuro: HardwareFailure (a hardware error was reported).';
        fkNestedFault: FaultMessage := 'Asuro: NestedFault (a fault occurred during fault handling).';
    else
        FaultMessage := 'Asuro: Unknown (an unclassified processor fault occurred).';
    end;
end;

function FaultExitCode(kind : TFaultKind) : uint32;
begin
    FaultExitCode := uint32(Ord(kind));
end;

end.
