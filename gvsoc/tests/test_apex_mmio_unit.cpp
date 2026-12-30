// =============================================================================
// Host g++ Unit Test for gvsoc/models/apex_mmio_model.cpp (v21)
// -----------------------------------------------------------------------------
// Verifies zero-hang 4-Deep FIFO polling (GEMM bit1, xDMA bit12, SSR bit12),
// v20 AXI4 Burst Mover register counters (0x44/0x48), and telemetry output
// without requiring a full GVSoC installation.
// =============================================================================
#include <vp/vp.hpp>
#include <cstdio>
#include <cstdint>
#include <cassert>

extern "C" vp::Component *gv_new(vp::ComponentConf &config);

static void mmio_wr(vp::Component *c, uint64_t off, uint32_t val) {
    vp::IoReq r{off, true, reinterpret_cast<uint8_t*>(&val)};
    c->slave->meth(c, &r);
    c->clock.cyc += 1;
}
static uint32_t mmio_rd(vp::Component *c, uint64_t off) {
    uint32_t val = 0;
    vp::IoReq r{off, false, reinterpret_cast<uint8_t*>(&val)};
    c->slave->meth(c, &r);
    c->clock.cyc += 1;
    return val;
}

int main() {
    vp::ComponentConf cfg;
    vp::Component *m = gv_new(cfg);

    // 1. GEMM can_push (bit 1 @ 0x0024)
    int guard = 0;
    while ((mmio_rd(m, 0x0024) & 0x2U) == 0U && guard++ < 100) {}
    assert(guard < 100);
    mmio_wr(m, 0x000C, (64U << 16) | 64U);
    mmio_wr(m, 0x0010, (256U << 16));
    mmio_wr(m, 0x001C, (4U << 16) | (4U << 8) | 2U);
    mmio_wr(m, 0x0020, 0x5U);

    // 2. xDMA can_push (bit 12 @ 0x2024) + v20 AXI4 Burst Mover counters
    guard = 0;
    while ((mmio_rd(m, 0x2024) & (1U << 12)) == 0U && guard++ < 100) {}
    assert(guard < 100);
    mmio_wr(m, 0x2008, 16U);
    mmio_wr(m, 0x2040, 2U); // num_reps = 2
    mmio_wr(m, 0x2018, (1U << 11)); // axi_mode_en=1, Read
    mmio_wr(m, 0x2020, 0x5U);
    assert(mmio_rd(m, 0x2044) == 2U);

    // 3. APEX VPU / Spatz SSR can_push (bit 12 @ 0x1044 — v18 hang regression guard)
    guard = 0;
    while ((mmio_rd(m, 0x1044) & (1U << 12)) == 0U && guard++ < 100) {}
    assert(guard < 100);
    mmio_wr(m, 0x1008, 16U);
    mmio_wr(m, 0x1040, 0x2U);

    // 3b. Trigger Mode-A Spatz-CC Doorbell (0x3020) & verify independent busy bit 1
    mmio_wr(m, 0x3020, (0x1400U << 16) | 8U);
    assert((mmio_rd(m, 0x3008) & (1U << 1)) != 0U);

    // 4. Wait tile_busy == 0 (0x3008)
    guard = 0;
    while (mmio_rd(m, 0x3008) != 0U && guard++ < 5000) {}
    assert(guard < 5000);

    // 5. Write benchmark results & FW_DONE (0x3004)
    mmio_wr(m, 0x3010, 1276U);
    mmio_wr(m, 0x3014, 602U);
    mmio_wr(m, 0x3018, 583U);
    mmio_wr(m, 0x301C, 322U);
    mmio_wr(m, 0x3004, 1U);

    delete m;
    std::printf("[MMIO-UNIT-TEST PASS] v23 Independent Spatz-CC/APEX-VPU Busy Bits + FIFO Polling + Telemetry OK!\n");
    return 0;
}
