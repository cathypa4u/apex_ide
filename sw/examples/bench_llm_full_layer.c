// =============================================================================
// APEX-LLM v35: Real CV32E40X RTL Full-Layer Firmware
//   Compares Direct-MMIO (v33) vs APEX-CMD 256b Ring Buffer + HW Sequencer (v35)
// -----------------------------------------------------------------------------
// Real CV32E40X RTL Phases (measured by tb_upstream_cv32_tile.cpp):
//   Phase 1: Prefill Serial (Base)
//   Phase 2: Prefill Direct-MMIO (v33)        [260+ CV32 MMIO writes]
//   Phase 3: Prefill APEX-CMD Ring (v35)      [1 CV32 Doorbell write!]
//   Phase 4: Decode CKG Direct-MMIO (v33)     [230+ CV32 MMIO writes]
//   Phase 5: Decode CKG APEX-CMD Ring (v35)   [1 CV32 Doorbell write!]
//   Phase 6: PagedKV(8p) + MoE(Top-2) (v35)   [1 CV32 Doorbell -> 14 FU cmds!]
// =============================================================================
#include <stdint.h>
#include "apex_hybrid_cfg.h"
#include "apex_gemm_dpe_hal.h"
#include "apex_cmd_isa.h"

#define GEMM_WR(off, v)  APEX_MMIO_WR32(0x00100000UL + (off), (v))
#define GEMM_RD(off)     APEX_MMIO_RD32(0x00100000UL + (off))
#define VPU_WR(off, v)   APEX_MMIO_WR32(0x00101000UL + (off), (v))
#define VPU_RD(off)      APEX_MMIO_RD32(0x00101000UL + (off))
#define XDMA_WR(off, v)  APEX_MMIO_WR32(0x00102000UL + (off), (v))
#define XDMA_RD(off)     APEX_MMIO_RD32(0x00102000UL + (off))
#define MBOX_WR(off, v)  APEX_MMIO_WR32(0x00103000UL + (off), (v))
#define MBOX_RD(off)     APEX_MMIO_RD32(0x00103000UL + (off))

// v35 APEX-CMD Ring Buffer Fetcher & Dynamic HW Sequencer CSRs
#define CMD_RING_BASE_OFF   0x40U
#define CMD_TAIL_PTR_OFF    0x44U
#define CMD_PRED_MASK_OFF   0x48U
#define CMD_STATUS_OFF      0x4CU
#define CMD_RESET_PTR_OFF   0x50U

#define WAIT_NONE     (0x0U << 8)
#define WAIT_GEMM     (0x1U << 8)
#define WAIT_XDMA     (0x2U << 8)
#define WAIT_VPU      (0x4U << 8)
#define WAIT_RVV_CC (0x8U << 8)

// L1 TCDM Tensor Addresses
#define ADDR_X_IN       0x0000U
#define ADDR_NORM_X     0x1000U
#define ADDR_Q          0x2080U
#define ADDR_K          0x2900U
#define ADDR_V          0x3180U
#define ADDR_KV_QUANT   0x3980U
#define ADDR_W_SCRATCH  0x4180U
#define ADDR_SCORE_S    0x5080U
#define ADDR_SOFTMAX_P  0x5900U
#define ADDR_ATTN_O     0x6000U
#define ADDR_O_PROJ     0x6880U
#define ADDR_POST_NORM  0x7000U
#define ADDR_FFN_GATE   0x7880U
#define ADDR_FFN_UP     0x8900U
#define ADDR_FFN_SWIGLU 0x9980U

static inline uint32_t get_cycles(void) { return MBOX_RD(0x0CU); }
static inline void sync_all(void)       { while (MBOX_RD(0x08U) != 0U) {} }
static inline void prof_mark_phase(uint32_t phase_id) { MBOX_WR(0x38U, phase_id); }

static inline void push_xdma_load(uint32_t l2_addr, uint32_t l1_addr, uint16_t beats,
                                  uint8_t dec_en, uint8_t dec_fmt, uint8_t transpose_en) {
    while ((XDMA_RD(0x24U) & (1U << 12)) == 0U) {}
    XDMA_WR(0x00U, l2_addr);
    XDMA_WR(0x04U, l1_addr);
    XDMA_WR(0x08U, beats);
    XDMA_WR(0x0CU, 64U);
    XDMA_WR(0x18U, (1U << 10) | ((uint32_t)(dec_fmt & 0xFU) << 6) |
                   ((uint32_t)(dec_en & 1U) << 5) | (2U << 2) | (transpose_en & 3U));
    XDMA_WR(0x20U, 0x5U);
}

static inline void push_xdma_evt(uint32_t l2_addr, uint32_t l1_addr, uint16_t beats,
                                 uint32_t ctrl, uint32_t wait_mask) {
    while ((XDMA_RD(0x24U) & (1U << 12)) == 0U) {}
    XDMA_WR(0x00U, l2_addr);
    XDMA_WR(0x04U, l1_addr);
    XDMA_WR(0x08U, beats);
    XDMA_WR(0x18U, ctrl);
    XDMA_WR(0x20U, wait_mask | 0x5U);
}

static inline void push_gemm(uint32_t ptr_a, uint32_t ptr_b, uint32_t ptr_c,
                             uint16_t dim_m, uint16_t dim_n, uint16_t dim_k,
                             uint8_t out_fmt, uint8_t bypass_xdma_b, uint8_t bypass_vpu_c) {
    while ((GEMM_RD(0x24U) & 0x2U) == 0U) {}
    GEMM_WR(0x00U, ptr_a);
    GEMM_WR(0x04U, ptr_b);
    GEMM_WR(0x08U, ptr_c);
    GEMM_WR(0x0CU, ((uint32_t)dim_m << 16) | dim_n);
    GEMM_WR(0x10U, ((uint32_t)dim_k << 16) | ((uint32_t)(out_fmt & 3U) << 8) | 26U);
    GEMM_WR(0x1CU, (1U << 16) | (1U << 8) | 1U);
    GEMM_WR(0x4CU, ((uint32_t)(bypass_vpu_c & 1U) << 5) | ((uint32_t)(bypass_xdma_b & 1U) << 0));
    GEMM_WR(0x20U, 0x5U);
}

