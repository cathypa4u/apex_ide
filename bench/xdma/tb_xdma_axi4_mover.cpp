// =============================================================================
// Standalone Verilator Testbench: APEX xDMA + iDMA-Grade AXI4 Burst Mover (v20)
// -----------------------------------------------------------------------------
// Verifies:
//   1. L2 -> L1 AXI4 Read Burst across 4KB boundary (0x0F00, 10 beats = 640B)
//      -> Auto-splits into 4 beats + 6 beats, bit-exact L1 TCDM write!
//   2. L1 -> L2 AXI4 Writeback Burst across 4KB boundary (0x1F80, 8 beats = 512B)
//      -> Auto-splits into 2 beats + 6 beats, bit-exact L2 memory writeback!
//   3. 4-Deep Shadow-FIFO Fire-and-Forget back-to-back AXI4 Read + Writeback!
// =============================================================================
#include "Vapex_xdma_reshuffler_shell.h"
#include "verilated.h"
#include <cstdio>
#include <cstdint>
#include <cstring>
#include <vector>
#include <array>

static constexpr int BEAT_WORDS = 16; // 512-bit = 16 x 32-bit words
static constexpr int BYTES_PER_BEAT = 64;

struct AxiSlaveMem {
    std::vector<uint32_t> mem; // 64 KiB = 16384 words
    bool ar_active = false;
    uint32_t ar_addr = 0;
    int ar_rem = 0;

    bool aw_active = false;
    uint32_t aw_addr = 0;
    int aw_rem = 0;
    bool b_pending = false;

    AxiSlaveMem() : mem(16384, 0) {}

    void write_beat(uint32_t byte_addr, const std::array<uint32_t, BEAT_WORDS>& d) {
        uint32_t widx = (byte_addr >> 2) & 0x3FFF;
        for (int i = 0; i < BEAT_WORDS; ++i) mem[(widx + i) & 0x3FFF] = d[i];
    }
    std::array<uint32_t, BEAT_WORDS> read_beat(uint32_t byte_addr) const {
        std::array<uint32_t, BEAT_WORDS> d{};
        uint32_t widx = (byte_addr >> 2) & 0x3FFF;
        for (int i = 0; i < BEAT_WORDS; ++i) d[i] = mem[(widx + i) & 0x3FFF];
        return d;
    }
};

struct TcdmMem {
    std::vector<uint32_t> mem; // 64 KiB
    bool rvalid_next = false;
    std::array<uint32_t, BEAT_WORDS> rdata_next{};
    TcdmMem() : mem(16384, 0) {}

    void write_beat(uint32_t byte_addr, const std::array<uint32_t, BEAT_WORDS>& d) {
        uint32_t widx = (byte_addr >> 2) & 0x3FFF;
        for (int i = 0; i < BEAT_WORDS; ++i) mem[(widx + i) & 0x3FFF] = d[i];
    }
    std::array<uint32_t, BEAT_WORDS> read_beat(uint32_t byte_addr) const {
        std::array<uint32_t, BEAT_WORDS> d{};
        uint32_t widx = (byte_addr >> 2) & 0x3FFF;
        for (int i = 0; i < BEAT_WORDS; ++i) d[i] = mem[(widx + i) & 0x3FFF];
        return d;
    }
};

static uint64_t g_cyc = 0;

