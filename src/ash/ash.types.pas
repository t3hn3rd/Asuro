unit ash.types;

interface

uses
    ash.memory,
    ash.values,
    ash.lexer,
    ash.modules;

type
    PAshTypeField = ^TAshTypeField;
    TAshTypeField = record
        Next        : PAshTypeField;
        Name        : PChar;
        TypeName    : PChar;
        Initializer : PChar;
        IsArray     : Boolean;
        IsStatic    : Boolean;
        Hidden      : Boolean;
    end;
    PAshTypeMethod = ^TAshTypeMethod;
    TAshTypeMethod = record
        Next              : PAshTypeMethod;
        Name              : PChar;
        ReturnType        : PChar;
        ReturnArray       : Boolean;
        Parameters        : PAshTypeField;
        Count             : uint32;
        Body              : PChar;
        BaseCall          : PChar;
        IsStatic          : Boolean;
        Hidden            : Boolean;
        ConstructorMethod : Boolean;
    end;
    PAshTypeDefinition = ^TAshTypeDefinition;
    TAshTypeDefinition = record
        Next         : PAshTypeDefinition;
        Tag          : TAshTypeTag;
        BaseName     : PChar;
        BaseType     : PAshTypeDefinition;
        Owner        : PAshModule;
        OwnerGroup   : uint32;
        Active       : Boolean;
        InitState    : uint8;
        Fields       : PAshTypeField;
        Methods      : PAshTypeMethod;
        EnumValues   : PAshValue;
        StaticValues : PAshValue;
    end;

function ParseTypeDeclaration(var arena : TAshArena; var lexer : TAshLexer; isEnum : Boolean; var definition : PAshTypeDefinition) : Boolean;
function FindType(types : PAshTypeDefinition; name : PChar) : PAshTypeDefinition;
function FindTypeField(definition : PAshTypeDefinition; name : PChar; isStatic : Boolean; var declaringType : PAshTypeDefinition) : PAshTypeField;
function NewEnumValue(var arena : TAshArena; definition : PAshTypeDefinition; number : sint64) : PAshValue;
function IsTypeInstance(value : PAshValue; definition : PAshTypeDefinition) : Boolean;
procedure DeactivateModuleTypes(types : PAshTypeDefinition; owner : PAshModule);
procedure FreeTypeDefinition(var arena : TAshArena; definition : PAshTypeDefinition);
procedure FreeTypes(var arena : TAshArena; var types : PAshTypeDefinition);

implementation

uses
    ash.parser,
    ash.strings;

function MemberToken(var lexer : TAshLexer) : TAshToken;
begin
    repeat
        MemberToken := NextToken(lexer);
    until not (MemberToken.Kind in [atNewLine, atSemicolon]);
end;

function NamedToken(var lexer : TAshLexer; token : TAshToken; name : PChar) : Boolean;
begin
    NamedToken := (token.Kind = atWord) and (token.Length = TextLength(name)) and StartsWithName(@lexer.Source[token.Offset], name, token.Length);
end;

function Identifier(name : PChar) : Boolean;
begin
    if (name = nil) or not (name^ in ['a'..'z', 'A'..'Z', '_']) then exit(false);
    while name^ in ['a'..'z', 'A'..'Z', '0'..'9', '_'] do inc(name);
    Identifier := name^ = #0;
end;

function ReadTypeName(var arena : TAshArena; var lexer : TAshLexer; var name : PChar; var isArray : Boolean) : Boolean;
var
    token : TAshToken;

begin
    name := nil;
    isArray := false;
    token := NextToken(lexer);
    if token.Kind <> atWord then exit(false);
    name := DecodeToken(arena, lexer.Source, token);
    if name = nil then exit(false);
    token := NextToken(lexer);
    if token.Kind = atOpenBracket then begin
        isArray := true;
        token := NextToken(lexer);
        if token.Kind <> atCloseBracket then exit(false);
        token := NextToken(lexer);
    end;
    ReadTypeName := token.Kind = atCloseBracket;
end;

procedure FreeFields(var arena : TAshArena; var fields : PAshTypeField);
var
    field : PAshTypeField;

begin
    while fields <> nil do begin
        field := fields;
        fields := field^.Next;
        ArenaFree(arena, field^.Name);
        ArenaFree(arena, field^.TypeName);
        ArenaFree(arena, field^.Initializer);
        ArenaFree(arena, field);
    end;
