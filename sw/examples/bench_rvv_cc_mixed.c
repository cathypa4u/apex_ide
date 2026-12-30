// =============================================================================
// APEX-LLM v38 Mixed RVV-CC (Mode A) + APEX-VPU (Mode B) Concurrent Benchmark
// -----------------------------------------------------------------------------
// Demonstrates 0-cycle dynamic sharing of 1024-bit TCDM Port 3 and 4-Bank
// Resident LUT-SFU between Mode-A RVV-CC (CV32 + Spatz-VPU, no FP64) and
// Mode-B APEX-VPU (SSR Streamer + Fused Epilogue) via APEX-CMD v38.
// =============================================================================
#include <stdint.h>
#include "../hal/apex_kernel_api.h"
#include "../hal/apex_cmd_isa.h"

#define MBOX_WR(off, v) (*(volatile uint32_t*)(0x00103000UL + (off)) = (v))
#define MBOX_RD(off)    (*(volatile uint32_t*)(0x00103000UL + (off)))

static apex_cmd_256_t g_mixed_ring[16];

int main(void) {
    // Load & register custom RVV-CC microkernel (fn_id = 5) into 16 KB Shared I-Cache
    MBOX_WR(APEX_RVV_CC_IBUF_ADDR_OFF, 0x200U);
    for (uint32_t i = 0; i < 4U; ++i)
        MBOX_WR(APEX_RVV_CC_IBUF_DATA_OFF, 0x02007057U + i);
    MBOX_WR(APEX_RVV_CC_REG_FN_OFF, apex_rvv_cc_pack_reg_fn(5U, 1U, 0x200U));

    // Serialized baseline (Mode B -> sync -> Mode A -> sync)
    uint32_t t0 = apex_cycles();
    for (uint32_t i = 0; i < 4U; ++i) {
        apex_spatz_cfg_t ep = APEX_SPATZ_CFG_INIT;
        ep.src_addr = 0x0000U + i * 0x200U;
        ep.dst_addr = 0x0800U + i * 0x200U;
        ep.beats    = 8U;
        ep.fused_op = SPATZ_FUSED_RMSNORM;
        ep.fmt      = SPATZ_FMT_BF16;
        ep.lut_bank = 3U;
        apex_spatz_submit(&ep);
        apex_tile_sync();
        apex_rvv_cc_doorbell((uint16_t)(0x1000U + i * 0x200U), 8U, 0U);
        apex_tile_sync();
    }
    uint32_t cyc_serial = apex_cycles() - t0;

    // Concurrent APEX-CMD v38 4-Way Split-Queue execution (Mode B || Mode A)
    uint32_t n = 0;
    for (uint32_t i = 0; i < 4U; ++i) {
        apex_cmd_256_t* cv = &g_mixed_ring[n++];
        cv->header    = apex_cmd_pack_header(APEX_FU_VPU_SSR, 1U, 0U, APEX_EVT_VPU, 0U, 0U);
        cv->addr_a_lo = 0x0000U + i * 0x200U; cv->addr_c = 0x0800U + i * 0x200U;
        cv->dims_mnk  = (8U << 20); cv->loop_3d4d = 0U; cv->strides = 0U;

        apex_cmd_256_t* cr = &g_mixed_ring[n++];
        cr->header    = apex_cmd_pack_header(APEX_FU_RVV_CC, 0U, 0U, APEX_EVT_RVV_CC, 0U, 0U);
        cr->addr_a_lo = 0x1000U + i * 0x200U; cr->addr_b = 0U; cr->addr_c = 0U;
        cr->dims_mnk  = (8U << 20) | 5U; // custom fn_id=5
        cr->loop_3d4d = 0U; cr->strides = 0U;
    }

    MBOX_WR(0x50U, 1U);
    MBOX_WR(0x40U, (uint32_t)(uintptr_t)g_mixed_ring);
    uint32_t t1 = apex_cycles();
    MBOX_WR(0x44U, n);
    apex_tile_sync();
    uint32_t cyc_concurrent = apex_cycles() - t1;

    MBOX_WR(0x10U, cyc_serial);
    MBOX_WR(0x14U, cyc_concurrent);
    return 0xA038CAFE;
}
