<#
.SYNOPSIS
Demonstrates Ash script modules.
.DESCRIPTION
Exports Get-AshGreeting, which returns a greeting object using a private helper function.
.EXAMPLE
Import-Module Ash.Example
Get-AshGreeting -Name Ash
.LINK
Get-Help Get-AshGreeting
#>


function Get-AshGreetingText {
    param([string]$Name)
    "Hello, $Name!"
}

function Get-AshGreeting {
    <#
    .SYNOPSIS
    Returns a personalised greeting.
    .DESCRIPTION
    Builds a structured object containing the requested name and greeting message.
    .PARAMETER Name
    Name to greet. Defaults to Ash.
    .EXAMPLE
    Get-AshGreeting -Name Kieron
    .OUTPUTS
    PSCustomObject with Name and Greeting properties.
    #>
    param([string]$Name = 'Ash')

    $message = Get-AshGreetingText -Name $Name
    [PSCustomObject]@{
        Name = $Name
        Greeting = $message
    }
}

Export-ModuleMember -Function @('Get-AshGreeting')
