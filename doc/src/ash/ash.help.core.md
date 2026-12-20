# ash.help.core

The native Ash.Core module and each of its commands have authored help in the same heading format used by script modules. `RegisterCoreHelp` attaches static help sources to the registered commands and verifies that every native command has a help topic. The common parameter topic is available through `Get-Help about_CommonParameters`.

The common parameter topic documents supported diagnostic actions and capture variables. Get-Error and the diagnostic writing cmdlets describe structured errors, scoped preferences and invocation overrides.

The shared help topic also describes previewing operations with WhatIf. Generated help supplies Confirm and WhatIf metadata for commands declaring ShouldProcess support.

Data and pipeline command topics document regular expression matches, capture metadata and fractional numeric values.

Command syntax, parameter metadata and aliases are generated from the live registry by the [help module](modules/ash.modules.help.md). Authored descriptions and examples describe the currently implemented behavior.

The Ash.Core help table contains topics for all 67 registered native commands as of Ash 1.7.0.
