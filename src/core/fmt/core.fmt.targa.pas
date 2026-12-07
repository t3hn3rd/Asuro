unit core.fmt.targa;

interface

uses
    memory.heap,
    core.gfx.texture,
    core.gfx.color;

type
    TTARGAColor = packed record
        b, g, r, a : uint8;
    end;
    PTARGAColor = ^TTARGAColor;

    TTARGAHeader = packed record
        IDLength        : uint8;
        ColorMapType    : uint8;
        ImageType       : uint8;
        ColorMapOrigin  : uint16;
        ColorMapLength  : uint16;
        ColorMapDepth   : uint8;
        XOrigin         : uint16;
        YOrigin         : uint16;
        Width           : uint16;
        Height          : uint16;
        PixelDepth      : uint8;
        ImageDescriptor : uint8;
    end;
    PTARGAHeader = ^TTARGAHeader;

{ The reader copies exactly length bytes and returns the number copied. }
type
    TTargaRead = function(context : Pointer; offset : uint32;
                          buffer : PUInt8; length : uint32) : uint32;

function Parse(buffer : PUInt8; len : uint32): PTexture;
function ParseScaledBuffer(buffer : PUInt8; len, width, height : uint32): PTexture;
{ Decode with one source row in memory and crop to the output aspect ratio. }
function ParseScaled(reader : TTargaRead; context : Pointer; len, width, height : uint32): PTexture;
function ParseThumbnail(reader : TTargaRead; context : Pointer; len, maxEdge : uint32): PTexture;
function ParseThumbnailBuffer(buffer : PUInt8; len, maxEdge : uint32): PTexture;
procedure UnitTest;

implementation

uses
    test.harness;

{$POINTERMATH ON}

function Decode(reader : TTargaRead; context : Pointer; len, destWidth, destHeight : uint32; fit : boolean): PTexture;
var
    header                                          : TTargaHeader;
    width, height, pixelBytes, rowBytes, dataOffset : uint32;
    cropWidth, cropHeight, cropLeft, cropTop        : uint32;
    x, y, sourceX, sourceY, previousY               : uint32;
    stepX, remainderX, fractionX                    : uint32;
    row, pixel                                      : PUInt8;
    texture                                         : PTexture;
    dest                                            : PRGB32;
    directRows, bottomUp, rightToLeft               : Boolean;

begin
    Decode := nil;
    if (not Assigned(reader)) or (len < SizeOf(header)) then Exit;
    if reader(context, 0, @header, SizeOf(header)) <> SizeOf(header) then Exit;
    if (header.ImageType <> 2) or (header.ColorMapType <> 0) then Exit;
    if (header.ImageDescriptor and $C0) <> 0 then Exit;
    if (header.PixelDepth <> 24) and (header.PixelDepth <> 32) then Exit;
    width := header.Width;
    height := header.Height;
    if (width = 0) or (height = 0) then Exit;
    if fit then FitTexture(width, height, destWidth, destWidth, destHeight);
    if destWidth = 0 then destWidth := width;
    if destHeight = 0 then destHeight := height;
    if (destWidth > $FFFF) or (destHeight > $FFFF) then Exit;
    if destHeight > High(uint32) div SizeOf(TRGB32) div destWidth then Exit;

    pixelBytes := header.PixelDepth div 8;
    rowBytes := width * pixelBytes;
    dataOffset := SizeOf(header) + header.IDLength;
    if dataOffset > len then Exit;
    if height > (len - dataOffset) div rowBytes then Exit;

    cropWidth := width;
    cropHeight := height;
    if not fit then begin
        if width * destHeight > height * destWidth then
            cropWidth := (height * destWidth) div destHeight
        else cropHeight := (width * destHeight) div destWidth;
    end;
    if cropWidth = 0 then cropWidth := 1;
    if cropHeight = 0 then cropHeight := 1;
    cropLeft := (width - cropWidth) div 2;
    cropTop := (height - cropHeight) div 2;

    texture := core.gfx.texture.newTexture(destWidth, destHeight);
    if texture = nil then Exit;
    dest := texture^.Pixels;
    bottomUp := (header.ImageDescriptor and $20) = 0;
    rightToLeft := (header.ImageDescriptor and $10) <> 0;
    directRows := (pixelBytes = 4) and (width = destWidth) and (height = destHeight)
        and not rightToLeft;
    row := nil;
    if not directRows then row := PUInt8(kalloc(rowBytes));
    if (row = nil) and not directRows then begin
        kfree(void(texture^.Pixels));
        kfree(void(texture));
        Exit;
    end;
    stepX := cropWidth div destWidth;
    remainderX := cropWidth mod destWidth;
    previousY := High(uint32);
    for y := 0 to destHeight - 1 do begin
        sourceY := cropTop + (y * cropHeight) div destHeight;
        if bottomUp then sourceY := height - 1 - sourceY;
        if directRows or (sourceY <> previousY) then begin
            pixel := row;
            if directRows then pixel := PUInt8(dest);
            if reader(context, dataOffset + sourceY * rowBytes, pixel, rowBytes) <> rowBytes then begin
                kfree(void(texture^.Pixels));
                kfree(void(texture));
                kfree(void(row));
                Exit;
            end;
            previousY := sourceY;
        end;
        if directRows then begin
            Inc(dest, destWidth);
            continue;
        end;
        { Incremental nearest-neighbour mapping, including fractional steps. }
        sourceX := cropLeft;
        fractionX := 0;
        for x := 0 to destWidth - 1 do begin
            pixel := row + sourceX * pixelBytes;
            if rightToLeft then pixel := row + (width - 1 - sourceX) * pixelBytes;
            dest^.B := pixel[0];
            dest^.G := pixel[1];
            dest^.R := pixel[2];
            if pixelBytes = 4 then dest^.A := pixel[3]
            else dest^.A := $FF;
            Inc(dest);
            Inc(sourceX, stepX);
            Inc(fractionX, remainderX);
            if fractionX >= destWidth then begin
                Dec(fractionX, destWidth);
                Inc(sourceX);
            end;
        end;
    end;
    kfree(void(row));
    Decode := texture;
