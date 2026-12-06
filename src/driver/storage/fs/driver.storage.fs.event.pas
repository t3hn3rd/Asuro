unit driver.storage.fs.event;

interface

function DeclareEvent(endpoint, topic : PChar; retained : Boolean) : Boolean;
function PublishEvent(endpoint, topic : PChar) : Boolean;
procedure UnitTest;

implementation

uses
    driver.storage.vfs.types,
    boot.mgr,
    core.ds.lists,
    core.strings,
    core.util,
    driver.storage.types,
    driver.storage.vfs,
    io.syslog,
    memory.heap,
    proc.mgr,
    proc.types,
    test.harness;

function DeclareEvent(endpoint, topic : PChar; retained : Boolean) : Boolean;
var
    prefix, path, policy : PChar;
    handle : TFileHandle;
begin
    DeclareEvent := false;
    prefix := stringConcat(endpoint, '/pub/');
    if prefix = nil then exit;
    path := stringConcat(prefix, topic);
    kfree(void(prefix));
    if path = nil then exit;
    handle := OpenFile(path, omCreate, nil);
    kfree(void(path));
    if handle = 0 then exit;
    if retained then policy := 'retained' else policy := 'transient';
    DeclareEvent := WriteFile(handle, 0, PUInt8(policy), stringSize(policy)) =
                    stringSize(policy);
    CloseFile(handle);
end;

function PublishEvent(endpoint, topic : PChar) : Boolean;
var
    path : PChar;
    handle : TFileHandle;
begin
    PublishEvent := false;
    path := stringConcat(endpoint, '/queue');
    if path = nil then exit;
    handle := OpenFile(path, omWrite, nil);
    kfree(void(path));
    if handle = 0 then exit;
    PublishEvent := WriteFile(handle, 0, PUInt8(topic), stringSize(topic)) =
                    stringSize(topic);
    CloseFile(handle);
end;

type
    TEndpointVisitor = procedure(name : PChar; context : Pointer);
    TEventFile = (efQueue, efPublication, efSubscription, efOverflow, efOverride);

const
    MAX_ENDPOINTS = 64;
    MAX_ENDPOINT_NAME = 63;
    MAX_TOPIC_NAME = 63;
    MAX_QUALIFIED_NAME = MAX_ENDPOINT_NAME + 1 + MAX_TOPIC_NAME;
    QUEUE_CAPACITY = 32;

type
    TPolicy = (epInactive, epTransient, epRetained);
    PRule = ^TRule;
    PPRule = ^PRule;
    TRule = record
        Next : PRule;
        Name : array[0..MAX_QUALIFIED_NAME] of Char;
        Policy : TPolicy;
        Published : Boolean;
        ID : uint64;
    end;
    TEventName = array[0..MAX_QUALIFIED_NAME] of Char;
    PEndpoint = ^TEndpoint;
    TEndpoint = record
        Next : PEndpoint;
        Name : PChar;
        Owner : PProcessContext;
        Closed : Boolean;
        References : uint32;
        Publications, Subscriptions : PRule;
        Head, Count : uint32;
        Overflow : Boolean;
        Queue : array[0..QUEUE_CAPACITY - 1] of TEventName;
    end;
    POpenEvent = ^TOpenEvent;
    TOpenEvent = record
        Endpoint : PEndpoint;
        Kind : TEventFile;
        Name : TEventName;
        RuleID : uint64;
    end;

var
    endpoints : PEndpoint;
    endpointCount : uint32;
    nextRuleID : uint64;
    eventVolume : TStorage_Volume;
    filesystem : TFilesystem;

function Lock : uint32;
var
    flags : uint32;
begin
    { Keep the stack balanced before calling Pascal routines while locked. }
    asm
        pushfd
        cli
        pop flags
    end;
    Lock := flags;
end;

procedure Unlock(flags : uint32);
begin
    asm
        push flags
        popfd
    end;
end;

function ValidEndpointName(name : PChar) : Boolean;
var
    i : uint32;
