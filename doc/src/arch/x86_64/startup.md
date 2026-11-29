# Native x86-64 startup

The x86-64 profile selects `ppcx64`, ELF64 objects, its own linker script and `arch.x86_64.startup` as the Pascal entry unit. The ISO starts at a 32-bit Multiboot stub. That stub checks CPU support, constructs the initial page tables and enters long mode before calling Pascal. The architecture-specific `system.pas` supplies compiler services, with scalar definitions shared under `arch/common`.

| Stage | Owner | Work completed before handoff |
| --- | --- | --- |
| Early diagnostics | `arch.x86_64.debug`, `arch.x86_64.isr` | Initialize COM1, install exception handling and make early failures observable. |
| Kernel foundations | `arch.x86_64.startup.kmain` | Check the Multiboot handoff and native widths, initialize physical and virtual memory, the shared heap, and interrupts. |
| Boot graph on the kernel stack | `finish_boot` | Run shared console, storage, process, USB and PCI registrations in dependency order. Mount volumes once in the late phase. |
| Interactive desktop | `app.mgr`, `svc.gfxd` | Register applications and create the graphics process in the late phase. Initialize the desktop after splash teardown. |

The boot stub sets COM1 to 38400 baud for diagnostics. On both targets the shared serial driver configures COM1 through COM4 at the immediate boot gate for 38400 baud, 8 data bits, no parity and one stop bit. The native test runner reads back the line format and baud divisor of each UART present.

The service graph uses the already initialized serial log as a dependency. Filesystem drivers and the storage manager are ready before PCI discovery publishes devices. See the [boot manager](../../boot/boot.mgr.md) and [build and boot commands](../../../planning/x86_64.md#build-and-boot).


System Information and the CPU command display base MHz when CPUID supplies it.
Otherwise they label the timestamp-counter rate as TSC MHz. Native startup obtains
that rate from the CPUID crystal ratio or a bounded PIT channel 2 measurement.
Opening the window reads the cached result. The scheduler uses PIT channel 0.

The boot graph runs on the original kernel stack. Device interrupts are enabled during device discovery. The kernel installs the normal process selector after the graph returns, then enters the idle loop. Test builds temporarily exercise context switching in an isolated early lifecycle test.

The FlatFS and storage metadata units register their own boot callbacks on both architectures. The native complex suite invokes the registered command and checks that the filesystem registry recognizes a formatted, memory-backed FlatFS partition. FlatFS requires 512-byte logical sectors.
