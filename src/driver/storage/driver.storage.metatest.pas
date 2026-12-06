unit driver.storage.metatest;

interface
procedure TestWatchVolume;
procedure UnitTest;
procedure init;

implementation
uses driver.storage.vfs.types, driver.storage.vfs, driver.storage.fs.mgr, proc.mgr, boot.mgr, io.stdio, io.syslog, memory.heap, core.util, core.ds.cfifo,
     core.ds.lists, arch.x86.util,
     driver.storage.types, driver.storage.mgr, driver.storage.vol.mbr,
     driver.storage.vol.mgr, driver.storage.fs.fat32.types,
     driver.storage.fs.ext2.core, driver.storage.fs.ext2.format,
     driver.storage.fs.fat32.core, driver.storage.fs.fat32.transfer, driver.storage.fs.fat32.vol, driver.storage.fs.fat32.labels, core.strings, test.harness;

type
    PQueuedCreate = ^TQueuedCreate;
    TQueuedCreate = record
        Volume : PStorage_Volume;
        Handles : array[0..2] of pointer;
        Created, Buffer, Count : uint32;
        Order : array[0..2] of uint32;
        Errors : array[0..2] of TError;
        ReturnedPending : boolean;
    end;
    TCreateResult = record
        Fixture : PQueuedCreate;
        Index : uint32;
    end;
    PCreateResult = ^TCreateResult;
    PMock = ^TMock;
    TMock = record
        Data : puint8;
        DuringWrite : PCreateResult;
        Writes, FailWrite, Callbacks, Depth, MaxDepth : uint32;
        MaxReadSectors, FailReadLBA : uint32;
        Error : TError;
        OutOfBounds, FailRead : boolean;
    end;

procedure recordCreate(error : TError; data : pointer);
var result : PCreateResult;
    fixture : PQueuedCreate;
begin
    result := PCreateResult(data);
    fixture := result^.Fixture;
    if fixture^.Count < 3 then fixture^.Order[fixture^.Count] := result^.Index;
    inc(fixture^.Count);
    fixture^.Errors[result^.Index] := error;
end;

procedure overlapCreates(results : PCreateResult);
var fixture : PQueuedCreate;
    i : uint32;
begin
    fixture := results^.Fixture;
    for i := 1 to 2 do
        FAT32WriteFileAtOffsetAsync(fixture^.Volume, '', '', 0, @fixture^.Buffer, 0,
            fixture^.Handles[i], nil, @recordCreate, @results[i]);
    fixture^.ReturnedPending := fixture^.Count = 0;
end;

procedure dispatch(device : PStorage_Device; request : PIORequest);
var m : PMock; offset, size : uint32;
    results : PCreateResult;
begin
    m := PMock(device^.controllerId0);
    if (request^.LBA >= device^.maxSectorCount) or
       (request^.SectorCount > device^.maxSectorCount-request^.LBA) then begin
        m^.OutOfBounds := true; complete_io(request, false, eInvalidArgument); exit;
    end;
    if request^.RequestType <> ioWrite then
        if request^.SectorCount > m^.MaxReadSectors then m^.MaxReadSectors := request^.SectorCount;
    if (request^.RequestType <> ioWrite) and (m^.FailRead or
       ((m^.FailReadLBA <> 0) and (request^.LBA = m^.FailReadLBA))) then begin
        Inc(m^.Depth); if m^.Depth > m^.MaxDepth then m^.MaxDepth := m^.Depth;
        complete_io(request,false,eIOError); Dec(m^.Depth); exit;
    end;
    offset := request^.LBA*512; size := request^.SectorCount*512;
    if request^.RequestType = ioWrite then begin
        if m^.DuringWrite <> nil then begin
            results := m^.DuringWrite;
            m^.DuringWrite := nil;
            overlapCreates(results);
        end;
        Inc(m^.Writes);
        if m^.Writes = m^.FailWrite then begin complete_io(request, false, eIOError); exit; end;
        memcpy(uint32(request^.Buffer), uint32(m^.Data)+offset, size);
    end else memcpy(uint32(m^.Data)+offset, uint32(request^.Buffer), size);
    request^.ByteCount := size;
    complete_io(request, true, eNone);
end;

procedure completion(error : TError; data : pointer);
var m : PMock;
begin m := PMock(data); Inc(m^.Callbacks); m^.Error := error; end;

procedure countCreation(data : pointer);
begin
    inc(puint32(data)^);
end;

type
    PWatchProbe = ^TWatchProbe;
    TWatchProbe = record
        Count, Unexpected : uint32;
        Event : TVFSWatchEvent;
        Path, Previous : pchar;
    end;

