unit ash.parser;

interface

uses
    ash.lexer,
    ash.memory,
    ash.modules;

type
    TAshParseResult = (
        apEnd,
        apCommand,
        apExpression,
        apCapture,
        apDynamicCommand,
        apError,
        apOutOfMemory
    );
    TAshAssignmentKind = (
        aaSet,
        aaAdd,
        aaSubtract,
        aaMultiply,
        aaDivide,
        aaRemainder
    );
    TAshFunctionSpan = record
        Name            : TAshToken;
        HasParameters   : Boolean;
        ParameterOffset : uint32;
        ParameterLength : uint32;
        BodyOffset      : uint32;
        BodyLength      : uint32;
    end;
    TAshRedirections = record
        Input       : PAshArgument;
        Output      : PAshArgument;
        Error       : PAshArgument;
        Append      : Boolean;
        ErrorAppend : Boolean;
        MergeError  : Boolean;
    end;

function DecodeToken(var arena : TAshArena; source : PChar; token : TAshToken) : PChar;
function ReadBlock(var lexer : TAshLexer; opening : TAshToken; var offset, length : uint32) : Boolean;
function ParseArgument(var arena : TAshArena; var lexer : TAshLexer; token : TAshToken; var item : PAshArgument) : TAshParseResult;
function RangeSeparator(source : PChar; token : TAshToken; var offset : uint32) : Boolean;
function ExpressionStart(var lexer : TAshLexer; token : TAshToken) : Boolean;
function ParseCommand(var arena : TAshArena; var lexer : TAshLexer; var name, target : PChar; var arguments : PAshArgument; var piped : Boolean; var assignment : TAshAssignmentKind; var redirects : TAshRedirections) : TAshParseResult;
procedure FreeArguments(var arena : TAshArena; arguments : PAshArgument);
procedure FreeRedirections(var arena : TAshArena; var redirects : TAshRedirections);
function ParseModule(var arena : TAshArena; ownerModule : PAshModule) : Boolean;
function ParseScriptCommand(var arena : TAshArena; ownerModule : PAshModule; name : PChar) : Boolean;
function ReadFunctionDefinition(var lexer : TAshLexer; var definition : TAshFunctionSpan) : Boolean;

implementation

uses
    ash.strings,
    ash.values,
    ash.decimal,
    ash.help;

function IsSeparator(kind : TAshTokenKind) : Boolean;
begin
    IsSeparator := kind in [atEnd, atNewLine, atSemicolon];
end;

function IsArgument(kind : TAshTokenKind) : Boolean;
begin
    IsArgument := kind in [atWord, atSingleQuoted, atDoubleQuoted];
end;

function DecodeToken(var arena : TAshArena; source : PChar; token : TAshToken) : PChar;
var
    value  : PChar;
    index  : uint32;
    finish : uint32;
    output : uint32;
    quote  : char;
    ch     : char;

