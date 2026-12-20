# Ash - Asuro Shell

## Overview

Ash (Asuro Shell) is a native shell and scripting language for Asuro. Initially inspired by PowerShell, Ash will aim for eventual feature parity with PowerShell, including its scripting language, object pipeline, command framework and automation capabilities, without depending on the .NET Framework, modern .NET, or the Common Language Runtime (CLR).

Ash will be developed in Pascal using the existing bare-metal toolchain. Its distinct name reflects its independent implementation and the gradual nature of compatibility. PowerShell scripts should become increasingly portable as Ash implements more of the language and standard cmdlets.

Ash will run as an independent process. It will be usable interactively through the Terminal application, as a script interpreter, and as an executable launched by other applications or services. The implementation will be tightly scoped within `src/` so that Ash can eventually be extracted from Asuro and released as standalone software.

## Terminal and shell separation

The Terminal application will become a general-purpose console host, similar in responsibility to the Windows console host. Shell selection will be configurable through the Asuro registry, allowing different shell implementations to be used with the same Terminal application.

1. The user opens Terminal.
2. Terminal reads the default shell executable path from the registry.
3. Terminal creates the console session and launches the configured shell as a separate process through the existing executable dispatch and process loader.
4. Terminal forwards keyboard input and console events to the shell, and renders its standard output and standard error.
5. Each Terminal window maintains an independent console session and shell process. The shell may launch additional applications and manage their execution.
6. When the shell exits, Terminal drains its remaining output and handles the end of the session.

Terminal reads `/cfg/asuro/app/terminal/default-shell.txt` when opening a new session. The initial default is `/bin/app/lesh`, the independent legacy shell. Ash can be selected by changing the setting to `/bin/app/ash`. Terminal communicates standard terminal bytes, including ANSI arrow sequences and the Ctrl+C byte, using the managed process stream interface.

```mermaid
flowchart TD
    Registry[Registry] -->|Default shell path| Terminal[Terminal application]
    Terminal -->|stdin and console events| Shell[Selected shell process]
    Shell -->|stdout and stderr| Terminal
    Shell -->|Launch and input| Child[Native or WASM application]
    Child -->|Output and exit status| Shell
```

| Component | Responsibilities |
| --- | --- |
| Terminal | Window management, keyboard input, rendering, ANSI escape sequences, scrollback, selection, clipboard and console session lifecycle. |
| Ash | Prompt, command editing and history, completion, parsing, variables, expressions, scripting, working directory, command discovery, pipelines, redirection and job management. |
| Asuro process and I/O infrastructure | Process creation, scheduling, child exit notification, standard streams, resource ownership, cancellation and filesystem operations. |

The existing command execution and shell-specific session logic has moved into `app.lesh`, registered at `/bin/app/lesh`. Terminal acts as a console host and launches the configured executable through VFS. The shared process client handles the launch and stream operations for both applications.

## Source organisation and portability

Ash will initially reside under `src/ash/`, following Asuro's existing dotted unit naming conventions. All portable interpreter units will use the `ash.*` namespace so the entire interpreter can be moved to a separate repository with minimal changes. Asuro-specific integration will use `ash.host.asuro.*` units within the same subtree.

The following is an illustrative source layout. Exact unit boundaries will be agreed as the implementation progresses.

```text
src/
    ash/
        ash.pas                 Public interpreter entry points
        ash.memory.pas          Interpreter-owned arena allocator
        ash.lexer.pas           Tokenisation
        ash.parser.pas          Syntax parsing
        ash.values.pas          Dynamic values and object properties
        ash.runtime.pas         Evaluation and session state
        ash.processes.pas       Native pipeline execution and stream routing
        ash.jobs.pas            Background job lifecycle and output collection
        ash.modules.pas         Module loading and exported commands
        modules/                Built-in cmdlet modules
        ash.host.pas            Host integration contract
        host/
            asuro/
                ash.host.asuro.pas   Asuro executable and host integration
```

The portable interpreter will own language semantics, values, parsing, evaluation, pipeline behaviour, module loading and command registration. It will communicate with the operating system through a small host interface using standard Pascal records and procedural interfaces. The host will provide only the facilities required by Ash, including allocation, filesystem access, standard streams, process execution and waiting, cancellation, and any platform-specific services needed by cmdlets.

The Asuro host implementation will use `driver.storage.vfs` as its sole direct operating system dependency. VFS calls are temporarily permitted as direct kernel calls because Asuro does not yet expose them through a `SYSENTER` or software interrupt system call interface. Kernel-specific VFS types will stay within the host adapter. The interpreter will be independent of LVGL and the Terminal application.

Portable units will avoid direct dependencies on Asuro-only libraries and platform-specific assumptions. Existing Asuro implementations may be reused through the host interface where applicable. Interpreter-owned data will use explicit allocation and ownership rules compatible with Asuro's bare-metal environment. No RTL, Pascal classes, or .NET runtime will be required by the Asuro build.

A future standalone release should be able to retain the interpreter units and replace the Asuro host implementation with an adapter for another operating system. Platform-specific cmdlets can be registered alongside the portable language and cmdlets, using the same host contract. The initial development will focus on Asuro, with portability maintained through this dependency boundary.

## VFS-only operating system interface

All operating system interactions initiated by Ash, including those initiated by its cmdlets, must go through VFS. This requirement applies to the interpreter, platform-specific cmdlets and the Asuro host adapter. Direct dependencies on the process manager, process loader, device drivers, registry service, kernel heap, or other kernel subsystems are prohibited within Ash. The host adapter must preserve this boundary for cmdlets as well as external executable execution.

VFS is the interface through which Ash discovers and accesses files, registry settings, system information, hardware, processes and their control operations. Kernel-side providers and services may use their existing internal APIs to implement the VFS endpoints. Ash consumes the published VFS contracts, with no knowledge of those internal implementations.