static void step(Vapex_xdma_reshuffler_shell* dut, AxiSlaveMem& l2, TcdmMem& l1) {
    // Drive combinational slave ready/valid before posedge
    dut->m_axi_arready_i = l2.ar_active ? 0 : 1;
    dut->m_axi_rvalid_i  = l2.ar_active ? 1 : 0;
    dut->m_axi_rlast_i   = (l2.ar_active && l2.ar_rem == 1) ? 1 : 0;
    if (l2.ar_active) {
        auto d = l2.read_beat(l2.ar_addr);
        for (int i = 0; i < BEAT_WORDS; ++i) dut->m_axi_rdata_i[i] = d[i];
    }

    dut->m_axi_awready_i = (l2.aw_active || l2.b_pending) ? 0 : 1;
    dut->m_axi_wready_i  = l2.aw_active ? 1 : 0;
    dut->m_axi_bvalid_i  = l2.b_pending ? 1 : 0;

    dut->tcdm_tx_ready_i = 1;
    dut->tcdm_rx_rvalid_i = l1.rvalid_next ? 1 : 0;
    for (int i = 0; i < BEAT_WORDS; ++i) dut->tcdm_rx_rdata_i[i] = l1.rdata_next[i];

    dut->eval();

    // Capture handshakes at posedge
    bool ar_hs = dut->m_axi_arvalid_o && dut->m_axi_arready_i;
    bool r_hs  = dut->m_axi_rvalid_i  && dut->m_axi_rready_o;
    bool aw_hs = dut->m_axi_awvalid_o && dut->m_axi_awready_i;
    bool w_hs  = dut->m_axi_wvalid_o  && dut->m_axi_wready_i;
    bool b_hs  = dut->m_axi_bvalid_i  && dut->m_axi_bready_o;

    bool tcdm_hs = dut->tcdm_tx_valid_o && dut->tcdm_tx_ready_i;
    bool tcdm_we = dut->tcdm_tx_we_o;
    uint32_t tcdm_addr = dut->tcdm_tx_addr_o;
    std::array<uint32_t, BEAT_WORDS> tcdm_wdata{};
    for (int i = 0; i < BEAT_WORDS; ++i) tcdm_wdata[i] = dut->tcdm_tx_data_o[i];

    std::array<uint32_t, BEAT_WORDS> axi_wdata{};
    for (int i = 0; i < BEAT_WORDS; ++i) axi_wdata[i] = dut->m_axi_wdata_o[i];
    bool axi_wlast = dut->m_axi_wlast_o;

    uint32_t ar_addr_in = dut->m_axi_araddr_o;
    int ar_len_in = (int)dut->m_axi_arlen_o + 1;
    uint32_t aw_addr_in = dut->m_axi_awaddr_o;
    int aw_len_in = (int)dut->m_axi_awlen_o + 1;

    dut->clk_i = 1; dut->eval();
    dut->clk_i = 0; dut->eval();
    g_cyc++;

    // Update L2 AXI4 Slave state
    if (ar_hs) {
        l2.ar_active = true;
        l2.ar_addr   = ar_addr_in;
        l2.ar_rem    = ar_len_in;
    } else if (r_hs) {
        l2.ar_addr += BYTES_PER_BEAT;
        if (--l2.ar_rem <= 0) l2.ar_active = false;
    }

    if (aw_hs) {
        l2.aw_active = true;
        l2.aw_addr   = aw_addr_in;
        l2.aw_rem    = aw_len_in;
    } else if (w_hs) {
        l2.write_beat(l2.aw_addr, axi_wdata);
        l2.aw_addr += BYTES_PER_BEAT;
        if (--l2.aw_rem <= 0 || axi_wlast) {
            l2.aw_active = false;
            l2.b_pending = true;
        }
    }
    if (b_hs) l2.b_pending = false;

    // Update L1 TCDM state (1-cycle read latency)
    l1.rvalid_next = false;
    if (tcdm_hs) {
        if (tcdm_we) {
            l1.write_beat(tcdm_addr, tcdm_wdata);
        } else {
            l1.rvalid_next = true;
            l1.rdata_next  = l1.read_beat(tcdm_addr);
        }
    }
}

static void reg_write(Vapex_xdma_reshuffler_shell* dut, AxiSlaveMem& l2, TcdmMem& l1, uint8_t addr, uint32_t data) {
    dut->reg_req_i   = 1;
    dut->reg_we_i    = 1;
    dut->reg_addr_i  = addr;
    dut->reg_wdata_i = data;
    step(dut, l2, l1);
    dut->reg_req_i   = 0;
    dut->reg_we_i    = 0;
}

