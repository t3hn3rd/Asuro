unit app.wasm.fs;

interface

uses
    app.wasm.shim,
    driver.storage.types;

procedure RegisterImports(shim : PProcessWASMShim);
function OpenHome(shim : PProcessWASMShim; executable : PChar) : TError;

implementation

uses
    app.wasm.home,
    app.wasm.io,
    core.ds.hashmap,
    core.strings,
    core.util,
    driver.storage.fdtable,
    driver.storage.vfs,
    memory.heap,
    wasm,
    wasm.types.builtin,
    wasm.types.context,
    wasm.types.enums,
    wasm.types.heap,
    wasm.types.sections,
    wasm.types.stack,
    wasm.types.values,
    wasm.types.wasi;

const
    WASI_MODULE = 'wasi_snapshot_preview1';
    HOME_FD = 3;
    MAX_IOVECS = 64;
    IO_BUFFER_SIZE = 4096;
    MAX_GUEST_PATH = 1023;

    RIGHT_READ = uint64(1) shl 1;
    RIGHT_SEEK = uint64(1) shl 2;
    RIGHT_TELL = uint64(1) shl 5;
    RIGHT_WRITE = uint64(1) shl 6;
    RIGHT_CREATE_FILE = uint64(1) shl 10;
    RIGHT_PATH_OPEN = uint64(1) shl 13;
    RIGHT_READDIR = uint64(1) shl 14;
    RIGHT_FILESTAT_GET = uint64(1) shl 21;
    FILE_RIGHTS = RIGHT_READ or RIGHT_WRITE or RIGHT_SEEK or RIGHT_TELL or RIGHT_FILESTAT_GET;
    HOME_RIGHTS = RIGHT_CREATE_FILE or RIGHT_PATH_OPEN or RIGHT_READDIR or RIGHT_FILESTAT_GET;
    OPEN_CREATE = 1;

type
    TWASIGuestStat = packed record
        FileType   : uint8;
        Padding    : array[0..6] of uint8;
        Base       : uint64;
        Inheriting : uint64;
    end;

    TWASIGuestFileStat = packed record
        Device   : uint64;
        Inode    : uint64;
        FileType : uint8;
        Padding  : array[0..6] of uint8;
        Links    : uint64;
        Size     : uint64;
        Accessed : uint64;
        Modified : uint64;
        Changed  : uint64;
    end;

    TWASIGuestDirent = packed record
        Next     : uint64;
        Inode    : uint64;
        Length   : uint32;
        FileType : uint8;
        Padding  : array[0..2] of uint8;
    end;

    PWASIDirWrite = ^TWASIDirWrite;
    TWASIDirWrite = record
        Memory   : PWasmHeap;
        Offset   : uint32;
        Capacity : uint32;
        Used     : uint32;
        Skip     : uint64;
        Index    : uint64;
    end;

function guestFD(ctx : PWASMProcessContext; fd : uint32) : PWASIGuestFD;
var
    shim : PProcessWASMShim;
begin
    shim := PProcessWASMShim(wasm_get_host_data(ctx));
    if (shim = nil) or (shim^.GuestFDs = nil) or (fd > High(TWASIGuestFDs)) then exit(nil);
    guestFD := @shim^.GuestFDs^[fd];
    if guestFD^.FileType = WASI_FILETYPE_UNKNOWN then exit(nil);
end;

function wasiError(status : TError) : uint32;
begin
    case status of
        eNone: wasiError := WASI_ESUCCESS;
        eFileDoesNotExist, eDirectoryDoesNotExist: wasiError := WASI_ENOENT;
        eInvalidPath: wasiError := WASI_ENOTCAPABLE;
        eInvalidArgument, eInvalidFileName: wasiError := WASI_EINVAL;
        eNotADirectory: wasiError := WASI_ENOTDIR;
        eFilenameTooLong: wasiError := WASI_ENAMETOOLONG;
        eTooManyOpenFiles: wasiError := WASI_EMFILE;
        eDiskFull: wasiError := WASI_ENOSPC;
        eOutOfMemory: wasiError := WASI_ENOMEM;
        eReadOnly: wasiError := WASI_EROFS;
        ePermissionDenied: wasiError := WASI_EACCES;
        eNotSupported: wasiError := WASI_ENOTSUP;
        eInvalidHandle: wasiError := WASI_EBADF;
    else
        wasiError := WASI_EIO;
    end;
