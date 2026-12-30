// =============================================================================
// Independent Vector Execution HAL: RVV-CC (Mode-A) & APEX-VPU (Mode-B) (v23)
// -----------------------------------------------------------------------------
// Two independent execution engines sharing only TCDM Port 3 (2:1 Arbiter +
// 16-Entry Owner-Tag FIFO) & 4-Bank Resident LUT-SFU:
//   - RVV-CC (Mode-A, Snitch-controlled, RVD=0, Xssr=1, IRQ19):
//     100% portable PULP RVV 1.0 + Snitch frep/Xssr kernels (RoPE, MoE Top-K).
//   - APEX-VPU (Mode-B, CV32E40X-controlled, 4-Deep Shadow-FIFO, IRQ18):
//     Autonomous Deep-Pipelined Fused Epilogue (RMSNorm / Softmax / SwiGLU) +
//     GEMM Port-C Direct Bypass.
// =============================================================================
#ifndef APEX_VPU_RVV_HAL_H
#define APEX_VPU_RVV_HAL_H

#include <stdint.h>
#include "apex_kernel_api.h"

#define APEX_VPU_LUT_OP_EXP    0U
#define APEX_VPU_LUT_OP_RSQRT  1U
#define APEX_VPU_LUT_OP_SILU   2U
#define APEX_VPU_LUT_OP_GELU   3U

// Mode-A (RVV-CC): Dispatch Snitch RVV 1.0 + Xssr job & independent sync (IRQ19)
static inline __attribute__((always_inline)) void rvv_cc_rvv_dispatch(
    uint16_t tcdm_addr, uint16_t num_beats, uint32_t lut_op)
{
    apex_rvv_cc_doorbell(tcdm_addr, (uint8_t)num_beats, (uint8_t)lut_op);
}

static inline __attribute__((always_inline)) void rvv_cc_sync(void)     { apex_rvv_cc_sync(); }
static inline __attribute__((always_inline)) void rvv_cc_sync_wfe(void) { apex_rvv_cc_sync_wfe(); }

// Legacy alias
static inline __attribute__((always_inline)) void apex_vpu_rvv_dispatch(
    uint16_t tcdm_addr, uint16_t num_beats, uint32_t lut_op)
{
    rvv_cc_rvv_dispatch(tcdm_addr, num_beats, lut_op);
}

// Mode-B (APEX-VPU): Fire-and-Forget 4-Deep Shadow-FIFO Deep-Pipelined Epilogue (IRQ18)
static inline __attribute__((always_inline)) void apex_vpu_ssr_epilogue_push(
    uint32_t src_addr, uint32_t dst_addr, uint32_t num_beats,
    uint32_t lut_op, uint32_t auto_sfu_en)
{
    APEX_MBOX_REG32(0x00U) = ((auto_sfu_en & 1U) << 2) | (lut_op & 3U);
    apex_spatz_ssr_push_stateless(src_addr, dst_addr, num_beats, 1U);
}

#endif // APEX_VPU_RVV_HAL_H
