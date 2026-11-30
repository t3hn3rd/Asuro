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

unit app.tcp;

interface

implementation

uses
    core.strings,
    driver.storage.types,
    driver.storage.vfs,
    io.stdio,
    memory.heap,
    proc.mgr,
    proc.types,
    proc.virtual;

var
    tcplistenExecutable, tcpconnectExecutable, tcphttpExecutable : TVirtualExecutable;

procedure RecordTransferStatus(error : TError; context : Pointer);
begin
    PError(context)^ := error;
end;

function WriteTCPData(process : PProcessContext; tx : TFileHandle; data : PUInt8; length : uint32) : Boolean;
var
    offset, written : uint32;
    status : TError;
    revision : uint64;
begin
    offset := 0;
    revision := 0;
    while (offset < length) and (process^.PendingMsg <> smTerminate) do begin
        status := eIOError;
        written := 0;
        WriteFileAsync(tx, 0, PUInt8(uint32(data) + offset), length - offset, @written, @RecordTransferStatus, @status);
        if status = eNoFreeSlot then begin
            status := AwaitChange(tx, csObject, revision, ChangeDeadlineAfter(10));
            if (status <> eNone) and (status <> eIOTimeout) then exit(false);
        end else begin
            if (status <> eNone) or (written = 0) then exit(false);
            inc(offset, written);
        end;
    end;
    WriteTCPData := offset = length;
end;

procedure DrainTCPConnection(process : PProcessContext; path : PChar; request : PChar; echo : Boolean; stdout_buf, stderr_buf : POutBuf);
var
    rx, tx : TFileHandle;
    filename : PChar;
    data : array[0..511] of uint8;
    count, index : uint32;
    revision : uint64;
    status : TError;
begin
    filename := stringConcat(path, 'rx');
    rx := OpenFile(filename, omRead, nil);
    kfree(void(filename));
    if rx = 0 then exit;
    filename := stringConcat(path, 'tx');
    tx := OpenFile(filename, omWrite, nil);
    kfree(void(filename));
    if tx = 0 then begin
        CloseFile(rx);
        io.stdio.bufWriteStrLn(stderr_buf, 'Could not open the TCP transmit stream.');
        exit;
    end;
    if (request <> nil) and not WriteTCPData(process, tx, PUInt8(request), stringSize(request)) then begin
        CloseFile(tx);
        CloseFile(rx);
        io.stdio.bufWriteStrLn(stderr_buf, 'Could not send TCP data.');
        exit;
    end;
    revision := 0;
    while process^.PendingMsg <> smTerminate do begin
        status := eIOError;
        count := 0;
        ReadFileAsync(rx, 0, @data[0], SizeOf(data), @count, @RecordTransferStatus, @status);
        if status = eNoFreeSlot then begin
            if AwaitChange(rx, csObject, revision, 0) <> eNone then break;
            continue;
        end;
        if (status <> eNone) or (count = 0) then break;
        for index := 0 to count - 1 do io.stdio.bufWriteChar(stdout_buf, Char(data[index]));
        if echo and not WriteTCPData(process, tx, @data[0], count) then begin
            if process^.PendingMsg <> smTerminate then io.stdio.bufWriteStrLn(stderr_buf, 'Could not echo TCP data.');
            break;
        end;
    end;
    CloseFile(tx);
    CloseFile(rx);
end;

procedure RunTCPListener(process : PProcessContext; port : uint16; stdout_buf, stderr_buf : POutBuf);
var
    action, acceptHandle : TFileHandle;
    name, request : PChar;
    root : array[0..32] of Char;
    child : array[0..56] of Char;
    count, length : uint32;
    revision : uint64;
begin
    action := OpenFile('/dev/net/protocol/tcp/bind', omReadWrite, nil);
    if action = 0 then begin
        io.stdio.bufWriteStrLn(stderr_buf, 'Could not open the TCP bind endpoint.');
        exit;
    end;
    request := intToString(port);
    length := stringSize(request);
    count := 0;
    if WriteFile(action, 0, PUInt8(request), length) = length then
        count := ReadFile(action, 0, PUInt8(@root[0]), SizeOf(root) - 1);
    kfree(void(request));
    if count = 0 then begin
        CloseFile(action);
        io.stdio.bufWriteStrLn(stderr_buf, 'Failed to start listener.');
        exit;
    end;
    root[count - 1] := #0;
    name := stringConcat(@root[0], 'accept');
    acceptHandle := OpenFile(name, omRead, nil);
    CloseFile(action);
    kfree(void(name));
    if acceptHandle <> 0 then begin
        io.stdio.bufWriteStr(stdout_buf, 'Listening on port ');
        io.stdio.bufWriteIntLn(stdout_buf, port);
        revision := 0;
        while process^.PendingMsg <> smTerminate do begin
            count := ReadFile(acceptHandle, 0, PUInt8(@child[0]), SizeOf(child) - 1);
            if count = 0 then begin
                if AwaitChange(acceptHandle, csObject, revision, 0) <> eNone then break;
                continue;
            end;
            child[count - 1] := #0;
            DrainTCPConnection(process, @child[0], nil, true, stdout_buf, stderr_buf);
            DeleteDirectory(@child[0], nil);
        end;
        CloseFile(acceptHandle);
    end else io.stdio.bufWriteStrLn(stderr_buf, 'Could not open the TCP accept endpoint.');
    DeleteDirectory(@root[0], nil);
end;

procedure terminal_command_tcplisten(params : PParamList; stdin_buf, stdout_buf, stderr_buf : POutBuf);
var
    port_str : pchar;
    port : uint32;
