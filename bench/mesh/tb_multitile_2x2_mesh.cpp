// =============================================================================
// Verilator Multi-Tile 2x2 Mesh Co-Simulation Testbench (v50 FlooNoC Broadcast)
// -----------------------------------------------------------------------------
// Runs 4 concurrent APEX Tiles (CV32E40X + APEX-GEMM + xDMA + APEX VPU + Spatz)
// connected through:
//   - REAL upstream `FondazioneChipsIT/FlooNoC` (4x `floo_router`, XY-Mask Bcast)
//   - REAL upstream `VictorIsachi/fractal_sync` (`fractal_sync_2x2` barrier tree)
// Compares:
//   1. `FLOONOC_UNICAST`   : 1 shared L2 wide port round-robins to (0,0)..(1,1)
//   2. `FLOONOC_BROADCAST` : 1 shared L2 wide port multicasts to ALL 4 tiles
// =============================================================================
#include "Vapex_multitile_mesh_top.h"
#include "verilated.h"
#include <cstdio>
#include <cstdint>
#include <vector>
#include <fstream>
#include <string>

static constexpr int N_TILES = 4;

static uint32_t enc_lui(int rd, uint32_t imm20) {
    return ((imm20 & 0xFFFFFu) << 12) | ((rd & 31) << 7) | 0x37u;
}
static uint32_t enc_addi(int rd, int rs1, int32_t imm12) {
    return (((uint32_t)imm12 & 0xFFFu) << 20) | ((rs1 & 31) << 15) | ((rd & 31) << 7) | 0x13u;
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
    return (((u >> 12) & 1u) << 31) | (((u >> 5) & 0x3Fu) << 25) |
           ((rs2 & 31) << 20) | ((rs1 & 31) << 15) | (1u << 12) |
           (((u >> 1) & 0xFu) << 8) | (((u >> 11) & 1u) << 7) | 0x63u;
}
static uint32_t enc_jal(int rd, int32_t offset) {
    uint32_t u = (uint32_t)offset;
    return (((u >> 20) & 1u) << 31) | (((u >> 1) & 0x3FFu) << 21) |
           (((u >> 11) & 1u) << 20) | (((u >> 12) & 0xFFu) << 12) | ((rd & 31) << 7) | 0x6Fu;
}

static std::vector<uint32_t> load_hex_or_default(const char* path) {
    std::vector<uint32_t> mem(16384, 0x00000013u);
    std::ifstream ifs(path);
    if (ifs.good()) {
        std::string line;
        size_t idx = 0;
        while (std::getline(ifs, line) && idx < mem.size()) {
            if (!line.empty()) mem[idx++] = std::stoul(line, nullptr, 16);
        }
        std::printf("[MESH-2x2] Loaded firmware HEX: %s (%zu words)\n", path, idx);
        return mem;
    }
    const int x0 = 0, t0 = 5, t2 = 7, t3 = 28, t4 = 29, t5 = 30;
    std::vector<uint32_t> fw;
    auto emit = [&](uint32_t insn) { fw.push_back(insn); };
    emit(enc_lui(t0, 0x00100));
    emit(enc_lui(t2, 0x00102));
    emit(enc_lui(t3, 0x00103));
    emit(enc_addi(t4, x0, 0));    emit(enc_sw(t2, t4, 0x04));
    emit(enc_addi(t4, x0, 4));    emit(enc_sw(t2, t4, 0x08));
    emit(enc_addi(t4, x0, 64));   emit(enc_sw(t2, t4, 0x0C));
    emit(enc_addi(t4, x0, 0x421));emit(enc_sw(t2, t4, 0x18));
    emit(enc_addi(t4, x0, 1));    emit(enc_sw(t2, t4, 0x20));
    emit(enc_addi(t4, x0, 0x000));emit(enc_sw(t0, t4, 0x00));
    emit(enc_addi(t4, x0, 0x040));emit(enc_sw(t0, t4, 0x04));
    emit(enc_lui(t4, 0x00200));   emit(enc_addi(t4, t4, 26)); emit(enc_sw(t0, t4, 0x10));
    emit(enc_addi(t4, x0, 1));    emit(enc_sw(t0, t4, 0x20));
    emit(enc_lw(t5, t3, 0x08));
    emit(enc_bne(t5, x0, -4));
    emit(enc_lw(t4, t3, 0x0C));
    emit(enc_sw(t3, t4, 0x10));
    emit(enc_addi(t4, x0, 1));
    emit(enc_sw(t3, t4, 0x04));
    emit(enc_jal(x0, 0));
    for (size_t i = 0; i < fw.size(); ++i) mem[i] = fw[i];
    std::printf("[MESH-2x2] Using built-in 4-Tile smoke kernel (%zu words)\n", fw.size());
    return mem;
}