end;

function AppendField(var arena : TAshArena; var fields : PAshTypeField) : PAshTypeField;
var
    field : PAshTypeField;
    tail  : PAshTypeField;

begin
    field := PAshTypeField(ArenaAlloc(arena, SizeOf(TAshTypeField)));
    if field = nil then exit(nil);
    field^.Next := nil;
    field^.Name := nil;
    field^.TypeName := nil;
    field^.Initializer := nil;
    field^.IsArray := false;
    field^.IsStatic := false;
    field^.Hidden := false;
    if fields = nil then fields := field else begin
        tail := fields;
        while tail^.Next <> nil do tail := tail^.Next;
        tail^.Next := field;
    end;
    AppendField := field;
end;

function ReadMethodParameters(var arena : TAshArena; var lexer : TAshLexer; opening : TAshToken; method : PAshTypeMethod) : Boolean;
var
    span   : TAshLexer;
    offset : uint32;
    length : uint32;
    token  : TAshToken;
    field  : PAshTypeField;
    prior  : PAshTypeField;

begin
    if not ReadBlock(lexer, opening, offset, length) then exit(false);
    InitLexer(span, @lexer.Source[offset], length);
    token := MemberToken(span);
    if token.Kind = atEnd then exit(true);
    repeat
        if method^.Count >= 16 then exit(false);
        field := AppendField(arena, method^.Parameters);
        if field = nil then exit(false);
        if token.Kind = atOpenBracket then begin
            if not ReadTypeName(arena, span, field^.TypeName, field^.IsArray) then exit(false);
            token := NextToken(span);
        end else field^.TypeName := CopySpan(arena, 'object', 6);
        if (field^.TypeName = nil) or (token.Kind <> atVariable) then exit(false);
        field^.Name := DecodeToken(arena, span.Source, token);
        if (field^.Name = nil) or not Identifier(@field^.Name[1]) then exit(false);
        prior := method^.Parameters;
        while prior <> field do begin
            if SameName(prior^.Name, field^.Name) then exit(false);
            prior := prior^.Next;
        end;
        inc(method^.Count);
        repeat
            token := NextToken(span);
        until token.Kind <> atNewLine;
        if token.Kind = atEnd then exit(true);
        if token.Kind <> atComma then exit(false);
        token := MemberToken(span);
    until false;
end;

function ReadInitializer(var arena : TAshArena; var lexer : TAshLexer; var expression : PChar) : Boolean;
var
    token  : TAshToken;
    start  : uint32;
    offset : uint32;
    length : uint32;

begin
    repeat
        token := NextToken(lexer);
    until token.Kind <> atNewLine;
    start := token.Offset;
    while not (token.Kind in [atEnd, atNewLine, atSemicolon, atInvalid]) do begin
        if token.Kind in [atOpenParen, atOpenBrace, atOpenBracket] then
            if not ReadBlock(lexer, token, offset, length) then exit(false);
        token := NextToken(lexer);
    end;
    if (token.Kind = atInvalid) or (token.Offset = start) then exit(false);
    expression := CopySpan(arena, @lexer.Source[start], token.Offset - start);
    ReadInitializer := expression <> nil;
end;

function ReadClassMembers(var arena : TAshArena; var lexer : TAshLexer; definition : PAshTypeDefinition) : Boolean;
var
    token      : TAshToken;
    field      : PAshTypeField;
    prior      : PAshTypeField;
    method     : PAshTypeMethod;
    previous   : PAshTypeMethod;
    firstParam : PAshTypeField;
    otherParam : PAshTypeField;
    typeName   : PChar;
    isArray    : Boolean;
    isStatic   : Boolean;
    hidden     : Boolean;
    offset     : uint32;
    length     : uint32;
    start      : uint32;
    identical  : Boolean;

