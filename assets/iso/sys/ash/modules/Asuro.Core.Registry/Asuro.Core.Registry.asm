<#
.SYNOPSIS
    Manages the Asuro registry through its VFS representation.
.DESCRIPTION
    Lists registry keys and values, creates and modifies typed values, renames and
    removes entries, and waits for registry changes. Integer and Boolean values
    are decoded to their native types. Text uses UTF-8. Raw bytes and IEEE-754
    floating-point values are exposed as exact byte arrays.
.EXAMPLE
    Import-Module Asuro.Core.Registry
    Get-RegistryValue -Path /cfg/asuro/system/environment
.LINK
    Get-RegistryKey
.LINK
    Get-RegistryValue
.LINK
    Watch-RegistryKey
#>

enum AsuroRegistryValueType {
    UInt32 = 1
    UInt8 = 2
    UInt16 = 3
    UInt64 = 4
    Int8 = 5
    Int16 = 6
    Int32 = 7
    Int64 = 8
    Float32 = 9
    Float64 = 10
    Text = 11
    Boolean = 12
    Bytes = 13
}

$script:RegistrySuffixes = @{
    UInt32 = '.u32'
    UInt8 = '.u8'
    UInt16 = '.u16'
    UInt64 = '.u64'
    Int8 = '.i8'
    Int16 = '.i16'
    Int32 = '.i32'
    Int64 = '.i64'
    Float32 = '.f32'
    Float64 = '.f64'
    Text = '.txt'
    Boolean = '.bool'
    Bytes = ''
}

$script:RegistryWidths = @{
    UInt32 = 4
    UInt8 = 1
    UInt16 = 2
    UInt64 = 8
    Int8 = 1
    Int16 = 2
    Int32 = 4
    Int64 = 8
    Float32 = 4
    Float64 = 8
    Boolean = 1
    Text = -1
    Bytes = -1
}

function Get-AsuroRegistrySuffix {
    param([AsuroRegistryValueType]$Type)

    $script:RegistrySuffixes[[string]$Type]
}

function Get-AsuroRegistryFileType {
    param([string]$Name)

    foreach ($kind in $script:RegistrySuffixes.Keys) {
        $suffix = $script:RegistrySuffixes[$kind]
        if ($suffix -ne '' -and $Name.EndsWith($suffix)) {
            return [AsuroRegistryValueType]$kind
        }
    }
    [AsuroRegistryValueType]::Bytes
}

function Assert-AsuroRegistryName {
    param([string]$Name)

    if ($Name -eq '' -or $Name -ceq '.' -or $Name -ceq '..' -or $Name.Contains('/')) {
        throw "Invalid registry name '$Name'."
    }
    if ([System.Text.Encoding]::UTF8.GetByteCount($Name) -gt 255) {
        throw "Registry names must fit within 255 UTF-8 bytes."
    }
    if ((Get-AsuroRegistryFileType -Name $Name) -ne [AsuroRegistryValueType]::Bytes) {
        throw "Registry name '$Name' ends in a reserved type suffix."
    }
}

function Resolve-AsuroRegistryPath {
    param([string]$Path, [switch]$MustExist)

    $keyPath = $Path.TrimEnd('/')
    if ($keyPath -cne '/cfg') {
        if (-not $keyPath.StartsWith('/cfg/')) {
            throw "Registry paths must be absolute and located under /cfg."
        }
        foreach ($component in $keyPath.Substring(5).Split('/')) {
            Assert-AsuroRegistryName -Name $component
        }
    }
    if ($MustExist -and -not (Test-Path -LiteralPath $keyPath -PathType Container -ErrorAction Stop)) {
        throw "Registry key '$keyPath' was not found."
    }
    $keyPath
}

function Get-AsuroRegistryEntry {
    param([object]$Entry)

    $logicalName = $Entry.Name
    if ($Entry.PSIsContainer) {
        $kind = 'Key'
    } else {
        $kind = Get-AsuroRegistryFileType -Name $Entry.Name
        $suffix = Get-AsuroRegistrySuffix -Type $kind
        if ($suffix -ne '') {
            $logicalName = $Entry.Name.Substring(0, $Entry.Name.Length - $suffix.Length)
        }
    }

    [PSCustomObject]@{
        Name = $logicalName
        Type = $kind
        Path = $Entry.DirectoryName
        FullName = $Entry.FullName
        ByteLength = $Entry.Length
        IsKey = $Entry.PSIsContainer
    }
}

