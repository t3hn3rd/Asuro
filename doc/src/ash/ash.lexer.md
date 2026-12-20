# ash.lexer

Portable, allocation-free tokeniser for the Ash interpreter. It has no Asuro unit dependencies and consumes a caller-owned source buffer with an explicit byte length.

`InitLexer` initializes a lexer over the source. `NextToken` returns a `TAshToken` with the original byte offset, length and token kind. The token references its original source rather than allocating a copy. The caller retains ownership of that source while tokens are in use.

Tokens cover command words, quoted strings, variable references, statement separators, grouping delimiters, assignment, invocation, pipelines and stdin/stdout/stderr redirection, including `<`, `>`, `1>`, append operators and `2>&1`. Whitespace and line comments are skipped. CRLF is returned as one newline token. Quoting and escape characters remain in the source span for later interpretation. Unterminated quoted strings and dangling escapes return an invalid token.

Expression evaluation, command argument construction, interpolation and PowerShell's context-dependent parsing rules will be implemented by the parser and runtime using these token spans.

The lexer treats `<# ... #>` block comments as trivia alongside line comments and reports an incomplete block as invalid input.

`NextExpressionToken` recognises adjacent arithmetic operators and operands, including signed decimal and exponent literals. It distinguishes operand and operator positions while retaining ordinary command-word tokenisation for paths, wildcard patterns and arguments.
