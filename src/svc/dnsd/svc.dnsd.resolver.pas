unit svc.dnsd.resolver;

interface

type
    TDNSAnswer = record
        Text : array[0..512] of Char;
        TTL : uint32;
    end;

procedure Resolve(name, nameservers : PChar; timeout, maxAttempts : uint32; var answer : TDNSAnswer);

implementation

uses
    driver.storage.vfs.types,
    arch.x86.bda,
    core.rand,
    core.strings,
    core.util,
    driver.net.types,
    driver.net.util,
    driver.storage.types,
    driver.storage.vfs,
    memory.heap,
    proc.mgr,
    proc.types;

const
    UDP_HEADER = 8;
    DNS_HEADER = 12;
    QUERY_TYPE = 1;
    DNS_CLASS = 1;
    MAX_ALIAS_HOPS = 8;

type
    TDNSName = array[0..253] of Char;
    TDNSReply = (drIgnore, drRetry, drAnswer);
    TDNSPacket = array[0..1479] of uint8;

function WordAt(data : PChar; offset : uint32) : uint32;
begin
    WordAt := (Ord(data[offset]) shl 8) or Ord(data[offset + 1]);
end;

function ReadName(data : PChar; length : uint32; var offset : uint32; var name : TDNSName) : Boolean;
var
    cursor, size, count, index, target : uint32;
    value : Char;
    jumped : Boolean;
