# Licensed under the Apache License, Version 2.0.
# http://www.apache.org/licenses/LICENSE-2.0

<# .SYNOPSIS
Run the native storage differential on disposable VirtualBox disks using WSL Ubuntu.
#>
[CmdletBinding()]
param(
    [string]$Iso,
    [ValidateSet('ahci', 'ohci', 'both')][string]$Controller = 'both',
    [ValidateSet('fat32', 'ext2')][string]$Filesystem = 'fat32',
    [switch]$Serial
)

$ErrorActionPreference = 'Stop'
$partitionOffset = 2048 * 512
$sectors = 131072
$fileLength = 4095 + 4096 + 4097 + 131073

function Invoke-Tool($program, [string[]]$arguments) {
    $output = & $program @arguments
    if ($LASTEXITCODE -ne 0) {
        throw "$program $arguments exited with status $LASTEXITCODE"
    }
    return $output
}

function Invoke-Ubuntu {
    Invoke-Tool wsl.exe (@('-d', 'Ubuntu', '-u', 'root', '--') + $args)
}

function Get-LinuxPath([string]$path) {
    (Invoke-Ubuntu wslpath -a $path.Replace('\', '/')).Trim()
}

function Get-Pattern([int]$worker, [int]$length) {
    $bytes = [byte[]]::new($length)
    for ($i = 0; $i -lt $length; $i++) {
        $bytes[$i] = ($i * 37 + ($i -shr 8) * 19 + ($i -shr 16) * 23 + $worker * 71 + 0x5317) -band 255
    }
    return ,$bytes
}

function New-Fixture($folder, [bool]$high) {
    $partition = Join-Path $folder 'partition.raw'
    $stream = [IO.File]::Create($partition)
    try { $stream.SetLength($sectors * 512) } finally { $stream.Dispose() }
    $linuxPartition = Get-LinuxPath $partition
    if ($Filesystem -eq 'ext2') {
        Invoke-Ubuntu mkfs.ext2 -F -b 4096 -I 128 -O 'none,filetype,sparse_super' -L ASURODIFF $linuxPartition | Out-Null
        $partitionType = 0x83
    } else {
        Invoke-Ubuntu mkfs.fat -F 32 -s 1 -n ASURODIFF -h 2048 $linuxPartition | Out-Null
        $partitionType = 0x0c
    }
    $mbr = [byte[]]::new(512)
    [Text.Encoding]::ASCII.GetBytes('ASRODIF1').CopyTo($mbr, 0)
    $mbr[8] = [int]$high
    $mbr[9] = [int]$Serial.IsPresent
    $mbr[450] = $partitionType
    [BitConverter]::GetBytes([uint32]2048).CopyTo($mbr, 454)
    [BitConverter]::GetBytes([uint32]$sectors).CopyTo($mbr, 458)
    $mbr[510] = 0x55
    $mbr[511] = 0xaa

    $raw = Join-Path $folder 'disk.raw'
    $disk = [IO.File]::Create($raw)
    try {
        $disk.Write($mbr, 0, 512)
        $disk.Write((Get-Pattern 0 512), 0, 512)
        $disk.Position = $partitionOffset
        $source = [IO.File]::OpenRead($partition)
        try { $source.CopyTo($disk) } finally { $source.Dispose() }
    } finally { $disk.Dispose() }
    return $raw
}

function Test-FatCopies($raw, $linuxRaw) {
    $reader = [IO.BinaryReader]::new([IO.File]::OpenRead($raw))
    try {
        $reader.BaseStream.Position = $partitionOffset
        $boot = $reader.ReadBytes(512)
        $sectorSize = [BitConverter]::ToUInt16($boot, 11)
        $copies = $boot[16]
        $first = $partitionOffset + [long][BitConverter]::ToUInt16($boot, 14) * $sectorSize
        $length = [long][BitConverter]::ToUInt32($boot, 36) * $sectorSize
        if ($copies -lt 2 -or $length -eq 0 -or $first + $copies * $length -gt $reader.BaseStream.Length) {
            throw 'Invalid mirrored FAT geometry'
        }
    } finally { $reader.Dispose() }
    for ($i = 1; $i -lt $copies; $i++) {
        $offset = $first + $i * $length
        Invoke-Ubuntu cmp -n $length $linuxRaw $linuxRaw $first $offset
    }
}

function Test-PersistedFiles($folder, $vdi) {
    $raw = Join-Path $folder 'result.raw'
    Invoke-Tool VBoxManage @('clonemedium', 'disk', $vdi, $raw, '--format', 'RAW') | Out-Null
    Invoke-Tool VBoxManage @('closemedium', 'disk', $raw)
    $linuxRaw = Get-LinuxPath $raw
    $type = 'ext2'
    if ($Filesystem -eq 'fat32') {
        Test-FatCopies $raw $linuxRaw
        $type = 'vfat'
    }
    $mount = (Invoke-Ubuntu mktemp -d).Trim()
    try {
        Invoke-Ubuntu mount -t $type -o "ro,loop,offset=$partitionOffset" $linuxRaw $mount
        try {
            $errorsFound = @()
            $names = 'WORKA.BIN', 'WORKB.BIN'
            for ($worker = 0; $worker -lt $names.Count; $worker++) {
                $name = $names[$worker]
                try {
                    $copy = Join-Path $folder $name
                    Invoke-Ubuntu cp "$mount/$name" (Get-LinuxPath $copy)
                    $actual = [IO.File]::ReadAllBytes($copy)
                    $expected = Get-Pattern $worker $fileLength
                    $limit = [Math]::Min($actual.Length, $expected.Length)
                    for ($i = 0; $i -lt $limit -and $actual[$i] -eq $expected[$i]; $i++) {}
                    if ($i -ne $fileLength -or $actual.Length -ne $fileLength) {
                        throw "first difference at $i, size $($actual.Length)"
                    }
                    Write-Host "$name $fileLength bytes verified offline"
                } catch { $errorsFound += "${name}: $_" }
            }
            if ($errorsFound) { throw ($errorsFound -join ', ') }
        } finally { Invoke-Ubuntu umount $mount }
    } finally { Invoke-Ubuntu rmdir $mount }
}

function Invoke-Case($bus, [bool]$high, $log) {
    $machine = 'asuro-diff-' + [guid]::NewGuid().ToString('N')
    $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/')
    $folder = [IO.Path]::GetFullPath((Join-Path $tempRoot $machine))
    if ([IO.Path]::GetDirectoryName($folder) -ne $tempRoot) { throw "Invalid scratch directory $folder" }
    New-Item -ItemType Directory -Path $folder | Out-Null
    function Invoke-VM($action) { Invoke-Tool VBoxManage (@($action, $machine) + $args) | Out-Null }
    try {
        $raw = New-Fixture $folder $high
        $vdi = Join-Path $folder 'fixture.vdi'
        Invoke-Tool VBoxManage @('createvm', '--name', $machine, '--ostype', 'Linux_64', '--basefolder', $folder, '--register') | Out-Null
        try {
            Invoke-VM modifyvm --memory 6144 --cpus 1 --ioapic on --graphicscontroller vmsvga --vram 64 --nic1 none --paravirtprovider hyperv --boot1 dvd --uart1 '0x3F8' 4 --uartmode1 file $log
            Invoke-VM storagectl --name SATA --add sata --controller IntelAhci
            Invoke-VM storageattach --storagectl SATA --port 1 --device 0 --type dvddrive --medium $Iso
            $storage = 'SATA'
            $controllerID = 3
            if ($bus -eq 'ohci') {
                Invoke-VM modifyvm --usb-ohci on
                Invoke-VM storagectl --name USB --add usb
                $storage = 'USB'
                $controllerID = 2
            }
            Invoke-Tool VBoxManage @('convertfromraw', $raw, $vdi, '--format', 'VDI') | Out-Null
            Invoke-VM storageattach --storagectl $storage --port 0 --device 0 --type hdd --medium $vdi
            Invoke-VM startvm --type headless
            try {
                # Serialized ext2 writes on emulated full-speed USB can take several minutes.
                $caseTimeout = if ($bus -eq 'ohci') { 900 } else { 150 }
                $timer = [Diagnostics.Stopwatch]::StartNew()
                $trace = ''
                do {
                    if (Test-Path -LiteralPath $log) { $trace = [string](Get-Content -LiteralPath $log -Raw) }
                    if ($trace -match 'DIFF_PASS|DIFF_FAIL|DIFF_TIMEOUT|Unit tests finished\.') { break }
                    Start-Sleep -Seconds 1
                } while ($timer.Elapsed.TotalSeconds -lt $caseTimeout)
            } finally { Invoke-VM controlvm poweroff }
            Test-PersistedFiles $folder $vdi
            $lines = $trace -split '\r?\n'
            foreach ($marker in @('DIFF_PASS', ('DIFF_HIGH={0:X16}' -f [int]$high),
                ('DIFF_SERIAL={0:X16}' -f [int]$Serial.IsPresent), ('DIFF_CONTROLLER={0:X16}' -f $controllerID),
                ('DIFF_FS=' + $Filesystem.ToUpperInvariant()))) {
                if ($lines -cnotcontains $marker) { throw "Missing guest marker $marker" }
            }
            if ($bus -eq 'ohci' -and $lines -cnotcontains 'DIFF_OHCI_LOW_STAGE_BYTES=0000000000000200') {
                throw 'Missing OHCI low staging evidence'
            }
        } finally { Invoke-VM unregistervm --delete }
    } finally {
        for ($attempt = 1; ; $attempt++) {
            try { Remove-Item -LiteralPath $folder -Recurse -Force; break }
            catch { if ($attempt -ge 20) { throw }; Start-Sleep -Milliseconds 500 }
        }
    }
}

if (-not $Iso) { $Iso = Join-Path $PSScriptRoot '../build/x86_64/test-complex/Asuro.iso' }
$Iso = (Resolve-Path -LiteralPath $Iso).ProviderPath
$results = Join-Path (Split-Path $Iso) ("storage-diff-$Filesystem-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $results | Out-Null
Write-Host "Serial logs: $results"
$failed = $false
$controllers = if ($Controller -eq 'both') { 'ahci', 'ohci' } else { $Controller }
foreach ($bus in $controllers) {
    foreach ($high in $false, $true) {
        $placement = if ($high) { 'high' } else { 'low' }
        $tag = "$bus-$placement"
        try {
            Invoke-Case $bus $high (Join-Path $results "$tag.log")
            $result = 'PASS'
        } catch {
            $failed = $true
            $result = "FAIL $_"
        }
        Write-Host "$tag $result"
        Set-Content -LiteralPath (Join-Path $results "$tag.result") -Value $result
    }
}
exit [int]$failed
