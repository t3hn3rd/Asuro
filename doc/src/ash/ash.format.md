# ash.format

Portable default output formatter for Ash values. Text, integers and booleans display as individual lines, null produces no output, and arrays display their contents. Object values use their default-view properties to generate a table, with consecutive objects sharing the same view and grouping rendered together.

Table widths are calculated from headers and actual cell content. Text columns are left-aligned, numeric columns are right-aligned, columns use two spaces of separation and header rules follow the measured widths. Hidden properties remain in the original objects and are omitted from the default view. The formatter allocates temporary column descriptors from the interpreter arena and releases them after rendering. A caller-provided writer receives the formatted output.

Explicit list views align visible property names to the widest label and display each property on a separate line. Table views continue to use content-aware widths and numeric alignment.

Hashtables display a two-column `Name` and `Value` table using the same formatter. Custom objects constructed from hashtables use their ordered named properties and normal table or list presentation.

Help topics with explicit display text use their heading-based presentation instead of table formatting. Arrays of help topics preserve each topic's presentation.

Portable decimal values share the right-aligned numeric column presentation used for integer values.

Calculated table properties can specify a fixed width and left, right or center alignment. Values exceeding the specified width use an ellipsis. Explicit table views can suppress headings, and consecutive items with matching group labels and keys share a group heading in table and list output. The portable numeric formatter supports grouped decimal N, fixed-point F, zero-padded integral D and hexadecimal X with optional precision up to eighteen digits. Numeric formatting uses the existing integer and decimal representations without floating-point or locale dependencies.

Calculated table properties can specify a fixed width and left, right or center alignment. Values exceeding the specified width use an ellipsis. Explicit table views can suppress headings, and consecutive items with matching group labels and keys share a group heading in table and list output. The portable numeric formatter supports grouped decimal N, fixed-point F, zero-padded integral D and hexadecimal X with optional precision up to eighteen digits. Numeric formatting uses the existing integer and decimal representations without floating-point or locale dependencies.
