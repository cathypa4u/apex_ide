// =============================================================================
// APEX-LLM v43: Mixed-Format KV-Cache Compression E2E Benchmark (Real CV32 RTL)
// -----------------------------------------------------------------------------
// Compares on Real Dual-CV32E40X + APEX-KV-Compressor (MBOX+0xA0..AC) + Ventaglio:
//   - Phase 1: Tier 1 Mixed KV (K=KIVI4, V=MXFP4, 64 beats) + Dual-Ch xDMA
//   - Phase 2: Tier 2 Adaptive Pyramid (8b Sink / 6b Recent / 4b Mid / 2b Cold)
//              + Ventaglio Sparse Cold-Page Gather || Concurrent Dense GEMM
// =============================================================================
#include <stdint.h>
#include "../hal/apex_hybrid_cfg.h"
#include "../hal/apex_gemm_dpe_hal.h"
#include "../hal/apex_cmd_isa.h"

#define GEMM_WR(off, v) (*(volatile uint32_t*)(0x00100000UL + (off)) = (v))
#define VPU_WR(off, v)  (*(volatile uint32_t*)(0x00101000UL + (off)) = (v))
#define XDMA_WR(off, v) (*(volatile uint32_t*)(0x00102000UL + (off)) = (v))
#define MBOX_WR(off, v) (*(volatile uint32_t*)(0x00103000UL + (off)) = (v))
#define MBOX_RD(off)    (*(volatile uint32_t*)(0x00103000UL + (off)))

// KV Compressor MMIO (MBOX+0xA0..0xAC)
#define KV_CTRL_OFF    0xA0U
#define KV_T2_POL_OFF  0xA4U
#define KV_META_OFF    0xA8U
#define KV_PERF_OFF    0xACU

// Ventaglio MMIO (MBOX+0x90..0x9C)
#define VENT_BASE_OFF   0x90U
#define VENT_STRIDE_OFF 0x94U
#define VENT_CTRL_OFF   0x98U

static inline uint32_t get_cyc(void)           { return MBOX_RD(0x0CU); }
static inline void     prof_phase(uint32_t ph) { MBOX_WR(0x38U, ph); }
static inline void     sync_all(void)          { while (MBOX_RD(0x08U) != 0U) {} }

static apex_cmd_256_t g_ring[4];

int main(void) {
    GEMM_WR(0x20U, 0x2U); XDMA_WR(0x20U, 0x2U); VPU_WR(0x40U, 0x8U);
    apex_gemm_dpe_set_mode(0U, 0x00FFU);
    GEMM_WR(0x1CU, (1U << 16) | (1U << 8) | 1U);

    // Phase 1: Tier 1 Mixed KV Compression (K=KIVI4 [4], V=MXFP4 [0], 64 beats total)
    prof_phase(1U);
    uint32_t t0 = get_cyc();
    // 32 beats K (KIVI4) + 32 beats V (MXFP4)
    MBOX_WR(KV_CTRL_OFF, (1U << 25) | (1U << 24) | (32U << 8) | (0U << 7) | (0U << 6) | (0U << 3) | 3U);
    sync_all();
    MBOX_WR(KV_CTRL_OFF, (1U << 24) | (32U << 8) | (0U << 7) | (1U << 6) | (0U << 3) | 3U);
    sync_all();
    uint32_t t1_cyc  = get_cyc() - t0;
    uint32_t t1_perf = MBOX_RD(KV_PERF_OFF); // [31:16]=in(64), [15:0]=out
    prof_phase(0U);

    // Phase 2: Tier 2 Adaptive Pyramid (64 pages: 4 Sink 8b, 8 Recent 6b, 12 Mid 4b, 40 Cold 2b+Evict)
    //          running CONCURRENTLY with Dense GEMM + Ventaglio Sparse KV Gather!
    {
        apex_cmd_256_t* c = &g_ring[0];
        uint32_t flg = apex_cmd_pack_flags(APEX_CH_TCDM, APEX_CH_TCDM, APEX_CH_TCDM, 0, 0, 0, 0, 1);
        c->header    = apex_cmd_pack_header(APEX_FU_GEMM, 0, 0, APEX_EVT_GEMM, 0, flg);
        c->addr_a_lo = 0x1000U; c->addr_b = 0x4000U; c->addr_c = 0x2000U;
        c->dims_mnk  = (64U << 20) | (128U << 8) | 4U;
        c->loop_3d4d = (1U << 24) | (2U << 16) | (1U << 8) | 1U;
        c->strides   = (4U << 22) | (4U << 11) | 4U;
    }
    MBOX_WR(0x50U, 1U);
    MBOX_WR(0x40U, (uint32_t)(uintptr_t)g_ring);
    MBOX_WR(KV_T2_POL_OFF, (96U << 24) | (24U << 16) | (8U << 8) | 3U);
    MBOX_WR(VENT_BASE_OFF, 0x3000U);
    MBOX_WR(VENT_STRIDE_OFF, 128U);

    prof_phase(2U);
    uint32_t t1 = get_cyc();
    MBOX_WR(0x44U, 1U); // Dense GEMM
    MBOX_WR(KV_CTRL_OFF, (1U << 25) | (1U << 24) | (64U << 8) | (1U << 7) | (0U << 6) | (0U << 3) | 3U); // Tier 2 Auto!
    MBOX_WR(VENT_CTRL_OFF, (1U << 24) | (32U << 8) | 1U); // Concurrent Ventaglio Sparse KV Gather!
    sync_all();
    uint32_t t2_cyc  = get_cyc() - t1;
    uint32_t t2_perf = MBOX_RD(KV_PERF_OFF);
    prof_phase(0U);

    MBOX_WR(0x10U, t1_cyc);
    MBOX_WR(0x14U, t1_perf);
    MBOX_WR(0x18U, t2_cyc);
    MBOX_WR(0x1CU, t2_perf);
    MBOX_WR(0x04U, 0xA0430001U); // Magic FW_DONE tag for KV Mixed v43 E2E report
    return 0;
}
