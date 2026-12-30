#ifndef APEX_KERNEL_API_H
#define APEX_KERNEL_API_H
// =============================================================================
// APEX-MAGIA-SNAX Stateless Descriptor-Based Kernel API (v15)
// -----------------------------------------------------------------------------
// Solves CSR config sensitivity & ordering fragility across complex kernels:
//   1. apex_tile_init()      : 1-call deterministic SOFT_RESET of GEMM, xDMA,
//                              Spatz SSR + 4-Bank Resident LUT init + GVSoC stub.
//   2. Stateless Descriptors : Every submit starts from *_CFG_INIT defaults and
//                              commits with PUSH_AND_RESET_SHADOW (0x20 = 0x4U),
//                              guaranteeing ZERO sticky-state leakage.
//   3. Multi-Cmd Queues      : Both GEMM & xDMA use 4-deep Shadow-FIFO queues
//                              (poll can_push bit, NOT busy -> fire-and-forget!).
// =============================================================================
#include <stdint.h>

// Bare-metal fallback for GCC implicit struct-init memcpy/memset (-nostdlib)
__attribute__((weak)) void *memcpy(void *dst, const void *src, __SIZE_TYPE__ n) {
    uint8_t *d = (uint8_t *)dst;
    const uint8_t *s = (const uint8_t *)src;
    while (n--) *d++ = *s++;
    return dst;
}
__attribute__((weak)) void *memset(void *dst, int c, __SIZE_TYPE__ n) {
    uint8_t *d = (uint8_t *)dst;
    while (n--) *d++ = (uint8_t)c;
    return dst;
}
#include "apex_snax_gemm_hal.h"
#include "apex_spatz_ssr_hal.h"

#define APEX_MBOX_REG32(off) (*(volatile uint32_t *)(0x00103000U + (off)))

// Deterministic hardware cycle counter (RTL Mailbox -> RISC-V mcycle fallback)
static inline uint32_t apex_cycles(void) {
    uint32_t c = APEX_MBOX_REG32(0x0CU);
    if (c != 0U) return c;
#if defined(__riscv)
    __asm__ volatile ("csrr %0, mcycle" : "=r"(c));
#endif
    return c;
}

// Independent Per-Engine Busy Masks (MBOX +0x08, v23)
#define APEX_BUSY_TILE_ANY   (1U << 0) // GEMM || xDMA || APEX-VPU
#define APEX_BUSY_RVV_CC   (1U << 1) // Mode-A: RVV-CC (Snitch RVV/Xssr)
#define APEX_BUSY_APEX_VPU   (1U << 2) // Mode-B: APEX-VPU (CV32 Deep-Pipe SSR)
#define APEX_BUSY_XDMA       (1U << 3) // APEX-xDMA (11-Fmt + AXI4 Mover)
#define APEX_BUSY_GEMM       (1U << 4) // APEX-GEMM (4.10 TOPS)

// Wait until all engines (GEMM, xDMA, APEX-VPU, RVV-CC) are idle
static inline __attribute__((always_inline)) void apex_tile_sync(void) {
    while (APEX_MBOX_REG32(0x08U) != 0U) {}
}

// Independent Mode-A (RVV-CC) Sync (does NOT block on APEX-VPU/GEMM/xDMA)
static inline __attribute__((always_inline)) void apex_rvv_cc_sync(void) {
    while ((APEX_MBOX_REG32(0x08U) & APEX_BUSY_RVV_CC) != 0U) {}
}

// Independent Mode-B (APEX-VPU) Sync (does NOT block on RVV-CC/GEMM/xDMA)
static inline __attribute__((always_inline)) void apex_vpu_sync(void) {
    while ((APEX_MBOX_REG32(0x08U) & APEX_BUSY_APEX_VPU) != 0U) {}
}

// Event-Unit WFE Sync: sleeps CV32E40X via `wfi` until IRQ[19:16] wakes it
// (0-trap wakeup because mstatus.MIE=0 & mie[19:16]=1; safe on both RTL & GVSoC)
static inline __attribute__((always_inline)) void apex_tile_sync_wfe(void) {
    while (APEX_MBOX_REG32(0x08U) != 0U) {
#if defined(__riscv)
        __asm__ volatile ("wfi");
#endif
    }
}

static inline __attribute__((always_inline)) void apex_rvv_cc_sync_wfe(void) {
    while ((APEX_MBOX_REG32(0x08U) & APEX_BUSY_RVV_CC) != 0U) {
#if defined(__riscv)
        __asm__ volatile ("wfi");
#endif
    }
}

