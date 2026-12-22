# ash

The interactive shell scans the module search path once before its initial prompt to cache statically discoverable command and alias names. Command-name completion uses these cached exports before requesting a PATH scan. The catalogue is refreshed on the next command completion after `$env:ASModulePath` changes. A new shell session discovers modules installed since the previous scan, and script execution does not need this interactive cache.

Portable interpreter entry point. `Run` receives an initialized arena and host, creates a session and releases its interpreter allocations before returning an exit status.

An invocation without arguments runs an interactive shell with an `AsuroShell <version>` startup banner, an `AS {CurrentDirectory}> ` prompt, basic input editing, command history, Ctrl+C line cancellation and EOF handling. The banner uses the [Ash version](ash.version.md). For example, the prompt at `/bin` is `AS /bin> ` including its trailing space. `-File <path>` evaluates a script loaded through the host in a new script scope, binding the remaining launch arguments against its `param(...)` declaration. `-Command <command>` evaluates command text, joining additional launch arguments with spaces. Script files ending in `.ps1` can also be invoked from Ash using a path or the call operator.

Up recalls older submitted commands and Down navigates toward newer commands. Moving forward past the newest entry restores any unfinished input saved when history navigation began. Recalled commands can be edited without altering the saved entries. Blank submissions are excluded. Each interactive session retains up to 128 commands and 64 KiB of command text in the arena, evicting the oldest entries when necessary. `Get-History` and its aliases `ghy`, `h` and `history` expose the same entries as structured objects. Commands are recorded after execution and history is released with the session.

Left and Right move the caret within the current input row, Home and End move to its boundaries, Backspace removes the character before the caret, and Delete removes the character after it. Typing inserts at the caret and preserves the following text. Enter submits the entire draft, and history navigation recalls commands with the caret at the end.

Tab completes commands, parameter names and filesystem paths up to the caret. Repeated Tab cycles through matching candidates in case-insensitive alphabetical order, and Shift+Tab cycles backward. Completion replaces the current token while preserving following arguments. Typing, moving the caret, deleting or submitting input resets the completion cycle. Completion uses the current module registry, including newly imported functions and aliases. End-of-line completion redraws only the changed suffix using ANSI cursor movement and erase controls.

Ash 1.2.0 enables ANSI bracketed paste while editing input. Text between the bracketed-paste delimiters is inserted at the caret, with newlines creating continuation rows. The complete draft waits for Enter before execution. Tabs are inserted as spaces, and the existing 4096-byte input limit applies to pasted text as well as keyboard input. The portable interpreter controls paste through its host streams.

Unresolved command names fall back to external executable execution through the host. During foreground execution, console input is forwarded to the first eligible child, Ctrl+C cancels the active process group, and Ctrl+D closes console-fed stdin. `$LASTEXITCODE` by itself or `Write-Output $LASTEXITCODE` displays the last external exit code. A normally completed `-File` or `-Command` invocation returns its last external exit code, and an interactive `exit` returns zero.

Ash 1.3.0 supports native and WASM process interoperability, including concurrent native pipelines, byte stream redirection with `>`, `>>`, `2>`, `2>>`, `2>&1` and `<`, and conversion between native streams and internal typed pipelines. Background execution is available with the trailing `&` operator or `Start-Job`. See [process interoperability](ash.processes.md) and [job commands](modules/ash.modules.jobs.md).

Ash 1.4.0 adds `Get-Content` and its `gc`, `cat` and `type` aliases. Files can be read into variables, passed through object pipelines, read as raw text or byte values, and limited to their first or last records. See [core cmdlets](modules/ash.modules.core.md) for supported parameters.

Ash 1.5.0 completes the content cmdlet family with `Set-Content`, `Add-Content` and `Clear-Content`. They share the portable host stream and path interfaces and accept text values and binary byte values for writing.

Variables can be assigned session-local typed values or command results and displayed directly by entering the variable reference as an expression. For example, `$message = 'Hello from Ash'` creates a string value, and `$message` writes it to stdout. `$test = Get-ChildItem` captures directory entries, `$test` displays their table and `$test[0].FullName` reads the first entry's full path. Assignments themselves are silent. Arrays support zero-based and negative integer indexing and objects expose their properties by name.

Tab completion supports executable names from `PATH` and supported parameter names for native cmdlets and script functions, including aliases. A registered command match can be returned immediately from memory before the executable cache is populated. A prefix with no registered match triggers the existing arena-owned PATH snapshot, and subsequent completions include cached executable names alongside registered commands. A successful location change or assignment to `$env:PATH` invalidates the snapshot. Assigning `$env:PATH = $env:PATH` also refreshes the snapshot after executables are installed or removed. The cache is released when the interactive session ends. If the complete snapshot cannot be allocated, completion falls back to looking up the current prefix for that cycle.

Path completion accepts absolute and relative paths, filenames within command arguments, and explicit executable paths. It resolves only the parent directory and retains its listing across Tab cycles and edits until another directory is needed or a command is submitted. Directory candidates acquire a trailing slash, and a unique directory can be followed by another Tab to browse its contents. Set-Location and its aliases filter out ordinary files. Paths containing whitespace or shell syntax are single-quoted, including incomplete quoted input, and directory completion places the caret inside the closing quote so additional path components can be typed.

PATH discovery treats files and links in PATH directories as command candidates using their directory entries alone. Executable signature validation takes place when resolving a command for execution. Get-Command uses the same discovery results as completion.

Object pipelines connect commands with `|` and preserve typed values across each stage. `1..5 | ForEach-Object { $_ * 2 }` emits five integers, while `Get-ChildItem | Where-Object Length -GT 0 | Select-Object Name,FullName` selects structured file information. Script files and single-line interactive statements support arrays, integer expressions, string interpolation, conditional blocks and foreach and while loops. See the [object pipeline commands](modules/ash.modules.pipeline.md) for supported parameters.

Interactive entry supports multiline statements when a brace, parenthesis or bracket remains open, a quote is unterminated, or the line ends in a pipeline operator. Ash shows `>> ` for subsequent lines, executes the complete source as one submission and retains that source in history. Backspace edits the current physical line, Ctrl+C cancels the complete draft, and recalling a multiline history entry displays its lines with continuation prompts. Earlier displayed rows are retained in the terminal transcript when replacing a multiline draft.

Scripts can build hashtables with `@{ Name = 'Ash'; Version = 1 }` and custom objects with `[PSCustomObject]@{ Name = 'Ash'; Version = 1 }`. Hashtable keys and existing object properties can be inspected and assigned, including nested members and expression-based indexes. Custom objects retain property order and use the existing table formatter when emitted by a function or pipeline.

Interactive continuation also recognises unfinished function and loop headers, `try` blocks that still require a catch or finally clause, and `do` blocks awaiting their while or until condition. Ash 1.1.0 supports compound assignments, for and do loops, switch cases, terminating script errors, catch and finally blocks, script parameters and module-private state.

Interactive input continues across incomplete block comments, allowing multiline comment-based help in function definitions.

The native Ash script extension is .ass. Existing .ash and .ps1 script paths remain supported within the interpreter.

Interactive confirmation uses the host input stream while an invocation is executing. The interactive loop consumes a trailing line-feed byte after a confirmation response terminated by carriage return so it cannot accidentally submit an additional empty command.

Tab and Shift+Tab use the syntax-aware analyzer in [ash.completion](ash.completion.md). It supplies in-memory type, member, parameter, enum and variable candidates and replacement spans based on the caret position. The existing executable and directory completion caches remain available for command and path contexts.

The interpreter entry point allocates the session in its arena for the lifetime of the shell, releasing it after session shutdown.
