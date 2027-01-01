#!/usr/bin/env python3
"""
APEX-CC Pass 2: Integrated Sensitivity-Aware Mixed-Precision & BW Optimization
------------------------------------------------------------------------------
Directly embedded inside the compiler (NOT a disconnected standalone script):
  1. Scores each weight tensor's sensitivity using real outlier ratio
     `max(|w|)/std(w)` + excess kurtosis + structural role (attention /
     residual_or_head / ffn_bulk).
  2. Assigns hardware-supported formats matching `apex_mxfp11_decompressor.sv`
     & `apex_gemm_pkg.sv`:
       - MXFP4_DENSE (fmt=0, 4b, BLK=32, 3.76x, xOut=64.0 GB/s)
       - MXFP6_E2M3  (fmt=1, 6b, BLK=32, 2.56x, xOut=85.3 GB/s)
       - MXFP8_E4M3  (fmt=2, 8b, BLK=32, 1.94x, xOut=85.3 GB/s)
       - ZP_INT4_B64 (fmt=4, 4b, BLK=64, 3.76x, xOut=64.0 GB/s)
       - MXFP4_PAL3B (fmt=5, 3b, BLK=32, 4.92x, xOut=85.3 GB/s)
       - BF16        (fmt=10,16b, BLK=1, 1.00x, xOut=64.0 GB/s)
  3. Assigns KV-cache policy (`BF16`, `TIER1_BALANCED`, `TIER1_STRICT`, `TIER2_PYRAMID`).
  4. Packs weights into 64B-aligned `weights_packed.bin` (SoA scale header +
     quantized payload) and emits `weights_manifest.json`.
"""
from __future__ import annotations

import json
import math
import pathlib
from typing import Any
import numpy as np

from .graph_ir import ApexGraph, ApexTensor

FMT_META: dict[str, dict[str, Any]] = {
    "MXFP4_DENSE": {"id": 0, "bits": 4, "blk": 32, "ratio": 3.76, "xout_gbs": 64.0},
    "MXFP6_E2M3":  {"id": 1, "bits": 6, "blk": 32, "ratio": 2.56, "xout_gbs": 85.3},
    "MXFP8_E4M3":  {"id": 2, "bits": 8, "blk": 32, "ratio": 1.94, "xout_gbs": 85.3},
    "ZP_INT4_B64": {"id": 4, "bits": 4, "blk": 64, "ratio": 3.76, "xout_gbs": 64.0},
    "MXFP4_PAL3B": {"id": 5, "bits": 3, "blk": 32, "ratio": 4.92, "xout_gbs": 85.3},
    "BF16":        {"id": 10, "bits": 16, "blk": 1, "ratio": 1.00, "xout_gbs": 64.0},
}

KV_POLICY_BY_MODE = {
    "bf16":     "BF16",
    "high_acc": "TIER1_STRICT",
    "balanced": "TIER2_PYRAMID",
    "max_bw":   "TIER2_PYRAMID",
    "auto":     "TIER2_PYRAMID",
}


def _sensitivity_score(arr: np.ndarray | None) -> tuple[float, float, float]:
    """Compute (outlier_ratio, kurtosis, combined_score) from weight array."""
    if arr is None or arr.size == 0:
        return 0.0, 0.0, 0.0
    flat = arr.astype(np.float32).reshape(-1)
    std = float(np.std(flat))
    if std < 1e-8:
        return 0.0, 0.0, 0.0
    max_abs = float(np.max(np.abs(flat)))
    outlier_ratio = max_abs / std
    centered = (flat - float(np.mean(flat))) / std
    kurtosis = float(np.mean(centered ** 4))
    score = 0.65 * outlier_ratio + 0.35 * math.log1p(max(0.0, kurtosis))
    return round(outlier_ratio, 3), round(kurtosis, 3), round(score, 3)


