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
	Prog->Base64 - Base64 encode and decode.
	
	@author(Angus C <angus@actm.uk>)
    @author(Aaron Hance <ah@aaronhance.me>)
}
unit app.base64;

interface

uses
    io.stdio, core.util, arch.platform.cpu, core.strings, debug.tracer, core.enc.base64, memory.heap;

procedure init();
procedure UnitTest;

implementation
uses test.harness;

procedure run(Params : PParamList; stdin_buf, stdout_buf, stderr_buf : POutBuf);
var
    input     : pchar;
    pinput    : pchar;
    encdec    : pchar;
    result    : pchar;
    i         : uInt32;
    PSize     : uInt32;

begin
    debug.tracer.push_trace('base64_prog.run');
    if paramCount(Params) > 1 then begin
        encdec := getParam(0, Params);
        if stringEquals(encdec, 'encode') then begin
            PSize := 0;
            for i := 1 to ParamCount(params) - 1 do begin
                PSize := PSize + stringSize(getParam(i, Params));
            end;
            Psize := PSize + 1 + (ParamCount(params) - 1);
            input := pchar(kalloc(PSize));
            pinput := input;
            for i := 1 to ParamCount(params) - 1 do begin
                memcpy(PtrUInt(getParam(i, Params)), PtrUInt(pinput), stringSize(getParam(i, Params)));
                inc(pinput, stringSize(getParam(i, Params)));
                pinput^ := ' ';
                inc(pinput);
            end;
            dec(pinput);
            pinput^ := #0;
            result := b64_encode_str(input);
            kfree(void(input));
            if result = nil then
                io.stdio.bufWriteStrLn(stderr_buf, 'Could not encode Base64 input.')
            else begin
                io.stdio.bufWriteStrLn(stdout_buf, result);
                kfree(void(result));
            end;
        end else if stringEquals(encdec, 'decode') then begin
            input := getParam(1, Params);
            result := b64_decode_str(input);
            if result = nil then
                io.stdio.bufWriteStrLn(stderr_buf, 'Could not decode Base64 input.')
            else begin
                io.stdio.bufWriteStrLn(stdout_buf, result);
                kfree(void(result));
            end;
        end else io.stdio.bufWriteStrLn(stderr_buf, 'Usage: core.enc.base64 <encode/decode> <text>');
    end else begin
        io.stdio.bufWriteStrLn(stderr_buf, 'Usage: core.enc.base64 <encode/decode> <text>');
    end;
end;

procedure UnitTest;
var ctx: TTestContext;
    command: ^TCommandBuffer;
    params: PParamList;
    output, errors: POutBuf;
    binary: puint8;
    size: uint32;

    procedure check(line, expected: pchar);
    begin
        memcpy(PtrUInt(line), PtrUInt(command), stringSize(line) + 1);
        params := getParams(command^);
        bufClear(output);
        bufClear(errors);
        run(params, nil, output, errors);
        test.harness.Assert(@ctx, stringEquals(output^.buf, expected), line);
        freeParams(params);
    end;
begin
    test.harness.Start(@ctx, 'app.base64');
    command := pointer(kalloc(sizeof(TCommandBuffer)));
    output := createOutBuf(32);
    errors := createOutBuf(32);
    check('BASE64 encode hello', 'aGVsbG8='#10#10);
    check('BASE64 encode hello world', 'aGVsbG8gd29ybGQ='#10#10);
    check('BASE64 encode abcabcabcabcabcabcabcabcabcabcabcabcabcabcabcabcabcabc', 'YWJjYWJjYWJjYWJjYWJjYWJjYWJjYWJjYWJjYWJjYWJjYWJjYWJjYWJjYWJjYWJjYWJjYWJj'#10#10);
    check('BASE64 encode abcabcabcabcabcabcabcabcabcabcabcabcabcabcabcabcabcabcabcabcabcabcabcabcabcabcabcabcabcabcabcabc', 'YWJjYWJjYWJjYWJjYWJjYWJjYWJjYWJjYWJjYWJjYWJjYWJjYWJjYWJjYWJjYWJjYWJjYWJj'#10 +
        'YWJjYWJjYWJjYWJjYWJjYWJjYWJjYWJjYWJjYWJjYWJjYWJjYWJjYWJj'#10#10);
    check('BASE64 decode YWJj', 'abc'#10);
    check('BASE64 decode YWI=', 'ab'#10);
    check('BASE64 decode YQ==', 'a'#10);
    check('BASE64 decode !!!!', '');
    test.harness.Assert(@ctx, errors^.len > 0, 'invalid Base64 reports a command error');
    binary := b64_decode(puint8(pchar(' /'#10'///')), 6, @size);
    test.harness.Assert(@ctx, (binary <> nil) and (size = 3) and (binary[0] = $FF)
        and (binary[1] = $FF) and (binary[2] = $FF) and (binary[3] = 0), 'binary length excludes terminator');
    if binary <> nil then kfree(void(binary));
    test.harness.Assert(@ctx, (b64_decode(puint8(pchar('AA=A')), 4, @size) = nil) and (size = 0),
        'reject interior padding and clear output length');
    test.harness.Assert(@ctx, b64_decode(nil, 0, @size) = nil, 'reject empty decode safely');
    test.harness.Assert(@ctx, (b64_encode(puint8(command), High(uint32), @size) = nil) and (size = 0),
        'reject overflowing encoded length before reading input');
    freeOutBuf(errors);
    freeOutBuf(output);
    kfree(void(command));
    test.harness.Finish(@ctx);
end;

procedure init();
begin
    debug.tracer.push_trace('base64_prog.init');
    io.stdio.registerCommand('BASE64', @Run, 'Perform Base64 Encode/Decode.');
end;

end.