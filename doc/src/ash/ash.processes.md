# ash.processes

Coordinates native and WASM execution through the portable [host contract](ash.host.md). Each contiguous run of executable stages owns a linked list of child handles and 512-byte input buffers allocated in the session arena. The hosts launch the children, and the interpreter drains stdout and stderr, transfers bytes into downstream stdin, retries partial writes and propagates EOF when a producer has exited and its output has been drained.

Adjacent native stages transfer raw bytes, including embedded zero bytes. Object-to-native conversion occurs before entering a native group, and native-to-object conversion occurs after leaving it. Native output can be written directly to a file or the console. Standard error has a separate destination unless the child is launched with merged output for `2>&1` or a direct interactive command.

The pump waits on ready child endpoints and the interactive input stream when no progress can be made. Ctrl+C cancels the active group and maps the cancellation status to 130. Ctrl+D closes console-fed stdin. Noninteractive stdin and bytes between stages are forwarded unchanged. All child sessions, redirection file handles and argument buffers are released when the group completes, fails to launch or is cancelled.

The pump also gives background jobs opportunities to drain their output during foreground execution. It depends only on Ash units and the host callbacks.
