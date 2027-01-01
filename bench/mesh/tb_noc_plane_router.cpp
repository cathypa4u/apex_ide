#include <cassert>
#include <cstdint>
#include <cstdio>
#include "Vapex_noc_plane_router.h"
#include "verilated.h"

static void tick(Vapex_noc_plane_router* top) {
    top->clk_i = 0; top->eval();
    top->clk_i = 1; top->eval();
}

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    auto* top = new Vapex_noc_plane_router;
    top->rst_ni = 0;
    top->req_valid_i = 0;
    top->p0_ready_i = 1;
    top->p1_ready_i = 1;
    top->cfg_mode_i = 0;
    tick(top); tick(top);
    top->rst_ni = 1;

    // Mode 0: Asymmetric Split (Unicast -> P0, Collective -> P1)
    top->cfg_mode_i = 0;
    top->req_valid_i = 1;
    top->req_is_coll_i = 0; top->req_addr_i = 0x80000000ULL;
    top->eval();
    assert(top->p0_valid_o == 1 && top->p1_valid_o == 0);
    tick(top);
    top->req_is_coll_i = 1; top->req_addr_i = 0x20000000ULL;
    top->eval();
    assert(top->p0_valid_o == 0 && top->p1_valid_o == 1);
    tick(top);

    // Mode 1: TeraNoC 64B Address-Interleaved (bit 6 -> P0/P1, Collective -> P1)
    top->cfg_mode_i = 1;
    top->req_is_coll_i = 0;
    for (int i = 0; i < 4; i++) {
        top->req_addr_i = 0x80000000ULL + i * 64ULL;
        top->eval();
        if (i % 2 == 0) assert(top->p0_valid_o == 1 && top->p1_valid_o == 0);
        else            assert(top->p0_valid_o == 0 && top->p1_valid_o == 1);
        tick(top);
    }

    // Mode 2: Load-Balance RR + Backpressure Steering
    top->cfg_mode_i = 2;
    top->req_is_coll_i = 0;
    top->p0_ready_i = 0; top->p1_ready_i = 1; // P0 stalled -> steer to P1
    top->eval();
    assert(top->p0_valid_o == 0 && top->p1_valid_o == 1 && top->req_ready_o == 1);
    tick(top);
    top->p0_ready_i = 1; top->p1_ready_i = 0; // P1 stalled -> steer to P0
    top->eval();
    assert(top->p0_valid_o == 1 && top->p1_valid_o == 0 && top->req_ready_o == 1);
    tick(top);

    top->req_valid_i = 0;
    tick(top);
    assert(top->perf_p0_tx_o == 4 && top->perf_p1_tx_o == 4 && top->perf_coll_tx_o == 1);
    std::printf("[NOC-PLANE-ROUTER PASS] Asymmetric(P0/P1) + AddrInterleave(64B) + LoadBalRR OK! (P0=%u, P1=%u, Coll=%u)\n",
                top->perf_p0_tx_o, top->perf_p1_tx_o, top->perf_coll_tx_o);
    delete top;
    return 0;
}