static inline void push_gemm_evt(uint32_t ptr_a, uint32_t ptr_b, uint32_t ptr_c,
                                 uint16_t dim_m, uint16_t dim_n, uint16_t dim_k,
                                 uint8_t bypass_xdma_b, uint8_t bypass_vpu_c, uint32_t wait_mask) {
    while ((GEMM_RD(0x24U) & 0x2U) == 0U) {}
    GEMM_WR(0x00U, ptr_a);
    GEMM_WR(0x04U, ptr_b);
    GEMM_WR(0x08U, ptr_c);
    GEMM_WR(0x0CU, ((uint32_t)dim_m << 16) | dim_n);
    GEMM_WR(0x10U, ((uint32_t)dim_k << 16) | (1U << 8) | 26U);
    GEMM_WR(0x4CU, ((uint32_t)(bypass_vpu_c & 1U) << 5) | ((uint32_t)(bypass_xdma_b & 1U) << 0));
    GEMM_WR(0x20U, wait_mask | 0x5U);
}

static inline void push_apex_vpu(uint32_t src_addr, uint32_t dst_addr, uint16_t beats,
                                 uint8_t lut_op, uint8_t pack_2beat_en) {
    while ((VPU_RD(0x44U) & (1U << 12)) == 0U) {}
    apex_vpu_set_bypass_ctrl(lut_op, 1U, pack_2beat_en);
    VPU_WR(0x00U, src_addr);
    VPU_WR(0x04U, 128U);
    VPU_WR(0x08U, beats);
    VPU_WR(0x10U, dst_addr);
    VPU_WR(0x14U, 128U);
    VPU_WR(0x18U, beats);
    VPU_WR(0x40U, 0x5U);
}

static inline void push_vpu_evt(uint32_t src_addr, uint32_t dst_addr, uint16_t beats,
                                uint8_t lut_op, uint32_t wait_mask) {
    while ((VPU_RD(0x44U) & (1U << 12)) == 0U) {}
    apex_vpu_set_bypass_ctrl(lut_op, 1U, 1U);
    VPU_WR(0x00U, src_addr);
    VPU_WR(0x08U, beats);
    VPU_WR(0x10U, dst_addr);
    VPU_WR(0x18U, beats);
    VPU_WR(0x40U, wait_mask | 0x5U);
}

static inline void dispatch_rvv_cc_rope(uint16_t base_addr, uint8_t beats) {
    MBOX_WR(0x20U, ((uint32_t)base_addr << 16) | (uint32_t)beats);
}

// =============================================================================
// v35 APEX-CMD 256-bit Descriptor Ring Builders (compiled once by SNAX-MLIR / Host)
// =============================================================================
#ifndef HOST_MMIO_SIM
static apex_cmd_256_t g_ring_prefill[40] __attribute__((aligned(32)));
static apex_cmd_256_t g_ring_decode[40]  __attribute__((aligned(32)));
static apex_cmd_256_t g_ring_dyn[8]      __attribute__((aligned(32)));
static uint32_t       g_page_table[8]    __attribute__((aligned(16)));
static uint32_t       g_moe_table[8]     __attribute__((aligned(16)));

static inline void emit_cmd_xdma(apex_cmd_256_t* ring, uint32_t* n,
                                 uint32_t l2, uint32_t l1, uint16_t beats,
                                 uint8_t dec_fmt, uint8_t wait_evt) {
    apex_cmd_256_t* c = &ring[(*n)++];
    uint32_t flg = apex_cmd_pack_flags(APEX_CH_L2_AXI4, APEX_CH_TCDM, APEX_CH_TCDM, 0, 0, 0, 0, 1);
    c->header    = apex_cmd_pack_header(APEX_FU_XDMA, dec_fmt, wait_evt, APEX_EVT_XDMA, 0, flg);
    c->addr_a_lo = l2; c->addr_a_hi = 0U; c->addr_b = 0U; c->addr_c = l1;
    c->dims_mnk  = ((uint32_t)beats << 20);
    c->loop_3d4d = 0U; c->strides = 0U;
}

static inline void emit_cmd_gemm(apex_cmd_256_t* ring, uint32_t* n,
                                 uint32_t pa, uint32_t pb, uint32_t pc,
                                 uint16_t m, uint16_t nn, uint8_t k_sl,
                                 uint8_t byp_b, uint8_t byp_c, uint8_t wait_evt) {
    apex_cmd_256_t* c = &ring[(*n)++];
    uint32_t flg = apex_cmd_pack_flags(APEX_CH_TCDM,
                                       byp_b ? APEX_CH_BYPASS_XDMA_B : APEX_CH_TCDM,
                                       byp_c ? APEX_CH_BYPASS_GEMM_C : APEX_CH_TCDM,
                                       0, 0, 0, 0, 1);
    c->header    = apex_cmd_pack_header(APEX_FU_GEMM, 0, wait_evt, APEX_EVT_GEMM, 0, flg);
    c->addr_a_lo = pa; c->addr_a_hi = 0U; c->addr_b = pb; c->addr_c = pc;
    c->dims_mnk  = ((uint32_t)m << 20) | ((uint32_t)nn << 8) | k_sl;
    c->loop_3d4d = 0U; c->strides = 0U;
}

static inline void emit_cmd_vpu(apex_cmd_256_t* ring, uint32_t* n,
                                uint32_t src, uint32_t dst, uint16_t beats,
                                uint8_t lut_op, uint8_t wait_evt) {
    apex_cmd_256_t* c = &ring[(*n)++];
    uint32_t flg = apex_cmd_pack_flags(APEX_CH_TCDM, APEX_CH_TCDM, APEX_CH_TCDM, 0, 0, 0, 0, 1);
    c->header    = apex_cmd_pack_header(APEX_FU_VPU_SSR, lut_op, wait_evt, APEX_EVT_VPU, 0, flg);
    c->addr_a_lo = src; c->addr_a_hi = 0U; c->addr_b = 0U; c->addr_c = dst;
    c->dims_mnk  = ((uint32_t)beats << 20);
    c->loop_3d4d = 0U; c->strides = 0U;
}

