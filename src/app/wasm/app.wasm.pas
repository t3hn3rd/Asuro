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

}
unit app.wasm;

interface

implementation

uses
    boot.mgr, io.syslog,
    wasm.vm.io,
    wasm;

procedure init;
begin
    wasm.vm.io.io_set_writechar(@io.syslog.logchar);
    wasm.wasm_init;
end;

initialization
    boot.mgr.registerBoot('app.wasm', @init, 'Initialize WASM VM Backend', BOOT_MGR_BARRIER_FINAL);

end.
