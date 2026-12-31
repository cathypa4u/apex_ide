// =============================================================================
// APEX-LLM v50: 4-Tile Shared-Weight LLM Broadcast Benchmark (Real FlooNoC)
// -----------------------------------------------------------------------------
// All 4 tiles concurrently execute a shared-weight 1-Layer LLM APEX-CMD ring
// (Q/K/V + O-proj + FFN Gate/Up/Down: 8x xDMA weight loads + 8x GEMM ops)
// with 1-Write Doorbell APEX-CMD + FractalSync 2x2 barrier at completion.
// Driven via real upstream `FondazioneChipsIT/FlooNoC` (4x `floo_router`) in:
//   - FLOONOC_UNICAST   (4x sequential L2 weight injections)
//   - FLOONOC_BROADCAST (1x XY-mask hardware multicast injection)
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

static inline uint32_t get_cyc(void) { return MBOX_RD(0x0CU); }
static inline void     sync_all(void){ while (MBOX_RD(0x08U) != 0U) {} }

static apex_cmd_256_t g_ring[32];

static inline void emit_xdma_byp(uint32_t* n, uint32_t l2, uint32_t l1, uint16_t beats, uint8_t byp_dst) {
    apex_cmd_256_t* c = &g_ring[(*n)++];
    uint32_t flg = apex_cmd_pack_flags(APEX_CH_L2_AXI4, APEX_CH_TCDM,
                                       byp_dst ? APEX_CH_BYPASS_XDMA_B : APEX_CH_TCDM,
                                       0, 0, 0, 0, 1);
    c->header    = apex_cmd_pack_header(APEX_FU_XDMA, 0, 0, APEX_EVT_XDMA, 0, flg);
    c->addr_a_lo = l2; c->addr_a_hi = 0U; c->addr_b = 0U; c->addr_c = l1;
    c->dims_mnk  = ((uint32_t)beats << 20);
    c->loop_3d4d = 0U; c->strides = 0U;
}

static inline void emit_gemm(uint32_t* n, uint32_t pa, uint32_t pb, uint32_t pc, uint8_t ks, uint8_t byp_b, uint8_t wait_evt) {
    apex_cmd_256_t* c = &g_ring[(*n)++];
    uint32_t flg = apex_cmd_pack_flags(APEX_CH_TCDM,
                                       byp_b ? APEX_CH_BYPASS_XDMA_B : APEX_CH_TCDM,
                                       APEX_CH_TCDM, 0, 0, 0, 0, 1);
    c->header    = apex_cmd_pack_header(APEX_FU_GEMM, 0, wait_evt, APEX_EVT_GEMM, 0, flg);
    c->addr_a_lo = pa; c->addr_a_hi = 0U; c->addr_b = pb; c->addr_c = pc;
    c->dims_mnk  = (64U << 20) | (128U << 8) | ks;
    c->loop_3d4d = 0U; c->strides = 0U;
}

int main(void) {
    GEMM_WR(0x20U, 0x2U); XDMA_WR(0x20U, 0x2U); VPU_WR(0x40U, 0x8U);
    apex_gemm_dpe_set_mode(0U, 0x00FFU);
    XDMA_WR(0x0CU, 64U); VPU_WR(0x04U, 128U); VPU_WR(0x14U, 128U);
    GEMM_WR(0x1CU, (1U << 16) | (1U << 8) | 1U);

    // 8 shared weight tensors x 32 beats = 256 beats/tile (1024 beats total in Unicast, 256 in Broadcast!)
    uint32_t n = 0;
    for (int i = 0; i < 8; ++i) {
        emit_xdma_byp(&n, 0x81000000U + (uint32_t)(i * 0x2000U), 0x4100U + (uint32_t)((i & 1) * 0x880U), 32U, 0U);
        emit_gemm(&n, 0x1000U + (uint32_t)((i & 3) * 0x480U), 0x4100U + (uint32_t)((i & 1) * 0x880U),
                  0x2000U + (uint32_t)((i & 3) * 0x480U), 4U, 0U, APEX_EVT_XDMA);
    }

    MBOX_WR(0x50U, 1U);
    MBOX_WR(0x40U, (uint32_t)(uintptr_t)g_ring);
    uint32_t t0 = get_cyc();
    MBOX_WR(0x44U, n); // 1-Write Doorbell!
    sync_all();
    uint32_t dt = get_cyc() - t0;

    MBOX_WR(0x10U, dt);
    MBOX_WR(0x14U, dt);
    MBOX_WR(0x18U, 1U);
    MBOX_WR(0x1CU, 1U);
    MBOX_WR(0x04U, 1U); // FW_DONE -> triggers FractalSync 2x2 barrier!
    return 0;
}