begin
    repeat
        token := MemberToken(lexer);
        if token.Kind = atEnd then exit(true);
        isStatic := false;
        hidden := false;
        while NamedToken(lexer, token, 'static') or NamedToken(lexer, token, 'hidden') do begin
            if NamedToken(lexer, token, 'static') then isStatic := true else hidden := true;
            token := NextToken(lexer);
        end;
        typeName := nil;
        isArray := false;
        if token.Kind = atOpenBracket then begin
            if not ReadTypeName(arena, lexer, typeName, isArray) then begin
                ArenaFree(arena, typeName);
                exit(false);
            end;
            token := NextToken(lexer);
        end;
        if token.Kind = atVariable then begin
            field := AppendField(arena, definition^.Fields);
            if field = nil then begin
                ArenaFree(arena, typeName);
                exit(false);
            end;
            field^.TypeName := typeName;
            if typeName = nil then exit(false);
            field^.Name := CopySpan(arena, @lexer.Source[token.Offset + 1], token.Length - 1);
            if not Identifier(field^.Name) then exit(false);
            field^.IsStatic := isStatic;
            field^.IsArray := isArray;
            field^.Hidden := hidden;
            prior := definition^.Fields;
            while prior <> field do begin
                if SameName(prior^.Name, field^.Name) and (prior^.IsStatic = isStatic) then exit(false);
                prior := prior^.Next;
            end;
            token := NextToken(lexer);
            if token.Kind = atAssignment then begin
                if not ReadInitializer(arena, lexer, field^.Initializer) then exit(false);
            end else if not (token.Kind in [atNewLine, atSemicolon, atEnd]) then exit(false);
        end else if token.Kind = atWord then begin
            method := PAshTypeMethod(ArenaAlloc(arena, SizeOf(TAshTypeMethod)));
            if method = nil then begin
                ArenaFree(arena, typeName);
                exit(false);
            end;
            method^.Next := definition^.Methods;
            definition^.Methods := method;
            method^.Name := DecodeToken(arena, lexer.Source, token);
            method^.ReturnType := typeName;
            method^.ReturnArray := isArray;
            method^.Parameters := nil;
            method^.Count := 0;
            method^.Body := nil;
            method^.BaseCall := nil;
            method^.IsStatic := isStatic;
            method^.Hidden := hidden;
            method^.ConstructorMethod := SameName(method^.Name, definition^.Tag.Name);
            if not Identifier(method^.Name) then exit(false);
            if method^.ConstructorMethod and (typeName <> nil) then exit(false);
            if not method^.ConstructorMethod and (typeName = nil) then begin
                method^.ReturnType := CopySpan(arena, 'void', 4);
                if method^.ReturnType = nil then exit(false);
            end;
            token := NextToken(lexer);
            if (token.Kind <> atOpenParen) or not ReadMethodParameters(arena, lexer, token, method) then exit(false);
            if method^.ConstructorMethod and isStatic and (method^.Count <> 0) then exit(false);
            token := MemberToken(lexer);
            if NamedToken(lexer, token, ':') or NamedToken(lexer, token, ':base') then begin
                if not method^.ConstructorMethod or isStatic then exit(false);
                if NamedToken(lexer, token, ':') then begin
                    token := NextToken(lexer);
                    if not NamedToken(lexer, token, 'base') then exit(false);
                end;
                token := NextToken(lexer);
                start := token.Offset;
                if (token.Kind <> atOpenParen) or not ReadBlock(lexer, token, offset, length) then exit(false);
                method^.BaseCall := CopySpan(arena, @lexer.Source[start], lexer.Offset - start);
                if method^.BaseCall = nil then exit(false);
                token := MemberToken(lexer);
            end;
            if (token.Kind <> atOpenBrace) or not ReadBlock(lexer, token, offset, length) then exit(false);
            method^.Body := CopySpan(arena, @lexer.Source[offset], length);
            if method^.Body = nil then exit(false);
            previous := method^.Next;
            while previous <> nil do begin
                if SameName(previous^.Name, method^.Name) and (previous^.IsStatic = isStatic) and (previous^.Count = method^.Count) then begin
                    firstParam := method^.Parameters;
                    otherParam := previous^.Parameters;
                    identical := true;
                    while (firstParam <> nil) and identical do begin
                        identical := SameName(firstParam^.TypeName, otherParam^.TypeName) and (firstParam^.IsArray = otherParam^.IsArray);
                        firstParam := firstParam^.Next;
                        otherParam := otherParam^.Next;
                    end;
                    if identical then exit(false);
                end;
                previous := previous^.Next;
            end;
        end else begin
            ArenaFree(arena, typeName);
            exit(false);
        end;
    until false;
end;

