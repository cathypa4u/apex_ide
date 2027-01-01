#include "apex_dram_timing_sim.h"
#include <cstdio>

int main() {
    ApexDramProfile lp6   = {"LPDDR5X_LP6 (256 GB/s)", 256.0, 18, 18, 22, 16, 2048, 3900, 180, 0.88};
    ApexDramProfile hbm3e = {"HBM3E_1CH   (256 GB/s)", 256.0, 14, 14, 16, 32, 1024, 3900, 120, 0.93};

    // 4 MiB sequential weight read vs 1 MiB random-page KV-cache read
    const uint64_t w_bytes  = 4ULL * 1024 * 1024;
    const uint64_t kv_bytes = 1ULL * 1024 * 1024;

    std::printf("===================================================================================\n");
    std::printf(" [DRAM-TIMING v52] DRAMSim3/DRAMSys-Style LLM Traffic Efficiency (vs Ideal 256G/s)\n");
    std::printf("-----------------------------------------------------------------------------------\n");
    std::printf("  %-24s | %-15s | %9s | %7s | %8s | %8s\n", "Memory Profile", "Access Pattern", "Cycles", "RowHit%", "Eff GB/s", "Bus Eff%");
    std::printf("  -------------------------+-----------------+-----------+---------+----------+---------\n");

    for (const auto& prof : {lp6, hbm3e}) {
        ApexDramTimingSim s1(prof);
        auto r_w = s1.simulate_stream(w_bytes, 64, 64);
        std::printf("  %-24s | %-15s | %9llu | %6.1f%% | %8.1f | %7.1f%%\n",
                    prof.name, "Weight Seq 64B", (unsigned long long)r_w.total_cyc, r_w.row_hit_pct, r_w.achieved_gbs, r_w.efficiency_pct);

        ApexDramTimingSim s2(prof);
        auto r_kv = s2.simulate_stream(kv_bytes, 2048, 64);
        std::printf("  %-24s | %-15s | %9llu | %6.1f%% | %8.1f | %7.1f%%\n",
                    prof.name, "KV Page Stride", (unsigned long long)r_kv.total_cyc, r_kv.row_hit_pct, r_kv.achieved_gbs, r_kv.efficiency_pct);
    }
    std::printf("===================================================================================\n");
    return 0;
}
