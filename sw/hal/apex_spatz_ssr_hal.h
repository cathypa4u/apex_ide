#ifndef APEX_SPATZ_SSR_HAL_H
#define APEX_SPATZ_SSR_HAL_H
#include <stdint.h>
#include "apex_hybrid_cfg.h"
#include "apex_lut_tables.h"

#define APEX_SSR_REG32(off)  (*(volatile uint32_t *)(APEX_SSR_MMIO_BASE  + (off)))
#define APEX_LUT_REG32(idx)  (*(volatile uint32_t *)(APEX_LUT_MMIO_BASE  + ((idx) << 2)))
#define APEX_XDMA_REG32(off) (*(volatile uint32_t *)(APEX_XDMA_MMIO_BASE + (off)))

#define SPATZ_FMT_FP32     0U
#define SPATZ_FMT_FP16     1U
#define SPATZ_FMT_BF16     2U
#define SPATZ_FMT_FP8_E4M3 3U
#define SPATZ_FMT_FP8_E5M2 4U
#define SPATZ_FMT_INT8     5U
#define SPATZ_FMT_INT16    6U

// Macro Reshuffler (xDMA: L2 <-> L1)
#define MACRO_MODE_BYPASS       0U
#define MACRO_MODE_2D_TRANSPOSE 1U
#define MACRO_MODE_SUBBYTE_UNPK 2U
#define MACRO_MODE_REVERSE      3U

#define MACRO_EW_4B             0U
#define MACRO_EW_6B             1U  // MXFP6 -> 8b aligned
#define MACRO_EW_8B             2U
#define MACRO_EW_16B            3U
#define MACRO_EW_32B            4U

// Micro Reshuffler (Spatz/GEMM: L1 <-> Compute, 0-cycle)
#define MICRO_MODE_BYPASS       0U
#define MICRO_MODE_INTERLEAVE   1U
#define MICRO_MODE_DEINTERLEAVE 2U
#define MICRO_MODE_BROADCAST    3U
#define MICRO_MODE_UNPACK_ZEXT  4U
#define MICRO_MODE_CYCLIC_SHIFT 5U

#define MICRO_EW_4B             0U
#define MICRO_EW_8B             1U
#define MICRO_EW_16B            2U
#define MICRO_EW_32B            3U

static inline void apex_spatz_lut_load_128x16(const uint32_t *packed64) {
    for (uint32_t i = 0; i < APEX_SPATZ_LUT_WORDS32; i++) APEX_LUT_REG32(i) = packed64[i];
}

static inline void apex_spatz_ssr_setup_micro(
    uint32_t rd0_base, uint16_t rd0_beats, uint32_t wr0_base, uint16_t wr0_beats,
    uint8_t in_fmt, uint8_t micro_mode, uint8_t micro_ew, uint8_t shift_amt
) {
    uint16_t stride = (uint16_t)(APEX_SPATZ_DLEN / 8U);
    APEX_SSR_REG32(0x00U) = rd0_base; APEX_SSR_REG32(0x04U) = stride; APEX_SSR_REG32(0x08U) = rd0_beats;
    APEX_SSR_REG32(0x10U) = wr0_base; APEX_SSR_REG32(0x14U) = stride; APEX_SSR_REG32(0x18U) = wr0_beats;
    APEX_SSR_REG32(0x3CU) = ((uint32_t)(shift_amt & 7U) << 8) |
                            ((uint32_t)(micro_ew & 3U) << 6) |
                            ((uint32_t)(micro_mode & 7U) << 3) |
                            (in_fmt & 7U);
    APEX_SSR_REG32(0x40U) = 0x3U;
}

static inline void apex_spatz_stream_fence(void) {
    while ((APEX_SSR_REG32(0x44U) & 0x4U) == 0U) {}
    APEX_SSR_REG32(0x40U) = 0x0U;
}

static inline void apex_xdma_launch_macro(
    uint32_t src_l2, uint32_t dst_l1, uint32_t dst_scale_l1, uint16_t beats,
    uint8_t macro_mode, uint8_t macro_ew, uint8_t dec_en, uint8_t fmt_id, uint8_t split_scale_en
) {
    APEX_XDMA_REG32(0x00U) = src_l2;
    APEX_XDMA_REG32(0x04U) = dst_l1;
    APEX_XDMA_REG32(0x08U) = beats;
    APEX_XDMA_REG32(0x0CU) = (uint32_t)(APEX_TCDM_SB_W / 8U);
    APEX_XDMA_REG32(0x10U) = dst_scale_l1;
    APEX_XDMA_REG32(0x34U) = (1U << 16) | (127U << 8) | (beats & 0xFFU);
    APEX_XDMA_REG32(0x18U) = ((uint32_t)(split_scale_en & 1U) << 10) |
                             ((uint32_t)(fmt_id & 0xFU) << 6) |
                             ((uint32_t)(dec_en & 1U) << 5) |
                             ((uint32_t)(macro_ew & 7U) << 2) |
                             (macro_mode & 3U);
    APEX_XDMA_REG32(0x20U) = 1U;
}

#define APEX_PTR_LOCAL_ROW_BUF 0xFFFF0003U
#define SPATZ_FUSED_BYPASS     0U
#define SPATZ_FUSED_RMSNORM    1U
#define SPATZ_FUSED_SWIGLU     2U
#define SPATZ_FUSED_SOFTMAX    3U
#define SPATZ_FUSED_MXFP_QUANT 4U

// Boot-time one-shot setup of all 4 resident LUT banks (0 runtime reloads!)
static inline void apex_spatz_lut_init_all_4banks(void) {
    for (uint32_t i = 0; i < APEX_SPATZ_LUT_WORDS32; i++) {
        *(volatile uint32_t *)(APEX_LUT_MMIO_BASE + (0U << 8) + (i << 2)) = APEX_LUT_SILU_128x16[i];
        *(volatile uint32_t *)(APEX_LUT_MMIO_BASE + (1U << 8) + (i << 2)) = APEX_LUT_GELU_128x16[i];
        *(volatile uint32_t *)(APEX_LUT_MMIO_BASE + (2U << 8) + (i << 2)) = APEX_LUT_EXP2_128x16[i];
        *(volatile uint32_t *)(APEX_LUT_MMIO_BASE + (3U << 8) + (i << 2)) = APEX_LUT_RSQRT_128x16[i];
    }
}

// Configure Spatz Mode B Fused Deep-Pipeline (supports GEMM C-Drain Bypass & 2-Pass Row Reuse)
static inline void apex_spatz_launch_fused_epilogue(
    uint32_t rd0_base, uint32_t wr0_base, uint16_t beats,
    uint8_t fused_mode, uint8_t in_fmt, uint8_t row_reuse_en
) {
    uint8_t micro_mode = (fused_mode == SPATZ_FUSED_SWIGLU) ? MICRO_MODE_INTERLEAVE : MICRO_MODE_BYPASS;
    uint16_t eff_beats = (row_reuse_en && beats > 1U) ? (uint16_t)(beats >> 1) : beats;
    apex_spatz_ssr_setup_micro(
        (rd0_base == APEX_PTR_LOCAL_ROW_BUF) ? 0U : rd0_base,
        eff_beats,
        wr0_base, eff_beats, in_fmt, micro_mode, MICRO_EW_16B, 0U
    );
}
#endif