| Operation | Required interface |
| --- | --- |
| File and directory operations | VFS file and directory operations, including redirection and script loading. |
| Process discovery and control | VFS endpoints exposing process information and permitted control operations. |
| External executable launch and job tracking | VFS interfaces for launching executables, obtaining exit status, waiting and controlling child processes. |
| Standard streams and console events | VFS-accessible stream and console endpoints. |
| Registry reads and writes | Typed registry paths under `/cfg`. |
| Device and system information | VFS endpoints published by the relevant system or device services. |
| Memory allocation and other runtime facilities | Interpreter-owned memory management using facilities supplied through an approved VFS-backed host contract. |

Where a required capability is unavailable through VFS, the corresponding kernel-side VFS interface must be designed and implemented before Ash consumes it. Existing process and executable loader facilities can implement these capabilities on the provider side. The process bootstrap and executable registration belong to the Asuro integration infrastructure outside Ash; the interpreter will receive its initial launch inputs through its host contract. The precise launch, memory provisioning, stream and control interfaces remain implementation decisions requiring agreement.

When Asuro gains a system call mechanism, the host adapter can access VFS through that mechanism. The interpreter and cmdlets will continue using their existing host contract.

The agreed process interface uses a device-less filesystem at `/dev/process`, built using existing VFS filesystem driver callbacks and change-wait facilities. The launcher writes an executable path to `/dev/process/launch`, reads the returned PID, configures the suspended child through its `args` and `stdin` files, then writes `resume` to `control`. Each standard stream uses a 4 KiB circular FIFO, with partial VFS writes and change waits for space or data. Unread output and exit status remain available until the session is released. WASM stdin blocks while empty and open. See [the process filesystem contract](../src/driver/storage/fs/driver.storage.fs.process.md). The interpreter receives a 1 MiB launch-provisioned memory arena which it manages internally.

The portable foundation now includes [an arena allocator](../src/ash/ash.memory.md) that accepts host-supplied memory, with aligned allocation and coalescing free blocks, and [an allocation-free lexer](../src/ash/ash.lexer.md) that returns spans into caller-owned source. These units have no Asuro dependencies. The Asuro process bootstrap in `app.ash` provisions the arena and binds it to process resource cleanup. The VFS host adapter receives the process ID and opens the managed stream endpoints.

## Execution modes

- Interactive sessions with a persistent prompt, variables, history, working directory and job state.
- Script execution from a file, supporting `.ash` scripts and `.ps1` files within the implemented PowerShell language subset.
- Execution of a command supplied as an argument, suitable for other applications, services and automated tasks.

```powershell
ash -File /scripts/startup.ash
ash -Command 'Get-Process'
```

Each Ash instance will maintain its own interpreter state and use the standard streams supplied when its process is launched. Script files and command arguments will be usable without the graphical Terminal application. Non-interactive invocations will report errors and return an exit status to their caller.

## Commands and application interoperability

Ash will support internal cmdlets, functions, aliases, scripts, and executables. Existing native Asuro commands and WASM applications will continue to be launched by the normal executable dispatch and process loader behind a VFS interface. Ash will resolve command names and executable paths, pass arguments, connect standard streams, and collect exit status through that interface.

Native and WASM executables will be able to participate in pipelines, redirection, command substitution and background jobs using the same underlying stream facilities as any other process. External commands should require only the normal process I/O contract to work inside Ash.

Cmdlets will obtain structured information and perform system operations exclusively through VFS. For example, `Get-Process` will enumerate published process information, `Stop-Process` will use a published process control endpoint, and `Get-Disk`, `Get-NetAdapter`, `Get-UsbDevice` and `Get-Driver` will consume the corresponding device and system endpoints. `Get-ChildItem`, `Get-Content` and `Set-Location` will use ordinary VFS filesystem operations. These examples describe the required capabilities; endpoint paths and data formats will be agreed when the providers are designed.

## Modules and user extensibility

Modules will be a foundational feature of Ash and will be implemented as early as possible. Every usable cmdlet will be exported by a module, including built-in cmdlets. The interpreter will provide the shared module and command registration mechanisms so that built-in and user-authored modules participate in the same command discovery, invocation, parameter binding and pipeline infrastructure.

Built-in modules will be compiled alongside Ash and registered during interpreter initialisation. Core commands such as `Import-Module` will be exported by a bootstrap module made available when the session starts. User-authored script modules will be loaded from VFS through `Import-Module`, allowing users to extend Ash without rebuilding the kernel or the interpreter. Operating system-specific cmdlet modules must obey the same VFS-only interface requirement as every other Ash module.

The initial module system will support importing a script module by file path, defining functions in a module scope, exporting commands to the importing session and invoking those commands. Named module discovery through configurable search paths, module metadata and dependencies, qualified command names, and module removal will follow as the module system matures. PowerShell-compatible script module formats such as `.psm1` should be supported within the implemented language subset. Exact file formats, discovery paths, export semantics and naming conventions will be agreed during implementation.

The initial executable implements interactive commands, `-File` and `-Command` invocation, case-insensitive command discovery and the built-in `Ash.Core` module. `Import-Module` accepts a VFS file path containing initialization statements and function declarations, each exported as a command. Module source and command records belong to the session arena. Functions support basic parameters and local call frames. Modules have persistent private variable frames and script-file invocations have their own scope. Variables, parameter binding, interpolation and typed object pipelines are implemented incrementally.

```powershell
Import-Module /modules/SystemTools.psm1
Get-SystemSummary
```

The module system will track command ownership and module scope per interpreter session. Imports must avoid leaving partially registered commands on failure, and module removal must release module-owned resources when they are no longer in use. Native or other compiled extension formats may be considered later within the same module contract and VFS boundary.

Initial standard cmdlet development will use the module framework from the outset. The built-in implementations will remain organised under `ash.modules.*` so that the interpreter and its standard modules can be extracted together for a future standalone release. Asuro-specific module implementations will remain within the Asuro host namespace, using the same public module interface.

## Pipelines and redirection

PowerShell-style pipelines will be a core feature of Ash. Internal commands will exchange dynamically typed values and objects, while external applications communicate through standard byte streams. The interpreter will bridge these representations when a pipeline crosses between an internal command and an external executable.

