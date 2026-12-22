# ash.completion

Portable syntax-aware completion for the Ash command line. AnalyzeCompletion scans the input up to the caret with the shared lexer, tracks nested statement, expression, hashtable, type and index contexts, and determines the replacement span without executing source. Command and filesystem completion continue through the existing cached completion paths.

Metadata candidates cover supported built-in types and active class and enum declarations, static members and enum labels, scoped and environment variables, object properties and known instance methods. Member inspection reads existing variable storage, simple property chains and literal array indexes. It does not invoke methods, initialize classes, import modules or evaluate arbitrary expressions.

Command argument completion uses the registered parameter metadata, including aliases, used parameters, parameter-set rules, scripted ValidateSet values, enum parameter types and native completion choices. It also offers property names from stored pipeline objects and selected known Core command result schemas. Value candidates are quoted and escaped when required. CompleteMetadata selects the next or previous case-insensitive alphabetical match and wraps through the arena-owned candidate list. The interactive editor releases this list when the user changes the input or leaves the completion cycle.

The current implementation supports metadata-driven completion and preserves existing PATH and directory caches. Dynamic ArgumentCompleter execution, arbitrary expression inference, module autoload during completion, complete PowerShell argument-binding inference and every provider-specific completer remain future compatibility work.

The completion analyzer allocates its 32 nesting frames in the arena for each analysis and releases them on every return. Completion candidates retain their existing independent ownership.
