unit ash;

interface

uses
    ash.memory,
    ash.host;

function Run(var arena : TAshArena; var host : TAshHost) : uint32;

implementation

uses
    ash.completion,
    ash.history,
    ash.jobs,
    ash.lexer,
    ash.modules,
    ash.parser,
    ash.runtime,
    ash.strings,
    ash.version,
    ash.values;

const
    MAX_LINE = 4096;

type
    TCompletionKind = (
        ckCommand,
        ckMetadata,
        ckPath
    );
    TCompletion = record
        Kind          : TCompletionKind;
        Offset        : uint32;
        PrefixLength  : uint32;
        ReplacementEnd : uint32;
        Previous      : PChar;
        Candidates    : PAshValue;
        Command       : PAshCommand;
        Executables   : TAshDirectoryListing;
        PathText      : PChar;
        PathBoundary  : uint32;
        PathEnd       : uint32;
        PathQuoted    : Boolean;
        DirectoryKey  : PChar;
        Directory     : TAshDirectoryListing;
        DirectoryOnly : Boolean;
    end;
    THistoryNavigation = record
        Position : uint32;
        Draft    : PChar;
    end;

function FindCompletionPrefix(var session : TAshSession; line : PChar; length, caret : uint32; var completion : TCompletion) : Boolean;
var
    context : TAshCompletionContext;
    token   : TAshToken;
    quoted  : PChar;
    index   : uint32;