static inline __attribute__((always_inline)) void apex_vpu_sync_wfe(void) {
    while ((APEX_MBOX_REG32(0x08U) & APEX_BUSY_APEX_VPU) != 0U) {
#if defined(__riscv)
        __asm__ volatile ("wfi");
#endif
    }
}

// RVV-CC Mode-A (Std RVV + 4-Bank LUT) Concurrent Doorbell (IPC to RVV-CC)
static inline __attribute__((always_inline)) void apex_rvv_cc_doorbell(
    uint16_t base_addr, uint8_t beats, uint8_t lut_op
) {
    APEX_MBOX_REG32(0x20U) =
        (((uint32_t)base_addr) << 16) |
        (((uint32_t)(lut_op & 3U)) << 8) |
        ((uint32_t)beats);
}

// Soft-reset all FUs to safe defaults & initialize 4-Bank Resident LUTs once
static inline __attribute__((always_inline)) void apex_tile_init(void) {
    // 1. Hardware SOFT_RESET on all 3 FUs (flushes FIFOs + resets shadow CSRs)
    APEX_GEMM_REG32(0x20U) = 0x2U;   // GEMM SOFT_RESET
    APEX_XDMA_REG32(0x20U) = 0x2U;   // xDMA SOFT_RESET
    APEX_SSR_REG32(0x40U)  = 0x8U;   // Spatz SSR SOFT_RESET

    // 2. Dual-platform init (no-op on RTL RO regs; clears 0x57575757 on GVSoC RAM stub)
    APEX_GEMM_REG32(0x24U) = 0x6U;          // can_push=1, idle=1
    APEX_GEMM_REG32(0x30U) = 0U;            // perf_active_cyc=0
    APEX_XDMA_REG32(0x24U) = (1U << 12);    // xDMA can_push=1, busy=0
    APEX_SSR_REG32(0x44U)  = (1U << 12) | 0x4U; // Spatz can_push=1, fence_done=1
#if defined(__riscv)
    // Enable 4-bit independent fast local IRQs [19:16] in mie (0-trap WFE wakeup)
    //   IRQ16=GEMM, IRQ17=xDMA, IRQ18=APEX-VPU(Mode-B), IRQ19=RVV-CC(Mode-A)
    __asm__ volatile ("csrs mie, %0" :: "r"(0xFU << 16));
#endif
    APEX_MBOX_REG32(0x08U) = 0U;            // tile_busy=0
    APEX_MBOX_REG32(0x0CU) = 0U;            // use mcycle fallback on GVSoC

    // 3. One-shot boot init of 4-Bank Resident LUTs (0 runtime reloads)
    apex_spatz_lut_init_all_4banks();
}

// -----------------------------------------------------------------------------
// 1. Stateless GEMM Descriptor (Zero Sticky-State Leakage)
// -----------------------------------------------------------------------------
typedef struct {
    uint32_t ptr_a;
    uint32_t ptr_b;          // Use APEX_PTR_BYPASS_XDMA_B for direct xDMA stream
    uint32_t ptr_c;          // Use APEX_PTR_BYPASS_SPATZ_C for direct Spatz stream
    uint32_t ptr_scale_a;
    uint32_t ptr_scale_b;
    uint16_t m, n, k;
    uint8_t  fmt_a, fmt_b;
    uint8_t  out_fmt;        // APEX_OUT_FP32 / BF16 / FP8
    uint8_t  loop_m, loop_n, loop_k;
    uint8_t  loop_order;     // APEX_GEMM_LOOP_OS / WS
    uint8_t  loop_batch;     // 1 = standard, >1 = 4D Batch-Stride (MHA)
    uint16_t bstride_a, bstride_b, bstride_c;
    uint8_t  reuse_a, reuse_b, reuse_factor;
    int8_t   zp_a, zp_b;
    uint8_t  soa_scale_en;
    uint8_t  c_preload_en;
    uint32_t c_bias;
} apex_gemm_cfg_t;

