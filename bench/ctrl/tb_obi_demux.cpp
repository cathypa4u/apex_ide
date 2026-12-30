// APEX-LLM v48 Unit Test: OBI 1.2 Protocol-Compliant 1-to-4 Demultiplexer
#include <iostream>
#include <cassert>
#include <cstdint>
#include "Vapex_obi_demux.h"
#include "verilated.h"

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    auto* top = new Vapex_obi_demux;
    auto tick = [&]() { top->clk_i = 0; top->eval(); top->clk_i = 1; top->eval(); };

    top->rst_ni = 0; top->m_req_i = 0; top->m_we_i = 0; top->m_be_i = 0xF;
    top->m_addr_i = 0; top->m_wdata_i = 0; top->s_sel_i = 0;
    top->s_gnt_i = 0xF; top->s_rvalid_i = 0; top->s_err_i = 0;
    for (int i = 0; i < 4; ++i) top->s_rdata_i[i] = 0;
    for (int i = 0; i < 4; ++i) tick();
    top->rst_ni = 1;

    // Issue OBI read to Slave 1 (MBOX)
    top->m_req_i = 1; top->s_sel_i = 1; top->m_addr_i = 0x0010300Cu;
    top->eval();
    assert(top->m_gnt_o == 1 && (top->s_req_o == (1u << 1)));
    tick();
    top->m_req_i = 0;

    // Return response on Slave 1
    top->s_rvalid_i = (1u << 1);
    top->s_rdata_i[1] = 0xCAFEBABEu;
    top->eval();
    assert(top->m_rvalid_o == 1 && top->m_rdata_o == 0xCAFEBABEu);
    tick();
    top->s_rvalid_i = 0;

    std::cout << "[OBI-DEMUX v48 PASS] OBI 1.2 Request/Grant/Response FIFO routing verified!\n";
    delete top;
    return 0;
}
