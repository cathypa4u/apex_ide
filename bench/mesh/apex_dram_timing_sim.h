#pragma once
#include <cstdint>
#include <vector>
#include <algorithm>
#include <cmath>

// DRAMSim3 / DRAMSys-style Bank/Row-Buffer/Refresh Timing Model
// Models bank-level parallelism (BLP) across independent banks with
// realistic LPDDR5X_LP6 (256 GB/s pod) and HBM3E (256 GB/s/ch) parameters.
struct ApexDramProfile {
    const char* name;
    double peak_gbs;       // Peak theoretical GB/s
    int    tRCD_cyc;       // Row-to-Column delay (cycles @ 1 GHz)
    int    tRP_cyc;        // Row precharge delay
    int    tCAS_cyc;       // Column read latency
    int    num_banks;
    int    row_bytes;
    int    tREFI_cyc;      // Refresh interval
    int    tRFC_cyc;       // Refresh stall cycles
    double dq_eff_cap;     // Max bus utilization ceiling (cmd/turnaround)
};

class ApexDramTimingSim {
public:
    explicit ApexDramTimingSim(const ApexDramProfile& p)
        : prof_(p), open_row_(p.num_banks, -1), bank_ready_cyc_(p.num_banks, 0) {}

    struct Result {
        uint64_t total_bytes;
        uint64_t total_cyc;
        double   achieved_gbs;
        double   efficiency_pct;
        double   row_hit_pct;
    };

    Result simulate_stream(uint64_t n_bytes, uint64_t stride_bytes, uint64_t burst_bytes = 64) {
        uint64_t n_req = (n_bytes + burst_bytes - 1) / burst_bytes;
        uint64_t hits = 0;
        double   bus_free = 0.0;
        double   max_done = 0.0;
        double   beat_cyc = static_cast<double>(burst_bytes) / (prof_.peak_gbs * prof_.dq_eff_cap);
        uint64_t ref_count = 0;

        for (uint64_t i = 0; i < n_req; ++i) {
            uint64_t addr = i * stride_bytes;
            int bank = static_cast<int>((addr / prof_.row_bytes) % prof_.num_banks);
            int64_t row = static_cast<int64_t>(addr / (static_cast<uint64_t>(prof_.row_bytes) * prof_.num_banks));

            double issue = static_cast<double>(i) * beat_cyc;
            double b_avail = static_cast<double>(bank_ready_cyc_[bank]);
            double row_lat = 0.0;
            if (open_row_[bank] == row) {
                hits++;
                row_lat = 0.0;
            } else {
                row_lat = static_cast<double>((open_row_[bank] == -1 ? 0 : prof_.tRP_cyc) + prof_.tRCD_cyc);
                open_row_[bank] = row;
            }

            // Data burst cannot occupy DQ bus before bank finishes row activation & previous burst ends
            double cmd_ready = std::max(issue, b_avail) + row_lat;
            double data_start = std::max(bus_free, cmd_ready);
            double data_end = data_start + beat_cyc;

            // Periodic refresh stalls all banks
            uint64_t cur_ref = static_cast<uint64_t>(data_end) / prof_.tREFI_cyc;
            if (prof_.tREFI_cyc > 0 && cur_ref > ref_count) {
                ref_count = cur_ref;
                double ref_stall = static_cast<double>(prof_.tRFC_cyc);
                data_end += ref_stall;
                for (int b = 0; b < prof_.num_banks; ++b)
                    bank_ready_cyc_[b] = std::max(bank_ready_cyc_[b], data_end);
            }

            bus_free = data_end;
            // Bank can accept next ACT/PRE after burst (row hit: quick; row miss: extra tRAS/tCAS)
            // Use double precision so sub-cycle 256 GB/s (0.28 cyc/64B) bursts do not artificially quantize to 1 cyc
            double b_next = (row_lat == 0.0) ? data_end : (cmd_ready + prof_.tCAS_cyc);
            bank_ready_cyc_[bank] = b_next;
            max_done = std::max(max_done, data_end + prof_.tCAS_cyc);
        }

        uint64_t tot = static_cast<uint64_t>(std::ceil(max_done));
        double ach_gbs = static_cast<double>(n_bytes) / std::max<uint64_t>(tot, 1);
        return {
            n_bytes,
            tot,
            ach_gbs,
            100.0 * ach_gbs / prof_.peak_gbs,
            100.0 * static_cast<double>(hits) / std::max<uint64_t>(n_req, 1)
        };
    }

private:
    ApexDramProfile prof_;
    std::vector<int64_t> open_row_;
    std::vector<double> bank_ready_cyc_;
};