function ParseEnumInteger(text : PChar; var number : sint64) : Boolean;
var
    bits  : uint64;
    digit : uint32;

begin
    if ParseInteger(text, number) then exit(true);
    if (text = nil) or not StartsWithName(text, '0x', 2) then exit(false);
    inc(text, 2);
    if text^ = #0 then exit(false);
    bits := 0;
    while text^ <> #0 do begin
        if text^ in ['0'..'9'] then digit := Ord(text^) - Ord('0')
        else if text^ in ['a'..'f'] then digit := Ord(text^) - Ord('a') + 10
        else if text^ in ['A'..'F'] then digit := Ord(text^) - Ord('A') + 10
        else exit(false);
        if bits > (High(uint32) - digit) div 16 then exit(false);
        bits := bits * 16 + digit;
        inc(text);
    end;
    number := sint32(uint32(bits));
    ParseEnumInteger := true;
end;

function ReadEnumMembers(var arena : TAshArena; var lexer : TAshLexer; definition : PAshTypeDefinition) : Boolean;
var
    token   : TAshToken;
    name    : PChar;
    text    : PChar;
    number  : sint64;
    value   : PAshValue;
    valid   : Boolean;

begin
    definition^.EnumValues := NewHashtable(arena);
    if definition^.EnumValues = nil then exit(false);
    number := 0;
    repeat
        token := MemberToken(lexer);
        if token.Kind = atEnd then exit(definition^.EnumValues^.PropertyCount <> 0);
        if token.Kind <> atWord then exit(false);
        name := DecodeToken(arena, lexer.Source, token);
        valid := Identifier(name);
        token := NextToken(lexer);
        if valid and (token.Kind = atAssignment) then begin
            token := NextToken(lexer);
            text := DecodeToken(arena, lexer.Source, token);
            valid := (token.Kind = atWord) and ParseEnumInteger(text, number);
            ArenaFree(arena, text);
            token := NextToken(lexer);
        end;
        valid := valid and (token.Kind in [atEnd, atNewLine, atSemicolon]) and IntegerFits(number, aikInt32);
        value := nil;
        if valid then value := NewTypedInteger(arena, number, aikInt32);
        valid := (value <> nil) and AddProperty(arena, definition^.EnumValues, name, value, true);
        ReleaseValue(arena, value);
        ArenaFree(arena, name);
        if not valid then exit(false);
        inc(number);
    until false;
end;

function ParseTypeDeclaration(var arena : TAshArena; var lexer : TAshLexer; isEnum : Boolean; var definition : PAshTypeDefinition) : Boolean;
var
    token  : TAshToken;
    span   : TAshLexer;
    offset : uint32;
    length : uint32;
    colon  : uint32;
    hasBase : Boolean;