begin
    cursor := offset;
    count := 0;
    jumped := false;
    while cursor < length do begin
        size := Ord(data[cursor]);
        inc(cursor);
        if size = 0 then begin
            if not jumped then offset := cursor;
            name[count] := #0;
            exit(true);
        end;
        if (size and $C0) = $C0 then begin
            if cursor >= length then exit(false);
            target := ((size and $3F) shl 8) or Ord(data[cursor]);
            if target >= cursor - 1 then exit(false);
            if not jumped then offset := cursor + 1;
            jumped := true;
            cursor := target;
            continue;
        end;
        if (size > 63) or (size > length - cursor) then exit(false);
        if count <> 0 then begin
            if count = 253 then exit(false);
            name[count] := '.';
            inc(count);
        end;
        if size > 253 - count then exit(false);
        for index := 0 to size - 1 do begin
            value := data[cursor + index];
            if (value = #0) or (value = '.') then exit(false);
            if value in ['A'..'Z'] then value := Char(Ord(value) + 32);
            name[count + index] := value;
        end;
        inc(count, size);
        inc(cursor, size);
    end;
    ReadName := false;
end;

function BuildQuery(name : PChar; const server : TIPv4Address; id : uint16; var packet : TDNSPacket) : uint32;
var
    cursor, start, size : uint32;
    part : PChar;
begin
    memset(uint32(@packet[0]), 0, UDP_HEADER + DNS_HEADER);
    packet[0] := 1;
    copyIPv4(@server[0], @packet[2]);
    packet[7] := 53;
    packet[8] := id shr 8;
    packet[9] := id and $FF;
    packet[10] := 1;
    packet[13] := 1;
    cursor := UDP_HEADER + DNS_HEADER;
    while name^ <> #0 do begin
        part := name;
        size := 0;
        while not (name^ in ['.', #0]) do begin
            inc(name);
            inc(size);
        end;
        packet[cursor] := size;
        inc(cursor);
        memcpy(uint32(part), uint32(@packet[cursor]), size);
        inc(cursor, size);
        if name^ = '.' then inc(name);
    end;
    start := cursor;
    packet[start] := 0;
    packet[start + 1] := 0;
    packet[start + 2] := QUERY_TYPE;
    packet[start + 3] := 0;
    packet[start + 4] := DNS_CLASS;
    BuildQuery := start + 5;
end;

procedure SetAnswer(var answer : TDNSAnswer; text : PChar; ttl : uint32);
begin
    memcpy(uint32(text), uint32(@answer.Text[0]), stringSize(text) + 1);
    answer.TTL := ttl;
end;

function ReadRecords(data : PChar; length, start, count : uint32; name : PChar; var answer : TDNSAnswer) : Boolean;
var
    owner, wanted, aliasName : TDNSName;
    address : TIPv4Address;
    offset, next, aliasOffset, cursor, records, size, kind, classCode, ttl, bestTTL, aliasTTL, hop : uint32;
    aliasFound : Boolean;
begin
    memcpy(uint32(name), uint32(@wanted[0]), stringSize(name) + 1);
    bestTTL := High(uint32);
    for hop := 0 to MAX_ALIAS_HOPS do begin
        offset := start;
        cursor := 0;
        aliasFound := false;
        aliasTTL := 0;
        if count > (length - start) div 11 then exit(false);
        for records := 1 to count do begin
            if not ReadName(data, length, offset, owner) or (length - offset < 10) then exit(false);
            kind := WordAt(data, offset);
            classCode := WordAt(data, offset + 2);
            ttl := (WordAt(data, offset + 4) shl 16) or WordAt(data, offset + 6);
            size := WordAt(data, offset + 8);
            inc(offset, 10);
            if size > length - offset then exit(false);
            next := offset + size;
            if (classCode = DNS_CLASS) and stringEquals(@owner[0], @wanted[0]) then begin
                if (kind = QUERY_TYPE) and (size = 4) then begin
                    if ttl < bestTTL then bestTTL := ttl;
                    if cursor <= SizeOf(answer.Text) - 17 then begin
                        copyIPv4(@data[offset], @address[0]);
                        inc(cursor, FormatIPv4Address(address, @answer.Text[cursor]));
                        answer.Text[cursor] := #10;
                        inc(cursor);
                    end;
                end else if (kind = 5) and not aliasFound then begin
                    aliasOffset := offset;
                    if not ReadName(data, length, aliasOffset, aliasName) or (aliasOffset <> next) then exit(false);
                    aliasFound := true;
                    aliasTTL := ttl;
                end;
            end;
            offset := next;
        end;
        if cursor <> 0 then begin
            answer.Text[cursor] := #0;
            answer.TTL := bestTTL;
            exit(true);
        end;
        if not aliasFound then begin
            SetAnswer(answer, 'no address'#10, 0);
            exit(true);
        end;
        if aliasTTL < bestTTL then bestTTL := aliasTTL;
        wanted := aliasName;
    end;
    ReadRecords := false;
end;

function ParseReply(var packet : TDNSPacket; length : uint32; name : PChar;
                    const server : TIPv4Address; id : uint16; var answer : TDNSAnswer) : TDNSReply;
var
    data : PChar;
    flags, offset : uint32;
    question : TDNSName;
begin
    if (length < UDP_HEADER + DNS_HEADER) or (packet[0] <> 1) or (packet[6] <> 0) or (packet[7] <> 53) then exit(drIgnore);
    if not IPEqual(@packet[2], @server[0]) then exit(drIgnore);
    data := PChar(@packet[UDP_HEADER]);
    dec(length, UDP_HEADER);
    if WordAt(data, 0) <> id then exit(drIgnore);
    flags := WordAt(data, 2);
    if ((flags and $F800) <> $8000) or (WordAt(data, 4) <> 1) then exit(drIgnore);
    offset := DNS_HEADER;
    if not ReadName(data, length, offset, question) or (length - offset < 4) then exit(drIgnore);
    if not stringEquals(@question[0], name) or (WordAt(data, offset) <> QUERY_TYPE) or
       (WordAt(data, offset + 2) <> DNS_CLASS) then exit(drIgnore);
    inc(offset, 4);
    if (flags and $0200) <> 0 then exit(drRetry);
    if (flags and $F) = 3 then begin
        SetAnswer(answer, 'not found'#10, 0);
        exit(drAnswer);
    end;
    if (flags and $F) <> 0 then exit(drRetry);
    if not ReadRecords(data, length, offset, WordAt(data, 6), name, answer) then exit(drIgnore);
    ParseReply := drAnswer;
end;

function OpenUDP(var receive, transmit : TFileHandle) : Boolean;
var
    bind : TFileHandle;
    root : array[0..32] of Char;
    path : PChar;
    count : uint32;
begin
    receive := 0;
    transmit := 0;
    bind := OpenFile('/dev/net/protocol/udp/bind', omRead, nil);
    if bind = 0 then exit(false);
    count := ReadFile(bind, 0, PUInt8(@root[0]), SizeOf(root) - 1);
    if count <> 0 then begin
        root[count - 1] := #0;
        path := stringConcat(@root[0], 'rx');
        receive := OpenFile(path, omRead, nil);
        kfree(void(path));
        path := stringConcat(@root[0], 'tx');
        transmit := OpenFile(path, omWrite, nil);
        kfree(void(path));
    end;
    CloseFile(bind);
    OpenUDP := (receive <> 0) and (transmit <> 0);
end;

function NextServer(var text : PChar; var server : TIPv4Address) : Boolean;
var
    address : array[0..15] of Char;
    size : uint32;
begin
    if text^ = #0 then exit(false);
    size := 0;
    while not (text^ in [#0, #10]) do begin
        if size >= High(address) then exit(false);
        address[size] := text^;
        inc(text);
        inc(size);
    end;
    if text^ = #10 then inc(text);
    address[size] := #0;
    NextServer := ParseIPv4Address(@address[0], server);
end;

procedure CaptureWrite(status : TError; context : Pointer);
begin
    PError(context)^ := status;
end;

function QueryServer(receive, transmit : TFileHandle; name : PChar; timeout : uint32;
                     const server : TIPv4Address; var answer : TDNSAnswer) : Boolean;
var
    packet : TDNSPacket;
    count, size, written : uint32;
    id : uint16;
    rxRevision, txRevision, deadline : uint64;
    status : TError;
    resultCode : TDNSReply;
begin
    id := rand16;
    size := BuildQuery(name, server, id, packet);
    deadline := ChangeDeadlineAfter(timeout);
    repeat
        if GetChangeRevision(transmit, csObject, txRevision) <> eNone then exit(false);
        status := eIOError;
        written := 0;
        WriteFileAsync(transmit, 0, @packet[0], size, @written, @CaptureWrite, @status);
        if (status = eNone) and (written = size) then break;
        if status = eQueueFull then begin
            if AwaitChange(transmit, csObject, txRevision, deadline) <> eNone then exit(false);
        end else if status = eDeviceNotReady then proc_sleep_ms(50)
        else exit(false);
        if CurrentProcess^.PendingMsg in [smTerminate, smKill] then exit(false);
    until Counters.c64 >= deadline;
    if (status <> eNone) or (written <> size) then exit(false);
    rxRevision := 0;
    while AwaitChange(receive, csObject, rxRevision, deadline) = eNone do begin
        count := ReadFile(receive, 0, @packet[0], SizeOf(packet));
        resultCode := ParseReply(packet, count, name, server, id, answer);
        if resultCode = drAnswer then exit(true);
        if (resultCode = drRetry) or (Counters.c64 >= deadline) then break;
    end;
    QueryServer := false;
end;

procedure Resolve(name, nameservers : PChar; timeout, maxAttempts : uint32; var answer : TDNSAnswer);
var
    server : TIPv4Address;
    receive, transmit : TFileHandle;
    attempts : uint32;
begin
    if (timeout = 0) or (maxAttempts = 0) then begin
        SetAnswer(answer, 'invalid DNS settings'#10, 0);
        exit;
    end;
    if nameservers^ = #0 then begin
        SetAnswer(answer, 'no nameservers'#10, 0);
        exit;
    end;
    SetAnswer(answer, 'upstream unavailable'#10, 0);
    if OpenUDP(receive, transmit) then begin
        for attempts := 1 to maxAttempts do begin
            if CurrentProcess^.PendingMsg in [smTerminate, smKill] then break;
            if not NextServer(nameservers, server) then break;
            if QueryServer(receive, transmit, name, timeout, server, answer) then break;
            SetAnswer(answer, 'upstream unavailable'#10, 0);
        end;
    end;
    if transmit <> 0 then CloseFile(transmit);
    if receive <> 0 then CloseFile(receive);
end;

end.
