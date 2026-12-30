// =============================================================================
// APEX-LLM v40 End-to-End Real RVV 1.0 Binary Execution Test (Dual-CV32E40X)
// -----------------------------------------------------------------------------
// Verifies full integration of APEX-CMD v40 + Improved RVV-CC (Core 1 CV32E40X
// + 1 KB L0 I-Buffer + 16 KB Shared I-Cache + CV-X-IF -> Spatz VPU Adapter):
//   1. Main CV32 (Core 0) loads real RV32I + RVV 1.0 binary microkernels into
//      Tile Shared I-Cache (0x8000_3000+, isolated from Core 0 firmware).
//   2. Enables Core 1 (`sw_cv32_en = 1`, invalidating L0 so cold fetches miss
//      L0 -> hit Shared I-Cache Port 1 -> refill 1 KB L0 -> 100% L0 loop hits).
//   3. Dispatches 3 workloads via APEX-CMD 4-Way Split-Queue Ring Buffer:
//        - Phase 1: Kernel A — RVV 1.0 SAXPY (`vsetvli e16,m4` + `vle16` + `vfmacc` + `vse16`)
//        - Phase 2: Kernel B — RVV 1.0 RoPE + Resident 4-Bank LUT-SFU (`custom-0`)
//        - Phase 3: Concurrent APEX-CMD — GEMM (DPE) || xDMA || Core 1 RVV 1.0 Binary
//   4. Reads HW telemetry (`perf_xif_issued`, `perf_l0_hits`, `perf_icache_hits`).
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

static inline uint32_t get_cyc(void)            { return MBOX_RD(0x0CU); }
static inline void     prof_phase(uint32_t ph)  { MBOX_WR(0x38U, ph); }
static inline void     sync_all(void)           { while (MBOX_RD(0x08U) != 0U) {} }

static const uint32_t g_core1_rvv_binary[26] = {
    0x00103537U, // [ 0] lui   a0, 0x00103        # RVV-CC local cmd mailbox
    0x00852283U, // [ 1] lw    t0, 8(a0)          # loop_wait: read q_cnt
    0xFE028EE3U, // [ 2] beq   t0, x0, loop_wait  # spin until APEX-CMD arrives
    0x00052403U, // [ 3] lw    s0, 0(a0)          # s0 = base TCDM addr
    0x00452483U, // [ 4] lw    s1, 4(a0)          # s1 = (fn_id<<8) | beats
    0x0FF4F313U, // [ 5] andi  t1, s1, 0xFF       # t1 = beats
    0x0084D393U, // [ 6] srli  t2, s1, 8          # t2 = fn_id
    0x00100E13U, // [ 7] addi  t3, x0, 1          # compare fn_id == 1
    0x03C38263U, // [ 8] beq   t2, t3, rope_lut   # dispatch fn_id=1 -> RoPE+LUT
    0x00A37E57U, // [ 9] vsetvli t4, t1, e16, m4  # Kernel A: SAXPY 1-cyc vsetvli
    0x02045007U, // [10] vle16.v v0, (s0)         # saxpy_loop: 1024b VLSU load
    0xB2005457U, // [11] vfmacc.vf v8, f0, v0     # Spatz VPU vector FMA
    0x02045427U, // [12] vse16.v v8, (s0)         # 1024b VLSU store
    0x08040413U, // [13] addi  s0, s0, 128        # advance 128B (1024b)
    0xFFF30313U, // [14] addi  t1, t1, -1         # beats--
    0xFE0316E3U, // [15] bne   t1, x0, saxpy_loop # loop while beats > 0
    0x0200006FU, // [16] jal   x0, done_job       # -> done_job
    0x00937E57U, // [17] vsetvli t4, t1, e16, m2  # Kernel B: RoPE+LUT 1-cyc vsetvli
    0x02045007U, // [18] vle16.v v0, (s0)         # rope_loop: 1024b VLSU load
    0x0000100BU, // [19] custom0 lut_op=1         # Resident 4-Bank LUT-SFU
    0x02045027U, // [20] vse16.v v0, (s0)         # 1024b VLSU store
    0x08040413U, // [21] addi  s0, s0, 128        # advance 128B
    0xFFF30313U, // [22] addi  t1, t1, -1         # beats--
    0xFE0316E3U, // [23] bne   t1, x0, rope_loop  # loop while beats > 0
    0x0E052E23U, // [24] sw    x0, 0xFC(a0)       # done_job: 1-cyc RVV_CC_DONE credit
    0xFA1FF06FU, // [25] jal   x0, loop_wait      # wait next APEX-CMD
};

static apex_cmd_256_t g_ring[8];

static void run_cmd_ring(uint32_t n_cmds, uint32_t phase_id) {
    MBOX_WR(0x50U, 1U);
    MBOX_WR(0x40U, (uint32_t)(uintptr_t)g_ring);
    prof_phase(phase_id);
    MBOX_WR(0x44U, n_cmds);
    sync_all();
    prof_phase(0U);
}

