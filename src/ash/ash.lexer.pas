unit ash.lexer;

interface

type
    TAshTokenKind = (
        atEnd,
        atInvalid,
        atWord,
        atSingleQuoted,
        atDoubleQuoted,
        atVariable,
        atDollar,
        atNewLine,
        atSemicolon,
        atComma,
        atAssignment,
        atPipe,
        atCall,
        atOpenParen,
        atCloseParen,
        atOpenBrace,
        atCloseBrace,
        atOpenBracket,
        atCloseBracket,
        atRedirect,
        atAppend,
        atErrorRedirect,
        atErrorAppend,
        atMergeError,
        atInputRedirect
    );

    TAshToken = record
        Kind   : TAshTokenKind;
        Offset : uint32;
        Length : uint32;
    end;

    TAshLexer = record
        Source : PChar;
        Length : uint32;
        Offset : uint32;
    end;

procedure InitLexer(var lexer : TAshLexer; source : PChar; length : uint32);
function NextToken(var lexer : TAshLexer) : TAshToken;
function NextExpressionToken(var lexer : TAshLexer; expectingOperand : Boolean) : TAshToken;

implementation

procedure InitLexer(var lexer : TAshLexer; source : PChar; length : uint32);
begin
    lexer.Source := source;
    lexer.Length := length;
    lexer.Offset := 0;
    if source = nil then lexer.Length := 0;
end;

function Peek(var lexer : TAshLexer; distance : uint32) : Char;
begin
    Peek := #0;
    if lexer.Offset >= lexer.Length then exit;
    if distance >= lexer.Length - lexer.Offset then exit;
    Peek := lexer.Source[lexer.Offset + distance];
end;

