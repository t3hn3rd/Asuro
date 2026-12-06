# VFS cleanup and improvements

Working plan for `feature/VFS_Cleanup+Improvments`, based on `develop` at `d4e40fdb`. The existing [VFS interface reference](vfs.md) describes the starting point.

## Handles and ownership

Keep per-process file handles for open files, devices and IPC endpoints. Keep directory listing and management path-based. Remove `OpenDirectory` after migrating its callers. A directory watch has its own `TWatchHandle` and lifetime.

Remove `Closing`, `IsDirectory`, `ChangeWait` and `CloseWait` from `TFileDescriptor`. Keep `Directory`, the parent path of an open file. Preserve the close-in-progress and in-flight I/O protections. VFS owns the association between a pending wait and the particular open that it observes. Process exit, explicit close and volume removal must cancel affected waits before releasing their targets or reusing handle slots. Independent opens of the same source can wake together and close independently.

## Watches and readiness

- `WatchDirectory` resolves the directory once. Its default scope, `csChildren`, covers direct entries. `csSubtree` includes descendants. Support callbacks for mutation events and waitable watches for callers interested in revisions. Waitable registration supplies an initial revision without a gap between observing and registering.
- A one-off path revision query needs no persistent registration. Repeated queries use the watch handle. Providers that only expose a subtree revision, such as the current registry root, can serve that request. Reject unsupported scopes or requests for unavailable event detail with `eNotSupported` at registration.
- A watch follows the same directory through a rename, including when an ancestor is renamed. Removing the watched directory or unmounting its volume closes the watch. Wake outstanding waits with `eIOCancelled`; subsequent use of the stale watch handle returns `eInvalidHandle`, including after slot reuse or remount.
- Keep file readiness on the existing open file handle. An IPC provider should resolve the endpoint on open and use that context for reads, writes and readiness. Waking a queue reader must not require path resolution or scanning directory subscriptions.
- Preserve `AwaitChange` and mixed `AwaitChanges` behavior. A wait can include open files and directory watches, has one monotonic deadline, and identifies the ready or cancelled entry. Check readiness and register the wait without losing an intervening notification. Preserve the existing limit of 16 entries, first-ready array order, zero for an indefinite deadline, and timeout reporting.

## Callback delivery and File Browser

The process calling `WatchDirectory` owns its registration. `Callback` is the procedure pointer. Optional `CallbackData` is a separate caller-owned value passed back unchanged. The owner is determined by the OS. Applications need no PID argument or instance routing.

When a mutation occurs, record the notification and wake the owner. Dispatch the callback in the registering process, outside VFS locks. Two Files processes can register the same procedure for the same directory and each receive its own delivery. The publishing process must never execute an application's callback inline.

`UnwatchDirectory` prevents further dispatch, discards pending delivery and waits for an already-running callback to finish before returning. When called from that callback itself, cancel future delivery and let the current invocation return normally. Coordinate teardown with process exit so no callback can use released application state.

On develop, File Browser created a `Files` process on launch and guarded the window with `g_win_id` and `g_state`. This branch attaches state to each window and uses the Files process created by that launch. Navigation from an LVGL callback can execute under `gfxd`. Have navigation request the directory change, then have the existing `Files` process remove its previous watch and register the new one before reading the listing. Reuse the watch for ordinary refreshes. Sequence window teardown so the watch is stopped before freeing window state. This requires no extra process or redesign of LVGL dispatch. src/app/app.filebrowser.pas

## Unit layout

Create `src/driver/storage/vfs/` and retain `driver.storage.vfs` as the public entry point. Keep a single public boot registration.

| Unit | Responsibility |
| --- | --- |
| `driver.storage.vfs.types` | Shared contracts including file and watch handles, open modes, change scopes, callback signatures and mixed-wait entries. Keep dependencies low enough for both callers and providers. |
| `driver.storage.vfs.namespace` | Path normalization and resolution, symlink traversal, mounts and named unmount. |
| `driver.storage.vfs.files` | File and device open, close, read, write and size. Share validation, dispatch and failure cleanup between sync and async entry points. |
| `driver.storage.vfs.directory` | Listings and snapshot ownership, directory caching, create, delete and rename. Publish successful mutations with the affected path. |
| `driver.storage.vfs.watch` | Watch registrations, readiness, revisions, deadlines, cancellation and delivery. Own private wait records here. |
| `driver.storage.vfs.tests` | VFS coverage registered through the existing kernel test harness. |

Keep `driver.storage.fdtable` responsible for file slot allocation and lifetime. Extract existing code before changing its behavior so the structural diff can be reviewed separately.

## Error contract and compatibility

