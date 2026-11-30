unit app.netinfo;

interface

implementation

uses
    core.ds.hashmap,
    core.strings,
    driver.storage.vfs,
    driver.net.config,
    io.stdio,
    memory.heap,
    proc.virtual;

type
    PARPDisplay = ^TARPDisplay;
    TARPDisplay = record
        Output : POutBuf;
        Count : uint32;
    end;

var
    ifconfigExecutable, arpExecutable : TVirtualExecutable;

function ReadTextHandle(handle : TFileHandle; buffer : PChar; capacity : uint32) : Boolean;
var
    count : uint32;
begin
    if handle = 0 then exit(false);
    count := ReadFile(handle, 0, PUInt8(buffer), capacity - 1);
    buffer[count] := #0;
    CloseFile(handle);
    ReadTextHandle := count <> 0;
end;

function ReadText(path : PChar; buffer : PChar; capacity : uint32) : Boolean;
begin
    ReadText := ReadTextHandle(OpenFile(path, omRead, nil), buffer, capacity);
end;

function WriteText(path, value : PChar) : Boolean;
var
    handle : TFileHandle;
    length : uint32;
begin
    handle := OpenFile(path, omWrite, nil);
    if handle = 0 then exit(false);
    length := stringSize(value);
    WriteText := (length <> 0) and (WriteFile(handle, 0, PUInt8(value), length) = length);
    CloseFile(handle);
end;

procedure PrintField(stdout_buf : POutBuf; labelText, path : PChar);
var
    value : array[0..31] of Char;
begin
    bufWriteStr(stdout_buf, labelText);
    if ReadText(path, @value[0], SizeOf(value)) then bufWriteStrLn(stdout_buf, @value[0])
    else bufWriteStrLn(stdout_buf, 'unavailable');
end;

procedure IFConfig(params : PParamList; stdin_buf, stdout_buf, stderr_buf : POutBuf);
var
    value, next : PChar;
    index : uint32;
    applied : Boolean;
    mac : array[0..17] of Char;
begin
    if ParamCount(params) = 0 then begin
        bufWriteStr(stdout_buf, '   MAC:     ');
        if ReadTextHandle(OpenSelectedAdapterFile('mac', omRead), @mac[0], SizeOf(mac)) then bufWriteStrLn(stdout_buf, @mac[0])
        else bufWriteStrLn(stdout_buf, 'unavailable');
        PrintField(stdout_buf, '   IPv4:    ', '/dev/net/protocol/ipv4/address');
        PrintField(stdout_buf, '   Gateway: ', '/dev/net/protocol/ipv4/gateway');
        PrintField(stdout_buf, '   Netmask: ', '/dev/net/protocol/ipv4/netmask');
        PrintField(stdout_buf, '   NetUP:   ', '/dev/net/protocol/ipv4/up');
        exit;
    end;
    if (ParamCount(params) = 2) and stringEquals(GetParam(0, params), 'driver.net') then
        applied := WriteText('/dev/net/protocol/ipv4/config', GetParam(1, params))
    else if (ParamCount(params) = 4) and stringEquals(GetParam(0, params), 'set') then begin
        value := stringCopy('set');
        for index := 1 to 3 do begin
            next := stringConcat(value, ' ');
            kfree(void(value));
            value := stringConcat(next, GetParam(index, params));
            kfree(void(next));
        end;
        applied := WriteText('/dev/net/protocol/ipv4/config', value);
        kfree(void(value));
    end else begin
        bufWriteStrLn(stderr_buf, 'Usage: IFCONFIG [set <ip> <gateway> <netmask> | driver.net up/down]');
        exit;
    end;
    if not applied then bufWriteStrLn(stderr_buf, 'Could not apply IPv4 configuration.');
end;

procedure PrintARPEntry(key : PChar; data, userData : void);
var
    display : PARPDisplay;
    path : PChar;
    ip : array[0..15] of Char;
    valid : Boolean;
begin
    if (key = nil) or (stringSize(key) <> 17) then exit;
    display := PARPDisplay(userData);
    path := stringConcat('/dev/net/protocol/arp/', key);
    valid := ReadText(path, @ip[0], SizeOf(ip));
    kfree(void(path));
    if not valid then exit;
    if display^.Count = 0 then bufWriteStrLn(display^.Output, 'MAC                IPv4');
    bufWriteStr(display^.Output, key);
    bufWriteStr(display^.Output, '  ');
    bufWriteStrLn(display^.Output, @ip[0]);
    inc(display^.Count);
end;

procedure ARP(params : PParamList; stdin_buf, stdout_buf, stderr_buf : POutBuf);
var
    entries : PHashMap;
    display : TARPDisplay;
begin
    if ParamCount(params) <> 0 then begin
        if WriteText('/dev/net/protocol/arp/request', GetParam(0, params)) then bufWriteStrLn(stdout_buf, 'ARP Request Sent.')
        else bufWriteStrLn(stderr_buf, 'Could not send ARP request.');
        exit;
    end;
    entries := GetDirectoryListingFrom('/dev/net/protocol/arp', '/');
    if entries = nil then begin
        bufWriteStrLn(stderr_buf, 'ARP cache unavailable.');
        exit;
    end;
    display.Output := stdout_buf;
    display.Count := 0;
    core.ds.hashmap.forEach(entries, @PrintARPEntry, void(@display));
    FreeDirectoryListing(entries);
    if display.Count = 0 then bufWriteStrLn(stdout_buf, 'No entries in ARP table.');
end;

initialization
    RegisterCommandExecutable(ifconfigExecutable, '/bin/cmd/ifconfig', 'ifconfig',
        'Usage: ifconfig [set <ip> <gateway> <netmask> | driver.net up/down]', @IFConfig);
    RegisterCommandExecutable(arpExecutable, '/bin/cmd/arp', 'arp',
        'Usage: arp [IPv4 address] - show the ARP table or send a request', @ARP);

end.
