unit app.ash.tests;

interface

procedure UnitTest;

implementation

uses
    ash,
    ash.completion,
    ash.lexer,
    ash.memory,
    ash.host,
    ash.history,
    ash.strings,
    ash.modules,
    ash.runtime,
    ash.version,
    ash.values,
    core.strings,
    memory.heap,
    test.harness;

type
    PTestHost = ^TTestHost;
    TTestHost = record
        Output       : array[0..255] of char;
        Error        : array[0..255] of char;
        OutputLength : uint32;
        ErrorLength  : uint32;
        Location     : PChar;
        Input        : PChar;
        ScanCount    : uint32;
        PathScanCount : uint32;
        ModuleScanCount : uint32;
        ModuleTextReads : uint32;
        ModuleSourceReads : uint32;
        FileData     : array[0..511] of char;
        FileLength   : uint32;
        ClearCount   : uint32;
        Revision     : uint64;
        AppendOnWait : Boolean;
    end;

function CaptureText(buffer : Pointer; length : uint32; target : PChar; capacity : uint32; var used : uint32) : uint32;
var
    index : uint32;

begin
    if length > capacity - used - 1 then length := capacity - used - 1;
    index := 0;
    while index < length do begin
        target[used + index] := PChar(buffer)[index];
        inc(index);
    end;
    inc(used, length);
    target[used] := #0;
    CaptureText := length;
end;

function CaptureOutput(context : Pointer; buffer : Pointer; length : uint32) : uint32;
var
    state : PTestHost;

begin
    state := PTestHost(context);
    CaptureOutput := CaptureText(buffer, length, @state^.Output[0], SizeOf(state^.Output), state^.OutputLength);
end;

function CaptureError(context : Pointer; buffer : Pointer; length : uint32) : uint32;
var
    state : PTestHost;

begin
    state := PTestHost(context);
    CaptureError := CaptureText(buffer, length, @state^.Error[0], SizeOf(state^.Error), state^.ErrorLength);
end;

function LoadTestModule(context : Pointer; path : PChar; var arena : TAshArena; var text : TAshText) : Boolean;
var
    source : PChar;

begin
    if (path <> nil) and StartsWithName(path, '/sys/ash/modules', 16) then begin
        inc(PTestHost(context)^.ModuleTextReads);
        if ((TextLength(path) >= 4) and SameName(@path[TextLength(path) - 4], '.asm')) or
           ((TextLength(path) >= 5) and SameName(@path[TextLength(path) - 5], '.psm1')) then
            inc(PTestHost(context)^.ModuleSourceReads);
    end;
    text.Data := nil;
    text.Length := 0;
    if SameName(path, '/demo.psm1') then source := 'function Get-Greeting { Write-Output ''hello from module'' } function Get-Add { param([int]$Left, [int]$Right = 2) return $Left + $Right }'
    else if SameName(path, '/private.psm1') then source := '$script:counter = 0; function Get-PrivateCount { $script:counter++; $script:counter }'
    else if SameName(path, '/class-types.asm') then source := 'enum ModuleState { Ready = 9 }; class ModuleValue { [ModuleState]$State = [ModuleState]::Ready; [int] Read() { return [int][ModuleState]::Ready } }; function New-ModuleValue { [ModuleValue]::new() }'
    else if SameName(path, '/exports-all.asm') then source := '$sharedCount = 3; $hiddenVar = 9; function Get-Shared { $sharedCount }; function Get-Secret { $sharedCount }; Set-Alias share Get-Secret; Set-Alias hush Get-Secret; Export-ModuleMember -Function Get-Shared -Alias share -Variable sharedCount'
    else if SameName(path, '/nested-parent.asd') then source := '@{ RootModule = ''nested-parent.asm''; ModuleVersion = ''1.0.0''; NestedModules = @(''nested-child.asm''); FunctionsToExport = @(''Get-Outer'',''Get-Child''); AliasesToExport = ''nc''; VariablesToExport = ''childValue''; DefaultCommandPrefix = ''Demo'' }'
    else if SameName(path, '/nested-parent.asm') then source := 'function Get-Outer { Get-Child }; Export-ModuleMember -Function Get-Outer,Get-Child -Alias nc -Variable childValue'
    else if SameName(path, '/nested-child.asm') then source := '$childValue = 7; function Get-Child { $childValue }; function Get-HiddenChild { 999 }; Set-Alias nc Get-Child; Export-ModuleMember -Function Get-Child -Alias nc -Variable childValue'
    else if SameName(path, '/nested-only.asd') then source := '@{ ModuleVersion = ''1.0.0''; NestedModules = ''nested-child.asm''; FunctionsToExport = ''Get-Child''; VariablesToExport = ''childValue'' }'
    else if SameName(path, '/exports.psm1') then source := 'function Get-PrivateSample { 42 }; function Get-PublicSample { Get-PrivateSample }; Export-ModuleMember -Function @(''Get-PublicSample'')'
    else if SameName(path, '/sys/ash/modules/Tools/1.0.0/Tools.asd') then source := '@{ RootModule = ''Tools.asm''; ModuleVersion = ''1.0.0''; FunctionsToExport = @(''Get-Tool''); RequiredModules = @(@{ ModuleName = ''Support''; ModuleVersion = ''1.0.0'' }) }'
    else if SameName(path, '/sys/ash/modules/Tools/2.0.0/Tools.asd') then source := '@{ RootModule = ''Tools.asm''; ModuleVersion = ''2.0.0''; FunctionsToExport = @(''Get-Tool''); RequiredModules = @(''Support'') }'
    else if SameName(path, '/sys/ash/modules/Tools/1.0.0/Tools.asm') then source := 'function Get-Tool { Get-Support; ''v1'' }; function Get-PrivateTool { 99 }'
    else if SameName(path, '/sys/ash/modules/Tools/2.0.0/Tools.asm') then source := 'function Get-Tool { Get-Support; ''v2'' }; function Get-PrivateTool { 100 }'
    else if SameName(path, '/sys/ash/modules/Support/Support.asd') then source := '@{ RootModule = ''Support.asm''; ModuleVersion = ''1.0.0''; FunctionsToExport = ''Get-Support'' }'
    else if SameName(path, '/sys/ash/modules/Support/Support.asm') then source := 'function Get-Support { ''support'' }'
    else if SameName(path, '/sys/ash/modules/Prefixed.asd') then source := '@{ RootModule = ''Prefixed.asm''; ModuleVersion = ''1.0.0''; FunctionsToExport = ''Get-Prefixed''; AliasesToExport = ''pf''; DefaultCommandPrefix = ''Demo'' }'
    else if SameName(path, '/sys/ash/modules/Prefixed.asm') then source := 'Write-Output ''prefixed module loaded''; function Get-Prefixed { 9 }; Set-Alias pf Get-Prefixed; Export-ModuleMember -Function Get-Prefixed -Alias pf'
    else if SameName(path, '/sys/ash/modules/Wildcard.asd') then source := '@{ RootModule = ''Wildcard.asm''; ModuleVersion = ''1.0.0''; FunctionsToExport = @(''Get-OnlyLiteral'', ''Get-Wild*'') }'
    else if SameName(path, '/sys/ash/modules/Wildcard.asm') then source := 'function Get-OnlyLiteral { 1 }; function Get-WildName { 2 }'
    else if SameName(path, '/sys/ash/modules/Standalone.asm') then source := 'function Get-AutoSample { 7 }; Export-ModuleMember -Function @(''Get-AutoSample'')'
    else if SameName(path, '/sys/ash/modules/Unsafe.asd') then source := '@{ RootModule = ''Unsafe.asm''; ModuleVersion = ''1.0.0''; Description = $(Write-Output unsafe) }'
    else if SameName(path, '/sys/ash/modules/Unsafe.asm') then source := 'function Get-Unsafe { 1 }'
    else if SameName(path, '/sys/ash/modules/Broken.asd') then source := '@{ RootModule = ''Broken.asm''; ModuleVersion = ''1.0.0''; RequiredModules = ''Support'' }'
    else if SameName(path, '/sys/ash/modules/Broken.asm') then source := 'invalid'
    else if SameName(path, '/sys/ash/modules/CycleA.asd') then source := '@{ RootModule = ''CycleA.asm''; ModuleVersion = ''1.0.0''; RequiredModules = ''CycleB'' }'
    else if SameName(path, '/sys/ash/modules/CycleB.asd') then source := '@{ RootModule = ''CycleB.asm''; ModuleVersion = ''1.0.0''; RequiredModules = ''CycleA'' }'
    else if SameName(path, '/sys/ash/modules/CycleA.asm') or SameName(path, '/sys/ash/modules/CycleB.asm') then source := '# empty module'
    else if SameName(path, '/sample.ass') then source := '42'
    else if SameName(path, '/output') then begin
        text.Length := PTestHost(context)^.FileLength;
        text.Data := CopySpan(arena, @PTestHost(context)^.FileData[0], text.Length);
        exit(text.Data <> nil);
    end
    else if SameName(path, '/script.ps1') then source := 'param([int]$Number, [int]$Factor = 2) $script:marker = ''script''; function Get-ScriptNumber { $script:marker; $Number * $Factor }; Get-ScriptNumber; $args[0]'
    else if SameName(path, '/bad.psm1') then source := 'function Get-Bad { Write-Output bad }; invalid'
    else exit(false);
    text.Length := TextLength(source);
    text.Data := CopySpan(arena, source, text.Length);
    LoadTestModule := text.Data <> nil;
end;

function RunText(var session : TAshSession; source : PChar) : Boolean;
begin
    RunText := ExecuteSource(session, source, TextLength(source));
end;

function CompletionMatches(var session : TAshSession; source, expected : PChar) : Boolean;
var
    completion : TAshCompletionContext;
    candidate  : PChar;

begin
    CompletionMatches := AnalyzeCompletion(session, source, TextLength(source), TextLength(source), completion) and
        (completion.Kind = ackMetadata);
    if CompletionMatches then begin
        candidate := CompleteMetadata(completion.Candidates, nil, 4096, false);
        CompletionMatches := SameName(candidate, expected);
    end;
    ReleaseValue(session.Arena^, completion.Candidates);
end;

function GetTestLocation(context : Pointer; var arena : TAshArena) : PChar;
begin
    GetTestLocation := CopySpan(arena, PTestHost(context)^.Location, TextLength(PTestHost(context)^.Location));
end;

function SetTestLocation(context : Pointer; path : PChar) : Boolean;
begin
    SetTestLocation := true;
    if SameName(path, '/bin') then PTestHost(context)^.Location := '/bin'
    else if SameName(path, '..') or SameName(path, '/') then PTestHost(context)^.Location := '/'
    else SetTestLocation := false;
end;

function TestExternal(context : Pointer; name : PChar; var arguments : TAshText; console : Boolean; writer : TAshWrite; writerContext : Pointer; var arena : TAshArena; var code : uint32) : TAshExternalResult;
var
    expected : PChar;
    index    : uint32;

