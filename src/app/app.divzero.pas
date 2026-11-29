// Copyright 2026 Aaron Hance
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// http://www.apache.org/licenses/LICENSE-2.0
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

{
    Register diagnostic commands that trigger CPU faults in the caller or graphics service.

    @author(Kieron Morris <kjm@kieronmorris.me>)
    @author(Aaron Hance <ah@aaronhance.me>)
}
unit app.divzero;
{$DEFINE NOT_DANGLING} { Registered by each x86 startup. }

interface

uses
    io.stdio, debug.tracer;

procedure init();

implementation

uses boot.mgr,
    svc.gfxd;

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
        {$ifdef CPUX86_64}
        MOV RAX, $100000000  { first page beyond the bootstrap identity map }
        MOV [RAX], EAX
        {$else}
        MOV EAX, $DEADBEEF
        MOV [EAX], EAX
        {$endif}
    end;
end;

procedure run_div0_gfxd(Params : PParamList; stdin_buf, stdout_buf, stderr_buf : POutBuf);
begin
    svc.gfxd.SHOULD_CRASH := true;  { set flag to trigger crash in graphics service }
end;

procedure init();
begin
    debug.tracer.push_trace('divzero.init');
    io.stdio.registerCommand('DIV0', @run_div0, 'Force a divide by zero exception.');
    io.stdio.registerCommand('PF', @run_pf, 'Force a page fault.');
    io.stdio.registerCommand('CRASHGFXD', @run_div0_gfxd, 'Force a divide by zero exception in the graphics service.');
end;

initialization
    boot.mgr.registerBoot('app.divzero', @init, 'Fault commands', 'io.stdio');

end.