function Find-AsuroRegistryEntry {
    param([string]$Path, [string]$Name)

    foreach ($entry in (Get-ChildItem -LiteralPath $Path -ErrorAction Stop)) {
        $info = Get-AsuroRegistryEntry -Entry $entry
        if ($info.Name -ceq $Name) {
            return $info
        }
    }
}

function Find-AsuroRegistryValue {
    param([string]$Path, [string]$Name)

    Assert-AsuroRegistryName -Name $Name
    $info = Find-AsuroRegistryEntry -Path $Path -Name $Name
    if ($null -eq $info -or $info.IsKey) {
        throw "Registry value '$Name' was not found in '$Path'."
    }
    $info
}

function ConvertFrom-AsuroRegistryBytes {
    param([AsuroRegistryValueType]$Type, [byte[]]$Bytes)

    $width = $script:RegistryWidths[[string]$Type]
    if ($width -ge 0 -and $Bytes.Length -ne $width) {
        throw "Invalid byte length for registry type '$Type'."
    }

    switch ([string]$Type) {
        'UInt8' { [byte]$Bytes[0] }
        'UInt16' { [BitConverter]::ToUInt16($Bytes, 0) }
        'UInt32' { [BitConverter]::ToUInt32($Bytes, 0) }
        'UInt64' { [BitConverter]::ToUInt64($Bytes, 0) }
        'Int8' {
            $number = [int]$Bytes[0]
            if ($number -ge 128) { $number = $number - 256 }
            [sbyte]$number
        }
        'Int16' { [BitConverter]::ToInt16($Bytes, 0) }
        'Int32' { [BitConverter]::ToInt32($Bytes, 0) }
        'Int64' { [BitConverter]::ToInt64($Bytes, 0) }
        'Boolean' {
            if ($Bytes[0] -gt 1) { throw 'Invalid registry Boolean value.' }
            [BitConverter]::ToBoolean($Bytes, 0)
        }
        'Text' { [System.Text.Encoding]::UTF8.GetString($Bytes) }
        default { Write-Output -NoEnumerate $Bytes }
    }
}

function ConvertTo-AsuroRegistryBytes {
    param([AsuroRegistryValueType]$Type, [object]$Value)

    switch ([string]$Type) {
        'UInt8' { $bytes = [byte[]]@([byte]$Value) }
        'UInt16' { $bytes = [BitConverter]::GetBytes([uint16]$Value) }
        'UInt32' { $bytes = [BitConverter]::GetBytes([uint32]$Value) }
        'UInt64' { $bytes = [BitConverter]::GetBytes([uint64]$Value) }
        'Int8' { $bytes = [byte[]]@([byte]([sbyte]$Value -band 255)) }
        'Int16' { $bytes = [BitConverter]::GetBytes([int16]$Value) }
        'Int32' { $bytes = [BitConverter]::GetBytes([int32]$Value) }
        'Int64' { $bytes = [BitConverter]::GetBytes([int64]$Value) }
        'Boolean' {
            $text = [string]$Value
            if ($text -eq 'True' -or $text -eq '1') {
                $bytes = [byte[]]@(1)
            } elseif ($text -eq 'False' -or $text -eq '0') {
                $bytes = [byte[]]@(0)
            } else {
                throw 'Registry Boolean values must be True, False, 1 or 0.'
            }
        }
        'Text' { $bytes = [System.Text.Encoding]::UTF8.GetBytes([string]$Value) }
        default { $bytes = [byte[]]$Value }
    }

    $width = $script:RegistryWidths[[string]$Type]
    if ($width -ge 0 -and $bytes.Length -ne $width) {
        throw "Registry type '$Type' requires exactly $width bytes."
    }
    Write-Output -NoEnumerate $bytes
}