| Syntax | Intended behaviour |
| --- | --- |
| `command1 \| command2` | Pass output from one command as input to the next. |
| `command > file` | Redirect standard output to a file, replacing its contents. |
| `command >> file` | Append standard output to a file. |
| `command < file` | Supply file contents as standard input. |
| `command 2> file` | Redirect standard error to a file. |
| `command 2>> file` | Append standard error to a file. |
| `command 2>&1` | Merge standard error into standard output. |
| `$result = command` | Capture the command's output as a shell value. |
| `& $command` | Invoke a command dynamically. |

Standard input will be connectable to pipeline producers, files and the console session. File redirection will work for native and WASM applications as well as Ash commands. The initial syntax will follow PowerShell conventions where supported, with exact compatibility behaviour documented as it is implemented.

The first process interoperability implementation supports foreground native and WASM executable execution through VFS. Ash resolves registered commands and aliases first, then tries the external executable through its host. The Asuro host searches the process PATH and supports explicit paths. It launches suspended children, writes NUL-separated arguments, resumes them, pumps standard streams using VFS readiness notifications, and observes exit status. Ctrl+C cancels the foreground child; Ctrl+D and input EOF close its stdin. `$LASTEXITCODE` is available as a standalone expression and as a command argument. The user confirmed foreground execution works.

Ash 1.3.0 implements the remaining initial process interoperability milestone. Consecutive native and WASM stages run together, exchanging raw bytes with bounded buffers. The runtime formats typed input at the object-to-native boundary and captures text lines at the native-to-object boundary. Native output redirection preserves bytes, while internal commands use the shared object formatter. Standard stdout and stderr replacement, append and merge operators are implemented alongside an Ash stdin file operator. Existing VFS operations provide all file and process access. As the VFS has no truncate operation, overwrite redirection recreates nonempty ordinary files and may change their identity or metadata. File replacement is not atomic.

Terminal and shells can request merged console output through `merge-stderr` while a child is suspended. This preserves ordering between diagnostics and prompts for direct console execution, including nested shells. Noninteractive execution uses independent stdout and stderr, and pipeline and redirection implementations will retain independent stream routing. Missing commands use PowerShell's term-not-recognized wording and spelling or path guidance.

```powershell
ping 192.168.1.1 > /logs/ping.txt
Get-Content /logs/ping.txt | Select-String 'Reply'
Get-Process | Where-Object { $_.Id -gt 100 } | Sort-Object Name
Get-Content /data/input.txt | some-wasm-tool > /data/output.txt
```

Text formatting will occur when structured output is displayed or explicitly converted into a text stream. Object properties and types will be preserved throughout internal pipelines, allowing filtering, sorting, selection and transformation without parsing formatted terminal output.

The initial object pipeline implementation processes each internal command stage into an arena-owned collection, passes the typed values to the following stage and releases the previous collection when consumed. A pipeline can start with an expression, a native application's captured text lines or a cmdlet. Assignment captures the final collection. The `Where-Object`, `ForEach-Object`, `Select-Object`, `Sort-Object`, `Measure-Object`, `Format-Table` and `Format-List` cmdlets are registered in `Ash.Core`, with PowerShell-style aliases and parameter completion. Their initial supported parameter sets are documented in [ash.modules.pipeline](../src/ash/modules/ash.modules.pipeline.md). Concurrent streaming of internal object-producing stages, broader parameter binding and formatting-record compatibility remain outstanding.

Background command statements and pipelines can be launched using a trailing `&` or `Start-Job`. Ash retains session-owned job objects and collected output, with `Get-Job`, `Receive-Job`, `Wait-Job`, `Stop-Job` and `Remove-Job` exported by `Ash.Core`. Each job runs in an independent Ash process inheriting the working directory and environment through VFS. The job output crosses the standard streams as text; full typed object serialization and caller variable capture remain PowerShell compatibility work. Job output is bounded by the available arena and explicit per-job and total storage limits. Active jobs are cancelled and released when the parent session exits.

```powershell
$files = Get-ChildItem /bin | Where-Object { -not $_.PSIsContainer }
$files | Sort-Object Name | Select-Object Name, FullName
1..5 | ForEach-Object { $_ * 2 } | Measure-Object -Sum
Get-ChildItem /bin | Format-Table Name, Length -AutoSize
```

### Interactive prompt and aliases

The interactive prompt follows `AS {CurrentDirectory}> ` with a single trailing space, for example `AS /bin> `. It refreshes from the current process working directory after every command and after Ctrl+C. Directory traversal uses the module-owned `Set-Location` and `Get-Location` cmdlets through VFS, including absolute and relative paths. Ash follows Windows PowerShell aliases wherever the corresponding cmdlet is implemented, including `cd`, `chdir`, `sl`, `pwd`, `gl`, `echo`, `cls`, `gcm`, `gal` and `sal`. Users can create session aliases through `Set-Alias` and inspect them through `Get-Alias`.

Command-name completion is a responsiveness priority. Tab and Shift+Tab cycle forward and backward through registered cmdlets, functions and aliases in case-insensitive alphabetical order. The initial implementation searches the in-memory module registry without allocations, filesystem access or process creation and redraws only the changed input suffix. Imported modules and new aliases are immediately available. Future completion for parameters, paths and external command names should preserve fast interactive response, with performance verified by the user in Terminal.

Interactive command history uses Up and Down to navigate submitted commands and restores the unfinished draft when returning to the newest position. The session keeps up to 128 commands and 64 KiB of history text in its arena. Navigation uses cached command text and the existing suffix redraw mechanism. `Get-History` and the `ghy`, `h` and `history` aliases expose the same entries as structured objects with stable session IDs, command text and execution status. Persistent history across sessions is future work.

### Table presentation

Readable table output is a core design requirement for Ash. `PSCustomObject`-style values will preserve their properties, types and ordering through pipelines and use table presentation when displayed where appropriate. The general formatter should produce consistent header rules, readable column headings, content-aware widths, at least two spaces between columns, left-aligned text and right-aligned numeric values. It should account for terminal width and handle long values predictably with truncation or wrapping, without breaking column alignment. Users should be able to select, order and label columns with PowerShell-inspired formatting commands, including `Format-Table` and its `-AutoSize` option. The initial `Get-Command`, `Get-Alias` and `Get-Location` tables establish the presentation conventions while the structured object model is developed.

