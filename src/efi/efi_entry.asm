; Part of the JirOS UEFI loader: the embedded kernel and the final jump.
; Assembled with: nasm -f win64 -DKERNEL_BIN="path/to/kernel.bin"

[BITS 64]
default rel

section .rdata
global kernel_blob
global kernel_blob_end
align 16
kernel_blob:
    incbin KERNEL_BIN
kernel_blob_end:

section .data
align 16
gdt:
    dq 0
    dq 0x00CF9A000000FFFF              ; 0x08: 32-bit code
    dq 0x00CF92000000FFFF              ; 0x10: data
    dq 0x00AF9A000000FFFF              ; 0x18: 64-bit code
gdt_end:
gdtr:
    dw gdt_end - gdt - 1
    dq 0                               ; filled in at run time (no relocation needed)

section .text
global jump_to_kernel

; void jump_to_kernel(page_table_root (RCX), kernel (RDX), kernel_size (R8), boot_info (R9))
; Called after ExitBootServices. Never returns.
jump_to_kernel:
    cli
    mov cr3, rcx                       ; our identity map (also maps this code)

    lea rax, [gdt]
    mov [gdtr + 2], rax
    lgdt [gdtr]
    lea rax, [.reload_cs]
    push qword 0x18
    push rax
    o64 retf
.reload_cs:
    mov ax, 0x10
    mov ds, ax
    mov es, ax
    mov fs, ax
    mov gs, ax
    mov ss, ax
    mov rsp, 0x80000

    mov rsi, r9                        ; boot info -> 0x9200 (16 bytes)
    mov rdi, 0x9200
    mov rcx, 16
    cld
    rep movsb
    mov rax, [r9 + 16]                 ; kernel sector count -> 0x9400
    mov rdi, 0x9400
    mov [rdi], rax

    mov rsi, rdx                       ; kernel -> 0x10000
    mov rdi, 0x10000
    mov rcx, r8
    rep movsb

    mov rax, 0x10000
    jmp rax
