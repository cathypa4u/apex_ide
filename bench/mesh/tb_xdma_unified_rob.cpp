#include "Vapex_xdma_unified_rob_deskew.h"
#include "verilated.h"
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <vector>

static constexpr int N_PLANES   = 2;
static constexpr int OUT_CHUNKS = 2;
static constexpr int ROB_SLOTS  = 8;

static void tick(Vapex_xdma_unified_rob_deskew* dut) {
    dut->clk_i = 0; dut->eval();
    dut->clk_i = 1; dut->eval();
}

static void set_plane_data(Vapex_xdma_unified_rob_deskew* dut, int p, uint32_t tag) {
    for (int w = 0; w < 16; w++) {
        dut->in_data_i[p * 16 + w] = tag ^ (0x11110000u + w);
    }
}

static bool check_byp_chunk(Vapex_xdma_unified_rob_deskew* dut, int c, uint32_t tag) {
    for (int w = 0; w < 16; w++) {
        uint32_t got = dut->byp_data_o[c * 16 + w];
        uint32_t exp = tag ^ (0x11110000u + w);
        if (got != exp) {
            std::printf("FAIL: chunk=%d w=%d got=0x%08x exp=0x%08x\n", c, w, got, exp);
            return false;
        }
    }
    return true;
}

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    auto* dut = new Vapex_xdma_unified_rob_deskew;

    // Reset
    dut->rst_ni = 0;
    dut->cfg_tcdm_wt_i = 0;
    dut->desc_start_i = 0;
    dut->cfg_desc_beats_i = 0;
    dut->in_valid_i = 0;
    dut->in_slot_i = 0;
    dut->in_chunk_i = 0;
    dut->in_last_i = 0;
    dut->byp_ready_i = 1;
    dut->tcdm_wr_ready_i = (1u << N_PLANES) - 1u;
    dut->in_addr_i = 0;
    for (int p = 0; p < N_PLANES; p++) {
        set_plane_data(dut, p, 0);
    }
    tick(dut); tick(dut);
    dut->rst_ni = 1;
    tick(dut);

    // -------------------------------------------------------------------------
    // Test 1: Method A — BYPASS_1024B (Out-of-Order MC + Cross-Plane Skew)
    // Inject slots 2, 1, 3 BEFORE slot 0 arrives; verify strictly in-order 0,1,2,3
    // -------------------------------------------------------------------------
    dut->cfg_tcdm_wt_i = 0;
    dut->desc_start_i = 1;
    tick(dut);
    dut->desc_start_i = 0;

    auto inject_pair = [&](uint32_t s0, uint32_t c0, uint32_t t0,
                           uint32_t s1, uint32_t c1, uint32_t t1) {
        dut->in_valid_i = 0b11;
        dut->in_slot_i  = (s0 & 0x7u) | ((s1 & 0x7u) << 3);
        dut->in_chunk_i = (c0 & 0x1u) | ((c1 & 0x1u) << 1);
        dut->in_last_i  = 0b11;
        set_plane_data(dut, 0, t0);
        set_plane_data(dut, 1, t1);
        tick(dut);
        dut->in_valid_i = 0;
    };

    // Out-of-order with cross-plane skew (slot 0 chunk 1 delayed until end!)
    std::vector<uint32_t> got_slots;
    auto check_byp = [&]() {
        if (dut->byp_valid_o) {
            uint32_t s = dut->byp_slot_o;
            uint32_t tag0 = 0xA0000000u | (s << 4) | 0u;
            uint32_t tag1 = 0xB0000000u | (s << 4) | 1u;
            if (!check_byp_chunk(dut, 0, tag0) || !check_byp_chunk(dut, 1, tag1)) {
                std::exit(1);
            }
            got_slots.push_back(s);
        }
    };

    inject_pair(2, 0, 0xA0000020u, 2, 1, 0xB0000021u); check_byp();
    inject_pair(1, 1, 0xB0000011u, 3, 0, 0xA0000030u); check_byp();
    inject_pair(3, 1, 0xB0000031u, 1, 0, 0xA0000010u); check_byp();
    // Finally deliver delayed slot 0 (unlocks 0 -> 1 -> 2 -> 3 strictly in-order!)
    inject_pair(0, 0, 0xA0000000u, 0, 1, 0xB0000001u);
    for (int i = 0; i < 8; i++) {
        check_byp();
        tick(dut);
    }

    if (got_slots.size() != 4 || got_slots[0] != 0 || got_slots[1] != 1 ||
        got_slots[2] != 2 || got_slots[3] != 3) {
        std::printf("FAIL [BYPASS_1024B]: expected in-order [0,1,2,3], got %zu slots\n",
                    got_slots.size());
        return 1;
    }
    uint32_t ooo_hits = dut->perf_rob_ooo_hits_o;
    uint32_t byp_beats = dut->perf_byp_beats_o;

    // -------------------------------------------------------------------------
    // Test 2: Method B — TCDM_WR_THROUGH (Zero-buffer direct write + desc_done)
    // -------------------------------------------------------------------------
    dut->cfg_tcdm_wt_i = 1;
    dut->cfg_desc_beats_i = 6;
    dut->desc_start_i = 1;
    tick(dut);
    dut->desc_start_i = 0;

    int wt_seen = 0;
    int done_pulses = 0;
    for (int cyc = 0; cyc < 3; cyc++) {
        dut->in_valid_i = 0b11;
        uint64_t a0 = 0x10000000u + cyc * 128u;
        uint64_t a1 = 0x10000040u + cyc * 128u;
        dut->in_addr_i = a0 | (a1 << 32);
        set_plane_data(dut, 0, 0xC0000000u + cyc);
        set_plane_data(dut, 1, 0xD0000000u + cyc);
        dut->eval();
        for (int p = 0; p < N_PLANES; p++) {
            if ((dut->tcdm_wr_valid_o >> p) & 1) wt_seen++;
        }
        if (dut->desc_done_o) done_pulses++;
        tick(dut);
    }
    dut->in_valid_i = 0;
    tick(dut);

    if (wt_seen != 6 || done_pulses != 1 || dut->perf_desc_done_cnt_o != 1) {
        std::printf("FAIL [TCDM_WT]: wt_seen=%d done_pulses=%d cnt=%u\n",
                    wt_seen, done_pulses, dut->perf_desc_done_cnt_o);
        return 1;
    }

    std::printf("[PASS] apex_xdma_unified_rob_deskew: "
                "MethodA(BYPASS_1024B)=in-order[0,1,2,3] ooo_hits=%u byp_beats=%u | "
                "MethodB(TCDM_WR_THROUGH)=%d/6 zero-buf beats, desc_done=%d pulse\n",
                ooo_hits, byp_beats, wt_seen, done_pulses);

    delete dut;
    return 0;
}