int main(void) {
    GEMM_WR(0x20U, 0x2U); XDMA_WR(0x20U, 0x2U); VPU_WR(0x40U, 0x8U);
    apex_gemm_dpe_set_mode(0U, 0x00FFU);
    XDMA_WR(0x0CU, 64U); VPU_WR(0x04U, 128U); VPU_WR(0x14U, 128U);
    GEMM_WR(0x1CU, (1U << 16) | (1U << 8) | 1U);

    // 1. Preload real RV32I + RVV 1.0 binary into Shared I-Cache (0x8000_3000+)
    MBOX_WR(APEX_RVV_CC_IBUF_ADDR_OFF, 0U);
    for (uint32_t i = 0; i < 26U; ++i) {
        MBOX_WR(APEX_RVV_CC_IBUF_DATA_OFF, g_core1_rvv_binary[i]);
    }

    // 2. Enable Dedicated Core 1 (RVV-CC CV32E40X + CV-X-IF -> Spatz Adapter)
    MBOX_WR(APEX_RVV_CC_STATUS_OFF, 0x80000000U); // bit31 = sw_cv32_en_q = 1

    // 3. Phase 1: Kernel A — Real RVV 1.0 SAXPY (LMUL=4, 8 vector beats) via APEX-CMD
    g_ring[0].header    = apex_cmd_pack_header(APEX_FU_RVV_CC, 0, 0, APEX_EVT_RVV_CC, 0, 0);
    g_ring[0].addr_a_lo = 0x2000U; g_ring[0].addr_b = 0U; g_ring[0].addr_c = 0U;
    g_ring[0].dims_mnk  = (8U << 20) | 0U; // 8 beats, fn_id=0 (SAXPY)
    g_ring[0].loop_3d4d = 0U; g_ring[0].strides = 0U;
    run_cmd_ring(1U, 1U);

    // 4. Phase 2: Kernel B — Real RVV 1.0 RoPE + Resident 4-Bank LUT-SFU (8 beats)
    g_ring[0].header    = apex_cmd_pack_header(APEX_FU_RVV_CC, 1, 0, APEX_EVT_RVV_CC, 0, 0);
    g_ring[0].addr_a_lo = 0x2800U; g_ring[0].addr_b = 0U; g_ring[0].addr_c = 0U;
    g_ring[0].dims_mnk  = (8U << 20) | 1U; // 8 beats, fn_id=1 (RoPE + LUT)
    g_ring[0].loop_3d4d = 0U; g_ring[0].strides = 0U;
    run_cmd_ring(1U, 2U);

    // 5. Phase 3: Concurrent 4-Way Split-Queue (GEMM || xDMA || Core 1 RVV SAXPY + RoPE)
    uint32_t t0 = get_cyc();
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
        c->header    = apex_cmd_pack_header(APEX_FU_XDMA, 0, 0, APEX_EVT_XDMA, 0, 0);
        c->addr_a_lo = 0x81000000U; c->addr_b = 0U; c->addr_c = 0x4800U;
        c->dims_mnk  = (16U << 20);
        c->loop_3d4d = 0U; c->strides = 0U;
    }
    {
        apex_cmd_256_t* c = &g_ring[n++];
        c->header    = apex_cmd_pack_header(APEX_FU_RVV_CC, 0, 0, APEX_EVT_RVV_CC, 0, 0);
        c->addr_a_lo = 0x3000U; c->addr_b = 0U; c->addr_c = 0U;
        c->dims_mnk  = (8U << 20) | 0U; // SAXPY on Core 1 concurrently with GEMM & xDMA!
        c->loop_3d4d = 0U; c->strides = 0U;
    }
    {
        apex_cmd_256_t* c = &g_ring[n++];
        c->header    = apex_cmd_pack_header(APEX_FU_RVV_CC, 1, APEX_EVT_RVV_CC, APEX_EVT_RVV_CC, 0, 0);
        c->addr_a_lo = 0x3400U; c->addr_b = 0U; c->addr_c = 0U;
        c->dims_mnk  = (8U << 20) | 1U; // Chained RoPE+LUT after SAXPY credit!
        c->loop_3d4d = 0U; c->strides = 0U;
    }
    run_cmd_ring(n, 3U);
    uint32_t conc_cyc = get_cyc() - t0;

    // 6. Read Hardware Telemetry Counters from Shared I-Cache, L0 I-Buffer & CV-X-IF Adapter
    uint32_t icache_hits = MBOX_RD(0x80U);
    uint32_t l0_hits     = MBOX_RD(0x88U);
    uint32_t xif_issued  = MBOX_RD(0x8CU);

    MBOX_WR(0x10U, xif_issued);   // bench_res0: Real RVV 1.0 ops issued via CV-X-IF
    MBOX_WR(0x14U, l0_hits);      // bench_res1: Core 1 1KB L0 I-Buffer Hits
    MBOX_WR(0x18U, icache_hits);  // bench_res2: Tile 16KB Shared I-Cache Hits
    MBOX_WR(0x1CU, conc_cyc);     // bench_res3: Concurrent GEMM||xDMA||RVV-CC cycles
    MBOX_WR(0x04U, 0xA0400001U);  // Magic FW_DONE tag for RVV-CC Binary E2E report
    return 0;
}
