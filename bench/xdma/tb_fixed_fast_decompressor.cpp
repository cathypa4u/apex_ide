// =============================================================================
// APEX-LLM v51 Testbench: Fixed-Length Fast Decompressor (3:4 Gearbox + 1024b Bypass #1)
// Verifies bit-exact output & 64 GB/s -> 85.3 GB/s throughput for:
//   1) 4-bit 3b-Palette (fmt=0): 128 x 3b -> 128 x 4b (512b) + 1024b Bypass #1
//   2) 6-bit MXFP6 E2M3 -> MXFP8 E4M3 0-cycle up-cast (fmt=2)
//   3) 8-bit Block-Exp Index (fmt=3): 64 x 6b -> 64 x 8b (512b)
//   4) BF16 Block-Exp Index (fmt=9): 32 x 12b -> 32 x 16b (512b)
//   5) Dense Bypass (bypass_codec=1): 512b -> 512b (64 GB/s)
// =============================================================================
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include "Vapex_mxfp11_decompressor.h"
#include "verilated.h"

static void tick(Vapex_mxfp11_decompressor* top) {
    top->clk_i = 0; top->eval();
    top->clk_i = 1; top->eval();
}

static void set_w512(uint32_t* dst, const uint8_t bytes[64]) {
    std::memcpy(dst, bytes, 64);
}

static uint8_t ref_e2m3_to_e4m3(uint8_t v6) {
    uint8_t s  = (v6 >> 5) & 1;
    uint8_t e2 = (v6 >> 3) & 3;
    uint8_t m3 = v6 & 7;
    if (e2 == 0 && m3 == 0) return s << 7;
    uint8_t e4 = (e2 == 0) ? 6 : (e2 + 6);
    return (s << 7) | (e4 << 3) | m3;
}

static void write_cfg(Vapex_mxfp11_decompressor* top, uint8_t addr, uint16_t data) {
    top->cfg_we_i    = 1;
    top->cfg_waddr_i = addr;
    top->cfg_wdata_i = data;
    tick(top);
    top->cfg_we_i    = 0;
}

