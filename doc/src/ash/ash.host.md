# ash.host

Persistent stream callbacks expose independent open modes and access rights, status-bearing reads and writes, seeking, length queries and flushing. Stream values reuse the existing close and revision-wait callbacks, retaining the same host handle for their lifetime.

Defines the portable host contract. The host supplies byte-oriented standard input, output and error callbacks, text-file loading and launch arguments. File and argument buffers are allocated from the supplied interpreter arena, with their ownership transferred to Ash on success. Arguments are NUL-delimited and begin with the executable path.

`GetLocation` returns an arena-owned copy of the process working directory. `SetLocation` requests a working directory change and reports whether the host accepted it. The host resolves relative directory paths according to its filesystem rules.

`StartExternal` accepts a command name, a borrowed NUL-separated argument buffer that excludes the executable name and a flag for merging stderr into stdout. It returns an opaque child record containing process identity and stream handles. `ReadHandle`, `WriteHandle`, `WaitHandles`, `ControlChild` and `ReleaseChild` provide nonblocking stream transfers, readiness, control and resource release. `ConsoleInput` identifies the host's own input stream. The interpreter owns the argument buffer and coordinates execution of native groups. The earlier synchronous `ExecuteExternal` callback remains available for hosts which only implement standalone command execution.

`OpenStream`, `ReadStream`, `WriteStream` and `CloseStream` expose file redirection with read, replace and append modes. The host maintains file positions and reports transferred byte counts. `StartJob` launches an independent interpreter for background command source using the same opaque child interface.

`ListItems` returns an arena-owned directory listing containing a display path and linked metadata entries with names, kinds and lengths. A host can also return an individual file entry for an explicit file path. `FreeAshDirectoryListing` releases the returned entries and path.

The host exposes environment loading and replacement and executable discovery. Executable listings return arena-owned names and full paths for completion and command discovery.

The host exposes optional item information, create, clear, delete and rename callbacks. ClearItem explicitly clears an existing item or, when allowCreate is true, creates and clears a missing item. This preserves whole-value replacement semantics on providers that validate the complete payload before committing it. Item metadata uses portable directory kinds and sizes. Filesystem commands combine these callbacks with existing directory listings and file streams. Optional clock, monotonic time and sleep callbacks are used by Get-Date, Measure-Command and Start-Sleep; hosts without these capabilities report an unavailable operation.

OpenWatch, WatchRevision and AwaitRevision optionally expose object, children and subtree revision notifications through an opaque handle. AwaitRevision distinguishes changes, timeout, cancellation and failure. Streams that expose records through offset-zero reads can identify that behavior with ZeroOffset. Hosts without notification support report the capability as unavailable.
