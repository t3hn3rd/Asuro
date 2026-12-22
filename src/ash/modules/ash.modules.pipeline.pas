unit ash.modules.pipeline;

interface

uses
    ash.memory,
    ash.modules,
    ash.runtime,
    ash.values;

function RegisterPipelineCommands(var arena : TAshArena; ownerModule : PAshModule) : Boolean;
function PipelineInputValues(var session : TAshSession; arguments : PAshArgument; parameterName : PChar; var values : PAshValue) : Boolean;
function ArgumentValue(var arena : TAshArena; argument : PAshArgument) : PAshValue;
function PipelineValues(var session : TAshSession; arguments : PAshArgument; var values : PAshValue) : Boolean;

implementation

uses
    ash.strings,
    ash.decimal,
    ash.regex,
    ash.format,
    ash.types;

function ArgumentValue(var arena : TAshArena; argument : PAshArgument) : PAshValue;
begin
    if argument = nil then exit(nil);
    if argument^.IsExpression or argument^.IsVariable or (argument^.Resolved <> nil) then exit(RetainValue(argument^.Resolved));
    ArgumentValue := NewText(arena, argument^.Value);
end;

function PipelineInputValues(var session : TAshSession; arguments : PAshArgument; parameterName : PChar; var values : PAshValue) : Boolean;
var
    argument : PAshArgument;
    value    : PAshValue;

begin
    values := nil;
    argument := BoundArgument(arguments, parameterName);
    if session.PipelineInput <> nil then begin
        if argument <> nil then begin
            WriteError(session, 'Ash: specify InputObject or pipeline input.');
            exit(false);
        end;
        values := RetainValue(session.PipelineInput);
        exit(true);
    end;
    values := NewArray(session.Arena^);
    if values = nil then exit(false);
    if argument = nil then exit(true);
    value := ArgumentValue(session.Arena^, argument);
    PipelineInputValues := ((value <> nil) or argument^.IsVariable or argument^.IsExpression) and AppendValue(session.Arena^, values, value);
    ReleaseValue(session.Arena^, value);
    if not PipelineInputValues then begin
        ReleaseValue(session.Arena^, values);
        values := nil;
    end;
end;

function PipelineValues(var session : TAshSession; arguments : PAshArgument; var values : PAshValue) : Boolean;
begin
    PipelineValues := PipelineInputValues(session, arguments, '-InputObject', values);
end;

function ExecuteBlock(var session : TAshSession; block : PAshArgument; value : PAshValue) : Boolean;
var
    previous : PAshValue;

begin
    previous := session.CurrentObject;
    session.CurrentObject := value;
    ExecuteBlock := ExecuteSource(session, block^.Value, TextLength(block^.Value));
    if session.Flow = afReturn then session.Flow := afNone;
    session.CurrentObject := previous;
end;

function CompareProperty(var session : TAshSession; arguments, propertyName : PAshArgument; item, expected : PAshValue; var regex : TAshRegex; useRegex, negateRegex : Boolean; var budget : uint32; var matches : Boolean) : Boolean;
var
    actual  : PAshValue;
    order   : sint32;
    left    : array[0..20] of char;
    right   : array[0..20] of char;
    matched : TAshRegexMatch;
    status  : TAshRegexResult;

begin
    CompareProperty := SelectProperty(session, item, propertyName^.Value, actual);
    if not CompareProperty then exit;
    if useRegex then begin
        status := FindRegexMatch(session.Arena^, regex, ValueText(actual, @left[0]), 0, matched, budget);
        ReleaseValue(session.Arena^, actual);
        if status = arrLimit then begin
            WriteError(session, 'Where-Object: regular expression exceeded its matching limits.');
            exit(false);
        end;
        matches := (status = arrMatch) <> negateRegex;
        exit(true);
    end;
    order := CompareValues(actual, expected);
    if BoundArgument(arguments, '-Not') <> nil then matches := not ValueTruthy(actual)
    else if BoundArgument(arguments, '-NE') <> nil then matches := not ValuesEqual(actual, expected)
    else if BoundArgument(arguments, '-GT') <> nil then matches := order > 0
    else if BoundArgument(arguments, '-GE') <> nil then matches := order >= 0
    else if BoundArgument(arguments, '-LT') <> nil then matches := order < 0
    else if BoundArgument(arguments, '-LE') <> nil then matches := order <= 0
    else if BoundArgument(arguments, '-Like') <> nil then matches := MatchWildcard(ValueText(actual, @left[0]), ValueText(expected, @right[0]))
    else if BoundArgument(arguments, '-NotLike') <> nil then matches := not MatchWildcard(ValueText(actual, @left[0]), ValueText(expected, @right[0]))
    else if (BoundArgument(arguments, '-EQ') <> nil) or (BoundArgument(arguments, '-Value') <> nil) then matches := ValuesEqual(actual, expected)
    else matches := ValueTruthy(actual);
    ReleaseValue(session.Arena^, actual);
end;

