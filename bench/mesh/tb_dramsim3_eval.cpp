// =============================================================================
// APEX-LLM v53 REAL Upstream DRAMsim3 Cycle-Accurate Benchmark (NO custom model)
// Links directly against third_party/DRAMsim3/libdramsim3.so
// Measures real HBM2_8Gb_x128 vs LPDDR4_8Gb_x16_2400 achieved GB/s for:
//   - Sequential LLM Weight Burst (64B stride)
//   - Uncoalesced KV-Cache Page Read (2048B stride)
// =============================================================================
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <string>
#include "dramsim3.h"

static void run_case(const std::string& label, const std::string& cfg_path,
                     const std::string& pattern, uint64_t total_bytes, uint64_t stride) {
    const uint64_t burst = 64;
    const uint64_t n_req = total_bytes / burst;
    uint64_t completed = 0;

    auto rd_cb = [&](uint64_t) { completed++; };
    auto wr_cb = [&](uint64_t) {};

    dramsim3::MemorySystem* mem = dramsim3::GetMemorySystem(cfg_path, "/tmp/dramsim3_out", rd_cb, wr_cb);
    uint64_t issued = 0;
    uint64_t cyc = 0;
    const uint64_t max_cyc = 500000;
    while (completed < n_req && cyc < max_cyc) {
        if (issued < n_req) {
            uint64_t addr = issued * stride;
            if (mem->WillAcceptTransaction(addr, false)) {
                mem->AddTransaction(addr, false);
                issued++;
            }
        }
        mem->ClockTick();
        cyc++;
    }
    double tck_ns = mem->GetTCK();
    double total_ns = cyc * tck_ns;
    double eff_gbs = (total_ns > 0.0) ? (static_cast<double>(completed * burst) / total_ns) : 0.0;
    double bus_peak_gbs = (mem->GetBusBits() / 8.0) * (2.0 / tck_ns);
    if (cfg_path.find("HBM2") != std::string::npos) bus_peak_gbs *= 2.0; // HBM2 dual pseudo-channel
    std::printf("  %-26s | %-15s | %7llu c | %7.2fns | %8.2f | %7.1f%%\n",
                label.c_str(), pattern.c_str(),
                (unsigned long long)cyc, total_ns, eff_gbs,
                (bus_peak_gbs > 0.0) ? (100.0 * eff_gbs / bus_peak_gbs) : 0.0);
    delete mem;
}

int main() {
    std::system("mkdir -p /tmp/dramsim3_out");
    std::printf("==========================================================================================\n");
    std::printf(" [DRAMSIM3-UPSTREAM v53] Real libdramsim3.so Cycle-Accurate LLM Traffic Benchmark\n");
    std::printf("------------------------------------------------------------------------------------------\n");
    std::printf("  %-26s | %-15s | %9s | %9s | %8s | %8s\n",
                "Upstream Config", "Access Pattern", "Cycles", "Time", "Eff GB/s", "Ch Eff%");
    std::printf("  ---------------------------+-----------------+-----------+-----------+----------+---------\n");

    const std::string hbm2   = "third_party/DRAMsim3/configs/HBM2_8Gb_x128.ini";
    const std::string lpddr4 = "third_party/DRAMsim3/configs/LPDDR4_8Gb_x16_2400.ini";

    run_case("HBM2_8Gb_x128 (1 ch)",       hbm2,   "Weight Seq 64B", 256ULL * 1024, 64);
    run_case("HBM2_8Gb_x128 (1 ch)",       hbm2,   "KV Stride 2KB",  128ULL * 1024, 2048);
    run_case("LPDDR4_8Gb_x16_2400",        lpddr4, "Weight Seq 64B", 128ULL * 1024, 64);
    run_case("LPDDR4_8Gb_x16_2400",        lpddr4, "KV Stride 2KB",   64ULL * 1024, 2048);
    std::printf("==========================================================================================\n");
    return 0;
}