procedure ObserveWatch(event : TVFSWatchEvent; path, previous : pchar; data : pointer);
var probe : PWatchProbe;
begin
    probe := PWatchProbe(data);
    if (event <> probe^.Event) or not stringEquals(path, probe^.Path) or
       ((previous = nil) <> (probe^.Previous = nil)) then inc(probe^.Unexpected)
    else if previous <> nil then
        if not stringEquals(previous, probe^.Previous) then inc(probe^.Unexpected);
    inc(probe^.Count);
end;

procedure ExpectEvent(var probe : TWatchProbe; event : TVFSWatchEvent; path, previous : pchar);
begin
    probe.Event := event;
    probe.Path := path;
    probe.Previous := previous;
end;

function Received(var probe : TWatchProbe; count : uint32) : boolean;
var i : uint32;
begin
    for i := 1 to 256 do begin
        if puint32(@probe.Count)^ >= count then break;
        proc_yield;
    end;
    Received := (probe.Count = count) and (probe.Unexpected = 0);
end;

procedure TestMountedWatches(volume : PStorage_Volume; context : PTestContext);
const base = '/watch_ext2';
var child, tree, parent : TWatchProbe;
    direct, subtree, ancestor, replacement : TWatchHandle;
    handle : TFileHandle;
    status : TError;
begin
    memset(uint32(@child),0,sizeof(child));
    memset(uint32(@tree),0,sizeof(tree));
    memset(uint32(@parent),0,sizeof(parent));
    mountVolume(base, volume);
    CreateDirectory(base+'/a', nil);
    CreateDirectory(base+'/a/w', nil);
    direct := WatchDirectory(base+'/a/w', @ObserveWatch, @child);
    subtree := WatchDirectory(base+'/a/w', @ObserveWatch, @tree, csSubtree);
    ancestor := WatchDirectory(base, @ObserveWatch, @parent, csSubtree);
    test.harness.Assert(context, (direct <> 0) and (subtree <> 0) and (ancestor <> 0),
        'ext2 registers child and subtree watches on real directories');
    ExpectEvent(parent,weRenamed,base+'/a/new',base+'/a/w');
    status := RenameItem(base+'/a/w','new',nil);
    test.harness.Assert(context,(status=eNone) and Received(parent,1),'directory rename delivers both filesystem paths once');
    ExpectEvent(child,weCreated,base+'/a/new/deep',nil);
    ExpectEvent(tree,weCreated,base+'/a/new/deep',nil);
    ExpectEvent(parent,weCreated,base+'/a/new/deep',nil);
    status := CreateDirectory(base+'/a/new/deep',nil);
    test.harness.Assert(context,(status=eNone) and Received(child,1) and Received(tree,1) and Received(parent,2),
        'both watches follow the renamed directory');
    ExpectEvent(parent,weRenamed,base+'/b',base+'/a');
    status := RenameItem(base+'/a','b',nil);
    test.harness.Assert(context,(status=eNone) and Received(parent,3),'ancestor rename reports old and new paths');
    ExpectEvent(tree,weCreated,base+'/b/new/deep/file',nil);
    ExpectEvent(parent,weCreated,base+'/b/new/deep/file',nil);
    status := driver.storage.vfs.OpenFile(base+'/b/new/deep/file',omCreate,handle);
    if handle <> 0 then driver.storage.vfs.CloseFile(handle);
    test.harness.Assert(context,(status=eNone) and Received(tree,2) and Received(parent,4) and (child.Count=1),
        'subtree follows renamed ancestor and sees grandchild file creation');
    ExpectEvent(parent,weCreated,base+'/sibling',nil);
    CreateDirectory(base+'/sibling',nil);
    test.harness.Assert(context,Received(parent,5) and (tree.Count=2) and (child.Count=1),
        'unrelated sibling leaves both nested watches quiet');
    ExpectEvent(child,weCreated,base+'/b/new/item',nil);
    ExpectEvent(tree,weCreated,base+'/b/new/item',nil);
    ExpectEvent(parent,weCreated,base+'/b/new/item',nil);
    status := driver.storage.vfs.OpenFile(base+'/b/new/item',omCreate,handle);
    if handle <> 0 then driver.storage.vfs.CloseFile(handle);
    test.harness.Assert(context,(status=eNone) and Received(child,2) and Received(tree,3) and Received(parent,6),
        'direct file creation after ancestor rename reaches both watches');
    UnwatchDirectory(ancestor);
    DeleteItem(base+'/b/new/item', itFile,nil);
    DeleteItem(base+'/b/new/deep/file', itFile,nil);
    DeleteItem(base+'/b/new/deep', itDirectory,nil);
    status := DeleteItem(base+'/b/new', itDirectory,nil);
    CreateDirectory(base+'/b/new',nil);
    replacement := WatchDirectory(base+'/b/new', @ObserveWatch, @child);
    test.harness.Assert(context,(status=eNone) and (replacement<>0) and
        (UnwatchDirectory(direct)=eInvalidHandle) and (UnwatchDirectory(subtree)=eInvalidHandle),
        'deletion retires both watch identities across recreation');
    status := eUnknown;
    if InvalidateMountedVolume(volume,base) then status := eNone;
    PMock(volume^.device^.controllerId0)^.FailRead := true;
    test.harness.Assert(context, mountVolume(base,volume) <> pvRegistered,
        'failed provider re-identification cannot publish a broken mount');
    PMock(volume^.device^.controllerId0)^.FailRead := false;
    test.harness.Assert(context, mountVolume(base,volume) = pvRegistered,
        'remount retries provider initialization after a read error');
    direct := WatchDirectory(base+'/b/new', @ObserveWatch, @child);
    test.harness.Assert(context,(status=eNone) and (direct<>0) and (UnwatchDirectory(replacement)=eInvalidHandle)
        and (UnwatchDirectory(direct)=eNone),'remount preserves directory contents and rejects the old watch');
    InvalidateVolume(volume);
