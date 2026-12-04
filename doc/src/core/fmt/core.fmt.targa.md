# core.fmt.targa

TGA (Truevision TARGA) image file parser.

## Overview

`core.fmt.targa` decodes uncompressed type-2 true-colour images with 24-bit or 32-bit pixels into BGRA textures. It handles both row and column origins and rejects truncated pixel data.

The panic screen uses this unit for the embedded teapot. The desktop uses it to load and scale wallpapers.

## Dependencies

- `memory.heap` — `kalloc` (via `core.gfx.texture`)
- `core.gfx.texture` — `newTexture`, `PTexture`

## Types

### TTARGAColor / PTARGAColor
```pascal
TTARGAColor = packed record
    b, g, r, a: uint8;
end;
```
A single 32-bit pixel in the TGA source format (BGRA byte order).

### TTARGAHeader / PTARGAHeader
```pascal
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
```
The 18-byte TGA file header. `ImageType` must be `2` (uncompressed true-colour). `PixelDepth` must be `24` or `32`. Pixel data begins immediately after the header plus any optional ID field (`IDLength` bytes).

## Functions and Procedures

`ParseScaled` takes an offset reader, a source length, and target dimensions.
It crops to the target aspect ratio and decodes using one source row at a
time. `ParseScaledBuffer` applies the same scaling to an image already in
memory. The desktop reads smaller wallpapers once and uses an aligned
128 KiB read buffer for larger files.

The decoder copies unscaled, left-origin BGRA rows directly into the
destination texture. Scaled rows use an incremental nearest-neighbour
step to avoid dividing for every output pixel.

### Parse
```pascal
function Parse(buffer : puint8; len : uint32) : PTexture;
```
Parses a TGA image from `len` bytes at `buffer`. Returns a heap-allocated `TTexture` containing the decoded pixel data in BGRA order, or `nil` if:
- `len` is smaller than the header size,
- `ImageType` is not `2`, or
- `PixelDepth` is neither `24` nor `32`.

Vertical orientation is determined by bit 5 of `ImageDescriptor`: `1` = top-to-bottom (stored as-is); `0` = bottom-to-top (rows are flipped during copy).

## Notes

The parser supports 24-bit and 32-bit uncompressed true-colour TGA files. Run-length encoded, colour-mapped, and other image types are rejected.

The output texture uses BGRA byte order matching `TRGB32` (B at the lowest address, then G, R, A). The decoder supplies opaque alpha for 24-bit input. LVGL consumers must use a matching colour format.