function Read-AsuroRegistryValue {
    param([object]$Info, [bool]$Raw)

    $bytes = Get-Content -LiteralPath $Info.FullName -AsByteStream -Raw -ErrorAction Stop
    if ($Raw) {
        $decoded = $bytes
    } else {
        $decoded = ConvertFrom-AsuroRegistryBytes -Type $Info.Type -Bytes $bytes
    }
    [PSCustomObject]@{
        Name = $Info.Name
        Type = $Info.Type
        Value = $decoded
        FullName = $Info.FullName
        Path = $Info.Path
        ByteLength = $bytes.Length
    }
}

function Write-AsuroRegistryValue {
    param([string]$FullName, [byte[]]$Bytes)

    Set-Content -LiteralPath $FullName -Value $Bytes -AsByteStream -Confirm:$false -WhatIf:$false -ErrorAction Stop
}

function Format-AsuroRegistryKey {
    param([object]$Entry)

    [PSCustomObject]@{
        Name = $Entry.Name
        Type = 'Key'
        Path = $Entry.FullName
        FullName = $Entry.FullName
    }
}

function Get-RegistryKey {
    <#
    .SYNOPSIS
        Gets a registry key or its child keys.
    .DESCRIPTION
        Returns the specified registry directory. Children selects immediate child
        keys, and Recurse selects all descendant keys.
    .PARAMETER Path
        Absolute registry key path under /cfg. Defaults to /cfg.
    .PARAMETER Children
        Returns immediate child keys.
    .PARAMETER Recurse
        Returns descendant keys recursively.
    .EXAMPLE
        Get-RegistryKey -Path /cfg/asuro -Children
    .OUTPUTS
        Registry key objects.
    .LINK
        Get-RegistryValue
    #>
    [CmdletBinding()]
    param(
        [Parameter(Position=0, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [string]$Path = '/cfg',
        [switch]$Children,
        [switch]$Recurse
    )
    process {
        $keyPath = Resolve-AsuroRegistryPath -Path $Path -MustExist
        if ($Recurse) {
            foreach ($entry in (Get-ChildItem -LiteralPath $keyPath -Directory -Recurse -ErrorAction Stop)) {
                Format-AsuroRegistryKey -Entry $entry
            }
        } elseif ($Children) {
            foreach ($entry in (Get-ChildItem -LiteralPath $keyPath -Directory -ErrorAction Stop)) {
                Format-AsuroRegistryKey -Entry $entry
            }
        } else {
            $entry = Get-Item -LiteralPath $keyPath -ErrorAction Stop
            Format-AsuroRegistryKey -Entry $entry
        }
    }
}

function New-RegistryKey {
    <#
    .SYNOPSIS
        Creates a registry key.
    .PARAMETER Path
        Absolute path of the new key. Its parent must exist.
    .EXAMPLE
        New-RegistryKey -Path /cfg/example
    .OUTPUTS
        Created registry key object.
    .LINK
        Remove-RegistryKey
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact='Medium')]
    param(
        [Parameter(Mandatory, Position=0, ValueFromPipelineByPropertyName)]
        [string]$Path
    )
    process {
        $keyPath = Resolve-AsuroRegistryPath -Path $Path
        if ($keyPath -ceq '/cfg') { throw 'The registry root already exists.' }
        $parent = Split-Path -Path $keyPath
        $parent = Resolve-AsuroRegistryPath -Path $parent -MustExist
        $name = Split-Path -Path $keyPath -Leaf
        if ($null -ne (Find-AsuroRegistryEntry -Path $parent -Name $name)) {
            throw "Registry entry '$keyPath' already exists."
        }
        if ($PSCmdlet.ShouldProcess($keyPath, 'Create registry key')) {
            $entry = New-Item -Path $keyPath -ItemType Directory -Confirm:$false -WhatIf:$false -ErrorAction Stop
            Format-AsuroRegistryKey -Entry $entry
        }
    }
}