`Get-ChildItem` now lists VFS directory contents and individual paths with directory-first alphabetical ordering, aligned type and byte-length columns, and the `gci`, `ls` and `dir` aliases. This uses the available VFS metadata. Timestamps, richer attributes, wildcards and recursion remain future enhancements.

## Standard I/O and process lifecycle

Asuro already provides per-process standard I/O buffers, child exit notifications, an `smInput` process message, and a shared loader for native and WASM executables. These facilities form the kernel-side starting point for VFS-backed streaming I/O and process lifecycle operations required by independent shells.

The console and process I/O contract will need to support ongoing bidirectional communication, blocking or waiting for input, end-of-file, independent output and error streams, partial reads and writes, and backpressure. A console session will continue accepting input while the shell runs. Pipeline stages must be able to produce and consume output concurrently where external programs require it, without requiring entire streams to be retained in memory.

Ctrl+C will be delivered as a console interrupt so that the shell can cancel its active command or pipeline and return to its prompt. The shell will manage foreground and background jobs, routing console input appropriately. Closing a console session or terminating a pipeline will release its stream connections, file handles and process resources according to their ownership. The final stream representation and cancellation mechanism will be agreed before implementation.

## Language and object model

Ash will progressively implement PowerShell's language semantics, including case-insensitive command resolution, variables and scopes, quoting and interpolation, expressions and operators, arrays and hash tables, conditionals, loops, functions, script blocks, parameter binding, aliases, modules and error handling.

A standalone variable expression evaluates its value and emits it to stdout using the same variable resolution as command arguments. Assignment creates or updates a session value silently. The portable value model now has null, text, signed 64-bit integers, booleans, arrays and named-property objects, with arena ownership and reference-counted sharing. Assigning a command captures its emitted values before formatting, following PowerShell's null, single-value and multiple-value result conventions. Indexed and named-property expressions such as `$test[0].FullName` access the stored values, including properties omitted from the default table. Native stdout capture produces text-line values while stderr remains independently routed. Scopes, further types, object mutation, PSCustomObject construction and pipeline parameter binding will expand the model in subsequent phases.

The interpreter will implement its own dynamic value and object system using Pascal records and dynamically allocated storage. Initial value types will cover null, booleans, integers, floating-point numbers, strings, arrays, hash tables, structured objects and script blocks. Object properties will be accessible by name, and the representation will allow future support for methods, type conversion and richer PowerShell object behaviour.

The initial scripting expansion implements comma-separated arrays, integer ranges, checked integer arithmetic, scalar comparisons and logical expressions with parentheses, double-quoted variable and expression interpolation, `if`/`elseif`/`else`, `foreach` and `while` statement blocks, and pipeline script blocks with `$_` and `$PSItem`. The current subset uses whitespace around binary arithmetic operators, supports only integral division and evaluates pipeline script blocks in the current scope. Script files support multiline statements. The comparison and script-block compatibility references are [PowerShell comparison operators](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_comparison_operators?view=powershell-7.5) and [script blocks](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_script_blocks).

The next scripting expansion implements interactive and imported function definitions with `param(...)` or inline parameters, named and positional binding, default expressions, scalar type annotations, switches, surplus positional arguments through `$args`, and parameter completion. Function calls have arena-owned local scopes that read parent variables and write locally, with explicit `$global:` and `$local:` access. Nested function declarations are released on scope exit, and redefinitions safely replace prior declarations. Early `return`, unlabelled `break` and `continue`, and multiline interactive input with the `>> ` continuation prompt are supported. These behaviors follow the initial subset of [PowerShell functions](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_functions?view=powershell-7), [scopes](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_scopes?view=powershell-7) and [return](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_return).

```powershell
function Get-ScaledValue {
    param([int]$Number, [int]$Factor = 2, [switch]$Double)
    if ($Double) { return $Number * $Factor * 2 }
    return $Number * $Factor
}

Get-ScaledValue -Number 3 -Double
```

The object model now supports arena-owned string-key hashtables with case-insensitive hashed lookup, insertion-order enumeration and mutable typed values. `[PSCustomObject]@{ ... }` creates ordered-property objects that participate in normal object pipelines and table formatting. String-key indexes, quoted member names, dynamic index expressions, nested member assignment, `Count`, `Keys` and `Values`, explicit array expressions and scalar type casts are available. Functions can declare hashtable and PSCustomObject parameters. The initial subset preserves shared object references and rejects cyclic mutations. Non-string keys, general dictionary methods, calculated properties, additional collection types, floating point and full type conversion semantics remain outstanding. The compatibility references are [PowerShell hashtables](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_hash_tables?view=powershell-7.4) and [PSCustomObject](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_pscustomobject?view=powershell-7.5).

```powershell
$results = 1..5 | ForEach-Object {
    [PSCustomObject]@{ Name = "Item $_"; Score = $_ * 10 }
}
$results | Sort-Object Score -Descending | Format-Table Name, Score
```

Ash 1.1.0 completes the planned initial scripting milestone with `for`, `do/while`, `do/until`, exact and wildcard `switch` statements, compound assignment, prefix and postfix increment and decrement statements, dynamic invocation, script-file parameters and `$script:` scope, persistent private module state, and `throw` with `try/catch/finally`. Catch blocks receive an initial structured error object through `$_`. Interactive continuation recognizes unfinished try and do clauses. The supported subset is awaiting user runtime verification. Advanced parameter attributes, module export management, typed catches, error preference variables, labelled loops, general command subexpressions, additional operators and types remain part of the broader PowerShell compatibility roadmap. The reference behaviors are documented in [PowerShell language keywords](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_language_keywords?view=powershell-7.6), [assignment operators](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_assignment_operators?view=powershell-7.6) and [try/catch/finally](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_try_catch_finally).

```powershell
$files = Get-ChildItem /home

foreach ($file in $files) {
    if ($file.Length -gt 1024) {
        Write-Host "$($file.Name) is larger than 1 KB"
    }
}
```

