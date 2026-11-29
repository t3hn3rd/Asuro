// Copyright 2026 Aaron Hance
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// http://www.apache.org/licenses/LICENSE-2.0
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

{
    Exercise storage performance and report regression results.

    @author(Aaron Hance <ah@aaronhance.me>)
}
unit driver.storage.perftest;
interface
procedure UnitTest;
procedure init;
implementation
uses boot.mgr, io.stdio, io.syslog, memory.heap, core.util, core.ds.cfifo,
     driver.storage.types, driver.storage.mgr, driver.storage.fs.fat32.types,
     driver.storage.fs.fat32.core, driver.storage.fs.fat32.transfer, test.harness;
type
    PMock = ^TMock;
    TMock = record
        Data : puint8;
        Pending : array[0..7] of PIORequest;
        Count, Calls, FailLBA, Callbacks, Bytes : uint32;
        Deferred : boolean;
        Error : TError;
    end;
procedure finish(request : PIORequest);
var m : PMock; bytes : uint32;
begin
    m := PMock(request^.Device^.controllerId0);
    if request^.LBA = m^.FailLBA then begin complete_io(request,false,eIOError); exit; end;
    if (request^.LBA >= 128) or (request^.SectorCount > 128-request^.LBA) then begin
        complete_io(request,false,eInvalidArgument); exit;
    end;
    if (PtrUInt(request^.Buffer) and 1) <> 0 then begin complete_io(request,false,eInvalidArgument); exit; end;
    bytes := request^.SectorCount*512;
    if request^.RequestType = ioRead then memcpy(PtrUInt(m^.Data)+request^.LBA*512,PtrUInt(request^.Buffer),bytes)
    else memcpy(PtrUInt(request^.Buffer),PtrUInt(m^.Data)+request^.LBA*512,bytes);
    complete_io(request,true,eNone);
end;
procedure dispatch(device : PStorage_Device; request : PIORequest);
var m : PMock;
begin
    m := PMock(device^.controllerId0); Inc(m^.Calls);
    if m^.Deferred then begin
        if m^.Count = 8 then begin complete_io(request,false,eQueueFull); exit; end;
        m^.Pending[m^.Count] := request; Inc(m^.Count);
    end else finish(request);
end;
procedure done(error : TError; data : pointer);
var m : PMock;
begin m := PMock(data); Inc(m^.Callbacks); m^.Error := error; end;
procedure drain(m : PMock);
var request : PIORequest; n : uint32;
begin
    n := 0;
    while (m^.Count > 0) and (n < 64) do begin
        Inc(n); Dec(m^.Count); request := m^.Pending[m^.Count]; finish(request);
    end;
end;
procedure UnitTest;
var device : PStorage_Device; volume : PStorage_Volume; ofi : PFATOpenFile;
    m : PMock; vc : PFATVolumeCtx; br : PBootRecord; buffer : puint8;
    i, j, idx, base, cluster, off, available, before : uint32;
    ok : boolean;
    queued : PIORequest;
    context : TTestContext;
