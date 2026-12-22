# ash.values

Stream values own arena-allocated state. File handles close when their last value reference is released, and explicit disposal affects all aliases. Text and binary wrappers retain their base streams. Memory streams either own a resizable arena buffer or retain the byte array supplied to their constructor.

Portable arena-owned value model for the Ash interpreter. Values support text, signed 64-bit integers, booleans, arrays, objects with named properties and hashtables. A nil value represents null. Constructors return an owned reference and containers retain the values added to them. Releasing the final reference releases the value and its owned strings, array nodes, object properties and hashtable buckets.

Objects expose case-insensitive property lookup. Each property retains its underlying typed value and carries a default-view visibility flag. A property omitted from the default table remains accessible through member expressions. Objects can also specify a grouping property and label for their default view. Existing object properties and hashtable entries can be updated through shared references. Hashtable assignment can also create entries, while object assignment requires an existing property. Mutations reject cyclic references and excessive container nesting so reference-counted storage can be released safely.

`ValueText` provides scalar conversion for the existing textual command argument interface. `ParseInteger` validates decimal signed 64-bit values and detects overflow. The model will be extended with the remaining PowerShell-compatible types, members and operations as the language develops.

`ValueTruthy` and `CompareValues` provide shared truth conversion and scalar ordering for expressions and object pipelines. Objects can carry an explicit list presentation view without changing their named properties.

Hashtables use case-insensitive string-key hashing with lazily allocated bucket arrays, growing from eight buckets as entries are added. The property chain retains insertion order for enumeration and `[PSCustomObject]` conversion. `ObjectFromHashtable` creates an ordered-property object retaining the original typed members. `ValuesEqual` compares object and hashtable references by identity.

Ash maintains its own arena-backed hashmap because Asuro's existing `core.ds.hashmap` uses kernel heap allocation and other OS dependencies. Existing Asuro data structures should be evaluated for reuse when implementing host-specific functionality, and portable interpreter structures must preserve standalone compatibility.

Objects may own optional display text for rich presentation such as help topics. The value retains its structured properties for assignment and pipelines, and releases display text with the object.

ContainsReference lets the diagnostic collector avoid retaining records that would introduce reference cycles into error history or diagnostic capture arrays.

Fractional values retain a checked portable decimal coefficient, scale and arena-owned canonical text. Mixed integer and decimal comparisons use numeric order. RemoveHashtableProperty and ClearHashtable release removed entries and maintain ordered properties and hash buckets.

Fixed-width integer values retain their signedness and width metadata, with a separate unsigned representation for values above signed 64-bit range. Byte arrays own contiguous arena buffers, support indexed reads and writes, and enumerate typed byte values when emitted. Raw binary content can therefore be retained without allocating one object per byte. Full numeric promotion and overflow behavior remain compatibility work.

Reference values own a retained member value and serve as stable variable storage. Reference-counted ownership allows a reference to retain a variable's storage beyond the originating scope. SetReferenceValue checks for cycles before updating storage shared by references, and ContainsReference follows reference targets alongside arrays and object properties.

Structured class instances and integral enum values can retain a borrowed type tag owned by the session. Class instances use the existing ordered-property representation and hidden visibility flags. Enum values retain their numeric representation and optional declared label for display. Type tags remain valid throughout session execution, including for instances whose modules have been removed.

Scriptblock values own a copy of the block source in the interpreter arena and use the portable ScriptBlock type name. They can be retained in variables, arrays and hashtables. Object properties can carry optional display width and alignment metadata, and explicit table views can suppress headers. These presentation fields default to automatic sizing, automatic alignment and visible headers.

Encoding values contain the portable encoding kind and a preamble preference. They use the same value lifetime and reference-counting model as other scalar values and identify themselves as System.Text.Encoding.

Scriptblock values own a copy of the block source in the interpreter arena and use the portable ScriptBlock type name. They can be retained in variables, arrays and hashtables. Object properties can carry optional display width and alignment metadata, and explicit table views can suppress headers. These presentation fields default to automatic sizing, automatic alignment and visible headers.