static inline void emit_cmd_rvv_cc(apex_cmd_256_t* ring, uint32_t* n,
                                  uint16_t base_addr, uint8_t beats, uint8_t wait_evt) {
    apex_cmd_256_t* c = &ring[(*n)++];
    c->header    = apex_cmd_pack_header(APEX_FU_RVV_CC, 0, wait_evt, APEX_EVT_RVV_CC, 0, 0);
    c->addr_a_lo = base_addr; c->addr_a_hi = 0U; c->addr_b = 0U; c->addr_c = 0U;
    c->dims_mnk  = ((uint32_t)beats << 20);
    c->loop_3d4d = 0U; c->strides = 0U;
}

static uint32_t build_prefill_ring_v38(void) {
    uint32_t n = 0;
    // Stage 1+2: RMSNorm || W_Q prefetch -> Q, K, V
    emit_cmd_vpu (g_ring_prefill, &n, ADDR_X_IN, ADDR_NORM_X, 16U, 1U, 0U);
    emit_cmd_xdma(g_ring_prefill, &n, 0x81000000U, ADDR_W_SCRATCH, 16U, 0U, APEX_EVT_VPU);
    emit_cmd_gemm(g_ring_prefill, &n, ADDR_NORM_X, ADDR_W_SCRATCH, ADDR_Q, 64U, 128U, 4U, 1U, 0U, 0U);
    emit_cmd_xdma(g_ring_prefill, &n, 0x81002000U, ADDR_W_SCRATCH, 16U, 0U, 0U);
    emit_cmd_gemm(g_ring_prefill, &n, ADDR_NORM_X, ADDR_W_SCRATCH, ADDR_K, 64U, 128U, 4U, 1U, 0U, 0U);
    emit_cmd_xdma(g_ring_prefill, &n, 0x81004000U, ADDR_W_SCRATCH, 16U, 0U, 0U);
    emit_cmd_gemm(g_ring_prefill, &n, ADDR_NORM_X, ADDR_W_SCRATCH, ADDR_V, 64U, 128U, 4U, 1U, 0U, 0U);
    // Stage 3: RoPE + KV-Quant
    emit_cmd_rvv_cc(g_ring_prefill, &n, ADDR_Q, 16U, 0U);
    emit_cmd_vpu  (g_ring_prefill, &n, ADDR_K, ADDR_KV_QUANT, 8U, 0U, APEX_EVT_GEMM);
    emit_cmd_xdma (g_ring_prefill, &n, 0x82000000U, ADDR_KV_QUANT, 8U, 0xFU, APEX_EVT_VPU);
    // Stage 4: Attention 2x Micro-Tiling
    emit_cmd_gemm(g_ring_prefill, &n, ADDR_Q, ADDR_K, ADDR_SCORE_S, 32U, 64U, 4U, 0U, 1U, APEX_EVT_RVV_CC);
    emit_cmd_vpu (g_ring_prefill, &n, ADDR_SCORE_S, ADDR_SOFTMAX_P, 4U, 0U, 0U);
    emit_cmd_gemm(g_ring_prefill, &n, ADDR_Q + 0x200U, ADDR_K, ADDR_SCORE_S + 0x200U, 32U, 64U, 4U, 0U, 1U, 0U);
    emit_cmd_vpu (g_ring_prefill, &n, ADDR_SCORE_S + 0x200U, ADDR_SOFTMAX_P + 0x200U, 4U, 0U, 0U);
    emit_cmd_gemm(g_ring_prefill, &n, ADDR_SOFTMAX_P, ADDR_V, ADDR_ATTN_O, 32U, 128U, 2U, 0U, 0U, APEX_EVT_VPU);
    emit_cmd_xdma(g_ring_prefill, &n, 0x81006000U, ADDR_W_SCRATCH, 16U, 0U, 0U);
    emit_cmd_gemm(g_ring_prefill, &n, ADDR_SOFTMAX_P + 0x200U, ADDR_V, ADDR_ATTN_O + 0x200U, 32U, 128U, 2U, 0U, 0U, APEX_EVT_VPU);
    // Stage 5: O-Proj + Post-Norm
    emit_cmd_gemm(g_ring_prefill, &n, ADDR_ATTN_O, ADDR_W_SCRATCH, ADDR_O_PROJ, 64U, 128U, 4U, 1U, 1U, 0U);
    emit_cmd_vpu (g_ring_prefill, &n, ADDR_O_PROJ, ADDR_POST_NORM, 8U, 1U, 0U);
    // Stage 6+7: FFN 2x Micro-Tiling
    emit_cmd_xdma(g_ring_prefill, &n, 0x81008000U, ADDR_W_SCRATCH, 16U, 0U, APEX_EVT_VPU);
    emit_cmd_gemm(g_ring_prefill, &n, ADDR_POST_NORM, ADDR_W_SCRATCH, ADDR_FFN_GATE, 64U, 128U, 4U, 1U, 0U, 0U);
    emit_cmd_xdma(g_ring_prefill, &n, 0x8100A000U, ADDR_W_SCRATCH, 16U, 0U, 0U);
    emit_cmd_gemm(g_ring_prefill, &n, ADDR_POST_NORM, ADDR_W_SCRATCH, ADDR_FFN_UP, 64U, 128U, 4U, 1U, 1U, 0U);
    emit_cmd_vpu (g_ring_prefill, &n, ADDR_FFN_GATE, ADDR_FFN_SWIGLU, 8U, 2U, 0U);
    emit_cmd_xdma(g_ring_prefill, &n, 0x8100C000U, ADDR_W_SCRATCH, 16U, 0U, 0U);
    emit_cmd_gemm(g_ring_prefill, &n, ADDR_POST_NORM, ADDR_W_SCRATCH, ADDR_FFN_GATE + 0x400U, 64U, 128U, 4U, 1U, 0U, 0U);
    emit_cmd_xdma(g_ring_prefill, &n, 0x8100E000U, ADDR_W_SCRATCH, 16U, 0U, 0U);
    emit_cmd_gemm(g_ring_prefill, &n, ADDR_POST_NORM, ADDR_W_SCRATCH, ADDR_FFN_UP + 0x400U, 64U, 128U, 4U, 1U, 1U, 0U);
    emit_cmd_vpu (g_ring_prefill, &n, ADDR_FFN_GATE + 0x400U, ADDR_FFN_SWIGLU + 0x400U, 8U, 2U, 0U);
    emit_cmd_xdma(g_ring_prefill, &n, 0x81010000U, ADDR_W_SCRATCH, 16U, 0U, APEX_EVT_VPU);
    emit_cmd_gemm(g_ring_prefill, &n, ADDR_FFN_SWIGLU, ADDR_W_SCRATCH, ADDR_X_IN, 64U, 128U, 4U, 1U, 0U, 0U);
    emit_cmd_xdma(g_ring_prefill, &n, 0x81012000U, ADDR_W_SCRATCH, 16U, 0U, 0U);
    emit_cmd_gemm(g_ring_prefill, &n, ADDR_FFN_SWIGLU + 0x400U, ADDR_W_SCRATCH, ADDR_X_IN, 64U, 128U, 4U, 1U, 0U, 0U);
    return n;
}

