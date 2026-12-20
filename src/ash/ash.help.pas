unit ash.help;

interface

uses
    ash.memory;

type
    TAshHelpKind = (
        hkNone,
        hkSynopsis,
        hkDescription,
        hkParameter,
        hkExample,
        hkInputs,
        hkOutputs,
        hkNotes,
        hkLink,
        hkComponent,
        hkRole,
        hkFunctionality,
        hkForwardTarget,
        hkForwardCategory,
        hkExternalHelp,
        hkRemoteRunspace
    );
    PAshHelpSection = ^TAshHelpSection;
    TAshHelpSection = record
        Next : PAshHelpSection;
        Kind : TAshHelpKind;
        Name : PChar;
        Text : PChar;
    end;

function LeadingHelp(var arena : TAshArena; source : PChar; length : uint32) : PChar;
function TrailingHelp(var arena : TAshArena; source : PChar; length : uint32) : PChar;
function ParseHelp(var arena : TAshArena; source : PChar; var first : PAshHelpSection) : Boolean;
procedure FreeHelp(var arena : TAshArena; first : PAshHelpSection);
function HelpText(first : PAshHelpSection; kind : TAshHelpKind; name : PChar) : PChar;

implementation

uses
    ash.strings;

function Keyword(source : PChar; length : uint32) : TAshHelpKind;
const
    NAMES : array[1..15] of PChar = (
        '.SYNOPSIS', '.DESCRIPTION', '.PARAMETER', '.EXAMPLE', '.INPUTS', '.OUTPUTS',
        '.NOTES', '.LINK', '.COMPONENT', '.ROLE', '.FUNCTIONALITY', '.FORWARDHELPTARGETNAME',
        '.FORWARDHELPCATEGORY', '.EXTERNALHELP', '.REMOTEHELPRUNSPACE'
    );

var
    index : uint32;

begin
    Keyword := hkNone;
    if (length = 0) or (source^ <> '.') then exit;
    for index := 1 to High(NAMES) do
        if (TextLength(NAMES[index]) = length) and StartsWithName(source, NAMES[index], length) then exit(TAshHelpKind(index));
end;

function ReadHeading(source : PChar; start, finish : uint32; var rest : uint32) : TAshHelpKind;
var
    position : uint32;
    wordEnd  : uint32;

