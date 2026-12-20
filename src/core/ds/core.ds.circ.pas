//  Copyright 2024 Aaron Hance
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

{
	Queue Circular - Fixed-capacity ring-buffer queue.

	@author(Aaron Hance <ah@aaronhance.me>)
}
unit core.ds.circ;

interface

uses
    memory.heap,
    core.ds.types,
    core.util, arch.x86.util;

{ ============================================================================ }
{                     Circular Queue — circ_* API                            }
{ ============================================================================ }

  {**
    @abstract Creates a new fixed-capacity circular queue.
    @param Capacity    Maximum number of elements.
    @param ElementSize Size (in bytes) of each element.
    @returns Pointer to the new circular queue.
  **}
  function circ_New(Capacity : uint32; ElementSize : uint32) : PCircularQueue;

  {**
    @abstract Enqueues an element into the circular queue.
    @param Queue Pointer to the circular queue.
    @param Data  Pointer to the element data to copy in.
    @returns True if the element was enqueued, false if the queue is full.
  **}
  function circ_Enqueue(Queue : PCircularQueue; Data : void) : boolean;

  {**
    @abstract Dequeues the front element from the circular queue.
    @param Queue Pointer to the circular queue.
    @param Data  Pointer to a buffer that receives the dequeued element.
    @returns True if an element was dequeued, false if empty.
  **}
  function circ_Dequeue(Queue : PCircularQueue; Data : void) : boolean;

  function circ_EnqueueMany(Queue : PCircularQueue; Data : void; Count : uint32) : uint32;
  function circ_DequeueMany(Queue : PCircularQueue; Data : void; Count : uint32) : uint32;
  procedure circ_Clear(Queue : PCircularQueue);

  {**
    @abstract Peeks at the front element without removing it.
    @param Queue Pointer to the circular queue.
    @returns Pointer to the front element data, or nil if empty.
  **}
  function circ_Peek(Queue : PCircularQueue) : void;

  {**
    @abstract Returns the number of elements in the circular queue.
    @param Queue Pointer to the circular queue.
    @returns Element count.
  **}
  function circ_Size(Queue : PCircularQueue) : uint32;

  {**
    @abstract Checks whether the circular queue is full.
    @param Queue Pointer to the circular queue.
    @returns True if full.
  **}
  function circ_IsFull(Queue : PCircularQueue) : boolean;

  {**
    @abstract Checks whether the circular queue is empty.
    @param Queue Pointer to the circular queue.
    @returns True if empty.
  **}
  function circ_IsEmpty(Queue : PCircularQueue) : boolean;

  {**
    @abstract Frees the circular queue and its buffer.
    @param Queue Pointer to the circular queue.
  **}
  procedure circ_Free(Queue : PCircularQueue);

  {** Runs unit tests for the circular queue. **}
  procedure UnitTest;

implementation

uses
    test.harness,
    io.syslog, core.strings;

function circ_New(Capacity : uint32; ElementSize : uint32) : PCircularQueue;
var
    queue : PCircularQueue;

begin
    circ_New := nil;
    if (Capacity = 0) or (ElementSize = 0) then exit;
    if Capacity > High(uint32) div ElementSize then exit;
    queue := PCircularQueue(kalloc(SizeOf(TCircularQueue)));
    if queue = nil then exit;
    queue^.Data := kalloc(Capacity * ElementSize);
    if queue^.Data = nil then begin
        kfree(void(queue));
        exit;
    end;
    queue^.Capacity := Capacity;
    queue^.ElementSize := ElementSize;
    circ_Clear(queue);
    memset(uint32(queue^.Data), 0, Capacity * ElementSize);
    circ_New := queue;
end;

procedure circ_Clear(Queue : PCircularQueue);
begin
    Queue^.Count := 0;
    Queue^.Head := 0;
    Queue^.Tail := 0;
end;

function circ_EnqueueMany(Queue : PCircularQueue; Data : void; Count : uint32) : uint32;
var
    first : uint32;
    rest  : uint32;

