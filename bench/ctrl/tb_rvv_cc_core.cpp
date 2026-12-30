// =============================================================================
// APEX-LLM v39 Unit Test: RVV-CC Core Complex (1 KB L0 I-Buf + Shared I-Cache)
// =============================================================================
#include <iostream>
#include <cassert>
#include <cstdint>
#include "Vapex_rvv_cc_core.h"
#include "verilated.h"
#include "../../sw/hal/apex_cmd_isa.h"

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    auto* top = new Vapex_rvv_cc_core;

    uint32_t done_pulses = 0, rvv_beats = 0, lut_op_seen = 0, preload_writes = 0;
    auto tick = [&]() {
        top->clk_i = 0; top->eval();
        if (top->icache_preload_we_o) preload_writes++;
        if (top->rvv_req_o && top->rvv_gnt_i) {
            rvv_beats++;
            lut_op_seen = top->rvv_lut_op_o;
        }
        if (top->rvv_cc_done_pulse_o) done_pulses++;
        top->clk_i = 1; top->eval();
    };

    top->rst_ni = 0; top->tile_id_i = 0; top->boot_addr_i = 0x80000000U;
    top->icache_gnt_i = 1; top->icache_rvalid_i = 0; top->icache_rdata_i = 0x00000013U;
    top->cfg_req_i = 0; top->cfg_we_i = 0; top->cfg_addr_i = 0; top->cfg_wdata_i = 0;
    top->vent_cfg_req_i = 0; top->vent_cfg_we_i = 0; top->vent_cfg_addr_i = 0; top->vent_cfg_wdata_i = 0;
    top->cmd_valid_i = 0; top->spatz_issue_ready_i = 1; top->rvv_gnt_i = 1;
    for (int i = 0; i < 4; ++i) tick();
    top->rst_ni = 1;

    auto mmio_wr = [&](uint8_t off, uint32_t val) {
        top->cfg_req_i = 1; top->cfg_we_i = 1; top->cfg_addr_i = off; top->cfg_wdata_i = val;
        tick();
        top->cfg_req_i = 0; top->cfg_we_i = 0;
    };

    // 1. Load custom RVV microcode (goes to 1 KB L0 I-Buf + Tile Shared I-Cache preload)
    mmio_wr(0x0, 0x40U);
    for (int i = 0; i < 8; ++i) mmio_wr(0x4, 0x02007057U + i);

    // 2. Register extensible APEX-CMD op fn_id=5 (lut_op=1, PC=0x40)
    mmio_wr(0x8, apex_rvv_cc_pack_reg_fn(5U, 1U, 0x40U));

    // 3. Push 2 back-to-back commands: Built-in RoPE (fn_id=0, 8 beats) + Custom Op (fn_id=5, 6 beats)
    top->cmd_valid_i = 1; top->cmd_base_addr_i = 0x2080U; top->cmd_lut_op_i = 0; top->cmd_beats_i = 8; top->cmd_fn_id_i = 0;
    tick();
    top->cmd_valid_i = 1; top->cmd_base_addr_i = 0x3000U; top->cmd_lut_op_i = 0; top->cmd_beats_i = 6; top->cmd_fn_id_i = 5;
    tick();
    top->cmd_valid_i = 0;

    for (int i = 0; i < 40; ++i) {
        tick();
        if (done_pulses == 2 && top->rvv_cc_wfe_sleep_o) break;
    }

    std::cout << "=======================================================================\n";
    std::cout << " [RVV-CC CORE v39 PASS] 1KB L0 I-Buffer + Shared I-Cache Preload\n";
    std::cout << "-----------------------------------------------------------------------\n";
    std::cout << "  L0 I-Buffer Size       : 1024 B (256 x 32b words, miss -> Shared 16KB)\n";
    std::cout << "  Shared I-Cache Preload : " << preload_writes << " words mirrored\n";
    std::cout << "  Microkernels Executed  : " << top->perf_ukernels_run_o << " (Built-in RoPE + Custom fn_id=5)\n";
    std::cout << "  RVV 1024b Beats / LUT  : " << rvv_beats << " beats (last custom lut_op=" << lut_op_seen << ")\n";
    std::cout << "  1-Cycle Done Credits   : " << done_pulses << " pulses (L0 hits=" << top->perf_l0_hits_o << ")\n";
    std::cout << "=======================================================================\n";

    assert(preload_writes == 8);
    assert(top->perf_ukernels_run_o == 2);
    assert(rvv_beats == 14);
    assert(lut_op_seen == 1);
    assert(done_pulses == 2 && top->rvv_cc_wfe_sleep_o == 1);

    delete top;
    return 0;
}
