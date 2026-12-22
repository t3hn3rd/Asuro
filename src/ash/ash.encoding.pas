unit ash.encoding;

interface

uses
    ash.memory,
    ash.values,
    ash.host;

type
    TAshEncodedBytes = array[0..3] of uint8;
    TAshDecodedScalars = record
        Count   : uint32;
        Scalars : array[0..1] of uint32;
    end;
    TAshDecoder = record
        Kind          : TAshEncodingKind;
        Pending       : uint32;
        Code          : uint32;
        Minimum       : uint32;
        HighSurrogate : uint32;
    end;

function ParseEncoding(name : PChar; var kind : TAshEncodingKind; var bom : Boolean) : Boolean;
function ResolveEncoding(value : PAshValue; name : PChar; var kind : TAshEncodingKind; var bom : Boolean) : Boolean;
function EncodingCodePage(kind : TAshEncodingKind) : uint32;
function EncodingWebName(kind : TAshEncodingKind) : PChar;
function EncodingPreamble(kind : TAshEncodingKind; var bytes : TAshEncodedBytes) : uint32;
function DetectEncoding(data : PUInt8; length : uint32; var kind : TAshEncodingKind) : uint32;
procedure InitDecoder(var decoder : TAshDecoder; kind : TAshEncodingKind);
function DecodeByte(var decoder : TAshDecoder; byteValue : uint8; var decoded : TAshDecodedScalars) : Boolean;
procedure FinishDecoder(var decoder : TAshDecoder; var decoded : TAshDecodedScalars);
function EncodeScalar(kind : TAshEncodingKind; code : uint32; var bytes : TAshEncodedBytes) : uint32;
function EncodeText(var arena : TAshArena; text : PChar; length : uint32; kind : TAshEncodingKind; bom : Boolean) : PAshValue;
function EncodedByteCount(text : PChar; length : uint32; kind : TAshEncodingKind; var size : uint32) : Boolean;
function DecodeText(var arena : TAshArena; data : PUInt8; length : uint32; kind : TAshEncodingKind; var rejectedNul : Boolean) : PAshValue;
function ReadEncodedText(var arena : TAshArena; var host : TAshHost; path : PChar; kind : TAshEncodingKind; var rejectedNul : Boolean) : PAshValue;
function DetectFileEncoding(var host : TAshHost; path : PChar; var kind : TAshEncodingKind) : Boolean;

implementation

uses
    ash.strings;

function ParseEncoding(name : PChar; var kind : TAshEncodingKind; var bom : Boolean) : Boolean;
begin
    kind := aeUtf8;
    bom := false;
    if (name = nil) or SameName(name, 'utf8') or SameName(name, 'utf8NoBOM') then exit(true);
    bom := true;
    if SameName(name, 'utf8BOM') or SameName(name, 'utf-8') or SameName(name, '65001') then exit(true);
    if SameName(name, 'ascii') or SameName(name, 'us-ascii') or SameName(name, '20127') then begin
        kind := aeAscii;
        bom := false;
    end else if SameName(name, 'unicode') or SameName(name, 'utf16') or SameName(name, 'utf-16') or SameName(name, 'utf16le') or SameName(name, 'utf-16le') or SameName(name, '1200') then kind := aeUtf16LE
    else if SameName(name, 'bigendianunicode') or SameName(name, 'utf16be') or SameName(name, 'utf-16be') or SameName(name, '1201') then kind := aeUtf16BE
    else if SameName(name, 'utf32') or SameName(name, 'utf-32') or SameName(name, 'utf32le') or SameName(name, 'utf-32le') or SameName(name, '12000') then kind := aeUtf32LE
    else if SameName(name, 'bigendianutf32') or SameName(name, 'utf32be') or SameName(name, 'utf-32be') or SameName(name, '12001') then kind := aeUtf32BE
    else exit(false);
    ParseEncoding := true;
end;

function ResolveEncoding(value : PAshValue; name : PChar; var kind : TAshEncodingKind; var bom : Boolean) : Boolean;
begin
    if (value <> nil) and (value^.Kind = avEncoding) then begin
        kind := value^.EncodingKind;
        bom := value^.EncodingBom;
        exit(true);
    end;
    ResolveEncoding := ParseEncoding(name, kind, bom);
end;

function EncodingCodePage(kind : TAshEncodingKind) : uint32;
begin
    case kind of
        aeUtf8: EncodingCodePage := 65001;
        aeAscii: EncodingCodePage := 20127;
        aeUtf16LE: EncodingCodePage := 1200;
        aeUtf16BE: EncodingCodePage := 1201;
        aeUtf32LE: EncodingCodePage := 12000;
        aeUtf32BE: EncodingCodePage := 12001;
    end;
end;