begin
    DecodeToken := nil;
    if (source = nil) or (token.Length = High(uint32)) then exit;
    if not IsArgument(token.Kind) and (token.Kind <> atVariable) then exit;
    value := PChar(ArenaAlloc(arena, token.Length + 1));
    if value = nil then exit;
    source := PChar(PtrUInt(source) + token.Offset);
    index := 0;
    finish := token.Length;
    output := 0;
    quote := #0;
    if token.Kind in [atSingleQuoted, atDoubleQuoted] then begin
        quote := source[0];
        index := 1;
        dec(finish);
    end;
    while index < finish do begin
        ch := source[index];
        inc(index);
        if (quote <> #0) and (ch = quote) and (index < finish) and (source[index] = quote) then inc(index)
        else if (quote <> '''') and (ch = '`') and (index < finish) then begin
            ch := source[index];
            inc(index);
            case ch of
                'n': ch := #10;
                'r': ch := #13;
                't': ch := #9;
            end;
        end;
        if ch = #0 then begin
            ArenaFree(arena, value);
            exit;
        end;
        value[output] := ch;
        inc(output);
    end;
    value[output] := #0;
    DecodeToken := value;
end;

procedure FreeArguments(var arena : TAshArena; arguments : PAshArgument);
var
    next : PAshArgument;

begin
    while arguments <> nil do begin
        next := arguments^.Next;
        ReleaseValue(arena, arguments^.Resolved);
        ArenaFree(arena, arguments^.Value);
        ArenaFree(arena, arguments^.Expandable);
        ArenaFree(arena, arguments);
        arguments := next;
    end;
end;

function IsIntegerLiteral(source : PChar; token : TAshToken) : Boolean;
var
    index : uint32;

begin
    IsIntegerLiteral := false;
    if (token.Kind <> atWord) or (token.Length = 0) then exit;
    index := 0;
    if source[token.Offset] in ['+', '-'] then inc(index);
    if index = token.Length then exit;
    while index < token.Length do begin
        if not (source[token.Offset + index] in ['0'..'9']) then exit;
        inc(index);
    end;
    IsIntegerLiteral := true;
end;

function RangeSeparator(source : PChar; token : TAshToken; var offset : uint32) : Boolean;
var
    index : uint32;
    start : uint32;

begin
    RangeSeparator := false;
    if (token.Kind <> atWord) or (token.Length < 4) then exit;
    source := @source[token.Offset];
    index := 0;
    if source[index] in ['+', '-'] then inc(index);
    start := index;
    while (index < token.Length) and (source[index] in ['0'..'9']) do inc(index);
    if (index = start) or (index + 2 >= token.Length) or (source[index] <> '.') or (source[index + 1] <> '.') then exit;
    offset := index;
    inc(index, 2);
    if source[index] in ['+', '-'] then inc(index);
    start := index;
    while (index < token.Length) and (source[index] in ['0'..'9']) do inc(index);
    RangeSeparator := (index > start) and (index = token.Length);
end;

function ScanVariableReference(var lexer : TAshLexer; var token : TAshToken) : Boolean;
var
    start   : uint32;
    opening : TAshToken;
    offset  : uint32;
    length  : uint32;
    member  : TAshToken;

begin
    ScanVariableReference := false;
    while lexer.Offset < lexer.Length do begin
        if lexer.Source[lexer.Offset] = '[' then begin
            opening := NextToken(lexer);
            if not ReadBlock(lexer, opening, offset, length) or (length = 0) then exit;
        end else if lexer.Source[lexer.Offset] = '.' then begin
            if (lexer.Offset + 1 < lexer.Length) and (lexer.Source[lexer.Offset + 1] = '.') then break;
            inc(lexer.Offset);
            start := lexer.Offset;
            if (start < lexer.Length) and (lexer.Source[start] in ['''', '"']) then begin
                member := NextToken(lexer);
                if not (member.Kind in [atSingleQuoted, atDoubleQuoted]) then exit;
            end else begin
                while (lexer.Offset < lexer.Length) and (lexer.Source[lexer.Offset] in ['a'..'z', 'A'..'Z', '0'..'9', '_']) do inc(lexer.Offset);
                if lexer.Offset = start then exit;
            end;
            if (lexer.Offset < lexer.Length) and (lexer.Source[lexer.Offset] = '(') then begin
                opening := NextToken(lexer);
                if not ReadBlock(lexer, opening, offset, length) then exit;
            end;
        end else break;
    end;
    token.Length := lexer.Offset - token.Offset;
    ScanVariableReference := true;
end;

function ScanStaticReference(var lexer : TAshLexer; var token : TAshToken) : Boolean;
var
    member : TAshToken;
    start  : uint32;

begin
    member := NextToken(lexer);
    if member.Kind <> atWord then exit(false);
    member := NextToken(lexer);
    if member.Kind <> atCloseBracket then exit(false);
    if (lexer.Offset + 1 >= lexer.Length) or (lexer.Source[lexer.Offset] <> ':') or (lexer.Source[lexer.Offset + 1] <> ':') then exit(false);
    inc(lexer.Offset, 2);
    start := lexer.Offset;
    while (lexer.Offset < lexer.Length) and (lexer.Source[lexer.Offset] in ['a'..'z', 'A'..'Z', '0'..'9', '_']) do inc(lexer.Offset);
    if lexer.Offset = start then exit(false);
    token.Length := lexer.Offset - token.Offset;
    ScanStaticReference := true;
end;

function ReadBlock(var lexer : TAshLexer; opening : TAshToken; var offset, length : uint32) : Boolean;
var
    token : TAshToken;
    depth : uint32;
    close : TAshTokenKind;

begin
    ReadBlock := false;
    if opening.Kind = atOpenBrace then close := atCloseBrace
    else if opening.Kind = atOpenParen then close := atCloseParen
    else if opening.Kind = atOpenBracket then close := atCloseBracket
    else exit;
    offset := opening.Offset + opening.Length;
    depth := 1;
    repeat
        token := NextToken(lexer);
        if token.Kind in [atInvalid, atEnd] then exit;
        if token.Kind = opening.Kind then inc(depth)
        else if token.Kind = close then dec(depth);
    until depth = 0;
    length := token.Offset - offset;
    ReadBlock := true;
end;

function ParseArgument(var arena : TAshArena; var lexer : TAshLexer; token : TAshToken; var item : PAshArgument) : TAshParseResult;
var
    offset     : uint32;
    length     : uint32;
    opening    : TAshToken;
    expression : Boolean;
    index      : uint32;

begin
    item := nil;
    expression := false;
    if token.Kind = atOpenParen then begin
        if not ReadBlock(lexer, token, offset, length) then exit(apError);
        expression := true;
    end else if token.Kind = atDollar then begin
        if (lexer.Offset >= lexer.Length) or (lexer.Source[lexer.Offset] <> '(') then exit(apError);
        opening := NextToken(lexer);
        if not ReadBlock(lexer, opening, offset, length) then exit(apError);
        expression := true;
    end else if (token.Kind = atWord) and (token.Length = 1) and (lexer.Source[token.Offset] = '@') and
        (lexer.Offset < lexer.Length) and (lexer.Source[lexer.Offset] in ['{', '(']) then begin
        opening := NextToken(lexer);
        if not ReadBlock(lexer, opening, offset, length) then exit(apError);
        expression := true;
    end;
    if expression then
        if not ScanVariableReference(lexer, token) then exit(apError);
    if token.Kind = atOpenBrace then
        if not ReadBlock(lexer, token, offset, length) then exit(apError);
    if token.Kind = atVariable then
        if not ScanVariableReference(lexer, token) then exit(apError);
    item := PAshArgument(ArenaAlloc(arena, SizeOf(TAshArgument)));
    if item = nil then exit(apOutOfMemory);
    item^.Next := nil;
    item^.IsVariable := token.Kind = atVariable;
    item^.IsInteger := IsIntegerLiteral(lexer.Source, token);
    item^.IsDecimal := (token.Kind = atWord) and DecimalLiteral(@lexer.Source[token.Offset], token.Length);
    item^.IsScriptBlock := token.Kind = atOpenBrace;
    item^.IsExpression := expression;
    item^.IsSplat := (token.Kind = atWord) and not expression and (token.Length > 1) and (lexer.Source[token.Offset] = '@');
    if item^.IsSplat then begin
        index := 1;
        while index < token.Length do begin
            if not (lexer.Source[token.Offset + index] in ['a'..'z', 'A'..'Z', '0'..'9', '_', ':']) then begin
                item^.IsSplat := false;
                break;
            end;
            inc(index);
        end;
    end;
    item^.NamedToken := (token.Kind = atWord) and not item^.IsInteger and not item^.IsDecimal and (lexer.Source[token.Offset] = '-') and (token.Length > 1);
    item^.CommaSeparated := false;
    item^.Binding := nil;
    item^.Resolved := nil;
    item^.Expandable := nil;
    if item^.IsScriptBlock then item^.Value := CopySpan(arena, @lexer.Source[offset], length)
    else if item^.IsVariable or item^.IsExpression then item^.Value := CopySpan(arena, @lexer.Source[token.Offset], token.Length)
    else item^.Value := DecodeToken(arena, lexer.Source, token);
    if item^.Value = nil then begin
        ArenaFree(arena, item);
        item := nil;
        exit(apOutOfMemory);
    end;
    if item^.IsSplat then item^.Value[0] := '$';
    if token.Kind = atDoubleQuoted then begin
        item^.Expandable := CopySpan(arena, @lexer.Source[token.Offset + 1], token.Length - 2);
        if item^.Expandable = nil then begin
            FreeArguments(arena, item);
            item := nil;
            exit(apOutOfMemory);
        end;
    end;
    ParseArgument := apCommand;
end;

procedure FreeRedirections(var arena : TAshArena; var redirects : TAshRedirections);
begin
    FreeArguments(arena, redirects.Input);
    FreeArguments(arena, redirects.Output);
    FreeArguments(arena, redirects.Error);
    redirects.Input := nil;
    redirects.Output := nil;
    redirects.Error := nil;
end;

function IsRedirection(kind : TAshTokenKind) : Boolean;
begin
    IsRedirection := kind in [atRedirect, atAppend, atErrorRedirect, atErrorAppend, atMergeError, atInputRedirect];
end;

function ParseRedirection(var arena : TAshArena; var lexer : TAshLexer; kind : TAshTokenKind; var redirects : TAshRedirections) : TAshParseResult;
var
    token  : TAshToken;
    item   : PAshArgument;
    status : TAshParseResult;

begin
    if kind = atMergeError then begin
        if redirects.MergeError or (redirects.Error <> nil) then exit(apError);
        redirects.MergeError := true;
        exit(apCommand);
    end;
    if (kind = atInputRedirect) and (redirects.Input <> nil) then exit(apError);
    if (kind in [atRedirect, atAppend]) and (redirects.Output <> nil) then exit(apError);
    if (kind in [atErrorRedirect, atErrorAppend]) and ((redirects.Error <> nil) or redirects.MergeError) then exit(apError);
    token := NextToken(lexer);
    if not IsArgument(token.Kind) and not (token.Kind in [atVariable, atOpenParen, atDollar]) then exit(apError);
    status := ParseArgument(arena, lexer, token, item);
    if status <> apCommand then exit(status);
    if item^.IsSplat then begin
        FreeArguments(arena, item);
        exit(apError);
    end;
    case kind of
        atInputRedirect: redirects.Input := item;
        atRedirect, atAppend: begin
            redirects.Output := item;
            redirects.Append := kind = atAppend;
        end;
        atErrorRedirect, atErrorAppend: begin
            redirects.Error := item;
            redirects.ErrorAppend := kind = atErrorAppend;
        end;
    end;
    ParseRedirection := apCommand;
end;

function ParseCommandArguments(var arena : TAshArena; var lexer : TAshLexer; var arguments : PAshArgument; var piped : Boolean; var redirects : TAshRedirections) : TAshParseResult;
var
    token  : TAshToken;
    item   : PAshArgument;
    tail   : PAshArgument;
    status : TAshParseResult;
    comma  : Boolean;

begin
    tail := nil;
    repeat
        token := NextToken(lexer);
        if token.Kind = atPipe then begin
            piped := true;
            exit(apCommand);
        end;
        if IsSeparator(token.Kind) then exit(apCommand);
        if IsRedirection(token.Kind) then begin
            status := ParseRedirection(arena, lexer, token.Kind, redirects);
            if status <> apCommand then exit(status);
            continue;
        end;
        comma := (token.Kind = atComma) and (tail <> nil);
        if comma then token := NextToken(lexer);
        if not IsArgument(token.Kind) and not (token.Kind in [atVariable, atOpenBrace, atOpenParen, atDollar]) then break;
        status := ParseArgument(arena, lexer, token, item);
        if status <> apCommand then exit(status);
        item^.CommaSeparated := comma;
        if tail = nil then arguments := item else tail^.Next := item;
        tail := item;
    until false;
    ParseCommandArguments := apError;
end;

function ReadExpression(var arena : TAshArena; var lexer : TAshLexer; first : TAshToken; var name : PChar; var piped : Boolean; var redirects : TAshRedirections) : TAshParseResult;
var
    token  : TAshToken;
    offset : uint32;
    length : uint32;
    status : TAshParseResult;

begin
    token := first;
    while not IsSeparator(token.Kind) and (token.Kind <> atPipe) and not IsRedirection(token.Kind) do begin
        if token.Kind = atInvalid then exit(apError);
        if token.Kind in [atOpenParen, atOpenBrace, atOpenBracket] then
            if not ReadBlock(lexer, token, offset, length) then exit(apError);
        token := NextToken(lexer);
    end;
    name := CopySpan(arena, @lexer.Source[first.Offset], token.Offset - first.Offset);
    if name = nil then exit(apOutOfMemory);
    while IsRedirection(token.Kind) do begin
        status := ParseRedirection(arena, lexer, token.Kind, redirects);
        if status <> apCommand then exit(status);
        token := NextToken(lexer);
    end;
    if not IsSeparator(token.Kind) and (token.Kind <> atPipe) then exit(apError);
    piped := token.Kind = atPipe;
    ReadExpression := apExpression;
end;

function ExpressionStart(var lexer : TAshLexer; token : TAshToken) : Boolean;
var
    offset    : uint32;
    lookahead : TAshLexer;
    first     : TAshToken;

begin
    ExpressionStart := (token.Kind in [atVariable, atSingleQuoted, atDoubleQuoted, atOpenParen, atOpenBracket, atOpenBrace]) or IsIntegerLiteral(lexer.Source, token) or
        ((token.Kind = atWord) and DecimalLiteral(@lexer.Source[token.Offset], token.Length)) or
        RangeSeparator(lexer.Source, token, offset) or
        ((token.Kind = atDollar) and (lexer.Offset < lexer.Length) and (lexer.Source[lexer.Offset] = '(')) or
        ((token.Kind = atWord) and (token.Length = 1) and (lexer.Source[token.Offset] = '@') and (lexer.Offset < lexer.Length) and (lexer.Source[lexer.Offset] in ['{', '('])) or
        ((token.Kind = atWord) and (((token.Length = 4) and StartsWithName(@lexer.Source[token.Offset], '-not', 4)) or
            ((token.Length = 5) and (StartsWithName(@lexer.Source[token.Offset], '-join', 5) or StartsWithName(@lexer.Source[token.Offset], '-bnot', 5))) or
            ((token.Length = 6) and StartsWithName(@lexer.Source[token.Offset], '-split', 6))));
    if ExpressionStart or (token.Kind <> atWord) then exit;
    lookahead := lexer;
    lookahead.Offset := token.Offset;
    first := NextExpressionToken(lookahead, true);
    if first.Length < token.Length then begin
        offset := first.Offset + first.Length;
        if (lexer.Source[offset] = '.') and (lexer.Source[offset + 1] <> '.') then exit(false);
        if (lexer.Source[offset] in ['+', '-', '*', '/', '%']) and
            (offset + 1 < token.Offset + token.Length) and (lexer.Source[offset + 1] in ['a'..'z', 'A'..'Z', '_']) then exit(false);
    end;
    ExpressionStart := IsIntegerLiteral(lexer.Source, first) or DecimalLiteral(@lexer.Source[first.Offset], first.Length) or
        ((first.Length = 1) and (lexer.Source[first.Offset] in ['+', '-']));
end;

function ParseCommand(var arena : TAshArena; var lexer : TAshLexer; var name, target : PChar; var arguments : PAshArgument; var piped : Boolean; var assignment : TAshAssignmentKind; var redirects : TAshRedirections) : TAshParseResult;
var
    token     : TAshToken;
    lookahead : TAshLexer;
    next      : TAshToken;
    reference : TAshToken;
    following : TAshToken;
    status    : TAshParseResult;

begin
    name := nil;
    target := nil;
    arguments := nil;
    piped := false;
    assignment := aaSet;
    redirects.Input := nil;
    redirects.Output := nil;
    redirects.Error := nil;
    redirects.Append := false;
    redirects.ErrorAppend := false;
    redirects.MergeError := false;
    repeat
        token := NextToken(lexer);
    until (token.Kind <> atNewLine) and (token.Kind <> atSemicolon);
    if token.Kind = atEnd then exit(apEnd);
    if (token.Kind = atWord) and (token.Length >= 2) and
        (StartsWithName(@lexer.Source[token.Offset], '++', 2) or StartsWithName(@lexer.Source[token.Offset], '--', 2)) and
        ((token.Length = 2) or (lexer.Source[token.Offset + 2] = '$')) then begin
        if lexer.Source[token.Offset] = '+' then assignment := aaAdd else assignment := aaSubtract;
        lexer.Offset := token.Offset + 2;
        reference := NextToken(lexer);
        if (reference.Kind <> atVariable) or not ScanVariableReference(lexer, reference) then exit(apError);
        following := NextToken(lexer);
        if not IsSeparator(following.Kind) then exit(apError);
        target := CopySpan(arena, @lexer.Source[reference.Offset], reference.Length);
        if target = nil then exit(apOutOfMemory);
        name := CopySpan(arena, '1', 1);
        if name = nil then exit(apOutOfMemory);
        exit(apExpression);
    end;
    lookahead := lexer;
    reference := token;
    if (token.Kind = atVariable) or ((token.Kind = atOpenBracket) and ScanStaticReference(lookahead, reference)) then begin
        if (token.Kind = atVariable) and not ScanVariableReference(lookahead, reference) then exit(apError);
        next := NextToken(lookahead);
        if (next.Kind = atWord) and (next.Length = 2) and
           ((StartsWithName(@lexer.Source[next.Offset], '++', 2)) or StartsWithName(@lexer.Source[next.Offset], '--', 2)) then begin
            if lexer.Source[next.Offset] = '+' then assignment := aaAdd else assignment := aaSubtract;
            following := NextToken(lookahead);
            if not IsSeparator(following.Kind) then exit(apError);
            target := CopySpan(arena, @lexer.Source[reference.Offset], reference.Length);
            if target = nil then exit(apOutOfMemory);
            name := CopySpan(arena, '1', 1);
            if name = nil then exit(apOutOfMemory);
            lexer := lookahead;
            exit(apExpression);
        end;
        if (next.Kind = atWord) and (next.Length = 1) and (lexer.Source[next.Offset] in ['+', '-', '*', '/', '%']) then begin
            following := NextToken(lookahead);
            if (following.Kind = atAssignment) and (following.Offset = next.Offset + next.Length) then begin
                case lexer.Source[next.Offset] of
                    '+': assignment := aaAdd;
                    '-': assignment := aaSubtract;
                    '*': assignment := aaMultiply;
                    '/': assignment := aaDivide;
                    '%': assignment := aaRemainder;
                end;
                next := following;
            end;
        end;
        if next.Kind = atAssignment then begin
            target := CopySpan(arena, @lexer.Source[reference.Offset], reference.Length);
            if target = nil then exit(apOutOfMemory);
            lexer := lookahead;
            token := NextToken(lexer);
        end;
    end;
    if ExpressionStart(lexer, token) then exit(ReadExpression(arena, lexer, token, name, piped, redirects));
    if token.Kind = atCall then begin
        token := NextToken(lexer);
        if token.Kind = atVariable then begin
            if not ScanVariableReference(lexer, token) then exit(apError);
            name := CopySpan(arena, @lexer.Source[token.Offset], token.Length);
            if name = nil then exit(apOutOfMemory);
            status := ParseCommandArguments(arena, lexer, arguments, piped, redirects);
            if status = apCommand then exit(apDynamicCommand);
            exit(status);
        end;
    end;
    if not IsArgument(token.Kind) then exit(apError);
    name := DecodeToken(arena, lexer.Source, token);
    if name = nil then exit(apOutOfMemory);
    status := ParseCommandArguments(arena, lexer, arguments, piped, redirects);
    if (status = apCommand) and (target <> nil) then exit(apCapture);
    ParseCommand := status;
end;

function ReadFunctionDefinition(var lexer : TAshLexer; var definition : TAshFunctionSpan) : Boolean;
var
    token : TAshToken;

begin
    ReadFunctionDefinition := false;
    definition.Name := NextToken(lexer);
    if definition.Name.Kind <> atWord then exit;
    definition.HasParameters := false;
    definition.ParameterOffset := 0;
    definition.ParameterLength := 0;
    repeat
        token := NextToken(lexer);
    until token.Kind <> atNewLine;
    if token.Kind = atOpenParen then begin
        if not ReadBlock(lexer, token, definition.ParameterOffset, definition.ParameterLength) then exit;
        definition.HasParameters := true;
        repeat
            token := NextToken(lexer);
        until token.Kind <> atNewLine;
    end;
    if token.Kind <> atOpenBrace then exit;
    ReadFunctionDefinition := ReadBlock(lexer, token, definition.BodyOffset, definition.BodyLength);
end;

function HeaderToken(var lexer : TAshLexer) : TAshToken;
var
    token : TAshToken;

begin
    repeat
        token := NextToken(lexer);
    until token.Kind <> atNewLine;
    HeaderToken := token;
end;

function TokenName(var lexer : TAshLexer; token : TAshToken; name : PChar) : Boolean;
begin
    TokenName := (token.Kind = atWord) and (token.Length = TextLength(name)) and StartsWithName(@lexer.Source[token.Offset], name, token.Length);
end;

function AttributeLiteral(var arena : TAshArena; var lexer : TAshLexer; token : TAshToken) : PAshValue;
var
    name     : PChar;
    number   : sint64;
    fraction : TAshDecimal;

begin
    AttributeLiteral := nil;
    if not (token.Kind in [atWord, atSingleQuoted, atDoubleQuoted, atVariable]) then exit;
    name := DecodeToken(arena, lexer.Source, token);
    if name = nil then exit;
    if token.Kind in [atSingleQuoted, atDoubleQuoted] then AttributeLiteral := NewText(arena, name)
    else if SameName(name, '$true') then AttributeLiteral := NewBoolean(arena, true)
    else if SameName(name, '$false') then AttributeLiteral := NewBoolean(arena, false)
    else if ParseInteger(name, number) then AttributeLiteral := NewInteger(arena, number)
    else if ParseDecimal(name, fraction) then AttributeLiteral := NewDecimal(arena, fraction);
    ArenaFree(arena, name);
end;

function RememberSet(var arena : TAshArena; command : PAshCommand; name : PChar) : Boolean;
var
    item  : PAshValueItem;
    value : PAshValue;

begin
    if command^.ParameterSets = nil then command^.ParameterSets := NewArray(arena);
    if command^.ParameterSets = nil then exit(false);
    item := command^.ParameterSets^.First;
    while item <> nil do begin
        if SameName(item^.Value^.Text, name) then exit(true);
        item := item^.Next;
    end;
    value := NewText(arena, name);
    RememberSet := (value <> nil) and AppendValue(arena, command^.ParameterSets, value);
    ReleaseValue(arena, value);
end;

function NamedAttribute(var arena : TAshArena; var lexer : TAshLexer; command : PAshCommand; parameter : PAshParameter) : Boolean;
var
    rule     : PAshParameterRule;
    token    : TAshToken;
    name     : TAshToken;
    value    : PAshValue;
    valid    : Boolean;
    truth    : Boolean;
    previous : PAshParameterRule;

begin
    NamedAttribute := false;
    rule := nil;
    if parameter <> nil then begin
        rule := PAshParameterRule(ArenaAlloc(arena, SizeOf(TAshParameterRule)));
        if rule = nil then exit;
        rule^.Next := parameter^.Rules;
        parameter^.Rules := rule;
        rule^.SetName := nil;
        rule^.Position := -2;
        rule^.Mandatory := false;
        rule^.FromPipeline := false;
        rule^.FromProperty := false;
        rule^.Remaining := false;
    end;
    token := HeaderToken(lexer);
    while token.Kind <> atCloseParen do begin
        if token.Kind <> atWord then exit;
        name := token;
        token := HeaderToken(lexer);
        if token.Kind = atAssignment then begin
            value := AttributeLiteral(arena, lexer, HeaderToken(lexer));
            token := HeaderToken(lexer);
        end else value := NewBoolean(arena, true);
        if value = nil then exit;
        truth := (value^.Kind = avBoolean) and value^.Truth;
        valid := true;
        if rule = nil then begin
            if TokenName(lexer, name, 'DefaultParameterSetName') and (value^.Kind = avText) and (command^.DefaultSet = nil) then begin
                command^.DefaultSet := CopySpan(arena, value^.Text, TextLength(value^.Text));
                valid := command^.DefaultSet <> nil;
            end else if TokenName(lexer, name, 'PositionalBinding') and (value^.Kind = avBoolean) then command^.Positional := truth
            else if TokenName(lexer, name, 'SupportsShouldProcess') and (value^.Kind = avBoolean) then command^.SupportsShouldProcess := truth
            else if TokenName(lexer, name, 'ConfirmImpact') and (value^.Kind = avText) then valid := ParseConfirmImpact(value^.Text, command^.ConfirmImpact)
            else valid := false;
        end else if TokenName(lexer, name, 'ParameterSetName') and (value^.Kind = avText) and (rule^.SetName = nil) then begin
            if not SameName(value^.Text, '__AllParameterSets') then begin
                rule^.SetName := CopySpan(arena, value^.Text, TextLength(value^.Text));
                valid := (rule^.SetName <> nil) and RememberSet(arena, command, rule^.SetName);
            end;
        end else if TokenName(lexer, name, 'Position') and (value^.Kind = avInteger) then begin
            valid := (value^.Number >= 0) and (value^.Number <= High(sint32));
            if valid then rule^.Position := value^.Number;
        end else if value^.Kind = avBoolean then begin
            if TokenName(lexer, name, 'Mandatory') then rule^.Mandatory := truth
            else if TokenName(lexer, name, 'ValueFromPipeline') then rule^.FromPipeline := truth
            else if TokenName(lexer, name, 'ValueFromPipelineByPropertyName') then rule^.FromProperty := truth
            else if TokenName(lexer, name, 'ValueFromRemainingArguments') then rule^.Remaining := truth
            else valid := false;
        end else valid := false;
        ReleaseValue(arena, value);
        if not valid then exit;
        if token.Kind = atCloseParen then break;
        if token.Kind <> atComma then exit;
        token := HeaderToken(lexer);
    end;
    if rule <> nil then begin
        previous := rule^.Next;
        while previous <> nil do begin
            if ((previous^.SetName = nil) and (rule^.SetName = nil)) or
               ((previous^.SetName <> nil) and (rule^.SetName <> nil) and SameName(previous^.SetName, rule^.SetName)) then exit;
            previous := previous^.Next;
        end;
        if rule^.FromPipeline or rule^.FromProperty then command^.AcceptsPipeline := true;
        if rule^.Remaining then parameter^.Kind := apkRemaining;
    end;
    command^.Advanced := true;
    token := HeaderToken(lexer);
    NamedAttribute := token.Kind = atCloseBracket;
end;

function ListAttribute(var arena : TAshArena; var lexer : TAshLexer; parameter : PAshParameter; name : PChar) : Boolean;
var
    token     : TAshToken;
    list      : PAshValue;
    value     : PAshValue;
    valid     : Boolean;
    aliasName : PChar;
    index     : uint32;

begin
    ListAttribute := false;
    list := NewArray(arena);
    if list = nil then exit;
    valid := true;
    token := HeaderToken(lexer);
    while (token.Kind <> atCloseParen) and valid do begin
        value := AttributeLiteral(arena, lexer, token);
        valid := value <> nil;
        if valid and SameName(name, 'Alias') then begin
            valid := value^.Kind = avText;
            if valid then valid := value^.Text^ <> #0;
            if valid then begin
                aliasName := PChar(ArenaAlloc(arena, TextLength(value^.Text) + 2));
                valid := aliasName <> nil;
                if valid then begin
                    aliasName[0] := '-';
                    index := 0;
                    while value^.Text[index] <> #0 do begin
                        aliasName[index + 1] := value^.Text[index];
                        inc(index);
                    end;
                    aliasName[index + 1] := #0;
                    ArenaFree(arena, value^.Text);
                    value^.Text := aliasName;
                end;
            end;
        end;
        if valid then valid := AppendValue(arena, list, value);
        ReleaseValue(arena, value);
        token := HeaderToken(lexer);
        if token.Kind = atCloseParen then break;
        valid := valid and (token.Kind = atComma);
        if valid then token := HeaderToken(lexer);
    end;
    if valid then begin
        token := HeaderToken(lexer);
        valid := token.Kind = atCloseBracket;
    end;
    if valid then begin
        if SameName(name, 'Alias') then begin
            valid := (parameter^.Aliases = nil) and (list^.Count > 0);
            if valid then parameter^.Aliases := RetainValue(list);
        end else begin
            if SameName(name, 'ValidateSet') then valid := list^.Count > 0
            else if SameName(name, 'ValidateNotNull') or SameName(name, 'ValidateNotNullOrEmpty') then valid := list^.Count = 0
            else if SameName(name, 'ValidateRange') or SameName(name, 'ValidateLength') or SameName(name, 'ValidateCount') then begin
                valid := list^.Count = 2;
                if valid then begin
                    if SameName(name, 'ValidateRange') then
                        valid := (ArrayItem(list, 0)^.Kind in [avInteger, avDecimal]) and (ArrayItem(list, 1)^.Kind in [avInteger, avDecimal])
                    else valid := (ArrayItem(list, 0)^.Kind = avInteger) and (ArrayItem(list, 1)^.Kind = avInteger);
                end;
                if valid then valid := CompareValues(ArrayItem(list, 0), ArrayItem(list, 1)) <= 0;
                if valid and not SameName(name, 'ValidateRange') then valid := ArrayItem(list, 0)^.Number >= 0;
            end else valid := false;
            if valid then begin
                if parameter^.Validations = nil then parameter^.Validations := NewHashtable(arena);
                valid := (parameter^.Validations <> nil) and AddProperty(arena, parameter^.Validations, name, list, true);
            end;
        end;
    end;
    ReleaseValue(arena, list);
    ListAttribute := valid;
end;

function ApplyParameterAttributes(var arena : TAshArena; command : PAshCommand; parameter : PAshParameter; source : PChar; length : uint32) : Boolean;
var
    lexer : TAshLexer;
    token : TAshToken;
    name  : PChar;
    valid : Boolean;
    builtin : TAshParameterType;

begin
    ApplyParameterAttributes := false;
    InitLexer(lexer, source, length);
    token := HeaderToken(lexer);
    while token.Kind = atOpenBracket do begin
        token := HeaderToken(lexer);
        if token.Kind <> atWord then exit;
        name := DecodeToken(arena, source, token);
        if name = nil then exit;
        token := HeaderToken(lexer);
        if token.Kind = atOpenParen then begin
            if SameName(name, 'Parameter') then valid := NamedAttribute(arena, lexer, command, parameter)
            else valid := ListAttribute(arena, lexer, parameter, name);
        end else begin
            if (parameter^.ValueType = aptNamed) and not ParseParameterType(name, builtin) then begin
                ArenaFree(arena, parameter^.NamedType);
                parameter^.NamedType := CopySpan(arena, name, TextLength(name));
                if parameter^.NamedType = nil then begin
                    ArenaFree(arena, name);
                    exit;
                end;
            end;
            if token.Kind = atOpenBracket then begin
                parameter^.IsArray := true;
                if parameter^.Kind <> apkRemaining then parameter^.Kind := apkList;
                token := HeaderToken(lexer);
                if token.Kind <> atCloseBracket then begin
                    ArenaFree(arena, name);
                    exit;
                end;
                token := HeaderToken(lexer);
            end;
            valid := token.Kind = atCloseBracket;
        end;
        ArenaFree(arena, name);
        if not valid then exit;
        token := HeaderToken(lexer);
    end;
    ApplyParameterAttributes := token.Kind = atEnd;
end;

function ParseParameterList(var arena : TAshArena; ownerModule : PAshModule; commandName, source : PChar; length : uint32) : Boolean;
var
    lexer             : TAshLexer;
    token             : TAshToken;
    name              : PChar;
    typeName          : PChar;
    defaultExpression : PChar;
    start             : uint32;
    nestedOffset      : uint32;
    nestedLength      : uint32;
    position          : sint32;
    index             : uint32;
    valid             : Boolean;
    kind              : TAshParameterKind;
    valueType         : TAshParameterType;
    attributesStart   : uint32;
    attributesLength  : uint32;
    command           : PAshCommand;

begin
    ParseParameterList := false;
    InitLexer(lexer, source, length);
    position := 0;
    command := FindModuleCommand(ownerModule, commandName);
    repeat
        token := NextToken(lexer);
    until token.Kind <> atNewLine;
    if token.Kind = atEnd then exit(true);
    while token.Kind in [atVariable, atOpenBracket] do begin
        kind := apkValue;
        valueType := aptAny;
        attributesStart := token.Offset;
        while token.Kind = atOpenBracket do begin
            token := NextToken(lexer);
            if token.Kind <> atWord then exit;
            typeName := DecodeToken(arena, source, token);
            if typeName = nil then exit;
            token := NextToken(lexer);
            if token.Kind = atOpenParen then begin
                ArenaFree(arena, typeName);
                if not ReadBlock(lexer, token, nestedOffset, nestedLength) then exit;
                token := HeaderToken(lexer);
                if token.Kind <> atCloseBracket then exit;
                token := HeaderToken(lexer);
                continue;
            end;
            if SameName(typeName, 'switch') then begin
                valid := true;
                valueType := aptBoolean;
                kind := apkSwitch;
            end else begin
                valid := ParseParameterType(typeName, valueType);
                if not valid then begin
                    valueType := aptNamed;
                    valid := true;
                end;
            end;
            ArenaFree(arena, typeName);
            if not valid then exit;
            if token.Kind = atOpenBracket then begin
                token := HeaderToken(lexer);
                if token.Kind <> atCloseBracket then exit;
                token := HeaderToken(lexer);
            end;
            if token.Kind <> atCloseBracket then exit;
            token := HeaderToken(lexer);
        end;
        if token.Kind <> atVariable then exit;
        attributesLength := token.Offset - attributesStart;
        name := DecodeToken(arena, source, token);
        if name = nil then exit;
        name[0] := '-';
        valid := name[1] <> #0;
        index := 1;
        while name[index] <> #0 do begin
            if name[index] = ':' then valid := false;
            inc(index);
        end;
        defaultExpression := nil;
        repeat
            token := NextToken(lexer);
        until token.Kind <> atNewLine;
        if valid and (token.Kind = atAssignment) then begin
            repeat
                token := NextToken(lexer);
            until token.Kind <> atNewLine;
            start := token.Offset;
            while not (token.Kind in [atEnd, atComma, atInvalid]) do begin
                if token.Kind in [atOpenParen, atOpenBrace, atOpenBracket] then
                    if not ReadBlock(lexer, token, nestedOffset, nestedLength) then begin
                        valid := false;
                        break;
                    end;
                token := NextToken(lexer);
            end;
            valid := valid and (token.Kind <> atInvalid) and (token.Offset > start);
            if valid then begin
                defaultExpression := CopySpan(arena, @source[start], token.Offset - start);
                valid := defaultExpression <> nil;
            end;
        end;
        if valid then valid := (token.Kind in [atComma, atEnd]) and AddScriptParameter(arena, ownerModule, commandName, name, defaultExpression, position, kind, valueType);
        if valid then valid := ApplyParameterAttributes(arena, command, command^.Parameters, @source[attributesStart], attributesLength);
        ArenaFree(arena, defaultExpression);
        ArenaFree(arena, name);
        if not valid then exit;
        if token.Kind = atEnd then exit(true);
        inc(position);
        repeat
            token := NextToken(lexer);
        until token.Kind <> atNewLine;
    end;
end;

function ParseCommandHeader(var arena : TAshArena; command : PAshCommand; var lexer : TAshLexer; var token : TAshToken) : Boolean;
var
    saved : TAshLexer;
    name  : TAshToken;

begin
    ParseCommandHeader := false;
    if token.Kind = atOpenBracket then begin
        saved := lexer;
        name := HeaderToken(lexer);
        if TokenName(lexer, name, 'CmdletBinding') then begin
            token := HeaderToken(lexer);
            if token.Kind <> atOpenParen then exit;
            if not NamedAttribute(arena, lexer, command, nil) then exit;
            token := HeaderToken(lexer);
        end else lexer := saved;
    end;
    ParseCommandHeader := true;
end;

function ParseNamedBlocks(command : PAshCommand) : Boolean;
var
    lexer  : TAshLexer;
    token  : TAshToken;
    kind   : uint32;
    last   : uint32;
    offset : uint32;
    length : uint32;

begin
    ParseNamedBlocks := false;
    InitLexer(lexer, @command^.Owner^.Source.Data[command^.BodyOffset], command^.BodyLength);
    repeat
        token := HeaderToken(lexer);
    until token.Kind <> atSemicolon;
    last := 0;
    while token.Kind <> atEnd do begin
        kind := 0;
        if TokenName(lexer, token, 'begin') then kind := 1
        else if TokenName(lexer, token, 'process') then kind := 2
        else if TokenName(lexer, token, 'end') then kind := 3;
        if kind = 0 then exit(not command^.NamedBlocks);
        token := HeaderToken(lexer);
        if token.Kind <> atOpenBrace then exit(not command^.NamedBlocks);
        if kind <= last then exit;
        if not ReadBlock(lexer, token, offset, length) then exit;
        command^.NamedBlocks := true;
        command^.AcceptsPipeline := true;
        case kind of
            1: begin
                command^.BeginOffset := offset;
                command^.BeginLength := length;
            end;
            2: begin
                command^.HasProcess := true;
                command^.ProcessOffset := offset;
                command^.ProcessLength := length;
            end;
            3: begin
                command^.EndOffset := offset;
                command^.EndLength := length;
            end;
        end;
        last := kind;
        repeat
            token := HeaderToken(lexer);
        until token.Kind <> atSemicolon;
    end;
    ParseNamedBlocks := true;
end;

function FinishScriptCommand(var arena : TAshArena; command : PAshCommand) : Boolean;
var
    parameter : PAshParameter;
    other     : PAshParameter;
    aliasItem : PAshValueItem;
    candidate : PAshValueItem;

begin
    if command^.Advanced then begin
        if not AddCommonParameters(arena, command) then exit(false);
        if command^.SupportsShouldProcess then
            if not AddShouldProcessParameters(arena, command) then exit(false);
        if (command^.DefaultSet <> nil) and (command^.ParameterSets = nil) then
            if not RememberSet(arena, command, command^.DefaultSet) then exit(false);
    end;
    parameter := command^.Parameters;
    while parameter <> nil do begin
        if parameter^.Aliases <> nil then begin
            aliasItem := parameter^.Aliases^.First;
            while aliasItem <> nil do begin
                other := command^.Parameters;
                while other <> nil do begin
                    if SameName(aliasItem^.Value^.Text, other^.Name) then exit(false);
                    if (other^.CommonAlias <> nil) and SameName(aliasItem^.Value^.Text, other^.CommonAlias) then exit(false);
                    if other^.Aliases <> nil then begin
                        candidate := other^.Aliases^.First;
                        while candidate <> nil do begin
                            if (candidate <> aliasItem) and SameName(candidate^.Value^.Text, aliasItem^.Value^.Text) then exit(false);
                            candidate := candidate^.Next;
                        end;
                    end;
                    other := other^.Next;
                end;
                aliasItem := aliasItem^.Next;
            end;
        end;
        parameter := parameter^.Next;
    end;
    FinishScriptCommand := ParseNamedBlocks(command);
end;

function ParseScriptCommand(var arena : TAshArena; ownerModule : PAshModule; name : PChar) : Boolean;
var
    lexer       : TAshLexer;
    token       : TAshToken;
    bodyOffset  : uint32;
    paramOffset : uint32;
    paramLength : uint32;
    parameters  : Boolean;
    command     : PAshCommand;

begin
    ParseScriptCommand := false;
    InitLexer(lexer, ownerModule^.Source.Data, ownerModule^.Source.Length);
    bodyOffset := 0;
    repeat
        token := NextToken(lexer);
    until not (token.Kind in [atNewLine, atSemicolon]);
    if not AddScriptCommand(arena, ownerModule, name, 0, ownerModule^.Source.Length) then exit;
    command := ownerModule^.Commands;
    if not ParseCommandHeader(arena, command, lexer, token) then exit;
    if command^.Advanced then bodyOffset := token.Offset;
    parameters := (token.Kind = atWord) and (token.Length = 5) and StartsWithName(@lexer.Source[token.Offset], 'param', 5);
    if parameters then begin
        repeat
            token := NextToken(lexer);
        until token.Kind <> atNewLine;
        if (token.Kind <> atOpenParen) or not ReadBlock(lexer, token, paramOffset, paramLength) then exit;
        bodyOffset := lexer.Offset;
    end;
    command^.BodyOffset := bodyOffset;
    command^.BodyLength := ownerModule^.Source.Length - bodyOffset;
    if parameters then
        if not ParseParameterList(arena, ownerModule, name, @lexer.Source[paramOffset], paramLength) then exit;
    ownerModule^.Commands^.HelpText := LeadingHelp(arena, ownerModule^.Source.Data, ownerModule^.Source.Length);
    if ownerModule^.Commands^.HelpText = nil then
        ownerModule^.Commands^.HelpText := TrailingHelp(arena, ownerModule^.Source.Data, ownerModule^.Source.Length);
    ownerModule^.Commands^.HelpOwned := ownerModule^.Commands^.HelpText <> nil;
    ParseScriptCommand := FinishScriptCommand(arena, command);
end;

function ParseModule(var arena : TAshArena; ownerModule : PAshModule) : Boolean;
var
    lexer      : TAshLexer;
    body       : TAshLexer;
    token      : TAshToken;
    name       : PChar;
    definition : TAshFunctionSpan;
    valid      : Boolean;
    start      : uint32;
    bodyStart  : uint32;
    bodyLength : uint32;
    command    : PAshCommand;

begin
    ParseModule := false;
    if ownerModule = nil then exit;
    InitLexer(lexer, ownerModule^.Source.Data, ownerModule^.Source.Length);
    while true do begin
        repeat
            token := NextToken(lexer);
        until (token.Kind <> atNewLine) and (token.Kind <> atSemicolon);
        if token.Kind = atEnd then exit(true);
        if token.Kind <> atWord then exit;
        start := token.Offset;
        name := DecodeToken(arena, lexer.Source, token);
        if name = nil then exit;
        valid := SameName(name, 'function');
        ArenaFree(arena, name);
        if not valid then exit;
        if not ReadFunctionDefinition(lexer, definition) then exit;
        bodyStart := definition.BodyOffset;
        bodyLength := definition.BodyLength;
        name := DecodeToken(arena, lexer.Source, definition.Name);
        if name = nil then exit;
        InitLexer(body, @lexer.Source[definition.BodyOffset], definition.BodyLength);
        repeat
            token := NextToken(body);
        until not (token.Kind in [atNewLine, atSemicolon]);
        valid := AddScriptCommand(arena, ownerModule, name, definition.BodyOffset, definition.BodyLength);
        command := FindModuleCommand(ownerModule, name);
        if valid then valid := ParseCommandHeader(arena, command, body, token);
        if valid and (token.Kind = atWord) and (token.Length = 5) and StartsWithName(@body.Source[token.Offset], 'param', 5) then begin
            token := NextToken(body);
            valid := not definition.HasParameters and (token.Kind = atOpenParen) and ReadBlock(body, token, definition.ParameterOffset, definition.ParameterLength);
            if valid then begin
                definition.HasParameters := true;
                inc(definition.ParameterOffset, definition.BodyOffset);
                inc(definition.BodyOffset, body.Offset);
                dec(definition.BodyLength, body.Offset);
            end;
        end else if valid and command^.Advanced then begin
            inc(definition.BodyOffset, token.Offset);
            dec(definition.BodyLength, token.Offset);
        end;
        if valid then begin
            command^.BodyOffset := definition.BodyOffset;
            command^.BodyLength := definition.BodyLength;
        end;
        if valid and definition.HasParameters then valid := ParseParameterList(arena, ownerModule, name, @lexer.Source[definition.ParameterOffset], definition.ParameterLength);
        if valid then valid := FinishScriptCommand(arena, command);
        if valid then begin
            command := FindModuleCommand(ownerModule, name);
            command^.HelpText := LeadingHelp(arena, @lexer.Source[bodyStart], bodyLength);
            if command^.HelpText = nil then command^.HelpText := TrailingHelp(arena, @lexer.Source[bodyStart], bodyLength);
            if command^.HelpText = nil then command^.HelpText := TrailingHelp(arena, lexer.Source, start);
            command^.HelpOwned := command^.HelpText <> nil;
        end;
        ArenaFree(arena, name);
        if not valid then exit;
    end;
end;

end.
