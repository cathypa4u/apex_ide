#include "Vapex_pod_axi_xbar.h"
#include "verilated.h"
#include <cstdint>
#include <cstdio>
#include <cstdlib>

#ifndef TB_SPARSE_MODE
#define TB_SPARSE_MODE 1
#endif

static constexpr int N_TILES = 4;
static constexpr int N_EXT_U = 2;
static constexpr int N_PORTS = N_TILES + N_EXT_U;

static constexpr uint64_t TILE_L1_BASE   = 0x000010000000ULL;
static constexpr uint64_t TILE_L1_STRIDE = 0x000000200000ULL;
static constexpr uint64_t EXT_BASE       = 0x000080000000ULL;
static constexpr uint64_t EXT_STRIDE     = 0x000020000000ULL;

static void tick(Vapex_pod_axi_xbar* dut) {
    dut->clk_i = 0; dut->eval();
    dut->clk_i = 1; dut->eval();
}

static void set_ar_addr(Vapex_pod_axi_xbar* dut, int p, uint64_t addr) {
    // 6 x 48b packed into 9 x 32b words
    int bit_off = p * 48;
    int word    = bit_off / 32;
    int shift   = bit_off % 32;
    uint64_t mask48 = 0x0000FFFFFFFFFFFFULL;
    uint64_t val = addr & mask48;
    dut->slv_ar_addr_i[word] &= ~(mask48 << shift);
    dut->slv_ar_addr_i[word] |= static_cast<uint32_t>((val << shift) & 0xFFFFFFFFULL);
    if (word + 1 < 9) {
        int rem = 32 - shift;
        uint32_t hi_mask = static_cast<uint32_t>((mask48 >> rem) & 0xFFFFFFFFULL);
        dut->slv_ar_addr_i[word + 1] &= ~hi_mask;
        dut->slv_ar_addr_i[word + 1] |= static_cast<uint32_t>((val >> rem) & 0xFFFFFFFFULL);
    }
    if (shift > 16 && word + 2 < 9) {
        int rem2 = 64 - shift;
        uint32_t hi2_mask = static_cast<uint32_t>((mask48 >> rem2) & 0xFFFFFFFFULL);
        dut->slv_ar_addr_i[word + 2] &= ~hi2_mask;
        dut->slv_ar_addr_i[word + 2] |= static_cast<uint32_t>((val >> rem2) & 0xFFFFFFFFULL);
    }
}

