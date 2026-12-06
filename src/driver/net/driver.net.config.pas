unit driver.net.config;

interface

uses
    driver.storage.vfs.types,
    driver.storage.vfs;

type
    TAdapterPath = array[0..84] of Char;

function ReadNetworkValue(path : PChar; buffer : PUInt8; capacity : uint32) : uint32;
function ReadNetworkNumber(path : PChar; width : uint32; var value : uint32) : Boolean;
function ReadAdapterPath(var path : TAdapterPath) : Boolean;
function OpenAdapterFile(const adapter : TAdapterPath; name : PChar; mode : TOpenMode) : TFileHandle;
function OpenSelectedAdapterFile(name : PChar; mode : TOpenMode) : TFileHandle;

implementation

uses
    core.strings,
    memory.heap;

function ReadNetworkValue(path : PChar; buffer : PUInt8; capacity : uint32) : uint32;
var
    handle : TFileHandle;
begin
    handle := OpenFile(path, omRead, nil);
    if handle = 0 then exit(0);
    ReadNetworkValue := ReadFile(handle, 0, buffer, capacity);
    CloseFile(handle);
end;

function ReadNetworkNumber(path : PChar; width : uint32; var value : uint32) : Boolean;
var
    bytes : array[0..4] of uint8;
    index : uint32;
begin
    if (width = 0) or (width > 4) then exit(false);
    if ReadNetworkValue(path, @bytes[0], SizeOf(bytes)) <> width then exit(false);
    value := 0;
    for index := 0 to width - 1 do value := value or (uint32(bytes[index]) shl (8 * index));
    ReadNetworkNumber := true;
end;

function ReadAdapterPath(var path : TAdapterPath) : Boolean;
const
    PREFIX = '/dev/net/interface/';
var
    length, index, base : uint32;
begin
    ReadAdapterPath := false;
    length := ReadNetworkValue('/cfg/asuro/net/interface.txt', PUInt8(@path[0]), SizeOf(path));
    base := stringSize(PREFIX);
    if (length <= base + 1) or (length >= SizeOf(path)) or (path[length - 1] <> '/') then exit;
    for index := 0 to base - 1 do
        if path[index] <> PREFIX[index + 1] then exit;
    for index := base to length - 2 do
        if not (path[index] in ['a'..'z', '0'..'9', '-']) then exit;
    path[length] := #0;
    ReadAdapterPath := true;
end;

function OpenAdapterFile(const adapter : TAdapterPath; name : PChar; mode : TOpenMode) : TFileHandle;
var
    path : PChar;
begin
    if adapter[0] = #0 then exit(0);
    path := stringConcat(@adapter[0], name);
    if path = nil then exit(0);
    OpenAdapterFile := OpenFile(path, mode, nil);
    kfree(void(path));
end;

function OpenSelectedAdapterFile(name : PChar; mode : TOpenMode) : TFileHandle;
var
    adapter : TAdapterPath;
begin
    if not ReadAdapterPath(adapter) then exit(0);
    OpenSelectedAdapterFile := OpenAdapterFile(adapter, name, mode);
end;

end.