function EncodingWebName(kind : TAshEncodingKind) : PChar;
begin
    case kind of
        aeUtf8: EncodingWebName := 'utf-8';
        aeAscii: EncodingWebName := 'us-ascii';
        aeUtf16LE: EncodingWebName := 'utf-16';
        aeUtf16BE: EncodingWebName := 'utf-16BE';
        aeUtf32LE: EncodingWebName := 'utf-32';
        aeUtf32BE: EncodingWebName := 'utf-32BE';
    end;
end;

function EncodingPreamble(kind : TAshEncodingKind; var bytes : TAshEncodedBytes) : uint32;
begin
    case kind of
        aeUtf8: begin
            bytes[0] := $EF;
            bytes[1] := $BB;
            bytes[2] := $BF;
            exit(3);
        end;
        aeAscii: exit(0);
        aeUtf16LE, aeUtf16BE: begin
            if kind = aeUtf16LE then begin
                bytes[0] := $FF;
                bytes[1] := $FE;
            end else begin
                bytes[0] := $FE;
                bytes[1] := $FF;
            end;
            exit(2);
        end;
        aeUtf32LE, aeUtf32BE: begin
            if kind = aeUtf32LE then begin
                bytes[0] := $FF;
                bytes[1] := $FE;
                bytes[2] := 0;
                bytes[3] := 0;
            end else begin
                bytes[0] := 0;
                bytes[1] := 0;
                bytes[2] := $FE;
                bytes[3] := $FF;
            end;
            exit(4);
        end;
    end;
end;

function DetectEncoding(data : PUInt8; length : uint32; var kind : TAshEncodingKind) : uint32;
begin
    DetectEncoding := 0;
    if (data = nil) or (length < 2) then exit;
    if length >= 4 then begin
        if (data[0] = $FF) and (data[1] = $FE) and (data[2] = 0) and (data[3] = 0) then begin
            kind := aeUtf32LE;
            exit(4);
        end;
        if (data[0] = 0) and (data[1] = 0) and (data[2] = $FE) and (data[3] = $FF) then begin
            kind := aeUtf32BE;
            exit(4);
        end;
    end;
    if (length >= 3) and (data[0] = $EF) and (data[1] = $BB) and (data[2] = $BF) then begin
        kind := aeUtf8;
        exit(3);
    end;
    if (data[0] = $FF) and (data[1] = $FE) then begin
        kind := aeUtf16LE;
        exit(2);
    end;
    if (data[0] = $FE) and (data[1] = $FF) then begin
        kind := aeUtf16BE;
        exit(2);
    end;
end;

procedure InitDecoder(var decoder : TAshDecoder; kind : TAshEncodingKind);
begin
    decoder.Kind := kind;
    decoder.Pending := 0;
    decoder.Code := 0;
    decoder.Minimum := 0;
    decoder.HighSurrogate := 0;
end;

procedure PushScalar(var decoded : TAshDecodedScalars; code : uint32);
begin
    if (code > $10FFFF) or ((code >= $D800) and (code <= $DFFF)) then code := $FFFD;
    decoded.Scalars[decoded.Count] := code;
    inc(decoded.Count);
end;

procedure DecodeUtf8Byte(var decoder : TAshDecoder; byteValue : uint8; var decoded : TAshDecodedScalars);
begin
    if decoder.Pending <> 0 then begin
        if (byteValue and $C0) = $80 then begin
            decoder.Code := (decoder.Code shl 6) or (byteValue and $3F);
            dec(decoder.Pending);
            if decoder.Pending = 0 then begin
                if decoder.Code < decoder.Minimum then decoder.Code := $FFFD;
                PushScalar(decoded, decoder.Code);
            end;
            exit;
        end;
        decoder.Pending := 0;
        PushScalar(decoded, $FFFD);
    end;
    if byteValue < $80 then PushScalar(decoded, byteValue)
    else if (byteValue >= $C2) and (byteValue <= $DF) then begin
        decoder.Code := byteValue and $1F;
        decoder.Pending := 1;
        decoder.Minimum := $80;
    end else if (byteValue >= $E0) and (byteValue <= $EF) then begin
        decoder.Code := byteValue and $0F;
        decoder.Pending := 2;
        decoder.Minimum := $800;
    end else if (byteValue >= $F0) and (byteValue <= $F4) then begin
        decoder.Code := byteValue and 7;
        decoder.Pending := 3;
        decoder.Minimum := $10000;
    end else PushScalar(decoded, $FFFD);
end;