end;

procedure TestWatchVolume;
var device : PStorage_Device;
    volume : PStorage_Volume;
    mock : PMock;
    params : TFSFormatParams;
    context : TTestContext;
begin
    test.harness.Start(@context,'driver.storage.ext2.watches');
    device := PStorage_Device(kalloc(sizeof(TStorage_Device)));
    volume := PStorage_Volume(kalloc(sizeof(TStorage_Volume)));
    mock := PMock(kalloc(sizeof(TMock)));
    device^.maxSectorCount := 1024;
    mock^.Data := puint8(kalloc(device^.maxSectorCount*512));
    device^.controllerId0 := uint32(mock);
    device^.sectorSize := 512;
    device^.writable := true;
    device^.maxActive := 1;
    device^.dispatchRead := @dispatch;
    device^.dispatchWrite := @dispatch;
    device^.requestQueue := CFIFO_New(sizeof(pointer),8);
    volume^.device := device;
    volume^.sectorCount := device^.maxSectorCount;
    volume^.sectorSize := 512;
    volume^.filesystem := find_filesystem_by_name('EXT2');
    memset(uint32(@params),0,sizeof(params));
    params.Version := 1;
    params.Flags := FS_FORMAT_PARAM_CLUSTER_SIZE;
    params.ClusterSize := 2;
    if (volume^.filesystem<>nil) and (FormatVolume(volume,volume^.sectorCount,0,@params)=eNone) and
       Identify(volume) then TestMountedWatches(volume,@context)
    else test.harness.Assert(@context,false,'format and identify ext2 watch fixture');
    CFIFO_Free(device^.requestQueue);
    kfree(void(mock^.Data));
    kfree(void(mock));
    kfree(void(volume));
    kfree(void(device));
    test.harness.Finish(@context);
end;

procedure TestExt2Creation(volume : PStorage_Volume; var params : TFSFormatParams; context : PTestContext);
var handle : pointer;
    count, size : uint32;
begin
    params.ClusterSize := 2;
    if (FormatVolume(volume, volume^.sectorCount, volume^.sectorStart, @params) <> eNone) or
       not Identify(volume) then begin
        test.harness.Assert(context, false, 'prepare memory-backed ext2 creation fixture');
        exit;
    end;
    count := 0;
    handle := OpenFileNotify(volume, '', 'entry', true, size, @countCreation, @count);
    test.harness.Assert(context, (handle <> nil) and (count = 1), 'ext2 reports insertion during open');
    CloseFile(handle);
    handle := OpenFileNotify(volume, '', 'entry', true, size, @countCreation, @count);
    test.harness.Assert(context, (handle <> nil) and (count = 1), 'ext2 reopening an existing file emits no creation');
    CloseFile(handle);
    driver.storage.fs.ext2.core.ReleaseVolume(volume);
end;

procedure TestQueuedCreates(volume : PStorage_Volume; mock : PMock; context : PTestContext;
    firstName, otherName : pchar; failFirst, syncFirst : boolean);
var
    fixture : TQueuedCreate;
    results : array[0..2] of TCreateResult;
    names : array[0..2] of pchar;
    i, size, bytes, readBack : uint32;
    firstError : TError;
    reserved, slot : PFATTransferCtx;
