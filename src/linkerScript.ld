ENTRY(_start)
OUTPUT_FORMAT(binary)
SECTIONS
{
    . = 0x10000;
    .text : ALIGN(4096)
    {
        KEEP(*(.text.entry))
        *(.text .text.*)
    }

    .rodata : ALIGN(4096)
    {
        *(.rodata .rodata.*)
    }

    .data : ALIGN(4096)
    {
        *(.data .data.*)
    }

    .bss : ALIGN(4096)
    {
        *(COMMON)
        *(.bss .bss.*)
    }

    /* End marker; the bootloader no longer needs it, but it is harmless. */
    .kernel_end ALIGN(512) :
    {
        LONG(0xDEADBEEF)
        . = ALIGN(512);
    }

    /DISCARD/ :
    {
        *(.eh_frame*) *(.comment) *(.note*)
    }
}
