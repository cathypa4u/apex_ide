// =============================================================================
// APEX-LLM v47 Production E2E Operational Benchmark (Real Dual-CV32E40X RTL)
// -----------------------------------------------------------------------------
// Verifies ALL v47 production features working together in one real firmware:
//   1. Position-Independent Command Ring (`build_mlir_pic_base_ring`):
//      - Compiles ONE Transformer layer ring once (`g_pic_ring`)
//      - Runs Layer 0 (Act_Ping=0x1000, DRAM_W=0x8100_0000) &
//             Layer 1 (Act_Ping=0x2000, DRAM_W=0x8110_0000)
//        by updating ONLY Central Base CSRs (`MBOX+0xB0..0xCC`) — 0 ring rewrite!
//   2. Coarse-Grained Weight Segment Table (`APEX_SEQ_WEIGHT_SEG`)
//   3. Dynamic PagedKV 64b/32b PTE (`APEX_SEQ_PAGED_KV`: 4/6/8b Mixed + Evict Skip)
// =============================================================================
#include <stdint.h>
#include "../hal/apex_hybrid_cfg.h"
#include "../hal/apex_gemm_dpe_hal.h"
#include "../hal/apex_cmd_isa.h"
#include "../generated/onnx_llm_layer_mlir_cmd.h"

#define GEMM_WR(off, v) (*(volatile uint32_t*)(0x00100000UL + (off)) = (v))
#define VPU_WR(off, v)  (*(volatile uint32_t*)(0x00101000UL + (off)) = (v))
#define XDMA_WR(off, v) (*(volatile uint32_t*)(0x00102000UL + (off)) = (v))
#define MBOX_WR(off, v) (*(volatile uint32_t*)(0x00103000UL + (off)) = (v))
#define MBOX_RD(off)    (*(volatile uint32_t*)(0x00103000UL + (off)))

static inline uint32_t get_cyc(void)           { return MBOX_RD(0x0CU); }
static inline void     prof_phase(uint32_t ph) { MBOX_WR(0x38U, ph); }
static inline void     sync_all(void)          { while (MBOX_RD(0x08U) != 0U) {} }

static apex_cmd_256_t g_pic_ring[48];
static apex_cmd_256_t g_dyn_ring[8];
static uint32_t       g_wseg_tbl[4] __attribute__((aligned(16)));
static uint32_t       g_kv_pte[8]   __attribute__((aligned(16)));

static uint32_t run_ring(apex_cmd_256_t* ring, uint32_t n_cmds, uint32_t phase_id) {
    MBOX_WR(0x50U, 1U);
    MBOX_WR(0x40U, (uint32_t)(uintptr_t)ring);
    prof_phase(phase_id);
    uint32_t t0 = get_cyc();
    MBOX_WR(0x44U, n_cmds);
    sync_all();
    uint32_t dt = get_cyc() - t0;
    prof_phase(0U);
    return dt;
}