static int issue_read_and_wait(Vapex_pod_axi_xbar* dut, int slv_p, uint64_t addr, uint32_t id, uint32_t* out_word0, uint8_t* out_resp) {
    for (int i = 0; i < 9; i++) dut->slv_ar_addr_i[i] = 0;
    set_ar_addr(dut, slv_p, addr);
    dut->slv_ar_valid_i = (1u << slv_p);
    dut->slv_ar_id_i    = (id & 0xFu) << (slv_p * 4);
    dut->slv_ar_len_i   = 0;
    dut->slv_ar_size_i  = 6u << (slv_p * 3); // 64B
    dut->slv_ar_burst_i = 1u << (slv_p * 2); // INCR

    // Wait AR handshake
    int guard = 0;
    while (guard++ < 32) {
        dut->eval();
        bool ok = (dut->slv_ar_ready_o >> slv_p) & 1;
        tick(dut);
        if (ok) break;
    }
    dut->slv_ar_valid_i = 0;
    if (guard >= 32) return -1;

    // Downstream master-side memory responder + wait slave R
    int r_guard = 0;
    while (r_guard++ < 32) {
        dut->eval();
        // Respond to any master AR immediately
        uint32_t r_vld = 0, r_lst = 0;
        uint64_t r_id  = 0;
        for (int m = 0; m < N_PORTS; m++) {
            if ((dut->mst_ar_valid_o >> m) & 1) {
                uint8_t mid = (dut->mst_ar_id_o >> (m * 7)) & 0x7Fu;
                r_vld |= (1u << m);
                r_lst |= (1u << m);
                r_id  |= (uint64_t(mid) << (m * 7));
                for (int w = 0; w < 16; w++) {
                    dut->mst_r_data_i[m * 16 + w] = (0xBEEF0000u | (m << 8) | w);
                }
            }
        }
        dut->mst_r_valid_i = r_vld;
        dut->mst_r_last_i  = r_lst;
        dut->mst_r_id_i    = r_id;
        dut->mst_r_resp_i  = 0; // OKAY

        dut->eval();
        if ((dut->slv_r_valid_o >> slv_p) & 1) {
            *out_word0 = dut->slv_r_data_o[slv_p * 16];
            *out_resp  = (dut->slv_r_resp_o >> (slv_p * 2)) & 0x3;
            tick(dut);
            dut->mst_r_valid_i = 0;
            return 0;
        }
        tick(dut);
    }
    return -2;
}

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    auto* dut = new Vapex_pod_axi_xbar;

    dut->rst_ni = 0;
    dut->test_i = 0;
    dut->slv_aw_valid_i = 0;
    dut->slv_w_valid_i  = 0;
    dut->slv_b_ready_i  = (1u << N_PORTS) - 1u;
    dut->slv_ar_valid_i = 0;
    dut->slv_r_ready_i  = (1u << N_PORTS) - 1u;
    dut->mst_aw_ready_i = (1u << N_PORTS) - 1u;
    dut->mst_w_ready_i  = (1u << N_PORTS) - 1u;
    dut->mst_b_valid_i  = 0;
    dut->mst_ar_ready_i = (1u << N_PORTS) - 1u;
    dut->mst_r_valid_i  = 0;
    dut->mst_r_last_i   = 0;
    dut->mst_r_resp_i   = 0;
    dut->mst_r_id_i     = 0;

    tick(dut); tick(dut);
    dut->rst_ni = 1;
    tick(dut);

    uint32_t links = dut->perf_active_links_o;
    uint32_t word0 = 0;
    uint8_t  resp  = 0;

    // 1) Valid Tile 0 -> Tile 3 L1 read (always connected in Mode 1 & 2)
    if (issue_read_and_wait(dut, 0, TILE_L1_BASE + 3 * TILE_L1_STRIDE + 0x40, 1, &word0, &resp) != 0 || resp != 0) {
        std::printf("FAIL: T0->T3 L1 read resp=%u word0=0x%08x\n", resp, word0);
        return 1;
    }

    // 2) Valid Ext U0 (slv 4) -> Tile 0 (mst 0) read
    if (issue_read_and_wait(dut, 4, TILE_L1_BASE + 0 * TILE_L1_STRIDE + 0x80, 2, &word0, &resp) != 0 || resp != 0) {
        std::printf("FAIL: U0->T0 read resp=%u word0=0x%08x\n", resp, word0);
        return 1;
    }

    // 3) Blocked Ext U0 (slv 4) -> Ext U1 (mst 5) must return DECERR (3) in Sparse Mode 1 & 2
    if (issue_read_and_wait(dut, 4, EXT_BASE + 1 * EXT_STRIDE + 0x40, 3, &word0, &resp) != 0 || resp != 3) {
        std::printf("FAIL: U0->U1 sparse DECERR check expected resp=3, got resp=%u\n", resp);
        return 1;
    }

    // 4) In Mode 2 (SPARSE_PAIRED), Tile 0 (slv 0) -> Ext U0 OKAY, Tile 0 -> Ext U1 DECERR!
    if (TB_SPARSE_MODE == 2) {
        if (issue_read_and_wait(dut, 0, EXT_BASE + 0 * EXT_STRIDE + 0x40, 4, &word0, &resp) != 0 || resp != 0) {
            std::printf("FAIL [SPARSE_PAIRED]: T0->U0 expected OKAY(0), got %u\n", resp);
            return 1;
        }
        if (issue_read_and_wait(dut, 0, EXT_BASE + 1 * EXT_STRIDE + 0x40, 5, &word0, &resp) != 0 || resp != 3) {
            std::printf("FAIL [SPARSE_PAIRED]: T0->U1 expected DECERR(3), got %u\n", resp);
            return 1;
        }
    }

    std::printf("[PASS] apex_pod_axi_xbar (upstream pulp-platform/axi, SPARSE_MODE=%d): "
                "ActiveLinks=%u/36 | T0->T3=OKAY | U0->T0=OKAY | U0->U1=DECERR%s\n",
                TB_SPARSE_MODE, links,
                (TB_SPARSE_MODE == 2) ? " | T0->U0=OKAY, T0->U1=DECERR" : "");

    delete dut;
    return 0;
}
