/* =============================================================================
 * APEX-MAGIA-SNAX Linker Script (CV32E40X Bare-Metal Firmware)
 *   - L2 IMEM : 0x8000_0000 (64 KiB) -> .text, .rodata
 *   - Core RAM: 0x2000_0000 (32 KiB) -> .data, .bss, stack
 *   - L1 TCDM : 0x0000_0000 (1 MiB)  -> Tensor Buffers (managed by HAL)
 *   - MMIO    : 0x0010_0000          -> GEMM / SSR / LUT / xDMA / Mailbox
 * ============================================================================= */
OUTPUT_ARCH("riscv")
ENTRY(_start)

MEMORY {
    IMEM (rx)  : ORIGIN = 0x80000000, LENGTH = 64K
    DMEM (rwx) : ORIGIN = 0x20000000, LENGTH = 32K
}

SECTIONS {
    .text : {
        KEEP(*(.text.start))
        *(.text .text.*)
        *(.rodata .rodata.*)
        . = ALIGN(4);
    } > IMEM

    .data : {
        _data_start = .;
        *(.data .data.*)
        *(.sdata .sdata.*)
        . = ALIGN(4);
        _data_end = .;
    } > DMEM AT > IMEM

    .bss (NOLOAD) : {
        _bss_start = .;
        *(.bss .bss.*)
        *(.sbss .sbss.*)
        *(COMMON)
        . = ALIGN(4);
        _bss_end = .;
    } > DMEM

    _stack_top = ORIGIN(DMEM) + LENGTH(DMEM);
}
