unit app.wasm.home;

interface

uses
    driver.storage.types,
    driver.storage.vfs;

function ResolveHome(executable : PChar; var home : PChar) : TError;
function OpenHomeDirectory(path : PChar; var status : TError) : TFileHandle;

implementation

uses
    core.strings,
    driver.storage.fdtable,
    memory.heap,
    proc.mgr;

const
    HOME_ROOT_KEY = '/cfg/wasuro/defaults/root.txt';
    APP_RECORDS = '/cfg/wasuro/apps/';
    MAX_EXECUTABLE_PATH = 112;
    MAX_APP_LABEL = 16;
    MAX_HOME_PATH = 1023;
    HEX_DIGITS = '0123456789abcdef';

function makeAppID(executable : PChar) : PChar;
var
    length : uint32;
    start  : uint32;
    labelSize : uint32;
    i      : uint32;
    ch     : char;
    id     : PChar;
begin
    length := stringSize(executable);
    if (length = 0) or (length > MAX_EXECUTABLE_PATH) then exit(nil);
    if executable[0] <> '/' then exit(nil);
    start := length;
    while (start > 0) and (executable[start - 1] <> '/') do dec(start);
    labelSize := length - start;
    if labelSize = 0 then exit(nil);
    if labelSize > MAX_APP_LABEL then labelSize := MAX_APP_LABEL;
    id := stringNew(labelSize + 1 + length * 2);
    for i := 0 to labelSize - 1 do begin
        ch := executable[start + i];
        if not (ch in ['a'..'z', 'A'..'Z', '0'..'9', '-', '_']) then ch := '_';
        id[i] := ch;
    end;
    id[labelSize] := '-';
    for i := 0 to length - 1 do begin
        id[labelSize + 1 + i * 2] := HEX_DIGITS[(ord(executable[i]) shr 4) + 1];
        id[labelSize + 2 + i * 2] := HEX_DIGITS[(ord(executable[i]) and $F) + 1];
    end;
    makeAppID := id;
end;

function OpenHomeDirectory(path : PChar; var status : TError) : TFileHandle;
var
    handle : TFileHandle;
    fd     : PFileDescriptor;
begin
    status := eNotSupported;
    if not stringStartsWith(path, '/disk/') then exit(0);
    handle := OpenDirectory(path, @status);
    if handle = 0 then exit(0);
    fd := fd_get(PFDTable(CurrentProcess^.FDTable), handle);
    { Ext2 stops at symbolic links during volume-relative lookup. }
    if (fd = nil) or (fd^.Volume = nil) or (fd^.Volume^.device = nil) or
       (fd^.Volume^.filesystem = nil) or
       not stringEquals(fd^.Volume^.filesystem^.sName, 'EXT2') then begin
        CloseFile(handle);
        status := eNotSupported;
        exit(0);
    end;
    OpenHomeDirectory := handle;
end;

function readText(path : PChar; var value : PChar) : TError;
var
    fileHandle : TFileHandle;
    length     : uint32;
    status     : TError;
begin
    value := nil;
    fileHandle := OpenFile(path, omRead, @status);
    if fileHandle = 0 then exit(status);
    length := FileSizeFromHandle(fileHandle);
    if (length = 0) or (length > MAX_HOME_PATH) then
        status := eInvalidPath
    else begin
        value := stringNew(length);
        if ReadFile(fileHandle, 0, PUInt8(value), length) <> length then
            status := eUnknown
        else if stringSize(value) <> length then
            status := eInvalidPath;
    end;
    CloseFile(fileHandle);
    if (status <> eNone) and (value <> nil) then begin
        kfree(void(value));
        value := nil;
    end;
    readText := status;
end;

function ensureDirectory(path : PChar) : TError;
var
    status : TError;
begin
    status := CreateDirectory(path, nil);
    if (status = eAlreadyExists) or (status = eDirectoryAlreadyExists) then
        if PathValid(path) = pvDirectory then status := eNone;
    ensureDirectory := status;
end;

function createText(path, value : PChar) : TError;
var
    fileHandle : TFileHandle;
    length     : uint32;
    existing   : PChar;
    status     : TError;
begin
    status := readText(path, existing);
    if status = eNone then begin
        if not stringEquals(existing, value) then status := eAlreadyExists;
        kfree(void(existing));
        exit(status);
    end;
    if status <> eFileDoesNotExist then exit(status);
    fileHandle := OpenFile(path, omCreate, @status);
    if fileHandle = 0 then exit(status);
    length := stringSize(value);
    WriteFile(fileHandle, 0, PUInt8(value), length);
    CloseFile(fileHandle);

    { A concurrent launch may have created this key first. }
    status := readText(path, existing);
    if status = eNone then begin
        if not stringEquals(existing, value) then status := eAlreadyExists;
        kfree(void(existing));
    end;
    createText := status;
end;

function provision(executable, appID, recordPath, homeKey : PChar; var home : PChar) : TError;
var
    root       : PChar;
    prefix     : PChar;
    pathKey    : PChar;
    status     : TError;
    handle     : TFileHandle;
begin
    status := readText(HOME_ROOT_KEY, root);
    if status <> eNone then exit(status);
    handle := OpenHomeDirectory(root, status);
    if handle = 0 then begin
        kfree(void(root));
        exit(status);
    end;
    prefix := stringConcat(root, '/');
    kfree(void(root));
    home := stringConcat(prefix, appID);
    kfree(void(prefix));
    status := ensureDirectory(home);
    CloseFile(handle);
    if status <> eNone then exit(status);

    status := ensureDirectory('/cfg/wasuro/apps');
    if status <> eNone then exit(status);
    status := ensureDirectory(recordPath);
    if status <> eNone then exit(status);

    pathKey := stringConcat(recordPath, '/executable.txt');
    status := createText(pathKey, executable);
    kfree(void(pathKey));
    if status = eNone then status := createText(homeKey, home);
    provision := status;
end;

function ResolveHome(executable : PChar; var home : PChar) : TError;
var
    appID      : PChar;
    recordPath : PChar;
    homeKey    : PChar;
    pathKey    : PChar;
    savedPath  : PChar;
    status     : TError;
begin
    home := nil;
    appID := makeAppID(executable);
    if appID = nil then exit(eInvalidPath);
    recordPath := stringConcat(APP_RECORDS, appID);
    homeKey := stringConcat(recordPath, '/home.txt');
    status := readText(homeKey, home);
    if (status = eFileDoesNotExist) or (status = eDirectoryDoesNotExist) then
        status := provision(executable, appID, recordPath, homeKey, home);
    if status = eNone then begin
        pathKey := stringConcat(recordPath, '/executable.txt');
        status := readText(pathKey, savedPath);
        kfree(void(pathKey));
        if status = eNone then begin
            if not stringEquals(savedPath, executable) then status := ePermissionDenied;
            kfree(void(savedPath));
        end;
    end;
    if (status = eNone) and ((home[0] <> '/') or (PathValid(home) <> pvDirectory)) then
        status := eInvalidPath;
    if (status <> eNone) and (home <> nil) then begin
        kfree(void(home));
        home := nil;
    end;
    kfree(void(homeKey));
    kfree(void(recordPath));
    kfree(void(appID));
    ResolveHome := status;
end;

end.
