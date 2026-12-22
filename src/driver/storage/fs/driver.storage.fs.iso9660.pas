//  Copyright 2021 Aaron Hance
//
//  Licensed under the Apache License, Version 2.0 (the "License");
//  you may not use this file except in compliance with the License.
//  You may obtain a copy of the License at
//
//  http://www.apache.org/licenses/LICENSE-2.0
//
//  Unless required by applicable law or agreed to in writing, software
//  distributed under the License is distributed on an "AS IS" BASIS,
//  WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
//  See the License for the specific language governing permissions and
//  limitations under the License.

{
    Driver->Storage->ISO9660 - Read-only ISO 9660 (CDFS) filesystem driver.

    Supports reading files and directories from ISO 9660 formatted media
    (CD-ROMs, DVD-ROMs, boot ISOs). No Joliet/Rock Ridge extensions yet —
    filenames are plain ISO 9660 (8.3 uppercase with version suffix).

    @author(Aaron Hance <ah@aaronhance.me>)
}
unit driver.storage.fs.iso9660;

interface

uses
    boot.mgr,
    driver.storage.fs.mgr,
    core.ds.lists,
    memory.heap,
    driver.storage.mgr,
    driver.storage.types,
    core.strings,
    io.syslog,
    debug.tracer,
    core.util, arch.x86.util,
    driver.storage.vol.mgr;

type
    { ISO 9660 Primary Volume Descriptor (subset of fields we care about) }
    TPVD = packed record
        vdType          : uint8;         { 1 = Primary }
        stdIdent        : array[0..4] of char; { 'CD001' }
        vdVersion       : uint8;
        unused1         : uint8;
        systemId        : array[0..31] of char;
        volumeId        : array[0..31] of char;
        unused2         : array[0..7] of uint8;
        volumeSpaceSizeLSB : uint32;     { total sectors (LE) }
        volumeSpaceSizeMSB : uint32;     { total sectors (BE) }
        unused3         : array[0..31] of uint8;
        volumeSetSize   : array[0..3] of uint8;
        volumeSeqNum    : array[0..3] of uint8;
        logicalBlockSizeLSB : uint16;    { sector size (LE) }
        logicalBlockSizeMSB : uint16;
        pathTableSizeLSB : uint32;
        pathTableSizeMSB : uint32;
        pathTableLocLSB  : uint32;
        optPathTableLSB  : uint32;
        pathTableLocMSB  : uint32;
        optPathTableMSB  : uint32;
        rootDirRecord   : array[0..33] of uint8; { root directory record }
    end;
    PPVD = ^TPVD;

    { ISO 9660 Directory Record (variable-length on disk, this is the fixed part) }
    TDirRecord = packed record
        recLen          : uint8;
        extAttrLen      : uint8;
        extentLBA_LSB   : uint32;
        extentLBA_MSB   : uint32;
        dataLen_LSB     : uint32;
        dataLen_MSB     : uint32;
        recDate         : array[0..6] of uint8;
        fileFlags       : uint8;
        fileUnitSize    : uint8;
        interleaveGap   : uint8;
        volSeqNum_LSB   : uint16;
        volSeqNum_MSB   : uint16;
        fileIdLen       : uint8;
        { fileId follows immediately — variable length }
    end;
    PDirRecord = ^TDirRecord;

var
    filesystem : TFilesystem;

procedure init();
procedure readDir_async(volume : PStorage_Volume; directory : pchar;
                         resultList : PPLinkedListBase; status : puint32;
                         callback : TIOCallback; callbackData : pointer);

implementation

uses
    proc.mgr,
    proc.types;

type
    TISODirCtx = record
        Volume       : PStorage_Volume;
        Directory    : pchar;
        ResultList   : PPLinkedListBase;
        Status       : puint32;
        Callback     : TIOCallback;
        CallbackData : pointer;
    end;
    PISODirCtx = ^TISODirCtx;

const
    PVD_SECTOR = 16;  { Primary Volume Descriptor is always at sector 16 }

{ ==================== Helpers ==================== }

{ Read 'count' device sectors starting at 'lba' from the volume's device.
  Caller must free the returned buffer.  Returns nil on allocation failure. }
