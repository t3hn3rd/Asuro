# ash.encoding

Portable character encoding and BOM handling for Ash. The codec operates on byte buffers and Unicode scalar values and uses the interpreter arena and portable host interface. It has no kernel or filesystem-driver dependencies.

| Encoding | Code page | Default file preamble |
| --- | --- | --- |
| UTF-8 | 65001 | None for UTF8, optional UTF8BOM |
| ASCII | 20127 | None |
| UTF-16 little endian | 1200 | FF FE |
| UTF-16 big endian | 1201 | FE FF |
| UTF-32 little endian | 12000 | FF FE 00 00 |
| UTF-32 big endian | 12001 | 00 00 FE FF |

ParseEncoding recognises PowerShell encoding names, common web names and numeric code pages. EncodingPreamble produces the appropriate signature, and DetectEncoding recognises signatures in descending length order to distinguish UTF-32 from UTF-16. ResolveEncoding accepts either an encoding object or a name.

InitDecoder, DecodeByte and FinishDecoder retain UTF-8 continuation state, UTF-16 surrogate and code-unit state, and UTF-32 code-unit state across separate transfers. Malformed Unicode sequences use the Unicode replacement scalar, and ASCII uses a question mark for unsupported bytes and characters. Ash's null-terminated string representation cannot retain embedded NUL scalars, so text conversions reject them explicitly. Byte arrays remain suitable for arbitrary binary values.

EncodeText produces a compact byte array with an optional separate preamble. EncodedByteCount computes the encoded length without allocating an output buffer. DecodeText creates a UTF-8 string and reports whether an embedded NUL was encountered. ReadEncodedText decodes length-aware host file data and recognises the file's BOM. DetectFileEncoding inspects an existing file before an append using the existing host stream callbacks.
