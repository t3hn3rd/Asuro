unit ash.version;

interface

const
    ASH_VERSION_MAJOR = 1;
    ASH_VERSION_MINOR = 25;
    ASH_VERSION_PATCH = 2;

type
    TAshVersionBuffer = array[0..32] of char;

function VersionText(var buffer : TAshVersionBuffer) : PChar;

implementation

uses
    ash.strings;

function VersionText(var buffer : TAshVersionBuffer) : PChar;
var
    components : array[0..2] of uint32;
    digits     : array[0..10] of char;
    index      : uint32;
    offset     : uint32;
    text       : PChar;

begin
    components[0] := ASH_VERSION_MAJOR;
    components[1] := ASH_VERSION_MINOR;
    components[2] := ASH_VERSION_PATCH;
    offset := 0;
    for index := 0 to High(components) do begin
        if index <> 0 then begin
            buffer[offset] := '.';
            inc(offset);
        end;
        text := UInt32Text(components[index], @digits[0]);
        while text^ <> #0 do begin
            buffer[offset] := text^;
            inc(offset);
            inc(text);
        end;
    end;
    buffer[offset] := #0;
    VersionText := @buffer[0];
end;

end.