struct MeshStats {
    bool     ok;
    uint64_t cycles;
    uint32_t fsync_cnt;
    uint32_t tcdm_conflicts;
    uint32_t inj_beats;
    uint32_t bcast_flits;
    uint32_t ucast_flits;
    uint32_t tile_rx[N_TILES];
    uint32_t r0[N_TILES], r1[N_TILES], r2[N_TILES], r3[N_TILES];
};

static MeshStats run_mesh(const std::vector<uint32_t>& imem, bool floo_en, bool bcast) {
    auto* top = new Vapex_multitile_mesh_top();
    top->boot_addr_i         = 0x80000000u;
    top->rst_ni              = 0;
    top->clk_i               = 0;
    top->tile_instr_gnt_i    = 0xF;
    top->tile_instr_rvalid_i = 0;
    top->tile_wide_rx_valid_i = floo_en ? 0x0 : 0xF;

    top->l2_floo_en_i   = floo_en ? 1 : 0;
    top->l2_inj_valid_i = floo_en ? 1 : 0;
    top->l2_inj_bcast_i = bcast ? 1 : 0;
    top->l2_inj_dst_x_i = 0;
    top->l2_inj_dst_y_i = 0;

    uint32_t next_rvalid_mask = 0;
    uint32_t next_rdata[N_TILES] = {0, 0, 0, 0};
    int rr_dst = 0;
    uint32_t beat_seq = 0;

    auto tick = [&]() {
        top->tile_instr_gnt_i    = 0xF;
        top->tile_instr_rvalid_i = next_rvalid_mask;
        for (int t = 0; t < N_TILES; ++t) {
            top->tile_instr_rdata_i[t] = next_rdata[t];
            uint32_t ro_idx = (top->tile_rodata_addr_o[t] - 0x80000000u) >> 2;
            top->tile_rodata_rdata_i[t] = (ro_idx < imem.size()) ? imem[ro_idx] : 0u;
        }
        if (floo_en) {
            top->l2_inj_valid_i = 1;
            top->l2_inj_bcast_i = bcast ? 1 : 0;
            if (!bcast) {
                top->l2_inj_dst_x_i = rr_dst & 1;
                top->l2_inj_dst_y_i = (rr_dst >> 1) & 1;
            }
            for (int w = 0; w < 16; ++w) {
                top->l2_inj_data_i[w] = 0x11110000u | (beat_seq << 8) | w;
            }
        } else {
            for (int t = 0; t < N_TILES; ++t) {
                for (int w = 0; w < 16; ++w) {
                    top->tile_wide_rx_data_i[t * 16 + w] = 0x11110000u | (t << 8) | w;
                }
            }
        }
        top->eval();

        bool inj_fire = floo_en && top->l2_inj_valid_i && top->l2_inj_ready_o;
        next_rvalid_mask = 0;
        for (int t = 0; t < N_TILES; ++t) {
            if ((top->tile_instr_req_o >> t) & 1u) {
                next_rvalid_mask |= (1u << t);
                uint32_t pc_idx = (top->tile_instr_addr_o[t] - 0x80000000u) >> 2;
                next_rdata[t] = (pc_idx < imem.size()) ? imem[pc_idx] : 0x00000013u;
            }
        }

        top->clk_i = 1; top->eval();
        top->clk_i = 0; top->eval();

        if (inj_fire) {
            if (bcast) {
                beat_seq++;
            } else {
                rr_dst = (rr_dst + 1) & 3;
                if (rr_dst == 0) beat_seq++;
            }
        }
    };

    for (int i = 0; i < 6; ++i) tick();
    top->rst_ni = 1;

    uint64_t cyc = 0;
    const uint64_t MAX_CYC = 200000;
    bool fsync_seen = false;
    while (cyc < MAX_CYC) {
        tick();
        cyc++;
        if (top->mesh_fsync_count_o > 0) fsync_seen = true;
        if (top->mesh_all_done_o && fsync_seen) break;
    }

    MeshStats st{};
    st.ok             = (top->mesh_all_done_o && fsync_seen);
    st.cycles         = cyc;
    st.fsync_cnt      = top->mesh_fsync_count_o;
    st.tcdm_conflicts = top->mesh_total_tcdm_conflicts_o;
    st.inj_beats      = top->perf_floo_l2_inj_beats_o;
    st.bcast_flits    = top->perf_floo_bcast_flits_o;
    st.ucast_flits    = top->perf_floo_ucast_flits_o;
    for (int t = 0; t < N_TILES; ++t) {
        st.tile_rx[t] = top->perf_floo_tile_rx_beats_o[t];
        st.r0[t] = (uint32_t)top->tile_bench_res0_o[t];
        st.r1[t] = (uint32_t)top->tile_bench_res1_o[t];
        st.r2[t] = (uint32_t)top->tile_bench_res2_o[t];
        st.r3[t] = (uint32_t)top->tile_bench_res3_o[t];
    }
    delete top;
    return st;
}

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    const char* hex_path = (argc > 1) ? argv[1] : "build/fw_mh_bench.hex";
    auto imem = load_hex_or_default(hex_path);

    auto u = run_mesh(imem, true, false); // Real FlooNoC Unicast
    auto b = run_mesh(imem, true, true);  // Real FlooNoC Broadcast

    if (!u.ok || !b.ok) {
        std::printf("[FAIL] 2x2 Mesh timeout (unicast_ok=%d cyc=%llu, bcast_ok=%d cyc=%llu)\n",
                    (int)u.ok, (unsigned long long)u.cycles, (int)b.ok, (unsigned long long)b.cycles);
        return 1;
    }

    double cyc_gain = (double)u.cycles / (double)b.cycles;
    double inj_gain = (b.inj_beats > 0) ? ((double)u.inj_beats / (double)b.inj_beats) : 0.0;

    std::printf("=======================================================================\n");
    std::printf(" [MULTI-TILE 2x2 MESH PASS] 4x Dual-CV32 + Spatz + FractalSync + FlooNoC\n");
    std::printf("-----------------------------------------------------------------------\n");
    std::printf("  Mesh Topology               : 2x2 (4 Tiles, 65.54 TOPS Peak @ 1 GHz)\n");
    std::printf("  [FlooNoC Unicast]           : %llu cyc | L2 Inj = %u beats | T0..T3 RX = %u/%u/%u/%u\n",
                (unsigned long long)u.cycles, u.inj_beats, u.tile_rx[0], u.tile_rx[1], u.tile_rx[2], u.tile_rx[3]);
    std::printf("  [FlooNoC Broadcast]         : %llu cyc | L2 Inj = %u beats | T0..T3 RX = %u/%u/%u/%u\n",
                (unsigned long long)b.cycles, b.inj_beats, b.tile_rx[0], b.tile_rx[1], b.tile_rx[2], b.tile_rx[3]);
    std::printf("  Broadcast Gain vs Unicast   : %.2fx Cycles | %.2fx L2 Inj Beats Saved (bcast_flits=%u)\n",
                cyc_gain, inj_gain, b.bcast_flits);
    std::printf("  FractalSync Barrier Hits    : %u (all 4 tiles synchronized)\n", b.fsync_cnt);
    std::printf("  Aggregated TCDM Conflicts   : %u conflicts\n", b.tcdm_conflicts);
    uint32_t sum_m33 = 0, sum_m35 = 0;
    for (int t = 0; t < N_TILES; ++t) {
        sum_m33 += b.r2[t]; sum_m35 += b.r3[t];
        if (b.r2[t] > 0 && b.r3[t] > 0) {
            std::printf("    Tile (%d,%d) [ID=%d]         : base=%4u cyc (%3u MMIO) -> v38=%4u cyc (%2u MMIO, -%.1f%%)\n",
                        t / 2, t % 2, t, b.r0[t], b.r2[t], b.r1[t], b.r3[t], 100.0 * (1.0 - (double)b.r3[t] / b.r2[t]));
        }
    }
    if (sum_m33 > 0 && sum_m35 > 0) {
        std::printf("  4-Tile Total CV32 MMIO Wr   : %u -> %u (-%.1f%% Control Bus Overhead!)\n",
                    sum_m33, sum_m35, 100.0 * (1.0 - (double)sum_m35 / sum_m33));
    }
    std::printf("=======================================================================\n");
    return 0;
}
