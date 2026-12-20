# VFS public API design proposal

Status: proposed for discussion.

## Objective

Introduce a unified, handle-based public interface for accessing all Asuro VFS objects. Ordinary files, directories, symbolic links, devices, registry values, service endpoints and other virtual objects will share the same lifecycle and operations. Each object's owning driver determines the meaning of its data, which operations it supports and how those operations are performed.

The proposed `src/core/core.vfs.api.pas` unit will provide the public Pascal interface. Initially it will call the existing `driver.storage.vfs` implementation directly. It will eventually provide the application interface to VFS operations through `INT` or `SYSENTER` system calls. This allows the application-facing contract to be established while the underlying kernel implementation evolves.

The immediate consumer is Ash, whose first major OS module will be `Asuro.Core.Registry`. Establishing this interface as an independent Asuro feature allows it to be reviewed and merged separately before the Ash branch is merged.

## Public operations

The following 20 operations describe the proposed public surface. Their candidate Pascal signatures are listed below for review. Each operation represents an individual request to the VFS. Transactional guarantees across multiple operations depend on the owning driver and its storage model.

### Lifecycle

| Operation | Description |
| --- | --- |
| `Open` | Open an existing VFS object and obtain a handle with the requested access and opening disposition. |
| `Create` | Create a VFS object of a requested type and obtain its handle. |
| `Duplicate` | Duplicate an existing handle, subject to its access rights and lifetime rules. |
| `Close` | Release a handle and its associated resources. |

### Data access

| Operation | Description |
| --- | --- |
| `Read` | Read data using the handle's current position. |
| `Write` | Write data using the handle's current position. |
| `Seek` | Change the current position of a seekable handle. |
| `Tell` | Retrieve the current position of a handle. |
| `ReadAt` | Read data at an explicit position while preserving the current position. |
| `WriteAt` | Write data at an explicit position while preserving the current position. |
| `Clear` | Empty the object's contents while preserving its identity and metadata, and reset the handle's position to the beginning. |
| `SetSize` | Resize the object's contents when the driver supports resizing. |
| `Flush` | Commit pending changes according to the owning driver's persistence contract. |

### Object management

| Operation | Description |
| --- | --- |
| `GetInfo` | Retrieve object metadata, type and supported capabilities. |
| `SetInfo` | Modify supported object metadata. |
| `Delete` | Remove an object, subject to the driver's access and lifetime rules. |
| `Rename` | Change an object's name or location, subject to the driver's namespace and filesystem constraints. |

### Change notification

| Operation | Description |
| --- | --- |
| `GetChangeRevision` | Retrieve the current change revision for an object and the requested watch scope. |
| `AwaitChange` | Wait for an object to change or become ready, with optional timeout and cancellation. |
| `AwaitChanges` | Wait on multiple object handles and report the ready object. |

The existing VFS revision and wait primitives provide the foundation for change notification, including object, children and subtree scopes where the owning driver supports them. The revision is associated with the observed object and scope so callers can capture it before inspecting state and subsequently wait without losing an intervening notification.

## Proposed Pascal interface

The following declarations are the candidate interface for `core.vfs.api`. They use explicitly numbered Pascal enums for mutually exclusive values, fixed-width integer handles and bitmasks for combinable access rights and options. Every operation returns a typed result. Enum ordinals will be marshalled as `uint32` values in the future system call interface. The native Pascal enum size and record layout remain compiler-dependent, so the syscall dispatcher must use an explicitly defined wire representation. The proposed numeric values remain subject to review before the ABI is published.

```pascal
type
    TVFSHandle = uint32;
    TVFSResult = (
        vrSuccess           = 0,
        vrUnknown           = 1,
        vrNotSupported      = 2,
        vrOutOfMemory       = 3,
        vrInvalidArgument   = 4,
        vrInUse             = 5,
        vrNotFound          = 6,
        vrInvalidName       = 7,
        vrNameTooLong       = 8,
        vrAlreadyExists     = 9,
        vrDirectoryNotEmpty = 10,
        vrNotDirectory      = 11,
        vrAccessDenied      = 12,
        vrReadOnly          = 13,
        vrInvalidPath       = 14,
        vrHandleLimit       = 15,
        vrInvalidHandle     = 16,
        vrNoSpace           = 17,
        vrIoError           = 18,
        vrTimeout           = 19,
        vrCancelled         = 20,
        vrNotReady          = 21,
        vrDeviceRemoved     = 22,
        vrWouldBlock        = 23,
        vrRange             = 24,
        vrBufferTooSmall    = 25,
        vrEndOfData         = 26,
        vrTransferUnknown   = 27
    );
    TVFSObjectKind = (
        vokFile         = 1,
        vokDirectory    = 2,
        vokSymbolicLink = 3,
        vokDevice       = 4
    );
    TVFSAccess = uint32;
    TVFSOpenOptions = uint32;
    TVFSOpenDisposition = (
        vodOpenExisting    = 0,
        vodOpenReplace     = 1,
        vodCreateNew       = 2,
        vodCreateOrOpen    = 3,
        vodCreateOrReplace = 4
    );
    TVFSSeekOrigin = (
        vsoStart   = 0,
        vsoCurrent = 1,
        vsoEnd     = 2
    );
    TVFSRenameOptions = uint32;
    TVFSChangeScope = (
        vcsObject   = 0,
        vcsChildren = 1,
        vcsSubtree  = 2
    );

    PVFSChangeWatch = ^TVFSChangeWatch;
    TVFSChangeWatch = record
        Handle   : TVFSHandle;
        Scope    : TVFSChangeScope;
        Revision : uint64;
    end;
```