Errors in script syntax, invalid operations, failed commands or allocation failures must be handled within the interpreter. Since Asuro processes execute in a bare-metal environment, explicit error propagation, allocation checks and predictable cleanup are essential.

## Compatibility goals

Ash has an independent three-component version defined in `src/ash/ash.version.pas`, starting at `1.0.0`. The interactive startup banner displays `AsuroShell <major>.<minor>.<patch>`. New functionality increments the minor version and resets the patch version, while compatible bug fixes and maintenance changes increment the patch version. Major version changes are reserved for agreed breaking changes.

Ash 1.2.0 introduces caret-based command editing, caret-aware completion and bracketed paste. Terminal provides mouse selection and uses the shared VFS clipboard at `/dev/clipboard`. The clipboard holds a single volatile payload, and the shell receives pasted text through its normal input stream. These changes await user runtime verification.

Ash 1.3.0 adds concurrent native pipelines, file redirection, object/native stream conversion and background jobs. The modified Pascal units passed an isolated Moderne parsing check. Build and runtime verification remain with the user.

Ash 1.4.0 introduces `Get-Content` using the existing portable file streams, including line and raw output, numeric byte-stream output, first and last record selection, grouping, path parameters and pipeline input. The built-in aliases are `gc`, `cat` and `type`.

Ash 1.5.0 provides the complete initial content cmdlet family in the core module. `Set-Content`, `Add-Content` and `Clear-Content` share host streams and path resolution with `Get-Content`. Text and byte values can be supplied directly or through pipelines, and file mutation uses only the existing VFS interface. The shared binder retains comma-separated arguments so separate path and content lists can be bound correctly. File replacement still uses the existing non-atomic recreation behaviour until the VFS gains truncation support.

The long-term aim is feature parity with PowerShell through an independent native implementation. Compatibility will expand incrementally across language syntax and behaviour, object pipelines, standard cmdlets, modules, formatting, error records, automation and interaction with external applications.

The early releases will document their supported language and cmdlet subset. Features that rely on .NET-specific types, reflection, assemblies or APIs will require Ash equivalents or host-specific implementations. Compatibility with scripts or binary modules that directly depend on these APIs remains a longer-term research area. The exact compatibility baseline for PowerShell versions will be agreed as the interpreter matures.

## Development roadmap

| Phase | Work | Completion condition |
| --- | --- | --- |
| 1. Console host | Separate the existing shell from Terminal, add registry-based shell selection and establish the VFS-backed interactive process I/O contract. | Terminal can launch a selected shell and exchange input and output with it. |
| 1a. Interactive responsiveness (current branch) | Investigate and reduce command-launch and console I/O latency, especially for short native commands such as `echo`. | Repeated short commands produce output and return to the prompt promptly, with the improvement confirmed by the user before completing this branch. |
| 2. Ash foundation and modules | Introduce the `ash.*` namespace, VFS-only host boundary, tokenizer, parser, interpreter entry point, module registration, command resolution and early `Import-Module` support, including the minimal function and scope semantics needed by script modules. | Ash can execute interactively, run scripts or commands as a standalone process, and import user-defined commands from VFS. Built-in cmdlets are exported by modules. |
| 3. Process interoperability | Implemented external command execution, concurrent native pipelines, file redirection, exit status, cancellation and background jobs using the existing VFS interfaces. | Awaiting user runtime verification that native and WASM applications can be chained, redirected and interrupted, and background jobs can be received, stopped and removed. |
| 4. Scripting | Add variables, expressions, quoting, interpolation, control flow, functions and scopes. | Practical automation scripts can run without Terminal. |
| 5. Object pipelines | Add structured values, object properties, pipeline binding, formatting and core cmdlets using published VFS interfaces. | Commands can filter, sort and transform structured system information obtained through VFS. |
| 6. Compatibility expansion | Expand module discovery and management, parameter binding, advanced error handling, additional operators, cmdlets and language behaviour. | The documented PowerShell compatibility subset continues to expand. |
| 7. Standalone extraction | Validate the portable interpreter against an alternative host implementation and prepare standalone distribution. | The `ash.*` interpreter can be built and used independently of Asuro with a suitable host. |

### Core and performance priorities

Core development is the immediate priority. The first major OS-module milestone is `Asuro.Core.Registry`, a script module under `/sys/ash/modules` that can list, read, create, modify and remove registry values through the existing VFS interface. The module should exercise the portable binary value model, content operations, change notifications, advanced parameter binding, structured output and help.

| Core | Performance |
| --- | --- |
| Binary values, numeric types, byte encoding and decoding | Native command-launch and console latency |
| Portable VFS change notification and safe whole-value writes | Bounded, streaming object pipelines |
| Advanced language, binding and module compatibility required by script modules | Interpreter allocation and execution efficiency |
| Standard cmdlet, formatting and diagnostic compatibility | Completion and interactive rendering efficiency |

Standalone extraction and deferred OS integrations remain separate future milestones. The registry module's API and the precise portable primitives required to support it are subject to design agreement before implementation.

### Interactive responsiveness

User testing confirmed that Terminal launches `lesh`, nested shell input works and Ctrl+C restores the original prompt. However, short commands such as `echo` have a noticeable execution delay. Resolving this remains a priority for the current branch after the interpreter work currently underway.

- Measure the interval from command submission to the first output byte and the returning prompt using a short native command such as `echo`.
- Identify the time spent in executable resolution, VFS launch and configuration requests, process scheduling and completion, stream drainage, and Terminal rendering.
- Review the existing polling intervals in Terminal and `lesh` and use available readiness notifications where appropriate to reduce avoidable latency.
- Reduce unnecessary work along the common native command-launch path while preserving process isolation, the VFS interface, bounded streams, cancellation and shell independence.
- Compare repeated command invocations before and after changes, and ask the user to verify interactive responsiveness in the VM.

## Verification

Interpreter tests will cover parsing, evaluation, dynamic values, scope, errors, pipeline semantics and resource ownership. Asuro integration tests will cover registry-based shell selection, independent terminal sessions, interactive input, native and WASM application execution, redirected files, binary stream preservation, exit status, cancellation and cleanup. Test units will record results through `test.harness` in accordance with Asuro's existing test infrastructure.

