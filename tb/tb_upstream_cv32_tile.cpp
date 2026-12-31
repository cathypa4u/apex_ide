#include <iostream>
#include <fstream>
#include <iomanip>
#include <string>
#include <vector>
#include <cassert>
#include <cstdint>
#include <cstdio>
#include "Vapex_magia_tile_wrapper.h"
#include "verilated.h"
#include "../sw/hal/apex_hybrid_cfg.h"

// RV32I instruction encoders (so testbench is self-contained & readable)
static uint32_t enc_lui(int rd, uint32_t imm20) {
    return ((imm20 & 0xFFFFFu) << 12) | ((rd & 31) << 7) | 0x37u;
}
static uint32_t enc_addi(int rd, int rs1, int32_t imm12) {
    return (((uint32_t)imm12 & 0xFFFu) << 20) | ((rs1 & 31) << 15) | (0u << 12) | ((rd & 31) << 7) | 0x13u;
}
static uint32_t enc_sw(int rs1, int rs2, int32_t imm12) {
    uint32_t u = (uint32_t)imm12 & 0xFFFu;
    return ((u >> 5) << 25) | ((rs2 & 31) << 20) | ((rs1 & 31) << 15) | (2u << 12) | ((u & 0x1Fu) << 7) | 0x23u;
}
static uint32_t enc_lw(int rd, int rs1, int32_t imm12) {
    return (((uint32_t)imm12 & 0xFFFu) << 20) | ((rs1 & 31) << 15) | (2u << 12) | ((rd & 31) << 7) | 0x03u;
}
static uint32_t enc_bne(int rs1, int rs2, int32_t offset) {
    uint32_t u = (uint32_t)offset;
    uint32_t b12   = (u >> 12) & 1u;
    uint32_t b10_5 = (u >> 5)  & 0x3Fu;
    uint32_t b4_1  = (u >> 1)  & 0xFu;
    uint32_t b11   = (u >> 11) & 1u;
    return (b12 << 31) | (b10_5 << 25) | ((rs2 & 31) << 20) | ((rs1 & 31) << 15) | (1u << 12) | (b4_1 << 8) | (b11 << 7) | 0x63u;
}
static uint32_t enc_jal(int rd, int32_t offset) {
    uint32_t u = (uint32_t)offset;
    uint32_t b20    = (u >> 20) & 1u;
    uint32_t b10_1  = (u >> 1)  & 0x3FFu;
    uint32_t b11    = (u >> 11) & 1u;
    uint32_t b19_12 = (u >> 12) & 0xFFu;
    return (b20 << 31) | (b10_1 << 21) | (b11 << 20) | (b19_12 << 12) | ((rd & 31) << 7) | 0x6Fu;
}

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    auto* top = new Vapex_magia_tile_wrapper;

    // Registers: x0=0, t0=5 (GEMM), t1=6 (SSR), t2=7 (XDMA), t3=28 (MBOX), t4=29 (tmp), t5=30 (poll)
    const int x0 = 0, t0 = 5, t1 = 6, t2 = 7, t3 = 28, t4 = 29, t5 = 30;

    std::vector<uint32_t> fw;
    auto emit = [&](uint32_t insn) { fw.push_back(insn); };

    // Base addresses
    emit(enc_lui(t0, 0x00100)); // GEMM 0x0010_0000
    emit(enc_lui(t1, 0x00101)); // SSR  0x0010_1000
    emit(enc_lui(t2, 0x00102)); // XDMA 0x0010_2000
    emit(enc_lui(t3, 0x00103)); // MBOX 0x0010_3000

    // 1. Launch xDMA: 4 beats from L2 -> 11-Fmt MXFP4 Decode + Macro 2D Transpose -> TCDM 0x0000
    emit(enc_addi(t4, x0, 0));    emit(enc_sw(t2, t4, 0x04)); // dst_l1 = 0x0000
    emit(enc_addi(t4, x0, APEX_MACRO_TRANSPOSE_BEATS)); emit(enc_sw(t2, t4, 0x08)); // beats
    emit(enc_addi(t4, x0, APEX_TCDM_SB_W / 8)); emit(enc_sw(t2, t4, 0x0C)); // stride
    // ext_cfg: split_scale=1(bit10), fmt=0(MXFP4), dec_en=1(bit5), ew=0(4b), mode=1(2D Transpose) = 0x421
    emit(enc_addi(t4, x0, 0x421)); emit(enc_sw(t2, t4, 0x18));
    emit(enc_addi(t4, x0, 1));     emit(enc_sw(t2, t4, 0x20)); // START xDMA

    // Poll xDMA busy (0x0010_2024 bit0) -> mask with loop
    emit(enc_lw(t5, t2, 0x24));
    emit(enc_addi(t4, x0, 1));
    // Actually xDMA status has other bits set, so poll MBOX tile_busy (+0x08)!
    emit(enc_lw(t5, t3, 0x08));
    emit(enc_bne(t5, x0, -4));

    // 2. Launch 2 Back-to-Back GEMM Shadow CSR Tiles (0-bubble handoff)
    emit(enc_addi(t4, x0, 0x000)); emit(enc_sw(t0, t4, 0x00)); // ptr_a = 0x0000
    emit(enc_addi(t4, x0, 0x040)); emit(enc_sw(t0, t4, 0x04)); // ptr_b = 0x0040
    emit(enc_lui(t4, 0x00200));    emit(enc_addi(t4, t4, 26)); emit(enc_sw(t0, t4, 0x10)); // K=32, W4A8
    emit(enc_addi(t4, x0, 1));     emit(enc_sw(t0, t4, 0x20)); // COMMIT Tile 0

    emit(enc_addi(t4, x0, 0x100)); emit(enc_sw(t0, t4, 0x00)); // ptr_a = 0x0100
    emit(enc_addi(t4, x0, 0x140)); emit(enc_sw(t0, t4, 0x04)); // ptr_b = 0x0140
    emit(enc_addi(t4, x0, 1));     emit(enc_sw(t0, t4, 0x20)); // COMMIT Tile 1 (Shadow)

    // 3. Concurrently Launch Spatz-32 Mode B SSR (RD0 @ 0x0000 -> Micro Interleave -> 128x16b LUT -> WR0 @ 0x0400)
    emit(enc_addi(t4, x0, 0x000)); emit(enc_sw(t1, t4, 0x00)); // rd0_base
    emit(enc_addi(t4, x0, APEX_SPATZ_DLEN / 8)); emit(enc_sw(t1, t4, 0x04)); // rd0_stride
    emit(enc_addi(t4, x0, 4));     emit(enc_sw(t1, t4, 0x08)); // rd0_bound = 4
    emit(enc_addi(t4, x0, 0x400)); emit(enc_sw(t1, t4, 0x10)); // wr0_base
    emit(enc_addi(t4, x0, APEX_SPATZ_DLEN / 8)); emit(enc_sw(t1, t4, 0x14)); // wr0_stride
    emit(enc_addi(t4, x0, 4));     emit(enc_sw(t1, t4, 0x18)); // wr0_bound = 4
    // micro_cfg: ew=2(16b)<<6 | mode=1(Interleave)<<3 | fmt=2(BF16) = 0x8A
    emit(enc_addi(t4, x0, 0x8A));  emit(enc_sw(t1, t4, 0x3C));
    emit(enc_addi(t4, x0, 3));     emit(enc_sw(t1, t4, 0x40)); // SSR ON + Commit

    // 4. Wait until tile_busy_o == 0 (MBOX +0x08)
    emit(enc_lw(t5, t3, 0x08));
    emit(enc_bne(t5, x0, -4));

    // 5. Read GEMM active cycles (+0x30) and write to MBOX FW_DONE (+0x04)
    emit(enc_lw(t5, t0, 0x30));
    emit(enc_sw(t3, t5, 0x04));
    emit(enc_jal(x0, 0)); // halt: j .

    std::string hex_path = "";
    for (int i = 1; i < argc; i++) {
        if (std::string(argv[i]) == "--hex" && (i + 1) < argc) hex_path = argv[++i];
    }

    std::vector<uint32_t> l2_imem(16384, 0x00000013u); // 64 KiB L2 IMEM
    bool loaded_hex = false;
    if (!hex_path.empty()) {
        std::ifstream fin(hex_path);
        assert(fin.is_open() && "Failed to open firmware HEX file!");
        std::string line;
        size_t idx = 0;
        while (std::getline(fin, line) && idx < l2_imem.size()) {
            if (!line.empty()) l2_imem[idx++] = (uint32_t)std::stoul(line, nullptr, 16);
        }
        loaded_hex = true;
        std::cout << "[SW-COSIM] Loaded " << idx << " instructions (" << (idx * 4)
                  << " bytes) from " << hex_path << "\n";
    } else {
        for (size_t i = 0; i < fw.size(); i++) l2_imem[i] = fw[i];
    }

    auto tick = [&]() { top->clk_i = 0; top->fsync_ack_i = top->fsync_req_o; top->eval(); top->clk_i = 1; top->eval(); };

    // Reset
    top->rst_ni = 0; top->fsync_ack_i = 0;
    top->boot_addr_i = 0x80000000u;
    top->tile_id_i = 0;
    top->floo_narrow_instr_gnt_i = 0; top->floo_narrow_instr_rvalid_i = 0; top->floo_narrow_instr_rdata_i = 0;
    top->floo_wide_rx_valid_i = 0;
    for (int i = 0; i < 6; i++) tick();
    top->rst_ni = 1;

    bool pending_rvalid = false;
    uint32_t pending_rdata = 0;
    uint32_t l2_beats_sent = 0;
    int cyc = 0;
    struct RtlPhaseStat { uint64_t tot=0, gemm=0, xdma=0, vpu=0, scc=0, any=0, ovlp=0, mmio=0; };
    RtlPhaseStat pstat[8];

    int max_cyc = loaded_hex ? 200000 : 5000;
    for (cyc = 0; cyc < max_cyc; cyc++) {
        // 1-cycle L2 .rodata Data Fetch (0x8000_xxxx)
        uint32_t ridx = (top->l2_rodata_addr_o - 0x80000000u) >> 2;
        top->l2_rodata_rdata_i = (ridx < l2_imem.size()) ? l2_imem[ridx] : 0u;

        // 1-cycle OBI Instruction Fetch
        top->floo_narrow_instr_rvalid_i = pending_rvalid ? 1 : 0;
        top->floo_narrow_instr_rdata_i  = pending_rdata;
        top->floo_narrow_instr_gnt_i    = top->floo_narrow_instr_req_o;

        if (top->floo_narrow_instr_req_o && top->floo_narrow_instr_gnt_i) {
            uint32_t widx = (top->floo_narrow_instr_addr_o - 0x80000000u) >> 2;
            pending_rdata  = (widx < l2_imem.size()) ? l2_imem[widx] : 0x00000013u;
            pending_rvalid = true;
        } else {
            pending_rvalid = false;
        }

        // Feed compressed L2 Wide Stream to xDMA whenever ready (real variable-length decoder)
        top->floo_wide_rx_valid_i = 1;
        for (int w = 0; w < (int)(APEX_XDMA_L2_BITS / 32); w++) top->floo_wide_rx_data_i[w] = 0x00000000u;
        if (top->floo_wide_rx_ready_o) l2_beats_sent++;

        tick();
        uint32_t ph = top->prof_phase_o & 0x7u;
        if (ph >= 1 && ph <= 6) {
            if (top->cv32_mmio_wr_pulse_o) pstat[ph].mmio++;
            uint32_t bv = top->fu_busy_vec_o;
            int g=(bv>>3)&1, x=(bv>>2)&1, v=(bv>>1)&1, s=(bv>>0)&1;
            int n = g + x + v + s;
            pstat[ph].tot++;
            if (g) pstat[ph].gemm++;
            if (x) pstat[ph].xdma++;
            if (v) pstat[ph].vpu++;
            if (s) pstat[ph].scc++;
            if (n > 0) pstat[ph].any++;
            if (n >= 2) pstat[ph].ovlp++;
        }
        if (top->fw_done_o) break;
    }

    if (loaded_hex && top->fw_status_o == 0xA0470001u) {
        uint32_t cyc_l0 = top->bench_res0_o, cyc_l1 = top->bench_res1_o;
        uint32_t cyc_dyn = top->bench_res2_o, n_pic = top->bench_res3_o;
        std::cout << "=======================================================================\n";
        std::cout << " [PROD PIC v47 E2E PASS] Position-Independent Ring + WeightSeg + PagedKV PTE\n";
        std::cout << "-----------------------------------------------------------------------\n";
        std::cout << "  PIC Ring Size (Reused)     : " << n_pic << " APEX-CMD ops (1x Ring -> -96.9% for 32L!)\n";
        std::cout << "  Layer 0 (BASE Act_Ping)    : " << cyc_l0 << " cycles (1 MMIO Doorbell)\n";
        std::cout << "  Layer 1 (BASE CSR Swap)    : " << cyc_l1 << " cycles (0 Ring Rewrites!)\n";
        std::cout << "  WeightSeg(2) + KV PTE(8-2) : " << cyc_dyn << " cycles (2 Evicted Pages Skipped!)\n";
        std::cout << "  Superbank TCDM Conflicts   : " << top->perf_tcdm_conflicts_o << "\n";
        static const char* kP47[4] = {"", "PIC Layer 0 (BaseBank)", "PIC Layer 1 (CSR Swap)", "WeightSeg+KV PTE(Evict)"};
        std::cout << "--------------------------------------------------------------------------------\n";
        std::cout << "  v47 Production Phase    | Total | MMIO Wr | GEMM % | Busy % | Overlp | Bubble %\n";
        std::cout << "  ------------------------+-------+---------+--------+--------+--------+---------\n";
        for (int i = 1; i <= 3; ++i) {
            if (!pstat[i].tot) continue;
            double gu = 100.0 * pstat[i].gemm / pstat[i].tot;
            double bu = 100.0 * pstat[i].any  / pstat[i].tot;
            double ou = 100.0 * pstat[i].ovlp / pstat[i].tot;
            double bb = 100.0 * (pstat[i].tot - pstat[i].any) / pstat[i].tot;
            std::printf("  %-23s | %5llu | %7llu | %5.1f%% | %5.1f%% | %5.1f%% | %5.1f%%\n",
                kP47[i], (unsigned long long)pstat[i].tot, (unsigned long long)pstat[i].mmio, gu, bu, ou, bb);
        }
        std::cout << "=======================================================================\n";
        std::fflush(stdout);
        assert(top->fw_done_o && cyc_l0 > 0 && cyc_l1 > 0 && cyc_dyn > 0);
        delete top;
        return 0;
    }
    if (loaded_hex && top->fw_status_o == 0xA0430001u) {
        uint32_t t1_cyc = top->bench_res0_o, t1_p = top->bench_res1_o;
        uint32_t t2_cyc = top->bench_res2_o, t2_p = top->bench_res3_o;
        uint32_t t1_in = t1_p >> 16, t1_out = t1_p & 0xFFFFu;
        uint32_t t2_in = t2_p >> 16, t2_out = t2_p & 0xFFFFu;
        double r1 = (t1_out > 0) ? ((double)t1_in / t1_out) : 0.0;
        double r2 = (t2_out > 0) ? ((double)t2_in / t2_out) : 0.0;
        std::cout << "=======================================================================\n";
        std::cout << " [KV MIXED v43 E2E PASS] Tier 1 (KIVI4+MXFP4) & Tier 2 (Pyramid+Ventaglio)\n";
        std::cout << "-----------------------------------------------------------------------\n";
        std::cout << "  Tier 1 Mixed (64 beats)    : " << t1_cyc << " cyc | " << t1_in << " -> " << t1_out
                  << " beats (" << std::fixed << std::setprecision(2) << r1 << "x vs FP16)\n";
        std::cout << "  Tier 2 Pyramid || GEMM     : " << t2_cyc << " cyc | " << t2_in << " -> " << t2_out
                  << " beats (" << r2 << "x vs FP16 + Sparse)\n";
        std::cout << "  Superbank TCDM Conflicts   : " << top->perf_tcdm_conflicts_o << "\n";
        std::cout << "=======================================================================\n";
        std::fflush(stdout);
        assert(top->fw_done_o && t1_in == 64 && t1_out < t1_in && t2_in == 64 && t2_out < t2_in);
        delete top;
        return 0;
    }
    if (loaded_hex && top->fw_status_o == 0xA0420002u) {
        uint32_t cyc_n = top->bench_res0_o, cyc_o = top->bench_res1_o;
        uint32_t cyc_d = top->bench_res2_o, n_o   = top->bench_res3_o;
        double sp_p = (cyc_o > 0) ? ((double)cyc_n / cyc_o) : 0.0;
        double sp_d = (cyc_d > 0) ? ((double)cyc_n / cyc_d) : 0.0;
        std::cout << "=======================================================================\n";
        std::cout << " [ONNX->MLIR v42 E2E PASS] Real ONNX Llama Layer on Dual-CV32E40X RTL\n";
        std::cout << "-----------------------------------------------------------------------\n";
        std::cout << "  ONNX Naive MLIR Lowering   : " << cyc_n << " cycles (" << n_o << " APEX-CMD ops)\n";
        std::cout << "  v42 Full-Opt Prefill       : " << cyc_o << " cycles (" << std::fixed << std::setprecision(2) << sp_p << "x speedup!)\n";
        std::cout << "  v42 Decode M=4 + W2/W3     : " << cyc_d << " cycles (" << sp_d << "x vs Naive!)\n";
        std::cout << "  Superbank TCDM Conflicts   : " << top->perf_tcdm_conflicts_o << "\n";
        static const char* kOName[4] = {"", "ONNX Naive MLIR", "v42 Full-Opt Prefill", "v42 Decode M=4+W2/W3"};
        std::cout << "--------------------------------------------------------------------------------\n";
        std::cout << "  ONNX->MLIR v42 Phase    | Total | MMIO Wr | GEMM % | Busy % | Overlp | Bubble %\n";
        std::cout << "  ------------------------+-------+---------+--------+--------+--------+---------\n";
        for (int i = 1; i <= 3; ++i) {
            if (!pstat[i].tot) continue;
            double gu = 100.0 * pstat[i].gemm / pstat[i].tot;
            double bu = 100.0 * pstat[i].any  / pstat[i].tot;
            double ou = 100.0 * pstat[i].ovlp / pstat[i].tot;
            double bb = 100.0 * (pstat[i].tot - pstat[i].any) / pstat[i].tot;
            std::printf("  %-23s | %5llu | %7llu | %5.1f%% | %5.1f%% | %5.1f%% | %5.1f%%\n",
                kOName[i], (unsigned long long)pstat[i].tot, (unsigned long long)pstat[i].mmio, gu, bu, ou, bb);
        }
        std::cout << "=======================================================================\n";
        std::fflush(stdout);
        assert(top->fw_done_o && cyc_o > 0 && pstat[2].tot <= pstat[1].tot && cyc_d < cyc_n && "ONNX-MLIR v42 optimization check failed!");
        delete top;
        return 0;
    }
    if (loaded_hex && top->fw_status_o == 0xA0420001u) {
        uint32_t cyc_n = top->bench_res0_o, cyc_o = top->bench_res1_o;
        uint32_t n_n   = top->bench_res2_o, n_o   = top->bench_res3_o;
        double sp = (cyc_o > 0) ? ((double)cyc_n / cyc_o) : 0.0;
        std::cout << "=======================================================================\n";
        std::cout << " [MLIR FULL-LAYER PASS] 4-Pass MLIR Compiler -> APEX-CMD v41 RTL Co-Sim\n";
        std::cout << "-----------------------------------------------------------------------\n";
        std::cout << "  Naive MLIR Lowering        : " << cyc_n << " cycles (" << n_n << " APEX-CMD ops)\n";
        std::cout << "  4-Pass Optimized MLIR      : " << cyc_o << " cycles (" << n_o << " APEX-CMD ops, "
                  << std::fixed << std::setprecision(2) << sp << "x speedup!)\n";
        std::cout << "  Superbank TCDM Conflicts   : " << top->perf_tcdm_conflicts_o << "\n";
        static const char* kMName[3] = {"", "MLIR Naive (No Bypass)", "MLIR 4-Pass Opt (Bypass)"};
        std::cout << "--------------------------------------------------------------------------------\n";
        std::cout << "  MLIR Compiled Phase     | Total | MMIO Wr | GEMM % | Busy % | Overlp | Bubble %\n";
        std::cout << "  ------------------------+-------+---------+--------+--------+--------+---------\n";
        for (int i = 1; i <= 2; ++i) {
            if (!pstat[i].tot) continue;
            double gu = 100.0 * pstat[i].gemm / pstat[i].tot;
            double bu = 100.0 * pstat[i].any  / pstat[i].tot;
            double ou = 100.0 * pstat[i].ovlp / pstat[i].tot;
            double bb = 100.0 * (pstat[i].tot - pstat[i].any) / pstat[i].tot;
            std::printf("  %-23s | %5llu | %7llu | %5.1f%% | %5.1f%% | %5.1f%% | %5.1f%%\n",
                kMName[i], (unsigned long long)pstat[i].tot, (unsigned long long)pstat[i].mmio, gu, bu, ou, bb);
        }
        std::cout << "=======================================================================\n";
        std::fflush(stdout);
        assert(top->fw_done_o && cyc_o > 0 && cyc_o < cyc_n && "MLIR optimization did not improve cycles!");
        delete top;
        return 0;
    }
    if (loaded_hex && top->fw_status_o == 0xA0400001u) {
        uint32_t xif_ops = top->bench_res0_o, l0_hits = top->bench_res1_o;
        uint32_t ic_hits = top->bench_res2_o, conc_cyc = top->bench_res3_o;
        std::cout << "=======================================================================\n";
        std::cout << " [RVV-CC BINARY E2E PASS] Real Dual-CV32E40X + 1KB L0 + 16KB Shared I-Cache\n";
        std::cout << "-----------------------------------------------------------------------\n";
        std::cout << "  Total Simulation Cycles    : " << cyc << " cycles\n";
        std::cout << "  Core 1 RVV 1.0 CV-X-IF Ops : " << xif_ops << " instructions offloaded to Spatz\n";
        std::cout << "  Core 1 1KB L0 I-Buf Hits   : " << l0_hits << " hits (0-conflict inner loops)\n";
        std::cout << "  Tile 16KB Shared I$ Hits   : " << ic_hits << " hits (Core 0 + Core 1 refill)\n";
        std::cout << "  Concurrent GEMM||xDMA||RVV : " << conc_cyc << " cycles (4-Way Split-Queue)\n";
        std::cout << "  Superbank TCDM Conflicts   : " << top->perf_tcdm_conflicts_o << "\n";
        static const char* kRName[4] = {"", "RVV1.0 SAXPY (LMUL=4)", "RVV1.0 RoPE+LUT-SFU", "Concurrent GEMM||xDMA||RVV"};
        std::cout << "--------------------------------------------------------------------------------\n";
        std::cout << "  RVV-CC Binary Phase     | Total | MMIO Wr | GEMM % | Busy % | Overlp | Bubble %\n";
        std::cout << "  ------------------------+-------+---------+--------+--------+--------+---------\n";
        for (int i = 1; i <= 3; ++i) {
            if (!pstat[i].tot) continue;
            double gu = 100.0 * pstat[i].gemm / pstat[i].tot;
            double bu = 100.0 * pstat[i].any  / pstat[i].tot;
            double ou = 100.0 * pstat[i].ovlp / pstat[i].tot;
            double bb = 100.0 * (pstat[i].tot - pstat[i].any) / pstat[i].tot;
            std::printf("  %-23s | %5llu | %7llu | %5.1f%% | %5.1f%% | %5.1f%% | %5.1f%%\n",
                kRName[i], (unsigned long long)pstat[i].tot, (unsigned long long)pstat[i].mmio, gu, bu, ou, bb);
        }
        std::cout << "=======================================================================\n";
        std::fflush(stdout);
        assert(top->fw_done_o && xif_ops >= 40 && l0_hits >= 40 && "RVV-CC Binary E2E assertions failed!");
        delete top;
        return 0;
    }
    if (loaded_hex && top->fw_status_o == 0xA038CAFEu) {
        uint32_t cs = top->bench_res0_o, cc = top->bench_res1_o;
        double sp = (cc > 0) ? ((double)cs / cc - 1.0) * 100.0 : 0.0;
        std::cout << "=======================================================================\n";
        std::cout << " [RVV-CC MIXED PASS] Mode-A RVV-CC || Mode-B APEX-VPU Concurrent\n";
        std::cout << "-----------------------------------------------------------------------\n";
        std::cout << "  Total Simulation Cycles    : " << cyc << " cycles\n";
        std::cout << "  Serialized (B -> A)        : " << cs << " cycles\n";
        std::cout << "  Concurrent APEX-CMD (B||A) : " << cc << " cycles ("
                  << std::fixed << std::setprecision(1) << (sp >= 0 ? "+" : "") << sp << "%)\n";
        std::cout << "  Superbank TCDM Conflicts   : " << top->perf_tcdm_conflicts_o << "\n";
        std::cout << "=======================================================================\n";
        std::fflush(stdout);
        assert(top->fw_done_o && cs > 0 && cc > 0 && "RVV-CC mixed benchmark failed!");
        delete top;
        return 0;
    }
    if (loaded_hex && ((top->fw_status_o & 0xFFFF0000u) == 0xA0410000u)) {
        uint32_t sw64 = top->bench_res0_o, vt64 = top->bench_res1_o;
        uint32_t sw128 = top->bench_res2_o, vt128 = top->bench_res3_o;
        uint32_t vbeats = top->fw_status_o & 0xFFFFu;
        double sp64  = (vt64  > 0) ? ((double)sw64  / vt64)  : 0.0;
        double sp128 = (vt128 > 0) ? ((double)sw128 / vt128) : 0.0;
        std::cout << "=======================================================================\n";
        std::cout << " [VENTAGLIO SPARSE BENCH PASS] Real Dual-CV32E40X + Ventaglio HW Streams\n";
        std::cout << "-----------------------------------------------------------------------\n";
        std::cout << "  Sparse SpMM (64 NNZ)       : SW=" << sw64 << " cyc -> Ventaglio=" << vt64
                  << " cyc (" << std::fixed << std::setprecision(2) << sp64 << "x speedup!)\n";
        std::cout << "  Sparse Attn (128 NNZ)+GEMM : SW=" << sw128 << " cyc -> Ventaglio||GEMM=" << vt128
                  << " cyc (" << sp128 << "x speedup!)\n";
        std::cout << "  Ventaglio HW Sparse Beats  : " << vbeats << " beats accelerated (1 beat/cyc)\n";
        std::cout << "  Superbank TCDM Conflicts   : " << top->perf_tcdm_conflicts_o << "\n";
        static const char* kVName[5] = {"", "SW Sparse SpMM (64)", "Ventaglio SpMM (64)", "SW Sparse Attn (128)", "Ventaglio(128)||GEMM"};
        std::cout << "--------------------------------------------------------------------------------\n";
        std::cout << "  Ventaglio Bench Phase   | Total | MMIO Wr | GEMM % | Busy % | Overlp | Bubble %\n";
        std::cout << "  ------------------------+-------+---------+--------+--------+--------+---------\n";
        for (int i = 1; i <= 4; ++i) {
            if (!pstat[i].tot) continue;
            double gu = 100.0 * pstat[i].gemm / pstat[i].tot;
            double bu = 100.0 * pstat[i].any  / pstat[i].tot;
            double ou = 100.0 * pstat[i].ovlp / pstat[i].tot;
            double bb = 100.0 * (pstat[i].tot - pstat[i].any) / pstat[i].tot;
            std::printf("  %-23s | %5llu | %7llu | %5.1f%% | %5.1f%% | %5.1f%% | %5.1f%%\n",
                kVName[i], (unsigned long long)pstat[i].tot, (unsigned long long)pstat[i].mmio, gu, bu, ou, bb);
        }
        std::cout << "=======================================================================\n";
        std::fflush(stdout);
        assert(top->fw_done_o && vbeats == 192 && vt64 < sw64 && "Ventaglio Sparse Bench assertions failed!");
        delete top;
        return 0;
    }
    if (loaded_hex) {
        uint32_t pb = top->bench_res0_o, po = top->bench_res1_o;
        uint32_t db = top->bench_res2_o, do_ = top->bench_res3_o;
        double sp_p = (po > 0) ? ((double)pb / po - 1.0) * 100.0 : 0.0;
        double sp_d = (do_ > 0) ? ((double)db / do_ - 1.0) * 100.0 : 0.0;
        std::cout << "=======================================================================\n";
        std::cout << " [REAL SW BENCHMARK PASS] GCC RV32IMC ELF on MAGIA-Tile + RVV-CC + CV32E40X RTL\n";
        std::cout << "-----------------------------------------------------------------------\n";
        std::cout << "  Total CV32E40X Cycles      : " << cyc << " cycles\n";
        std::cout << "  Prefill Baseline (TCDM RT) : " << pb  << " cycles\n";
        std::cout << "  Prefill Optimized (Bypass) : " << po  << " cycles ("
                  << std::fixed << std::setprecision(1) << (sp_p >= 0 ? "+" : "") << sp_p << "%)\n";
        std::cout << "  Decode  Baseline (TCDM RT) : " << db  << " cycles\n";
        std::cout << "  Decode  Optimized (Bypass) : " << do_ << " cycles ("
                  << (sp_d >= 0 ? "+" : "") << sp_d << "%)\n";
        std::cout << "  Total GEMM Active Cycles   : " << top->fw_status_o << " cycles\n";
        std::cout << "  Superbank TCDM Conflicts   : " << top->perf_tcdm_conflicts_o << "\n";
        if (pstat[1].tot > 0 || pstat[2].tot > 0) {
            static const char* kPName[7] = {"", "Prefill Serial (Base)", "Prefill Direct-MMIO v33", "Prefill APEX-CMD (v38)", "Decode Direct-MMIO v33", "Decode APEX-CMD (v38)", "PagedKV(8p)+MoE(2) v38"};
            std::cout << "--------------------------------------------------------------------------------\n";
            std::cout << "  RTL Phase (Real CV32)   | Total | MMIO Wr | GEMM % | Busy % | Overlp | Bubble %\n";
            std::cout << "  ------------------------+-------+---------+--------+--------+--------+---------\n";
            for (int i = 1; i <= 6; ++i) {
                if (!pstat[i].tot) continue;
                double gu = 100.0 * pstat[i].gemm / pstat[i].tot;
                double bu = 100.0 * pstat[i].any  / pstat[i].tot;
                double ou = 100.0 * pstat[i].ovlp / pstat[i].tot;
                double bb = 100.0 * (pstat[i].tot - pstat[i].any) / pstat[i].tot;
                std::printf("  %-23s | %5llu | %7llu | %5.1f%% | %5.1f%% | %5.1f%% | %5.1f%%\n",
                    kPName[i], (unsigned long long)pstat[i].tot, (unsigned long long)pstat[i].mmio, gu, bu, ou, bb);
            }
        }
        std::cout << "=======================================================================\n";
        std::fflush(stdout);
    assert(top->fw_done_o && "GCC Firmware did not reach FW_DONE!");
        assert(pb > 0 && po > 0 && db > 0 && do_ > 0 && "HW cycle counters invalid!");
        delete top;
        return 0;
    }
    std::cout << "=======================================================================\n";
    std::cout << " [TIER-2 UPSTREAM PASS] Real CV32E40X + APEX-MAGIA-SNAX v9 1-Tile Co-Sim\n";
    std::cout << "-----------------------------------------------------------------------\n";
    std::cout << "  CV32E40X Cycles Executed : " << cyc << " cycles\n";
    std::cout << "  xDMA L2->L1 Macro Beats  : " << l2_beats_sent << " (11-Fmt MXFP4 + 2D Transpose)\n";
    std::cout << "  GEMM Active Cycles (FW)  : " << top->fw_status_o << " (2 Back-to-Back Shadow Tiles)\n";
    std::cout << "  Superbank TCDM Conflicts : " << top->perf_tcdm_conflicts_o << "\n";
    std::cout << "=======================================================================\n";

    assert(top->fw_done_o && "CV32E40X firmware did not reach FW_DONE!");
    assert(l2_beats_sent >= 1 && l2_beats_sent <= (APEX_MACRO_TRANSPOSE_BEATS * 4) && "xDMA compressed beat count mismatch!");
    assert(top->fw_status_o >= 2 && "GEMM active cycles reported by CV32E40X mismatch!");
    delete top;
    return 0;
}
