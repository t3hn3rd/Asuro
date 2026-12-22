# ash.parser

Converts lexer tokens into command names and argument lists using arena memory. Supports unquoted words, single and double quoted arguments, escapes and newline or semicolon statement separators. Module files contain function declarations, including inline parameter lists and leading `param(...)` blocks in the function body.

Standalone variable arguments and variable expression statements are marked for runtime evaluation. A variable reference followed by a statement separator or end of input forms an expression, while `=` introduces an assignment. The assignment grammar accepts quoted strings, decimal integer literals, variable expressions and command invocations. Variable expressions also support chained member access and literal integer indexing, such as `$test[0].FullName`.

Redirection operators are parsed separately from command arguments. The parser retains file paths as ordinary argument expressions, with independent input, output and error targets, append flags and an error-merge flag. It supports redirection on command stages and standalone expressions and rejects duplicate destinations for a single stream.

Unquoted parameter-shaped words are marked as named argument tokens for native cmdlet binding. Quoted words and negative numbers remain ordinary values.

The parser preserves expression spans, identifies pipeline separators, recognizes compact integer ranges, and reads balanced brace or parenthesis blocks. Script blocks passed as arguments retain their source without the outer braces. Double-quoted arguments retain their original content for runtime interpolation. Command argument records preserve comma separators for list and remaining-value parameter binding, including separate path and content lists.

Function declarations preserve the name, parameter-list span and body span. The parser registers positional parameter metadata and retains default expression text for evaluation at invocation. It recognizes the initial scalar type annotations and switch parameters. Definitions are parsed before publication, so invalid or duplicate parameters cannot leave a partially registered function.

Expression spans include balanced braces and brackets for hashtable literals, casts and dynamic indexes. Member references may contain quoted names or bracket expressions, and assignment targets retain the complete reference. Parenthesized expressions and `@{...}` or `@(...)` arguments retain their expression text for evaluation before parameter binding. Function declarations also recognize hashtable and PSCustomObject type annotations.

Assignment parsing recognizes `+=`, `-=`, `*=`, `/=`, `%=`, and statement-level prefix and postfix `++` and `--`. Calls using `& $command` preserve the variable reference for runtime resolution. Script-file parsing registers a temporary script command using a leading `param(...)` block and the remaining source span, sharing the same parameter metadata and binder as functions.

The parser associates comment-based help with script functions at declaration and body boundaries. It retains the help source in the command registry.

Parenthesized command expressions, array expressions and dollar-prefixed subexpressions are retained as expression spans by the argument parser, including adjacent property and index selectors. Expression start classification is shared with the runtime so command execution and ordinary arithmetic grouping use the appropriate evaluator.

Advanced function and script declarations recognize a leading `[CmdletBinding()]` attribute, multiple `[Parameter()]` rules, aliases, validation attributes and typed arrays. Attribute arguments are literal strings, integers and Boolean values, with named options for binding attributes. The parser retains each parameter's declaration order independently of its binding position. Named begin, process and end blocks retain offsets relative to the command body so that attaching a function to an imported module preserves their locations.

Advanced declarations register the shared diagnostic common parameters, including their aliases. Declaration parsing rejects collisions between authored parameter aliases and the common aliases.

CmdletBinding recognizes SupportsShouldProcess and ConfirmImpact. The expression parser retains balanced member-call argument spans, allowing the runtime to distinguish property references and method calls on active PSCmdlet objects.

Expression and command-argument recognition includes fractional and exponent literals, decimal type annotations and fractional validation ranges. Member argument spans also support ordinary string and collection methods. Comma-separated expressions bind above comparison and regex operators, allowing replacement operands and collection joins to be evaluated as expressions.

Expression-start detection recognises adjacent arithmetic operands and operators, allowing compact numeric expressions to use the existing expression evaluator.

Command-argument parsing distinguishes unquoted splatting variables such as `@options` from quoted text, array literals and hashtable literals. The argument retains the splat marker for runtime expansion. The shared type parser also recognises `[ref]` parameter declarations.

Function and script parameter declarations can retain custom class and enum type names for runtime binding. Static property assignment targets use the same assignment parser as ordinary variable and member targets. The dedicated type declaration parser is documented in [ash.types](ash.types.md).

Opening braces are valid expression starts for scriptblock literals, including values in hashtables and variable assignments. The parser reuses balanced block scanning and preserves the block source for evaluation by the runtime.
