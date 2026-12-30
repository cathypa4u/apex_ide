// =============================================================================
// Verilator Bench: Direct Bypass #2 512b -> 1024b 2-Beat Packer (v27)
// =============================================================================
#include <cstdint>
#include <cstdio>
#include "Vapex_bypass_c_packer.h"
#include "verilated.h"

static void tick(Vapex_bypass_c_packer* top) {
    top->clk_i = 0; top->eval();
    top->clk_i = 1; top->eval();
}

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    auto* top = new Vapex_bypass_c_packer;

    top->rst_ni = 0; top->pack_2beat_en_i = 1; top->flush_i = 0;
    top->in_valid_i = 0; top->out_ready_i = 1;
    for (int i = 0; i < 3; ++i) tick(top);
    top->rst_ni = 1; tick(top);

    // Push 2 x 512b beats -> expect 1 full 1024b beat on beat 1!
    for (int w = 0; w < 16; ++w) top->in_data_i[w] = 0xAA000000U | w;
    top->in_valid_i = 1;
    top->eval();
    if (top->out_valid_o) { std::printf("[FAIL] Premature valid on beat 0!\n"); return 1; }
    tick(top);

    for (int w = 0; w < 16; ++w) top->in_data_i[w] = 0xBB000000U | w;
    top->in_valid_i = 1;
    top->eval();
    if (!top->out_valid_o) { std::printf("[FAIL] Missing valid on beat 1!\n"); return 1; }
    for (int w = 0; w < 16; ++w) {
        if (top->out_data_o[w] != (0xAA000000U | w) || top->out_data_o[16 + w] != (0xBB000000U | w)) {
            std::printf("[FAIL] 1024b pack mismatch at word %d!\n", w);
            return 1;
        }
    }
    tick(top);
    top->in_valid_i = 0; tick(top);

    std::printf("=======================================================================\n");
    std::printf(" [BYPASS-PACKER PASS] v27 Direct Bypass #2 (512b -> 1024b 2-Beat Pack)\n");
    std::printf("  Packed 1024b Beats : %u (100%% APEX-VPU 64xBF16 Lane Saturation)\n", top->perf_packed_beats_o);
    std::printf("=======================================================================\n");
    delete top;
    return 0;
}