begin
    if (name = nil) or (name^ = #0) or (name^ = '.') then exit(false);
    i := 0;
    while name[i] <> #0 do begin
        if (i = MAX_ENDPOINT_NAME) or
           not (name[i] in ['a'..'z', 'A'..'Z', '0'..'9', '_', '-', '.']) then
            exit(false);
        inc(i);
    end;
    ValidEndpointName := name[i - 1] <> '.';
end;

function FindEndpoint(name : PChar) : PEndpoint;
var
    endpoint : PEndpoint;
begin
    endpoint := endpoints;
    while endpoint <> nil do begin
        if stringEquals(endpoint^.Name, name) then exit(endpoint);
        endpoint := endpoint^.Next;
    end;
    FindEndpoint := nil;
end;

function CanAccess(endpoint : PEndpoint) : Boolean;
begin
    CanAccess := (endpoint^.Owner = nil) or (endpoint^.Owner = CurrentProcess);
end;

procedure ReleaseEndpoint(handle : void);
var
    endpoint : PEndpoint;
    link : ^PEndpoint;
    rule : PRule;
    flags : uint32;
begin
    endpoint := PEndpoint(handle);
    flags := Lock;
    link := @endpoints;
    while (link^ <> nil) and (link^ <> endpoint) do
        link := @link^^.Next;
    if link^ = endpoint then begin
        link^ := endpoint^.Next;
        dec(endpointCount);
    end;
    endpoint^.Closed := true;
    NotifyChange(endpoint);
    while endpoint^.Publications <> nil do begin
        rule := endpoint^.Publications;
        endpoint^.Publications := rule^.Next;
        kfree(void(rule));
    end;
    while endpoint^.Subscriptions <> nil do begin
        rule := endpoint^.Subscriptions;
        endpoint^.Subscriptions := rule^.Next;
        kfree(void(rule));
    end;
    if endpoint^.References = 0 then begin
        kfree(void(endpoint^.Name));
        kfree(handle);
    end;
    Unlock(flags);
end;

function CreateEndpoint(name : PChar) : TError;
var
    endpoint : PEndpoint;
    status : TError;
    length : uint32;
    flags : uint32;
begin
    if not ValidEndpointName(name) then exit(eInvalidFileName);
    if (CurrentProcess = nil) or (CurrentProcess^.Resources = nil) then
        exit(ePermissionDenied);
    endpoint := PEndpoint(kalloc(SizeOf(TEndpoint)));
    if endpoint = nil then exit(eOutOfMemory);
    memset(uint32(endpoint), 0, SizeOf(TEndpoint));
    length := stringSize(name);
    endpoint^.Name := PChar(kalloc(length + 1));
    if endpoint^.Name = nil then begin
        kfree(void(endpoint));
        exit(eOutOfMemory);
    end;
    memcpy(uint32(name), uint32(endpoint^.Name), length + 1);
    endpoint^.Owner := CurrentProcess;
    status := eNone;
    flags := Lock;
    if FindEndpoint(name) <> nil then
        status := eDirectoryAlreadyExists
    else if endpointCount >= MAX_ENDPOINTS then
        status := eDirectoryFull
    else begin
        bindResource(endpoint^.Owner, rkCustom, void(endpoint), @ReleaseEndpoint);
        endpoint^.Next := endpoints;
        endpoints := endpoint;
        inc(endpointCount);
    end;
    Unlock(flags);
    if status <> eNone then begin
        kfree(void(endpoint^.Name));
        kfree(void(endpoint));
    end;
    CreateEndpoint := status;
end;

function RemoveEndpoint(name : PChar) : TError;
var
    endpoint : PEndpoint;
    status : TError;
    flags : uint32;
begin
    flags := Lock;
    endpoint := FindEndpoint(name);
    if endpoint = nil then
        status := eDirectoryDoesNotExist
    else if not CanAccess(endpoint) then
        status := ePermissionDenied
    else begin
        if endpoint^.Owner = nil then ReleaseEndpoint(void(endpoint))
        else unbindResource(endpoint^.Owner, void(endpoint));
        status := eNone;
    end;
    Unlock(flags);
    RemoveEndpoint := status;
end;

function HasEndpoint(name : PChar) : Boolean;
var
    exists : Boolean;
    flags : uint32;
begin
    flags := Lock;
    exists := FindEndpoint(name) <> nil;
    Unlock(flags);
    HasEndpoint := exists;
end;

procedure ListEndpoints(visitor : TEndpointVisitor; context : Pointer);
var
    endpoint : PEndpoint;
    flags : uint32;
begin
    flags := Lock;
    endpoint := endpoints;
    while endpoint <> nil do begin
        visitor(endpoint^.Name, context);
        endpoint := endpoint^.Next;
    end;
    Unlock(flags);
end;

{ Each star can retry within its component, up to the colon or end of pattern. }
function MatchComponent(var pattern : PChar; value : PChar; stop : Char) : Boolean;
var
    star, retry : PChar;
begin
    star := nil;
    retry := nil;
    while value^ <> #0 do begin
        if pattern^ = '*' then begin
            inc(pattern);
            star := pattern;
            retry := value;
        end else if (pattern^ <> stop) and (pattern^ = value^) then begin
            inc(pattern);
            inc(value);
        end else begin
            if star = nil then exit(false);
            inc(retry);
            value := retry;
            pattern := star;
        end;
    end;
    while pattern^ = '*' do inc(pattern);
    MatchComponent := pattern^ = stop;
end;

function Matches(pattern, endpoint, topic : PChar) : Boolean;
var
    separator, i : uint32;
begin
    if (pattern = nil) or (endpoint = nil) or (topic = nil) then exit(false);
    separator := 0;
    i := 0;
    while pattern[i] <> #0 do begin
        if pattern[i] = ':' then begin
            if (i = 0) or (separator <> 0) then exit(false);
            separator := i;
        end;
        inc(i);
    end;
    if (separator = 0) or (separator + 1 = i) then exit(false);
    if not MatchComponent(pattern, endpoint, ':') then exit(false);
    inc(pattern);
    Matches := MatchComponent(pattern, topic, #0);
end;

function ValidPattern(name : PChar) : Boolean;
var
    i, separator : uint32;
begin
    separator := 0;
    i := 0;
    while name[i] <> #0 do begin
        if i = MAX_QUALIFIED_NAME then exit(false);
        if name[i] = ':' then begin
            if (i = 0) or (i > MAX_ENDPOINT_NAME) or (separator <> 0) then exit(false);
            separator := i;
        end else if not (name[i] in ['a'..'z', 'A'..'Z', '0'..'9', '_', '-', '.', '*']) then
            exit(false);
        inc(i);
    end;
    ValidPattern := (separator <> 0) and (i > separator + 1) and
        (i - separator - 1 <= MAX_TOPIC_NAME);
end;

function FindRule(rule : PRule; name : PChar) : PRule;
begin
    while rule <> nil do begin
        if stringEquals(@rule^.Name[0], name) then exit(rule);
        rule := rule^.Next;
    end;
    FindRule := nil;
end;

function Subscribed(endpoint : PEndpoint; publisher, topic : PChar) : Boolean;
var
    rule : PRule;
begin
    rule := endpoint^.Subscriptions;
    while rule <> nil do begin
        if Matches(@rule^.Name[0], publisher, topic) then exit(true);
        rule := rule^.Next;
    end;
    Subscribed := false;
end;

procedure Enqueue(endpoint : PEndpoint; publisher, topic : PChar);
var
    slot, prefix, length : uint32;
    target : PChar;
begin
    if endpoint^.Count = QUEUE_CAPACITY then begin
        endpoint^.Head := (endpoint^.Head + 1) mod QUEUE_CAPACITY;
        dec(endpoint^.Count);
        endpoint^.Overflow := true;
    end;
    slot := (endpoint^.Head + endpoint^.Count) mod QUEUE_CAPACITY;
    target := @endpoint^.Queue[slot][0];
    prefix := stringSize(publisher);
    length := stringSize(topic);
    memcpy(uint32(publisher), uint32(target), prefix);
    target[prefix] := ':';
    memcpy(uint32(topic), uint32(@target[prefix + 1]), length + 1);
    inc(endpoint^.Count);
    NotifyChange(endpoint);
end;

function Replay(endpoint : PEndpoint; pattern : PChar; deliver : Boolean) : Boolean;
var
    publisher : PEndpoint;
    rule : PRule;
    count : uint32;
begin
    count := endpoint^.Count;
    publisher := endpoints;
    while publisher <> nil do begin
        rule := publisher^.Publications;
        while rule <> nil do begin
            if (rule^.Policy = epRetained) and rule^.Published and
               Matches(pattern, publisher^.Name, @rule^.Name[0]) and
               not Subscribed(endpoint, publisher^.Name, @rule^.Name[0]) then begin
                if count = QUEUE_CAPACITY then exit(false);
                inc(count);
                if deliver then Enqueue(endpoint, publisher^.Name, @rule^.Name[0]);
            end;
            rule := rule^.Next;
        end;
        publisher := publisher^.Next;
    end;
    Replay := true;
end;

function RuleList(endpoint : PEndpoint; kind : TEventFile) : PPRule;
begin
    if kind = efPublication then RuleList := @endpoint^.Publications
    else RuleList := @endpoint^.Subscriptions;
end;

function PolicyText(policy : TPolicy) : PChar;
begin
    case policy of
        epTransient: PolicyText := 'transient';
        epRetained: PolicyText := 'retained';
    else
        PolicyText := '';
    end;
end;

function FileSize(endpoint : PEndpoint; name : PChar; kind : TEventFile) : uint32;
var
    rule : PRule;
begin
    FileSize := 0;
    case kind of
        efPublication: begin
            rule := FindRule(endpoint^.Publications, name);
            if rule <> nil then FileSize := stringSize(PolicyText(rule^.Policy));
        end;
        efQueue:
            if endpoint^.Count <> 0 then
                FileSize := stringSize(@endpoint^.Queue[endpoint^.Head][0]);
    end;
end;

function EventFileSize(endpoint, name : PChar; kind : TEventFile) : uint32;
var
    found : PEndpoint;
    flags : uint32;
begin
    flags := Lock;
    found := FindEndpoint(endpoint);
    EventFileSize := 0;
    if (found <> nil) and ((kind = efPublication) or CanAccess(found)) then
        EventFileSize := FileSize(found, name, kind);
    Unlock(flags);
end;

function AddRule(endpoint : PEndpoint; name : PChar; kind : TEventFile) : PRule;
var
    rules : ^PRule;
    rule : PRule;
begin
    AddRule := nil;
    if kind = efPublication then begin
        if not ValidEndpointName(name) then exit;
    end else if not ValidPattern(name) or not Replay(endpoint, name, false) then exit;
    rules := RuleList(endpoint, kind);
    rule := PRule(kalloc(SizeOf(TRule)));
    if rule = nil then exit;
    memset(uint32(rule), 0, SizeOf(TRule));
    memcpy(uint32(name), uint32(@rule^.Name[0]), stringSize(name) + 1);
    inc(nextRuleID);
    rule^.ID := nextRuleID;
    if kind = efSubscription then Replay(endpoint, name, true);
    rule^.Next := rules^;
    rules^ := rule;
    AddRule := rule;
end;

function OpenEventFile(endpoint, name : PChar; kind : TEventFile;
                       createFile : Boolean; var size : uint32) : Pointer;
var
    found : PEndpoint;
    handle : POpenEvent;
    rule : PRule;
    valid : Boolean;
    flags : uint32;
begin
    OpenEventFile := nil;
    size := 0;
    handle := POpenEvent(kalloc(SizeOf(TOpenEvent)));
    if handle = nil then exit;
    memset(uint32(handle), 0, SizeOf(TOpenEvent));
    flags := Lock;
    found := FindEndpoint(endpoint);
    if (found <> nil) and ((kind = efPublication) or CanAccess(found)) then begin
        valid := true;
        case kind of
            efPublication, efSubscription: begin
                rule := FindRule(RuleList(found, kind)^, name);
                if (rule = nil) and createFile and CanAccess(found) then
                    rule := AddRule(found, name, kind);
                valid := rule <> nil;
                if valid then begin
                    memcpy(uint32(@rule^.Name[0]), uint32(@handle^.Name[0]), SizeOf(handle^.Name));
                    handle^.RuleID := rule^.ID;
                end;
            end;
            efOverflow: valid := found^.Overflow;
            efOverride: begin
                if createFile and (found^.Owner <> nil) then begin
                    unbindResourceNoCleanup(found^.Owner, void(found));
                    found^.Owner := nil;
                end;
                valid := found^.Owner = nil;
            end;
        end;
        if valid then begin
            handle^.Kind := kind;
            handle^.Endpoint := found;
            inc(found^.References);
            size := FileSize(found, name, kind);
            OpenEventFile := handle;
        end;
    end;
    Unlock(flags);
    if OpenEventFile = nil then kfree(void(handle));
end;

procedure CloseEventFile(handle : Pointer);
var
    endpoint : PEndpoint;
    flags : uint32;
begin
    endpoint := POpenEvent(handle)^.Endpoint;
    flags := Lock;
    dec(endpoint^.References);
    if endpoint^.Closed and (endpoint^.References = 0) then begin
        kfree(void(endpoint^.Name));
        kfree(void(endpoint));
    end;
    Unlock(flags);
    kfree(void(handle));
end;

function ReadOpenFile(handle : POpenEvent; offset : uint32; buffer : PUInt8;
                      capacity : uint32; var count : uint32) : TError;
var
    endpoint : PEndpoint;
    text : PChar;
    rule : PRule;
    length : uint32;
begin
    endpoint := handle^.Endpoint;
    if endpoint^.Closed then exit(eInvalidHandle);
    if capacity = 0 then exit(eNone);
    case handle^.Kind of
        efQueue: begin
            if offset <> 0 then exit(eInvalidArgument);
            if endpoint^.Count = 0 then exit(eNone);
            text := @endpoint^.Queue[endpoint^.Head][0];
            length := stringSize(text);
            if capacity < length then exit(eInvalidArgument);
            memcpy(uint32(text), uint32(buffer), length);
            count := length;
            endpoint^.Head := (endpoint^.Head + 1) mod QUEUE_CAPACITY;
            dec(endpoint^.Count);
        end;
        efPublication: begin
            rule := FindRule(endpoint^.Publications, @handle^.Name[0]);
            if (rule = nil) or (rule^.ID <> handle^.RuleID) then exit(eInvalidHandle);
            text := PolicyText(rule^.Policy);
            length := stringSize(text);
            if offset >= length then exit(eNone);
            count := length - offset;
            if count > capacity then count := capacity;
            memcpy(uint32(@text[offset]), uint32(buffer), count);
        end;
    end;
    ReadOpenFile := eNone;
end;

function ReadEventFile(handle : Pointer; offset : uint32; buffer : PUInt8;
                       capacity : uint32; var count : uint32) : TError;
var
    flags : uint32;
begin
    count := 0;
    if handle = nil then exit(eInvalidHandle);
    flags := Lock;
    ReadEventFile := ReadOpenFile(POpenEvent(handle), offset, buffer, capacity, count);
    Unlock(flags);
end;

{ VFS holds its change-wait lock while querying queue state. }
function QueryQueueChange(handle : Pointer; var source : Pointer; var readable : Boolean) : TError;
var
    endpoint : PEndpoint;
begin
    if (handle = nil) or (POpenEvent(handle)^.Kind <> efQueue) then exit(eNotSupported);
    endpoint := POpenEvent(handle)^.Endpoint;
    if endpoint^.Closed then exit(eIOCancelled);
    source := endpoint;
    readable := endpoint^.Count <> 0;
    QueryQueueChange := eNone;
end;

function WriteOpenFile(handle : POpenEvent; topic : PChar) : TError;
var
    endpoint, reader : PEndpoint;
    rule : PRule;
begin
    endpoint := handle^.Endpoint;
    if endpoint^.Closed then exit(eInvalidHandle);
    if not CanAccess(endpoint) then exit(ePermissionDenied);
    if topic^ = #0 then begin
        if handle^.Kind = efOverride then exit(eNone);
        if not (handle^.Kind in [efPublication, efSubscription]) then exit(eInvalidArgument);
        rule := FindRule(RuleList(endpoint, handle^.Kind)^, @handle^.Name[0]);
        if (rule = nil) or (rule^.ID <> handle^.RuleID) then exit(eInvalidHandle);
        exit(eNone);
    end;
    if handle^.Kind = efPublication then begin
        rule := FindRule(endpoint^.Publications, @handle^.Name[0]);
        if (rule = nil) or (rule^.ID <> handle^.RuleID) then exit(eInvalidHandle);
        if rule^.Policy <> epInactive then exit(ePermissionDenied);
        if stringEquals(topic, 'retained') then rule^.Policy := epRetained
        else if stringEquals(topic, 'transient') then rule^.Policy := epTransient
        else exit(eInvalidArgument);
    end else if handle^.Kind = efQueue then begin
        rule := FindRule(endpoint^.Publications, topic);
        if (rule = nil) or (rule^.Policy = epInactive) then exit(ePermissionDenied);
        if rule^.Policy = epRetained then rule^.Published := true;
        reader := endpoints;
        while reader <> nil do begin
            if Subscribed(reader, endpoint^.Name, topic) then
                Enqueue(reader, endpoint^.Name, topic);
            reader := reader^.Next;
        end;
    end else exit(eNotSupported);
    WriteOpenFile := eNone;
end;

function WriteEventFile(handle : Pointer; offset : uint32; buffer : PUInt8;
                        count : uint32) : TError;
var
    topic : array[0..MAX_TOPIC_NAME] of Char;
    i, flags : uint32;
begin
    if handle = nil then exit(eInvalidHandle);
    if (offset <> 0) or (buffer = nil) or (count > MAX_TOPIC_NAME) then
        exit(eInvalidArgument);
    i := 0;
    while i < count do begin
        if PChar(buffer)[i] = #0 then exit(eInvalidArgument);
        topic[i] := PChar(buffer)[i];
        inc(i);
    end;
    topic[count] := #0;
    flags := Lock;
    WriteEventFile := WriteOpenFile(POpenEvent(handle), @topic[0]);
    Unlock(flags);
end;

function DeleteEventFile(endpoint, name : PChar; kind : TEventFile) : TError;
var
    found : PEndpoint;
    link : ^PRule;
    rule : PRule;
    flags : uint32;
begin
    if (kind <> efPublication) and (kind <> efSubscription) then exit(eNotSupported);
    flags := Lock;
    found := FindEndpoint(endpoint);
    DeleteEventFile := eFileDoesNotExist;
    if found <> nil then begin
        if not CanAccess(found) then DeleteEventFile := ePermissionDenied
        else begin
            link := RuleList(found, kind);
            while (link^ <> nil) and not stringEquals(@link^^.Name[0], name) do
                link := @link^^.Next;
            if link^ <> nil then begin
                rule := link^;
                link^ := rule^.Next;
                kfree(void(rule));
                DeleteEventFile := eNone;
            end;
        end;
    end;
    Unlock(flags);
end;

function ListEventFiles(endpoint : PChar; kind : TEventFile;
                        visitor : TEndpointVisitor; context : Pointer) : TError;
var
    found : PEndpoint;
    rule : PRule;
    flags : uint32;
begin
    flags := Lock;
    found := FindEndpoint(endpoint);
    ListEventFiles := eDirectoryDoesNotExist;
    if found <> nil then begin
        if (kind = efSubscription) and not CanAccess(found) then
            ListEventFiles := ePermissionDenied
        else begin
            rule := RuleList(found, kind)^;
            while rule <> nil do begin
                visitor(@rule^.Name[0], context);
                rule := rule^.Next;
            end;
            ListEventFiles := eNone;
        end;
    end;
    Unlock(flags);
end;

function HasOverflow(endpoint : PChar) : Boolean;
var
    found : PEndpoint;
    flags : uint32;
begin
    flags := Lock;
    found := FindEndpoint(endpoint);
    HasOverflow := (found <> nil) and found^.Overflow;
    Unlock(flags);
end;

function IsUnowned(endpoint : PChar) : Boolean;
var
    found : PEndpoint;
    flags : uint32;
begin
    flags := Lock;
    found := FindEndpoint(endpoint);
    IsUnowned := (found <> nil) and (found^.Owner = nil);
    Unlock(flags);
end;

function RelativePath(path : PChar) : PChar;
begin
    if path = nil then exit('');
    while path^ = '/' do inc(path);
    RelativePath := path;
end;

procedure AddEntry(name : PChar; context : Pointer; kind : TDirectory_Entry_Type);
var
    entry : PDirectory_Entry;
begin
    entry := PDirectory_Entry(LL_Add(PLinkedListBase(context)));
    memset(uint32(entry), 0, SizeOf(TDirectory_Entry));
    entry^.entryType := kind;
    entry^.fileName := stringCopy(name);
end;

procedure AddDirectory(name : PChar; context : Pointer);
begin
    AddEntry(name, context, directoryEntry);
end;

procedure AddFile(name : PChar; context : Pointer);
begin
    AddEntry(name, context, fileEntry);
end;

function DecodeFile(directory, name : PChar; var kind : TEventFile) : PChar;
var
    separator : sint32;
begin
    DecodeFile := nil;
    directory := RelativePath(directory);
    if directory^ = #0 then exit;
    separator := stringIndexOf(directory, '/');
    if separator < 0 then begin
        if stringEquals(name, 'queue') then kind := efQueue
        else if stringEquals(name, 'overflow') then kind := efOverflow
        else if stringEquals(name, 'override') then kind := efOverride
        else exit;
        DecodeFile := stringCopy(directory);
    end else begin
        if stringEquals(@directory[separator + 1], 'pub') then kind := efPublication
        else if stringEquals(@directory[separator + 1], 'sub') then kind := efSubscription
        else exit;
        DecodeFile := stringSub(directory, 0, separator);
    end;
end;

function ReadDirectory(volume : PStorage_Volume; directory : PChar;
                       status : PUInt32) : PLinkedListBase;
var
    path, endpoint : PChar;
    separator : sint32;
    entries : PLinkedListBase;
    error : TError;
    kind : TEventFile;
begin
    path := RelativePath(directory);
    entries := nil;
    error := eDirectoryDoesNotExist;
    if path^ = #0 then begin
        entries := LL_New(SizeOf(TDirectory_Entry));
        ListEndpoints(@AddDirectory, entries);
        error := eNone;
    end else if HasEndpoint(path) then begin
        entries := LL_New(SizeOf(TDirectory_Entry));
        AddDirectory('pub', entries);
        AddDirectory('sub', entries);
        AddFile('queue', entries);
        if HasOverflow(path) then AddFile('overflow', entries);
        if IsUnowned(path) then AddFile('override', entries);
        error := eNone;
    end else begin
        separator := stringIndexOf(path, '/');
        if (separator > 0) and (stringEquals(@path[separator + 1], 'pub') or
                               stringEquals(@path[separator + 1], 'sub')) then begin
            endpoint := stringSub(path, 0, separator);
            if stringEquals(@path[separator + 1], 'pub') then kind := efPublication
            else kind := efSubscription;
            entries := LL_New(SizeOf(TDirectory_Entry));
            error := ListEventFiles(endpoint, kind, @AddFile, entries);
            if error <> eNone then begin
                LL_Free(entries);
                entries := nil;
            end;
            kfree(void(endpoint));
        end;
    end;
    if status <> nil then status^ := Ord(error);
    ReadDirectory := entries;
end;

function OpenFile(volume : PStorage_Volume; directory, name : PChar;
                  allowCreate : Boolean; var size : uint32) : Pointer;
var
    endpoint : PChar;
    kind : TEventFile;
begin
    endpoint := DecodeFile(directory, name, kind);
    if endpoint = nil then exit(nil);
    OpenFile := OpenEventFile(endpoint, name, kind, allowCreate, size);
    kfree(void(endpoint));
end;

function FileSizeCallback(volume : PStorage_Volume; directory, name : PChar) : uint32;
var
    endpoint : PChar;
    kind : TEventFile;
begin
    endpoint := DecodeFile(directory, name, kind);
    if endpoint = nil then exit(0);
    FileSizeCallback := EventFileSize(endpoint, name, kind);
    kfree(void(endpoint));
end;

procedure ReadFile(volume : PStorage_Volume; directory, name : PChar;
                   offset : uint32; buffer : PUInt32; length : uint32;
                   context : Pointer; bytesRead : PUInt32;
                   callback : TIOCallback; callbackData : Pointer);
var
    count : uint32;
    error : TError;
begin
    error := ReadEventFile(context, offset, PUInt8(buffer), length, count);
    if bytesRead <> nil then bytesRead^ := count;
    if callback <> nil then callback(error, callbackData);
end;

procedure WriteFile(volume : PStorage_Volume; directory, name : PChar;
                    offset : uint32; buffer : PUInt32; length : uint32;
                    context : Pointer; bytesWritten : PUInt32;
                    callback : TIOCallback; callbackData : Pointer);
var
    error : TError;
begin
    error := WriteEventFile(context, offset, PUInt8(buffer), length);
    if bytesWritten <> nil then begin
        bytesWritten^ := 0;
        if error = eNone then bytesWritten^ := length;
    end;
    if callback <> nil then callback(error, callbackData);
end;

procedure DeleteFile(volume : PStorage_Volume; path : PChar; status : PUInt32);
var
    endpoint, directory, name : PChar;
    separator : sint32;
    kind : TEventFile;
    error : TError;
begin
    path := RelativePath(path);
    name := path;
    while name^ <> #0 do inc(name);
    while (name <> path) and (name^ <> '/') do dec(name);
    error := eInvalidPath;
    if name <> path then begin
        separator := uint32(name) - uint32(path);
        inc(name);
        directory := stringSub(path, 0, separator);
        endpoint := DecodeFile(directory, name, kind);
        if endpoint <> nil then begin
            error := DeleteEventFile(endpoint, name, kind);
            kfree(void(endpoint));
        end;
        kfree(void(directory));
    end;
    if status <> nil then status^ := Ord(error);
end;

procedure MakeDirectory(volume : PStorage_Volume; directory, name : PChar;
                        attributes : uint32; status : PUInt32);
var
    error : TError;
begin
    if RelativePath(directory)^ = #0 then
        error := CreateEndpoint(name)
    else
        error := eNotSupported;
    if status <> nil then status^ := Ord(error);
end;

procedure RemoveDirectory(volume : PStorage_Volume; path : PChar; status : PUInt32);
var
    error : TError;
begin
    path := RelativePath(path);
    if (path^ = #0) or (stringIndexOf(path, '/') >= 0) then
        error := eNotSupported
    else
        error := RemoveEndpoint(path);
    if status <> nil then status^ := Ord(error);
end;

function QueryChange(volume : PStorage_Volume; directory : Boolean; context : Pointer;
                     scope : TChangeScope; var source : Pointer; var revision : uint64;
                     var readable : Boolean) : TError;
begin
    if directory or (scope <> csObject) then exit(eNotSupported);
    QueryChange := QueryQueueChange(context, source, readable);
end;

procedure Init;
begin
    filesystem.sName := 'event';
    filesystem.readDirCallback := @ReadDirectory;
    filesystem.createDirCallback := @MakeDirectory;
    filesystem.deleteDirCallback := @RemoveDirectory;
    filesystem.deleteFileCallback := @DeleteFile;
    filesystem.openFileModeCallback := @OpenFile;
    filesystem.closeFileCallback := @CloseEventFile;
    filesystem.fileSizeCallback := @FileSizeCallback;
    filesystem.readOffsetAsyncCallback := @ReadFile;
    filesystem.writeOffsetAsyncCallback := @WriteFile;
    filesystem.queryChangeCallback := @QueryChange;
    eventVolume.filesystem := @filesystem;
    eventVolume.lifecycleFlags := STORAGE_VOLUME_FLAG_DEVICELESS;
    if mountVolume('/dev/event', @eventVolume) <> pvRegistered then
        io.syslog.logln('eventd', 'Could not mount /dev/event');
end;

function WriteText(handle : TFileHandle; value : PChar) : Boolean;
var
    count : uint32;
begin
    count := stringSize(value);
    WriteText := driver.storage.vfs.WriteFile(handle, 0, PUInt8(value), count) = count;
end;

procedure RecordWriteStatus(error : TError; context : Pointer);
begin
    PError(context)^ := error;
end;

function WriteEmpty(handle : TFileHandle) : TError;
var
    status : TError;
    buffer : uint8;
begin
    status := eUnknown;
    driver.storage.vfs.WriteFileAsync(handle, 0, @buffer, 0, nil, @RecordWriteStatus, @status);
    WriteEmpty := status;
end;

function ReadTopic(handle : TFileHandle; expected : PChar) : Boolean;
var
    value : array[0..127] of Char;
    count : uint32;
begin
    count := driver.storage.vfs.ReadFile(handle, 0, PUInt8(@value[0]), SizeOf(value) - 1);
    value[count] := #0;
    ReadTopic := stringEquals(@value[0], expected);
end;

procedure TestQueue(context : PTestContext);
var
    publisher, subscriber, declaration, subscription, overflow : TFileHandle;
    i : uint32;
    byteValue : uint8;
    revision : uint64;
begin
    test.harness.Assert(context, driver.storage.vfs.CreateDirectory('/dev/event/test.publisher', nil) = eNone, 'create publisher');
    test.harness.Assert(context, driver.storage.vfs.CreateDirectory('/dev/event/test.subscriber', nil) = eNone, 'create subscriber');
    publisher := driver.storage.vfs.OpenFile('/dev/event/test.publisher/queue', omWrite, nil);
    subscriber := driver.storage.vfs.OpenFile('/dev/event/test.subscriber/queue', omRead, nil);
    declaration := driver.storage.vfs.OpenFile('/dev/event/test.publisher/pub/ready', omCreate, nil);
    test.harness.Assert(context, (publisher <> 0) and (subscriber <> 0) and (declaration <> 0), 'open queues and create declaration');
    if (publisher <> 0) and (subscriber <> 0) and (declaration <> 0) then begin
        test.harness.Assert(context, not WriteText(publisher, 'missing'), 'reject undeclared topic');
        test.harness.Assert(context, WriteEmpty(declaration) = eNone, 'accept Files empty creation write');
        test.harness.Assert(context, not WriteText(publisher, 'ready'), 'reject inactive topic');
        test.harness.Assert(context, not WriteText(declaration, 'invalid'), 'reject invalid policy');
        test.harness.Assert(context, WriteText(declaration, 'retained'), 'activate retained topic');
        test.harness.Assert(context, WriteText(publisher, 'ready'), 'publish before subscribing');
        subscription := driver.storage.vfs.OpenFile('/dev/event/test.subscriber/sub/test.*:*',
            omCreate, nil);
        test.harness.Assert(context, subscription <> 0, 'create wildcard subscription');
        if subscription <> 0 then begin
            test.harness.Assert(context, WriteEmpty(subscription) = eNone, 'accept Files empty subscription write');
            driver.storage.vfs.CloseFile(subscription);
        end;
        revision := 0;
        test.harness.Assert(context, AwaitChange(subscriber, csObject, revision, 0) = eNone, 'queued replay makes the handle immediately readable');
        test.harness.Assert(context, AwaitChange(subscriber, csSubtree, revision, 0) = eNotSupported, 'queue rejects directory watch scope');
        test.harness.Assert(context, driver.storage.vfs.ReadFile(subscriber, 0, @byteValue, 1) = 0, 'undersized read does not consume replay');
        test.harness.Assert(context, ReadTopic(subscriber, 'test.publisher:ready'), 'late subscriber receives retained event');
        subscription := driver.storage.vfs.OpenFile('/dev/event/test.subscriber/sub/test.publisher:ready',
            omCreate, nil);
        test.harness.Assert(context, subscription <> 0, 'create overlapping subscription');
        if subscription <> 0 then driver.storage.vfs.CloseFile(subscription);
        test.harness.Assert(context, ReadTopic(subscriber, ''), 'overlapping subscription does not replay twice');
        test.harness.Assert(context, WriteText(publisher, 'ready') and ReadTopic(subscriber, 'test.publisher:ready') and ReadTopic(subscriber, ''), 'deliver each publication once');
        driver.storage.vfs.CloseFile(declaration);
        declaration := driver.storage.vfs.OpenFile('/dev/event/test.publisher/pub/older', omCreate, nil);
        test.harness.Assert(context, (declaration <> 0) and WriteText(declaration, 'transient') and WriteText(publisher, 'older'), 'enqueue an older transient event');
        for i := 1 to 32 do WriteText(publisher, 'ready');
        test.harness.Assert(context, ReadTopic(subscriber, 'test.publisher:ready'), 'overflow overwrites oldest entry');
        overflow := driver.storage.vfs.OpenFile('/dev/event/test.subscriber/overflow', omRead, nil);
        test.harness.Assert(context, overflow <> 0, 'overflow marker exists');
        if overflow <> 0 then driver.storage.vfs.CloseFile(overflow);
    end;
    if declaration <> 0 then driver.storage.vfs.CloseFile(declaration);
    if subscriber <> 0 then driver.storage.vfs.CloseFile(subscriber);
    if publisher <> 0 then driver.storage.vfs.CloseFile(publisher);
    driver.storage.vfs.DeleteItem('/dev/event/test.subscriber', itDirectory, nil);
    driver.storage.vfs.DeleteItem('/dev/event/test.publisher', itDirectory, nil);
end;

procedure TestManyRules(context : PTestContext);
const
    ENDPOINT = '/dev/event/test.event-scale';
var
    i : uint32;
    suffix, path : PChar;
    handle : TFileHandle;
    publications, subscriptions : Boolean;
begin
    if driver.storage.vfs.CreateDirectory(ENDPOINT, nil) <> eNone then begin
        test.harness.Assert(context, false, 'create scale-test endpoint');
        exit;
    end;
    publications := true;
    subscriptions := true;
    for i := 1 to 40 do begin
        suffix := intToString(i);
        path := stringConcat('/dev/event/test.event-scale/pub/topic-', suffix);
        handle := driver.storage.vfs.OpenFile(path, omCreate, nil);
        kfree(void(path));
        if handle <> 0 then driver.storage.vfs.CloseFile(handle)
        else publications := false;
        path := stringConcat('/dev/event/test.event-scale/sub/test.publisher:topic-', suffix);
        handle := driver.storage.vfs.OpenFile(path, omCreate, nil);
        kfree(void(path));
        if handle <> 0 then driver.storage.vfs.CloseFile(handle)
        else subscriptions := false;
        kfree(void(suffix));
    end;
    test.harness.Assert(context, publications, 'create more than 32 publication declarations');
    test.harness.Assert(context, subscriptions, 'create more than 32 subscriptions');
    driver.storage.vfs.DeleteItem(ENDPOINT, itDirectory, nil);
end;

procedure TestPatterns(context : PTestContext);
begin
    test.harness.Assert(context, Matches('svc.gfxd:display.mode.changed', 'svc.gfxd', 'display.mode.changed'), 'exact qualified name');
    test.harness.Assert(context, Matches('svc.*:*', 'svc.gfxd', 'display.mode.changed'), 'wildcards on both sides');
    test.harness.Assert(context, Matches('*:display.*.changed', 'svc.gfxd', 'display.mode.changed'), 'wildcard inside topic');
    test.harness.Assert(context, not Matches('svc.gfxd:display.mode.changed', 'svc.gfxd.display', 'mode.changed'), 'colon separates endpoint from topic');
    test.harness.Assert(context, not Matches('svc.*:*', 'app.settings', 'display.mode.changed'), 'wildcard does not cross the separator');
    test.harness.Assert(context, not Matches('svc.gfxd:*:*', 'svc.gfxd', 'x'), 'reject more than one separator');
end;

procedure UnitTest;
const
    TEST_ENDPOINT = '/dev/event/test.eventd';
    TEST_OVERRIDE = '/dev/event/test.eventd/override';
var
    context : TTestContext;
    error : TError;
    marker : TFileHandle;
begin
    test.harness.Start(@context, 'driver.storage.fs.event');
    error := driver.storage.vfs.CreateDirectory(TEST_ENDPOINT, nil);
    test.harness.Assert(@context, error = eNone, 'create endpoint through VFS');
    if error = eNone then begin
        test.harness.Assert(@context, driver.storage.vfs.CreateDirectory(TEST_ENDPOINT, nil) = eDirectoryAlreadyExists, 'reject duplicate endpoint');
        test.harness.Assert(@context, HasEndpoint('test.eventd'), 'endpoint is registered');
        marker := driver.storage.vfs.OpenFile(TEST_OVERRIDE, omRead, nil);
        test.harness.Assert(@context, marker = 0, 'override is absent by default');
        if marker <> 0 then driver.storage.vfs.CloseFile(marker);
        marker := driver.storage.vfs.OpenFile(TEST_OVERRIDE, omCreate, nil);
        test.harness.Assert(@context, marker <> 0, 'owner can create override');
        if marker <> 0 then begin
            test.harness.Assert(@context, WriteEmpty(marker) = eNone, 'accept Files empty override write');
            driver.storage.vfs.CloseFile(marker);
        end;
        test.harness.Assert(@context, IsUnowned('test.eventd'), 'override detaches endpoint ownership');
        test.harness.Assert(@context, driver.storage.vfs.DeleteItem(TEST_ENDPOINT, itDirectory, nil) = eNone, 'remove endpoint through VFS');
        test.harness.Assert(@context, not HasEndpoint('test.eventd'), 'removed endpoint is absent');
    end;
    TestPatterns(@context);
    TestQueue(@context);
    TestManyRules(@context);
    test.harness.Finish(@context);
end;

initialization
    boot.mgr.registerBoot('driver.storage.fs.event', @Init, 'Mount Event Bus', 'driver.storage.vfs');

end.
