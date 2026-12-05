[BITS 64]

global _start
extern kernel_main

section .text.entry                    ; linked first, so _start is at 0x10000

_start:
    mov rsp, 0x80000                   ; kernel stack, well away from loader data
    cld
    call kernel_main

.hang:
    cli
    hlt
    jmp .hang