begin
    if paramCount(params) < 1 then begin
        io.stdio.bufWriteStrLn(stderr_buf, 'Usage: TCPLISTEN <port>');
        exit;
    end;

    port_str := getParam(0, params);
    port := stringToInt(port_str);

    if (port = 0) or (port > High(uint16)) then begin
        io.stdio.bufWriteStrLn(stderr_buf, 'Invalid port number.');
        exit;
    end;

    RunTCPListener(CurrentProcess, port, stdout_buf, stderr_buf);
end;


function WaitConnected(statusHandle : TFileHandle; deadline : uint64) : Boolean;
var
    state : array[0..16] of Char;
    count : uint32;
    revision : uint64;
begin
    if GetChangeRevision(statusHandle, csObject, revision) <> eNone then exit(false);
    repeat
        count := ReadFile(statusHandle, 0, PUInt8(@state[0]), SizeOf(state) - 1);
        state[count] := #0;
        if stringEquals(@state[0], 'connected') then exit(true);
        if not stringEquals(@state[0], 'connecting') then exit(false);
    until AwaitChange(statusHandle, csObject, revision, deadline) <> eNone;
    WaitConnected := false;
end;

function ConnectTCP(control : TFileHandle; endpoint : PChar) : Boolean;
var
    error : TError;
    written : uint32;
    attempt, length : uint32;
begin
    length := stringSize(endpoint);
    for attempt := 1 to 10 do begin
        error := eIOError;
        written := 0;
        WriteFileAsync(control, 0, PUInt8(endpoint), length, @written, @RecordTransferStatus, @error);
        if (error = eNone) and (written = length) then exit(true);
        if error <> eDeviceNotReady then break;
        if CurrentProcess^.PendingMsg <> smNone then break;
        proc_sleep_ms(250);
    end;
    ConnectTCP := false;
end;

procedure RunTCPClient(params : PParamList; stdout_buf, stderr_buf : POutBuf; http : Boolean);
var
    bindHandle, control, statusHandle : TFileHandle;
    root : array[0..32] of Char;
    address, port, endpoint, base, filename, request : PChar;
    count : uint32;
begin
    if (paramCount(params) < 1) or ((paramCount(params) < 2) and not http) then begin
        if http then bufWriteStrLn(stderr_buf, 'Usage: TCPHTTP <ip> [port]')
        else bufWriteStrLn(stderr_buf, 'Usage: TCPCONNECT <ip> <port>');
        exit;
    end;
    address := getParam(0, params);
    port := '80';
    if paramCount(params) >= 2 then port := getParam(1, params);
    bindHandle := OpenFile('/dev/net/protocol/tcp/bind', omRead, nil);
    count := 0;
    if bindHandle <> 0 then count := ReadFile(bindHandle, 0, PUInt8(@root[0]), SizeOf(root) - 1);
    if count = 0 then begin
        if bindHandle <> 0 then CloseFile(bindHandle);
        bufWriteStrLn(stderr_buf, 'Could not reserve a TCP port.');
        exit;
    end;
    root[count - 1] := #0;
    filename := stringConcat(@root[0], 'connect');
    control := OpenFile(filename, omWrite, nil);
    kfree(void(filename));
    CloseFile(bindHandle);
    if control = 0 then begin
        bufWriteStrLn(stderr_buf, 'Could not open the TCP connect endpoint.');
        exit;
    end;
    base := stringConcat(address, ' ');
    endpoint := stringConcat(base, port);
    kfree(void(base));
    count := 0;
    if ConnectTCP(control, endpoint) then count := 1;
    kfree(void(endpoint));
    if count <> 0 then begin
        filename := stringConcat(@root[0], 'status');
        statusHandle := OpenFile(filename, omRead, nil);
        kfree(void(filename));
        count := 0;
        if statusHandle <> 0 then begin
            if WaitConnected(statusHandle, ChangeDeadlineAfter(15000)) then count := 1;
            CloseFile(statusHandle);
        end;
    end;
    if count <> 0 then begin
        if http then begin
            base := stringConcat('GET / HTTP/1.0'#13#10'Host: ', address);
            request := stringConcat(base, #13#10'Connection: close'#13#10#13#10);
            kfree(void(base));
        end else request := stringCopy('Hello, World!');
        DrainTCPConnection(CurrentProcess, @root[0], request, false, stdout_buf, stderr_buf);
        kfree(void(request));
    end else bufWriteStrLn(stderr_buf, 'TCP connection failed.');
    CloseFile(control);
end;

procedure terminal_command_tcpconnect(params : PParamList; stdin_buf, stdout_buf, stderr_buf : POutBuf);
begin
    RunTCPClient(params, stdout_buf, stderr_buf, false);
end;

procedure terminal_command_tcphttp(params : PParamList; stdin_buf, stdout_buf, stderr_buf : POutBuf);
begin
    RunTCPClient(params, stdout_buf, stderr_buf, true);
end;

initialization
    RegisterCommandExecutable(tcplistenExecutable, '/bin/cmd/tcplisten', 'tcplisten',
        'Usage: tcplisten <port>', @terminal_command_tcplisten);
    RegisterCommandExecutable(tcpconnectExecutable, '/bin/cmd/tcpconnect', 'tcpconnect',
        'Usage: tcpconnect <ip> <port>', @terminal_command_tcpconnect);
    RegisterCommandExecutable(tcphttpExecutable, '/bin/cmd/tcphttp', 'tcphttp',
        'Usage: tcphttp <ip> [port]', @terminal_command_tcphttp);

end.