function readSectors(device : PStorage_Device; lba : uint32; count : uint32) : puint32;
var
    buf     : puint32;
    bytes   : uint32;
    secSize : uint32;
begin
    readSectors := nil;
    if count = 0 then exit;
    if count > 65536 then exit;
    secSize := device^.sectorSize;
    if secSize = 0 then secSize := 2048;
    bytes := count * secSize;
    buf := puint32(kalloc(bytes));
    if buf = nil then exit;
    memset(uint32(buf), 0, bytes);
    driver.storage.mgr.storage_read(device, lba, count, buf);
    readSectors := buf;
end;

{ Check whether raw bytes at offset 1..5 of a PVD equal 'CD001' }
function isPVD(buf : puint32) : boolean;
var
    pvd : PPVD;
begin
    pvd := PPVD(buf);
    isPVD := (pvd^.vdType = 1)
         and (pvd^.stdIdent[0] = 'C')
         and (pvd^.stdIdent[1] = 'D')
         and (pvd^.stdIdent[2] = '0')
         and (pvd^.stdIdent[3] = '0')
         and (pvd^.stdIdent[4] = '1');
end;

{ Extract root directory extent LBA from the 34-byte root dir record in the PVD }
function rootLBA(pvd : PPVD) : uint32;
var
    rec : PDirRecord;
begin
    rec := PDirRecord(@pvd^.rootDirRecord[0]);
    rootLBA := rec^.extentLBA_LSB;
end;

{ Extract root directory data length from the PVD root dir record }
function rootLen(pvd : PPVD) : uint32;
var
    rec : PDirRecord;
begin
    rec := PDirRecord(@pvd^.rootDirRecord[0]);
    rootLen := rec^.dataLen_LSB;
end;

{ Strip the ISO 9660 version suffix (;1) and trailing dots from a filename.
  Also converts to uppercase for comparison. Returns a new allocated string that
  the caller must free. }
function cleanISOName(raw : pchar; len : uint8) : pchar;
var
    s    : pchar;
    i    : uint32;
    semi : sint32;
begin
    s := stringNew(len + 1);
    memcpy(uint32(raw), uint32(s), len);
    puint8(uint32(s) + len)^ := 0;

    { Find and truncate at semicolon (version separator) }
    semi := -1;
    for i := 0 to len - 1 do begin
        if puint8(uint32(s) + i)^ = ord(';') then begin
            semi := i;
            break;
        end;
    end;
    if semi >= 0 then
        puint8(uint32(s) + uint32(semi))^ := 0;

    { Strip trailing dot (ISO 9660 directories sometimes have it) }
    i := stringSize(s);
    if (i > 0) and (puint8(uint32(s) + i - 1)^ = ord('.')) then
        puint8(uint32(s) + i - 1)^ := 0;

    cleanISOName := s;
end;

{ Case-insensitive comparison }
function equalsIgnoreCase(a : pchar; b : pchar) : boolean;
var
    i    : uint32;
    la, lb : uint32;
    ca, cb : uint8;
begin
    la := stringSize(a);
    lb := stringSize(b);
    if la <> lb then begin
        equalsIgnoreCase := false;
        exit;
    end;
    { Guard: empty core.strings are equal, and uint32 la-1 would underflow to MaxUint32 }
    if la = 0 then begin
        equalsIgnoreCase := true;
        exit;
    end;
    for i := 0 to la - 1 do begin
        ca := puint8(uint32(a) + i)^;
        cb := puint8(uint32(b) + i)^;
        { Convert lowercase to uppercase }
        if (ca >= ord('a')) and (ca <= ord('z')) then ca := ca - 32;
        if (cb >= ord('a')) and (cb <= ord('z')) then cb := cb - 32;
        if ca <> cb then begin
            equalsIgnoreCase := false;
            exit;
        end;
    end;
    equalsIgnoreCase := true;
end;

{ Read the full extent of a directory (may span multiple sectors). 
  Returns a buffer with dataLen bytes, or nil on failure. Caller must free. }
function readExtent(device : PStorage_Device; lba : uint32; dataLen : uint32) : puint32;
var
    sectorCount : uint32;
    secSize     : uint32;