begin
    circ_EnqueueMany := 0;
    if (Queue = nil) or (Data = nil) then exit;
    if Count > Queue^.Capacity - Queue^.Count then Count := Queue^.Capacity - Queue^.Count;
    if Count = 0 then exit;
    first := Queue^.Capacity - Queue^.Tail;
    if first > Count then first := Count;
    rest := Count - first;
    memcpy(uint32(Data), uint32(Queue^.Data) + Queue^.Tail * Queue^.ElementSize, first * Queue^.ElementSize);
    if rest <> 0 then memcpy(uint32(Data) + first * Queue^.ElementSize, uint32(Queue^.Data), rest * Queue^.ElementSize);
    Queue^.Tail := (Queue^.Tail + first) mod Queue^.Capacity;
    if rest <> 0 then Queue^.Tail := rest;
    inc(Queue^.Count, Count);
    circ_EnqueueMany := Count;
end;

function circ_DequeueMany(Queue : PCircularQueue; Data : void; Count : uint32) : uint32;
var
    first : uint32;
    rest  : uint32;

begin
    circ_DequeueMany := 0;
    if (Queue = nil) or (Data = nil) then exit;
    if Count > Queue^.Count then Count := Queue^.Count;
    if Count = 0 then exit;
    first := Queue^.Capacity - Queue^.Head;
    if first > Count then first := Count;
    rest := Count - first;
    memcpy(uint32(Queue^.Data) + Queue^.Head * Queue^.ElementSize, uint32(Data), first * Queue^.ElementSize);
    if rest <> 0 then memcpy(uint32(Queue^.Data), uint32(Data) + first * Queue^.ElementSize, rest * Queue^.ElementSize);
    Queue^.Head := (Queue^.Head + first) mod Queue^.Capacity;
    if rest <> 0 then Queue^.Head := rest;
    dec(Queue^.Count, Count);
    circ_DequeueMany := Count;
end;

function circ_Enqueue(Queue : PCircularQueue; Data : void) : boolean;
begin
    circ_Enqueue := circ_EnqueueMany(Queue, Data, 1) = 1;
end;

function circ_Dequeue(Queue : PCircularQueue; Data : void) : boolean;
begin
    circ_Dequeue := circ_DequeueMany(Queue, Data, 1) = 1;
end;

function circ_Peek(Queue : PCircularQueue) : void;
begin
  if Queue^.Count = 0 then
    circ_Peek := nil
  else
    circ_Peek := void(uint32(Queue^.Data) + (Queue^.Head * Queue^.ElementSize));
end;

function circ_Size(Queue : PCircularQueue) : uint32;
begin
  circ_Size := Queue^.Count;
end;

function circ_IsFull(Queue : PCircularQueue) : boolean;
begin
  circ_IsFull := (Queue^.Count = Queue^.Capacity);
end;

function circ_IsEmpty(Queue : PCircularQueue) : boolean;
begin
  circ_IsEmpty := (Queue^.Count = 0);
end;

procedure circ_Free(Queue : PCircularQueue);
begin
  if Queue = nil then exit;
  kfree(Queue^.Data);
  kfree(void(Queue));
end;

procedure UnitTest;
var
    q    : PCircularQueue;
    v, r : uint32;
    ok   : boolean;
    p    : void;
    context : TTestContext;
    values : array[0..5] of uint32;
    results : array[0..5] of uint32;
    i : uint32;

