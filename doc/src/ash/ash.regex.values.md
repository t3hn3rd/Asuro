# ash.regex.values

Adapts the portable regular expression engine to Ash's value model. Scalar matches can construct a hashtable of captured group text for the Matches automatic variable. Named groups use their names as keys and numbered groups use their decimal index text. Structured match objects expose Value, Index, Length, Success and Groups.

Regex replacement expands numbered and named capture references, the whole-match reference and escaped dollar signs. Regex splitting returns substrings and captured delimiters. Both operations handle empty-length matches by advancing the search position separately from the copied text position, and use the caller's bounded matching budget.
