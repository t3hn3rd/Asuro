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
| Format-Table | Property, AutoSize, InputObject, GroupBy, HideTableHeaders |
| Format-List | Property, InputObject, GroupBy |
| New-Object | TypeName, ArgumentList, Property |
| Add-Member | InputObject, MemberType (NoteProperty), Name, Value, NotePropertyName, NotePropertyValue, NotePropertyMembers, Force, PassThru |
| Out-Null | InputObject |

`Where-Object` evaluates its filter script for each input value, collecting the success output and applying Ash truth conversion. `ForEach-Object` runs its process script with `$_` and `$PSItem` bound to the current object. Nested blocks restore the previous current object. `Select-Object` projects named and wildcard-matched properties, expands properties and selects ranges of objects. `Sort-Object` performs a stable merge sort of retained input references without mutating the original collection. `Measure-Object` emits a structured count and optional numeric sum and extrema.

The formatting commands create projected views for table or list presentation. Tables use content-aware sizing and numeric alignment, with optional fixed column widths, explicit alignment and suppressed headers. List property labels align to the widest selected label. GroupBy groups consecutive records by the evaluated key. Display views currently remain Ash objects. Full PowerShell formatting records, parameter sets, float statistics, culture-sensitive comparison, pipeline streaming and additional parameters are future work.

Select-Object, Format-Table and Format-List accept names, wildcard property names, scriptblocks and calculated-property hashtables with Name or Label and Expression. The expression may be a name or stored scriptblock and is evaluated against the input object. Formatting hashtables support Width, Alignment and FormatString. The initial numeric format subset covers N, F, D and X with optional precision from zero to eighteen. Sort-Object caches calculated keys once per input record and supports individual Ascending or Descending options while maintaining stable ordering. Group-Object and Measure-Object support a single calculated property or scriptblock. Multi-property grouping and measurement, culture-dependent formats and general .NET format strings remain compatibility work.

Group-Object builds structured group records; Compare-Object compares collections and annotates differences; Get-Unique removes adjacent duplicates; Get-Member enumerates known properties and type metadata. A shared input collector supplies both the object pipeline commands and data commands.

New-Object uses the runtime's portable constructors, including registered Ash classes, scalar conversions, PSCustomObject, PSObject, hashtables, byte arrays and object arrays. Add-Member attaches note properties to structured values and can replace existing note properties with Force. PassThru preserves input object identity. Script-backed members, scalar member adaptation and CLR/COM construction remain compatibility work.
