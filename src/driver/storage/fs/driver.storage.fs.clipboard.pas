unit driver.storage.fs.clipboard;

interface

const
    CLIPBOARD_CAPACITY = 65536;

implementation

uses
    boot.mgr,
    core.util,
    memory.heap,
    driver.storage.types,
    driver.storage.vfs,
    io.syslog;

var
    contents : PUInt8;
    size     : uint32;

function ReadClipboard(devData : Pointer; offset : uint32; buffer : PUInt8; length : uint32) : uint32;
var
    flags : uint32;

begin
    ReadClipboard := 0;
    asm pushfd; cli; pop flags end;
    if offset < size then begin
        if length > size - offset then length := size - offset;
        memcpy(uint32(contents) + offset, uint32(buffer), length);
        ReadClipboard := length;
    end;
    asm push flags; popfd end;
end;

function WriteClipboard(devData : Pointer; offset : uint32; buffer : PUInt8; length : uint32) : uint32;
var
    replacement : PUInt8;
    previous    : PUInt8;
    flags       : uint32;

begin
    WriteClipboard := 0;
    if (offset <> 0) or (length > CLIPBOARD_CAPACITY) then exit;
    replacement := nil;
    if length > 0 then begin
        replacement := PUInt8(kalloc(length));
        if replacement = nil then exit;
        memcpy(uint32(buffer), uint32(replacement), length);
    end;
    asm pushfd; cli; pop flags end;
    previous := contents;
    contents := replacement;
    size := length;
    asm push flags; popfd end;
    if previous <> nil then kfree(void(previous));
    WriteClipboard := length;
end;

function ClipboardSize(devData : Pointer) : uint32;
begin
    ClipboardSize := size;
end;

procedure Init;
var
    ops : TVFSDeviceOps;

begin
    contents := nil;
    size := 0;
    ops.Read := @ReadClipboard;
    ops.Write := @WriteClipboard;
    ops.Size := @ClipboardSize;
    if RegisterDevice('/dev/clipboard', @ops, nil) <> eNone then
        io.syslog.logln('clipboard', 'Could not register /dev/clipboard');
end;

initialization
    boot.mgr.registerBoot('driver.storage.fs.clipboard', @Init, 'Register Clipboard', 'driver.storage.vfs');

end.