begin
    memset(uint32(@fixture), 0, sizeof(fixture));
    fixture.Volume := volume;
    names[0] := firstName;
    names[1] := otherName;
    names[2] := firstName;
    for i := 0 to 2 do begin
        fixture.Handles[i] := FAT32OpenFileNotify(volume, '', names[i], true, size,
            @countCreation, @fixture.Created);
        results[i].Fixture := @fixture;
        results[i].Index := i;
    end;
    reserved := nil;
    firstError := eNone;
    if failFirst then begin
        { Hold every pooled transfer while the failed write and its successors run. }
        repeat
            slot := FAT32TransferAlloc(volume, false);
            if slot <> nil then begin
                slot^.Next := reserved;
                reserved := slot;
            end;
        until slot = nil;
        firstError := eIOError;
        mock^.FailWrite := mock^.Writes + 1;
    end;
    mock^.DuringWrite := @results[0];
    if syncFirst then begin
        fixture.Buffer := $12345678;
        bytes := FAT32WriteFileAtOffset(volume, '', firstName, 0, @fixture.Buffer,
            sizeof(fixture.Buffer), fixture.Handles[0]);
        test.harness.Assert(context, bytes = sizeof(fixture.Buffer), 'synchronous create returns the bytes written');
    end else
        FAT32WriteFileAtOffsetAsync(volume, '', firstName, 0, @fixture.Buffer, 0,
            fixture.Handles[0], nil, @recordCreate, @results[0]);
    mock^.DuringWrite := nil;
    mock^.FailWrite := 0;
    while reserved <> nil do begin
        slot := reserved;
        reserved := reserved^.Next;
        FAT32TransferFree(slot);
    end;
    test.harness.Assert(context, fixture.ReturnedPending, 'overlapping creates return pending during directory I/O');
    if syncFirst then
        test.harness.Assert(context, (fixture.Count = 2) and (fixture.Order[0] = 1) and
            (fixture.Order[1] = 2), 'async creates overlapping a synchronous write complete once in order')
    else
        test.harness.Assert(context, (fixture.Count = 3) and (fixture.Order[0] = 0) and
        (fixture.Order[1] = 1) and (fixture.Order[2] = 2), 'three empty writes complete once each in FIFO order');
    test.harness.Assert(context, (fixture.Errors[0] = firstError) and (fixture.Errors[1] = eNone) and
        (fixture.Errors[2] = eNone), 'each queued create receives its own result');
    test.harness.Assert(context, fixture.Created = 2, 'overlapping writes publish each created name once');
    for i := 0 to 2 do FAT32CloseFile(fixture.Handles[i]);
    for i := 0 to 1 do begin
        fixture.Handles[i] := FAT32OpenFileNotify(volume, '', names[i], false, size, nil, nil);
        test.harness.Assert(context, fixture.Handles[i] <> nil, 'queued file can be reopened without creation');
        if syncFirst and (i = 0) and (fixture.Handles[i] <> nil) then begin
            readBack := 0;
            bytes := FAT32ReadFileAtOffset(volume, '', firstName, 0, @readBack, sizeof(readBack), fixture.Handles[i]);
            test.harness.Assert(context, (bytes = sizeof(readBack)) and (readBack = fixture.Buffer),
                'synchronous payload survives close and reopen with contending creators');
        end;
        FAT32CloseFile(fixture.Handles[i]);
    end;
end;

procedure TestFATCreation(volume : PStorage_Volume; mock : PMock; context : PTestContext);
var first, second : pointer;
    count, size, buffer : uint32;
begin
    count := 0;
    first := FAT32OpenFileNotify(volume, '', 'NEW.TXT', true, size, @countCreation, @count);
    second := FAT32OpenFileNotify(volume, '', 'NEW.TXT', true, size, @countCreation, @count);
    test.harness.Assert(context, (first <> nil) and (second <> nil) and (count = 0),
        'FAT32 opening a missing name defers creation');
    mock^.FailRead := true;
    FAT32WriteFileAtOffsetAsync(volume, '', 'NEW.TXT', 0, @buffer, 0, first, nil, @completion, mock);
    test.harness.Assert(context, (mock^.Error = eIOError) and (count = 0), 'failed name lookup cannot publish an insertion');
    mock^.FailRead := false;
    mock^.FailWrite := mock^.Writes + 1;
    FAT32WriteFileAtOffsetAsync(volume, '', 'NEW.TXT', 0, @buffer, 0, first, nil, @completion, mock);
    test.harness.Assert(context, (mock^.Error = eIOError) and (count = 0), 'failed directory write emits no creation');
    mock^.FailWrite := 0;
    FAT32WriteFileAtOffsetAsync(volume, '', 'NEW.TXT', 0, @buffer, 0, first, nil, @completion, mock);
    test.harness.Assert(context, (mock^.Error = eNone) and (count = 1), 'retrying an empty write reports the FAT32 insertion');
    FAT32WriteFileAtOffsetAsync(volume, '', 'NEW.TXT', 0, @buffer, 0, second, nil, @completion, mock);
    test.harness.Assert(context, (mock^.Error = eNone) and (count = 1), 'another pending open adopts the committed entry');
    FAT32CloseFile(first);
    FAT32CloseFile(second);
    first := FAT32OpenFileNotify(volume, '', 'NEW.TXT', true, size, @countCreation, @count);
    FAT32WriteFileAtOffsetAsync(volume, '', 'NEW.TXT', 0, @buffer, 0, first, nil, @completion, mock);
    test.harness.Assert(context, (mock^.Error = eNone) and (count = 1), 'empty write after reopen emits no creation');
    FAT32CloseFile(first);
    TestQueuedCreates(volume, mock, context, 'FIRST.TXT', 'OTHER.TXT', false, false);
    TestQueuedCreates(volume, mock, context, 'RETRY.TXT', 'LATER.TXT', true, false);
    TestQueuedCreates(volume, mock, context, 'SYNC.TXT', 'ASYNC.TXT', false, true);
    FAT32ReleaseVolumeCtx(volume);