function Remove-RegistryKey {
    <#
    .SYNOPSIS
        Removes a registry key.
    .PARAMETER Path
        Absolute path of the key to delete. The registry root is protected.
    .PARAMETER Recurse
        Explicitly allows removal of all child keys and values.
    .EXAMPLE
        Remove-RegistryKey /cfg/example -Recurse -WhatIf
    .OUTPUTS
        None.
    .LINK
        New-RegistryKey
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact='High')]
    param(
        [Parameter(Mandatory, Position=0, ValueFromPipelineByPropertyName)]
        [string]$Path,
        [switch]$Recurse
    )
    process {
        $keyPath = Resolve-AsuroRegistryPath -Path $Path -MustExist
        if ($keyPath -ceq '/cfg') { throw 'The registry root cannot be removed.' }
        if ($PSCmdlet.ShouldProcess($keyPath, 'Remove registry key')) {
            if ($Recurse) {
                Remove-Item -LiteralPath $keyPath -Recurse -Confirm:$false -WhatIf:$false -ErrorAction Stop
            } else {
                Remove-Item -LiteralPath $keyPath -Confirm:$false -WhatIf:$false -ErrorAction Stop
            }
        }
    }
}

function Rename-RegistryKey {
    <#
    .SYNOPSIS
        Renames a registry key in its existing parent.
    .PARAMETER Path
        Absolute path of the key to rename.
    .PARAMETER NewName
        New logical name of the key, without path separators.
    .PARAMETER PassThru
        Returns the renamed key.
    .EXAMPLE
        Rename-RegistryKey /cfg/example -NewName example2 -PassThru
    .OUTPUTS
        Registry key object with PassThru.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact='Medium')]
    param(
        [Parameter(Mandatory, Position=0, ValueFromPipelineByPropertyName)]
        [string]$Path,
        [Parameter(Mandatory, Position=1)]
        [string]$NewName,
        [switch]$PassThru
    )
    process {
        $keyPath = Resolve-AsuroRegistryPath -Path $Path -MustExist
        if ($keyPath -ceq '/cfg') { throw 'The registry root cannot be renamed.' }
        Assert-AsuroRegistryName -Name $NewName
        $parent = Split-Path -Path $keyPath
        $destination = Join-Path -Path $parent -ChildPath $NewName
        if ($null -ne (Find-AsuroRegistryEntry -Path $parent -Name $NewName)) {
            throw "Registry entry '$destination' already exists."
        }
        if ($PSCmdlet.ShouldProcess($keyPath, "Rename registry key to '$NewName'")) {
            Rename-Item -LiteralPath $keyPath -NewName $NewName -Confirm:$false -WhatIf:$false -ErrorAction Stop
            if ($PassThru) {
                Get-RegistryKey -Path $destination
            }
        }
    }
}

function Get-RegistryValue {
    <#
    .SYNOPSIS
        Gets typed values stored in a registry key.
    .DESCRIPTION
        Returns the logical name, type, decoded value, typed VFS path, containing
        key path and byte length. Omit Name to list all values in the key.
    .PARAMETER Path
        Absolute path of the containing registry key.
    .PARAMETER Name
        Exact logical value name, without the storage type suffix.
    .PARAMETER AsByteStream
        Returns the original bytes in the Value property instead of decoding.
    .EXAMPLE
        Get-RegistryValue -Path /cfg/asuro/driver/video/gpu/resolution -Name width
    .EXAMPLE
        Get-RegistryValue -Path /cfg/asuro/system/environment
    .OUTPUTS
        Registry value objects with Name, Type, Value, FullName, Path and ByteLength.
    .LINK
        Set-RegistryValue
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position=0, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [string]$Path,
        [Parameter(Position=1)]
        [string]$Name,
        [switch]$AsByteStream
    )
    process {
        $keyPath = Resolve-AsuroRegistryPath -Path $Path -MustExist
        if ($PSBoundParameters.ContainsKey('Name')) {
            $info = Find-AsuroRegistryValue -Path $keyPath -Name $Name
            Read-AsuroRegistryValue -Info $info -Raw $AsByteStream
        } else {
            foreach ($entry in (Get-ChildItem -LiteralPath $keyPath -File -ErrorAction Stop)) {
                $info = Get-AsuroRegistryEntry -Entry $entry
                Read-AsuroRegistryValue -Info $info -Raw $AsByteStream
            }
        }
    }
}

