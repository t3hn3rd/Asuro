# app.vterminal

LVGL-based multi-instance console host registered as `/bin/app/terminal`.

Each Terminal window owns an independent process and an independent shell session. The host reads `/cfg/asuro/app/terminal/default-shell.txt` when it opens. The default is `/bin/app/lesh`; the setting is created on first use if the registry is available. Future sessions use the configured executable path, and an invalid configured executable produces a launch error in the window.

Terminal launches the selected shell through the process filesystem using `proc.client`. Before resuming the shell, Terminal requests merged console output so stdout and stderr arrive through a single bounded FIFO in write order. Terminal has no command parser, working directory, history, built-ins or command jobs. Those responsibilities belong to the shell executable.

## Input and rendering

LVGL key callbacks enqueue standard terminal bytes in a 4 KiB circular input queue. Enter sends LF, Backspace sends byte 8, Ctrl+C sends byte 3, Ctrl+D sends byte 4, Tab sends byte 9, Shift+Tab sends `ESC [ Z`, and arrow keys send ANSI CSI sequences. Terminal opts into receiving console keyboard events through the LVGL keyboard driver. The Terminal process drains this input into the shell's stdin, retaining partial writes for retry. LVGL callbacks never operate on the process-owned VFS handles.

Arrow-key scrolling is disabled on the focused Terminal content so the arrow keys reach the shell without also scrolling the console. Home, End and Delete send standard ANSI key sequences. A visible caret follows the rendered cursor, while the shell handles its own input editing. Mouse scrolling remains available.

Left-click and drag selects text in the terminal label, including scrollback. A subsequent right-click copies the selection into [the shared clipboard](../driver/storage/fs/driver.storage.fs.clipboard.md) and clears the selection. Right-click without a selection reads the clipboard and queues its text through the shell's stdin. A left-click clears the previous selection. Selection begins only from pointer-device press events. Mouse selection temporarily disables drag scrolling and the viewport stays in place while a selection is active. Keyboard input clears the selection and restores normal scrolling.

Terminal handles clipboard VFS operations in its owning process. Paste normalizes CRLF and CR line endings to LF and filters control bytes other than tab and newline. The input FIFO grows dynamically when necessary to hold a clipboard payload. Shells enabling ANSI bracketed paste with `CSI ?2004h` receive the text between `CSI 200~` and `CSI 201~`; other shells receive ordinary input bytes. Ash enables bracketed paste at its interactive prompt so pasted newlines form continuation rows without submitting commands.

The owner process polls the merged console output, applies basic terminal control bytes and refreshes its LVGL text label. The 8 KiB scrollback retains recent text and allows space for Ash's maximum command length. New output scrolls to the bottom after the label and caret layout is updated, except while selecting text. Clearing the screen resets the viewport to its origin after layout. Supported display controls include carriage return, line feed, backspace, tab, clear screen, erase line, horizontal cursor movement and bracketed paste mode. Other CSI commands are ignored. Display is monochrome and the complete ANSI terminal protocol remains future work.

Closing the window requests shutdown from the owner process. It cancels and releases the shell session and destroys the window. If the owner process is killed, the process filesystem releases its child session and the window manager's orphan callback frees the window state. On shell exit, Terminal drains remaining output, releases the process session and leaves the window available for inspection until closed.

The output label occupies the available content width, excluding the window padding. LVGL wraps logical lines according to the current width, and existing scrollback reflows as the window grows or shrinks. Logical line breaks remain in the original text buffer, so visual wrapping does not introduce line breaks into copied text. Resizing recalculates the caret position and keeps a viewport that was following the latest output at the bottom. Vertical scrolling remains available.

See [proc.client](../proc/proc.client.md), [lesh](app.lesh.md) and the [process filesystem](../driver/storage/fs/driver.storage.fs.process.md).
