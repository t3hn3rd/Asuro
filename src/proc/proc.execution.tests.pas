unit proc.execution.tests;

interface

procedure UnitTest;

implementation

uses
    proc.execution,
    core.fault,
    core.strings,
    core.util,
    io.stdio,
    test.harness;

procedure UnitTest;
var
    context        : TTestContext;
    original       : TExecutionState;
    initial        : TExecutionState;
    processState   : TExecutionState;
    interruptState : TExecutionState;
    systemState    : TExecutionState;
    faultState     : TExecutionState;
    nestedState    : TExecutionState;
    current        : TExecutionState;
    fault          : TFaultDescriptor;
    output         : TOutBuf;
    stream         : POutBuf;
    storage        : array[0..63] of char;

begin
    test.harness.Start(@context, 'proc.execution.tests');
    GetExecutionState(original);
    InitExecutionState(initial, emSystem);
    RestoreExecutionState(initial);
    test.harness.Assert(@context, GetExecutionMode = emSystem, 'initial System mode');

    InitExecutionState(initial, emScheduledProcess);
    RestoreExecutionState(initial);
    EnterExecutionMode(emInterrupt, processState);
    test.harness.Assert(@context, (GetExecutionMode = emInterrupt) and (processState.Mode = emScheduledProcess), 'interrupt records scheduled process origin');
    EnterFault(6, interruptState);
    InitFault(fault, fkInvalidInstruction, 6);
    RecordFault(fault);
    GetExecutionState(current);
    test.harness.Assert(@context, (current.FaultOrigin = emInterrupt) and (current.Fault.Kind = fkInvalidInstruction), 'fault in interrupt is attributed to the interrupt');
    RestoreExecutionState(interruptState);
    EnterExecutionMode(emSystem, interruptState);
    test.harness.Assert(@context, (GetExecutionMode = emSystem) and (interruptState.Mode = emInterrupt), 'scheduler enters System from Interrupt');

    EnterFault(14, systemState);
    InitFault(fault, fkUnmappedAddress, 14);
    fault.Address := $1000;
    fault.HasAddress := true;
    RecordFault(fault);
    GetExecutionState(current);
    test.harness.Assert(@context, (current.Mode = emFault) and (current.FaultOrigin = emSystem), 'fault during scheduler work attributed to System');
    test.harness.Assert(@context, (current.Fault.Kind = fkUnmappedAddress) and current.Fault.HasAddress and (current.Fault.Address = $1000), 'fault metadata retained');

    EnterExecutionMode(emInterrupt, faultState);
    EnterFault(6, nestedState);
    InitFault(fault, fkInvalidInstruction, 6);
    RecordFault(fault);
    GetExecutionState(current);
    test.harness.Assert(@context, (current.Mode = emFault) and (current.FaultOrigin = emInterrupt), 'nested fault retains immediate interrupt origin');
    test.harness.Assert(@context, (current.Fault.Kind = fkNestedFault) and (current.Fault.Vector = 6), 'nested fault preserves classification and raw vector');
    RestoreExecutionState(nestedState);
    RestoreExecutionState(faultState);
    GetExecutionState(current);
    test.harness.Assert(@context, (current.Mode = emFault) and (current.Fault.Kind = fkUnmappedAddress) and (current.FaultOrigin = emSystem), 'restoring nested contexts recovers original fault');

    RestoreExecutionState(systemState);
    test.harness.Assert(@context, GetExecutionMode = emSystem, 'recoverable fault restores System mode');
    RestoreExecutionState(interruptState);
    test.harness.Assert(@context, GetExecutionMode = emInterrupt, 'scheduler returns to Interrupt mode');
    RestoreExecutionState(processState);
    GetExecutionState(current);
    test.harness.Assert(@context, (current.Mode = emScheduledProcess) and (current.Fault.Kind = fkNone), 'interrupt return restores scheduled process state');

    EnterFault(0, processState);
    InitFault(fault, fkDivisionError, 0);
    RecordFault(fault);
    GetExecutionState(current);
    test.harness.Assert(@context, (current.FaultOrigin = emScheduledProcess) and (current.Fault.Kind = fkDivisionError), 'process fault attributed to scheduled process');
    RestoreExecutionState(processState);
    RestoreExecutionState(original);

    test.harness.Assert(@context, FaultExitCode(fkNone) = 0, 'no fault exit code');
    test.harness.Assert(@context, FaultExitCode(fkUnknown) = $1000, 'unknown fault exit code');
    test.harness.Assert(@context, FaultExitCode(fkDivisionError) = $1001, 'division fault exit code');
    test.harness.Assert(@context, FaultExitCode(fkStackExhausted) = $1005, 'stack exhaustion exit code');
    test.harness.Assert(@context, FaultExitCode(fkNestedFault) = $1010, 'nested fault exit code');
    test.harness.Assert(@context, stringEquals(FaultName(fkDivisionError), 'DivisionError'), 'stable fault name');

    memset(uint32(@output), 0, SizeOf(output));
    output.buf := @storage[0];
    output.len := 0;
    output.cap := SizeOf(storage);
    storage[0] := #0;
    test.harness.Assert(@context, bufTryWriteStrLn(@output, FaultMessage(fkDivisionError)), 'append fault message without allocating');
    test.harness.Assert(@context, stringEquals(output.buf, 'Asuro: DivisionError (integer division failed).'#10), 'fault diagnostic matches stable message');

    output.len := 0;
    output.cap := 5;
    storage[0] := #0;
    test.harness.Assert(@context, bufTryWriteStrLn(@output, 'abc') and (output.len = 4) and (storage[4] = #0), 'bounded output accepts exactly fitting line');
    test.harness.Assert(@context, not bufTryWriteStrLn(@output, 'x') and (output.len = 4) and stringEquals(output.buf, 'abc'#10), 'full output rejects a line without modifying data');
    test.harness.Assert(@context, not bufTryWriteStrLn(nil, 'x'), 'missing stderr is handled safely');
    stream := createStreamBuf(5);
    test.harness.Assert(@context, stream <> nil, 'allocate bounded diagnostic stream');
    if stream <> nil then begin
        test.harness.Assert(@context, bufTryWriteStrLn(stream, 'abcd'), 'diagnostic fits bounded stream exactly');
        test.harness.Assert(@context, stream^.len = 5, 'bounded diagnostic includes newline');
        test.harness.Assert(@context, not bufTryWriteStrLn(stream, 'x') and (stream^.len = 5), 'full stream rejects complete diagnostic');
        test.harness.Assert(@context, bufReadInput(stream, @storage[0], 5) = 5, 'read entire bounded diagnostic');
        storage[5] := #0;
        test.harness.Assert(@context, stringEquals(@storage[0], 'abcd'#10), 'bounded diagnostic preserves original bytes');
        bufClose(stream);
        test.harness.Assert(@context, not bufTryWriteStrLn(stream, 'x'), 'closed diagnostic stream rejects writes');
        freeOutBuf(stream);
    end;
    test.harness.Finish(@context);
end;

end.
