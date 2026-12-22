unit ash.host;

interface

uses
    ash.memory;

type
    TAshText = record
        Data   : PChar;
        Length : uint32;
    end;

    TAshRead = function(context : Pointer; buffer : Pointer; length : uint32) : uint32;
    TAshWrite = function(context : Pointer; buffer : Pointer; length : uint32) : uint32;
    TAshLoadText = function(context : Pointer; path : PChar; var arena : TAshArena; var text : TAshText) : Boolean;
    TAshLoadArguments = function(context : Pointer; var arena : TAshArena; var text : TAshText) : Boolean;
    TAshStoreEnvironment = function(context : Pointer; var text : TAshText) : Boolean;
    TAshGetLocation = function(context : Pointer; var arena : TAshArena) : PChar;
    TAshSetLocation = function(context : Pointer; path : PChar) : Boolean;
    TAshDirectoryKind = (
        adDirectory,
        adFile,
        adLink,
        adDevice
    );
    PAshDirectoryEntry = ^TAshDirectoryEntry;
    TAshDirectoryEntry = record
        Next : PAshDirectoryEntry;
        Name : PChar;
        Kind : TAshDirectoryKind;
        Size : uint32;
        FullPath : PChar;
    end;
    TAshDirectoryListing = record
        Path  : PChar;
        First : PAshDirectoryEntry;
    end;
    TAshListItems = function(context : Pointer; path : PChar; var arena : TAshArena; var listing : TAshDirectoryListing) : Boolean;
    TAshListExecutables = function(context : Pointer; prefix : PChar; length : uint32; var arena : TAshArena; var listing : TAshDirectoryListing) : Boolean;
    TAshExternalResult = (
        aerCompleted,
        aerNotFound,
        aerFailed,
        aerCancelled
    );
    TAshExecuteExternal = function(context : Pointer; name : PChar; var arguments : TAshText; console : Boolean; writer : TAshWrite; writerContext : Pointer; var arena : TAshArena; var code : uint32) : TAshExternalResult;

    TAshHandle = uint32;
    TAshChild = record
        PID      : uint32;
        Control  : TAshHandle;
        Input    : TAshHandle;
        Output   : TAshHandle;
        Error    : TAshHandle;
        ExitCode : TAshHandle;
    end;
    TAshFileMode = (
        afmRead,
        afmReplace,
        afmAppend
    );
    TAshFileStream = record
        Handle : TAshHandle;
        Offset : uint32;
        Device : Boolean;
        ZeroOffset : Boolean;
    end;
    TAshWatchScope = (awsObject, awsChildren, awsSubtree);
    TAshWatchResult = (awrChanged, awrTimeout, awrCancelled, awrFailed);
    TAshStreamMode = (
        asmOpen,
        asmCreateNew,
        asmCreate,
        asmOpenOrCreate,
        asmTruncate,
        asmAppend
    );
    TAshStreamAccess = (
        asaRead,
        asaWrite,
        asaReadWrite
    );
    TAshSeekOrigin = (
        asoBegin,
        asoCurrent,
        asoEnd
    );
    TAshStreamResult = (
        asrSuccess,
        asrEnd,
        asrWouldBlock,
        asrFailed
    );
    TAshOpenPersistent = function(context : Pointer; path : PChar; mode : TAshStreamMode; access : TAshStreamAccess; var stream : TAshFileStream) : Boolean;
    TAshPersistentTransfer = function(context : Pointer; var stream : TAshFileStream; buffer : Pointer; length : uint32; var transferred : uint32) : TAshStreamResult;
    TAshPersistentSeek = function(context : Pointer; var stream : TAshFileStream; offset : sint64; origin : TAshSeekOrigin; var position : uint64) : Boolean;
    TAshPersistentSize = function(context : Pointer; handle : TAshHandle; var size : uint64) : Boolean;
    TAshPersistentFlush = function(context : Pointer; handle : TAshHandle) : Boolean;
    TAshStartExternal = function(context : Pointer; name : PChar; var arguments : TAshText; mergeError : Boolean; var arena : TAshArena; var child : TAshChild) : TAshExternalResult;
    TAshStartJob = function(context : Pointer; source : PChar; var arena : TAshArena; var child : TAshChild) : Boolean;
    TAshReadHandle = function(context : Pointer; handle : TAshHandle; buffer : Pointer; length : uint32) : uint32;
    TAshWriteHandle = function(context : Pointer; handle : TAshHandle; buffer : Pointer; length : uint32) : uint32;
    TAshWaitHandles = function(context : Pointer; var handles : array of TAshHandle; var selected : sint32) : Boolean;
    TAshControlChild = function(context : Pointer; var child : TAshChild; command : PChar) : Boolean;
    TAshReleaseChild = procedure(context : Pointer; var child : TAshChild; cancel : Boolean);
    TAshOpenStream = function(context : Pointer; path : PChar; mode : TAshFileMode; var stream : TAshFileStream) : Boolean;
    TAshTransferStream = function(context : Pointer; var stream : TAshFileStream; buffer : Pointer; length : uint32) : uint32;
    TAshCloseStream = procedure(context : Pointer; var stream : TAshFileStream);
    TAshOpenWatch = function(context : Pointer; path : PChar; var stream : TAshFileStream) : Boolean;
    TAshWatchRevision = function(context : Pointer; handle : TAshHandle; scope : TAshWatchScope; var revision : uint64) : Boolean;
    TAshAwaitRevision = function(context : Pointer; handle : TAshHandle; scope : TAshWatchScope; var revision : uint64; timeoutMilliseconds : uint64) : TAshWatchResult;
    TAshItemInfo = function(context : Pointer; path : PChar; var kind : TAshDirectoryKind; var size : uint32) : Boolean;
    TAshMutateItem = function(context : Pointer; path : PChar; kind : TAshDirectoryKind) : Boolean;
    TAshClearItem = function(context : Pointer; path : PChar; allowCreate : Boolean) : Boolean;
    TAshRenameItem = function(context : Pointer; path, newName : PChar) : Boolean;
    TAshReadClock = function(context : Pointer; var date : TAshText; var arena : TAshArena) : Boolean;
    TAshMonotonicTime = function(context : Pointer; var milliseconds : uint64) : Boolean;
    TAshSleep = function(context : Pointer; milliseconds : uint32) : Boolean;

    TAshHost = record
        Context         : Pointer;
        ReadInput       : TAshRead;
        WriteOutput     : TAshWrite;
        WriteError      : TAshWrite;
        LoadText        : TAshLoadText;
        LoadArguments   : TAshLoadArguments;
        GetLocation     : TAshGetLocation;
        SetLocation     : TAshSetLocation;
        ListItems       : TAshListItems;
        LoadEnvironment : TAshLoadArguments;
        StoreEnvironment : TAshStoreEnvironment;
        ListExecutables : TAshListExecutables;
        ExecuteExternal : TAshExecuteExternal;
        ConsoleInput    : TAshHandle;
        StartExternal   : TAshStartExternal;
        StartJob        : TAshStartJob;
        ReadHandle      : TAshReadHandle;
        WriteHandle     : TAshWriteHandle;
        WaitHandles     : TAshWaitHandles;
        ControlChild    : TAshControlChild;
        ReleaseChild    : TAshReleaseChild;
        OpenStream      : TAshOpenStream;
        ReadStream      : TAshTransferStream;
        WriteStream     : TAshTransferStream;
        CloseStream     : TAshCloseStream;
        OpenWatch       : TAshOpenWatch;
        WatchRevision   : TAshWatchRevision;
        AwaitRevision   : TAshAwaitRevision;
        ItemInfo        : TAshItemInfo;
        CreateItem      : TAshMutateItem;
        ClearItem       : TAshClearItem;
        DeleteItem      : TAshMutateItem;
        RenameItem      : TAshRenameItem;
        ReadClock       : TAshReadClock;
        MonotonicTime   : TAshMonotonicTime;
        Sleep           : TAshSleep;
        OpenPersistent  : TAshOpenPersistent;
        ReadPersistent  : TAshPersistentTransfer;
        WritePersistent : TAshPersistentTransfer;
        SeekPersistent  : TAshPersistentSeek;
        SizePersistent  : TAshPersistentSize;
        FlushPersistent : TAshPersistentFlush;
    end;
    PAshHost = ^TAshHost;

procedure FreeAshDirectoryListing(var arena : TAshArena; var listing : TAshDirectoryListing);

implementation

procedure FreeAshDirectoryListing(var arena : TAshArena; var listing : TAshDirectoryListing);
var
    item : PAshDirectoryEntry;

begin
    while listing.First <> nil do begin
        item := listing.First;
        listing.First := item^.Next;
        ArenaFree(arena, item^.Name);
        ArenaFree(arena, item^.FullPath);
        ArenaFree(arena, item);
    end;
    ArenaFree(arena, listing.Path);
    listing.Path := nil;
end;

end.
