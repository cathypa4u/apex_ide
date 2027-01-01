#include <cassert>
#include <cstdint>
#include <cstdio>
#include "Vapex_teranoc_floo_remapper_axi.h"
#include "verilated.h"

static void tick(Vapex_teranoc_floo_remapper_axi* top) {
    top->clk_i = 0; top->eval();
    top->clk_i = 1; top->eval();
}

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    auto* top = new Vapex_teranoc_floo_remapper_axi;
    top->rst_ni = 0;
    top->inp_valid_i = 0;
    top->inp_last_i  = 0;
    top->oup_ready_i = 0x3;
    for (int i = 0; i < 4; i++) tick(top);
    top->rst_ni = 1;

    // Burst 1 on input port 0 (4 beats, last=0,0,0,1) -> must stay locked on output 0!
    for (int b = 0; b < 4; b++) {
        top->inp_valid_i = 0x1;
        top->inp_last_i  = (b == 3) ? 0x1 : 0x0;
        top->inp_data_i[0] = 0xA0 + b;
        top->eval();
        assert(top->oup_valid_o == 0x1); // locked to plane 0 for ALL 4 beats!
        assert(top->oup_data_o[0] == static_cast<uint32_t>(0xA0 + b));
        tick(top);
    }

    // Burst 2 on input port 0 (4 beats, last=0,0,0,1) -> MUST rotate to plane 1!
    for (int b = 0; b < 4; b++) {
        top->inp_valid_i = 0x1;
        top->inp_last_i  = (b == 3) ? 0x1 : 0x0;
        top->inp_data_i[0] = 0xB0 + b;
        top->eval();
        assert(top->oup_valid_o == 0x2); // locked to plane 1 for ALL 4 beats!
        assert(top->oup_data_o[16] == static_cast<uint32_t>(0xB0 + b));
        tick(top);
    }

    // Burst 3 on input port 0 -> rotates back to plane 0!
    top->inp_valid_i = 0x1;
    top->inp_last_i  = 0x1;
    top->inp_data_i[0] = 0xC0;
    top->eval();
    assert(top->oup_valid_o == 0x1);
    assert(top->oup_data_o[0] == 0xC0);
    tick(top);

    assert(top->perf_rot_cnt_o == 3);
    std::printf("[TERANOC-REMAPPER-AXI PASS] Burst 1->P0 (4 beats locked) | Burst 2->P1 (4 beats locked) | Burst 3->P0 | RotCnt=%u\n",
                top->perf_rot_cnt_o);
    delete top;
    return 0;
}
