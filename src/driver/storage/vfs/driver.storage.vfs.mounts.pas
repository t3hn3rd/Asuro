//  Copyright 2026 Aaron Hance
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

unit driver.storage.vfs.mounts;

interface

procedure auto_mount_volumes();

implementation

uses driver.storage.vfs.namespace, driver.storage.vol.mgr, driver.storage.types, core.strings, core.util, memory.heap, io.syslog, debug.tracer, driver.storage.vfs.types;

{ Installed at the boot mount phase, after the VFS is ready. Registration
  happens in the discovery task (usb.attach for USB), not an IRQ or UI callback.
  Mounting only creates VFS objects; filesystem probing has already completed. }
var autoMountWatch : uint32 = 0;

procedure mount_added_volume(event : TStorageLifecycleEvent; device : PStorage_Device;
                             volume : PStorage_Volume; error : TError; userdata : pointer);
begin
    if (event <> sleVolumeAdded) or (error <> eNone) then exit;
    if (device = nil) or (volume = nil) then exit;
    if device^.removed or (volume^.filesystem = nil) then exit;
    if driver.storage.vol.mgr.volume_is_busy(volume) then exit;
    if mountDefaultVolume(volume) <> eNone then
        io.syslog.logln('VFS','Could not automatically mount newly discovered volume.');
end;

{ Auto-mount all discovered volumes into /disk/ and honour persistent mounts }

procedure auto_mount_volumes();
var
    i         : uint32;
    vol       : PStorage_Volume;
    volName   : pchar;
    readErr   : uint32;
    mntPath   : pchar;
    mntLen    : uint32;
    volCount  : uint32;
    { mount.asr parsing vars }
    lineStart : uint32;
    lineEnd   : uint32;
    lineLen   : uint32;
    lineBuf   : pchar;
    expanded  : pchar;
    argStart  : uint32;
    spacePos  : uint32;
    srcPath   : pchar;
    tgtPath   : pchar;
begin
    debug.tracer.push_trace('driver.storage.vfs.auto_mount_volumes.enter');

    { Subscribe even when no disks were present at boot. Avoid duplicate watches
      if the boot mount pass is invoked again. }
    if autoMountWatch = 0 then
        autoMountWatch := driver.storage.vol.mgr.watch_lifecycle(@mount_added_volume, nil);

    volCount := driver.storage.vol.mgr.get_volume_count();
    if volCount = 0 then begin
        debug.tracer.push_trace('driver.storage.vfs.auto_mount_volumes.exit');
        exit;
    end;

    if volCount > 256 then volCount := 256; { sanity cap }

    for i := 0 to volCount - 1 do begin
        vol := driver.storage.vol.mgr.get_volume(i);
        if vol = nil then continue;
        if vol^.filesystem = nil then continue;


        if mountDefaultVolume(vol) <> eNone then
            io.syslog.logln('VFS','Could not allocate a default mount name for volume.');
    end;

    { Process mount.asr from the boot volume.
      Each line has the form:  mnt {device}<source> <target>
      {device} uses the stable /boot alias, including when labels contain spaces.
      A symlink is created: target -> expanded_source. }
    for i := 0 to volCount - 1 do begin
        vol := driver.storage.vol.mgr.get_volume(i);
        if vol = nil then continue;
        if vol^.filesystem = nil then continue;
        if not vol^.isBootDrive then continue;
        if vol^.filesystem^.fileSizeCallback = nil then continue;
        if vol^.filesystem^.readOffsetCallback = nil then continue;

        { Stable across label changes; safe in the space-delimited mount script. }
        volName := stringCopy('/boot');

        mntLen := vol^.filesystem^.fileSizeCallback(vol, '', 'MOUNT.ASR');

        if mntLen > 0 then begin
            mntPath := pchar(kalloc(mntLen + 1));
            readErr := vol^.filesystem^.readOffsetCallback(vol, '', 'MOUNT.ASR', 0, puint32(mntPath), mntLen, nil);
            mntPath[mntLen] := char(0);

            if readErr > 0 then begin

            lineStart := 0;
            while lineStart < mntLen do begin
                { Find end of line }
                lineEnd := lineStart;
                while (lineEnd < mntLen) and (mntPath[lineEnd] <> char(10)) and (mntPath[lineEnd] <> char(13)) do
                    lineEnd := lineEnd + 1;

                lineLen := lineEnd - lineStart;
                if lineLen > 0 then begin
                    lineBuf := pchar(kalloc(lineLen + 1));
                    core.util.memcpy(uint32(mntPath) + lineStart, uint32(lineBuf), lineLen);
                    lineBuf[lineLen] := char(0);

                    { Check for 'mnt ' prefix }
                    if (lineLen > 4) and
                       (lineBuf[0] = 'm') and (lineBuf[1] = 'n') and
                       (lineBuf[2] = 't') and (lineBuf[3] = ' ') then begin
                        { Replace {device} with actual boot volume path }
                        expanded := stringReplace(lineBuf, '{device}', volName);

                        { Find the two space-separated arguments after 'mnt ' }
                        argStart := 4;
                        { Skip leading spaces }
                        while (argStart < stringSize(expanded)) and (expanded[argStart] = ' ') do
                            argStart := argStart + 1;
                        { Find the space between source and target }
                        spacePos := argStart;
                        while (spacePos < stringSize(expanded)) and (expanded[spacePos] <> ' ') do
                            spacePos := spacePos + 1;

                        if spacePos < stringSize(expanded) then begin
                            srcPath := stringSub(expanded, argStart, spacePos - argStart);
                            { Skip spaces before target }
                            argStart := spacePos + 1;
                            while (argStart < stringSize(expanded)) and (expanded[argStart] = ' ') do
                                argStart := argStart + 1;
                            { Target runs to end of line (strip trailing spaces) }
                            spacePos := stringSize(expanded);
                            while (spacePos > argStart) and (expanded[spacePos - 1] = ' ') do
                                spacePos := spacePos - 1;

                            if spacePos > argStart then begin
                                tgtPath := stringSub(expanded, argStart, spacePos - argStart);

                                CreateSymlink(tgtPath, srcPath);

                                io.syslog.writestring('VFS: mount.asr symlink ');
                                io.syslog.writestring(tgtPath);
                                io.syslog.writestring(' -> ');
                                io.syslog.writestringln(srcPath);

                                kfree(void(tgtPath));
                            end;
                            kfree(void(srcPath));
                        end;
                        kfree(void(expanded));
                    end;
                    kfree(void(lineBuf));
                end;

                { Advance past line ending (handle CR, LF, CRLF) }
                if (lineEnd < mntLen) and (mntPath[lineEnd] = char(13)) then
                    lineEnd := lineEnd + 1;
                if (lineEnd < mntLen) and (mntPath[lineEnd] = char(10)) then
                    lineEnd := lineEnd + 1;
                lineStart := lineEnd;
            end;

            end; { readErr > 0 }

            kfree(void(mntPath));
        end;

        kfree(void(volName));
        break; { only one boot volume }
    end;

    debug.tracer.push_trace('driver.storage.vfs.auto_mount_volumes.exit');
end;

end.
