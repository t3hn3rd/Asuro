unit core.vfs.api;

interface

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

    TVFSDirectoryEntry = record
        NameLength   : uint32;
        Kind         : uint32;
        Size         : uint64;
        NextPosition : uint64;
        Flags        : uint32;
        Reserved     : uint32;
    end;

const
    VFS_INVALID_HANDLE = 0;

    VFS_ACCESS_READ = 1;
    VFS_ACCESS_WRITE = 2;
    VFS_ACCESS_READ_WRITE = 3;
    VFS_ACCESS_READ_INFO = 4;
    VFS_ACCESS_WRITE_INFO = 8;
    VFS_ACCESS_DELETE = 16;
    VFS_ACCESS_RENAME = 32;

    VFS_OPEN_DEFAULT = 0;
    VFS_OPEN_NO_FOLLOW = 1;
    VFS_OPEN_DIRECTORY = 2;
    VFS_OPEN_APPEND = 4;
    VFS_OPEN_NONBLOCKING = 8;
    VFS_OPEN_RESTRICTED = 16;

    VFS_RENAME_DEFAULT = 0;
    VFS_RENAME_REPLACE = 1;

    VFS_MAX_WATCHES = 16;
    VFS_WAIT_INFINITE = High(uint64);
    VFS_MAX_PATH_LENGTH = 4096;
    VFS_DIRECTORY_SIZE_KNOWN = 1;

function Open(base : TVFSHandle; path : PChar; access : TVFSAccess; options : TVFSOpenOptions; disposition : TVFSOpenDisposition; var handle : TVFSHandle) : TVFSResult;
function Create(base : TVFSHandle; path : PChar; kind : TVFSObjectKind; access : TVFSAccess; options : TVFSOpenOptions; disposition : TVFSOpenDisposition; var handle : TVFSHandle) : TVFSResult;
function Duplicate(handle : TVFSHandle; var duplicateHandle : TVFSHandle) : TVFSResult;
function Close(handle : TVFSHandle) : TVFSResult;
function Read(handle : TVFSHandle; buffer : Pointer; length : uint32; var transferred : uint32) : TVFSResult;
function Write(handle : TVFSHandle; buffer : Pointer; length : uint32; var transferred : uint32) : TVFSResult;
function Seek(handle : TVFSHandle; offset : sint64; origin : TVFSSeekOrigin; var position : uint64) : TVFSResult;
function Tell(handle : TVFSHandle; var position : uint64) : TVFSResult;
function ReadAt(handle : TVFSHandle; position : uint64; buffer : Pointer; length : uint32; var transferred : uint32) : TVFSResult;
function WriteAt(handle : TVFSHandle; position : uint64; buffer : Pointer; length : uint32; var transferred : uint32) : TVFSResult;
function Clear(handle : TVFSHandle) : TVFSResult;
function SetSize(handle : TVFSHandle; size : uint64) : TVFSResult;
function Flush(handle : TVFSHandle) : TVFSResult;
function GetInfo(handle : TVFSHandle; key : PChar; buffer : Pointer; capacity : uint32; var length : uint32) : TVFSResult;
function SetInfo(handle : TVFSHandle; key : PChar; data : Pointer; length : uint32) : TVFSResult;
function Delete(handle : TVFSHandle) : TVFSResult;
function Rename(handle : TVFSHandle; base : TVFSHandle; path : PChar; options : TVFSRenameOptions) : TVFSResult;
function GetChangeRevision(handle : TVFSHandle; scope : TVFSChangeScope; var revision : uint64) : TVFSResult;
function AwaitChange(handle : TVFSHandle; scope : TVFSChangeScope; var revision : uint64; timeoutMilliseconds : uint64) : TVFSResult;
function AwaitChanges(watches : PVFSChangeWatch; count : uint32; timeoutMilliseconds : uint64; var selected : sint32) : TVFSResult;

implementation

uses
    core.strings,
    driver.storage.types,
    driver.storage.vfs;

