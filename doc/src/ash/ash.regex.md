# ash.regex

Portable arena-owned regular expression compiler and matcher. The parser constructs a temporary syntax tree and compiles it into instructions for literals, character sets, anchors, group captures, jumps and alternatives. Matching uses explicit arena-owned backtracking states with an instruction budget and repetition progress tracking. All code, nodes, capture names and temporary states are released through the supplied arena.

The engine supports literal escapes, ASCII character classes and ranges, dot, start/end anchors, word boundaries, numbered and named capturing groups, noncapturing groups, alternation, greedy and lazy repetition with star, plus, question mark and bounded count quantifiers. Matching is case-insensitive by default, with case-sensitive mode supplied by the caller. Match results retain byte offsets for the entire match and each captured group, including unmatched-group markers.

Limits include 1024 pattern bytes, 4096 compiled instructions, 15 capture groups plus the whole match, 32 unbounded repetition sites, at most 256 explicit repetitions, 1024 simultaneous backtracking states and a caller-supplied step budget. Invalid patterns and exhausted matching budgets produce distinct failure results. Unicode character categories, lookaround, backreferences, inline mode switches and the full .NET regex dialect remain compatibility work.

The matcher allocates its working state in the arena once per search and reuses it at each candidate starting position, releasing it when the search completes.
