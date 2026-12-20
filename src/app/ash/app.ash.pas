unit app.ash;

interface

implementation

uses
    ash,
    ash.memory,
    ash.host,
    ash.host.asuro,
    memory.heap,
    io.stdio,
    proc.mgr,
    proc.types,
    proc.virtual;

const
    ARENA_CAPACITY = 1024 * 1024;

var
    executable : TVirtualExecutable;

procedure Main(context : PProcessContext);
var
    memory : Pointer;
    arena  : TAshArena;
    host   : TAshHost;
    state  : TAsuroHostState;

begin
    context^.ExitCode := 1;
    context^.DeferKill := true;
    memory := Pointer(kalloc(ARENA_CAPACITY));
    if memory <> nil then bindResource(context, rkCustom, void(memory), @kfree);
    context^.DeferKill := false;
    if context^.PendingMsg = smKill then exit;
    if memory = nil then begin
        bufWriteStrLn(context^.StdErr, 'Ash: could not allocate the interpreter arena.');
        exit;
    end;
    if not InitArena(arena, memory, ARENA_CAPACITY) then exit;
    if not InitAsuroHost(context^.ProcessID, state, host) then begin
        bufWriteStrLn(context^.StdErr, 'Ash: managed process streams are required.');
        exit;
    end;
    context^.ExitCode := ash.Run(arena, host);
    CloseAsuroHost(state);
end;

initialization
    executable.Path := '/bin/app/ash';
    executable.DisplayName := 'Ash';
    executable.EntryPoint := @Main;
    executable.DefaultPriority := 1;
    proc.virtual.RegisterExecutable(executable);

end.
