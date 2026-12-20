# driver.storage.fs.registry

Exposes the settings registry as a device-less filesystem mounted at `/cfg`. The driver translates typed VFS filenames into logical registry keys and exchanges registry requests and replies with [the registry service](../../../svc/svc.regd.md).

A new file opened with `omCreate` becomes a registry key on its first valid write. Writes start at offset zero. `ApplyFileChanges` translates batches of `/cfg` paths before handing them to the service for atomic application.

An `OpenDirectory('/cfg', ...)` handle supports `AwaitChange` with `csSubtree`. Successful registry mutations advance the revision and wake the persistence worker, which waits for a one-second quiet period before saving.

The complex boot suite tests typed and raw paths, directory entry metadata, pending key reads, invalid write offsets, and batch path validation. Registry service tests cover the underlying value updates and persistence encoding.

## Service control

The driver registers `/dev/service/regd/control` after VFS starts. The
registry daemon opens it exclusively and sends a ready frame after it
has loaded the registry. The driver then mounts `/cfg`.

Directory creation and listing, key metadata, key reads and writes, and
atomic batches under `/cfg` submit requests and wait for a reply. Each
frame begins with three little-endian 32-bit fields.

| Frame | First field | Second field | Third field | Payload |
| --- | --- | --- | --- | --- |
| Request | Protocol version | Request ID | Operation | For directory creation, a NUL-terminated path. Other requests carry a 32-bit value type, an operation-specific 32-bit argument, a 32-bit byte count, and a NUL-terminated path. |
| Reply | Protocol version | Request ID | `TError` ordinal | An operation-specific result. |
| Ready | Protocol version | Zero | `eNone` ordinal | Empty |

Version 1 uses operation IDs 1 to 6 for create-directory, read-key,
lookup-key, list-directory, write-key, and apply-batch. Key lookup
returns an existence flag and file size as two 32-bit fields. Key reads
return up to 1,012 raw bytes per reply. Directory listing replies contain
whole entries with 32-bit type, file size, and name length, followed by
each NUL-terminated name. The request argument is the starting entry
index, and an empty page ends the listing.

Write and batch requests advertise a payload length and expose the
payload at control-file offset 1,024. Batch entries carry 32-bit type,
path length, and value length, followed by the NUL-terminated logical
path and raw value bytes. The service validates and commits the entire
batch before replying.

The transport services one request at a time. Concurrent callers yield
while the active request completes. Closing the control handle cancels
a pending request.

### Batched reads

Operation 7 reads a directory subtree. Operation 8 reads a set of typed
paths supplied as NUL-terminated strings at control-file offset 1,024.
For operation 8 the request argument is the input byte count. In both
cases the request's byte count limits the reply body to at most 64 KiB.

Each reply entry contains a 32-bit type, path length, and value length,
followed by the NUL-terminated absolute VFS path and raw value bytes.
A directory has type zero and no value. Missing paths are omitted from
batch-read replies. An oversized result returns an error so the caller
can use individual VFS operations.
## Registry namespace and status operations

The registry filesystem exposes status-preserving reads, writes and size queries through the optional VFS provider callbacks. A rejected write carries the registry service error, including when the requested payload is empty. Byte-position support is advertised for registry values. Legacy byte-count callbacks remain available.

The registry driver forwards typed-file deletion, empty-directory deletion and renaming within the registry volume to the registry service using control requests `REGISTRY_DELETE` and `REGISTRY_RENAME`. The driver validates the destination suffix for a typed rename, and the service validates the logical namespace mutation before committing it. Successful mutations advance the registry revision. The service persists deletion markers and replacement directories in the writable snapshot. See [svc.regd](../../../svc/svc.regd.md).


Open contexts carry the registry service's object identity. Status-aware requests validate that identity so a deleted and recreated path cannot accidentally refer to its previous object. Directory creation and exclusive file creation use service-side commit requests. Flush requests persistence of pending changes. A separate handle retaining an old path after rename must be reopened.