end;

{ Only heap-backed synthetic storage is used. Never registers a hardware device,
  never accesses a host/guest disk, and every fake request completes inline. }
procedure TestDeviceRegistration(context : PTestContext);
var
    original, fixture : PDList;
    device : TStorage_Device;
    first, second : PStorage_Device;
    flags, savedID, savedHD : uint32;
    stable, failedCleanly : boolean;
begin
    memset(uint32(@device), 0, sizeof(device));
    original := get_device_list();
    fixture := DL_New(original^.ElementSize);
    { Force the second registration to grow the isolated registry. }
    fixture^.DataSize := fixture^.ElementSize;
    flags := SaveAndDisableInterrupts;
    savedID := nextDeviceId;
    savedHD := hdCount;
    storageDevices := fixture;
    { A zero-byte growth allocation fails without exhausting the kernel heap. }
    fixture^.DataSize := 0;
    failedCleanly := register_device(@device, first) = eOutOfMemory;
    failedCleanly := failedCleanly and (first = nil) and (get_device_count() = 0) and (nextDeviceId = savedID);
    fixture^.DataSize := fixture^.ElementSize;
    register_device(@device, first);
    register_device(@device, second);
    stable := (first <> nil) and (first = get_device(0)) and (first^.id = savedID) and
              (second <> nil) and (second <> first);
    first := get_device(0);
    storageDevices := original;
    nextDeviceId := savedID;
    hdCount := savedHD;
    RestoreInterrupts(flags);
    test.harness.Assert(context,failedCleanly,'failed device registration preserves count and next ID');
    test.harness.Assert(context,stable,'growing device registry preserves mounted device address');
    if first <> nil then begin CFIFO_Free(first^.requestQueue); kfree(void(first)); end;
    if second <> nil then begin CFIFO_Free(second^.requestQueue); kfree(void(second)); end;
    DL_Free(fixture);
end;

procedure UnitTest;
var
    device : PStorage_Device;
    volume, added : PStorage_Volume;
    mock : PMock;
    br : PBootRecord;
    mbr, before : PMaster_Boot_Record;
    params : TFSFormatParams;
    labelValue : TVolumeLabel;
    part : TPartition_table;
    oldCount, writes, i : uint32;
    err : TError;
    context : TTestContext;
