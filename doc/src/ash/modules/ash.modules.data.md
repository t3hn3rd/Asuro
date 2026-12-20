# ash.modules.data

Portable data transformation, text search and output commands exported by Ash.Core. The module uses the existing object formatter, arena allocator, object pipeline input and host file streams. Byte storage grows in the arena and is released after each command.

| Command | Initial behavior |
| --- | --- |
| Out-String | Formats input into one string or separate lines with Stream. |
| Out-File | Writes formatted UTF-8 text with Append and NoClobber options. |
| Select-String | Searches file or pipeline text for literal patterns, supporting SimpleMatch, CaseSensitive, NotMatch, Quiet, Raw and List. |
| ConvertTo-Json | Serializes supported Ash values, with Compress, AsArray and Depth. |
| ConvertFrom-Json | Parses strings, signed 64-bit integers, booleans, null, arrays and object members, with AsHashtable, NoEnumerate and Depth. |
| Import-Csv | Reads header-based CSV records with string-valued properties and a configurable single-character delimiter. |
| Export-Csv | Writes objects using the first object's properties as column names, quoting fields and doubling embedded quotes. The delimiter is configurable. |

JSON string escape handling includes UTF-8 encoding of Unicode escapes and surrogate pairs. Integral, fractional and exponent-form numbers use the portable numeric representations. Embedded NUL text and case-distinct keys remain unsupported. JSON outside the supported depth or value range produces an error. CSV supports quoted delimiters, quotes and multiline fields. Alternate encodings, custom headers, append validation and culture-specific delimiters remain compatibility work.

Select-String accepts regular expressions through the portable regex engine and literal searches with SimpleMatch. AllMatches collects every match on a selected line. Structured match metadata includes captures, indexes, lengths and group values. Pattern arrays and surrounding context remain compatibility work. File operations use the existing host contract, including its replacement and device-write semantics.

Out-File and Export-Csv check ShouldProcess before opening their output file, honoring WhatIf and Confirm preferences and invocation switches.
