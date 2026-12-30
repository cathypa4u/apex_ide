// =============================================================================
// APEX-MAGIA SDK Compatibility Layer (v23 — Zone A: 90~100% SW Reusable)
// -----------------------------------------------------------------------------
// Provides MAGIA-SDK compatible APIs for FractalSync barriers, Event-Unit
// 0-Trap WFE synchronization (4-bit independent IRQ [19:16]), and Tile ID.
// =============================================================================
#ifndef APEX_MAGIA_SDK_COMPAT_H
#define APEX_MAGIA_SDK_COMPAT_H

#include <stdint.h>

#ifndef APEX_MBOX_REG32
#define APEX_MBOX_REG32(off) (*(volatile uint32_t *)(0x00103000U + (off)))
#endif

// 4-Bit Independent Event-Unit Fast Local IRQ Mask Bits (CV32E40X mie[19:16])
#define MAGIA_EU_IRQ_GEMM      (1U << 16)
#define MAGIA_EU_IRQ_XDMA      (1U << 17)
#define MAGIA_EU_IRQ_APEX_VPU  (1U << 18) // Mode-B: CV32-controlled APEX-VPU
#define MAGIA_EU_IRQ_RVV_CC  (1U << 19) // Mode-A: Snitch-controlled RVV-CC
#define MAGIA_EU_IRQ_VPU       MAGIA_EU_IRQ_APEX_VPU
#define MAGIA_EU_IRQ_ALL       (MAGIA_EU_IRQ_GEMM | MAGIA_EU_IRQ_XDMA | MAGIA_EU_IRQ_APEX_VPU | MAGIA_EU_IRQ_RVV_CC)

static inline __attribute__((always_inline)) void magia_eu_evt_mask_set(uint32_t mask) {
#if defined(__riscv)
    __asm__ volatile ("csrs mie, %0" :: "r"(mask));
#else
    (void)mask;
#endif
}

static inline __attribute__((always_inline)) void magia_eu_wfe_wait_mask(uint32_t busy_mask) {
    while ((APEX_MBOX_REG32(0x08U) & busy_mask) != 0U) {
#if defined(__riscv)
        __asm__ volatile ("wfi");
#endif
    }
}

static inline __attribute__((always_inline)) void magia_eu_wfe_wait(void) {
    while (APEX_MBOX_REG32(0x08U) != 0U) {
#if defined(__riscv)
        __asm__ volatile ("wfi");
#endif
    }
}

static inline __attribute__((always_inline)) void magia_fsync_barrier(uint32_t sync_id) {
    magia_eu_wfe_wait();
    (void)sync_id; // Multi-tile mesh maps this to FractalSync MMIO @ 0x0010_3020
}

static inline __attribute__((always_inline)) uint32_t magia_get_cycle_count(void) {
    return APEX_MBOX_REG32(0x0CU);
}

static inline __attribute__((always_inline)) uint32_t magia_get_tile_id(void) {
#if defined(__riscv)
    uint32_t id = 0U;
    __asm__ volatile ("csrr %0, mhartid" : "=r"(id));
    return id;
#else
    return 0U;
#endif
}

#endif // APEX_MAGIA_SDK_COMPAT_H
