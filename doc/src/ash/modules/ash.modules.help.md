# ash.modules.help

The help command module registers `Get-Help` and its `help` and `man` aliases in Ash.Core. It resolves registered command names, aliases, module names, wildcard patterns and script-file paths. Script-file help is read from the portable host without executing the script. Help supports the basic, Detailed, Full, Examples and Parameter views and filters by Category, Component, Role and Functionality.

Help results are structured objects with properties including Name, Synopsis, Description, Syntax, Parameters, Examples, Inputs, Outputs, Notes, RelatedLinks and Aliases. Their default display uses familiar help headings and indented sections. Assigning or piping the result preserves its properties. Syntax and supported parameter metadata come from the command registry; recognized unsupported parameters are identified in detailed help.

## Authoring help

```powershell
function Get-Greeting {
    <#
    .SYNOPSIS
    Returns a greeting.
    .PARAMETER Name
    Name to greet.
    .EXAMPLE
    Get-Greeting -Name Ash
    .OUTPUTS
    String.
    #>
    param([string]$Name = 'Ash')
    "Hello $Name"
}

Get-Help Get-Greeting -Full
$help = Get-Help Get-Greeting
$help.Synopsis
```

Place a module topic at the beginning of its script module, separated from the first function by at least two blank lines. Function help may appear inside the function body or immediately preceding its definition. Named topics can forward to another registered topic. External XML help, remote help retrieval, Online, ShowWindow and provider-specific Path selection remain compatibility work. See [PowerShell comment-based help](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_comment_based_help).

Advanced scripted commands expose declared parameter aliases, array types, mandatory flags, positions and pipeline binding in generated help. Syntax variants use each declared parameter set's membership and mandatory metadata. Parameter help searches canonical names and aliases.

Shared diagnostic common parameters and their aliases appear in native and advanced command help, including ErrorAction and the diagnostic capture variables.

Commands with ShouldProcess capability display WhatIf, Confirm and their aliases in generated syntax and parameter help.

Generated parameter help includes the portable Decimal type and the regex comparison parameters used by Where-Object and Select-String.
