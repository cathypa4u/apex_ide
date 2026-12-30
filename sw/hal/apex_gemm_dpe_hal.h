// =============================================================================
// APEX-GEMM v27: Configurable N x (IN_ROW, DP_LEN, OUT_COL) Block-DPE SW HAL
//   - Supports Decode Per-Block Clock-Gating (blk_active_mask)
//   - Supports Direct Bypass #2 512b -> 1024b 2-Beat Packing (MBOX+0x00 bit 3)
//   - Supports both Bare-Metal RV32IMC and Host Cycle-Accurate Bubble Profiler
// =============================================================================
#ifndef APEX_GEMM_DPE_HAL_H
#define APEX_GEMM_DPE_HAL_H

#include <stdint.h>
#include "apex_hybrid_cfg.h"

#ifdef HOST_MMIO_SIM
extern uint32_t host_mmio_read32(uint32_t addr);
extern void     host_mmio_write32(uint32_t addr, uint32_t val);
#define APEX_MMIO_RD32(addr)      host_mmio_read32((uint32_t)(addr))
#define APEX_MMIO_WR32(addr, val) host_mmio_write32((uint32_t)(addr), (uint32_t)(val))
#else
#define APEX_MMIO_RD32(addr)      (*(volatile uint32_t *)(addr))
#define APEX_MMIO_WR32(addr, val) (*(volatile uint32_t *)(addr) = (uint32_t)(val))
#endif

#define APEX_GEMM_DPE_REG_CTRL       (APEX_GEMM_MMIO_BASE + 0x50UL)
#define APEX_GEMM_DPE_REG_GEOM       (APEX_GEMM_MMIO_BASE + 0x54UL)
#define APEX_GEMM_DPE_REG_GATED_CYC  (APEX_GEMM_MMIO_BASE + 0x58UL)
#define APEX_GEMM_DPE_REG_ACT_CYC    (APEX_GEMM_MMIO_BASE + 0x5CUL)

// Set Block-DPE Dual-Mode & Per-Block Clock-Gating Mask
//   decode_bcast_en : 0=Prefill Act-Stationary, 1=Decode GEMV M=1..4 Broadcast
//   blk_active_mask : bitmask of active blocks (e.g., 0xFF=all 8, 0x01=1/8 -> 87.5% power save)
static inline void apex_gemm_dpe_set_mode(uint8_t decode_bcast_en, uint16_t blk_active_mask) {
    uint32_t val = ((uint32_t)(blk_active_mask & 0xFFFFU) << 8) |
                   ((uint32_t)(decode_bcast_en & 1U));
    APEX_MMIO_WR32(APEX_GEMM_DPE_REG_CTRL, val);
}

// Configure APEX-VPU LUT op, auto-SFU, and v27 Bypass #2 512b->1024b 2-beat Packing
static inline void apex_vpu_set_bypass_ctrl(uint8_t lut_op, uint8_t auto_sfu_en, uint8_t pack_2beat_en) {
    uint32_t val = ((uint32_t)(pack_2beat_en & 1U) << 3) |
                   ((uint32_t)(auto_sfu_en   & 1U) << 2) |
                   ((uint32_t)(lut_op        & 3U));
    APEX_MMIO_WR32(0x00103000UL, val);
}

static inline uint32_t apex_gemm_dpe_get_gated_blk_cyc(void) {
    return APEX_MMIO_RD32(APEX_GEMM_DPE_REG_GATED_CYC);
}

#endif // APEX_GEMM_DPE_HAL_H