begin
    position := start;
    while (position < finish) and (source[position] in [' ', #9]) do inc(position);
    wordEnd := position;
    while (wordEnd < finish) and not (source[wordEnd] in [' ', #9]) do inc(wordEnd);
    rest := wordEnd;
    while (rest < finish) and (source[rest] in [' ', #9]) do inc(rest);
    ReadHeading := Keyword(@source[position], wordEnd - position);
end;

function ContainsHeading(source : PChar) : Boolean;
var
    start  : uint32;
    finish : uint32;
    rest   : uint32;
    length : uint32;

begin
    ContainsHeading := false;
    start := 0;
    length := TextLength(source);
    while start < length do begin
        finish := start;
        while (finish < length) and not (source[finish] in [#10, #13]) do inc(finish);
        if ReadHeading(source, start, finish, rest) <> hkNone then exit(true);
        start := finish;
        while (start < length) and (source[start] in [#10, #13]) do inc(start);
    end;
end;

function CopyComment(var arena : TAshArena; source : PChar; length : uint32; lineComments : Boolean) : PChar;
var
    resultText : PChar;
    index      : uint32;
    used       : uint32;

begin
    CopyComment := nil;
    if length = High(uint32) then exit;
    resultText := PChar(ArenaAlloc(arena, length + 1));
    if resultText = nil then exit;
    index := 0;
    used := 0;
    while index < length do begin
        if lineComments then begin
            while (index < length) and (source[index] in [' ', #9]) do inc(index);
            if (index < length) and (source[index] = '#') then inc(index);
            if (index < length) and (source[index] = ' ') then inc(index);
        end;
        while (index < length) and not (source[index] in [#10, #13]) do begin
            resultText[used] := source[index];
            inc(index);
            inc(used);
        end;
        if index < length then begin
            if (source[index] = #13) and (index + 1 < length) and (source[index + 1] = #10) then inc(index);
            inc(index);
            resultText[used] := #10;
            inc(used);
        end;
    end;
    resultText[used] := #0;
    if ContainsHeading(resultText) then CopyComment := resultText
    else ArenaFree(arena, resultText);
end;

function LeadingHelp(var arena : TAshArena; source : PChar; length : uint32) : PChar;
var
    start    : uint32;
    position : uint32;
    finish   : uint32;

begin
    LeadingHelp := nil;
    if source = nil then exit;
    start := 0;
    while (start < length) and (source[start] in [' ', #9, #10, #13]) do inc(start);
    if (start + 1 < length) and (source[start] = '<') and (source[start + 1] = '#') then begin
        inc(start, 2);
        finish := start;
        while finish + 1 < length do begin
            if (source[finish] = '#') and (source[finish + 1] = '>') then exit(CopyComment(arena, @source[start], finish - start, false));
            inc(finish);
        end;
        exit;
    end;
    position := start;
    finish := start;
    while (position < length) and (source[position] = '#') do begin
        while (position < length) and not (source[position] in [#10, #13]) do inc(position);
        finish := position;
        if (position < length) and (source[position] = #13) then inc(position);
        if (position < length) and (source[position] = #10) then inc(position);
        while (position < length) and (source[position] in [' ', #9]) do inc(position);
    end;
    if finish > start then LeadingHelp := CopyComment(arena, @source[start], finish - start, true);
end;

function TrailingHelp(var arena : TAshArena; source : PChar; length : uint32) : PChar;
var
    finish    : uint32;
    start     : uint32;
    lineStart : uint32;
    marker    : uint32;
    gap       : uint32;

begin
    TrailingHelp := nil;
    if source = nil then exit;
    finish := length;
    gap := 0;
    while (finish > 0) and (source[finish - 1] in [' ', #9, #10, #13]) do begin
        if source[finish - 1] = #10 then inc(gap)
        else if (source[finish - 1] = #13) and ((finish = length) or (source[finish] <> #10)) then inc(gap);
        dec(finish);
    end;
    if (finish < 2) or (gap > 2) then exit;
    if (source[finish - 2] = '#') and (source[finish - 1] = '>') then begin
        dec(finish, 2);
        start := finish;
        while start >= 2 do begin
            if (source[start - 2] = '<') and (source[start - 1] = '#') then exit(CopyComment(arena, @source[start], finish - start, false));
            dec(start);
        end;
        exit;
    end;
    start := finish;
    lineStart := finish;
    repeat
        while (lineStart > 0) and not (source[lineStart - 1] in [#10, #13]) do dec(lineStart);
        marker := lineStart;
        while (marker < finish) and (source[marker] in [' ', #9]) do inc(marker);
        if (marker >= finish) or (source[marker] <> '#') then break;
        start := lineStart;
        if lineStart = 0 then break;
        dec(lineStart);
        if (lineStart > 0) and (source[lineStart] = #10) and (source[lineStart - 1] = #13) then dec(lineStart);
        if (lineStart > 0) and (source[lineStart - 1] in [#10, #13]) then break;
    until false;
    if start < finish then TrailingHelp := CopyComment(arena, @source[start], finish - start, true);
end;

procedure FreeHelp(var arena : TAshArena; first : PAshHelpSection);
var
    section : PAshHelpSection;

begin
    while first <> nil do begin
        section := first;
        first := first^.Next;
        ArenaFree(arena, section^.Name);
        ArenaFree(arena, section^.Text);
        ArenaFree(arena, section);
    end;
end;

function SetSectionText(var arena : TAshArena; section : PAshHelpSection; source : PChar; start, finish : uint32) : Boolean;
begin
    while (start < finish) and (source[start] in [' ', #9, #10, #13]) do inc(start);
    while (finish > start) and (source[finish - 1] in [' ', #9, #10, #13]) do dec(finish);
    section^.Text := CopySpan(arena, @source[start], finish - start);
    SetSectionText := section^.Text <> nil;
end;

function ParseHelp(var arena : TAshArena; source : PChar; var first : PAshHelpSection) : Boolean;
var
    last     : PAshHelpSection;
    section  : PAshHelpSection;
    kind     : TAshHelpKind;
    start    : uint32;
    finish   : uint32;
    rest     : uint32;
    textFrom : uint32;
    nameEnd  : uint32;
    length   : uint32;
    success  : Boolean;

begin
    first := nil;
    last := nil;
    start := 0;
    textFrom := 0;
    length := TextLength(source);
    success := true;
    while success and (start < length) do begin
        finish := start;
        while (finish < length) and not (source[finish] in [#10, #13]) do inc(finish);
        kind := ReadHeading(source, start, finish, rest);
        if kind <> hkNone then begin
            if last <> nil then success := SetSectionText(arena, last, source, textFrom, start);
            if not success then break;
            section := PAshHelpSection(ArenaAlloc(arena, SizeOf(TAshHelpSection)));
            if section = nil then begin
                success := false;
                break;
            end;
            section^.Next := nil;
            section^.Kind := kind;
            section^.Name := nil;
            section^.Text := nil;
            if last = nil then first := section else last^.Next := section;
            last := section;
            if kind = hkParameter then begin
                if (rest < finish) and (source[rest] = '-') then inc(rest);
                nameEnd := rest;
                while (nameEnd < finish) and not (source[nameEnd] in [' ', #9]) do inc(nameEnd);
                section^.Name := CopySpan(arena, @source[rest], nameEnd - rest);
                if section^.Name = nil then begin
                    success := false;
                    break;
                end;
                rest := nameEnd;
            end;
            textFrom := rest;
        end;
        start := finish;
        if (start < length) and (source[start] = #13) then inc(start);
        if (start < length) and (source[start] = #10) then inc(start);
    end;
    if success and (last <> nil) then success := SetSectionText(arena, last, source, textFrom, length);
    if not success then begin
        FreeHelp(arena, first);
        first := nil;
    end;
    ParseHelp := success;
end;

function HelpText(first : PAshHelpSection; kind : TAshHelpKind; name : PChar) : PChar;
begin
    while first <> nil do begin
        if (first^.Kind = kind) and ((name = nil) or SameName(first^.Name, name)) then exit(first^.Text);
        first := first^.Next;
    end;
    HelpText := nil;
end;

end.
