# ash.modules.core

Registers the initial `Ash.Core` module and its native command handlers. `Write-Output` emits arguments on individual lines, `Write-Host` emits a space-separated line, `Get-Command` lists exported commands and their modules, `Import-Module` loads a script module by path, `Clear-Host` emits console clear and cursor-home sequences, and `exit` ends the session.

`Set-Location` changes the process working directory through the host. It accepts a positional path or `-Path` and `-LiteralPath`. `Get-Location` displays the current directory. `Set-Alias` creates or updates a session alias using a name and target, with optional `-Name` and `-Value` labels in that order. `Get-Alias` lists aliases and their targets or accepts an exact alias name.

The built-in aliases follow Windows PowerShell conventions for implemented commands.

| Command | Aliases |
| --- | --- |
| Set-Location | cd, chdir, sl |
| Get-Location | pwd, gl |
| Get-ChildItem | gci, ls, dir |
| Get-Content | gc, cat, type |
| Set-Content | sc |
| Add-Content | ac |
| Clear-Content | clc |
| Get-History | ghy, h, history |
| Clear-Host | cls, clear |
| Write-Output | echo, write |
| Get-Command | gcm |
| Import-Module | ipmo |
| Get-Alias | gal |
| Set-Alias | sal |

`Get-Command`, `Get-Alias` and `Get-Location` emit named-property objects and use the shared value formatter to display labelled, padded tables. `Write-Output` emits typed values and enumerates arrays. `Write-Host` writes console text independently of the result stream.

`Get-ChildItem` lists the current directory or an explicit absolute or relative path. It accepts `-Path`, `-LiteralPath`, `-Name`, `-Directory` and `-File` within the current language subset. An explicit file path produces that file's object. The default presentation groups directories first, sorts names case-insensitively and shows a directory heading with aligned Type, Length and Name columns. File lengths are right-aligned in bytes. The same objects expose FullName, DirectoryName, PSChildName, PSPath, PSParentPath, PSIsContainer, IsDirectory, Mode, BaseName and Extension through member access, even though those members are omitted from the default table. `-Name` emits string values instead. Timestamps and richer file attributes will follow as VFS metadata becomes available.

`Get-History` returns the session's retained commands in chronological order. Its default table displays Id and CommandLine, and ExecutionStatus is available as a property. `-Count` selects the latest entries and `-Id` or a positional ID selects a retained command. Combining `-Id` and `-Count` selects up to that many entries ending at the specified ID. The cmdlet returns objects suitable for assignment and member access. The current command is added only after it finishes.

`Get-Content` opens files through the portable host stream interface and emits text-line objects. LF, CRLF and CR line endings are recognized, blank lines are preserved, and `-Raw` returns a single string preserving the original line endings. `-TotalCount` (with `-Head` and `-First` aliases) selects the first records, `-Tail` (alias `-Last`) retains the final records, and `-ReadCount` groups records into arrays. A zero or negative ReadCount groups all content. An explicit `-Delimiter` preserves the delimiter in each record. `-AsByteStream` emits integer values from zero through 255, using an array with `-Raw`.

`-Path` accepts positional paths, path arrays and wildcard filenames using `*` and `?` in the final component. `-LiteralPath`, `-LP` and `-PSPath` accept literal names. `-Filter`, `-Include` and `-Exclude` match filenames; Include and Exclude accept arrays. The cmdlet accepts paths from the pipeline, including directory-entry objects with a FullName, PSPath or Path property. A directory is not valid file content.

Text reading accepts UTF-8 (with or without a byte-order mark) and ASCII. Embedded zero bytes require AsByteStream, which returns typed bytes and a compact Byte[] with Raw. Wait follows provider change revisions and supports TotalCount and Tail. Raw and Wait are mutually exclusive. Captured output remains buffered until the command finishes. Additional encodings, wildcard directory components, bracket wildcard classes, alternate streams, Force and Credential remain compatibility work. See the [PowerShell Get-Content reference](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.management/get-content?view=powershell-7.5).

`Set-Content` replaces file contents, `Add-Content` appends, and `Clear-Content` empties an existing file. Set and Add create a file when supported by the host. All three share Path, LiteralPath, filename wildcard, Filter, Include, Exclude and WhatIf handling. Set and Add accept a positional or named Value, multiple comma-separated or array values, and pipeline input. Values are converted to text and written with an LF after each value unless NoNewline is supplied. PassThru emits the written values as objects, while AsByteStream validates and writes integer bytes without adding line endings.