Use `TError` for the canonical operation result, with output parameters for handles, sizes and byte counts. Sync and async operations should produce the same outcome for the same input. Keep existing byte-count wrappers during migration. Successful EOF and an empty file each return zero with `eNone`. Preserve distinct errors for invalid input, missing objects, wrong object type, invalid handles, unavailable providers and unsupported operations. Initialize outputs on failure, including when the caller omits an optional error pointer or callback. Identify provider hooks that cannot currently express an error before changing their contract.

Preserve device-less service mounts, fresh service listings and sizes, existing disk open-mode semantics, sync and async device-node opens, and process lifetime while a disk completion can still access a process stack.

## Caller migration

| Caller | Current use | Migration and observable result |
| --- | --- | --- |
| Files | Navigation registers a callback; the window timer checks a dirty flag. | Let the existing Files process consume the navigation request. Register before listing the new directory. If navigation changes again during the listing, discard the superseded result. An ordinary refresh reuses the registration. Unwatch before releasing callback state, outside any UI lock the callback might need. |
| [Settings](../src/app/app.settings.md) | Opens and immediately closes `/cfg` during startup to check availability. | Use a path availability check. Preserve the existing bounded discovery wait when the mount is absent. This caller needs neither a revision nor a subscription. |
| [GPU display configuration](../src/driver/video/driver.video.gpu.md) | Reads the registry revision before and after reading several display values. | Use the revision query around the read. Treat removal or replacement of the source between samples as a failed consistency check, even if a new mount has the same revision number. |
| [Registry app](../src/app/app.registry.md) | Keeps a directory handle for subtree changes while displaying the tree. | Register a waitable subtree watch, load the tree, then wait using the initial revision. A change during the load must be observable on the first wait. Release the watch when the window closes. |
| [cfgd](../src/svc/svc.cfgd.md) | Waits for messages on its inbox file and checks the registry around that wait. | Preserve inbox readiness and offline detection. Replacing the registry handle must not cause a running daemon to silently attach to a different mount. |
| [netd](../src/svc/netd/svc.netd.md) | Waits on link, receive, transmit and registry changes with a protocol deadline. | Keep the three files open. Replace just the registry entry with a subtree watch. Preserve index ordering, timer progress and the ability to service network input without another path walk. |
| [dnsd](../src/svc/dnsd/svc.dnsd.md) | Waits on the registry subtree, the DNS mount root and an optional DHCP file. | Preserve the DNS root's existing `csObject` revision for queued lookup work. This source does not represent child-directory mutations. Test both the two-entry and three-entry waits and re-opening the DHCP endpoint. |

## File and mount lifetime

Use one open path for sync and async callers. Validate the path and mode, resolve the target, acquire a live reference before invoking a provider that can block, and publish the handle after successful initialization. Keep device-node opening and mode-aware filesystem callbacks available through both entry points. Failure at any step must release the reserved slot, temporary path strings, provider context and volume reference acquired so far. Where a provider accepts an asynchronous request, exactly one completion path owns that cleanup.

| Operation | Completion condition |
| --- | --- |
| Close one file | Claim the slot for close; prevent new operations; detach and cancel waits on this open; release provider state; make the slot available last. Preserve `eFileInUse` when an outstanding transfer prevents explicit close. |
| Close one watch | Exclude new dispatch, remove pending callbacks, cancel blocked waits and drain active dispatch. Validate ownership and identity again when using a previously queued registration. |
| Process exit | Remove that process's waits, watches and pending deliveries before its stack or callback state can be freed. Independently opened handles and watches in other processes stay usable. Preserve the existing pending-transfer protection for callbacks using the exiting process's stack. |
| Named unmount | Prevent new provider operations, account for opens already in progress, invalidate only the target mount, and wake observers before releasing source identities. Retrying a busy unmount must leave a consistent mount and handle state. |

Keep close, provider callbacks and owner-process dispatch ordered without sleeping while holding a VFS lock. A stale file number can already be reused in the existing file API. Internal wait records must still distinguish successive opens of the same slot. A watch handle automatically closed by removal needs stale-handle detection on its public API as well.

## Operations to consolidate