static uint32_t build_decode_ring_v38(void) {
    uint32_t n = 0;
    emit_cmd_vpu (g_ring_decode, &n, ADDR_X_IN, ADDR_NORM_X, 2U, 1U, 0U);
    emit_cmd_xdma(g_ring_decode, &n, 0x81000000U, ADDR_W_SCRATCH, 16U, 0U, APEX_EVT_VPU);
    emit_cmd_gemm(g_ring_decode, &n, ADDR_NORM_X, ADDR_W_SCRATCH, ADDR_Q, 4U, 128U, 4U, 1U, 0U, 0U);
    emit_cmd_xdma(g_ring_decode, &n, 0x81002000U, ADDR_W_SCRATCH, 16U, 0U, 0U);
    emit_cmd_gemm(g_ring_decode, &n, ADDR_NORM_X, ADDR_W_SCRATCH, ADDR_K, 4U, 128U, 4U, 1U, 0U, 0U);
    emit_cmd_xdma(g_ring_decode, &n, 0x81004000U, ADDR_W_SCRATCH, 16U, 0U, 0U);
    emit_cmd_gemm(g_ring_decode, &n, ADDR_NORM_X, ADDR_W_SCRATCH, ADDR_V, 4U, 128U, 4U, 1U, 0U, 0U);
    emit_cmd_xdma(g_ring_decode, &n, 0x83000000U, ADDR_W_SCRATCH, 16U, 1U, 0U);
    emit_cmd_rvv_cc(g_ring_decode, &n, ADDR_Q, 4U, 0U);
    emit_cmd_vpu (g_ring_decode, &n, ADDR_K, ADDR_KV_QUANT, 2U, 0U, APEX_EVT_GEMM);
    emit_cmd_gemm(g_ring_decode, &n, ADDR_Q, ADDR_W_SCRATCH, ADDR_SCORE_S, 4U, 64U, 4U, 1U, 1U, APEX_EVT_RVV_CC);
    emit_cmd_vpu (g_ring_decode, &n, ADDR_SCORE_S, ADDR_SOFTMAX_P, 2U, 0U, 0U);
    emit_cmd_xdma(g_ring_decode, &n, 0x83004000U, ADDR_W_SCRATCH, 16U, 1U, APEX_EVT_VPU);
    emit_cmd_gemm(g_ring_decode, &n, ADDR_SOFTMAX_P, ADDR_W_SCRATCH, ADDR_ATTN_O, 4U, 128U, 2U, 1U, 0U, 0U);
    emit_cmd_xdma(g_ring_decode, &n, 0x82000000U, ADDR_KV_QUANT, 2U, 0xFU, 0U);
    emit_cmd_xdma(g_ring_decode, &n, 0x81006000U, ADDR_W_SCRATCH, 16U, 0U, 0U);
    emit_cmd_gemm(g_ring_decode, &n, ADDR_ATTN_O, ADDR_W_SCRATCH, ADDR_O_PROJ, 4U, 128U, 4U, 1U, 1U, 0U);
    emit_cmd_vpu (g_ring_decode, &n, ADDR_O_PROJ, ADDR_POST_NORM, 2U, 1U, 0U);
    // FFN 2x Micro-Tiling
    emit_cmd_xdma(g_ring_decode, &n, 0x81008000U, ADDR_W_SCRATCH, 16U, 0U, APEX_EVT_VPU);
    emit_cmd_gemm(g_ring_decode, &n, ADDR_POST_NORM, ADDR_W_SCRATCH, ADDR_FFN_GATE, 4U, 128U, 4U, 1U, 0U, 0U);
    emit_cmd_xdma(g_ring_decode, &n, 0x8100A000U, ADDR_W_SCRATCH, 16U, 0U, 0U);
    emit_cmd_gemm(g_ring_decode, &n, ADDR_POST_NORM, ADDR_W_SCRATCH, ADDR_FFN_UP, 4U, 128U, 4U, 1U, 1U, 0U);
    emit_cmd_vpu (g_ring_decode, &n, ADDR_FFN_GATE, ADDR_FFN_SWIGLU, 2U, 2U, 0U);
    emit_cmd_xdma(g_ring_decode, &n, 0x8100C000U, ADDR_W_SCRATCH, 16U, 0U, 0U);
    emit_cmd_gemm(g_ring_decode, &n, ADDR_POST_NORM, ADDR_W_SCRATCH, ADDR_FFN_GATE + 0x400U, 4U, 128U, 4U, 1U, 0U, 0U);
    emit_cmd_xdma(g_ring_decode, &n, 0x8100E000U, ADDR_W_SCRATCH, 16U, 0U, 0U);
    emit_cmd_gemm(g_ring_decode, &n, ADDR_POST_NORM, ADDR_W_SCRATCH, ADDR_FFN_UP + 0x400U, 4U, 128U, 4U, 1U, 1U, 0U);
    emit_cmd_vpu (g_ring_decode, &n, ADDR_FFN_GATE + 0x400U, ADDR_FFN_SWIGLU + 0x400U, 2U, 2U, 0U);
    emit_cmd_xdma(g_ring_decode, &n, 0x81010000U, ADDR_W_SCRATCH, 16U, 0U, APEX_EVT_VPU);
    emit_cmd_gemm(g_ring_decode, &n, ADDR_FFN_SWIGLU, ADDR_W_SCRATCH, ADDR_X_IN, 4U, 128U, 4U, 1U, 0U, 0U);
    emit_cmd_xdma(g_ring_decode, &n, 0x81012000U, ADDR_W_SCRATCH, 16U, 0U, 0U);
    emit_cmd_gemm(g_ring_decode, &n, ADDR_FFN_SWIGLU + 0x400U, ADDR_W_SCRATCH, ADDR_X_IN, 4U, 128U, 4U, 1U, 0U, 0U);
    return n;
}

