unit ash.regex;

interface

uses
    ash.memory;

const
    ASH_REGEX_GROUPS = 16;
    ASH_REGEX_STEPS = 1000000;

type
    TAshRegexCapture = record
        Start  : sint32;
        Finish : sint32;
    end;
    TAshRegexMatch = record
        Captures : array[0..ASH_REGEX_GROUPS - 1] of TAshRegexCapture;
    end;
    TAshRegexResult = (
        arrNoMatch,
        arrMatch,
        arrLimit
    );
    PAshRegex = ^TAshRegex;
    TAshRegex = record
        Code       : Pointer;
        Nodes      : Pointer;
        CodeCount  : uint32;
        Capacity   : uint32;
        GroupCount : uint32;
        LoopCount  : uint32;
        Sensitive  : Boolean;
        GroupNames : array[0..ASH_REGEX_GROUPS - 1] of PChar;
    end;

function CompileRegex(var arena : TAshArena; pattern : PChar; sensitive : Boolean; var regex : TAshRegex) : Boolean;
procedure FreeRegex(var arena : TAshArena; var regex : TAshRegex);
function FindRegexMatch(var arena : TAshArena; var regex : TAshRegex; text : PChar; start : uint32; var matched : TAshRegexMatch; var budget : uint32) : TAshRegexResult;
function RegexGroupIndex(var regex : TAshRegex; name : PChar) : sint32;

implementation

uses
    ash.strings;

const
    MAX_CODE = 4096;
    MAX_LOOPS = 32;
    MAX_STATES = 1024;
    MAX_REPEAT = 256;

type
    TRegexNodeKind = (
        rnSequence,
        rnAlternation,
        rnChar,
        rnAny,
        rnClass,
        rnStart,
        rnEnd,
        rnBoundary,
        rnNotBoundary,
        rnGroup,
        rnRepeat
    );
    PRegexNode = ^TRegexNode;
    TRegexNode = record
        Next    : PRegexNode;
        AllNext : PRegexNode;
        Child   : PRegexNode;
        Kind    : TRegexNodeKind;
        Literal : char;
        Bits    : array[0..31] of uint8;
        Group   : uint32;
        Minimum : uint32;
        Maximum : uint32;
        Lazy    : Boolean;
    end;
    TRegexInstructionKind = (
        riChar,
        riAny,
        riClass,
        riStart,
        riEnd,
        riBoundary,
        riNotBoundary,
        riSaveStart,
        riSaveEnd,
        riSplit,
        riLoop,
        riJump,
        riMatch
    );
    TRegexInstruction = record
        Kind : TRegexInstructionKind;
        A    : uint32;
        B    : uint32;
        Id   : uint32;
        Node : PRegexNode;
    end;
    PRegexCode = ^TRegexCode;
    TRegexCode = array[0..MAX_CODE - 1] of TRegexInstruction;
    TRegexParser = record
        Arena  : PAshArena;
        Regex  : PAshRegex;
        Cursor : PChar;
        Failed : Boolean;
        Depth  : uint32;
    end;
    TRegexMarks = array[0..MAX_LOOPS - 1] of uint32;
    PRegexState = ^TRegexState;
    TRegexState = record
        Next     : PRegexState;
        PC       : uint32;
        Position : uint32;
        Match    : TAshRegexMatch;
        Marks    : TRegexMarks;
    end;

function NewNode(var parser : TRegexParser; kind : TRegexNodeKind) : PRegexNode;
var
    node  : PRegexNode;
    index : uint32;

begin
    NewNode := nil;
    node := PRegexNode(ArenaAlloc(parser.Arena^, SizeOf(TRegexNode)));
    if node = nil then begin
        parser.Failed := true;
        exit;
    end;
    node^.AllNext := PRegexNode(parser.Regex^.Nodes);
    parser.Regex^.Nodes := node;
    node^.Next := nil;
    node^.Child := nil;
    node^.Kind := kind;
    node^.Literal := #0;
    node^.Group := 0;
    node^.Minimum := 0;
    node^.Maximum := 0;
    node^.Lazy := false;
    for index := 0 to High(node^.Bits) do node^.Bits[index] := 0;
    NewNode := node;
