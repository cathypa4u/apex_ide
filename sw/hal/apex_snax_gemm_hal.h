#ifndef APEX_SNAX_GEMM_HAL_H
#define APEX_SNAX_GEMM_HAL_H
#include <stdint.h>
#include "apex_hybrid_cfg.h"

#define APEX_GEMM_REG32(off) (*(volatile uint32_t *)(APEX_GEMM_MMIO_BASE + (off)))
#define APEX_FMT_INT8   0U
#define APEX_FMT_ZPINT4 1U
#define APEX_FMT_MXFP4  2U
#define APEX_FMT_MXFP8  3U
#define APEX_FMT_BF16   4U

#define APEX_GEMM_LOOP_OS 0U
#define APEX_GEMM_LOOP_WS 1U

#define APEX_OUT_FP32 0U
#define APEX_OUT_BF16 1U
#define APEX_OUT_FP8  2U

#define APEX_PTR_BYPASS_XDMA_B   0xFFFF0001U
#define APEX_PTR_BYPASS_SPATZ_C  0xFFFF0002U

#define APEX_REUSE_1X 0U
#define APEX_REUSE_2X 1U
#define APEX_REUSE_4X 2U
#define APEX_REUSE_8X 3U

static inline void apex_gemm_enable_wfe_batch_irq(uint8_t enable_space_irq) {
    uint32_t ctrl = (1U << 2) | (1U << 1) | (enable_space_irq ? (1U << 3) : 0U);
    APEX_GEMM_REG32(0x28U) = ctrl;
}

static inline void apex_gemm_stage_and_commit_blk(
    uint32_t ptr_a, uint32_t ptr_b, uint32_t ptr_c,
    uint32_t ptr_scale_a, uint32_t ptr_scale_b,
    uint16_t m, uint16_t n, uint16_t k, uint8_t fmt_a, uint8_t fmt_b
) {
    while ((APEX_GEMM_REG32(0x24U) & 0x2U) == 0U) {}
    APEX_GEMM_REG32(0x00U) = ptr_a;
    APEX_GEMM_REG32(0x04U) = ptr_b;
    APEX_GEMM_REG32(0x08U) = ptr_c;
    APEX_GEMM_REG32(0x38U) = ptr_scale_a;
    APEX_GEMM_REG32(0x3CU) = ptr_scale_b;
    APEX_GEMM_REG32(0x0CU) = ((uint32_t)m << 16) | n;
    APEX_GEMM_REG32(0x10U) = ((uint32_t)k << 16) | ((uint32_t)(fmt_a & 7U) << 3) | (fmt_b & 7U);
    APEX_GEMM_REG32(0x20U) = 1U;
}

static inline void apex_gemm_commit_delta_bc(uint32_t ptr_b, uint32_t ptr_c) {
    while ((APEX_GEMM_REG32(0x24U) & 0x2U) == 0U) {}
    APEX_GEMM_REG32(0x04U) = ptr_b;
    APEX_GEMM_REG32(0x08U) = ptr_c;
    APEX_GEMM_REG32(0x20U) = 1U;
}

static inline void apex_gemm_set_loop_and_reshuf(
    uint8_t loop_m, uint8_t loop_n, uint8_t loop_k,
    uint8_t loop_order, uint8_t reshuf_a, uint8_t reshuf_b
) {
    APEX_GEMM_REG32(0x1CU) =
        (((uint32_t)(reshuf_b & 7U)) << 29) |
        (((uint32_t)(reshuf_a & 7U)) << 26) |
        (((uint32_t)(loop_order & 1U)) << 24) |
        (((uint32_t)loop_m) << 16) |
        (((uint32_t)loop_n) << 8) |
        ((uint32_t)loop_k);
}

static inline void apex_gemm_wait_done(void) {
    while ((APEX_GEMM_REG32(0x24U) & 0x4U) == 0U) {
#if defined(__riscv)
        __asm__ volatile ("wfi");
#endif
    }
    APEX_GEMM_REG32(0x2CU) = 0x7U;
}

static inline void apex_gemm_set_zp_requant_bias(
    int8_t zp_a, int8_t zp_b, uint8_t soa_scale_en,
    uint8_t out_fmt, uint8_t c_preload_en, uint32_t c_bias
) {
    APEX_GEMM_REG32(0x4CU) = c_bias;
    APEX_GEMM_REG32(0x40U) =
        (((uint32_t)(c_preload_en & 1U)) << 19) |
        (((uint32_t)(out_fmt & 3U)) << 17) |
        (((uint32_t)(soa_scale_en & 1U)) << 16) |
        (((uint32_t)(uint8_t)zp_b) << 8) |
        ((uint32_t)(uint8_t)zp_a);
}

static inline void apex_gemm_set_batch_4d(
    uint8_t loop_batch, uint16_t bstride_a, uint16_t bstride_b, uint16_t bstride_c
) {
    APEX_GEMM_REG32(0x44U) = ((uint32_t)bstride_a << 16) | bstride_b;
    APEX_GEMM_REG32(0x48U) = ((uint32_t)bstride_c << 16) | loop_batch;
}

static inline void apex_gemm_set_bw_opt(
    uint8_t direct_xdma_b_en, uint8_t reuse_b_en, uint8_t reuse_a_en,
    uint8_t reuse_factor, uint8_t temporal_fold_en, uint8_t direct_spatz_c_en
) {
    APEX_GEMM_REG32(0x50U) =
        (((uint32_t)(direct_spatz_c_en & 1U)) << 6) |
        (((uint32_t)(temporal_fold_en  & 1U)) << 5) |
        (((uint32_t)(reuse_factor      & 3U)) << 3) |
        (((uint32_t)(reuse_a_en        & 1U)) << 2) |
        (((uint32_t)(reuse_b_en        & 1U)) << 1) |
        ((uint32_t)(direct_xdma_b_en   & 1U));
}

static inline void apex_gemm_launch_stream(
    uint32_t ptr_a, uint32_t ptr_b, uint32_t ptr_c,
    uint32_t ptr_scale_a, uint32_t ptr_scale_b,
    uint16_t m, uint16_t n, uint16_t k,
    uint8_t fmt_a, uint8_t fmt_b,
    uint8_t reuse_a, uint8_t reuse_b, uint8_t reuse_factor
) {
    uint8_t byp_b = (ptr_b == APEX_PTR_BYPASS_XDMA_B)  ? 1U : 0U;
    uint8_t byp_c = (ptr_c == APEX_PTR_BYPASS_SPATZ_C) ? 1U : 0U;
    uint8_t tfold = (fmt_a == APEX_FMT_BF16)           ? 1U : 0U;
    apex_gemm_set_bw_opt(byp_b, reuse_b, reuse_a, reuse_factor, tfold, byp_c);
    apex_gemm_stage_and_commit_blk(
        ptr_a, byp_b ? 0U : ptr_b, byp_c ? 0U : ptr_c,
        ptr_scale_a, ptr_scale_b, m, n, k, fmt_a, fmt_b
    );
}
#endif
