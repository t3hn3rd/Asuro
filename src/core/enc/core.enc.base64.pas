//  Copyright 2021 Angus C
//  Copyright 2026 Aaron Hance
//
//  Licensed under the Apache License, Version 2.0 (the "License");
//  you may not use this file except in compliance with the License.
//  You may obtain a copy of the License at
//
//  http://www.apache.org/licenses/LICENSE-2.0
//
//  Unless required by applicable law or agreed to in writing, software
//  distributed under the License is distributed on an "AS IS" BASIS,
//  WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
//  See the License for the specific language governing permissions and
//  limitations under the License.

{ 
	Include->Base64 - Base64 encode and decode.
	
    @author(Angus C <angus@actm.uk>)
    @author(Aaron Hance <ah@aaronhance.me>)
}

unit core.enc.base64;

interface

uses
    memory.heap,
    core.strings,
    debug.tracer,
    core.util, arch.platform.cpu;

const
    base64_enc_map : array[0..63] of char = ('A','B','C','D','E',
                     'F','G','H','I','J','K','L','M','N','O','P',
                     'Q','R','S','T','U','V','W','X','Y','Z','a',
                     'b','c','d','e','f','g','h','i','j','k','l',
                     'm','n','o','p','q','r','s','t','u','v','w',
                     'x','y','z','0','1','2','3','4','5','6','7',
                     '8','9','+','/');

function b64_encode(src : PuInt8; len : uInt32; out_len : PuInt32) : PuInt8;
function b64_decode(src : PuInt8; len : uInt32; out_len : PuInt32) : PuInt8;

function b64_encode_str(src : PChar) : PChar;
function b64_decode_str(src : PChar) : PChar;

implementation

function b64_encode(src : PuInt8; len : uInt32; out_len : PuInt32) : PuInt8;
var
    encodedBytes, bytesWithLines: uint64;
    line_len, remaining: uint32;
    b64in, b64pos, output: PuInt8;
begin
    b64_encode := nil;
    if out_len <> nil then out_len^ := 0;
    if (src = nil) and (len <> 0) then exit;
    encodedBytes := ((uint64(len) + 2) div 3) * 4;
    bytesWithLines := encodedBytes + (encodedBytes + 71) div 72;
    if bytesWithLines >= High(uint32) then exit;
    output := PuInt8(tryAlloc(SizeUInt(bytesWithLines + 1)));
    if output = nil then exit;
    remaining := len;
    b64in  := src;
    b64pos := output;
    line_len := 0;
    while remaining >= 3 do begin
        b64pos^ := uInt8(base64_enc_map[b64in[0] shr 2]);
        inc(b64pos);
        b64pos^ := uInt8(base64_enc_map[((b64in[0] and $03) shl 4) or (b64in[1] shr 4)]);
        inc(b64pos);
        b64pos^ := uInt8(base64_enc_map[((b64in[1] and $0F) shl 2) or (b64in[2] shr 6)]);
        inc(b64pos);
        b64pos^ := uInt8(base64_enc_map[b64in[2] and $3F]);
        inc(b64pos);
        inc(b64in, 3);
        dec(remaining, 3);
        inc(line_len, 4);
        if line_len = 72 then begin
            line_len := 0;
            b64pos^ := $0A;
            inc(b64pos);
        end;
    end;

    if remaining > 0 then begin
        b64pos^ := uInt8(base64_enc_map[b64in[0] shr 2]);
        inc(b64pos);
        if remaining = 1 then begin
            b64pos^ := uInt8(base64_enc_map[((b64in[0] and $03) shl 4)]);
            inc(b64pos);
            b64pos^ := $3D;
            inc(b64pos);
        end else begin
            b64pos^ := uInt8(base64_enc_map[((b64in[0] and $03) shl 4) or (b64in[1] shr 4)]);
            inc(b64pos);
            b64pos^ := uInt8(base64_enc_map[((b64in[1] and $0F) shl 2)]);
            inc(b64pos);
        end;
        b64pos^ := $3D;
        inc(b64pos);
        inc(line_len, 4);
    end;

    if line_len > 0 then begin
        b64pos^ := $0A;
        inc(b64pos);
    end;
    b64pos^ := $0;
    if out_len <> nil then begin
        out_len^ := uint32(PtrUInt(b64pos) - PtrUInt(output));
    end;
    b64_encode := output;
end;

const
    B64_PAD = 64;
    B64_SPACE = 65;
    B64_INVALID = 66;

function decodeValue(ch: uint8): uint8;
begin
    if (ch >= ord('A')) and (ch <= ord('Z')) then decodeValue := ch - ord('A')
    else if (ch >= ord('a')) and (ch <= ord('z')) then decodeValue := ch - ord('a') + 26
    else if (ch >= ord('0')) and (ch <= ord('9')) then decodeValue := ch - ord('0') + 52
    else if ch = ord('+') then decodeValue := 62
    else if ch = ord('/') then decodeValue := 63
    else if ch = ord('=') then decodeValue := B64_PAD
    else if (ch = 32) or ((ch >= 9) and (ch <= 13)) then decodeValue := B64_SPACE
    else decodeValue := B64_INVALID;
end;

function b64_decode(src : PuInt8; len : uInt32; out_len : PuInt32) : PuInt8;
var
    i, count, padding, decodedBytes, written: uint32;
    value, bits: uint8;
    acc: uint32;
    output: PuInt8;
begin
    b64_decode := nil;
    if out_len <> nil then out_len^ := 0;
    if (src = nil) or (len = 0) then exit;
    count := 0;
    padding := 0;
    for i := 0 to len - 1 do begin
        value := decodeValue(src[i]);
        if value = B64_SPACE then continue;
        if value = B64_INVALID then exit;
        if value = B64_PAD then begin
            inc(padding);
            if padding > 2 then exit;
        end else if padding <> 0 then exit;
        inc(count);
    end;
    if (count = 0) or (count mod 4 <> 0) then exit;
    decodedBytes := (count div 4) * 3 - padding;
    output := PuInt8(tryAlloc(decodedBytes + 1));
    if output = nil then exit;

    acc := 0;
    bits := 0;
    written := 0;
    for i := 0 to len - 1 do begin
        value := decodeValue(src[i]);
        if value >= B64_PAD then continue;
        acc := ((acc and $FF) shl 6) or value;
        inc(bits, 6);
        if bits >= 8 then begin
            dec(bits, 8);
            output[written] := uint8(acc shr bits);
            inc(written);
        end;
    end;
    output[written] := 0;
    if out_len <> nil then out_len^ := written;
    b64_decode := output;
end;

function b64_encode_str(src : PChar) : PChar;
var
    src_len : uInt32;
begin
    src_len := stringSize(src);
    debug.tracer.push_trace('base64_prog.base64.begin.encode');
    b64_encode_str := PChar(b64_encode(PuInt8(src), src_len, nil));
    debug.tracer.push_trace('base64_prog.base64.return.encode');
end;

function b64_decode_str(src : PChar) : PChar;
var
    src_len : uInt32;
begin
    src_len := stringSize(src);
    debug.tracer.push_trace('base64_prog.base64.begin.decode');
    b64_decode_str := PChar(b64_decode(PuInt8(src), src_len, nil));
    debug.tracer.push_trace('base64_prog.base64.return.decode');
end;

end.