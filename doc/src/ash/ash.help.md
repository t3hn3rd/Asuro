# ash.help

Portable parsing and ownership of PowerShell-inspired comment-based help. The parser recognizes block comments delimited by `<#` and `#>` and consecutive line comments marked with `#`. It stores headings and associated text as arena-owned linked sections, retaining repeated examples, links and parameter entries.

`LeadingHelp` and `TrailingHelp` locate help at a script or function boundary. `ParseHelp` extracts the sections and `HelpText` looks up the first matching section by kind and optional parameter name. `FreeHelp` releases the parsed sections. The interpreter owns copied script help through the module registry.

Recognized headings include SYNOPSIS, DESCRIPTION, PARAMETER, EXAMPLE, INPUTS, OUTPUTS, NOTES, LINK, COMPONENT, ROLE, FUNCTIONALITY, FORWARDHELPTARGETNAME, FORWARDHELPCATEGORY, EXTERNALHELP and REMOTEHELPRUNSPACE. External XML help and remote help retrieval need future host and module capabilities.
