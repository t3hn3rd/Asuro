<#
.SYNOPSIS
    Provides network diagnostics through the Asuro VFS.
.DESCRIPTION
    Tests IPv4 connectivity using DNS, ICMP echo and TCP connections. Network
    requests use persistent streams and provider change notifications.
.EXAMPLE
    Test-NetConnection example.com -Port 443
.LINK
    Test-NetConnection
.LINK
    Resolve-DnsName
#>

function ConvertTo-AsuroIPv4Address {
    param([string]$Address)

    $parts = @($Address.Split('.'))
    if ($parts.Count -ne 4) { return $null }

    $octets = @()
    foreach ($part in $parts) {
        if ($part.Length -gt 3 -or $part -notmatch '^[0-9]+$') { return $null }
        $octet = [int]$part
        if ($octet -gt 255) { return $null }
        $octets += $octet
    }
    $octets -join '.'
}

function Read-AsuroNetText {
    param([object]$Stream, [int]$Capacity = 512)

    $buffer = [byte[]]::new($Capacity)
    $count = $Stream.Read($buffer, 0, $buffer.Length)
    [System.Text.Encoding]::UTF8.GetString($buffer, 0, $count)
}

function Read-AsuroNetSnapshot {
    param([string]$Path)

    $stream = [System.IO.File]::OpenRead($Path)
    try {
        $text = Read-AsuroNetText -Stream $stream
        $text.Trim()
    } finally {
        $stream.Close()
    }
}

function Resolve-AsuroDnsAddress {
    param([string]$ComputerName, [switch]$CacheOnly, [int]$TimeoutMilliseconds = 10000)

    $name = $ComputerName.Trim()

    if ($name.EndsWith('.')) { $name = $name.Substring(0, $name.Length - 1) }
    if ($name.Length -eq 0 -or $name.Length -gt 253) {
        throw "Invalid DNS name '$ComputerName'."
    }
    if ($name -match '^[0-9.]+$') {
        $literal = ConvertTo-AsuroIPv4Address -Address $name
        if ($null -ne $literal) { throw "Reverse DNS lookup for '$ComputerName' requires PTR record support." }
        throw "Invalid DNS name '$ComputerName'."
    }

    $labels = @($name.ToLowerInvariant().Split('.'))
    foreach ($label in $labels) {
        if ($label.Length -eq 0 -or $label.Length -gt 63 -or $label.StartsWith('-') -or $label.EndsWith('-') -or $label -notmatch '^[a-z0-9-]+$') {
            throw "Invalid DNS name '$ComputerName'."
        }
    }

    $path = '/dev/net/protocol/dns'
    for ($index = $labels.Count - 1; $index -ge 0; $index--) {
        $label = $labels[$index]
        $path = "$path/$label"
        if (-not $CacheOnly) {
            if (-not (Test-Path -LiteralPath $path -PathType Container)) {
                try {
                    New-Item -Path $path -ItemType Directory -Confirm:$false -WhatIf:$false -ErrorAction Stop | Out-Null
                } catch {
                    if (-not (Test-Path -LiteralPath $path -PathType Container)) { throw }
                }
            }
        }
    }

    if ($CacheOnly) {
        try {
            $lookup = [System.IO.File]::OpenRead("$path/@")
        } catch {
            throw "No available cached DNS response for '$ComputerName'."
        }
        $TimeoutMilliseconds = 0
    } else {
        $lookup = [System.IO.File]::Open("$path/@", 'OpenOrCreate', 'ReadWrite')
    }
    try {
        if (-not $lookup.AwaitChange($TimeoutMilliseconds)) {
            if ($CacheOnly) { throw "No completed cached DNS response for '$ComputerName'." }
            throw "DNS lookup for '$ComputerName' timed out."
        }
        $response = Read-AsuroNetText -Stream $lookup
        $addresses = @()
        foreach ($line in ($response -split '\r?\n')) {
            $candidate = ConvertTo-AsuroIPv4Address -Address ($line.Trim())
            if ($null -ne $candidate -and $addresses -notcontains $candidate) {
                $addresses += $candidate
            }
        }
        if ($addresses.Count -eq 0) {
            $reason = $response.Trim()
            if ($reason -eq '') { $reason = 'no address' }
            throw "DNS lookup for '$ComputerName' failed ($reason)."
        }
        [PSCustomObject]@{
            Name = $name.ToLowerInvariant()
            Addresses = $addresses
        }
    } finally {
        $lookup.Close()
    }
}

