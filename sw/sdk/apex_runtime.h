// =============================================================================
// APEX-LLM v51 Bare-Metal Software Runtime SDK Header (`sw/sdk/apex_runtime.h`)
// -----------------------------------------------------------------------------
// Clean runtime API consumed by every model compiled via `apex-cc`:
//   - apex_rt_init()
//   - apex_rt_run_ring(ring, n_cmds, phase_id)
//   - apex_rt_finish(r0, r1, r2, r3)
// =============================================================================
#ifndef APEX_RUNTIME_H
#define APEX_RUNTIME_H

#include <stdint.h>
#include "../hal/apex_hybrid_cfg.h"
#include "../hal/apex_gemm_dpe_hal.h"
#include "../hal/apex_cmd_isa.h"

#define APEX_RT_GEMM_BASE   (0x00100000UL)
#define APEX_RT_VPU_BASE    (0x00101000UL)
#define APEX_RT_XDMA_BASE   (0x00102000UL)
#define APEX_RT_MBOX_BASE   (0x00103000UL)
#define APEX_RT_EVT_BASE    (0x001030D0UL)  // evtu_cfg_req: obi_s_req_w[1] && addr[7:4]==4'hD

#define APEX_RT_GEMM_WR(off, v) (*(volatile uint32_t*)(APEX_RT_GEMM_BASE + (off)) = (v))
#define APEX_RT_VPU_WR(off, v)  (*(volatile uint32_t*)(APEX_RT_VPU_BASE  + (off)) = (v))
#define APEX_RT_XDMA_WR(off, v) (*(volatile uint32_t*)(APEX_RT_XDMA_BASE + (off)) = (v))
#define APEX_RT_MBOX_WR(off, v) (*(volatile uint32_t*)(APEX_RT_MBOX_BASE + (off)) = (v))
#define APEX_RT_MBOX_RD(off)    (*(volatile uint32_t*)(APEX_RT_MBOX_BASE + (off)))
#define APEX_RT_EVT_RD(off)     (*(volatile uint32_t*)(APEX_RT_EVT_BASE  + (off)))

static inline uint32_t apex_rt_cycles(void) {
    return APEX_RT_MBOX_RD(0x0CU);
}

// MAGIA Event-Unit WFE wait (reads real mapped event_unit_top pending reg at 0x001030D4)
static inline void apex_rt_sync_wfe(void) {
#if defined(APEX_RT_USE_WFE) && (APEX_RT_USE_WFE == 1)
    while (APEX_RT_MBOX_RD(0x08U) != 0U) {
        volatile uint32_t evt = APEX_RT_EVT_RD(0x04U);
        (void)evt;
    }
#else
    while (APEX_RT_MBOX_RD(0x08U) != 0U) {}
#endif
}

static inline void apex_rt_sync_all(void) {
    apex_rt_sync_wfe();
}

static inline void apex_rt_init(void) {
    APEX_RT_GEMM_WR(0x20U, 0x2U);
    APEX_RT_XDMA_WR(0x20U, 0x2U);
    APEX_RT_VPU_WR(0x40U,  0x8U);
    apex_gemm_dpe_set_mode(0U, 0x00FFU);
    APEX_RT_XDMA_WR(0x0CU, 64U);
    APEX_RT_VPU_WR(0x04U,  128U);
    APEX_RT_VPU_WR(0x14U,  128U);
    APEX_RT_GEMM_WR(0x1CU, (1U << 16) | (1U << 8) | 1U);
}

static inline uint32_t apex_rt_run_ring(apex_cmd_256_t* ring, uint32_t n_cmds, uint32_t phase_id) {
    apex_rt_init();
    APEX_RT_MBOX_WR(0x50U, 1U);
    APEX_RT_MBOX_WR(0x40U, (uint32_t)(uintptr_t)ring);
    APEX_RT_MBOX_WR(0x38U, phase_id);
    uint32_t t0 = apex_rt_cycles();
    APEX_RT_MBOX_WR(0x44U, n_cmds);
    apex_rt_sync_all();
    uint32_t dt = apex_rt_cycles() - t0;
    APEX_RT_MBOX_WR(0x38U, 0U);
    return dt;
}

static inline void apex_rt_finish(uint32_t r0, uint32_t r1, uint32_t r2, uint32_t r3) {
    APEX_RT_MBOX_WR(0x10U, r0);
    APEX_RT_MBOX_WR(0x14U, r1);
    APEX_RT_MBOX_WR(0x18U, r2);
    APEX_RT_MBOX_WR(0x1CU, r3);
    APEX_RT_MBOX_WR(0x04U, 0xA0420002U);  // Magic FW_DONE tag for ONNX-MLIR report
}

#endif // APEX_RUNTIME_H
