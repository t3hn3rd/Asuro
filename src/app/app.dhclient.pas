//  Copyright 2021 Kieron Morris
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
	Prog->DHClient - DHCP Configuration Management.
	
	@author(Kieron Morris <kjm@kieronmorris.me>)
}
unit app.dhclient;

interface

uses
    io.stdio;

implementation

uses
    driver.storage.vfs,
    proc.virtual;

var
    dhclientExecutable : TVirtualExecutable;

procedure run(Params : PParamList; stdin_buf, stdout_buf, stderr_buf : POutBuf);
var
    control : TFileHandle;
    request : Char;
begin
    control := OpenFile('/dev/net/protocol/dhcp/renew', omWrite, nil);
    if control = 0 then begin
        bufWriteStrLn(stderr_buf, 'DHCP control is unavailable.');
        exit;
    end;
    request := '1';
    if WriteFile(control, 0, PUInt8(@request), 1) = 1 then
        bufWriteStrLn(stdout_buf, 'DHCP discovery requested.')
    else bufWriteStrLn(stderr_buf, 'Enable DHCP in Network settings first.');
    CloseFile(control);
end;

initialization
    RegisterCommandExecutable(dhclientExecutable, '/bin/cmd/dhclient', 'dhclient',
        'Usage: dhclient - request a fresh DHCP lease', @Run);

end.
