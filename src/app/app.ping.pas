{
    Prog->Ping - ICMP Ping command.

    Sends 10 ICMP echo requests to a host, printing round-trip time
    for each reply. Sleeps 1 second between pings. Each invocation
    uses its own VFS handle for the echo requests and results.

    @author(Kieron Morris <kjm@kieronmorris.me>)
}
unit app.ping;

interface

uses
    io.stdio;

procedure init();

implementation

uses
    driver.storage.vfs.types,
    core.strings,
    driver.net.types,
    driver.net.util,
    driver.storage.types,
    driver.storage.vfs,
    proc.mgr,
    proc.types;

function ResolveHost(host : PChar; addressText : PChar) : Boolean;
const
    DNS_ROOT = '/dev/net/protocol/dns';
    MAX_HOST_LENGTH = 253;
    DNS_WAIT_MS = 10000;
var
    path : array[0..MAX_HOST_LENGTH + 32] of Char;
    reply : array[0..16] of Char;
    size, first, last, index, pathLength, count : uint32;
    request, lookup : TFileHandle;
    address : TIPv4Address;
    revision : uint64;
    value : Char;
    status : TError;
begin
    ResolveHost := false;
    size := stringSize(host);
    if size = 0 then exit;
    if host[size - 1] = '.' then dec(size);
    if (size = 0) or (size > MAX_HOST_LENGTH) then exit;

    pathLength := stringSize(DNS_ROOT);
    for index := 0 to pathLength - 1 do path[index] := DNS_ROOT[index + 1];
    last := size;
    repeat
        first := last;
        while (first > 0) and (host[first - 1] <> '.') do dec(first);
        if (first = last) or (last - first > 63) then exit;
        if (host[first] = '-') or (host[last - 1] = '-') then exit;
        path[pathLength] := '/';
        inc(pathLength);
        for index := first to last - 1 do begin
            value := host[index];
            if value in ['A'..'Z'] then value := Char(Ord(value) + 32);
            if not (value in ['a'..'z', '0'..'9', '-']) then exit;
            path[pathLength] := value;
            inc(pathLength);
        end;
        if first = 0 then break;
        last := first - 1;
    until false;

    for index := stringSize(DNS_ROOT) + 1 to pathLength do begin
        if (index < pathLength) and (path[index] <> '/') then continue;
        path[index] := #0;
        status := CreateDirectory(@path[0], nil);
        if (status <> eNone) and (status <> eDirectoryAlreadyExists) then exit;
        path[index] := '/';
    end;
    path[pathLength + 1] := '@';
    path[pathLength + 2] := #0;
    request := OpenFile(@path[0], omCreate, nil);
    if request = 0 then exit;
    lookup := OpenFile(@path[0], omRead, nil);
    CloseFile(request);
    if lookup = 0 then exit;
    revision := 0;
    count := 0;
    if AwaitChange(lookup, csObject, revision, ChangeDeadlineAfter(DNS_WAIT_MS)) = eNone then
        count := ReadFile(lookup, 0, PUInt8(@reply[0]), SizeOf(reply) - 1);
    CloseFile(lookup);
    index := 0;
    while (index < count) and (reply[index] <> #10) do inc(index);
    reply[index] := #0;
    if not ParseIPv4Address(@reply[0], address) then exit;
    FormatIPv4Address(address, addressText);
    ResolveHost := true;
end;

procedure RecordResult(error : TError; context : Pointer);
begin
    PError(context)^ := error;
end;

procedure Run(params : PParamList; stdin_buf, stdout_buf, stderr_buf : POutBuf);
var
    endpoint : PChar;
    address : TIPv4Address;
    resolved : array[0..15] of Char;
    echo : TFileHandle;
    index, length, count : uint32;
    response : array[0..32] of Char;
    revision : uint64;
    status : TError;
begin
    if ParamCount(params) < 1 then begin
        bufWriteStrLn(stderr_buf, 'Usage: PING <IPv4 address or hostname>');
        exit;
    end;
    endpoint := GetParam(0, params);
    if not ParseIPv4Address(endpoint, address) then begin
        if not ResolveHost(endpoint, @resolved[0]) then begin
            if not (CurrentProcess^.PendingMsg in [smTerminate, smKill]) then begin
                bufWriteStr(stderr_buf, 'Ping Error: Could not resolve ');
                bufWriteStrLn(stderr_buf, endpoint);
            end;
            exit;
        end;
        bufWriteStr(stdout_buf, 'Resolved ');
        bufWriteStr(stdout_buf, endpoint);
        bufWriteStr(stdout_buf, ' to ');
        bufWriteStrLn(stdout_buf, @resolved[0]);
        endpoint := @resolved[0];
    end;
    length := stringSize(endpoint);
    echo := OpenFile('/dev/net/protocol/icmp/echo', omReadWrite, nil);
    if echo = 0 then begin
        bufWriteStrLn(stderr_buf, 'Ping Error: ICMP endpoint unavailable.');
        exit;
    end;
    revision := 0;
    for index := 1 to 10 do begin
        count := 0;
        status := eIOError;
        WriteFileAsync(echo, 0, PUInt8(endpoint), length, @count, @RecordResult, @status);
        if (status = eNone) and (count = length) then begin
            status := AwaitChange(echo, csObject, revision, 0);
            if status <> eNone then break;
            count := ReadFile(echo, 0, PUInt8(@response[0]), SizeOf(response) - 1);
            response[count] := #0;
            if (count > 6) and (response[0] = 'r') then begin
                bufWriteStr(stdout_buf, 'Ping Reply: ');
                bufWriteStr(stdout_buf, @response[6]);
                bufWriteStrLn(stdout_buf, 'ms.');
            end else if stringEquals(@response[0], 'timeout') then
                bufWriteStrLn(stderr_buf, 'Ping Error: Timeout expired.')
            else if stringEquals(@response[0], 'ttl expired') then
                bufWriteStrLn(stderr_buf, 'Ping Error: TTL Expired.')
            else bufWriteStrLn(stderr_buf, 'Ping Error: No route to host.');
        end else if status = eDeviceNotReady then
            bufWriteStrLn(stderr_buf, 'Ping Error: Failed to resolve host or interface is down.')
        else begin
            if status = eInvalidArgument then bufWriteStrLn(stderr_buf, 'Invalid IP address.')
            else bufWriteStrLn(stderr_buf, 'Ping Error: Could not send request.');
            break;
        end;
        if CurrentProcess^.PendingMsg in [smTerminate, smKill] then break;
        if index < 10 then proc_sleep_ms(1000);
    end;
    CloseFile(echo);
end;

procedure Init;
begin
    registerCommand('PING', @Run, 'Ping a host.');
end;

end.
