// =============================================================================
// APEX-LLM v38 4-Tile (2x2 Mesh, 65.54 TOPS @ 1 GHz) Parallel APEX-CMD Firmware
// -----------------------------------------------------------------------------
// Demonstrates v38 4-Way Split-Queue OoO Issue + Parallel FU Sockets + RVV-CC:
//   - Compares Direct-MMIO SW dispatch vs 1-Write Doorbell APEX-CMD v38
//   - Exercises 3D/4D HW Loop GEMM, PagedAttention Page-Walker, MoE Top-2
//     Indirect Dispatch (Bypass #1 + #2), and RVV-CC Microkernel Execution
//   - Synchronizes all 4 tiles via FractalSync hardware barrier tree
// =============================================================================
#include <stdint.h>
#include "../hal/apex_hybrid_cfg.h"
#include "../hal/apex_gemm_dpe_hal.h"
#include "../hal/apex_cmd_isa.h"

#define GEMM_WR(off, v) (*(volatile uint32_t*)(0x00100000UL + (off)) = (v))
#define GEMM_RD(off)    (*(volatile uint32_t*)(0x00100000UL + (off)))
#define VPU_WR(off, v)  (*(volatile uint32_t*)(0x00101000UL + (off)) = (v))
#define VPU_RD(off)     (*(volatile uint32_t*)(0x00101000UL + (off)))
#define XDMA_WR(off, v) (*(volatile uint32_t*)(0x00102000UL + (off)) = (v))
#define XDMA_RD(off)    (*(volatile uint32_t*)(0x00102000UL + (off)))
#define MBOX_WR(off, v) (*(volatile uint32_t*)(0x00103000UL + (off)) = (v))
#define MBOX_RD(off)    (*(volatile uint32_t*)(0x00103000UL + (off)))

static inline uint32_t get_cyc(void)     { return MBOX_RD(0x0CU); }
static inline uint32_t get_tile_id(void) { uint32_t id; __asm__ volatile ("csrr %0, mhartid" : "=r"(id)); return id & 0x3U; }
static inline void sync_all(void)        { while (MBOX_RD(0x08U) != 0U) {} }

static void sw_push_gemm(uint32_t a, uint32_t b, uint32_t c, uint8_t byp_b, uint8_t byp_c) {
    while ((GEMM_RD(0x24U) & 0x2U) == 0U) {}
    GEMM_WR(0x00U, a); GEMM_WR(0x04U, b); GEMM_WR(0x08U, c);
    GEMM_WR(0x0CU, (64U << 16) | 128U);
    GEMM_WR(0x10U, (128U << 16) | (1U << 8) | 26U);
    GEMM_WR(0x4CU, ((uint32_t)byp_c << 5) | (uint32_t)byp_b);
    GEMM_WR(0x20U, 0x5U);
}

static void sw_push_xdma(uint32_t l2, uint32_t l1, uint32_t beats, uint32_t ctrl) {
    while ((XDMA_RD(0x24U) & (1U << 12)) == 0U) {}
    XDMA_WR(0x00U, l2); XDMA_WR(0x04U, l1); XDMA_WR(0x08U, beats);
    XDMA_WR(0x18U, ctrl); XDMA_WR(0x20U, 0x5U);
}

static void sw_push_vpu(uint32_t src, uint32_t dst, uint32_t beats, uint8_t op) {
    while ((VPU_RD(0x44U) & (1U << 12)) == 0U) {}
    MBOX_WR(0x00U, (1U << 3) | (1U << 2) | (op & 3U));
    VPU_WR(0x00U, src); VPU_WR(0x08U, beats);
    VPU_WR(0x10U, dst); VPU_WR(0x18U, beats);
    VPU_WR(0x40U, 0x3U);
}

static apex_cmd_256_t g_ring[16];
static uint32_t       g_pages[8];
static uint32_t       g_moe[8];

