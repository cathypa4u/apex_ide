// =============================================================================
// APEX-LLM v41: MLIR-Generated LLM Full-Layer Benchmark (Real Dual-CV32 RTL)
// -----------------------------------------------------------------------------
// Executes MLIR-compiled 256-bit APEX-CMD rings (`sw/generated/llm_full_layer_mlir_cmd.h`)
// directly on Real Dual-CV32E40X + 4-Lane Split-Queue + 4-FU Sockets RTL:
//   - Phase 1: Naive MLIR Lowering (TCDM Round-Trip, Explicit RAW Barriers)
//   - Phase 2: 4-Pass Optimized MLIR Lowering (Ping-Pong + Bypass #1/#2 +
//              Deadlock-Free Barrier Elision + Modulo Prefetch Hoisting)
// =============================================================================
#include <stdint.h>
#include "../hal/apex_hybrid_cfg.h"
#include "../hal/apex_gemm_dpe_hal.h"
#include "../hal/apex_cmd_isa.h"
#include "../generated/llm_full_layer_mlir_cmd.h"

#define GEMM_WR(off, v) (*(volatile uint32_t*)(0x00100000UL + (off)) = (v))
#define VPU_WR(off, v)  (*(volatile uint32_t*)(0x00101000UL + (off)) = (v))
#define XDMA_WR(off, v) (*(volatile uint32_t*)(0x00102000UL + (off)) = (v))
#define MBOX_WR(off, v) (*(volatile uint32_t*)(0x00103000UL + (off)) = (v))
#define MBOX_RD(off)    (*(volatile uint32_t*)(0x00103000UL + (off)))

static inline uint32_t get_cyc(void)           { return MBOX_RD(0x0CU); }
static inline void     prof_phase(uint32_t ph) { MBOX_WR(0x38U, ph); }
static inline void     sync_all(void)          { while (MBOX_RD(0x08U) != 0U) {} }

static apex_cmd_256_t g_ring_naive[48];
static apex_cmd_256_t g_ring_opt[48];

static uint32_t run_mlir_ring(apex_cmd_256_t* ring, uint32_t n_cmds, uint32_t phase_id) {
    GEMM_WR(0x20U, 0x2U); XDMA_WR(0x20U, 0x2U); VPU_WR(0x40U, 0x8U);
    apex_gemm_dpe_set_mode(0U, 0x00FFU);
    XDMA_WR(0x0CU, 64U); VPU_WR(0x04U, 128U); VPU_WR(0x14U, 128U);
    GEMM_WR(0x1CU, (1U << 16) | (1U << 8) | 1U);
    MBOX_WR(0x50U, 1U); // Reset fetcher pointers & credits
    MBOX_WR(0x40U, (uint32_t)(uintptr_t)ring);
    prof_phase(phase_id);
    uint32_t t0 = get_cyc();
    MBOX_WR(0x44U, n_cmds); // 1-Write Doorbell!
    sync_all();
    uint32_t dt = get_cyc() - t0;
    prof_phase(0U);
    return dt;
}

int main(void) {
    GEMM_WR(0x20U, 0x2U); XDMA_WR(0x20U, 0x2U); VPU_WR(0x40U, 0x8U);
    apex_gemm_dpe_set_mode(0U, 0x00FFU);
    XDMA_WR(0x0CU, 64U); VPU_WR(0x04U, 128U); VPU_WR(0x14U, 128U);
    GEMM_WR(0x1CU, (1U << 16) | (1U << 8) | 1U);

    uint32_t n_naive = build_mlir_naive_ring(g_ring_naive);
    uint32_t n_opt   = build_mlir_opt_ring(g_ring_opt);

    uint32_t cyc_naive = run_mlir_ring(g_ring_naive, n_naive, 1U);
    uint32_t cyc_opt   = run_mlir_ring(g_ring_opt,   n_opt,   2U);

    MBOX_WR(0x10U, cyc_naive);
    MBOX_WR(0x14U, cyc_opt);
    MBOX_WR(0x18U, n_naive);
    MBOX_WR(0x1CU, n_opt);
    MBOX_WR(0x04U, 0xA0420001U); // Magic FW_DONE tag for MLIR Full-Layer report
    return 0;
}