begin
    readExtent := nil;
    { Guard against garbage dataLen values that would cause a huge allocation.
      Cap at 8 MB — no file or directory on our small boot ISO is larger than that. }
    if dataLen = 0 then exit;
    if dataLen > uint32(8 * 1024 * 1024) then exit;
    { Fall back to 2048 if sectorSize was never set by the device driver }
    secSize := device^.sectorSize;
    if secSize = 0 then secSize := 2048;
    { Ceiling division — (dataLen - 1) div secSize + 1 avoids any overflow risk }
    sectorCount := (dataLen - 1) div secSize + 1;
    readExtent := readSectors(device, lba, sectorCount);
end;

{ Walk a directory extent buffer looking for a named entry.
  Sets outLBA and outLen to the found entry's extent LBA and data length.
  Returns true if found, false otherwise. isDir is set if the entry is a directory. }
function findEntry(dirBuf : puint32; dirLen : uint32; name : pchar;
                   pOutLBA : puint32; pOutLen : puint32; pIsDir : puint32) : boolean;
var
    offset : uint32;
    rec    : PDirRecord;
    entryName : pchar;
begin
    findEntry := false;
    offset := 0;

    while offset < dirLen do begin
        rec := PDirRecord(uint32(dirBuf) + offset);

        { A zero record length means we've hit padding — skip to next sector boundary }
        if rec^.recLen = 0 then begin
            offset := ((offset div 2048) + 1) * 2048;
            continue;
        end;

        { Minimum valid record length is 34 bytes (33-byte fixed header + 1 byte fileId).
          Corrupt/padding records smaller than this must not be accessed further. }
        if rec^.recLen < 34 then break;

        { Skip '.' (0x00) and '..' (0x01) entries }
        if (rec^.fileIdLen = 1) and
           ((puint8(uint32(rec) + 33)^ = 0) or (puint8(uint32(rec) + 33)^ = 1)) then begin
            offset := offset + rec^.recLen;
            continue;
        end;

        entryName := cleanISOName(pchar(uint32(rec) + 33), rec^.fileIdLen);

        if equalsIgnoreCase(entryName, name) then begin
            pOutLBA^ := rec^.extentLBA_LSB;
            pOutLen^ := rec^.dataLen_LSB;
            if (rec^.fileFlags and $02) <> 0 then
                pIsDir^ := 1
            else
                pIsDir^ := 0;
            kfree(void(entryName));
            findEntry := true;
            exit;
        end;

        kfree(void(entryName));
        offset := offset + rec^.recLen;
    end;
end;

{ Resolve a full path (e.g. '/BOOT/DATA') starting from the root directory.
  Returns the extent LBA and length of the final path component.
  path should use '/' separators. }
function resolvePath(device : PStorage_Device; pvd : PPVD; path : pchar;
                     pOutLBA : puint32; pOutLen : puint32; pIsDir : puint32) : boolean;
var
    curLBA, curLen : uint32;
    dirBuf : puint32;
    i, start, pathLen : uint32;
    component : pchar;
    compLen   : uint32;
    foundLBA, foundLen : uint32;
    foundDir  : uint32;
    iters     : uint32;
begin
    resolvePath := false;
    iters := 0;

    curLBA := rootLBA(pvd);
    curLen := rootLen(pvd);
    //io.syslog.writestring('[driver.storage.fs.iso9660] resolvePath: path='); io.syslog.writestringln(path);

    pathLen := stringSize(path);
    if pathLen = 0 then begin
        pOutLBA^ := curLBA;
        pOutLen^ := curLen;
        pIsDir^  := 1;
        resolvePath := true;
        exit;
    end;

    { Skip leading slash }
    i := 0;
    if puint8(uint32(path))^ = ord('/') then i := 1;

    foundDir := 1;
    while i <= pathLen do begin
        iters := iters + 1;
        if iters > 256 then begin
            io.syslog.writestring('[driver.storage.fs.iso9660] resolvePath: SAFETY BREAK iters='); io.syslog.writeintln(integer(iters));
            exit;
        end;

        { Find next slash or end of path }
        start := i;
        while (i < pathLen) and (puint8(uint32(path) + i)^ <> ord('/')) do
            i := i + 1;
        compLen := i - start;
        if compLen = 0 then begin
            i := i + 1;
            continue;
        end;

        { Extract component }
        component := stringNew(compLen + 1);
        memcpy(uint32(path) + start, uint32(component), compLen);
        puint8(uint32(component) + compLen)^ := 0;

        { Read current directory extent }
        dirBuf := readExtent(device, curLBA, curLen);
        if dirBuf = nil then begin
            kfree(void(component));
            exit;
        end;

        if not findEntry(dirBuf, curLen, component, @foundLBA, @foundLen, @foundDir) then begin
            kfree(void(component));
            kfree(dirBuf);
            exit;
        end;

        kfree(void(component));
        kfree(dirBuf);

        curLBA := foundLBA;
        curLen := foundLen;

        { Skip the slash }
        i := i + 1;
    end;

    pOutLBA^ := curLBA;
    pOutLen^ := curLen;
    pIsDir^  := foundDir;
    resolvePath := true;
end;

{ ==================== Filesystem callbacks ==================== }

procedure cacheVolumeLabel(volume : PStorage_Volume; pvd : PPVD);
var n, i : uint32;
begin
    memset(uint32(@volume^.labelText[0]),0,sizeof(volume^.labelText));
    n := 32;
    while (n > 0) and ((pvd^.volumeId[n-1] = ' ') or (pvd^.volumeId[n-1] = #0)) do Dec(n);
    i := 0; while i < n do begin volume^.labelText[i] := pvd^.volumeId[i]; Inc(i); end;
end;

{ Identify: check for 'CD001' at sector 16 }
function identify_volume(volume : PStorage_Volume) : boolean;
var
    buf : puint32;
    pvd : PPVD;
begin
    identify_volume := false;
    if volume^.device = nil then exit;
    if volume^.device^.dispatchRead = nil then exit;

    buf := readSectors(volume^.device, volume^.sectorStart + PVD_SECTOR, 1);
    if buf = nil then exit;
    identify_volume := isPVD(buf);
    if identify_volume then cacheVolumeLabel(volume,PPVD(buf));
    kfree(buf);
end;

{ Detect: create a whole-device volume for ATAPI/CD-ROM devices }
procedure detect_volumes(disk : PStorage_Device);
var
    buf    : puint32;
    pvd    : PPVD;
    volume : PStorage_Volume;
begin
    if disk = nil then exit;
    if disk^.dispatchRead = nil then exit;

    buf := readSectors(disk, PVD_SECTOR, 1);
    if buf = nil then exit;
    if not isPVD(buf) then begin
        kfree(buf);
        exit;
    end;

    pvd := PPVD(buf);

    volume := PStorage_Volume(kalloc(sizeof(TStorage_Volume)));
    memset(uint32(volume), 0, sizeof(TStorage_Volume));
    volume^.device      := disk;
    volume^.sectorStart := 0;
    volume^.sectorSize  := disk^.sectorSize;
    volume^.sectorCount := pvd^.volumeSpaceSizeLSB;
    volume^.freeSectors := 0;
    volume^.filesystem  := @filesystem;
    volume^.isBootDrive := disk^.isBootDevice;

    cacheVolumeLabel(volume,pvd);
    driver.storage.vol.mgr.register_volume(disk, volume);

    kfree(buf);
end;

{ ReadDir: list entries in a directory }
function readDirectoryEntries(volume : PStorage_Volume; directory : pchar; status : puint32) : PLinkedListBase;
var
    buf    : puint32;
    pvd    : PPVD;
    dirLBA, dirLen : uint32;
    isDirFlag : uint32;
    offset : uint32;
    iters  : uint32;
    rec    : PDirRecord;
    entries : PLinkedListBase;
    elm     : void;
    dirEntry : PDirectory_Entry;
    entryName : pchar;
begin
    status^ := ord(eNone);
    entries := LL_New(sizeof(TDirectory_Entry));

    if volume^.device = nil then begin
        status^ := ord(eUnknown);
        readDirectoryEntries := entries;
        exit;
    end;

    { Read PVD }
    buf := readSectors(volume^.device, volume^.sectorStart + PVD_SECTOR, 1);
    if (buf = nil) or (not isPVD(buf)) then begin
        status^ := ord(eUnknown);
        if buf <> nil then kfree(buf);
        readDirectoryEntries := entries;
        exit;
    end;
    pvd := PPVD(buf);

    { Resolve the requested directory path }
    if (directory = nil) or (stringSize(directory) = 0) or
       ((stringSize(directory) = 1) and (puint8(directory)^ = ord('/'))) then begin
        { Root directory }
        dirLBA := rootLBA(pvd);
        dirLen := rootLen(pvd);
    end else begin
        if not resolvePath(volume^.device, pvd, directory, @dirLBA, @dirLen, @isDirFlag) then begin
            status^ := ord(eDirectoryDoesNotExist);
            kfree(buf);
            readDirectoryEntries := entries;
            exit;
        end;
        if isDirFlag = 0 then begin
            status^ := ord(eNotADirectory);
            kfree(buf);
            readDirectoryEntries := entries;
            exit;
        end;
    end;

    kfree(buf);

    { Read the directory extent }
    //io.syslog.writestring('[driver.storage.fs.iso9660] readDirEntries: dirLBA='); io.syslog.writehex(dirLBA);
    //io.syslog.writestring(' dirLen='); io.syslog.writehexln(dirLen);
    buf := readExtent(volume^.device, dirLBA, dirLen);
    if buf = nil then begin
        io.syslog.writestringln('[driver.storage.fs.iso9660] readDirEntries: readExtent returned nil');
        status^ := ord(eUnknown);
        readDirectoryEntries := entries;
        exit;
    end;
    //io.syslog.writestringln('[driver.storage.fs.iso9660] readDirEntries: entering parse loop');
    offset := 0;
    iters  := 0;
    while offset < dirLen do begin
        rec := PDirRecord(uint32(buf) + offset);

        iters := iters + 1;
        if iters > 65536 then begin
            io.syslog.writestring('[driver.storage.fs.iso9660] SAFETY BREAK at offset='); io.syslog.writehex(offset);
            io.syslog.writestring(' recLen='); io.syslog.writeintln(integer(rec^.recLen));
            break;
        end;

        if rec^.recLen = 0 then begin
            offset := ((offset div 2048) + 1) * 2048;
            continue;
        end;

        if rec^.recLen < 34 then begin
            io.syslog.writestring('[driver.storage.fs.iso9660] readDirEntries: recLen<34 break at offset='); io.syslog.writehexln(offset);
            break;
        end;

        { Skip '.' (0x00) and '..' (0x01) }
        if (rec^.fileIdLen = 1) and
           ((puint8(uint32(rec) + 33)^ = 0) or (puint8(uint32(rec) + 33)^ = 1)) then begin
            offset := offset + rec^.recLen;
            continue;
        end;

        entryName := cleanISOName(pchar(uint32(rec) + 33), rec^.fileIdLen);

        elm := LL_Add(entries);
        dirEntry := PDirectory_Entry(elm);
        dirEntry^.fileName := entryName;
        if (rec^.fileFlags and $02) <> 0 then
            dirEntry^.entryType := TDirectory_Entry_Type.directoryEntry
        else
            dirEntry^.entryType := TDirectory_Entry_Type.fileEntry;

        dirEntry^.fileSize     := rec^.dataLen_LSB;
        dirEntry^.attributes   := rec^.fileFlags;
        { Convert ISO 9660 date (year-1900,month,day,hour,min,sec) to FAT-style }
        if rec^.recDate[0] >= 80 then
            dirEntry^.modifiedDate := (uint16(rec^.recDate[0] - 80) shl 9)
                                   or (uint16(rec^.recDate[1]) shl 5)
                                   or  uint16(rec^.recDate[2])
        else
            dirEntry^.modifiedDate := 0;
        dirEntry^.modifiedTime := (uint16(rec^.recDate[3]) shl 11)
                               or (uint16(rec^.recDate[4]) shl 5)
                               or (uint16(rec^.recDate[5]) shr 1);

        offset := offset + rec^.recLen;
    end;

    kfree(buf);
    //io.syslog.writestring('[driver.storage.fs.iso9660] readDirEntries: done, entries='); io.syslog.writeintln(integer(LL_Size(entries)));
    readDirectoryEntries := entries;
end;

{ ==================== Async hooks ==================== }

procedure readDir_worker(pctx : PProcessContext);
var
    ctx   : PISODirCtx;
    list  : PLinkedListBase;
    error : TError;
begin
    ctx := PISODirCtx(pctx^.Local);
    list := readDirectoryEntries(ctx^.Volume, ctx^.Directory, ctx^.Status);
    ctx^.ResultList^ := list;
    if ctx^.Status^ = ord(eNone) then error := eNone else error := TError(ctx^.Status^);
    if ctx^.Callback <> nil then ctx^.Callback(error, ctx^.CallbackData);
    if ctx^.Directory <> nil then kfree(void(ctx^.Directory));
    kfree(void(ctx));
    proc.mgr.proc_exit(0);
end;

procedure readDir_async(volume : PStorage_Volume; directory : pchar;
                         resultList : PPLinkedListBase; status : puint32;
                         callback : TIOCallback; callbackData : pointer);
var
    ctx : PISODirCtx;
begin
    ctx := PISODirCtx(kalloc(sizeof(TISODirCtx)));
    ctx^.Volume       := volume;
    ctx^.Directory    := nil;
    if directory <> nil then ctx^.Directory := stringCopy(directory);
    ctx^.ResultList   := resultList;
    ctx^.Status       := status;
    ctx^.Callback     := callback;
    ctx^.CallbackData := callbackData;
    proc.mgr.create('iso.rdir', @readDir_worker, void(ctx), 1);
end;

function getFileSize(volume : PStorage_Volume; directory : pchar; fileName : pchar) : uint32;
var
    buf        : puint32;
    pvd        : PPVD;
    dirLBA     : uint32;
    dirLen     : uint32;
    fileLBA    : uint32;
    fileLen    : uint32;
    isDirFlag  : uint32;
    dirBuf     : puint32;
begin
    getFileSize := 0;
    if volume^.device = nil then exit;

    buf := readSectors(volume^.device, volume^.sectorStart + PVD_SECTOR, 1);
    if (buf = nil) or (not isPVD(buf)) then begin
        if buf <> nil then kfree(buf);
        exit;
    end;
    pvd := PPVD(buf);

    if (directory = nil) or (stringSize(directory) = 0) or
       ((stringSize(directory) = 1) and (puint8(directory)^ = ord('/'))) then begin
        dirLBA := rootLBA(pvd);
        dirLen := rootLen(pvd);
    end else begin
        if not resolvePath(volume^.device, pvd, directory, @dirLBA, @dirLen, @isDirFlag) then begin
            kfree(buf);
            exit;
        end;
    end;
    kfree(buf);

    dirBuf := readExtent(volume^.device, dirLBA, dirLen);
    if dirBuf = nil then exit;

    if findEntry(dirBuf, dirLen, fileName, @fileLBA, @fileLen, @isDirFlag) then
        getFileSize := fileLen;

    kfree(dirBuf);
end;

{ Length is nonzero, and the offset is within the first sector. }
function sectorsForRange(length, sectorOffset, sectorSize : uint32) : uint32;
begin
    dec(length);
    sectorsForRange := length div sectorSize + 1;
    if (length mod sectorSize) + sectorOffset >= sectorSize then inc(sectorsForRange);
end;

function readFileAtOffset(volume : PStorage_Volume; directory : pchar;
                          fileName : pchar; offset : uint32;
                          buffer : puint32; byteCount : uint32;
                          ctx : pointer) : uint32;
const
    MAX_AHCI_BATCH_SECTORS = 64;
var
    buf        : puint32;
    pvd        : PPVD;
    dirLBA     : uint32;
    dirLen     : uint32;
    fileLBA    : uint32;
    fileLen    : uint32;
    isDirFlag  : uint32;
    dirBuf     : puint32;
    secSize    : uint32;
    remaining  : uint32;
    secOff     : uint32;
    curLBA     : uint32;
    destPos    : uint32;
    bytesToCopy: uint32;
    maxSectors, sectorCount : uint32;
    secBuf     : puint32;
begin
    readFileAtOffset := 0;
    if volume^.device = nil then exit;

    { Read PVD }
    buf := readSectors(volume^.device, volume^.sectorStart + PVD_SECTOR, 1);
    if (buf = nil) or (not isPVD(buf)) then begin
        if buf <> nil then kfree(buf);
        exit;
    end;
    pvd := PPVD(buf);

    { Resolve parent directory }
    if (directory = nil) or (stringSize(directory) = 0) or
       ((stringSize(directory) = 1) and (puint8(directory)^ = ord('/'))) then begin
        dirLBA := rootLBA(pvd);
        dirLen := rootLen(pvd);
    end else begin
        if not resolvePath(volume^.device, pvd, directory, @dirLBA, @dirLen, @isDirFlag) then begin
            kfree(buf);
            exit;
        end;
    end;
    kfree(buf);

    { Find the file entry }
    dirBuf := readExtent(volume^.device, dirLBA, dirLen);
    if dirBuf = nil then exit;
    if not findEntry(dirBuf, dirLen, fileName, @fileLBA, @fileLen, @isDirFlag) then begin
        kfree(dirBuf);
        exit;
    end;
    kfree(dirBuf);
    if isDirFlag <> 0 then exit;

    { Clamp to EOF }
    if offset >= fileLen then exit;
    remaining := fileLen - offset;
    if byteCount < remaining then remaining := byteCount;
    if remaining = 0 then exit;

    { ISO9660 files are contiguous — straight LBA arithmetic }
    secSize := volume^.device^.sectorSize;
    if secSize = 0 then secSize := 2048;

    destPos := 0;
    curLBA  := fileLBA + (offset div secSize);
    secOff  := offset mod secSize;
    maxSectors := 1;
    { The AHCI optical driver supports contiguous multi-sector READ(12). }
    if volume^.device^.controller = ControllerAHCI_ATAPI then begin
        maxSectors := MAX_AHCI_BATCH_SECTORS;
        sectorCount := sectorsForRange(remaining, secOff, secSize);
        if sectorCount < maxSectors then maxSectors := sectorCount;
    end;
    secBuf := puint32(kalloc(maxSectors * secSize));
    if secBuf = nil then exit;

    while remaining > 0 do begin
        sectorCount := sectorsForRange(remaining, secOff, secSize);
        if sectorCount > maxSectors then sectorCount := maxSectors;
        if driver.storage.mgr.storage_read(volume^.device, curLBA, sectorCount, secBuf) <> eNone then break;

        bytesToCopy := sectorCount * secSize - secOff;
        if bytesToCopy > remaining then bytesToCopy := remaining;
        core.util.memcpy(uint32(secBuf) + secOff, uint32(buffer) + destPos, bytesToCopy);

        destPos   := destPos + bytesToCopy;
        remaining := remaining - bytesToCopy;
        secOff    := 0;
        curLBA    := curLBA + sectorCount;
    end;

    kfree(secBuf);
    readFileAtOffset := destPos;
end;

{ ==================== Init ==================== }

procedure init();
begin
    push_trace('driver.storage.fs.iso9660.init()');
    filesystem.sName           := 'ISO9660';
    filesystem.system_id       := $05;
    filesystem.readDirCallback := @readDirectoryEntries;
    filesystem.fileSizeCallback := @getFileSize;
    filesystem.readOffsetCallback := @readFileAtOffset;
    filesystem.positionedIO := true;
    filesystem.detectCallback  := @detect_volumes;
    filesystem.identifyCallback := @identify_volume;
    filesystem.createCallback  := nil;
    filesystem.createDirCallback := nil;
    filesystem.deleteFileCallback := nil;
    filesystem.deleteDirCallback := nil;
    filesystem.renameFileCallback := nil;
    filesystem.readDirAsyncCallback := nil;

    driver.storage.fs.mgr.register_filesystem(@filesystem);
end;

initialization
    boot.mgr.registerBoot('driver.storage.fs.iso9660', @Init, 'IS9660 File System', 'driver.storage.fs.mgr');

end.
