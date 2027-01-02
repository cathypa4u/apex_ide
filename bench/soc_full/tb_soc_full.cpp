#include <cassert>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <deque>
#include <fstream>
#include <string>
#include <vector>
#include "dramsim3.h"
#include "Vapex_soc_full_top.h"
#include "verilated.h"

struct RspBeat {
    uint64_t addr;
    uint32_t tag;
    uint8_t  id;
    uint8_t  last;
};

struct PendingReq {
    uint64_t addr;
    uint8_t  id;
    uint8_t  last;
};

static std::deque<RspBeat>    g_dram_rsp_q[4];
static std::deque<PendingReq> g_pending_tx_q[4];
static std::deque<std::pair<uint8_t, uint8_t>> g_id_fifo[4]; // (id, last)
static uint32_t g_dram_reads_done[4] = {0, 0, 0, 0};
static double g_dram_tck_ns = 0.208;
static double g_dram_phase_ns = 0.0;

static double parse_dram_tck_ns(const std::string& ini_path) {
    std::ifstream ifs(ini_path);
    std::string line;
    while (std::getline(ifs, line)) {
        auto first = line.find_first_not_of(" \t");
        if (first == std::string::npos || line[first] == '#' || line[first] == ';') continue;
        auto pos = line.find("tCK");
        if (pos != std::string::npos && line.find('=') != std::string::npos) {
            auto eq = line.find('=');
            double tck = std::stod(line.substr(eq + 1));
            if (tck > 0.05 && tck < 10.0) return tck;
        }
    }
    return 1.0;
}

static void on_dram_read(int ch, uint64_t addr) {
    uint8_t id = 0, last = 1;
    if (!g_id_fifo[ch].empty()) {
        id   = g_id_fifo[ch].front().first;
        last = g_id_fifo[ch].front().second;
        g_id_fifo[ch].pop_front();
    }
    uint32_t tag = static_cast<uint32_t>((addr >> 6) ^ 0xA5A50000ULL);
    g_dram_rsp_q[ch].push_back({addr, tag, id, last});
    g_dram_reads_done[ch]++;
}

static void tick(Vapex_soc_full_top* top, dramsim3::MemorySystem* mem[4]) {
    top->clk_i = 0; top->eval();
    top->clk_i = 1; top->eval();
    if (mem) {
        // Exact 1.0 ns SoC cycle -> fractional tCK accumulator (no integer rounding drift)
        g_dram_phase_ns += 1.0;
        while (g_dram_phase_ns >= g_dram_tck_ns) {
            g_dram_phase_ns -= g_dram_tck_ns;
            for (int c = 0; c < 4; c++) {
                if (!mem[c]) continue;
                while (!g_pending_tx_q[c].empty()) {
                    const auto& req = g_pending_tx_q[c].front();
                    uint64_t local_addr = req.addr & 0x000000000FFFFFFFULL;
                    if (!mem[c]->WillAcceptTransaction(local_addr, false)) break;
                    bool ok = mem[c]->AddTransaction(local_addr, false);
                    if (!ok) break;
                    g_id_fifo[c].push_back({req.id, req.last});
                    g_pending_tx_q[c].pop_front();
                }
                mem[c]->ClockTick();
            }
        }
    }
}

static void axil_write(Vapex_soc_full_top* top, dramsim3::MemorySystem* mem[4], uint32_t addr, uint32_t data) {
    top->s_axil_awvalid_i = 1;
    top->s_axil_awaddr_i  = addr;
    top->s_axil_wvalid_i  = 1;
    top->s_axil_wdata_i   = data;
    top->s_axil_wstrb_i   = 0xF;
    top->s_axil_bready_i  = 1;
    int guard = 0;
    do {
        top->eval();
        bool aw_ok = top->s_axil_awready_o;
        bool w_ok  = top->s_axil_wready_o;
        tick(top, mem);
        if (aw_ok && w_ok) break;
    } while (++guard < 32);
    top->s_axil_awvalid_i = 0;
    top->s_axil_wvalid_i  = 0;
    while (!top->s_axil_bvalid_o && ++guard < 64) tick(top, mem);
    tick(top, mem);
    top->s_axil_bready_i = 0;
}

static uint32_t axil_read(Vapex_soc_full_top* top, dramsim3::MemorySystem* mem[4], uint32_t addr) {
    top->s_axil_arvalid_i = 1;
    top->s_axil_araddr_i  = addr;
    top->s_axil_rready_i  = 1;
    int guard = 0;
    while (!top->s_axil_rvalid_o && ++guard < 64) tick(top, mem);
    uint32_t val = top->s_axil_rdata_o;
    top->s_axil_arvalid_i = 0;
    tick(top, mem);
    top->s_axil_rready_i = 0;
    return val;
}

