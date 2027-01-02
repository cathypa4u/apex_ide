#include "Vapex_noc_n_to_m_bridge.h"
#include "verilated.h"
#include <cstdint>
#include <cstdio>
#include <cstdlib>

#ifndef TB_N_EXT
#define TB_N_EXT 4
#endif
#ifndef TB_M_INT
#define TB_M_INT 2
#endif

static void tick(Vapex_noc_n_to_m_bridge* dut) {
    dut->clk_i = 0; dut->eval();
    dut->clk_i = 1; dut->eval();
}

static void set_wide(VlWide<16>* arr, int idx, uint32_t tag) {
    // Fallback for different DATA_W: handled via uint32_t pointer below
    (void)arr; (void)idx; (void)tag;
}

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    auto* dut = new Vapex_noc_n_to_m_bridge;

    dut->rst_ni = 0;
    dut->ing_ext_valid_i = 0;
    dut->ing_ext_last_i  = 0;
    dut->ing_int_ready_i = (1u << TB_M_INT) - 1u;
    dut->egr_int_valid_i = 0;
    dut->egr_int_last_i  = 0;
    dut->egr_ext_ready_i = (1u << TB_N_EXT) - 1u;
    for (int e = 0; e < TB_N_EXT; e++) {
        for (int w = 0; w < 16; w++) dut->ing_ext_data_i[e * 16 + w] = 0;
        dut->ing_ext_meta_i = 0;
    }
    for (int m = 0; m < TB_M_INT; m++) {
        for (int w = 0; w < 16; w++) dut->egr_int_data_i[m * 16 + w] = 0;
        dut->egr_int_meta_i = 0;
    }
    tick(dut); tick(dut);
    dut->rst_ni = 1;
    tick(dut);

    // Send 2-beat bursts simultaneously from ALL N_EXT external planes (burst-safe!)
    int sent[TB_N_EXT] = {};
    int ing_rx = 0;
    const int BEATS_PER_EXT = 4; // 2 bursts x 2 beats
    uint32_t last_src[TB_M_INT];
    bool locked[TB_M_INT] = {};
    for (int m = 0; m < TB_M_INT; m++) last_src[m] = 0;

    for (int cyc = 0; cyc < 40; cyc++) {
        uint32_t vld = 0, lst = 0;
        uint64_t meta = 0;
        for (int e = 0; e < TB_N_EXT; e++) {
            if (sent[e] < BEATS_PER_EXT) {
                vld |= (1u << e);
                bool is_last = ((sent[e] & 1) == 1);
                if (is_last) lst |= (1u << e);
                uint32_t tag = 0xE0000000u | (e << 8) | sent[e];
                for (int w = 0; w < 16; w++) dut->ing_ext_data_i[e * 16 + w] = tag ^ w;
                meta |= (uint64_t(e & 0xFu) << (e * 16));
            }
        }
        dut->ing_ext_valid_i = vld;
        dut->ing_ext_last_i  = lst;
        dut->ing_ext_meta_i  = meta;
        dut->eval();

        // Check output integrity and burst lock (no mid-burst interleaving!)
        for (int m = 0; m < TB_M_INT; m++) {
            if ((dut->ing_int_valid_o >> m) & 1) {
                uint32_t src = (dut->ing_int_meta_o >> (m * 16)) & 0xFu;
                bool is_last = (dut->ing_int_last_o >> m) & 1;
                if (locked[m] && src != last_src[m]) {
                    std::printf("FAIL [N=%d->M=%d]: mid-burst interleave on int[%d] (%u vs %u)\n",
                                TB_N_EXT, TB_M_INT, m, last_src[m], src);
                    return 1;
                }
                locked[m] = !is_last;
                last_src[m] = src;
                ing_rx++;
            }
        }
        for (int e = 0; e < TB_N_EXT; e++) {
            if (((vld >> e) & 1) && ((dut->ing_ext_ready_o >> e) & 1)) sent[e]++;
        }
        tick(dut);
    }

    int expected_ing = TB_N_EXT * BEATS_PER_EXT;
    if (ing_rx != expected_ing) {
        std::printf("FAIL [N=%d->M=%d]: ing_rx=%d expected=%d\n",
                    TB_N_EXT, TB_M_INT, ing_rx, expected_ing);
        return 1;
    }

    // Egress smoke test: send 2 beats from each M_INT internal plane
    int e_sent[TB_M_INT] = {};
    int egr_rx = 0;
    for (int cyc = 0; cyc < 30; cyc++) {
        uint32_t vld = 0, lst = 0;
        for (int m = 0; m < TB_M_INT; m++) {
            if (e_sent[m] < 2) {
                vld |= (1u << m);
                if (e_sent[m] == 1) lst |= (1u << m);
                for (int w = 0; w < 16; w++) dut->egr_int_data_i[m * 16 + w] = 0x50000000u | (m << 8) | e_sent[m] ^ w;
            }
        }
        dut->egr_int_valid_i = vld;
        dut->egr_int_last_i  = lst;
        dut->eval();
        for (int e = 0; e < TB_N_EXT; e++) {
            if ((dut->egr_ext_valid_o >> e) & 1) egr_rx++;
        }
        for (int m = 0; m < TB_M_INT; m++) {
            if (((vld >> m) & 1) && ((dut->egr_int_ready_o >> m) & 1)) e_sent[m]++;
        }
        tick(dut);
    }

    if (egr_rx != TB_M_INT * 2) {
        std::printf("FAIL [N=%d->M=%d]: egr_rx=%d expected=%d\n",
                    TB_N_EXT, TB_M_INT, egr_rx, TB_M_INT * 2);
        return 1;
    }

    std::printf("[PASS] apex_noc_n_to_m_bridge (N_EXT=%d <-> M_INT=%d): "
                "Ing=%d/%d (burst-safe, 0 interleave) | Egr=%d/%d | Rot=%u | Conf=%u\n",
                TB_N_EXT, TB_M_INT, ing_rx, expected_ing, egr_rx, TB_M_INT * 2,
                dut->perf_rot_cnt_o, dut->perf_conflict_cnt_o);

    delete dut;
    return 0;
}
