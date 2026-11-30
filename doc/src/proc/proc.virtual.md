# proc.virtual

`proc.virtual` collects built-in executable descriptors during unit initialization. Each program owns a static descriptor and assigns its path, display name, standard process entry point, and instance policy before calling `RegisterExecutable`. The registry links those records in place. Registration uses no heap allocations, and descriptor records and strings remain valid for the lifetime of the kernel.

The `proc.virtual` boot step runs after `driver.layerfs.bin`. It publishes each descriptor as a read-only virtual file containing the versioned `ASUROVX` magic header and associates the entry with its descriptor identity. Invalid descriptors and backing ISO collisions prevent publication and cause a kernel panic. The Events app is the first registered executable, at `/bin/app/eventdbg`.

`RegisterCommandExecutable` adapts an existing standard I/O command callback to the process entry point. It registers a static descriptor during unit initialization. The adapter passes process arguments and standard I/O to the callback and displays the executable's usage text when its first argument is `--help`.

`proc.virtual` registers a magic handler at the end of its publication step. File dispatch has its own earlier kernel boot step. When called, the handler opens the supplied path and verifies the LayerFS file identity against its registered descriptor and path. It passes the resolved entry point, scheduler priority, and launch inputs to [proc.loader](proc.loader.md). The process manager checks the single-instance policy when publishing the process to the process table. The registry bootstrap and Events desktop shortcut both use file dispatch.
