@{
    RootModule = 'Asuro.Core.Registry.asm'
    ModuleVersion = '1.0.0'
    Description = 'Typed registry management through the Asuro VFS.'
    FunctionsToExport = @(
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
    RequiredModules = @()
}