Text writing supports UTF-8 without a BOM by default, explicit UTF-8 BOM output and ASCII. An existing nonempty file receives no extra BOM on append, and UTF-16/UTF-32 BOM files require a supported encoding before text can be appended. All payload values are validated and encoded in the arena before any destination is opened for replacement. Byte-array output from `Get-Content -AsByteStream` can be piped into `Set-Content -AsByteStream` to copy binary content.

The host uses public VFS replacement and explicit Clear operations. Whole-value providers can validate a replacement before committing it. Device declarations retain their own write semantics, and Add rejects device nodes where append is unavailable.

`Watch-Item` waits for a provider change at Object, Children or Subtree scope. An optional Revision allows waiting from a previously observed revision, and TimeoutMilliseconds bounds the wait. A successful notification returns Path, PreviousRevision, Revision and Changed. Timeout or cancellation produces no output. The command is an Ash-specific addition.

Confirm, Force, Credential, Stream and further encodings require additional compatibility work. See the PowerShell references for [Set-Content](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.management/set-content?view=powershell-7.5), [Add-Content](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.management/add-content?view=powershell-7.5) and [Clear-Content](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.management/clear-content?view=powershell-7.6).

Core cmdlets register PowerShell-inspired parameter metadata. Implemented parameters include directory filtering and recursion, command discovery and syntax, alias filtering, history selection, output enumeration and host output separation. Recognized parameters whose semantics require later features report an error. See the Ash plan for the compatibility roadmap.

The core module also registers the object pipeline cmdlets from `ash.modules.pipeline` and the [job cmdlets](ash.modules.jobs.md). `Write-Output` and `Write-Host` accept pipeline input through the same typed session interface.

`Get-Help` provides authored help for the core module and commands, including syntax, aliases, parameters, examples and related links. See [Help Commands](ash.modules.help.md).

Ash 1.7.0 adds file and directory mutation, item inspection, path commands, session pseudorandom integers and diagnostic commands. Path operations normalize logical VFS paths; transfers use bounded streams and reject existing destinations. Recursive removal is opt-in and mutation commands support WhatIf. The clock-dependent commands use optional host callbacks. File and directory metadata preservation and full wildcard semantics remain compatibility work. The core also registers the [data transformation commands](ash.modules.data.md) and session-management commands.

Import-Module accepts native module names and .asm/.asd paths, plus compatible .psm1/.psd1 paths. Name accepts a list and MinimumVersion, MaximumVersion, RequiredVersion, Force, NoClobber, PassThru, Prefix, Function, Alias and Variable are supported. Get-Module -ListAvailable lists discoverable module metadata. Export-ModuleMember accepts separate function, alias and variable pattern arrays. Nested modules remain privately owned by their parent and re-export selected members through it. Advanced import scopes, simultaneous publications and binary module formats remain compatibility work.

Recoverable path and filesystem errors report nonterminating records through the runtime diagnostic API. Write-Error accepts Message, ErrorId, Category and TargetObject. Write-Warning, Write-Verbose, Write-Debug and Write-Information share the runtime preference and capture mechanisms.

Native item and content mutations and Set-Alias use the runtime ShouldProcess decision before applying changes. WhatIf and Confirm use the same scoped preferences and confirmation behavior as scripted cmdlets.

Ash 1.20.0 adds Push-Location, Pop-Location, Get-Location -Stack and Set-Location -StackName, using arena-owned session location stacks. New-Alias and Remove-Alias manage session aliases, including wildcard removal and ShouldProcess. New-Variable creates variables with optional Force and scope selection. Clear-History selects entries by ID, command pattern, count and direction. Invoke-History replays saved commands by ID or prefix. Advanced alias scope and options and array-valued history selection remain compatibility work.

Get-Content, Set-Content and Add-Content share the portable encoding codec for UTF-8, ASCII, UTF-16 and UTF-32, including both byte orders. Reads detect BOMs and maintain decoder state across streamed transfers. Writes encode the complete replacement before opening its destination, and appends detect the existing BOM when Encoding is omitted. Explicit encodings may be supplied as names, code pages or encoding objects. AsByteStream remains a raw binary interface.
