// Copyright 2026 Aaron Hance
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// http://www.apache.org/licenses/LICENSE-2.0
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

{
    Decode Targa images into kernel textures.

    @author(Aaron Hance <ah@aaronhance.me>)
}
unit core.fmt.targa;

interface

uses
    memory.heap, core.gfx.texture;

type
    TTARGAColor = packed record
      b, g, r, a: uint8;
    end;
    PTARGAColor = ^TTARGAColor;

    TTARGAHeader = packed record
        IDLength: uint8;
        ColorMapType: uint8;
        ImageType: uint8;
        ColorMapOrigin: uint16;
        ColorMapLength: uint16;
        ColorMapDepth: uint8;
        XOrigin: uint16;
        YOrigin: uint16;
        Width: uint16;
        Height: uint16;
        PixelDepth: uint8;
        ImageDescriptor: uint8;
    end;
    PTARGAHeader = ^TTARGAHeader;

Function Parse(buffer : puint8; len : uint32) : PTexture;

implementation

Function Parse(buffer : puint8; len : uint32) : PTexture;
var
    header : PTARGAHeader;
    src    : PTARGAColor;
    tex    : PTexture;
    x, y   : uint32;
    dstRow : uint32;
    topDown: boolean;

begin
    Parse := nil;
    if len < sizeof(TTARGAHeader) then exit;

    header := PTARGAHeader(buffer);
    if (header^.ImageType <> 2) or (header^.PixelDepth <> 32) then exit;

    { Pixel data starts after the 18-byte header + any ID field. }
    src := PTARGAColor(buffer + sizeof(TTARGAHeader) + header^.IDLength);

    { Bit 5 of ImageDescriptor: 1 = top-to-bottom, 0 = bottom-to-top. }
    topDown := (header^.ImageDescriptor AND $20) <> 0;

    tex := core.gfx.texture.newTexture(header^.Width, header^.Height);

    if tex = nil then exit;

    for y := 0 to header^.Height - 1 do begin
        { Flip vertically when origin is bottom-left (the TGA default). }
        if topDown then
            dstRow := y
        else
            dstRow := (header^.Height - 1) - y;

        for x := 0 to header^.Width - 1 do begin
            tex^.Pixels[dstRow * header^.Width + x].b := src^.b;
            tex^.Pixels[dstRow * header^.Width + x].g := src^.g;
            tex^.Pixels[dstRow * header^.Width + x].r := src^.r;
            tex^.Pixels[dstRow * header^.Width + x].a := src^.a;
            Inc(src);
        end;
    end;

    Parse := tex;
end;

end.
