# driver.storage.vfs

Applications use `driver.storage.vfs` for file I/O, paths, directory listings and watches. Import `driver.storage.vfs.types` directly for handles, records, open modes and watch enums.

## File I/O

`OpenFile(path, mode, handle)` returns a `TError` and writes the process-owned handle on success. The overload `OpenFile(path, mode, errorPtr)` returns the handle, with zero indicating failure. The modes are `omRead`, `omWrite`, `omCreate` and `omReadWrite`.

`ReadFile(handle, position, buffer, length, transferred)` and `WriteFile(handle, position, buffer, length, transferred)` return a status and a byte count. The four-argument overloads return only the byte count. Use `FileSizeFromHandle` to query an existing open. Release it with `CloseFile`.

The persistent `vfs.io` service runs disk opens, asynchronous listings and deletions, and asynchronous disk reads or writes with only a synchronous provider hook. The service queues a `TVFSRequest` for each operation. Requests share one FIFO across volumes. The requesting process receives its output and callback through the scheduler. Keep buffers and output pointers valid until completion. Native asynchronous transfers still use the provider directly.

`IOTEST` stays runnable while waiting for the scheduler to deliver a completion. It reports a missed deadline after the operation releases the test buffer. Its deadline does not cancel provider I/O.

Disk-backed OpenFileAsync requests share a persistent FIFO. Submission reserves a descriptor in the caller; the provider runs in vfs.io. Keep the handle output, optional error output and callback argument alive until completion. The handle is zero while pending. The scheduler delivers completion when the owner can run, and the callback can immediately use the handle. ISO9660 and FlatFS use the same queue for their file-size lookup. RAMFS performs its in-memory lookup inline. Device nodes and device-less services also complete inline, preserving caller identity for process-owned endpoints.

## Paths and directory contents

Use `GetDirectoryListingFrom(path, baseDir)` to obtain a caller-owned snapshot. Release every successful result with `FreeDirectoryListing`, including listings of virtual directories. A nil result means the listing failed. An empty map is a successful listing.

`CreateDirectory(path, errorPtr)`, `DeleteItem(path, kind, errorPtr)` and `RenameItem(oldPath, newName, errorPtr)` return a `TError`. `ResolvePathFrom` and `ChangeDirectoryFrom` take an explicit base directory. `GetWorkingDirectory` returns an allocated copy of the current process's path.

Listings contain `PVFSItem` records with an `ItemName` and `ItemType`. For deletion pass `itFile` or `itDirectory` to select the provider operation. The same distinction applies to `DeleteItemAsync`. A mismatched kind is never retried as another kind. Rename accepts the old path and new name for either kind.

## Directory watches and change waits

For a revision watch, call `WatchDirectory(path, scope, handle, revision)`. On success it returns `eNone`, a process-owned `TWatchHandle` and the initial provider revision. Unsupported scopes return `eNotSupported` during registration. Release the registration with `UnwatchDirectory(handle)`. Settings uses `PathValid` when it only needs to check whether a directory exists.

`GetChangeRevision` gets an initial revision for a watched object. `AwaitChange(handle, scope, revision, deadlineTicks)` parks the caller until the opted-in filesystem reports readable data or a different revision. A successful return updates `revision`. Pass `0` to wait indefinitely or use `ChangeDeadlineAfter(milliseconds)` for a monotonic deadline. The wait returns `eIOTimeout` when that deadline expires and `eIOCancelled` if the handle closes while waiting. A filesystem with no hook, or a hook that does not support the requested scope, returns `eNotSupported`.

`AwaitChanges(watches, deadlineTicks, selected)` waits on up to 16 distinct
handles. Each watch specifies a handle, scope and last observed revision.
It returns the zero-based index of the first ready entry in array order
and updates that entry's revision. A handle-specific error identifies the
affected entry. Timeout and process cancellation leave `selected` at -1.
Callers that need fairness across inputs should service more than one
ready input before waiting again.

