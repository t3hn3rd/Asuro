# Portable stream objects

`ash.streams` implements script-visible stream operations using the portable host contract and the Ash arena. A file stream holds one open host handle for its entire lifetime, including across function calls and variable aliases. The last reference releases the handle. `Close()` and `Dispose()` also release it immediately. Reader and writer objects retain their base stream and explicitly closing them closes that stream.

## Supported types

| Type | Initial operations |
| --- | --- |
| `System.IO.File` | `Open(path, mode[, access])`, `OpenRead(path)`, `OpenWrite(path)` |
| `System.IO.Stream` | Common base type for file and memory streams |
| `System.IO.FileStream` | Constructor, `Read`, `Write`, `ReadByte`, `WriteByte`, `Seek`, `Flush`, `Close`, `Dispose`, `AwaitChange` |
| `System.IO.MemoryStream` | Empty, capacity, or byte-array constructor, stream operations, `ToArray` |
| `System.IO.StreamReader` | Stream or path constructor, optional encoding, `ReadLine`, `ReadToEnd`, `BaseStream` |
| `System.IO.StreamWriter` | Stream or path constructor, optional encoding, `Write`, `WriteLine`, `Flush`, `BaseStream` |
| `System.IO.BinaryReader` | Stream constructor, `ReadBytes`, signed and unsigned integer reads, Boolean reads, `BaseStream` |
| `System.IO.BinaryWriter` | Stream constructor, byte-array, fixed-width integer and Boolean writes, `Flush`, `BaseStream` |

The equivalent `IO.*` type names are accepted. The familiar `FileMode`, `FileAccess` and `SeekOrigin` static members are accepted as named string constants. File and memory streams expose `CanRead`, `CanWrite`, `CanSeek`, `Length` and `Position` when supported. `Position` can also be assigned. Reads modify the supplied byte array and return the count; writes consume the requested slice and produce no output. Memory streams constructed over an existing byte array retain that array and have fixed capacity. Other memory streams grow within the arena as required.

## Persistent VFS objects

```powershell
$stream = [System.IO.File]::Open('/dev/net/protocol/icmp/echo', 'Open', 'ReadWrite')
try {
    $gateway = (Get-Content /dev/net/protocol/ipv4/gateway -Raw).Trim()
    $request = [System.Text.Encoding]::UTF8.GetBytes($gateway)
    $stream.Write($request, 0, $request.Length)
    if ($stream.AwaitChange(10000)) {
        $buffer = [byte[]]::new(64)
        $count = $stream.Read($buffer, 0, $buffer.Length)
        [System.Text.Encoding]::UTF8.GetString($buffer, 0, $count)
    }
} finally {
    $stream.Dispose()
}
```

`AwaitChange([timeoutMilliseconds])` is an Ash extension that waits on the handle's object revision and returns a Boolean for a change or timeout. Omitted or `-1` timeout waits indefinitely. Persistent I/O uses status-aware transfers, waiting on readiness when a provider reports would-block. Provider-defined nonseekable objects use offset-zero I/O. The underlying VFS and network drivers are accessed only by the Asuro host adapter through `core.vfs.api`.

## Compatibility scope

This initial implementation supports synchronous operations, signed and unsigned integer binary formats, and existing portable character encodings. It uses LF for `WriteLine`, detects BOMs when reading seekable streams from the start, and uses the chosen encoding for writing. Further .NET constructor overloads, file-sharing modes, async/task APIs, explicit read/write timeouts, binary string and floating-point methods, encoding preamble writes, and additional stream methods remain compatibility work. The host filesystem also determines which create, seek, flush and wait operations are supported.
