// =============================================================================
// GVSoC VP Component: APEX-MAGIA-SNAX Cycle-Accurate MMIO & Multi-Format
//                     Zero-Bubble Profiler (v32)
// -----------------------------------------------------------------------------
// v31 Features:
//   - RTL-Matched DPE Overhead Model (0x0050[1] = v31_pingpong_en):
//       0 (v30): Serial Preload(8) + Swap(1) + Compute(8) + Flush(4) + Drain(8)
//       1 (v32): Ping-Pong Preload||Compute (1st K only) + 2-Bank Background Drain
//   - Multi-Format Bit-Serial Pass Model (0x0010[7:0]):
//       26=W4A8 (1x), 27=W8A8 (2x), 28=W4A16 (2x), 29=W8A16 (4x), 30=KV8A8 (2x)
//   - All-Engine HW Event Chaining (`wait_evt_mask = val[11:8]`)
//   - Tracks GEMM Pure MAC %, Engine Busy %, Multi-Engine Overlap %, Bubble %, CKG
// =============================================================================
#include <vp/vp.hpp>
#include <vp/itf/io.hpp>
#include <cstdio>
#include <cstdint>
#include <cstring>
#include <algorithm>

struct PhaseStats {
    uint64_t total_cyc       = 0;
    uint64_t any_active_cyc  = 0;
    uint64_t overlap_cyc     = 0;
    uint64_t bubble_cyc      = 0;
    uint64_t gemm_mac_cyc    = 0;
    uint64_t gemm_ovh_cyc    = 0;
    uint64_t xdma_cyc        = 0;
    uint64_t vpu_cyc         = 0;
    uint64_t rvv_cc_cyc    = 0;
    uint64_t active_blk_cyc  = 0;
    uint64_t gated_blk_cyc   = 0;
};

class ApexMmio : public vp::Component {
public:
    ApexMmio(vp::ComponentConf &config) : vp::Component(config) {
        in.set_req_meth(&ApexMmio::req);
        new_slave_port("input", &in);
        new_master_port("out", &out);
        reset_all();
    }

    ~ApexMmio() override {
        if (!telemetry_printed && (gemm_active_total > 0 || regs[0x3010 >> 2] != 0 || phases[1].total_cyc > 0)) {
            print_telemetry(last_cyc);
        }
    }

    static vp::IoReqStatus req(vp::Block *__this, vp::IoReq *req) {
        auto *self = static_cast<ApexMmio *>(__this);
        uint64_t off  = req->get_addr();
        bool is_write = req->get_is_write();
        uint32_t *ptr = reinterpret_cast<uint32_t *>(req->get_data());
        uint64_t now  = self->clock.get_cycles();
        self->advance_accounting(now);
        self->last_cyc = now;

        if (is_write) self->handle_write(off, *ptr, now);
        else          *ptr = self->handle_read(off, now);
        return vp::IO_REQ_OK;
    }

private:
    static constexpr int MAX_PHASES = 24;
    vp::IoSlave in;
    vp::IoMaster out;
    uint32_t regs[0x1000];
    uint64_t gemm_mac_start    = 0;
    uint64_t gemm_mac_end      = 0;
    uint64_t gemm_done_cyc     = 0;
    uint64_t gemm_drain_done   = 0;
    uint64_t xdma_done_cyc     = 0;
    uint64_t ssr_done_cyc      = 0;
    uint64_t rvv_cc_done_cyc = 0;
    uint64_t last_cyc          = 0;
    uint64_t acct_cyc          = 0;
    uint32_t gemm_active_total = 0;
    uint32_t cur_phase         = 0;
    uint32_t dpe_blk_mask      = 0xFFU;
    bool     dpe_decode_bcast  = false;
    bool     dpe_decode_nsplit = false;
    bool     v31_pingpong_en   = true;
    uint32_t gated_blk_total   = 0;
    uint32_t active_blk_total  = 0;
    bool telemetry_printed     = false;
    PhaseStats phases[MAX_PHASES];