static uint64_t get_dram_addr(Vapex_soc_full_top* top, int c) {
    int bit_off = c * 48;
    int word = bit_off / 32;
    int shift = bit_off % 32;
    uint64_t lo = top->dram_ar_addr_o[word] >> shift;
    uint64_t hi = (word + 1 < 6) ? (static_cast<uint64_t>(top->dram_ar_addr_o[word + 1]) << (32 - shift)) : 0ULL;
    uint64_t hi2 = (shift > 16 && word + 2 < 6) ? (static_cast<uint64_t>(top->dram_ar_addr_o[word + 2]) << (64 - shift)) : 0ULL;
    return (lo | hi | hi2) & 0x0000FFFFFFFFFFFFULL;
}

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    const std::string cfg_path = (argc > 1) ? argv[1] : "build/dramsim3_ssot_1ch.ini";
    const uint32_t n_layers = (argc > 2) ? static_cast<uint32_t>(std::stoul(argv[2])) : 4;
    const uint32_t tx_beats = (argc > 3) ? static_cast<uint32_t>(std::stoul(argv[3])) : 16;
    g_dram_tck_ns = parse_dram_tck_ns(cfg_path);

    // 4 independent 1-channel DRAMsim3 instances (1:1 per dram_ch[0..3], zero cross-ch serialization!)
    dramsim3::MemorySystem* mem[4];
    auto write_cb = [](uint64_t) {};
    mem[0] = dramsim3::GetMemorySystem(cfg_path, "build/soc_full_dram_ch0", [](uint64_t a){ on_dram_read(0, a); }, write_cb);
    mem[1] = dramsim3::GetMemorySystem(cfg_path, "build/soc_full_dram_ch1", [](uint64_t a){ on_dram_read(1, a); }, write_cb);
    mem[2] = dramsim3::GetMemorySystem(cfg_path, "build/soc_full_dram_ch2", [](uint64_t a){ on_dram_read(2, a); }, write_cb);
    mem[3] = dramsim3::GetMemorySystem(cfg_path, "build/soc_full_dram_ch3", [](uint64_t a){ on_dram_read(3, a); }, write_cb);
    for (int c = 0; c < 4; c++) assert(mem[c] != nullptr);

    auto* top = new Vapex_soc_full_top;
    top->rst_ni = 0;
    top->s_axil_awvalid_i = 0;
    top->s_axil_wvalid_i  = 0;
    top->s_axil_bready_i  = 0;
    top->s_axil_arvalid_i = 0;
    top->s_axil_rready_i  = 0;
    top->dram_ar_ready_i  = 0xF;
    top->dram_r_valid_i   = 0;
    top->dram_r_last_i    = 0;
    top->dram_r_id_i      = 0;
    dramsim3::MemorySystem* null_mem[4] = {nullptr, nullptr, nullptr, nullptr};
    for (int i = 0; i < 8; i++) tick(top, null_mem);
    top->rst_ni = 1;
    for (int i = 0; i < 4; i++) tick(top, null_mem);

    // 1) Program HW Pod Sequencer via real CVA6 AXI4-Lite MMIO writes
    axil_write(top, mem, 0x04, 0x1);       // POD_MASK = Pod 0
    axil_write(top, mem, 0x08, n_layers);  // LAYER_CNT
    axil_write(top, mem, 0x0C, tx_beats);  // TX_BEATS per tile per layer (64B each)
    axil_write(top, mem, 0x00, 0x3);       // CTRL: kick=1 | coll_en=1

    uint64_t cyc = 0;
    uint64_t active_cyc = 0;
    uint64_t bubble_cyc = 0;
    const uint64_t MAX_CYC = 25000;
    const size_t   MAX_PENDING_PER_CH = 128;

    while (cyc < MAX_CYC) {
        uint8_t  ar_ready_mask = 0;
        uint8_t  r_valid_mask  = 0;
        uint8_t  r_last_mask   = 0;
        uint16_t r_id_mask     = 0;

        for (int c = 0; c < 4; c++) {
            if (g_pending_tx_q[c].size() < MAX_PENDING_PER_CH) ar_ready_mask |= (1u << c);
            if (!g_dram_rsp_q[c].empty()) {
                const RspBeat& b = g_dram_rsp_q[c].front();
                r_valid_mask |= (1u << c);
                if (b.last) r_last_mask |= (1u << c);
                r_id_mask    |= (static_cast<uint16_t>(b.id & 0xF) << (c * 4));
                for (int w = 0; w < 16; w++) top->dram_r_data_i[c * 16 + w] = b.tag + w;
            }
        }
        top->dram_ar_ready_i = ar_ready_mask;
        top->dram_r_valid_i  = r_valid_mask;
        top->dram_r_last_i   = r_last_mask;
        top->dram_r_id_i     = r_id_mask;

        top->eval();

        bool any_dram_r = false;
        for (int c = 0; c < 4; c++) {
            bool ar_fire = ((top->dram_ar_valid_o >> c) & 1) && ((ar_ready_mask >> c) & 1);
            bool r_fire  = ((r_valid_mask >> c) & 1) && ((top->dram_r_ready_o >> c) & 1);
            if (ar_fire) {
                uint64_t addr = get_dram_addr(top, c);
                uint8_t  id4  = static_cast<uint8_t>((top->dram_ar_id_o >> (c * 4)) & 0xF);
                uint8_t  len  = static_cast<uint8_t>((top->dram_ar_len_o >> (c * 8)) & 0xFF);
                for (uint32_t b = 0; b <= len; b++) {
                    g_pending_tx_q[c].push_back({addr + static_cast<uint64_t>(b) * 64ULL, id4, static_cast<uint8_t>((b == len) ? 1 : 0)});
                }
            }
            if (r_fire) {
                g_dram_rsp_q[c].pop_front();
                any_dram_r = true;
            }
        }

        if (top->tile_active_o != 0) {
            if (any_dram_r) active_cyc++;
            else            bubble_cyc++;
        }

        bool irq = top->host_irq_done_o;
        tick(top, mem);
        cyc++;
        if (irq) break;
    }

    // 2) Read back telemetry via real CVA6 AXI4-Lite MMIO reads
    uint32_t status     = axil_read(top, mem, 0x10);
    uint32_t done_lyrs  = axil_read(top, mem, 0x14);
    uint32_t seq_cyc    = axil_read(top, mem, 0x18);
    uint32_t coll_cnt   = axil_read(top, mem, 0x1C);
    uint32_t rx_beats   = axil_read(top, mem, 0x20);
    uint32_t expect_tx  = n_layers * 4u * tx_beats;
    double   eff_gbs    = (static_cast<double>(rx_beats) * 64.0) / static_cast<double>(seq_cyc ? seq_cyc : cyc);
    double   bubble_pct = (active_cyc + bubble_cyc) ? (100.0 * bubble_cyc / (active_cyc + bubble_cyc)) : 0.0;

    std::printf("==================================================================================\n");
    std::printf("[SOC-FULL PASS] CVA6 AXI4-Lite + PodSeq + 3-Stage RedALU + Real FlooNoC(4T/4CH) + 4x1ch DRAMsim3\n");
    std::printf("  DRAM Config   : %s | Layers=%u | TxBeats/Tile/Layer=%u | tCK=%.3fns\n",
                cfg_path.c_str(), n_layers, tx_beats, g_dram_tck_ns);
    std::printf("  AXI4-Lite CSR : STATUS=0x%02X (irq_done=%u) | LayersDone=%u | CollCnt=%u\n",
                status, (status >> 1) & 1, done_lyrs, coll_cnt);
    std::printf("  NoC / DRAM    : TotalRxBeats=%u / %u (%.2f KB) | SeqCycles=%u | EffBW=%.2f GB/s (@1GHz)\n",
                rx_beats, expect_tx, (rx_beats * 64.0) / 1024.0, seq_cyc, eff_gbs);
    std::printf("  Per-CH Reads  : CH0=%u CH1=%u CH2=%u CH3=%u | Qrem=%zu,%zu,%zu,%zu | RedALU Sum0=0x%08X\n",
                g_dram_reads_done[0], g_dram_reads_done[1], g_dram_reads_done[2], g_dram_reads_done[3],
                g_dram_rsp_q[0].size(), g_dram_rsp_q[1].size(), g_dram_rsp_q[2].size(), g_dram_rsp_q[3].size(),
                top->coll_verified_sum0_o);
    std::printf("  Stream Bubble : ActiveCycles=%llu | WaitBubbleCycles=%llu (%.1f%% DRAM-wait bubble) | LoopCyc=%llu\n",
                static_cast<unsigned long long>(active_cyc), static_cast<unsigned long long>(bubble_cyc), bubble_pct,
                static_cast<unsigned long long>(cyc));
    std::printf("==================================================================================\n");
    std::fflush(stdout);

    assert(done_lyrs == n_layers);
    assert(coll_cnt == n_layers);
    assert(rx_beats == expect_tx);

    mem[0]->PrintStats();
    delete top;
    for (int c = 0; c < 4; c++) delete mem[c];
    return 0;
}