end;

function ReadBuffer(context : Pointer; offset : uint32; buffer : PUInt8; length : uint32): uint32;
begin
    System.Move((PUInt8(context) + offset)^, buffer^, length);
    ReadBuffer := length;
end;

function Parse(buffer : PUInt8; len : uint32): PTexture;
begin
    Parse := nil;
    if buffer <> nil then Parse := Decode(@ReadBuffer, buffer, len, 0, 0, false);
end;

function ParseScaledBuffer(buffer : PUInt8; len, width, height : uint32): PTexture;
begin
    ParseScaledBuffer := nil;
    if buffer <> nil then ParseScaledBuffer := ParseScaled(@ReadBuffer, buffer, len, width, height);
end;

function ParseScaled(reader : TTargaRead; context : Pointer; len, width, height : uint32): PTexture;
begin
    ParseScaled := nil;
    if (width <> 0) and (height <> 0) then
        ParseScaled := Decode(reader, context, len, width, height, false);
end;

function ParseThumbnail(reader : TTargaRead; context : Pointer; len, maxEdge : uint32): PTexture;
begin
    if maxEdge = 0 then exit(nil);
    ParseThumbnail := Decode(reader, context, len, maxEdge, maxEdge, true);
end;

function ParseThumbnailBuffer(buffer : PUInt8; len, maxEdge : uint32): PTexture;
begin
    ParseThumbnailBuffer := nil;
    if buffer <> nil then ParseThumbnailBuffer := ParseThumbnail(@ReadBuffer, buffer, len, maxEdge);
end;

procedure UnitTest;
const
    BottomUp32 : array[0..33] of uint8 = (
        0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 0, 2, 0, 32, 8,
        3, 0, 0, 17, 4, 0, 0, 18, 1, 0, 0, 19, 2, 0, 0, 20
    );
    Wide24 : array[0..38] of uint8 = (
        0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 7, 0, 1, 0, 24, $20,
        1, 0, 0, 2, 0, 0, 3, 0, 0, 4, 0, 0, 5, 0, 0, 6, 0, 0, 7, 0, 0
    );
    RightToLeft24 : array[0..23] of uint8 = (
        0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 0, 1, 0, 24, $30,
        2, 0, 0, 1, 0, 0
    );

var
    context : TTestContext;
    texture : PTexture;

begin
    test.harness.Start(@context, 'core.fmt.targa');
    texture := Parse(@BottomUp32[0], SizeOf(BottomUp32));
    test.harness.Assert(@context, texture <> nil, 'decode unscaled BGRA rows');
    if texture <> nil then begin
        test.harness.Assert(@context, (texture^.Pixels[0].B = 1) and (texture^.Pixels[0].A = 19) and (texture^.Pixels[3].B = 4), 'preserve alpha and flip bottom-up rows');
        kfree(void(texture^.Pixels));
        kfree(void(texture));
    end;

    texture := ParseScaledBuffer(@BottomUp32[0], SizeOf(BottomUp32), 3, 3);
    test.harness.Assert(@context, texture <> nil, 'decode scaled BGRA image');
    if texture <> nil then begin
        test.harness.Assert(@context, (texture^.Pixels[0].B = 1) and (texture^.Pixels[1].B = 1) and (texture^.Pixels[2].B = 2) and (texture^.Pixels[6].B = 3) and (texture^.Pixels[8].B = 4), 'preserve fractional nearest-neighbour mapping');
        kfree(void(texture^.Pixels));
        kfree(void(texture));
    end;

    texture := Parse(@RightToLeft24[0], SizeOf(RightToLeft24));
    test.harness.Assert(@context, texture <> nil, 'decode right-origin BGR image');
    if texture <> nil then begin
        test.harness.Assert(@context, (texture^.Pixels[0].B = 1) and (texture^.Pixels[1].B = 2) and (texture^.Pixels[0].A = $FF), 'reverse columns and supply opaque alpha');
        kfree(void(texture^.Pixels));
        kfree(void(texture));
    end;
    texture := ParseThumbnail(@ReadBuffer, @Wide24[0], SizeOf(Wide24), 2);
    test.harness.Assert(@context, (texture <> nil) and (texture^.Width = 2) and
        (texture^.Height = 1) and (texture^.Pixels[0].B = 1) and (texture^.Pixels[1].B = 4),
        'fit the full panorama instead of cropping its centre');
    if texture <> nil then begin
        kfree(void(texture^.Pixels));
        kfree(void(texture));
    end;
    test.harness.Finish(@context);
end;

end.
