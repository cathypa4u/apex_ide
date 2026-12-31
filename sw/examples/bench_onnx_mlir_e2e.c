// =============================================================================
// APEX-LLM v42: ONNX Model -> 4-Pass MLIR -> Real Dual-CV32E40X RTL E2E Bench
// -----------------------------------------------------------------------------
// Executes ONNX-lowered 256-bit APEX-CMD rings (`sw/generated/onnx_llm_layer_mlir_cmd.h`):
//   - Phase 1: Naive ONNX-MLIR Lowering (TCDM Round-Trip, Explicit RAW Barriers)
//   - Phase 2: v42 Full-Opt Prefill (4-Head Cross-Head Modulo + Attention-Time
//              Weight Prefetch + Dual-Channel xDMA + Bypass #1/#2)
//   - Phase 3: v42 Decode Continuous Batching (M=4) + W2/W3 High-Compression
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

static apex_cmd_256_t g_ring_naive[64];
static apex_cmd_256_t g_ring_opt[64];
static apex_cmd_256_t g_ring_dec[64];

static uint32_t run_ring(apex_cmd_256_t* ring, uint32_t n_cmds, uint32_t phase_id) {
    GEMM_WR(0x20U, 0x2U); XDMA_WR(0x20U, 0x2U); VPU_WR(0x40U, 0x8U);
    apex_gemm_dpe_set_mode(0U, 0x00FFU);
    XDMA_WR(0x0CU, 64U); VPU_WR(0x04U, 128U); VPU_WR(0x14U, 128U);
    GEMM_WR(0x1CU, (1U << 16) | (1U << 8) | 1U);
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
    apex_gemm_dpe_set_mode(0U, 0x00FFU);
    XDMA_WR(0x0CU, 64U); VPU_WR(0x04U, 128U); VPU_WR(0x14U, 128U);
    GEMM_WR(0x1CU, (1U << 16) | (1U << 8) | 1U);

    uint32_t n_naive = build_mlir_naive_ring(g_ring_naive);
    uint32_t n_opt   = build_mlir_opt_ring(g_ring_opt);
    uint32_t n_dec   = build_mlir_decode_opt_ring(g_ring_dec);

    uint32_t cyc_naive = run_ring(g_ring_naive, n_naive, 1U);
    uint32_t cyc_opt   = run_ring(g_ring_opt,   n_opt,   2U);
    uint32_t cyc_dec   = run_ring(g_ring_dec,   n_dec,   3U);

    MBOX_WR(0x10U, cyc_naive);
    MBOX_WR(0x14U, cyc_opt);
    MBOX_WR(0x18U, cyc_dec);
    MBOX_WR(0x1CU, n_opt);
    MBOX_WR(0x04U, 0xA0420002U); // Magic FW_DONE tag for ONNX-MLIR v42 E2E report
    return 0;
}
