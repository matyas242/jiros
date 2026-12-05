; JirOS BIOS bootloader
;
; Stage 1 (this sector, the MBR) loads stage 2 and the kernel with BIOS INT 13h.
; Stage 2 enables A20, checks for a 64-bit CPU, picks a VESA graphics mode,
; builds page tables, switches to long mode and jumps to the kernel.
;
; Disk layout (512-byte sectors):
;   LBA 0                      stage 1 (MBR, with a partition table)
;   LBA 1 .. STAGE2_SECTORS    stage 2
;   LBA KERNEL_LBA ..          kernel.bin
;
; Memory layout:
;   0x1000 - 0x6FFF   page tables (PML4, PDPT, 4 page directories)
;   0x7C00            stage 1, real-mode stack grows down from here
;   0x7E00            stage 2
;   0x9000            VBE mode info block
;   0x9200            vbe_mode_info_t handed to the kernel (see kernel.c)
;   0x9400            kernel sector count (uint64) handed to the kernel
;   0x9600            VBE controller info block
;   0x10000           kernel
;   0x80000           top of the kernel stack

%ifndef KERNEL_SECTORS
  %error "KERNEL_SECTORS is not defined: build with make, which passes it"
%endif
%ifndef IMAGE_SECTORS
  %define IMAGE_SECTORS 2048           ; BIOS part of the image: 1 MiB
%endif
; Partition 1. The default covers the BIOS part of the image. `make all` makes
; it the UEFI system partition (type 0xEF) that follows the BIOS part instead.
%ifndef PART_TYPE
  %define PART_TYPE 0x7F
  %define PART_LBA 1
  %define PART_SECTORS (IMAGE_SECTORS - 1)
%endif

STAGE2_SECTORS  equ 4
STAGE2_ADDR     equ 0x7E00
KERNEL_LBA      equ 1 + STAGE2_SECTORS
KERNEL_SEG      equ 0x1000             ; 0x1000:0000 = 0x10000
KERNEL_ADDR     equ 0x10000
KERNEL_STACK    equ 0x80000

%if STAGE2_ADDR + STAGE2_SECTORS * 512 > 0x9000
  %error "stage 2 would overlap the VBE buffers at 0x9000"
%endif
%if KERNEL_SECTORS > (KERNEL_STACK - KERNEL_ADDR - 0x4000) / 512
  %error "kernel is too big: it would overlap the kernel stack"
%endif
%if KERNEL_LBA + KERNEL_SECTORS > IMAGE_SECTORS
  %error "kernel does not fit in the disk image"
%endif

VBE_MODE_INFO   equ 0x9000
VBE_STRUCT      equ 0x9200
OS_SECTOR_NUM   equ 0x9400
VBE_CTRL_INFO   equ 0x9600

PML4_ADDR       equ 0x1000
PDPT_ADDR       equ 0x2000
PD_ADDR         equ 0x3000             ; 4 page directories: 0x3000 - 0x6FFF

CODE32_SEL      equ 0x08
DATA_SEL        equ 0x10
CODE64_SEL      equ 0x18

[BITS 16]
[ORG 0x7C00]

; ---------------------------------------------------------------------------
; Stage 1
; ---------------------------------------------------------------------------
stage1:
    jmp short stage1_start
    nop
    ; Space for a BIOS parameter block. Some BIOSes write disk geometry into
    ; these bytes when they boot a USB stick, so no code may live here.
    times 0x5A - ($ - $$) db 0

stage1_start:
    cli
    jmp 0x0000:.cs_ok                  ; some BIOSes jump here as 07C0:0000
.cs_ok:
    xor ax, ax
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov sp, 0x7C00
    cld
    sti

    mov [boot_drive], dl               ; the BIOS tells us which drive we booted from

    ; Prefer LBA reads (INT 13h extensions), which every USB/HDD BIOS has.
    mov ah, 0x41
    mov bx, 0x55AA
    int 0x13
    jc .use_chs
    cmp bx, 0xAA55
    jne .use_chs
    test cl, 1
    jz .use_chs
    mov byte [use_lba], 1
    jmp .load

.use_chs:
    ; No extensions: ask for the drive geometry and translate LBA to CHS.
    mov ah, 0x08
    mov dl, [boot_drive]
    xor di, di                         ; ES:DI = 0 works around buggy BIOSes
    int 0x13
    jc disk_error
    and cx, 0x3F
    mov [sectors_per_track], cx
    movzx dx, dh
    inc dx
    mov [heads], dx