    static uint32_t popcnt8(uint32_t m) {
        uint32_t c = 0;
        for (int i = 0; i < 8; ++i) if (m & (1U << i)) c++;
        return c ? c : 8U;
    }

    static uint32_t fmt_pass_mult(uint32_t prec_mode) {
        switch (prec_mode & 0xFFU) {
            case 27U: return 2U; // W8A8
            case 28U: return 2U; // W4A16
            case 29U: return 4U; // W8A16
            case 30U: return 2U; // KV8A8
            default:  return 1U; // W4A8
        }
    }

    uint64_t resolve_wait_mask(uint32_t mask, uint64_t base_start) const {
        uint64_t s = base_start;
        if (mask & 0x1U) s = std::max(s, std::max(gemm_done_cyc, gemm_drain_done));
        if (mask & 0x2U) s = std::max(s, xdma_done_cyc);
        if (mask & 0x4U) s = std::max(s, ssr_done_cyc);
        if (mask & 0x8U) s = std::max(s, rvv_cc_done_cyc);
        return s;
    }

    void reset_all() {
        std::memset(regs, 0, sizeof(regs));
        std::memset(phases, 0, sizeof(phases));
        gemm_mac_start = gemm_mac_end = gemm_done_cyc = gemm_drain_done = 0;
        xdma_done_cyc = ssr_done_cyc = rvv_cc_done_cyc = 0;
        last_cyc = acct_cyc = 0;
        gemm_active_total = cur_phase = gated_blk_total = active_blk_total = 0;
        dpe_blk_mask = 0xFFU;
        dpe_decode_bcast = false;
        dpe_decode_nsplit = false;
        v31_pingpong_en = true;
        telemetry_printed = false;
    }

    void advance_accounting(uint64_t now) {
        if (now <= acct_cyc) return;
        if (cur_phase >= 1 && cur_phase < MAX_PHASES) {
            PhaseStats &ps = phases[cur_phase];
            uint32_t act_blks = popcnt8(dpe_blk_mask);
            for (uint64_t c = acct_cyc; c < now; ++c) {
                bool g_mac = (c >= gemm_mac_start && c < gemm_mac_end);
                bool g_any = (c < gemm_done_cyc) || (c < gemm_drain_done);
                bool x     = (c < xdma_done_cyc);
                bool v     = (c < ssr_done_cyc);
                bool s     = (c < rvv_cc_done_cyc);
                int n_act  = (g_any ? 1 : 0) + (x ? 1 : 0) + (v ? 1 : 0) + (s ? 1 : 0);
                ps.total_cyc++;
                if (n_act > 0) ps.any_active_cyc++;
                else           ps.bubble_cyc++;
                if (n_act >= 2) ps.overlap_cyc++;
                if (g_any) ps.gemm_ovh_cyc++;
                if (x) ps.xdma_cyc++;
                if (v) ps.vpu_cyc++;
                if (s) ps.rvv_cc_cyc++;
            }
        }
        acct_cyc = now;
    }

    void print_phase_row(const char *label, const PhaseStats &ps) {
        if (ps.total_cyc == 0) return;
        double mac_u   = 100.0 * double(ps.gemm_mac_cyc)   / double(ps.total_cyc);
        double util    = 100.0 * double(ps.any_active_cyc) / double(ps.total_cyc);
        double ovlp    = 100.0 * double(ps.overlap_cyc)    / double(ps.total_cyc);
        double bubble  = 100.0 * double(ps.bubble_cyc)     / double(ps.total_cyc);
        double pwr_sav = (ps.active_blk_cyc + ps.gated_blk_cyc) > 0
                         ? 100.0 * double(ps.gated_blk_cyc) / double(ps.active_blk_cyc + ps.gated_blk_cyc)
                         : 0.0;
        std::printf("  %-26s | %5llu | %5.1f%% | %5.1f%% | %5.1f%% | %4llu (%4.1f%%) | %5.1f%%\n",
                    label, (unsigned long long)ps.total_cyc, mac_u, util, ovlp,
                    (unsigned long long)ps.bubble_cyc, bubble, pwr_sav);
    }