static uint32_t build_paged_moe_ring_v38(void) {
    const uint32_t pblocks[8] = { 3U, 17U, 5U, 42U, 9U, 100U, 12U, 7U };
    for (int i = 0; i < 8; ++i) g_page_table[i] = pblocks[i];
    for (int e = 0; e < 8; ++e) {
        uint16_t sc = (e == 2) ? 0x3C00U : ((e == 5) ? 0x3800U : 0x0000U);
        g_moe_table[e] = ((uint32_t)sc << 16) | (uint32_t)e;
    }
    uint32_t n = 0;
    // CMD 0: PagedAttention Page-Walker (1 CMD -> 8 non-contiguous 64-bit KV pages)
    {
        apex_cmd_256_t* c = &g_ring_dyn[n++];
        uint32_t flg = apex_cmd_pack_flags(APEX_CH_L2_AXI4, APEX_CH_TCDM, APEX_CH_TCDM, 0, 0, 0, 1, 1);
        c->header    = apex_cmd_pack_header(APEX_FU_SEQ, APEX_SEQ_PAGED_KV, 0, APEX_EVT_XDMA, 0, flg);
        c->addr_a_lo = 0x83000000U; c->addr_a_hi = 0U;
        c->addr_b    = (uint32_t)(uintptr_t)g_page_table;
        c->addr_c    = ADDR_W_SCRATCH;
        c->dims_mnk  = (8U << 20) | (12U << 8) | 0U; // 8 beats/page, 4KB shift
        c->loop_3d4d = (8U << 24);                   // 8 pages
        c->strides   = 8U;
    }
    // CMD 1: MoE Top-2 Indirect Dispatch (1 CMD -> scans 8 experts, skips 6, emits 2x(xDMA+GEMM+VPU))
    {
        apex_cmd_256_t* c = &g_ring_dyn[n++];
        uint32_t flg = apex_cmd_pack_flags(APEX_CH_L2_AXI4, APEX_CH_BYPASS_XDMA_B, APEX_CH_BYPASS_GEMM_C, 0, 0, 0, 1, 1);
        c->header    = apex_cmd_pack_header(APEX_FU_SEQ, APEX_SEQ_MOE_DISPATCH, APEX_EVT_XDMA, APEX_EVT_VPU, 0, flg);
        c->addr_a_lo = 0x84000000U; c->addr_a_hi = 0U;
        c->addr_b    = (uint32_t)(uintptr_t)g_moe_table;
        c->addr_c    = ADDR_POST_NORM;
        c->dims_mnk  = (16U << 20) | (14U << 8) | 4U; // 16 beats, K=128
        c->loop_3d4d = (8U << 24);                    // 8 experts
        c->strides   = 0U;
    }
    return n;
}

static uint32_t run_ring_v38(apex_cmd_256_t* ring, uint32_t n_cmds, uint8_t decode_ckg, uint32_t phase_id) {
    apex_gemm_dpe_set_mode(decode_ckg ? 1U : 0U, decode_ckg ? 0x0001U : 0x00FFU);
    XDMA_WR(0x0CU, 64U); VPU_WR(0x04U, 128U); VPU_WR(0x14U, 128U);
    GEMM_WR(0x1CU, (1U << 16) | (1U << 8) | 1U);
    MBOX_WR(CMD_RESET_PTR_OFF, 1U);
    MBOX_WR(CMD_RING_BASE_OFF, (uint32_t)(uintptr_t)ring);
    prof_mark_phase(phase_id);
    uint32_t t0 = get_cycles();
    MBOX_WR(CMD_TAIL_PTR_OFF, n_cmds); // SINGLE 1-Write Doorbell!
    sync_all();
    uint32_t dt = get_cycles() - t0;
    prof_mark_phase(0U);
    return dt;
}
#endif

