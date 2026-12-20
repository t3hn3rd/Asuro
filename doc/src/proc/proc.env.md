# proc.env

Owns process environment blocks and the registry-derived startup defaults. Blocks consist of NUL-terminated `NAME=VALUE` records, with a maximum combined size of 64 KiB. Variable names are matched case-insensitively. The default `PATH` is `/bin/cmd:/bin/app`.

Children inherit an independent copy of their parent's environment. `ReplaceEnvironment` validates and copies a complete block before releasing the previous allocation, and `FreeEnvironment` releases it during process cleanup. Before registry initialization, processes without an explicit environment use the built-in default.

The ASMODULEPATH environment default is /sys/ash/modules, supplied by the registry at startup.
