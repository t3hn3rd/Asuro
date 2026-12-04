unit app.wasm;

interface

uses
    boot.mgr;

implementation

uses
    core.util,
    io.syslog,
    memory.heap,
    wasm.vm.heap,
    wasm.vm.io,
    wasm;

procedure copyMemory(source, destination : void; size : uint32);
begin
    core.util.memcpy(uint32(source), uint32(destination), size);
end;

procedure init;
begin
    if not wasm.vm.heap.register(@memory.heap.kalloc, @copyMemory, @memory.heap.kfree) then
        exit;
    wasm.vm.io.io_set_writechar(@io.syslog.logchar);
    wasm.wasm_init;
end;

initialization
    boot.mgr.registerBoot('app.wasm', @init, 'Initialize WASM VM Backend', BOOT_MGR_BARRIER_FINAL);

end.
