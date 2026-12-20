# ash.modules.pipeline

Numeric sorting and Measure-Object Sum support mixed integer and portable decimal values. Where-Object property comparisons include regular expression Match and NotMatch and their case-sensitive and explicitly case-insensitive variants.

Registers object pipeline cmdlets in the portable `Ash.Core` module. Commands receive the preceding stage's typed values through the session, or an explicit `InputObject` argument. Stages use arena-owned values and release their input references before returning.

| Cmdlet | Initial supported parameters |
| --- | --- |
| Where-Object | FilterScript, Property, Value, InputObject, EQ, NE, GT, GE, LT, LE, Like, NotLike, Not |
| ForEach-Object | Process, MemberName, InputObject |
| Select-Object | Property, ExpandProperty, First, Last, Skip, SkipLast, InputObject |
| Sort-Object | Property, Descending, Unique, InputObject |
| Measure-Object | Property, Sum, Minimum, Maximum, InputObject |
| Format-Table | Property, AutoSize, InputObject |
| Format-List | Property, InputObject |

`Where-Object` evaluates its filter script for each input value, collecting the success output and applying Ash truth conversion. `ForEach-Object` runs its process script with `$_` and `$PSItem` bound to the current object. Nested blocks restore the previous current object. `Select-Object` projects named and wildcard-matched properties, expands properties and selects ranges of objects. `Sort-Object` performs a stable merge sort of retained input references without mutating the original collection. `Measure-Object` emits a structured count and optional numeric sum and extrema.

The formatting commands create projected views for table or list presentation. Tables use the existing content-aware sizing and numeric alignment, and list property labels align to the widest selected label. Display views currently remain Ash objects. Full PowerShell formatting records, calculated properties, parameter sets, float statistics, culture-sensitive comparison, pipeline streaming and additional parameters are future work.

Group-Object builds structured group records; Compare-Object compares collections and annotates differences; Get-Unique removes adjacent duplicates; Get-Member enumerates known properties and type metadata. A shared input collector supplies both the object pipeline commands and data commands.
