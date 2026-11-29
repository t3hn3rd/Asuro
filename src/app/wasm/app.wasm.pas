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
    Initialize the WebAssembly runtime and its I/O hooks.

    @author(Aaron Hance <ah@aaronhance.me>)
}
unit app.wasm;

interface

procedure init;

implementation

uses
    io.syslog,
    wasm.vm.io,
    wasm;

var
    initialized: boolean = false;

procedure init;
begin
    if initialized then exit;
    wasm.vm.io.io_set_writechar(@io.syslog.logchar);
    wasm.wasm_init;
    initialized := true;
end;

end.
