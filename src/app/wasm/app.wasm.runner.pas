{
    Prog->WASM->WASMRunner - WASM process entry point & file handler.

    app.wasm.runner registers a file-type handler for WASM binaries with
    filedispatch.  When a .wasm file is executed from the terminal,
    the handler reads the file via VFS, parses it, wires WASI hooks,
    and creates a preemptive process whose entry point drives the VM
    with budgeted ticks.

    @author(Kieron Morris <kjm@kieronmorris.me>)
}
unit app.wasm.runner;

interface

uses
    io.stdio,
    debug.tracer;

procedure init;

implementation

uses
    driver.storage.vfs,
    driver.storage.types,
    memory.heap,
    core.strings,
    io.syslog,
    core.util,
    arch.x86.util,
    proc.loader,
    proc.mgr,
    proc.types,
    driver.storage.filedispatch,
    app.wasm.shim,
    app.wasm.io,
    app.wasm.cleanup,
    wasm,
    wasm.types.builtin,
    wasm.types.context,
    wasm.types.constants;

const
    WASM_TICK_BUDGET = 1024;  { opcodes per yield iteration }
    WASI_MODULE      = 'wasi_snapshot_preview1';

{ ---- Param serialization ---- }

{ Serialize a PParamList into a flat null-terminated buffer stored
  in the shim.  Each param becomes a null-terminated string packed
  consecutively.  Sets shim^.ArgCount, ArgBuf, ArgBufSize. }
function serializeParams(shim : PProcessWASMShim; params : PParamList) : Boolean;
var
    p       : PParamList;
    total   : uint32;
    count   : uint32;
    slen    : uint32;
    dest    : uint32;
begin
    serializeParams := false;
    { First pass: count params and total buffer size }
    count := 0;
    total := 0;
    p := params;
    while p <> nil do begin
        if p^.Param <> nil then begin
            slen := core.strings.stringSize(p^.Param);
            if slen >= High(uint32) - total then exit;
            total := total + slen + 1; { string + null terminator }
            inc(count);
        end;
        p := p^.Next;
    end;

    shim^.ArgCount := count;
    shim^.ArgBufSize := total;

    if (count = 0) or (total = 0) then begin
        shim^.ArgBuf := nil;
        exit(true);
    end;

    { Allocate and fill }
    shim^.ArgBuf := pchar(kalloc(total));
    if shim^.ArgBuf = nil then exit;
    memset(uint32(shim^.ArgBuf), 0, total);
    dest := 0;
    p := params;
    while p <> nil do begin
        if p^.Param <> nil then begin
            slen := core.strings.stringSize(p^.Param);
            memcpy(uint32(p^.Param), uint32(shim^.ArgBuf) + dest, slen);
            dest := dest + slen;
            shim^.ArgBuf[dest] := #0; { null terminator }
            inc(dest);
        end;
        p := p^.Next;
    end;
    serializeParams := true;
end;

{ ---- Process entry point ---- }

procedure wasm_entry(ctx : PProcessContext);
var
    shim  : PProcessWASMShim;
    wctx  : PWASMProcessContext;
    i     : uint32;
    alive : boolean;
begin
    shim := PProcessWASMShim(ctx^.Local);
    wctx := shim^.WASMCtx;

    if not serializeParams(shim, ctx^.LaunchParams) then begin
        io.stdio.bufWriteStrLn(ctx^.StdErr, 'WASM: could not prepare arguments');
        ctx^.ExitCode := 1;
        exit;
    end;

    { Prepare the _start call frame }
    if not wasm_prepare_start(wctx) then begin
        io.stdio.bufWriteStrLn(ctx^.StdErr, 'WASM: _start export not found');
        shim^.FaultKind := wfNoStartExport;
        ctx^.ExitCode := 1;
        exit;
    end;

    { Budgeted execution loop }
    while wctx^.ExecutionState.Running do begin

        { Check for termination request }
        if ctx^.PendingMsg = smTerminate then begin
            io.stdio.bufWriteStrLn(ctx^.StdErr, 'WASM: terminated by signal');
            ctx^.ExitCode := 130;
            exit;
        end;
        if ctx^.PendingMsg = smKill then
            exit;

        { Execute a batch of opcodes }
        for i := 1 to WASM_TICK_BUDGET do begin
            { WASI calls can block while owning temporary transfer buffers. }
            ctx^.DeferKill := true;
            if ctx^.PendingMsg in [smTerminate, smKill] then begin
                ctx^.DeferKill := false;
                break;
            end;
            alive := wasm_tick(wctx);
            ctx^.DeferKill := false;
            if not alive or (ctx^.PendingMsg in [smTerminate, smKill]) then break;
        end;

        if ctx^.PendingMsg = smKill then exit;
        if ctx^.PendingMsg = smTerminate then begin
            ctx^.ExitCode := 130;
            exit;
        end;

        { Yield to scheduler after each batch }
        proc.mgr.proc_yield;
    end;

    { Propagate exit code from VM }
    ctx^.ExitCode := wctx^.ExitCode;

    { Classify any fault }
    if wctx^.ExitCode = 0 then begin
        if wctx^.ExecutionState.IP >= wctx^.ExecutionState.Limit then
            shim^.FaultKind := wfNone  { normal end-of-code }
        else
            shim^.FaultKind := wfNone; { normal proc_exit }
    end else begin
        shim^.FaultKind := wfUnexpectedHalt;
        shim^.FaultIP := wctx^.ExecutionState.IP;
    end;
end;