// =============================================================================
// Legacy Direct-MMIO Prefill / Decode (v33 baseline for A/B comparison)
// =============================================================================
static uint32_t run_prefill_full_layer(uint8_t optimized) {
    apex_gemm_dpe_set_mode(0U, 0x00FFU);
    uint32_t t0 = get_cycles();
    const uint32_t c_w4 = (1U << 10) | (1U << 5) | (2U << 2);

    if (!optimized) {
        push_apex_vpu(ADDR_X_IN, ADDR_NORM_X, 16U, 1U, 0U); sync_all();
        const uint32_t qkv_dst[3] = { ADDR_Q, ADDR_K, ADDR_V };
        for (int p = 0; p < 3; ++p) {
            push_xdma_load(0x81000000U + p * 0x2000U, ADDR_W_SCRATCH, 16U, 1U, 0U, 0U); sync_all();
            push_gemm(ADDR_NORM_X, ADDR_W_SCRATCH, qkv_dst[p], 64U, 128U, 128U, 1U, 0U, 0U); sync_all();
        }
        dispatch_rvv_cc_rope(ADDR_Q, 16U); sync_all();
        push_apex_vpu(ADDR_K, ADDR_KV_QUANT, 8U, 0U, 0U); sync_all();
        push_xdma_evt(0x82000000U, ADDR_KV_QUANT, 8U, (1U << 10), WAIT_NONE); sync_all();
        push_gemm(ADDR_Q, ADDR_K, ADDR_SCORE_S, 64U, 64U, 128U, 1U, 0U, 0U); sync_all();
        push_apex_vpu(ADDR_SCORE_S, ADDR_SOFTMAX_P, 16U, 0U, 0U); sync_all();
        push_gemm(ADDR_SOFTMAX_P, ADDR_V, ADDR_ATTN_O, 64U, 128U, 64U, 1U, 0U, 0U); sync_all();
        push_xdma_load(0x81006000U, ADDR_W_SCRATCH, 16U, 1U, 0U, 0U); sync_all();
        push_gemm(ADDR_ATTN_O, ADDR_W_SCRATCH, ADDR_O_PROJ, 64U, 128U, 128U, 1U, 0U, 0U); sync_all();
        push_apex_vpu(ADDR_O_PROJ, ADDR_POST_NORM, 16U, 1U, 0U); sync_all();
        const uint32_t ffn_dst[2] = { ADDR_FFN_GATE, ADDR_FFN_UP };
        for (int p = 0; p < 2; ++p) {
            push_xdma_load(0x81008000U + p * 0x4000U, ADDR_W_SCRATCH, 32U, 1U, 0U, 0U); sync_all();
            push_gemm(ADDR_POST_NORM, ADDR_W_SCRATCH, ffn_dst[p], 64U, 256U, 128U, 1U, 0U, 0U); sync_all();
        }
        push_apex_vpu(ADDR_FFN_GATE, ADDR_FFN_SWIGLU, 32U, 2U, 0U); sync_all();
        push_xdma_load(0x81010000U, ADDR_W_SCRATCH, 32U, 1U, 0U, 0U); sync_all();
        push_gemm(ADDR_FFN_SWIGLU, ADDR_W_SCRATCH, ADDR_X_IN, 64U, 128U, 256U, 1U, 0U, 0U); sync_all();
    } else {
        XDMA_WR(0x0CU, 64U); VPU_WR(0x04U, 128U); VPU_WR(0x14U, 128U);
        GEMM_WR(0x1CU, (1U << 16) | (1U << 8) | 1U);
        push_vpu_evt(ADDR_X_IN, ADDR_NORM_X, 16U, 1U, WAIT_NONE);
        push_xdma_evt(0x81000000U, ADDR_W_SCRATCH, 16U, c_w4, WAIT_NONE);
        push_gemm_evt(ADDR_NORM_X, ADDR_W_SCRATCH, ADDR_Q, 64U, 128U, 128U, 1U, 0U, WAIT_VPU);
        push_xdma_evt(0x81002000U, ADDR_W_SCRATCH, 16U, c_w4, WAIT_NONE);
        push_gemm_evt(ADDR_NORM_X, ADDR_W_SCRATCH, ADDR_K, 64U, 128U, 128U, 1U, 0U, WAIT_NONE);
        push_xdma_evt(0x81004000U, ADDR_W_SCRATCH, 16U, c_w4, WAIT_NONE);
        push_gemm_evt(ADDR_NORM_X, ADDR_W_SCRATCH, ADDR_V, 64U, 128U, 128U, 1U, 0U, WAIT_NONE);
        dispatch_rvv_cc_rope(ADDR_Q, 16U);
        push_vpu_evt(ADDR_K, ADDR_KV_QUANT, 8U, 0U, WAIT_GEMM);
        push_xdma_evt(0x82000000U, ADDR_KV_QUANT, 8U, (1U << 10), WAIT_VPU);
        push_gemm_evt(ADDR_Q, ADDR_K, ADDR_SCORE_S, 32U, 64U, 128U, 0U, 1U, WAIT_RVV_CC);
        push_vpu_evt(ADDR_SCORE_S, ADDR_SOFTMAX_P, 4U, 0U, WAIT_GEMM);
        push_gemm_evt(ADDR_Q + 0x200U, ADDR_K, ADDR_SCORE_S + 0x200U, 32U, 64U, 128U, 0U, 1U, WAIT_NONE);
        push_vpu_evt(ADDR_SCORE_S + 0x200U, ADDR_SOFTMAX_P + 0x200U, 4U, 0U, WAIT_GEMM);
        push_gemm_evt(ADDR_SOFTMAX_P, ADDR_V, ADDR_ATTN_O, 32U, 128U, 64U, 0U, 0U, WAIT_VPU);
        push_xdma_evt(0x81006000U, ADDR_W_SCRATCH, 16U, c_w4, WAIT_NONE);
        push_gemm_evt(ADDR_SOFTMAX_P + 0x200U, ADDR_V, ADDR_ATTN_O + 0x200U, 32U, 128U, 64U, 0U, 0U, WAIT_VPU);
        push_gemm_evt(ADDR_ATTN_O, ADDR_W_SCRATCH, ADDR_O_PROJ, 64U, 128U, 128U, 1U, 1U, WAIT_NONE);
        push_vpu_evt(ADDR_O_PROJ, ADDR_POST_NORM, 8U, 1U, WAIT_GEMM);
        push_xdma_evt(0x81008000U, ADDR_W_SCRATCH, 16U, c_w4, WAIT_NONE);
        push_gemm_evt(ADDR_POST_NORM, ADDR_W_SCRATCH, ADDR_FFN_GATE, 64U, 128U, 128U, 1U, 0U, WAIT_VPU);
        push_xdma_evt(0x8100A000U, ADDR_W_SCRATCH, 16U, c_w4, WAIT_NONE);
        push_gemm_evt(ADDR_POST_NORM, ADDR_W_SCRATCH, ADDR_FFN_UP, 64U, 128U, 128U, 1U, 1U, WAIT_NONE);
        push_vpu_evt(ADDR_FFN_GATE, ADDR_FFN_SWIGLU, 8U, 2U, WAIT_GEMM);
        push_xdma_evt(0x8100C000U, ADDR_W_SCRATCH, 16U, c_w4, WAIT_NONE);
        push_gemm_evt(ADDR_POST_NORM, ADDR_W_SCRATCH, ADDR_FFN_GATE + 0x400U, 64U, 128U, 128U, 1U, 0U, WAIT_NONE);
        push_xdma_evt(0x8100E000U, ADDR_W_SCRATCH, 16U, c_w4, WAIT_NONE);
        push_gemm_evt(ADDR_POST_NORM, ADDR_W_SCRATCH, ADDR_FFN_UP + 0x400U, 64U, 128U, 128U, 1U, 1U, WAIT_NONE);
        push_vpu_evt(ADDR_FFN_GATE + 0x400U, ADDR_FFN_SWIGLU + 0x400U, 8U, 2U, WAIT_GEMM);
        push_xdma_evt(0x81010000U, ADDR_W_SCRATCH, 16U, c_w4, WAIT_NONE);
        push_gemm_evt(ADDR_FFN_SWIGLU, ADDR_W_SCRATCH, ADDR_X_IN, 64U, 128U, 128U, 1U, 0U, WAIT_VPU);
        push_xdma_evt(0x81012000U, ADDR_W_SCRATCH, 16U, c_w4, WAIT_NONE);
        push_gemm_evt(ADDR_FFN_SWIGLU + 0x400U, ADDR_W_SCRATCH, ADDR_X_IN, 64U, 128U, 128U, 1U, 0U, WAIT_VPU);
        sync_all();
    }
    return get_cycles() - t0;
}

