// =============================================================================
// APEX xDMA + iDMA-Grade AXI4 Burst Mover HAL (v20 — Zone B/C)
// -----------------------------------------------------------------------------
// Supports both:
//   1) Legacy L2->L1 Stream Mode (11-Fmt Decompressor + 2D Transpose + Direct Bypass)
//   2) iDMA-Grade AXI4 Burst Mover Mode (4KB Auto-Split, 2D Stride, L2<->L1 Bidir)
// =============================================================================
#ifndef APEX_XDMA_AXI4_HAL_H
#define APEX_XDMA_AXI4_HAL_H

#include <stdint.h>

#ifndef APEX_XDMA_REG32
#define APEX_XDMA_REG32(off) (*(volatile uint32_t *)(0x00102000U + (off)))
#endif

#define APEX_XDMA_CTRL_AXI_MODE_EN  (1U << 11)
#define APEX_XDMA_CTRL_AXI_DIR_WB   (1U << 12) // 0: L2->L1 Read, 1: L1->L2 Writeback

static inline __attribute__((always_inline)) void apex_xdma_wait_fifo_space(void) {
    while ((APEX_XDMA_REG32(0x24U) & (1U << 12)) == 0U) {}
}

// AXI4 L2 -> L1 Read Burst (+ optional 11-Fmt Decompressor, 2D Transpose, GEMM Bypass)
static inline __attribute__((always_inline)) void apex_xdma_axi4_load_l2_to_l1(
    uint32_t src_l2_addr, uint32_t dst_l1_addr, uint32_t beats_per_rep,
    uint32_t dst_stride_b, uint32_t src_stride_b, uint32_t num_reps,
    uint32_t macro_mode, uint32_t dec_en, uint32_t dec_fmt_sel)
{
    apex_xdma_wait_fifo_space();
    APEX_XDMA_REG32(0x00U) = src_l2_addr;
    APEX_XDMA_REG32(0x04U) = dst_l1_addr;
    APEX_XDMA_REG32(0x08U) = beats_per_rep & 0xFFFFU;
    APEX_XDMA_REG32(0x0CU) = dst_stride_b & 0xFFFFU;
    APEX_XDMA_REG32(0x3CU) = src_stride_b & 0xFFFFU;
    APEX_XDMA_REG32(0x40U) = (num_reps == 0U) ? 1U : (num_reps & 0xFFFFU);
    APEX_XDMA_REG32(0x18U) = APEX_XDMA_CTRL_AXI_MODE_EN
                           | (1U << 10) // split_scale_en
                           | ((dec_fmt_sel & 0xFU) << 6)
                           | ((dec_en & 1U) << 5)
                           | (2U << 2)  // elem_w = 16b
                           | (macro_mode & 3U);
    APEX_XDMA_REG32(0x20U) = 0x5U; // PUSH_AND_RESET_SHADOW
}

// AXI4 L1 -> L2 Writeback Burst (4KB Auto-Split, 2D Strided KV-Cache / Activation Flush)
static inline __attribute__((always_inline)) void apex_xdma_axi4_store_l1_to_l2(
    uint32_t src_l1_addr, uint32_t dst_l2_addr, uint32_t beats_per_rep,
    uint32_t src_l1_stride_b, uint32_t dst_l2_stride_b, uint32_t num_reps)
{
    apex_xdma_wait_fifo_space();
    APEX_XDMA_REG32(0x00U) = dst_l2_addr;
    APEX_XDMA_REG32(0x04U) = src_l1_addr;
    APEX_XDMA_REG32(0x08U) = beats_per_rep & 0xFFFFU;
    APEX_XDMA_REG32(0x0CU) = src_l1_stride_b & 0xFFFFU;
    APEX_XDMA_REG32(0x3CU) = dst_l2_stride_b & 0xFFFFU;
    APEX_XDMA_REG32(0x40U) = (num_reps == 0U) ? 1U : (num_reps & 0xFFFFU);
    APEX_XDMA_REG32(0x18U) = APEX_XDMA_CTRL_AXI_MODE_EN | APEX_XDMA_CTRL_AXI_DIR_WB;
    APEX_XDMA_REG32(0x20U) = 0x5U; // PUSH_AND_RESET_SHADOW
}

static inline uint32_t apex_xdma_get_axi_rd_bursts(void) { return APEX_XDMA_REG32(0x44U); }
static inline uint32_t apex_xdma_get_axi_wr_bursts(void) { return APEX_XDMA_REG32(0x48U); }
static inline uint32_t apex_xdma_get_4kb_splits(void)    { return APEX_XDMA_REG32(0x4CU); }

#endif // APEX_XDMA_AXI4_HAL_H
