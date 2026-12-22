{
    ProcTypes - Type definitions for the preemptive process management system.

    Defines process states, system messages, context records, and resource
    bindings used by proc.mgr.pas and arch.x86.proc.sched.pas.

    @author(Kieron Morris <kjm@kieronmorris.me>)
    @author(Aaron Hance <ah@aaronhance.me>)
}
unit proc.types;

interface

uses
    io.stdio,
    proc.execution;

const
    { Per-process virtual stack reservation and initial physical backing. }
    PROCESS_STACK_RESERVE_SIZE = 8 * 1024 * 1024;
    PROCESS_STACK_SIZE = 16 * 1024;

    { Base quantum multiplier: quantum = Priority * BASE_QUANTUM ticks }
    BASE_QUANTUM = 5;

type
    { Forward declaration }
    PProcessContext = ^TProcessContext;

    { Process states }
    TProcessState = (
        psCreated,      { Allocated, stack prepared, not yet scheduled }
        psRunning,      { Currently executing on the main thread }
        psReady,        { Runnable but not the current process }
        psSuspended,    { Paused - will not be scheduled }
        psAwaiting,     { Blocked on I/O or event - will not be scheduled }
        psFinished,     { Terminal state - safe to reap }
        psError         { Unrecoverable error - safe to reap }
    );

    { System messages delivered to processes }
    TProcessSysMsg = (
        smNone,         { No message }
        smTerminate,    { Graceful shutdown requested }
        smKill,         { Immediate forced shutdown }
        smSuspend,      { Pause execution }
        smResume,       { Resume from suspended }
        smInput,        { New data available on stdin }
        smChildExited,  { A child process has exited }
        smCustom        { User-defined message (payload in MsgData) }
    );

    { Process entry point - a procedure that IS the process.
      When this procedure returns, the process is finished. }
    TProcessEntryPoint = procedure(ctx : PProcessContext);
    TProcessLaunchObserver = procedure(ctx : PProcessContext; data : Pointer);

    PProcessIDReservation = ^TProcessIDReservation;
    TProcessIDReservation = record
        PID  : uint32;
        Next : PProcessIDReservation;
    end;

    { Resource binding core.types }
    TResourceKind = (
        rkSocket,       { TCP/UDP socket }
        rkTimer,        { A timer hook }
        rkFileHandle,   { VFS file descriptor }
        rkCustom        { Arbitrary pointer }
    );

    { Resource cleanup callback }
    TResourceCleanup = procedure(handle : void);

    PResourceBinding = ^TResourceBinding;
    TResourceBinding = record
        Kind    : TResourceKind;
        Handle  : void;
        Cleanup : TResourceCleanup;
    end;

    { Process context - the core data structure for each process }
    TProcessContext = record
        { Identity }
        ProcessID   : uint32;
        Name        : array[0..31] of char;
        ParentID    : uint32;

        { State }
        State       : TProcessState;
        ExitCode    : uint32;
        DeferKill   : Boolean;

        { StdIO - per-process I/O buffers }
        StdIn       : POutBuf;
        StdOut      : POutBuf;
        StdErr      : POutBuf;
        LaunchParams : PParamList;
        ExecutablePath : PChar;

        { Entry point }
        EntryPoint  : TProcessEntryPoint;

        { Context switch state }
        SavedESP            : uint32;
        SavedExecutionState : TExecutionState;
        StackLimit          : PtrUInt; { Lowest reserved address, including guard }
        StackBase           : void;    { Lowest committed address }
        StackTop            : uint32;

        { Scheduling }
        Priority    : uint8;
        Quantum     : uint16;
        TicksUsed   : uint16;
        CpuTicks    : uint32; { Total PIT ticks charged to this process }

        { System messages }
        PendingMsg  : TProcessSysMsg;
        MsgData     : void;

        { Resource bindings (PDList of TResourceBinding) }
        Resources   : void;

        { Per-process file descriptor table (PFDTable from driver.storage.fdtable.pas) }
        FDTable     : void;
        PendingStorageTransfers : uint32;

        { Per-process working directory — heap-allocated, defaults to '/' }
        Cwd         : pchar;
        Environment : PChar;
        EnvironmentSize : uint32;
        EnvironmentDefined : Boolean;

        { User-defined state }
        Local       : void;
    end;

implementation

end.