begin
    test.harness.Start(@context, 'driver.storage.perftest');
    device := PStorage_Device(kalloc(sizeof(TStorage_Device)));
    volume := PStorage_Volume(kalloc(sizeof(TStorage_Volume)));
    ofi := PFATOpenFile(kalloc(sizeof(TFATOpenFile)));
    m := PMock(kalloc(sizeof(TMock))); buffer := puint8(kalloc(4096));
    if (device=nil) or (volume=nil) or (ofi=nil) or (m=nil) or (buffer=nil) then begin
        if device<>nil then kfree(void(device)); if volume<>nil then kfree(void(volume));
        if ofi<>nil then kfree(void(ofi)); if m<>nil then kfree(void(m)); if buffer<>nil then kfree(void(buffer));
        test.harness.Assert(@context, false, 'allocation');
        test.harness.Finish(@context);
        exit;
    end;
    memset(PtrUInt(device),0,sizeof(TStorage_Device)); memset(PtrUInt(volume),0,sizeof(TStorage_Volume));
    memset(PtrUInt(ofi),0,sizeof(TFATOpenFile)); memset(PtrUInt(m),0,sizeof(TMock));
    m^.Data := puint8(kalloc(128*512)); ofi^.RunMap.Runs := PFATRun(kalloc(4*sizeof(TFATRun)));
    if (m^.Data=nil) or (ofi^.RunMap.Runs=nil) then begin
        if m^.Data<>nil then kfree(void(m^.Data)); if ofi^.RunMap.Runs<>nil then kfree(void(ofi^.RunMap.Runs));
        kfree(void(device)); kfree(void(volume)); kfree(void(ofi)); kfree(void(m)); kfree(void(buffer));
        test.harness.Assert(@context, false, 'data allocation');
        test.harness.Finish(@context);
        exit;
    end;
    for i := 0 to 127 do memset(PtrUInt(m^.Data)+i*512,i,512);
    br := PBootRecord(m^.Data); memset(PtrUInt(br),0,sizeof(TBootRecord));
    br^.sectorSize := 512; br^.spc := 1; br^.rsvSectors := 1; br^.numFats := 1;
    br^.FATSize := 1; br^.manySectors := 128; br^.rootCluster := 2;
    device^.controllerId0 := PtrUInt(m); device^.sectorSize := 512; device^.maxSectorCount := 128;
    device^.writable := true; device^.maxActive := 4;
    device^.dispatchRead := @dispatch; device^.dispatchWrite := @dispatch;
    device^.requestQueue := CFIFO_New(sizeof(pointer),16); m^.FailLBA := $FFFFFFFF;
    volume^.device := device; volume^.sectorCount := 128; volume^.sectorSize := 512;
    vc := FAT32GetVolumeCtx(volume);
    test.harness.Assert(@context, vc<>nil,'synthetic volume context');
    if vc<>nil then begin
        ofi^.Volume := volume; ofi^.VolumeInfo := @vc^.Info; ofi^.ByteSize := 4096;
        ofi^.AllocClusters := 8; ofi^.RunMap.Count := 4; ofi^.RunMap.Capacity := 4;
        ofi^.RunMap.TotalClusters := 8; ofi^.Exists := true; ofi^.IsWriter := true; ofi^.DirLoc.Valid := true;
        ofi^.ScratchSector := puint32(kalloc(512)); ofi^.ScratchSize := 512;
        for i := 0 to 3 do begin
            ofi^.RunMap.Runs[i].StartCluster := 10+i*10;
            ofi^.RunMap.Runs[i].ClusterCount := 2;
            ofi^.RunMap.Runs[i].FileClusterStart := i*2;
        end;
        test.harness.Assert(@context, FAT32FindRunForOffset(ofi,3584,false,0,0,idx,base,cluster,off,available) and
            (idx=3) and (cluster=41) and (available=512),'random run seek');
        test.harness.Assert(@context, FAT32FindRunForOffset(ofi,512,false,0,0,idx,base,cluster,off,available) and
            (idx=0) and (cluster=11),'backward persistent cursor seek');
        test.harness.Assert(@context, not FAT32FindRunForOffset(ofi,4096,false,0,0,idx,base,cluster,off,available),'run EOF');
        m^.Deferred := true; m^.Callbacks := 0;
        FAT32ReadFileAtOffsetAsync(volume,nil,nil,0,puint32(buffer),4096,ofi,@m^.Bytes,@done,m);
        test.harness.Assert(@context, (m^.Count=4) and (m^.Callbacks=0),'four reads outstanding');
        Dec(m^.Count); finish(m^.Pending[m^.Count]);
        test.harness.Assert(@context, m^.Callbacks=0,'reverse completion retains context'); drain(m);
        test.harness.Assert(@context, (m^.Callbacks=1) and (m^.Bytes=4096) and (m^.Error=eNone),'batch completes once');
        ok := true;
        for i := 0 to 4095 do if buffer[i] <> 10+(i div 1024)*10+(i mod 1024) div 512 then ok := false;
        test.harness.Assert(@context, ok,'fragmented DMA contents and cluster offsets');
        m^.Callbacks := 0; m^.FailLBA := 20;
        FAT32ReadFileAtOffsetAsync(volume,nil,nil,0,puint32(buffer),4096,ofi,@m^.Bytes,@done,m); drain(m);
        test.harness.Assert(@context, (m^.Callbacks=1) and (m^.Bytes=1024) and (m^.Error=eIOError) and (device^.activeCount=0),'failure drains DMA and reports prefix');
        m^.FailLBA := $FFFFFFFF; m^.Callbacks := 0;
        FAT32ReadFileAtOffsetAsync(volume,nil,nil,513,puint32(buffer),3073,ofi,@m^.Bytes,@done,m); drain(m);
        ok := (m^.Callbacks=1) and (m^.Bytes=3073) and (m^.Error=eNone);
        for i := 0 to 3072 do begin j := i+513;
            if buffer[i] <> 10+(j div 1024)*10+(j mod 1024) div 512 then ok := false;
        end;
        test.harness.Assert(@context, ok,'unaligned head and tail around pipeline');
        m^.Deferred := false; m^.Callbacks := 0;
        FAT32ReadFileAtOffsetAsync(volume,nil,nil,0,puint32(buffer),4096,ofi,@m^.Bytes,@done,m);
        test.harness.Assert(@context, (m^.Callbacks=1) and (m^.Bytes=4096) and (m^.Error=eNone),'inline batch completion is iterative');
        m^.FailLBA := 10; m^.Callbacks := 0;
        FAT32ReadFileAtOffsetAsync(volume,nil,nil,0,puint32(buffer),4096,ofi,@m^.Bytes,@done,m);
        test.harness.Assert(@context, (m^.Callbacks=1) and (m^.Bytes=0) and (m^.Error=eIOError),'inline first-read failure completes once');
        m^.FailLBA := $FFFFFFFF;
        device^.maxActive := 0; m^.Callbacks := 0;
        for i := 0 to 15 do test.harness.Assert(@context, storage_read_async(device,50,1,puint32(buffer),nil,nil)=eNone,'fill fixed queue');
        FAT32ReadFileAtOffsetAsync(volume,nil,nil,0,puint32(buffer),4096,ofi,@m^.Bytes,@done,m);
        test.harness.Assert(@context, (m^.Callbacks=1) and (m^.Bytes=0) and (m^.Error=eQueueFull),'rejected pipeline submission releases context');
        device^.maxActive := 4;
        { Simulate dispatch of the first queued request, then let completion drain. }
        if CFIFO_Dequeue(device^.requestQueue,@queued) then begin
            Inc(device^.activeCount); finish(queued);
        end;
        test.harness.Assert(@context, CFIFO_Size(device^.requestQueue)=0,'full queue drained');
        test.harness.Assert(@context, FAT32ReadFileAtOffset(volume,nil,nil,512,puint32(buffer),512,ofi)=512,'blocking read uses pipeline');
        test.harness.Assert(@context, buffer[0]=11,'offset inside contiguous run is not counted twice');
        m^.FailLBA := 10;
        test.harness.Assert(@context, FAT32WriteFileAtOffset(volume,nil,nil,0,puint32(buffer),512,ofi)=0,'failed write reports zero bytes');
        m^.FailLBA := $FFFFFFFF;
        if ofi^.ScratchSector<>nil then kfree(void(ofi^.ScratchSector));
        FAT32ReleaseVolumeCtx(volume);
    end;
    { Force a backlog without issuing hardware I/O, then drain through a mock. }
    device^.maxActive := 0; device^.mergeMaxSectors := 8; m^.Deferred := false;
    m^.Callbacks := 0; before := m^.Calls;
    for i := 0 to 3 do test.harness.Assert(@context, storage_read_async(device,10+i,1,puint32(PtrUInt(buffer)+i*512),@done,m)=eNone,'merge enqueue');
    device^.maxActive := 1;
    test.harness.Assert(@context, storage_read_async(device,50,1,puint32(buffer),@done,m)=eNone,'drain trigger');
    test.harness.Assert(@context, (m^.Calls-before=2) and (m^.Callbacks=5),'four requests merge with five callbacks including trigger');
    test.harness.Assert(@context, device^.Stats.Merged=3,'merge counter');
    device^.maxActive := 0; m^.Callbacks := 0; m^.FailLBA := 10;
    for i := 0 to 1 do test.harness.Assert(@context, storage_write_async(device,10+i,1,puint32(PtrUInt(buffer)+i*512),@done,m)=eNone,'merged write enqueue');
    device^.maxActive := 1; before := device^.Stats.Failed;
    test.harness.Assert(@context, storage_read_async(device,50,1,puint32(buffer),@done,m)=eNone,'failed merge drain trigger');
    test.harness.Assert(@context, (device^.Stats.Failed-before=2) and (m^.Callbacks=3),'merged failure fans out once');
    m^.FailLBA := $FFFFFFFF; device^.maxActive := 0; device^.mergeMaxSectors := 2;
    m^.Callbacks := 0; before := m^.Calls;
    for i := 0 to 3 do test.harness.Assert(@context, storage_read_async(device,10+i,1,puint32(PtrUInt(buffer)+i*512),@done,m)=eNone,'limited merge enqueue');
    device^.maxActive := 1;
    test.harness.Assert(@context, storage_read_async(device,50,1,puint32(buffer),@done,m)=eNone,'limited merge drain trigger');
    test.harness.Assert(@context, (m^.Calls-before=3) and (m^.Callbacks=5),'driver command limit splits merges');
    device^.maxActive := 0; device^.mergeMaxSectors := 8; before := m^.Calls;
    test.harness.Assert(@context, storage_read_async(device,10,1,puint32(buffer),nil,nil)=eNone,'ordering read');
    test.harness.Assert(@context, storage_write_async(device,11,1,puint32(PtrUInt(buffer)+512),nil,nil)=eNone,'ordering write');
    test.harness.Assert(@context, storage_write_async(device,12,1,puint32(buffer),nil,nil)=eNone,'noncontiguous buffer');
    device^.maxActive := 1;
    test.harness.Assert(@context, storage_read_async(device,50,1,puint32(buffer),nil,nil)=eNone,'ordering drain trigger');
    test.harness.Assert(@context, m^.Calls-before=4,'operation and buffer boundaries prevent merging');
    test.harness.Assert(@context, device^.Stats.Completed=device^.Stats.Submitted,'all accepted requests accounted');
    CFIFO_Free(device^.requestQueue); kfree(void(ofi^.RunMap.Runs)); kfree(void(m^.Data));
    kfree(void(device)); kfree(void(volume)); kfree(void(ofi)); kfree(void(m)); kfree(void(buffer));
    test.harness.Finish(@context);
end;
procedure command(params : PParamList; stdin_buf, stdout_buf, stderr_buf : POutBuf);
begin UnitTest; io.stdio.bufWriteStrLn(stdout_buf,'Storage performance regression results written to serial log.'); end;
procedure init;
begin io.stdio.registerCommand('STORPERF',@command,'Run memory-backed storage performance regression tests'); end;
initialization
    boot.mgr.registerBoot('driver.storage.perftest', @init, 'Storage Performance Tests', BOOT_MGR_BARRIER_MID);

end.