function Resolve-DnsName {
    <#
    .SYNOPSIS
        Resolves a DNS hostname to its IPv4 addresses.
    .DESCRIPTION
        Queries Asuro's shared DNS resolver and returns one structured object
        per IPv4 address. The resolver uses the configured nameservers and
        reuses cached answers until they expire. CNAME chains are resolved by
        the provider, which exposes the resulting IPv4 addresses.
    .PARAMETER Name
        DNS hostname to resolve. An optional trailing dot is accepted. Supply
        ASCII or Punycode DNS labels.
    .PARAMETER Type
        DNS query type. A and the default A_AAAA are accepted. The current
        provider resolves IPv4 A records for both choices.
    .PARAMETER CacheOnly
        Reads a completed cache entry without creating or waiting for a lookup.
    .PARAMETER DnsOnly
        Use DNS resolution. The current Asuro resolver always uses DNS.
    .PARAMETER NoHostsFile
        Skip the hosts file. The current Asuro resolver uses DNS directly.
    .PARAMETER NoIdn
        Use DNS labels as supplied, without internationalized name conversion.
        ASCII and Punycode labels are already required by the current resolver.
    .PARAMETER QuickTimeout
        Limit the caller's wait to two seconds instead of ten seconds. A shared
        lookup may continue in the DNS service after the caller times out.
    .EXAMPLE
        Resolve-DnsName google.com
        Returns the IPv4 address records for google.com.
    .EXAMPLE
        Resolve-DnsName example.com -Type A -DnsOnly
        Resolves IPv4 A records using the configured DNS resolver.
    .EXAMPLE
        Resolve-DnsName example.com -CacheOnly
        Reads the DNS result if a completed cache entry still exists.
    .EXAMPLE
        'example.com', 'google.com' | Resolve-DnsName
        Resolves names supplied through the pipeline.
    .INPUTS
        Strings or objects with a Name property.
    .OUTPUTS
        Structured DNS address records with Name, Type, TTL, Section and IPAddress.
    .NOTES
        TTL values and individual CNAME records are not exposed by the current
        DNS VFS result. TTL is therefore null. Explicit DNS server selection,
        reverse lookups and other DNS record types need additional provider
        capabilities.
    .LINK
        Test-NetConnection
    .LINK
        https://learn.microsoft.com/powershell/module/dnsclient/resolve-dnsname
    #>
    [CmdletBinding(PositionalBinding=$false)]
    param(
        [Parameter(Mandatory, Position=0, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [ValidateNotNullOrEmpty()]
        [string]$Name,

        [Parameter(Position=1)]
        [ValidateSet('A', 'A_AAAA')]
        [string]$Type = 'A_AAAA',

        [switch]$CacheOnly,
        [switch]$DnsOnly,
        [switch]$NoHostsFile,
        [switch]$NoIdn,
        [switch]$QuickTimeout
    )

    process {
        $timeout = 10000
        if ($QuickTimeout) { $timeout = 2000 }
        $options = @{ ComputerName = $Name; TimeoutMilliseconds = $timeout }
        if ($CacheOnly) { $options.CacheOnly = $true }

        $resolution = $null
        try {
            $resolution = Resolve-AsuroDnsAddress @options
        } catch {
            Write-Error -Message ($_.Exception.Message) -ErrorId 'ResolveDnsNameFailed' -Category ResourceUnavailable -TargetObject $Name
        }

        if ($null -ne $resolution) {
            foreach ($address in $resolution.Addresses) {
                [PSCustomObject]@{
                    Name = $resolution.Name
                    Type = 'A'
                    TTL = $null
                    Section = 'Answer'
                    IPAddress = $address
                }
            }
        }
    }
}

function Send-AsuroNetRequest {
    param([object]$Stream, [object]$WaitStream, [string]$Request)

    $bytes = [System.Text.Encoding]::UTF8.GetBytes($Request)
    Write-Verbose "Sending network request '$Request' ($($bytes.Length) bytes)."
    for ($attempt = 0; $attempt -lt 10; $attempt++) {
        try {
            $Stream.Write($bytes, 0, $bytes.Length)
            return $true
        } catch {
            # A cold ARP cache can reject the request while netd resolves the next hop.
            Write-Verbose "Network request failed on attempt $($attempt + 1): $($_.Exception.Message)"
            if ($attempt -lt 9) { $WaitStream.AwaitChange(250) | Out-Null }
        }
    }
    $false
}

function Invoke-AsuroIcmpEcho {
    param([string]$Address)

    $echo = $null
    $status = 'Unreachable'
    $elapsed = $null
    try {
        $echo = [System.IO.File]::Open('/dev/net/protocol/icmp/echo', 'Open', 'ReadWrite')
        $sent = Send-AsuroNetRequest -Stream $echo -WaitStream $echo -Request $Address
        if ($sent) {
            if ($echo.AwaitChange(6000)) {
                $reply = Read-AsuroNetText -Stream $echo -Capacity 64
                $reply = $reply.Trim()
                if ($reply -match '^reply [0-9]+$') {
                    $elapsed = [int64]($reply.Substring(6))
                    $status = 'Success'
                } elseif ($reply -eq 'ttl expired') {
                    $status = 'TtlExpired'
                } elseif ($reply -eq 'timeout') {
                    $status = 'TimedOut'
                }
            } else {
                $status = 'TimedOut'
            }
        }
    } catch {
        $status = 'Unreachable'
    } finally {
        if ($null -ne $echo) { $echo.Close() }
    }

    $summary = $status
    if ($status -eq 'Success') { $summary = "$elapsed ms" }
    [PSCustomObject]@{
        Name = $summary
        Status = $status
        RoundtripTime = $elapsed
        Address = $Address
    }
}

function Invoke-AsuroTcpProbe {
    param([string]$Address, [int]$Port)

    $binding = $null
    $control = $null
    $statusStream = $null
    $connected = $false
    $stage = 'opening the binding endpoint'
    try {
        $binding = [System.IO.File]::OpenRead('/dev/net/protocol/tcp/bind')
        $stage = 'reading the reserved binding path'
        $path = Read-AsuroNetText -Stream $binding -Capacity 128
        $path = $path.Trim()
        Write-Verbose "TCP binding path: $path"
        if ($path -notmatch '^/dev/net/protocol/tcp/[0-9]+/$') {
            throw 'The TCP provider did not return a binding path.'
        }

        $stage = 'opening the connect endpoint'
        $control = [System.IO.File]::Open(($path + 'connect'), 'Open', 'Write')
        $stage = 'opening the status endpoint'
        $statusStream = [System.IO.File]::OpenRead(($path + 'status'))
        $stage = 'sending the connect request'
        Write-Verbose "Requesting TCP connection to $Address on port $Port."
        $sent = Send-AsuroNetRequest -Stream $control -WaitStream $statusStream -Request "$Address $Port"
        if ($sent) {
            # The status handle was opened before connecting, so revision changes are retained.
            $stage = 'reading the connection state'
            $state = Read-AsuroNetText -Stream $statusStream -Capacity 32
            Write-Verbose "TCP state: $state"
            while ($state -eq 'connecting') {
                $stage = 'waiting for the TCP handshake'
                if (-not $statusStream.AwaitChange(15000)) {
                    Write-Verbose 'TCP handshake wait timed out.'
                    $state = Read-AsuroNetText -Stream $statusStream -Capacity 32
                    Write-Verbose "TCP state: $state"
                    break
                }
                $stage = 'reading the connection state'
                $state = Read-AsuroNetText -Stream $statusStream -Capacity 32
                Write-Verbose "TCP state: $state"
            }
            # The provider reports closed only after an established connection was destroyed.
            $connected = $state -eq 'connected' -or $state -eq 'closed'
        } else {
            Write-Verbose 'TCP connect request was rejected by the provider.'
        }
    } catch {
        Write-Verbose "TCP probe failed while $stage - $($_.Exception.Message)"
        $connected = $false
    } finally {
        if ($null -ne $statusStream) { $statusStream.Close() }
        if ($null -ne $control) { $control.Close() }
        if ($null -ne $binding) { $binding.Close() }
    }
    $connected
}

function Read-AsuroNetOptionalSnapshot {
    param([string]$Path)

    try {
        Read-AsuroNetSnapshot -Path $Path
    } catch {
        return $null
    }
}

function Get-AsuroSelectedInterface {
    $path = Read-AsuroNetOptionalSnapshot -Path '/cfg/asuro/net/interface.txt'
    if ($null -eq $path -or $path -eq '') { return $null }
    $path = $path.TrimEnd('/')
    $alias = Split-Path -Path $path -Leaf
    [PSCustomObject]@{
        InterfaceAlias = $alias
        Path = $path
    }
}

function Test-AsuroNetFilter {
    param([string]$Value, [object]$Patterns)

    if ($null -eq $Patterns -or $Patterns.Count -eq 0) { return $true }
    foreach ($pattern in $Patterns) {
        if ($Value -like $pattern) { return $true }
    }
    $false
}

function Get-AsuroIPv4PrefixLength {
    param([string]$Netmask)

    $prefix = 0
    $zeroSeen = $false
    foreach ($part in $Netmask.Split('.')) {
        $octet = [int]$part
        for ($bit = 128; $bit -gt 0; $bit = $bit -shr 1) {
            if (($octet -band $bit) -ne 0) {
                if ($zeroSeen) { return $null }
                $prefix += 1
            } else {
                $zeroSeen = $true
            }
        }
    }
    $prefix
}

function Get-AsuroIPv4Network {
    param([string]$IPAddress, [int]$PrefixLength)

    $network = @()
    $remaining = $PrefixLength
    foreach ($part in $IPAddress.Split('.')) {
        $octet = [int]$part
        if ($remaining -ge 8) {
            $network += $octet
            $remaining -= 8
        } elseif ($remaining -gt 0) {
            $mask = 256 - (1 -shl (8 - $remaining))
            $network += ($octet -band $mask)
            $remaining = 0
        } else {
            $network += 0
        }
    }
    $network -join '.'
}

function Get-NetAdapter {
    <#
    .SYNOPSIS
        Lists registered network adapters.
    .PARAMETER Name
        Adapter name or wildcard pattern.
    .EXAMPLE
        Get-NetAdapter -Name e1000
    .OUTPUTS
        Adapter objects containing their names, link status, MAC address and VFS path.
    .LINK
        Get-NetIPConfiguration
    #>
    [CmdletBinding(PositionalBinding=$false)]
    param(
        [Parameter(Position=0, ValueFromPipelineByPropertyName)]
        [Alias('InterfaceAlias')]
        [string[]]$Name = @('*')
    )

    process {
        $selected = Get-AsuroSelectedInterface
        $rows = Get-Content -LiteralPath '/dev/net/interfaces' -Raw -ErrorAction Stop
        foreach ($line in ($rows -split '\r?\n')) {
            $parts = @($line.Trim() -split '\s+')
            if ($parts.Count -ne 2) { continue }
            $alias = $parts[0]
            if (-not (Test-AsuroNetFilter -Value $alias -Patterns $Name)) { continue }
            $path = $parts[1].TrimEnd('/')
            $mac = Read-AsuroNetOptionalSnapshot -Path "$path/mac"
            if ($null -ne $mac) { $mac = $mac.Replace(':', '-').ToUpperInvariant() }
            $link = Read-AsuroNetOptionalSnapshot -Path "$path/link"
            $status = 'Unknown'
            if ($link -eq 'up') { $status = 'Up' }
            elseif ($link -eq 'down') { $status = 'Disconnected' }
            [PSCustomObject]@{
                Name = $alias
                InterfaceAlias = $alias
                InterfaceIndex = $null
                Status = $status
                MacAddress = $mac
                LinkSpeed = $null
                Selected = $path -ceq $selected.Path
                VfsPath = $path
            }
        }
    }
}

function Get-NetIPAddress {
    <#
    .SYNOPSIS
        Gets the selected interface's IPv4 address configuration.
    .PARAMETER IPAddress
        IP address or wildcard pattern.
    .PARAMETER InterfaceAlias
        Interface name or wildcard pattern.
    .PARAMETER AddressFamily
        IPv4 or IPv6. The current network stack exposes IPv4 addresses.
    .EXAMPLE
        Get-NetIPAddress -AddressFamily IPv4
    .OUTPUTS
        IP address, interface, prefix length and subnet mask objects.
    .LINK
        Get-NetIPInterface
    #>
    [CmdletBinding(PositionalBinding=$false)]
    param(
        [Parameter(Position=0, ValueFromPipelineByPropertyName)]
        [string[]]$IPAddress = @('*'),
        [Parameter(ValueFromPipelineByPropertyName)]
        [string[]]$InterfaceAlias = @('*'),
        [Alias('Family')]
        [ValidateSet('IPv4', 'IPv6')]
        [string[]]$AddressFamily = @('IPv4', 'IPv6')
    )

    process {
        $selected = Get-AsuroSelectedInterface
        if ($AddressFamily -contains 'IPv4' -and $null -ne $selected) {
            if (Test-AsuroNetFilter -Value $selected.InterfaceAlias -Patterns $InterfaceAlias) {
                $address = Read-AsuroNetSnapshot -Path '/dev/net/protocol/ipv4/address'
                $address = ConvertTo-AsuroIPv4Address -Address $address
                if ($null -ne $address -and $address -ne '0.0.0.0' -and (Test-AsuroNetFilter -Value $address -Patterns $IPAddress)) {
                    $mask = Read-AsuroNetSnapshot -Path '/dev/net/protocol/ipv4/netmask'
                    $mask = ConvertTo-AsuroIPv4Address -Address $mask
                    $prefix = $null
                    if ($null -ne $mask) { $prefix = Get-AsuroIPv4PrefixLength -Netmask $mask }
                    [PSCustomObject]@{
                        IPAddress = $address
                        InterfaceAlias = $selected.InterfaceAlias
                        InterfaceIndex = $null
                        AddressFamily = 'IPv4'
                        PrefixLength = $prefix
                        SubnetMask = $mask
                    }
                }
            }
        }
    }
}

function Get-NetIPInterface {
    <#
    .SYNOPSIS
        Gets the selected interface's IPv4 configuration state.
    .PARAMETER InterfaceAlias
        Interface name or wildcard pattern.
    .PARAMETER AddressFamily
        IPv4 or IPv6.
    .EXAMPLE
        Get-NetIPInterface
    .OUTPUTS
        Interface configuration objects with DHCP mode and connection state.
    .LINK
        Get-NetIPAddress
    #>
    [CmdletBinding(PositionalBinding=$false)]
    param(
        [Parameter(Position=0, ValueFromPipelineByPropertyName)]
        [string[]]$InterfaceAlias = @('*'),
        [Alias('Family')]
        [ValidateSet('IPv4', 'IPv6')]
        [string[]]$AddressFamily = @('IPv4', 'IPv6')
    )

    process {
        $selected = Get-AsuroSelectedInterface
        if ($AddressFamily -contains 'IPv4' -and $null -ne $selected) {
            if (Test-AsuroNetFilter -Value $selected.InterfaceAlias -Patterns $InterfaceAlias) {
                $up = Read-AsuroNetOptionalSnapshot -Path '/dev/net/protocol/ipv4/up'
                $connection = $null
                if ($up -eq 'true') { $connection = 'Connected' }
                elseif ($up -eq 'false') { $connection = 'Disconnected' }
                $dhcp = $null
                try {
                    $setting = Get-RegistryValue -Path '/cfg/asuro/net/protocol/dhcp' -Name enabled -ErrorAction Stop
                    if ($setting.Value) { $dhcp = 'Enabled' } else { $dhcp = 'Disabled' }
                } catch {
                    $dhcp = $null
                }
                [PSCustomObject]@{
                    InterfaceAlias = $selected.InterfaceAlias
                    InterfaceIndex = $null
                    AddressFamily = 'IPv4'
                    Dhcp = $dhcp
                    ConnectionState = $connection
                }
            }
        }
    }
}

function Get-DnsClientServerAddress {
    <#
    .SYNOPSIS
        Gets the effective DNS server addresses.
    .PARAMETER InterfaceAlias
        Interface name or wildcard pattern.
    .PARAMETER AddressFamily
        IPv4 or IPv6.
    .EXAMPLE
        Get-DnsClientServerAddress -AddressFamily IPv4
    .OUTPUTS
        Interface DNS configuration objects containing ServerAddresses.
    .LINK
        Resolve-DnsName
    #>
    [CmdletBinding(PositionalBinding=$false)]
    param(
        [Parameter(Position=0, ValueFromPipelineByPropertyName)]
        [string[]]$InterfaceAlias = @('*'),
        [Alias('Family')]
        [ValidateSet('IPv4', 'IPv6')]
        [string[]]$AddressFamily = @('IPv4', 'IPv6')
    )

    process {
        $selected = Get-AsuroSelectedInterface
        if ($AddressFamily -contains 'IPv4' -and $null -ne $selected) {
            if (Test-AsuroNetFilter -Value $selected.InterfaceAlias -Patterns $InterfaceAlias) {
                $servers = @()
                $text = Get-Content -LiteralPath '/dev/net/protocol/dns/nameservers' -Raw -ErrorAction Stop
                foreach ($line in ($text -split '\r?\n')) {
                    $server = ConvertTo-AsuroIPv4Address -Address ($line.Trim())
                    if ($null -ne $server) { $servers += $server }
                }
                $source = Read-AsuroNetOptionalSnapshot -Path '/dev/net/protocol/dns/source'
                [PSCustomObject]@{
                    InterfaceAlias = $selected.InterfaceAlias
                    InterfaceIndex = $null
                    AddressFamily = 'IPv4'
                    ServerAddresses = $servers
                    Source = $source
                }
            }
        }
    }
}

function Get-NetRoute {
    <#
    .SYNOPSIS
        Gets the effective IPv4 routes.
    .DESCRIPTION
        Returns the on-link subnet and default gateway derived from the active
        IPv4 configuration. The current network stack selects a single interface.
    .PARAMETER DestinationPrefix
        Destination network prefix or wildcard pattern.
    .PARAMETER InterfaceAlias
        Interface name or wildcard pattern.
    .PARAMETER NextHop
        Next hop address or wildcard pattern.
    .PARAMETER AddressFamily
        IPv4 or IPv6.
    .EXAMPLE
        Get-NetRoute -DestinationPrefix '0.0.0.0/0'
    .OUTPUTS
        Route objects with destination prefix and next hop.
    .LINK
        Get-NetIPAddress
    #>
    [CmdletBinding(PositionalBinding=$false)]
    param(
        [Parameter(Position=0, ValueFromPipelineByPropertyName)]
        [string[]]$DestinationPrefix = @('*'),
        [Parameter(ValueFromPipelineByPropertyName)]
        [string[]]$InterfaceAlias = @('*'),
        [string[]]$NextHop = @('*'),
        [Alias('Family')]
        [ValidateSet('IPv4', 'IPv6')]
        [string[]]$AddressFamily = @('IPv4', 'IPv6')
    )

    process {
        $up = Read-AsuroNetOptionalSnapshot -Path '/dev/net/protocol/ipv4/up'
        if ($up -eq 'true' -and $AddressFamily -contains 'IPv4') {
            foreach ($ip in (Get-NetIPAddress -InterfaceAlias $InterfaceAlias -AddressFamily IPv4)) {
                $routes = @()
                if ($null -ne $ip.PrefixLength) {
                    $network = Get-AsuroIPv4Network -IPAddress $ip.IPAddress -PrefixLength $ip.PrefixLength
                    $routes += [PSCustomObject]@{ DestinationPrefix = "$network/$($ip.PrefixLength)"; NextHop = '0.0.0.0' }
                }
                $gateway = Read-AsuroNetOptionalSnapshot -Path '/dev/net/protocol/ipv4/gateway'
                if ($null -ne $gateway) { $gateway = ConvertTo-AsuroIPv4Address -Address $gateway }
                if ($null -ne $gateway -and $gateway -ne '0.0.0.0') {
                    $routes += [PSCustomObject]@{ DestinationPrefix = '0.0.0.0/0'; NextHop = $gateway }
                }
                foreach ($route in $routes) {
                    if ((Test-AsuroNetFilter -Value $route.DestinationPrefix -Patterns $DestinationPrefix) -and (Test-AsuroNetFilter -Value $route.NextHop -Patterns $NextHop)) {
                        [PSCustomObject]@{
                            DestinationPrefix = $route.DestinationPrefix
                            NextHop = $route.NextHop
                            InterfaceAlias = $ip.InterfaceAlias
                            InterfaceIndex = $null
                            AddressFamily = 'IPv4'
                            RouteMetric = $null
                        }
                    }
                }
            }
        }
    }
}

function Get-NetNeighbor {
    <#
    .SYNOPSIS
        Gets IPv4 neighbor entries from the ARP cache.
    .PARAMETER IPAddress
        IP address or wildcard pattern.
    .PARAMETER InterfaceAlias
        Interface name or wildcard pattern.
    .PARAMETER AddressFamily
        IPv4 or IPv6.
    .EXAMPLE
        Get-NetNeighbor
    .OUTPUTS
        Neighbor IP and link-layer address objects.
    .LINK
        Get-NetRoute
    #>
    [CmdletBinding(PositionalBinding=$false)]
    param(
        [Parameter(Position=0, ValueFromPipelineByPropertyName)]
        [string[]]$IPAddress = @('*'),
        [Parameter(ValueFromPipelineByPropertyName)]
        [string[]]$InterfaceAlias = @('*'),
        [Alias('Family')]
        [ValidateSet('IPv4', 'IPv6')]
        [string[]]$AddressFamily = @('IPv4', 'IPv6')
    )

    process {
        $selected = Get-AsuroSelectedInterface
        if ($AddressFamily -contains 'IPv4' -and $null -ne $selected) {
            if (Test-AsuroNetFilter -Value $selected.InterfaceAlias -Patterns $InterfaceAlias) {
                foreach ($entry in (Get-ChildItem -LiteralPath '/dev/net/protocol/arp' -File -ErrorAction Stop)) {
                    if ($entry.Name -notmatch '^([0-9a-f]{2}:){5}[0-9a-f]{2}$') { continue }
                    $address = Read-AsuroNetOptionalSnapshot -Path $entry.FullName
                    if ($null -eq $address) { continue }
                    $address = ConvertTo-AsuroIPv4Address -Address $address
                    if ($null -ne $address -and (Test-AsuroNetFilter -Value $address -Patterns $IPAddress)) {
                        [PSCustomObject]@{
                            IPAddress = $address
                            LinkLayerAddress = $entry.Name.Replace(':', '-').ToUpperInvariant()
                            InterfaceAlias = $selected.InterfaceAlias
                            InterfaceIndex = $null
                            AddressFamily = 'IPv4'
                            State = $null
                        }
                    }
                }
            }
        }
    }
}

function Read-AsuroTcpConnection {
    param([string]$Path, [int]$LocalPort, [uint32]$ConnectionId)

    $providerState = Read-AsuroNetOptionalSnapshot -Path "$Path/status"
    if ($null -eq $providerState) { return $null }
    $state = $null
    $localAddress = $null
    switch ($providerState) {
        'idle' { $state = 'Bound'; $localAddress = '0.0.0.0' }
        'listening' { $state = 'Listen'; $localAddress = '0.0.0.0' }
        'connecting' { $state = 'SynSent' }
        'connected' { $state = 'Established' }
        'failed' { $state = 'Closed' }
        'closed' { $state = 'Closed' }
    }
    [PSCustomObject]@{
        LocalAddress = $localAddress
        LocalPort = $LocalPort
        RemoteAddress = $null
        RemotePort = $null
        State = $state
        OwningProcess = $null
        ProviderState = $providerState
        ConnectionId = $ConnectionId
        VfsPath = $Path
    }
}

function Get-NetTCPConnection {
    <#
    .SYNOPSIS
        Lists TCP bindings and accepted connections.
    .PARAMETER LocalAddress
        Local address or wildcard pattern where the provider exposes it.
    .PARAMETER LocalPort
        Local TCP port filter.
    .PARAMETER State
        Filter by the states exposed by the TCP provider.
    .EXAMPLE
        Get-NetTCPConnection -State Listen
    .OUTPUTS
        TCP connection objects. Remote endpoints and owning PIDs require provider metadata.
    .LINK
        Get-NetUDPEndpoint
    #>
    [CmdletBinding(PositionalBinding=$false)]
    param(
        [Parameter(Position=0)]
        [string[]]$LocalAddress = @('*'),
        [Parameter(Position=1)]
        [uint16[]]$LocalPort = @(),
        [ValidateSet('Bound', 'Listen', 'SynSent', 'Established', 'Closed')]
        [string[]]$State = @()
    )

    process {
        foreach ($entry in (Get-ChildItem -LiteralPath '/dev/net/protocol/tcp' -Directory -ErrorAction Stop)) {
            if ($entry.Name -notmatch '^[0-9]+$') { continue }
            $port = [int]$entry.Name
            if ($port -lt 1 -or $port -gt 65535) { continue }
            if ($LocalPort.Count -gt 0 -and $LocalPort -notcontains $port) { continue }
            $path = $entry.FullName.TrimEnd('/')
            $rootConnection = Read-AsuroTcpConnection -Path $path -LocalPort $port -ConnectionId 0
            $connections = @()
            if ($null -ne $rootConnection) { $connections += $rootConnection }
            if ($null -eq $rootConnection -or $rootConnection.State -eq 'Listen') {
                try {
                    foreach ($child in (Get-ChildItem -LiteralPath "$path/connections" -Directory -ErrorAction Stop)) {
                        if ($child.Name -notmatch '^[0-9]+$') { continue }
                        $connection = Read-AsuroTcpConnection -Path ($child.FullName.TrimEnd('/')) -LocalPort $port -ConnectionId ([uint32]$child.Name)
                        if ($null -ne $connection) { $connections += $connection }
                    }
                } catch {
                    Write-Verbose "TCP listener $port changed while being enumerated."
                }
            }
            foreach ($connection in $connections) {
                if ($State.Count -gt 0 -and $State -notcontains $connection.State) { continue }
                if (Test-AsuroNetFilter -Value $connection.LocalAddress -Patterns $LocalAddress) { $connection }
            }
        }
    }
}

function Get-NetUDPEndpoint {
    <#
    .SYNOPSIS
        Lists bound UDP endpoints.
    .PARAMETER LocalAddress
        Local address or wildcard pattern.
    .PARAMETER LocalPort
        Local UDP port filter.
    .EXAMPLE
        Get-NetUDPEndpoint -LocalPort 68
    .OUTPUTS
        UDP endpoint objects including local ports and dropped datagram counts.
    .LINK
        Get-NetTCPConnection
    #>
    [CmdletBinding(PositionalBinding=$false)]
    param(
        [Parameter(Position=0)]
        [string[]]$LocalAddress = @('*'),
        [Parameter(Position=1)]
        [uint16[]]$LocalPort = @()
    )

    process {
        if (Test-AsuroNetFilter -Value '0.0.0.0' -Patterns $LocalAddress) {
            foreach ($entry in (Get-ChildItem -LiteralPath '/dev/net/protocol/udp' -Directory -ErrorAction Stop)) {
                if ($entry.Name -notmatch '^[0-9]+$') { continue }
                $port = [int]$entry.Name
                if ($port -lt 1 -or $port -gt 65535) { continue }
                if ($LocalPort.Count -gt 0 -and $LocalPort -notcontains $port) { continue }
                $path = $entry.FullName.TrimEnd('/')
                $status = Read-AsuroNetOptionalSnapshot -Path "$path/status"
                if ($null -eq $status) { continue }
                $drops = $null
                if ($status -match '^dropped=[0-9]+$') { $drops = [uint32]($status.Substring(8)) }
                [PSCustomObject]@{
                    LocalAddress = '0.0.0.0'
                    LocalPort = $port
                    OwningProcess = $null
                    DroppedDatagrams = $drops
                    VfsPath = $path
                }
            }
        }
    }
}

function Get-NetIPConfiguration {
    <#
    .SYNOPSIS
        Summarises network interface configuration.
    .PARAMETER InterfaceAlias
        Interface name to inspect.
    .PARAMETER All
        Include adapters without an active IP configuration.
    .PARAMETER Detailed
        Include the full adapter and IP interface objects.
    .EXAMPLE
        Get-NetIPConfiguration -Detailed
    .OUTPUTS
        Configuration objects composed from the individual network inspection cmdlets.
    .LINK
        Get-NetAdapter
    .LINK
        Get-NetIPAddress
    #>
    [CmdletBinding(PositionalBinding=$false)]
    param(
        [Parameter(Position=0, ValueFromPipelineByPropertyName)]
        [string]$InterfaceAlias = '*',
        [switch]$All,
        [switch]$Detailed
    )

    process {
        foreach ($adapter in (Get-NetAdapter -Name $InterfaceAlias)) {
            if (-not $All -and -not $adapter.Selected -and -not $PSBoundParameters.ContainsKey('InterfaceAlias')) { continue }
            $ipInterface = Get-NetIPInterface -InterfaceAlias $adapter.Name -AddressFamily IPv4
            $ip = Get-NetIPAddress -InterfaceAlias $adapter.Name -AddressFamily IPv4
            $gateway = Get-NetRoute -InterfaceAlias $adapter.Name -DestinationPrefix '0.0.0.0/0' -AddressFamily IPv4 | Where-Object { $_.NextHop -ne '0.0.0.0' }
            $dns = Get-DnsClientServerAddress -InterfaceAlias $adapter.Name -AddressFamily IPv4

            if ($null -ne $ip) { $ip | Add-Member -NotePropertyName Name -NotePropertyValue $ip.IPAddress }
            if ($null -ne $gateway) { $gateway | Add-Member -NotePropertyName Name -NotePropertyValue $gateway.NextHop }
            if ($null -ne $dns) { $dns | Add-Member -NotePropertyName Name -NotePropertyValue ($dns.ServerAddresses -join ', ') }
            if ($null -ne $ipInterface) { $ipInterface | Add-Member -NotePropertyName Name -NotePropertyValue $ipInterface.ConnectionState }

            $configuration = [PSCustomObject]@{
                InterfaceAlias = $adapter.Name
                InterfaceIndex = $adapter.InterfaceIndex
                IPv4Address = $ip
                IPv4DefaultGateway = $gateway
                DNSServer = $dns
                NetAdapter = $adapter
                NetIPInterface = $ipInterface
            }
            if ($Detailed) {
                $configuration | Add-Member -NotePropertyMembers @{ MacAddress = $adapter.MacAddress; Dhcp = $ipInterface.Dhcp; LinkStatus = $adapter.Status }
            }
            $configuration | Format-List
        }
    }
}

function Get-AsuroNetRoute {
    param([string]$Address)

    $interface = $null
    $source = $null
    $matchedRoute = $null
    try {
        $ipInterface = Get-NetIPInterface -AddressFamily IPv4
        if ($null -ne $ipInterface) { $interface = $ipInterface.InterfaceAlias }
        if ($ipInterface.ConnectionState -eq 'Connected') {
            $ip = Get-NetIPAddress -InterfaceAlias $interface -AddressFamily IPv4
            if ($null -ne $ip) { $source = $ip.IPAddress }
            if ($null -ne $Address -and $Address -ne '') {
                $longestPrefix = -1
                foreach ($route in (Get-NetRoute -InterfaceAlias $interface -AddressFamily IPv4)) {
                    $parts = @($route.DestinationPrefix.Split('/'))
                    $prefix = [int]$parts[1]
                    $network = Get-AsuroIPv4Network -IPAddress $Address -PrefixLength $prefix
                    if ($prefix -gt $longestPrefix -and $network -eq $parts[0]) {
                        $matchedRoute = $route
                        $longestPrefix = $prefix
                    }
                }
            }
        }
    } catch {
        $matchedRoute = $null
    }

    if ($null -ne $matchedRoute) {
        $matchedRoute | Add-Member -NotePropertyName Name -NotePropertyValue "NextHop: $($matchedRoute.NextHop)"
    }
    [PSCustomObject]@{
        InterfaceAlias = $interface
        SourceAddress = $source
        NetRoute = $matchedRoute
    }
}

function Test-NetConnection {
    <#
    .SYNOPSIS
        Tests IPv4 network connectivity.
    .DESCRIPTION
        Resolves a hostname through DNS and tests ICMP echo by default. Specify
        Port or CommonTCPPort to establish a TCP connection instead. The result
        includes the selected interface, source address and IPv4 next hop when
        available. Quiet returns only the success Boolean.
    .PARAMETER ComputerName
        DNS hostname or IPv4 address. Defaults to internetbeacon.msedge.net.
    .PARAMETER Port
        Target TCP port from 1 through 65535.
    .PARAMETER CommonTCPPort
        Tests a TCP service by name (HTTP, RDP, SMB or WINRM).
    .PARAMETER InformationLevel
        Detailed returns a structured diagnostic object. Quiet returns a Boolean.
    .EXAMPLE
        Test-NetConnection 1.1.1.1
        Sends an ICMP echo request to the specified IPv4 address.
    .EXAMPLE
        Test-NetConnection example.com -Port 443 -InformationLevel Quiet
        Returns whether a TCP connection to port 443 succeeded.
    .EXAMPLE
        Test-NetConnection example.com -CommonTCPPort HTTP
        Tests TCP port 80 using DNS resolution.
    .INPUTS
        String, or objects with a ComputerName, RemoteAddress or cn property.
    .OUTPUTS
        Structured connection diagnostics, or a Boolean in Quiet mode.
    .NOTES
        IPv4 is supported. Traceroute and constrained route diagnostics require
        additional network provider facilities. TCP tests complete only a
        connection handshake and do not send application data.
    .LINK
        https://learn.microsoft.com/powershell/module/nettcpip/test-netconnection
    #>
    [CmdletBinding(DefaultParameterSetName='ICMP', PositionalBinding=$false)]
    param(
        [Parameter(Position=0, ParameterSetName='ICMP', ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [Parameter(Position=0, ParameterSetName='RemotePort', ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [Parameter(Position=0, ParameterSetName='CommonTCPPort', ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [Alias('RemoteAddress', 'cn')]
        [ValidateNotNullOrEmpty()]
        [string]$ComputerName = 'internetbeacon.msedge.net',

        [Parameter(Mandatory, ParameterSetName='RemotePort')]
        [Alias('RemotePort')]
        [ValidateRange(1, 65535)]
        [int]$Port,

        [Parameter(Mandatory, Position=1, ParameterSetName='CommonTCPPort')]
        [ValidateSet('HTTP', 'RDP', 'SMB', 'WINRM')]
        [string]$CommonTCPPort,

        [ValidateSet('Quiet', 'Detailed')]
        [string]$InformationLevel = 'Detailed'
    )

    process {
        $targetPort = 0
        if ($PSBoundParameters.ContainsKey('Port')) { $targetPort = $Port }
        if ($PSBoundParameters.ContainsKey('CommonTCPPort')) {
            $ports = @{ HTTP = 80; RDP = 3389; SMB = 445; WINRM = 5985 }
            $targetPort = $ports[$CommonTCPPort]
        }

        $remoteAddress = $null
        $addresses = @()
        $succeeded = $false
        $pingReply = $null
        try {
            $remoteAddress = ConvertTo-AsuroIPv4Address -Address ($ComputerName.Trim())
            if ($null -eq $remoteAddress) {
                foreach ($record in (Resolve-DnsName -Name $ComputerName -Type A -ErrorAction Stop)) {
                    $addresses += $record.IPAddress
                }
                if ($addresses.Count -eq 0) { throw "No IPv4 address found for '$ComputerName'." }
                $remoteAddress = $addresses[0]
            } else {
                $addresses = @($remoteAddress)
            }
        } catch {
            $remoteAddress = $null
            $addresses = @()
            if ($InformationLevel -ne 'Quiet') { Write-Warning "Name resolution of $ComputerName failed." }
        }

        if ($null -ne $remoteAddress) {
            if ($targetPort -ne 0) {
                $succeeded = Invoke-AsuroTcpProbe -Address $remoteAddress -Port $targetPort
                if (-not $succeeded -and $InformationLevel -ne 'Quiet') {
                    Write-Warning "TCP connect to $remoteAddress on port $targetPort failed."
                }
            } else {
                $pingReply = Invoke-AsuroIcmpEcho -Address $remoteAddress
                $succeeded = $pingReply.Status -eq 'Success'
                if (-not $succeeded -and $InformationLevel -ne 'Quiet') {
                    Write-Warning "Ping to $remoteAddress failed with status $($pingReply.Status)."
                }
            }
        }

        if ($InformationLevel -eq 'Quiet') {
            $succeeded
        } else {
            $route = Get-AsuroNetRoute -Address $remoteAddress
            if ($targetPort -ne 0) {
                $result = [PSCustomObject]@{
                    ComputerName = $ComputerName
                    RemoteAddress = $remoteAddress
                    RemotePort = $targetPort
                    NameResolutionResults = $addresses
                    InterfaceAlias = $route.InterfaceAlias
                    SourceAddress = $route.SourceAddress
                    NetRoute = $route.NetRoute
                    TcpTestSucceeded = $succeeded
                }
            } else {
                $result = [PSCustomObject]@{
                    ComputerName = $ComputerName
                    RemoteAddress = $remoteAddress
                    NameResolutionResults = $addresses
                    InterfaceAlias = $route.InterfaceAlias
                    SourceAddress = $route.SourceAddress
                    NetRoute = $route.NetRoute
                    PingSucceeded = $succeeded
                    PingReplyDetails = $pingReply
                }
            }
            $result | Format-List
        }
    }
}

Set-Alias tnc Test-NetConnection
Export-ModuleMember -Function @(
    'Test-NetConnection',
    'Resolve-DnsName',
    'Get-NetAdapter',
    'Get-NetIPAddress',
    'Get-NetIPInterface',
    'Get-NetIPConfiguration',
    'Get-NetRoute',
    'Get-NetNeighbor',
    'Get-NetTCPConnection',
    'Get-NetUDPEndpoint',
    'Get-DnsClientServerAddress'
) -Alias tnc
