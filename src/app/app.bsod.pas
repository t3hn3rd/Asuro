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
    Register the console command that displays a kernel panic.

    @author(Aaron Hance <ah@aaronhance.me>)
}
unit app.bsod;
{$DEFINE NOT_DANGLING} { Registered by each x86 startup. }

interface

uses
    io.stdio,
    debug.tracer;

procedure init;

implementation

uses boot.mgr, arch.platform.diagnostics;

procedure terminal_command_bsod(params : PParamList; stdin_buf, stdout_buf, stderr_buf : POutBuf);
begin
    push_trace('kernel.terminal_command_bsod');

    if paramCount(params) > 1 then begin
      arch.platform.diagnostics.fatal(getparam(0, params), getparam(1, params));
    end else begin
        io.stdio.bufWriteStrLn(stderr_buf, 'Invalid number of params.');
        io.stdio.bufWriteStrLn(stderr_buf, 'Usage: bsod <error> <info>');
    end;

    pop_trace;
end;

procedure init;
begin
    io.stdio.registerCommand('BSOD', @terminal_command_bsod, 'Force a Panic Screen.');
end;

initialization
    boot.mgr.registerBoot('app.bsod', @init, 'Panic command', 'io.stdio');

end.