begin
    if not SameName(name, '/demo') then exit(aerNotFound);
    TestExternal := aerFailed;
    expected := 'one two'#0#0'last'#0;
    if arguments.Length <> 14 then exit;
    index := 0;
    while index < arguments.Length do begin
        if arguments.Data[index] <> expected[index] then exit;
        inc(index);
    end;
    if writer <> nil then
        if writer(writerContext, PChar('one'#10'two'#10), 8) <> 8 then exit;
    code := 23;
    TestExternal := aerCompleted;
end;

function OpenTestStream(context : Pointer; path : PChar; mode : TAshFileMode; var stream : TAshFileStream) : Boolean;
var
    state : PTestHost;

begin
    state := PTestHost(context);
    stream.Handle := 0;
    stream.Offset := 0;
    stream.Device := false;
    stream.ZeroOffset := false;
    if not SameName(path, '/output') then exit(false);
    stream.Handle := 1;
    if mode = afmAppend then stream.Offset := state^.FileLength
    else if mode = afmReplace then begin
        state^.FileLength := 0;
        state^.FileData[0] := #0;
    end;
    OpenTestStream := true;
end;

function ReadTestStream(context : Pointer; var stream : TAshFileStream; buffer : Pointer; length : uint32) : uint32;
var
    state : PTestHost;
    index : uint32;

begin
    state := PTestHost(context);
    if stream.Offset >= state^.FileLength then exit(0);
    if length > state^.FileLength - stream.Offset then length := state^.FileLength - stream.Offset;
    index := 0;
    while index < length do begin
        PChar(buffer)[index] := state^.FileData[stream.Offset + index];
        inc(index);
    end;
    inc(stream.Offset, length);
    ReadTestStream := length;
end;

function WriteTestStream(context : Pointer; var stream : TAshFileStream; buffer : Pointer; length : uint32) : uint32;
var
    state : PTestHost;
    index : uint32;

begin
    state := PTestHost(context);
    if stream.Offset >= SizeOf(state^.FileData) - 1 then exit(0);
    if length > SizeOf(state^.FileData) - 1 - stream.Offset then length := SizeOf(state^.FileData) - 1 - stream.Offset;
    index := 0;
    while index < length do begin
        state^.FileData[stream.Offset + index] := PChar(buffer)[index];
        inc(index);
    end;
    inc(stream.Offset, length);
    if stream.Offset > state^.FileLength then state^.FileLength := stream.Offset;
    state^.FileData[state^.FileLength] := #0;
    WriteTestStream := length;
end;

procedure CloseTestStream(context : Pointer; var stream : TAshFileStream);
begin
    stream.Handle := 0;
end;

function ClearTestItem(context : Pointer; path : PChar; allowCreate : Boolean) : Boolean;
var
    state : PTestHost;

begin
    if not SameName(path, '/output') then exit(false);
    state := PTestHost(context);
    state^.FileLength := 0;
    state^.FileData[0] := #0;
    inc(state^.ClearCount);
    ClearTestItem := true;
end;

function OpenTestWatch(context : Pointer; path : PChar; var stream : TAshFileStream) : Boolean;
begin
    OpenTestWatch := OpenTestStream(context, path, afmRead, stream);
end;

function TestWatchRevision(context : Pointer; handle : TAshHandle; scope : TAshWatchScope; var revision : uint64) : Boolean;
begin
    if handle <> 1 then exit(false);
    revision := PTestHost(context)^.Revision;
    TestWatchRevision := true;
end;

function TestAwaitRevision(context : Pointer; handle : TAshHandle; scope : TAshWatchScope; var revision : uint64; timeoutMilliseconds : uint64) : TAshWatchResult;
var
    state : PTestHost;
    text  : PChar;
    index : uint32;

begin
    if handle <> 1 then exit(awrFailed);
    state := PTestHost(context);
    if revision <> state^.Revision then begin
        revision := state^.Revision;
        exit(awrChanged);
    end;
    if (timeoutMilliseconds <> 0) and state^.AppendOnWait then begin
        state^.AppendOnWait := false;
        text := 'two'#10;
        index := 0;
        while text[index] <> #0 do begin
            state^.FileData[state^.FileLength] := text[index];
            inc(state^.FileLength);
            inc(index);
        end;
        state^.FileData[state^.FileLength] := #0;
        inc(state^.Revision);
        revision := state^.Revision;
        exit(awrChanged);
    end;
    if timeoutMilliseconds = High(uint64) then exit(awrCancelled);
    TestAwaitRevision := awrTimeout;
end;

function AddTestEntry(var arena : TAshArena; var listing : TAshDirectoryListing; name : PChar; kind : TAshDirectoryKind; size : uint32) : Boolean;
var
    item : PAshDirectoryEntry;

begin
    AddTestEntry := false;
    item := PAshDirectoryEntry(ArenaAlloc(arena, SizeOf(TAshDirectoryEntry)));
    if item = nil then exit;
    item^.Name := CopySpan(arena, name, TextLength(name));
    if item^.Name = nil then begin
        ArenaFree(arena, item);
        exit;
    end;
    item^.Kind := kind;
    item^.Size := size;
    item^.FullPath := nil;
    item^.Next := listing.First;
    listing.First := item;
    AddTestEntry := true;
end;

function TestListItems(context : Pointer; path : PChar; var arena : TAshArena; var listing : TAshDirectoryListing) : Boolean;
begin
    if (path <> nil) and StartsWithName(path, '/sys/ash/modules', 16) then inc(PTestHost(context)^.ModuleScanCount)
    else inc(PTestHost(context)^.PathScanCount);
    listing.First := nil;
    if SameName(path, '/quoted/') then begin
        listing.Path := CopySpan(arena, '/quoted', 7);
        TestListItems := (listing.Path <> nil) and AddTestEntry(arena, listing, 'space file.txt', adFile, 0);
        if not TestListItems then FreeAshDirectoryListing(arena, listing);
        exit;
    end;
    if (path <> nil) and StartsWithName(path, '/sys/ash/modules', 16) then begin
        listing.Path := CopySpan(arena, path, TextLength(path));
        if listing.Path = nil then exit(false);
        if SameName(path, '/sys/ash/modules') then TestListItems := AddTestEntry(arena, listing, 'Tools', adDirectory, 0) and
            AddTestEntry(arena, listing, 'Support', adDirectory, 0) and AddTestEntry(arena, listing, 'Standalone.asm', adFile, 0) and AddTestEntry(arena, listing, 'Prefixed.asd', adFile, 0) and
            AddTestEntry(arena, listing, 'Prefixed.asm', adFile, 0) and AddTestEntry(arena, listing, 'Wildcard.asd', adFile, 0) and
            AddTestEntry(arena, listing, 'Unsafe.asd', adFile, 0) and AddTestEntry(arena, listing, 'Unsafe.asm', adFile, 0) and
            AddTestEntry(arena, listing, 'Broken.asd', adFile, 0) and AddTestEntry(arena, listing, 'CycleA.asd', adFile, 0) and
            AddTestEntry(arena, listing, 'CycleB.asd', adFile, 0)
        else if SameName(path, '/sys/ash/modules/Tools') then TestListItems := AddTestEntry(arena, listing, '1.0.0', adDirectory, 0) and
            AddTestEntry(arena, listing, '2.0.0', adDirectory, 0)
        else if SameName(path, '/sys/ash/modules/Support') then TestListItems := AddTestEntry(arena, listing, 'Support.asd', adFile, 0) and
            AddTestEntry(arena, listing, 'Support.asm', adFile, 0)
        else TestListItems := false;
        if not TestListItems then FreeAshDirectoryListing(arena, listing);
        exit;
    end;
    listing.Path := CopySpan(arena, '/bin', 4);
    TestListItems := (listing.Path <> nil) and
        AddTestEntry(arena, listing, 'app', adDirectory, 0) and
        AddTestEntry(arena, listing, 'sample.txt', adFile, 42);
    if not TestListItems then FreeAshDirectoryListing(arena, listing);
end;

function ReadTestInput(context : Pointer; buffer : Pointer; length : uint32) : uint32;
var
    state : PTestHost;

begin
    state := PTestHost(context);
    if (length = 0) or (state^.Input^ = #0) then exit(0);
    PChar(buffer)^ := state^.Input^;
    inc(state^.Input);
    ReadTestInput := 1;
end;

function TestItemInfo(context : Pointer; path : PChar; var kind : TAshDirectoryKind; var size : uint32) : Boolean;
begin
    size := 0;
    if SameName(path, '/') or SameName(path, '/bin') or SameName(path, '/bin/app') then begin
        kind := adDirectory;
        exit(true);
    end;
    if SameName(path, '/bin/sample.txt') then begin
        kind := adFile;
        size := 42;
        exit(true);
    end;
    if SameName(path, '/output') then begin
        kind := adFile;
        size := PTestHost(context)^.FileLength;
        exit(true);
    end;
    if SameName(path, '/sys/ash/modules/Unsafe.asd') then begin
        kind := adFile;
        exit(true);
    end;
    TestItemInfo := false;
end;

function TestListExecutables(context : Pointer; prefix : PChar; length : uint32; var arena : TAshArena; var listing : TAshDirectoryListing) : Boolean;
begin
    inc(PTestHost(context)^.ScanCount);
    listing.Path := nil;
    listing.First := nil;
    TestListExecutables := (length = 0) and
        AddTestEntry(arena, listing, 'ping', adFile, 0) and
        AddTestEntry(arena, listing, 'other', adFile, 0);
    if not TestListExecutables then FreeAshDirectoryListing(arena, listing);
end;

function LoadTestEnvironment(context : Pointer; var arena : TAshArena; var text : TAshText) : Boolean;
var
    source : PChar;

begin
    source := 'ASModulePath=/sys/ash/modules';
    text.Length := TextLength(source) + 1;
    text.Data := CopySpan(arena, source, text.Length);
    LoadTestEnvironment := text.Data <> nil;
end;

function StoreTestEnvironment(context : Pointer; var text : TAshText) : Boolean;
begin
    StoreTestEnvironment := text.Length <> 0;
end;

procedure RuntimeTests(context : PTestContext);
var
    memory       : Pointer;
    arena        : TAshArena;
    host         : TAshHost;
    state        : TTestHost;
    session      : TAshSession;
    command      : PAshCommand;
    ownerModule  : PAshModule;
    large        : Pointer;
    candidate    : PChar;
    version      : TAshVersionBuffer;
    expected     : PChar;
    scriptSource : PChar;
    moduleScans  : uint32;

begin
    memory := Pointer(kalloc(262144));
    test.harness.Assert(context, memory <> nil, 'provision interpreter arena for tests');
    if memory = nil then exit;
    if not InitArena(arena, memory, 262144) then begin
        test.harness.Assert(context, false, 'initialize interpreter arena');
        kfree(void(memory));
        exit;
    end;
    state.OutputLength := 0;
    state.ErrorLength := 0;
    state.Output[0] := #0;
    state.Error[0] := #0;
    state.Location := '/';
    state.FileLength := 0;
    state.PathScanCount := 0;
    state.ModuleScanCount := 0;
    state.ModuleTextReads := 0;
    state.ModuleSourceReads := 0;
    state.ClearCount := 0;
    state.Revision := 1;
    state.AppendOnWait := false;
    state.FileData[0] := #0;
    host.Context := @state;
    host.ReadInput := nil;
    host.WriteOutput := @CaptureOutput;
    host.WriteError := @CaptureError;
    host.LoadText := @LoadTestModule;
    host.LoadArguments := nil;
    host.GetLocation := @GetTestLocation;
    host.SetLocation := @SetTestLocation;
    host.ListItems := @TestListItems;
    host.LoadEnvironment := nil;
    host.StoreEnvironment := nil;
    host.ListExecutables := nil;
    host.ExecuteExternal := @TestExternal;
    host.ConsoleInput := 0;
    host.StartExternal := nil;
    host.StartJob := nil;
    host.ReadHandle := nil;
    host.WriteHandle := nil;
    host.WaitHandles := nil;
    host.ControlChild := nil;
    host.ReleaseChild := nil;
    host.OpenStream := @OpenTestStream;
    host.ReadStream := @ReadTestStream;
    host.WriteStream := @WriteTestStream;
    host.CloseStream := @CloseTestStream;
    host.OpenWatch := @OpenTestWatch;
    host.WatchRevision := @TestWatchRevision;
    host.AwaitRevision := @TestAwaitRevision;
    host.ItemInfo := @TestItemInfo;
    host.CreateItem := nil;
    host.ClearItem := @ClearTestItem;
    host.DeleteItem := nil;
    host.RenameItem := nil;
    host.ReadClock := nil;
    host.MonotonicTime := nil;
    host.Sleep := nil;
    host.OpenPersistent := nil;
    host.ReadPersistent := nil;
    host.WritePersistent := nil;
    host.SeekPersistent := nil;
    host.SizePersistent := nil;
    host.FlushPersistent := nil;
    if not InitSession(session, arena, host) then begin
        test.harness.Assert(context, false, 'initialize module registry');
        kfree(void(memory));
        exit;
    end;
    command := FindCommand(session.Modules, 'write-output');
    test.harness.Assert(context, (command <> nil) and SameName(command^.Owner^.Name, 'Ash.Core'), 'built-in command is exported by a module');
    candidate := CompleteCommand(session.Modules, 'get-', 4, 32, nil, false);
    test.harness.Assert(context, SameName(candidate, 'Get-Alias'), 'completion uses case-insensitive alphabetical matching');
    candidate := CompleteCommand(session.Modules, 'get-', 4, 32, candidate, false);
    test.harness.Assert(context, SameName(candidate, 'Get-ChildItem'), 'completion cycles forward');
    candidate := CompleteCommand(session.Modules, 'get-', 4, 32, candidate, true);
    test.harness.Assert(context, SameName(candidate, 'Get-Alias'), 'completion cycles backward');
    candidate := CompleteCommand(session.Modules, 'get-', 4, 32, candidate, true);
    test.harness.Assert(context, SameName(candidate, 'Get-Variable'), 'completion wraps in reverse');
    test.harness.Assert(context, CompleteCommand(session.Modules, 'missing', 7, 32, nil, false) = nil, 'completion leaves unmatched prefixes alone');
    test.harness.Assert(context, CompleteCommand(session.Modules, 'get-', 4, 3, nil, false) = nil, 'completion respects line capacity');
    command := FindCommand(session.Modules, 'Get-History');
    test.harness.Assert(context, SameName(CompleteParameter(command, '-Cou', 4, 32, nil, false), '-Count'), 'parameter completion uses command metadata');
    test.harness.Assert(context, CompletionMatches(session, '[System.Te', 'System.Text.Encoding]'), 'complete qualified built-in type names');
    test.harness.Assert(context, CompletionMatches(session, '[Text.Encoding]::Uni', 'Unicode'), 'complete static encoding properties');
    test.harness.Assert(context, CompletionMatches(session, '[Text.Encoding]::UTF8.GetBytes', 'GetBytes('), 'complete methods on a known static property');
    test.harness.Assert(context, RunText(session, 'enum CompletionState { Ready; Waiting }; function Set-CompletionState { param([CompletionState]$State) $State }; function Select-CompletionColor { param([ValidateSet("Red","Green","Blue Sky")][string]$Color) $Color }'), 'declare completion metadata');
    test.harness.Assert(context, CompletionMatches(session, '[CompletionState]::Re', 'Ready'), 'complete declared enum members');
    test.harness.Assert(context, CompletionMatches(session, 'Set-CompletionState -State Wa', 'Waiting'), 'complete enum parameter values');
    test.harness.Assert(context, CompletionMatches(session, 'Select-CompletionColor -Color Gre', 'Green'), 'complete ValidateSet parameter values');
    test.harness.Assert(context, CompletionMatches(session, 'Select-CompletionColor -Color ''Blue', '''Blue Sky'''), 'quote incomplete ValidateSet values');
    test.harness.Assert(context, CompletionMatches(session, 'Get-Content -Encoding BigEndianU', 'BigEndianUnicode'), 'complete native encoding values');
    test.harness.Assert(context, CompletionMatches(session, '(Get-Content /bin/sample.txt -Ra', '-Raw'), 'complete parameters within nested commands');
    test.harness.Assert(context, RunText(session, '$completionObject = [PSCustomObject]@{Name="Ash";FullName="/bin/ash"}'), 'create object for member completion');
    test.harness.Assert(context, CompletionMatches(session, '$completionObj', '$completionObject'), 'complete session variables');
    test.harness.Assert(context, CompletionMatches(session, '$completionObject.Fu', 'FullName'), 'complete object properties without evaluation');
    test.harness.Assert(context, CompletionMatches(session, '$completionObject | Select-Object -Property Fu', 'FullName'), 'complete pipeline property names');
    test.harness.Assert(context, CompletionMatches(session, 'Get-ChildItem | Select-Object -Property Le', 'Length'), 'complete known directory object properties without reading disk');
    test.harness.Assert(context, RunText(session, '$completionObject = $null; Remove-Variable completionObject'), 'release completion fixture');
    test.harness.Assert(context, RunText(session, '$help = Get-Help gc; $help.Name; $help.Synopsis; $help = $null'), 'resolve alias help as a structured object');
    test.harness.Assert(context, stringEquals(@state.Output[0], 'Get-Content'#10'Reads content from a VFS item.'#10), 'help retains command name and synopsis');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'function Get-HelpSample { <#'#10'.SYNOPSIS'#10'Sample function help.'#10'.EXAMPLE'#10'Get-HelpSample'#10'#>'#10'42 }; $help = Get-Help Get-HelpSample; $help.Synopsis; $help = $null'), 'associate comment-based help with a function');
    test.harness.Assert(context, stringEquals(@state.Output[0], 'Sample function help.'#10), 'function help exposes its authored synopsis');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '(Get-Module Ash.Core).Name; (Get-Module Ash.Core).ExportedCommands.Count -gt 0; @(Get-Module Ash.Core).Count'), 'capture command results before member access and array construction');
    test.harness.Assert(context, stringEquals(@state.Output[0], 'Ash.Core'#10'True'#10'1'#10), 'parenthesized and array command expressions preserve result objects');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '(1..3 | Measure-Object).Count; (1 + 2) * 3; Write-Output (Get-Module Ash.Core).Name; "Values: $(Write-Output one,two)"'), 'evaluate command pipelines, arithmetic, argument expressions and interpolation');
    test.harness.Assert(context, stringEquals(@state.Output[0], '3'#10'9'#10'Ash.Core'#10'Values: one two'#10), 'command subexpressions compose with surrounding expressions');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'Test-Path /bin -PathType Container; Join-Path /bin app; Split-Path /bin/app -Leaf'), 'standard path commands use the host and logical paths');
    test.harness.Assert(context, stringEquals(@state.Output[0], 'True'#10'/bin/app'#10'app'#10), 'path commands return typed existence and text components');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'Set-Variable sample 42; Get-Variable sample -ValueOnly; Remove-Variable sample'), 'manage session variables with standard cmdlets');
    test.harness.Assert(context, stringEquals(@state.Output[0], '42'#10), 'variable cmdlets preserve typed values');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$decoded = Write-Output ''{"Name":"Ash","Count":2}'' | ConvertFrom-Json | ConvertTo-Json -Compress | ConvertFrom-Json; $decoded.Name; $decoded.Count'), 'round trip a JSON object through the pipeline');
    test.harness.Assert(context, stringEquals(@state.Output[0], 'Ash'#10'2'#10), 'JSON preserves property names and integer values');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$decoded | Export-Csv /output; $csv = Import-Csv /output; $csv.Name; $csv.Count; $decoded = $null; $csv = $null'), 'round trip an object through CSV streams');
    test.harness.Assert(context, stringEquals(@state.Output[0], 'Ash'#10'2'#10), 'CSV preserves text columns');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$row = New-Object PSObject -Property @{Name="Ash"; Count=2}; $row | Add-Member NoteProperty Extra 3; $row.Extra; $row.Name'), 'construct and extend objects');
    test.harness.Assert(context, stringEquals(@state.Output[0], '3'#10'Ash'#10), 'note properties persist on the original object');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$csv = $row | ConvertTo-Csv -Delimiter '';'' | ConvertFrom-Csv -Delimiter '';''; $csv.Name; $csv.Count; $csv.Extra'), 'round trip pipeline CSV without touching a file');
    test.harness.Assert(context, stringEquals(@state.Output[0], 'Ash'#10'2'#10'3'#10), 'CSV pipeline preserves named columns');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$kv = ConvertFrom-StringData "Name=Ash`nCount=2"; $kv.Name; $kv.Count; $kv["Count"]'), 'convert key-value strings into a hashtable');
    test.harness.Assert(context, stringEquals(@state.Output[0], 'Ash'#10'2'#10'2'#10), 'string data preserves values');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '1..3 | Tee-Object -Variable captured | Out-Null; $captured[1]; New-Alias temporary Write-Output; temporary hi; Remove-Alias temporary; New-Variable sampleNew 42; $sampleNew'), 'tee objects and manage aliases and variables');
    test.harness.Assert(context, stringEquals(@state.Output[0], '2'#10'hi'#10'42'#10) and (FindCommand(session.Modules, 'temporary') = nil), 'tee retains typed output and alias removal hides the alias');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'Set-Location /; Push-Location /bin -StackName Work; (Get-Location -StackName Work).Path; (Get-Location).Path; Pop-Location -StackName Work; (Get-Location).Path'), 'push and restore named locations');
    test.harness.Assert(context, stringEquals(@state.Output[0], '/'#10'/bin'#10'/'#10), 'named location stacks retain the original path');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$selector = { $_ * 2 }; $calculated = 1..3 | Select-Object @{Name="Double";Expression=$selector}; $calculated[2].Double; (1..3 | Measure-Object -Property $selector -Sum).Sum'), 'store and reuse calculated scriptblock values');
    test.harness.Assert(context, stringEquals(@state.Output[0], '6'#10'12'#10), 'calculated properties preserve numeric values and pipeline context');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '1,3,2 | Sort-Object { 0 - $_ }; (1,2,3,4 | Group-Object { $_ % 2 } | Measure-Object).Count'), 'sort and group by calculated keys');
    test.harness.Assert(context, stringEquals(@state.Output[0], '3'#10'2'#10'1'#10'2'#10), 'calculated sorting and grouping return original records');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$formatRow = [PSCustomObject]@{Name="Ash"; Number=1234.567}; $formatRow | Format-Table Name,@{Label="Total";Expression="Number";FormatString="N2";Width=12;Alignment="Right"}'), 'format a calculated table column');
    test.harness.Assert(context, stringContains(@state.Output[0], 'Total') and stringContains(@state.Output[0], '1,234.57'), 'numeric formatting rounds and groups digits');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'Get-ChildItem /bin | Format-Table Name,@{Name="KB";Expression={$_.Length / 1024};FormatString="N2"}'), 'calculate sizes for files and directories together');
    test.harness.Assert(context, stringContains(@state.Output[0], 'app') and stringContains(@state.Output[0], 'sample.txt') and
        stringContains(@state.Output[0], '0.00') and stringContains(@state.Output[0], '0.04'), 'null directory length converts to zero during division');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$null / 1024; 5 + $null; $null - 5; 5 * $null; $null * 5') and
        stringEquals(@state.Output[0], '0'#10'5'#10'-5'#10'0'#10), 'arithmetic follows numeric null conversion rules');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$formatRow | Format-Table Name -HideTableHeaders; $formatRow | Format-List @{Name="Rounded";Expression="Number";FormatString="F1"} -GroupBy Name'), 'format a hidden table header and grouped list');
    test.harness.Assert(context, stringContains(@state.Output[0], 'Rounded : 1234.6') and stringContains(@state.Output[0], 'Name: Ash'), 'list display includes calculated text and group heading');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$formatRow | Format-Table @{n="Hex";e={255};f="X8"},@{n="Decimal";e={7};f="D4"}'), 'format integer hexadecimal and zero-padded decimal columns');
    test.harness.Assert(context, stringContains(@state.Output[0], '000000FF') and stringContains(@state.Output[0], '0007'), 'integer formats preserve requested precision');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'Write-Output 1,1,2 | Get-Unique'), 'remove adjacent duplicate pipeline values');
    test.harness.Assert(context, stringEquals(@state.Output[0], '1'#10'2'#10), 'Get-Unique emits distinct adjacent values');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'Write-Host "hello from Ash"'), 'invoke built-in through module registry');
    test.harness.Assert(context, stringEquals(@state.Output[0], 'hello from Ash'#10), 'render quoted argument');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'Write-Host -Separator / -NoNewline one two'), 'bind named switches and values with remaining arguments');
    test.harness.Assert(context, stringEquals(@state.Output[0], 'one/two'), 'Write-Host respects Separator and NoNewline');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'Write-Output -InputObject hello -OutVariable result; $result[0]'), 'common OutVariable captures output and forwards it');
    test.harness.Assert(context, stringEquals(@state.Output[0], 'hello'#10 + 'hello'#10), 'OutVariable retains the emitted result');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'echo hello'), 'resolve PowerShell output alias');
    test.harness.Assert(context, stringEquals(@state.Output[0], 'hello'#10), 'alias forwards arguments');
    test.harness.Assert(context, RunText(session, 'cd /bin') and SameName(state.Location, '/bin'), 'change directory using host alias');
    test.harness.Assert(context, not RunText(session, 'Set-Location /missing -ErrorAction Stop') and SameName(state.Location, '/bin'), 'invalid location preserves current directory');
    test.harness.Assert(context, RunText(session, 'cd ..') and SameName(state.Location, '/'), 'navigate to parent directory');
    test.harness.Assert(context, RunText(session, 'Set-Alias say Write-Host'), 'create session alias');
    test.harness.Assert(context, SameName(CompleteCommand(session.Modules, 'sa', 2, 32, 'sal', false), 'say'), 'completion discovers new aliases');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'say hello again'), 'invoke custom alias');
    test.harness.Assert(context, stringEquals(@state.Output[0], 'hello again'#10), 'custom alias forwards arguments');
    test.harness.Assert(context, RunText(session, '/demo "one two" "" last'), 'external command receives NUL-separated quoted and empty arguments');
    test.harness.Assert(context, session.LastExitCode = 23, 'external command retains exit status');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'Write-Output $LASTEXITCODE'), 'read native exit status from automatic variable');
    test.harness.Assert(context, stringEquals(@state.Output[0], '23'#10), 'native exit status renders as decimal');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$LASTEXITCODE'), 'evaluate standalone automatic variable');
    test.harness.Assert(context, stringEquals(@state.Output[0], '23'#10), 'standalone variable renders its value');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$message = ''hello'''), 'assign a session variable');
    test.harness.Assert(context, state.OutputLength = 0, 'assignment does not emit output');
    test.harness.Assert(context, RunText(session, '$MESSAGE'), 'resolve a standalone variable case-insensitively');
    test.harness.Assert(context, stringEquals(@state.Output[0], 'hello'#10), 'standalone session variable emits its value');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$copy = $message; $message = 42; $copy; $message'), 'copy and replace variable values');
    test.harness.Assert(context, stringEquals(@state.Output[0], 'hello'#10'42'#10), 'copied and updated values remain independent');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$message = $null; $message; $unassigned'), 'evaluate null and unset variables');
    test.harness.Assert(context, state.OutputLength = 0, 'null values emit no output');
    test.harness.Assert(context, RunText(session, '$test = Get-ChildItem'), 'capture directory objects in a variable');
    test.harness.Assert(context, state.OutputLength = 0, 'command assignment suppresses result display');
    test.harness.Assert(context, RunText(session, '$test[0].Name; $test[0].FullName; $test[1].Length; $test.Count'), 'access indexed visible and hidden properties');
    test.harness.Assert(context, stringEquals(@state.Output[0], 'app'#10 + '/bin/app'#10 + '42'#10 + '2'#10), 'directory objects retain sorted metadata');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'Get-ChildItem -Filter *.txt -Name'), 'bind filesystem filter and name parameters');
    test.harness.Assert(context, stringEquals(@state.Output[0], 'sample.txt'#10), 'filesystem filter matches the file name');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$test.Name'), 'enumerate a property across array members');
    test.harness.Assert(context, stringEquals(@state.Output[0], 'app'#10 + 'sample.txt'#10), 'member enumeration preserves object order');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$saved = $test; $test = $null; $saved[0].PSIsContainer; $saved[0].FullName'), 'retain a result after reassigning the original variable');
    test.harness.Assert(context, stringEquals(@state.Output[0], 'True'#10 + '/bin/app'#10), 'shared values retain members until released');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$saved'), 'format a stored object collection');
    test.harness.Assert(context, stringContains(@state.Output[0], 'Directory: /bin') and stringContains(@state.Output[0], 'sample.txt'), 'stored directory objects retain their table view');
    test.harness.Assert(context, not stringContains(@state.Output[0], 'FullName'), 'hidden properties are omitted from default tables');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$native = /demo "one two" "" last; $native[1]'), 'capture native output lines');
    test.harness.Assert(context, stringEquals(@state.Output[0], 'two'#10), 'native stdout is captured as text values');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$selected = Get-ChildItem | Where-Object { $_.Length -gt 0 } | Select-Object Name,FullName; $selected.Name; $selected.FullName'), 'filter and project typed directory objects');
    test.harness.Assert(context, stringEquals(@state.Output[0], 'sample.txt'#10 + '/bin/sample.txt'#10), 'pipeline preserves selected visible and hidden properties');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '3,1,2,1 | Sort-Object -Unique | ForEach-Object { $_ + 1 }'), 'sort and transform integer pipeline input');
    test.harness.Assert(context, stringEquals(@state.Output[0], '2'#10'3'#10'4'#10), 'sort and transformation preserve integer values');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '1..3 | ForEach-Object { $_ * 2 }'), 'generate integer ranges and multiply pipeline values');
    test.harness.Assert(context, stringEquals(@state.Output[0], '2'#10'4'#10'6'#10), 'range and multiplication yield typed integers');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$saved | Where-Object Length -GT 0 | ForEach-Object Name'), 'bind simplified property filter and member projection');
    test.harness.Assert(context, stringEquals(@state.Output[0], 'sample.txt'#10), 'property comparison selects matching entries');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$stats = 3,1,2 | Measure-Object -Sum -Minimum -Maximum; $stats.Count; $stats.Sum; $stats.Minimum; $stats.Maximum'), 'measure typed pipeline input');
    test.harness.Assert(context, stringEquals(@state.Output[0], '3'#10'6'#10'1'#10'3'#10), 'measure returns structured integer statistics');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$map = @{ Name = ''Ash''; Version = 1; Nested = @{ Enabled = $true } }; $map[''name'']; $map.Nested.Enabled; $map.Count; $map.Keys'), 'construct and inspect nested hashtables');
    test.harness.Assert(context, stringEquals(@state.Output[0], 'Ash'#10'True'#10'3'#10'Name'#10'Version'#10'Nested'#10), 'hashtables preserve typed values and case-insensitive keys');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$key = ''Version''; $map[$key] = 2; $map.New = ''yes''; $map.Nested.Enabled = $false; $map.Version; $map[''NEW'']; $map.Nested.Enabled; $map.Count'), 'assign dynamic keys and nested members');
    test.harness.Assert(context, stringEquals(@state.Output[0], '2'#10'yes'#10'False'#10'4'#10), 'hashtable assignment adds or replaces keys');
    test.harness.Assert(context, not RunText(session, '$map.Self = $map'), 'reject circular hashtable references');
    test.harness.Assert(context, not RunText(session, '$duplicate = @{ Name = 1; name = 2 }'), 'reject duplicate case-insensitive keys');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$growing = @{}; foreach ($n in 1..20) { $growing["key$n"] = $n }; $growing.Count; $growing[''KEY20'']; $growing[''key1'']'), 'grow and rehash a hashtable with dynamic string keys');
    test.harness.Assert(context, stringEquals(@state.Output[0], '20'#10'20'#10'1'#10), 'hash table rehashing retains old and new entries');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$custom = [PSCustomObject]@{ Name = ''Alpha''; Score = 10; ''Display Name'' = ''Alpha display'' }; $alias = $custom; $custom.Score = 15; $alias.Score; $custom.''Display Name''; ([PSCustomObject]$map).Name'), 'construct custom objects and mutate shared properties');
    test.harness.Assert(context, stringEquals(@state.Output[0], '15'#10'Alpha display'#10'Ash'#10), 'custom objects preserve shared typed properties and quoted names');
    test.harness.Assert(context, not RunText(session, '$custom.Missing = 1'), 'reject undeclared custom object properties');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$objects = 1..3 | ForEach-Object { [PSCustomObject]@{ Name = "Item $_"; Score = $_ * 10 } }; $objects[0].Score = 50; $objects | Sort-Object Score -Descending | Select-Object -First 1 -ExpandProperty Name'), 'construct objects in a pipeline and update an indexed object');
    test.harness.Assert(context, stringEquals(@state.Output[0], 'Item 1'#10), 'custom object pipelines retain numeric properties');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$empty = @(); $empty.Count; $one = @([PSCustomObject]@{ Name = ''one'' }); $one.Count; [int]''5'' * 2'), 'evaluate array expressions and scalar casts');
    test.harness.Assert(context, stringEquals(@state.Output[0], '0'#10'1'#10'10'#10), 'explicit arrays and scalar casts preserve types');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'function Read-Object([PSCustomObject]$InputObject) { $InputObject.Name }; Read-Object $map'), 'convert function arguments using the custom object type annotation');
    test.harness.Assert(context, stringEquals(@state.Output[0], 'Ash'#10), 'typed function parameters use the shared object conversion');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'Write-Output @{ Name = ''Ash''; Version = 2 }'), 'pass a hashtable expression as a command argument');
    test.harness.Assert(context, stringContains(@state.Output[0], 'Name') and stringContains(@state.Output[0], 'Value') and stringContains(@state.Output[0], 'Version'), 'hashtables render a key-value table');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$numbers = 1,2,3; foreach ($n in $numbers) { if ($n -gt 1) { Write-Output "item $n" } else { Write-Output first } }'), 'execute foreach and conditional blocks with interpolation');
    test.harness.Assert(context, stringEquals(@state.Output[0], 'first'#10'item 2'#10'item 3'#10), 'control flow and interpolation select the expected output');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$n = 0; while ($n -lt 3) { $n = $n + 1 }; $n'), 'execute a while loop with checked arithmetic');
    test.harness.Assert(context, stringEquals(@state.Output[0], '3'#10), 'while updates the session variable');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$saved | Format-List Name,FullName'), 'format selected object properties as a list');
    test.harness.Assert(context, stringContains(@state.Output[0], 'FullName : /bin/app'), 'list output aligns property names');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '/demo "one two" "" last | Sort-Object -Descending'), 'capture native stdout into an object pipeline');
    test.harness.Assert(context, stringEquals(@state.Output[0], 'two'#10'one'#10), 'native text lines can be sorted');
    test.harness.Assert(context, not RunText(session, 'Write-Output hello |'), 'reject incomplete pipelines');
    SaveHistory(arena, session.History, 'first', 5, true);
    SaveHistory(arena, session.History, 'second', 6, false);
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$entries = Get-History; $entries[0].Id; $entries[1].CommandLine; $entries[1].ExecutionStatus'), 'capture structured history entries');
    test.harness.Assert(context, stringEquals(@state.Output[0], '1'#10 + 'second'#10 + 'Failed'#10), 'history exposes stable IDs, commands and status');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$entry = ghy -Count 1; $entry.CommandLine; $entry = h -Id 1; $entry.CommandLine'), 'history aliases support count and ID selection');
    test.harness.Assert(context, stringEquals(@state.Output[0], 'second'#10 + 'first'#10), 'history selects newest and explicit entries');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'history -Count 0') and (state.OutputLength = 0), 'history alias accepts an empty selection');
    SaveHistory(arena, session.History, 'Write-Output replayed', 21, true);
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'Invoke-History 3; Clear-History -Id 2; (Get-History -Count 1).Id'), 'invoke and selectively clear history');
    test.harness.Assert(context, stringEquals(@state.Output[0], 'replayed'#10'3'#10) and (session.History.Count = 2), 'history removal preserves remaining IDs');
    state.ErrorLength := 0;
    state.Error[0] := #0;
    test.harness.Assert(context, not RunText(session, 'no-such-command'), 'reject unknown command');
    test.harness.Assert(context, stringEquals(@state.Error[0], 'no-such-command: The term ''no-such-command'' is not recognized as a name of a cmdlet, function, script file, or executable program.'#10 + 'Check the spelling of the name, or if a path was included, verify that the path is correct and try again.'#10), 'report PowerShell-style command discovery error');
    state.OutputLength := 0;
    state.Output[0] := #0;
    state.ErrorLength := 0;
    state.Error[0] := #0;
    test.harness.Assert(context, RunText(session, 'Write-Output one > /output; Write-Output two >> /output'), 'redirect and append cmdlet results');
    test.harness.Assert(context, (state.OutputLength = 0) and stringEquals(@state.FileData[0], 'one'#10'two'#10), 'file receives output instead of console');
    test.harness.Assert(context, RunText(session, 'Write-Output replacement 1> /output'), 'replace file with explicit success stream');
    test.harness.Assert(context, stringEquals(@state.FileData[0], 'replacement'#10), 'overwrite discards prior file contents');
    test.harness.Assert(context, RunText(session, 'Write-Output < /output') and stringEquals(@state.Output[0], 'replacement'#10), 'file input becomes cmdlet pipeline text');
    test.harness.Assert(context, not RunText(session, 'no-such-command 2> /output'), 'redirect command error');
    test.harness.Assert(context, (state.ErrorLength = 0) and stringContains(@state.FileData[0], 'not recognized'), 'diagnostic goes to error redirection');
    test.harness.Assert(context, not RunText(session, 'no-such-command > /output 2>&1') and stringContains(@state.FileData[0], 'not recognized'), 'merge command error into redirected output');
    expected := 'one'#13#10#13#10'two'#10'three';
    state.FileLength := 0;
    CaptureText(expected, TextLength(expected), @state.FileData[0], SizeOf(state.FileData), state.FileLength);
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'Get-Content /output'), 'read file content as line objects');
    test.harness.Assert(context, stringEquals(@state.Output[0], 'one'#10#10'two'#10'three'#10), 'preserve empty lines and accept CRLF and LF');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'gc -LiteralPath /output -Raw') and stringEquals(@state.Output[0], 'one'#13#10#13#10'two'#10'three'#10), 'raw text preserves original line endings');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'cat /output -Head 1; type /output -Tail 2') and stringEquals(@state.Output[0], 'one'#10'two'#10'three'#10), 'content aliases and head and tail counts');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$contentGroups = Get-Content /output -ReadCount 2; $contentGroups.Count; $contentGroups[0].Count') and stringEquals(@state.Output[0], '2'#10'2'#10), 'read count groups lines into arrays');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$contentCount = ''/output'' | Get-Content | Measure-Object; $contentCount.Count') and stringEquals(@state.Output[0], '4'#10), 'content accepts a pipeline path and produces pipeline objects');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'Get-Content /output -TotalCount 0') and (state.OutputLength = 0), 'zero count returns no content');
    state.FileLength := 3;
    state.FileData[0] := #0;
    state.FileData[1] := 'A';
    state.FileData[2] := #$FF;
    state.FileData[3] := #0;
    test.harness.Assert(context, RunText(session, 'Get-Content /output -AsByteStream') and stringEquals(@state.Output[0], '0'#10'65'#10'255'#10), 'byte stream preserves binary values');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'Set-Content /output first,second'), 'replace content using positional path and multiple values');
    test.harness.Assert(context, (state.OutputLength = 0) and stringEquals(@state.FileData[0], 'first'#10'second'#10), 'set content is silent and writes each value on a line');
    test.harness.Assert(context, RunText(session, 'Add-Content -LiteralPath /output -Value third,fourth -NoNewline -PassThru'), 'append without newlines and return written values');
    test.harness.Assert(context, stringEquals(@state.FileData[0], 'first'#10'second'#10'thirdfourth') and stringEquals(@state.Output[0], 'third'#10'fourth'#10), 'append preserves previous data and pass-through objects');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'Set-Content -Path /output,/output -Value one,two'), 'bind comma-separated paths and values independently');
    test.harness.Assert(context, stringEquals(@state.FileData[0], 'one'#10'two'#10), 'multiple paths do not become content values');
    test.harness.Assert(context, RunText(session, 'sc -LiteralPath /output literal'), 'bind positional content with literal path');
    test.harness.Assert(context, stringEquals(@state.FileData[0], 'literal'#10), 'literal path binding preserves the positional value');
    test.harness.Assert(context, RunText(session, 'Write-Output alpha,beta | Set-Content /output; Write-Output gamma | ac /output'), 'consume pipeline objects for replace and append');
    test.harness.Assert(context, stringEquals(@state.FileData[0], 'alpha'#10'beta'#10'gamma'#10), 'pipeline values retain their ordering');
    test.harness.Assert(context, RunText(session, '0,65,255 | Set-Content /output -AsByteStream'), 'write binary byte values directly');
    test.harness.Assert(context, (state.FileLength = 3) and (state.FileData[0] = #0) and (state.FileData[1] = 'A') and (state.FileData[2] = #$FF), 'binary writes preserve embedded zeros');
    test.harness.Assert(context, RunText(session, 'Get-Content /output -AsByteStream -Raw | Set-Content /output -AsByteStream'), 'copy binary content through the object pipeline');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$binary = Get-Content /output -AsByteStream -Raw; $binary.GetType().Name; $binary.Length; $binary[1]; $binary -join '',''') and
        stringEquals(@state.Output[0], 'Byte[]'#10'3'#10'65'#10'0,65,255'#10), 'raw content retains compact byte-array type and indexing');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$binary = [BitConverter]::GetBytes([uint32]305419896); $binary -join '',''; [BitConverter]::ToUInt32($binary,0); [Convert]::ToBase64String($binary)') and
        stringEquals(@state.Output[0], '120,86,52,18'#10'305419896'#10'eFY0Eg=='#10), 'round-trip UInt32 bytes and Base64');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$binary = [Convert]::FromBase64String(''AAH/''); $binary[1] = 42; $binary -join '',''; [BitConverter]::ToUInt64([BitConverter]::GetBytes([uint64]''18446744073709551615''),0)') and
        stringEquals(@state.Output[0], '0,42,255'#10'18446744073709551615'#10), 'mutate byte arrays and round-trip maximum UInt64');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, not RunText(session, 'Set-Content /output -AsByteStream 256') and (state.FileLength = 3) and (state.FileData[2] = #$FF), 'invalid bytes do not truncate existing content');
    test.harness.Assert(context, RunText(session, 'Set-Content /output -Value unchanged -WhatIf') and (state.FileLength = 3), 'WhatIf leaves content unchanged');
    test.harness.Assert(context, RunText(session, 'Set-Content /output -Value x -NoNewline -Encoding utf8BOM; Add-Content /output -Value y -NoNewline -Encoding utf8BOM'), 'write and append UTF-8 with a byte-order mark');
    test.harness.Assert(context, (state.FileLength = 5) and (state.FileData[0] = #$EF) and (state.FileData[1] = #$BB) and (state.FileData[2] = #$BF) and (state.FileData[3] = 'x') and (state.FileData[4] = 'y'), 'append does not duplicate the BOM');
    test.harness.Assert(context, not RunText(session, 'Clear-Content /missing -ErrorAction Stop') and (state.FileLength = 5), 'clear requires an existing item');
    test.harness.Assert(context, RunText(session, 'clc /output') and (state.FileLength = 0) and (state.ClearCount = 1), 'clear content uses explicit host clear');
    test.harness.Assert(context, RunText(session, 'Set-Content /output -Value original; Set-Content /output -Value '''' -NoNewline') and
        (state.FileLength = 0) and (state.ClearCount = 2), 'zero-length replacement uses explicit host clear');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'Get-Content /output') and (state.OutputLength = 0), 'empty file remains readable');
    test.harness.Assert(context, RunText(session, 'Set-Content /output one'), 'prepare content for change notification');
    state.AppendOnWait := true;
    test.harness.Assert(context, RunText(session, 'Get-Content /output -Wait -TotalCount 2') and
        stringEquals(@state.Output[0], 'one'#10'two'#10), 'wait for appended content and return at the count limit');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$notification = Watch-Item /output -Revision 1 -TimeoutMilliseconds 0; $notification.Revision; $notification.Changed') and
        stringEquals(@state.Output[0], '2'#10'True'#10), 'watch an explicitly supplied previous revision');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'Watch-Item /output -TimeoutMilliseconds 0') and (state.OutputLength = 0), 'a watch timeout produces no event');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$enc = [System.Text.Encoding]::Unicode; $encBytes = $enc.GetBytes(''A'#$C3#$A9#$F0#$9F#$98#$80'''); $encBytes -join '',''; $enc.GetString($encBytes); $enc.GetPreamble() -join '',''; $enc = $null; $encBytes = $null') and
        stringEquals(@state.Output[0], '65,0,233,0,61,216,0,222'#10'A'#$C3#$A9#$F0#$9F#$98#$80#10'255,254'#10), 'UTF-16 handles supplementary Unicode scalars and preambles');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '[Text.Encoding]::UTF8.GetByteCount('''#$C3#$A9'''); [Text.Encoding]::ASCII.GetBytes('''#$C3#$A9''') -join '',''; $enc = [Text.Encoding]::GetEncoding(12001); $enc.GetBytes(''A'') -join '',''; $enc.CodePage; $enc = $null') and
        stringEquals(@state.Output[0], '2'#10'63'#10'0,0,0,65'#10'12001'#10), 'encoding objects support UTF-8 byte counts, ASCII fallback and numeric code pages');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'Set-Content /output -Value A -Encoding Unicode -NoNewline; Add-Content /output -Value B -NoNewline; Get-Content /output -Raw; (Get-Content /output -AsByteStream -Raw) -join '',''') and
        stringEquals(@state.Output[0], 'AB'#10'255,254,65,0,66,0'#10), 'content appends in the existing UTF-16 encoding without another BOM');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'Set-Content /output -Value A -Encoding BigEndianUTF32 -NoNewline; Get-Content /output -Raw; (Get-Content /output -AsByteStream -Raw) -join '',''') and
        stringEquals(@state.Output[0], 'A'#10'0,0,254,255,0,0,0,65'#10), 'UTF-32 BOM detection and raw byte preservation');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '[PSCustomObject]@{Name="first";Number=1} | Export-Csv /output -Encoding Unicode; [PSCustomObject]@{Number=2;Name="second"} | Export-Csv /output -Append; (Import-Csv /output).Name') and
        stringEquals(@state.Output[0], 'first'#10'second'#10), 'CSV append preserves the original encoding and header order');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'Write-Output one | Out-File /output -Encoding BigEndianUnicode; Write-Output two | Out-File /output -Append; Get-Content /output') and
        stringEquals(@state.Output[0], 'one'#10'two'#10), 'formatted file output preserves encoding across appends');
    state.OutputLength := 0;
    state.Output[0] := #0;
    state.ErrorLength := 0;
    state.Error[0] := #0;
    test.harness.Assert(context, not RunText(session, '[Text.Encoding]::UTF8.GetString([byte[]]@(65,0,66))') and
        stringContains(@state.Error[0], 'embedded NUL'), 'decoded text rejects embedded NUL with a specific diagnostic');
    state.ErrorLength := 0;
    state.Error[0] := #0;
    test.harness.Assert(context, RunText(session, 'Import-Module /demo.psm1'), 'import script module through host');
    test.harness.Assert(context, RunText(session, 'Import-Module /exports.psm1') and (FindCommand(session.Modules, 'Get-PrivateSample') = nil), 'explicit module exports hide private functions');
    test.harness.Assert(context, RunText(session, 'Get-PublicSample') and stringEquals(@state.Output[0], '42'#10), 'exported functions can call private module functions');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'Remove-Module exports') and (FindCommand(session.Modules, 'Get-PublicSample') = nil), 'remove module and its exported commands');
    test.harness.Assert(context, RunText(session, '(Get-Module).ExportedCommands | Where-Object { $_ -eq ''Get-Greeting'' }') and stringEquals(@state.Output[0], 'Get-Greeting'#10), 'enumerate collection-valued properties across multiple modules');
    state.OutputLength := 0;
    state.Output[0] := #0;
    ownerModule := FindModule(session.Modules, '/demo.psm1');
    command := FindCommand(session.Modules, 'Get-Greeting');
    test.harness.Assert(context, (ownerModule <> nil) and (command <> nil) and (command^.Owner = ownerModule), 'script function belongs to its module');
    test.harness.Assert(context, SameName(CompleteCommand(session.Modules, 'Get-G', 5, 32, nil, false), 'Get-Greeting'), 'completion discovers imported functions');
    test.harness.Assert(context, RunText(session, 'Get-Greeting'), 'invoke imported script function');
    test.harness.Assert(context, stringEquals(@state.Output[0], 'hello from module'#10), 'imported function output');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'Get-Add -Left 3'), 'bind parameters and defaults in an imported function');
    test.harness.Assert(context, stringEquals(@state.Output[0], '5'#10), 'imported function returns the expected typed value');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$outside = ''outer''; function Show-Scope { param($Name = ''default'') $outside; $outside = $Name; $local:outside; $global:outside }; Show-Scope -Name inner; $outside'), 'declare and invoke a function with a local scope');
    test.harness.Assert(context, stringEquals(@state.Output[0], 'outer'#10'inner'#10'outer'#10'outer'#10), 'function reads parent variables and writes locally');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'function Set-Scope { $global:outside = ''changed'' }; Set-Scope; $outside'), 'explicit global assignment from a function');
    test.harness.Assert(context, stringEquals(@state.Output[0], 'changed'#10), 'global assignment survives function return');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'function Get-Calc([int]$Number, [int]$Extra = 2, [switch]$Double) { if ($Double) { return ($Number + $Extra) * 2 }; return $Number + $Extra; Write-Output unreachable }; Get-Calc 3; Get-Calc -Number 3 -Double'), 'bind inline typed parameters and return from a conditional');
    test.harness.Assert(context, stringEquals(@state.Output[0], '5'#10'10'#10), 'defaults, switches and return have the expected behavior');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'function Test-Condition([int]$Number) { return ($Number -gt 0) }; if (Test-Condition 1) { ''yes'' }; if (Test-Condition 0) { ''unexpected'' } else { ''no'' }') and
        stringEquals(@state.Output[0], 'yes'#10'no'#10), 'evaluate command results in control-flow conditions');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'function Get-Args { $args.Count; $args[1] }; Get-Args one two'), 'collect undeclared positional arguments');
    test.harness.Assert(context, stringEquals(@state.Output[0], '2'#10'two'#10), 'args exposes remaining values');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'function Get-Value { ''first'' }; function Get-Value { ''second'' }; Get-Value; function Get-Outer { function Get-Inner { ''nested'' }; Get-Inner }; Get-Outer'), 'redefine functions and declare a scoped nested function');
    test.harness.Assert(context, stringEquals(@state.Output[0], 'second'#10'nested'#10) and (FindCommand(session.Modules, 'Get-Inner') = nil), 'new definitions replace old ones and nested functions leave scope');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'foreach ($n in 1..5) { if ($n -eq 2) { continue }; if ($n -eq 4) { break }; $n }'), 'break and continue propagate through conditional blocks');
    test.harness.Assert(context, stringEquals(@state.Output[0], '1'#10'3'#10), 'loop control selects the expected iterations');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'for ($i = 0; $i -lt 5; $i++) { if ($i -eq 2) { continue }; if ($i -eq 4) { break }; $i }'), 'execute for loop with postfix increment and loop control');
    test.harness.Assert(context, stringEquals(@state.Output[0], '0'#10'1'#10'3'#10), 'for loop runs its increment after continue and stops at break');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$i = 0; do { ++$i; $i } until ($i -ge 3); $i = 0; do { $i += 2; $i } while ($i -lt 4)'), 'execute do-until and do-while loops and compound assignment');
    test.harness.Assert(context, stringEquals(@state.Output[0], '1'#10'2'#10'3'#10'2'#10'4'#10), 'post-test loops evaluate the condition after the body');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$text = ''a''; $text += ''b''; $list = @(); $list += 1; $list += 2,3; $text; $list'), 'append strings and arrays with compound assignment');
    test.harness.Assert(context, stringEquals(@state.Output[0], 'ab'#10'1'#10'2'#10'3'#10), 'compound assignment retains typed collection elements');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'switch (1..4) { 1 { ''one'' } { $_ -gt 2 } { ''large'' } default { ''other'' } }'), 'switch matches literal, predicate and default cases');
    test.harness.Assert(context, stringEquals(@state.Output[0], 'one'#10'other'#10'large'#10'large'#10), 'switch iterates array input and exposes the current object');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'switch -Wildcard (''alpha'',''beta'') { ''a*'' { ''A''; continue } default { $_ } }'), 'switch wildcard matching and continue');
    test.harness.Assert(context, stringEquals(@state.Output[0], 'A'#10'beta'#10), 'continue advances the switch input');
    state.OutputLength := 0;
    state.ErrorLength := 0;
    state.Output[0] := #0;
    state.Error[0] := #0;
    test.harness.Assert(context, RunText(session, 'try { throw ''boom''; ''unreachable'' } catch { $_.Exception.Message } finally { ''finally'' }; ''after'''), 'catch a terminating error and always execute finally');
    test.harness.Assert(context, stringEquals(@state.Output[0], 'boom'#10'finally'#10'after'#10) and (state.ErrorLength = 0), 'caught errors expose a message without duplicate stderr output');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'try { try { throw ''nested'' } finally { ''inner'' } } catch { $_.Message }'), 'propagate an unhandled nested error to an outer catch');
    test.harness.Assert(context, stringEquals(@state.Output[0], 'inner'#10'nested'#10), 'nested finally runs before the outer catch');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'function Test-Finally { try { return 7 } finally { ''cleaned'' } }; Test-Finally'), 'run finally during function return');
    test.harness.Assert(context, stringEquals(@state.Output[0], '7'#10'cleaned'#10), 'finally output survives a return');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$counter = 99; Import-Module /private.psm1; Get-PrivateCount; Get-PrivateCount; $counter'), 'initialize a private persistent module scope');
    test.harness.Assert(context, stringEquals(@state.Output[0], '1'#10'2'#10'99'#10), 'module state persists without changing the global variable');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$marker = ''global''; & ''/script.ps1'' -Number 3 -Factor 4 extra; $marker'), 'invoke a script file with named parameters and its own script scope');
    test.harness.Assert(context, stringEquals(@state.Output[0], 'script'#10'12'#10'extra'#10'global'#10) and (FindCommand(session.Modules, 'Get-ScriptNumber') = nil), 'script scope and parameters are released on return');
    state.OutputLength := 0;
    state.Output[0] := #0;
    scriptSource := 'param([int]$Number) $Number * 2; $args[0]';
    test.harness.Assert(context, ExecuteScriptFile(session, scriptSource, TextLength(scriptSource), PChar('-Number'#0'3'#0'extra'#0), 16), 'bind script arguments from process NUL records');
    test.harness.Assert(context, stringEquals(@state.Output[0], '6'#10'extra'#10), 'launch arguments bind without reparsing their text');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$command = ''Write-Output''; & $command dynamic'), 'invoke a command name stored in a variable');
    test.harness.Assert(context, stringEquals(@state.Output[0], 'dynamic'#10), 'dynamic call preserves command arguments');
    test.harness.Assert(context, RunText(session, 'Import-Module /demo.psm1'), 'repeat module import');
    test.harness.Assert(context, FindModule(session.Modules, '/demo.psm1') = ownerModule, 'repeated import retains one module');
    test.harness.Assert(context, not RunText(session, 'Import-Module /bad.psm1'), 'reject invalid module');
    test.harness.Assert(context, FindModule(session.Modules, '/bad.psm1') = nil, 'failed module is not registered');
    test.harness.Assert(context, FindCommand(session.Modules, 'Get-Bad') = nil, 'failed import leaves no exported command');
    session.Host.LoadEnvironment := @LoadTestEnvironment;
    state.ModuleTextReads := 0;
    state.ModuleSourceReads := 0;
    RefreshModuleCompletion(session);
    test.harness.Assert(context, (state.ModuleTextReads = 9) and (state.ModuleSourceReads = 0), 'completion reads each listed descriptor once and never reads module source');
    test.harness.Assert(context, SameName(CompleteWithModuleExports(session.Modules, session.ModuleExportCache, nil, 'Get-OnlyL', 9, 32, nil, false), 'Get-OnlyLiteral') and
        (CompleteWithModuleExports(session.Modules, session.ModuleExportCache, nil, 'Get-Wild', 8, 32, nil, false) = nil) and
        (CompleteWithModuleExports(session.Modules, session.ModuleExportCache, nil, 'Get-Auto', 8, 32, nil, false) = nil), 'unloaded completion exposes literal descriptor exports only');
    moduleScans := state.ModuleScanCount;
    test.harness.Assert(context, SameName(CompleteWithModuleExports(session.Modules, session.ModuleExportCache, nil, 'Get-To', 6, 32, nil, false), 'Get-Tool') and
        (FindModule(session.Modules, 'Tools') = nil), 'complete descriptor exports from versioned modules without importing');
    test.harness.Assert(context, SameName(CompleteWithModuleExports(session.Modules, session.ModuleExportCache, nil, 'Get-DemoP', 9, 32, nil, false), 'Get-DemoPrefixed') and
        SameName(CompleteWithModuleExports(session.Modules, session.ModuleExportCache, nil, 'Demop', 5, 32, nil, false), 'Demopf') and
        (FindModule(session.Modules, 'Prefixed') = nil), 'complete default-prefixed descriptor functions and aliases');
    test.harness.Assert(context, (CompleteWithModuleExports(session.Modules, session.ModuleExportCache, nil, 'Get-PrivateTool', 15, 32, nil, false) = nil) and
        (CompleteWithModuleExports(session.Modules, session.ModuleExportCache, nil, 'Get-Unsafe', 10, 32, nil, false) = nil), 'exclude private commands and invalid descriptors from completion');
    RefreshModuleCompletion(session);
    test.harness.Assert(context, state.ModuleScanCount = moduleScans, 'reuse the module export cache without rescanning');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$available = Get-Module -ListAvailable Tools; $available.Count; (Get-Module Tools).Count; $available = $null') and
        stringEquals(@state.Output[0], '2'#10'0'#10), 'discover versions without importing modules');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$loaded = Import-Module Tools -RequiredVersion 1.0.0 -PassThru; $loaded.Version; Tools\Get-Tool; $loaded = $null') and
        stringEquals(@state.Output[0], '1.0.0'#10'support'#10'v1'#10), 'select an exact version, import dependencies and invoke a qualified command');
    test.harness.Assert(context, FindCommand(session.Modules, 'Get-PrivateTool') = nil, 'descriptor restricts exported functions');
    test.harness.Assert(context, not RunText(session, 'Remove-Module Support') and (FindModule(session.Modules, 'Support') <> nil), 'protect required modules from removal');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'Import-Module Tools -RequiredVersion 2.0.0 -Force; Tools\Get-Tool') and
        stringEquals(@state.Output[0], 'support'#10'v2'#10), 'reload a different version');
    test.harness.Assert(context, RunText(session, 'Remove-Module Tools; Remove-Module Support') and (FindModule(session.Modules, 'Tools') = nil), 'unload dependent before dependency');
    test.harness.Assert(context, not RunText(session, 'Import-Module Broken') and (FindModule(session.Modules, 'Broken') = nil) and
        (FindModule(session.Modules, 'Support') = nil), 'failed import rolls back newly loaded dependencies');
    test.harness.Assert(context, not RunText(session, 'Import-Module CycleA') and (FindModule(session.Modules, 'CycleA') = nil) and
        (FindModule(session.Modules, 'CycleB') = nil), 'cyclic dependencies leave no partial modules');
    test.harness.Assert(context, not RunText(session, 'Import-Module Unsafe') and (FindModule(session.Modules, 'Unsafe') = nil), 'reject executable descriptor data without falling back to script');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'Get-AutoSample; /sample.ass') and stringEquals(@state.Output[0], '7'#10'42'#10), 'autoload a statically exported function and execute a native script extension');
    test.harness.Assert(context, SameName(CompleteWithModuleExports(session.Modules, session.ModuleExportCache, nil, 'Get-Auto', 8, 32, nil, false), 'Get-AutoSample'), 'loaded descriptorless modules contribute actual exports');
    test.harness.Assert(context, RunText(session, 'Remove-Module Standalone'), 'remove autoloaded module');
    test.harness.Assert(context, CompleteWithModuleExports(session.Modules, session.ModuleExportCache, nil, 'Get-Auto', 8, 32, nil, false) = nil, 'removed descriptorless modules cease to complete');
    test.harness.Assert(context, RunText(session, 'Import-Module Wildcard') and
        SameName(CompleteWithModuleExports(session.Modules, session.ModuleExportCache, nil, 'Get-Wild', 8, 32, nil, false), 'Get-WildName'), 'loaded wildcard modules contribute actual exported functions');
    test.harness.Assert(context, RunText(session, 'Remove-Module Wildcard') and
        (CompleteWithModuleExports(session.Modules, session.ModuleExportCache, nil, 'Get-Wild', 8, 32, nil, false) = nil), 'unloaded wildcard exports cease to complete');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'function Resolve-Sample { [CmdletBinding(DefaultParameterSetName=''A'')] ' +
        'param([Parameter(Mandatory,ParameterSetName=''A'',Position=0)][Alias(''n'')]$Name,' +
        '[Parameter(Mandatory,ParameterSetName=''B'')][ValidateRange(1,10)][int]$Id) $PSCmdlet.ParameterSetName }'), 'define an advanced function');
    test.harness.Assert(context, RunText(session, 'Resolve-Sample -n Ash; Resolve-Sample -Id 5; Resolve-Sample World') and
        stringEquals(@state.Output[0], 'A'#10'B'#10'A'#10), 'select advanced parameter sets, aliases and explicit positions');
    test.harness.Assert(context, not RunText(session, 'Resolve-Sample -Id 11'), 'reject a value outside ValidateRange');
    test.harness.Assert(context, not RunText(session, 'Resolve-Sample'), 'reject a missing mandatory parameter');
    test.harness.Assert(context, not RunText(session, 'Resolve-Sample -Name Ash -Id 5'), 'reject incompatible parameter sets');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'function Sum-Sample { [CmdletBinding()] param([Parameter(Mandatory,ValueFromPipeline)][int]$Number) ' +
        'begin { $sum = 0 } process { $sum += $Number } end { $sum } }; 1..3 | Sum-Sample -OutVariable sumCapture; $sumCapture[0]') and
        stringEquals(@state.Output[0], '6'#10'6'#10), 'preserve scope across pipeline processing and capture output');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'function Read-SampleName { param([Parameter(ValueFromPipelineByPropertyName)][Alias(''Name'')][string]$Label) ' +
        'process { $PSBoundParameters.Label } }'), 'define a pipeline property parameter');
    test.harness.Assert(context, RunText(session, '1..2 | ForEach-Object { [PSCustomObject]@{ Name = "Item $_" } } | Read-SampleName') and
        stringEquals(@state.Output[0], 'Item 1'#10'Item 2'#10), 'bind pipeline properties through parameter aliases');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'function Read-SampleList { [CmdletBinding()] param([Parameter(ValueFromRemainingArguments)][ValidateCount(2,3)][int[]]$Values) ' +
        '$Values[0] + $Values[1] }; Read-SampleList 4 5') and
        stringEquals(@state.Output[0], '9'#10), 'collect and convert remaining arguments as a typed array');
    state.OutputLength := 0;
    state.Output[0] := #0;
    state.ErrorLength := 0;
    state.Error[0] := #0;
    test.harness.Assert(context, RunText(session, '$Error.Clear(); Write-Error hidden -ea SilentlyContinue -ev captured; $?; $Error.Count; $captured[0].Exception.Message; (Get-Error).FullyQualifiedErrorId') and
        stringEquals(@state.Output[0], 'False'#10'1'#10'hidden'#10'WriteErrorException'#10) and (state.ErrorLength = 0), 'suppress display while recording a nonterminating error');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'Write-Error ignored -ErrorAction Ignore; $Error.Count; try { Write-Error stop -ea Stop -ev +captured; "unreachable" } catch { $_.Exception.Message }; $captured.Count; $Error.Count') and
        stringEquals(@state.Output[0], '1'#10'stop'#10'2'#10'2'#10), 'ignore errors and capture an escalated error once');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$ErrorActionPreference = ''SilentlyContinue''; function Test-ScopedError { $ErrorActionPreference = ''Stop''; try { Write-Error local } catch { $_.Message } }; Test-ScopedError; $ErrorActionPreference') and
        stringEquals(@state.Output[0], 'local'#10'SilentlyContinue'#10), 'preferences are inherited and locally assignable');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'function Test-Diagnostics { [CmdletBinding()] param() Write-Verbose detail; Write-Warning warn; Write-Information info }'), 'define an advanced diagnostic function');
    test.harness.Assert(context, RunText(session, 'Test-Diagnostics -Verbose -WarningAction SilentlyContinue -WarningVariable warnings -InformationVariable info; $warnings[0].Message; $info[0].MessageData') and
        stringEquals(@state.Output[0], 'VERBOSE: detail'#10'warn'#10'info'#10), 'apply common diagnostic parameters to nested commands');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'Get-Content /missing -ErrorAction SilentlyContinue -ErrorVariable missing; $?; $missing[0].TargetObject; "after"; $Error.Clear(); $Error.Count') and
        stringEquals(@state.Output[0], 'False'#10'/missing'#10'after'#10'0'#10), 'continue after a recoverable VFS error and clear history');
    test.harness.Assert(context, RunText(session, '$ErrorActionPreference = ''Continue''; $captured = $null; $warnings = $null; $info = $null; $missing = $null'), 'restore default diagnostic preference');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$counter = 0; function Invoke-Change { [CmdletBinding(SupportsShouldProcess)] param([Parameter(ValueFromPipeline)][int]$Number) ' +
        'process { if ($PSCmdlet.ShouldProcess($Number,''Update'')) { $global:counter += 1 } } }'), 'define a ShouldProcess pipeline function');
    test.harness.Assert(context, RunText(session, '1..2 | Invoke-Change -WhatIf') and stringContains(@state.Output[0], 'What if: Performing the operation "Update" on target "1".'), 'preview the operation without running the protected body');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$counter') and stringEquals(@state.Output[0], '0'#10), 'WhatIf prevents the scripted modification');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$WhatIfPreference = $true; Invoke-Change 1 -WhatIf:$false; $WhatIfPreference; $counter; $WhatIfPreference = $false') and
        stringEquals(@state.Output[0], 'True'#10'1'#10), 'explicit false overrides the WhatIf preference for one invocation');
    session.Host.ReadInput := @ReadTestInput;
    state.Input := 'A'#10;
    test.harness.Assert(context, RunText(session, '1..3 | Invoke-Change -Confirm') and (state.Input^ = #0), 'yes to all confirms all pipeline records with one answer');
    state.Input := 'L'#10;
    test.harness.Assert(context, RunText(session, '1..2 | Invoke-Change -Confirm'), 'no to all declines all records');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$counter') and stringEquals(@state.Output[0], '4'#10), 'confirmation choices are local to each invocation');
    state.Input := '';
    test.harness.Assert(context, RunText(session, 'function Invoke-High { [CmdletBinding(SupportsShouldProcess,ConfirmImpact=''High'')] param() if ($PSCmdlet.ShouldProcess(''target'')) { $global:counter += 1 } }; Invoke-High'), 'high impact prompts and EOF declines the operation');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'Invoke-High -Confirm:$false; $counter') and stringEquals(@state.Output[0], '5'#10), 'explicit false suppresses automatic confirmation');
    state.OutputLength := 0;
    state.Output[0] := #0;
    state.Input := 'N'#10;
    test.harness.Assert(context, RunText(session, 'function Invoke-Continue { [CmdletBinding()] param() $PSCmdlet.ShouldContinue(''Continue?'',''Confirm'') }; Invoke-Continue') and
        stringContains(@state.Output[0], 'False'#10), 'ShouldContinue requests a separate confirmation');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'function Invoke-MethodError { [CmdletBinding()] param() $PSCmdlet.WriteError([PSCustomObject]@{ Message = ''method error''; FullyQualifiedErrorId = ''SampleError'' }) }'), 'define a scripted cmdlet error method');
    test.harness.Assert(context, RunText(session, 'Invoke-MethodError -ErrorAction SilentlyContinue -ErrorVariable methodErrors; $methodErrors[0].FullyQualifiedErrorId') and
        stringEquals(@state.Output[0], 'SampleError'#10), 'WriteError produces a structured nonterminating error');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'function Invoke-Terminating { [CmdletBinding()] param() $PSCmdlet.ThrowTerminatingError([PSCustomObject]@{ Message = ''terminating'' }) }; try { Invoke-Terminating -ErrorAction Ignore } catch { $_.Message }') and
        stringEquals(@state.Output[0], 'terminating'#10), 'ThrowTerminatingError reaches catch even when ErrorAction is Ignore');
    test.harness.Assert(context, RunText(session, 'Set-Content /output -Value original; $WhatIfPreference = $true; Set-Content /output -Value changed; $WhatIfPreference = $false') and
        StartsWithName(@state.FileData[0], 'original', 8), 'native writes honor the scoped WhatIf preference');
    state.Input := 'N'#10;
    test.harness.Assert(context, RunText(session, 'Set-Content /output -Value changed -Confirm') and
        StartsWithName(@state.FileData[0], 'original', 8), 'declined native confirmation leaves file contents intact');
    session.Host.ReadInput := nil;
    test.harness.Assert(context, RunText(session, '$Error.Clear(); $methodErrors = $null'), 'release the method error records');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '1.5 + 2; 5 / 2; [int]2.5; [int]3.5; [decimal]''1.25e1''; 1.2 * 3.5; 5.5 % 2') and
        stringEquals(@state.Output[0], '3.5'#10'2.5'#10'2'#10'4'#10'12.5'#10'4.2'#10'1.5'#10), 'evaluate fractional arithmetic and casts without hardware floating point');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '1.25*2.4; 5/2; 2+3*4; (2+3)*4; 10-3-2; 10%3; 2*-3; 1.2e-2*100; $compact = 10; $compact/4; $compact+=2*3; $compact') and
        stringEquals(@state.Output[0], '3'#10'2.5'#10'14'#10'20'#10'5'#10'1'#10'-6'#10'1.2'#10'2.5'#10'16'#10), 'evaluate adjacent arithmetic operators and preserve precedence');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'Write-Output /bin/app/ash; Write-Output 5/2; Write-Output foo-bar.txt; Write-Output 1.25*2.4; Write-Output (5/2)') and
        stringEquals(@state.Output[0], '/bin/app/ash'#10'5/2'#10'foo-bar.txt'#10'1.25*2.4'#10'2.5'#10), 'preserve command words and evaluate parenthesized arguments');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'function Test-Fraction { param([ValidateRange(0.5,2.5)][decimal]$Number) $Number * 2 }; Test-Fraction 1.25; 2.0 -eq 2') and
        stringEquals(@state.Output[0], '2.5'#10'True'#10), 'bind typed decimal parameters and compare mixed numeric values');
    test.harness.Assert(context, not RunText(session, 'Test-Fraction 3.5'), 'reject an out-of-range fractional parameter');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$fractionJson = ''{"Rate":1.25,"Power":2e2}'' | ConvertFrom-Json; $fractionJson.Rate; $fractionJson.Power; $fractionJson | ConvertTo-Json -Compress') and
        stringEquals(@state.Output[0], '1.25'#10'200'#10'{"Rate":1.25,"Power":200}'#10), 'round-trip fractional and exponent JSON numbers');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '1.5,3,0.25 | Sort-Object; (1.5,3,0.25 | Measure-Object -Sum).Sum') and
        stringEquals(@state.Output[0], '0.25'#10'1.5'#10'3'#10'4.75'#10), 'sort and sum mixed decimal values');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '''ABC-42'' -match ''^(?<word>[a-z]+)-(\d+)$''; $Matches.word; $Matches[1]; ''ABC'' -cmatch ''abc''; $Matches.word') and
        stringEquals(@state.Output[0], 'True'#10'ABC'#10'42'#10'False'#10'ABC'#10), 'capture named and numbered regex groups and preserve previous captures on a failed match');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '''a123b456b'' -match ''a(.+?)b''; $Matches[1]; ''a123b456b'' -match ''a(.+)b''; $Matches[1]; ''dog'' -match ''^(cat|dog){1,2}$''') and
        stringEquals(@state.Output[0], 'True'#10'123'#10'True'#10'123b456'#10'True'#10), 'honor greedy and lazy regex repetition and alternation');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '''abc123 def456'' -replace ''(\d+)'', ''[$1]''; ''one,two;three'' -split ''[,;]''; ''A1'',''B2'',''X'' -match ''^\w\d$''') and
        stringEquals(@state.Output[0], 'abc[123] def[456]'#10'one'#10'two'#10'three'#10'A1'#10'B2'#10), 'replace captures, split text and filter collections using regex');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '''abc'' -replace '''', ''.''; ''abc'' -split '''' -join ''|''; ''abc'' -match ''^(a?)*bc$''; ''abc'' -replace ''(?<x>b)'', ''${x}${x}''') and
        stringEquals(@state.Output[0], '.a.b.c.'#10'|a|b|c|'#10'True'#10'abbc'#10), 'advance across empty matches and resolve named replacement captures');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$foundLines = ''abc123 abc456'' | Select-String -Pattern ''abc(\d+)'' -AllMatches; $foundLines.Matches.Count; $foundLines.Matches[1].Groups[1].Value') and
        stringEquals(@state.Output[0], '2'#10'456'#10), 'Select-String returns structured regex matches and groups');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'switch -Regex (''A42'') { ''^A(\d+)$'' { $Matches[1] } }; ''a'',''b'' | Where-Object { $_ -match ''a'' }') and
        stringEquals(@state.Output[0], '42'#10'a'#10), 'use regex predicates within switch and script pipelines');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'Get-ChildItem | Where-Object Name -Match ''^sample'' | Select-Object -ExpandProperty Name') and
        stringEquals(@state.Output[0], 'sample.txt'#10), 'filter object properties with a compiled regex');
    test.harness.Assert(context, not RunText(session, '''text'' -match ''['''), 'reject invalid regular expressions');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$sampleText = ''  Ash  ''; $sampleText.Trim().ToUpper(); $sampleText.Trim().Substring(1,2); ''hello''.Replace(''l'',''L''); ''a,b''.Split('','')') and
        stringEquals(@state.Output[0], 'ASH'#10'sh'#10'heLLo'#10'a'#10'b'#10), 'invoke and chain string methods');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$methodMap = @{ a = 1 }; $methodMap.Add(''b'',2); $methodMap.ContainsKey(''B''); $methodMap.Remove(''a''); $methodMap.Count; $methodMap.Clear(); $methodMap.Count') and
        stringEquals(@state.Output[0], 'True'#10'1'#10'0'#10), 'mutate a hashtable through collection methods');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$methodArray = 1,2,3; $methodArray.Contains(2); $methodArray.IndexOf(3); 2 -in $methodArray; 1,2,3 -join ''-''; 5 -band 3; 1 -shl 3') and
        stringEquals(@state.Output[0], 'True'#10'2'#10'True'#10'1-2-3'#10'1'#10'8'#10), 'array methods, containment, join and bitwise operators');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$splat = @{ Number = 3; Extra = 4; Double = $true }; Get-Calc @splat; Get-Calc @splat -Number 5; $splat.Double = $false; Get-Calc @splat') and
        stringEquals(@state.Output[0], '14'#10'18'#10'7'#10), 'bind named splats, explicit overrides and switch values');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$positional = 3,4; Get-Calc @positional; $nativeArgs = ''one two'','''',''last''; $splatOutput = /demo @nativeArgs; $splatOutput[1]') and
        stringEquals(@state.Output[0], '7'#10'two'#10), 'splat typed positional arguments and preserve native empty arguments');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'function Invoke-Forward { [CmdletBinding()] param([int]$Number, [int]$Extra) Get-Calc @PSBoundParameters }; Invoke-Forward -Number 3 -Extra 5') and
        stringEquals(@state.Output[0], '8'#10), 'forward bound parameters through a typed hashtable splat');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'function Set-Ref { param([ref]$Target) $Target.Value += 2 }; $number = 10; Set-Ref ([ref]$number); $number; $reference = [ref]$number; $number = 20; $reference.Value') and
        stringEquals(@state.Output[0], '12'#10'20'#10), 'references share variable storage across calls and assignments');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'function New-LocalRef { $localNumber = 7; return ([ref]$localNumber) }; $escaped = New-LocalRef; $escaped.Value += 1; $escaped.Value') and
        stringEquals(@state.Output[0], '8'#10), 'a reference retains a variable after its function scope exits');
    test.harness.Assert(context, not RunText(session, '$number = $reference'), 'reject a cyclic variable reference');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'enum TestState { Idle; Ready = 4; Busy; Mask = 0x10 }; [TestState]::Busy; [int][TestState]::Busy; [TestState]''Ready''; [TestState]::Ready -band [TestState]::Busy; [int][TestState]::Mask') and
        stringEquals(@state.Output[0], 'Busy'#10'5'#10'Ready'#10'Ready'#10'16'#10), 'declare integral enums, convert labels and preserve bitwise values');
    test.harness.Assert(context, RunText(session, 'class TestCounter { [int]$Value; hidden [string]$Secret = ''hidden''; TestCounter([int]$n) { $this.Value = $n }; [int] Add([int]$n) { $this.Value += $n; Write-Output ignored; return $this.Value } }'), 'declare typed class properties, a constructor and an instance method');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$classCounter = [TestCounter]::new(3); $classCounter.Add(2); $classCounter.Value; $classCounter.Secret; $classCounter.GetType().Name') and
        stringEquals(@state.Output[0], '5'#10'5'#10'hidden'#10'TestCounter'#10), 'construct objects, mutate typed fields and expose class identity');
    test.harness.Assert(context, not RunText(session, '$classCounter.Value = ''invalid'''), 'reject a value incompatible with a typed class property');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '($classCounter | Get-Member -Name Secret).Count; ($classCounter | Get-Member -Force -Name Secret).Name; ($classCounter | Get-Member -Name Add).MemberType') and
        stringEquals(@state.Output[0], '0'#10'Secret'#10'Method'#10), 'discover class methods and hidden properties');
    test.harness.Assert(context, RunText(session, 'class TestStatic { static [int]$Count = 2; static TestStatic() { [TestStatic]::Count += 1 }; static [int] Read() { return [TestStatic]::Count } }'), 'declare static fields and a static constructor');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '[TestStatic]::Read(); [TestStatic]::Count = 8; [TestStatic]::Read()') and
        stringEquals(@state.Output[0], '3'#10'8'#10), 'initialize and update static class properties');
    test.harness.Assert(context, RunText(session, 'class BaseValue { [int]$Value; BaseValue([int]$n) { $this.Value = $n }; [int] Read() { return $this.Value } }'), 'declare a base class');
    test.harness.Assert(context, RunText(session, 'class DerivedValue : BaseValue { DerivedValue([int]$n) : base($n) { }; [int] Read() { return $this.Value + 1 } }'), 'declare a derived class with base constructor chaining');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'function Read-Base([BaseValue]$InputObject) { $InputObject.Read() }; $derived = [DerivedValue]::new(6); Read-Base $derived; $derived.Value') and
        stringEquals(@state.Output[0], '7'#10'6'#10), 'bind derived objects to base parameters and dispatch overridden methods');
    test.harness.Assert(context, RunText(session, 'class TestOverload { [string] Pick([int]$n) { return ''integer'' }; [string] Pick([string]$n) { return ''text'' } }'), 'declare typed method overloads');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$overload = [TestOverload]::new(); $overload.Pick(3); $overload.Pick(''3'')') and
        stringEquals(@state.Output[0], 'integer'#10'text'#10), 'select overloads using typed arguments');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'Import-Module /class-types.asm; $moduleInstance = New-ModuleValue; Remove-Module class-types; $moduleInstance.Read()') and
        stringEquals(@state.Output[0], '9'#10), 'retain class instances after their module is removed');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$sharedCount = 99; Import-Module /exports-all.asm; $sharedCount; $sharedCount = 5; Get-Shared; share; Remove-Module exports-all; $sharedCount') and
        stringEquals(@state.Output[0], '3'#10'5'#10'5'#10'99'#10), 'publish aliases to private functions and shared variables, then restore shadowed bindings');
    test.harness.Assert(context, (FindCommand(session.Modules, 'share') = nil) and (FindCommand(session.Modules, 'hush') = nil) and
        (FindCommand(session.Modules, 'Get-Secret') = nil), 'remove module aliases and preserve private exports');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'Import-Module /exports-all.asm -NoClobber; $sharedCount; Get-Shared; (Get-Module exports-all).ExportedVariables.sharedCount.Value; Remove-Module exports-all') and
        stringEquals(@state.Output[0], '99'#10'3'#10'3'#10), 'respect NoClobber for module variables and retain exported variable metadata');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'Import-Module /nested-parent.asd; Get-DemoOuter; Get-DemoChild; Demonc; $childValue; (Get-Module nested-parent).NestedModules.Count') and
        stringEquals(@state.Output[0], '7'#10'7'#10'7'#10'7'#10'1'#10), 'import nested modules with a manifest prefix and shared exports');
    test.harness.Assert(context, (FindModule(session.Modules, 'nested-child') = nil) and (FindCommand(session.Modules, 'Get-HiddenChild') = nil), 'keep nested modules and their private functions out of the public namespace');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'Import-Module /nested-parent.asd -Prefix X -Function Get-Outer -Alias @() -Variable @(); Get-XOuter; $childValue') and
        stringEquals(@state.Output[0], '7'#10), 'republish a loaded module with selected exports and a different prefix');
    test.harness.Assert(context, (FindCommand(session.Modules, 'Get-DemoOuter') = nil) and (FindCommand(session.Modules, 'Get-XChild') = nil) and
        (FindCommand(session.Modules, 'Xnc') = nil), 'remove previous and filtered public command names');
    test.harness.Assert(context, RunText(session, 'Remove-Module nested-parent'), 'remove a parent module and its nested modules');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, 'Import-Module /nested-only.asd; Get-Child; $childValue; Remove-Module nested-only') and
        stringEquals(@state.Output[0], '7'#10'7'#10), 'import a manifest with nested modules and no root script');
    test.harness.Assert(context, RunText(session, '$Matches = $null; $fractionJson = $null; $foundLines = $null; $methodMap = $null; $methodArray = $null; $Error.Clear()'), 'release language expansion test values');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$stream = [IO.MemoryStream]::new(); $aliasStream = $stream; $stream.WriteByte(42); $aliasStream.Position = 0; $buffer = [byte[]]::new(3); $stream.Read($buffer,1,1); $buffer[1]; $stream.Dispose(); $aliasStream.CanRead') and
        stringEquals(@state.Output[0], '1'#10'42'#10'False'#10), 'share stream lifetime, cursor and mutable read buffers');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$stream = [IO.MemoryStream]::new(); $binaryWriter = [IO.BinaryWriter]::new($stream); $binaryWriter.Write([byte]7); $binaryWriter.Write([int]12345); ' +
        '$stream.Position = 0; $binaryReader = [IO.BinaryReader]::new($stream); $binaryReader.ReadByte(); $binaryReader.ReadInt32(); $binaryReader.Close(); $stream.CanRead') and
        stringEquals(@state.Output[0], '7'#10'12345'#10'False'#10), 'binary readers and writers preserve byte widths and base stream lifetime');
    state.OutputLength := 0;
    state.Output[0] := #0;
    test.harness.Assert(context, RunText(session, '$stream = [IO.MemoryStream]::new(); $textWriter = [IO.StreamWriter]::new($stream); $textWriter.WriteLine(''hello''); $textWriter.Write(''world''); ' +
        '$stream.Position = 0; $textReader = [IO.StreamReader]::new($stream); $textReader.ReadLine(); $textReader.ReadToEnd(); $textReader.Close(); ' +
        '$stream = $null; $aliasStream = $null; $binaryWriter = $null; $binaryReader = $null; $textWriter = $null; $textReader = $null; $buffer = $null') and
        stringEquals(@state.Output[0], 'hello'#10'world'#10), 'text wrappers encode and decode stream data');
    test.harness.Assert(context, RunText(session, 'exit') and not session.Running, 'exit command ends session');
    CloseSession(session);
    state.OutputLength := 0;
    state.ErrorLength := 0;
    state.Location := '/';
    state.ScanCount := 0;
    state.Input := 'Get-History -Cou'#9#3'pi'#9#3'oth'#9#3'cd /bin'#10'pi'#9#3 +
        '$env:PATH = ''/bin/app'''#10'oth'#9#3'exit'#10;
    host.ReadInput := @ReadTestInput;
    host.ListExecutables := @TestListExecutables;
    host.LoadEnvironment := @LoadTestEnvironment;
    host.StoreEnvironment := @StoreTestEnvironment;
    test.harness.Assert(context, ash.Run(arena, host) = 0, 'complete commands in an interactive session');
    expected := VersionText(version);
    test.harness.Assert(context, StartsWithName(@state.Output[0], 'AsuroShell ', 11) and
        StartsWithName(@state.Output[11], expected, TextLength(expected)), 'startup banner uses the current Ash version');
    test.harness.Assert(context, state.ScanCount = 3, 'reuse executable completion across lines and refresh for location and PATH changes');
    state.OutputLength := 0;
    state.ErrorLength := 0;
    state.Location := '/';
    state.ScanCount := 0;
    state.PathScanCount := 0;
    state.ModuleScanCount := 0;
    state.Input := 'Get-Chi'#9#3'Get-Content /bin/s'#9#3'cd /bin/a'#9#3'exit'#10;
    test.harness.Assert(context, ash.Run(arena, host) = 0, 'complete cmdlets and filesystem paths interactively');
    test.harness.Assert(context, state.ScanCount = 0, 'registered command completion never scans PATH');
    test.harness.Assert(context, state.PathScanCount = 1, 'reuse the same parent directory across path completion edits');
    test.harness.Assert(context, stringContains(@state.Output[0], 'Get-ChildItem') and stringContains(@state.Output[0], '/bin/sample.txt') and
        stringContains(@state.Output[0], '/bin/app/'), 'complete files and append a directory separator');
    moduleScans := state.ModuleScanCount;
    state.OutputLength := 0;
    state.ErrorLength := 0;
    state.ModuleScanCount := 0;
    state.ScanCount := 0;
    state.ModuleTextReads := 0;
    state.ModuleSourceReads := 0;
    state.Input := 'Get-To'#9#3'Get-DemoP'#9#3'exit'#10;
    test.harness.Assert(context, ash.Run(arena, host) = 0, 'complete available module exports in an interactive session');
    test.harness.Assert(context, (moduleScans > 0) and (state.ModuleScanCount = moduleScans) and (state.ScanCount = 0) and
        stringContains(@state.Output[0], 'Get-Tool') and stringContains(@state.Output[0], 'Get-DemoPrefixed') and
        not stringContains(@state.Output[0], 'prefixed module loaded'), 'prepare descriptor completion at startup and avoid disk scans or imports during Tab completion');
    test.harness.Assert(context, (state.ModuleTextReads = 9) and (state.ModuleSourceReads = 0), 'interactive startup and Tab completion never read module source');
    state.OutputLength := 0;
    state.ErrorLength := 0;
    state.Input := 'Write-Output ''/quoted/sp'#9#10'cd /bin/s'#9#3'exit'#10;
    test.harness.Assert(context, ash.Run(arena, host) = 0, 'complete an unfinished quoted path');
    test.harness.Assert(context, stringContains(@state.Output[0], '/quoted/space file.txt'#10) and
        not stringContains(@state.Output[0], '/bin/sample.txt'), 'quote filenames containing spaces and exclude files from location completion');
    state.OutputLength := 0;
    state.ErrorLength := 0;
    state.Location := '/';
    state.Input := 'function Get-Multi {'#10'param($Name = ''Ash'')'#10'"Hello $Name"'#10'}'#10'Get-Multi -Na'#9' World'#10'exit'#10;
    test.harness.Assert(context, ash.Run(arena, host) = 0, 'enter a multiline function and complete its parameter');
    test.harness.Assert(context, stringContains(@state.Output[0], '>> ') and stringContains(@state.Output[0], 'Hello World'), 'continuation prompt and function parameter completion work');
    large := ArenaAlloc(arena, 256000);
    test.harness.Assert(context, large <> nil, 'release interpreter allocations at session close');
    ArenaFree(arena, large);
    kfree(void(memory));
end;

procedure ArenaTests(context : PTestContext);
var
    arena      : TAshArena;
    otherArena : TAshArena;
    memory     : Pointer;
    other      : Pointer;
    first      : Pointer;
    second     : Pointer;
    third      : Pointer;
    reused     : Pointer;
    joined     : Pointer;
    large      : Pointer;

begin
    test.harness.Assert(context, not InitArena(arena, nil, 512), 'reject nil arena');
    memory := kalloc(528);
    other := kalloc(128);
    test.harness.Assert(context, (memory <> nil) and (other <> nil), 'allocate host memory for arenas');
    if (memory = nil) or (other = nil) then begin
        if memory <> nil then kfree(void(memory));
        if other <> nil then kfree(void(other));
        exit;
    end;
    test.harness.Assert(context, not InitArena(arena, memory, 1), 'reject undersized arena');
    test.harness.Assert(context, InitArena(arena, memory, 512), 'initialize arena');
    test.harness.Assert(context, InitArena(otherArena, other, 128), 'initialize independent arena');
    test.harness.Assert(context, ArenaAlloc(arena, 0) = nil, 'reject zero allocation');
    test.harness.Assert(context, ArenaAlloc(arena, High(PtrUInt)) = nil, 'reject overflowing allocation');
    first := ArenaAlloc(arena, 32);
    second := ArenaAlloc(arena, 32);
    third := ArenaAlloc(arena, 32);
    test.harness.Assert(context, (first <> nil) and (second <> nil) and (third <> nil), 'allocate multiple live blocks');
    if (first = nil) or (second = nil) or (third = nil) then begin
        kfree(void(other));
        kfree(void(memory));
        exit;
    end;
    test.harness.Assert(context, (PtrUInt(first) mod ASH_ALIGNMENT = 0) and (PtrUInt(second) mod ASH_ALIGNMENT = 0), 'align allocated blocks');
    PUInt8(first)^ := $5A;
    PUInt8(second)^ := $A5;
    PUInt8(third)^ := $3C;
    test.harness.Assert(context, not ArenaFree(arena, Pointer(PtrUInt(first) + 1)), 'reject interior pointer');
    test.harness.Assert(context, not ArenaFree(otherArena, first), 'reject foreign allocation');
    test.harness.Assert(context, ArenaFree(arena, second), 'free middle block');
    test.harness.Assert(context, not ArenaFree(arena, second), 'reject repeated free');
    reused := ArenaAlloc(arena, 16);
    test.harness.Assert(context, reused = second, 'reuse freed block');
    test.harness.Assert(context, (PUInt8(first)^ = $5A) and (PUInt8(third)^ = $3C), 'preserve other live blocks');
    test.harness.Assert(context, ArenaFree(arena, reused), 'release reused block');
    test.harness.Assert(context, ArenaFree(arena, first), 'release preceding block');
    joined := ArenaAlloc(arena, 64);
    test.harness.Assert(context, joined = first, 'allocate from coalesced neighbouring blocks');
    test.harness.Assert(context, ArenaFree(arena, joined), 'free coalesced allocation');
    test.harness.Assert(context, ArenaFree(arena, third), 'merge both neighbours');
    large := ArenaAlloc(arena, 480);
    test.harness.Assert(context, large <> nil, 'recover almost entire arena');
    test.harness.Assert(context, ArenaAlloc(arena, 32) = nil, 'return nil on exhaustion');
    test.harness.Assert(context, ArenaFree(arena, large), 'release large allocation');
    test.harness.Assert(context, ArenaFree(arena, nil), 'free nil is a no-op');
    test.harness.Assert(context, InitArena(arena, Pointer(PtrUInt(memory) + 1), 512), 'align a misaligned region');
    first := ArenaAlloc(arena, 1);
    test.harness.Assert(context, (first <> nil) and (PtrUInt(first) mod ASH_ALIGNMENT = 0), 'align small allocation');
    kfree(void(other));
    kfree(void(memory));
end;

procedure ExpectToken(context : PTestContext; var lexer : TAshLexer; kind : TAshTokenKind; expected : PChar; testName : PChar);
var
    token : TAshToken;
    index : uint32;
    valid : Boolean;

begin
    token := NextToken(lexer);
    valid := (token.Kind = kind) and (token.Length = stringSize(expected));
    if valid and (token.Length > 0) then begin
        for index := 0 to token.Length - 1 do
            if lexer.Source[token.Offset + index] <> expected[index] then valid := false;
    end;
    test.harness.Assert(context, valid, testName);
end;

procedure LexerTests(context : PTestContext);
var
    lexer  : TAshLexer;
    source : PChar;

begin
    source := '  Import-Module /modules/tools.psm1 # Load tools'#13#10 + 'Get-Process | Where-Object { $_ -eq 100 } 2>&1';
    InitLexer(lexer, source, stringSize(source));
    ExpectToken(context, lexer, atWord, 'Import-Module', 'module command name');
    ExpectToken(context, lexer, atWord, '/modules/tools.psm1', 'module path span');
    ExpectToken(context, lexer, atNewLine, #13#10, 'skip comment and preserve CRLF');
    ExpectToken(context, lexer, atWord, 'Get-Process', 'pipeline command');
    ExpectToken(context, lexer, atPipe, '|', 'pipeline operator');
    ExpectToken(context, lexer, atWord, 'Where-Object', 'filter command');
    ExpectToken(context, lexer, atOpenBrace, '{', 'open script block');
    ExpectToken(context, lexer, atVariable, '$_', 'pipeline variable');
    ExpectToken(context, lexer, atWord, '-eq', 'comparison operator source span');
    ExpectToken(context, lexer, atWord, '100', 'number source span');
    ExpectToken(context, lexer, atCloseBrace, '}', 'close script block');
    ExpectToken(context, lexer, atMergeError, '2>&1', 'merge error stream');
    ExpectToken(context, lexer, atEnd, '', 'end of source');

    source := 'Write-Output ''one two'' "three`"four" > /out.txt; echo hello >> /out.txt 2> /err.txt 2>> /err.txt';
    InitLexer(lexer, source, stringSize(source));
    ExpectToken(context, lexer, atWord, 'Write-Output', 'output command');
    ExpectToken(context, lexer, atSingleQuoted, '''one two''', 'single quoted span');
    ExpectToken(context, lexer, atDoubleQuoted, '"three`"four"', 'double quoted escape span');
    ExpectToken(context, lexer, atRedirect, '>', 'stdout redirect');
    ExpectToken(context, lexer, atWord, '/out.txt', 'redirection path');
    ExpectToken(context, lexer, atSemicolon, ';', 'statement separator');
    ExpectToken(context, lexer, atWord, 'echo', 'second command');
    ExpectToken(context, lexer, atWord, 'hello', 'command argument');
    ExpectToken(context, lexer, atAppend, '>>', 'stdout append');
    ExpectToken(context, lexer, atWord, '/out.txt', 'append path');
    ExpectToken(context, lexer, atErrorRedirect, '2>', 'stderr redirect');
    ExpectToken(context, lexer, atWord, '/err.txt', 'stderr path');
    ExpectToken(context, lexer, atErrorAppend, '2>>', 'stderr append');
    ExpectToken(context, lexer, atWord, '/err.txt', 'stderr append path');
    ExpectToken(context, lexer, atEnd, '', 'end of second source');

    source := '''unfinished';
    InitLexer(lexer, source, stringSize(source));
    ExpectToken(context, lexer, atInvalid, source, 'unterminated quoted string');
    ExpectToken(context, lexer, atEnd, '', 'advance after quote error');
    source := 'word`';
    InitLexer(lexer, source, stringSize(source));
    ExpectToken(context, lexer, atInvalid, source, 'dangling escape');
    source := 'abcd';
    InitLexer(lexer, source, 2);
    ExpectToken(context, lexer, atWord, 'ab', 'bounded source length');
    ExpectToken(context, lexer, atEnd, '', 'do not read beyond source');
    InitLexer(lexer, nil, 0);
    ExpectToken(context, lexer, atEnd, '', 'empty source');
end;

procedure UnitTest;
var
    context : TTestContext;

begin
    test.harness.Start(@context, 'app.ash.tests');
    ArenaTests(@context);
    LexerTests(@context);
    RuntimeTests(@context);
    test.harness.Finish(@context);
end;

end.
