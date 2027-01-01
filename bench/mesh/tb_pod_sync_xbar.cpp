#include <cassert>
#include <cstdint>
#include <cstdio>
#include "Vapex_pod_sync_xbar.h"
#include "verilated.h"

static void tick(Vapex_pod_sync_xbar* top) {
    top->clk_i = 0; top->eval();
    top->clk_i = 1; top->eval();
}

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    auto* top = new Vapex_pod_sync_xbar;
    top->rst_ni = 0;
    top->l2_inj_valid_i = 0;
    top->tile_wide_rx_ready_i = 0xF;
    for (int i = 0; i < 4; i++) tick(top);
    top->rst_ni = 1;

    // 1) 4 Unicast beats (1 per tile, 1-cycle Group-local latency)
    for (int t = 0; t < 4; t++) {
        top->l2_inj_valid_i = 1;
        top->l2_inj_bcast_i = 0;
        top->l2_inj_dst_x_i = t & 1;
        top->l2_inj_dst_y_i = (t >> 1) & 1;
        top->l2_inj_mask_x_i = 0;
        top->l2_inj_mask_y_i = 0;
        top->l2_inj_data_i[0] = 0x1000 + t;
        tick(top);
        assert((top->tile_wide_rx_valid_o & (1u << t)) != 0);
        assert(top->tile_wide_rx_data_o[t * 16] == static_cast<uint32_t>(0x1000 + t));
    }

    // 2) Full 2x2 XY-Mask Multicast (all 4 tiles simultaneously in 1 cycle)
    top->l2_inj_valid_i = 1;
    top->l2_inj_bcast_i = 1;
    top->l2_inj_mask_x_i = 0x3;
    top->l2_inj_mask_y_i = 0x3;
    top->l2_inj_data_i[0] = 0xCAFEBABE;
    tick(top);
    assert(top->tile_wide_rx_valid_o == 0xF);
    for (int t = 0; t < 4; t++) {
        assert(top->tile_wide_rx_data_o[t * 16] == 0xCAFEBABE);
    }

    // Drain final beat
    top->l2_inj_valid_i = 0;
    tick(top);

    assert(top->perf_l2_inj_beats_o == 5);
    assert(top->perf_ucast_flits_o  == 4);
    assert(top->perf_bcast_flits_o  == 1);
    for (int t = 0; t < 4; t++) assert(top->perf_tile_rx_beats_o[t] == 2);

    std::printf("[POD-SYNC-XBAR PASS] 1-cyc Group Xbar | Inj=5 (Ucast=4, Bcast=1) | All 4 tiles rx=2 beats\n");
    delete top;
    return 0;
}