function New-RegistryValue {
    <#
    .SYNOPSIS
        Creates a new typed registry value.
    .DESCRIPTION
        Writes the initial value in its registry storage type. An existing logical
        key or value with the same name is rejected.
    .PARAMETER Path
        Absolute path of the containing registry key.
    .PARAMETER Name
        Logical name without a storage suffix.
    .PARAMETER Type
        UInt8, UInt16, UInt32, UInt64, Int8, Int16, Int32, Int64, Float32, Float64,
        Text, Boolean or Bytes. Float32 and Float64 require exact byte arrays.
    .PARAMETER Value
        Initial typed value.
    .EXAMPLE
        New-RegistryValue /cfg/example -Name count -Type UInt32 -Value 42
    .OUTPUTS
        Created registry value object.
    .LINK
        Set-RegistryValue
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact='Medium')]
    param(
        [Parameter(Mandatory, Position=0, ValueFromPipelineByPropertyName)]
        [string]$Path,
        [Parameter(Mandatory, Position=1, ValueFromPipelineByPropertyName)]
        [string]$Name,
        [Parameter(Mandatory, Position=2, ValueFromPipelineByPropertyName)]
        [AsuroRegistryValueType]$Type,
        [Parameter(Mandatory, Position=3, ValueFromPipelineByPropertyName)]
        [object]$Value
    )
    process {
        $keyPath = Resolve-AsuroRegistryPath -Path $Path -MustExist
        Assert-AsuroRegistryName -Name $Name
        if ($null -ne (Find-AsuroRegistryEntry -Path $keyPath -Name $Name)) {
            throw "Registry entry '$Name' already exists in '$keyPath'."
        }
        $suffix = Get-AsuroRegistrySuffix -Type $Type
        $fileName = $Name + $suffix
        $fullName = Join-Path -Path $keyPath -ChildPath $fileName
        $bytes = ConvertTo-AsuroRegistryBytes -Type $Type -Value $Value
        if ($PSCmdlet.ShouldProcess($fullName, "Create registry value of type $Type")) {
            Write-AsuroRegistryValue -FullName $fullName -Bytes $bytes
            Get-RegistryValue -Path $keyPath -Name $Name
        }
    }
}

function Set-RegistryValue {
    <#
    .SYNOPSIS
        Replaces the contents of an existing registry value.
    .DESCRIPTION
        Encodes the supplied value using the existing storage type. The value
        must already exist and its registry type is preserved.
    .PARAMETER Path
        Absolute path of the containing registry key.
    .PARAMETER Name
        Logical name of the existing value.
    .PARAMETER Value
        Replacement value matching the existing registry type.
    .PARAMETER PassThru
        Returns the updated value object.
    .EXAMPLE
        Set-RegistryValue /cfg/example -Name count -Value 100 -PassThru
    .OUTPUTS
        Registry value object with PassThru.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact='Medium')]
    param(
        [Parameter(Mandatory, Position=0, ValueFromPipelineByPropertyName)]
        [string]$Path,
        [Parameter(Mandatory, Position=1, ValueFromPipelineByPropertyName)]
        [string]$Name,
        [Parameter(Mandatory, Position=2, ValueFromPipelineByPropertyName)]
        [object]$Value,
        [switch]$PassThru
    )
    process {
        $keyPath = Resolve-AsuroRegistryPath -Path $Path -MustExist
        $info = Find-AsuroRegistryValue -Path $keyPath -Name $Name
        $bytes = ConvertTo-AsuroRegistryBytes -Type $info.Type -Value $Value
        if ($PSCmdlet.ShouldProcess($info.FullName, 'Set registry value')) {
            Write-AsuroRegistryValue -FullName $info.FullName -Bytes $bytes
            if ($PassThru) {
                Get-RegistryValue -Path $keyPath -Name $Name
            }
        }
    }
}

function Remove-RegistryValue {
    <#
    .SYNOPSIS
        Removes an existing registry value.
    .PARAMETER Path
        Absolute path of the containing registry key.
    .PARAMETER Name
        Logical name of the value to remove.
    .EXAMPLE
        Remove-RegistryValue /cfg/example -Name count -WhatIf
    .OUTPUTS
        None.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact='Medium')]
    param(
        [Parameter(Mandatory, Position=0, ValueFromPipelineByPropertyName)]
        [string]$Path,
        [Parameter(Mandatory, Position=1, ValueFromPipelineByPropertyName)]
        [string]$Name
    )
    process {
        $keyPath = Resolve-AsuroRegistryPath -Path $Path -MustExist
        $info = Find-AsuroRegistryValue -Path $keyPath -Name $Name
        if ($PSCmdlet.ShouldProcess($info.FullName, 'Remove registry value')) {
            Remove-Item -LiteralPath $info.FullName -Confirm:$false -WhatIf:$false -ErrorAction Stop
        }
    }
}