{ ---- File handler (called by driver.storage.filedispatch) ---- }

procedure prepare_wasm_process(ctx : PProcessContext);
begin
    PProcessWASMShim(ctx^.Local)^.ProcessCtx := ctx;
end;

function wasm_file_handler(path : pchar; params : PParamList; stdin_buf, stdout_buf, stderr_buf : POutBuf; suspended : Boolean; observer : TProcessLaunchObserver; observerData : Pointer) : uint32;
var
    shim     : PProcessWASMShim;
    wctx     : PWASMProcessContext;
    buf      : puint8;
    fh       : TFileHandle;
    fsize    : uint32;
    bytesRead : uint32;
begin
    debug.tracer.push_trace('wasmrunner.handler');
    wasm_file_handler := 0;

    { 1. Open the executable and get its size. }
    fh := driver.storage.vfs.OpenFile(path, omRead, nil);
    if fh = 0 then begin
        io.stdio.bufWriteStrLn(stderr_buf, 'WASM: cannot open file');
        exit;
    end;

    fsize := driver.storage.vfs.FileSizeFromHandle(fh);
    if fsize < 8 then begin
        driver.storage.vfs.CloseFile(fh);
        io.stdio.bufWriteStrLn(stderr_buf, 'WASM: incomplete binary header');
        exit;
    end;

    { 2. Allocate buffer and read file }
    buf := puint8(kalloc(fsize));
    if buf = nil then begin
        driver.storage.vfs.CloseFile(fh);
        io.stdio.bufWriteStrLn(stderr_buf, 'WASM: out of memory');
        exit;
    end;

    bytesRead := driver.storage.vfs.ReadFile(fh, 0, buf, fsize);
    driver.storage.vfs.CloseFile(fh);

    if bytesRead <> fsize then begin
        kfree(void(buf));
        io.stdio.bufWriteStrLn(stderr_buf, 'WASM: file read failed');
        exit;
    end;

    { 3. Create the shim before loading the VM state it owns. }
    shim := PProcessWASMShim(kalloc(SizeOf(TProcessWASMShim)));
    if shim = nil then begin
        kfree(void(buf));
        io.stdio.bufWriteStrLn(stderr_buf, 'WASM: out of memory (shim)');
        exit;
    end;
    memset(uint32(shim), 0, SizeOf(TProcessWASMShim));
    shim^.FileBuffer := buf;
    shim^.FileSize := bytesRead;
    shim^.FaultKind := wfNone;

    { 4. Parse the WASM binary. }
    wctx := wasm_load(buf, TWASMPUInt8(uint32(buf) + bytesRead));
    shim^.WASMCtx := wctx;
    if (wctx = nil) or (not wctx^.ValidBinary) then begin
        wasm_resource_cleanup(void(shim));
        io.stdio.bufWriteStrLn(stderr_buf, 'WASM: invalid binary');
        exit;
    end;

    { 6. Wire up WASI hooks to our IO bridge }
    wasm_set_fd_write(wctx, @app.wasm.io.asuro_fd_write);
    wasm_set_fd_read(wctx, @app.wasm.io.asuro_fd_read);
    wasm_set_proc_exit(wctx, @app.wasm.io.asuro_proc_exit);
    wasm_set_clock_time_get(wctx, @app.wasm.io.asuro_clock_time_get);
    wasm_set_clock_res_get(wctx, @app.wasm.io.asuro_clock_res_get);
    wasm_set_random_get(wctx, @app.wasm.io.asuro_random_get);
    wasm_set_args_sizes_get(wctx, @app.wasm.io.asuro_args_sizes_get);
    wasm_set_args_get(wctx, @app.wasm.io.asuro_args_get);
    wasm_set_environ_sizes_get(wctx, @app.wasm.io.asuro_environ_sizes_get);
    wasm_set_environ_get(wctx, @app.wasm.io.asuro_environ_get);

    { Register our direct host-function override for args_get BEFORE
      the WASI preview1 bulk registration so it takes priority in
      the first-match registry lookup. }
    wasm_register_host_func(wctx, WASI_MODULE, 'args_get',
                            @app.wasm.io.asuro_wasi_args_get);
    wasm_register_host_func(wctx, WASI_MODULE, 'environ_get', @app.wasm.io.asuro_wasi_environ_get);
    wasm_register_wasi_preview1(wctx);

    wasm_file_handler := proc.loader.launch(path, 'WASM', @wasm_entry,
        void(shim), 5, params, stdin_buf, stdout_buf, stderr_buf, false,
        @prepare_wasm_process, @wasm_resource_cleanup, suspended, observer, observerData);
    if wasm_file_handler = 0 then begin
        wasm_resource_cleanup(void(shim));
        io.stdio.bufWriteStrLn(stderr_buf, 'WASM: failed to create process');
    end;
end;

{ ---- Initialisation ---- }

procedure init;
var
    magic : array[0..3] of uint8;
begin
    debug.tracer.push_trace('wasmrunner.init');
    io.syslog.logln('WASMRUNNER', 'INIT BEGIN.');

    { One-time WASURO VM initialisation }
    wasm_init;

    { Register WASM magic ($00 $61 $73 $6D = "\0asm") with file dispatcher }
    magic[0] := $00;
    magic[1] := $61;
    magic[2] := $73;
    magic[3] := $6D;
    driver.storage.filedispatch.registerHandler(@magic[0], 4, 'WASM', @wasm_file_handler);

    io.syslog.logln('WASMRUNNER', 'INIT END.');
end;

end.
