# Asuro.Core.Net

The Asuro networking module is an Ash script module installed under `/sys/ash/modules/Asuro.Core.Net`. Version 1.2.0 exports network inspection, DNS resolution and connectivity diagnostics. The implementation uses the existing VFS endpoints through Ash's content and persistent stream interfaces. The module requires `Asuro.Core.Registry` for typed DHCP policy inspection.

## Test-NetConnection

| Parameter | Behavior |
| --- | --- |
| `-ComputerName` | IPv4 address or DNS hostname, positional argument 0, pipeline input and property-name input supported. Defaults to `internetbeacon.msedge.net`. Aliases are `RemoteAddress` and `cn`. |
| `-Port` | TCP port from 1 to 65535. Alias is `RemotePort`. |
| `-CommonTCPPort` | Positional argument 1, accepting HTTP (80), SMB (445), RDP (3389) and WINRM (5985). |
| `-InformationLevel` | Detailed returns a structured diagnostic object, Quiet returns a Boolean without diagnostic warnings. |

The ICMP, explicit TCP port and common TCP port parameter sets are mutually exclusive. The cmdlet offers standard common parameters through the advanced function binder. See the [PowerShell Test-NetConnection reference](https://learn.microsoft.com/powershell/module/nettcpip/test-netconnection) for the compatibility target.

For hostname inputs, `Test-NetConnection` calls `Resolve-DnsName -Type A` and takes the returned `IPAddress` values. The first returned IPv4 address is selected and the full list remains available through `NameResolutionResults`. IPv4 literals are used directly. Failed lookups return an unsuccessful diagnostic result.

ICMP retains the echo endpoint through the request and reply. The module reports reply status and round-trip milliseconds from the provider. TCP retains its ephemeral binding and connect handle through the handshake, reading the status endpoint until the connection succeeds, fails or the wait times out. A cold ARP cache can cause a request to fail initially, so the module retries up to ten times with 250 ms handle-scoped waits between attempts. No application payload is transmitted during the TCP test. Open handles are released in `finally` blocks.

Detailed results expose `ComputerName`, `RemoteAddress`, `NameResolutionResults`, `InterfaceAlias`, `SourceAddress` and `NetRoute`. TCP adds `RemotePort` and `TcpTestSucceeded`; ICMP adds `PingSucceeded` and `PingReplyDetails`. The nested route object exposes `NextHop` and `DestinationPrefix`, and the nested reply object exposes `Status`, `RoundtripTime` and `Address`. The cmdlet uses `Get-NetIPInterface`, `Get-NetIPAddress` and `Get-NetRoute` and selects the longest matching destination prefix. The result uses Ash's list presentation and remains available as structured data for assignment and pipelines.

IPv6, traceroute, route constraints, multiple-interface route selection, IPsec metadata, `Invoke-WebRequest` and `Invoke-RestMethod` remain future work. The current network stack exposes one selected IPv4 interface. The module makes use of its existing DNS cache and transport timeouts.

## Resolve-DnsName

| Parameter | Behavior |
| --- | --- |
| `-Name` | Required DNS hostname at position 0. Accepts pipeline input and input objects with a Name property. ASCII or Punycode labels and an optional final dot are supported. |
| `-Type` | Accepts `A` and `A_AAAA` at position 1. Both currently return IPv4 A records. Defaults to `A_AAAA`. |
| `-CacheOnly` | Opens an existing DNS result for reading, returning completed cached answers without creating directories or initiating a query. |
| `-DnsOnly`, `-NoHostsFile`, `-NoIdn` | Accepted where the existing provider already uses DNS exclusively and accepts ASCII DNS labels. |
| `-QuickTimeout` | Limits the wait for a result to two seconds instead of ten seconds. The shared provider lookup may continue after the caller times out. |

The cmdlet creates validated reverse-label directories under `/dev/net/protocol/dns` as needed, then opens the `@` result file in OpenOrCreate mode. The same handle waits for readiness and reads the answer. It emits one structured object per address, with `Name`, `Type`, `TTL`, `Section` and `IPAddress` properties. The name is the normalized query name and `Section` is `Answer`. The provider exposes resolved IPv4 addresses after following applicable CNAME records, so the individual CNAME records and TTLs are unavailable and `TTL` is null. Lookup failures are reported through the common error handling mechanism.

The initial implementation uses the effective nameservers configured in `dnsd`. Explicit `-Server` selection, PTR, AAAA, MX, TXT and other record types, recursion and transport selection require additional resolver capabilities. See the [Resolve-DnsName reference](https://learn.microsoft.com/powershell/module/dnsclient/resolve-dnsname) for the target syntax.

## Network inspection

The inspection cmdlets return structured objects and use read-only access to the network providers. Adapter names and interface aliases support wildcard filters. Where an address family filter is present, selecting IPv6 returns an empty result because the current network stack exposes IPv4.

| Cmdlet | Supported filters and options | Data sources and result |
| --- | --- | --- |
| `Get-NetAdapter` | `-Name` (`-InterfaceAlias`) | `/dev/net/interfaces`, each adapter's MAC and link endpoints, and the selected adapter policy. |
| `Get-NetIPAddress` | `-IPAddress`, `-InterfaceAlias`, `-AddressFamily` | Current IPv4 address and subnet mask of the selected adapter, with calculated CIDR prefix length. |
| `Get-NetIPInterface` | `-InterfaceAlias`, `-AddressFamily` | Live IPv4 up state and saved DHCP enable policy, read through `Get-RegistryValue`. |
| `Get-NetIPConfiguration` | `-InterfaceAlias`, `-All`, `-Detailed` | Composes the adapter, IP address, IP interface, default route and DNS inspection cmdlets. |
| `Get-NetRoute` | `-DestinationPrefix`, `-NextHop`, `-InterfaceAlias`, `-AddressFamily` | Derives the effective on-link network and default route from the active address, mask and gateway. |
| `Get-NetNeighbor` | `-IPAddress`, `-InterfaceAlias`, `-AddressFamily` | IPv4 neighbor cache entries under `/dev/net/protocol/arp`. |
| `Get-NetTCPConnection` | `-LocalAddress`, `-LocalPort`, `-State` | Enumerates numeric TCP binding directories and accepted connections, reading their status endpoints. |
| `Get-NetUDPEndpoint` | `-LocalAddress`, `-LocalPort` | Enumerates numeric UDP binding directories and their dropped-datagram counters. |
| `Get-DnsClientServerAddress` | `-InterfaceAlias`, `-AddressFamily` | Effective nameserver list and the provider's automatic or manual DNS source. |

`Get-NetAdapter` lists all registered adapters. `Get-NetIPConfiguration` defaults to the selected adapter and supports displaying the others with `-All` or an explicit alias. `IPv4Address`, `IPv4DefaultGateway`, `DNSServer`, `NetAdapter` and `NetIPInterface` remain available as nested objects on the summary result. The other IP configuration cmdlets operate on the selected adapter because the kernel currently maintains one IPv4 configuration.

The TCP provider's idle, listening, connecting, connected, failed and closed states map to Bound, Listen, SynSent, Established and Closed; the original provider state is retained. TCP and UDP enumeration reads only status information and never allocates a binding or consumes receive data. Accepted TCP connections remain discoverable under the listener's `connections` directory, even when the listener itself has closed. Closed or disappearing endpoints are skipped when no status can be read.

Interface indices, adapter speed, route metrics, neighbor reachability state and per-socket owning PIDs are unavailable through the current providers. TCP remote endpoint addresses and ports are likewise unavailable. The cmdlets expose null for these unknown properties, and wildcard local address `0.0.0.0` where the provider specifies a wildcard bind. Further filters and metadata must follow future network provider improvements. The standard PowerShell cmdlet contracts are documented in the [NetTCPIP module reference](https://learn.microsoft.com/powershell/module/nettcpip/), [Get-NetAdapter](https://learn.microsoft.com/powershell/module/netadapter/get-netadapter) and [Get-DnsClientServerAddress](https://learn.microsoft.com/powershell/module/dnsclient/get-dnsclientserveraddress).

## User-run smoke checks

```powershell
Import-Module Asuro.Core.Net
Get-Command -Module Asuro.Core.Net
Get-Help Test-NetConnection -Full

# Test the configured gateway and a DNS name.
$gateway = (Get-Content /dev/net/protocol/ipv4/gateway -Raw).Trim()
Test-NetConnection $gateway
Test-NetConnection example.com -InformationLevel Detailed

# Reachable and unreachable TCP ports, depending on network connectivity.
Test-NetConnection example.com -Port 80
tnc example.com -CommonTCPPort HTTP -InformationLevel Quiet
Test-NetConnection example.com -Port 443 -InformationLevel Quiet
Test-NetConnection example.com -Port 1 -InformationLevel Quiet

# Verify resolution, object properties and pipeline input.
$result = Test-NetConnection example.com -Port 443
$result.RemoteAddress
$result.TcpTestSucceeded
$result.NameResolutionResults
$gateway, 'example.com' | Test-NetConnection -InformationLevel Quiet

# Unknown hostname must produce False in Quiet mode.
Test-NetConnection example.invalid -InformationLevel Quiet

# DNS records, cache reuse, structured output and error handling.
Get-Help Resolve-DnsName -Full
Resolve-DnsName google.com
Resolve-DnsName example.com -Type A -DnsOnly
Resolve-DnsName example.com -CacheOnly
'example.com', 'google.com' | Resolve-DnsName
$dns = Resolve-DnsName google.com
$dns[0].IPAddress
Resolve-DnsName example.invalid -ErrorAction SilentlyContinue

# Inspect adapters, configuration, routes, neighbors and open endpoints.
Get-NetAdapter
Get-NetIPAddress -AddressFamily IPv4
Get-NetIPInterface
Get-NetIPConfiguration -Detailed
Get-NetRoute
Get-NetRoute -DestinationPrefix '0.0.0.0/0'
Get-NetNeighbor
Get-NetTCPConnection
Get-NetTCPConnection -State Listen
Get-NetUDPEndpoint
Get-DnsClientServerAddress

# Compose inspection results and examine a nested object.
Get-NetAdapter | Get-NetIPAddress
$config = Get-NetIPConfiguration
$config.IPv4Address.IPAddress
$config.DNSServer.ServerAddresses
```

To verify endpoint enumeration when no application sockets are open, reserve one TCP binding and one UDP binding. The inspection cmdlets should list their local ports while the owning handles are held.

```powershell
$tcp = [IO.File]::OpenRead('/dev/net/protocol/tcp/bind')
$udp = $null
try {
    $udp = [IO.File]::OpenRead('/dev/net/protocol/udp/bind')
    $buffer = [byte[]]::new(128)
    $count = $tcp.Read($buffer, 0, $buffer.Length)
    [Text.Encoding]::UTF8.GetString($buffer, 0, $count)
    $count = $udp.Read($buffer, 0, $buffer.Length)
    [Text.Encoding]::UTF8.GetString($buffer, 0, $count)
    Get-NetTCPConnection -State Bound
    Get-NetUDPEndpoint
} finally {
    if ($null -ne $udp) { $udp.Close() }
    $tcp.Close()
}
```

The actual success values depend on the active network, DNS configuration and remote firewalls. The successful TCP result indicates the handshake completed. After each call the module closes its binding, control and observer handles, so repeated calls can allocate new ports without retaining a live binding. Tab completion should offer both `-CommonTCPPort` service names and `-InformationLevel` values.

For a failed TCP probe, add `-Verbose` to see the binding path, connect request attempts, provider state transitions and the operation at which any stream exception occurred. The usual diagnostic object retains its success Boolean.

Version 1.2.1 consolidates optional and required snapshot reads in one private helper, preserving stream closure and removing a nested function invocation from network inspection and connectivity diagnostics.