### Lifecycle signatures

```pascal
function Open(base : TVFSHandle; path : PChar; access : TVFSAccess; options : TVFSOpenOptions; disposition : TVFSOpenDisposition; var handle : TVFSHandle) : TVFSResult;
function Create(base : TVFSHandle; path : PChar; kind : TVFSObjectKind; access : TVFSAccess; options : TVFSOpenOptions; disposition : TVFSOpenDisposition; var handle : TVFSHandle) : TVFSResult;
function Duplicate(handle : TVFSHandle; var duplicateHandle : TVFSHandle) : TVFSResult;
function Close(handle : TVFSHandle) : TVFSResult;
```

The path may be absolute or relative to the supplied directory handle. A base handle of zero selects the process working directory for relative paths. Access specifies the requested read, write, metadata and namespace permissions. Options include whether the final symbolic link is followed. Opening dispositions express whether an existing object must exist, must be replaced, or whether creation is permitted. `Open` resolves an existing object. `Create` supplies the requested kind for a new object and may support exclusive creation, open-or-create and create-or-replace dispositions. The access and disposition combinations supported by each operation must be agreed before implementation. Both operations return an invalid handle on failure. A duplicated handle retains the access rights of the original, with its position-sharing semantics to be agreed.

### Data access signatures

```pascal
function Read(handle : TVFSHandle; buffer : Pointer; length : uint32; var transferred : uint32) : TVFSResult;
function Write(handle : TVFSHandle; buffer : Pointer; length : uint32; var transferred : uint32) : TVFSResult;
function Seek(handle : TVFSHandle; offset : sint64; origin : TVFSSeekOrigin; var position : uint64) : TVFSResult;
function Tell(handle : TVFSHandle; var position : uint64) : TVFSResult;
function ReadAt(handle : TVFSHandle; position : uint64; buffer : Pointer; length : uint32; var transferred : uint32) : TVFSResult;
function WriteAt(handle : TVFSHandle; position : uint64; buffer : Pointer; length : uint32; var transferred : uint32) : TVFSResult;
function Clear(handle : TVFSHandle) : TVFSResult;
function SetSize(handle : TVFSHandle; size : uint64) : TVFSResult;
function Flush(handle : TVFSHandle) : TVFSResult;
```

The data length is the number of bytes supplied or available in the caller's buffer. The transferred count reports the bytes actually accepted or returned. Current-position operations advance according to the transfer and the owning driver's position semantics. `Seek` supports an offset relative to the beginning, current position or end where the driver can represent those positions. Positions and sizes use 64-bit types so the public interface can grow beyond the existing VFS's 32-bit offsets. The initial adapter must reject unsupported sizes and offsets explicitly. Directory positions may represent enumeration cursors, and the driver may restrict the seek operations it supports.

### Object management signatures

```pascal
function GetInfo(handle : TVFSHandle; key : PChar; buffer : Pointer; capacity : uint32; var length : uint32) : TVFSResult;
function SetInfo(handle : TVFSHandle; key : PChar; data : Pointer; length : uint32) : TVFSResult;
function Delete(handle : TVFSHandle) : TVFSResult;
function Rename(handle : TVFSHandle; base : TVFSHandle; path : PChar; options : TVFSRenameOptions) : TVFSResult;
```

Metadata keys identify values through the extensible metadata contract described below. `GetInfo` reports the returned byte length or the required capacity if the buffer is too small. Passing a nil buffer with zero capacity queries the required size. Callers can retry if mutable metadata grows before a subsequent read. `Rename` takes a destination path relative to the supplied directory handle, or an absolute path. Options express whether an existing destination can be replaced. An unsupported cross-filesystem rename returns an error. Copying and deleting across filesystems remains a higher-level operation. Deletion and renaming apply to the object or namespace entry referred to by the handle, including a symbolic link opened with the no-follow option.

### Change notification signatures

```pascal
function GetChangeRevision(handle : TVFSHandle; scope : TVFSChangeScope; var revision : uint64) : TVFSResult;
function AwaitChange(handle : TVFSHandle; scope : TVFSChangeScope; var revision : uint64; timeoutMilliseconds : uint64) : TVFSResult;
function AwaitChanges(watches : PVFSChangeWatch; count : uint32; timeoutMilliseconds : uint64; var selected : sint32) : TVFSResult;
```

Revisions are opaque provider-issued values. A successful wait updates the relevant revision, and `AwaitChanges` returns the zero-based index of the selected watch. A pointer and explicit count keep the watch array compatible with a future syscall dispatcher. As a proposed public timeout convention, zero checks immediately and `High(uint64)` waits indefinitely. The adapter translates those values into the existing driver's monotonic deadline representation. Timeout and cancellation are explicit result codes. The maximum watch count, selected index on handle-specific errors and handling of concurrent object invalidation should follow the existing VFS contract unless a change is agreed.

Paths and metadata keys are bounded, NUL-terminated UTF-8 strings. Their encoding, maximum lengths and validation rules form part of the public contract. Caller-provided buffers, arrays and output parameters have explicit lengths or fixed-size representations, and will be validated at the future privilege boundary.

## Unified object semantics

All objects use the same handle type and public operations. An object's type and capabilities describe how a caller should interpret the data and which operations are available. Unsupported operations return an explicit error.

