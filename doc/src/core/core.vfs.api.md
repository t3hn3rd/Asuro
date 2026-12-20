# core.vfs.api

Application-facing VFS contract defined by the [VFS public API proposal](../../planning/vfs-api.md). The interface has no dependencies on kernel storage types. The implementation translates results and delegates to the VFS. Distinct results, kinds, dispositions, seek origins and watch scopes use explicitly numbered enums. Handles and combinable flags use uint32. Enum ordinals will be marshalled as fixed-width integers at the future system call boundary.

## Implemented operations

| Operation | Current behavior |
| --- | --- |
| Open, Create | Existing file and directory handles, directory-relative paths, supported provider creation dispositions and pending virtual symbolic links. No-follow opening supports virtual symbolic links. |
| Duplicate, Close | Handle aliases share one open description, provider context and cursor. Closing the final reference releases the description. |
| Read, Write | Sequential transfer with provider status and completed byte count on supported positioned providers. Directory Read returns whole variable-length entry records. |
| ReadAt, WriteAt | Offset-based transfer within the current 32-bit backend range. Provider status distinguishes EOF and transfer failures where available. |
| Seek, Tell | Shared byte cursor for positioned files and entry ordinal for directory snapshots. |
| Clear, SetSize | Provider-supported truncation to zero. Clear resets the cursor and SetSize preserves it. |
| Flush | Provider-supported flush. The durability guarantees depend on the provider. |
| GetInfo, SetInfo | Size and Type queries, virtual symbolic link Target query and update. Target is a length-delimited string without a terminator. |
| Delete, Rename | Identity-checked registry operations and virtual symbolic link operations. Other filesystem handle mutations require provider support. |
| GetChangeRevision, AwaitChange, AwaitChanges | Existing provider change notifications, revisions and timeout translation. |

Directory records begin with TVFSDirectoryEntry and are followed immediately by NameLength bytes of name data. A read with insufficient capacity for the next record returns vrBufferTooSmall and the required record size if no record has been emitted. The cursor remains at that record. Directory enumeration uses a snapshot for the lifetime of the open description.

Create with vokSymbolicLink reserves a pending handle. SetInfo(Target) publishes its target, and closing an incomplete handle discards the pending creation. VFS_ACCESS_WRITE_INFO authorises target changes. A normal open follows the destination. VFS_OPEN_NO_FOLLOW gives a handle to an existing virtual link, with VFS_ACCESS_READ_INFO authorising target queries. Renaming a published virtual link preserves its identity across separate no-follow handles.

## Current limits

Provider capabilities determine whether each operation is supported. Legacy count-only transfers can report vrTransferUnknown when a zero transfer has no reliable status. Nonzero resizing, append/nonblocking/restricted opening, generalized metadata and provider-specific on-disk symbolic links require further work. Sequential stream access for providers without positioned I/O and data-readiness contracts also needs further implementation. The current physical offset range is 32-bit.

AwaitChanges supports up to 16 watches. Zero timeout requests an immediate readiness check, and VFS_WAIT_INFINITE requests an indefinite wait. Finite values above High(uint32) milliseconds return vrRange. The selected watch's revision is updated on success.

Callers must keep buffers valid for the duration of each synchronous operation. General guest memory and privilege checks belong to the future system call boundary. Existing applications continue to use their current storage APIs while the public contract is verified.
