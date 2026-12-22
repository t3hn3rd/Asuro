# ash.host.asuro

Persistent `System.IO` file streams use public VFS Open/Create, Read/Write, ReadAt/WriteAt for nonseekable providers, Seek, GetInfo, Flush and Close. Provider transfer statuses are exposed to the portable stream runtime, which manages backpressure and handle-scoped change waits.

Implements Ash's portable host contract through core.vfs.api. The adapter opens the managed process's stdin, stdout, stderr, args and env endpoints under /dev/process/<pid>/ using public VFS handles. Process endpoint transfers use ReadAt and WriteAt with the offsets required by the provider. Change waits use GetChangeRevision, AwaitChange and AwaitChanges, including explicit infinite waits for interactive input. Legacy providers can report an unknown zero-byte transfer, so the process adapter retains its existing revision-based EOF and backpressure handling.

The Asuro bootstrap supplies the PID and arena separately. The host closes its VFS handles on normal interpreter shutdown.

Working directory operations retain the VFS path helpers until the public contract exposes working-directory and canonical-path operations. The adapter copies the working directory into the Ash arena and releases the VFS-owned path through FreePath.

External command execution resolves bare names against the colon-separated PATH environment directories, validating native and WASM executable headers through the public VFS API. Explicit absolute and relative paths are also supported. The adapter requests a suspended child through /dev/process/launch, reads the PID, configures NUL-separated arguments and resumes it through control. Foreground pipelines, nested shells and background jobs continue to use the process provider's existing session lifecycle.

PATH discovery uses directory entries for files and links without opening candidates or reading their signatures. Completion and Get-Command share this listing. Executable resolution validates signatures when a command is invoked.

Explicit executable paths can identify readable device objects containing native or WASM executable images. The public API preserves their device type, and the resolver validates their signatures through the same read operation used for ordinary files.

ListItems opens directories through the public API and reads bounded variable-length TVFSDirectoryEntry records. It allocates the directory buffer in the interpreter arena, grows it on a buffer-too-small result and copies names into portable Ash entries. Public Type and Size information supplies individual item metadata, and no-follow opens preserve virtual symbolic link identity. The current path helper also checks existence for legacy providers with ambiguous open results.

Directory reads start with a 4 KiB buffer, falling back to 512 bytes if arena capacity is limited. Interactive path completion reuses directory listings through the portable host interface, reducing repeated VFS access while editing a command.

Redirection opens regular files through the public replacement and creation dispositions. Replacement no longer deletes and recreates an existing file. Append uses the existing file's Size information and explicit-offset writes. Device transfers retain provider-specific offset behavior. The optional ClearItem callback calls the public Clear operation, including for Clear-Content and zero-length Set-Content, so whole-value registry replacement remains distinct from an explicit clear. Fixed-width registry values reject an invalid empty payload without losing their previous value.

The adapter attempts public Create, Delete and Rename for item operations, retaining the legacy VFS mutation calls on providers that explicitly report unsupported operations. The public handle-based contract still needs general filesystem mutations, atomic append, sequential device streams and additional metadata. A pending file creation that cannot be committed by Clear reports a failure. Device clearing requires provider support.

The Ash clock, monotonic time and sleep callbacks remain unavailable until a VFS time provider exists.

The notification callbacks adapt the public VFS revision and wait API. Registry notifications are available at `/cfg` with Subtree scope. Individual streams depend on their owning provider's declared notification support. Ordinary FAT32 and EXT2 files currently lack that support, so waiting on them requires a future reviewed provider change.