function MapError(error : TError) : TVFSResult;
begin
    case error of
        eNone: MapError := vrSuccess;
        eUnknown: MapError := vrUnknown;
        eNotSupported, eUnsupportedFilesystem: MapError := vrNotSupported;
        eOutOfMemory: MapError := vrOutOfMemory;
        eInvalidArgument: MapError := vrInvalidArgument;
        eFileInUse: MapError := vrInUse;
        eFileDoesNotExist, eDirectoryDoesNotExist, eDeviceNotFound, eVolumeNotFound: MapError := vrNotFound;
        eInvalidFileName, eInvalidFileExtension: MapError := vrInvalidName;
        eFilenameTooLong: MapError := vrNameTooLong;
        eAlreadyExists, eDirectoryAlreadyExists, eAlreadyMounted: MapError := vrAlreadyExists;
        eDirectoryNotEmpty: MapError := vrDirectoryNotEmpty;
        eNotADirectory: MapError := vrNotDirectory;
        eWriteOnly, ePermissionDenied: MapError := vrAccessDenied;
        eReadOnly: MapError := vrReadOnly;
        eInvalidPath: MapError := vrInvalidPath;
        eTooManyOpenFiles: MapError := vrHandleLimit;
        eInvalidHandle: MapError := vrInvalidHandle;
        eDiskFull, eDirectoryFull: MapError := vrNoSpace;
        eIOTimeout: MapError := vrTimeout;
        eIOCancelled: MapError := vrCancelled;
        eDeviceNotReady, eFileNotLoaded: MapError := vrNotReady;
        eDeviceRemoved: MapError := vrDeviceRemoved;
        eQueueFull, eNoFreeSlot, eWouldBlock: MapError := vrWouldBlock;
        eEndOfData: MapError := vrEndOfData;
        eTransferUnknown: MapError := vrTransferUnknown;
        eOutOfRange: MapError := vrRange;
        eBufferTooSmall: MapError := vrBufferTooSmall;
        else MapError := vrIoError;
    end;
end;

function ValidInputString(value : PChar) : Boolean;
var
    index : uint32;

begin
    ValidInputString := false;
    if value = nil then exit;
    for index := 0 to VFS_MAX_PATH_LENGTH do begin
        if value[index] = #0 then exit(index <> 0);
    end;
end;

function Open(base : TVFSHandle; path : PChar; access : TVFSAccess; options : TVFSOpenOptions; disposition : TVFSOpenDisposition; var handle : TVFSHandle) : TVFSResult;
begin
    handle := VFS_INVALID_HANDLE;
    if not ValidInputString(path) then exit(vrInvalidPath);
    Open := MapError(driver.storage.vfs.OpenObject(base, path, access, options, Ord(disposition), handle));
end;

function Create(base : TVFSHandle; path : PChar; kind : TVFSObjectKind; access : TVFSAccess; options : TVFSOpenOptions; disposition : TVFSOpenDisposition; var handle : TVFSHandle) : TVFSResult;
begin
    handle := VFS_INVALID_HANDLE;
    if not ValidInputString(path) then exit(vrInvalidPath);
    Create := MapError(driver.storage.vfs.CreateObject(base, path, Ord(kind), access, options, Ord(disposition), handle));
end;

function Duplicate(handle : TVFSHandle; var duplicateHandle : TVFSHandle) : TVFSResult;
begin
    Duplicate := MapError(driver.storage.vfs.DuplicateFile(handle, duplicateHandle));
end;

function Close(handle : TVFSHandle) : TVFSResult;
begin
    Close := MapError(driver.storage.vfs.CloseFile(handle));
end;

function Read(handle : TVFSHandle; buffer : Pointer; length : uint32; var transferred : uint32) : TVFSResult;
begin
    Read := MapError(driver.storage.vfs.ReadFileCurrent(handle, PUInt8(buffer), length, transferred));
end;

function Write(handle : TVFSHandle; buffer : Pointer; length : uint32; var transferred : uint32) : TVFSResult;
begin
    Write := MapError(driver.storage.vfs.WriteFileCurrent(handle, PUInt8(buffer), length, transferred));
end;

