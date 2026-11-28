# driver.storage.fs.fat32

FAT32 filesystem driver.

## Overview

This unit implements a FAT32 filesystem driver for Asuro, providing volume formatting, detection, and file I/O. FAT32 is the primary read-write filesystem used on fixed disks in Asuro. The driver registers itself with `driver.storage.fs.mgr` at `init` time.

Both synchronous and asynchronous volume formatting are supported. The async format path uses a state-machine context (`TFmtContext`) that progresses through the steps: write boot sector, zero FAT, write FAT entries, create root directory, create system directory, and mark done. Each step issues one I/O operation and advances the state machine in the completion callback.

## Dependencies

- `driver.storage.fs.mgr`
- `core.ds.lists`
- `memory.heap`
- `proc.mgr`, `proc.types`
- `driver.timer.rtc`
- `io.stdio`
- `driver.storage.mgr`
- `driver.storage.types`
- `core.strings`
- `io.syslog`
- `debug.tracer`
- `core.util`, `arch.x86.util`
- `driver.storage.vol.mgr`

## Boot Registration

Registered with `boot.mgr` as `driver.storage.fs.fat32`, depending on `driver.storage.fs.mgr`.

## Types

### TBootRecord / PBootRecord

FAT32 BPB (BIOS Parameter Block) and extended boot record. Packed to match the on-disk layout.

Key fields:

| Field | Description |
|---|---|
| `sectorSize` | Bytes per sector (typically 512) |
| `spc` | Sectors per cluster |
| `rsvSectors` | Reserved sectors before FAT |
| `numFats` | Number of FAT copies |
| `FATSize` | Sectors per FAT |
| `rootCluster` | First cluster of root directory |
| `identString` | Should contain `'FAT32   '` |

### TDirectory / PDirectory

FAT32 32-byte directory entry (short name format).

| Field | Description |
|---|---|
| `fileName` | 8-character base name |
| `fileExtension` | 3-character extension |
| `attributes` | Entry attributes byte |
| `clusterHigh` / `clusterLow` | High and low words of first cluster |
| `byteSize` | File size in bytes |

### TFilesystemInfo

FAT32 FSInfo sector structure. Contains free sector count and next free sector hint.

### TFmtContext / PFmtContext

State machine context for async volume formatting. Tracks the current step, volume geometry, buffer pointers, and the user callback to fire on completion.

| Field | Description |
|---|---|
| `Step` | Current format step (`TFmtStep`) |
| `Volume` | Volume being formatted |
| `FATStart` / `DataStart` | Calculated FAT and data region start sectors |
| `FATSize` | Number of FAT sectors |
| `BatchPos` / `BatchSize` | Progress through multi-sector write batches |
| `Buffer` / `ZeroBuffer` | Working buffers (freed on completion) |
| `Callback` / `CallbackData` | User completion callback |

## Functions and Procedures

### init

```pascal
procedure init;
```

Populates the `filesystem` descriptor and registers it with the filesystem manager.

### create_volume

```pascal
procedure create_volume(volume : PStorage_Volume; sectors : uint32; start : uint32; config : puint32);
```

Synchronously formats the partition as FAT32: writes the boot record, zeroes both FAT copies, sets up the root cluster chain entry, and creates the root and system directories.

### create_volume_async

```pascal
procedure create_volume_async(volume : PStorage_Volume; sectors : uint32; start : uint32; config : puint32; callback : TIOCallback; callbackData : pointer);
```

Begins an asynchronous format. Allocates a `TFmtContext`, writes the boot sector, and returns immediately. Each subsequent I/O completion advances the state machine until `fmtDone`, at which point `callback` is fired.

### detect_volumes

```pascal
procedure detect_volumes(disk : PStorage_Device);
```

Not used for FAT32 on partitioned disks (partition table parsing is handled by the volume manager). May be called for unpartitioned FAT32 media.

## Notes

- FAT32 identification is performed by `identifyCallback` (not shown in the interface), which reads the boot sector and checks `identString` for `'FAT32'`.
- The `spc` (sectors per cluster) value is calculated during format based on partition size to keep cluster count within FAT32 valid bounds.
- Timestamps for directory entries are obtained from `driver.timer.rtc`.
- The async format path allocates `TFmtContext` on the heap; it is freed in the final state-machine step after firing the callback.

## Concurrent metadata updates

Each mounted FAT32 volume serializes directory mutations and cluster allocation or release. A file creator holds the volume's metadata lock from slot selection through completion of the directory-sector write. Closing a dirty file takes the same lock while trimming the cluster chain and updating the directory entry. File payload transfers run outside the lock. Waiters yield without reserving a ticket. Deleting a file with any open reader or writer returns `eFileInUse`. Closing the last handle makes the entry eligible for deletion.

The [native storage differential](../../../arch/x86_64/memory.md#fat32-high-memory-differential) exercises two writers creating separate files in one directory and checks both files after shutdown.

## Metadata I/O failures

File and directory deletion write the deleted directory entry before releasing its clusters. Failure to write the parent directory leaves the entry and cluster chain intact. Failure during subsequent chain cleanup can leave orphaned clusters and is reported to the caller. Creating a directory writes every sector of its child cluster before publishing the parent entry. If a child write fails, creation releases the cluster and returns the storage error. Removing a directory requires a successful emptiness scan. Renaming to an existing short name returns `eAlreadyExists`.

Dirty FAT sectors remain eligible for retry until all required copies have been written. A volume with mirroring disabled uses the active FAT selected in the boot record. Explicit VFS close reports filesystem writeback errors, and a failed flush prevents normal volume release.

For quick native checks, run `python tools/test-storage-differential.py --controller ahci`. The full run also exercises OHCI. The FAT32 runner checks both file contents and equality of the mirrored FATs on the offline image.