| Object | Read | Write | Seek | Clear |
| --- | --- | --- | --- | --- |
| Ordinary file | File bytes | File bytes | Byte position | Truncate to zero length |
| Directory | Standard directory-entry records | Driver-defined, if supported | Enumeration position, if supported | Driver-defined, if supported |
| Symbolic link | Resolved target data | Resolved target data | Resolved target position | Resolved target contents |
| Registry value | Encoded value bytes | Validated value payload | Driver-defined | Empty value, where valid |
| Device or service endpoint | Provider-defined bytes or records | Provider-defined bytes or records | Driver-defined, if supported | Driver-defined, if supported |

Directories participate in ordinary `Open`, `Read`, `Seek` and `Close` operations. The public API will define a directory-entry representation containing the name, object type and available metadata, allowing callers to enumerate through caller-owned buffers. The representation and record-boundary rules must permit bounded reads and distinguish completed enumeration from a temporarily unavailable result or a buffer that is too small. Symbolic links resolve their targets during normal opening. An explicitly opened no-follow handle refers to the link itself and exposes its destination through metadata. Such a handle supports the metadata and namespace operations appropriate to a symbolic link. Ordinary data operations on the link itself may be rejected.

Namespace operations should support paths relative to an open directory handle as well as absolute paths and the process working directory. The exact behaviour of deletion or renaming while handles remain open, and of duplicated handles sharing positions, requires agreement as part of the handle contract.

## Object information and capabilities

`GetInfo` should expose the object type, available size, attributes, timestamps and capabilities. Example capabilities include readable, writable, seekable, clearable, resizable, enumerable, watchable and whole-value replacement. Drivers may omit unsupported metadata and capabilities. The API will enforce the access rights granted when opening a handle alongside the driver's operation-specific validation.

### Extensible metadata

Metadata is addressed by string keys with a defined value type for each key. The owning driver provides the value, validates writes and determines mutability. This gives all objects a common metadata mechanism without requiring changes to the public VFS interface every time a driver introduces a new property.

Standard metadata keys have shared semantics across all supporting drivers. Each driver maps them to its native representation and reports unsupported properties explicitly. For example, `ReadOnly` exposes a consistent read-only state regardless of whether the underlying filesystem stores a native attribute bit or derives access from permissions. Ordinary applications can use the standard keys independently of the underlying filesystem.

| Standard key | Proposed value type | Meaning |
| --- | --- | --- |
| `Name` | UTF-8 string | Object name |
| `Type` | `uint32` | Public VFS object kind |
| `Size` | `uint64` | Size in bytes, if meaningful |
| `Attributes` | `uint32` | Standardised VFS attributes |
| `ReadOnly` | Boolean encoded as one byte, zero or one | Effective object read-only state |
| `CreatedTime` | `uint64` | Creation timestamp, where available |
| `ModifiedTime` | `uint64` | Modification timestamp, where available |
| `Target` | UTF-8 string | Symbolic link destination |
| `Capabilities` | `uint64` | Public operation capability mask |
| `Properties` | Sequence of property descriptors | Discoverable metadata keys and their types and access flags |

Timestamp units and epoch, standard attribute and capability bits, and the exact standard metadata catalogue require agreement. String payloads contain UTF-8 bytes with the explicit byte length supplied to the metadata operation. Numeric payloads have a defined fixed width, and the public byte representation should be little-endian.

Drivers may also publish namespaced extended keys such as `NTFS.Compressed`, `NTFS.Encrypted`, `EXT2.Permissions` or `EXT2.Inode`. These illustrate properties that a driver could expose independently of the standard catalogue. Extended properties are intended for filesystem-specific functionality, diagnostics and administration. A caller can discover and present them generically. Applications using the standard metadata keys do not need to identify the filesystem or interpret its native attributes.

The read-only `Properties` key is proposed as the metadata discovery mechanism. It returns a bounded sequence of self-describing records containing each available key's name, value type, readability, writability and value-size information. Each record uses a fixed-width header and length-delimited UTF-8 key bytes. The record layout, type identifiers, variable-length value convention and case-sensitivity rules are to be agreed. This uses `GetInfo` for discovery through a caller-owned buffer, preserving the existing operation surface.

```pascal
SetInfo(handle, 'Target', target, targetLength);
SetInfo(handle, 'Attributes', @attributes, SizeOf(attributes));
SetInfo(handle, 'ReadOnly', @readOnly, SizeOf(readOnly));
```

The examples assume `attributes` is a `uint32`, `readOnly` is a `uint8` containing zero or one, and `targetLength` is the length of the UTF-8 target in bytes. The VFS and owning driver validate the property identifier, expected type and payload length before applying an update. A failed update must preserve the previous metadata value.

### Symbolic link creation and modification

A symbolic link's destination is object metadata. The proposed creation lifecycle uses the same `Create`, `SetInfo` and `Close` operations used by other VFS objects.

```text
Create(path, SymbolicLink) -> handle
SetInfo(handle, "Target", target, targetLength)
Close(handle)
```

A newly created symbolic link remains pending until its required `Target` property is successfully set. Closing an incomplete handle discards the pending object. An existing symbolic link can be opened with `NoFollow`, inspected with `GetInfo` and updated with `SetInfo` where its driver permits a target change. Ordinary `Open` calls follow the link and give the caller a handle to its destination. Directory creation uses `Create` followed by `Close`, with no mandatory content payload.

