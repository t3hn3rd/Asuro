unit svc.dnsd;

interface

implementation

uses
    driver.storage.vfs.types,
    arch.x86.bda,
    boot.mgr,
    core.ds.lists,
    core.strings,
    core.util,
    driver.net.types,
    driver.net.config,
    driver.net.util,
    driver.storage.fs.event,
    driver.storage.fs.registry,
    driver.storage.types,
    driver.storage.vfs,
    io.syslog,
    memory.heap,
    proc.mgr,
    proc.types,
    svc.dnsd.resolver;

const
    MOUNT_PATH = '/dev/net/protocol/dns';
    EVENT_PATH = '/dev/event/svc.dnsd';
    SOURCE_PATH = '/cfg/asuro/net/protocol/dns/automatic.bool';
    MANUAL_PATH = '/cfg/asuro/net/protocol/dns/nameservers.txt';
    DHCP_PATH = '/dev/net/protocol/dhcp/nameservers';
    LIST_CAPACITY = DHCP_MAX_NAMESERVERS * 16;
    DHCP_REOPEN_MS = 250;
    MAX_PENDING = 64;
    ANSWER_CAPACITY = 512;
    CLOCK_HZ = 1024;
    FAILURE_VISIBLE_MS = 5000;

type
    TNameserverText = array[0..LIST_CAPACITY] of Char;
    PDNSResult = ^TDNSResult;
    TDNSResult = record
        Answer : TDNSAnswer;
        References : uint32;
        Ready, Detached, Stale : Boolean;
        Expires, Order : uint64;
    end;
    PDNSLabel = ^TDNSLabel;
    TDNSLabel = record
        Next, Parent : PDNSLabel;
        Length : uint32;
        Name : array[0..63] of Char;
        ResultFile : PDNSResult;
    end;

var
    filesystem : TFilesystem;
    volume : TStorage_Volume;
    sourceToken, nameserverToken, manualToken : uint8;
    sourceRevision, nameserverRevision, manualRevision : uint64;
    automatic : Boolean = true;
    effectiveList, configuredList : TNameserverText;
    labels : PDNSLabel;
    queueToken : uint8;
    queueRevision : uint64;
    pendingCount : uint32;
    queryTimeout, maxAttempts : uint32;

function LockDNS : uint32;
var
    flags : uint32;
begin
    asm
        pushfd
        cli
        pop flags
    end;
    LockDNS := flags;
end;

procedure UnlockDNS(flags : uint32);
begin
    asm
        push flags
        popfd
    end;
end;

procedure DetachResult(node : PDNSLabel; stale : Boolean);
var
    entry : PDNSResult;
begin
    entry := node^.ResultFile;
    if entry = nil then exit;
    node^.ResultFile := nil;
    if not entry^.Ready then dec(pendingCount);
    entry^.Detached := true;
    entry^.Stale := stale;
    if stale then NotifyChange(entry);
    if entry^.References = 0 then kfree(void(entry));
end;

procedure InvalidateAnswers;
var
    node : PDNSLabel;
begin
    node := labels;
    while node <> nil do begin
        if (node^.ResultFile <> nil) and node^.ResultFile^.Ready then DetachResult(node, true);
        node := node^.Next;
    end;
end;

function NormalizeNameservers(input : PChar; length : uint32; var normalized : TNameserverText) : Boolean;
var
    offset, start, count : uint32;
    address : TIPv4Address;
    token : array[0..15] of Char;
    output : PChar;