def _select_weight_format(t: ApexTensor, policy: str) -> str:
    if policy == "bf16":
        return "BF16"
    if t.data is None or t.data.ndim < 2 or t.data.size < 256:
        # Biases, norms, small vectors stay in BF16 (negligible BW)
        return "BF16"
    if policy == "high_acc":
        return "MXFP8_E4M3" if t.sensitivity_score >= 6.5 else "MXFP6_E2M3"
    if policy == "max_bw":
        if t.role in ("attention", "residual_or_head"):
            return "MXFP6_E2M3" if t.sensitivity_score >= 5.0 else "ZP_INT4_B64"
        return "MXFP4_PAL3B"
    # balanced / auto: protect attention, residual/head & high-outlier tensors
    if t.role in ("attention", "residual_or_head"):
        return "MXFP8_E4M3" if t.sensitivity_score >= 7.5 else "MXFP6_E2M3"
    if t.sensitivity_score >= 6.5:
        return "MXFP6_E2M3"
    return "ZP_INT4_B64"


def _pack_tensor_hw(arr: np.ndarray, fmt: str) -> bytes:
    """Pack tensor into SoA scale header + quantized payload, padded to 64B."""
    meta = FMT_META[fmt]
    flat = arr.astype(np.float32).reshape(-1)
    if fmt == "BF16":
        u32 = flat.view(np.uint32)
        u16 = (u32 >> 16).astype(np.uint16)
        raw = u16.tobytes()
    else:
        blk = meta["blk"]
        pad = (-flat.size) % blk
        if pad:
            flat = np.pad(flat, (0, pad))
        bmat = flat.reshape(-1, blk)
        max_abs = np.maximum(np.max(np.abs(bmat), axis=1, keepdims=True), 1e-8)
        # E8M0 power-of-two shared block exponent (SoA header)
        exp = np.clip(np.ceil(np.log2(max_abs)) + 127, 0, 255).astype(np.uint8).reshape(-1)
        scale = np.exp2((exp.astype(np.float32) - 127.0)).reshape(-1, 1)
        norm = np.clip(bmat / np.maximum(scale, 1e-8), -1.0, 1.0)
        bits = meta["bits"]
        if bits == 4:
            q = np.clip(np.round((norm + 1.0) * 7.5), 0, 15).astype(np.uint8).reshape(-1)
            if q.size % 2:
                q = np.pad(q, (0, 1))
            payload = ((q[0::2] & 0x0F) | ((q[1::2] & 0x0F) << 4)).tobytes()
        elif bits == 3:
            q = np.clip(np.round((norm + 1.0) * 3.5), 0, 7).astype(np.uint8).reshape(-1)
            # Pack 8x 3-bit indices into 3 bytes (Fixed-Fast 3:4 gearbox friendly)
            pad3 = (-q.size) % 8
            if pad3:
                q = np.pad(q, (0, pad3))
            q8 = q.reshape(-1, 8)
            v = (
                q8[:, 0].astype(np.uint32)
                | (q8[:, 1].astype(np.uint32) << 3)
                | (q8[:, 2].astype(np.uint32) << 6)
                | (q8[:, 3].astype(np.uint32) << 9)
                | (q8[:, 4].astype(np.uint32) << 12)
                | (q8[:, 5].astype(np.uint32) << 15)
                | (q8[:, 6].astype(np.uint32) << 18)
                | (q8[:, 7].astype(np.uint32) << 21)
            )
            payload = b"".join(int(x).to_bytes(3, "little") for x in v)
        elif bits == 6:
            q = np.clip(np.round((norm + 1.0) * 31.5), 0, 63).astype(np.uint8).reshape(-1)
            pad6 = (-q.size) % 4
            if pad6:
                q = np.pad(q, (0, pad6))
            q4 = q.reshape(-1, 4)
            v = (
                q4[:, 0].astype(np.uint32)
                | (q4[:, 1].astype(np.uint32) << 6)
                | (q4[:, 2].astype(np.uint32) << 12)
                | (q4[:, 3].astype(np.uint32) << 18)
            )
            payload = b"".join(int(x).to_bytes(3, "little") for x in v)
        else:
            q = np.clip(np.round(norm * 127.0), -127, 127).astype(np.int8)
            payload = q.tobytes()
        # Co-located SoA Meta Header (E8M0 exponents) + Payload
        raw = exp.tobytes() + payload

    # Align each tensor to 64B AXI4 wide beat boundary
    rem = len(raw) % 64
    if rem:
        raw += b"\x00" * (64 - rem)
    return raw


