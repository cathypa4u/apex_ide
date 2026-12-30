#!/usr/bin/env python3
"""
APEX-GEMM v26 Step-3 Analytical Cycle & PPA Comparison Benchmark:
Compares v24 Default, v25 RF-Fold, 8x(4x32x8) (16.38T), and 16x(4x32x8) (32.77T)
across Prefill (M=32, 64, 128) and Decode (M=1, 4, 16) workloads on identical
8-Superbank TCDM BW (1024b A / 1024b B / 512b C).
"""
import math, pathlib

CONFIGS = [
    {"name": "v24 Default (4x4xK16, ACC=1)",       "macs": 2048,  "m_tile": 8,  "n_tile": 16,  "k_blk": 16, "psum_kb": 0.5,  "rf_kb": 0.25, "sys_lat": 1, "ge_k": 145},
    {"name": "v25 RF-Fold (8x8xK16, ACC=2)",       "macs": 4096,  "m_tile": 8,  "n_tile": 16,  "k_blk": 16, "psum_kb": 1.0,  "rf_kb": 1.0,  "sys_lat": 1, "ge_k": 260},
    {"name": "v26 DPE-8   8x(4x32x8)  [16.38T]",   "macs": 8192,  "m_tile": 32, "n_tile": 64,  "k_blk": 32, "psum_kb": 16.0, "rf_kb": 2.0,  "sys_lat": 2, "ge_k": 490},
    {"name": "v26 DPE-16  16x(4x32x8) [32.77T]",   "macs": 16384, "m_tile": 64, "n_tile": 128, "k_blk": 32, "psum_kb": 32.0, "rf_kb": 4.0,  "sys_lat": 4, "ge_k": 920},
]

def est_cycles(cfg, M, N, K, out_bits=16):
    # Compute cycles (ceiling to spatial tile size) + systolic pipeline fill + ping-pong drain tail
    m_tiles = math.ceil(M / cfg["m_tile"])
    n_tiles = math.ceil(N / cfg["n_tile"])
    k_steps = math.ceil(K / cfg["k_blk"])
    # For Activation-Stationary DPE, each N-tile takes (n_tile / 8) cycles per K-step
    step_cyc = (cfg["n_tile"] // 8) if cfg["k_blk"] == 32 else 1
    comp_cyc = m_tiles * n_tiles * k_steps * step_cyc
    # BW bound for Weight B (4b) on 1024b Port B: (N*K*4)/1024 per M-tile
    bw_b_cyc = m_tiles * math.ceil((N * K * 4) / 1024.0)
    # Drain tail for last tile on 512b Port C
    drain_tail = math.ceil((cfg["m_tile"] * cfg["n_tile"] * out_bits) / 512.0)
    total = max(comp_cyc, bw_b_cyc) + cfg["sys_lat"] + drain_tail
    eff_tops = (2.0 * M * N * K) / (total * 1000.0) # @ 1 GHz
    util = 100.0 * eff_tops / (cfg["macs"] * 2.0 / 1000.0)
    return total, eff_tops, util

def main():
    workloads = [
        ("Prefill M=128, N=128, K=1024 (BF16 out)", 128, 128, 1024, 16),
        ("Prefill M=64,  N=128, K=1024 (BF16 out)",  64, 128, 1024, 16),
        ("Prefill M=32,  N=128, K=1024 (BF16 out)",  32, 128, 1024, 16),
        ("Decode  M=16,  N=128, K=1024 (Batched)",   16, 128, 1024, 16),
        ("Decode  M=1,   N=128, K=1024 (GEMV)",       1, 128, 1024, 16),
    ]
    lines = []
    lines.append("# APEX-GEMM v26: Block-DPE Cycle & PPA Comparison Report\n")
    lines.append("All variants share the **exact same 8-Superbank TCDM BW (`1024b A / 1024b B / 512b C`)** @ 1 GHz (W4A8).\n")
    lines.append("## 1. Architecture & Estimated PPA Summary\n")
    lines.append("| Variant | Peak W4A8 (@1GHz) | MXFP32 Scale | Act-Stat RF | Psum SRAM | Est. Logic (kGE) | Peak TOPS / 100kGE |")
    lines.append("| :--- | :---: | :---: | :---: | :---: | :---: | :---: |")
    for c in CONFIGS:
        peak = c["macs"] * 2.0 / 1000.0
        scale = "1:1 (K=32)" if c["k_blk"] == 32 else "2x K16"
        dens = peak / (c["ge_k"] / 100.0)
        lines.append(f"| {c['name']} | **{peak:.2f} TOPS** | {scale} | {c['rf_kb']:.2f} KiB | {c['psum_kb']:.1f} KiB | ~{c['ge_k']} kGE | **{dens:.2f}** |")

    lines.append("\n## 2. Workload Cycle & Effective TOPS Comparison\n")
    for wname, M, N, K, ob in workloads:
        lines.append(f"### {wname}")
        lines.append("| Variant | Total Cycles | Effective TOPS | Peak Util (%) |")
        lines.append("| :--- | :---: | :---: | :---: |")
        for c in CONFIGS:
            cyc, tops, util = est_cycles(c, M, N, K, ob)
            lines.append(f"| {c['name']} | {cyc} cyc | **{tops:.2f} TOPS** | {util:.1f}% |")
        lines.append("")

    report = "\n".join(lines)
    pathlib.Path("docs/GEMM_DPE_PPA_REPORT.md").write_text(report, encoding="utf-8")
    print(report)

if __name__ == "__main__":
    main()
