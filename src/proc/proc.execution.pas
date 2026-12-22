unit proc.execution;

interface

uses
    core.fault;

type
    TExecutionMode = (
        emSystem,
        emScheduledProcess,
        emInterrupt,
        emFault
    );

    TExecutionState = record
        Mode        : TExecutionMode;
        FaultOrigin : TExecutionMode;
        Fault       : TFaultDescriptor;
    end;

procedure InitExecutionState(var state : TExecutionState; mode : TExecutionMode);
procedure GetExecutionState(var state : TExecutionState);
function GetExecutionMode : TExecutionMode;
function ExecutionModeName(mode : TExecutionMode) : PChar;
procedure SetExecutionMode(mode : TExecutionMode);
procedure EnterExecutionMode(mode : TExecutionMode; var previous : TExecutionState);
procedure EnterFault(vector : uint32; var previous : TExecutionState);
procedure RecordFault(var fault : TFaultDescriptor);
procedure RestoreExecutionState(var state : TExecutionState);

implementation

var
    { System and no fault are both zero, establishing the boot state in BSS. }
    CurrentExecution : TExecutionState;

procedure InitExecutionState(var state : TExecutionState; mode : TExecutionMode);
begin
    state.Mode := mode;
    state.FaultOrigin := mode;
    InitFault(state.Fault, fkNone, 0);
end;

procedure GetExecutionState(var state : TExecutionState);
begin
    state := CurrentExecution;
end;

function GetExecutionMode : TExecutionMode;
begin
    GetExecutionMode := CurrentExecution.Mode;
end;

function ExecutionModeName(mode : TExecutionMode) : PChar;
begin
    case mode of
        emSystem: ExecutionModeName := 'System';
        emScheduledProcess: ExecutionModeName := 'Scheduled Process';
        emInterrupt: ExecutionModeName := 'Interrupt';
        emFault: ExecutionModeName := 'Fault';
    else
        ExecutionModeName := 'Unknown';
    end;
end;

procedure SetExecutionMode(mode : TExecutionMode);
begin
    CurrentExecution.Mode := mode;
end;

procedure EnterExecutionMode(mode : TExecutionMode; var previous : TExecutionState);
begin
    previous := CurrentExecution;
    SetExecutionMode(mode);
end;

procedure EnterFault(vector : uint32; var previous : TExecutionState);
var
    kind : TFaultKind;

begin
    previous := CurrentExecution;
    CurrentExecution.FaultOrigin := previous.Mode;
    CurrentExecution.Mode := emFault;
    kind := fkUnknown;
    if (previous.Mode = emFault) or (previous.Fault.Kind <> fkNone) then kind := fkNestedFault;
    InitFault(CurrentExecution.Fault, kind, vector);
end;

procedure RecordFault(var fault : TFaultDescriptor);
var
    nested : Boolean;

begin
    nested := CurrentExecution.Fault.Kind = fkNestedFault;
    CurrentExecution.Fault := fault;
    if nested then CurrentExecution.Fault.Kind := fkNestedFault;
end;

procedure RestoreExecutionState(var state : TExecutionState);
begin
    CurrentExecution := state;
end;

end.
