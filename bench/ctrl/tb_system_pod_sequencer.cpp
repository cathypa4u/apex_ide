#include "Vapex_system_pod_sequencer.h"
#include "verilated.h"
#include <cassert>
#include <cstdio>

static void tick(Vapex_system_pod_sequencer* top) {
    top->clk_i = 0; top->eval();
    top->clk_i = 1; top->eval();
}

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    auto* top = new Vapex_system_pod_sequencer;

    top->rst_ni = 0;
    top->cmd_valid_i = 0;
    top->cmd_pod_mask_i = 0xF;
    top->cmd_layer_cnt_i = 4;
    top->cmd_coll_en_i = 1;
    top->pod_done_i = 0;
    top->coll_done_i = 0;
    for (int i = 0; i < 4; i++) tick(top);
    top->rst_ni = 1;

    // Single Host CPU kick dispatches 4 layers across 4 Pods with collective + D2D sync
    assert(top->cmd_ready_o == 1);
    top->cmd_valid_i = 1;
    tick(top);
    top->cmd_valid_i = 0;

    int done_seen = 0;
    int wait_cnt = 0;
    int starts = 0;
    for (int c = 0; c < 400; c++) {
        top->pod_done_i = 0;
        top->coll_done_i = 0;
        if (top->pod_start_o == 0xF) {
            starts++;
            wait_cnt = 0;
        }
        if (top->dbg_state_o == 2) { // ST_WAIT_PODS
            wait_cnt++;
            if (wait_cnt == 5) top->pod_done_i = 0xF;
        }
        if (top->coll_start_o) {
            top->coll_done_i = 1;
        }
        if (top->irq_done_o) {
            done_seen = 1;
            break;
        }
        tick(top);
    }

    assert(done_seen == 1);
    assert(starts == 4);
    assert(top->perf_layers_done_o == 4);
    assert(top->perf_coll_sync_cnt_o == 4);
    std::printf("=======================================================================\n");
    std::printf(" [POD-SEQ PASS] 4-Layer Multi-Pod HW Sequencing (Single Host Kick)\n");
    std::printf("   Dispatched Layers : %u (Pod starts=%d)\n", top->perf_layers_done_o, starts);
    std::printf("   Collective Syncs  : %u (HeMAiA xDMA AllReduce Offload)\n", top->perf_coll_sync_cnt_o);
    std::printf("   Total Cycles      : %u cyc (includes D2D UCIe barrier latency)\n", top->perf_total_cyc_o);
    std::printf("=======================================================================\n");
    delete top;
    return 0;
}
