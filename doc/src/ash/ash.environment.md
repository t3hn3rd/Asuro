# ash.environment

Provides portable environment lookup and replacement through `TAshHost`. Names are matched case-insensitively inside a length-delimited block of NUL-terminated `NAME=VALUE` records. Assignment creates or replaces a record, and assigning a null value removes it. Temporary buffers belong to the interpreter arena and are released after each operation.