end;

function confinedPath(path : PChar) : boolean;
var
    start  : PChar;
    cursor : PChar;
    length : uint32;
begin
    if (path[0] = '/') or (path[0] = #0) then exit(false);
    start := path;
    cursor := path;
    repeat
        if (cursor^ = '/') or (cursor^ = #0) then begin
            length := uint32(cursor) - uint32(start);
            if (length = 0) or (length > 255) or
               ((length = 2) and (start[0] = '.') and (start[1] = '.')) then exit(false);
            if cursor^ = #0 then break;
            start := cursor + 1;
        end;
        inc(cursor);
    until false;
    confinedPath := true;
end;

function openConfinedFile(shim : PProcessWASMShim; rootHandle : TFileHandle; path : PChar; mode : TOpenMode; var status : TError) : TFileHandle;
var
    table  : PFDTable;
    root   : PFileDescriptor;
    opened : PFileDescriptor;
    handle : TFileHandle;
    prefix : PChar;
begin
    status := eInvalidPath;
    if not confinedPath(path) then exit(0);
    table := PFDTable(shim^.ProcessCtx^.FDTable);
    root := fd_get(table, rootHandle);
    status := eInvalidHandle;
    if (root = nil) or not root^.IsDirectory then exit(0);
    if not fd_begin_async(root) then exit(0);

    prefix := stringConcat(shim^.HomePath, '/');
    shim^.PendingPath := stringConcat(prefix, path);
    kfree(void(prefix));
    handle := OpenFile(shim^.PendingPath, mode, @status);
    kfree(void(shim^.PendingPath));
    shim^.PendingPath := nil;
    if handle <> 0 then begin
        opened := fd_get(table, handle);
        if (opened = nil) or (opened^.Volume <> root^.Volume) then begin
            CloseFile(handle);
            handle := 0;
            status := ePermissionDenied;
        end;
    end;
    fd_end_async(root);
    openConfinedFile := handle;
end;

function openPath(ctx : PWASMProcessContext; directory, lookupFlags, pathPtr, pathLen, openFlags : uint32; rights, inheriting : uint64; fdFlags, resultPtr : uint32) : uint32;
var
    root       : PWASIGuestFD;
    shim       : PProcessWASMShim;
    mem        : PWasmHeap;
    path       : PChar;
    i          : uint32;
    slot       : uint32;
    mode       : TOpenMode;
    handle     : TFileHandle;
    status     : TError;
begin
    root := guestFD(ctx, directory);
    if root = nil then exit(WASI_EBADF);
    if root^.FileType <> WASI_FILETYPE_DIRECTORY then exit(WASI_ENOTDIR);
    if (root^.Rights and RIGHT_PATH_OPEN) = 0 then exit(WASI_ENOTCAPABLE);
    if ((rights and not FILE_RIGHTS) <> 0) or (inheriting <> 0) then exit(WASI_ENOTCAPABLE);
    if (openFlags and not uint32(OPEN_CREATE) <> 0) or (fdFlags <> 0) or
       (lookupFlags and not uint32(1) <> 0) then exit(WASI_ENOTSUP);
    if ((openFlags and OPEN_CREATE) <> 0) and ((root^.Rights and RIGHT_CREATE_FILE) = 0) then
        exit(WASI_ENOTCAPABLE);
    if pathLen = 0 then exit(WASI_ENOENT);
    if pathLen > MAX_GUEST_PATH then exit(WASI_ENAMETOOLONG);
    mem := ctx^.ExecutionState.Memory;
    if not valid_span(mem, resultPtr, 4) then exit(WASI_EFAULT);
    if not valid_span(mem, pathPtr, pathLen) then exit(WASI_EFAULT);

    shim := PProcessWASMShim(wasm_get_host_data(ctx));
    slot := HOME_FD + 1;
    while slot <= High(TWASIGuestFDs) do begin
        if shim^.GuestFDs^[slot].FileType = WASI_FILETYPE_UNKNOWN then break;
        inc(slot);
    end;
    if slot > High(TWASIGuestFDs) then exit(WASI_EMFILE);

    { FS calls can block. Reap owns this buffer if the process exits mid-call. }
    path := PChar(shim^.IOBuffer);
    read_span(mem, pathPtr, pathLen, PUInt8(path));
    for i := 0 to pathLen - 1 do
        if path[i] = #0 then exit(WASI_EINVAL);
    path[pathLen] := #0;

    mode := omRead;
    if (rights and RIGHT_WRITE) <> 0 then mode := omReadWrite;
    if (openFlags and OPEN_CREATE) <> 0 then mode := omCreate;
    handle := openConfinedFile(shim, root^.Handle, path, mode, status);
    if handle = 0 then exit(wasiError(status));
    shim^.GuestFDs^[slot].Handle := handle;
    shim^.GuestFDs^[slot].Position := 0;
    shim^.GuestFDs^[slot].Rights := rights;
    shim^.GuestFDs^[slot].FileType := WASI_FILETYPE_REGULAR_FILE;
    write_span(mem, resultPtr, 4, PUInt8(@slot));
    openPath := WASI_ESUCCESS;
end;

procedure wasiPathOpen(ctx : PWASMProcessContext);
var
    stack       : PWASMStack;
    directory   : uint32;
    lookupFlags : uint32;
    pathPtr     : uint32;
    pathLen     : uint32;
    openFlags   : uint32;
    rights      : uint64;
    inheriting  : uint64;
    fdFlags     : uint32;
    resultPtr   : uint32;
begin
    stack := ctx^.ExecutionState.Operand_Stack;
    resultPtr := uint32(popi32(stack));
    fdFlags := uint32(popi32(stack));
    inheriting := uint64(popi64(stack));
    rights := uint64(popi64(stack));
    openFlags := uint32(popi32(stack));
    pathLen := uint32(popi32(stack));
    pathPtr := uint32(popi32(stack));
    lookupFlags := uint32(popi32(stack));
    directory := uint32(popi32(stack));
    pushi32(stack, openPath(ctx, directory, lookupFlags, pathPtr, pathLen, openFlags,
        rights, inheriting, fdFlags, resultPtr));
end;

function transfer(ctx : PWASMProcessContext; fd, iovs, count, resultPtr : uint32; reading : boolean) : uint32;
var
    shim    : PProcessWASMShim;
    entry   : PWASIGuestFD;
    mem     : PWasmHeap;
    vectors : array[0..MAX_IOVECS - 1] of TWASIIoVec;
    required : uint64;
    requested : uint64;
    i       : uint32;
    offset  : uint32;
    left    : uint32;
    chunk   : uint32;
    done    : uint32;
    total   : uint32;
    status  : TError;
    buffer  : PUInt8;
    size    : uint32;
begin
    entry := guestFD(ctx, fd);
    if entry = nil then exit(WASI_EBADF);
    if entry^.FileType = WASI_FILETYPE_DIRECTORY then exit(WASI_EISDIR);
    if reading then required := RIGHT_READ else required := RIGHT_WRITE;
    if (entry^.Rights and required) = 0 then exit(WASI_ENOTCAPABLE);
    mem := ctx^.ExecutionState.Memory;
    if not valid_span(mem, resultPtr, 4) then exit(WASI_EFAULT);
    if count > MAX_IOVECS then exit(WASI_EINVAL);
    requested := 0;
    if count <> 0 then begin
        if not read_span(mem, iovs, count * 8, PUInt8(@vectors[0])) then exit(WASI_EFAULT);
        for i := 0 to count - 1 do begin
            if (vectors[i].BufLen <> 0) and
               not valid_span(mem, vectors[i].BufPtr, vectors[i].BufLen) then exit(WASI_EFAULT);
            inc(requested, vectors[i].BufLen);
        end;
    end;
    if requested > High(uint32) then exit(WASI_EOVERFLOW);
    if (entry^.Handle <> 0) and (entry^.Position + requested > High(uint32)) then
        exit(WASI_EOVERFLOW);

    shim := PProcessWASMShim(wasm_get_host_data(ctx));
    buffer := shim^.IOBuffer;
    total := 0;
    status := eNone;
    for i := 1 to count do begin
        offset := vectors[i - 1].BufPtr;
        left := vectors[i - 1].BufLen;
        while left <> 0 do begin
            chunk := left;
            if chunk > IO_BUFFER_SIZE then chunk := IO_BUFFER_SIZE;
            if not reading then read_span(mem, offset, chunk, buffer);
            if entry^.Handle = 0 then begin
                if reading then done := asuro_fd_read(fd, buffer, chunk)
                else done := asuro_fd_write(fd, buffer, chunk);
            end else if fd_get(PFDTable(shim^.ProcessCtx^.FDTable), entry^.Handle) = nil then begin
                status := eInvalidHandle;
                break;
            end else if reading then begin
                size := FileSizeFromHandle(entry^.Handle);
                done := ReadFile(entry^.Handle, uint32(entry^.Position), buffer, chunk);
                if (done = 0) and (entry^.Position < size) then status := eUnknown;
            end else begin
                done := WriteFile(entry^.Handle, uint32(entry^.Position), buffer, chunk);
                if done = 0 then status := eUnknown;
            end;
            if status <> eNone then break;
            if reading and (done <> 0) then write_span(mem, offset, done, buffer);
            if entry^.Handle <> 0 then inc(entry^.Position, done);
            inc(total, done);
            if done < chunk then break;
            dec(left, done);
            if left <> 0 then inc(offset, done);
        end;
        if (status <> eNone) or (left <> 0) then break;
    end;
    if (status <> eNone) and (total = 0) then exit(wasiError(status));
    write_span(mem, resultPtr, 4, PUInt8(@total));
    transfer := WASI_ESUCCESS;
end;

procedure transferImport(ctx : PWASMProcessContext; reading : boolean);
var
    stack     : PWASMStack;
    fd        : uint32;
    iovs      : uint32;
    count     : uint32;
    resultPtr : uint32;
begin
    stack := ctx^.ExecutionState.Operand_Stack;
    resultPtr := uint32(popi32(stack));
    count := uint32(popi32(stack));
    iovs := uint32(popi32(stack));
    fd := uint32(popi32(stack));
    pushi32(stack, transfer(ctx, fd, iovs, count, resultPtr, reading));
end;

procedure wasiRead(ctx : PWASMProcessContext);
begin
    transferImport(ctx, true);
end;

procedure wasiWrite(ctx : PWASMProcessContext);
begin
    transferImport(ctx, false);
end;

procedure wasiClose(ctx : PWASMProcessContext);
var
    stack : PWASMStack;
    fd    : PWASIGuestFD;
    error : uint32;
begin
    stack := ctx^.ExecutionState.Operand_Stack;
    fd := guestFD(ctx, uint32(popi32(stack)));
    error := WASI_EBADF;
    if fd <> nil then begin
        error := WASI_ESUCCESS;
        if fd^.Handle <> 0 then error := wasiError(CloseFile(fd^.Handle));
        memset(uint32(fd), 0, sizeof(TWASIGuestFD));
    end;
    pushi32(stack, error);
end;

function seek(ctx : PWASMProcessContext; fd : uint32; delta : sint64; whence, resultPtr : uint32) : uint32;
var
    entry : PWASIGuestFD;
    base  : sint64;
    pos   : uint64;
    mem   : PWasmHeap;
begin
    entry := guestFD(ctx, fd);
    if entry = nil then exit(WASI_EBADF);
    if entry^.FileType <> WASI_FILETYPE_REGULAR_FILE then exit(WASI_ESPIPE);
    if (entry^.Rights and RIGHT_SEEK) = 0 then exit(WASI_ENOTCAPABLE);
    mem := ctx^.ExecutionState.Memory;
    if not valid_span(mem, resultPtr, 8) then exit(WASI_EFAULT);
    case whence of
        WASI_WHENCE_SET: base := 0;
        WASI_WHENCE_CUR: base := sint64(entry^.Position);
        WASI_WHENCE_END: base := FileSizeFromHandle(entry^.Handle);
    else
        exit(WASI_EINVAL);
    end;
    if delta < -base then exit(WASI_EINVAL);
    if delta > sint64(High(uint32)) - base then exit(WASI_EOVERFLOW);
    pos := uint64(base + delta);
    entry^.Position := pos;
    write_span(mem, resultPtr, 8, PUInt8(@pos));
    seek := WASI_ESUCCESS;
end;

procedure wasiSeek(ctx : PWASMProcessContext);
var
    stack     : PWASMStack;
    fd        : uint32;
    delta     : sint64;
    whence    : uint32;
    resultPtr : uint32;
begin
    stack := ctx^.ExecutionState.Operand_Stack;
    resultPtr := uint32(popi32(stack));
    whence := uint32(popi32(stack));
    delta := popi64(stack);
    fd := uint32(popi32(stack));
    pushi32(stack, seek(ctx, fd, delta, whence, resultPtr));
end;

procedure wasiTell(ctx : PWASMProcessContext);
var
    stack     : PWASMStack;
    fd        : PWASIGuestFD;
    resultPtr : uint32;
    error     : uint32;
begin
    stack := ctx^.ExecutionState.Operand_Stack;
    resultPtr := uint32(popi32(stack));
    fd := guestFD(ctx, uint32(popi32(stack)));
    if fd = nil then error := WASI_EBADF
    else if fd^.FileType <> WASI_FILETYPE_REGULAR_FILE then error := WASI_ESPIPE
    else if (fd^.Rights and RIGHT_TELL) = 0 then error := WASI_ENOTCAPABLE
    else if write_span(ctx^.ExecutionState.Memory, resultPtr, 8, PUInt8(@fd^.Position)) then
        error := WASI_ESUCCESS
    else error := WASI_EFAULT;
    pushi32(stack, error);
end;

procedure wasiPrestat(ctx : PWASMProcessContext);
var
    stack     : PWASMStack;
    fd        : PWASIGuestFD;
    resultPtr : uint32;
    prestat   : uint64;
    error     : uint32;
begin
    stack := ctx^.ExecutionState.Operand_Stack;
    resultPtr := uint32(popi32(stack));
    fd := guestFD(ctx, uint32(popi32(stack)));
    prestat := uint64(1) shl 32;
    if (fd = nil) or not fd^.IsPreopen then error := WASI_EBADF
    else if write_span(ctx^.ExecutionState.Memory, resultPtr, 8, PUInt8(@prestat)) then
        error := WASI_ESUCCESS
    else error := WASI_EFAULT;
    pushi32(stack, error);
end;

procedure wasiPrestatName(ctx : PWASMProcessContext);
var
    stack     : PWASMStack;
    fd        : PWASIGuestFD;
    resultPtr : uint32;
    length    : uint32;
    ch        : char;
    error     : uint32;
begin
    stack := ctx^.ExecutionState.Operand_Stack;
    length := uint32(popi32(stack));
    resultPtr := uint32(popi32(stack));
    fd := guestFD(ctx, uint32(popi32(stack)));
    ch := '/';
    if (fd = nil) or not fd^.IsPreopen then error := WASI_EBADF
    else if length = 0 then error := WASI_ENAMETOOLONG
    else if write_span(ctx^.ExecutionState.Memory, resultPtr, 1, PUInt8(@ch)) then
        error := WASI_ESUCCESS
    else error := WASI_EFAULT;
    pushi32(stack, error);
end;

procedure wasiFDStat(ctx : PWASMProcessContext);
var
    stack     : PWASMStack;
    fd        : PWASIGuestFD;
    resultPtr : uint32;
    stat      : TWASIGuestStat;
    error     : uint32;
begin
    stack := ctx^.ExecutionState.Operand_Stack;
    resultPtr := uint32(popi32(stack));
    fd := guestFD(ctx, uint32(popi32(stack)));
    error := WASI_EBADF;
    if fd <> nil then begin
        memset(uint32(@stat), 0, sizeof(stat));
        stat.FileType := fd^.FileType;
        stat.Base := fd^.Rights;
        if fd^.IsPreopen then stat.Inheriting := FILE_RIGHTS;
        if write_span(ctx^.ExecutionState.Memory, resultPtr, sizeof(stat), PUInt8(@stat)) then
            error := WASI_ESUCCESS
        else error := WASI_EFAULT;
    end;
    pushi32(stack, error);
end;

procedure wasiFileStat(ctx : PWASMProcessContext);
var
    stack     : PWASMStack;
    fd        : PWASIGuestFD;
    resultPtr : uint32;
    stat      : TWASIGuestFileStat;
    error     : uint32;
begin
    stack := ctx^.ExecutionState.Operand_Stack;
    resultPtr := uint32(popi32(stack));
    fd := guestFD(ctx, uint32(popi32(stack)));
    if fd = nil then error := WASI_EBADF
    else if (fd^.Rights and RIGHT_FILESTAT_GET) = 0 then error := WASI_ENOTCAPABLE
    else if not valid_span(ctx^.ExecutionState.Memory, resultPtr, sizeof(stat)) then
        error := WASI_EFAULT
    else begin
        memset(uint32(@stat), 0, sizeof(stat));
        stat.FileType := fd^.FileType;
        if fd^.FileType = WASI_FILETYPE_REGULAR_FILE then
            stat.Size := FileSizeFromHandle(fd^.Handle);
        write_span(ctx^.ExecutionState.Memory, resultPtr, sizeof(stat), PUInt8(@stat));
        error := WASI_ESUCCESS;
    end;
    pushi32(stack, error);
end;

procedure writeDirectoryBytes(output : PWASIDirWrite; data : PUInt8; size : uint32);
begin
    if size > output^.Capacity - output^.Used then size := output^.Capacity - output^.Used;
    if size = 0 then exit;
    write_span(output^.Memory, output^.Offset + output^.Used, size, data);
    inc(output^.Used, size);
end;

procedure visitDirectoryEntry(name : PChar; data, userdata : void);
var
    output : PWASIDirWrite;
    objectInfo : PVFSObject;
    entry : TWASIGuestDirent;
begin
    output := PWASIDirWrite(userdata);
    if output^.Used = output^.Capacity then exit;
    if (name = nil) or (data = nil) or stringEquals(name, '.') or stringEquals(name, '..') then exit;
    objectInfo := PVFSObject(data);
    memset(uint32(@entry), 0, sizeof(entry));
    case objectInfo^.ObjectType of
        otDIRECTORY: entry.FileType := WASI_FILETYPE_DIRECTORY;
        otFILE: entry.FileType := WASI_FILETYPE_REGULAR_FILE;
    else
        exit;
    end;
    inc(output^.Index);
    if output^.Index <= output^.Skip then exit;
    entry.Next := output^.Index;
    entry.Length := stringSize(name);
    writeDirectoryBytes(output, PUInt8(@entry), sizeof(entry));
    writeDirectoryBytes(output, PUInt8(name), entry.Length);
end;

function readDirectory(ctx : PWASMProcessContext; fd, offset, length : uint32; cookie : uint64; resultPtr : uint32) : uint32;
var
    shim   : PProcessWASMShim;
    guest  : PWASIGuestFD;
    native : PFileDescriptor;
    output : TWASIDirWrite;
begin
    guest := guestFD(ctx, fd);
    if guest = nil then exit(WASI_EBADF);
    if guest^.FileType <> WASI_FILETYPE_DIRECTORY then exit(WASI_ENOTDIR);
    if (guest^.Rights and RIGHT_READDIR) = 0 then exit(WASI_ENOTCAPABLE);
    output.Memory := ctx^.ExecutionState.Memory;
    if not valid_span(output.Memory, resultPtr, 4) then exit(WASI_EFAULT);
    if (length <> 0) and not valid_span(output.Memory, offset, length) then exit(WASI_EFAULT);
    shim := PProcessWASMShim(wasm_get_host_data(ctx));
    native := fd_get(PFDTable(shim^.ProcessCtx^.FDTable), guest^.Handle);
    if (native = nil) or not native^.IsDirectory then exit(WASI_EBADF);
    if cookie = 0 then begin
        if not fd_begin_async(native) then exit(WASI_EBADF);
        FreeDirectoryListing(shim^.HomeListing);
        shim^.HomeListing := nil;
        shim^.HomeListing := GetDirectoryListingFrom(shim^.HomePath, '/');
        fd_end_async(native);
    end;
    if shim^.HomeListing = nil then exit(WASI_EIO);
    output.Offset := offset;
    output.Capacity := length;
    output.Used := 0;
    output.Skip := cookie;
    output.Index := 0;
    core.ds.hashmap.forEach(shim^.HomeListing, @visitDirectoryEntry, void(@output));
    write_span(output.Memory, resultPtr, 4, PUInt8(@output.Used));
    readDirectory := WASI_ESUCCESS;
end;

procedure wasiReadDirectory(ctx : PWASMProcessContext);
var
    stack     : PWASMStack;
    fd        : uint32;
    offset    : uint32;
    length    : uint32;
    cookie    : uint64;
    resultPtr : uint32;
begin
    stack := ctx^.ExecutionState.Operand_Stack;
    resultPtr := uint32(popi32(stack));
    cookie := uint64(popi64(stack));
    length := uint32(popi32(stack));
    offset := uint32(popi32(stack));
    fd := uint32(popi32(stack));
    pushi32(stack, readDirectory(ctx, fd, offset, length, cookie, resultPtr));
end;

const
    RESULT_TYPE : TWASMParam = (ValueType: vti32);
    I32_PARAMS : array[0..3] of TWASMParam = (
        (ValueType: vti32), (ValueType: vti32), (ValueType: vti32), (ValueType: vti32));
    SEEK_PARAMS : array[0..3] of TWASMParam = (
        (ValueType: vti32), (ValueType: vti64), (ValueType: vti32), (ValueType: vti32));
    OPEN_PARAMS : array[0..8] of TWASMParam = (
        (ValueType: vti32), (ValueType: vti32), (ValueType: vti32),
        (ValueType: vti32), (ValueType: vti32), (ValueType: vti64),
        (ValueType: vti64), (ValueType: vti32), (ValueType: vti32));
    READDIR_PARAMS : array[0..4] of TWASMParam = (
        (ValueType: vti32), (ValueType: vti32), (ValueType: vti32),
        (ValueType: vti64), (ValueType: vti32));
    ONE_I32 : TWASMType = (_type: $60; ParamCount: 1; ParamTypes: @I32_PARAMS[0]; ReturnCount: 1; ReturnTypes: @RESULT_TYPE);
    TWO_I32 : TWASMType = (_type: $60; ParamCount: 2; ParamTypes: @I32_PARAMS[0]; ReturnCount: 1; ReturnTypes: @RESULT_TYPE);
    THREE_I32 : TWASMType = (_type: $60; ParamCount: 3; ParamTypes: @I32_PARAMS[0]; ReturnCount: 1; ReturnTypes: @RESULT_TYPE);
    FOUR_I32 : TWASMType = (_type: $60; ParamCount: 4; ParamTypes: @I32_PARAMS[0]; ReturnCount: 1; ReturnTypes: @RESULT_TYPE);
    SEEK_TYPE : TWASMType = (_type: $60; ParamCount: 4; ParamTypes: @SEEK_PARAMS[0]; ReturnCount: 1; ReturnTypes: @RESULT_TYPE);
    OPEN_TYPE : TWASMType = (_type: $60; ParamCount: 9; ParamTypes: @OPEN_PARAMS[0]; ReturnCount: 1; ReturnTypes: @RESULT_TYPE);
    READDIR_TYPE : TWASMType = (_type: $60; ParamCount: 5; ParamTypes: @READDIR_PARAMS[0]; ReturnCount: 1; ReturnTypes: @RESULT_TYPE);

procedure RegisterImports(shim : PProcessWASMShim);
var
    ctx : PWASMProcessContext;
begin
    ctx := shim^.WASMCtx;
    wasm_set_host_data(ctx, void(shim));
    wasm_register_host_func_checked(ctx, WASI_MODULE, 'path_open', @wasiPathOpen, @OPEN_TYPE);
    wasm_register_host_func_checked(ctx, WASI_MODULE, 'fd_read', @wasiRead, @FOUR_I32);
    wasm_register_host_func_checked(ctx, WASI_MODULE, 'fd_write', @wasiWrite, @FOUR_I32);
    wasm_register_host_func_checked(ctx, WASI_MODULE, 'fd_close', @wasiClose, @ONE_I32);
    wasm_register_host_func_checked(ctx, WASI_MODULE, 'fd_seek', @wasiSeek, @SEEK_TYPE);
    wasm_register_host_func_checked(ctx, WASI_MODULE, 'fd_tell', @wasiTell, @TWO_I32);
    wasm_register_host_func_checked(ctx, WASI_MODULE, 'fd_prestat_get', @wasiPrestat, @TWO_I32);
    wasm_register_host_func_checked(ctx, WASI_MODULE, 'fd_prestat_dir_name', @wasiPrestatName, @THREE_I32);
    wasm_register_host_func_checked(ctx, WASI_MODULE, 'fd_fdstat_get', @wasiFDStat, @TWO_I32);
    wasm_register_host_func_checked(ctx, WASI_MODULE, 'fd_filestat_get', @wasiFileStat, @TWO_I32);
    wasm_register_host_func_checked(ctx, WASI_MODULE, 'fd_readdir', @wasiReadDirectory, @READDIR_TYPE);
end;

function OpenHome(shim : PProcessWASMShim; executable : PChar) : TError;
var
    i      : uint32;
    handle : TFileHandle;
    status : TError;
begin
    status := ResolveHome(executable, shim^.HomePath);
    if status <> eNone then exit(status);
    handle := OpenHomeDirectory(shim^.HomePath, status);
    if handle = 0 then exit(status);

    shim^.GuestFDs := PWASIGuestFDs(kalloc(sizeof(TWASIGuestFDs)));
    shim^.IOBuffer := PUInt8(kalloc(IO_BUFFER_SIZE));
    memset(uint32(shim^.GuestFDs), 0, sizeof(TWASIGuestFDs));
    for i := 0 to 2 do shim^.GuestFDs^[i].FileType := WASI_FILETYPE_CHARACTER_DEVICE;
    shim^.GuestFDs^[0].Rights := RIGHT_READ;
    shim^.GuestFDs^[1].Rights := RIGHT_WRITE;
    shim^.GuestFDs^[2].Rights := RIGHT_WRITE;
    shim^.GuestFDs^[HOME_FD].Handle := handle;
    shim^.GuestFDs^[HOME_FD].Rights := HOME_RIGHTS;
    shim^.GuestFDs^[HOME_FD].FileType := WASI_FILETYPE_DIRECTORY;
    shim^.GuestFDs^[HOME_FD].IsPreopen := true;
    OpenHome := eNone;
end;

end.