PowerShell compatibility should be verified with representative scripts and expected results as features are implemented. Tests of portable interpreter behaviour should remain independent of particular Asuro devices and graphical facilities so they can be retained during a future standalone extraction.

Module tests will verify built-in registration, user script imports through VFS, exported command invocation, module scope, failed and repeated imports, session independence and command ownership. As module removal and dependency support are introduced, tests will verify their resource lifecycle and command visibility semantics.

The source dependency boundary must be verified during implementation. Ash and its cmdlets must access system capabilities through the host's VFS interface, with direct kernel dependencies confined to the currently permitted VFS calls. Missing endpoints must be addressed in the kernel-side providers before the dependent Ash feature is implemented.

## Process environment and parameter compatibility

Asuro processes inherit independent environment blocks from their parents. Registry text values under `/cfg/asuro/system/environment/` supply startup defaults, including `PATH.txt` with `/bin/cmd:/bin/app`. Ash exposes variables through `$env:NAME`, uses the colon-separated PATH for bare executable resolution, and completes executable names found there. Native applications can access the process VFS environment endpoint and WASM guests receive the same environment through WASI.

Native cmdlets share parameter metadata for named and positional binding, unambiguous abbreviated names and Tab completion. Recognized parameters awaiting implementation produce a diagnostic. The initial implementation covers the following subset of PowerShell Core syntax.

| Cmdlet | Implemented parameters | Remaining compatibility work |
| --- | --- | --- |
| Write-Output | InputObject, NoEnumerate | Full pipeline binding and collection semantics |
| Write-Host | Object, Separator, NoNewline | ForegroundColor, BackgroundColor and information stream |
| Get-Command | Name, Module, Verb, Noun, CommandType, TotalCount, Syntax, All, ListImported, ParameterName | ArgumentList, FullyQualifiedModule, ParameterType, ShowCommandInfo, fuzzy matching and abbreviation expansion, full discovery semantics |
| Get-Location | Default invocation | PSProvider, PSDrive, Stack, StackName |
| Set-Location | Path, LiteralPath, PassThru | StackName, wildcard path expansion, home directory semantics |
| Get-ChildItem | Path, LiteralPath, Filter, Include, Exclude, Recurse, Depth, Name, File, Directory | Force, Attributes, FollowSymlink, Hidden, ReadOnly, System, wildcard paths, multiple paths and pattern arrays |
| Get-Content | Path, LiteralPath, Raw, TotalCount, Tail, ReadCount, Delimiter, AsByteStream, Encoding (UTF-8 and ASCII), Filter, Include, Exclude | Wait, Force, Credential, Stream, additional encodings, dedicated byte arrays and full wildcard semantics |
| Set-Content / Add-Content | Path, LiteralPath, Value, PassThru, NoNewline, AsByteStream, Encoding (UTF-8 and ASCII), Filter, Include, Exclude, WhatIf | Confirm, Force, Credential, Stream, additional encodings and provider-specific append semantics |
| Clear-Content | Path, LiteralPath, Filter, Include, Exclude, WhatIf | Confirm, Force, Credential, Stream and in-place file truncation |
| Get-Alias | Name, Definition, Exclude, Scope (single session scope) | Full scope and array binding |
| Set-Alias | Name, Value, PassThru | Description, Option, Scope, Force |
| Get-History | Id, Count | Full array and pipeline binding |
| Import-Module | Name, Global, PassThru, MinimumVersion, MaximumVersion, RequiredVersion, Force, NoClobber | Import-time export selection, prefixes, richer scopes, arguments, remote and binary module formats |
| Common parameters | OutVariable | Append mode, Debug, ErrorAction, ErrorVariable, InformationAction, InformationVariable, OutBuffer, PipelineVariable, ProgressAction, Verbose, WarningAction, WarningVariable and stream semantics |