procedure DecodeUtf16Unit(var decoder : TAshDecoder; code : uint32; var decoded : TAshDecodedScalars);
begin
    if decoder.HighSurrogate <> 0 then begin
        if (code >= $DC00) and (code <= $DFFF) then begin
            PushScalar(decoded, $10000 + ((decoder.HighSurrogate - $D800) shl 10) + code - $DC00);
            decoder.HighSurrogate := 0;
            exit;
        end;
        decoder.HighSurrogate := 0;
        PushScalar(decoded, $FFFD);
    end;
    if (code >= $D800) and (code <= $DBFF) then decoder.HighSurrogate := code
    else PushScalar(decoded, code);
end;

function DecodeByte(var decoder : TAshDecoder; byteValue : uint8; var decoded : TAshDecodedScalars) : Boolean;
var
    width : uint32;
    index : uint32;

begin
    decoded.Count := 0;
    case decoder.Kind of
        aeAscii: begin
            if byteValue > 127 then byteValue := Ord('?');
            PushScalar(decoded, byteValue);
        end;
        aeUtf8: DecodeUtf8Byte(decoder, byteValue, decoded);
        else begin
            width := 2;
            if decoder.Kind in [aeUtf32LE, aeUtf32BE] then width := 4;
            if decoder.Pending = 0 then decoder.Code := 0;
            if decoder.Kind in [aeUtf16LE, aeUtf32LE] then decoder.Code := decoder.Code or (uint32(byteValue) shl (decoder.Pending * 8))
            else decoder.Code := (decoder.Code shl 8) or byteValue;
            inc(decoder.Pending);
            if decoder.Pending = width then begin
                decoder.Pending := 0;
                if width = 2 then DecodeUtf16Unit(decoder, decoder.Code, decoded)
                else PushScalar(decoded, decoder.Code);
            end;
        end;
    end;
    index := 0;
    while index < decoded.Count do begin
        if decoded.Scalars[index] = 0 then exit(false);
        inc(index);
    end;
    DecodeByte := true;
end;

procedure FinishDecoder(var decoder : TAshDecoder; var decoded : TAshDecodedScalars);
begin
    decoded.Count := 0;
    if decoder.HighSurrogate <> 0 then PushScalar(decoded, $FFFD);
    if decoder.Pending <> 0 then PushScalar(decoded, $FFFD);
    decoder.Pending := 0;
    decoder.HighSurrogate := 0;
end;

function EncodeScalar(kind : TAshEncodingKind; code : uint32; var bytes : TAshEncodedBytes) : uint32;
var
    first  : uint32;
    second : uint32;
    index  : uint32;
    shift  : uint32;

begin
    case kind of
        aeAscii: begin
            if code > 127 then code := Ord('?');
            bytes[0] := uint8(code);
            exit(1);
        end;
        aeUtf8: begin
            if code < $80 then begin
                bytes[0] := uint8(code);
                exit(1);
            end;
            if code < $800 then begin
                bytes[0] := uint8($C0 or (code shr 6));
                bytes[1] := uint8($80 or (code and $3F));
                exit(2);
            end;
            if code < $10000 then begin
                bytes[0] := uint8($E0 or (code shr 12));
                bytes[1] := uint8($80 or ((code shr 6) and $3F));
                bytes[2] := uint8($80 or (code and $3F));
                exit(3);
            end;
            bytes[0] := uint8($F0 or (code shr 18));
            bytes[1] := uint8($80 or ((code shr 12) and $3F));
            bytes[2] := uint8($80 or ((code shr 6) and $3F));
            bytes[3] := uint8($80 or (code and $3F));
            exit(4);
        end;
        aeUtf16LE, aeUtf16BE: begin
            first := code;
            second := 0;
            if code >= $10000 then begin
                dec(code, $10000);
                first := $D800 or (code shr 10);
                second := $DC00 or (code and $3FF);
            end;
            if kind = aeUtf16LE then begin
                bytes[0] := uint8(first);
                bytes[1] := uint8(first shr 8);
                bytes[2] := uint8(second);
                bytes[3] := uint8(second shr 8);
            end else begin
                bytes[0] := uint8(first shr 8);
                bytes[1] := uint8(first);
                bytes[2] := uint8(second shr 8);
                bytes[3] := uint8(second);
            end;
            if second = 0 then exit(2);
            exit(4);
        end;
        aeUtf32LE, aeUtf32BE: begin
            for index := 0 to 3 do begin
                if kind = aeUtf32LE then shift := index * 8 else shift := (3 - index) * 8;
                bytes[index] := uint8(code shr shift);
            end;
            exit(4);
        end;
    end;
end;

function AppendScalars(var decoded : TAshDecodedScalars; kind : TAshEncodingKind; target : PUInt8; var used : uint32) : Boolean;
var
    index : uint32;
    size  : uint32;
    byteIndex : uint32;
    bytes : TAshEncodedBytes;

