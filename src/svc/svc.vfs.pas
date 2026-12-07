//  Copyright 2026 Aaron Hance
//  Copyright 2021 Kieron Morris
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

unit svc.vfs;

interface

uses
    proc.types,
    driver.storage.types;

type
    PVFSRequest = ^TVFSRequest;
    TVFSRequest = record
        Next     : PVFSRequest;
        Owner    : PProcessContext;
        Run      : function(request : PVFSRequest) : TError;
        Finish   : procedure(request : PVFSRequest; deliver : boolean);
        Status   : TError;
        ErrorOut : PError;
        Callback : TIOCallback;
        Data     : pointer;
    end;

{ The request is the first field of its operation record. On success the
  service owns that allocation through delivery or process teardown. }
function QueueIO(request : PVFSRequest): TError;
{ Called with interrupts disabled after making owner work deliverable. }
procedure ScheduleVFSCallback(owner : PProcessContext);
procedure DiscardIOCompletions(owner : PProcessContext);

implementation

uses
    proc.mgr,
    driver.storage.vfs.watch,
    arch.x86.util,
    memory.heap,
    boot.mgr;

var
    worker     : PProcessContext;
    head, tail : PVFSRequest;
    workerIdle : boolean;

{ Caller holds the interrupt guard for the completion queue. }
function PopCompletion(owner : PProcessContext): PVFSRequest;
var
    job : PVFSRequest;

begin
    job := PVFSRequest(owner^.IOHead);
    if job <> nil then owner^.IOHead := job^.Next;
    if owner^.IOHead = nil then owner^.IOTail := nil;
    PopCompletion := job;
end;

procedure FinishRequest(job : PVFSRequest; deliver : boolean);
var
    callback : TIOCallback;
    data     : pointer;
    status   : TError;

begin
    status := job^.Status;
    callback := job^.Callback;
    data := job^.Data;
    if deliver and (job^.ErrorOut <> nil) then job^.ErrorOut^ := status;
    job^.Finish(job, deliver);
    kfree(void(job));
    if deliver and Assigned(callback) then callback(status, data);
end;

procedure DiscardIOCompletions(owner : PProcessContext);
var
    job   : PVFSRequest;
    flags : uint32;

begin
    repeat
        flags := SaveAndDisableInterrupts;
        job := PopCompletion(owner);
        RestoreInterrupts(flags);
        if job = nil then exit;
        FinishRequest(job, false);
    until false;
end;

procedure DispatchVFSCallback(owner : PProcessContext);
var
    job   : PVFSRequest;
    flags : uint32;

begin
    flags := SaveAndDisableInterrupts;
    job := PopCompletion(owner);
    if (job = nil) or ((owner^.IOHead = nil) and not WatchCallbackPending(owner)) then
        owner^.ResumeCallback := nil;
    RestoreInterrupts(flags);
    if job <> nil then FinishRequest(job, true)
    else if owner^.WatchQueue <> nil then DispatchWatch(owner);
end;

procedure ScheduleVFSCallback(owner : PProcessContext);
begin
    owner^.ResumeCallback := @DispatchVFSCallback;
    WakeForCallback(owner);
end;

procedure ServiceLoop(self : PProcessContext);
var
    flags : uint32;
    job   : PVFSRequest;
    owner : PProcessContext;

begin
    while true do begin
        flags := SaveAndDisableInterrupts;
        job := head;
        if job = nil then begin
            workerIdle := true;
            self^.State := psAwaiting;
        end else begin
            head := job^.Next;
            if head = nil then tail := nil;
            job^.Next := nil;
        end;
        RestoreInterrupts(flags);
        if job = nil then begin
            proc_yield;
            continue;
        end;
        owner := job^.Owner;
        if owner^.State in [psFinished, psError] then job^.Status := eIOCancelled
        else job^.Status := job^.Run(job);
        flags := SaveAndDisableInterrupts;
        if owner^.IOTail = nil then owner^.IOHead := job
        else PVFSRequest(owner^.IOTail)^.Next := job;
        owner^.IOTail := job;
        dec(owner^.PendingIORequests);
        ScheduleVFSCallback(owner);
        RestoreInterrupts(flags);
    end;
end;

procedure StartService;
begin
    worker := proc.mgr.create('vfs.io', @ServiceLoop, nil, 1);
end;

function QueueIO(request : PVFSRequest): TError;
var
    owner : PProcessContext;
    flags : uint32;

begin
    owner := CurrentProcess;
    if (worker = nil) or (owner = nil) then exit(eDeviceNotReady);
    if owner^.CallbackStack = nil then owner^.CallbackStack := kalloc(PROCESS_STACK_SIZE);
    if owner^.CallbackStack = nil then exit(eOutOfMemory);
    request^.Owner := owner;
    request^.Next := nil;
    flags := SaveAndDisableInterrupts;
    inc(owner^.PendingIORequests);
    if tail = nil then head := request else tail^.Next := request;
    tail := request;
    if workerIdle then begin
        workerIdle := false;
        worker^.State := psReady;
    end;
    RestoreInterrupts(flags);
    QueueIO := eNone;
end;

initialization
    boot.mgr.registerBoot('svc.vfs', @StartService, 'Start VFS I/O service', 'proc.mgr');
end.