begin
    definition := PAshTypeDefinition(ArenaAlloc(arena, SizeOf(TAshTypeDefinition)));
    if definition = nil then exit(false);
    definition^.Next := nil;
    definition^.Tag.Name := nil;
    definition^.Tag.Definition := definition;
    definition^.Tag.Base := nil;
    definition^.Tag.IsEnum := isEnum;
    definition^.BaseName := nil;
    definition^.BaseType := nil;
    definition^.Owner := nil;
    definition^.OwnerGroup := 0;
    definition^.Active := false;
    definition^.InitState := 0;
    definition^.Fields := nil;
    definition^.Methods := nil;
    definition^.EnumValues := nil;
    definition^.StaticValues := nil;
    token := NextToken(lexer);
    if token.Kind <> atWord then exit(false);
    definition^.Tag.Name := DecodeToken(arena, lexer.Source, token);
    if definition^.Tag.Name = nil then exit(false);
    colon := 0;
    while not (definition^.Tag.Name[colon] in [#0, ':']) do inc(colon);
    hasBase := definition^.Tag.Name[colon] = ':';
    if hasBase then begin
        if isEnum then exit(false);
        definition^.Tag.Name[colon] := #0;
        if definition^.Tag.Name[colon + 1] <> #0 then definition^.BaseName := CopySpan(arena, @definition^.Tag.Name[colon + 1], TextLength(@definition^.Tag.Name[colon + 1]));
    end;
    if not Identifier(definition^.Tag.Name) then exit(false);
    token := MemberToken(lexer);
    if not isEnum and not hasBase and (token.Kind = atWord) and (lexer.Source[token.Offset] = ':') then begin
        hasBase := true;
        if token.Length > 1 then begin
            definition^.BaseName := CopySpan(arena, @lexer.Source[token.Offset + 1], token.Length - 1);
            token := MemberToken(lexer);
        end else token := NextToken(lexer);
    end;
    if hasBase then begin
        if definition^.BaseName = nil then begin
            if token.Kind <> atWord then exit(false);
            definition^.BaseName := DecodeToken(arena, lexer.Source, token);
            token := MemberToken(lexer);
        end;
        if not Identifier(definition^.BaseName) then exit(false);
    end;
    if (token.Kind <> atOpenBrace) or not ReadBlock(lexer, token, offset, length) then exit(false);
    InitLexer(span, @lexer.Source[offset], length);
    if isEnum then ParseTypeDeclaration := ReadEnumMembers(arena, span, definition)
    else ParseTypeDeclaration := ReadClassMembers(arena, span, definition);
end;

function FindType(types : PAshTypeDefinition; name : PChar) : PAshTypeDefinition;
begin
    while types <> nil do begin
        if types^.Active and SameName(types^.Tag.Name, name) then exit(types);
        types := types^.Next;
    end;
    FindType := nil;
end;

function FindTypeField(definition : PAshTypeDefinition; name : PChar; isStatic : Boolean; var declaringType : PAshTypeDefinition) : PAshTypeField;
var
    field : PAshTypeField;

begin
    declaringType := nil;
    while definition <> nil do begin
        field := definition^.Fields;
        while field <> nil do begin
            if (field^.IsStatic = isStatic) and SameName(field^.Name, name) then begin
                declaringType := definition;
                exit(field);
            end;
            field := field^.Next;
        end;
        definition := definition^.BaseType;
    end;
    FindTypeField := nil;
end;

function NewEnumValue(var arena : TAshArena; definition : PAshTypeDefinition; number : sint64) : PAshValue;
var
    member : PAshProperty;

begin
    NewEnumValue := NewTypedInteger(arena, number, aikInt32);
    if NewEnumValue = nil then exit;
    NewEnumValue^.TypeTag := @definition^.Tag;
    member := definition^.EnumValues^.Properties;
    while member <> nil do begin
        if member^.Value^.Number = number then begin
            NewEnumValue^.EnumLabel := member^.Name;
            break;
        end;
        member := member^.Next;
    end;
end;

function IsTypeInstance(value : PAshValue; definition : PAshTypeDefinition) : Boolean;
var
    tag : PAshTypeTag;

begin
    if (value = nil) or (definition = nil) then exit(false);
    tag := value^.TypeTag;
    while tag <> nil do begin
        if tag = @definition^.Tag then exit(true);
        tag := tag^.Base;
    end;
    IsTypeInstance := false;
end;

procedure DeactivateModuleTypes(types : PAshTypeDefinition; owner : PAshModule);
begin
    while types <> nil do begin
        if types^.Owner = owner then begin
            types^.Active := false;
            types^.Owner := nil;
        end;
        types := types^.Next;
    end;
end;

procedure FreeTypeDefinition(var arena : TAshArena; definition : PAshTypeDefinition);
var
    method : PAshTypeMethod;

begin
    if definition = nil then exit;
    ReleaseValue(arena, definition^.StaticValues);
    ReleaseValue(arena, definition^.EnumValues);
    FreeFields(arena, definition^.Fields);
    while definition^.Methods <> nil do begin
        method := definition^.Methods;
        definition^.Methods := method^.Next;
        FreeFields(arena, method^.Parameters);
        ArenaFree(arena, method^.Name);
        ArenaFree(arena, method^.ReturnType);
        ArenaFree(arena, method^.Body);
        ArenaFree(arena, method^.BaseCall);
        ArenaFree(arena, method);
    end;
    ArenaFree(arena, definition^.Tag.Name);
    ArenaFree(arena, definition^.BaseName);
    ArenaFree(arena, definition);
end;

procedure FreeTypes(var arena : TAshArena; var types : PAshTypeDefinition);
var
    definition : PAshTypeDefinition;

begin
    while types <> nil do begin
        definition := types;
        types := definition^.Next;
        FreeTypeDefinition(arena, definition);
    end;
end;

end.
