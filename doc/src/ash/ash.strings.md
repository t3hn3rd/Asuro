# ash.strings

Portable helpers for NUL-terminated text length, ASCII case-insensitive names and copying source spans into arena-owned, NUL-terminated buffers.

`CompareNames` provides case-insensitive alphabetical ordering, and `StartsWithName` matches a bounded prefix for command completion.

`UInt32Text` formats a 32-bit unsigned integer into a caller-supplied buffer of at least 11 bytes and returns a pointer to the formatted decimal text.

`MatchWildcard` supports case-insensitive `*` and `?` matching for command and directory filters.
`MatchWildcardMode` exposes both case-insensitive and case-sensitive wildcard matching for scripting switch statements. Existing callers use the case-insensitive `MatchWildcard` wrapper.
