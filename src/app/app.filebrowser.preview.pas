unit app.filebrowser.preview;

interface

uses
    core.gfx.texture;

const
    ThumbnailEdge = 176;
    ThumbnailSlots = 8;

type
    { LVGL 9 image descriptor, with a top-down ARGB8888 pixel buffer. }
    TThumbnailImage = packed record
        Magic, ColourFormat                    : uint8;
        Flags, Width, Height, Stride, Reserved : uint16;
        DataSize                               : uint32;
        Data, ReservedPointer                  : pointer;
    end;
    PThumbnail = ^TThumbnail;
    TThumbnail = record
        Image : TThumbnailImage;
        Path  : pchar;
    end;
    TThumbnailCache = array[0..ThumbnailSlots - 1] of PThumbnail;

function HasImagePreview(path : pchar): boolean;
function LoadThumbnail(path : pchar): PThumbnail;
procedure FreeThumbnail(item : PThumbnail);
function FindThumbnail(var cache : TThumbnailCache; path : pchar): PThumbnail;
procedure CacheThumbnail(var cache : TThumbnailCache; item : PThumbnail);
procedure ClearThumbnails(var cache : TThumbnailCache);
procedure UnitTest;

implementation

uses
    driver.storage.vfs,
    driver.storage.vfs.types,
    driver.storage.types,
    core.strings,
    core.strings.helpers,
    core.util,
    core.fmt.png,
    core.fmt.targa,
    memory.heap,
    test.harness;

const
    MaxBufferedTarga = 8 * 1024 * 1024;
    MaxPNGFileSize = 16 * 1024 * 1024;

procedure lv_image_cache_drop(source : pointer); cdecl; external;

function HasImagePreview(path : pchar): boolean;
var
    ext : pchar;

begin
    ext := getFileExtension(path);
    HasImagePreview := (ext <> nil) and (stringEqualsCI(ext, '.png') or stringEqualsCI(ext, '.tga'));
end;

function ReadImage(context : pointer; offset : uint32; buffer : puint8; length : uint32): uint32;
begin
    ReadImage := ReadFile(TFileHandle(context), offset, buffer, length);
end;

function ScalePNG(source : PTexture): PTexture;
var
    width, height, x, y, row : uint32;
    scaled                   : PTexture;

begin
    FitTexture(source^.Width, source^.Height, ThumbnailEdge, width, height);
    if (width = source^.Width) and (height = source^.Height) then exit(source);
    scaled := newTexture(width, height);
    if scaled <> nil then
        for y := 0 to height - 1 do begin
        row := ((y * source^.Height) div height) * source^.Width;
        for x := 0 to width - 1 do
                scaled^.Pixels[y * width + x] := source^.Pixels[row + (x * source^.Width) div width];
    end;
    kfree(void(source^.Pixels));
    kfree(void(source));
    ScalePNG := scaled;
end;

function ReadPNG(handle : TFileHandle; size : uint32): PTexture;
var
    bytes   : puint8;
    texture : PTexture;

begin
    ReadPNG := nil;
    if (size = 0) or (size > MaxPNGFileSize) then exit;
    bytes := puint8(kalloc(size));
    if bytes = nil then exit;
    texture := nil;
    if ReadFile(handle, 0, bytes, size) = size then texture := core.fmt.png.Parse(bytes, size);
    kfree(void(bytes));
    if texture <> nil then ReadPNG := ScalePNG(texture);
end;

function MakeThumbnail(path : pchar; texture : PTexture): PThumbnail;
var
    item   : PThumbnail;
    length : uint32;

begin
    item := PThumbnail(kalloc(sizeof(TThumbnail)));
    if item <> nil then begin
        length := stringSize(path) + 1;
        item^.Path := pchar(kalloc(length));
        if item^.Path <> nil then begin
            memcpy(uint32(path), uint32(item^.Path), length);
            item^.Image.Magic := $19;
            item^.Image.ColourFormat := $10;
            item^.Image.Flags := 0;
            item^.Image.Width := texture^.Width;
            item^.Image.Height := texture^.Height;
            item^.Image.Stride := texture^.Width * 4;
            item^.Image.Reserved := 0;
            item^.Image.DataSize := texture^.Size * 4;
            item^.Image.Data := texture^.Pixels;
            item^.Image.ReservedPointer := nil;
            kfree(void(texture));
            exit(item);
        end;
        kfree(void(item));
    end;
    kfree(void(texture^.Pixels));
    kfree(void(texture));
    MakeThumbnail := nil;
end;