.load:
    mov eax, 1                         ; stage 2 -> 0x07E0:0000
    mov cx, STAGE2_SECTORS
    mov bx, STAGE2_ADDR >> 4
    call read_sectors

    mov eax, KERNEL_LBA                ; kernel -> 0x1000:0000
    mov cx, KERNEL_SECTORS
    mov bx, KERNEL_SEG
    call read_sectors

    xor ax, ax
    mov es, ax
    jmp stage2

; Read CX sectors starting at LBA EAX into BX:0000, one sector per BIOS call
; (no track or 64 KiB boundary problems), retrying each sector 3 times.
read_sectors:
.next_sector:
    mov di, 3
.try:
    pushad
    cmp byte [use_lba], 1
    jne .chs_read
    mov word [dap.count], 1
    mov [dap.segment], bx
    mov [dap.lba], eax
    mov si, dap
    mov ah, 0x42
    mov dl, [boot_drive]
    int 0x13
    jmp .tried
.chs_read:
    xor edx, edx
    movzx ecx, word [sectors_per_track]
    div ecx                            ; EAX = LBA / SPT, EDX = LBA % SPT
    inc dx
    mov cl, dl                         ; sector number (1-based)
    xor edx, edx
    movzx esi, word [heads]
    div esi                            ; EAX = cylinder, EDX = head
    mov dh, dl
    mov ch, al                         ; cylinder bits 0-7
    shl ah, 6
    or cl, ah                          ; cylinder bits 8-9
    mov es, bx
    xor bx, bx
    mov ax, 0x0201
    mov dl, [boot_drive]
    int 0x13
.tried:
    popad                              ; keeps CF from the read
    jnc .sector_ok
    pusha
    xor ax, ax                         ; reset the drive, then retry
    mov dl, [boot_drive]
    int 0x13
    popa
    dec di
    jnz .try
    jmp disk_error
.sector_ok:
    inc eax
    add bx, 512 >> 4
    loop .next_sector
    ret

disk_error:
    mov si, msg_disk
; Print the zero-terminated string at SI and stop.
fatal:
    call print
.halt:
    cli
    hlt
    jmp .halt

; Print the zero-terminated string at SI with the BIOS.
print:
    pusha
.char:
    lodsb
    test al, al
    jz .done
    mov ah, 0x0E
    mov bx, 0x0007
    int 0x10
    jmp .char
.done:
    popa
    ret

dap:                                   ; INT 13h extensions disk address packet
    db 0x10, 0
.count:   dw 1
.offset:  dw 0
.segment: dw 0
.lba:     dd 0, 0

boot_drive        db 0x80
use_lba           db 0
sectors_per_track dw 63
heads             dw 16
msg_disk          db "JirOS: disk read error", 0

    times 0x1B8 - ($ - $$) db 0
    dd 0x4F72694A                      ; disk signature ("JirO")
    dw 0
    ; Partition 1, marked active. Many BIOSes only boot a USB stick that
    ; has a valid partition table with an active entry.
    db 0x80                            ; active (bootable)
    db (PART_LBA / 63) % 255           ; CHS start (255 heads, 63 sectors)
    db (PART_LBA % 63) + 1 + (((PART_LBA / (63 * 255)) >> 2) & 0xC0)
    db (PART_LBA / (63 * 255)) & 0xFF
    db PART_TYPE
    db 0xFE, 0xFF, 0xFF                ; CHS end: use LBA
    dd PART_LBA                        ; first LBA
    dd PART_SECTORS                    ; sector count
    times 3 * 16 db 0                  ; partitions 2-4 unused
    dw 0xAA55

; ---------------------------------------------------------------------------
; Stage 2 (loaded at 0x7E00)
; ---------------------------------------------------------------------------
stage2:
    mov si, msg_loading
    call print

    call enable_a20
    call check_long_mode

    mov dword [OS_SECTOR_NUM], KERNEL_SECTORS
    mov dword [OS_SECTOR_NUM + 4], 0

    call setup_vbe                     ; after this, BIOS text output is gone
    jmp enter_long_mode

; --- A20 -------------------------------------------------------------------
enable_a20:
    call a20_enabled
    jnz .done
    mov ax, 0x2401                     ; 1. ask the BIOS
    int 0x15
    call a20_enabled
    jnz .done
    in al, 0x92                        ; 2. "fast A20" port
    or al, 2
    and al, 0xFE                       ; never set bit 0: it resets the PC
    out 0x92, al
    call a20_enabled
    jnz .done
    call kbc_wait                      ; 3. keyboard controller
    mov al, 0xD1
    out 0x64, al
    call kbc_wait
    mov al, 0xDF
    out 0x60, al
    call kbc_wait
    call a20_enabled
    jnz .done
    mov si, msg_a20
    jmp fatal