static uint32_t reg_read(Vapex_xdma_reshuffler_shell* dut, AxiSlaveMem& l2, TcdmMem& l1, uint8_t addr) {
    dut->reg_req_i  = 1;
    dut->reg_we_i   = 0;
    dut->reg_addr_i = addr;
    step(dut, l2, l1);
    dut->reg_req_i  = 0;
    uint32_t val = dut->reg_rdata_o;
    return val;
}

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    auto* dut = new Vapex_xdma_reshuffler_shell();
    AxiSlaveMem l2;
    TcdmMem l1;

    dut->rst_ni = 0; dut->evt_irq_vec_i = 0; dut->clk_i = 0;
    dut->reg_req_i = 0; dut->l2_rx_valid_i = 0;
    for (int i = 0; i < 4; ++i) step(dut, l2, l1);
    dut->rst_ni = 1;
    step(dut, l2, l1);

    // -------------------------------------------------------------------------
    // Test 1: L2 -> L1 AXI4 Read Burst crossing 4KB boundary (0x0F00, 10 beats)
    // -------------------------------------------------------------------------
    for (int b = 0; b < 10; ++b) {
        std::array<uint32_t, BEAT_WORDS> pat{};
        for (int w = 0; w < BEAT_WORDS; ++w) pat[w] = 0xA0000000U | (b << 8) | w;
        l2.write_beat(0x0F00U + b * BYTES_PER_BEAT, pat);
    }
    reg_write(dut, l2, l1, 0x00, 0x0F00U); // SRC_L2_ADDR (crosses 0x1000 4KB boundary!)
    reg_write(dut, l2, l1, 0x04, 0x0200U); // DST_L1_ADDR
    reg_write(dut, l2, l1, 0x08, 10U);     // NUM_BEATS = 10
    reg_write(dut, l2, l1, 0x0C, 64U);     // DST_STRIDE = 64B
    reg_write(dut, l2, l1, 0x40, 1U);      // NUM_REPS = 1
    reg_write(dut, l2, l1, 0x18, (1U << 11)); // axi_mode_en=1, axi_dir=0 (L2->L1)
    reg_write(dut, l2, l1, 0x20, 0x5U);    // PUSH_AND_RESET_SHADOW

    int guard = 0;
    while ((reg_read(dut, l2, l1, 0x24) & 1U) != 0U && guard++ < 500) {}
    for (int b = 0; b < 10; ++b) {
        auto got = l1.read_beat(0x0200U + b * BYTES_PER_BEAT);
        for (int w = 0; w < BEAT_WORDS; ++w) {
            uint32_t exp = 0xA0000000U | (b << 8) | w;
            if (got[w] != exp) {
                std::printf("[FAIL] Test 1 L2->L1 mismatch at beat %d word %d: got 0x%08x exp 0x%08x\n", b, w, got[w], exp);
                return 1;
            }
        }
    }
    uint32_t rd_b = reg_read(dut, l2, l1, 0x44);
    uint32_t sp1  = reg_read(dut, l2, l1, 0x4C);
    if (rd_b != 2 || sp1 != 1) {
        std::printf("[FAIL] Test 1 4KB split telemetry mismatch: rd_bursts=%u (exp 2), 4kb_splits=%u (exp 1)\n", rd_b, sp1);
        return 1;
    }

    // -------------------------------------------------------------------------
    // Test 2: L1 -> L2 AXI4 Writeback Burst crossing 4KB boundary (0x1F80, 8 beats)
    // -------------------------------------------------------------------------
    for (int b = 0; b < 8; ++b) {
        std::array<uint32_t, BEAT_WORDS> pat{};
        for (int w = 0; w < BEAT_WORDS; ++w) pat[w] = 0xB5000000U | (b << 8) | w;
        l1.write_beat(0x0800U + b * BYTES_PER_BEAT, pat);
    }
    reg_write(dut, l2, l1, 0x00, 0x1F80U); // DST_L2_ADDR (crosses 0x2000 4KB boundary!)
    reg_write(dut, l2, l1, 0x04, 0x0800U); // SRC_L1_ADDR
    reg_write(dut, l2, l1, 0x08, 8U);      // NUM_BEATS = 8
    reg_write(dut, l2, l1, 0x0C, 64U);     // L1 stride = 64B
    reg_write(dut, l2, l1, 0x40, 1U);      // NUM_REPS = 1
    reg_write(dut, l2, l1, 0x18, (1U << 11) | (1U << 12)); // axi_mode_en=1, axi_dir=1 (L1->L2 WB)
    reg_write(dut, l2, l1, 0x20, 0x5U);    // PUSH_AND_RESET_SHADOW

    guard = 0;
    while ((reg_read(dut, l2, l1, 0x24) & 1U) != 0U && guard++ < 500) {}
    for (int b = 0; b < 8; ++b) {
        auto got = l2.read_beat(0x1F80U + b * BYTES_PER_BEAT);
        for (int w = 0; w < BEAT_WORDS; ++w) {
            uint32_t exp = 0xB5000000U | (b << 8) | w;
            if (got[w] != exp) {
                std::printf("[FAIL] Test 2 L1->L2 WB mismatch at beat %d word %d: got 0x%08x exp 0x%08x\n", b, w, got[w], exp);
                return 1;
            }
        }
    }
    uint32_t wr_b = reg_read(dut, l2, l1, 0x48);
    uint32_t sp2  = reg_read(dut, l2, l1, 0x4C);
    if (wr_b != 2 || sp2 != 2) {
        std::printf("[FAIL] Test 2 4KB split telemetry mismatch: wr_bursts=%u (exp 2), 4kb_splits=%u (exp 2)\n", wr_b, sp2);
        return 1;
    }

    // -------------------------------------------------------------------------
    // Test 3: 4-Deep Shadow-FIFO Queued Back-to-Back (AXI4 Read + Writeback)
    // -------------------------------------------------------------------------
    reg_write(dut, l2, l1, 0x00, 0x1F80U);
    reg_write(dut, l2, l1, 0x04, 0x1000U);
    reg_write(dut, l2, l1, 0x08, 4U);
    reg_write(dut, l2, l1, 0x0C, 64U);
    reg_write(dut, l2, l1, 0x18, (1U << 11)); // Read
    reg_write(dut, l2, l1, 0x20, 0x5U);       // Push #1 (no busy wait!)

    reg_write(dut, l2, l1, 0x00, 0x3000U);
    reg_write(dut, l2, l1, 0x04, 0x1000U);
    reg_write(dut, l2, l1, 0x08, 4U);
    reg_write(dut, l2, l1, 0x0C, 64U);
    reg_write(dut, l2, l1, 0x18, (1U << 11) | (1U << 12)); // Writeback
    reg_write(dut, l2, l1, 0x20, 0x5U);       // Push #2 (Fire-and-Forget!)

    guard = 0;
    while ((reg_read(dut, l2, l1, 0x24) & 1U) != 0U && guard++ < 500) {}
    for (int b = 0; b < 4; ++b) {
        auto got = l2.read_beat(0x3000U + b * BYTES_PER_BEAT);
        auto exp = l2.read_beat(0x1F80U + b * BYTES_PER_BEAT);
        for (int w = 0; w < BEAT_WORDS; ++w) {
            if (got[w] != exp[w]) {
                std::printf("[FAIL] Test 3 Back-to-Back FIFO mismatch at beat %d word %d\n", b, w);
                return 1;
            }
        }
    }

    std::printf("=======================================================================\n");
    std::printf(" [XDMA-AXI4 MOVER PASS] v20 APEX xDMA + iDMA-Grade AXI4 Burst Mover\n");
    std::printf("-----------------------------------------------------------------------\n");
    std::printf("  Test 1 (L2->L1 4KB Split @ 0x0F00, 10b) : PASS (rd_bursts=%u, splits=%u)\n", rd_b, sp1);
    std::printf("  Test 2 (L1->L2 4KB Split @ 0x1F80,  8b) : PASS (wr_bursts=%u, splits=%u)\n", wr_b, sp2);
    std::printf("  Test 3 (4-Deep Shadow-FIFO Read+WB)     : PASS (bit-exact @ 0x3000)\n");
    std::printf("  Total Cycles Simulated                  : %llu cycles\n", (unsigned long long)g_cyc);
    std::printf("=======================================================================\n");

    delete dut;
    return 0;
}
