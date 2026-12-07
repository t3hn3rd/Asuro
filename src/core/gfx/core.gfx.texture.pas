unit core.gfx.texture;

interface

uses
    memory.heap,
    core.gfx.color;

type
    TTexture = packed record
        Width  : uint32;
        Height : uint32;
        Size   : uint32;
        Pixels : PRGB32;
    end;
    PTexture = ^TTexture;

function newTexture(width, height : uint32): PTexture;

procedure FitTexture(width, height, maxEdge : uint32; var fittedWidth, fittedHeight : uint32);

implementation

procedure FitTexture(width, height, maxEdge : uint32; var fittedWidth, fittedHeight : uint32);
begin
    fittedWidth := width;
    fittedHeight := height;
    if (width = 0) or (height = 0) or (maxEdge = 0) then begin
        fittedWidth := 0;
        fittedHeight := 0;
    end else if (width > maxEdge) or (height > maxEdge) then begin
        if width >= height then begin
            fittedWidth := maxEdge;
            fittedHeight := uint32(uint64(height) * maxEdge div width);
            if fittedHeight = 0 then fittedHeight := 1;
        end else begin
            fittedHeight := maxEdge;
            fittedWidth := uint32(uint64(width) * maxEdge div height);
            if fittedWidth = 0 then fittedWidth := 1;
        end;
    end;
end;


function newTexture(width, height : uint32): PTexture;
var
    texture : PTexture;

begin
    newTexture := nil;
    texture := PTexture(kalloc(sizeof(TTexture)));
    if texture = nil then exit;
    texture^.Pixels := PRGB32(kalloc(width * height * sizeof(TRGB32)));
    if texture^.Pixels = nil then begin
        kfree(void(texture));
        exit;
    end;
    texture^.Width := width;
    texture^.Height := height;
    texture^.Size := width * height;
    newTexture := texture;
end;

end.
