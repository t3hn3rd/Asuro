# arch.x86.tss

Architecture-owned 32-bit Task State Segment definitions and descriptor initialization.

The packed `TTSS32` record follows the 104-byte IA-32 hardware layout. Selector fields occupy 32-bit slots with the selector in their low word, and the final two words contain the trap flag and I/O bitmap offset. The primary TSS lives in GDT entry 5 and holds the interrupted CPU state when a hardware exception task is entered. The V86 monitor uses its ESP0 and SS0 fields for transitions to ring 0.

| GDT entry | Selector | Purpose |
| --- | --- | --- |
| 5 | `$28` | Primary TSS |
| 6 | `$30` | Page fault TSS |
| 7 | `$38` | Double fault TSS |

`init_primary` initializes the primary TSS with the current CR3, installs its descriptor and loads TR. `init_exception_task` prepares an independent TSS with the current CR3, flat kernel segments, a supplied stack top and entry point, and interrupts disabled. CR3 is a static TSS field, so the processor loads it on task entry and software must initialize it explicitly for every task that can be resumed. `current_task_selector` reads the active task register. The I/O bitmap is placed outside the TSS limit so V86 I/O remains subject to monitor emulation. Normal Asuro processes continue to be scheduled through software context switching.

See the [Intel IA-32 task management documentation](https://cdrdv2-public.intel.com/835754/253668-sdm-vol-3a.pdf#page=279).