begin
    test.harness.Start(@context, 'core.ds.circ');

    { === New / Empty / Full / Size === }
    q := circ_New(4, sizeof(uint32));
    test.harness.Assert(@context, q <> nil, 'New returns non-nil');
    test.harness.Assert(@context, circ_IsEmpty(q), 'Initially empty');
    test.harness.Assert(@context, not circ_IsFull(q), 'Initially not full');
    test.harness.Assert(@context, circ_Size(q) = 0, 'Initial size is 0');

    { === Fill to capacity === }
    v := 100; ok := circ_Enqueue(q, @v); test.harness.Assert(@context, ok, 'Enqueue 1 ok');
    v := 200; ok := circ_Enqueue(q, @v); test.harness.Assert(@context, ok, 'Enqueue 2 ok');
    v := 300; ok := circ_Enqueue(q, @v); test.harness.Assert(@context, ok, 'Enqueue 3 ok');
    v := 400; ok := circ_Enqueue(q, @v); test.harness.Assert(@context, ok, 'Enqueue 4 ok');
    test.harness.Assert(@context, circ_IsFull(q), 'Full after 4 enqueues');
    test.harness.Assert(@context, circ_Size(q) = 4, 'Size is 4 when full');

    { === Enqueue when full === }
    v := 999;
    ok := circ_Enqueue(q, @v);
    test.harness.Assert(@context, not ok, 'Enqueue on full returns false');

    { === Peek === }
    p := circ_Peek(q);
    test.harness.Assert(@context, p <> nil, 'Peek non-nil');
    test.harness.Assert(@context, uint32(p^) = 100, 'Peek returns first enqueued');

    { === Dequeue all — FIFO order === }
    ok := circ_Dequeue(q, @r); test.harness.Assert(@context, r = 100, 'Dequeue 1 value');
    ok := circ_Dequeue(q, @r); test.harness.Assert(@context, r = 200, 'Dequeue 2 value');
    ok := circ_Dequeue(q, @r); test.harness.Assert(@context, r = 300, 'Dequeue 3 value');
    ok := circ_Dequeue(q, @r); test.harness.Assert(@context, r = 400, 'Dequeue 4 value');
    test.harness.Assert(@context, circ_IsEmpty(q), 'Empty after all dequeued');

    { === Edge: dequeue/peek on empty === }
    ok := circ_Dequeue(q, @r);
    test.harness.Assert(@context, not ok, 'Dequeue on empty returns false');
    p := circ_Peek(q);
    test.harness.Assert(@context, p = nil, 'Peek on empty returns nil');

    { === Wrap-around === }
    v := 1; circ_Enqueue(q, @v);
    v := 2; circ_Enqueue(q, @v);
    circ_Dequeue(q, @r);
    v := 3; circ_Enqueue(q, @v);
    v := 4; circ_Enqueue(q, @v);
    circ_Dequeue(q, @r); test.harness.Assert(@context, r = 2, 'Wraparound order 2');
    circ_Dequeue(q, @r); test.harness.Assert(@context, r = 3, 'Wraparound order 3');
    circ_Dequeue(q, @r); test.harness.Assert(@context, r = 4, 'Wraparound order 4');
    test.harness.Assert(@context, circ_IsEmpty(q), 'Empty after wraparound');

    circ_Free(q);

    q := circ_New(4, SizeOf(uint32));
    for i := 0 to 5 do values[i] := i + 1;
    test.harness.Assert(@context, circ_EnqueueMany(q, @values[0], 6) = 4, 'bulk partial enqueue');
    test.harness.Assert(@context, circ_EnqueueMany(q, @values[4], 2) = 0, 'bulk full queue');
    test.harness.Assert(@context, circ_DequeueMany(q, @results[0], 3) = 3, 'bulk partial dequeue');
    test.harness.Assert(@context, (results[0] = 1) and (results[1] = 2) and (results[2] = 3), 'bulk dequeue order');
    test.harness.Assert(@context, circ_EnqueueMany(q, @values[4], 2) = 2, 'bulk wrapped enqueue');
    test.harness.Assert(@context, circ_DequeueMany(q, @results[0], 6) = 3, 'bulk wrapped dequeue');
    test.harness.Assert(@context, (results[0] = 4) and (results[1] = 5) and (results[2] = 6), 'bulk wrapped order');
    test.harness.Assert(@context, circ_IsEmpty(q), 'empty after bulk dequeue');
    circ_EnqueueMany(q, @values[0], 3);
    circ_Clear(q);
    test.harness.Assert(@context, circ_IsEmpty(q), 'clear queue');
    circ_Free(q);

    test.harness.Finish(@context);
end;

end.
