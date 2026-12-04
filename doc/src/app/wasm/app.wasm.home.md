# app.wasm.home

`ResolveHome` loads a Wasuro application's home path from `/cfg/wasuro/apps/<app-id>/home.txt` and verifies the executable identity in `executable.txt`. On first use it reads `/cfg/wasuro/defaults/root.txt`, creates the application directory below that writable VFS root, and writes the executable key before the home key. A retry can complete a record that has an executable key and directory but has yet to publish the home key.

The application ID consists of a readable name prefix and the hex encoding of the executable's full path. The first implementation accepts executable paths up to 112 bytes so the resulting name fits in a single 255-byte filesystem component. The caller owns the returned home path and frees it through `memory.heap`.

Before launching a guest, create the `wasuro` and `defaults` registry directories and set `root.txt` to an existing writable ext2 directory under `/disk/`. The launcher creates `apps` and the executable's record on first use. If the home cannot be provisioned, the guest exits before `_start`.