.done:
    ret

; ZF = 0 if A20 is on (0x000500 and 0x100500 are different bytes).
a20_enabled:
    push ds
    push es
    push si
    push di
    xor ax, ax
    mov ds, ax
    mov si, 0x0500
    not ax
    mov es, ax
    mov di, 0x0510
    mov al, [ds:si]
    push ax
    mov al, [es:di]
    push ax
    mov byte [ds:si], 0x00
    mov byte [es:di], 0xFF
    cmp byte [ds:si], 0xFF             ; ZF = 1: the write wrapped around
    pop ax
    mov [es:di], al
    pop ax
    mov [ds:si], al
    pop di
    pop si
    pop es
    pop ds
    ret

kbc_wait:
    mov cx, 0xFFFF
.wait:
    in al, 0x64
    test al, 2
    loopnz .wait
    ret

; --- CPU check -------------------------------------------------------------
check_long_mode:
    pushfd                             ; CPUID available? (EFLAGS.ID flips)
    pop eax
    mov ecx, eax
    xor eax, 1 << 21
    push eax
    popfd
    pushfd
    pop eax
    push ecx
    popfd
    xor eax, ecx
    jz .no
    mov eax, 0x80000000
    cpuid
    cmp eax, 0x80000001
    jb .no
    mov eax, 0x80000001
    cpuid
    test edx, 1 << 29                  ; long mode
    jz .no
    ret
.no:
    mov si, msg_no64
    jmp fatal

; --- Graphics --------------------------------------------------------------
; Walk the card's own mode list and pick a linear-framebuffer mode with
; 24 or 32 bits per pixel: 1280x1024 if it exists, otherwise the largest
; mode up to 1920x1200. Fixed mode numbers like 0x11B are not portable.
setup_vbe:
    mov dword [VBE_CTRL_INFO], 'VBE2'
    mov ax, 0x4F00
    mov di, VBE_CTRL_INFO
    int 0x10
    cmp ax, 0x004F
    jne .fail

    lfs si, [VBE_CTRL_INFO + 0x0E]     ; far pointer to the mode list
    mov word [best_mode], 0xFFFF
    mov dword [best_score], 0
.next_mode:
    mov cx, [fs:si]
    add si, 2
    cmp cx, 0xFFFF
    je .chosen
    mov [cur_mode], cx
    push fs
    push si
    mov ax, 0x4F01
    mov di, VBE_MODE_INFO
    int 0x10
    pop si
    pop fs
    cmp ax, 0x004F
    jne .next_mode
    mov ax, [VBE_MODE_INFO + 0x00]     ; attributes: supported, graphics, LFB
    and ax, 0x0091
    cmp ax, 0x0091
    jne .next_mode
    cmp byte [VBE_MODE_INFO + 0x1B], 6 ; memory model: direct color
    jne .next_mode
    mov al, [VBE_MODE_INFO + 0x19]     ; bits per pixel
    cmp al, 32
    je .bpp_ok
    cmp al, 24
    jne .next_mode
.bpp_ok:
    movzx eax, word [VBE_MODE_INFO + 0x12]   ; width
    movzx edx, word [VBE_MODE_INFO + 0x14]   ; height
    cmp eax, 1920
    ja .next_mode
    cmp edx, 1200
    ja .next_mode
    cmp eax, 1280
    jne .not_exact
    cmp edx, 1024
    jne .not_exact
    mov eax, 0x40000000                ; exact match beats everything
    jmp .score
.not_exact:
    imul eax, edx                      ; otherwise: bigger is better
.score:
    movzx edx, byte [VBE_MODE_INFO + 0x19]
    add eax, edx                       ; tie-break: prefer 32 bpp
    cmp eax, [best_score]
    jbe .next_mode
    mov [best_score], eax
    mov ax, [cur_mode]
    mov [best_mode], ax
    jmp .next_mode

.chosen:
    mov cx, [best_mode]
    cmp cx, 0xFFFF
    je .fail
    mov ax, 0x4F01                     ; reload the chosen mode's info
    mov di, VBE_MODE_INFO
    int 0x10
    cmp ax, 0x004F
    jne .fail
    mov bx, [best_mode]
    or bx, 0x4000                      ; use the linear framebuffer
    mov ax, 0x4F02
    int 0x10
    cmp ax, 0x004F
    jne .fail

    ; Hand the mode to the kernel (layout of vbe_mode_info_t in kernel.c).
    mov eax, [VBE_MODE_INFO + 0x28]
    mov [VBE_STRUCT + 0], eax          ; framebuffer address
    mov ax, [VBE_MODE_INFO + 0x10]     ; bytes per scan line
    cmp word [VBE_CTRL_INFO + 0x04], 0x0300
    jb .pitch_ok
    cmp word [VBE_MODE_INFO + 0x32], 0
    je .pitch_ok
    mov ax, [VBE_MODE_INFO + 0x32]     ; VBE 3: linear-mode bytes per scan line