| Existing paths | Work to share | Behavior to preserve |
| --- | --- | --- |
| `OpenFile`, `OpenFileAsync`, `OpenDeviceFile`, `ResolveFilePath` | Path validation, mount resolution, slot lifetime, mode translation and error mapping. | Preserve per-process working directories, symlinks, device nodes and provider-specific open state. Explicit create stays distinct from writing a service endpoint. |
| `TransferFileSync`, `ReadFileAsync`, `WriteFileAsync` | Handle validation, transfer lifetime, byte counts and completion status. | Handle immediate and deferred completion. A queued operation may complete before the synchronous caller parks. Short transfers retain their actual byte count. |
| Directory listing and path validation | Reuse resolved mount and relative path; centralize ownership of returned snapshots and cached entries. | A caller can free its snapshot. Service listings stay current after the provider changes, even when there was no VFS path mutation. |
| Create, delete, rename and successful write completion | Capture the affected object and parent once, then invalidate cache and publish the committed change consistently. | Failed writes produce no success event. A file modification identifies the file path. Async completion, retries and immediate callbacks must not publish the same operation twice. |

Keep public types independent of the implementation units. During the move, inventory the types currently declared in `driver.storage.types` that are also used in provider signatures. Preserve the identity of shared types through imports or compatibility aliases. Two independently declared Pascal enums or callback types with the same spelling do not establish one public contract. Verify the unit search path and boot registration using the normal build after each extraction.

## Agreed callback behavior

The scheduler delivers pending callbacks automatically in the registering process. While the owner is blocked on disk I/O, retain notifications for delivery after I/O completion. A callback notification must never satisfy a disk wait. If the bounded queue overflows, signal a rescan so the owner can refresh its directory listing. A rename event includes both the old path and the new path, including moves across parent directories. A common subtree watch receives the rename once.

## Verification matrix

| Scenario | Assertions |
| --- | --- |
| A and B watch the same directory; C modifies it | Record the executing process inside each callback. Expect A once and B once, with their original callback arguments. Unwatch A, mutate again and expect only B. |
| Cancel while delivery is pending or running | Queued work cannot start after cancellation. External unwatch returns after the active callback finishes. A callback may unregister itself and allocate another watch without deadlocking or receiving stale delivery. |
| Rapid navigation in Files | Navigate A to B to C while a listing is outstanding. The displayed result and live registration belong to C. Closing the window with a pending refresh releases the watch before freeing its state. |
| Direct children and subtree | Modify a direct file, a grandchild and an unrelated sibling directory. Check exactly which watchers fire, and check the reported item path. An unsupported detail/scope combination fails at registration. |
| Rename, remove, remount | Rename a watched directory and then its ancestor. Modify a child after each rename. Remove the directory, recreate the same path and reuse a watch slot. Old waits are cancelled; stale handles cannot affect the replacement. Repeat across named unmount/remount. |
| Mixed file and watch wait | Cover already-readable data, a change between query and sleep, two ready entries, duplicate input, timeout and close after registration. Verify returned index, revision and error independently. Verify two separate file opens can wake from one source. |
| Open vs. unmount | Use a test provider that pauses inside open. Start unmount, release the provider and check that the mount and private context stay valid until the open resolves. Check balanced close calls and slot reuse on failed open. |
| Error parity | Exercise EOF, zero-length files, invalid handles and paths, wrong object kind, removed provider, short transfer and unsupported operation through sync and async entry points. Check status, output values and callback count. |
| IPC steady state | Instrument a test provider's resolution, readiness and read callbacks. Repeated waits and reads on an open endpoint must leave the resolution count unchanged. Publishing readiness must not traverse the directory-watch registrations. |

Run VFS assertions through the `driver.storage.vfs.tests.UnitTest` and the scheduled callback tests. Build the branch's x86 complex test-only image and boot it in the project QEMU runner; record the unit and assertion totals. Run a normal desktop boot separately for the multi-window and live-service scenarios. A test-only boot does not exercise those interactions.

## Delivery order and verification

1. Implement the agreed callback contract. Put shared declarations in the types unit and public operations in the VFS interface.
2. Add baseline harness cases and move existing VFS code into the new units as a mechanical change.
3. Consolidate file open and transfer paths. Test the error contract across regular files, device nodes and service endpoints.
4. Implement VFS-owned waits, directory watches and owner-process callback delivery. Migrate Files, Registry, Settings, display configuration, cfgd, netd and dnsd. Remove the old directory-open API and descriptor fields after all callers migrate.
5. Verify close during a mixed wait, slot reuse, unmount/remount, process exit, direct-child and subtree scopes, and renaming a watched directory or its ancestor. Test two Files processes watching one directory while a third process modifies it. Assert callback process identity, independent unwatch, and completion of in-progress callbacks before releasing their state.
6. Update the interface reference and subsystem docs to match the implementation. Run the supported kernel test profile and exercise live File Browser navigation, registry refresh, network readiness and DNS service shutdown.


## Branch verification

