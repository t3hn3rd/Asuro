# ash.methods

Implements portable instance methods for Ash text, arrays and hashtables using arena-owned values. String methods include Trim, TrimStart, TrimEnd, Substring, Replace, Split, Contains, StartsWith, EndsWith, IndexOf, LastIndexOf and upper/lower case conversion. Substring and indexes use UTF-8 byte offsets and case conversion operates on ASCII letters. Replace and the string method comparisons are case-sensitive, and Split uses literal separators.

Array methods include Contains and IndexOf. Hashtables support ContainsKey, Contains, ContainsValue, Add, Remove and Clear. Mutating methods preserve the shared reference model, update both the ordered property chain and hash buckets, and reject cyclic references. ToString uses the existing scalar text conversion. General static methods, culture-aware Unicode operations and the full .NET overload surface remain compatibility work.
