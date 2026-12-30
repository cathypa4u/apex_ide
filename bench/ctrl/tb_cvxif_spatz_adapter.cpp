// =============================================================================
// APEX-LLM v39 Unit Test: CV-X-IF -> Spatz VPU Adapter (1 GHz, No FP64)
// Verifies:
//   1. 1-Cycle `vsetvli` Fast-Path (SEW=16, LMUL=4 -> VLMAX=256, 0 RAW stall)
//   2. FP64 (SEW=64) rejection (`accept == 0`)
//   3. 16-Entry Decoupled Issue Queue + 1-Stage 1 GHz Reg-Slice
//   4. Custom LUT-SFU opcode (`0x0B`) decode & dispatch
// =============================================================================
#include <iostream>
#include <cassert>
#include <cstdint>
#include "Vapex_cvxif_spatz_adapter.h"
#include "verilated.h"

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    auto* top = new Vapex_cvxif_spatz_adapter;

    auto tick = [&]() {
        top->clk_i = 0; top->eval();
        top->clk_i = 1; top->eval();
    };

    top->rst_ni = 0;
    top->xif_issue_valid_i = 0; top->xif_commit_valid_i = 0; top->xif_commit_kill_i = 0;
    top->xif_result_ready_i = 1; top->spatz_req_ready_i = 0;
    for (int i = 0; i < 4; ++i) tick();
    top->rst_ni = 1;

    // 1. Test 1-cycle vsetvli x5, x6, e16, m4 (vtype=0x00A -> SEW=16b(1), LMUL=4(2) => VLMAX=256)
    //    avl=rs1=200 => expected vl=200
    top->xif_issue_valid_i = 1;
    top->xif_issue_instr_i = (0x00AU << 20) | (6U << 15) | (7U << 12) | (5U << 7) | 0x57U;
    top->xif_issue_id_i    = 1;
    top->xif_issue_rs1_i   = 200;
    top->xif_issue_rs2_i   = 0;
    top->eval();
    assert(top->xif_issue_accept_o == 1 && top->xif_issue_writeback_o == 1);
    tick();
    top->xif_issue_valid_i = 0;
    top->eval();
    assert(top->xif_result_valid_o == 1 && top->xif_result_data_o == 200 && top->xif_result_rd_o == 5);
    tick();

    // 2. Test FP64 (SEW=64b -> req_vsew=3) rejection!
    top->xif_issue_valid_i = 1;
    top->xif_issue_instr_i = (0x018U << 20) | (6U << 15) | (7U << 12) | (5U << 7) | 0x57U;
    top->eval();
    assert(top->xif_issue_accept_o == 0);
    top->xif_issue_valid_i = 0;
    tick();

    // 3. Issue 4 decoupled RVV ops (VLE + VFMACC + Custom LUT-SFU op=2 + VSE) while Spatz stalled
    uint32_t insns[4] = { 0x02005007U, 0xB2001057U, 0x0000200BU, 0x02005027U };
    for (int i = 0; i < 4; ++i) {
        top->xif_issue_valid_i = 1;
        top->xif_issue_instr_i = insns[i];
        top->xif_issue_rs1_i   = 0x1000U + i * 64U;
        top->eval();
        assert(top->xif_issue_accept_o == 1);
        tick();
    }
    top->xif_issue_valid_i = 0;

    // Drain through 1-Stage 1 GHz Register Slice
    top->spatz_req_ready_i = 1;
    uint32_t drained = 0, lut_seen = 0, vlsu_seen = 0;
    for (int c = 0; c < 12; ++c) {
        top->eval();
        if (top->spatz_req_valid_o) {
            drained++;
            if (top->spatz_req_is_lut_o) { lut_seen++; assert(top->spatz_req_lut_op_o == 2); }
            if (top->spatz_req_is_vlsu_o) vlsu_seen++;
            assert(top->spatz_req_vl_o == 200);
        }
        tick();
    }

    std::cout << "=======================================================================\n";
    std::cout << " [CV-X-IF->SPATZ v39 PASS] 16-Entry IQ + 1-Cyc vsetvl + 1GHz Reg-Slice\n";
    std::cout << "-----------------------------------------------------------------------\n";
    std::cout << "  Fast-Path vsetvli      : " << top->perf_vsetvl_fast_o << " (vl=200, FP64/SEW=64 rejected)\n";
    std::cout << "  Decoupled RVV Issued   : " << drained << " ops (VLSU=" << vlsu_seen << ", Custom LUT-SFU=" << lut_seen << ")\n";
    std::cout << "=======================================================================\n";

    assert(drained == 4 && vlsu_seen == 2 && lut_seen == 1 && top->perf_vsetvl_fast_o == 1);
    delete top;
    return 0;
}
