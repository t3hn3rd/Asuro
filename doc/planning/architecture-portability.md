# Asuro multi-architecture design proposal

**Status:** Proposed for review. **Scope:** x86 (i386), x86-64 and ARM64, with ARM32 remaining a possible additional target. This proposal is based on `feature/process-recovery` at `a00ce211`. The [architecture portability audit](architecture-portability-audit.md) records the source-level findings underlying the proposal.

## Objectives

- Provide a common architecture API so that applications, services, Core and portable drivers compile against identical unit names on every target.
- Keep architecture-specific implementation details within the selected architecture directory and enforce that dependency boundary in the build.
- Use native-width pointers and memory sizes throughout Asuro, preserving fixed-width values where the data format or interface requires them.
- Establish portable foundations for process isolation, fault recovery, dynamically growing stacks and low-latency system calls.
- Preserve existing x86 functionality throughout an incremental migration, with user-run builds and boot verification at each milestone.

## Source hierarchy

```text
src/arch/
├── public/
│   ├── arch.cpu.inc
│   ├── arch.memory.inc
│   ├── arch.interrupt.inc
│   ├── arch.process.inc
│   ├── arch.fault.inc
│   └── arch.syscall.inc
├── x86/
│   ├── system.pas
│   ├── public/
│   │   ├── arch.cpu.pas
│   │   ├── arch.memory.pas
│   │   └── arch.syscall.pas
│   └── private/
│       ├── boot/
│       ├── arch.x86.gdt.pas
│       ├── arch.x86.tss.pas
│       └── arch.x86.syscall.internals.pas
├── x86_64/
│   ├── system.pas
│   ├── public/
│   └── private/
└── arm64/
    ├── system.pas
    ├── public/
    └── private/
```

The shared `arch/public` directory holds authoritative interface includes. Each target implements public units with the same names and includes the corresponding common declarations. Private units retain the target name to make their ownership apparent in source, debug symbols and documentation. `system.pas` remains at the target root because the compiler treats it as its runtime foundation and loads it implicitly.

For example, the proposed `src/arch/public/arch.syscall.inc` could declare the transport entry routine. The routine and argument record shown here illustrate the interface mechanism. The final syscall ABI requires its own agreement.

```pascal
function InvokeSyscall(number : uint32; arguments : Pointer) : uint32;
```

The target-specific public implementation uses the common declaration.

```pascal
unit arch.syscall;

interface

{$I arch.syscall.inc}

implementation

uses
    arch.x86.syscall.internals;

function InvokeSyscall(number : uint32; arguments : Pointer) : uint32;
begin
    InvokeSyscall := EnterSyscall(number, arguments);
end;

end.
```

The common include owns the complete public declaration set, including `uses`, types, constants and routine declarations where needed. Identical declarations allow the compiler to check that each target implements the contract. They also need behavioural tests for consistent status codes, ownership, blocking behaviour and failure handling. Optional capabilities should be exposed through a common capability query or defined unsupported result so that Core can operate on every target.

### Dependency boundaries

```mermaid
flowchart TB
    CORE["Applications · Services · Core · Portable drivers"]
    CONTRACT["Shared public interface includes"]
    BUILD["Selected target public units"]
    PRIVATE["Selected target private units"]
    HARDWARE["CPU · MMU · Interrupt controller · Platform hardware"]
    SYS["Selected target system.pas"]
    CORE --> BUILD
    CONTRACT -. declares .-> BUILD
    BUILD --> PRIVATE
    PRIVATE --> HARDWARE
    SYS -. native types and compiler runtime .-> CORE
    SYS -. native types and compiler runtime .-> BUILD
```

Core, drivers and applications may import selected-target public units. They may not reference private architecture units, whether through an interface or implementation `uses` clause. Public units may use their own private units internally, but architecture-specific implementation types must not escape their public interfaces. Private code can use the existing architecture-neutral kernel services where necessary, with dependency direction and initialization order kept explicit to avoid cycles. Hardware-specific drivers remain drivers, with their discovery and bus access supplied by a platform interface. For example, AHCI remains a storage controller driver while x86 port I/O and interrupt routing are architecture implementations.

