unit driver.storage.fs.service;

interface

const
    SETTINGS_INBOX = '/dev/service/cfgd/inbox';
    SETTINGS_POST = '/dev/service/cfgd/post';
    SETTINGS_MESSAGE_SIZE = 64;

implementation

uses
    driver.storage.vfs.types,
    boot.mgr,
    core.strings,
    driver.storage.types,
    driver.storage.vfs,
    io.syslog,
    memory.heap;

const
    QUEUE_LIMIT = 128;

type
    PMessage = ^TMessage;
    TMessage = record
        Next : PMessage;
        Length : uint32;
        Data : array[0..SETTINGS_MESSAGE_SIZE - 1] of Char;
    end;

var
    volume : TStorage_Volume;
    filesystem : TFilesystem;
    head, tail : PMessage;
    queued : uint32;
    readerOpen : Boolean;
    inboxToken, postToken : uint8;

function Lock : uint32;
var
    flags : uint32;
begin
    asm
        pushfd
        cli
        pop flags
    end;
    Lock := flags;
end;

procedure Unlock(flags : uint32);
begin
    asm
        push flags
        popfd
    end;
end;

function OpenMailbox(vol : PStorage_Volume; directory, name : PChar;
                     allowCreate : Boolean; var size : uint32) : Pointer;
var
    flags : uint32;
begin
    size := 0;
    if (directory <> nil) and (directory^ <> #0) and
       not stringEquals(directory, '/') then exit(nil);
    if stringEquals(name, 'inbox') then begin
        flags := Lock;
        if readerOpen then OpenMailbox := nil
        else begin
            readerOpen := true;
            size := SETTINGS_MESSAGE_SIZE;
            OpenMailbox := @inboxToken;
        end;
        Unlock(flags);
    end else if stringEquals(name, 'post') then
        OpenMailbox := @postToken
    else
        OpenMailbox := nil;
end;

procedure CloseMailbox(context : Pointer);
var
    flags : uint32;
    message : PMessage;
begin
    if context <> @inboxToken then exit;
    flags := Lock;
    readerOpen := false;
    while head <> nil do begin
        message := head;
        head := message^.Next;
        kfree(void(message));
    end;
    tail := nil;
    queued := 0;
    Unlock(flags);
end;

function QueryMailbox(vol : PStorage_Volume; directory : Boolean; context : Pointer;
                      scope : TChangeScope; var source : Pointer; var revision : uint64;
                      var readable : Boolean) : TError;
begin
    if directory or (context <> @inboxToken) or (scope <> csObject) then exit(eNotSupported);
    source := @inboxToken;
    revision := 0;
    readable := head <> nil;
    QueryMailbox := eNone;
end;

procedure ReadMailbox(vol : PStorage_Volume; directory, name : PChar;
                      offset : uint32; buffer : PUInt32; length : uint32;
                      context : Pointer; bytesRead : PUInt32;
                      callback : TIOCallback; callbackData : Pointer);
var
    flags, count, index : uint32;
    message : PMessage;
    error : TError;
begin
    count := 0;
    error := eNone;
    flags := Lock;
    if context <> @inboxToken then error := eWriteOnly
    else if (offset <> 0) or (buffer = nil) then error := eInvalidArgument
    else if head <> nil then begin
        message := head;
        if length < message^.Length then error := eInvalidArgument
        else begin
            count := message^.Length;
            for index := 0 to count - 1 do PChar(buffer)[index] := message^.Data[index];
            head := message^.Next;
            if head = nil then tail := nil;
            dec(queued);
            kfree(void(message));
        end;
    end;
    Unlock(flags);
    if bytesRead <> nil then bytesRead^ := count;
    if callback <> nil then callback(error, callbackData);
end;

procedure WriteMailbox(vol : PStorage_Volume; directory, name : PChar;
                       offset : uint32; buffer : PUInt32; length : uint32;
                       context : Pointer; bytesWritten : PUInt32;
                       callback : TIOCallback; callbackData : Pointer);
var
    flags, index : uint32;
    message : PMessage;
    error : TError;
begin
    flags := Lock;
    if context <> @postToken then error := eReadOnly
    else if (offset <> 0) or (buffer = nil) or (length = 0) or
            (length > SETTINGS_MESSAGE_SIZE) then error := eInvalidArgument
    else if not readerOpen then error := eDeviceNotReady
    else if queued >= QUEUE_LIMIT then error := eQueueFull
    else begin
        message := PMessage(kalloc(SizeOf(TMessage)));
        if message = nil then error := eOutOfMemory
        else begin
            message^.Next := nil;
            message^.Length := length;
            for index := 0 to length - 1 do message^.Data[index] := PChar(buffer)[index];
            if tail = nil then head := message else tail^.Next := message;
            tail := message;
            inc(queued);
            NotifyChange(@inboxToken);
            error := eNone;
        end;
    end;
    Unlock(flags);
    if bytesWritten <> nil then begin
        bytesWritten^ := 0;
        if error = eNone then bytesWritten^ := length;
    end;
    if callback <> nil then callback(error, callbackData);
end;

procedure Init;
begin
    filesystem.sName := 'service';
    filesystem.openFileModeCallback := @OpenMailbox;
    filesystem.closeFileCallback := @CloseMailbox;
    filesystem.queryChangeCallback := @QueryMailbox;
    filesystem.readOffsetAsyncCallback := @ReadMailbox;
    filesystem.writeOffsetAsyncCallback := @WriteMailbox;
    volume.filesystem := @filesystem;
    volume.lifecycleFlags := STORAGE_VOLUME_FLAG_DEVICELESS;
    if mountVolume('/dev/service/cfgd', @volume) <> pvRegistered then
        io.syslog.logln('service', 'Could not mount the Settings mailbox.');
end;

initialization
    boot.mgr.registerBoot('driver.storage.fs.service', @Init, 'Mount Service Mailboxes',
                          'driver.storage.vfs');

end.