function Rename-RegistryValue {
    <#
    .SYNOPSIS
        Renames a registry value while preserving its storage type.
    .PARAMETER Path
        Absolute path of the containing registry key.
    .PARAMETER Name
        Existing logical value name.
    .PARAMETER NewName
        New logical value name without a storage suffix.
    .PARAMETER PassThru
        Returns the renamed registry value.
    .EXAMPLE
        Rename-RegistryValue /cfg/example -Name count -NewName total -PassThru
    .OUTPUTS
        Registry value object with PassThru.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact='Medium')]
    param(
        [Parameter(Mandatory, Position=0, ValueFromPipelineByPropertyName)]
        [string]$Path,
        [Parameter(Mandatory, Position=1, ValueFromPipelineByPropertyName)]
        [string]$Name,
        [Parameter(Mandatory, Position=2)]
        [string]$NewName,
        [switch]$PassThru
    )
    process {
        $keyPath = Resolve-AsuroRegistryPath -Path $Path -MustExist
        $info = Find-AsuroRegistryValue -Path $keyPath -Name $Name
        Assert-AsuroRegistryName -Name $NewName
        if ($null -ne (Find-AsuroRegistryEntry -Path $keyPath -Name $NewName)) {
            throw "Registry entry '$NewName' already exists in '$keyPath'."
        }
        $suffix = Get-AsuroRegistrySuffix -Type $info.Type
        $fileName = $NewName + $suffix
        if ($PSCmdlet.ShouldProcess($info.FullName, "Rename registry value to '$NewName'")) {
            Rename-Item -LiteralPath $info.FullName -NewName $fileName -Confirm:$false -WhatIf:$false -ErrorAction Stop
            if ($PassThru) {
                Get-RegistryValue -Path $keyPath -Name $NewName
            }
        }
    }
}

function Watch-RegistryKey {
    <#
    .SYNOPSIS
        Waits for a registry change notification.
    .DESCRIPTION
        Uses the VFS change revision API. The default scope covers the specified
        key and its descendants. Returns one change event or no output on timeout.
    .PARAMETER Path
        Absolute registry key path. Defaults to /cfg.
    .PARAMETER Scope
        Object, Children or Subtree. Defaults to Subtree.
    .PARAMETER Revision
        Previous revision returned by an earlier watch.
    .PARAMETER TimeoutMilliseconds
        Maximum time to wait. Omit to wait until a notification or cancellation.
    .EXAMPLE
        Watch-RegistryKey -Path /cfg/example -TimeoutMilliseconds 1000
    .OUTPUTS
        Change notification containing Path, PreviousRevision, Revision and Changed.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Position=0, ValueFromPipelineByPropertyName)]
        [string]$Path = '/cfg',
        [ValidateSet('Object', 'Children', 'Subtree')]
        [string]$Scope = 'Subtree',
        [uint64]$Revision,
        [uint32]$TimeoutMilliseconds
    )
    process {
        $keyPath = Resolve-AsuroRegistryPath -Path $Path -MustExist
        $options = @{ Path = $keyPath; Scope = $Scope; ErrorAction = 'Stop' }
        if ($PSBoundParameters.ContainsKey('Revision')) {
            $options.Revision = $Revision
        }
        if ($PSBoundParameters.ContainsKey('TimeoutMilliseconds')) {
            $options.TimeoutMilliseconds = $TimeoutMilliseconds
        }
        Watch-Item @options
    }
}

Export-ModuleMember -Function @(
    'Get-RegistryKey',
    'New-RegistryKey',
    'Remove-RegistryKey',
    'Rename-RegistryKey',
    'Get-RegistryValue',
    'New-RegistryValue',
    'Set-RegistryValue',
    'Remove-RegistryValue',
    'Rename-RegistryValue',
    'Watch-RegistryKey'
)