Opening disposition should allow an application to request replacement of existing contents. An ordinary writable file can be cleared on opening for replacement. A typed registry value, such as a `.u32` value, can retain its current contents until a complete valid replacement is written. Devices and virtual files follow their published write contracts. An explicit `Clear` request must fail when an empty object payload is invalid.

This permits Ash to preserve the standard `Set-Content`, `Clear-Content`, `Out-File` and redirection syntax. The Asuro host adapter can express the intended operation using the public VFS API, and the owning driver can apply the appropriate semantics without Ash identifying filesystems by path.

## Storage architecture and responsibility boundaries

The public VFS API separates application-facing object operations from filesystem implementations and block-device access. Each layer owns a specific contract and delegates the work behind that contract to the appropriate lower-level component.

| Layer | Responsibilities |
| --- | --- |
| `core.vfs.api` | Define the public operation signatures, types and result codes, and provide the application-facing entry points. Initially forward requests directly to the VFS, and eventually marshal requests through the system call interface. The API is independent of filesystem formats, volume geometry, device protocols and internal VFS structures. |
| `driver.storage.vfs` | Own the VFS namespace, path resolution, mount selection, symbolic link resolution, per-process handles, access checks, operation dispatch, change coordination and object lifetime. Translate public requests into the registered provider contracts. Filesystem internals and on-disk formats remain encapsulated within their respective drivers. |
| `driver.storage.fs.mgr` | Register filesystem implementations, probe volumes and associate a detected filesystem with the volume. |
| `driver.storage.fs.*` | Implement the operations supported by the owning filesystem or virtual provider, including data, metadata, namespace mutations and provider-specific validation. A disk-backed filesystem maps logical file positions to storage blocks and manages format-specific allocation and metadata. A virtual filesystem implements its own object semantics and may use an in-memory structure or a backing service. |
| `driver.storage.vol.*` | Discover and manage volumes and partition tables, publish volume geometry and associate volumes with their backing storage devices. Volume information provides the partition offset and bounds used when translating filesystem block addresses into device addresses. |
| `driver.storage.mgr` and `driver.storage.iorequest` | Provide the common block-I/O request interface and request lifecycle. Register physical storage devices, coordinate queued requests, dispatch I/O through the device's controller and deliver completion results. |
| `driver.storage.ctl.*` | Implement controller-specific block-device transport and hardware operations. Translate dispatched storage requests into the relevant hardware or transport protocol, such as AHCI, IDE or USB mass storage. |

The intended application dependency is `core.vfs.api`. All consumers of the public VFS object operations should eventually migrate to this unit, including existing kernel applications and services. Kernel-side provider registration, mounting, change notification and other internal storage interfaces remain responsibilities of the appropriate storage layers. Filesystem drivers continue to use the lower-level storage contracts for block I/O.

![Eight-layer VFS architecture showing the public API, system call boundary, VFS dispatch and virtual and block-backed providers](vfs-api-architecture.svg)

The diagram shows the intended responsibility and request boundaries. The current disk filesystem implementations use volume information to calculate device sector addresses and issue requests to `driver.storage.mgr`; the volume manager provides geometry and partition management rather than acting as a mandatory I/O forwarding layer. Virtual providers may bypass block storage entirely. Layered filesystems may also delegate to other VFS objects through the internal VFS contract.

## Application and kernel boundary

The application-facing interface should be designed for a future privilege boundary from the outset.

- Opaque process-owned handles, with no exposure of kernel pointers, internal VFS object references or filesystem driver descriptors.
- Fixed-width public types, explicit record layouts and stable operation and error identifiers suitable for a system call ABI.
- Caller-owned buffers with explicit capacities and transferred lengths. The future kernel dispatcher must validate user memory ranges and access rights.
- Explicit operation results that distinguish success, unsupported operations, end of data, partial transfers, temporarily unavailable data, timeout, cancellation and other failures. A successful zero-length write must be distinguishable from a rejected write.
- Bounded directory enumeration and change-watch arrays. Public notifications and asynchronous completion should avoid passing kernel callback pointers across the future system call boundary.
- Predictable handle cleanup, including process exit, object invalidation and cancellation of outstanding operations.

Existing internal VFS APIs, filesystem registration, mounting and provider notification mechanisms remain available to kernel-side components during the transition. Applications using the new interface will depend on `core.vfs.api`, while the existing internal VFS remains responsible for resolving handles, managing lifetime and dispatching requests.

## WASI compatibility assessment

Asuro's current WASM runner registers WASI Preview 1 host functions under `wasi_snapshot_preview1`. The Asuro-side read and write hooks currently serve standard input, output and error. A future WASI filesystem adapter can use `core.vfs.api` for general file access while retaining the WASM runtime's guest-facing ABI. See [app.wasm.runner](../src/app/wasm/app.wasm.runner.md) and [app.wasm.io](../src/app/wasm/app.wasm.io.md).

