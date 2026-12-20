# app.ash

Registers `/bin/app/ash` as a native executable. The Asuro bootstrap provisions a 1 MiB memory arena for each launched interpreter and binds it to process resource cleanup. It initializes the VFS host adapter, runs the portable interpreter and records its exit status. The executable requires managed process streams.

Terminal can select Ash through `/cfg/asuro/app/terminal/default-shell.txt`. The legacy shell remains the initial default.