begin
    FindCompletionPrefix := false;
    if not AnalyzeCompletion(session, line, length, caret, context) then exit;
    completion.Offset := context.Offset;
    completion.PrefixLength := caret - context.Offset;
    completion.ReplacementEnd := context.EndOffset;
    completion.Command := context.Command;
    completion.Candidates := context.Candidates;
    case context.Kind of
        ackCommand: completion.Kind := ckCommand;
        ackMetadata: completion.Kind := ckMetadata;
        ackPath: begin
            completion.Kind := ckPath;
            token := context.Token;
            completion.PathQuoted := token.Kind in [atSingleQuoted, atDoubleQuoted, atInvalid];
            completion.DirectoryOnly := (completion.Command <> nil) and (SameName(completion.Command^.Name, 'Set-Location') or SameName(completion.Command^.Name, 'Push-Location'));
            if token.Kind = atEnd then completion.PathText := CopySpan(session.Arena^, '', 0)
            else if token.Kind = atInvalid then begin
                quoted := PChar(ArenaAlloc(session.Arena^, token.Length + 2));
                if quoted <> nil then begin
                    for index := 0 to token.Length - 1 do quoted[index] := line[token.Offset + index];
                    quoted[token.Length] := line[token.Offset];
                    quoted[token.Length + 1] := #0;
                    token.Offset := 0;
                    inc(token.Length);
                    if quoted[0] = '''' then token.Kind := atSingleQuoted else token.Kind := atDoubleQuoted;
                    completion.PathText := DecodeToken(session.Arena^, quoted, token);
                    ArenaFree(session.Arena^, quoted);
                end;
            end else completion.PathText := DecodeToken(session.Arena^, line, token);
            if completion.PathText = nil then exit;
        end;
        else exit;
    end;
    FindCompletionPrefix := true;
end;

procedure ResetCompletion(var arena : TAshArena; var completion : TCompletion);
begin
    ReleaseValue(arena, completion.Candidates);
    completion.Candidates := nil;
    ArenaFree(arena, completion.PathText);
    completion.PathText := nil;
    completion.Previous := nil;
    completion.Command := nil;
    completion.DirectoryOnly := false;
end;

procedure ClearCompletionDirectory(var arena : TAshArena; var completion : TCompletion);
begin
    ArenaFree(arena, completion.DirectoryKey);
    completion.DirectoryKey := nil;
    FreeAshDirectoryListing(arena, completion.Directory);
end;

function SameDirectoryKey(first, second : PChar) : Boolean;
begin
    if (first = nil) or (second = nil) then exit(false);
    while first^ = second^ do begin
        if first^ = #0 then exit(true);
        inc(first);
        inc(second);
    end;
    SameDirectoryKey := false;
end;

function PreparePathCompletion(var session : TAshSession; var completion : TCompletion) : Boolean;
var
    boundary : uint32;
    key      : PChar;

begin
    if session.Host.ListItems = nil then exit(false);
    boundary := TextLength(completion.PathText);
    while (boundary > 0) and (completion.PathText[boundary - 1] <> '/') do dec(boundary);
    completion.PathBoundary := boundary;
    if boundary = 0 then key := CopySpan(session.Arena^, '.', 1)
    else key := CopySpan(session.Arena^, completion.PathText, boundary);
    if key = nil then exit(false);
    if SameDirectoryKey(completion.DirectoryKey, key) then begin
        ArenaFree(session.Arena^, key);
        exit(true);
    end;
    ClearCompletionDirectory(session.Arena^, completion);
    if not session.Host.ListItems(session.Host.Context, key, session.Arena^, completion.Directory) then begin
        ArenaFree(session.Arena^, key);
        FreeAshDirectoryListing(session.Arena^, completion.Directory);
        exit(false);
    end;
    completion.DirectoryKey := key;
    PreparePathCompletion := true;
end;

function ComparePathNames(first, second : PChar) : sint32;
begin
    ComparePathNames := CompareNames(first, second);
    if ComparePathNames <> 0 then exit;
    while first^ = second^ do begin
        if first^ = #0 then exit(0);
        inc(first);
        inc(second);
    end;
    ComparePathNames := Ord(first^) - Ord(second^);
end;

function PathComesBefore(first, second : PAshDirectoryEntry; reverse : Boolean) : Boolean;
var
    order : sint32;

begin
    if second = nil then exit(true);
    order := ComparePathNames(first^.Name, second^.Name);
    if reverse then PathComesBefore := order > 0 else PathComesBefore := order < 0;
end;

function CompletePath(var completion : TCompletion; reverse : Boolean; var unique : Boolean) : PAshDirectoryEntry;
var
    item      : PAshDirectoryEntry;
    first     : PAshDirectoryEntry;
    following : PAshDirectoryEntry;
    prefix    : PChar;
    size      : uint32;
    count     : uint32;
    order     : sint32;

begin
    prefix := @completion.PathText[completion.PathBoundary];
    size := TextLength(prefix);
    first := nil;
    following := nil;
    count := 0;
    item := completion.Directory.First;
    while item <> nil do begin
        if (not completion.DirectoryOnly or (item^.Kind in [adDirectory, adLink])) and StartsWithName(item^.Name, prefix, size) then begin
            inc(count);
            if PathComesBefore(item, first, reverse) then first := item;
            order := 0;
            if completion.Previous <> nil then order := ComparePathNames(item^.Name, completion.Previous);
            if (completion.Previous = nil) or (reverse and (order < 0)) or (not reverse and (order > 0)) then
                if PathComesBefore(item, following, reverse) then following := item;
        end;
        item := item^.Next;
    end;
    unique := count = 1;
    if following <> nil then exit(following);
    CompletePath := first;
end;

function FormatCompletionPath(var arena : TAshArena; var completion : TCompletion; item : PAshDirectoryEntry; capacity : uint32; var quoted : Boolean) : PChar;
var
    text     : PChar;
    nameSize : uint32;
    size     : uint32;
    index    : uint32;
    used     : uint32;
    ch       : char;
    escapes  : uint32;

begin
    FormatCompletionPath := nil;
    nameSize := TextLength(item^.Name);
    if nameSize = 0 then exit;
    size := completion.PathBoundary + nameSize;
    quoted := completion.PathQuoted;
    escapes := 0;
    for index := 0 to size - 1 do begin
        if index < completion.PathBoundary then ch := completion.PathText[index]
        else ch := item^.Name[index - completion.PathBoundary];
        if ch in [' ', #9, #10, #13, ';', '|', '&', '(', ')', '{', '}', '[', ']', ',', '=', '<', '>', '''', '"', '`', '$', '#'] then quoted := true;
        if (index = 0) and (ch = '-') then quoted := true;
        if ch = '''' then inc(escapes);
    end;
    if item^.Kind = adDirectory then inc(size);
    if quoted then inc(size, escapes + 2);
    if size > capacity then exit;
    text := PChar(ArenaAlloc(arena, size + 1));
    if text = nil then exit;
    used := 0;
    if quoted then begin
        text[used] := '''';
        inc(used);
    end;
    for index := 0 to completion.PathBoundary + nameSize - 1 do begin
        if index < completion.PathBoundary then ch := completion.PathText[index]
        else ch := item^.Name[index - completion.PathBoundary];
        text[used] := ch;
        inc(used);
        if quoted and (ch = '''') then begin
            text[used] := ch;
            inc(used);
        end;
    end;
    if item^.Kind = adDirectory then begin
        text[used] := '/';
        inc(used);
    end;
    if quoted then begin
        text[used] := '''';
        inc(used);
    end;
    text[used] := #0;
    FormatCompletionPath := text;
end;

procedure MoveCaret(var session : TAshSession; count : uint32; direction : char);
var
    sequence : array[0..15] of char;
    digits   : array[0..4] of char;
    index    : uint32;
    used     : uint32;

begin
    if count = 0 then exit;
    index := 0;
    repeat
        digits[index] := char(Ord('0') + count mod 10);
        inc(index);
        count := count div 10;
    until count = 0;
    sequence[0] := #27;
    sequence[1] := '[';
    used := 2;
    while index > 0 do begin
        dec(index);
        sequence[used] := digits[index];
        inc(used);
    end;
    sequence[used] := direction;
    sequence[used + 1] := #0;
    WriteText(session, @sequence[0]);
end;

procedure EraseSuffix(var session : TAshSession; count : uint32);
begin
    if count = 0 then exit;
    MoveCaret(session, count, 'D');
    WriteText(session, #27'[K');
end;

procedure ReplaceInput(var session : TAshSession; line : PChar; var length, caret : uint32; first, last : uint32; text : PChar);
var
    inserted : uint32;
    suffix   : uint32;
    index    : uint32;

begin
    inserted := TextLength(text);
    suffix := length - last;
    if inserted > MAX_LINE - first - suffix then exit;
    if caret > first then MoveCaret(session, caret - first, 'D');
    if inserted > last - first then begin
        index := suffix;
        while index > 0 do begin
            dec(index);
            line[first + inserted + index] := line[last + index];
        end;
    end else begin
        index := 0;
        while index < suffix do begin
            line[first + inserted + index] := line[last + index];
            inc(index);
        end;
    end;
    index := 0;
    while index < inserted do begin
        line[first + index] := text[index];
        inc(index);
    end;
    if inserted < last - first then WriteText(session, #27'[K');
    length := first + inserted + suffix;
    line[length] := #0;
    caret := first + inserted;
    WriteText(session, @line[first]);
    MoveCaret(session, suffix, 'D');
end;

procedure ReplaceSuffix(var session : TAshSession; line : PChar; var length : uint32; offset : uint32; replacement : PChar);
var
    newLength : uint32;
    oldLength : uint32;
    common    : uint32;
    index     : uint32;

begin
    newLength := TextLength(replacement);
    oldLength := length - offset;
    common := 0;
    while (common < oldLength) and (common < newLength) do begin
        if line[offset + common] <> replacement[common] then break;
        inc(common);
    end;
    EraseSuffix(session, oldLength - common);
    index := common;
    while index < newLength do begin
        line[offset + index] := replacement[index];
        inc(index);
    end;
    length := offset + newLength;
    line[length] := #0;
    if common < newLength then WriteText(session, @line[offset + common]);
end;

procedure CompleteLine(var session : TAshSession; line : PChar; var length, caret : uint32; var completion : TCompletion; reverse : Boolean);
var
    name     : PChar;
    tokenEnd : uint32;
    capacity : uint32;
    lexer    : TAshLexer;
    token    : TAshToken;
    entry    : PAshDirectoryEntry;
    unique   : Boolean;
    quoted   : Boolean;

begin
    if completion.Previous = nil then begin
        ResetCompletion(session.Arena^, completion);
        if not FindCompletionPrefix(session, line, length, caret, completion) then exit;
        if (completion.Kind = ckPath) and not PreparePathCompletion(session, completion) then exit;
    end;
    tokenEnd := caret;
    if completion.Previous = nil then begin
        if completion.Kind = ckPath then begin
            InitLexer(lexer, @line[completion.Offset], length - completion.Offset);
            token := NextToken(lexer);
            if (token.Offset = 0) and (token.Kind in [atWord, atSingleQuoted, atDoubleQuoted, atInvalid]) then
                tokenEnd := completion.Offset + token.Length;
        end else tokenEnd := completion.ReplacementEnd;
    end else if completion.Kind = ckPath then tokenEnd := completion.PathEnd;
    capacity := MAX_LINE - completion.Offset - (length - tokenEnd);
    if completion.Kind = ckPath then begin
        entry := CompletePath(completion, reverse, unique);
        if entry = nil then exit;
        name := FormatCompletionPath(session.Arena^, completion, entry, capacity, quoted);
        if name = nil then exit;
    end else if completion.Kind = ckMetadata then
        name := CompleteMetadata(completion.Candidates, completion.Previous, capacity, reverse)
    else begin
        { Registered and discoverable module names are available before PATH
          has been scanned. Only an unmatched prefix needs executable I/O. }
        RefreshModuleCompletion(session);
        name := CompleteWithModuleExports(session.Modules, session.ModuleExportCache, nil, @line[completion.Offset], completion.PrefixLength, capacity, completion.Previous, reverse);
        if (name = nil) and not session.ExecutableCacheValid and (completion.Previous = nil) and (session.Host.ListExecutables <> nil) then begin
            FreeAshDirectoryListing(session.Arena^, completion.Executables);
            session.ExecutableCacheValid := session.Host.ListExecutables(session.Host.Context, '', 0, session.Arena^, completion.Executables);
            if not session.ExecutableCacheValid then begin
                FreeAshDirectoryListing(session.Arena^, completion.Executables);
                if not session.Host.ListExecutables(session.Host.Context, @line[completion.Offset], completion.PrefixLength, session.Arena^, completion.Executables) then
                    FreeAshDirectoryListing(session.Arena^, completion.Executables);
            end;
        end;
        if (name = nil) or session.ExecutableCacheValid then
            name := CompleteWithModuleExports(session.Modules, session.ModuleExportCache, completion.Executables.First, @line[completion.Offset], completion.PrefixLength, capacity, completion.Previous, reverse);
    end;
    if name = nil then exit;
    if (caret = length) and (tokenEnd = length) then begin
        ReplaceSuffix(session, line, length, completion.Offset, name);
        caret := length;
    end else ReplaceInput(session, line, length, caret, completion.Offset, tokenEnd, name);
    if completion.Kind = ckPath then begin
        completion.Previous := entry^.Name;
        completion.PathEnd := caret;
        if quoted and (entry^.Kind = adDirectory) then begin
            MoveCaret(session, 1, 'D');
            dec(caret);
        end;
        ArenaFree(session.Arena^, name);
        if unique and (entry^.Kind = adDirectory) then ResetCompletion(session.Arena^, completion);
    end else completion.Previous := name;
end;

procedure ResetHistoryPosition(var arena : TAshArena; var navigation : THistoryNavigation);
begin
    ArenaFree(arena, navigation.Draft);
    navigation.Draft := nil;
    navigation.Position := 0;
end;

procedure WritePrompt(var session : TAshSession); forward;

procedure ReplaceHistoryLine(var session : TAshSession; line : PChar; var length, lineStart : uint32; replacement : PChar);
var
    index     : uint32;
    newLength : uint32;
    hasBreak  : Boolean;

begin
    newLength := TextLength(replacement);
    if newLength > MAX_LINE then exit;
    index := 0;
    hasBreak := false;
    while index < newLength do begin
        if replacement[index] = #10 then hasBreak := true;
        inc(index);
    end;
    if (lineStart = 0) and not hasBreak then begin
        ReplaceSuffix(session, line, length, 0, replacement);
        exit;
    end;
    if lineStart = 0 then EraseSuffix(session, length)
    else begin
        WriteText(session, #10);
        WritePrompt(session);
    end;
    index := 0;
    while index < newLength do begin
        line[index] := replacement[index];
        inc(index);
    end;
    length := newLength;
    line[length] := #0;
    lineStart := 0;
    index := 0;
    while index < length do begin
        if line[index] = #10 then begin
            line[index] := #0;
            WriteText(session, @line[lineStart]);
            line[index] := #10;
            WriteText(session, #10'>> ');
            lineStart := index + 1;
        end;
        inc(index);
    end;
    WriteText(session, @line[lineStart]);
end;

procedure MoveHistory(var session : TAshSession; var navigation : THistoryNavigation; line : PChar; var length, lineStart : uint32; older : Boolean);
var
    entry : PAshHistoryEntry;
    text  : PChar;

begin
    if older then begin
        if navigation.Position >= session.History.Count then exit;
        if (navigation.Position = 0) and (length <> 0) then begin
            navigation.Draft := CopySpan(session.Arena^, line, length);
            if navigation.Draft = nil then exit;
        end;
        inc(navigation.Position);
    end else begin
        if navigation.Position = 0 then exit;
        dec(navigation.Position);
    end;
    if navigation.Position = 0 then begin
        text := navigation.Draft;
        if text = nil then text := '';
        ReplaceHistoryLine(session, line, length, lineStart, text);
        ResetHistoryPosition(session.Arena^, navigation);
    end else begin
        entry := HistoryAt(session.History, session.History.Count - navigation.Position);
        if entry <> nil then ReplaceHistoryLine(session, line, length, lineStart, entry^.CommandLine);
    end;
end;

procedure WritePrompt(var session : TAshSession);
var
    path : PChar;

begin
    path := nil;
    if session.Host.GetLocation <> nil then path := session.Host.GetLocation(session.Host.Context, session.Arena^);
    WriteText(session, 'AS ');
    if path <> nil then WriteText(session, path) else WriteText(session, '/');
    WriteText(session, '> ');
    ArenaFree(session.Arena^, path);
end;

function NeedsContinuation(line : PChar; length : uint32) : Boolean;
var
    lexer       : TAshLexer;
    token       : TAshToken;
    last        : TAshTokenKind;
    depth       : uint32;
    first       : Boolean;
    needsCatch  : Boolean;
    needsDoTest : Boolean;
    pending     : TAshTokenKind;

begin
    InitLexer(lexer, line, length);
    depth := 0;
    last := atEnd;
    first := true;
    needsCatch := false;
    needsDoTest := false;
    pending := atEnd;
    repeat
        token := NextToken(lexer);
        if (depth = 0) and (pending <> atEnd) and (token.Kind = pending) then pending := atEnd;
        if (depth = 0) and (token.Kind = atWord) then begin
            if first then begin
                needsCatch := (token.Length = 3) and StartsWithName(@line[token.Offset], 'try', 3);
                needsDoTest := (token.Length = 2) and StartsWithName(@line[token.Offset], 'do', 2);
                if ((token.Length = 8) and StartsWithName(@line[token.Offset], 'function', 8)) or
                    ((token.Length = 2) and StartsWithName(@line[token.Offset], 'if', 2)) or
                    ((token.Length = 3) and StartsWithName(@line[token.Offset], 'for', 3)) or
                    ((token.Length = 5) and StartsWithName(@line[token.Offset], 'while', 5)) or
                    ((token.Length = 6) and StartsWithName(@line[token.Offset], 'switch', 6)) then pending := atOpenBrace;
            end else begin
                if needsCatch and (((token.Length = 5) and StartsWithName(@line[token.Offset], 'catch', 5)) or
                    ((token.Length = 7) and StartsWithName(@line[token.Offset], 'finally', 7))) then begin
                    needsCatch := false;
                    pending := atOpenBrace;
                end;
                if needsDoTest and (token.Length = 5) and (StartsWithName(@line[token.Offset], 'while', 5) or
                    StartsWithName(@line[token.Offset], 'until', 5)) then begin
                    needsDoTest := false;
                    pending := atOpenParen;
                end;
            end;
        end;
        if not (token.Kind in [atNewLine, atSemicolon]) then first := false;
        case token.Kind of
            atOpenBrace, atOpenParen, atOpenBracket: inc(depth);
            atCloseBrace, atCloseParen, atCloseBracket: begin
                if depth = 0 then exit(false);
                dec(depth);
            end;
            atInvalid: exit((lexer.Offset = length) and ((line[token.Offset] in ['''', '"']) or
                ((token.Length >= 2) and (line[token.Offset] = '<') and (line[token.Offset + 1] = '#'))));
            atEnd: break;
        end;
        if token.Kind <> atNewLine then last := token.Kind;
    until false;
    NeedsContinuation := (depth <> 0) or (last = atPipe) or needsCatch or needsDoTest or (pending <> atEnd);
end;

function Interactive(var session : TAshSession) : Boolean;
var
    line       : PChar;
    length     : uint32;
    lineStart  : uint32;
    caret      : uint32;
    value      : char;
    escape     : uint8;
    parameter  : uint32;
    pasting    : Boolean;
    pasteCR    : Boolean;
    character  : array[0..1] of char;
    completion : TCompletion;
    navigation : THistoryNavigation;
    completed  : Boolean;
    version    : TAshVersionBuffer;

begin
    Interactive := false;
    if (session.Host.ReadInput = nil) or (session.Host.WriteOutput = nil) then exit;
    line := PChar(ArenaAlloc(session.Arena^, MAX_LINE + 1));
    if line = nil then begin
        WriteError(session, 'Ash: insufficient arena memory.');
        exit;
    end;
    length := 0;
    lineStart := 0;
    caret := 0;
    line[0] := #0;
    escape := 0;
    parameter := 0;
    pasting := false;
    pasteCR := false;
    character[1] := #0;
    session.Console := true;
    completion.Previous := nil;
    completion.Candidates := nil;
    completion.Command := nil;
    completion.PathText := nil;
    completion.DirectoryKey := nil;
    completion.Directory.Path := nil;
    completion.Directory.First := nil;
    completion.Executables.Path := nil;
    completion.Executables.First := nil;
    navigation.Position := 0;
    navigation.Draft := nil;
    WriteText(session, 'AsuroShell ');
    WriteLine(session, VersionText(version));
    RefreshModuleCompletion(session);
    WriteText(session, #27'[?2004h');
    WritePrompt(session);
    while session.Running do begin
        if ReadJobAwareInput(session.Host, session.Arena^, session.Jobs, @value, 1) <> 1 then break;
        if session.ConfirmationSkipLF then begin
            session.ConfirmationSkipLF := false;
            if value = #10 then continue;
        end;
        if escape <> 0 then begin
            if (escape = 1) and (value = '[') then begin
                escape := 2;
                parameter := 0;
            end else if (escape = 2) and (value in ['0'..'9']) then begin
                if parameter < 10000 then parameter := parameter * 10 + Ord(value) - Ord('0');
            end
            else if (escape = 1) or ((Ord(value) >= 64) and (Ord(value) <= 126)) then begin
                if (escape = 2) and (value = '~') and (parameter = 201) then pasting := false
                else if (escape = 2) and (value = '~') and (parameter = 200) then begin
                    pasting := true;
                    pasteCR := false;
                    ResetCompletion(session.Arena^, completion);
                    ResetHistoryPosition(session.Arena^, navigation);
                end else if not pasting and (escape = 2) and (value = 'Z') then CompleteLine(session, line, length, caret, completion, true)
                else if not pasting then begin
                    ResetCompletion(session.Arena^, completion);
                    if escape = 2 then begin
                        case value of
                            'A', 'B': if ((value = 'A') and (navigation.Position < session.History.Count)) or ((value = 'B') and (navigation.Position > 0)) then begin
                                MoveCaret(session, length - caret, 'C');
                                MoveHistory(session, navigation, line, length, lineStart, value = 'A');
                                caret := length;
                            end;
                            'D': if caret > lineStart then begin
                                dec(caret);
                                MoveCaret(session, 1, 'D');
                            end;
                            'C': if caret < length then begin
                                inc(caret);
                                MoveCaret(session, 1, 'C');
                            end;
                            'H': begin
                                MoveCaret(session, caret - lineStart, 'D');
                                caret := lineStart;
                            end;
                            'F': begin
                                MoveCaret(session, length - caret, 'C');
                                caret := length;
                            end;
                            '~': if (parameter = 3) and (caret < length) then
                                ReplaceInput(session, line, length, caret, caret, caret + 1, '');
                        end;
                    end;
                end;
                escape := 0;
            end;
            continue;
        end;
        if pasting and (value <> #27) then begin
            if (value = #13) or ((value = #10) and not pasteCR) then begin
                if length < MAX_LINE then begin
                    { Move the existing suffix onto the new continuation row. }
                    WriteText(session, #27'[K');
                    parameter := length;
                    while parameter > caret do begin
                        line[parameter] := line[parameter - 1];
                        dec(parameter);
                    end;
                    line[caret] := #10;
                    inc(length);
                    inc(caret);
                    lineStart := caret;
                    line[length] := #0;
                    WriteText(session, #10'>> ');
                    WriteText(session, @line[caret]);
                    MoveCaret(session, length - caret, 'D');
                end;
            end else if (value in [' '..'~', #9]) then begin
                character[0] := value;
                if value = #9 then character[0] := ' ';
                ReplaceInput(session, line, length, caret, caret, caret, @character[0]);
            end;
            pasteCR := value = #13;
            continue;
        end;
        if not (value in [#9, #27]) then ResetCompletion(session.Arena^, completion);
        case value of
            #27: escape := 1;
            #9: CompleteLine(session, line, length, caret, completion, false);
            #3: begin
                MoveCaret(session, length - caret, 'C');
                length := 0;
                lineStart := 0;
                caret := 0;
                line[0] := #0;
                ResetHistoryPosition(session.Arena^, navigation);
                WriteLine(session, '^C');
                WritePrompt(session);
            end;
            #4: if length = 0 then break;
            #10, #13: begin
                MoveCaret(session, length - caret, 'C');
                caret := length;
                WriteText(session, #10);
                line[length] := #0;
                ResetHistoryPosition(session.Arena^, navigation);
                if NeedsContinuation(line, length) and (length < MAX_LINE) then begin
                    line[length] := #10;
                    inc(length);
                    lineStart := length;
                    caret := length;
                    line[length] := #0;
                    WriteText(session, '>> ');
                    continue;
                end;
                WriteText(session, #27'[?2004l');
                completed := ExecuteSource(session, line, length);
                ClearCompletionDirectory(session.Arena^, completion);
                if not session.ExecutableCacheValid then FreeAshDirectoryListing(session.Arena^, completion.Executables);
                SaveHistory(session.Arena^, session.History, line, length, completed);
                length := 0;
                lineStart := 0;
                caret := 0;
                line[0] := #0;
                if session.Running then begin
                    WriteText(session, #27'[?2004h');
                    WritePrompt(session);
                end;
            end;
            #8, #127: if caret > lineStart then
                ReplaceInput(session, line, length, caret, caret - 1, caret, '');
            ' '..'~': if length < MAX_LINE then begin
                character[0] := value;
                ReplaceInput(session, line, length, caret, caret, caret, @character[0]);
            end;
        end;
    end;
    WriteText(session, #27'[?2004l');
    ResetHistoryPosition(session.Arena^, navigation);
    ResetCompletion(session.Arena^, completion);
    ClearCompletionDirectory(session.Arena^, completion);
    FreeAshDirectoryListing(session.Arena^, completion.Executables);
    ArenaFree(session.Arena^, line);
    Interactive := true;
end;

function RunFile(var session : TAshSession; path, argumentData : PChar; argumentLength : uint32) : Boolean;
var
    text : TAshText;

begin
    RunFile := false;
    if session.Host.LoadText = nil then exit;
    text.Data := nil;
    text.Length := 0;
    if not session.Host.LoadText(session.Host.Context, path, session.Arena^, text) then begin
        WriteError(session, 'Ash: could not open script file.');
        exit;
    end;
    RunFile := ExecuteScriptFile(session, text.Data, text.Length, argumentData, argumentLength);
    ArenaFree(session.Arena^, text.Data);
end;

function RunArguments(var session : TAshSession; var arguments : TAshText) : Boolean;
var
    offset   : uint32;
    modeName : PChar;
    index    : uint32;
    length   : uint32;

begin
    offset := 0;
    if arguments.Length <> 0 then offset := TextLength(arguments.Data) + 1;
    if offset >= arguments.Length then exit(Interactive(session));
    modeName := @arguments.Data[offset];
    inc(offset, TextLength(modeName) + 1);
    if offset >= arguments.Length then begin
        WriteError(session, 'Ash: expected -File <path> or -Command <command>.');
        exit(false);
    end;
    if SameName(modeName, '-File') then begin
        index := offset + TextLength(@arguments.Data[offset]) + 1;
        if index > arguments.Length then exit(false);
        exit(RunFile(session, @arguments.Data[offset], @arguments.Data[index], arguments.Length - index));
    end;
    if SameName(modeName, '-Command') then begin
        length := arguments.Length - offset;
        if arguments.Data[arguments.Length - 1] = #0 then dec(length);
        index := 0;
        while index < length do begin
            if arguments.Data[offset + index] = #0 then arguments.Data[offset + index] := ' ';
            inc(index);
        end;
        exit(ExecuteSource(session, @arguments.Data[offset], length));
    end;
    WriteError(session, 'Ash: expected -File <path> or -Command <command>.');
    RunArguments := false;
end;

function Run(var arena : TAshArena; var host : TAshHost) : uint32;
const
    SESSION_ERROR : PChar = 'Ash: insufficient arena memory for session.'#10;
var
    session   : PAshSession;
    arguments : TAshText;
    success   : Boolean;
    console   : Boolean;

begin
    Run := 1;
    session := PAshSession(ArenaAlloc(arena, SizeOf(TAshSession)));
    if session = nil then begin
        if host.WriteError <> nil then host.WriteError(host.Context, SESSION_ERROR, TextLength(SESSION_ERROR));
        exit;
    end;
    if not InitSession(session^, arena, host) then begin
        WriteError(session^, 'Ash: could not initialize core module.');
        ArenaFree(arena, session);
        exit;
    end;
    arguments.Data := nil;
    arguments.Length := 0;
    success := true;
    if host.LoadArguments <> nil then success := host.LoadArguments(host.Context, arena, arguments);
    console := (arguments.Length = 0) or (TextLength(arguments.Data) + 1 >= arguments.Length);
    if success then success := RunArguments(session^, arguments)
    else WriteError(session^, 'Ash: could not read launch arguments.');
    ArenaFree(arena, arguments.Data);
    CloseSession(session^);
    if success then begin
        if console then Run := 0 else Run := session^.LastExitCode;
    end;
    ArenaFree(arena, session);
end;

end.
