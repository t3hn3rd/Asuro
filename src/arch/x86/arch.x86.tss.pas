unit arch.x86.tss;

interface

const
    PRIMARY_TSS_GATE = 5;
    PAGE_FAULT_TSS_GATE = 6;
    DOUBLE_FAULT_TSS_GATE = 7;
    PRIMARY_TSS_SELECTOR = PRIMARY_TSS_GATE * 8;
    PAGE_FAULT_TSS_SELECTOR = PAGE_FAULT_TSS_GATE * 8;
    DOUBLE_FAULT_TSS_SELECTOR = DOUBLE_FAULT_TSS_GATE * 8;

type
    PTSS32 = ^TTSS32;
    TTSS32 = packed record
        PreviousTask : uint32;
        ESP0         : uint32;
        SS0          : uint32;
        ESP1         : uint32;
        SS1          : uint32;
        ESP2         : uint32;
        SS2          : uint32;
        CR3          : uint32;
        EIP          : uint32;
        EFLAGS       : uint32;
        EAX          : uint32;
        ECX          : uint32;
        EDX          : uint32;
        EBX          : uint32;
        ESP          : uint32;
        EBP          : uint32;
        ESI          : uint32;
        EDI          : uint32;
        ES           : uint32;
        CS           : uint32;
        SS           : uint32;
        DS           : uint32;
        FS           : uint32;
        GS           : uint32;
        LDT          : uint32;
        Trap         : uint16;
        IOMapBase    : uint16;
    end;

var
    PrimaryTSS : TTSS32;

procedure init_primary;
procedure init_exception_task(var state : TTSS32; gate : uint32; entry, stackTop : uint32);
function current_task_selector : uint16;

implementation

uses
    arch.x86.gdt,
    core.util;

function current_directory : uint32;
var
    directory : uint32;

begin
    asm
        mov eax, cr3
        mov directory, eax
    end;
    current_directory := directory;
end;

procedure install_descriptor(var state : TTSS32; gate : uint32);
begin
    arch.x86.gdt.set_gate(gate, uint32(@state), SizeOf(TTSS32) - 1, $89, $00);
    arch.x86.gdt.reload;
end;

procedure init_primary;
begin
    memset(uint32(@PrimaryTSS), 0, SizeOf(TTSS32));
    { CR3 is a static TSS field: hardware loads it but does not save it
      when switching away from a task. }
    PrimaryTSS.CR3 := current_directory;
    PrimaryTSS.SS0 := $10;
    PrimaryTSS.IOMapBase := SizeOf(TTSS32);
    install_descriptor(PrimaryTSS, PRIMARY_TSS_GATE);
    asm
        mov ax, PRIMARY_TSS_SELECTOR
        ltr ax
    end;
end;

procedure init_exception_task(var state : TTSS32; gate : uint32; entry, stackTop : uint32);
begin
    memset(uint32(@state), 0, SizeOf(TTSS32));
    state.CR3 := current_directory;
    state.EIP := entry;
    state.EFLAGS := $2;
    state.ESP := stackTop;
    state.ESP0 := stackTop;
    state.SS0 := $10;
    state.CS := $08;
    state.SS := $10;
    state.DS := $10;
    state.ES := $10;
    state.FS := $10;
    state.GS := $10;
    state.IOMapBase := SizeOf(TTSS32);
    install_descriptor(state, gate);
end;

function current_task_selector : uint16;
var
    selector : uint16;

begin
    asm
        str ax
        mov selector, ax
    end;
    current_task_selector := selector;
end;

end.
