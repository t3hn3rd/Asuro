{
    Prog->WASM->WASMCleanup - Tears down all WASURO VM allocations.

    Called via proc.mgr.bindResource when a WASM process exits
    or is killed. Releases Wasuro state and Asuro-owned shim allocations.

    @author(Kieron Morris <kjm@kieronmorris.me>)
}
unit app.wasm.cleanup;

interface

{ Signature matches TResourceCleanup = procedure(handle : void) }
procedure wasm_resource_cleanup(handle : void);

implementation

uses
    app.wasm.shim,
    driver.storage.vfs,
    memory.heap,
    wasm;

procedure wasm_resource_cleanup(handle : void);
var
    shim : PProcessWASMShim;
begin
    if handle = nil then exit;
    shim := PProcessWASMShim(handle);

    wasm_destroy(shim^.WASMCtx);
    if shim^.FileBuffer <> nil then kfree(void(shim^.FileBuffer));
    if shim^.ArgBuf <> nil then kfree(void(shim^.ArgBuf));
    if shim^.GuestFDs <> nil then kfree(void(shim^.GuestFDs));
    if shim^.IOBuffer <> nil then kfree(void(shim^.IOBuffer));
    if shim^.HomePath <> nil then kfree(void(shim^.HomePath));
    if shim^.PendingPath <> nil then kfree(void(shim^.PendingPath));
    FreeDirectoryListing(shim^.HomeListing);
    kfree(void(shim));
end;

end.
