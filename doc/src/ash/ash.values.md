# ash.values

Portable arena-owned value model for the Ash interpreter. Values support text, signed 64-bit integers, booleans, arrays, objects with named properties and hashtables. A nil value represents null. Constructors return an owned reference and containers retain the values added to them. Releasing the final reference releases the value and its owned strings, array nodes, object properties and hashtable buckets.

Objects expose case-insensitive property lookup. Each property retains its underlying typed value and carries a default-view visibility flag. A property omitted from the default table remains accessible through member expressions. Objects can also specify a grouping property and label for their default view. Existing object properties and hashtable entries can be updated through shared references. Hashtable assignment can also create entries, while object assignment requires an existing property. Mutations reject cyclic references and excessive container nesting so reference-counted storage can be released safely.

`ValueText` provides scalar conversion for the existing textual command argument interface. `ParseInteger` validates decimal signed 64-bit values and detects overflow. The model will be extended with the remaining PowerShell-compatible types, members and operations as the language develops.

`ValueTruthy` and `CompareValues` provide shared truth conversion and scalar ordering for expressions and object pipelines. Objects can carry an explicit list presentation view without changing their named properties.

Hashtables use case-insensitive string-key hashing with lazily allocated bucket arrays, growing from eight buckets as entries are added. The property chain retains insertion order for enumeration and `[PSCustomObject]` conversion. `ObjectFromHashtable` creates an ordered-property object retaining the original typed members. `ValuesEqual` compares object and hashtable references by identity.

Ash maintains its own arena-backed hashmap because Asuro's existing `core.ds.hashmap` uses kernel heap allocation and other OS dependencies. Existing Asuro data structures should be evaluated for reuse when implementing host-specific functionality, and portable interpreter structures must preserve standalone compatibility.

Objects may own optional display text for rich presentation such as help topics. The value retains its structured properties for assignment and pipelines, and releases display text with the object.

ContainsReference lets the diagnostic collector avoid retaining records that would introduce reference cycles into error history or diagnostic capture arrays.

Fractional values retain a checked portable decimal coefficient, scale and arena-owned canonical text. Mixed integer and decimal comparisons use numeric order. RemoveHashtableProperty and ClearHashtable release removed entries and maintain ordered properties and hash buckets.
