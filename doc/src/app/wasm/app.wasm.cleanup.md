# app.wasm.cleanup

The process manager binds `wasm_resource_cleanup` to the Asuro WASM shim. It runs when the process exits or is reaped after a kill.

The cleanup calls Wasuro's `wasm_destroy` to release VM-owned state before freeing the executable buffer and serialized arguments. It also releases the guest descriptor table, I/O scratch buffer, home path, any in-progress open path, and directory snapshot. Asuro's process FD table owns the underlying VFS handles and the process reaper closes them.
