{
    Prog->Ping - ICMP Ping command.

    Sends 10 ICMP echo requests to a host, printing round-trip time
    for each reply. Sleeps 1 second between pings. Each invocation
    uses a heap-allocated state record so multiple terminals can app.ping
    concurrently without corrupting each other.

    @author(Kieron Morris <kjm@kieronmorris.me>)
}
unit app.divzero;

interface

uses
    io.stdio, debug.tracer;

implementation

uses
    svc.gfxd,
    proc.virtual;

var
    div0Executable, pfExecutable, crashgfxdExecutable : TVirtualExecutable;


{ ---- Command entry point (runs as a process) ---- }

procedure run_div0(Params : PParamList; stdin_buf, stdout_buf, stderr_buf : POutBuf);
begin
    asm
        XOR EAX, EAX
        DIV EAX  { this will trigger a divide by zero exception (interrupt 0) }
    end;
end;

procedure run_pf(Params : PParamList; stdin_buf, stdout_buf, stderr_buf : POutBuf);
begin
    asm
        MOV EAX, $DEADBEEF
        MOV [EAX], EAX  { this will trigger a page fault (interrupt 14) }
    end;
end;

procedure run_div0_gfxd(Params : PParamList; stdin_buf, stdout_buf, stderr_buf : POutBuf);
begin
    svc.gfxd.SHOULD_CRASH := true;  { set flag to trigger crash in graphics service }
end;

initialization
    RegisterCommandExecutable(div0Executable, '/bin/cmd/div0', 'div0',
        'Usage: div0 - trigger a divide-by-zero test fault', @run_div0);
    RegisterCommandExecutable(pfExecutable, '/bin/cmd/pf', 'pf',
        'Usage: pf - trigger a page-fault test', @run_pf);
    RegisterCommandExecutable(crashgfxdExecutable, '/bin/cmd/crashgfxd', 'crashgfxd',
        'Usage: crashgfxd - trigger a test fault in the graphics service', @run_div0_gfxd);

end.
