#!/usr/bin/env python3
"""APEX v51 Comprehensive System Bottleneck & MAC Utilization Analyzer.

Evaluates Roofline Ridge Points and effective MAC utilization across:
  1) Micro-tile (M=64, Unicast) vs Macro-tile (M=256/512, Weight-Stationary)
  2) C-Plane Weight Multicast (4-Tile shared weight fetch -> 4x effective weight BW)
  3) GEMM DPE Right-Sizing: 16x(4,32,8) [32.77 TOPS] vs 8x(4,32,8) [16.38 TOPS]
  4) LPDDR6 4ch (153.6 GB/s Pod = 38.4 GB/s/Tile) vs HBM3E 2ch/4ch
"""

from __future__ import annotations

import argparse
import json
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from compiler.bench_1b2b_onnx_bf16_verify import MODELS, eval_model_profile


def analyze_tile_roofline(
    spec: dict,
    tops_per_tile: float,
    dram_in_bc: float,
    w_ratio: float,
    kv_ratio: float,
    m_tile: int,
    multicast_tiles: int = 1,
) -> dict:
    """Compute Arithmetic Intensity (FLOP/B) and Roofline-bounded MAC utilization."""
    d, ffn = spec["d"], spec["ffn"]
    # Effective weight DRAM BW scales by multicast factor (up to 4x within 1-Pod)
    eff_w_bw = dram_in_bc * multicast_tiles
    macs_c = int(round(tops_per_tile * 500.0))  # 1 TOPS = 500 MAC/c @ 1 GHz
    ridge = (tops_per_tile * 1000.0) / dram_in_bc

    # Representative QKV/FFN projection: [M, d] x [d, ffn]
    flops = 2.0 * m_tile * d * ffn
    # DRAM bytes for weights (compressed) + activations (BF16 tile)
    w_bytes_dram = (d * ffn * 2.0) / (w_ratio * multicast_tiles)
    a_bytes_dram = (m_tile * d * 2.0)
    total_dram_bytes = w_bytes_dram + a_bytes_dram
    ai = flops / total_dram_bytes

    t_mac = flops / (2.0 * macs_c)
    t_dram = (w_bytes_dram / dram_in_bc) + (a_bytes_dram / dram_in_bc)
    # Overlap hides ~85% of min(t_mac, t_dram) with double-buffered xDMA + Bypass #1
    t_total = max(t_mac, t_dram) + 0.10 * min(t_mac, t_dram)
    mac_util = 100.0 * t_mac / t_total

    # Full-layer Prefill (S=512) & Decode (B=1, SpecB=4) via eval_model_profile
    perf = eval_model_profile(
        spec,
        w_ratio=w_ratio,
        kv_ratio=kv_ratio,
        is_bf16=False,
        macs_c=macs_c,
        dram_in_bc=dram_in_bc,
        sp=512,
        sc=2048,
        spec_b=4,
    )
    return {
        "tops_per_tile": tops_per_tile,
        "dram_bw_per_tile_gbs": dram_in_bc,
        "ridge_flop_per_byte": round(ridge, 1),
        "m_tile": m_tile,
        "multicast_tiles": multicast_tiles,
        "eff_w_bw_gbs": round(eff_w_bw, 1),
        "arith_intensity": round(ai, 1),
        "proj_mac_util_pct": round(mac_util, 1),
        "layer_prefill_gemm_pct": perf["gemm_util_pct"],
        "layer_prefill_eff_tops": perf["eff_tops"],
        "decode_b1_tps_4t": perf["tps_4t_b1"],
        "decode_spec4_tps_4t": perf["tps_4t_b4_spec"],
    }


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--model", choices=list(MODELS.keys()), default="llama_3_2_1b")
    ap.add_argument("--dram-bw-gbs", type=float, default=153.6, help="Pod DRAM BW (153.6 for LP6 4ch)")
    ap.add_argument("--out", default="build/mac_bottleneck_report.json")
    args = ap.parse_args()

    spec = MODELS[args.model]
    tile_bw = args.dram_bw_gbs / 4.0
    w_ratio = 3.20   # Layer-Adaptive MixedBal (MXFP6 Attn/Deep + ZP4 FFN)
    kv_ratio = 3.25  # TIER2_PYRAMID_DENSE (4.92 bpkv)

    configs = [
        ("1. Baseline Micro-Tile (16x4x32x8, M=64, Unicast)",       32.77, tile_bw, 64,  1),
        ("2. Macro-Tile M=256 (16x4x32x8, Unicast)",                32.77, tile_bw, 256, 1),
        ("3. Macro-Tile M=512 (16x4x32x8, Unicast)",                32.77, tile_bw, 512, 1),
        ("4. M=256 + C-Plane Wgt Multicast (4-Tile, 16x4x32x8)",    32.77, tile_bw, 256, 4),
        ("5. M=512 + C-Plane Wgt Multicast (4-Tile, 16x4x32x8)",    32.77, tile_bw, 512, 4),
        ("6. Right-Sized 8x(4,32,8) (M=256, Unicast)",              16.38, tile_bw, 256, 1),
        ("7. Right-Sized 8x(4,32,8) (M=256 + 4-Tile Multicast)",    16.38, tile_bw, 256, 4),
        ("8. HBM3E 2ch (512GB/s Pod = 128GB/s/T) + 16x(4,32,8)",    32.77, 128.0,   256, 1),
    ]

    rows = []
    print("=" * 122)
    print(f" [APEX v51 MAC UTILIZATION & ROOFLINE BOTTLENECK AUDIT] Model={spec['name']} | W-Ratio={w_ratio:.2f}x | KV-Ratio={kv_ratio:.2f}x")
    print("-" * 122)
    print(f"  {'Configuration':<52} | {'Ridge':>7} | {'AI':>6} | {'ProjMAC%':>8} | {'L-Pref%':>7} | {'EffTOPS':>7} | {'Dec4T(B1/Spec4)'}")
    print("  " + "-" * 118)
    for name, tops, bw, m_t, mc in configs:
        r = analyze_tile_roofline(spec, tops, bw, w_ratio, kv_ratio, m_t, mc)
        r["config"] = name
        rows.append(r)
        print(
            f"  {name:<52} | {r['ridge_flop_per_byte']:6.1f}  | {r['arith_intensity']:5.1f} | "
            f"{r['proj_mac_util_pct']:6.1f}%  | {r['layer_prefill_gemm_pct']:5.1f}%  | {r['layer_prefill_eff_tops']:5.2f}T  | "
            f"{r['decode_b1_tps_4t']:5.1f} / {r['decode_spec4_tps_4t']:6.1f}"
        )
    print("=" * 122)

    out_p = pathlib.Path(args.out)
    out_p.parent.mkdir(parents=True, exist_ok=True)
    out_p.write_text(json.dumps({"model": spec["name"], "rows": rows}, indent=2), encoding="utf-8")
    print(f"[DONE] Saved -> {out_p}")


if __name__ == "__main__":
    main()
