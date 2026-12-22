# ash.history

Session-owned command history shared by interactive line editing and the `Get-History` cmdlet. History entries store a monotonically increasing ID, the submitted command text and whether execution completed successfully. The current command is added after execution, so its own history query returns earlier entries.

The history ring is allocated lazily in the interpreter arena and retains up to 128 entries and 64 KiB of command text. Blank submissions are excluded and the oldest entries are evicted to satisfy the limits or recover history allocation space. `HistoryAt` accesses retained entries in chronological order. Session teardown releases the ring and its command strings.

`RemoveHistoryAt` releases a selected entry and compacts the ring while preserving the IDs and relative order of the remaining entries. Clear-History uses this operation. Invoke-History copies the selected command before execution so that a replayed command can safely change the history itself.