static uint32_t run_decode_full_layer(uint8_t mode) {
    uint8_t optimized = (mode > 0U) ? 1U : 0U;
    if (mode == 2U) APEX_MMIO_WR32(APEX_GEMM_DPE_REG_CTRL, (0x00FFU << 8) | 0x3U);
    else            apex_gemm_dpe_set_mode(optimized ? 1U : 0U, optimized ? 0x0001U : 0x00FFU);
    uint32_t t0 = get_cycles();
    const uint32_t c_w4    = (1U << 10) | (1U << 5) | (2U << 2);
    const uint32_t c_kv8   = (1U << 10) | (1U << 6) | (1U << 5) | (2U << 2);
    const uint32_t c_kv8tr = c_kv8 | 1U;

    if (!optimized) {
        push_apex_vpu(ADDR_X_IN, ADDR_NORM_X, 4U, 1U, 0U); sync_all();
        const uint32_t qkv_dst[3] = { ADDR_Q, ADDR_K, ADDR_V };
        for (int p = 0; p < 3; ++p) {
            push_xdma_load(0x81000000U + p * 0x2000U, ADDR_W_SCRATCH, 16U, 1U, 0U, 0U); sync_all();
            push_gemm(ADDR_NORM_X, ADDR_W_SCRATCH, qkv_dst[p], 4U, 128U, 128U, 1U, 0U, 0U); sync_all();
        }
        dispatch_rvv_cc_rope(ADDR_Q, 4U); sync_all();
        push_apex_vpu(ADDR_K, ADDR_KV_QUANT, 2U, 0U, 0U); sync_all();
        push_xdma_evt(0x82000000U, ADDR_KV_QUANT, 2U, (1U << 10), WAIT_NONE); sync_all();
        push_xdma_load(0x83000000U, ADDR_W_SCRATCH, 16U, 1U, 1U, 0U); sync_all();
        push_gemm(ADDR_Q, ADDR_W_SCRATCH, ADDR_SCORE_S, 4U, 64U, 128U, 1U, 0U, 0U); sync_all();
        push_apex_vpu(ADDR_SCORE_S, ADDR_SOFTMAX_P, 4U, 0U, 0U); sync_all();
        push_xdma_load(0x83004000U, ADDR_W_SCRATCH, 16U, 1U, 1U, 1U); sync_all();
        push_gemm(ADDR_SOFTMAX_P, ADDR_W_SCRATCH, ADDR_ATTN_O, 4U, 128U, 64U, 1U, 0U, 0U); sync_all();
        push_xdma_load(0x81006000U, ADDR_W_SCRATCH, 16U, 1U, 0U, 0U); sync_all();
        push_gemm(ADDR_ATTN_O, ADDR_W_SCRATCH, ADDR_O_PROJ, 4U, 128U, 128U, 1U, 0U, 0U); sync_all();
        push_apex_vpu(ADDR_O_PROJ, ADDR_POST_NORM, 4U, 1U, 0U); sync_all();
        const uint32_t ffn_dst[2] = { ADDR_FFN_GATE, ADDR_FFN_UP };
        for (int p = 0; p < 2; ++p) {
            push_xdma_load(0x81008000U + p * 0x4000U, ADDR_W_SCRATCH, 32U, 1U, 0U, 0U); sync_all();
            push_gemm(ADDR_POST_NORM, ADDR_W_SCRATCH, ffn_dst[p], 4U, 256U, 128U, 1U, 0U, 0U); sync_all();
        }
        push_apex_vpu(ADDR_FFN_GATE, ADDR_FFN_SWIGLU, 4U, 2U, 0U); sync_all();
        push_xdma_load(0x81010000U, ADDR_W_SCRATCH, 32U, 1U, 0U, 0U); sync_all();
        push_gemm(ADDR_FFN_SWIGLU, ADDR_W_SCRATCH, ADDR_X_IN, 4U, 128U, 256U, 1U, 0U, 0U); sync_all();
    } else {
        XDMA_WR(0x0CU, 64U); VPU_WR(0x04U, 128U); VPU_WR(0x14U, 128U);
        GEMM_WR(0x1CU, (1U << 16) | (1U << 8) | 1U);
        push_vpu_evt(ADDR_X_IN, ADDR_NORM_X, 2U, 1U, WAIT_NONE);
        push_xdma_evt(0x81000000U, ADDR_W_SCRATCH, 16U, c_w4, WAIT_NONE);
        push_gemm_evt(ADDR_NORM_X, ADDR_W_SCRATCH, ADDR_Q, 4U, 128U, 128U, 1U, 0U, WAIT_VPU);
        push_xdma_evt(0x81002000U, ADDR_W_SCRATCH, 16U, c_w4, WAIT_NONE);
        push_gemm_evt(ADDR_NORM_X, ADDR_W_SCRATCH, ADDR_K, 4U, 128U, 128U, 1U, 0U, WAIT_NONE);
        push_xdma_evt(0x81004000U, ADDR_W_SCRATCH, 16U, c_w4, WAIT_NONE);
        push_gemm_evt(ADDR_NORM_X, ADDR_W_SCRATCH, ADDR_V, 4U, 128U, 128U, 1U, 0U, WAIT_NONE);
        push_xdma_evt(0x83000000U, ADDR_W_SCRATCH, 16U, c_kv8, WAIT_NONE);
        dispatch_rvv_cc_rope(ADDR_Q, 4U);
        push_vpu_evt(ADDR_K, ADDR_KV_QUANT, 2U, 0U, WAIT_GEMM);
        push_gemm_evt(ADDR_Q, ADDR_W_SCRATCH, ADDR_SCORE_S, 4U, 64U, 128U, 1U, 1U, WAIT_RVV_CC);
        push_vpu_evt(ADDR_SCORE_S, ADDR_SOFTMAX_P, 2U, 0U, WAIT_GEMM);
        push_xdma_evt(0x83004000U, ADDR_W_SCRATCH, 16U, c_kv8tr, WAIT_NONE);
        push_gemm_evt(ADDR_SOFTMAX_P, ADDR_W_SCRATCH, ADDR_ATTN_O, 4U, 128U, 64U, 1U, 0U, WAIT_VPU);
        push_xdma_evt(0x82000000U, ADDR_KV_QUANT, 2U, (1U << 10), WAIT_NONE);
        push_xdma_evt(0x81006000U, ADDR_W_SCRATCH, 16U, c_w4, WAIT_NONE);
        push_gemm_evt(ADDR_ATTN_O, ADDR_W_SCRATCH, ADDR_O_PROJ, 4U, 128U, 128U, 1U, 1U, WAIT_NONE);
        push_vpu_evt(ADDR_O_PROJ, ADDR_POST_NORM, 2U, 1U, WAIT_GEMM);
        push_xdma_evt(0x81008000U, ADDR_W_SCRATCH, 16U, c_w4, WAIT_NONE);
        push_gemm_evt(ADDR_POST_NORM, ADDR_W_SCRATCH, ADDR_FFN_GATE, 4U, 128U, 128U, 1U, 0U, WAIT_VPU);
        push_xdma_evt(0x8100A000U, ADDR_W_SCRATCH, 16U, c_w4, WAIT_NONE);
        push_gemm_evt(ADDR_POST_NORM, ADDR_W_SCRATCH, ADDR_FFN_UP, 4U, 128U, 128U, 1U, 1U, WAIT_NONE);
        push_vpu_evt(ADDR_FFN_GATE, ADDR_FFN_SWIGLU, 2U, 2U, WAIT_GEMM);
        push_xdma_evt(0x8100C000U, ADDR_W_SCRATCH, 16U, c_w4, WAIT_NONE);
        push_gemm_evt(ADDR_POST_NORM, ADDR_W_SCRATCH, ADDR_FFN_GATE + 0x400U, 4U, 128U, 128U, 1U, 0U, WAIT_NONE);
        push_xdma_evt(0x8100E000U, ADDR_W_SCRATCH, 16U, c_w4, WAIT_NONE);
        push_gemm_evt(ADDR_POST_NORM, ADDR_W_SCRATCH, ADDR_FFN_UP + 0x400U, 4U, 128U, 128U, 1U, 1U, WAIT_NONE);
        push_vpu_evt(ADDR_FFN_GATE + 0x400U, ADDR_FFN_SWIGLU + 0x400U, 2U, 2U, WAIT_GEMM);
        push_xdma_evt(0x81010000U, ADDR_W_SCRATCH, 16U, c_w4, WAIT_NONE);
        push_gemm_evt(ADDR_FFN_SWIGLU, ADDR_W_SCRATCH, ADDR_X_IN, 4U, 128U, 128U, 1U, 0U, WAIT_VPU);
        push_xdma_evt(0x81012000U, ADDR_W_SCRATCH, 16U, c_w4, WAIT_NONE);
        push_gemm_evt(ADDR_FFN_SWIGLU + 0x400U, ADDR_W_SCRATCH, ADDR_X_IN, 4U, 128U, 128U, 1U, 0U, WAIT_VPU);
        sync_all();
    }
    return get_cycles() - t0;
}

