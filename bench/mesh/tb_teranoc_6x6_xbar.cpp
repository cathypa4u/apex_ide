#include <cassert>
#include <cstdint>
#include <cstdio>
#include "Vapex_pod_sync_xbar_6x6.h"
#include "verilated.h"

static void tick(Vapex_pod_sync_xbar_6x6* top) {
    top->clk_i = 0; top->eval();
    top->clk_i = 1; top->eval();
}

static void set_dst(Vapex_pod_sync_xbar_6x6* top, int m, int dst) {
    // 6 x 3-bit = 18-bit packed uint32_t
    top->m_dst_i = (top->m_dst_i & ~(0x7u << (m * 3))) | ((dst & 0x7u) << (m * 3));
}

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    auto* top = new Vapex_pod_sync_xbar_6x6;
    top->rst_ni = 0;
    top->m_valid_i = 0;
    top->m_dst_i = 0;
    top->s_ready_i = 0x3F;
    for (int i = 0; i < 4; i++) tick(top);
    top->rst_ni = 1;

    // 1) Simultaneous full-BW cycle:
    //    Ext U0 (m=4) -> T0 (s=0)
    //    Ext U1 (m=5) -> T2 (s=2)
    //    T1     (m=1) -> T3 (s=3)
    //    T0     (m=0) -> Ext U0 (s=4)
    //    T2     (m=2) -> Ext U1 (s=5)
    top->m_valid_i = (1u<<4) | (1u<<5) | (1u<<1) | (1u<<0) | (1u<<2);
    set_dst(top, 4, 0); top->m_data_i[4*16] = 0xAAAA0000;
    set_dst(top, 5, 2); top->m_data_i[5*16] = 0xBBBB0002;
    set_dst(top, 1, 3); top->m_data_i[1*16] = 0x11110003;
    set_dst(top, 0, 4); top->m_data_i[0*16] = 0x0000EEE0;
    set_dst(top, 2, 5); top->m_data_i[2*16] = 0x2222EEE1;
    top->eval();

    // All 5 non-conflicting transactions MUST complete in the SAME cycle!
    assert((top->s_valid_o & ((1u<<0)|(1u<<2)|(1u<<3)|(1u<<4)|(1u<<5))) == ((1u<<0)|(1u<<2)|(1u<<3)|(1u<<4)|(1u<<5)));
    assert(top->s_data_o[0*16] == 0xAAAA0000);
    assert(top->s_data_o[2*16] == 0xBBBB0002);
    assert(top->s_data_o[3*16] == 0x11110003);
    assert(top->s_data_o[4*16] == 0x0000EEE0);
    assert(top->s_data_o[5*16] == 0x2222EEE1);
    tick(top);

    // 2) Contention test: Ext U0 (m=4) and Ext U1 (m=5) both target T0 (s=0)
    top->m_valid_i = (1u<<4) | (1u<<5);
    set_dst(top, 4, 0);
    set_dst(top, 5, 0);
    top->eval();
    assert((top->m_ready_o & ((1u<<4)|(1u<<5))) != ((1u<<4)|(1u<<5))); // strictly 1 granted
    tick(top);

    top->m_valid_i = 0;
    tick(top);

    assert(top->perf_tx_beats_o == 6);
    assert(top->perf_conflict_cnt_o == 1);

    std::printf("[TERANOC-6x6-XBAR PASS] 5 simultaneous beats/cyc (U0->T0 || U1->T2 || T1->T3 || T0->U0 || T2->U1) | Contention=1 | TotalTx=%u\n",
                top->perf_tx_beats_o);
    delete top;
    return 0;
}
