#include <cassert>
#include <cstdint>
#include <cstdio>
#include "Vapex_dram_addr_remapper.h"
#include "verilated.h"

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    auto* top = new Vapex_dram_addr_remapper;

    const char* names[] = {"BYPASS", "STRIPE_64B", "STRIPE_256B", "STRIPE_1KB", "XOR_HASH"};
    const uint64_t base = 0x80000000ULL;

    for (int mode = 0; mode < 5; mode++) {
        uint32_t ch_cnt[4] = {0, 0, 0, 0};
        for (uint64_t i = 0; i < 1024; i++) {
            uint64_t addr = base + i * 64ULL; // 64 KB contiguous SW burst
            top->cfg_mode_i = mode;
            top->addr_i     = addr;
            top->eval();

            uint64_t out_addr = top->addr_o;
            uint32_t ch_sel   = top->ch_sel_o;
            uint32_t msb_ch   = static_cast<uint32_t>((out_addr >> 28) & 0x3ULL);
            assert(ch_sel == msb_ch);
            ch_cnt[ch_sel]++;

            // Verify address outside DRAM aperture passes through untouched
            if (i == 0) {
                top->addr_i = 0x20001240ULL;
                top->eval();
                assert(top->addr_o == 0x20001240ULL);
            }
        }
        std::printf("  [REMAPPER %-11s] CH0=%3u CH1=%3u CH2=%3u CH3=%3u\n",
                    names[mode], ch_cnt[0], ch_cnt[1], ch_cnt[2], ch_cnt[3]);
        if (mode >= 1) {
            assert(ch_cnt[0] == 256 && ch_cnt[1] == 256 && ch_cnt[2] == 256 && ch_cnt[3] == 256);
        } else {
            assert(ch_cnt[0] == 1024);
        }
    }

    std::printf("[TERANOC-REMAPPER PASS] All 5 modes verified (64KB contiguous -> perfectly balanced 4ch)\n");
    delete top;
    return 0;
}