For detailed callbacks, `WatchDirectory(path, scope, callback, callbackData, handle)` returns a `TError`. The callback receives the event, the affected path, the previous path for a rename, and the caller's optional context. Paths are valid during the callback. The shorthand `WatchDirectory(path, callback, callbackData)` watches direct children and returns zero on failure. Use `csSubtree` to include descendants. Directory providers that only publish revisions reject detailed subscriptions.

FAT32 and ext2 report whether open created a directory entry. VFS publishes creation after the entry commits. Reopening an existing name produces no creation event. FAT32 serializes insertions per volume. Synchronous opens wait for directory I/O and asynchronous disk opens perform that work on the VFS I/O service.

Each process has a lazy queue of 16 detailed events. Overflow discards pending detail for the affected watch and schedules `weRescan`. The timer scheduler resumes the owner on a callback stack. Disk I/O completion takes precedence. Unwatching discards pending work, and process reaping releases registrations, queued paths and callback stack storage. A rename carries the new path and previous path. The watch follows a renamed directory. Removal of its target and volume detachment invalidate its handle.

`GetDirectoryRevision(path, scope, revision)` samples a provider revision without creating a watch. The status-returning `ReadFile` and `WriteFile` overloads accept an output byte count. Existing callers can continue using the byte-count return values.

The VFS calls the filesystem's query hook with interrupts masked. The hook must return immediately and provide the identity used by `NotifyChange`. Filesystems notify after making their updated state visible.

## Where to change an implementation

| Unit under `src/driver/storage/vfs/` | Responsibility |
|---|---|
| `vfs.files` | File handles, reads, writes, sizes and queued disk opens |
| `vfs.namespace` | Path resolution, namespace nodes, mount attachment and removal, directory creation |
| `vfs.directory` | Directory listing and snapshot disposal |
| `vfs.items` | File and directory deletion, rename and mutation notification |
| `vfs.cache` | Cached listing snapshots, reader references and generation checks |
| `vfs.watch` and `vfs.waitqueue` | Watch registration and callback delivery, wait bindings, notification and deadlines |
| `vfs.mounts` | Automatic mounting and processing the boot volume's mount script |
| `vfs.commands` | Terminal commands and the pushd/popd directory stack |
| `vfs.tests` | Ordinary and scheduled VFS regression tests, called directly by the test runner |

## Completion and lifetime rules

Device reads and writes return `eNotSupported` and zero transferred bytes when the device omits the requested hook.

Named unmount closes the files and watches opened through that mount. Other mounts of the volume retain their handles and provider state. Physical volume invalidation detaches all its mounts.

External watch teardown waits for an active callback before returning. A callback can unregister its own watch and finish its current invocation.

On partial reads and writes, the transferred byte count includes the completed prefix even when the operation returns an error. This applies to synchronous and asynchronous calls.

For device-less endpoints with readiness support and a per-open context, reads pass the requested capacity to the provider. The provider bounds the read using that context. Explicit size queries still ask for the current size.

When the last named unmount releases a filesystem context created during identification, remount runs identification before publishing the mount. A failed identification leaves the mount unavailable and can be retried.

A queued disk open can deliver its callback while the owner is parked in a VFS change wait. After callback delivery the wait rechecks its original sources and deadline. A provider error during directory listing returns nil and leaves the cache empty so the next listing retries the provider.

A directory-cache hit holds a reference to the snapshot while copying it. Invalidation immediately removes matching snapshots from lookup. Existing readers release them after copying. Disk listings sample the cache generation before the provider read and check it again before publishing their snapshot. An intervening invalidation still allows the caller to receive its listing, but skips caching that result. The generation is shared across volumes, so an unrelated mutation can also cause a later cache miss.

### Directory watch ownership

VFS owns each callback watch and its delivery queue. The first callback watch for a process creates a queue with 16 event slots. Further watches registered by that process share it. Removing a watch drops its pending events while preserving events for the owner's other watches. Removing the last watch releases the queue after any running callback returns, including a callback that unregisters itself. Process teardown releases the owner's watches through VFS.