    void print_telemetry(uint64_t now) {
        telemetry_printed = true;
        uint32_t pb = regs[0x3010 >> 2], po = regs[0x3014 >> 2];
        uint32_t db = regs[0x3018 >> 2], dopt = regs[0x301C >> 2];
        double pg = po   ? (double(pb) / double(po)   - 1.0) * 100.0 : 0.0;
        double dg = dopt ? (double(db) / double(dopt) - 1.0) * 100.0 : 0.0;
        std::printf("==============================================================================================\n");
        std::printf(" [NATIVE GVSOC-APEX PASS] Cycle-Accurate Multi-Format & Zero-Bubble Profiler (v32)\n");
        std::printf("----------------------------------------------------------------------------------------------\n");
        std::printf("  Total Cycles               : %llu cycles\n", (unsigned long long)now);
        std::printf("  Prefill Baseline (v30)     : %u cycles\n", pb);
        std::printf("  Prefill Optimized (v32)    : %u cycles (%+.1f%%)\n", po, pg);
        std::printf("  Decode  Baseline (v30)     : %u cycles\n", db);
        std::printf("  Decode  Optimized (v32)    : %u cycles (%+.1f%%)\n", dopt, dg);
        std::printf("  Total GEMM MAC Cycles      : %u cycles\n", gemm_active_total);

        if (phases[1].total_cyc > 0) {
            std::printf("----------------------------------------------------------------------------------------------\n");
            std::printf("  Phase                      | Total | MAC %%  | Busy %% | Overlp |  Bubble (%%)  | CKG Save\n");
            std::printf("  ---------------------------+-------+--------+--------+--------+--------------+---------\n");
            if (regs[0x3004 >> 2] == 0xA0420002U) {
                print_phase_row("ONNX Naive MLIR",         phases[1]);
                print_phase_row("v42 Full-Opt Prefill",    phases[2]);
                print_phase_row("v42 Decode M=4+W2/W3",    phases[3]);
            } else if (phases[11].total_cyc > 0) {
                // 20-Phase Multi-Format Matrix Mode (5 Formats x Prefill/Decode x v30/v31)
                static const char* kLabels[21] = {
                    "",
                    "Prefill W4A8  (v30 Base)",  "Prefill W4A8  (v31 Opt)",
                    "Prefill W8A8  (v30 Base)",  "Prefill W8A8  (v31 Opt)",
                    "Prefill W4A16 (v30 Base)",  "Prefill W4A16 (v31 Opt)",
                    "Prefill W8A16 (v30 Base)",  "Prefill W8A16 (v31 Opt)",
                    "Prefill KV8A8 (v30 Base)",  "Prefill KV8A8 (v31 Opt)",
                    "Decode  W4A8  (v30 Base)",  "Decode  W4A8  (v31 Opt)",
                    "Decode  W8A8  (v30 Base)",  "Decode  W8A8  (v31 Opt)",
                    "Decode  W4A16 (v30 Base)",  "Decode  W4A16 (v31 Opt)",
                    "Decode  W8A16 (v30 Base)",  "Decode  W8A16 (v31 Opt)",
                    "Decode  KV8A8 (v30 Base)",  "Decode  KV8A8 (v31 Opt)"
                };
                for (int i = 1; i <= 10; ++i) print_phase_row(kLabels[i], phases[i]);
                std::printf("  ---------------------------+-------+--------+--------+--------+--------------+---------\n");
                for (int i = 11; i <= 20; ++i) print_phase_row(kLabels[i], phases[i]);
            } else if (phases[6].total_cyc > 0) {
                print_phase_row("Prefill: v28 Pipelined",     phases[1]);
                print_phase_row("Prefill: +Step1 ShadowPre",  phases[2]);
                print_phase_row("Prefill: +Step2 4-Layer",    phases[3]);
                print_phase_row("Prefill: +Step3 HW EvtWait", phases[4]);
                std::printf("  ---------------------------+-------+--------+--------+--------+--------------+---------\n");
                print_phase_row("Decode : v28 Pipelined",     phases[5]);
                print_phase_row("Decode : +Step1 ShadowPre",  phases[6]);
                print_phase_row("Decode : +Step2 4-Layer",    phases[7]);
                print_phase_row("Decode : +Step3 HW EvtWait", phases[8]);
            } else {
                print_phase_row("Prefill Serial (Base)",      phases[1]);
                print_phase_row("Prefill Pipelined (v32)",    phases[2]);
                print_phase_row("Decode  Serial (Base)",      phases[3]);
                print_phase_row("Decode  CKG (87.5% Save)",   phases[4]);
                print_phase_row("Decode  N-Split (Fast)",     phases[5]);
            }
        }
        std::printf("==============================================================================================\n");
    }

