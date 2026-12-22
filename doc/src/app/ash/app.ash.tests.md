# app.ash.tests

Asuro test harness integration for the portable Ash interpreter. The test unit sits beside the Ash application bootstrap, outside the `ash.*` namespace, so the interpreter does not depend on kernel test facilities.

The lexer tests exercise module and pipeline syntax, variable references, quoting and escapes, redirection, comment handling, statement separators, malformed tokens and explicit source buffer bounds. All results are recorded through `test.harness` in the standard boot test suite.

The arena tests use host-allocated memory to verify alignment, allocation limits, invalid pointers, independent arenas, block reuse, coalescing and exhaustion. The portable allocator itself performs no Asuro allocation or test calls.

The runtime tests use a mock host to verify module-owned built-ins, quoted arguments, imported script function execution, repeated imports, failed-import cleanup, exit and session allocation cleanup.

Runtime tests also cover built-in aliases, custom alias creation and invocation, directory traversal and preservation of the current location after a rejected directory change.

Completion tests cover case-insensitive prefixes, forward and reverse alphabetical cycling, wraparound, missing matches, line capacity, newly created aliases and imported module functions.

External command tests use a mock host to verify NUL-separated argument serialization, preservation of quoted and empty arguments, exit code retention, evaluation of `$LASTEXITCODE` as an argument and standalone expression, and the exact command-not-recognized diagnostic.

The mock file stream tests cover success output replacement and append, file input converted to cmdlet values, stderr redirection and error merging. The process filesystem integration suite exercises native and WASM pipelines and background job lifecycle using the real VFS process endpoints.

The content-reading cases verify line objects, CRLF and LF handling, preserved blank lines, raw text, aliases, first and last record counts, grouping, pipeline input and numeric byte output using the mock file stream.

The content-writing cases cover replace, append, clear, comma-separated path and value binding, literal paths, pipeline input, PassThru, NoNewline, binary round-tripping, invalid byte validation before replacement, WhatIf, UTF-8 BOM handling and preserving an empty readable item.

Variable tests cover silent assignment, case-insensitive standalone lookup, copying and replacing values, null assignment, unset variables and arena cleanup at session exit.

Structured result tests cover command capture, directory sorting, indexed hidden properties, array count and member enumeration, retained references after reassignment, default table formatting and native stdout line capture.

History tests cover structured command history, stable IDs, execution status, alias resolution and count and ID selection.

Interpreter cases also cover metadata-based parameter completion, named parameter binding, output capture and directory filtering.

The interactive completion test counts host executable-discovery calls across different command prefixes and checks that successful location and PATH changes trigger fresh discovery.

The scripting and pipeline regression cases cover typed filters and projections, hidden properties, numeric sorting and transformation, measurement, nested conditional and foreach blocks, interpolation, list formatting, native stdout capture and incomplete pipeline errors.

Function cases cover imported and interactive definitions, typed and default parameters, positional and named binding, switches, `$args`, parent lookup, local and global assignments, redefinition, nested function cleanup, early return, loop control, multiline entry and parameter completion. The final arena allocation check verifies that function frames and scoped modules are released.

Object model cases cover nested hashtable literals, case-insensitive lookup, dynamic keys, bucket growth, member mutation, cyclic reference rejection, duplicate keys, ordered PSCustomObject construction, quoted members, shared references, custom object pipelines, explicit arrays, scalar casts, typed function parameters and key-value table presentation.

The Ash 1.1.0 scripting cases cover for and do loops, increment and compound assignment, switch labels and predicates, wildcard cases, caught and rethrown errors, nested finally blocks, return through finally, persistent module state, script-file parameters and scope cleanup, raw launch argument records and dynamic command invocation.

The runtime suite also checks alias resolution in structured help results and association of comment-based help with script functions.

Runtime coverage includes the enlarged command registry, path commands, variable management, JSON and CSV object round trips, adjacent duplicate removal and explicit module exports and removal.

Subexpression regression cases cover parenthesized module results, array capture, piped expressions, arithmetic grouping, command arguments and interpolation.

Module discovery cases exercise literal native descriptors, version selection, qualified commands, required-module protection, reload, rollback, cyclic dependency detection, rejection of executable descriptor data, automatic loading and direct .ass script invocation.

Advanced binding regression cases cover named parameter-set selection, aliases, explicit positions, mandatory and validation errors, persistent begin/process/end scope, OutVariable capture, pipeline property aliases and typed remaining arguments.

Error-handling cases cover silent and ignored errors, escalation into catch, append-mode error capture, Error history and clearing, scoped preferences, nested diagnostic overrides and captures, and recovery from a missing VFS path.

Confirmation regression cases cover scripted and native WhatIf, explicit false switch overrides, pipeline confirmation decisions, Yes to All and No to All, automatic High-impact confirmation, EOF denial, ShouldContinue and structured PSCmdlet error methods.

Language expansion cases cover fractional arithmetic and casts, validation ranges, JSON round trips, numeric sorting and sums, regex groups and repetition, replacement and splitting, collection filtering, structured Select-String matches, switch regex mode, string methods, hashtable mutation, array queries and additional operators.

Compact arithmetic regression cases cover fractional operands, precedence, signed operands, exponents, variables, compound assignment and preservation of ordinary command arguments.

Startup completion tests count descriptor and module-source reads separately, verify that each listed descriptor is read once and no module source is read, and check literal versus wildcard exports and descriptorless modules before import, while loaded and after removal.
