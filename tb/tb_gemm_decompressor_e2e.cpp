#include <iostream>
#include <iomanip>
#include <vector>
#include <cmath>
#include <cstring>
#include <cassert>
#include <cstdint>
#include "Vapex_hybrid_tile_top.h"
#include "verilated.h"
#include "../sw/hal/apex_hybrid_cfg.h"
#include "../sw/hal/apex_lut_tables.h"

static float fp32_from_u32(uint32_t u) {
    float f = 0.0f;
    std::memcpy(&f, &u, sizeof(float));
    return f;
}
static float decode_e2m1_ref(uint8_t nib) {
    static const float lut[8] = {0.0f, 0.5f, 1.0f, 1.5f, 2.0f, 3.0f, 4.0f, 6.0f};
    float v = lut[nib & 7u];
    return (nib & 8u) ? -v : v;
}
static float decode_e4m3_ref(uint8_t raw) {
    uint8_t s = (raw >> 7) & 1u, e = (raw >> 3) & 0xFu, m = raw & 7u;
    float v = (e == 0) ? (std::ldexp((float)m, -9)) : (std::ldexp((float)(8 + m), (int)e - 10));
    return s ? -v : v;
}

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    auto* tile = new Vapex_hybrid_tile_top;

    constexpr int SB_BYTES   = APEX_TCDM_SB_W / 8;
    constexpr int SB_WORDS   = APEX_TCDM_SB_W / 32;
    constexpr int L2_WORDS   = APEX_XDMA_L2_BITS / 32;
    constexpr int XDMA_BYTES = APEX_XDMA_TCDM_BITS / 8;
    constexpr int A_BYTES    = APEX_GEMM_HCI_A_BITS / 8;
    constexpr int B_BYTES    = APEX_GEMM_HCI_B_BITS / 8;
    constexpr int C_BYTES    = APEX_GEMM_HCI_C_BITS / 8;
    constexpr int R_TILE     = APEX_GEMM_RTL_ROW;
    constexpr int C_TILE     = APEX_GEMM_RTL_COL;
    constexpr int K_BASE     = APEX_GEMM_RTL_BASE_K;
    constexpr int ACC_SC     = APEX_GEMM_RTL_ACC_SCALE;
    constexpr int ROW_BYTES  = K_BASE * 2; // BASE_K * 16b

    auto tick = [&]() { tile->clk_i = 0; tile->eval(); tile->clk_i = 1; tile->eval(); };
    auto mmio_write = [&](uint32_t addr, uint32_t data) {
        tile->ctrl_req_i = 1; tile->ctrl_we_i = 1; tile->ctrl_addr_i = addr; tile->ctrl_wdata_i = data;
        tick(); tile->ctrl_req_i = 0; tile->ctrl_we_i = 0;
    };
    auto mmio_read = [&](uint32_t addr) -> uint32_t {
        tile->ctrl_req_i = 1; tile->ctrl_we_i = 0; tile->ctrl_addr_i = addr;
        tick(); tile->ctrl_req_i = 0; return tile->ctrl_rdata_o;
    };
    auto peek_tcdm_bytes = [&](uint32_t addr) -> std::vector<uint8_t> {
        tile->tcdm_peek_addr_i = addr; tile->eval();
        std::vector<uint8_t> res(SB_BYTES, 0);
        for (int w = 0; w < SB_WORDS; w++) {
            uint32_t word = tile->tcdm_peek_data_o[w];
            res[w*4+0] = (word >> 0) & 0xFFu; res[w*4+1] = (word >> 8) & 0xFFu;
            res[w*4+2] = (word >> 16) & 0xFFu; res[w*4+3] = (word >> 24) & 0xFFu;
        }
        return res;
    };
    auto xdma_write_raw = [&](uint32_t dst_l1, const std::vector<uint8_t>& flat_buf) {
        int nbeats = ((int)flat_buf.size() + XDMA_BYTES - 1) / XDMA_BYTES;
        mmio_write(APEX_XDMA_MMIO_BASE + 0x00, 0x80000000u);
        mmio_write(APEX_XDMA_MMIO_BASE + 0x04, dst_l1);
        mmio_write(APEX_XDMA_MMIO_BASE + 0x08, (uint32_t)nbeats);
        mmio_write(APEX_XDMA_MMIO_BASE + 0x0C, (uint32_t)XDMA_BYTES);
        mmio_write(APEX_XDMA_MMIO_BASE + 0x18, 0u);
        mmio_write(APEX_XDMA_MMIO_BASE + 0x20, 1u);
        int idx = 0;
        for (int c = 0; c < 100 && idx < nbeats; c++) {
            tile->floo_l2_rx_valid_i = 1;
            for (int w = 0; w < L2_WORDS; w++) {
                uint32_t word = 0;
                for (int b = 0; b < 4; b++) {
                    int off = idx * XDMA_BYTES + w * 4 + b;
                    if (off < (int)flat_buf.size()) word |= ((uint32_t)flat_buf[off] << (b * 8));
                }
                tile->floo_l2_rx_data_i[w] = word;
            }
            tile->eval();
            if (tile->floo_l2_rx_ready_o) idx++;
            tick();
        }
        tile->floo_l2_rx_valid_i = 0;
        while ((mmio_read(APEX_XDMA_MMIO_BASE + 0x24) & 1u) != 0u) tick();
    };

    tile->rst_ni = 0; tile->tile_id_i = 0;
    tile->ctrl_req_i = 0; tile->ctrl_we_i = 0; tile->floo_l2_rx_valid_i = 0;
    tile->spatz_sfu_op_i = 0; tile->spatz_ssr_auto_sfu_en_i = 0;
    tile->rvv_req_i = 0; tile->rvv_we_i = 0; tile->rvv_addr_i = 0;
    tile->rvv_lut_valid_i = 0; tile->rvv_lut_op_i = 0; tile->rvv_lut_fmt_i = 0;
    tile->tcdm_peek_addr_i = 0; tile->scale_peek_addr_i = 0;
    tile->br_gemm_req_i = 0; tile->br_xdma_req_i = 0; tile->br_vpu_req_i = 0;
    for (int i = 0; i < 4; i++) tick();
    tile->rst_ni = 1;

    // =========================================================================
    // TEST 1: Config-Driven 11-Format AXI-Stream Decompressor + SoA Scale SRAM
    // =========================================================================
    std::cout << "=======================================================================\n";
    std::cout << " [TEST 1] Config-Driven 11-Fmt Decompressor (" << APEX_XDMA_L2_BITS
              << "b, " << APEX_XDMA_DEC_CLUSTERS << "x" << APEX_XDMA_DEC_WAYS << "w)\n";
    std::cout << "-----------------------------------------------------------------------\n";
    if (APEX_XDMA_DEC_EN) {
        for (uint8_t fmt = 0; fmt < 11; fmt++) {
            const uint8_t base_scale = (uint8_t)(120 + fmt);
            const uint8_t NUM_BLKS   = 2;
            mmio_write(APEX_XDMA_MMIO_BASE + 0x00, 0x80000000u);
            mmio_write(APEX_XDMA_MMIO_BASE + 0x04, 0x00000000u);
            mmio_write(APEX_XDMA_MMIO_BASE + 0x08, NUM_BLKS);
            mmio_write(APEX_XDMA_MMIO_BASE + 0x0C, (uint32_t)XDMA_BYTES);
            mmio_write(APEX_XDMA_MMIO_BASE + 0x10, 0x000E0000u);
            mmio_write(APEX_XDMA_MMIO_BASE + 0x34, (1u << 16) | ((uint32_t)base_scale << 8) | NUM_BLKS);
            mmio_write(APEX_XDMA_MMIO_BASE + 0x38, base_scale);
            mmio_write(APEX_XDMA_MMIO_BASE + 0x38, base_scale);
            mmio_write(APEX_XDMA_MMIO_BASE + 0x18, (1u << 10) | ((uint32_t)fmt << 6) | (1u << 5));
            mmio_write(APEX_XDMA_MMIO_BASE + 0x20, 1u);

            int guard = 0;
            while ((mmio_read(APEX_XDMA_MMIO_BASE + 0x24) & 1u) != 0u && guard < 600) {
                tile->floo_l2_rx_valid_i = 1;
                for (int w = 0; w < L2_WORDS; w++)
                    tile->floo_l2_rx_data_i[w] = 0x12345678u ^ (fmt * 0x01010101u + w);
                tick(); guard++;
            }
            tile->floo_l2_rx_valid_i = 0;
            assert(guard < 600 && "Decompressor timeout!");
            tile->scale_peek_addr_i = 0x000E0000u; tile->eval();
            uint32_t exp_scale = ((uint32_t)base_scale) | ((uint32_t)base_scale << 8) |
                                 ((uint32_t)base_scale << 16) | ((uint32_t)base_scale << 24);
            assert(tile->scale_peek_data_o == exp_scale && "SoA Scale SRAM mismatch!");
        }
        std::cout << "  All 11 Formats + SoA Scale SRAM                    : PASS\n";
    }

    // =========================================================================
    // TEST 2: Config-Driven Whole v7 GEMM (A=" << APEX_GEMM_HCI_A_BITS << "b, B=" << APEX_GEMM_HCI_B_BITS << "b, C=" << APEX_GEMM_HCI_C_BITS << "b)
    // =========================================================================
    std::cout << "=======================================================================\n";
    std::cout << " [TEST 2] Config-Driven Whole v7 GEMM (" << R_TILE << "x" << C_TILE
              << "xK" << K_BASE << ", ACC=" << ACC_SC << ", A/B/C="
              << APEX_GEMM_HCI_A_BITS << "/" << APEX_GEMM_HCI_B_BITS << "/" << APEX_GEMM_HCI_C_BITS << "b)\n";
    std::cout << "-----------------------------------------------------------------------\n";

    // Place A at 0x0000 and B at 4*SB_BYTES (distinct superbank pair -> 0 conflict)
    const uint32_t ADDR_A = 0x0000u;
    const uint32_t ADDR_B = (uint32_t)(4 * SB_BYTES);
    const uint32_t ADDR_C = (uint32_t)(16 * SB_BYTES);

    if (APEX_GEMM_DPE_EN) {
        std::cout << "  [INFO] APEX_GEMM_DPE_EN=1 -> Legacy v7 GEMM skipped (verified by sim-gemm-dpe-8blk)\n";
        delete tile; return 0;
    }
    std::vector<uint8_t> buf_a(std::max(A_BYTES, R_TILE * ROW_BYTES), 0), buf_b(std::max(B_BYTES, C_TILE * ROW_BYTES), 0);
    for (int m = 0; m < R_TILE; m++)
        for (int k = 0; k < K_BASE; k++)
            buf_a[m * ROW_BYTES + k] = (uint8_t)((int8_t)((m * 5 + k) % 11 - 5));
    for (int n = 0; n < C_TILE; n++)
        for (int k = 0; k < K_BASE; k++)
            buf_b[n * ROW_BYTES + k] = (uint8_t)((int8_t)((n * 7 + k) % 9 - 4));

    xdma_write_raw(ADDR_A, buf_a);
    xdma_write_raw(ADDR_B, buf_b);

    mmio_write(APEX_GEMM_MMIO_BASE + 0x00, ADDR_A);
    mmio_write(APEX_GEMM_MMIO_BASE + 0x04, ADDR_B);
    mmio_write(APEX_GEMM_MMIO_BASE + 0x08, ADDR_C);
    mmio_write(APEX_GEMM_MMIO_BASE + 0x0C, ((uint32_t)R_TILE << 16) | (uint32_t)C_TILE);
    mmio_write(APEX_GEMM_MMIO_BASE + 0x10, ((uint32_t)K_BASE << 16) | (0u << 3) | 0u);
    mmio_write(APEX_GEMM_MMIO_BASE + 0x14, ((uint32_t)ROW_BYTES << 16) | (uint32_t)ROW_BYTES);
    mmio_write(APEX_GEMM_MMIO_BASE + 0x18, ((uint32_t)(C_TILE * ACC_SC * 4) << 16) | (127u << 8) | 127u);
    mmio_write(APEX_GEMM_MMIO_BASE + 0x1C, (1u << 16) | (1u << 8) | 1u);
    mmio_write(APEX_GEMM_MMIO_BASE + 0x20, 1u);

    int guard = 0;
    while (tile->tile_busy_o && guard < 200) { tick(); guard++; }
    assert(guard < 200 && "Config-driven INT8 GEMM timeout!");

    auto c_bytes = peek_tcdm_bytes(ADDR_C);
    for (int m = 0; m < R_TILE; m++) {
        for (int n = 0; n < C_TILE; n++) {
            int32_t ref = 0;
            for (int k = 0; k < K_BASE; k++) {
                int8_t va = (int8_t)buf_a[m * ROW_BYTES + k];
                int8_t vb = (int8_t)buf_b[n * ROW_BYTES + k];
                ref += (int32_t)va * (int32_t)vb;
            }
            int idx = m * (C_TILE * ACC_SC) + n;
            int32_t got = (int32_t)(
                ((uint32_t)c_bytes[idx*4+0] << 0)  | ((uint32_t)c_bytes[idx*4+1] << 8) |
                ((uint32_t)c_bytes[idx*4+2] << 16) | ((uint32_t)c_bytes[idx*4+3] << 24));
            assert(got == ref && "Config-driven INT8xINT8 GEMM mismatch!");
        }
    }
    std::cout << "  Whole v7 GEMM INT8xINT8 -> INT32 (" << R_TILE << "x" << C_TILE << "x" << K_BASE << ")         : "
              << (R_TILE * C_TILE) << "/" << (R_TILE * C_TILE) << " BIT-EXACT PASS\n";

    // TEST 2B: W4A8 MXFP8 x MXFP4 -> FP32 (auto-sized to R_EFF x N_EFF x 2*K_BASE)
    constexpr int R_W4A8 = (ACC_SC == 2) ? R_TILE : (R_TILE / 2);
    constexpr int N_W4A8 = C_TILE * 2;
    constexpr int K_W4A8 = K_BASE * 2;
    std::vector<uint8_t> mx_a(A_BYTES, 0), mx_b(B_BYTES, 0);
    for (int m = 0; m < R_W4A8; m++)
        for (int k = 0; k < K_W4A8; k++)
            mx_a[m * ROW_BYTES + k] = (uint8_t)(0x38u + ((m + k) & 7u));
    for (int col_c = 0; col_c < C_TILE; col_c++) {
        for (int half = 0; half < 2; half++) {
            for (int k = 0; k < K_W4A8; k++) {
                uint8_t nib = (uint8_t)((col_c * 2 + half + k) & 7u);
                int off = col_c * ROW_BYTES + half * K_BASE + (k / 2);
                if ((k & 1) == 0) mx_b[off] |= nib;
                else              mx_b[off] |= (nib << 4);
            }
        }
    }
    xdma_write_raw(ADDR_A, mx_a);
    xdma_write_raw(ADDR_B, mx_b);
    const uint32_t ADDR_C2 = (uint32_t)(20 * SB_BYTES);
    mmio_write(APEX_GEMM_MMIO_BASE + 0x00, ADDR_A);
    mmio_write(APEX_GEMM_MMIO_BASE + 0x04, ADDR_B);
    mmio_write(APEX_GEMM_MMIO_BASE + 0x08, ADDR_C2);
    mmio_write(APEX_GEMM_MMIO_BASE + 0x0C, ((uint32_t)R_W4A8 << 16) | (uint32_t)N_W4A8);
    mmio_write(APEX_GEMM_MMIO_BASE + 0x10, ((uint32_t)K_W4A8 << 16) | (3u << 3) | 2u);
    mmio_write(APEX_GEMM_MMIO_BASE + 0x14, ((uint32_t)ROW_BYTES << 16) | (uint32_t)K_BASE);
    mmio_write(APEX_GEMM_MMIO_BASE + 0x18, ((uint32_t)(N_W4A8 * 4) << 16) | (127u << 8) | 127u);
    mmio_write(APEX_GEMM_MMIO_BASE + 0x1C, (1u << 16) | (1u << 8) | 1u);
    mmio_write(APEX_GEMM_MMIO_BASE + 0x20, 1u);

    guard = 0;
    while (tile->tile_busy_o && guard < 200) { tick(); guard++; }
    assert(guard < 200 && "Config-driven W4A8 GEMM timeout!");

    auto c_fp32 = peek_tcdm_bytes(ADDR_C2);
    for (int m = 0; m < R_W4A8; m++) {
        for (int n = 0; n < N_W4A8; n++) {
            float ref = 0.0f;
            int col_c = n / 2, half_off = (n & 1) ? K_BASE : 0;
            for (int k = 0; k < K_W4A8; k++) {
                float va = decode_e4m3_ref(mx_a[m * ROW_BYTES + k]);
                uint8_t byte_b = mx_b[col_c * ROW_BYTES + half_off + (k / 2)];
                uint8_t nib = (k & 1) ? ((byte_b >> 4) & 0xFu) : (byte_b & 0xFu);
                ref += va * decode_e2m1_ref(nib);
            }
            int idx = m * N_W4A8 + n;
            uint32_t got_u32 =
                ((uint32_t)c_fp32[idx*4+0] << 0)  | ((uint32_t)c_fp32[idx*4+1] << 8) |
                ((uint32_t)c_fp32[idx*4+2] << 16) | ((uint32_t)c_fp32[idx*4+3] << 24);
            float got = fp32_from_u32(got_u32);
            assert(std::fabs(got - ref) < 1e-2f && "Config-driven W4A8 FP32 mismatch!");
        }
    }
    std::cout << "  Whole v7 GEMM MXFP8xMXFP4 -> FP32 (" << R_W4A8 << "x" << N_W4A8 << "x" << K_W4A8 << ")      : "
              << (R_W4A8 * N_W4A8) << "/" << (R_W4A8 * N_W4A8) << " FP32 PASS\n";

    // =========================================================================
    // TEST 3: Spatz-32 CONCURRENT Mode A (Std RVV + LUT) & Mode B (SSR + LUT)
    // =========================================================================
    std::cout << "=======================================================================\n";
    std::cout << " [TEST 3] Spatz-32 Concurrent Mode A & Mode B (" << APEX_SPATZ_DLEN << "b, " << APEX_SPATZ_LANES << " lanes)\n";
    std::cout << "-----------------------------------------------------------------------\n";
    for (uint32_t i = 0; i < APEX_SPATZ_LUT_WORDS32; i++) {
        mmio_write(APEX_LUT_MMIO_BASE + (0u << 8) + (i << 2), APEX_LUT_SILU_128x16[i]);
        mmio_write(APEX_LUT_MMIO_BASE + (2u << 8) + (i << 2), APEX_LUT_EXP2_128x16[i]);
        mmio_write(APEX_LUT_MMIO_BASE + (3u << 8) + (i << 2), APEX_LUT_RSQRT_128x16[i]);
    }
    tile->spatz_sfu_op_i = 0;
    tile->spatz_ssr_auto_sfu_en_i = 1;
    mmio_write(APEX_SSR_MMIO_BASE + 0x00, 0x0000u);
    mmio_write(APEX_SSR_MMIO_BASE + 0x04, APEX_SPATZ_DLEN / 8);
    mmio_write(APEX_SSR_MMIO_BASE + 0x08, 4u);
    mmio_write(APEX_SSR_MMIO_BASE + 0x10, 0x0800u);
    mmio_write(APEX_SSR_MMIO_BASE + 0x14, APEX_SPATZ_DLEN / 8);
    mmio_write(APEX_SSR_MMIO_BASE + 0x18, 4u);
    mmio_write(APEX_SSR_MMIO_BASE + 0x3C, 0u);
    mmio_write(APEX_SSR_MMIO_BASE + 0x40, 0x3u);

    int rvv_ld_issued = 0, rvv_ld_rcvd = 0, rvv_lut_issued = 0, rvv_lut_rcvd = 0;
    for (int cyc = 0; cyc < 100; cyc++) {
        if (rvv_ld_issued < 2) {
            tile->rvv_req_i = 1; tile->rvv_we_i = 0; tile->rvv_addr_i = 0x0200u + rvv_ld_issued * (APEX_SPATZ_DLEN / 8);
        } else tile->rvv_req_i = 0;
        if (rvv_lut_issued < 3) {
            tile->rvv_lut_valid_i = 1; tile->rvv_lut_op_i = 3; tile->rvv_lut_fmt_i = 0;
            tile->rvv_lut_data_i[0] = 0x40800000u;
        } else tile->rvv_lut_valid_i = 0;
        tile->eval();
        if (tile->rvv_req_i && tile->rvv_gnt_o) rvv_ld_issued++;
        if (tile->rvv_lut_valid_i && tile->rvv_lut_ready_o) rvv_lut_issued++;
        tick();
        if (tile->rvv_rvalid_o)     rvv_ld_rcvd++;
        if (tile->rvv_lut_rvalid_o) rvv_lut_rcvd++;
        if (!tile->tile_busy_o && rvv_ld_rcvd == 2 && rvv_lut_rcvd == 3) break;
    }
    tile->rvv_req_i = 0; tile->rvv_lut_valid_i = 0;
    uint32_t ssr_beats = mmio_read(APEX_SSR_MMIO_BASE + 0x48);
    assert(rvv_ld_rcvd == 2 && rvv_lut_rcvd == 3 && ssr_beats == 8);
    std::cout << "  Mode A (Std RVV VLSU + Bank-3 RSQRT LUT)           : 2 LD + 3 LUT PASS\n";
    std::cout << "  Mode B (" << APEX_SPATZ_DLEN << "b SSR + Bank-0 SiLU LUT, Concurrent)   : " << ssr_beats << " SSR Beats PASS\n";
    std::cout << "=======================================================================\n";
    delete tile;
    return 0;
}