function ReadTarga(handle : TFileHandle; size : uint32): PTexture;
var
    bytes : puint8;

begin
    ReadTarga := nil;
    if size < sizeof(TTARGAHeader) then exit;
    if size <= MaxBufferedTarga then begin
        bytes := puint8(kalloc(size));
        if bytes <> nil then begin
            if ReadFile(handle, 0, bytes, size) = size then
                ReadTarga := ParseThumbnailBuffer(bytes, size, ThumbnailEdge);
            kfree(void(bytes));
            exit;
        end;
    end;
    ReadTarga := ParseThumbnail(@ReadImage, pointer(handle), size, ThumbnailEdge);
end;

function LoadThumbnail(path : pchar): PThumbnail;
var
    handle  : TFileHandle;
    size    : uint32;
    texture : PTexture;

begin
    LoadThumbnail := nil;
    if not HasImagePreview(path) then exit;
    handle := OpenFile(path, omRead, nil);
    if handle = 0 then exit;
    texture := nil;
    if FileSizeFromHandle(handle, size) = eNone then begin
        if stringEqualsCI(getFileExtension(path), '.tga') then
            texture := ReadTarga(handle, size)
        else texture := ReadPNG(handle, size);
    end;
    CloseFile(handle);
    if texture <> nil then LoadThumbnail := MakeThumbnail(path, texture);
end;

procedure FreeThumbnail(item : PThumbnail);
begin
    if item = nil then exit;
    kfree(void(item^.Image.Data));
    kfree(void(item^.Path));
    kfree(void(item));
end;

{ Only the GUI owns these slots. Detach the widget before evicting its source. }
procedure DropThumbnail(item : PThumbnail);
begin
    if item = nil then exit;
    lv_image_cache_drop(@item^.Image);
    FreeThumbnail(item);
end;

function FindThumbnail(var cache : TThumbnailCache; path : pchar): PThumbnail;
var
    index : uint32;
    item  : PThumbnail;

begin
    for index := 0 to ThumbnailSlots - 1 do begin
        item := cache[index];
        if item = nil then break;
        if stringEquals(item^.Path, path) then begin
            if index > 0 then System.Move(cache[0], cache[1], index * sizeof(PThumbnail));
            cache[0] := item;
            exit(item);
        end;
    end;
    FindThumbnail := nil;
end;

procedure CacheThumbnail(var cache : TThumbnailCache; item : PThumbnail);
begin
    DropThumbnail(cache[ThumbnailSlots - 1]);
    System.Move(cache[0], cache[1], (ThumbnailSlots - 1) * sizeof(PThumbnail));
    cache[0] := item;
end;

procedure ClearThumbnails(var cache : TThumbnailCache);
var
    index : uint32;

begin
    for index := 0 to ThumbnailSlots - 1 do begin
        DropThumbnail(cache[index]);
        cache[index] := nil;
    end;
end;

procedure UnitTest;
var
    context : TTestContext;
    cache   : TThumbnailCache;
    index   : uint32;
    name    : array[0..1] of char;
    image   : PTexture;
    item    : PThumbnail;

begin
    test.harness.Start(@context, 'app.filebrowser.preview');
    test.harness.Assert(@context, HasImagePreview('/file.PNG') and HasImagePreview('/file.TgA')
        and not HasImagePreview('/dir.png/file'), 'recognize supported image suffixes');
    image := newTexture(352, 88);
    image^.Pixels[2].A := 73;
    image := ScalePNG(image);
    test.harness.Assert(@context, (image^.Width = 176) and (image^.Height = 44) and
        (image^.Pixels[1].A = 73), 'downsample without cropping or dropping alpha');
    memset(uint32(@cache), 0, sizeof(cache));
    CacheThumbnail(cache, MakeThumbnail('a', image));
    name[1] := #0;
    for index := 1 to ThumbnailSlots - 1 do begin
        name[0] := char(ord('a') + index);
        CacheThumbnail(cache, MakeThumbnail(@name[0], newTexture(1, 1)));
    end;
    item := FindThumbnail(cache, 'a');
    CacheThumbnail(cache, MakeThumbnail('new', newTexture(1, 1)));
    test.harness.Assert(@context, (item <> nil) and (FindThumbnail(cache, 'a') = item)
        and (FindThumbnail(cache, 'b') = nil), 'cache hit survives least-recently-used eviction');
    ClearThumbnails(cache);
    test.harness.Assert(@context, FindThumbnail(cache, 'a') = nil, 'refresh releases cached thumbnails');
    test.harness.Finish(@context);
end;

end.