The proposed handle-based operations cover the main filesystem needs of WASI Preview 1 and provide a useful foundation for Preview 2 descriptors and streams. The following mapping assesses the proposed semantics. It does not imply that the corresponding filesystem drivers or WASM host functions already implement them. See the [WASI Preview 1 function interface](https://docs.wasmtime.dev/api/wasmtime_wasi/p1/wasi_snapshot_preview1/index.html) and [WASI 0.2 filesystem interface](https://github.com/WebAssembly/wasi-filesystem/blob/main/wit/types.wit).

| WASI Preview 1 operation | Proposed VFS mapping | Design considerations |
| --- | --- | --- |
| `path_open` | `Open` or `Create` | Map open flags, access rights, directory and symbolic link options, creation and truncation dispositions. |
| `fd_close` | `Close` | Release the corresponding underlying handle. |
| `fd_read`, `fd_write` | `Read`, `Write` | Translate vector buffers and preserve partial transfers, EOF and errors. A single logical write to a whole-value provider may require combining buffers. |
| `fd_pread`, `fd_pwrite` | `ReadAt`, `WriteAt` | Preserve the current position and use full-width offsets. |
| `fd_seek`, `fd_tell` | `Seek`, `Tell` | Map seek origins and signed relative offsets. |
| `fd_filestat_get`, `path_filestat_get` | `GetInfo`, with a temporary relative `Open` for paths | Standard metadata must represent object identity, type, size, link count and timestamps as appropriate. |
| `fd_filestat_set_size` | `SetSize` | Growing a regular file must provide zero-filled new bytes. |
| `fd_filestat_set_times`, `path_filestat_set_times` | `SetInfo`, with a temporary relative `Open` for paths | Define access and modification timestamp semantics, including leaving a timestamp unchanged and setting it to the current time. |
| `fd_sync`, `fd_datasync` | `Flush` | A full data-and-metadata flush can also satisfy the data-only request. |
| `fd_readdir` | `Read` on a directory, with an appropriate cursor | Convert the standard VFS directory-entry format to WASI records and enumeration cookies. |
| `path_create_directory` | `Create` with directory kind, then `Close` | Creation must honour exclusive creation and namespace access rules. |
| `path_unlink_file`, `path_remove_directory` | Open the entry without following the final link, `Delete`, then `Close` | Enforce the requested entry kind and directory emptiness rules. |
| `path_rename` | Relative `Open`, `Rename`, `Close` | Preserve source and destination directory restrictions and namespace mutation semantics. |
| `path_symlink`, `path_readlink` | `Create` with symbolic link kind and `SetInfo(Target)`, or no-follow `Open` and `GetInfo(Target)` | The adapter publishes the link only after the target has been set successfully. |
| `fd_prestat_get`, `fd_prestat_dir_name`, `fd_renumber` | WASI adapter descriptor table and VFS handles | Preserve preopened directory names and atomically manage guest descriptor numbers. |
| `fd_fdstat_get`, `fd_fdstat_set_flags`, `fd_fdstat_set_rights` | VFS capabilities, handle options and adapter rights tracking | Define append, nonblocking and synchronised I/O behaviour and allow privileges to be reduced. |
| `poll_oneoff` | `AwaitChanges` and clock integration | Read and write readiness, hangup and deadline handling require more detailed wait semantics. |
| `path_link`, `fd_allocate`, `fd_advise` | Further design or explicit unsupported result | Hard links require a namespace alias to an existing object, allocation requires a guarantee about backing storage, and advice is an optimisation hint. |

### Contract points to resolve before finalising the API

- **Restricted relative access.** WASI adapters need directory handles with scoped authority and operation rights. The VFS should support a constrained relative-resolution mode that prevents traversal outside the permitted directory, including through parent components, symbolic links, concurrent namespace changes and mount boundaries. Guest descriptors must carry base and inheriting rights, and the WASI adapter must validate them before opening or mutating a child. Absolute host paths and the implicit process working directory are not available to a guest through its restricted directory handles. See the [WASI filesystem path resolution rules](https://github.com/WebAssembly/wasi-filesystem/blob/main/path-resolution.md).
- **Directory enumeration.** Preserve a resumable enumeration cursor for each opened directory, with stable cookies for the lifetime of the relevant enumeration. The adapter must translate a potentially partial WASI directory record at a guest buffer boundary and resume from the correct cookie. Preview 2 independent enumeration streams can be backed by separate directory handles or independent cursor state.
- **Readiness and waiting.** Object revision changes and I/O readiness are distinct observations. Consider adding a read, write or change interest to each watch, with readiness information such as readable or writable state and hangup where appropriate. The adapter must distinguish EOF from temporary lack of data, return ready events for the requested interests, handle a descriptor subscribed for both reading and writing and combine VFS waits with clock deadlines. Existing first-ready and bounded-watch behavior must be considered when translating larger guest subscription sets. See the [WASI polling interface](https://github.com/WebAssembly/wasi-io/blob/main/wit/poll.wit).
- **Descriptor state and file semantics.** Keep per-handle rights, mutable I/O flags and append semantics explicit. Atomic append on ordinary files must be implemented at the provider boundary, and seeking past EOF must not itself resize a regular file. Writes that extend a file must expose zero-filled gaps. Open handles, rename and unlink semantics should allow legitimate file access for the lifetime of the descriptor.
- **Metadata completeness.** Consider standard `VolumeId`, `ObjectId`, `LinkCount`, `AccessTime` and `ChangeTime` keys in addition to the existing catalogue. Define timestamp units, epoch and unavailable metadata behaviour. The WASI adapter assembles its file-stat structures using these values and translates public object kinds into WASI file types.
- **Unmapped features.** Agreement is needed on a generic way to create a hard link to an existing object and on whether reserving backing storage needs a separate operation. Extending logical size alone does not guarantee allocation. These features and provider-specific advice can return an appropriate unsupported result until the corresponding filesystem support is available.

### Adapter responsibilities

A WASI adapter should maintain a guest-owned descriptor table mapping guest descriptor numbers or component resources to opaque Asuro handles, rights, preopened names and stream state. It validates guest linear-memory ranges, converts ABI structures, translates VFS results into WASI errors, and handles preopened capabilities and vector I/O. WASI clock, randomness, process and socket contracts also need their own host implementations. The VFS interface can remain the common object-access foundation for native and WASM callers without incorporating WASI-specific record layouts into the public API.

The assessment identifies review points for the existing candidate signatures and operation catalogue. It does not change them pending agreement on the public contract.

## Proposed initial implementation

The public API is intended to be an independently mergeable feature. Its initial implementation should establish the agreed contracts, expose existing capabilities and implement the subset needed by Ash, with the remaining operations introduced as their backing implementations become available.

1. Define the public handle, access, disposition, metadata, capabilities and result types, and the `core.vfs.api` operation signatures.
2. Adapt existing VFS file and directory operations behind the public interface, including handle-position tracking and bounded directory-entry reads.
3. Add clearing and appropriate replacement semantics to the VFS and relevant writable drivers. Reuse existing FAT32 and EXT2 storage-release routines where applicable. Registry replacement must retain the current value when validation rejects the new payload. Layered filesystems should forward supported operations using their existing layer-selection rules.
4. Expose the existing revision and wait operations through public types and result conventions.
5. Verify the public contract using the existing test harness, including handle lifetime, file replacement, typed registry writes, unsupported operations, directory enumeration and change notifications.
6. Review and merge the VFS API feature independently. Migrate the Ash Asuro host adapter to the agreed API in the Ash branch.

The proposed signatures, ABI representation, operation support for each filesystem, handle-sharing semantics, namespace mutation rules and asynchronous request model remain open for discussion before implementation. The existing VFS interface is documented in [VFS public interface](vfs.md), and the Ash consumer requirements are described in [Ash - Asuro Shell](Ash%20-%20Asuro%20Shell.md).

## Backend changes for review

The first implementation in `src/core/core.vfs.api.pas` exposes the proposed signatures and adapts the existing open, close, positioned byte-transfer and change-wait operations. It also provides the standard `Size` metadata query when the underlying VFS reports a positive size. A zero size remains ambiguous until the status-returning metadata query is implemented. The remaining operations return an explicit unsupported result. No changes to the VFS driver, descriptor table or filesystem drivers are included in that implementation. This section describes the proposed backend work for review by the Asuro developers before implementation.

### 1. Preserve transfer results

**Affected units:** `driver.storage.vfs`, `driver.storage.types`, and providers whose existing byte-count callbacks cannot distinguish success from failure.

The current synchronous `ReadFile` and `WriteFile` functions call the private `TransferFileSync` helper. The helper waits for an asynchronous completion containing both a `TError` and a transferred-byte count, but its public return value collapses failure and a successful zero-byte transfer into the same value. The initial public API therefore reports `vrTransferUnknown` when such a transfer returns zero.

Proposed change: expose the helper's transfer status and count through two internal VFS entry points, while retaining the existing functions as compatibility wrappers.

```pascal
function ReadFileEx(handle : TFileHandle; position : uint32; buffer : PUInt8; length : uint32; var transferred : uint32) : TError;
function WriteFileEx(handle : TFileHandle; position : uint32; buffer : PUInt8; length : uint32; var transferred : uint32) : TError;
```

Reuse the existing asynchronous completion, process pinning, scheduling and cancellation paths. The result contract must preserve an error with its actual transferred length, success with a partial transfer, regular-file EOF and temporary unavailability on a stream. `ReadFileAsync` also needs to enforce read access consistently, as the current implementation checks handle existence and directory type but does not explicitly reject write-only handles. The public API will map these internal results to its own result codes.

For existing synchronous provider callbacks returning a byte count, determine whether their existing behavior can identify a successful zero transfer or whether an optional status-returning callback is required. The registry driver's `WriteKey` currently maps service errors to zero and also returns zero for a valid empty payload. Its status-returning path should preserve the `ExchangeRegistry` result. A zero-byte write to a registry value is a real operation and must be validated by the provider. Ordinary zero-length reads and writes can complete successfully without transferring data, according to the applicable object contract.

Review impact: no modification to the storage queue or controller transport is expected. The underlying read/write offsets can remain 32-bit initially, with the public API rejecting out-of-range requests. A later 64-bit storage migration can widen the internal entry points.

### 2. Handle positions, duplication and access rights

**Affected units:** `driver.storage.fdtable`, `driver.storage.vfs` and, if required by the agreed ownership model, process descriptor cleanup.

The existing `TFileDescriptor` stores the open mode, cached size, filesystem context and asynchronous references. It has no current-position field. Position ownership belongs in the VFS descriptor layer so the public unit can stay independent of process structures and descriptor allocation. A second position table in the public adapter would require separate synchronization with process reaping, handle reuse and volume removal.

Proposed change: define a VFS-owned open-handle position and access state. Add internal sequential read, sequential write, seek and tell operations that use it. Advance the position by accepted bytes only, preserving the position for failed or zero-length transfers. Explicit-offset I/O leaves the position untouched. Validate signed seek arithmetic, reject negative resulting positions and prevent unsupported offset widths from wrapping. A successful seek beyond EOF does not grow the file.

Decide whether `Duplicate` shares the open description and position or creates an independent cursor. A shared description requires a reference-counted lifetime for its filesystem context and any directory enumeration state, so closing one handle cannot invoke a provider close hook while another still refers to it. Existing asynchronous references and volume invalidation must retain their cleanup guarantees. Until duplication semantics are agreed, it should remain unsupported.

The current handle is a per-process descriptor index. Review how stale handle reuse should behave before publishing the ABI, including whether generation information is necessary. Extend access state to distinguish data read and write, metadata access, namespace mutations and directory traversal. The public access mask must be enforced by every VFS operation rather than inferred from the requested operation or the filesystem's native attributes. Existing legacy open modes remain supported during migration.

### 3. Open and create dispositions, relative resolution and symbolic links

**Affected units:** `driver.storage.vfs`, `driver.storage.fdtable`, `driver.storage.types`, and providers implementing creation and opening.

The existing `OpenFile` and `OpenDirectory` paths are distinct. The legacy file mode is also used to infer creation permission, and individual drivers may support different creation behavior. `CreateDirectory` and `CreateSymlink` are path operations that return a result rather than an object handle. An application-side existence check followed by creation cannot guarantee exclusive creation if another caller mutates the namespace between the two operations.

Proposed change: introduce a unified internal open request with object kind, access rights, opening disposition and options. Retain the existing file and directory functions as wrappers. Resolve the parent or final object once under the VFS namespace rules, then dispatch the appropriate provider open or create request. Separate existing-only, exclusive create, open-or-create and replacement behavior, including explicit directory-only and final-component no-follow options. Where a provider cannot guarantee the requested disposition, return an unsupported result before making changes.

The create operation must reserve the required handle resources or otherwise ensure that a failed handle allocation cannot leave an unintended visible object. A symbolic link may require a pending creation context, with `SetInfo(Target)` validating and committing it and `Close` discarding an incomplete creation. An existing no-follow handle can expose the link target as metadata. Normal open resolves the current destination, and subsequently opened data handles refer to the destination object rather than tracking later link changes.

Relative path resolution requires existing open directory handles to retain sufficient namespace identity. Provide a restricted resolution option for WASI and future capability-based callers. The kernel must enforce the boundary during traversal, including symlinks and concurrent renames, rather than relying on a prevalidated path string. Absolute or working-directory-relative paths can continue to be supported for unrestricted native callers.

Review impact: the VFS namespace and provider open contracts need agreement before adding new flags or callbacks. The existing path-based create and link mechanisms can remain available to legacy callers throughout this work.

### 4. Clear, replacement, resizing and flush

**Affected units:** `driver.storage.vfs`, `driver.storage.types`, writable `driver.storage.fs.*` implementations and their documentation.

Ash currently emulates truncation by deleting and recreating nonempty files. This can lose the original registry value when a replacement write fails validation, and changes file identity. The intended VFS behavior is to support clearing and replacement without namespace deletion.

Proposed change: add optional error-returning VFS provider hooks for clearing, setting size and flushing existing handles. The VFS owns access validation, active I/O coordination, descriptor size and position updates, directory-cache invalidation and change notification on successful mutations. A replacement opening disposition selects the corresponding provider behavior. The public `Clear` operation resets the position after successfully clearing the object. `SetSize` updates logical size while retaining its position, and regular-file growth and writes beyond EOF expose zero-filled bytes. `Flush` reports when the provider's persistence contract has been satisfied.

| Provider | Proposed implementation and review considerations |
| --- | --- |
| FAT32 | Reuse the existing cluster-chain release and FAT update logic. For a zero-length file, release the chain, reset first cluster and logical size, update the directory entry and invalidate cached run mappings. The current close path trims preallocated tail clusters only when the last writer closes, so review open writer coordination and metadata commit ordering before reusing it for explicit clearing. Arbitrary resize additionally requires partial-tail handling, allocation and zero-fill rules. |
| EXT2 | Reuse existing data-block tree release and free-space accounting with the inode retained. Clearing must reset block pointers, block count and logical size, and commit inode and allocation metadata consistently. General shrinking requires partial indirect-tree release, and growth requires zero-filled ranges or sparse-file semantics. Review active file handles and partial storage failures. |
| Registry | Continue to validate and commit a complete payload through the existing registry service operation. Opening for replacement retains the old value until a valid write succeeds. Explicit clear submits an empty payload only where the type accepts it. Fixed-width values reject clear. Preserve service error status even for a zero-length write. Arbitrary size changes are unsupported unless the registry's value contract explicitly permits them. |
| LayerFS | Forward supported clearing, size and flush operations through the selected underlying handle using existing writable-layer selection rules. Review whether copy-up or shadowing is required before modifying a lower read-only layer. |
| ISO9660 and other read-only providers | Return a read-only or unsupported result without mutation. |
| Virtual and device endpoints | Implement only operations with defined provider semantics. A generic clear must not send an unintended command or discard data from a stream. |

Review impact: zero-length clearing and whole-value replacement are the immediate Ash requirements. Full arbitrary resizing and durable flush support can follow the first implementation. No block-device or controller protocol changes are expected for the initial clearing operation. The provider-specific metadata updates and error handling need review because a partially completed truncation can otherwise leak storage or corrupt the allocation state.

### 5. Directory reads and metadata

**Affected units:** `driver.storage.vfs`, `driver.storage.fdtable`, `driver.storage.types`, and providers exposing directory or extended metadata.

The current directory handles support change waits. Enumeration is a separate path-based operation that returns an allocated kernel hashmap snapshot. The public API needs bounded, handle-based reads that emit standard directory-entry records without exposing kernel collections or pointers.

Proposed change: keep an enumeration cursor and owned snapshot or provider iterator in the open directory context. Define a fixed-width header containing the entry type, name length, available metadata and next cursor, followed by length-delimited name bytes. Read as many complete records as fit. A buffer that cannot hold the next record reports the required capacity and preserves the cursor. End of enumeration is explicit. Specify supported repositioning and rewind, snapshot lifetime and mutation behavior. Release the state through the existing descriptor lifetime. WASI adapters can translate these records to their own cookie-based format.

For `GetInfo` and `SetInfo`, define optional provider metadata query, update and discovery hooks using the agreed key and typed byte-payload contract. The VFS supplies common namespace and handle-derived information where it owns it. The owning filesystem supplies file metadata and extended properties. Existing `FileSizeFromHandle` returns zero for both a valid empty file and an invalid handle, so a status-returning query is required before using it for public metadata. Standard keys must have fixed semantics, including explicit handling of unavailable properties, access checks and required buffer sizes. Provider-specific metadata remains discoverable through `Properties`.

Review impact: the VFS can initially adapt its existing directory snapshots internally while the filesystem directory callbacks remain unchanged. Device and virtual providers can expose their own metadata through the same hooks. Native driver structures and their raw attribute bits remain internal.

### 6. Handle-based namespace mutations

**Affected units:** `driver.storage.vfs`, `driver.storage.fdtable`, `driver.storage.types`, and providers supporting rename or delete.

The existing deletion and rename functions take paths, and may reject operations on open files. The public `Delete` and `Rename` operations refer to handles, including no-follow symbolic link handles. Reopening a stored path or closing the caller's handle before deleting can target a different object after a namespace change.

Proposed change: retain the namespace identity required for safe handle-based mutation. Validate the source handle and its mutation rights and resolve any destination relative to its directory handle. Dispatch under the applicable namespace serialization so identity validation and mutation cannot be separated by an unrelated rename or deletion. Explicitly define replacement, cross-filesystem errors, directory emptiness and the treatment of other handles to the same object. The provider must either support the requested mutation or report an error before modifying namespace state. Notify affected directories and update or invalidate handle metadata after successful changes.

Review impact: decide the intended open-object deletion lifetime and rename semantics before implementing. WASI compatibility also benefits from supporting hard links, but the proposed 20-operation surface has no agreed mechanism to create an alias to an existing object. Address this separately alongside filesystem hard-link support.

### 7. Readiness and change notifications

**Affected units:** `driver.storage.vfs`, `driver.storage.types`, and providers supporting asynchronous streams or change detection.

The initial API maps the current object, children and subtree revision watches directly. That implementation is adequate for waiting for a registry subtree revision where the registry provider supports the scope. WASI `poll_oneoff` and native asynchronous I/O also need to distinguish ready-for-read, ready-for-write, hangup and actual revision changes.

Proposed change for a later review: extend the internal wait query contract with explicit interest and readiness flags, while preserving revision tracking. The existing wait machinery can continue to manage process parking and wakeup. Providers supply their readiness state and notify after it changes. Review repeated subscriptions to the same handle, the first-ready selection contract, the maximum watch count, and integration with timer deadlines. The current immediate wait translation requires a nonzero internal deadline, so explicitly support an immediate query even before the first timer tick.

The first review should prioritize transfer status, handle positions, opening dispositions, directory enumeration, metadata, and clearing and replacement. The other operations can be implemented in separately reviewed stages. Existing Ash and WASM integrations should migrate only once the relevant public operations have the required semantics.

## Implementation progress and follow-up

The reviewed backend changes now include explicit transfer statuses, open-description cursor sharing, directory entry reads, provider-specific clearing and flushing, registry identity-checked creation/deletion/rename, and virtual symbolic link metadata. The registry snapshot format supports tagged deletion markers (65014 applied to null) and replacement directories (65015 applied to a map) so inherited entries can be removed or moved persistently. Older snapshots without these tags remain readable.

Virtual symbolic link identities are assigned by the VFS. Pending creations reserve a handle and virtual parent identity, then publish under the namespace critical section when Target is set. Existing no-follow handles refer to the same link identity across renames and observe target changes. Normal path resolution continues to follow symbolic links.

The current hashmap implementation has an outstanding allocation failure issue. Its insertion routine does not expose allocation failures and can dereference an unsuccessful allocation. This affects virtual namespace publication and replacement. The existing hashmap interface is retained, and checked insertion and allocation-failure recovery are deferred to future hashmap rework.

The backend currently supports truncation to zero. FAT32 detaches the directory entry before releasing its cluster chain, so an I/O failure during release can leave detached allocated clusters requiring filesystem repair. Registry replacement uses its whole-value operation. The flush guarantee is provider-specific.

Further work remains for arbitrary resizing, full metadata/capability discovery, restricted traversal suitable for WASI, append and nonblocking options, byte-stream readiness and sequential device I/O, on-disk symbolic links, and identity-safe handle mutations on other filesystems. Separate registry handles to a renamed path currently fail identity validation and must be reopened at the new name. Changes outside the approved VFS and registry units require review. The public API and backend changes require a successful Asuro build and runtime verification before migration of Ash or other applications.
