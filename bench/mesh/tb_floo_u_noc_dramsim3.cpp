#include <cassert>
#include <cstdint>
#include <cstdio>
#include <deque>
#include <string>
#include "dramsim3.h"
#include "Vfloo_apex_u_noc_tb_top.h"
#include "verilated.h"

struct RspBeat {
    uint64_t addr;
    uint32_t tag;
    uint8_t  id;
};

static std::deque<RspBeat> g_dram_rsp_q;
static std::deque<uint8_t> g_id_fifo;
static uint32_t g_dram_reads_done = 0;

static void tick(Vfloo_apex_u_noc_tb_top* top) {
    top->clk_i = 0; top->eval();
    top->clk_i = 1; top->eval();
}

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    const std::string cfg_path = (argc > 1)
        ? argv[1]
        : "third_party/DRAMsim3/configs/HBM2_8Gb_x128.ini";
    const std::string out_dir = "build/dramsim3_floonoc_out";

    auto read_cb = [](uint64_t addr) {
        uint8_t id = g_id_fifo.empty() ? 0 : g_id_fifo.front();
        if (!g_id_fifo.empty()) g_id_fifo.pop_front();
        g_dram_rsp_q.push_back({addr, static_cast<uint32_t>((addr >> 6) ^ 0xA5A50000ULL), id});
        g_dram_reads_done++;
    };
    auto write_cb = [](uint64_t) {};

    dramsim3::MemorySystem* mem = dramsim3::GetMemorySystem(cfg_path, out_dir, read_cb, write_cb);
    assert(mem != nullptr);

    auto* top = new Vfloo_apex_u_noc_tb_top;
    top->rst_ni = 0;
    top->t0_ar_valid_i = 0;
    top->t0_r_ready_i = 1;
    top->dram_ar_ready_i = 1;
    top->dram_r_valid_i = 0;
    top->dram_r_last_i = 0;
    top->dram_r_id_i = 0;
    for (int i = 0; i < 6; i++) tick(top);
    top->rst_ni = 1;
    for (int i = 0; i < 4; i++) tick(top);

    const int N_TX = 32; // 32 x 64B (512b) wide AXI4 reads: Tile(0,0) -> FlooNoC -> DRAMsim3 -> FlooNoC -> Tile(0,0)
    int sent = 0, recv = 0, dram_seen = 0;
    uint64_t cyc = 0;
    const uint64_t MAX_CYC = 4000;

    while (recv < N_TX && cyc < MAX_CYC) {
        // 1) Inject single-beat 64B AXI4 AR from Tile (0,0) into real FlooNoC
        if (sent < N_TX) {
            top->t0_ar_valid_i = 1;
            top->t0_ar_addr_i  = 0x80000000ULL + static_cast<uint64_t>(sent) * 64ULL;
            top->t0_ar_id_i    = static_cast<uint8_t>(sent & 0x7);
            top->t0_ar_len_i   = 0;
        } else {
            top->t0_ar_valid_i = 0;
        }

        // 2) Connect DRAM channel 0 AR -> real libdramsim3.so
        top->dram_ar_ready_i = mem->WillAcceptTransaction(top->dram_ar_addr_o, false) ? 1 : 0;

        // 3) Connect real libdramsim3.so read completion -> DRAM channel 0 R
        if (!g_dram_rsp_q.empty()) {
            const RspBeat& b = g_dram_rsp_q.front();
            top->dram_r_valid_i = 1;
            top->dram_r_last_i  = 1;
            top->dram_r_id_i    = b.id;
            for (int w = 0; w < 16; w++) top->dram_r_data_i[w] = b.tag + w;
        } else {
            top->dram_r_valid_i = 0;
            top->dram_r_last_i  = 0;
        }

        top->eval();

        bool t0_ar_fire   = top->t0_ar_valid_i && top->t0_ar_ready_o;
        bool dram_ar_fire = top->dram_ar_valid_o && top->dram_ar_ready_i;
        bool dram_r_fire  = top->dram_r_valid_i && top->dram_r_ready_o;
        bool t0_r_fire    = top->t0_r_valid_o && top->t0_r_ready_i;

        if (dram_ar_fire) {
            bool ok = mem->AddTransaction(top->dram_ar_addr_o, false);
            assert(ok);
            g_id_fifo.push_back(top->dram_ar_id_o);
            dram_seen++;
        }
        if (dram_r_fire) {
            g_dram_rsp_q.pop_front();
        }
        if (t0_ar_fire) sent++;
        if (t0_r_fire)  recv++;

        tick(top);
        mem->ClockTick();
        cyc++;
    }

    assert(sent == N_TX && dram_seen == N_TX && recv == N_TX);
    const double eff_gbs = (static_cast<double>(N_TX) * 64.0) / static_cast<double>(cyc);
    std::printf("[FLOONOC+DRAMSIM3 PASS] Real floo_apex_u_noc (5x floo_nw_chimney + 4x floo_nw_router) + libdramsim3.so\n");
    std::printf("  Config=%s | Tx=%d x 64B (2KB) | Cycles=%llu | EffBW=%.2f GB/s (@1GHz) | DRAM_Done=%u\n",
                cfg_path.c_str(), N_TX, static_cast<unsigned long long>(cyc), eff_gbs, g_dram_reads_done);

    delete top;
    delete mem;
    return 0;
}