.pitch_ok:
    mov [VBE_STRUCT + 4], ax
    mov ax, [VBE_MODE_INFO + 0x12]
    mov [VBE_STRUCT + 6], ax           ; width
    mov ax, [VBE_MODE_INFO + 0x14]
    mov [VBE_STRUCT + 8], ax           ; height
    mov al, [VBE_MODE_INFO + 0x19]
    mov [VBE_STRUCT + 10], al          ; bits per pixel
    mov dword [VBE_STRUCT + 11], 0     ; framebuffer address bits 32-63
    ret
.fail:
    mov si, msg_vbe
    jmp fatal

; --- Long mode -------------------------------------------------------------
enter_long_mode:
    cli

    ; Identity-map the first 4 GiB with 2 MiB pages (every x86-64 CPU has
    ; them; 1 GiB pages do not exist on older CPUs). The framebuffer lives
    ; below 4 GiB, so it is covered too.
    xor ax, ax
    mov es, ax
    mov di, PML4_ADDR
    mov cx, (PD_ADDR + 4 * 0x1000 - PML4_ADDR) / 4
    xor eax, eax
    rep stosd

    mov dword [PML4_ADDR], PDPT_ADDR | 3
    mov dword [PDPT_ADDR + 0],  (PD_ADDR + 0x0000) | 3
    mov dword [PDPT_ADDR + 8],  (PD_ADDR + 0x1000) | 3
    mov dword [PDPT_ADDR + 16], (PD_ADDR + 0x2000) | 3
    mov dword [PDPT_ADDR + 24], (PD_ADDR + 0x3000) | 3

    mov di, PD_ADDR
    mov eax, 0x83                      ; present | writable | 2 MiB page
    mov cx, 4 * 512
.fill_pd:
    mov [di], eax
    add eax, 0x200000
    add di, 8
    loop .fill_pd

    lgdt [gdt_ptr]
    mov eax, cr0
    or eax, 1                          ; protected mode
    mov cr0, eax
    jmp CODE32_SEL:protected_mode

[BITS 32]
protected_mode:
    mov ax, DATA_SEL
    mov ds, ax
    mov es, ax
    mov fs, ax
    mov gs, ax
    mov ss, ax
    mov esp, 0x7C00

    mov eax, cr4
    or eax, 1 << 5                     ; PAE
    mov cr4, eax
    mov eax, PML4_ADDR
    mov cr3, eax
    mov ecx, 0xC0000080                ; EFER
    rdmsr
    or eax, 1 << 8                     ; long mode enable
    wrmsr
    mov eax, cr0
    or eax, 1 << 31                    ; paging on -> long mode active
    mov cr0, eax
    jmp CODE64_SEL:long_mode

[BITS 64]
long_mode:
    mov ax, DATA_SEL
    mov ds, ax
    mov es, ax
    mov fs, ax
    mov gs, ax
    mov ss, ax
    mov rsp, KERNEL_STACK

    ; Enable SSE: the C compiler emits SSE instructions.
    mov rax, cr0
    and ax, ~(1 << 2)                  ; clear EM
    or ax, 1 << 1                      ; set MP
    mov cr0, rax
    mov rax, cr4
    or ax, (1 << 9) | (1 << 10)        ; OSFXSR | OSXMMEXCPT
    mov cr4, rax

    mov rax, KERNEL_ADDR
    jmp rax

; --- Data ------------------------------------------------------------------
align 8
gdt:
    dq 0
    dq 0x00CF9A000000FFFF              ; 0x08: 32-bit code
    dq 0x00CF92000000FFFF              ; 0x10: data
    dq 0x00AF9A000000FFFF              ; 0x18: 64-bit code
gdt_end:
gdt_ptr:
    dw gdt_end - gdt - 1
    dd gdt

cur_mode    dw 0
best_mode   dw 0xFFFF
best_score  dd 0

msg_loading db "Loading JirOS...", 13, 10, 0
msg_a20     db "JirOS: could not enable A20", 0
msg_no64    db "JirOS: this CPU is not 64-bit", 0
msg_vbe     db "JirOS: no usable VESA graphics mode", 0

%if ($ - stage2) > STAGE2_SECTORS * 512
  %error "stage 2 is bigger than STAGE2_SECTORS"
%endif
    times 512 + STAGE2_SECTORS * 512 - ($ - $$) db 0
