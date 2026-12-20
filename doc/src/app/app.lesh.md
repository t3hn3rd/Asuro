# app.lesh

The independent legacy Asuro shell, registered as `/bin/app/lesh`. Terminal launches this shell by default while the Ash interpreter is developed. It owns its prompt, command editing, history, working directory, directory stack and background jobs, with input and output communicated through standard streams. Each process has independent state.

## Commands

| Command | Behaviour |
| --- | --- |
| `help` | Lists shell built-ins. |
| `clear` | Emits ANSI screen-clear and cursor-home sequences. |
| `cd <path>` | Changes the shell's process working directory. |
| `ls [path]` | Lists directory entries. |
| `pushd [path]` | Saves the working directory and optionally changes it. |
| `popd` | Restores the saved directory. |
| `jobs` | Lists background commands and their process states. |
| `fg` | Brings the first background job into the foreground. |
| `exit` | Exits the shell. |

Native and WASM commands are resolved under `/bin/cmd/` or relative to the current working directory. The shell uses `proc.client` to launch executable children with the VFS process interface, configure arguments, request merged console output, resume the process, forward foreground input, drain output and release the completed session. A trailing `&` launches a background job with stdin closed. Legacy document paths can also be opened using the existing extension-based file dispatch handlers.

The shell consumes normal terminal byte sequences. Up and Down select previous commands, Left and Right move the caret, Home and End move to the input boundaries, and Backspace and Delete remove characters around the caret. Typing inserts characters at the caret. Ctrl+C clears the current input or kills the foreground command. Ctrl+D ends foreground stdin or exits an empty prompt. Input to foreground children is queued within the shell and forwarded without blocking output drainage. Child processes launched through the VFS inherit the shell's working directory.

`lesh` is intentionally the existing simple command interpreter and retains its space-separated argument parsing. Ash will introduce its own language and module system in a separate namespace.

Bare command resolution searches the process `PATH` in colon-separated directory order. Explicit paths and the existing relative file dispatch behavior remain available.