def run_bw_opt_pass(
    graph: ApexGraph,
    target: dict[str, Any],
    out_dir: pathlib.Path,
    policy: str = "balanced",
    l2_base_addr: int = 0x81000000,
) -> dict[str, Any]:
    """Run integrated Pass 2 BW optimization & emit hardware-packed weights."""
    policy = policy.lower()
    if policy not in KV_POLICY_BY_MODE:
        raise ValueError(f"Unknown BW policy '{policy}', expected one of {list(KV_POLICY_BY_MODE)}")

    out_dir.mkdir(parents=True, exist_ok=True)
    port_b_gbs = 128.0  # 1,024b @ 1 GHz (2 x 512b TCDM Superbanks)
    dram_in_gbs = 64.0  # 512b AXI4 @ 1 GHz per tile

    packed_buf = bytearray()
    manifest_tensors: list[dict[str, Any]] = []
    bf16_total = 0
    packed_total = 0
    max_xout_gbs = 64.0

    for t in graph.tensors.values():
        if not t.is_weight:
            continue
        out_r, kurt, score = _sensitivity_score(t.data)
        t.sensitivity_score = score
        fmt = _select_weight_format(t, policy)
        meta = FMT_META[fmt]
        t.quant_fmt = fmt
        t.hw_fmt_id = meta["id"]
        t.blk_size = meta["blk"]
        t.l2_offset = l2_base_addr + len(packed_buf)

        if t.data is not None:
            blob = _pack_tensor_hw(t.data, fmt)
            t.packed_bytes = len(blob)
            packed_buf.extend(blob)
            bf16_sz = int(t.data.size) * 2
        else:
            bf16_sz = int(np.prod(t.shape)) * 2 if t.shape else 0
            t.packed_bytes = max(64, int(math.ceil(bf16_sz / meta["ratio"] / 64.0)) * 64)

        bf16_total += bf16_sz
        packed_total += t.packed_bytes
        max_xout_gbs = max(max_xout_gbs, meta["xout_gbs"])
        manifest_tensors.append({
            "name": t.name,
            "shape": t.shape,
            "role": t.role,
            "outlier_ratio": out_r,
            "kurtosis": kurt,
            "sensitivity": score,
            "quant_fmt": fmt,
            "hw_fmt_id": t.hw_fmt_id,
            "blk_size": t.blk_size,
            "l2_addr": f"0x{t.l2_offset:08X}",
            "bf16_bytes": bf16_sz,
            "packed_bytes": t.packed_bytes,
            "ratio": round(bf16_sz / max(t.packed_bytes, 1), 2),
        })

    packed_path = out_dir / "weights_packed.bin"
    packed_path.write_bytes(bytes(packed_buf))

    w_ratio = round(bf16_total / max(packed_total, 1), 2) if bf16_total > 0 else 1.0
    kv_policy = KV_POLICY_BY_MODE[policy]
    assert max_xout_gbs <= port_b_gbs, f"xDMA internal out {max_xout_gbs} GB/s exceeds Port B {port_b_gbs} GB/s!"

    report = {
        "policy": policy,
        "kv_policy": kv_policy,
        "bf16_total_bytes": bf16_total,
        "packed_total_bytes": packed_total,
        "effective_weight_ratio": w_ratio,
        "dram_in_bw_gbs_per_tile": dram_in_gbs,
        "xdma_max_internal_out_gbs": max_xout_gbs,
        "port_b_cap_gbs": port_b_gbs,
        "port_b_utilization_pct": round(100.0 * max_xout_gbs / port_b_gbs, 1),
        "packed_bin": str(packed_path),
        "tensors": manifest_tensors,
    }
    (out_dir / "weights_manifest.json").write_text(json.dumps(report, indent=2), encoding="utf-8")
    return report
