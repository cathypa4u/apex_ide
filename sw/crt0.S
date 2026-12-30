/* =============================================================================
 * APEX-MAGIA-SNAX Bare-Metal RISC-V Startup (CV32E40X, RV32IMC)
 *   - Sets SP to top of 32 KiB Core Data SRAM (0x2000_8000)
 *   - Zeroes .bss section
 *   - Calls main(), writes return value to Mailbox FW_DONE (0x0010_3004), halts
 * ============================================================================= */
    .section .text.start, "ax"
    .global _start
    .type   _start, @function

_start:
    /* Initialize Stack Pointer */
    la   sp, _stack_top

    /* Zero .bss */
    la   t0, _bss_start
    la   t1, _bss_end
1:
    bgeu t0, t1, 2f
    sw   zero, 0(t0)
    addi t0, t0, 4
    j    1b
2:
    /* Call C main() */
    call main

    /* Signal Co-Sim completion via Mailbox FW_DONE (0x0010_3004) */
    li   t0, 0x00103000
    sw   a0, 4(t0)
    /* Signal GVSoC HTIF clean exit(0) via 0x0010_3024 (odd value = 1) */
    li   a1, 1
    sw   a1, 0x24(t0)

_halt:
    j    _halt

    .size _start, . - _start
