unit ash.help.core;

interface

uses
    ash.modules;

function RegisterCoreHelp(ownerModule : PAshModule) : Boolean;
function CommonHelpTopic : PChar;

implementation

type
    TCoreHelpEntry = record
        Name : PChar;
        Text : PChar;
    end;

const
    CORE_TOPIC : PChar =
        '.SYNOPSIS'#10'Provides the portable foundation of Asuro Shell.'#10 +
        '.DESCRIPTION'#10'Ash.Core exports commands for discovery, help, modules, locations, file content, aliases, history, object pipelines, formatting and background jobs. System capabilities are accessed through the host VFS interface. Script modules can build administration commands from these primitives.'#10 +
        '.EXAMPLE'#10'Get-Command -Module Ash.Core'#10'Lists the commands exported by the core module.'#10 +
        '.EXAMPLE'#10'Get-Help Get-Content -Full'#10'Displays the help for a file content command.'#10 +
        '.INPUTS'#10'Command-specific typed values and file paths.'#10 +
        '.OUTPUTS'#10'Command-specific scalars, collections and structured objects.'#10 +
        '.NOTES'#10'The module is loaded automatically in every Ash session. Recognized parameters that require unimplemented features report a diagnostic.'#10 +
        '.COMPONENT'#10'Ash.Core'#10'.ROLE'#10'User'#10'.FUNCTIONALITY'#10'Shell foundation'#10 +
        '.LINK'#10'Get-Command'#10'.LINK'#10'Get-Help'#10'.LINK'#10'Import-Module';
    COMMON_TOPIC : PChar =
        '.SYNOPSIS'#10'Describes shared cmdlet parameters.'#10 +
        '.DESCRIPTION'#10'Native cmdlets and advanced functions share common parameters. OutVariable captures success output. ErrorAction, WarningAction and InformationAction override preferences for the invocation.'#10 +
        '.EXAMPLE'#10'Get-ChildItem -OutVariable files'#10'Captures the directory entries in the files variable.'#10 +
        '.EXAMPLE'#10'Get-Content /missing -ErrorAction SilentlyContinue -ErrorVariable errors'#10'Captures a nonterminating error without displaying it.'#10 +
        '.EXAMPLE'#10'Set-Content /example.txt -Value new -WhatIf'#10'Previews a supported change without applying it.'#10 +
        '.NOTES'#10'ErrorVariable, WarningVariable and InformationVariable capture diagnostics, with +Name enabling append. OutBuffer, PipelineVariable and ProgressAction remain compatibility work.'#10 +
        '.LINK'#10'Get-Help';
    CORE_HELP : array[0..82] of TCoreHelpEntry = (
        (Name: 'Get-Help'; Text:
            '.SYNOPSIS'#10'Displays help for Ash commands, modules and scripts.'#10 +
            '.DESCRIPTION'#10'Searches the loaded command registry and displays authored help together with syntax and parameter metadata. Aliases resolve to their target commands. Help objects can be captured or inspected in a pipeline.'#10 +
            '.PARAMETER Name'#10'Command name, alias, module name, script path or wildcard pattern. Defaults to Get-Help when no filters are supplied.'#10 +
            '.PARAMETER Full'#10'Includes all parameter details, examples, input and output information, notes and links.'#10 +
            '.PARAMETER Detailed'#10'Includes parameter descriptions and examples in addition to the basic help.'#10 +
            '.PARAMETER Examples'#10'Displays the usage examples.'#10 +
            '.PARAMETER Parameter'#10'Selects parameter help by name or wildcard pattern.'#10 +
            '.PARAMETER Category'#10'Filters topics by help category, such as Cmdlet, Function, Module or ExternalScript.'#10 +
            '.PARAMETER Component'#10'Filters topics by component tags.'#10 +
            '.PARAMETER Functionality'#10'Filters topics by functionality tags.'#10 +
            '.PARAMETER Role'#10'Filters topics by role tags.'#10 +
            '.EXAMPLE'#10'Get-Help Set-Content -Full'#10'.EXAMPLE'#10'Get-Help Get-ChildItem -Parameter Path'#10 +
            '.EXAMPLE'#10'Get-Help Ash.Core'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'Structured help information.'#10 +
            '.NOTES'#10'Online and ShowWindow require host capabilities that are not available in this version. External XML help is future compatibility work.'#10 +
            '.LINK'#10'Get-Command'#10'.LINK'#10'about_CommonParameters'),
        (Name: 'Write-Output'; Text:
            '.SYNOPSIS'#10'Emits values into the success output stream.'#10 +
            '.DESCRIPTION'#10'Returns input values as objects. Arrays are enumerated unless NoEnumerate is supplied. Values can be assigned, formatted or passed to another command.'#10 +
            '.PARAMETER InputObject'#10'One or more values to emit.'#10'.PARAMETER NoEnumerate'#10'Preserves an array as a single pipeline value.'#10 +
            '.EXAMPLE'#10'Write-Output one,two'#10'.EXAMPLE'#10'1..3 | Write-Output'#10 +
            '.INPUTS'#10'Any Ash object.'#10'.OUTPUTS'#10'The supplied values.'#10'.LINK'#10'Write-Host'#10'.LINK'#10'ForEach-Object'),
        (Name: 'Write-Host'; Text:
            '.SYNOPSIS'#10'Writes text to the host display.'#10 +
            '.DESCRIPTION'#10'Converts values to text and writes them using the host stream independently of ordinary object results.'#10 +
            '.PARAMETER Object'#10'Values to display.'#10'.PARAMETER Separator'#10'Text placed between values. Defaults to a space.'#10'.PARAMETER NoNewline'#10'Omits the final newline.'#10 +
            '.EXAMPLE'#10'Write-Host -Separator / one two'#10'.INPUTS'#10'Any Ash object.'#10'.OUTPUTS'#10'None. Text is sent to the host.'#10 +
            '.NOTES'#10'Foreground and background color parameters are recognized but not implemented.'#10'.LINK'#10'Write-Output'),
        (Name: 'Get-Command'; Text:
            '.SYNOPSIS'#10'Discovers available commands and executables.'#10 +
            '.DESCRIPTION'#10'Searches registered cmdlets, functions and aliases. Executable discovery uses the host PATH when applicable.'#10 +
            '.PARAMETER Name'#10'Command name or wildcard pattern.'#10'.PARAMETER Module'#10'Filter by the exporting module.'#10'.PARAMETER Verb'#10'Filter by command verb.'#10'.PARAMETER Noun'#10'Filter by command noun.'#10 +
            '.PARAMETER CommandType'#10'Filter by command kind, including Cmdlet, Function, Alias or Application.'#10'.PARAMETER TotalCount'#10'Limit the number of matches.'#10 +
            '.PARAMETER Syntax'#10'Return syntax instead of command objects.'#10'.PARAMETER All'#10'Include shadowed commands.'#10'.PARAMETER ListImported'#10'Restrict discovery to registered commands.'#10'.PARAMETER ParameterName'#10'Filter commands exposing a supported parameter name.'#10 +
            '.EXAMPLE'#10'Get-Command -Module Ash.Core'#10'.EXAMPLE'#10'Get-Command Get-Content -Syntax'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'Command metadata objects or syntax strings.'#10'.LINK'#10'Get-Help'#10'.LINK'#10'Get-Alias'),
        (Name: 'Import-Module'; Text:
            '.SYNOPSIS'#10'Loads an Ash script module from VFS.'#10 +
            '.DESCRIPTION'#10'Discovers modules through ASModulePath or an explicit path. Dependencies and nested modules load first. Initialization runs in a private scope. Repeated imports can republish selected members.'#10 +
            '.PARAMETER Name'#10'Module names or paths to .asm, .asd, .psm1 or .psd1 files.'#10'.PARAMETER Global'#10'Requests global import scope.'#10'.PARAMETER PassThru'#10'Returns module metadata after import.'#10 +
            '.PARAMETER MinimumVersion'#10'Lowest acceptable module version.'#10'.PARAMETER MaximumVersion'#10'Highest acceptable module version.'#10'.PARAMETER RequiredVersion'#10'Exact version to import.'#10 +
            '.PARAMETER Force'#10'Reload a script module at the session scope.'#10'.PARAMETER NoClobber'#10'Skip conflicting command and variable names.'#10 +
            '.PARAMETER Prefix'#10'Prefix imported command names.'#10'.PARAMETER Function'#10'Select imported functions by name pattern.'#10 +
            '.PARAMETER Alias'#10'Select imported aliases by name pattern.'#10'.PARAMETER Variable'#10'Select imported variables by name pattern.'#10 +
            '.EXAMPLE'#10'Import-Module Tools'#10'.EXAMPLE'#10'Import-Module /sys/ash/modules/Tools/Tools.asd -PassThru'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'Module metadata with PassThru; otherwise none.'#10 +
            '.NOTES'#10'One publication and version per top-level module name is active. Binary modules and advanced scope options remain compatibility work.'#10'.LINK'#10'Get-Module'#10'.LINK'#10'Remove-Module'#10'.LINK'#10'Get-Help'),
        (Name: 'Clear-Host'; Text:
            '.SYNOPSIS'#10'Clears the terminal display.'#10'.DESCRIPTION'#10'Sends terminal clear and cursor-home control sequences to the host.'#10 +
            '.EXAMPLE'#10'Clear-Host'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'None.'#10'.LINK'#10'Write-Host'),
        (Name: 'Get-Location'; Text:
            '.SYNOPSIS'#10'Returns the current working directory.'#10'.DESCRIPTION'#10'Reads the session working location through the host and returns a location object.'#10 +
            '.EXAMPLE'#10'Get-Location'#10'.EXAMPLE'#10'$location = Get-Location; $location.Path'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'A location object with a Path property.'#10'.LINK'#10'Set-Location'),
        (Name: 'Set-Location'; Text:
            '.SYNOPSIS'#10'Changes the current working directory.'#10'.DESCRIPTION'#10'Changes to an absolute or relative VFS directory. Invalid locations leave the current directory intact.'#10 +
            '.PARAMETER Path'#10'Directory to enter.'#10'.PARAMETER LiteralPath'#10'Directory path treated literally.'#10'.PARAMETER PassThru'#10'Returns the resulting location.'#10 +
            '.EXAMPLE'#10'Set-Location /bin'#10'.EXAMPLE'#10'cd ..'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'Location object with PassThru; otherwise none.'#10'.LINK'#10'Get-Location'#10'.LINK'#10'Get-ChildItem'),
        (Name: 'Get-ChildItem'; Text:
            '.SYNOPSIS'#10'Lists files and directories.'#10'.DESCRIPTION'#10'Reads directory or item metadata through VFS. Results contain named properties such as Name, FullName, Length and PSIsContainer.'#10 +
            '.PARAMETER Path'#10'Directory or file to list. Defaults to the working directory.'#10'.PARAMETER LiteralPath'#10'Exact item path.'#10'.PARAMETER Filter'#10'Filename wildcard filter.'#10 +
            '.PARAMETER Include'#10'Filename pattern to include.'#10'.PARAMETER Exclude'#10'Filename pattern to exclude.'#10'.PARAMETER Recurse'#10'Visits child directories.'#10'.PARAMETER Depth'#10'Limits recursion depth.'#10 +
            '.PARAMETER Name'#10'Emits names instead of metadata objects.'#10'.PARAMETER File'#10'Returns only files.'#10'.PARAMETER Directory'#10'Returns only directories.'#10 +
            '.EXAMPLE'#10'Get-ChildItem /bin -Recurse'#10'.EXAMPLE'#10'$files = Get-ChildItem /bin; $files[0].FullName'#10 +
            '.INPUTS'#10'None.'#10'.OUTPUTS'#10'File and directory objects, or strings with Name.'#10'.LINK'#10'Get-Content'#10'.LINK'#10'Set-Location'),
        (Name: 'Get-Content'; Text:
            '.SYNOPSIS'#10'Reads content from a VFS item.'#10'.DESCRIPTION'#10'Reads files as text-line objects, whole text strings or integer byte values. Paths can also arrive through the pipeline.'#10 +
            '.PARAMETER Path'#10'One or more item paths; wildcard filenames are supported.'#10'.PARAMETER LiteralPath'#10'One or more exact paths.'#10'.PARAMETER Raw'#10'Returns the whole text with its line endings, or an array of bytes.'#10 +
            '.PARAMETER TotalCount'#10'Returns the first specified number of records.'#10'.PARAMETER Tail'#10'Returns the last specified number of records.'#10'.PARAMETER ReadCount'#10'Groups the specified number of records into an array; zero or negative groups all records.'#10 +
            '.PARAMETER Delimiter'#10'Separates text using a custom delimiter, retaining it in each record.'#10'.PARAMETER Encoding'#10'Selects UTF-8, ASCII, UTF-16 or UTF-32 decoding. BOMs are detected.'#10 +
            '.PARAMETER AsByteStream'#10'Emits integer bytes from 0 through 255.'#10 +
            '.PARAMETER Filter'#10'Restricts matching filenames.'#10'.PARAMETER Include'#10'Includes matching filename patterns.'#10'.PARAMETER Exclude'#10'Excludes matching filename patterns.'#10 +
            '.EXAMPLE'#10'Get-Content /data/message.txt -Tail 5'#10'.EXAMPLE'#10'$text = Get-Content /data/message.txt -Raw'#10 +
            '.INPUTS'#10'Paths or objects exposing FullName, PSPath or Path.'#10'.OUTPUTS'#10'Text lines, strings, integer bytes or grouped arrays.'#10 +
            '.PARAMETER Wait'#10'Waits for additional data from a provider with change notifications.'#10 +
            '.NOTES'#10'Raw byte reads produce compact byte arrays.'#10'.LINK'#10'Set-Content'#10'.LINK'#10'Add-Content'#10'.LINK'#10'Clear-Content'),
        (Name: 'Watch-Item'; Text:
            '.SYNOPSIS'#10'Waits for a VFS item notification.'#10'.DESCRIPTION'#10'Returns a revision record when a supported provider signals.'#10 +
            '.PARAMETER Path'#10'Item to watch.'#10'.PARAMETER Scope'#10'Object, Children or Subtree.'#10 +
            '.PARAMETER Revision'#10'Optional previously observed revision.'#10'.PARAMETER TimeoutMilliseconds'#10'Optional finite wait duration.'#10 +
            '.EXAMPLE'#10'Watch-Item /cfg -Scope Subtree'#10'.NOTES'#10'A timeout produces no output.'#10'.LINK'#10'Get-Content'),
        (Name: 'Set-Content'; Text:
            '.SYNOPSIS'#10'Replaces the content of an item.'#10'.DESCRIPTION'#10'Writes text or binary values to VFS files. Creates missing files when the provider supports creation.'#10 +
            '.PARAMETER Path'#10'One or more destination paths.'#10'.PARAMETER LiteralPath'#10'Exact destination paths.'#10'.PARAMETER Value'#10'Values to write, converted to text unless AsByteStream is selected.'#10 +
            '.PARAMETER NoNewline'#10'Concatenates text values without line endings.'#10'.PARAMETER PassThru'#10'Returns the written values.'#10'.PARAMETER AsByteStream'#10'Writes validated integer byte values from 0 through 255.'#10 +
            '.PARAMETER Encoding'#10'Selects UTF-8, ASCII, Unicode, BigEndianUnicode, UTF32 or BigEndianUTF32.'#10'.PARAMETER WhatIf'#10'Displays the proposed operation without writing.'#10 +
            '.EXAMPLE'#10'Set-Content /dev/clipboard Hello -NoNewline'#10'.EXAMPLE'#10'Write-Output one,two | Set-Content /data/messages.txt'#10 +
            '.INPUTS'#10'Values or path objects with an explicit Value.'#10'.OUTPUTS'#10'Written values with PassThru; otherwise none.'#10 +
            '.NOTES'#10'Replacement uses the provider VFS replacement contract.'#10'.LINK'#10'Get-Content'#10'.LINK'#10'Add-Content'#10'.LINK'#10'Clear-Content'),
        (Name: 'Add-Content'; Text:
            '.SYNOPSIS'#10'Appends content to a file.'#10'.DESCRIPTION'#10'Writes text or binary values at the end of a file, preserving existing contents. Creates missing files when supported.'#10 +
            '.PARAMETER Path'#10'One or more destination paths.'#10'.PARAMETER LiteralPath'#10'Exact destination paths.'#10'.PARAMETER Value'#10'Values to append.'#10'.PARAMETER NoNewline'#10'Omits line endings between and after values.'#10'.PARAMETER PassThru'#10'Returns appended values.'#10 +
            '.PARAMETER AsByteStream'#10'Appends integer byte values.'#10'.PARAMETER Encoding'#10'Selects a supported encoding. Defaults to the existing BOM or UTF-8.'#10'.PARAMETER WhatIf'#10'Displays the proposed operation without writing.'#10 +
            '.EXAMPLE'#10'Add-Content /data/messages.txt "next entry"'#10'.INPUTS'#10'Values or path objects with an explicit Value.'#10'.OUTPUTS'#10'Written values with PassThru; otherwise none.'#10 +
            '.NOTES'#10'Append requires a regular file stream. Non-appendable device endpoints are rejected.'#10'.LINK'#10'Get-Content'#10'.LINK'#10'Set-Content'),
        (Name: 'Clear-Content'; Text:
            '.SYNOPSIS'#10'Empties existing content.'#10'.DESCRIPTION'#10'Clears an existing item using the provider clear operation.'#10 +
            '.PARAMETER Path'#10'One or more existing item paths.'#10'.PARAMETER LiteralPath'#10'Exact existing paths.'#10'.PARAMETER WhatIf'#10'Displays the proposed operation without changing content.'#10 +
            '.EXAMPLE'#10'Clear-Content /data/messages.txt'#10'.INPUTS'#10'Paths or path objects.'#10'.OUTPUTS'#10'None.'#10 +
            '.NOTES'#10'The provider must support clearing the item.'#10'.LINK'#10'Get-Content'#10'.LINK'#10'Set-Content'),
        (Name: 'Set-Alias'; Text:
            '.SYNOPSIS'#10'Creates or updates a command alias.'#10'.DESCRIPTION'#10'Registers an alternative name for a command in the current session.'#10 +
            '.PARAMETER Name'#10'Alias name.'#10'.PARAMETER Value'#10'Target command name.'#10'.PARAMETER PassThru'#10'Returns alias metadata.'#10 +
            '.EXAMPLE'#10'Set-Alias say Write-Host'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'Alias object with PassThru; otherwise none.'#10'.LINK'#10'Get-Alias'#10'.LINK'#10'Get-Command'),
        (Name: 'Get-Alias'; Text:
            '.SYNOPSIS'#10'Lists aliases and their definitions.'#10'.DESCRIPTION'#10'Returns session alias objects with the short command name and its destination.'#10 +
            '.PARAMETER Name'#10'Alias name or pattern.'#10'.PARAMETER Definition'#10'Filter by target command.'#10'.PARAMETER Exclude'#10'Exclude matching alias names.'#10'.PARAMETER Scope'#10'Select the supported session scope.'#10 +
            '.EXAMPLE'#10'Get-Alias gc'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'Alias metadata objects.'#10'.LINK'#10'Set-Alias'),
        (Name: 'Get-History'; Text:
            '.SYNOPSIS'#10'Returns commands from the current session history.'#10'.DESCRIPTION'#10'History entries contain stable identifiers, original command text and execution status.'#10 +
            '.PARAMETER Id'#10'Select a history entry by its identifier.'#10'.PARAMETER Count'#10'Select the latest specified number of entries.'#10 +
            '.EXAMPLE'#10'Get-History -Count 5'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'History objects.'#10'.LINK'#10'Get-Command'),
        (Name: 'Where-Object'; Text:
            '.SYNOPSIS'#10'Filters pipeline values.'#10'.DESCRIPTION'#10'Keeps objects accepted by a script-block predicate or a supported property comparison. The current object is available as $_.'#10 +
            '.PARAMETER FilterScript'#10'Predicate script block.'#10'.PARAMETER Property'#10'Property name for comparison.'#10'.PARAMETER Value'#10'Comparison value.'#10 +
            '.PARAMETER Match'#10'Tests the property against a regular expression.'#10'.PARAMETER NotMatch'#10'Selects properties that fail the regular expression.'#10 +
            '.EXAMPLE'#10'Get-ChildItem | Where-Object { $_.Length -gt 0 }'#10'.INPUTS'#10'Any Ash object.'#10'.OUTPUTS'#10'Matching input objects.'#10'.LINK'#10'ForEach-Object'#10'.LINK'#10'Select-Object'),
        (Name: 'ForEach-Object'; Text:
            '.SYNOPSIS'#10'Runs a script block for pipeline values.'#10'.DESCRIPTION'#10'Evaluates a script block for each input object with $_ and $PSItem referring to the current item.'#10 +
            '.PARAMETER Process'#10'Script block evaluated for every object.'#10'.PARAMETER InputObject'#10'Explicit input value.'#10 +
            '.EXAMPLE'#10'1..5 | ForEach-Object { $_ * 2 }'#10'.INPUTS'#10'Any Ash object.'#10'.OUTPUTS'#10'Values emitted by the script block.'#10'.LINK'#10'Where-Object'),
        (Name: 'Select-Object'; Text:
            '.SYNOPSIS'#10'Selects objects and their properties.'#10'.DESCRIPTION'#10'Projects selected properties and can limit or expand pipeline results using supported parameters.'#10 +
            '.PARAMETER Property'#10'Names, scriptblocks or calculated property hashtables with Name and Expression.'#10'.PARAMETER ExpandProperty'#10'Emit the selected property value.'#10'.PARAMETER First'#10'Select initial items.'#10'.PARAMETER Last'#10'Select final items.'#10 +
            '.PARAMETER InputObject'#10'Explicit input values.'#10'.EXAMPLE'#10'Get-ChildItem | Select-Object Name,@{Name=''KB'';Expression={$_.Length / 1024}}'#10 +
            '.EXAMPLE'#10'Get-ChildItem | Select-Object Name,Length'#10'.INPUTS'#10'Any Ash object.'#10'.OUTPUTS'#10'Projected objects or property values.'#10'.LINK'#10'Where-Object'#10'.LINK'#10'Sort-Object'),
        (Name: 'Sort-Object'; Text:
            '.SYNOPSIS'#10'Orders object pipeline values.'#10'.DESCRIPTION'#10'Sorts values directly or compares their named properties.'#10 +
            '.PARAMETER Property'#10'Property names, scriptblocks or calculated keys with Ascending or Descending.'#10'.PARAMETER Descending'#10'Reverse the comparison order.'#10'.PARAMETER InputObject'#10'Explicit input values.'#10 +
            '.PARAMETER Unique'#10'Select unique sorted values.'#10 +
            '.EXAMPLE'#10'Get-ChildItem | Sort-Object Length -Descending'#10'.INPUTS'#10'Any Ash object.'#10'.OUTPUTS'#10'Ordered input values.'#10'.LINK'#10'Select-Object'#10'.LINK'#10'Measure-Object'),
        (Name: 'Measure-Object'; Text:
            '.SYNOPSIS'#10'Measures pipeline objects.'#10'.DESCRIPTION'#10'Counts input values and supports numeric measurements including fractional sums, minimum and maximum.'#10 +
            '.PARAMETER Property'#10'Property name or scriptblock whose results are measured.'#10'.PARAMETER Sum'#10'Include the numeric sum.'#10'.PARAMETER Minimum'#10'Include the lowest value.'#10'.PARAMETER Maximum'#10'Include the highest value.'#10 +
            '.PARAMETER InputObject'#10'Explicit input values.'#10'.EXAMPLE'#10'1..5 | Measure-Object -Sum -Minimum -Maximum'#10'.INPUTS'#10'Any Ash object; numeric sum requires numeric values.'#10'.OUTPUTS'#10'A measurement object.'#10'.LINK'#10'Sort-Object'),
        (Name: 'Format-Table'; Text:
            '.SYNOPSIS'#10'Displays objects in aligned columns.'#10'.DESCRIPTION'#10'Uses the shared object formatter to produce padded tables. Properties can be projected into a selected column order.'#10 +
            '.PARAMETER Property'#10'Names or calculated columns with Name, Expression, Width, Alignment and FormatString.'#10'.PARAMETER AutoSize'#10'Requests content-aware column widths.'#10 +
            '.PARAMETER InputObject'#10'Explicit objects to format.'#10'.PARAMETER GroupBy'#10'Groups consecutive objects by a property or expression.'#10'.PARAMETER HideTableHeaders'#10'Omits headings and separator lines.'#10 +
            '.EXAMPLE'#10'Get-ChildItem | Format-Table Name,Length -AutoSize'#10'.INPUTS'#10'Any Ash object.'#10'.OUTPUTS'#10'Objects with selected display properties.'#10'.LINK'#10'Format-List'),
        (Name: 'Format-List'; Text:
            '.SYNOPSIS'#10'Displays object properties as named rows.'#10'.DESCRIPTION'#10'Selects list presentation for pipeline objects and supports property projection.'#10 +
            '.PARAMETER Property'#10'Names or calculated properties with Name, Expression and FormatString.'#10'.PARAMETER InputObject'#10'Explicit objects to format.'#10'.PARAMETER GroupBy'#10'Groups consecutive objects by a property or expression.'#10 +
            '.EXAMPLE'#10'Get-ChildItem /bin/app/ash | Format-List Name,FullName'#10'.INPUTS'#10'Any Ash object.'#10'.OUTPUTS'#10'Objects with list presentation.'#10'.LINK'#10'Format-Table'),
        (Name: 'Start-Job'; Text:
            '.SYNOPSIS'#10'Starts an independent Ash background job.'#10'.DESCRIPTION'#10'Runs a script block in a separate interpreter process with inherited location and environment.'#10 +
            '.PARAMETER ScriptBlock'#10'Source to execute in the background.'#10'.EXAMPLE'#10'$job = Start-Job { Write-Output hello }'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'A job object.'#10 +
            '.NOTES'#10'Parent variables and functions are not captured. Job output is collected as text with bounded storage.'#10'.LINK'#10'Get-Job'#10'.LINK'#10'Receive-Job'),
        (Name: 'Get-Job'; Text:
            '.SYNOPSIS'#10'Lists background jobs in this session.'#10'.DESCRIPTION'#10'Returns job identifiers, state, command and information about retained output.'#10 +
            '.PARAMETER Id'#10'Job identifier to select.'#10'.PARAMETER Job'#10'Job object to select.'#10'.EXAMPLE'#10'Get-Job'#10'.INPUTS'#10'Job objects or identifiers.'#10'.OUTPUTS'#10'Job metadata objects.'#10'.LINK'#10'Start-Job'#10'.LINK'#10'Receive-Job'),
        (Name: 'Receive-Job'; Text:
            '.SYNOPSIS'#10'Receives retained background job output.'#10'.DESCRIPTION'#10'Emits the text results collected from a background child. By default, received results are released.'#10 +
            '.PARAMETER Id'#10'Job identifier.'#10'.PARAMETER Job'#10'Job object.'#10'.PARAMETER Wait'#10'Wait for job completion before receiving output.'#10'.PARAMETER Keep'#10'Keep output available for another receive operation.'#10 +
            '.EXAMPLE'#10'Receive-Job -Id $job.Id -Wait'#10'.INPUTS'#10'Job objects or identifiers.'#10'.OUTPUTS'#10'Job output text values.'#10'.LINK'#10'Get-Job'#10'.LINK'#10'Wait-Job'),
        (Name: 'Wait-Job'; Text:
            '.SYNOPSIS'#10'Waits for a background job to finish.'#10'.DESCRIPTION'#10'Drains available job output while waiting and returns finished job metadata.'#10 +
            '.PARAMETER Id'#10'Job identifier.'#10'.PARAMETER Job'#10'Job object.'#10'.EXAMPLE'#10'Get-Job | Wait-Job'#10'.INPUTS'#10'Job objects or identifiers.'#10'.OUTPUTS'#10'Completed job objects.'#10'.LINK'#10'Receive-Job'#10'.LINK'#10'Stop-Job'),
        (Name: 'Stop-Job'; Text:
            '.SYNOPSIS'#10'Stops a running background job.'#10'.DESCRIPTION'#10'Cancels the child process and retains collected job output.'#10 +
            '.PARAMETER Id'#10'Job identifier.'#10'.PARAMETER Job'#10'Job object.'#10'.PARAMETER PassThru'#10'Returns the stopped job object.'#10'.EXAMPLE'#10'Stop-Job -Id $job.Id -PassThru'#10'.INPUTS'#10'Job objects or identifiers.'#10'.OUTPUTS'#10'Job object with PassThru; otherwise none.'#10'.LINK'#10'Remove-Job'),
        (Name: 'Remove-Job'; Text:
            '.SYNOPSIS'#10'Removes a job and its retained resources.'#10'.DESCRIPTION'#10'Removes a finished job from the session. Force permits removal and cancellation of a running job.'#10 +
            '.PARAMETER Id'#10'Job identifier.'#10'.PARAMETER Job'#10'Job object.'#10'.PARAMETER Force'#10'Permits stopping and removing an active job.'#10'.EXAMPLE'#10'Remove-Job -Id $job.Id'#10'.INPUTS'#10'Job objects or identifiers.'#10'.OUTPUTS'#10'None.'#10'.LINK'#10'Stop-Job'#10'.LINK'#10'Get-Job'),
        (Name: 'Get-Unique'; Text: '.SYNOPSIS'#10'Returns distinct adjacent values.'#10'.DESCRIPTION'#10'Compares consecutive input values, typically from Sort-Object.'#10'.PARAMETER InputObject'#10'Value to compare.'#10'.PARAMETER CaseInsensitive'#10'Ignore case when comparing strings.'#10'.EXAMPLE'#10'1,1,2 | Get-Unique'#10'.INPUTS'#10'Ash values.'#10'.OUTPUTS'#10'Distinct consecutive values.'#10'.LINK'#10'Sort-Object'),
        (Name: 'Group-Object'; Text: '.SYNOPSIS'#10'Groups input by value or property.'#10'.PARAMETER Property'#10'Property name or expression whose result identifies groups.'#10'.PARAMETER InputObject'#10'Input value.'#10 +
            '.PARAMETER NoElement'#10'Omits the group collection from default display.'#10'.EXAMPLE'#10'Get-ChildItem | Group-Object Type'#10'.INPUTS'#10'Ash values.'#10'.OUTPUTS'#10'Group objects with Count, Name and Group properties.'),
        (Name: 'Compare-Object'; Text: '.SYNOPSIS'#10'Compares two collections.'#10'.PARAMETER ReferenceObject'#10'Reference collection.'#10'.PARAMETER DifferenceObject'#10'Second collection, or pipeline input.'#10'.PARAMETER Property'#10'Properties to compare.'#10'.PARAMETER IncludeEqual'#10'Includes matching values.'#10'.PARAMETER ExcludeDifferent'#10'Omits differences.'#10'.PARAMETER PassThru'#10'Returns original input values.'#10'.EXAMPLE'#10'$a = 1..3; $b = 2..4; Compare-Object $a $b'#10'.INPUTS'#10'Difference collection values.'#10'.OUTPUTS'#10'Comparison objects.'),
        (Name: 'Get-Member'; Text: '.SYNOPSIS'#10'Lists properties and methods of input values.'#10'.PARAMETER Name'#10'Name or wildcard pattern for members.'#10 +
            '.PARAMETER InputObject'#10'Value whose members are inspected.'#10'.PARAMETER Force'#10'Include hidden class members.'#10'.PARAMETER Static'#10'List static class members.'#10 +
            '.EXAMPLE'#10'Get-ChildItem | Get-Member'#10'.INPUTS'#10'Ash values.'#10'.OUTPUTS'#10'Member metadata objects.'),
        (Name: 'New-Item'; Text: '.SYNOPSIS'#10'Creates a file or directory.'#10'.DESCRIPTION'#10'ItemType accepts File or Directory; Value initializes file text.'#10'.PARAMETER Path'#10'VFS path to the item.'#10'.EXAMPLE'#10'New-Item /tmp/example -ItemType File'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'File or directory metadata.'#10'.LINK'#10'Get-Item'),
        (Name: 'Remove-Item'; Text: '.SYNOPSIS'#10'Removes a file or directory.'#10'.DESCRIPTION'#10'Recurse permits removal of directory contents.'#10'.PARAMETER Path'#10'VFS path to the item.'#10'.EXAMPLE'#10'Remove-Item /tmp/example'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'None.'#10'.LINK'#10'Get-Item'),
        (Name: 'Copy-Item'; Text: '.SYNOPSIS'#10'Copies files or directories.'#10'.DESCRIPTION'#10'Destination must be new; Recurse includes directory contents.'#10'.PARAMETER Path'#10'VFS path to the item.'#10'.EXAMPLE'#10'Copy-Item /tmp/example /tmp/copy'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'Destination metadata with PassThru; otherwise none.'#10'.LINK'#10'Get-Item'),
        (Name: 'Move-Item'; Text: '.SYNOPSIS'#10'Moves files and directories.'#10'.DESCRIPTION'#10'Copies the item, then removes the source after a successful copy.'#10'.PARAMETER Path'#10'VFS path to the item.'#10'.EXAMPLE'#10'Move-Item /tmp/example /tmp/moved'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'Destination metadata with PassThru; otherwise none.'#10'.LINK'#10'Get-Item'),
        (Name: 'Rename-Item'; Text: '.SYNOPSIS'#10'Renames an item in its directory.'#10'.DESCRIPTION'#10'NewName is a leaf name; existing destinations are rejected.'#10'.PARAMETER Path'#10'VFS path to the item.'#10'.EXAMPLE'#10'Rename-Item /tmp/example renamed'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'Renamed item metadata with PassThru; otherwise none.'#10'.LINK'#10'Get-Item'),
        (Name: 'Get-Item'; Text: '.SYNOPSIS'#10'Retrieves an item object.'#10'.DESCRIPTION'#10'Returns item metadata with hidden path properties.'#10'.PARAMETER Path'#10'VFS path to the item.'#10'.EXAMPLE'#10'Get-Item /bin'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'File or directory metadata.'#10'.LINK'#10'Get-Item'),
        (Name: 'Test-Path'; Text: '.SYNOPSIS'#10'Tests whether a VFS item exists.'#10'.DESCRIPTION'#10'PathType accepts Any, Leaf or Container.'#10'.PARAMETER Path'#10'VFS path to the item.'#10'.EXAMPLE'#10'Test-Path /bin -PathType Container'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'Boolean.'#10'.LINK'#10'Get-Item'),
        (Name: 'Join-Path'; Text: '.SYNOPSIS'#10'Joins path components.'#10'.DESCRIPTION'#10'Combines paths without accessing the filesystem.'#10'.PARAMETER Path'#10'VFS path to the item.'#10'.EXAMPLE'#10'Join-Path /bin app'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'String.'#10'.LINK'#10'Get-Item'),
        (Name: 'Split-Path'; Text: '.SYNOPSIS'#10'Returns a selected portion of a path.'#10'.DESCRIPTION'#10'Returns the parent by default; Leaf returns the final component.'#10'.PARAMETER Path'#10'VFS path to the item.'#10'.EXAMPLE'#10'Split-Path /bin/app -Leaf'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'String or Boolean with IsAbsolute.'#10'.LINK'#10'Get-Item'),
        (Name: 'Resolve-Path'; Text: '.SYNOPSIS'#10'Resolves a VFS path.'#10'.DESCRIPTION'#10'Returns a Path object for an existing item.'#10'.PARAMETER Path'#10'VFS path to the item.'#10'.EXAMPLE'#10'Resolve-Path /bin/../bin'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'Path object.'#10'.LINK'#10'Get-Item'),
        (Name: 'Get-Variable'; Text: '.SYNOPSIS'#10'Gets variables in a scope.'#10'.DESCRIPTION'#10'Name supports wildcard matching; Scope selects a local, global, script or numeric scope.'#10'.EXAMPLE'#10'Get-Variable -Name test'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'Variable metadata or values with ValueOnly.'#10'.LINK'#10'Get-Command'),
        (Name: 'Set-Variable'; Text: '.SYNOPSIS'#10'Creates or updates a variable.'#10'.DESCRIPTION'#10'Value is an Ash value, and Scope selects the destination scope.'#10'.EXAMPLE'#10'Set-Variable test 42'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'Variable metadata with PassThru; otherwise none.'#10'.LINK'#10'Get-Command'),
        (Name: 'Clear-Variable'; Text: '.SYNOPSIS'#10'Clears variable values.'#10'.DESCRIPTION'#10'Name accepts wildcards.'#10'.EXAMPLE'#10'Clear-Variable test'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'None.'#10'.LINK'#10'Get-Command'),
        (Name: 'Remove-Variable'; Text: '.SYNOPSIS'#10'Removes variables from a scope.'#10'.DESCRIPTION'#10'Name accepts wildcards.'#10'.EXAMPLE'#10'Remove-Variable test'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'None.'#10'.LINK'#10'Get-Command'),
        (Name: 'Get-Module'; Text: '.SYNOPSIS'#10'Lists imported or discoverable modules.'#10'.DESCRIPTION'#10'Returns module metadata and exported command names. ListAvailable discovers modules without executing their scripts.'#10'.PARAMETER Name'#10'Module name or wildcard pattern.'#10'.PARAMETER ListAvailable'#10'Lists modules found using ASModulePath.'#10'.EXAMPLE'#10'Get-Module -ListAvailable'#10'.EXAMPLE'#10'Get-Module Ash.Core'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'Module metadata objects.'#10'.LINK'#10'Import-Module'),
        (Name: 'Remove-Module'; Text: '.SYNOPSIS'#10'Unloads imported script modules.'#10'.DESCRIPTION'#10'Removes script module commands and private state from the session.'#10'.EXAMPLE'#10'Remove-Module example'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'None.'#10'.LINK'#10'Get-Command'),
        (Name: 'Export-ModuleMember'; Text: '.SYNOPSIS'#10'Selects public members in a script module.'#10'.DESCRIPTION'#10'Functions and aliases are exported by default. Explicit export calls select members by name pattern.'#10 +
            '.PARAMETER Function'#10'Function export patterns.'#10'.PARAMETER Alias'#10'Alias export patterns.'#10'.PARAMETER Variable'#10'Variable export patterns.'#10 +
            '.EXAMPLE'#10'Export-ModuleMember -Function Get-Example -Alias ge -Variable Example'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'None.'#10'.LINK'#10'Get-Command'),
        (Name: 'Get-Date'; Text: '.SYNOPSIS'#10'Returns the host date and time.'#10'.DESCRIPTION'#10'Requires a host clock; the Asuro VFS clock provider is outstanding.'#10'.EXAMPLE'#10'Get-Date'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'Date and time text from the host.'#10'.LINK'#10'Get-Help'),
        (Name: 'Start-Sleep'; Text: '.SYNOPSIS'#10'Pauses execution for a period.'#10'.DESCRIPTION'#10'Accepts integer seconds or milliseconds; requires a host timer.'#10'.EXAMPLE'#10'Start-Sleep -Milliseconds 150'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'None.'#10'.LINK'#10'Get-Help'),
        (Name: 'Measure-Command'; Text: '.SYNOPSIS'#10'Measures script execution time.'#10'.DESCRIPTION'#10'Returns elapsed milliseconds and whole seconds; requires a monotonic host clock.'#10'.EXAMPLE'#10'Measure-Command { 1..100 }'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'Elapsed time object.'#10'.LINK'#10'Get-Help'),
        (Name: 'Get-Random'; Text: '.SYNOPSIS'#10'Generates a pseudorandom integer.'#10'.DESCRIPTION'#10'Minimum inclusive and Maximum exclusive, signed 32-bit range. SetSeed makes the sequence reproducible.'#10'.EXAMPLE'#10'Get-Random -Minimum 1 -Maximum 100'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'Integer.'#10'.LINK'#10'Get-Help'),
        (Name: 'Get-Error'; Text:
            '.SYNOPSIS'#10'Displays recent structured error records.'#10 +
            '.DESCRIPTION'#10'Reads the newest errors from the session history or accepts error records through InputObject or the pipeline.'#10 +
            '.PARAMETER Newest'#10'Number of recent records to return. Defaults to one.'#10 +
            '.EXAMPLE'#10'Get-Error -Newest 3'#10'.INPUTS'#10'Error records.'#10'.OUTPUTS'#10'Detailed error records.'#10'.LINK'#10'Write-Error'),
        (Name: 'Write-Error'; Text:
            '.SYNOPSIS'#10'Writes an error diagnostic.'#10 +
            '.DESCRIPTION'#10'Emits a nonterminating error record with a message, error ID, category and optional target. ErrorAction Stop raises a terminating error.'#10 +
            '.EXAMPLE'#10'Write-Error ''Operation failed'' -ErrorId OperationFailed'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'Error stream.'#10'.LINK'#10'Get-Error'),
        (Name: 'Write-Warning'; Text: '.SYNOPSIS'#10'Writes a warning to the host.'#10'.DESCRIPTION'#10'Uses WarningPreference or WarningAction to control display.'#10'.EXAMPLE'#10'Write-Warning ''Check the input'''#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'None.'#10'.LINK'#10'Get-Help'),
        (Name: 'Write-Verbose'; Text: '.SYNOPSIS'#10'Writes a verbose diagnostic.'#10'.DESCRIPTION'#10'Uses VerbosePreference and the Verbose common switch.'#10'.EXAMPLE'#10'Write-Verbose ''Reading data'' -Verbose'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'None.'#10'.LINK'#10'Get-Help'),
        (Name: 'Write-Debug'; Text: '.SYNOPSIS'#10'Writes a debug diagnostic.'#10'.DESCRIPTION'#10'Uses DebugPreference and the Debug common switch.'#10'.EXAMPLE'#10'Write-Debug ''Checking data'' -Debug'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'None.'#10'.LINK'#10'Get-Help'),
        (Name: 'Write-Information'; Text: '.SYNOPSIS'#10'Writes informational text.'#10'.DESCRIPTION'#10'Uses InformationPreference or InformationAction to control display.'#10'.EXAMPLE'#10'Write-Information ''Ready'' -InformationAction Continue'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'None.'#10'.LINK'#10'Get-Help'),
        (Name: 'Out-String'; Text: '.SYNOPSIS'#10'Converts formatted input to text.'#10'.DESCRIPTION'#10'Stream returns individual formatted lines.'#10'.EXAMPLE'#10'Get-ChildItem | Out-String'#10'.INPUTS'#10'Ash values.'#10'.OUTPUTS'#10'String or individual text lines.'#10'.LINK'#10'Get-Content'),
        (Name: 'Out-File'; Text: '.SYNOPSIS'#10'Writes formatted output to a file.'#10'.DESCRIPTION'#10'Uses the portable text encoder and existing host streams.'#10'.PARAMETER Encoding'#10'Selects the output encoding, defaulting to UTF-8.'#10 +
            '.EXAMPLE'#10'Get-ChildItem | Out-File /tmp/list.txt'#10'.INPUTS'#10'Ash values.'#10'.OUTPUTS'#10'None.'#10'.LINK'#10'Get-Content'),
        (Name: 'Select-String'; Text: '.SYNOPSIS'#10'Finds matching text lines.'#10'.DESCRIPTION'#10'Supports regular expressions, literal searches, case sensitivity and negation.'#10 +
            '.PARAMETER AllMatches'#10'Records every regex match on each selected line.'#10'.EXAMPLE'#10'Select-String -Pattern ''\d+'' -Path /tmp/example -AllMatches'#10 +
            '.INPUTS'#10'Text values.'#10'.OUTPUTS'#10'Match records with groups, strings with Raw, or Boolean with Quiet.'#10'.LINK'#10'Get-Content'),
        (Name: 'ConvertTo-Json'; Text: '.SYNOPSIS'#10'Serializes Ash values as JSON.'#10'.DESCRIPTION'#10'Supports integral and fractional numbers, booleans, strings, arrays, objects and hashtables.'#10'.EXAMPLE'#10'Get-ChildItem | ConvertTo-Json -Compress'#10'.INPUTS'#10'Ash values.'#10'.OUTPUTS'#10'JSON string.'#10'.LINK'#10'Get-Content'),
        (Name: 'ConvertFrom-Json'; Text: '.SYNOPSIS'#10'Parses JSON text as Ash values.'#10'.DESCRIPTION'#10'Supports integral and fractional numbers, exponents, booleans, strings, arrays, null and object members.'#10'.EXAMPLE'#10'Get-Content /tmp/data.json -Raw | ConvertFrom-Json'#10'.INPUTS'#10'JSON text.'#10'.OUTPUTS'#10'Ash values.'#10'.LINK'#10'Get-Content'),
        (Name: 'Import-Csv'; Text: '.SYNOPSIS'#10'Loads CSV records as objects.'#10'.DESCRIPTION'#10'Uses the first record as column names; values are strings.'#10'.PARAMETER Encoding'#10'Selects text decoding with automatic BOM detection.'#10 +
            '.EXAMPLE'#10'Import-Csv /tmp/table.csv'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'Objects with string properties.'#10'.LINK'#10'Get-Content'),
        (Name: 'Export-Csv'; Text: '.SYNOPSIS'#10'Exports object properties as CSV.'#10'.DESCRIPTION'#10'Uses properties of the first record as headers; quotes fields and escapes embedded quotes.'#10 +
            '.PARAMETER Encoding'#10'Selects the output text encoding.'#10'.PARAMETER Append'#10'Appends matching records in the existing header order.'#10 +
            '.EXAMPLE'#10'Get-ChildItem | Export-Csv /tmp/table.csv'#10'.INPUTS'#10'Objects or hashtables.'#10'.OUTPUTS'#10'None.'#10'.LINK'#10'Get-Content'),
        (Name: 'New-Object'; Text: '.SYNOPSIS'#10'Constructs a portable Ash object.'#10'.DESCRIPTION'#10'Supports registered classes, portable scalar types, objects, hashtables and selected arrays.'#10 +
            '.EXAMPLE'#10'New-Object PSObject -Property @{Name=''Ash''}'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'The constructed object.'#10'.LINK'#10'Add-Member'),
        (Name: 'Add-Member'; Text: '.SYNOPSIS'#10'Adds note properties to objects.'#10'.DESCRIPTION'#10'Use NoteProperty or NotePropertyMembers. Force replaces existing note properties.'#10 +
            '.EXAMPLE'#10'$item | Add-Member NoteProperty Name Ash'#10'.INPUTS'#10'Objects.'#10'.OUTPUTS'#10'Input objects with PassThru.'#10'.LINK'#10'New-Object'),
        (Name: 'Out-Null'; Text: '.SYNOPSIS'#10'Discards pipeline output.'#10'.DESCRIPTION'#10'Consumes objects without writing success output.'#10'.EXAMPLE'#10'Get-ChildItem | Out-Null'#10'.INPUTS'#10'Any values.'#10'.OUTPUTS'#10'None.'),
        (Name: 'Tee-Object'; Text: '.SYNOPSIS'#10'Copies pipeline output.'#10'.DESCRIPTION'#10'Stores input in a variable or writes formatted text to a file while passing through the original values.'#10 +
            '.EXAMPLE'#10'Get-ChildItem | Tee-Object -Variable items'#10'.INPUTS'#10'Any values.'#10'.OUTPUTS'#10'Original input values.'#10'.LINK'#10'Out-File'),
        (Name: 'ConvertTo-Csv'; Text: '.SYNOPSIS'#10'Converts objects into CSV text.'#10'.DESCRIPTION'#10'Uses the first object as the header schema and escapes quotes within fields.'#10 +
            '.EXAMPLE'#10'Get-ChildItem | ConvertTo-Csv -Delimiter '';'''#10'.INPUTS'#10'Objects or hashtables.'#10'.OUTPUTS'#10'CSV strings.'#10'.LINK'#10'ConvertFrom-Csv'),
        (Name: 'ConvertFrom-Csv'; Text: '.SYNOPSIS'#10'Converts CSV text into objects.'#10'.DESCRIPTION'#10'Reads quoted fields and optional explicit headers. Values are strings.'#10 +
            '.EXAMPLE'#10'Get-ChildItem | ConvertTo-Csv | ConvertFrom-Csv'#10'.INPUTS'#10'CSV strings.'#10'.OUTPUTS'#10'Objects.'#10'.LINK'#10'ConvertTo-Csv'),
        (Name: 'ConvertFrom-StringData'; Text: '.SYNOPSIS'#10'Converts key-value text into a hashtable.'#10'.DESCRIPTION'#10'Reads one pair per line, skips comments and recognises common backslash escapes.'#10 +
            '.EXAMPLE'#10'ConvertFrom-StringData ''Name=Ash'''#10'.INPUTS'#10'Strings.'#10'.OUTPUTS'#10'Hashtables.'),
        (Name: 'Push-Location'; Text: '.SYNOPSIS'#10'Saves the current location on a stack.'#10'.DESCRIPTION'#10'Optionally changes location and accepts a named stack.'#10 +
            '.EXAMPLE'#10'Push-Location /bin -StackName Work'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'Location with PassThru.'#10'.LINK'#10'Pop-Location'),
        (Name: 'Pop-Location'; Text: '.SYNOPSIS'#10'Restores the most recently saved location.'#10'.DESCRIPTION'#10'Uses the current or explicitly named location stack.'#10 +
            '.EXAMPLE'#10'Pop-Location -StackName Work'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'Location with PassThru.'#10'.LINK'#10'Push-Location'),
        (Name: 'New-Alias'; Text: '.SYNOPSIS'#10'Creates a command alias.'#10'.DESCRIPTION'#10'Force permits replacement of an existing alias.'#10 +
            '.EXAMPLE'#10'New-Alias list Get-ChildItem'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'Alias with PassThru.'#10'.LINK'#10'Remove-Alias'),
        (Name: 'Remove-Alias'; Text: '.SYNOPSIS'#10'Removes a visible alias from the session.'#10'.DESCRIPTION'#10'Supports wildcard names and ShouldProcess.'#10 +
            '.EXAMPLE'#10'Remove-Alias list'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'None.'#10'.LINK'#10'New-Alias'),
        (Name: 'New-Variable'; Text: '.SYNOPSIS'#10'Creates a variable in the selected scope.'#10'.DESCRIPTION'#10'Force permits replacement of an existing variable.'#10 +
            '.EXAMPLE'#10'New-Variable Name Ash'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'Variable record with PassThru.'#10'.LINK'#10'Set-Variable'),
        (Name: 'Clear-History'; Text: '.SYNOPSIS'#10'Removes entries from session history.'#10'.DESCRIPTION'#10'Selects entries by ID, command pattern or count and direction.'#10 +
            '.EXAMPLE'#10'Clear-History -Count 2 -Newest'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'None.'#10'.LINK'#10'Get-History'),
        (Name: 'Invoke-History'; Text: '.SYNOPSIS'#10'Executes a previously entered command.'#10'.DESCRIPTION'#10'Selects by ID or command prefix, defaulting to the newest entry.'#10 +
            '.EXAMPLE'#10'Invoke-History 1'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'Output of the selected command.'#10'.LINK'#10'Get-History'),
        (Name: 'exit'; Text:
            '.SYNOPSIS'#10'Ends the current Ash session.'#10'.DESCRIPTION'#10'Stops execution and releases session resources, including outstanding jobs.'#10 +
            '.EXAMPLE'#10'exit'#10'.INPUTS'#10'None.'#10'.OUTPUTS'#10'None.'#10'.NOTES'#10'Interactive exit returns zero.'#10'.LINK'#10'Get-Help')
    );

function RegisterCoreHelp(ownerModule : PAshModule) : Boolean;
var
    command : PAshCommand;
    index   : uint32;

begin
    RegisterCoreHelp := false;
    if ownerModule = nil then exit;
    ownerModule^.HelpText := CORE_TOPIC;
    for index := 0 to High(CORE_HELP) do begin
        command := FindModuleCommand(ownerModule, CORE_HELP[index].Name);
        if command = nil then exit;
        command^.HelpText := CORE_HELP[index].Text;
    end;
    command := ownerModule^.Commands;
    while command <> nil do begin
        if (command^.Handler <> nil) and (command^.HelpText = nil) then exit;
        command := command^.Next;
    end;
    RegisterCoreHelp := true;
end;

function CommonHelpTopic : PChar;
begin
    CommonHelpTopic := COMMON_TOPIC;
end;

end.
