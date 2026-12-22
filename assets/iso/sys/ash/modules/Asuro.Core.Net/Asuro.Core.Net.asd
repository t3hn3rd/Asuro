@{
    RootModule = 'Asuro.Core.Net.asm'
    ModuleVersion = '1.2.0'
    Description = 'Network inspection and connectivity diagnostics through the Asuro VFS.'
    FunctionsToExport = @(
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
    )
    AliasesToExport = @('tnc')
    RequiredModules = @('Asuro.Core.Registry')
}