#define APEX_GEMM_CFG_INIT {          \
    .ptr_a        = 0U,               \
    .ptr_b        = 0U,               \
    .ptr_c        = 0U,               \
    .ptr_scale_a  = 0x000E0000U,      \
    .ptr_scale_b  = 0x000E4000U,      \
    .m            = 4U,               \
    .n            = 4U,               \
    .k            = 32U,              \
    .fmt_a        = APEX_FMT_MXFP8,   \
    .fmt_b        = APEX_FMT_MXFP4,   \
    .out_fmt      = APEX_OUT_FP32,    \
    .loop_m       = 1U,               \
    .loop_n       = 1U,               \
    .loop_k       = 1U,               \
    .loop_order   = APEX_GEMM_LOOP_OS,\
    .loop_batch   = 1U,               \
    .bstride_a    = 0U,               \
    .bstride_b    = 0U,               \
    .bstride_c    = 0U,               \
    .reuse_a      = 0U,               \
    .reuse_b      = 0U,               \
    .reuse_factor = APEX_REUSE_1X,    \
    .zp_a         = 0,                \
    .zp_b         = 0,                \
    .soa_scale_en = 1U,               \
    .c_preload_en = 0U,               \
    .c_bias       = 0U                \
}

static inline __attribute__((always_inline)) void apex_gemm_submit(const apex_gemm_cfg_t *c) {
    // Poll FIFO space (bit 1), NOT busy -> Fire-and-Forget queuing!
    while ((APEX_GEMM_REG32(0x24U) & 0x2U) == 0U) {}

    uint8_t byp_b = (c->ptr_b == APEX_PTR_BYPASS_XDMA_B)  ? 1U : 0U;
    uint8_t byp_c = (c->ptr_c == APEX_PTR_BYPASS_SPATZ_C) ? 1U : 0U;
    uint8_t tfold = (c->fmt_a == APEX_FMT_BF16)           ? 1U : 0U;

    APEX_GEMM_REG32(0x00U) = c->ptr_a;
    APEX_GEMM_REG32(0x04U) = byp_b ? 0U : c->ptr_b;
    APEX_GEMM_REG32(0x08U) = byp_c ? 0U : c->ptr_c;
    APEX_GEMM_REG32(0x0CU) = ((uint32_t)c->m << 16) | c->n;
    APEX_GEMM_REG32(0x10U) = ((uint32_t)c->k << 16) | ((uint32_t)(c->fmt_a & 7U) << 3) | (c->fmt_b & 7U);
    APEX_GEMM_REG32(0x1CU) =
        (((uint32_t)(c->loop_order & 1U)) << 24) |
        (((uint32_t)c->loop_m) << 16) |
        (((uint32_t)c->loop_n) << 8) |
        ((uint32_t)c->loop_k);
    APEX_GEMM_REG32(0x38U) = c->ptr_scale_a;
    APEX_GEMM_REG32(0x3CU) = c->ptr_scale_b;
    APEX_GEMM_REG32(0x4CU) = c->c_bias;
    APEX_GEMM_REG32(0x40U) =
        (((uint32_t)(c->c_preload_en & 1U)) << 19) |
        (((uint32_t)(c->out_fmt & 3U)) << 17) |
        (((uint32_t)(c->soa_scale_en & 1U)) << 16) |
        (((uint32_t)(uint8_t)c->zp_b) << 8) |
        ((uint32_t)(uint8_t)c->zp_a);
    APEX_GEMM_REG32(0x44U) = ((uint32_t)c->bstride_a << 16) | c->bstride_b;
    APEX_GEMM_REG32(0x48U) = ((uint32_t)c->bstride_c << 16) | c->loop_batch;
    APEX_GEMM_REG32(0x50U) =
        (((uint32_t)byp_c) << 6) |
        (((uint32_t)tfold) << 5) |
        (((uint32_t)(c->reuse_factor & 3U)) << 3) |
        (((uint32_t)(c->reuse_a & 1U)) << 2) |
        (((uint32_t)(c->reuse_b & 1U)) << 1) |
        ((uint32_t)byp_b);

    // Atomic PUSH_AND_RESET_SHADOW (bit 2): pushes to FIFO & resets shadow_q to safe defaults!
    APEX_GEMM_REG32(0x20U) = 0x4U;
}

// -----------------------------------------------------------------------------
// 2. Stateless xDMA Descriptor (4-Deep Shadow-FIFO, Zero Busy-Polling!)
// -----------------------------------------------------------------------------
typedef struct {
    uint32_t src_l2;
    uint32_t dst_l1;
    uint32_t dst_scale_l1;
    uint16_t beats;
    uint8_t  macro_mode;     // MACRO_MODE_BYPASS / 2D_TRANSPOSE / ...
    uint8_t  elem_w;         // MACRO_EW_4B / 8B / 16B
    uint8_t  dec_en;
    uint8_t  dec_fmt;
    uint8_t  split_scale;
    uint8_t  bypass_codec;
} apex_xdma_cfg_t;