#ifdef HOST_MMIO_SIM
int apex_full_layer_main(void)
#else
int main(void)
#endif
{
    GEMM_WR(0x20U, 0x2U);
    XDMA_WR(0x20U, 0x2U);
    VPU_WR(0x40U, 0x8U);

#ifdef HOST_MMIO_SIM
    prof_mark_phase(1U); uint32_t prefill_base  = run_prefill_full_layer(0U);
    prof_mark_phase(2U); uint32_t prefill_opt   = run_prefill_full_layer(1U);
    prof_mark_phase(3U); uint32_t decode_base   = run_decode_full_layer(0U);
    prof_mark_phase(4U); uint32_t decode_opt    = run_decode_full_layer(1U);
    prof_mark_phase(5U); uint32_t decode_nsplit = run_decode_full_layer(2U);
    prof_mark_phase(0U);
    (void)decode_nsplit;
#else
    // Pre-compile static 256-bit APEX-CMD rings (done once by SNAX-MLIR / Cluster Host CVA6)
    uint32_t n_pre = build_prefill_ring_v38();
    uint32_t n_dec = build_decode_ring_v38();
    uint32_t n_dyn = build_paged_moe_ring_v38();

    prof_mark_phase(1U); uint32_t prefill_base = run_prefill_full_layer(0U);
    prof_mark_phase(2U); uint32_t prefill_v33  = run_prefill_full_layer(1U);
    uint32_t prefill_opt  = run_ring_v38(g_ring_prefill, n_pre, 0U, 3U);
    prof_mark_phase(4U); uint32_t decode_base  = run_decode_full_layer(1U); prof_mark_phase(0U);
    uint32_t decode_opt   = run_ring_v38(g_ring_decode,  n_dec, 1U, 5U);
    uint32_t dyn_v35      = run_ring_v38(g_ring_dyn,     n_dyn, 1U, 6U);
    prof_mark_phase(0U);
    (void)prefill_v33; (void)dyn_v35;
#endif

    MBOX_WR(0x10U, prefill_base);
    MBOX_WR(0x14U, prefill_opt);
    MBOX_WR(0x18U, decode_base);
    MBOX_WR(0x1CU, decode_opt);

    uint32_t gemm_cyc = GEMM_RD(0x30U);
    MBOX_WR(0x04U, gemm_cyc ? gemm_cyc : 1U);
    return (int)(gemm_cyc ? gemm_cyc : 1U);
}