Pascal directories are a build convention rather than an access-control mechanism. The build must inspect resolved unit dependencies and reject references from outside the selected architecture to private units, including fully qualified references and boot-generated dependencies. An architecture-neutral `arch.init` entry point owns private architecture initialization. Private boot registrations should be reached through the architecture's own initialization graph instead of requiring generated common code to import individual private units. Tests of private units belong within the selected architecture directory.

## Native types and memory model

Free Pascal already gives `Pointer` and typed pointers the target's native pointer width. Asuro's architecture-specific `system.pas` must provide the matching integer aliases and compiler runtime definitions. A typed pointer such as `PUInt32 = ^UInt32` has native pointer width even on a 64-bit target. Dereferencing it reads a 32-bit value, which is appropriate when the pointed-to value is a 32-bit register or integer. [Free Pascal pointer-size documentation](https://docs.freepascal.org/docs-html/rtl/system/ptruint.html)

| Purpose | Required type | x86 | x86-64 / ARM64 |
| --- | --- | --- | --- |
| Untyped memory pointer | `Pointer` | 32 bits | 64 bits |
| Typed memory pointer | `^T`, `PChar`, `PByte` | 32 bits | 64 bits |
| Function or procedure address | `CodePointer` or typed procedure | 32 bits | 64 bits |
| Pointer as an unsigned integer | `PtrUInt` | 32 bits | 64 bits |
| Signed pointer difference | `PtrInt`, with range checks | 32 bits | 64 bits |
| Byte count, object size or allocation length | `SizeUInt` | 32 bits | 64 bits |
| Signed memory size or index | `SizeInt` | 32 bits | 64 bits |
| Native integer | `NativeUInt`, `NativeInt` | 32 bits | 64 bits |
| Virtual address when represented numerically | `PtrUInt` | 32 bits | 64 bits |
| Physical address | Proposed `TPhysicalAddress = uint64` | 64 bits | 64 bits |
| Device DMA/bus address | Proposed `TDMAAddress = uint64` | 64 bits | 64 bits |
| File offset, object revision and protocol-defined fields | Explicit fixed-width type | As defined | As defined |

The existing x86 `system.pas` already defines `PtrUInt`, `SizeUInt`, `NativeUInt` and their signed counterparts using 32-bit integers. Other targets define the corresponding aliases at their native widths. Memory-size aliases follow the compiler ABI on every target. Fixed-width `UInt32`, `UInt64` and the signed equivalents keep their existing meanings. [Free Pascal size type documentation](https://docs.freepascal.org/daily/doc/rtl/system/sizeuint.html)

```pascal
// Illustrative x86 system.pas aliases
type
    PtrUInt = uint32;
    PtrInt = sint32;
    SizeUInt = uint32;
    SizeInt = sint32;
    NativeUInt = PtrUInt;
    NativeInt = PtrInt;
```

The x86-64 and ARM64 implementations use `uint64` and `sint64` for these aliases. `Integer` and `Cardinal` retain the compiler's established semantics. The existing `Void = ^UInt32` alias should be migrated towards `Pointer` for opaque memory and resource contexts. Existing users of `Void^` must first be reviewed individually and changed to explicitly typed dereferences wherever they rely on a 32-bit value. Callback signatures, C exports and the FPC runtime must migrate together.

### Allocation and pointer arithmetic

The allocator's public interface should use native memory sizes and actual pointers. All callers, including the FPC compiler allocation helpers, use the same contract.

```pascal
function kalloc(size : SizeUInt) : Pointer;
procedure kfree(area : Pointer);
procedure memset(location : Pointer; value : uint8; size : SizeUInt);
procedure memcpy(source, dest : Pointer; size : SizeUInt);
```

The existing source-first `memcpy` convention is retained to preserve caller semantics. Pointer arithmetic uses typed pointer indexing or `PtrUInt` for byte offsets where necessary. Array strides derive from `SizeOf` the actual element type. Size multiplication and addition must be validated before allocation or address calculation, including large allocations that exceed the 32-bit range. Integer narrowing at device and protocol boundaries requires explicit range checks. Memory alignment must accommodate the target's ABI and the requesting object's requirements.

The portable heap manages allocation regions obtained from the public memory interface. A heap region may remain 4 MiB as an allocator policy, independently of the MMU page size. Its bitmap, allocation headers, large allocation metadata and region lookup must support full-width addresses and checked sizes. The architecture supplies mapping, unmapping, protection, page geometry, physical frame allocation and virtual-to-physical translation. Physical and DMA addresses need separate semantics because device visibility, cache coherency and addressability constraints may differ from CPU virtual memory. Drivers must use a DMA mapping interface that returns validated bus addresses and handles cache maintenance when required.

### Fixed-width data and ABI compatibility

On-disk structures, hardware registers, network headers, CBOR registry values and WASM32 linear-memory offsets must retain their specified widths and byte order. VFS handles and process IDs can remain explicitly sized numeric identifiers. Native pointers, record padding, enumerations and procedure references must never be serialized by copying a native in-memory record into a portable format. Layout-sensitive interfaces require explicit field widths, alignment, offset assertions and byte-order handling. Packed data must be decoded in a way that works with the target's alignment rules.

The syscall contract should use stable numeric operation IDs and fixed-width statuses. Native pointers and lengths can use the target's native width in register arguments. Versioned argument records should explicitly define fields and layout for each supported ABI, with a distinct compatibility decoder if a 32-bit application is eventually supported on a 64-bit kernel. Kernel pointers remain internal, and user mode receives opaque handles. Syscall handlers validate access, pointer ranges, lengths and arithmetic before touching user memory, and ensure that buffers retained for asynchronous operations remain valid until completion.

## Processes, faults and system calls

The process manager owns lifecycle policy, process identity, scheduling, resource tracking, fault disposition and stack limits. The architecture owns CPU register state, privilege transitions, context switching, exception decoding, page tables and interrupt handling. `TProcessContext` should retain portable fields and an opaque architecture-owned execution context. CPU register layout, saved stack pointer format and initial return frames belong to that private context. The public `arch.process` API creates, activates and releases it. Separate application and kernel stacks are required for user-mode execution.

Each architecture translates hardware exception frames into a common fault description containing the process identity, origin privilege, fault category, access type, fault address, instruction address and recovery context. Raw CPU-specific details remain available to the diagnostic layer, alongside interrupt nesting and kernel critical-region information. Application faults with a known repair can resume execution. A safe, unrecoverable process fault transitions the process to the existing `psError` state and schedules another process before freeing resources. Kernel, nested and unclassified faults require conservative escalation. A separate emergency fault stack or equivalent architecture facility makes recovery possible even when the interrupted stack is exhausted.

Dynamic stack management reserves a contiguous virtual address range and initially maps a small portion of it, with a guard region below the usable stack. Valid growth faults map additional pages without relocating the stack. The architecture validates the fault and provides the mappings. Process policy controls the upper limit, explicit growth requests and failure disposition. Fault handling must remain safe when allocation or mapping fails. The process VFS can expose stack allocation, usage and limits after the backing mechanisms are available.

| Target | User/kernel execution | System-call entry and return |
| --- | --- | --- |
| x86 | Ring 3 / Ring 0 | `INT`/`IRET` initially, then `SYSENTER`/`SYSEXIT` where supported |
| x86-64 | Ring 3 / Ring 0 | `SYSCALL`/`SYSRET`, with validated exception-return fallback |
| ARM64 | EL0 / EL1 | `SVC`/`ERET` |
| ARM32 (optional) | User / privileged mode | `SVC` and architecture-specific exception return |

The syscall dispatcher, VFS operations and other kernel service implementations are shared. Each architecture uses its own register ABI and entry stub to normalize arguments for the shared dispatcher. A fast call that completes immediately returns without scheduling another process. Blocking calls participate in the existing scheduler. This keeps platform-specific entry mechanisms confined to the architecture while preserving common application-facing APIs. [Intel system programming manual](https://cdrdv2-public.intel.com/843836/325384-sdm-vol-3abcd-dec-24.pdf), [Arm instruction set architecture](https://developer.arm.com/-/media/Arm%20Developer%20Community/PDF/Learn%20the%20Architecture/Armv8-A%20Instruction%20Set%20Architecture.pdf?revision=ebf53406-04fd-4c67-a485-1b329febfb3e), [Arm exception model](https://developer.arm.com/-/media/Arm%20Developer%20Community/PDF/Learn%20the%20Architecture/Exception%20model.pdf?revision=a62f2bf2-b08a-4a4f-8cbe-38c67ddf4434).

## Build and dependency enforcement

The current build already selects exactly one `src/arch/<target>` tree and isolates objects under `build/<arch>/<profile>`. Extend source mirroring and the input inventory to include `src/arch/public` and add its include search path. Preserve per-target compiler, assembler, C compiler, linker, runtime library and boot-image recipes. The common interface includes must be tracked as compiler inputs so an API change invalidates affected builds.

The dependency check must operate on the selected source graph, including generated boot units. It should reject duplicate unit names within a target, private imports from outside the architecture, target-specific implementation types in shared interfaces, and missing public implementations. Duplicate public names across different targets are intentional. The existing source tree already contains two copies of `core.strings.helpers`, so the duplicate-name check requires resolving that existing ambiguity before enforcement. The Moderne boot-unit generator must parse the shared includes and the selected target only. Documentation must preserve target-qualified paths for the corresponding architecture unit pages.

The boot protocol and assembly entry point remain target-specific. A shared boot-information record should describe memory regions, framebuffer and platform information to Core. BIOS, Multiboot, UEFI and device-tree handling remain at the platform boundary. The supported hardware matrix must be established for each additional target, allowing x86-specific devices to be omitted from other builds through target/platform selection. The existing [target architecture build guide](../toolchain/architectures.md) provides the starting point for target toolchains.

## Proposed migration milestones

| Milestone | Scope | User acceptance criteria |
| --- | --- | --- |
| 1. API boundaries | Agree public interfaces, type conventions and private dependency rule, then reorganize x86 units and boot registration. | Existing x86 builds and boots with portable interfaces and no external private imports. |
| 2. Native-width foundation | Migrate allocation, memory operations, pointer collections, runtime and shared address fields. Keep wire formats fixed. | Existing allocator and data structure suites pass, including checked arithmetic and alignment. |
| 3. Platform primitives | Move interrupt control, time, CPU access, address translation, I/O access, MMIO and memory barriers behind target APIs. | Existing driver tests pass using the x86 backend. |
| 4. Process architecture | Add opaque CPU context, fault attribution, emergency exception handling, protected stack mappings and dynamic stack growth. | User verifies process recovery, exhaustion handling, cleanup and transparent stack growth. |
| 5. User-mode foundation | Introduce isolated address spaces, kernel/user stack separation, privilege-aware scheduling and versioned syscall dispatch. | User verifies a minimal native user-mode executable and isolation faults. |
| 6. x86-64 bring-up | Add a separate 64-bit `system.pas`, page tables, context switching, entry stubs, C ABI and build recipe. | Compile and boot a minimal x86-64 target, then enable portable subsystems incrementally. |
| 7. ARM64 bring-up | Add ARM64 runtime, exception vectors, MMU, timer, interrupt controller and platform boot discovery. | Compile and boot a minimal ARM64 target, then enable supported hardware and common services. |
| 8. Application migration | Migrate native applications and VFS clients to the syscall-backed public interfaces, retaining a supported transition path for existing kernel-hosted executables. | User verifies Ash, Terminal, WASM and the supported native applications across targets. |

The milestones are proposed for agreement before implementation, including whether architecture restructuring precedes the current process-recovery branch work or is merged as an independent prerequisite branch. All new code must remain compatible with the bare-metal Free Pascal 3.2.2 toolchain and the existing test harness. No new compiler directives, runtime libraries or architecture changes are introduced by this document.