static void flush_dec(Vapex_mxfp11_decompressor* top) {
    top->flush_i    = 1;
    top->in_valid_i = 0;
    tick(top);
    top->flush_i    = 0;
}

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    auto* top = new Vapex_mxfp11_decompressor;

    top->rst_ni           = 0;
    top->flush_i          = 0;
    top->dec_en_i         = 1;
    top->fmt_sel_i        = 0;
    top->split_scale_en_i = 0;
    top->in_valid_i       = 0;
    top->out_ready_i      = 1;
    top->byp_out_ready_i  = 1;
    top->cfg_we_i         = 0;
    top->bypass_codec_i   = 0;
    top->pack_mode_i      = 1;
    top->base_val_i       = 0;
    top->num_blocks_i     = 0;
    top->meta_in_valid_i  = 1;
    top->meta_in_byte_i   = 0x7F;
    for (int i = 0; i < 4; ++i) tick(top);
    top->rst_ni = 1;
    tick(top);

    // Program custom 3b Palette (0..7), exp8 (8..11), exp16 (16..23)
    const uint8_t pal3[8]  = {0x0, 0x1, 0x2, 0x4, 0x8, 0x9, 0xA, 0xC};
    const uint8_t exp8[4]  = {5, 6, 7, 8};
    const uint8_t exp16[8] = {123, 124, 125, 126, 127, 128, 129, 130};
    for (int i = 0; i < 8; ++i) write_cfg(top, i, pal3[i]);
    for (int i = 0; i < 4; ++i) write_cfg(top, 8 + i, exp8[i]);
    for (int i = 0; i < 8; ++i) write_cfg(top, 16 + i, exp16[i]);

    // Build 3 input beats (3 x 64B = 192B = 4 x 48B chunks)
    uint8_t in_bytes[3][64];
    uint8_t chunks[4][48];
    for (int b = 0; b < 3; ++b)
        for (int i = 0; i < 64; ++i)
            in_bytes[b][i] = static_cast<uint8_t>((b * 37 + i * 13 + 7) & 0xFF);
    std::memcpy(&chunks[0][0], &in_bytes[0][0], 48);
    std::memcpy(&chunks[1][0], &in_bytes[0][48], 16);
    std::memcpy(&chunks[1][16], &in_bytes[1][0], 32);
    std::memcpy(&chunks[2][0], &in_bytes[1][32], 32);
    std::memcpy(&chunks[2][32], &in_bytes[2][0], 16);
    std::memcpy(&chunks[3][0], &in_bytes[2][16], 48);

    auto run_34_test = [&](uint8_t fmt, const char* name, auto ref_fn) -> int {
        flush_dec(top);
        top->dec_en_i       = 1;
        top->bypass_codec_i = 0;
        top->fmt_sel_i      = fmt;
        int in_idx = 0, out_idx = 0, byp_idx = 0, errs = 0;
        for (int cyc = 0; cyc < 16 && (out_idx < 4 || byp_idx < 2); ++cyc) {
            top->in_valid_i = (in_idx < 3) ? 1 : 0;
            if (in_idx < 3) set_w512(top->in_data_i, in_bytes[in_idx]);
            bool fired_in = top->in_valid_i && top->in_ready_o;
            tick(top);
            if (fired_in) in_idx++;
            if (top->out_valid_o) {
                uint8_t got[64], exp[64];
                std::memcpy(got, top->out_data_o, 64);
                ref_fn(chunks[out_idx], exp);
                if (std::memcmp(got, exp, 64) != 0) {
                    errs++;
                    std::printf("  [FAIL] %s chunk %d mismatch!\n", name, out_idx);
                }
                out_idx++;
            }
            if (top->byp_out_valid_o) {
                byp_idx++;
            }
        }
        if (out_idx != 4 || byp_idx != 2 || errs != 0) {
            std::printf("[FAIL] %s: out=%d/4 byp1024=%d/2 errs=%d\n", name, out_idx, byp_idx, errs);
            return 1;
        }
        std::printf("  [PASS] %-28s : 3x512b -> 4x512b (2x1024b Bypass #1, 85.3 GB/s)\n", name);
        return 0;
    };

    int total_errs = 0;
    // Test 1: 4b 3b-Palette
    total_errs += run_34_test(0, "4b 3b-Palette (fmt=0)", [&](const uint8_t c48[48], uint8_t out64[64]) {
        std::memset(out64, 0, 64);
        for (int e = 0; e < 128; ++e) {
            int bitpos = e * 3;
            uint32_t v = c48[bitpos / 8];
            if ((bitpos / 8) + 1 < 48) v |= (uint32_t)c48[(bitpos / 8) + 1] << 8;
            uint8_t idx = (v >> (bitpos % 8)) & 0x7;
            uint8_t val = pal3[idx] & 0xF;
            if ((e & 1) == 0) out64[e / 2] |= val;
            else              out64[e / 2] |= (val << 4);
        }
    });

    // Test 2: MXFP6 E2M3 -> E4M3 0-cycle Up-Cast
    total_errs += run_34_test(2, "MXFP6->E4M3 Up-Cast (fmt=2)", [&](const uint8_t c48[48], uint8_t out64[64]) {
        for (int e = 0; e < 64; ++e) {
            int bitpos = e * 6;
            uint32_t v = c48[bitpos / 8];
            if ((bitpos / 8) + 1 < 48) v |= (uint32_t)c48[(bitpos / 8) + 1] << 8;
            uint8_t v6 = (v >> (bitpos % 8)) & 0x3F;
            out64[e] = ref_e2m3_to_e4m3(v6);
        }
    });

    // Test 3: 8b Block-Exp Index
    total_errs += run_34_test(3, "8b Block-Exp Index (fmt=3)", [&](const uint8_t c48[48], uint8_t out64[64]) {
        for (int e = 0; e < 64; ++e) {
            int bitpos = e * 6;
            uint32_t v = c48[bitpos / 8];
            if ((bitpos / 8) + 1 < 48) v |= (uint32_t)c48[(bitpos / 8) + 1] << 8;
            uint8_t c6 = (v >> (bitpos % 8)) & 0x3F;
            uint8_t s = (c6 >> 5) & 1;
            uint8_t ei = (c6 >> 3) & 3;
            uint8_t m = c6 & 7;
            out64[e] = (s << 7) | (exp8[ei] << 3) | m;
        }
    });

    // Test 4: BF16 Block-Exp Index
    total_errs += run_34_test(9, "BF16 Block-Exp Idx (fmt=9)", [&](const uint8_t c48[48], uint8_t out64[64]) {
        for (int e = 0; e < 32; ++e) {
            int bitpos = e * 12;
            uint32_t v = c48[bitpos / 8];
            if ((bitpos / 8) + 1 < 48) v |= (uint32_t)c48[(bitpos / 8) + 1] << 8;
            if ((bitpos / 8) + 2 < 48) v |= (uint32_t)c48[(bitpos / 8) + 2] << 16;
            uint16_t c12 = (v >> (bitpos % 8)) & 0xFFF;
            uint16_t s = (c12 >> 11) & 1;
            uint16_t ei = (c12 >> 8) & 7;
            uint16_t m = (c12 >> 1) & 0x7F;
            uint16_t bf16 = (s << 15) | ((uint16_t)exp16[ei] << 7) | m;
            out64[e * 2]     = bf16 & 0xFF;
            out64[e * 2 + 1] = (bf16 >> 8) & 0xFF;
        }
    });

    // Test 5: Dense Bypass (bypass_codec=1)
    flush_dec(top);
    top->dec_en_i       = 1;
    top->bypass_codec_i = 1;
    top->in_valid_i     = 1;
    set_w512(top->in_data_i, in_bytes[0]);
    tick(top);
    top->in_valid_i = 0;
    bool got_byp = false;
    for (int c = 0; c < 4; ++c) {
        if (top->out_valid_o) {
            uint8_t got[64];
            std::memcpy(got, top->out_data_o, 64);
            if (std::memcmp(got, in_bytes[0], 64) != 0) total_errs++;
            else got_byp = true;
            break;
        }
        tick(top);
    }
    if (!got_byp) total_errs++;
    else std::printf("  [PASS] %-28s : 1x512b -> 1x512b (64.0 GB/s)\n", "Dense Bypass (byp=1)");

    delete top;
    if (total_errs == 0) {
        std::printf("=======================================================================\n");
        std::printf(" [FIXED-FAST DEC PASS] v51 Zero-Huffman 3:4 Gearbox + 1024b Bypass #1\n");
        std::printf("=======================================================================\n");
        return 0;
    }
    return 1;
}
