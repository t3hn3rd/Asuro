# Asuro.Core.Registry

Asuro.Core.Registry 1.0.0 is the first operating-system management module implemented entirely in Ash. It is available in `/sys/ash/modules/Asuro.Core.Registry` and uses Ash.Core content, item and notification cmdlets to operate on the registry at `/cfg`. No native registry-specific cmdlet handlers are required.

Registry key paths are absolute and confined to `/cfg`. Value names are logical registry names without their reserved storage suffixes. The module rejects path traversal, empty names, reserved suffixes and names exceeding 255 UTF-8 bytes. Registry names use case-sensitive matching. The registry root cannot be removed or renamed.

## Commands

| Command | Purpose |
| --- | --- |
| Get-RegistryKey | Gets a key, its immediate children with Children, or its descendants with Recurse. |
| New-RegistryKey | Creates a key under an existing parent and returns its record. |
| Remove-RegistryKey | Removes an empty key or explicitly removes its subtree with Recurse. |
| Rename-RegistryKey | Renames a key within its existing parent. |
| Get-RegistryValue | Gets a named value or enumerates all values in a key. AsByteStream preserves the storage bytes in the Value property. |
| New-RegistryValue | Creates a new typed value and returns its record. |
| Set-RegistryValue | Replaces the value's complete payload while preserving its existing type. |
| Remove-RegistryValue | Removes a named value. |
| Rename-RegistryValue | Renames a logical value while preserving its VFS suffix. |
| Watch-RegistryKey | Waits for a single registry revision notification within the requested scope. |

All mutation commands support WhatIf and Confirm. Remove-RegistryKey has a high confirmation impact and requires Recurse to remove a nonempty subtree. Set-RegistryValue and both rename commands support PassThru. Get-RegistryKey and Get-RegistryValue accept paths from the pipeline, and mutation commands accept matching input properties.

## Value types

The public AsuroRegistryValueType enum corresponds to the registry's published value types. Numeric values retain their signedness and width, Boolean values are represented as booleans, and Text is decoded as UTF-8 without a BOM. Byte arrays retain exact storage order. Float32 and Float64 currently require exact four-byte and eight-byte IEEE-754 payloads respectively.

| Type | VFS suffix |
| --- | --- |
| UInt32 | .u32 |
| UInt8 | .u8 |
| UInt16 | .u16 |
| UInt64 | .u64 |
| Int8 | .i8 |
| Int16 | .i16 |
| Int32 | .i32 |
| Int64 | .i64 |
| Float32 | .f32 |
| Float64 | .f64 |
| Text | .txt |
| Boolean | .bool |
| Bytes | None |

Value records expose Name, Type, Value, FullName (the typed VFS filename), Path (the containing key) and ByteLength. Key records expose Name, Type, Path and FullName. Conversion and mutation validation happen before writes, and complete replacement payloads are passed to Set-Content -AsByteStream. Each write, rename and remove uses the existing registry provider operation. Operations that check existence before a later write are not an exclusive transaction across concurrent callers.

## Examples

```powershell
Import-Module Asuro.Core.Registry
Get-Help Asuro.Core.Registry
Get-Command -Module Asuro.Core.Registry
Get-RegistryKey /cfg/asuro -Children
Get-RegistryValue /cfg/asuro/system/environment
(Get-RegistryValue /cfg/asuro/driver/video/gpu/resolution -Name width).Value
```

The following manual smoke sequence uses an isolated key named ash-registry-test. Confirm that this key is unused before running it. The commands exercise creation, typed conversions, replacement, rename, confirmation and deletion through the installed module.

```powershell
New-RegistryKey /cfg/ash-registry-test
New-RegistryValue /cfg/ash-registry-test -Name count -Type UInt32 -Value 42
New-RegistryValue /cfg/ash-registry-test -Name enabled -Type Boolean -Value $false
New-RegistryValue /cfg/ash-registry-test -Name label -Type Text -Value 'Ash registry'
New-RegistryValue /cfg/ash-registry-test -Name signed -Type Int8 -Value -128
$floatBytes = [byte[]]@(0,0,128,63)
New-RegistryValue /cfg/ash-registry-test -Name float -Type Float32 -Value $floatBytes
Get-RegistryValue /cfg/ash-registry-test
(Get-RegistryValue /cfg/ash-registry-test -Name float).Value -join ','
Set-RegistryValue /cfg/ash-registry-test -Name count -Value 100 -PassThru
Rename-RegistryValue /cfg/ash-registry-test -Name count -NewName total -PassThru
Set-RegistryValue /cfg/ash-registry-test -Name total -Value 200 -WhatIf
(Get-RegistryValue /cfg/ash-registry-test -Name total).Value
Remove-RegistryValue /cfg/ash-registry-test -Name enabled
Rename-RegistryKey /cfg/ash-registry-test -NewName ash-registry-test-renamed -PassThru
Remove-RegistryKey /cfg/ash-registry-test-renamed -Recurse -WhatIf
Remove-RegistryKey /cfg/ash-registry-test-renamed -Recurse -Confirm:$false
```

The float bytes should display 0,0,128,63, the Int8 value should display -128, and the final UInt32 read before removal should return 100. To exercise notifications, open two Ash sessions, create the test key, run Watch-RegistryKey against it in one session and create or update a value in the other. The notification should contain the changed revision and the watched key path.

See [settings registry](../../svc/svc.regd.md), [Ash Core content operations](ash.modules.core.md), and [portable encoding](../ash.encoding.md).