int main(void) {
    GEMM_WR(0x20U, 0x2U); XDMA_WR(0x20U, 0x2U); VPU_WR(0x40U, 0x8U);
    // Enable BLK=64 (bit[9:8] = 1) in DPE mode register (0% MAC overhead)
    apex_gemm_dpe_set_mode(0U, 0x01FFU);
    XDMA_WR(0x0CU, 64U); VPU_WR(0x04U, 128U); VPU_WR(0x14U, 128U);
    GEMM_WR(0x1CU, (1U << 16) | (1U << 8) | 1U);

    // Build ONE Position-Independent ONNX-MLIR Ring (reused across ALL layers!)
    uint32_t n_pic = build_mlir_pic_base_ring(g_pic_ring);

    // Phase 1: Layer 0 execution via Base Register Bank
    MBOX_WR(APEX_BASE_REG_OFF(APEX_BASE_ACT_PING),  0x00001000U);
    MBOX_WR(APEX_BASE_REG_OFF(APEX_BASE_W_SCRATCH), 0x00004000U);
    MBOX_WR(APEX_BASE_REG_OFF(APEX_BASE_KV_RING),   0x00006000U);
    MBOX_WR(APEX_BASE_REG_OFF(APEX_BASE_DRAM_W),    0x81000000U);
    MBOX_WR(APEX_BASE_REG_OFF(APEX_BASE_DRAM_KV),   0x82000000U);
    uint32_t cyc_l0 = run_ring(g_pic_ring, n_pic, 1U);

    // Phase 2: Layer 1 execution — ZERO ring rewrite! Update ONLY Base CSRs!
    MBOX_WR(APEX_BASE_REG_OFF(APEX_BASE_ACT_PING),  0x00002000U); // Ping -> Pong
    MBOX_WR(APEX_BASE_REG_OFF(APEX_BASE_DRAM_W),    0x81100000U); // Layer 1 DRAM Weight Segment
    MBOX_WR(APEX_BASE_REG_OFF(APEX_BASE_DRAM_KV),   0x82100000U); // Layer 1 DRAM KV Segment
    uint32_t cyc_l1 = run_ring(g_pic_ring, n_pic, 2U);

    // Phase 3: Coarse-Grained Weight Segment Table (2 segments: MXFP4 + BLK_ZP_INT6)
    //          + Dynamic PagedKV PTE (8 pages: 2 Sink 8b, 2 Recent 6b, 2 Body 4b, 2 Evicted!)
    g_wseg_tbl[0] = apex_pack_weight_seg_entry(0U,  2U, 0x81200000U); // MXFP4, meta=2b
    g_wseg_tbl[1] = apex_pack_weight_seg_entry(11U, 2U, 0x81210000U); // BLK_ZP_INT6->INT8!

    g_kv_pte[0] = apex_pack_kv_pte(0U, 3U,  8U,  1U); // Sink (8-bit MXFP8)
    g_kv_pte[1] = apex_pack_kv_pte(0U, 3U,  8U,  2U); // Sink (8-bit MXFP8)
    g_kv_pte[2] = apex_pack_kv_pte(0U, 11U, 6U,  5U); // Recent (6-bit ZP_INT6->INT8)
    g_kv_pte[3] = apex_pack_kv_pte(0U, 2U,  6U,  6U); // Recent (6-bit MXFP6->MXFP8)
    g_kv_pte[4] = apex_pack_kv_pte(0U, 6U,  4U, 12U); // Body (4-bit ZP_INT4)
    g_kv_pte[5] = apex_pack_kv_pte(0U, 0U,  4U, 15U); // Body (4-bit MXFP4)
    g_kv_pte[6] = apex_pack_kv_pte(1U, 0U,  4U, 20U); // EVICTED -> 1-cyc HW skip!
    g_kv_pte[7] = apex_pack_kv_pte(1U, 0U,  4U, 24U); // EVICTED -> 1-cyc HW skip!

    uint32_t nd = 0;
    {
        apex_cmd_256_t* c = &g_dyn_ring[nd++];
        uint32_t flg = apex_cmd_pack_flags(APEX_CH_L2_AXI4, APEX_CH_TCDM, APEX_CH_TCDM, 0, 0, 0, 1, 1);
        c->header    = apex_cmd_pack_header(APEX_FU_SEQ, APEX_SEQ_WEIGHT_SEG, 0, APEX_EVT_XDMA, 0, flg);
        c->addr_a_lo = 0x0000U; c->addr_a_hi = 0U;
        c->addr_b    = (uint32_t)(uintptr_t)g_wseg_tbl;
        c->addr_c    = 0x4000U;
        c->dims_mnk  = (8U << 20);
        c->loop_3d4d = (2U << 24);
        c->strides   = 8U;
    }
    {
        apex_cmd_256_t* c = &g_dyn_ring[nd++];
        uint32_t flg = apex_cmd_pack_flags(APEX_CH_L2_AXI4, APEX_CH_TCDM, APEX_CH_TCDM, 0, 0, 0, 1, 1);
        c->header    = apex_cmd_pack_header(APEX_FU_SEQ, APEX_SEQ_PAGED_KV, 0, APEX_EVT_XDMA, 0, flg);
        c->addr_a_lo = 0x83000000U; c->addr_a_hi = 0U;
        c->addr_b    = (uint32_t)(uintptr_t)g_kv_pte;
        c->addr_c    = 0x5000U;
        c->dims_mnk  = (8U << 20) | (12U << 8);
        c->loop_3d4d = (8U << 24);
        c->strides   = 8U;
    }
    uint32_t cyc_dyn = run_ring(g_dyn_ring, nd, 3U);

    MBOX_WR(0x10U, cyc_l0);
    MBOX_WR(0x14U, cyc_l1);
    MBOX_WR(0x18U, cyc_dyn);
    MBOX_WR(0x1CU, n_pic);
    MBOX_WR(0x04U, 0xA0470001U); // Magic FW_DONE tag for v47 Production PIC E2E report
    return 0;
}
