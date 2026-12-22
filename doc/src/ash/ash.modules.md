# ash.modules

Command-name completion merges registered commands, cached discoverable module exports and cached PATH executables in the same case-insensitive completion order. Cached exports are skipped when the corresponding module is loaded, so its actual published names determine completion after import.

Maintains session-owned modules and their exported commands. Commands may be native Pascal handlers, script function body spans into module-owned source, or aliases containing a target command name. Names are matched case-insensitively. Aliases take precedence, followed by script functions and native cmdlets. Among script functions, the closest active scope takes precedence, with recently published definitions preferred at the same scope depth.

Native modules are built before publication. Script module imports are provisionally published for dependency cycle detection and removed on unsuccessful initialization. Releasing a module frees its commands, names, alias targets, source and module metadata. `SetAlias` creates or updates an alias owned by the specified module.

`CompleteCommand` searches the in-memory registry in a single pass for a name matching a case-insensitive prefix. It finds the next or previous alphabetical candidate relative to the last completion, wraps at either end, and excludes names too long for the input buffer. The search allocates no memory and performs no host or VFS calls. Case-insensitive duplicate names are presented once per cycle.

Command arguments carry their decoded text and an optional retained typed value. Native handlers that produce result objects use the session's value-emission interface so command assignment can capture their results before presentation.

Native commands may register parameter metadata with name, argument kind, positional index and implementation status. Binding and parameter completion share this metadata. Executable completion combines registry names with host-provided candidates.

Native command metadata declares whether the handler accepts object pipeline input. Script-block parameters require brace-delimited arguments and take precedence over scalar parameters at the same positional index when a block is supplied.

List parameters bind one positional argument together with its comma-separated continuations. Remaining-value parameters also accept comma-separated continuations and additional positional arguments. This lets file-writing commands bind independent path and value lists using the common parameter binder.

Script parameters retain their declared type and optional default expression and share the same binding and completion metadata as native cmdlets. Inline functions are registered through scoped `Ash.Functions` modules. Repeated declarations in the same scope replace the prior definition, and leaving a scope releases its function modules. Imported modules and their private frames remain session-owned until module unloading support is added.

The typed parameter metadata includes hashtable and PSCustomObject conversion. Arguments containing parenthesized or collection expressions are evaluated before binding and retain their typed results alongside textual conversion for external executables.

Imported modules own persistent private variable frames. Import-time function declarations are attached to their module's original source span with their parameter metadata. The runtime can unpublish a failed module initialization, and releases private frames on session teardown. Scope-aware command resolution respects the active scope chain and the invoking module's own exports.

Modules and commands may own a comment-based help source. Native help uses static strings, while script help is copied into the arena and released with its owner.

Script modules can specify exported function name patterns using Export-ModuleMember. Registry lookup, discovery and completion respect the exported flag while functions within the owning module may still invoke its private functions. The export pattern collection is arena-owned and released with its module.

Ash 1.9.0 implements module discovery via ASModulePath, descriptor metadata, version constraints, static export discovery and automatic loading. The native module and descriptor extensions are .asm and .asd; .psm1 and .psd1 remain usable. Registry command lookup supports module-qualified names using a backslash. Imported modules retain a friendly Name, descriptor Path, RootPath, Version, descriptor data and dependency names. Module initialization is provisional until successful, and failed imports release modules created during that import. See [the module catalog](ash.module.catalog.md).

Script command metadata includes advanced binding options, parameter set names, per-set mandatory and pipeline flags, positions, typed-array flags, aliases and validation attributes. Parameter lookup and completion use canonical names and declared aliases. The module owns the metadata and releases it with the command. Named execution block spans are relative to the command body.

Argument records retain an IsSplat marker until runtime expansion. The shared binder uses existing command metadata for named splats and reference-typed parameters. Explicit named arguments take precedence over matching splatted parameters.

Named class and enum parameter annotations retain their declared type names for resolution in the session's type registry. The shared binder resolves typed arguments and pipeline inputs against the declared class identity or enum values.

Native and advanced script commands register common parameter metadata through AddCommonParameters. Diagnostic actions and capture variables, Verbose, Debug and OutVariable are supported. Common aliases use static text shared across commands. OutBuffer, PipelineVariable and ProgressAction remain recognized compatibility parameters.

Commands with ShouldProcess capability store their declared ConfirmImpact and register WhatIf and Confirm through AddShouldProcessParameters, including the wi and cf aliases. Native and advanced scripted commands share this metadata.

Argument metadata distinguishes fractional literals from integers and named parameters. The decimal parameter type participates in the shared binder and pipeline type conversion.

Commands retain a canonical name and an optional published name for prefixed imports. Nested modules retain their original command definitions and publish forwarding entries through the parent module. Forwarding entries borrow parameter and help metadata, while invocation follows the original command to its private scope. The parent owns the nested module lifetime. Export patterns for functions, aliases and variables are independent, and exported variable storage is retained by the module metadata.

Native parameters can carry a borrowed, immutable NUL-separated list of completion choices. These choices supplement scripted ValidateSet and enum metadata without constraining the parameter binder. Common diagnostic action parameters and Core encoding, item type, path type, quoting and supported scope parameters supply these choices.