function Seek(handle : TVFSHandle; offset : sint64; origin : TVFSSeekOrigin; var position : uint64) : TVFSResult;
begin
    Seek := MapError(driver.storage.vfs.SeekFile(handle, offset, Ord(origin), position));
end;

function Tell(handle : TVFSHandle; var position : uint64) : TVFSResult;
begin
    Tell := MapError(driver.storage.vfs.TellFile(handle, position));
end;

function ValidateTransfer(handle : TVFSHandle; position : uint64; buffer : Pointer; length : uint32) : TVFSResult;
begin
    if handle = VFS_INVALID_HANDLE then exit(vrInvalidHandle);
    if (buffer = nil) and (length <> 0) then exit(vrInvalidArgument);
    if (position > High(uint32)) or (uint64(length) + position > High(uint32)) then exit(vrRange);
    ValidateTransfer := vrSuccess;
end;

function ReadAt(handle : TVFSHandle; position : uint64; buffer : Pointer; length : uint32; var transferred : uint32) : TVFSResult;
var
    status : TVFSResult;

begin
    transferred := 0;
    status := ValidateTransfer(handle, position, buffer, length);
    if status <> vrSuccess then exit(status);
    ReadAt := MapError(driver.storage.vfs.ReadFileEx(handle, uint32(position), PUInt8(buffer), length, transferred));
end;

function WriteAt(handle : TVFSHandle; position : uint64; buffer : Pointer; length : uint32; var transferred : uint32) : TVFSResult;
var
    status : TVFSResult;

begin
    transferred := 0;
    status := ValidateTransfer(handle, position, buffer, length);
    if status <> vrSuccess then exit(status);
    WriteAt := MapError(driver.storage.vfs.WriteFileEx(handle, uint32(position), PUInt8(buffer), length, transferred));
end;

function Clear(handle : TVFSHandle) : TVFSResult;
begin
    Clear := MapError(driver.storage.vfs.ClearFile(handle));
end;

function SetSize(handle : TVFSHandle; size : uint64) : TVFSResult;
begin
    SetSize := MapError(driver.storage.vfs.SetFileSize(handle, size));
end;

function Flush(handle : TVFSHandle) : TVFSResult;
begin
    Flush := MapError(driver.storage.vfs.FlushFile(handle));
end;

function GetInfo(handle : TVFSHandle; key : PChar; buffer : Pointer; capacity : uint32; var length : uint32) : TVFSResult;
var
    value  : uint32;
    status : TError;

begin
    length := 0;
    if handle = VFS_INVALID_HANDLE then exit(vrInvalidHandle);
    if not ValidInputString(key) then exit(vrInvalidArgument);
    if (buffer = nil) and (capacity <> 0) then exit(vrInvalidArgument);
    if stringEquals(key, 'Target') then exit(MapError(driver.storage.vfs.GetLinkTarget(handle, buffer, capacity, length)));
    if stringEquals(key, 'Size') then begin
        status := driver.storage.vfs.GetFileSizeEx(handle, value);
        if status = eNone then length := SizeOf(uint64);
    end else if stringEquals(key, 'Type') then begin
        status := driver.storage.vfs.GetObjectKind(handle, value);
        if status = eNone then length := SizeOf(uint32);
    end else exit(vrNotSupported);
    if status <> eNone then exit(MapError(status));
    if (buffer = nil) and (capacity = 0) then exit(vrSuccess);
    if capacity < length then exit(vrBufferTooSmall);
    if length = SizeOf(uint64) then PUInt64(buffer)^ := uint64(value)
    else PUInt32(buffer)^ := value;
    GetInfo := vrSuccess;
end;

function SetInfo(handle : TVFSHandle; key : PChar; data : Pointer; length : uint32) : TVFSResult;
begin
    if handle = VFS_INVALID_HANDLE then exit(vrInvalidHandle);
    if not ValidInputString(key) then exit(vrInvalidArgument);
    if (data = nil) and (length <> 0) then exit(vrInvalidArgument);
    if stringEquals(key, 'Target') then exit(MapError(driver.storage.vfs.SetLinkTarget(handle, data, length)));
    SetInfo := vrNotSupported;