    void handle_write(uint64_t off, uint32_t val, uint64_t now) {
        if (off < 0x4000) regs[off >> 2] = val;

        if (off == 0x0050) {
            dpe_decode_bcast  = (val & 0x1U) != 0U;
            dpe_decode_nsplit = (val & 0x2U) != 0U;
            v31_pingpong_en   = ((val & 0x4U) == 0U);
            uint32_t m = (val >> 8) & 0xFFU;
            dpe_blk_mask = (dpe_decode_bcast && dpe_decode_nsplit) ? 0xFFU : ((m == 0U) ? 0xFFU : m);
        }
        else if (off == 0x0020) {
            if (val & 0x2U) {
                gemm_mac_start = gemm_mac_end = gemm_done_cyc = gemm_drain_done = now;
            } else if (val & 0x5U) {
                uint32_t m = (regs[0x000C >> 2] >> 16) & 0xFFFFU;
                uint32_t n =  regs[0x000C >> 2] & 0xFFFFU;
                uint32_t k = (regs[0x0010 >> 2] >> 16) & 0xFFFFU;
                uint32_t prec = regs[0x0010 >> 2] & 0xFFU;
                uint32_t lm = (regs[0x001C >> 2] >> 16) & 0xFFU; if (!lm) lm = 1;
                uint32_t ln = (regs[0x001C >> 2] >>  8) & 0xFFU; if (!ln) ln = 1;
                uint32_t lk =  regs[0x001C >> 2]        & 0xFFU; if (!lk) lk = 1;
                uint32_t lb =  regs[0x0048 >> 2]        & 0xFFU; if (!lb) lb = 1;

                uint32_t k_slices = std::max(1U, (k + 31U) / 32U) * fmt_pass_mult(prec);
                uint32_t m_tiles  = std::max(1U, (m + 31U) / 32U);
                uint32_t n_tiles  = std::max(1U, (n + 63U) / 64U);
                uint32_t total_k  = lm * ln * lk * lb * m_tiles * n_tiles * k_slices;

                // v32: Decode N-Split splits N across all 8 blocks -> 2 cyc/K-slice (4x faster!)
                uint32_t cyc_per_k = (dpe_decode_bcast && dpe_decode_nsplit) ? 2U : 8U;
                uint32_t mac_cyc   = total_k * cyc_per_k;
                uint32_t preload_per_k = dpe_decode_bcast ? 1U : 8U;
                uint32_t flush_drain = 12U;

                uint32_t wait_mask = (val >> 8) & 0xFU;
                uint64_t prev_done = gemm_done_cyc;
                uint64_t start = resolve_wait_mask(wait_mask, std::max(now, prev_done));

                if (!v31_pingpong_en) {
                    uint32_t ovh_pre = total_k * (preload_per_k + 1U);
                    gemm_mac_start   = start + ovh_pre;
                    gemm_mac_end     = gemm_mac_start + mac_cyc;
                    gemm_done_cyc    = gemm_mac_end + flush_drain;
                    gemm_drain_done  = gemm_done_cyc;
                } else {
                    // v32: 0-Cycle Swap + Cross-Command Preload (0 cold_pre when back-to-back!)
                    bool back_to_back = (start <= prev_done + 2U) && (prev_done > 0U);
                    uint32_t cold_pre = back_to_back ? 0U : preload_per_k;
                    gemm_mac_start    = start + cold_pre;
                    gemm_mac_end      = gemm_mac_start + mac_cyc;
                    gemm_done_cyc     = gemm_mac_end;
                    gemm_drain_done   = std::max(gemm_drain_done, gemm_done_cyc + flush_drain);
                }

                gemm_active_total += mac_cyc;
                uint32_t act_b = popcnt8(dpe_blk_mask);
                active_blk_total += mac_cyc * act_b;
                gated_blk_total  += mac_cyc * (8U - act_b);
                if (cur_phase >= 1 && cur_phase < MAX_PHASES) {
                    phases[cur_phase].gemm_mac_cyc   += mac_cyc;
                    phases[cur_phase].active_blk_cyc += mac_cyc * act_b;
                    phases[cur_phase].gated_blk_cyc  += mac_cyc * (8U - act_b);
                }
            }
        }
        else if (off == 0x1040) {
            if (val & 0x8U) ssr_done_cyc = now;
            else if (val & 0x6U) {
                uint32_t beats = std::max(regs[0x1008 >> 2] & 0xFFFFU, regs[0x1018 >> 2] & 0xFFFFU);
                uint32_t wait_mask = (val >> 8) & 0xFU;
                uint64_t start = resolve_wait_mask(wait_mask, std::max(now, ssr_done_cyc));
                ssr_done_cyc = start + std::max(1U, beats);
            }
        }
        else if (off == 0x2020) {
            if (val & 0x2U) xdma_done_cyc = now;
            else if (val & 0x5U) {
                uint32_t beats = regs[0x2008 >> 2] & 0xFFFFU;
                uint32_t ctrl  = regs[0x2018 >> 2];
                uint32_t reps  = (ctrl & (1U << 11)) ? std::max(1U, regs[0x2040 >> 2] & 0xFFFFU) : 1U;
                uint32_t wait_mask = (val >> 8) & 0xFU;
                uint64_t start = resolve_wait_mask(wait_mask, std::max(now, xdma_done_cyc));
                xdma_done_cyc = start + std::max(1U, beats * reps);
                if (ctrl & (1U << 11)) {
                    if (ctrl & (1U << 12)) regs[0x2048 >> 2] += reps;
                    else                   regs[0x2044 >> 2] += reps;
                }
            }
        }
        else if (off == 0x3020) {
            uint32_t beats = val & 0xFFU;
            if (beats > 0U) {
                uint32_t wait_mask = (val >> 12) & 0xFU;
                uint64_t start = resolve_wait_mask(wait_mask, std::max(now, rvv_cc_done_cyc));
                rvv_cc_done_cyc = start + beats;
            }
        }
        else if (off == 0x3038) {
            cur_phase = val;
        }
        else if (off == 0x3044) {
            // v38/v42 APEX-CMD Ring Kick: fetch n_cmds x 32B descriptors from DMEM/TCDM
            uint32_t ring_base = regs[0x3040 >> 2];
            uint32_t n_cmds    = val;
            uint64_t ring_end  = now;
            for (uint32_t i = 0; i < n_cmds && i < 256U; ++i) {
                uint32_t w[8] = {0};
                vp::IoReq rd;
                rd.set_addr(ring_base + i * 32U);
                rd.set_size(32);
                rd.set_is_write(false);
                rd.set_data(reinterpret_cast<uint8_t *>(w));
                out.req(&rd);

                uint32_t hdr       = w[0];
                uint32_t dims_mnk  = w[5];
                uint32_t fu_id     = hdr & 0xFU;
                uint32_t wait_mask = (hdr >> 8) & 0xFU;
                uint32_t flags     = (hdr >> 20) & 0xFFFU;
                uint32_t m_dim     = (dims_mnk >> 20) & 0xFFFU;
                uint32_t n_dim     = (dims_mnk >>  8) & 0xFFFU;
                uint32_t k_sl      =  dims_mnk        & 0xFFU;
                uint32_t beats     = m_dim;

                if (fu_id == 0U) {
                    // APEX_FU_GEMM: 16x(4,32,8) -> 16384 MACs/c
                    uint32_t k_elem = std::max(1U, k_sl) * 32U;
                    uint64_t ops = uint64_t(std::max(1U, m_dim)) * uint64_t(std::max(1U, n_dim)) * uint64_t(k_elem);
                    uint32_t mac_cyc = std::max(4U, uint32_t((ops + 16383ULL) / 16384ULL));
                    uint64_t start = resolve_wait_mask(wait_mask, std::max(now, gemm_done_cyc));
                    bool byp_b = ((flags >> 2) & 0x3U) == 1U;
                    uint32_t cold = (byp_b || (start <= gemm_done_cyc + 2U && gemm_done_cyc > 0U)) ? 0U : 2U;
                    gemm_mac_start  = start + cold;
                    gemm_mac_end    = gemm_mac_start + mac_cyc;
                    gemm_done_cyc   = gemm_mac_end;
                    gemm_drain_done = std::max(gemm_drain_done, gemm_done_cyc + 4U);
                    gemm_active_total += mac_cyc;
                    if (cur_phase >= 1 && cur_phase < MAX_PHASES) {
                        phases[cur_phase].gemm_mac_cyc += mac_cyc;
                    }
                    ring_end = std::max(ring_end, gemm_drain_done);
                } else if (fu_id == 1U) {
                    // APEX_FU_XDMA: LP6 4ch = 38.4 GB/s/Tile (64B beat -> ~1.67 cyc/beat)
                    uint32_t x_cyc = std::max(1U, (std::max(1U, beats) * 640U + 383U) / 384U);
                    uint64_t start = resolve_wait_mask(wait_mask, std::max(now, xdma_done_cyc));
                    xdma_done_cyc = start + x_cyc;
                    ring_end = std::max(ring_end, xdma_done_cyc);
                } else if (fu_id == 2U) {
                    // APEX_FU_VPU_SSR
                    uint32_t v_cyc = std::max(1U, beats);
                    uint64_t start = resolve_wait_mask(wait_mask, std::max(now, ssr_done_cyc));
                    ssr_done_cyc = start + v_cyc;
                    ring_end = std::max(ring_end, ssr_done_cyc);
                } else if (fu_id == 3U) {
                    // APEX_FU_RVV_CC
                    uint32_t r_cyc = std::max(1U, beats);
                    uint64_t start = resolve_wait_mask(wait_mask, std::max(now, rvv_cc_done_cyc));
                    rvv_cc_done_cyc = start + r_cyc;
                    ring_end = std::max(ring_end, rvv_cc_done_cyc);
                }
            }
            (void)ring_end;
        }
        else if (off == 0x3004) {
            if (!telemetry_printed) print_telemetry(now);
        }
    }

