// APEX-LLM v48 Unit Test: Hardware Event Unit (IRQ Mask, WFE, FractalSync Ack)
#include <iostream>
#include <cassert>
#include <cstdint>
#include "Vapex_event_unit.h"
#include "verilated.h"

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    auto* top = new Vapex_event_unit;
    auto tick = [&]() { top->clk_i = 0; top->eval(); top->clk_i = 1; top->eval(); };

    top->rst_ni = 0; top->cfg_req_i = 0; top->cfg_we_i = 0; top->cfg_addr_i = 0; top->cfg_wdata_i = 0; top->evt_i = 0;
    for (int i = 0; i < 4; ++i) tick();
    top->rst_ni = 1;

    auto wr = [&](uint8_t off, uint32_t v) {
        top->cfg_req_i = 1; top->cfg_we_i = 1; top->cfg_addr_i = off; top->cfg_wdata_i = v;
        tick();
        top->cfg_req_i = 0; top->cfg_we_i = 0;
    };

    // Enable mask for GEMM(0) + FractalSync(4)
    wr(0x0, (1u << 4) | (1u << 0));
    // Pulse FractalSync ack (bit 4)
    top->evt_i = (1u << 4); tick(); top->evt_i = 0; tick();
    assert((top->evt_pending_o & (1u << 4)) != 0);
    assert(top->core0_wfe_wake_o == 1);
    assert((top->core0_irq_o & (1u << (16 + 4))) != 0);

    // W1C clear bit 4
    wr(0x4, (1u << 4));
    assert(top->evt_pending_o == 0 && top->core0_wfe_wake_o == 0);

    // SW Trigger bit 8 for Core 1 wakeup
    wr(0x0, (1u << 8));
    wr(0x8, (1u << 8));
    assert(top->core1_wfe_wake_o == 1);

    std::cout << "[EVENT-UNIT v48 PASS] IRQ Mask, FractalSync Ack, W1C, Core0/Core1 WFE verified!\n";
    delete top;
    return 0;
}
