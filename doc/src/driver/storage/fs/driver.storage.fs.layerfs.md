# driver.storage.fs.layerfs

LayerFS provides a reusable lookup and directory merge for an ordered set of VFS backing directories. Sources are registered in descending lookup priority. A shared directory exposes the union of its backing listings, and the first matching entry supplies the visible type and metadata for each name. A visible file prevents traversal into a lower directory of the same name.

`ResolveEntry` accepts a normalized, absolute path within the view and returns an owned path for a backing entry. Virtual files and their implicit parent directories resolve without a backing path. `ListEntries` returns an owned VFS listing that the caller releases with `FreeDirectoryListing`. A view owns the source paths and virtual file contents until `ClearSources`.

After the storage-volume mount pass, the first view mounts at `/bin`. It discovers root `bin` directories on volumes already mounted under `/disk`. Boot-volume sources come first. The remaining sources follow volume discovery order. The mount delegates directory listings, file opens, size queries, and reads to the selected backing paths.

`MountView` mounts an ordered source view at a caller-supplied VFS path. The caller keeps the view and its volume record valid for the lifetime of the mount. The `/bin` boot step supplies its own mount path and backing directory, so another view can use the same filesystem callbacks with different sources.

`AddVirtualFile` copies read-only contents into a view and associates a caller-supplied identity with the entry. Populate virtual files before exposing the view to running processes. Virtual files appear in merged listings and support offset reads. A registered virtual file hides a non-ISO backing entry at the same path and rejects registration if an ISO source already supplies the path.

After the mount, [proc.virtual](../../../proc/proc.virtual.md) publishes built-in executable headers through `AddBinVirtualFile`. Once the registry reports ready, the service controller applies the `bin` view configuration before launching the other services.

`ConfigureView` selects discovered volume roots for a named view under `/cfg/asuro/driver/storage/fs/layerfs/<view>/`. The caller supplies the directory to look for on each volume. Apply configuration during startup, before other processes use the view. The view's virtual entries remain available after configuration.

- `include/*.txt` lists volume paths such as `/disk/vol1`. An empty or absent list includes every discovered volume with the backing directory.
- `exclude/*.txt` removes listed volumes even when they appear in the include list.
- `priority.txt` names one eligible volume by its `/disk/<volume>` path. It moves to the front of the lookup order. An unavailable priority falls back to the boot volume if that volume is eligible.

Existing files on writable backing filesystems are updated in place. For an existing file on a read-only filesystem, LayerFS copies it to the writable priority volume before returning a writable handle. New files also use the writable priority volume. LayerFS returns `eReadOnly` when a write would require a writable priority volume and none is available, or when the target is a virtual executable.

## Public API forwarding

LayerFS forwards status-aware transfers, size queries, clearing and flushing through its backing VFS handle. Path-based backing lookup retains the existing LayerFS lifetime semantics.

Merged directory entries own independent symbolic link target strings so releasing the backing listings cannot invalidate a merged listing.