function CmdWhereObject(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session          : PAshSession;
    block            : PAshArgument;
    propertyName     : PAshArgument;
    expectedArgument : PAshArgument;
    argument         : PAshArgument;
    operators        : uint32;
    expected         : PAshValue;
    values           : PAshValue;
    item             : PAshValueItem;
    previous         : PAshValue;
    filtered         : PAshValue;
    capture          : Boolean;
    success          : Boolean;
    matches          : Boolean;
    regex            : TAshRegex;
    useRegex         : Boolean;
    negateRegex      : Boolean;
    sensitiveRegex   : Boolean;
    budget           : uint32;
    digits           : array[0..20] of char;

begin
    session := PAshSession(context);
    block := BoundArgument(arguments, '-FilterScript');
    propertyName := BoundArgument(arguments, '-Property');
    expectedArgument := BoundArgument(arguments, '-Value');
    operators := 0;
    argument := arguments;
    while argument <> nil do begin
        if argument^.NamedToken and (argument^.Binding <> nil) and (argument^.Binding^.Kind = apkSwitch) and
            (argument^.Binding^.CommonAlias = nil) then inc(operators);
        argument := argument^.Next;
    end;
    if ((block = nil) = (propertyName = nil)) or ((block <> nil) and not block^.IsScriptBlock) then begin
        WriteError(session^, 'Where-Object: specify a filter script block or a property.');
        exit(false);
    end;
    if (operators > 1) or ((block <> nil) and ((operators <> 0) or (expectedArgument <> nil))) or
        ((BoundArgument(arguments, '-Not') <> nil) and (expectedArgument <> nil)) then begin
        WriteError(session^, 'Where-Object: conflicting filter parameters.');
        exit(false);
    end;
    if not PipelineValues(session^, arguments, values) then exit(false);
    expected := nil;
    if expectedArgument <> nil then begin
        if expectedArgument^.IsVariable or expectedArgument^.IsExpression or (expectedArgument^.Resolved <> nil) then expected := RetainValue(expectedArgument^.Resolved)
        else expected := NewText(session^.Arena^, expectedArgument^.Value);
        if (expected = nil) and not expectedArgument^.IsVariable and not expectedArgument^.IsExpression then begin
            ReleaseValue(session^.Arena^, values);
            exit(false);
        end;
    end;
    negateRegex := (BoundArgument(arguments, '-NotMatch') <> nil) or (BoundArgument(arguments, '-CNotMatch') <> nil) or
        (BoundArgument(arguments, '-INotMatch') <> nil);
    useRegex := negateRegex or (BoundArgument(arguments, '-Match') <> nil) or (BoundArgument(arguments, '-CMatch') <> nil) or
        (BoundArgument(arguments, '-IMatch') <> nil);
    sensitiveRegex := (BoundArgument(arguments, '-CMatch') <> nil) or (BoundArgument(arguments, '-CNotMatch') <> nil);
    if useRegex and ((expectedArgument = nil) or not CompileRegex(session^.Arena^, ValueText(expected, @digits[0]), sensitiveRegex, regex)) then begin
        ReleaseValue(session^.Arena^, expected);
        ReleaseValue(session^.Arena^, values);
        WriteError(session^, 'Where-Object: invalid or unsupported regular expression.');
        exit(false);
    end;
    budget := ASH_REGEX_STEPS;
    item := values^.First;
    success := true;
    while (item <> nil) and success and session^.Running and (session^.Flow = afNone) do begin
        if block = nil then begin
            success := CompareProperty(session^, arguments, propertyName, item^.Value, expected, regex, useRegex, negateRegex, budget, matches);
            if success and matches then success := EmitSingleValue(session^, item^.Value);
            item := item^.Next;
            continue;
        end;
        filtered := NewArray(session^.Arena^);
        if filtered = nil then begin
            success := false;
            break;
        end;
        previous := session^.Results;
        capture := session^.Capturing;
        session^.Results := filtered;
        session^.Capturing := true;
        success := ExecuteBlock(session^, block, item^.Value);
        session^.Results := previous;
        session^.Capturing := capture;
        if success and ValueTruthy(filtered) then success := EmitSingleValue(session^, item^.Value);
        ReleaseValue(session^.Arena^, filtered);
        item := item^.Next;
    end;
    if useRegex then FreeRegex(session^.Arena^, regex);
    ReleaseValue(session^.Arena^, expected);
    ReleaseValue(session^.Arena^, values);
    CmdWhereObject := success;
end;

function CmdForEachObject(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session    : PAshSession;
    block      : PAshArgument;
    memberName : PAshArgument;
    member     : PAshValue;
    values     : PAshValue;
    item       : PAshValueItem;
    success    : Boolean;

begin
    session := PAshSession(context);
    block := BoundArgument(arguments, '-Process');
    memberName := BoundArgument(arguments, '-MemberName');
    if ((block = nil) = (memberName = nil)) or ((block <> nil) and not block^.IsScriptBlock) then begin
        WriteError(session^, 'ForEach-Object: specify a process script block or member name.');
        exit(false);
    end;
    if not PipelineValues(session^, arguments, values) then exit(false);
    item := values^.First;
    success := true;
    while (item <> nil) and success and session^.Running and (session^.Flow = afNone) do begin
        if block <> nil then success := ExecuteBlock(session^, block, item^.Value)
        else begin
            success := SelectProperty(session^, item^.Value, memberName^.Value, member);
            if success then success := EmitValue(session^, member);
            ReleaseValue(session^.Arena^, member);
        end;
        item := item^.Next;
    end;
    ReleaseValue(session^.Arena^, values);
    CmdForEachObject := success;
end;

function CountParameter(arguments : PAshArgument; name : PChar; defaultValue : uint32; var count : uint32) : Boolean;
var
    argument : PAshArgument;
    number   : sint64;

begin
    count := defaultValue;
    argument := BoundArgument(arguments, name);
    if argument = nil then exit(true);
    CountParameter := ParseInteger(argument^.Value, number) and (number >= 0) and (number <= High(uint32));
    if CountParameter then count := uint32(number);
end;

function IsPropertyArgument(argument : PAshArgument) : Boolean;
begin
    IsPropertyArgument := not argument^.NamedToken and (argument^.Binding <> nil) and SameName(argument^.Binding^.Name, '-Property');
end;

function HasWildcard(name : PChar) : Boolean;
begin
    while name^ <> #0 do begin
        if name^ in ['*', '?'] then exit(true);
        inc(name);
    end;
    HasWildcard := false;
end;

function SpecificationMember(specification : PAshValue; name, abbreviation : PChar) : PAshValue;
var
    member : PAshProperty;

begin
    member := FindProperty(specification, name);
    if member = nil then member := FindProperty(specification, abbreviation);
    if member = nil then exit(nil);
    SpecificationMember := member^.Value;
end;

function PropertyExpression(specification : PAshValue) : PAshValue;
begin
    if (specification <> nil) and (specification^.Kind = avHashtable) then
        exit(SpecificationMember(specification, 'Expression', 'e'));
    PropertyExpression := specification;
end;

function PropertyLabel(specification : PAshValue) : PChar;
var
    labelValue : PAshValue;

begin
    labelValue := SpecificationMember(specification, 'Name', 'n');
    if labelValue = nil then labelValue := SpecificationMember(specification, 'Label', 'l');
    if labelValue = nil then labelValue := PropertyExpression(specification);
    if (labelValue = nil) or not (labelValue^.Kind in [avText, avScriptBlock]) then exit(nil);
    PropertyLabel := labelValue^.Text;
end;

function EvaluateProperty(var session : TAshSession; item, specification : PAshValue; var member : PAshValue) : Boolean;
var
    expression : PAshValue;

begin
    member := nil;
    expression := PropertyExpression(specification);
    if expression <> nil then begin
        if expression^.Kind = avText then exit(SelectProperty(session, item, expression^.Text, member));
        if expression^.Kind = avScriptBlock then exit(EvaluateScriptBlock(session, expression, item, member));
    end;
    WriteError(session, 'Ash: a property expression must be a name or scriptblock.');
    EvaluateProperty := false;
end;

function CollectProperties(var session : TAshSession; arguments : PAshArgument; var specifications : PAshValue) : Boolean;
var
    specification : PAshValue;
    success       : Boolean;

begin
    specifications := NewArray(session.Arena^);
    if specifications = nil then exit(false);
    success := true;
    while (arguments <> nil) and success do begin
        if IsPropertyArgument(arguments) then begin
            specification := ArgumentValue(session.Arena^, arguments);
            success := (specification <> nil) and AppendSequence(session.Arena^, specifications, specification);
            ReleaseValue(session.Arena^, specification);
        end;
        arguments := arguments^.Next;
    end;
    if not success then begin
        ReleaseValue(session.Arena^, specifications);
        specifications := nil;
    end;
    CollectProperties := success;
end;

function ApplyColumnFormat(var session : TAshSession; specification : PAshValue; var member : PAshValue; var width : uint32; var alignment : TAshColumnAlignment) : Boolean;
var
    option    : PAshValue;
    formatted : PAshValue;
    bits      : uint64;

begin
    width := 0;
    alignment := acaAutomatic;
    option := SpecificationMember(specification, 'Width', 'w');
    if option <> nil then begin
        if not IntegerBits(option, aikUInt32, bits) or (bits = 0) or (bits > 1024) then exit(false);
        width := uint32(bits);
    end;
    option := SpecificationMember(specification, 'Alignment', 'a');
    if option <> nil then begin
        if option^.Kind <> avText then exit(false);
        if SameName(option^.Text, 'Left') then alignment := acaLeft
        else if SameName(option^.Text, 'Right') then alignment := acaRight
        else if SameName(option^.Text, 'Center') then alignment := acaCenter
        else exit(false);
    end;
    option := SpecificationMember(specification, 'FormatString', 'f');
    if option <> nil then begin
        if (option^.Kind <> avText) or not FormatNumericValue(session.Arena^, member, option^.Text, formatted) then exit(false);
        if (alignment = acaAutomatic) and (member <> nil) and (member^.Kind in [avInteger, avUnsigned, avDecimal]) then alignment := acaRight;
        ReleaseValue(session.Arena^, member);
        member := formatted;
    end;
    ApplyColumnFormat := true;
end;

function ProjectObject(var session : TAshSession; item, specifications : PAshValue; formatting : Boolean; var value : PAshValue) : Boolean;
var
    member       : PAshValue;
    propertyItem : PAshProperty;
    specification : PAshValueItem;
    name          : PChar;
    width         : uint32;
    alignment     : TAshColumnAlignment;
    success      : Boolean;

begin
    value := NewObject(session.Arena^);
    if value = nil then exit(false);
    success := true;
    specification := specifications^.First;
    while (specification <> nil) and success do begin
        name := PropertyLabel(specification^.Value);
        if name = nil then success := false
        else begin
            if (specification^.Value^.Kind = avText) and HasWildcard(name) then begin
                if (item <> nil) and (item^.Kind in [avObject, avHashtable]) then begin
                    propertyItem := item^.Properties;
                    while (propertyItem <> nil) and success do begin
                        if MatchWildcard(propertyItem^.Name, name) and (FindProperty(value, propertyItem^.Name) = nil) then
                            success := AddProperty(session.Arena^, value, propertyItem^.Name, propertyItem^.Value, true);
                        propertyItem := propertyItem^.Next;
                    end;
                end;
            end else if FindProperty(value, name) = nil then begin
                success := EvaluateProperty(session, item, specification^.Value, member);
                if success and formatting then success := ApplyColumnFormat(session, specification^.Value, member, width, alignment);
                if success then success := AddProperty(session.Arena^, value, name, member, true);
                if success and formatting then begin
                    value^.LastProperty^.DisplayWidth := width;
                    value^.LastProperty^.Alignment := alignment;
                end;
                ReleaseValue(session.Arena^, member);
            end;
        end;
        specification := specification^.Next;
    end;
    if not success then begin
        WriteError(session, 'Ash: invalid calculated property or insufficient memory.');
        ReleaseValue(session.Arena^, value);
        value := nil;
    end;
    ProjectObject := success;
end;

function CmdSelectObject(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session   : PAshSession;
    values    : PAshValue;
    item      : PAshValueItem;
    value     : PAshValue;
    expand    : PAshArgument;
    first     : uint32;
    last      : uint32;
    skip      : uint32;
    skipLast  : uint32;
    stop      : uint32;
    firstStop : uint32;
    lastStart : uint32;
    index     : uint32;
    success   : Boolean;
    project   : Boolean;
    hasFirst  : Boolean;
    hasLast   : Boolean;
    specifications : PAshValue;

begin
    session := PAshSession(context);
    if not CountParameter(arguments, '-First', High(uint32), first) or
       not CountParameter(arguments, '-Last', High(uint32), last) or
       not CountParameter(arguments, '-Skip', 0, skip) or
       not CountParameter(arguments, '-SkipLast', 0, skipLast) then begin
        WriteError(session^, 'Select-Object: counts must be nonnegative integers.');
        exit(false);
    end;
    expand := BoundArgument(arguments, '-ExpandProperty');
    project := BoundArgument(arguments, '-Property') <> nil;
    if project and (expand <> nil) then begin
        WriteError(session^, 'Select-Object: combined Property and ExpandProperty are not implemented yet.');
        exit(false);
    end;
    if not PipelineValues(session^, arguments, values) then exit(false);
    if not CollectProperties(session^, arguments, specifications) then begin
        ReleaseValue(session^.Arena^, values);
        exit(false);
    end;
    hasFirst := BoundArgument(arguments, '-First') <> nil;
    hasLast := BoundArgument(arguments, '-Last') <> nil;
    stop := values^.Count;
    if skip > values^.Count then skip := values^.Count;
    if hasLast and not hasFirst then begin
        dec(stop, skip);
        skip := 0;
    end;
    if skipLast > stop then skipLast := stop;
    dec(stop, skipLast);
    if skip > stop then skip := stop;
    firstStop := stop;
    lastStart := stop;
    if hasFirst then begin
        if first < stop - skip then firstStop := skip + first;
    end else if hasLast then firstStop := skip;
    if hasLast then begin
        if last < stop - skip then lastStart := stop - last else lastStart := skip;
    end;
    item := values^.First;
    index := 0;
    success := true;
    while (item <> nil) and (index < stop) and success do begin
        if (index >= skip) and ((index < firstStop) or (index >= lastStart)) then begin
            if expand <> nil then begin
                success := SelectProperty(session^, item^.Value, expand^.Value, value);
                if success and (value = nil) and (FindProperty(item^.Value, expand^.Value) = nil) then begin
                    WriteError(session^, 'Select-Object: the requested property was not found.');
                    success := false;
                end;
                if success then success := EmitValue(session^, value);
                ReleaseValue(session^.Arena^, value);
            end else if project then begin
                success := ProjectObject(session^, item^.Value, specifications, false, value);
                if success then success := EmitSingleValue(session^, value);
                ReleaseValue(session^.Arena^, value);
            end else success := EmitSingleValue(session^, item^.Value);
        end;
        inc(index);
        item := item^.Next;
    end;
    ReleaseValue(session^.Arena^, values);
    ReleaseValue(session^.Arena^, specifications);
    CmdSelectObject := success;
end;

function CompareItems(left, right : PAshValue; arguments : PAshArgument; descending : Boolean) : sint32;
var
    a     : PAshProperty;
    b     : PAshProperty;
    first : PAshValue;
    next  : PAshValue;
    order : sint32;
    found : Boolean;

begin
    order := 0;
    found := false;
    while arguments <> nil do begin
        if IsPropertyArgument(arguments) then begin
            found := true;
            a := FindProperty(left, arguments^.Value);
            b := FindProperty(right, arguments^.Value);
            first := nil;
            next := nil;
            if a <> nil then first := a^.Value;
            if b <> nil then next := b^.Value;
            order := CompareValues(first, next);
            if order <> 0 then break;
        end;
        arguments := arguments^.Next;
    end;
    if not found then order := CompareValues(left, right);
    if descending then order := -order;
    CompareItems := order;
end;

function CompareSortKeys(left, right, specifications : PAshValue; descending : Boolean) : sint32;
var
    a             : PAshValueItem;
    b             : PAshValueItem;
    specification : PAshValueItem;
    option        : PAshValue;
    order         : sint32;
    reverse       : Boolean;

begin
    if specifications^.Count = 0 then begin
        order := CompareValues(left, right);
        if descending then order := -order;
        exit(order);
    end;
    a := left^.First^.Next;
    b := right^.First^.Next;
    specification := specifications^.First;
    while (a <> nil) and (b <> nil) do begin
        order := CompareValues(a^.Value, b^.Value);
        if order <> 0 then begin
            reverse := descending;
            if specification <> nil then begin
                option := SpecificationMember(specification^.Value, 'Descending', 'd');
                if option <> nil then reverse := ValueTruthy(option)
                else begin
                    option := SpecificationMember(specification^.Value, 'Ascending', 'a');
                    if option <> nil then reverse := not ValueTruthy(option);
                end;
            end;
            if reverse then order := -order;
            exit(order);
        end;
        a := a^.Next;
        b := b^.Next;
        if specification <> nil then specification := specification^.Next;
    end;
    CompareSortKeys := 0;
end;

function SortItems(first : PAshValueItem; specifications : PAshValue; descending : Boolean) : PAshValueItem;
var
    slow  : PAshValueItem;
    fast  : PAshValueItem;
    left  : PAshValueItem;
    right : PAshValueItem;
    item  : PAshValueItem;
    tail  : PAshValueItem;

begin
    if (first = nil) or (first^.Next = nil) then exit(first);
    slow := first;
    fast := first^.Next;
    while (fast <> nil) and (fast^.Next <> nil) do begin
        slow := slow^.Next;
        fast := fast^.Next^.Next;
    end;
    right := slow^.Next;
    slow^.Next := nil;
    left := SortItems(first, specifications, descending);
    right := SortItems(right, specifications, descending);
    SortItems := nil;
    tail := nil;
    while (left <> nil) and (right <> nil) do begin
        if CompareSortKeys(left^.Value, right^.Value, specifications, descending) <= 0 then begin
            item := left;
            left := left^.Next;
        end else begin
            item := right;
            right := right^.Next;
        end;
        if tail = nil then SortItems := item else tail^.Next := item;
        tail := item;
    end;
    if left = nil then left := right;
    if tail = nil then SortItems := left else tail^.Next := left;
end;

function CmdSortObject(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session    : PAshSession;
    values     : PAshValue;
    sorted     : PAshValue;
    item       : PAshValueItem;
    previous   : PAshValueItem;
    descending : Boolean;
    unique     : Boolean;
    success    : Boolean;
    specifications : PAshValue;
    specification  : PAshValueItem;
    row            : PAshValue;
    member         : PAshValue;

begin
    session := PAshSession(context);
    if not PipelineValues(session^, arguments, values) then exit(false);
    if not CollectProperties(session^, arguments, specifications) then begin
        ReleaseValue(session^.Arena^, values);
        exit(false);
    end;
    sorted := NewArray(session^.Arena^);
    success := sorted <> nil;
    item := values^.First;
    while (item <> nil) and success do begin
        if specifications^.Count = 0 then begin
            success := AppendValue(session^.Arena^, sorted, item^.Value);
            item := item^.Next;
            continue;
        end;
        row := NewArray(session^.Arena^);
        success := (row <> nil) and AppendValue(session^.Arena^, row, item^.Value);
        specification := specifications^.First;
        while success and (specification <> nil) do begin
            success := EvaluateProperty(session^, item^.Value, specification^.Value, member);
            if success then success := AppendValue(session^.Arena^, row, member);
            ReleaseValue(session^.Arena^, member);
            specification := specification^.Next;
        end;
        if success then success := AppendValue(session^.Arena^, sorted, row);
        ReleaseValue(session^.Arena^, row);
        item := item^.Next;
    end;
    ReleaseValue(session^.Arena^, values);
    if success then begin
        descending := BoundArgument(arguments, '-Descending') <> nil;
        unique := BoundArgument(arguments, '-Unique') <> nil;
        sorted^.First := SortItems(sorted^.First, specifications, descending);
        sorted^.Last := nil;
        item := sorted^.First;
        previous := nil;
        while item <> nil do begin
            sorted^.Last := item;
            if success and ((not unique) or (previous = nil) or (CompareSortKeys(previous^.Value, item^.Value, specifications, descending) <> 0)) then begin
                if specifications^.Count = 0 then success := EmitSingleValue(session^, item^.Value)
                else success := EmitSingleValue(session^, item^.Value^.First^.Value);
            end;
            previous := item;
            item := item^.Next;
        end;
    end;
    ReleaseValue(session^.Arena^, sorted);
    ReleaseValue(session^.Arena^, specifications);
    CmdSortObject := success;
end;

function CmdMeasureObject(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session      : PAshSession;
    values       : PAshValue;
    item         : PAshValueItem;
    measurement  : PAshValue;
    propertyName : PAshArgument;
    member       : PAshValue;
    lowValue     : PAshValue;
    highValue    : PAshValue;
    total        : TAshDecimal;
    count        : uint32;
    number       : TAshDecimal;
    combined     : TAshDecimal;
    sumValue     : PAshValue;
    fractional   : Boolean;
    sum          : Boolean;
    minimum      : Boolean;
    maximum      : Boolean;
    success      : Boolean;
    specification : PAshValue;

begin
    session := PAshSession(context);
    if not PipelineValues(session^, arguments, values) then exit(false);
    propertyName := BoundArgument(arguments, '-Property');
    specification := ArgumentValue(session^.Arena^, propertyName);
    sum := BoundArgument(arguments, '-Sum') <> nil;
    minimum := BoundArgument(arguments, '-Minimum') <> nil;
    maximum := BoundArgument(arguments, '-Maximum') <> nil;
    total.Coefficient := 0;
    total.Scale := 0;
    fractional := false;
    count := 0;
    lowValue := nil;
    highValue := nil;
    success := true;
    item := values^.First;
    while (item <> nil) and success do begin
        if propertyName <> nil then success := EvaluateProperty(session^, item^.Value, specification, member)
        else member := RetainValue(item^.Value);
        if success and (member <> nil) then begin
            inc(count);
            if sum then begin
                success := NumericValue(member, number) and DecimalOperation('+', total, number, combined);
                if success then total := combined;
                fractional := fractional or (member^.Kind = avDecimal);
            end;
            if minimum and ((lowValue = nil) or (CompareValues(member, lowValue) < 0)) then begin
                ReleaseValue(session^.Arena^, lowValue);
                lowValue := RetainValue(member);
            end;
            if maximum and ((highValue = nil) or (CompareValues(member, highValue) > 0)) then begin
                ReleaseValue(session^.Arena^, highValue);
                highValue := RetainValue(member);
            end;
        end;
        ReleaseValue(session^.Arena^, member);
        item := item^.Next;
    end;
    measurement := nil;
    if success then begin
        measurement := NewObject(session^.Arena^);
        success := (measurement <> nil) and AddIntegerProperty(session^.Arena^, measurement, 'Count', count, true);
        if success and sum then begin
            if fractional then sumValue := NewDecimal(session^.Arena^, total)
            else sumValue := NewInteger(session^.Arena^, total.Coefficient);
            success := (sumValue <> nil) and AddProperty(session^.Arena^, measurement, 'Sum', sumValue, true);
            ReleaseValue(session^.Arena^, sumValue);
        end;
        if success and minimum then success := AddProperty(session^.Arena^, measurement, 'Minimum', lowValue, true);
        if success and maximum then success := AddProperty(session^.Arena^, measurement, 'Maximum', highValue, true);
        if success and (propertyName <> nil) then success := AddTextProperty(session^.Arena^, measurement, 'Property', PropertyLabel(specification), true);
        if success then success := EmitSingleValue(session^, measurement);
    end else WriteError(session^, 'Measure-Object: Sum requires numbers within the supported range.');
    ReleaseValue(session^.Arena^, measurement);
    ReleaseValue(session^.Arena^, lowValue);
    ReleaseValue(session^.Arena^, highValue);
    ReleaseValue(session^.Arena^, values);
    ReleaseValue(session^.Arena^, specification);
    CmdMeasureObject := success;
end;

function FormatObjects(context : Pointer; arguments : PAshArgument; listView : Boolean) : Boolean;
var
    session      : PAshSession;
    values       : PAshValue;
    item         : PAshValueItem;
    value        : PAshValue;
    propertyItem : PAshProperty;
    project      : Boolean;
    success      : Boolean;
    specifications : PAshValue;
    groupBy        : PAshValue;
    key            : PAshValue;
    groupArgument  : PAshArgument;
    hideHeaders    : Boolean;
    clone          : Boolean;
    labelText      : PChar;
    groupWidth     : uint32;
    groupAlignment : TAshColumnAlignment;

begin
    session := PAshSession(context);
    if not PipelineValues(session^, arguments, values) then exit(false);
    if not CollectProperties(session^, arguments, specifications) then begin
        ReleaseValue(session^.Arena^, values);
        exit(false);
    end;
    project := BoundArgument(arguments, '-Property') <> nil;
    groupArgument := BoundArgument(arguments, '-GroupBy');
    groupBy := ArgumentValue(session^.Arena^, groupArgument);
    hideHeaders := BoundArgument(arguments, '-HideTableHeaders') <> nil;
    clone := listView or hideHeaders or (groupArgument <> nil);
    item := values^.First;
    success := true;
    while (item <> nil) and success do begin
        value := nil;
        if project then success := ProjectObject(session^, item^.Value, specifications, true, value)
        else if clone and (item^.Value <> nil) and (item^.Value^.Kind in [avObject, avHashtable]) then begin
            value := NewObject(session^.Arena^);
            success := value <> nil;
            propertyItem := item^.Value^.Properties;
            while (propertyItem <> nil) and success do begin
                if propertyItem^.Visible then success := AddProperty(session^.Arena^, value, propertyItem^.Name, propertyItem^.Value, true);
                propertyItem := propertyItem^.Next;
            end;
            if success and (groupArgument = nil) and (item^.Value^.Group <> nil) then begin
                propertyItem := item^.Value^.Group;
                if FindProperty(value, propertyItem^.Name) = nil then
                    success := AddProperty(session^.Arena^, value, propertyItem^.Name, propertyItem^.Value, false);
                if success then success := SetDisplayGroup(session^.Arena^, value, propertyItem^.Name, item^.Value^.GroupLabel);
            end;
        end else if clone and ((groupArgument <> nil) or not listView) then begin
            value := NewObject(session^.Arena^);
            success := (value <> nil) and AddProperty(session^.Arena^, value, 'Value', item^.Value, true);
        end else value := RetainValue(item^.Value);
        if success and (value <> nil) then begin
            if (project or clone) and (value^.Kind = avObject) then begin
                value^.ListView := listView;
                value^.HideHeaders := hideHeaders;
                if groupArgument <> nil then begin
                    labelText := PropertyLabel(groupBy);
                    success := EvaluateProperty(session^, item^.Value, groupBy, key);
                    if success then success := ApplyColumnFormat(session^, groupBy, key, groupWidth, groupAlignment);
                    if success and (labelText <> nil) then success := AddProperty(session^.Arena^, value, '__AshGroup', key, false) and
                        SetDisplayGroup(session^.Arena^, value, '__AshGroup', labelText);
                    if labelText = nil then success := false;
                    ReleaseValue(session^.Arena^, key);
                end;
            end;
            if success then success := EmitSingleValue(session^, value);
        end;
        ReleaseValue(session^.Arena^, value);
        item := item^.Next;
    end;
    ReleaseValue(session^.Arena^, values);
    ReleaseValue(session^.Arena^, specifications);
    ReleaseValue(session^.Arena^, groupBy);
    FormatObjects := success;
end;

function CmdFormatTable(context : Pointer; arguments : PAshArgument) : Boolean;
begin
    CmdFormatTable := FormatObjects(context, arguments, false);
end;

function CmdFormatList(context : Pointer; arguments : PAshArgument) : Boolean;
begin
    CmdFormatList := FormatObjects(context, arguments, true);
end;

function UniqueEqual(left, right : PAshValue; caseInsensitive : Boolean) : Boolean;
var
    a : PChar;
    b : PChar;

begin
    if (left = nil) or (right = nil) or (left^.Kind <> avText) or (right^.Kind <> avText) or caseInsensitive then
        exit(ValuesEqual(left, right));
    a := left^.Text;
    b := right^.Text;
    while (a^ = b^) and (a^ <> #0) do begin
        inc(a);
        inc(b);
    end;
    UniqueEqual := a^ = b^;
end;

function CmdGetUnique(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session  : PAshSession;
    values   : PAshValue;
    item     : PAshValueItem;
    previous : PAshValueItem;
    success  : Boolean;

begin
    session := PAshSession(context);
    if not PipelineValues(session^, arguments, values) then exit(false);
    previous := nil;
    item := values^.First;
    success := true;
    while success and (item <> nil) do begin
        if (previous = nil) or not UniqueEqual(previous^.Value, item^.Value, BoundArgument(arguments, '-CaseInsensitive') <> nil) then
            success := EmitSingleValue(session^, item^.Value);
        previous := item;
        item := item^.Next;
    end;
    ReleaseValue(session^.Arena^, values);
    CmdGetUnique := success;
end;

function CmdGroupObject(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session  : PAshSession;
    values   : PAshValue;
    groups   : PAshValue;
    item     : PAshValueItem;
    group    : PAshValueItem;
    members  : PAshValue;
    key      : PAshValue;
    recordValue : PAshValue;
    propertyName : PAshArgument;
    count    : PAshValue;
    digits   : array[0..20] of char;
    success  : Boolean;
    specification : PAshValue;

begin
    session := PAshSession(context);
    if not PipelineValues(session^, arguments, values) then exit(false);
    groups := NewArray(session^.Arena^);
    success := groups <> nil;
    propertyName := BoundArgument(arguments, '-Property');
    specification := ArgumentValue(session^.Arena^, propertyName);
    item := values^.First;
    while success and (item <> nil) do begin
        key := nil;
        if propertyName = nil then key := RetainValue(item^.Value)
        else success := EvaluateProperty(session^, item^.Value, specification, key);
        group := groups^.First;
        while (group <> nil) and not ValuesEqual(FindProperty(group^.Value, 'Key')^.Value, key) do group := group^.Next;
        if success and (group = nil) then begin
            recordValue := NewObject(session^.Arena^);
            members := NewArray(session^.Arena^);
            success := (recordValue <> nil) and (members <> nil) and
                AddIntegerProperty(session^.Arena^, recordValue, 'Count', 0, true) and
                AddTextProperty(session^.Arena^, recordValue, 'Name', ValueText(key, @digits[0]), true) and
                AddProperty(session^.Arena^, recordValue, 'Group', members, BoundArgument(arguments, '-NoElement') = nil) and
                AddProperty(session^.Arena^, recordValue, 'Key', key, false) and
                AppendValue(session^.Arena^, groups, recordValue);
            ReleaseValue(session^.Arena^, recordValue);
            ReleaseValue(session^.Arena^, members);
            group := groups^.Last;
        end;
        if success then begin
            members := FindProperty(group^.Value, 'Group')^.Value;
            success := AppendValue(session^.Arena^, members, item^.Value);
            count := FindProperty(group^.Value, 'Count')^.Value;
            count^.Number := members^.Count;
        end;
        ReleaseValue(session^.Arena^, key);
        item := item^.Next;
    end;
    if success then success := EmitValue(session^, groups);
    ReleaseValue(session^.Arena^, groups);
    ReleaseValue(session^.Arena^, values);
    ReleaseValue(session^.Arena^, specification);
    CmdGroupObject := success;
end;

function EmitComparison(var session : TAshSession; item : PAshValue; arguments : PAshArgument; indicator : PChar) : Boolean;
var
    output : PAshValue;
    specifications : PAshValue;
    success : Boolean;

begin
    if BoundArgument(arguments, '-PassThru') <> nil then exit(EmitSingleValue(session, item));
    if BoundArgument(arguments, '-Property') <> nil then begin
        if not CollectProperties(session, arguments, specifications) then exit(false);
        success := ProjectObject(session, item, specifications, false, output);
        ReleaseValue(session.Arena^, specifications);
    end
    else begin
        output := NewObject(session.Arena^);
        success := (output <> nil) and AddProperty(session.Arena^, output, 'InputObject', item, true);
    end;
    success := success and AddTextProperty(session.Arena^, output, 'SideIndicator', indicator, true);
    if success then success := EmitSingleValue(session, output);
    ReleaseValue(session.Arena^, output);
    EmitComparison := success;
end;

function CmdCompareObject(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session    : PAshSession;
    reference  : PAshArgument;
    difference : PAshArgument;
    left       : PAshValue;
    right      : PAshValue;
    a          : PAshValueItem;
    b          : PAshValueItem;
    matched    : PChar;
    index      : uint32;
    success    : Boolean;
    equal      : Boolean;
    includeEqual : Boolean;
    excludeDifferent : Boolean;

begin
    CmdCompareObject := false;
    session := PAshSession(context);
    reference := BoundArgument(arguments, '-ReferenceObject');
    difference := BoundArgument(arguments, '-DifferenceObject');
    if reference = nil then begin
        WriteError(session^, 'Compare-Object: ReferenceObject is required.');
        exit;
    end;
    left := reference^.Resolved;
    if difference = nil then right := session^.PipelineInput else right := difference^.Resolved;
    if (left = nil) or (right = nil) or (left^.Kind <> avArray) or (right^.Kind <> avArray) then begin
        WriteError(session^, 'Compare-Object: provide two arrays or an array and pipeline input.');
        exit;
    end;
    matched := PChar(ArenaAlloc(session^.Arena^, right^.Count + 1));
    if matched = nil then exit;
    for index := 0 to right^.Count do matched[index] := #0;
    includeEqual := BoundArgument(arguments, '-IncludeEqual') <> nil;
    excludeDifferent := BoundArgument(arguments, '-ExcludeDifferent') <> nil;
    success := true;
    a := left^.First;
    while success and (a <> nil) do begin
        b := right^.First;
        index := 0;
        equal := false;
        while b <> nil do begin
            if (matched[index] = #0) and (CompareItems(a^.Value, b^.Value, arguments, false) = 0) then begin
                matched[index] := #1;
                equal := true;
                break;
            end;
            inc(index);
            b := b^.Next;
        end;
        if equal and includeEqual then success := EmitComparison(session^, a^.Value, arguments, '==')
        else if not equal and not excludeDifferent then success := EmitComparison(session^, a^.Value, arguments, '<=');
        a := a^.Next;
    end;
    b := right^.First;
    index := 0;
    while success and (b <> nil) and not excludeDifferent do begin
        if matched[index] = #0 then success := EmitComparison(session^, b^.Value, arguments, '=>');
        inc(index);
        b := b^.Next;
    end;
    ArenaFree(session^.Arena^, matched);
    CmdCompareObject := success;
end;

function MemberTypeName(value : PAshValue) : PChar;
begin
    MemberTypeName := ValueTypeName(value);
end;

function EmitMember(var session : TAshSession; seen : PAshValue; owner, name, kind, definition : PChar) : Boolean;
var
    member  : PAshValue;
    names   : PAshValue;
    entry   : PAshProperty;
    success : Boolean;

begin
    entry := FindProperty(seen, owner);
    if entry = nil then begin
        names := NewHashtable(session.Arena^);
        success := (names <> nil) and AddProperty(session.Arena^, seen, owner, names, true);
        ReleaseValue(session.Arena^, names);
        if not success then exit(false);
        entry := FindProperty(seen, owner);
    end;
    names := entry^.Value;
    if FindProperty(names, name) <> nil then exit(true);
    if not AddProperty(session.Arena^, names, name, nil, true) then exit(false);
    member := NewObject(session.Arena^);
    success := (member <> nil) and AddTextProperty(session.Arena^, member, 'Name', name, true) and
        AddTextProperty(session.Arena^, member, 'MemberType', kind, true) and
        AddTextProperty(session.Arena^, member, 'Definition', definition, true) and
        AddTextProperty(session.Arena^, member, 'TypeName', owner, false) and SetDisplayGroup(session.Arena^, member, 'TypeName', 'TypeName');
    if success then success := EmitSingleValue(session, member);
    ReleaseValue(session.Arena^, member);
    EmitMember := success;
end;

function CmdGetMember(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session : PAshSession;
    values  : PAshValue;
    item    : PAshValueItem;
    member  : PAshProperty;
    filter  : PAshArgument;
    seen    : PAshValue;
    success : Boolean;
    force   : Boolean;
    staticMembers : Boolean;
    definition : PAshTypeDefinition;
    field   : PAshTypeField;
    method  : PAshTypeMethod;

begin
    session := PAshSession(context);
    if not PipelineValues(session^, arguments, values) then exit(false);
    filter := BoundArgument(arguments, '-Name');
    force := BoundArgument(arguments, '-Force') <> nil;
    staticMembers := BoundArgument(arguments, '-Static') <> nil;
    item := values^.First;
    seen := NewHashtable(session^.Arena^);
    success := seen <> nil;
    while success and (item <> nil) do begin
        if (item^.Value <> nil) and (item^.Value^.Kind = avObject) and (item^.Value^.TypeTag <> nil) then begin
            definition := PAshTypeDefinition(item^.Value^.TypeTag^.Definition);
            while (definition <> nil) and success do begin
                field := definition^.Fields;
                while (field <> nil) and success do begin
                    if (field^.IsStatic = staticMembers) and (force or not field^.Hidden) and ((filter = nil) or MatchWildcard(field^.Name, filter^.Value)) then
                        success := EmitMember(session^, seen, MemberTypeName(item^.Value), field^.Name, 'Property', field^.TypeName);
                    field := field^.Next;
                end;
                method := definition^.Methods;
                while (method <> nil) and success do begin
                    if not method^.ConstructorMethod and (method^.IsStatic = staticMembers) and (force or not method^.Hidden) and ((filter = nil) or MatchWildcard(method^.Name, filter^.Value)) then
                        success := EmitMember(session^, seen, MemberTypeName(item^.Value), method^.Name, 'Method', method^.ReturnType);
                    method := method^.Next;
                end;
                definition := definition^.BaseType;
            end;
        end else if (item^.Value <> nil) and (item^.Value^.Kind in [avObject, avHashtable]) then begin
            member := item^.Value^.Properties;
            while success and (member <> nil) do begin
                if (filter = nil) or MatchWildcard(member^.Name, filter^.Value) then
                    success := EmitMember(session^, seen, MemberTypeName(item^.Value), member^.Name, 'NoteProperty', MemberTypeName(member^.Value));
                member := member^.Next;
            end;
        end else if (item^.Value <> nil) and (item^.Value^.Kind = avReference) then begin
            if (filter = nil) or MatchWildcard('Value', filter^.Value) then
                success := EmitMember(session^, seen, MemberTypeName(item^.Value), 'Value', 'Property', MemberTypeName(item^.Value^.ReferencedValue));
        end else if (item^.Value <> nil) and (item^.Value^.Kind in [avText, avArray, avBytes]) then begin
            if (filter = nil) or MatchWildcard('Length', filter^.Value) then
                success := EmitMember(session^, seen, MemberTypeName(item^.Value), 'Length', 'Property', 'System.Int64');
        end;
        item := item^.Next;
    end;
    ReleaseValue(session^.Arena^, values);
    ReleaseValue(session^.Arena^, seen);
    CmdGetMember := success;
end;
function CmdOutNull(context : Pointer; arguments : PAshArgument) : Boolean;
begin
    CmdOutNull := true;
end;

function CmdNewObject(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session  : PAshSession;
    name     : PAshArgument;
    argument : PAshArgument;
    list     : PAshValue;
    value    : PAshValue;
    entry    : PAshValue;
    props    : PAshValue;
    member   : PAshProperty;
    success  : Boolean;

begin
    session := PAshSession(context);
    name := BoundArgument(arguments, '-TypeName');
    if name = nil then exit(false);
    list := NewArray(session^.Arena^);
    if list = nil then exit(false);
    success := true;
    argument := arguments;
    while success and (argument <> nil) do begin
        if not argument^.NamedToken and (argument^.Binding <> nil) and SameName(argument^.Binding^.Name, '-ArgumentList') then begin
            entry := ArgumentValue(session^.Arena^, argument);
            if (entry <> nil) and (entry^.Kind = avArray) then success := AppendSequence(session^.Arena^, list, entry)
            else success := AppendValue(session^.Arena^, list, entry);
            ReleaseValue(session^.Arena^, entry);
        end;
        argument := argument^.Next;
    end;
    value := nil;
    if success then success := ConstructObject(session^, name^.Value, list, value);
    ReleaseValue(session^.Arena^, list);
    argument := BoundArgument(arguments, '-Property');
    if success and (argument <> nil) then begin
        props := ArgumentValue(session^.Arena^, argument);
        success := (props <> nil) and (props^.Kind in [avHashtable, avObject]);
        if success then begin
            member := props^.Properties;
            while success and (member <> nil) do begin
                success := AssignObjectProperty(session^, value, member^.Name, member^.Value);
                member := member^.Next;
            end;
        end;
        ReleaseValue(session^.Arena^, props);
    end;
    if success then success := EmitSingleValue(session^, value)
    else WriteError(session^, 'New-Object: unable to construct the requested type or assign its properties.');
    ReleaseValue(session^.Arena^, value);
    CmdNewObject := success;
end;

function AddNoteProperty(var session : TAshSession; objectValue : PAshValue; name : PChar; value : PAshValue; force : Boolean) : Boolean;
var
    declaring : PAshTypeDefinition;

begin
    if (objectValue = nil) or not (objectValue^.Kind in [avObject, avHashtable]) or (name = nil) or (name^ = #0) then exit(false);
    if (objectValue^.TypeTag <> nil) and (FindTypeField(PAshTypeDefinition(objectValue^.TypeTag^.Definition), name, false, declaring) <> nil) then exit(false);
    if FindProperty(objectValue, name) <> nil then begin
        if not force then exit(false);
        exit(SetProperty(session.Arena^, objectValue, name, value));
    end;
    AddNoteProperty := not ContainsReference(value, objectValue, 0) and AddProperty(session.Arena^, objectValue, name, value, true);
end;

function CmdAddMember(context : Pointer; arguments : PAshArgument) : Boolean;
var
    session : PAshSession;
    values  : PAshValue;
    props   : PAshValue;
    value   : PAshValue;
    name    : PAshArgument;
    kind    : PAshArgument;
    data    : PAshArgument;
    table   : PAshArgument;
    item    : PAshValueItem;
    member  : PAshProperty;
    force   : Boolean;
    success : Boolean;

begin
    session := PAshSession(context);
    name := BoundArgument(arguments, '-NotePropertyName');
    data := BoundArgument(arguments, '-NotePropertyValue');
    kind := BoundArgument(arguments, '-MemberType');
    table := BoundArgument(arguments, '-NotePropertyMembers');
    if name = nil then name := BoundArgument(arguments, '-Name');
    if data = nil then data := BoundArgument(arguments, '-Value');
    if (kind <> nil) and not SameName(kind^.Value, 'NoteProperty') then begin
        WriteError(session^, 'Add-Member: only NoteProperty is supported.');
        exit(false);
    end;
    if ((table = nil) and (name = nil)) or ((table <> nil) and (name <> nil)) then exit(false);
    if not PipelineValues(session^, arguments, values) then exit(false);
    props := ArgumentValue(session^.Arena^, table);
    value := ArgumentValue(session^.Arena^, data);
    force := BoundArgument(arguments, '-Force') <> nil;
    success := (table = nil) or ((props <> nil) and (props^.Kind = avHashtable));
    item := values^.First;
    while success and (item <> nil) do begin
        if table = nil then success := AddNoteProperty(session^, item^.Value, name^.Value, value, force)
        else begin
            member := props^.Properties;
            while success and (member <> nil) do begin
                success := AddNoteProperty(session^, item^.Value, member^.Name, member^.Value, force);
                member := member^.Next;
            end;
        end;
        if success and (BoundArgument(arguments, '-PassThru') <> nil) then success := EmitSingleValue(session^, item^.Value);
        item := item^.Next;
    end;
    ReleaseValue(session^.Arena^, value);
    ReleaseValue(session^.Arena^, props);
    ReleaseValue(session^.Arena^, values);
    if not success then WriteError(session^, 'Add-Member: unable to add the requested note property.');
    CmdAddMember := success;
end;

function RegisterPipelineCommands(var arena : TAshArena; ownerModule : PAshModule) : Boolean;
begin
    RegisterPipelineCommands :=
        AddNativeCommand(arena, ownerModule, 'Out-Null', @CmdOutNull, true) and
        AddParameter(arena, ownerModule, 'Out-Null', '-InputObject', apkValue, 0, true) and
        AddNativeCommand(arena, ownerModule, 'New-Object', @CmdNewObject, false) and
        AddParameter(arena, ownerModule, 'New-Object', '-TypeName', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'New-Object', '-ArgumentList', apkList, 1, true) and
        AddParameter(arena, ownerModule, 'New-Object', '-Property', apkValue, -1, true) and
        AddNativeCommand(arena, ownerModule, 'Add-Member', @CmdAddMember, true) and
        AddParameter(arena, ownerModule, 'Add-Member', '-InputObject', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Add-Member', '-MemberType', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'Add-Member', '-Name', apkValue, 1, true) and
        AddParameter(arena, ownerModule, 'Add-Member', '-Value', apkValue, 2, true) and
        AddParameter(arena, ownerModule, 'Add-Member', '-NotePropertyName', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Add-Member', '-NotePropertyValue', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Add-Member', '-NotePropertyMembers', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Add-Member', '-Force', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Add-Member', '-PassThru', apkSwitch, -1, true) and
        AddNativeCommand(arena, ownerModule, 'Get-Unique', @CmdGetUnique, true) and
        AddNativeCommand(arena, ownerModule, 'Group-Object', @CmdGroupObject, true) and
        AddNativeCommand(arena, ownerModule, 'Compare-Object', @CmdCompareObject, true) and
        AddNativeCommand(arena, ownerModule, 'Get-Member', @CmdGetMember, true) and
        AddParameter(arena, ownerModule, 'Get-Unique', '-InputObject', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Get-Unique', '-CaseInsensitive', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Group-Object', '-InputObject', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Group-Object', '-Property', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'Group-Object', '-NoElement', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Compare-Object', '-ReferenceObject', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'Compare-Object', '-DifferenceObject', apkValue, 1, true) and
        AddParameter(arena, ownerModule, 'Compare-Object', '-Property', apkList, -1, true) and
        AddParameter(arena, ownerModule, 'Compare-Object', '-IncludeEqual', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Compare-Object', '-ExcludeDifferent', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Compare-Object', '-PassThru', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Get-Member', '-InputObject', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Get-Member', '-Name', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'Get-Member', '-Force', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Get-Member', '-Static', apkSwitch, -1, true) and
        SetAlias(arena, ownerModule, 'gu', 'Get-Unique') and
        SetAlias(arena, ownerModule, 'group', 'Group-Object') and
        SetAlias(arena, ownerModule, 'compare', 'Compare-Object') and
        SetAlias(arena, ownerModule, 'diff', 'Compare-Object') and
        SetAlias(arena, ownerModule, 'gm', 'Get-Member') and
        AddNativeCommand(arena, ownerModule, 'Where-Object', @CmdWhereObject, true) and
        AddNativeCommand(arena, ownerModule, 'ForEach-Object', @CmdForEachObject, true) and
        AddNativeCommand(arena, ownerModule, 'Select-Object', @CmdSelectObject, true) and
        AddNativeCommand(arena, ownerModule, 'Sort-Object', @CmdSortObject, true) and
        AddNativeCommand(arena, ownerModule, 'Measure-Object', @CmdMeasureObject, true) and
        AddNativeCommand(arena, ownerModule, 'Format-Table', @CmdFormatTable, true) and
        AddNativeCommand(arena, ownerModule, 'Format-List', @CmdFormatList, true) and
        SetAlias(arena, ownerModule, 'where', 'Where-Object') and
        SetAlias(arena, ownerModule, '?', 'Where-Object') and
        SetAlias(arena, ownerModule, 'foreach', 'ForEach-Object') and
        SetAlias(arena, ownerModule, '%', 'ForEach-Object') and
        SetAlias(arena, ownerModule, 'select', 'Select-Object') and
        SetAlias(arena, ownerModule, 'sort', 'Sort-Object') and
        SetAlias(arena, ownerModule, 'measure', 'Measure-Object') and
        SetAlias(arena, ownerModule, 'ft', 'Format-Table') and
        SetAlias(arena, ownerModule, 'fl', 'Format-List') and
        AddParameter(arena, ownerModule, 'Where-Object', '-FilterScript', apkScriptBlock, 0, true) and
        AddParameter(arena, ownerModule, 'Where-Object', '-Property', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'Where-Object', '-Value', apkValue, 1, true) and
        AddParameter(arena, ownerModule, 'Where-Object', '-EQ', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Where-Object', '-NE', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Where-Object', '-GT', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Where-Object', '-GE', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Where-Object', '-LT', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Where-Object', '-LE', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Where-Object', '-Like', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Where-Object', '-NotLike', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Where-Object', '-Match', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Where-Object', '-IMatch', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Where-Object', '-CMatch', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Where-Object', '-NotMatch', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Where-Object', '-INotMatch', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Where-Object', '-CNotMatch', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Where-Object', '-Not', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Where-Object', '-InputObject', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'ForEach-Object', '-Process', apkScriptBlock, 0, true) and
        AddParameter(arena, ownerModule, 'ForEach-Object', '-MemberName', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'ForEach-Object', '-InputObject', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Select-Object', '-Property', apkRemaining, 0, true) and
        AddParameter(arena, ownerModule, 'Select-Object', '-InputObject', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Select-Object', '-ExpandProperty', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Select-Object', '-First', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Select-Object', '-Last', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Select-Object', '-Skip', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Select-Object', '-SkipLast', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Sort-Object', '-Property', apkRemaining, 0, true) and
        AddParameter(arena, ownerModule, 'Sort-Object', '-InputObject', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Sort-Object', '-Descending', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Sort-Object', '-Unique', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Measure-Object', '-Property', apkValue, 0, true) and
        AddParameter(arena, ownerModule, 'Measure-Object', '-InputObject', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Measure-Object', '-Sum', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Measure-Object', '-Minimum', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Measure-Object', '-Maximum', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Format-Table', '-Property', apkRemaining, 0, true) and
        AddParameter(arena, ownerModule, 'Format-Table', '-InputObject', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Format-Table', '-AutoSize', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Format-Table', '-HideTableHeaders', apkSwitch, -1, true) and
        AddParameter(arena, ownerModule, 'Format-Table', '-GroupBy', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Format-List', '-Property', apkRemaining, 0, true) and
        AddParameter(arena, ownerModule, 'Format-List', '-GroupBy', apkValue, -1, true) and
        AddParameter(arena, ownerModule, 'Format-List', '-InputObject', apkValue, -1, true);
end;

end.