begin
    index := 0;
    while index < decoded.Count do begin
        size := EncodeScalar(kind, decoded.Scalars[index], bytes);
        if size > High(uint32) - used then exit(false);
        if target <> nil then
            for byteIndex := 0 to size - 1 do target[used + byteIndex] := bytes[byteIndex];
        inc(used, size);
        inc(index);
    end;
    AppendScalars := true;
end;

function Transcode(data : PUInt8; length : uint32; fromKind, toKind : TAshEncodingKind; target : PUInt8; var used : uint32; var rejectedNul : Boolean) : Boolean;
var
    decoder : TAshDecoder;
    decoded : TAshDecodedScalars;
    index   : uint32;

begin
    used := 0;
    rejectedNul := false;
    InitDecoder(decoder, fromKind);
    index := 0;
    while index < length do begin
        if not DecodeByte(decoder, data[index], decoded) then begin
            rejectedNul := true;
            exit(false);
        end;
        if not AppendScalars(decoded, toKind, target, used) then exit(false);
        inc(index);
    end;
    FinishDecoder(decoder, decoded);
    Transcode := AppendScalars(decoded, toKind, target, used);
end;

function EncodeText(var arena : TAshArena; text : PChar; length : uint32; kind : TAshEncodingKind; bom : Boolean) : PAshValue;
var
    size     : uint32;
    prefix   : uint32;
    index    : uint32;
    bytes    : TAshEncodedBytes;
    value    : PAshValue;
    rejectedNul : Boolean;

begin
    EncodeText := nil;
    if not Transcode(PUInt8(text), length, aeUtf8, kind, nil, size, rejectedNul) then exit;
    prefix := 0;
    if bom then prefix := EncodingPreamble(kind, bytes);
    if prefix > High(uint32) - size then exit;
    value := NewBytes(arena, nil, size + prefix);
    if value = nil then exit;
    index := 0;
    while index < prefix do begin
        value^.Bytes[index] := bytes[index];
        inc(index);
    end;
    if size <> 0 then
        if not Transcode(PUInt8(text), length, aeUtf8, kind, @value^.Bytes[prefix], size, rejectedNul) then begin
            ReleaseValue(arena, value);
            exit;
        end;
    EncodeText := value;
end;

function EncodedByteCount(text : PChar; length : uint32; kind : TAshEncodingKind; var size : uint32) : Boolean;
var
    rejectedNul : Boolean;

begin
    EncodedByteCount := Transcode(PUInt8(text), length, aeUtf8, kind, nil, size, rejectedNul);
end;

function DecodeText(var arena : TAshArena; data : PUInt8; length : uint32; kind : TAshEncodingKind; var rejectedNul : Boolean) : PAshValue;
var
    size : uint32;
    text : PChar;

begin
    DecodeText := nil;
    if not Transcode(data, length, kind, aeUtf8, nil, size, rejectedNul) or (size = High(uint32)) then exit;
    text := PChar(ArenaAlloc(arena, size + 1));
    if text = nil then exit;
    if Transcode(data, length, kind, aeUtf8, PUInt8(text), size, rejectedNul) then begin
        text[size] := #0;
        DecodeText := NewText(arena, text);
    end;
    ArenaFree(arena, text);
end;

function ReadEncodedText(var arena : TAshArena; var host : TAshHost; path : PChar; kind : TAshEncodingKind; var rejectedNul : Boolean) : PAshValue;
var
    text   : TAshText;
    prefix : uint32;

begin
    ReadEncodedText := nil;
    rejectedNul := false;
    if (host.LoadText = nil) or not host.LoadText(host.Context, path, arena, text) then exit;
    prefix := DetectEncoding(PUInt8(text.Data), text.Length, kind);
    ReadEncodedText := DecodeText(arena, PUInt8(PtrUInt(text.Data) + prefix), text.Length - prefix, kind, rejectedNul);
    ArenaFree(arena, text.Data);
end;

function DetectFileEncoding(var host : TAshHost; path : PChar; var kind : TAshEncodingKind) : Boolean;
var
    stream : TAshFileStream;
    bytes  : TAshEncodedBytes;
    used   : uint32;
    count  : uint32;

begin
    DetectFileEncoding := false;
    if (host.OpenStream = nil) or (host.ReadStream = nil) or (host.CloseStream = nil) then exit;
    if not host.OpenStream(host.Context, path, afmRead, stream) then exit;
    used := 0;
    while used < SizeOf(bytes) do begin
        count := host.ReadStream(host.Context, stream, @bytes[used], SizeOf(bytes) - used);
        if count = 0 then break;
        inc(used, count);
        if stream.ZeroOffset then break;
    end;
    host.CloseStream(host.Context, stream);
    DetectEncoding(@bytes[0], used, kind);
    DetectFileEncoding := true;
end;

end.