function SkipTrivia(var lexer : TAshLexer; var invalidOffset : uint32) : Boolean;
begin
    SkipTrivia := true;
    while lexer.Offset < lexer.Length do begin
        if Peek(lexer, 0) in [' ', #9] then inc(lexer.Offset)
        else if Peek(lexer, 0) = '#' then begin
            while (lexer.Offset < lexer.Length) and not (Peek(lexer, 0) in [#10, #13]) do inc(lexer.Offset);
        end else if (Peek(lexer, 0) = '<') and (Peek(lexer, 1) = '#') then begin
            invalidOffset := lexer.Offset;
            inc(lexer.Offset, 2);
            while (lexer.Offset < lexer.Length) and not ((Peek(lexer, 0) = '#') and (Peek(lexer, 1) = '>')) do inc(lexer.Offset);
            if lexer.Offset = lexer.Length then exit(false);
            inc(lexer.Offset, 2);
        end else exit;
    end;
end;

function IsVariableChar(value : Char) : Boolean;
begin
    IsVariableChar := value in ['a'..'z', 'A'..'Z', '0'..'9', '_', ':', '?'];
end;

function IsDelimiter(value : Char) : Boolean;
begin
    IsDelimiter := value in [#0, #9, #10, #13, ' ', ';', ',', '=', '|', '&', '(', ')', '{', '}', '[', ']', '>', '<', '''', '"'];
end;

function ScanQuoted(var lexer : TAshLexer; quote : Char) : TAshTokenKind;
begin
    inc(lexer.Offset);
    while lexer.Offset < lexer.Length do begin
        if (quote = '"') and (Peek(lexer, 0) = '`') then begin
            inc(lexer.Offset);
            if lexer.Offset < lexer.Length then inc(lexer.Offset);
        end else if Peek(lexer, 0) = quote then begin
            inc(lexer.Offset);
            if (lexer.Offset < lexer.Length) and (Peek(lexer, 0) = quote) then inc(lexer.Offset)
            else begin
                if quote = '''' then exit(atSingleQuoted);
                exit(atDoubleQuoted);
            end;
        end else if Peek(lexer, 0) = #0 then begin
            inc(lexer.Offset);
            exit(atInvalid);
        end else inc(lexer.Offset);
    end;
    ScanQuoted := atInvalid;
end;

function ScanWord(var lexer : TAshLexer) : TAshTokenKind;
begin
    while lexer.Offset < lexer.Length do begin
        if IsDelimiter(Peek(lexer, 0)) then break;
        if Peek(lexer, 0) = '`' then begin
            inc(lexer.Offset);
            if lexer.Offset = lexer.Length then exit(atInvalid);
            if Peek(lexer, 0) = #0 then begin
                inc(lexer.Offset);
                exit(atInvalid);
            end;
        end;
        inc(lexer.Offset);
    end;
    ScanWord := atWord;
end;

function ScanRedirect(var lexer : TAshLexer; errorStream : Boolean) : TAshTokenKind;
begin
    inc(lexer.Offset);
    if Peek(lexer, 0) = '>' then begin
        inc(lexer.Offset);
        if errorStream then exit(atErrorAppend);
        exit(atAppend);
    end;
    if errorStream then begin
        if (Peek(lexer, 0) = '&') and (Peek(lexer, 1) = '1') then begin
            inc(lexer.Offset, 2);
            exit(atMergeError);
        end;
        exit(atErrorRedirect);
    end;
    ScanRedirect := atRedirect;
end;

function NextToken(var lexer : TAshLexer) : TAshToken;
var
    token : TAshToken;
    value : Char;

begin
    token.Offset := lexer.Offset;
    if not SkipTrivia(lexer, token.Offset) then begin
        token.Kind := atInvalid;
        token.Length := lexer.Offset - token.Offset;
        exit(token);
    end;
    token.Offset := lexer.Offset;
    token.Length := 0;
    token.Kind := atEnd;
    if lexer.Offset >= lexer.Length then exit(token);
    value := Peek(lexer, 0);
    case value of
        #0: begin
            inc(lexer.Offset);
            token.Kind := atInvalid;
        end;
        #10, #13: begin
            inc(lexer.Offset);
            if (value = #13) and (Peek(lexer, 0) = #10) then inc(lexer.Offset);
            token.Kind := atNewLine;
        end;
        '''', '"': token.Kind := ScanQuoted(lexer, value);
        '$': begin
            inc(lexer.Offset);
            token.Kind := atDollar;
            while (lexer.Offset < lexer.Length) and IsVariableChar(Peek(lexer, 0)) do begin
                inc(lexer.Offset);
                token.Kind := atVariable;
            end;
        end;
        '1', '2': begin
            if Peek(lexer, 1) = '>' then begin
                inc(lexer.Offset);
                token.Kind := ScanRedirect(lexer, value = '2');
            end else token.Kind := ScanWord(lexer);
        end;
        '>': token.Kind := ScanRedirect(lexer, false);
        '<': begin
            inc(lexer.Offset);
            token.Kind := atInputRedirect;
        end;
        ';', ',', '=', '|', '&', '(', ')', '{', '}', '[', ']': begin
            inc(lexer.Offset);
            case value of
                ';': token.Kind := atSemicolon;
                ',': token.Kind := atComma;
                '=': token.Kind := atAssignment;
                '|': token.Kind := atPipe;
                '&': token.Kind := atCall;
                '(': token.Kind := atOpenParen;
                ')': token.Kind := atCloseParen;
                '{': token.Kind := atOpenBrace;
                '}': token.Kind := atCloseBrace;
                '[': token.Kind := atOpenBracket;
                ']': token.Kind := atCloseBracket;
            end;
        end;
        else token.Kind := ScanWord(lexer);
    end;
    token.Length := lexer.Offset - token.Offset;
    NextToken := token;
end;

function NextExpressionToken(var lexer : TAshLexer; expectingOperand : Boolean) : TAshToken;
var
    token      : TAshToken;
    index      : uint32;
    finish     : uint32;
    digits     : uint32;
    exponent   : uint32;
    first      : char;

begin
    token := NextToken(lexer);
    NextExpressionToken := token;
    if (token.Kind <> atWord) or (token.Length = 0) then exit;
    index := token.Offset;
    finish := token.Offset + token.Length;
    first := lexer.Source[index];
    if not expectingOperand then begin
        if (first in ['+', '*', '/', '%']) or
            ((first = '-') and ((token.Length = 1) or not (lexer.Source[index + 1] in ['a'..'z', 'A'..'Z']))) then begin
            token.Length := 1;
            lexer.Offset := index + 1;
        end else if (first = '.') and (token.Length >= 2) and (lexer.Source[index + 1] = '.') then begin
            token.Length := 2;
            lexer.Offset := index + 2;
        end;
        exit(token);
    end;
    if first in ['+', '-'] then inc(index);
    digits := 0;
    while (index < finish) and (lexer.Source[index] in ['0'..'9']) do begin
        inc(index);
        inc(digits);
    end;
    if (index < finish) and (lexer.Source[index] = '.') and
        ((index + 1 = finish) or not (lexer.Source[index + 1] in ['.', 'a'..'d', 'f'..'z', 'A'..'D', 'F'..'Z', '_'])) then begin
        inc(index);
        while (index < finish) and (lexer.Source[index] in ['0'..'9']) do begin
            inc(index);
            inc(digits);
        end;
    end;
    if digits = 0 then begin
        if (first in ['+', '-']) and ((token.Length = 1) or (lexer.Source[token.Offset + 1] in ['$', '+', '-'])) then begin
            token.Length := 1;
            lexer.Offset := token.Offset + 1;
        end;
        exit(token);
    end;
    if (index < finish) and (lexer.Source[index] in ['e', 'E']) then begin
        inc(index);
        if (index < finish) and (lexer.Source[index] in ['+', '-']) then inc(index);
        exponent := index;
        while (index < finish) and (lexer.Source[index] in ['0'..'9']) do inc(index);
        if index = exponent then exit;
    end;
    if (index < finish) and (lexer.Source[index] in ['+', '-', '*', '/', '%', '.']) then begin
        token.Length := index - token.Offset;
        lexer.Offset := index;
    end;
    NextExpressionToken := token;
end;

end.