end;

function Delete(handle : TVFSHandle) : TVFSResult;
begin
    Delete := MapError(driver.storage.vfs.DeleteObject(handle));
end;

function Rename(handle : TVFSHandle; base : TVFSHandle; path : PChar; options : TVFSRenameOptions) : TVFSResult;
begin
    if not ValidInputString(path) then exit(vrInvalidPath);
    Rename := MapError(driver.storage.vfs.RenameObject(handle, base, path, options));
end;

function MapScope(scope : TVFSChangeScope; var driverScope : TChangeScope) : Boolean;
begin
    MapScope := true;
    case scope of
        vcsObject: driverScope := csObject;
        vcsChildren: driverScope := csChildren;
        vcsSubtree: driverScope := csSubtree;
        else MapScope := false;
    end;
end;

function MapDeadline(timeoutMilliseconds : uint64; var deadline : uint64) : TVFSResult;
begin
    deadline := 0;
    if timeoutMilliseconds = VFS_WAIT_INFINITE then exit(vrSuccess);
    if timeoutMilliseconds > High(uint32) then exit(vrRange);
    deadline := driver.storage.vfs.ChangeDeadlineAfter(uint32(timeoutMilliseconds));
    { A zero internal deadline means an infinite wait, even for a zero timeout. }
    if deadline = 0 then exit(vrNotSupported);
    MapDeadline := vrSuccess;
end;

function GetChangeRevision(handle : TVFSHandle; scope : TVFSChangeScope; var revision : uint64) : TVFSResult;
var
    driverScope : TChangeScope;

begin
    if not MapScope(scope, driverScope) then exit(vrInvalidArgument);
    GetChangeRevision := MapError(driver.storage.vfs.GetChangeRevision(handle, driverScope, revision));
end;

function AwaitChange(handle : TVFSHandle; scope : TVFSChangeScope; var revision : uint64; timeoutMilliseconds : uint64) : TVFSResult;
var
    driverScope : TChangeScope;
    deadline    : uint64;
    status      : TVFSResult;

begin
    if not MapScope(scope, driverScope) then exit(vrInvalidArgument);
    status := MapDeadline(timeoutMilliseconds, deadline);
    if status <> vrSuccess then exit(status);
    AwaitChange := MapError(driver.storage.vfs.AwaitChange(handle, driverScope, revision, deadline));
end;

function AwaitChanges(watches : PVFSChangeWatch; count : uint32; timeoutMilliseconds : uint64; var selected : sint32) : TVFSResult;
var
    driverWatches : array[0..VFS_MAX_WATCHES - 1] of TChangeWatch;
    watch         : PVFSChangeWatch;
    index         : uint32;
    deadline      : uint64;
    status        : TVFSResult;

begin
    selected := -1;
    if (watches = nil) or (count = 0) or (count > VFS_MAX_WATCHES) then exit(vrInvalidArgument);
    if uint32(watches) > High(uint32) - (count * SizeOf(TVFSChangeWatch) - 1) then exit(vrInvalidArgument);
    for index := 0 to count - 1 do begin
        watch := PVFSChangeWatch(uint32(watches) + index * SizeOf(TVFSChangeWatch));
        driverWatches[index].Handle := watch^.Handle;
        driverWatches[index].Revision := watch^.Revision;
        if not MapScope(watch^.Scope, driverWatches[index].Scope) then begin
            selected := sint32(index);
            exit(vrInvalidArgument);
        end;
    end;
    status := MapDeadline(timeoutMilliseconds, deadline);
    if status <> vrSuccess then exit(status);
    status := MapError(driver.storage.vfs.AwaitChanges(Slice(driverWatches, count), deadline, selected));
    if (status = vrSuccess) and (selected >= 0) and (uint32(selected) < count) then begin
        watch := PVFSChangeWatch(uint32(watches) + uint32(selected) * SizeOf(TVFSChangeWatch));
        watch^.Revision := driverWatches[selected].Revision;
    end;
    AwaitChanges := status;
end;

end.
