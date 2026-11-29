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
    Prog->app.setres - Set display resolution via GPU driver framework.

    Usage: SETRES <width> <height>
    Example: SETRES 1024 768

    Uses the GPU driver framework to switch display modes. Tries BGA first,
    then falls back to VBE/VESA.

    @author(Kieron Morris <kjm@kieronmorris.me>)
    @author(Aaron Hance <ah@aaronhance.me>)
}
unit app.setres;

interface

uses
    io.stdio, driver.video.lvgl, driver.video.gpu, core.util, arch.platform.cpu, core.strings, debug.tracer, io.syslog;

procedure init();

implementation

procedure run(Params : PParamList; stdin_buf, stdout_buf, stderr_buf : POutBuf);
var
    w, h : uint32;
    wStr, hStr : pchar;
    info : TGPUModeInfo;
    changed: boolean;

begin
    debug.tracer.push_trace('setres.run');

    if paramCount(params) < 2 then begin
        io.stdio.bufWriteStrLn(stderr_buf, 'Usage: SETRES <width> <height>');
        io.stdio.bufWriteStrLn(stderr_buf, 'Example: SETRES 1024 768');
        debug.tracer.pop_trace;
        exit;
    end;

    wStr := getParam(0, params);
    hStr := getParam(1, params);

    w := stringToInt(wStr);
    h := stringToInt(hStr);

    if (w = 0) or (h = 0) then begin
        io.stdio.bufWriteStrLn(stderr_buf, 'Error: Invalid resolution values.');
        debug.tracer.pop_trace;
        exit;
    end;

    io.stdio.bufWriteStr(stdout_buf, 'Setting resolution to ');
    io.stdio.bufWriteInt(stdout_buf, w);
    io.stdio.bufWriteStr(stdout_buf, 'x');
    io.stdio.bufWriteInt(stdout_buf, h);
    io.stdio.bufWriteStrLn(stdout_buf, 'x32...');

    { Step 1: Set display mode via GPU framework (tries BGA first, then VBE) }
    driver.video.lvgl.lvgl_lock;
    changed := driver.video.gpu.setMode(w, h, 32, info);
    driver.video.lvgl.lvgl_unlock;
    if not changed then begin
        io.stdio.bufWriteStrLn(stderr_buf, 'Error: Mode switch failed. Mode may not be supported.');
        debug.tracer.pop_trace;
        exit;
    end;

    io.stdio.bufWriteStr(stdout_buf, 'Mode set via ');
    io.stdio.bufWriteStrLn(stdout_buf, driver.video.gpu.activeDriverName());

    io.stdio.bufWriteStr(stdout_buf, 'Resolution set to ');
    io.stdio.bufWriteInt(stdout_buf, w);
    io.stdio.bufWriteStr(stdout_buf, 'x');
    io.stdio.bufWriteInt(stdout_buf, h);
    io.stdio.bufWriteStrLn(stdout_buf, 'x32 successfully.');

    debug.tracer.pop_trace;
end;

procedure init();
begin
    debug.tracer.push_trace('setres.init');
    io.stdio.registerCommand('SETRES', @Run, 'Set display resolution. Usage: SETRES <width> <height>');
    debug.tracer.pop_trace;
end;

end.