begin
    test.harness.Start(@context, 'driver.storage.metatest');
    TestDeviceRegistration(@context);
    device := PStorage_Device(kalloc(sizeof(TStorage_Device)));
    volume := PStorage_Volume(kalloc(sizeof(TStorage_Volume)));
    mock := PMock(kalloc(sizeof(TMock)));
    br := PBootRecord(kalloc(sizeof(TBootRecord)));
    if (device = nil) or (volume = nil) or (mock = nil) or (br = nil) then begin
        if device <> nil then kfree(void(device));
        if volume <> nil then kfree(void(volume));
        if mock <> nil then kfree(void(mock));
        if br <> nil then kfree(void(br));
        test.harness.Assert(@context, false, 'test allocation');
        test.harness.Finish(@context);
        exit;
    end;
    memset(uint32(device),0,sizeof(TStorage_Device));
    memset(uint32(volume),0,sizeof(TStorage_Volume));
    memset(uint32(mock),0,sizeof(TMock)); memset(uint32(br),0,sizeof(TBootRecord));
    mock^.Data := puint8(kalloc(256*512));
    memset(uint32(mock^.Data),$CC,256*512);
    device^.controllerId0 := uint32(mock); device^.sectorSize := 512;
    device^.maxSectorCount := 256; device^.writable := true; device^.maxActive := 1;
    device^.dispatchRead := @dispatch; device^.dispatchWrite := @dispatch;
    device^.requestQueue := CFIFO_New(sizeof(Pointer),8);
    device^.maxActive := 0; mock^.FailRead := true;
    for i := 1 to 4 do
        test.harness.Assert(@context, storage_read_async(device,0,1,puint32(mock^.Data),@completion,mock)=eNone,'queued fault request accepted');
    test.harness.Assert(@context, mock^.Callbacks=0,'queued requests wait for dispatch');
    device^.maxActive := 1;
    test.harness.Assert(@context, storage_read_async(device,0,1,puint32(mock^.Data),@completion,mock)=eNone,'fault queue drain accepted');
    test.harness.Assert(@context, (mock^.Callbacks=5) and (mock^.Error=eIOError),'every queued error completes once');
    test.harness.Assert(@context, (mock^.MaxDepth=1) and (device^.activeCount=0) and (CFIFO_Size(device^.requestQueue)=0),
           'inline failures drain without recursive driver dispatch');
    mock^.FailRead := false; mock^.Callbacks := 0;
    device^.cachedMBR := kalloc(512);
    mbr := PMaster_Boot_Record(device^.cachedMBR);
    memset(uint32(mbr),0,512); mbr^.boot_sector := $AA55; mbr^.signature := $12345678;
    test.harness.Assert(@context, write_mbr(device,mbr) = eNone,'aliased MBR write succeeds');
    test.harness.Assert(@context, PMaster_Boot_Record(mock^.Data)^.signature = $12345678,'aliased MBR bytes preserved');
    before := PMaster_Boot_Record(device^.cachedMBR);
    mock^.FailWrite := mock^.Writes+1;
    test.harness.Assert(@context, write_mbr(device,before) = eIOError,'write failure propagated');
    test.harness.Assert(@context, device^.cachedMBR = before,'failed write retains cache');
    mock^.FailWrite := 0; mock^.Callbacks := 0;
    write_mbr_async(device,PMaster_Boot_Record(device^.cachedMBR),@completion,mock);
    test.harness.Assert(@context, (mock^.Callbacks = 1) and (mock^.Error = eNone),'async MBR callback once');
    test.harness.Assert(@context, PMaster_Boot_Record(mock^.Data)^.signature = $12345678,'async alias preserved');
    before := PMaster_Boot_Record(device^.cachedMBR); mock^.Callbacks := 0;
    mock^.FailWrite := mock^.Writes+1;
    write_mbr_async(device,before,@completion,mock);
    test.harness.Assert(@context, (mock^.Callbacks = 1) and (mock^.Error = eIOError),'async failure callback once');
    test.harness.Assert(@context, device^.cachedMBR = before,'async failure retains cache');
    mock^.FailWrite := 0;
    volume^.device := device; volume^.sectorStart := 64; volume^.sectorCount := 128; volume^.sectorSize := 512;
    memset(uint32(@params),0,sizeof(params)); params.Version := 1;
    params.Flags := FS_FORMAT_PARAM_CLUSTER_SIZE; params.ClusterSize := 1;
    test.harness.Assert(@context, validate_format(volume,128,64,@params) = eNone,'valid format geometry');
    TestExt2Creation(volume, params, @context);
    params.ClusterSize := 3;
    test.harness.Assert(@context, validate_format(volume,128,64,@params) = eInvalidArgument,'reject non-power-of-two clusters');
    params.ClusterSize := 1; volume^.sectorCount := 33; writes := mock^.Writes;
    test.harness.Assert(@context, create_volume(volume,33,64,@params) = eInvalidArgument,'reject tiny partition');
    test.harness.Assert(@context, mock^.Writes = writes,'rejected format does not write');
    volume^.sectorCount := 128;
    for i := 1 to 6 do begin
        mock^.FailWrite := mock^.Writes+i;
        test.harness.Assert(@context, create_volume(volume,128,64,@params) = eIOError,'each failed format write propagated');
    end;
    mock^.FailWrite := 0;
    test.harness.Assert(@context, create_volume(volume,128,64,@params) = eNone,'format completes');
    test.harness.Assert(@context, not mock^.OutOfBounds,'all writes within device');
    test.harness.Assert(@context, (mock^.Data[63*512] = $CC) and (mock^.Data[192*512] = $CC),'neighbor partitions untouched');
    memcpy(uint32(mock^.Data)+64*512,uint32(br),sizeof(TBootRecord));
    test.harness.Assert(@context, FAT32ClusterLimit(br) = 97,'cluster bound excludes FAT padding');
    test.harness.Assert(@context, identify_volume(volume),'fresh format identified');
    test.harness.Assert(@context, volume^.freeSectors = 93,'free space excludes metadata and allocated directories');
    TestFATCreation(volume, mock, @context);
    mock^.FailRead := true;
    test.harness.Assert(@context, not identify_volume(volume),'failed probe read cannot report success');
    mock^.FailRead := false;
    test.harness.Assert(@context, normalize_label(' projects ',labelValue) = eNone,'label accepts spaces');
    test.harness.Assert(@context, stringEquals(@labelValue[0],'PROJECTS'),'label trims and uppercases');
    test.harness.Assert(@context, normalize_label('ABCDEFGHIJKL',labelValue) = eInvalidArgument,'reject long label');
    test.harness.Assert(@context, normalize_label('BAD/NAME',labelValue) = eInvalidArgument,'reject invalid label character');
    writes := mock^.Writes;
    test.harness.Assert(@context, write_label(volume,'BAD/NAME') = eInvalidArgument,'invalid rename rejected');
    test.harness.Assert(@context, mock^.Writes = writes,'invalid label does not write');
    test.harness.Assert(@context, write_label(volume,'Projects') = eNone,'write volume label');
    volume^.labelText[0] := #0;
    test.harness.Assert(@context, read_label(volume) = eNone,'reload label from disk');
    test.harness.Assert(@context, stringEquals(@volume^.labelText[0],'PROJECTS'),'label survives cache reset');
    test.harness.Assert(@context, PDirectory(uint32(mock^.Data)+97*512)^.fileName[0] = 'S','rename preserves SYSTEM directory');
    { Add a valid backup boot sector and verify all three metadata writes. }
    PBootRecord(uint32(mock^.Data)+64*512)^.backupCluster := 6;
    memcpy(uint32(mock^.Data)+64*512,uint32(mock^.Data)+70*512,512);
    for i := 1 to 3 do begin
        mock^.FailWrite := mock^.Writes+i;
        test.harness.Assert(@context, write_label(volume,'NEW NAME') = eIOError,'label write failure propagated');
        mock^.FailWrite := 0;
        test.harness.Assert(@context, read_label(volume) = eNone,'label readable after failed rename');
        test.harness.Assert(@context, stringEquals(@volume^.labelText[0],'PROJECTS'),'failed rename retains previous label');
    end;
    test.harness.Assert(@context, write_label(volume,'ABCDEFGHIJK') = eNone,'maximum length label');
    test.harness.Assert(@context, PBootRecord(uint32(mock^.Data)+70*512)^.volumeLabel[10] = ord('K'),'backup label updated');
    test.harness.Assert(@context, write_label(volume,'') = eNone,'clear label');
    volume^.labelText[0] := 'X';
    test.harness.Assert(@context, read_label(volume) = eNone,'reload cleared label');
    test.harness.Assert(@context, volume^.labelText[0] = #0,'blank label persists');
    params.Flags := params.Flags or FS_FORMAT_PARAM_LABEL;
    memcpy(uint32(pchar('MY DATA')),uint32(@params.LabelText[0]),8);
    test.harness.Assert(@context, create_volume(volume,128,64,@params) = eNone,'format with label');
    test.harness.Assert(@context, read_label(volume) = eNone,'read format label');
    test.harness.Assert(@context, stringEquals(@volume^.labelText[0],'MY DATA'),'format label persists');
    test.harness.Assert(@context, PDirectory(uint32(mock^.Data)+97*512)^.attributes = $08,'format creates root volume label entry');
    test.harness.Assert(@context, not mock^.OutOfBounds,'label operations stay inside volume');
    oldCount := get_volume_count();
    memset(uint32(@part),0,sizeof(part)); part.LBA_start := 64; part.sector_count := 128;
    mock^.FailWrite := mock^.Writes+1;
    test.harness.Assert(@context, add_partition(device,0,part) = eIOError,'failed partition creation reported');
    test.harness.Assert(@context, get_volume_count() = oldCount,'failed create publishes no volume');
    test.harness.Assert(@context, PMaster_Boot_Record(device^.cachedMBR)^.partition[0].sector_count = 0,'failed create leaves MBR cache');
    mock^.FailWrite := 0;
    test.harness.Assert(@context, add_partition(device,0,part) = eNone,'partition creation committed');
    added := get_volume(get_volume_count()-1);
    added^.lifecycleFlags := STORAGE_VOLUME_FLAG_FORMATTING;
    writes := mock^.Writes;
    test.harness.Assert(@context, remove_partition(device,0) = eFileInUse,'delete rejects formatting volume');
    test.harness.Assert(@context, mock^.Writes = writes,'busy delete leaves disk untouched');
    mock^.Callbacks := 0;
    test.harness.Assert(@context, not format_volume_async(device,get_volume_count()-1,'FAT32',@params,@completion,mock),'busy format rejected');
    test.harness.Assert(@context, mock^.Callbacks = 0,'false submission never calls callback');
    added^.lifecycleFlags := 0;
    mock^.FailWrite := mock^.Writes+1;
    test.harness.Assert(@context, remove_partition(device,0) = eIOError,'delete propagates failed MBR write');
    test.harness.Assert(@context, get_volume_count() = oldCount+1,'failed delete retains volume');
    mock^.FailWrite := 0;
    test.harness.Assert(@context, remove_partition(device,0) = eNone,'delete commits');
    test.harness.Assert(@context, get_volume_count() = oldCount,'delete detaches volume after write');
    { More than eight FAT sectors, with a partial final batch and FAT padding. }
    kfree(void(mock^.Data));
    mock^.Data := puint8(kalloc(4096*512));
    if mock^.Data <> nil then begin
        memset(uint32(mock^.Data),0,1500*512);
        device^.maxSectorCount := 1500;
        volume^.sectorStart := 0; volume^.sectorCount := 1500;
        test.harness.Assert(@context, create_volume(volume,1500,0,@params) = eNone,'format multi-batch FAT fixture');
        mock^.MaxReadSectors := 0;
        test.harness.Assert(@context, identify_volume(volume),'identify multi-batch FAT');
        test.harness.Assert(@context, volume^.freeSectors = 1454,'batched count excludes padding and allocated clusters');
        test.harness.Assert(@context, mock^.MaxReadSectors = 8,'FAT scan batches eight sectors');
        mock^.FailReadLBA := 40;
        test.harness.Assert(@context, not identify_volume(volume),'failure in final FAT batch rejects probe');
        mock^.FailReadLBA := 0;
        test.harness.Assert(@context, not mock^.OutOfBounds,'batched scan stays within device');
        device^.maxSectorCount := 4096; volume^.sectorCount := 4096;
        test.harness.Assert(@context, create_volume(volume,4096,0,@params) = eNone,'format large FAT fixture');
        mock^.FailReadLBA := 32; mock^.MaxReadSectors := 0;
        test.harness.Assert(@context, identify_volume(volume),'large FAT mounts without reading allocation table');
        test.harness.Assert(@context, (volume^.lifecycleFlags and STORAGE_VOLUME_FLAG_FREE_UNKNOWN) <> 0,'missing FSInfo reports unknown free space');
        test.harness.Assert(@context, mock^.MaxReadSectors = 1,'large volume discovery uses only metadata sector reads');
        PBootRecord(mock^.Data)^.FSInfoCluster := 1;
        puint32(uint32(mock^.Data)+512)^ := $41615252;
        puint32(uint32(mock^.Data)+512+484)^ := $61417272;
        puint32(uint32(mock^.Data)+512+488)^ := 100;
        puint32(uint32(mock^.Data)+512+508)^ := $AA550000;
        test.harness.Assert(@context, identify_volume(volume),'valid FSInfo avoids FAT scan');
        test.harness.Assert(@context, (volume^.freeSectors = 100) and
               ((volume^.lifecycleFlags and STORAGE_VOLUME_FLAG_FREE_UNKNOWN) = 0),'FSInfo count displayed');
        puint32(uint32(mock^.Data)+512+488)^ := $FFFFFFFF;
        test.harness.Assert(@context, identify_volume(volume),'unknown FSInfo count does not prevent mount');
        test.harness.Assert(@context, (volume^.lifecycleFlags and STORAGE_VOLUME_FLAG_FREE_UNKNOWN) <> 0,'unknown FSInfo count stays unknown');
        puint32(uint32(mock^.Data)+512+488)^ := 4096;
        test.harness.Assert(@context, identify_volume(volume),'out-of-range FSInfo count does not prevent mount');
        test.harness.Assert(@context, (volume^.lifecycleFlags and STORAGE_VOLUME_FLAG_FREE_UNKNOWN) <> 0,'out-of-range FSInfo count rejected');
        puint32(uint32(mock^.Data)+512+488)^ := 0;
        test.harness.Assert(@context, identify_volume(volume),'full volume FSInfo accepted');
        test.harness.Assert(@context, (volume^.freeSectors = 0) and
               ((volume^.lifecycleFlags and STORAGE_VOLUME_FLAG_FREE_UNKNOWN) = 0),'known zero differs from unknown');
        puint32(uint32(mock^.Data)+512+508)^ := 0;
        test.harness.Assert(@context, identify_volume(volume),'invalid FSInfo signature does not prevent mount');
        test.harness.Assert(@context, (volume^.lifecycleFlags and STORAGE_VOLUME_FLAG_FREE_UNKNOWN) <> 0,'invalid FSInfo signature rejected');
        mock^.FailReadLBA := 1;
        test.harness.Assert(@context, identify_volume(volume),'optional FSInfo read failure does not prevent mount');
        mock^.FailReadLBA := 0;
    end else test.harness.Assert(@context, false,'allocate multi-batch FAT fixture');
    kfree(device^.cachedMBR); CFIFO_Free(device^.requestQueue);
    kfree(void(mock^.Data)); kfree(void(mock)); kfree(void(volume)); kfree(void(device)); kfree(void(br));
    test.harness.Finish(@context);
end;

procedure command(params : PParamList; stdin_buf, stdout_buf, stderr_buf : POutBuf);
begin
    UnitTest;
    io.stdio.bufWriteStrLn(stdout_buf,'Storage metadata regression results written to serial log.');
end;

procedure init;
begin io.stdio.registerCommand('STORMETA',@command,'Run memory-backed storage metadata regression tests'); end;

initialization
    boot.mgr.registerBoot('driver.storage.metatest',@init,'Storage Metadata Tests',BOOT_MGR_BARRIER_MID);
end.