int main(void) {
    uint32_t tid = get_tile_id();
    GEMM_WR(0x20U, 0x2U); XDMA_WR(0x20U, 0x2U); VPU_WR(0x40U, 0x8U);
    apex_gemm_dpe_set_mode(0U, 0x00FFU);
    XDMA_WR(0x0CU, 64U); VPU_WR(0x04U, 128U); VPU_WR(0x14U, 128U);
    GEMM_WR(0x1CU, (1U << 16) | (1U << 8) | 1U);

    // Register extensible RVV-CC microkernel (fn_id = 4) in 16 KB Shared I-Cache
    MBOX_WR(APEX_RVV_CC_IBUF_ADDR_OFF, 0xF00U);
    MBOX_WR(APEX_RVV_CC_IBUF_DATA_OFF, 0x02007057U);
    MBOX_WR(APEX_RVV_CC_REG_FN_OFF, apex_rvv_cc_pack_reg_fn(4U, 0U, 0xF00U));

    for (int i = 0; i < 4; ++i) g_pages[i] = (tid * 16U) + (uint32_t)(i * 3 + 1);
    for (int e = 0; e < 8; ++e) {
        uint16_t sc = ((uint32_t)e == tid || (uint32_t)e == (tid + 4U)) ? 0x3C00U : 0x0000U;
        g_moe[e] = ((uint32_t)sc << 16) | (uint32_t)e;
    }

    // Pre-compile 4-Tile v38 APEX-CMD Ring (4 descriptors -> 13 FU ops!)
    uint32_t n = 0;
    {
        apex_cmd_256_t* c = &g_ring[n++];
        uint32_t flg = apex_cmd_pack_flags(APEX_CH_TCDM, APEX_CH_TCDM, APEX_CH_TCDM, 0, 0, 0, 0, 1);
        c->header    = apex_cmd_pack_header(APEX_FU_GEMM, 0, 0, APEX_EVT_GEMM, 0, flg);
        c->addr_a_lo = 0x1000U; c->addr_b = 0x4000U; c->addr_c = 0x2000U;
        c->dims_mnk  = (64U << 20) | (128U << 8) | 4U;
        c->loop_3d4d = (1U << 24) | (2U << 16) | (1U << 8) | 1U;
        c->strides   = (4U << 22) | (4U << 11) | 4U;
    }
    {
        apex_cmd_256_t* c = &g_ring[n++];
        uint32_t flg = apex_cmd_pack_flags(APEX_CH_L2_AXI4, APEX_CH_TCDM, APEX_CH_TCDM, 0, 0, 0, 1, 1);
        c->header    = apex_cmd_pack_header(APEX_FU_SEQ, APEX_SEQ_PAGED_KV, 0, APEX_EVT_XDMA, 0, flg);
        c->addr_a_lo = 0x83000000U; c->addr_b = (uint32_t)(uintptr_t)g_pages; c->addr_c = 0x4800U;
        c->dims_mnk  = (8U << 20) | (12U << 8);
        c->loop_3d4d = (4U << 24);
        c->strides   = 8U;
    }
    {
        apex_cmd_256_t* c = &g_ring[n++];
        c->header    = apex_cmd_pack_header(APEX_FU_RVV_CC, 0, 0, APEX_EVT_RVV_CC, 0, 0);
        c->addr_a_lo = 0x2000U; c->addr_b = 0U; c->addr_c = 0U;
        c->dims_mnk  = (4U << 20) | 4U; // 4 beats, custom fn_id=4
        c->loop_3d4d = 0U; c->strides = 0U;
    }
    {
        apex_cmd_256_t* c = &g_ring[n++];
        uint32_t flg = apex_cmd_pack_flags(APEX_CH_L2_AXI4, APEX_CH_BYPASS_XDMA_B, APEX_CH_BYPASS_GEMM_C, 0, 0, 0, 1, 1);
        c->header    = apex_cmd_pack_header(APEX_FU_SEQ, APEX_SEQ_MOE_DISPATCH, APEX_EVT_XDMA, APEX_EVT_VPU, 0, flg);
        c->addr_a_lo = 0x84000000U; c->addr_b = (uint32_t)(uintptr_t)g_moe; c->addr_c = 0x7000U;
        c->dims_mnk  = (16U << 20) | (14U << 8) | 4U;
        c->loop_3d4d = (8U << 24);
    }

    // Phase A: Direct-MMIO Baseline
    MBOX_WR(0x50U, 1U);
    uint32_t t0 = get_cyc();
    const uint32_t c_w4  = (1U << 10) | (1U << 5) | (2U << 2);
    const uint32_t c_kv8 = (1U << 10) | (1U << 6) | (1U << 5) | (2U << 2);
    for (int m = 0; m < 2; ++m)
        sw_push_gemm(0x1000U + m * 256U, 0x4000U + m * 256U, 0x2000U + m * 256U, 0U, 0U);
    for (int p = 0; p < 4; ++p)
        sw_push_xdma(0x83000000U + (g_pages[p] << 12), 0x4800U + p * 512U, 8U, c_kv8);
    MBOX_WR(0x20U, (0x2000U << 16) | 4U);
    for (int e = 0; e < 8; ++e) {
        uint32_t entry = g_moe[e];
        if ((entry >> 16) != 0U) {
            uint32_t eid = entry & 0xFFFFU;
            sw_push_xdma(0x84000000U + (eid << 14), 0x4180U, 16U, c_w4);
            sw_push_gemm(0x7000U, 0x4180U, 0x7800U, 1U, 1U);
            sw_push_vpu (0x7800U, 0x8000U, 8U, 2U);
        }
    }
    sync_all();
    uint32_t base_cyc  = get_cyc() - t0;
    uint32_t base_mmio = MBOX_RD(0x5CU);

    // Phase B: v38 APEX-CMD 4-Way Split-Queue + Parallel FU Sockets
    MBOX_WR(0x50U, 1U);
    MBOX_WR(0x40U, (uint32_t)(uintptr_t)g_ring);
    uint32_t t1 = get_cyc();
    MBOX_WR(0x44U, n);
    sync_all();
    uint32_t v38_cyc  = get_cyc() - t1;
    uint32_t v38_mmio = MBOX_RD(0x5CU) + MBOX_RD(0x60U);

    MBOX_WR(0x10U, base_cyc);
    MBOX_WR(0x14U, v38_cyc);
    MBOX_WR(0x18U, base_mmio);
    MBOX_WR(0x1CU, v38_mmio);

    MBOX_WR(0x04U, 1U); // Signal FW_DONE -> triggers 4-Tile Hardware FractalSync!
    return 0xA0380000 | (int)tid;
}