end;

procedure OrderCaptureGroups(var regex : TAshRegex);
var
    mapping : array[0..ASH_REGEX_GROUPS - 1] of uint32;
    names   : array[0..ASH_REGEX_GROUPS - 1] of PChar;
    index   : uint32;
    next    : uint32;
    node    : PRegexNode;

begin
    next := 1;
    mapping[0] := 0;
    names[0] := nil;
    for index := 1 to regex.GroupCount - 1 do
        if regex.GroupNames[index] = nil then begin
            mapping[index] := next;
            names[next] := nil;
            inc(next);
        end;
    for index := 1 to regex.GroupCount - 1 do
        if regex.GroupNames[index] <> nil then begin
            mapping[index] := next;
            names[next] := regex.GroupNames[index];
            inc(next);
        end;
    for index := 0 to regex.GroupCount - 1 do regex.GroupNames[index] := names[index];
    node := PRegexNode(regex.Nodes);
    while node <> nil do begin
        if node^.Kind = rnGroup then node^.Group := mapping[node^.Group];
        node := node^.AllNext;
    end;
end;

function Fold(ch : char) : char;
begin
    if ch in ['A'..'Z'] then exit(char(Ord(ch) + 32));
    Fold := ch;
end;

function WordCharacter(ch : char) : Boolean;
begin
    WordCharacter := ch in ['a'..'z', 'A'..'Z', '0'..'9', '_'];
end;

procedure SetBit(node : PRegexNode; ch : char);
begin
    node^.Bits[Ord(ch) div 8] := node^.Bits[Ord(ch) div 8] or (1 shl (Ord(ch) mod 8));
end;

procedure AddClassChar(var parser : TRegexParser; node : PRegexNode; ch : char);
begin
    SetBit(node, ch);
    if not parser.Regex^.Sensitive then begin
        if ch in ['A'..'Z'] then SetBit(node, char(Ord(ch) + 32))
        else if ch in ['a'..'z'] then SetBit(node, char(Ord(ch) - 32));
    end;
end;

procedure AddEscapeClass(node : PRegexNode; kind : char);
var
    index : uint32;
    ch    : char;
    valid : Boolean;

