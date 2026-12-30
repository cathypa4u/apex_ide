// =============================================================================
// APEX-LLM v40 Ventaglio Sparse Tensor Contraction SW Benchmark (Real CV32 RTL)
// -----------------------------------------------------------------------------
// Measures exact cycle speedup & MMIO reduction of `ventaglio_enable: true`
// (`apex_ventaglio_sparse_unit.sv`) on Sparse SpMM & Sparse Attention Gather:
//   - Phase 1: SW Baseline Sparse SpMM (64 NNZ) — CV32 scalar index lookup + addr calc
//   - Phase 2: Ventaglio HW Post-Inc Sparse Stream (64 NNZ) — 1 beat/cycle HW stream
//   - Phase 3: SW Baseline Sparse Attention Gather (128 NNZ)
//   - Phase 4: Ventaglio HW Sparse (128 NNZ) || Concurrent Dense GEMM (APEX-CMD)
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

// Ventaglio Sparse Extension MMIO Registers (MBOX+0x90..0x9C)
#define VENT_BASE_OFF   0x90U
#define VENT_STRIDE_OFF 0x94U
#define VENT_CTRL_OFF   0x98U
#define VENT_PERF_OFF   0x9CU

static inline uint32_t get_cyc(void)           { return MBOX_RD(0x0CU); }
static inline void     prof_phase(uint32_t ph) { MBOX_WR(0x38U, ph); }
static inline void     sync_all(void)          { while (MBOX_RD(0x08U) != 0U) {} }

// Simulated CSR column indices (unstructured sparsity pattern)
static const uint16_t g_csr_col_idx[16] = {
    1U, 4U, 7U, 12U, 15U, 19U, 23U, 28U, 31U, 37U, 42U, 48U, 53U, 59U, 61U, 63U
};

static apex_cmd_256_t g_ring[4];

// Baseline SW Sparse Gather: CV32 computes base + col_idx[i]*stride per NNZ beat
static uint32_t run_sw_sparse_baseline(uint32_t base_addr, uint32_t nnz, uint32_t phase_id) {
    prof_phase(phase_id);
    uint32_t t0 = get_cyc();
    for (uint32_t i = 0; i < nnz; ++i) {
        uint32_t idx  = g_csr_col_idx[i & 15U];
        uint32_t addr = (base_addr + (idx << 7)) & 0xFFFFU;
        // Wait for RVV-CC 4-deep queue space & push 1 sparse gather beat
        while (((MBOX_RD(APEX_RVV_CC_STATUS_OFF) >> 18) & 0x7U) >= 4U) {}
        MBOX_WR(0x20U, (addr << 16) | (1U << 8) | 1U);
    }
    sync_all();
    uint32_t dt = get_cyc() - t0;
    prof_phase(0U);
    return dt;
}

// Ventaglio HW Sparse Stream: preload 16 indices once, fire autonomous 1-beat/cyc burst
static uint32_t run_ventaglio_hw_sparse(uint32_t base_addr, uint32_t nnz, uint32_t phase_id) {
    MBOX_WR(VENT_BASE_OFF, base_addr);
    MBOX_WR(VENT_STRIDE_OFF, 128U); // 128B stride, reset index write pointer
    for (uint32_t i = 0; i < 16U; ++i) {
        MBOX_WR(VENT_STRIDE_OFF, (1U << 31) | ((uint32_t)g_csr_col_idx[i] << 16));
    }
    prof_phase(phase_id);
    uint32_t t0 = get_cyc();
    MBOX_WR(VENT_CTRL_OFF, (1U << 24) | ((nnz & 0xFFU) << 8) | 1U); // 1-write HW sparse burst!
    sync_all();
    uint32_t dt = get_cyc() - t0;
    prof_phase(0U);
    return dt;
}

int main(void) {
    GEMM_WR(0x20U, 0x2U); XDMA_WR(0x20U, 0x2U); VPU_WR(0x40U, 0x8U);
    apex_gemm_dpe_set_mode(0U, 0x00FFU);
    GEMM_WR(0x1CU, (1U << 16) | (1U << 8) | 1U);
    MBOX_WR(VENT_PERF_OFF, 0U); // Clear perf_vent_beats counter

    // Phase 1 & 2: Sparse SpMM (64 NNZ) — SW Baseline vs Ventaglio HW
    uint32_t sw_spmm_64   = run_sw_sparse_baseline(0x2000U, 64U, 1U);
    uint32_t vent_spmm_64 = run_ventaglio_hw_sparse(0x2000U, 64U, 2U);

    // Phase 3 & 4: Sparse Attention (128 NNZ) — SW Baseline vs Ventaglio HW || Concurrent Dense GEMM
    uint32_t sw_attn_128  = run_sw_sparse_baseline(0x3000U, 128U, 3U);

    // Concurrent Dense GEMM (2 M-tiles via APEX-CMD) || Ventaglio HW 128-NNZ Sparse Stream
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
    MBOX_WR(VENT_BASE_OFF, 0x3000U);
    prof_phase(4U);
    uint32_t t0 = get_cyc();
    MBOX_WR(0x44U, 1U);                                       // Launch Dense GEMM
    MBOX_WR(VENT_CTRL_OFF, (1U << 24) | (128U << 8) | 1U);    // Concurrently launch Ventaglio 128 NNZ!
    sync_all();
    uint32_t vent_conc_128 = get_cyc() - t0;
    prof_phase(0U);

    uint32_t vent_beats = MBOX_RD(VENT_PERF_OFF);

    MBOX_WR(0x10U, sw_spmm_64);
    MBOX_WR(0x14U, vent_spmm_64);
    MBOX_WR(0x18U, sw_attn_128);
    MBOX_WR(0x1CU, vent_conc_128);
    MBOX_WR(0x04U, 0xA0410000U | (vent_beats & 0xFFFFU)); // Magic FW_DONE tag + vent_beats
    return 0;
}