The compatibility reference is the [PowerShell documentation](https://learn.microsoft.com/en-us/powershell/module/), including [common parameters](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_commonparameters?view=powershell-7) and [Get-ChildItem](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.management/get-childitem?view=powershell-7.5). Parameter completion expands as each parameter's behavior is implemented.

## Help and extensibility

Ash 1.6.0 introduces structured `Get-Help` results, native help for Ash.Core and its cmdlets, and comment-based help for functions, scripts and script modules. Syntax and parameter aliases are derived from the shared command registry. Help supports basic, Detailed, Full, Examples and Parameter views, wildcard discovery and metadata filters. External XML help, remote help retrieval and host-specific help display options remain compatibility work.

Core cmdlets provide portable foundations for future extensions. Asuro-specific administrative and diagnostic commands should be implemented as Ash script modules using the content cmdlets and other portable primitives to access published VFS endpoints. Additional kernel interfaces can become available to script modules as the VFS providers are developed, without introducing kernel dependencies into Ash itself.

## Standard cmdlets (Ash 1.7.0)

The 37 additional cmdlets are registered in Ash.Core with aliases and help topics. The filesystem and path cmdlets operate through the portable host, whose Asuro adapter uses existing VFS calls for item metadata, creation, deletion and rename. No VFS changes are required.

| Family | Commands and current scope |
| --- | --- |
| Filesystem | New-Item, Remove-Item, Copy-Item, Move-Item, Rename-Item, Get-Item and Test-Path. File and directory paths, binary stream copying, recursive directory operations, PassThru where applicable, and WhatIf for mutation commands. |
| Paths | Join-Path, Split-Path and Resolve-Path. Logical path joining, parent, leaf and absolute checks, and resolution of existing VFS items. |
| Object pipelines | Group-Object, Compare-Object, Get-Member and Get-Unique. Typed group and comparison records, property metadata and adjacent duplicate removal. |
| Text and serialization | Select-String, Out-String, Out-File, ConvertTo-Json, ConvertFrom-Json, Import-Csv and Export-Csv. See the [data commands](../src/ash/modules/ash.modules.data.md). |
| Variables | Get-Variable, Set-Variable, Clear-Variable and Remove-Variable. Named variables in local, script, global and numeric parent scopes. |
| Modules | Get-Module, Remove-Module and Export-ModuleMember. Loaded modules, top-level removal of script modules and explicit function exports. |
| Utilities | Get-Random, Get-Date, Start-Sleep and Measure-Command. A session-owned pseudorandom integer generator with optional seed; the three clock-dependent commands have portable host callbacks but require a future Asuro VFS time provider. |
| Diagnostics | Write-Error, Write-Warning, Write-Verbose, Write-Debug and Write-Information. Explicit diagnostic output and initial action switches, with full independent diagnostic streams and preferences still outstanding. |

The practical subset uses single literal filesystem paths, rejects existing transfer destinations, and avoids traversing symbolic links during mutation. Copy and move use bounded streams and move deletes each copied source file only after its copy succeeds and its size is verified; a source directory is deleted only after its copied children are removed and the directory is empty. Cross-filesystem moves and recursive operations are non-atomic and may leave partial destinations after errors. Full wildcard expansion, provider metadata preservation, overwrite semantics and parameter binding parity remain compatibility work.

At the 1.7.0 milestone, named module search, manifests and dependency management remained outstanding. Richer exported members, advanced function binding, additional numeric and string types, a regular expression engine, full serialization compatibility and additional error-stream semantics remain outstanding. The interactive responsiveness investigation and standalone extraction milestones also remain open.

Ash 1.8.0 adds command and pipeline subexpressions, including direct property and index access on parenthesized command results, command output inside array expressions, and dollar-prefixed subexpressions in arguments and interpolated strings. Collection member access enumerates array-valued properties. The existing command and pipeline engine captures typed values within the current session.

## Native module discovery (Ash 1.9.0)

Ash uses .ass for scripts, .asm for script modules and .asd for module descriptors. The compatible .ash, .ps1, .psm1 and .psd1 extensions remain accepted. The inherited ASModulePath environment variable specifies colon-separated search roots; Asuro supplies /sys/ash/modules as its registry default. Module discovery accepts same-name files or directories, including version subdirectories. Descriptor information is literal data, and discovery reads source without executing it.

```text
/sys/ash/modules/
    Tools/
        1.0.0/
            Tools.asd
            Tools.asm
```

```powershell
@{
    RootModule = 'Tools.asm'
    ModuleVersion = '1.0.0'
    Description = 'System tools'
    FunctionsToExport = @('Get-Tool')
    RequiredModules = @()
}
```

```powershell
Get-Module -ListAvailable
Import-Module Tools -MinimumVersion 1.0 -PassThru
Tools\Get-Tool
Remove-Module Tools
```

Descriptors can specify required modules with minimum, maximum or exact version constraints. Import-Module selects the highest suitable version, and one version per module name is active in a session. Module paths, versions, descriptions, authors, exported command names and dependency specifications are exposed through module records. Force supports top-level reload with rollback on failure, and NoClobber avoids exposing conflicting command names. Required modules remain loaded until explicitly removed after their dependants are removed. Failed imports unwind newly loaded modules; discovery does not run initialization code.

Automatic loading is available for statically discoverable exported commands, including qualified names. Remaining module compatibility work includes module-qualified wildcard discovery, additional manifest fields and dependency formats, alias and variable exports, prefixes, nested modules, full scope semantics, package repositories and advanced module parameters.

## Deferred executable associations

Global .ass executable association is deferred until file dispatch is redesigned around registry-configured extension and magic-byte mappings. The dispatcher should be able to resolve a file type to its interpreter or application through published configuration. Ash scripts must support headless execution using the existing process stream contract. Direct script execution from within Ash and the explicit -File entry point are available in the meantime.

## Advanced parameter binding (Ash 1.10.0)

Script functions, module exports and script-file entry points share the existing command binder. They can declare `[CmdletBinding()]`, named parameter sets with a default set, positional binding, mandatory parameters, aliases, typed arrays and remaining arguments. Parameter attributes are parsed as literal metadata. The binding rules and validation data belong to the command and use the portable interpreter arena.

```powershell
function Get-Total {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, ValueFromPipeline)]
        [ValidateRange(0, 100)]
        [int]$Number
    )
    begin { $total = 0 }
    process { $total += $Number }
    end { $total }
}

1..5 | Get-Total -OutVariable result
$result[0]
```

The function opens one local scope for the invocation. The begin block runs once, the process block runs for each incoming object or once on a direct invocation, and the end block runs after processing. Pipeline parameters can bind by value and by property name, including parameter aliases. Explicit arguments and the first record determine the active parameter set. Later records reuse that set and refresh pipeline-bound variables and `$PSBoundParameters`. The `$PSCmdlet.ParameterSetName` property exposes the selected set. `Get-Help` generates syntax variants and parameter information from the declaration metadata, and completion includes declared parameter aliases.

The initial validation attributes are ValidateSet, ValidateRange, ValidateLength, ValidateCount, ValidateNotNull and ValidateNotNullOrEmpty. Mandatory parameters produce diagnostics when missing or empty. OutVariable captures scripted command results using the same mechanism as native cmdlets. Full PowerShell binding parity remains incremental, including interactive mandatory prompting, generalized type conversion and overload resolution, splatting, dynamic parameters, remaining-argument edge cases, common diagnostic parameters, ShouldProcess and pipeline lifecycle methods. Internal object pipelines remain buffered between stages.

Reference behavior follows [advanced function parameters](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_functions_advanced_parameters?view=powershell-7.6), [CmdletBinding](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_functions_cmdletbindingattribute), [parameter sets](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_parameter_sets) and [advanced function methods](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_functions_advanced_methods).

## Error handling and diagnostic preferences (Ash 1.11.0)

The interpreter records shell errors as structured objects with Message, FullyQualifiedErrorId, Exception, CategoryInfo, InvocationInfo and TargetObject. The most recent 256 records are available in the session-wide `$Error` collection, newest first. `Get-Error` displays the latest record, accepts a Newest count or consumes error records from the pipeline. `$Error.Clear()` clears the collection. `$?` reports the success of the preceding statement, including nonterminating shell errors.

Native cmdlets and advanced script functions share ErrorAction, ErrorVariable, WarningAction, WarningVariable, Verbose, Debug, InformationAction and InformationVariable metadata and aliases. Scoped preference variables provide the default actions. Continue displays diagnostics, SilentlyContinue captures them without display, Ignore discards them, and Stop promotes a diagnostic to a terminating error. ErrorVariable, WarningVariable and InformationVariable capture structured records in caller variables, with +Name appending to existing values. Invocation overrides apply to nested commands for the lifetime of the invocation and the caller's settings are restored on return.

```powershell
$Error.Clear()
Get-Content /missing -ErrorAction SilentlyContinue -ErrorVariable failures
$failures[0].Exception.Message
$Error.Count
try {
    Write-Error 'Operation failed' -ErrorAction Stop
} catch {
    $_.Exception.Message
}
Get-Error -Newest 2
```

Recoverable VFS path and item-operation failures use the nonterminating error path where the cmdlet can continue safely. Syntax failures, invalid binding, interpreter failures and throw remain terminating. Catch receives the original error record and rethrow preserves its identity without adding a duplicate history entry. Typed catch filters, exception class compatibility, full error-view formatting, debugger actions, interactive Inquire, generalized method invocation, native exit-status preference integration and remaining cmdlet-specific error classification remain compatibility work. The four implemented action names also accept their PowerShell numeric values.

Reference behavior follows [common parameters](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_commonparameters), [preference variables](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_preference_variables?view=powershell-7.6) and [Get-Error](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.utility/get-error?view=powershell-7).

## Advanced cmdlet methods and confirmation (Ash 1.12.0)

Advanced functions can declare `[CmdletBinding(SupportsShouldProcess, ConfirmImpact='Medium')]` to register the risk-mitigation parameters WhatIf and Confirm, including the aliases wi and cf and explicit Boolean switch values. ConfirmImpact accepts None, Low, Medium and High. WhatIfPreference defaults to false and ConfirmPreference defaults to High. A command's declared impact determines automatic confirmation, and explicit common switches override scoped preferences for the invocation.

```powershell
function Set-ExampleContent {
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact='Medium')]
    param([string]$Path, [string]$Value)
    if ($PSCmdlet.ShouldProcess($Path, 'Replace content')) {
        Set-Content -LiteralPath $Path -Value $Value -Confirm:$false
    }
}

Set-ExampleContent /disk/vol1/example.txt 'hello' -WhatIf
Set-ExampleContent /disk/vol1/example.txt 'hello' -Confirm
```

ShouldProcess accepts target, target and action, or description, warning and caption. It returns false for WhatIf, a declined confirmation or input EOF. Confirmation uses the existing portable host input and output callbacks and supports Yes, No, Yes to All and No to All. The latter choices apply to the current invocation, including its process block across pipeline records. ShouldContinue accepts query and caption and independently requests confirmation.

Native file and content mutations, Out-File, Export-Csv, variable and alias mutations, Remove-Module, Stop-Job and Remove-Job use the same decision mechanism at the point where the operation would be applied. Recursive operations confirm the requested top-level item. The prompt and WhatIf descriptions use host output independently of success-stream capture. No kernel or VFS changes are required.

The portable expression evaluator supports method calls on active PSCmdlet objects. WriteError and ThrowTerminatingError accept structured Ash error records, including user-created objects with a Message and optional error ID, category and target. They use the shared error history, preference and capture paths. ThrowTerminatingError always terminates the invocation. The reference-argument overloads of ShouldProcess and ShouldContinue, general object methods, additional PSCmdlet write and invocation methods and .NET exception interoperability remain compatibility work.

Reference behavior follows [ShouldProcess and confirmation](https://learn.microsoft.com/en-us/powershell/scripting/learn/deep-dives/everything-about-shouldprocess) and [advanced function methods](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_functions_advanced_methods).

## Language and type system expansion (Ash 1.13.0)

The portable numeric model supports fractional and exponent literals, mixed integer and decimal arithmetic, fractional division, numeric casts, typed parameters and validation ranges. JSON imports and exports fractional values, numeric table columns align consistently, and sorting and Measure-Object sums use numeric comparisons. Arithmetic uses a signed 64-bit decimal coefficient with a scale of up to eighteen, keeping the implementation independent of hardware floating-point context. The decimal, double, float and single casts currently share this representation. Full binary64 and wider decimal precision remain compatibility work.

Ash 1.13.1 makes whitespace optional around arithmetic operators in expressions, including multiplication, division, addition, subtraction and remainder. Command argument tokenisation retains VFS paths and wildcard patterns.

The arena-owned regular expression engine supports capturing and noncapturing groups, named captures, alternation, anchors, ASCII character classes, word boundaries, greedy and lazy repetition and bounded quantifiers. Regex matching uses explicit backtracking states with a bounded instruction budget. The engine powers match, notmatch, replace and split operators, the Matches automatic variable, switch Regex mode, Select-String with AllMatches and Where-Object regex property comparisons. Case-sensitive and explicitly case-insensitive matching variants are available. Numbered and named capture references are supported in replacement text.

```powershell
'AS-42' -match '^(?<prefix>[A-Z]+)-(\d+)$'
$Matches.prefix
$Matches[1]
'disk1 disk2' -replace '(\d+)', '[$1]'
'one,two;three' -split '[,;]'
1.25 * 2.4
5 / 2
'  Ash  '.Trim().ToUpper()
1,2,3 -join ', '
```

Text methods cover case conversion, trimming, substring extraction, literal replacement and splitting, containment and string indexes. Array methods include Contains and IndexOf. Hashtable methods include ContainsKey, ContainsValue, Add, Remove and Clear, sharing the existing arena and ordered hash-table representation. Additional operators support collection filtering, containment, joining, bitwise operations, shifts and string or array repetition.

The initial implementations retain bounded memory use and portable host independence. Regex lookaround, backreferences, Unicode character categories, culture-aware string operations, static methods, generalized overload resolution, additional numeric types and precision, richer collection types and remaining operator semantics continue on the compatibility roadmap.

Reference behavior follows [PowerShell comparison operators](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_comparison_operators), [regular expressions](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_regular_expressions) and [arithmetic operators](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_arithmetic_operators).