begin
    for index := 0 to 255 do begin
        ch := char(index);
        case Fold(kind) of
            'd': valid := ch in ['0'..'9'];
            'w': valid := WordCharacter(ch);
            else valid := ch in [#9, #10, #11, #12, #13, ' '];
        end;
        if kind in ['D', 'W', 'S'] then valid := not valid;
        if valid then SetBit(node, ch);
    end;
end;

function LiteralEscape(ch : char; var resultChar : char) : Boolean;
begin
    LiteralEscape := true;
    case ch of
        'n': resultChar := #10;
        'r': resultChar := #13;
        't': resultChar := #9;
        'f': resultChar := #12;
        'v': resultChar := #11;
        'a': resultChar := #7;
        'e': resultChar := #27;
        else begin
            if (ch = #0) or WordCharacter(ch) then exit(false);
            resultChar := ch;
        end;
    end;
end;

function ReadClassChar(var parser : TRegexParser; node : PRegexNode; var ch : char; var single : Boolean) : Boolean;
var
    escaped : char;

begin
    if parser.Cursor^ = #0 then exit(false);
    ch := parser.Cursor^;
    inc(parser.Cursor);
    single := true;
    if ch <> '\' then exit(true);
    escaped := parser.Cursor^;
    if escaped = #0 then exit(false);
    inc(parser.Cursor);
    if escaped in ['d', 'D', 'w', 'W', 's', 'S'] then begin
        AddEscapeClass(node, escaped);
        single := false;
        exit(true);
    end;
    if escaped = 'b' then begin
        ch := #8;
        exit(true);
    end;
    ReadClassChar := LiteralEscape(escaped, ch);
end;

function ParseClass(var parser : TRegexParser) : PRegexNode;
var
    node     : PRegexNode;
    first    : char;
    last     : char;
    single   : Boolean;
    endpoint : Boolean;
    negate   : Boolean;
    empty    : Boolean;
    index    : uint32;

begin
    ParseClass := nil;
    node := NewNode(parser, rnClass);
    if node = nil then exit;
    negate := parser.Cursor^ = '^';
    if negate then inc(parser.Cursor);
    empty := true;
    while (parser.Cursor^ <> #0) and ((parser.Cursor^ <> ']') or empty) do begin
        if not ReadClassChar(parser, node, first, single) then exit;
        empty := false;
        if single then begin
            if (parser.Cursor^ = '-') and (parser.Cursor[1] <> ']') and (parser.Cursor[1] <> #0) then begin
                inc(parser.Cursor);
                if not ReadClassChar(parser, node, last, endpoint) or not endpoint or (Ord(last) < Ord(first)) then exit;
                for index := Ord(first) to Ord(last) do AddClassChar(parser, node, char(index));
            end else AddClassChar(parser, node, first);
        end;
    end;
    if (parser.Cursor^ <> ']') or empty then exit;
    inc(parser.Cursor);
    if negate then
        for index := 0 to High(node^.Bits) do node^.Bits[index] := not node^.Bits[index];
    ParseClass := node;
end;

function ParseExpression(var parser : TRegexParser) : PRegexNode; forward;

function ParseAtom(var parser : TRegexParser) : PRegexNode;
var
    node       : PRegexNode;
    ch         : char;
    start      : PChar;
    name       : PChar;
    capture    : Boolean;
    groupIndex : uint32;
    index      : uint32;

begin
    ParseAtom := nil;
    ch := parser.Cursor^;
    if ch in [#0, ')', '|', '*', '+', '?', '{'] then exit;
    inc(parser.Cursor);
    case ch of
        '.': ParseAtom := NewNode(parser, rnAny);
        '^': ParseAtom := NewNode(parser, rnStart);
        '$': ParseAtom := NewNode(parser, rnEnd);
        '[': ParseAtom := ParseClass(parser);
        '\': begin
            ch := parser.Cursor^;
            if ch = #0 then exit;
            inc(parser.Cursor);
            if ch in ['d', 'D', 'w', 'W', 's', 'S'] then begin
                node := NewNode(parser, rnClass);
                if node <> nil then AddEscapeClass(node, ch);
                exit(node);
            end;
            if ch = 'b' then exit(NewNode(parser, rnBoundary));
            if ch = 'B' then exit(NewNode(parser, rnNotBoundary));
            if not LiteralEscape(ch, ch) then exit;
            node := NewNode(parser, rnChar);
            if node <> nil then node^.Literal := ch;
            ParseAtom := node;
        end;
        '(': begin
            if parser.Depth >= ASH_REGEX_GROUPS then exit;
            capture := true;
            name := nil;
            if parser.Cursor^ = '?' then begin
                inc(parser.Cursor);
                if parser.Cursor^ = ':' then begin
                    capture := false;
                    inc(parser.Cursor);
                end else if parser.Cursor^ = '<' then begin
                    inc(parser.Cursor);
                    start := parser.Cursor;
                    if not (start^ in ['a'..'z', 'A'..'Z', '_']) then exit;
                    while WordCharacter(parser.Cursor^) do inc(parser.Cursor);
                    if parser.Cursor^ <> '>' then exit;
                    name := CopySpan(parser.Arena^, start, PtrUInt(parser.Cursor) - PtrUInt(start));
                    if name = nil then exit;
                    inc(parser.Cursor);
                end else exit;
            end;
            groupIndex := 0;
            if capture then begin
                if parser.Regex^.GroupCount >= ASH_REGEX_GROUPS then begin
                    ArenaFree(parser.Arena^, name);
                    exit;
                end;
                groupIndex := parser.Regex^.GroupCount;
                inc(parser.Regex^.GroupCount);
                parser.Regex^.GroupNames[groupIndex] := name;
                if name <> nil then
                    for index := 1 to groupIndex - 1 do
                        if SameName(name, parser.Regex^.GroupNames[index]) then exit;
            end;
            inc(parser.Depth);
            node := ParseExpression(parser);
            dec(parser.Depth);
            if (node = nil) or (parser.Cursor^ <> ')') then exit;
            inc(parser.Cursor);
            if not capture then exit(node);
            ParseAtom := NewNode(parser, rnGroup);
            if ParseAtom <> nil then begin
                ParseAtom^.Child := node;
                ParseAtom^.Group := groupIndex;
            end;
        end;
        else begin
            node := NewNode(parser, rnChar);
            if node <> nil then node^.Literal := ch;
            ParseAtom := node;
        end;
    end;
end;

function ReadRepeatCount(var parser : TRegexParser; var number : uint32) : Boolean;
begin
    number := 0;
    if not (parser.Cursor^ in ['0'..'9']) then exit(false);
    while parser.Cursor^ in ['0'..'9'] do begin
        number := number * 10 + Ord(parser.Cursor^) - Ord('0');
        if number > MAX_REPEAT then exit(false);
        inc(parser.Cursor);
    end;
    ReadRepeatCount := true;
end;

function ParseQuantified(var parser : TRegexParser) : PRegexNode;
var
    atom      : PRegexNode;
    node      : PRegexNode;
    lowCount  : uint32;
    highCount : uint32;

begin
    ParseQuantified := nil;
    atom := ParseAtom(parser);
    if atom = nil then exit;
    case parser.Cursor^ of
        '*': begin
            lowCount := 0;
            highCount := High(uint32);
        end;
        '+': begin
            lowCount := 1;
            highCount := High(uint32);
        end;
        '?': begin
            lowCount := 0;
            highCount := 1;
        end;
        '{': begin
            inc(parser.Cursor);
            if not ReadRepeatCount(parser, lowCount) then exit;
            highCount := lowCount;
            if parser.Cursor^ = ',' then begin
                inc(parser.Cursor);
                if parser.Cursor^ = '}' then highCount := High(uint32)
                else if not ReadRepeatCount(parser, highCount) then exit;
            end;
            if (parser.Cursor^ <> '}') or (highCount < lowCount) then exit;
        end;
        else exit(atom);
    end;
    inc(parser.Cursor);
    node := NewNode(parser, rnRepeat);
    if node = nil then exit;
    node^.Child := atom;
    node^.Minimum := lowCount;
    node^.Maximum := highCount;
    node^.Lazy := parser.Cursor^ = '?';
    if node^.Lazy then inc(parser.Cursor);
    ParseQuantified := node;
end;

function ParseExpression(var parser : TRegexParser) : PRegexNode;
var
    root       : PRegexNode;
    branch     : PRegexNode;
    branchTail : PRegexNode;
    node       : PRegexNode;
    tail       : PRegexNode;

begin
    ParseExpression := nil;
    root := NewNode(parser, rnAlternation);
    if root = nil then exit;
    branchTail := nil;
    repeat
        branch := NewNode(parser, rnSequence);
        if branch = nil then exit;
        if branchTail = nil then root^.Child := branch else branchTail^.Next := branch;
        branchTail := branch;
        tail := nil;
        while not (parser.Cursor^ in [#0, ')', '|']) do begin
            node := ParseQuantified(parser);
            if node = nil then exit;
            if tail = nil then branch^.Child := node else tail^.Next := node;
            tail := node;
        end;
        if parser.Cursor^ <> '|' then break;
        inc(parser.Cursor);
    until false;
    ParseExpression := root;
end;

function EmitInstruction(var parser : TRegexParser; kind : TRegexInstructionKind; node : PRegexNode) : uint32;
var
    regex    : PAshRegex;
    code     : PRegexCode;
    previous : PRegexCode;
    capacity : uint32;
    index    : uint32;

begin
    EmitInstruction := 0;
    regex := parser.Regex;
    if parser.Failed or (regex^.CodeCount >= MAX_CODE) then begin
        parser.Failed := true;
        exit;
    end;
    if regex^.CodeCount = regex^.Capacity then begin
        capacity := regex^.Capacity * 2;
        if capacity = 0 then capacity := 32;
        if capacity > MAX_CODE then capacity := MAX_CODE;
        code := PRegexCode(ArenaAlloc(parser.Arena^, capacity * SizeOf(TRegexInstruction)));
        if code = nil then begin
            parser.Failed := true;
            exit;
        end;
        previous := PRegexCode(regex^.Code);
        index := 0;
        while index < regex^.CodeCount do begin
            code^[index] := previous^[index];
            inc(index);
        end;
        ArenaFree(parser.Arena^, previous);
        regex^.Code := code;
        regex^.Capacity := capacity;
    end;
    index := regex^.CodeCount;
    inc(regex^.CodeCount);
    code := PRegexCode(regex^.Code);
    code^[index].Kind := kind;
    code^[index].Node := node;
    code^[index].A := 0;
    code^[index].B := 0;
    code^[index].Id := 0;
    EmitInstruction := index;
end;

procedure CompileNode(var parser : TRegexParser; node : PRegexNode);
var
    child : PRegexNode;
    split : uint32;
    jump  : uint32;
    exits : uint32;
    index : uint32;
    code  : PRegexCode;

begin
    if parser.Failed or (node = nil) then exit;
    case node^.Kind of
        rnSequence: begin
            child := node^.Child;
            while (child <> nil) and not parser.Failed do begin
                CompileNode(parser, child);
                child := child^.Next;
            end;
        end;
        rnAlternation: begin
            child := node^.Child;
            exits := High(uint32);
            while (child <> nil) and not parser.Failed do begin
                if child^.Next <> nil then begin
                    split := EmitInstruction(parser, riSplit, nil);
                    CompileNode(parser, child);
                    jump := EmitInstruction(parser, riJump, nil);
                    if parser.Failed then exit;
                    code := PRegexCode(parser.Regex^.Code);
                    code^[split].A := split + 1;
                    code^[split].B := parser.Regex^.CodeCount;
                    code^[jump].B := exits;
                    exits := jump;
                end else CompileNode(parser, child);
                child := child^.Next;
            end;
            if parser.Failed then exit;
            code := PRegexCode(parser.Regex^.Code);
            while exits <> High(uint32) do begin
                code^[exits].A := parser.Regex^.CodeCount;
                exits := code^[exits].B;
            end;
        end;
        rnChar: EmitInstruction(parser, riChar, node);
        rnAny: EmitInstruction(parser, riAny, node);
        rnClass: EmitInstruction(parser, riClass, node);
        rnStart: EmitInstruction(parser, riStart, node);
        rnEnd: EmitInstruction(parser, riEnd, node);
        rnBoundary: EmitInstruction(parser, riBoundary, node);
        rnNotBoundary: EmitInstruction(parser, riNotBoundary, node);
        rnGroup: begin
            EmitInstruction(parser, riSaveStart, node);
            CompileNode(parser, node^.Child);
            EmitInstruction(parser, riSaveEnd, node);
        end;
        rnRepeat: begin
            index := 0;
            while (index < node^.Minimum) and not parser.Failed do begin
                CompileNode(parser, node^.Child);
                inc(index);
            end;
            if parser.Failed then exit;
            if node^.Maximum = High(uint32) then begin
                if parser.Regex^.LoopCount >= MAX_LOOPS then begin
                    parser.Failed := true;
                    exit;
                end;
                split := EmitInstruction(parser, riLoop, node);
                if parser.Failed then exit;
                PRegexCode(parser.Regex^.Code)^[split].Id := parser.Regex^.LoopCount;
                inc(parser.Regex^.LoopCount);
                CompileNode(parser, node^.Child);
                jump := EmitInstruction(parser, riJump, nil);
                if parser.Failed then exit;
                code := PRegexCode(parser.Regex^.Code);
                code^[jump].A := split;
                code^[split].A := split + 1;
                code^[split].B := parser.Regex^.CodeCount;
            end else begin
                exits := High(uint32);
                while (index < node^.Maximum) and not parser.Failed do begin
                    split := EmitInstruction(parser, riSplit, node);
                    CompileNode(parser, node^.Child);
                    if parser.Failed then exit;
                    code := PRegexCode(parser.Regex^.Code);
                    code^[split].A := split + 1;
                    code^[split].Id := exits;
                    exits := split;
                    inc(index);
                end;
                code := PRegexCode(parser.Regex^.Code);
                while exits <> High(uint32) do begin
                    split := code^[exits].Id;
                    code^[exits].B := parser.Regex^.CodeCount;
                    if node^.Lazy then begin
                        code^[exits].B := code^[exits].A;
                        code^[exits].A := parser.Regex^.CodeCount;
                    end;
                    exits := split;
                end;
            end;
        end;
    end;
end;

procedure FreeRegex(var arena : TAshArena; var regex : TAshRegex);
var
    node  : PRegexNode;
    index : uint32;

begin
    while regex.Nodes <> nil do begin
        node := PRegexNode(regex.Nodes);
        regex.Nodes := node^.AllNext;
        ArenaFree(arena, node);
    end;
    ArenaFree(arena, regex.Code);
    regex.Code := nil;
    regex.CodeCount := 0;
    for index := 0 to High(regex.GroupNames) do begin
        ArenaFree(arena, regex.GroupNames[index]);
        regex.GroupNames[index] := nil;
    end;
end;

function CompileRegex(var arena : TAshArena; pattern : PChar; sensitive : Boolean; var regex : TAshRegex) : Boolean;
var
    parser : TRegexParser;
    root   : PRegexNode;
    index  : uint32;

begin
    regex.Code := nil;
    regex.Nodes := nil;
    regex.CodeCount := 0;
    regex.Capacity := 0;
    regex.GroupCount := 1;
    regex.LoopCount := 0;
    regex.Sensitive := sensitive;
    for index := 0 to High(regex.GroupNames) do regex.GroupNames[index] := nil;
    if (pattern = nil) or (TextLength(pattern) > 1024) then exit(false);
    parser.Arena := @arena;
    parser.Regex := @regex;
    parser.Cursor := pattern;
    parser.Failed := false;
    parser.Depth := 0;
    root := ParseExpression(parser);
    if (root <> nil) and (parser.Cursor^ = #0) and not parser.Failed then begin
        OrderCaptureGroups(regex);
        CompileNode(parser, root);
        EmitInstruction(parser, riMatch, nil);
        if not parser.Failed then exit(true);
    end;
    FreeRegex(arena, regex);
    CompileRegex := false;
end;

procedure FreeStates(var arena : TAshArena; var stack : PRegexState);
var
    state : PRegexState;

begin
    while stack <> nil do begin
        state := stack;
        stack := state^.Next;
        ArenaFree(arena, state);
    end;
end;

function MatchAt(var arena : TAshArena; var regex : TAshRegex; text : PChar; length, start : uint32; var matched : TAshRegexMatch; var budget : uint32; var state : TRegexState) : TAshRegexResult;
var
    stack       : PRegexState;
    backup      : PRegexState;
    instruction : TRegexInstruction;
    code        : PRegexCode;
    count       : uint32;
    index       : uint32;
    target      : uint32;
    alternate   : uint32;
    ch          : char;
    valid       : Boolean;
    branch      : Boolean;
    boundary    : Boolean;

begin
    MatchAt := arrNoMatch;
    stack := nil;
    count := 0;
    state.PC := 0;
    state.Next := nil;
    state.Position := start;
    for index := 0 to High(state.Match.Captures) do begin
        state.Match.Captures[index].Start := -1;
        state.Match.Captures[index].Finish := -1;
    end;
    for index := 0 to High(state.Marks) do state.Marks[index] := High(uint32);
    state.Match.Captures[0].Start := start;
    code := PRegexCode(regex.Code);
    while budget > 0 do begin
        dec(budget);
        instruction := code^[state.PC];
        valid := true;
        branch := false;
        ch := text[state.Position];
        case instruction.Kind of
            riChar: begin
                if regex.Sensitive then valid := (state.Position < length) and (ch = instruction.Node^.Literal)
                else valid := (state.Position < length) and (Fold(ch) = Fold(instruction.Node^.Literal));
                if valid then inc(state.Position);
            end;
            riAny: begin
                valid := (state.Position < length) and (ch <> #10);
                if valid then inc(state.Position);
            end;
            riClass: begin
                valid := (state.Position < length) and ((instruction.Node^.Bits[Ord(ch) div 8] and (1 shl (Ord(ch) mod 8))) <> 0);
                if valid then inc(state.Position);
            end;
            riStart: valid := state.Position = 0;
            riEnd: valid := (state.Position = length) or ((state.Position + 1 = length) and (ch = #10));
            riBoundary, riNotBoundary: begin
                boundary := ((state.Position > 0) and WordCharacter(text[state.Position - 1])) <>
                    ((state.Position < length) and WordCharacter(ch));
                valid := boundary = (instruction.Kind = riBoundary);
            end;
            riSaveStart: state.Match.Captures[instruction.Node^.Group].Start := state.Position;
            riSaveEnd: state.Match.Captures[instruction.Node^.Group].Finish := state.Position;
            riJump: begin
                state.PC := instruction.A;
                continue;
            end;
            riSplit: begin
                target := instruction.A;
                alternate := instruction.B;
                branch := true;
            end;
            riLoop: begin
                if state.Marks[instruction.Id] = state.Position then begin
                    state.PC := instruction.B;
                    continue;
                end;
                state.Marks[instruction.Id] := state.Position;
                target := instruction.A;
                alternate := instruction.B;
                if instruction.Node^.Lazy then begin
                    target := instruction.B;
                    alternate := instruction.A;
                end;
                branch := true;
            end;
            riMatch: begin
                state.Match.Captures[0].Finish := state.Position;
                matched := state.Match;
                FreeStates(arena, stack);
                exit(arrMatch);
            end;
        end;
        if branch then begin
            if count >= MAX_STATES then break;
            backup := PRegexState(ArenaAlloc(arena, SizeOf(TRegexState)));
            if backup = nil then break;
            backup^ := state;
            backup^.PC := alternate;
            backup^.Next := stack;
            stack := backup;
            inc(count);
            state.PC := target;
        end else if valid then inc(state.PC)
        else begin
            if stack = nil then exit(arrNoMatch);
            backup := stack;
            stack := backup^.Next;
            state := backup^;
            ArenaFree(arena, backup);
            dec(count);
        end;
    end;
    FreeStates(arena, stack);
    MatchAt := arrLimit;
end;

function FindRegexMatch(var arena : TAshArena; var regex : TAshRegex; text : PChar; start : uint32; var matched : TAshRegexMatch; var budget : uint32) : TAshRegexResult;
var
    length : uint32;
    status : TAshRegexResult;
    state  : PRegexState;

begin
    FindRegexMatch := arrNoMatch;
    if (text = nil) or (regex.Code = nil) then exit;
    length := TextLength(text);
    if length > uint32(High(sint32)) then exit(arrLimit);
    if start > length then exit;
    state := PRegexState(ArenaAlloc(arena, SizeOf(TRegexState)));
    if state = nil then exit(arrLimit);
    while start <= length do begin
        status := MatchAt(arena, regex, text, length, start, matched, budget, state^);
        if status <> arrNoMatch then begin
            FindRegexMatch := status;
            break;
        end;
        inc(start);
    end;
    ArenaFree(arena, state);
end;

function RegexGroupIndex(var regex : TAshRegex; name : PChar) : sint32;
var
    index  : uint32;
    number : uint32;
    cursor : PChar;

begin
    RegexGroupIndex := -1;
    if (name = nil) or (name^ = #0) then exit;
    for index := 1 to regex.GroupCount - 1 do
        if SameName(regex.GroupNames[index], name) then exit(sint32(index));
    number := 0;
    cursor := name;
    while cursor^ in ['0'..'9'] do begin
        number := number * 10 + Ord(cursor^) - Ord('0');
        if number >= regex.GroupCount then exit;
        inc(cursor);
    end;
    if cursor^ = #0 then RegexGroupIndex := sint32(number);
end;

end.
