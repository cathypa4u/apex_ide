#include <cassert>
#include <cstdint>
#include <cstdio>
#include "Vapex_soc_coll_subsystem.h"
#include "verilated.h"

static void tick(Vapex_soc_coll_subsystem* top) {
    top->clk_i = 0; top->eval();
    top->clk_i = 1; top->eval();
}

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    auto* top = new Vapex_soc_coll_subsystem;
    top->rst_ni = 0;
    top->host_cmd_valid_i = 0;
    top->pod_done_i = 0;
    top->ucast_valid_i = 0;
    top->p0_unicast_ready_i = 1;
    top->noc_steer_mode_i = 0; // Asymmetric Split (Unicast -> P0, Collective -> P1)
    top->coll_op_i = 0;        // INT32_ADD (16 lanes)
    top->coll_addr_i = 0x20000000ULL;
    for (int i = 0; i < 16; i++) {
        top->coll_op_a_i[i] = 100 + i;
        top->coll_op_b_i[i] = 200 + i;
    }
    tick(top); tick(top);
    top->rst_ni = 1;

    // Single Host (CVA6) Kick: 4 Pods x 4 Layers with Collective AllReduce + D2D_UCIE (12 cyc)
    top->host_cmd_valid_i = 1;
    top->host_cmd_pod_mask_i = 0xF;
    top->host_cmd_layer_cnt_i = 4;
    top->host_cmd_coll_en_i = 1;
    tick(top);
    top->host_cmd_valid_i = 0;

    bool got_irq = false;
    int pod_timer = 0;
    int coll_checks = 0;
    for (int cyc = 0; cyc < 200; cyc++) {
        // Stream unicast Weight/KV traffic concurrently on Plane 0
        top->ucast_valid_i = 1;
        top->ucast_addr_i = 0x80000000ULL + cyc * 64ULL;
        top->pod_done_i = 0;
        if (top->pod_start_o == 0xF) pod_timer = 2;
        else if (pod_timer > 0 && --pod_timer == 0) top->pod_done_i = 0xF;

        top->eval();
        if (top->coll_res_valid_o) {
            for (int i = 0; i < 16; i++) {
                assert(top->coll_res_data_o[i] == static_cast<uint32_t>(300 + 2 * i));
            }
            coll_checks++;
        }
        tick(top);
        if (top->host_irq_done_o) { got_irq = true; break; }
    }
    assert(got_irq);
    assert(top->perf_layers_done_o == 4);
    assert(top->perf_coll_sync_cnt_o == 4 && coll_checks == 4);
    assert(top->perf_p0_tx_o > 0 && top->perf_coll_tx_o == 4);

    std::printf("[SOC-COLL-SUBSYS PASS] 4-Pod x 4-Layer single kick + D2D_UCIE(12c) | %u cyc | Coll=%u (INT32 verified) | P0-Unicast=%u | P1-Coll=%u\n",
                top->perf_total_cyc_o, top->perf_coll_sync_cnt_o, top->perf_p0_tx_o, top->perf_coll_tx_o);
    delete top;
    return 0;
}