The latest x86 complex test-only kernel passed 2,797 assertions across 43 units in QEMU. This includes mount-specific invalidation, active callback teardown, queued disk open and partial-transfer error parity. The scheduled tests use two owner processes and a third publisher. They hold one owner's pending-transfer counter to test deferral, exercise queue overflow and check both rename paths. An earlier 2,724-assertion run also passed with QEMU's `-cpu max` CPU model.

The debug kernel booted from an AHCI-attached ISO, mounted the registry and DNS service, and opened two Files windows. Navigating one window to `/cfg` and closing it left the other window displaying `/`.

The persistent `vfs.io` service runs disk opens, asynchronous listings and deletions, and asynchronous disk reads or writes with only a synchronous provider hook. Requests share one FIFO across volumes. The requesting process receives its output and callback through the scheduler. Keep buffers and output pointers valid until completion. Native asynchronous transfers still use the provider directly.

FAT32 and ext2 report whether open created a directory entry. VFS publishes creation after the entry commits. Reopening an existing name produces no creation event. FAT32 serializes insertions per volume. Synchronous opens wait for directory I/O and asynchronous disk opens perform that work on the VFS I/O service.


The scheduled mixed-wait test mounts an instrumented IPC provider. Two processes open the same inbox, each with a directory watch at index 0 and its file at index 1. One notification wakes both. Closing the first open during the next wait returns `eIOCancelled` at index 1; the other reader subsequently receives revision 2 at index 1. The provider counted two file opens, two directory opens, three reads and zero path-based size lookups.

A separate x86 QEMU debug desktop run used temporary instrumentation to hold a Files listing and a disk open at reproducible points. While the listing was held, navigation went from `/disk` through `/cfg` to `/dev`; the final view and watch belonged to `/dev`. A third process added a directory symlink at root and both Files windows rendered the entry. Closing one window while its create-open was pending released its state after the worker resumed. Registry refreshed after settings writes, netd enabled Ethernet, and dhcpd processed an offer and ACK. Graceful DNS termination removed the process and its mount. DNS logged missing or invalid resolver settings during this run. No resolver lookup or prolonged desktop stability check was verified.

The scheduled ext2 watch suite formats a memory-backed block device and exercises directory and ancestor rename, child and subtree filtering, unrelated siblings, deletion, recreation, and last-mount detach/remount through the public VFS API. A failed remount read leaves the mount unpublished and retry succeeds. ext2 accepts a new basename in the same parent, so this suite covers same-parent rename. A separate revision-capable test provider exercises cancellation of a parked directory wait on deletion and on named unmount.

Neither ext2 nor FAT32 implements a move between parents. The scheduled callback test publishes a same-parent rename and checks the old and new paths. End-to-end cross-parent delivery remains unverified until a provider supports that operation.

Replaying the instrumented desktop workload reproduced the resolver-settings warning during DNS shutdown. QEMU remained alive for 75 host seconds after the DHCP ACK and exited with status 0 after the monitor received `quit`. The cause of the original exit is unknown.

The Files page fault while listing a mounted disk was reproduced separately with the original debug ISO and disposable overlays on the VM's disks. The faulting instruction was `rep movsb` inside the storage request FIFO enqueue. Registering the fifth storage device had relocated the device records referenced by mounted volumes. After changing the registry to hold stable device pointers, a two-window Files run rendered `/disk`, `STUFFI`, `ISOIMAGE` and `vol3` through `vol6`. The x86 complex test-only suite passed 2,798 assertions across 43 units, including a regression that forces registry growth during registration.

A separate desktop run traced an `example.com` lookup through resolver 10.0.2.3. The guest decoded both A records and the client's wait succeeded. Reading the creation handle returned `eWriteOnly` with zero bytes. After ping acquired a read handle, the same workload returned 16 bytes and parsed the first address (104.20.23.154). DNS then exited and its mount disappeared. QEMU was still running when the host issued quit.

The subsequent x86 complex suite passed 2,803 assertions across 43 units. The open-completion regression parks the owner on an unrelated endpoint with no deadline. The owner receives its callback before another process advances the endpoint revision. The directory regression returns a partial listing with an I/O error, then succeeds on retry and verifies that the third lookup uses the cache. The registration regression forces the registry growth allocation to fail, checks the output pointer, device count and next ID, and then registers two devices successfully.
## Deleting an open file

On successful deletion, the directory entry disappears immediately. Every existing open of that file, including the handle passed to `DeleteItem`, remains usable until its owner calls `CloseFile`. Closing one handle leaves the others usable. The filesystem may reclaim the contents once the last link and the last open reference are gone.

Verify with two independent opens. Delete through the first, check that a fresh open by name fails, then create a replacement at the same path. Write through one old handle and read through the other. Close each old handle in turn and verify that the replacement's contents and directory entry survive both closes.