#define APEX_XDMA_CFG_INIT {             \
    .src_l2       = 0x80000000U,         \
    .dst_l1       = 0U,                  \
    .dst_scale_l1 = 0x000E4000U,         \
    .beats        = 1U,                  \
    .macro_mode   = MACRO_MODE_BYPASS,   \
    .elem_w       = MACRO_EW_4B,         \
    .dec_en       = 1U,                  \
    .dec_fmt      = 0U,                  \
    .split_scale  = 1U,                  \
    .bypass_codec = 1U                   \
}

static inline __attribute__((always_inline)) void apex_xdma_submit(const apex_xdma_cfg_t *c) {
    // Poll xDMA FIFO space (bit 12), NOT busy -> True multi-command queuing!
    while ((APEX_XDMA_REG32(0x24U) & (1U << 12)) == 0U) {}

    APEX_XDMA_REG32(0x00U) = c->src_l2;
    APEX_XDMA_REG32(0x04U) = c->dst_l1;
    APEX_XDMA_REG32(0x08U) = c->beats;
    APEX_XDMA_REG32(0x0CU) = (APEX_XDMA_TCDM_BITS / 8U);
    APEX_XDMA_REG32(0x10U) = c->dst_scale_l1;
    APEX_XDMA_REG32(0x34U) =
        (((uint32_t)(c->bypass_codec & 1U)) << 16) |
        (127U << 8) |
        (c->beats & 0xFFU);
    APEX_XDMA_REG32(0x18U) =
        (((uint32_t)(c->split_scale & 1U)) << 10) |
        (((uint32_t)(c->dec_fmt & 0xFU)) << 6) |
        (((uint32_t)(c->dec_en & 1U)) << 5) |
        (((uint32_t)(c->elem_w & 7U)) << 2) |
        ((uint32_t)(c->macro_mode & 3U));

    // Atomic PUSH_AND_RESET_SHADOW (bit 2): pushes to 4-deep FIFO & resets shadow_q!
    APEX_XDMA_REG32(0x20U) = 0x4U;
}

// -----------------------------------------------------------------------------
// 3. Stateless Spatz-32 Fused Epilogue Descriptor
// -----------------------------------------------------------------------------
typedef struct {
    uint32_t src_addr;
    uint32_t dst_addr;
    uint16_t beats;
    uint8_t  fused_op;       // SPATZ_FUSED_RMSNORM / SOFTMAX / SWIGLU
    uint8_t  fmt;            // SPATZ_FMT_BF16 / FP16
    uint8_t  row_reuse;
    uint8_t  lut_bank;       // 0=SiLU, 1=GELU, 2=EXP2, 3=RSQRT
} apex_spatz_cfg_t;

#define APEX_SPATZ_CFG_INIT {            \
    .src_addr  = 0U,                     \
    .dst_addr  = 0U,                     \
    .beats     = 1U,                     \
    .fused_op  = SPATZ_FUSED_RMSNORM,    \
    .fmt       = SPATZ_FMT_BF16,         \
    .row_reuse = 0U,                     \
    .lut_bank  = 3U                      \
}

static inline __attribute__((always_inline)) void apex_spatz_submit(const apex_spatz_cfg_t *c) {
    // Poll Spatz 4-Deep FIFO space (bit 12), NOT busy -> Fire-and-Forget queuing!
    while ((APEX_SSR_REG32(0x44U) & (1U << 12)) == 0U) {}

    APEX_MBOX_REG32(0x00U) = (1U << 2) | (c->lut_bank & 3U);
    APEX_SSR_REG32(0x00U)  = c->src_addr;
    APEX_SSR_REG32(0x04U)  = APEX_SPATZ_DLEN / 8U;
    APEX_SSR_REG32(0x08U)  = c->beats;
    APEX_SSR_REG32(0x10U)  = c->dst_addr;
    APEX_SSR_REG32(0x14U)  = APEX_SPATZ_DLEN / 8U;
    APEX_SSR_REG32(0x18U)  = c->beats;
    APEX_SSR_REG32(0x3CU)  = ((uint32_t)(c->fmt & 7U)) | (((uint32_t)(c->fused_op & 7U)) << 3);
    // bit0=ssr_en, bit2=PUSH_AND_RESET_SHADOW -> atomic enqueue & zero sticky state!
    APEX_SSR_REG32(0x40U)  = 0x5U;
}
#endif