begin
    offset := 0;
    count := 0;
    output := @normalized[0];
    while offset < length do begin
        if input[offset] in [' ', #9, #10, #13, ','] then begin
            inc(offset);
            continue;
        end;
        start := offset;
        while (offset < length) and not (input[offset] in [' ', #9, #10, #13, ',']) do inc(offset);
        if (offset - start >= SizeOf(token)) or (count = DHCP_MAX_NAMESERVERS) then exit(false);
        memcpy(uint32(input) + start, uint32(@token[0]), offset - start);
        token[offset - start] := #0;
        if stringSize(@token[0]) <> offset - start then exit(false);
        if not ParseIPv4Address(@token[0], address) or IPEqual(@address[0], @NULL_IP[0]) then exit(false);
        inc(output, FormatIPv4Address(address, output));
        output^ := #10;
        inc(output);
        inc(count);
    end;
    output^ := #0;
    NormalizeNameservers := true;
end;

function ReadRegistry(path : PChar; buffer : PUInt8; capacity : uint32) : uint32;
var
    handle : TFileHandle;
begin
    handle := OpenFile(path, omRead, nil);
    if handle = 0 then exit(0);
    ReadRegistry := ReadFile(handle, 0, buffer, capacity);
    CloseFile(handle);
end;

function SaveRegistry(path : PChar; buffer : PUInt8; length : uint32) : Boolean;
var
    handle : TFileHandle;
begin
    handle := OpenFile(path, omWrite, nil);
    if handle = 0 then exit(false);
    SaveRegistry := WriteFile(handle, 0, buffer, length) = length;
    CloseFile(handle);
end;

procedure RefreshConfiguration(registry : TWatchHandle; dhcp : TFileHandle);
var
    flags : uint32;
    raw, manual, selected : TNameserverText;
    flag : uint8;
    length, timeout, attempts : uint32;
    before, after : uint64;
    wantAutomatic, nameserversChanged : Boolean;
begin
    if GetChangeRevision(registry, csSubtree, before) <> eNone then exit;
    if not ReadNetworkNumber('/cfg/asuro/net/protocol/dns/query-timeout-ms.u32', 4, timeout) or
       not ReadNetworkNumber('/cfg/asuro/net/protocol/dns/max-attempts.u8', 1, attempts) or
       (timeout = 0) or (timeout > 60000) or (attempts = 0) or (attempts > DHCP_MAX_NAMESERVERS) then begin
        if CurrentProcess^.PendingMsg in [smTerminate, smKill] then exit;
        if (queryTimeout <> 0) or (maxAttempts <> 0) then
            io.syslog.logln('dnsd', 'Missing or invalid resolver settings.');
        queryTimeout := 0;
        maxAttempts := 0;
        exit;
    end;
    if (ReadRegistry(SOURCE_PATH, @flag, 1) <> 1) or (flag > 1) then exit;
    wantAutomatic := flag = 1;
    length := ReadRegistry(MANUAL_PATH, PUInt8(@raw[0]), SizeOf(raw));
    if not NormalizeNameservers(@raw[0], length, manual) then exit;
    if GetChangeRevision(registry, csSubtree, after) <> eNone then exit;
    if before <> after then exit;

    selected := manual;
    if wantAutomatic then begin
        length := 0;
        if dhcp <> 0 then length := ReadFile(dhcp, 0, PUInt8(@raw[0]), SizeOf(raw));
        if not NormalizeNameservers(@raw[0], length, selected) then selected[0] := #0;
    end;

    flags := LockDNS;
    queryTimeout := timeout;
    maxAttempts := attempts;
    if automatic <> wantAutomatic then begin
        automatic := wantAutomatic;
        inc(sourceRevision);
        NotifyChange(@sourceToken);
    end;
    if not stringEquals(@configuredList[0], @manual[0]) then begin
        memcpy(uint32(@manual[0]), uint32(@configuredList[0]), stringSize(@manual[0]) + 1);
        inc(manualRevision);
        NotifyChange(@manualToken);
    end;
    nameserversChanged := not stringEquals(@effectiveList[0], @selected[0]);
    if nameserversChanged then begin
        memcpy(uint32(@selected[0]), uint32(@effectiveList[0]), stringSize(@selected[0]) + 1);
        inc(nameserverRevision);
        InvalidateAnswers;
        NotifyChange(@nameserverToken);
    end;
    UnlockDNS(flags);
    if nameserversChanged then PublishEvent(EVENT_PATH, 'dns.nameservers.changed');
end;

function IsRoot(path : PChar) : Boolean;
begin
    IsRoot := (path = nil) or (path^ = #0) or stringEquals(path, '/');
end;

function ControlText(name : PChar) : PChar;
begin
    if stringEquals(name, 'nameservers') then exit(@effectiveList[0]);
    if stringEquals(name, 'manual-nameservers') then exit(@configuredList[0]);
    if not stringEquals(name, 'source') then exit(nil);
    if automatic then exit('automatic');
    ControlText := 'manual';
end;

function DNSFileSize(mount : PStorage_Volume; directory, name : PChar) : uint32;
var
    flags : uint32;
begin
    if stringEquals(name, '@') then exit(ANSWER_CAPACITY);
    if not IsRoot(directory) then exit(0);
    flags := LockDNS;
    DNSFileSize := stringSize(ControlText(name));
    UnlockDNS(flags);
end;

function LowerLabel(value : Char) : Char;
begin
    if value in ['A'..'Z'] then exit(Char(Ord(value) + 32));
    LowerLabel := value;
end;

function FindLabel(parent : PDNSLabel; text : PChar; size : uint32) : PDNSLabel;
var
    node : PDNSLabel;
    index : uint32;
begin
    node := labels;
    while node <> nil do begin
        if (node^.Parent = parent) and (node^.Length = size) then begin
            index := 0;
            while (index < size) and (node^.Name[index] = LowerLabel(text[index])) do inc(index);
            if index = size then exit(node);
        end;
        node := node^.Next;
    end;
    FindLabel := nil;
end;

function ResolveDirectory(path : PChar; var parent : PDNSLabel; var pathLength : uint32) : Boolean;
var
    part : PChar;
    size : uint32;
begin
    parent := nil;
    pathLength := 0;
    if path = nil then exit(true);
    while path^ = '/' do inc(path);
    while path^ <> #0 do begin
        part := path;
        size := 0;
        while not (path^ in ['/', #0]) do begin
            inc(path);
            inc(size);
        end;
        if size = 0 then exit(false);
        parent := FindLabel(parent, part, size);
        if parent = nil then exit(false);
        if pathLength <> 0 then inc(pathLength);
        inc(pathLength, size);
        if path^ = '/' then inc(path);
    end;
    ResolveDirectory := true;
end;

function AddLabel(directory, name : PChar) : TError;
var
    parent, node : PDNSLabel;
    size, pathLength, index : uint32;
begin
    size := stringSize(name);
    if (size = 0) or (size > 63) then exit(eInvalidFileName);
    if (name[0] = '-') or (name[size - 1] = '-') then exit(eInvalidFileName);
    for index := 0 to size - 1 do
        if not (name[index] in ['a'..'z', 'A'..'Z', '0'..'9', '-']) then exit(eInvalidFileName);
    if not ResolveDirectory(directory, parent, pathLength) then exit(eDirectoryDoesNotExist);
    if pathLength <> 0 then inc(pathLength);
    if pathLength + size > 253 then exit(eFilenameTooLong);
    if FindLabel(parent, name, size) <> nil then exit(eDirectoryAlreadyExists);
    node := PDNSLabel(kalloc(SizeOf(TDNSLabel)));
    if node = nil then exit(eOutOfMemory);
    node^.Parent := parent;
    node^.Length := size;
    node^.ResultFile := nil;
    for index := 0 to size - 1 do node^.Name[index] := LowerLabel(name[index]);
    node^.Name[size] := #0;
    if (parent = nil) and (ControlText(@node^.Name[0]) <> nil) then begin
        kfree(void(node));
        exit(eAlreadyExists);
    end;
    node^.Next := labels;
    labels := node;
    AddLabel := eNone;
end;

procedure CreateDNSDirectory(mount : PStorage_Volume; directory, name : PChar;
                             attributes : uint32; status : PUInt32);
var
    flags : uint32;
    resultCode : TError;
begin
    flags := LockDNS;
    resultCode := AddLabel(directory, name);
    UnlockDNS(flags);
    if status <> nil then status^ := Ord(resultCode);
end;

procedure AddEntry(entries : PLinkedListBase; name : PChar; kind : TDirectory_Entry_Type; size : uint32);
var
    entry : PDirectory_Entry;
begin
    entry := PDirectory_Entry(LL_Add(entries));
    if entry = nil then exit;
    memset(uint32(entry), 0, SizeOf(TDirectory_Entry));
    entry^.fileName := stringCopy(name);
    entry^.entryType := kind;
    entry^.fileSize := size;
end;

function ListDNS(mount : PStorage_Volume; directory : PChar; status : PUInt32) : PLinkedListBase;
var
    flags : uint32;
    entries : PLinkedListBase;
    parent, node : PDNSLabel;
    pathLength : uint32;
begin
    if status <> nil then status^ := Ord(eDirectoryDoesNotExist);
    flags := LockDNS;
    if not ResolveDirectory(directory, parent, pathLength) then begin
        UnlockDNS(flags);
        exit(nil);
    end;
    entries := LL_New(SizeOf(TDirectory_Entry));
    if entries = nil then begin
        UnlockDNS(flags);
        if status <> nil then status^ := Ord(eOutOfMemory);
        exit(nil);
    end;
    if parent = nil then begin
        AddEntry(entries, 'source', fileEntry, stringSize(ControlText('source')));
        AddEntry(entries, 'nameservers', fileEntry, stringSize(@effectiveList[0]));
        AddEntry(entries, 'manual-nameservers', fileEntry, stringSize(@configuredList[0]));
    end else if parent^.ResultFile <> nil then begin
        if parent^.ResultFile^.Ready then
            AddEntry(entries, '@', fileEntry, stringSize(@parent^.ResultFile^.Answer.Text[0]))
        else AddEntry(entries, '@', fileEntry, 0);
    end;
    node := labels;
    while node <> nil do begin
        if node^.Parent = parent then AddEntry(entries, @node^.Name[0], directoryEntry, 0);
        node := node^.Next;
    end;
    UnlockDNS(flags);
    if status <> nil then status^ := Ord(eNone);
    ListDNS := entries;
end;

function OpenResult(directory : PChar; allowCreate : Boolean) : Pointer;
var
    node : PDNSLabel;
    entry : PDNSResult;
    pathLength : uint32;
begin
    if not ResolveDirectory(directory, node, pathLength) or (node = nil) then exit(nil);
    entry := node^.ResultFile;
    if (entry <> nil) and entry^.Ready and (entry^.Expires <= Counters.c64) then begin
        DetachResult(node, false);
        entry := nil;
    end;
    if (entry = nil) and allowCreate and (pendingCount < MAX_PENDING) then begin
        entry := PDNSResult(kalloc(SizeOf(TDNSResult)));
        if entry = nil then exit(nil);
        memset(uint32(entry), 0, SizeOf(TDNSResult));
        node^.ResultFile := entry;
        inc(pendingCount);
        inc(queueRevision);
        entry^.Order := queueRevision;
        NotifyChange(@queueToken);
    end;
    if entry <> nil then inc(entry^.References);
    OpenResult := entry;
end;

function OpenDNS(mount : PStorage_Volume; directory, name : PChar;
                 allowCreate : Boolean; var size : uint32) : Pointer;
var
    flags : uint32;
begin
    if stringEquals(name, '@') then begin
        size := ANSWER_CAPACITY;
        flags := LockDNS;
        OpenDNS := OpenResult(directory, allowCreate);
        UnlockDNS(flags);
        exit;
    end;
    if not IsRoot(directory) then exit(nil);
    size := DNSFileSize(mount, directory, name);
    if stringEquals(name, 'nameservers') then exit(@nameserverToken);
    if stringEquals(name, 'manual-nameservers') then exit(@manualToken);
    if stringEquals(name, 'source') then begin
        exit(@sourceToken);
    end;
    OpenDNS := nil;
end;

function ControlHandle(context : Pointer) : Boolean;
begin
    ControlHandle := (context = @sourceToken) or (context = @nameserverToken) or (context = @manualToken);
end;

procedure CloseDNS(context : Pointer);
var
    flags : uint32;
    entry : PDNSResult;
begin
    if ControlHandle(context) then exit;
    entry := PDNSResult(context);
    flags := LockDNS;
    dec(entry^.References);
    if (entry^.References = 0) and entry^.Detached then kfree(void(entry));
    UnlockDNS(flags);
end;

function OpenDNSDirectory(mount : PStorage_Volume; path : PChar; var context : Pointer) : TError;
var
    flags : uint32;
    node : PDNSLabel;
    pathLength : uint32;
begin
    context := nil;
    flags := LockDNS;
    if ResolveDirectory(path, node, pathLength) then begin
        if node = nil then context := @queueToken else context := node;
        OpenDNSDirectory := eNone;
    end else OpenDNSDirectory := eDirectoryDoesNotExist;
    UnlockDNS(flags);
end;

function ReadControl(mount : PStorage_Volume; directory, name : PChar;
                 offset : uint32; buffer : PUInt32; length : uint32; context : Pointer) : uint32;
var
    flags : uint32;
    text : PChar;
    count : uint32;
begin
    count := 0;
    flags := LockDNS;
    if context = @nameserverToken then text := @effectiveList[0]
    else if context = @manualToken then text := @configuredList[0]
    else if automatic then text := 'automatic'
    else text := 'manual';
    if offset < stringSize(text) then begin
        count := stringSize(text) - offset;
        if count > length then count := length;
        if count <> 0 then memcpy(uint32(text) + offset, uint32(buffer), count);
    end;
    UnlockDNS(flags);
    ReadControl := count;
end;

procedure ReadDNS(mount : PStorage_Volume; directory, name : PChar;
                  offset : uint32; buffer : PUInt32; length : uint32; context : Pointer;
                  bytesRead : PUInt32; callback : TIOCallback; callbackData : Pointer);
var
    flags : uint32;
    entry : PDNSResult;
    count : uint32;
    status : TError;
begin
    status := eNone;
    count := 0;
    if ControlHandle(context) then count := ReadControl(mount, directory, name, offset, buffer, length, context)
    else begin
        entry := PDNSResult(context);
        flags := LockDNS;
        if entry^.Stale then status := eFileDoesNotExist
        else if not entry^.Ready then status := eNoFreeSlot
        else if offset < stringSize(@entry^.Answer.Text[0]) then begin
            count := stringSize(@entry^.Answer.Text[0]) - offset;
            if count > length then count := length;
            if count <> 0 then memcpy(uint32(@entry^.Answer.Text[0]) + offset, uint32(buffer), count);
        end;
        UnlockDNS(flags);
    end;
    if bytesRead <> nil then bytesRead^ := count;
    if callback <> nil then callback(status, callbackData);
end;

function UpdateSetting(buffer : PUInt32; length : uint32; context : Pointer) : TError;
var
    normalized : TNameserverText;
    text : array[0..15] of Char;
    size : uint32;
    flag : uint8;
begin
    if context = @sourceToken then begin
        if (length = 0) or (length >= SizeOf(text)) then exit(eInvalidArgument);
        memcpy(uint32(buffer), uint32(@text[0]), length);
        text[length] := #0;
        if stringSize(@text[0]) <> length then exit(eInvalidArgument);
        size := length;
        while (size > 0) and (text[size - 1] in [' ', #9, #10, #13]) do dec(size);
        text[size] := #0;
        if stringEquals(@text[0], 'automatic') then flag := 1
        else if stringEquals(@text[0], 'manual') then flag := 0
        else exit(eInvalidArgument);
        if not SaveRegistry(SOURCE_PATH, @flag, 1) then exit(eIOError);
    end else begin
        if (length > LIST_CAPACITY) or not NormalizeNameservers(PChar(buffer), length, normalized) then exit(eInvalidArgument);
        size := stringSize(@normalized[0]);
        if size = 0 then begin
            normalized[0] := #10;
            size := 1;
        end;
        if not SaveRegistry(MANUAL_PATH, PUInt8(@normalized[0]), size) then exit(eIOError);
    end;
    UpdateSetting := eNone;
end;

procedure WriteDNS(mount : PStorage_Volume; directory, name : PChar;
                   offset : uint32; buffer : PUInt32; length : uint32; context : Pointer;
                   bytesWritten : PUInt32; callback : TIOCallback; callbackData : Pointer);
var
    status : TError;
begin
    if not ControlHandle(context) then status := eReadOnly
    else if (offset <> 0) or (buffer = nil) then status := eInvalidArgument
    else status := UpdateSetting(buffer, length, context);
    if bytesWritten <> nil then begin
        bytesWritten^ := 0;
        if status = eNone then bytesWritten^ := length;
    end;
    if callback <> nil then callback(status, callbackData);
end;

function QueryDNS(mount : PStorage_Volume; directory : Boolean; context : Pointer;
                  scope : TChangeScope; var source : Pointer; var revision : uint64; var readable : Boolean) : TError;
begin
    if (scope <> csObject) or (context = nil) then exit(eNotSupported);
    source := context;
    readable := false;
    if directory then begin
        if context <> @queueToken then exit(eNotSupported);
        revision := queueRevision;
    end else if context = @nameserverToken then revision := nameserverRevision
    else if context = @manualToken then revision := manualRevision
    else if context = @sourceToken then revision := sourceRevision
    else begin
        revision := 0;
        readable := PDNSResult(context)^.Ready or PDNSResult(context)^.Stale;
    end;
    QueryDNS := eNone;
end;

function PendingLookup(var deadline : uint64) : PDNSLabel;
var
    flags : uint32;
    node : PDNSLabel;
    entry : PDNSResult;
    now : uint64;
begin
    PendingLookup := nil;
    deadline := 0;
    now := Counters.c64;
    flags := LockDNS;
    node := labels;
    while node <> nil do begin
        entry := node^.ResultFile;
        if entry <> nil then begin
            if entry^.Ready then begin
                if entry^.Expires <= now then DetachResult(node, false)
                else if (deadline = 0) or (entry^.Expires < deadline) then deadline := entry^.Expires;
            end else if (PendingLookup = nil) or (entry^.Order < PendingLookup^.ResultFile^.Order) then
                PendingLookup := node;
        end;
        node := node^.Next;
    end;
    UnlockDNS(flags);
end;

procedure ResolveLookup(node : PDNSLabel; registry : TWatchHandle; dhcp : TFileHandle);
var
    flags : uint32;
    entry : PDNSResult;
    name : array[0..253] of Char;
    cursor : PChar;
    answer : TDNSAnswer;
    observedRevision : uint64;
begin
    entry := node^.ResultFile;
    cursor := @name[0];
    while node <> nil do begin
        memcpy(uint32(@node^.Name[0]), uint32(cursor), node^.Length);
        inc(cursor, node^.Length);
        node := node^.Parent;
        if node <> nil then begin
            cursor^ := '.';
            inc(cursor);
        end;
    end;
    cursor^ := #0;
    observedRevision := nameserverRevision;
    svc.dnsd.resolver.Resolve(@name[0], @effectiveList[0], queryTimeout, maxAttempts, answer);
    if CurrentProcess^.PendingMsg in [smTerminate, smKill] then exit;
    RefreshConfiguration(registry, dhcp);
    if observedRevision <> nameserverRevision then exit;
    flags := LockDNS;
    entry^.Answer := answer;
    entry^.Ready := true;
    if (answer.TTL = 0) and not (answer.Text[0] in ['0'..'9']) then
        entry^.Expires := ChangeDeadlineAfter(FAILURE_VISIBLE_MS)
    else entry^.Expires := Counters.c64 + uint64(answer.TTL) * CLOCK_HZ;
    dec(pendingCount);
    NotifyChange(entry);
    UnlockDNS(flags);
end;

procedure Run(context : PProcessContext; registry, root : TWatchHandle);
var
    watches : array[0..2] of TChangeWatch;
    dhcp : TFileHandle;
    status : TError;
    selected : sint32;
    deadline, reopen : uint64;
    lookup : PDNSLabel;
begin
    watches[0].Handle := registry;
    watches[0].Scope := csSubtree;
    if GetChangeRevision(registry, csSubtree, watches[0].Revision) <> eNone then begin
        io.syslog.logln('dnsd', 'Could not watch the settings registry.');
        exit;
    end;
    watches[1].Handle := root;
    watches[1].Scope := csObject;
    if GetChangeRevision(root, csObject, watches[1].Revision) <> eNone then exit;
    PublishEvent(EVENT_PATH, 'ready');
    dhcp := 0;
    while context^.PendingMsg <> smTerminate do begin
        if dhcp = 0 then begin
            dhcp := OpenFile(DHCP_PATH, omRead, nil);
            if dhcp <> 0 then begin
                watches[2].Handle := dhcp;
                watches[2].Scope := csObject;
                if GetChangeRevision(dhcp, csObject, watches[2].Revision) <> eNone then begin
                    CloseFile(dhcp);
                    dhcp := 0;
                end;
            end;
        end;
        RefreshConfiguration(registry, dhcp);
        lookup := PendingLookup(deadline);
        if lookup <> nil then begin
            ResolveLookup(lookup, registry, dhcp);
            continue;
        end;
        if dhcp <> 0 then begin
            status := AwaitChanges(watches, deadline, selected);
            if (status <> eNone) and (selected = 2) then begin
                CloseFile(dhcp);
                dhcp := 0;
                continue;
            end;
        end else begin
            reopen := ChangeDeadlineAfter(DHCP_REOPEN_MS);
            if (deadline = 0) or (deadline > reopen) then deadline := reopen;
            status := AwaitChanges(Slice(watches, 2), deadline, selected);
        end;
        if (status <> eNone) and (status <> eIOTimeout) then break;
    end;
    if dhcp <> 0 then CloseFile(dhcp);
end;

procedure Main(context : PProcessContext);
var
    revision : uint64;
    registry, root : TWatchHandle;
    node : PDNSLabel;
begin
    if CreateDirectory(EVENT_PATH, nil) <> eNone then exit;
    if not (DeclareEvent(EVENT_PATH, 'ready', true) and
            DeclareEvent(EVENT_PATH, 'dns.nameservers.changed', false)) then
        io.syslog.logln('dnsd', 'Could not declare resolver events.');
    if WaitRegistryDiscovery(EVENT_PATH, 0) then begin
        WatchDirectory('/cfg', csSubtree, registry, revision);
        if registry <> 0 then begin
            if mountVolume(MOUNT_PATH, @volume) = pvRegistered then begin
                io.syslog.logln('dnsd', 'Mounted /dev/net/protocol/dns.');
                WatchDirectory(MOUNT_PATH, csObject, root, revision);
                if root <> 0 then begin
                    Run(context, registry, root);
                    UnwatchDirectory(root);
                end;
                while not InvalidateMountedVolume(@volume, MOUNT_PATH) do proc_sleep_ms(1);
                while labels <> nil do begin
                    node := labels;
                    labels := node^.Next;
                    DetachResult(node, true);
                    kfree(void(node));
                end;
            end else io.syslog.logln('dnsd', 'Could not mount /dev/net/protocol/dns.');
            UnwatchDirectory(registry);
        end else io.syslog.logln('dnsd', 'Settings registry unavailable.');
    end;
    DeleteItem(EVENT_PATH, itDirectory, nil);
end;

procedure Init;
begin
    filesystem.sName := 'dns';
    filesystem.readDirCallback := @ListDNS;
    filesystem.createDirCallback := @CreateDNSDirectory;
    filesystem.openFileModeCallback := @OpenDNS;
    filesystem.openDirectoryCallback := @OpenDNSDirectory;
    filesystem.closeFileCallback := @CloseDNS;
    filesystem.fileSizeCallback := @DNSFileSize;
    filesystem.readOffsetAsyncCallback := @ReadDNS;
    filesystem.writeOffsetAsyncCallback := @WriteDNS;
    filesystem.queryChangeCallback := @QueryDNS;
    volume.filesystem := @filesystem;
    volume.lifecycleFlags := STORAGE_VOLUME_FLAG_DEVICELESS;
    if proc.mgr.create('dnsd', @Main, nil, 2) = nil then
        io.syslog.logln('dnsd', 'Could not start DNS service.');
end;

initialization
    boot.mgr.registerBoot('svc.dnsd', @Init, 'DNS Service', 'svc.netd');

end.
