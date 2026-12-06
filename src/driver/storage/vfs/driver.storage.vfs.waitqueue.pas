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

unit driver.storage.vfs.waitqueue;

interface

uses proc.types;

type
    PChangeWait = ^TChangeWait;
    PPChangeWait = ^PChangeWait;
    TChangeWait = record
        Next : PChangeWait;
        NextBinding : PChangeWait;
        Identity : Pointer;
        Process : PProcessContext;
        Source : Pointer;
        Deadline : uint64;
        Closed : Boolean;
        TimedOut : Boolean;
    end;

procedure InsertChangeWait(wait : PChangeWait);
procedure RemoveChangeWait(wait : PChangeWait);
function FindBinding(fd : Pointer) : PPChangeWait;
procedure CancelWait(fd : Pointer);
procedure NotifyChange(source : Pointer);
procedure ExpireChangeWaits(now : uint64);
procedure BindWait(wait : PChangeWait);

implementation

uses arch.x86.util;

var changeWaits, bindings : PChangeWait;

{ Keep finite waits in deadline order so the timer can stop at the head. }
procedure InsertChangeWait(wait : PChangeWait);
var
    link : PPChangeWait;
begin
    link := @changeWaits;
    if wait^.Deadline <> 0 then
        while (link^ <> nil) and (link^^.Deadline <> 0) and
              (link^^.Deadline <= wait^.Deadline) do
            link := @link^^.Next
    else
        while (link^ <> nil) and (link^^.Deadline <> 0) do link := @link^^.Next;
    wait^.Next := link^;
    link^ := wait;
end;

procedure RemoveChangeWait(wait : PChangeWait);
var
    link : PPChangeWait;
begin
    link := @changeWaits;
    while (link^ <> nil) and (link^ <> wait) do link := @link^^.Next;
    if link^ = wait then link^ := wait^.Next;
end;

procedure WakeChangeWait(wait : PChangeWait);
begin
    if wait^.Process^.State = psAwaiting then wait^.Process^.State := psReady;
end;

{ Bindings outlive queue membership: a notified waiter may still be asleep
  when the descriptor closes. Unlink it before its stack can be reaped. }
function FindBinding(fd : Pointer) : PPChangeWait;
var link : PPChangeWait;
begin
    link := @bindings;
    while (link^ <> nil) and (link^^.Identity <> fd) do link := @link^^.NextBinding;
    FindBinding := link;
end;

procedure CancelWait(fd : Pointer);
var
    link : PPChangeWait;
    wait : PChangeWait;
begin
    link := FindBinding(fd);
    wait := link^;
    if wait = nil then exit;
    link^ := wait^.NextBinding;
    RemoveChangeWait(wait);
    wait^.Closed := true;
    WakeChangeWait(wait);
end;

procedure NotifyChange(source : Pointer);
var
    flags : uint32;
    link : PPChangeWait;
    wait : PChangeWait;
begin
    if source = nil then exit;
    flags := SaveAndDisableInterrupts;
    link := @changeWaits;
    while link^ <> nil do begin
        wait := link^;
        if wait^.Source = source then begin
            link^ := wait^.Next;
            WakeChangeWait(wait);
        end else link := @wait^.Next;
    end;
    RestoreInterrupts(flags);
end;

procedure ExpireChangeWaits(now : uint64);
var
    wait : PChangeWait;
begin
    while (changeWaits <> nil) and (changeWaits^.Deadline <> 0) and
          (changeWaits^.Deadline <= now) do begin
        wait := changeWaits;
        changeWaits := wait^.Next;
        wait^.TimedOut := true;
        WakeChangeWait(wait);
    end;
end;


procedure BindWait(wait : PChangeWait);
begin
    wait^.NextBinding := bindings;
    bindings := wait;
end;

end.