    uint32_t handle_read(uint64_t off, uint64_t now) {
        bool g_busy  = (now < gemm_done_cyc) || (now < gemm_drain_done);
        bool s_busy  = (now < ssr_done_cyc);
        bool x_busy  = (now < xdma_done_cyc);
        bool cc_busy = (now < rvv_cc_done_cyc);

        if (off == 0x0024) return ((!g_busy) ? 0x4U : 0U) | 0x2U | (g_busy ? 1U : 0U);
        if (off == 0x0030) return gemm_active_total;
        if (off == 0x0058) return gated_blk_total;
        if (off == 0x005C) return active_blk_total;
        if (off == 0x1044) return (1U << 12) | ((!s_busy) ? 0x4U : 0U) | (s_busy ? 0x2U : 0U) | 1U;
        if (off == 0x2024) return (1U << 12) | (x_busy ? 1U : 0U);
        if (off == 0x3008) return ((g_busy ? 1U : 0U) << 4) | ((x_busy ? 1U : 0U) << 3) | ((s_busy ? 1U : 0U) << 2) | ((cc_busy ? 1U : 0U) << 1) | ((g_busy || s_busy || x_busy) ? 1U : 0U);
        if (off == 0x300C) return static_cast<uint32_t>(now);
        return (off < 0x4000) ? regs[off >> 2] : 0U;
    }
};

extern "C" vp::Component *gv_new(vp::ComponentConf &config) {
    return new ApexMmio(config);
}
