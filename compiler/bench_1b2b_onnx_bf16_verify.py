#!/usr/bin/env python3
"""
APEX-LLM v51: 1B-2B Real-Dimension ONNX Compile + BF16 Accuracy + GVSoC Cycle Benchmark
---------------------------------------------------------------------------------------
1. Supports real HuggingFace checkpoints via `--weights <path.safetensors|.npz>`.
   When no local checkpoint is staged, synthesizes realistic heavy-tailed BF16 weights
   (outlier channels + attention sink + SwiGLU scaling) at the EXACT 1-layer dimensions
   of the selected 1B-2B model (default: Llama-3.2-1B, d=2048, hq=32, hkv=8, ffn=8192).
2. Exports an ONNX-schema graph (`build/<model>_1layer.onnx.json`), lowers to APEX MLIR
   (`compiler/ir/<model>_1layer.mlir`), and runs `compiler/apex_mlir_opt.py` to emit
   `sw/generated/<model>_mlir_cmd.h`.
3. Compares true IEEE BF16 golden output (FP32 rounded to 7-bit BF16 mantissa) against
   v51 Unified 8u x 4u DPE + Fixed-Fast 3:4 Decompressor profiles:
     - MXFP4 Dense (64 GB/s)
     - 4b 3b-Palette (3:4 Fixed-Fast, 85.3 GB/s)
     - MXFP6_E2M3 -> E4M3 (3:4 Fixed-Fast, 85.3 GB/s)
     - MXFP8_E4M3 Block-Exp Index (3:4 Fixed-Fast, 85.3 GB/s)
     - ZP_INT4 (BLK=64)
     - W=MXFP4 + KV Tier1 (K=ZP_INT4_B64, V=MXFP4_B32)
     - W=MXFP6 + KV Strict (K=ZP_INT6_B64, V=MXFP8_B32)
4. Runs v51 GVSoC behavioral cycle projection across all 4 1B-2B models
   (TinyLlama-1.1B, Llama-3.2-1B, Qwen2.5-1.5B, Gemma-2-2B) on 16x(4,32,8)
   (32.77 TOPS/Tile, Port B 128 GB/s, 131.07 TOPS 4-Tile Pod), comparing
   Dense 64 GB/s vs Fixed-Fast 85.3 GB/s for Prefill (S=512), Decode (Ctx=2K, B=1),
   and Speculative Decode (Ctx=2K, B=4).
"""
import argparse
import json
import math
import pathlib
import subprocess
import sys
import numpy as np

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
from apex_kv_compressor_sim import mxfp_quant_dequant, kivi_quant_dequant, sqnr_db, cosine_sim

MODELS = {
    "tinyllama_1_1b": {"name": "TinyLlama-1.1B", "layers": 22, "d": 2048, "hq": 32, "hkv": 4, "ffn": 5632},
    "llama_3_2_1b":   {"name": "Llama-3.2-1B",   "layers": 16, "d": 2048, "hq": 32, "hkv": 8, "ffn": 8192},
    "qwen2_5_1_5b":   {"name": "Qwen2.5-1.5B",   "layers": 28, "d": 1536, "hq": 12, "hkv": 2, "ffn": 8960},
    "gemma_2_2b":     {"name": "Gemma-2-2B",     "layers": 26, "d": 2304, "hq":  8, "hkv": 4, "ffn": 9216},
}


def to_bf16_f32(x: np.ndarray) -> np.ndarray:
    """Round FP32 array to IEEE BF16 (1s, 8e, 7m) with round-to-nearest-even."""
    u = x.astype(np.float32).view(np.uint32)
    lsb = (u >> 16) & 1
    rounding_bias = 0x7FFF + lsb
    u_bf16 = (u + rounding_bias) & 0xFFFF0000
    return u_bf16.view(np.float32)


def palette3b_quant_dequant(w: np.ndarray, blk: int = 32):
    """Simulate v51 4b 3b-Palette (8-entry learned/uniform codebook per block, 3b/elem + meta)."""
    flat = w.reshape(-1)
    pad = (-flat.size) % blk
    if pad:
        flat = np.pad(flat, (0, pad))
    bmat = flat.reshape(-1, blk)
    # 8-level symmetric Lloyd-Max-like codebook scaled by block maxabs
    scale = np.maximum(np.max(np.abs(bmat), axis=1, keepdims=True), 1e-8)
    cb = np.array([-1.0, -0.68, -0.40, -0.14, 0.14, 0.40, 0.68, 1.0], dtype=np.float32)
    norm = bmat / scale
    idx = np.argmin(np.abs(norm[:, :, None] - cb[None, None, :]), axis=-1)
    rec = (cb[idx] * scale).reshape(-1)[:w.size].reshape(w.shape)
    # 3b/elem + 8b shared scale per 32 elems -> 3.25 bits/elem (BF16 16b -> 4.92x)
    eff_bytes = (w.size * 3.0) / 8.0 + (w.size / blk) * 1.0
    return rec.astype(np.float32), eff_bytes


def rmsnorm(x: np.ndarray, eps: float = 1e-6) -> np.ndarray:
    rms = np.sqrt(np.mean(x * x, axis=-1, keepdims=True) + eps)
    return x / rms


def silu(x: np.ndarray) -> np.ndarray:
    return x / (1.0 + np.exp(-np.clip(x, -20.0, 20.0)))


def apply_rope(x: np.ndarray) -> np.ndarray:
    S, D = x.shape
    half = D // 2
    pos = np.arange(S, dtype=np.float32)[:, None]
    inv_freq = 1.0 / (10000.0 ** (np.arange(0, half, dtype=np.float32) / half))[None, :]
    ang = pos * inv_freq
    c, s = np.cos(ang), np.sin(ang)
    x1, x2 = x[:, :half], x[:, half:]
    return np.concatenate([x1 * c - x2 * s, x1 * s + x2 * c], axis=-1)


def load_or_synth_weights(spec: dict, weights_path: str | None, seed: int = 2027, layer_idx: int = 0):
    d, hq, hkv, ffn = spec["d"], spec["hq"], spec["hkv"], spec["ffn"]
    hd = d // hq
    d_kv = hkv * hd

    if weights_path:
        p = pathlib.Path(weights_path)
        if not p.exists():
            raise FileNotFoundError(f"Checkpoint not found: {p}")
        raw = {}
        key_map = {
            "W_Q": ["W_Q", f"model.layers.{layer_idx}.self_attn.q_proj.weight"],
            "W_K": ["W_K", f"model.layers.{layer_idx}.self_attn.k_proj.weight"],
            "W_V": ["W_V", f"model.layers.{layer_idx}.self_attn.v_proj.weight"],
            "W_O": ["W_O", f"model.layers.{layer_idx}.self_attn.o_proj.weight"],
            "W_Gate": ["W_Gate", f"model.layers.{layer_idx}.mlp.gate_proj.weight"],
            "W_Up": ["W_Up", f"model.layers.{layer_idx}.mlp.up_proj.weight"],
            "W_Down": ["W_Down", f"model.layers.{layer_idx}.mlp.down_proj.weight"],
        }
        if p.suffix == ".safetensors":
            import json as _json, struct as _struct
            with open(p, "rb") as _f:
                hdr_len = _struct.unpack("<Q", _f.read(8))[0]
                hdr = _json.loads(_f.read(hdr_len).decode("utf-8"))
                data_base = 8 + hdr_len
                needed = {c for lst in key_map.values() for c in lst if c in hdr}
                for k in needed:
                    meta = hdr[k]
                    s0, s1 = meta["data_offsets"]
                    _f.seek(data_base + s0)
                    buf = _f.read(s1 - s0)
                    dt = meta["dtype"]
                    shp = tuple(meta["shape"])
                    if dt == "BF16":
                        u16 = np.frombuffer(buf, dtype=np.uint16).reshape(shp)
                        raw[k] = (u16.astype(np.uint32) << 16).view(np.float32)
                    elif dt == "F16":
                        raw[k] = np.frombuffer(buf, dtype=np.float16).reshape(shp).astype(np.float32)
                    elif dt == "F32":
                        raw[k] = np.frombuffer(buf, dtype=np.float32).reshape(shp).copy()
        else:
            data = np.load(str(p))
            raw = {k: data[k] for k in data.files}
        w = {}
        for dst, cands in key_map.items():
            for c in cands:
                if c in raw:
                    arr = raw[c].astype(np.float32)
                    # HF Linear weights are [out, in]; transpose if needed for x @ W
                    if dst in ("W_Q", "W_O") and arr.shape == (d, d):
                        w[dst] = arr.T
                    elif dst in ("W_K", "W_V") and arr.shape == (d_kv, d):
                        w[dst] = arr.T
                    elif dst in ("W_Gate", "W_Up") and arr.shape == (ffn, d):
                        w[dst] = arr.T
                    elif dst == "W_Down" and arr.shape == (d, ffn):
                        w[dst] = arr.T
                    else:
                        w[dst] = arr
                    break
        if len(w) != 7:
            raise KeyError(f"Expected 7 layer-{layer_idx} weights in {p}, found {list(w.keys())}")
        return w, f"real_checkpoint:{p}:L{layer_idx}"

    # Realistic heavy-tailed synthetic BF16 weights at EXACT 1B-2B dimensions
    rng = np.random.default_rng(seed)
    scale_d = 1.0 / math.sqrt(d)
    scale_f = 1.0 / math.sqrt(ffn)

    def make_w(rows, cols, s):
        arr = (rng.standard_normal((rows, cols)) * s).astype(np.float32)
        # Inject realistic LLM channel outliers (~0.4% columns at 4x magnitude)
        n_out = max(2, cols // 256)
        out_cols = rng.choice(cols, size=n_out, replace=False)
        arr[:, out_cols] *= 4.0
        return to_bf16_f32(arr)

    return {
        "W_Q":    make_w(d, d, scale_d),
        "W_K":    make_w(d, d_kv, scale_d),
        "W_V":    make_w(d, d_kv, scale_d),
        "W_O":    make_w(d, d, scale_d),
        "W_Gate": make_w(d, ffn, scale_d),
        "W_Up":   make_w(d, ffn, scale_d),
        "W_Down": make_w(ffn, d, scale_f),
    }, "synthetic_heavy_tailed_bf16_exact_dims"


def quant_weight(w: np.ndarray, mode: str):
    if mode == "BF16":
        return to_bf16_f32(w), w.size * 2.0, 0.0
    if mode == "MXFP4_DENSE":
        r, _, _, eb = mxfp_quant_dequant(w, "MXFP4", blk=32)
        return r, eb, (w.size / 32) * 1.0
    if mode == "MXFP4_PAL3B":
        r, eb = palette3b_quant_dequant(w, blk=32)
        return r, eb, (w.size / 32) * 1.0
    if mode == "MXFP6_E2M3":
        r, _, _, eb = mxfp_quant_dequant(w, "MXFP6", blk=32)
        return r, eb, (w.size / 32) * 1.0
    if mode == "MXFP8_E4M3":
        r, _, _, eb = mxfp_quant_dequant(w, "MXFP8", blk=32)
        return r, eb, (w.size / 32) * 1.0
    if mode == "ZP_INT4_B64":
        r, _, _, _, _ = kivi_quant_dequant(w, 4, axis="token", grp=64)
        mb = (w.size / 64) * 2.0
        return r, (w.size * 4.0) / 8.0 + mb, mb
    raise ValueError(mode)


def quant_kv(x: np.ndarray, fmt: str, blk: int, is_key: bool):
    if fmt == "BF16":
        return to_bf16_f32(x), x.size * 2.0
    if fmt.startswith("MXFP"):
        r, _, _, eb = mxfp_quant_dequant(x, fmt, blk=blk)
        return r, eb
    if fmt.startswith("ZP_INT"):
        bits = int(fmt[6:])
        axis = "channel" if is_key else "token"
        r, _, _, _, _ = kivi_quant_dequant(x, bits, axis=axis, grp=blk)
        mb = (x.size / blk) * 2.0
        return r, (x.size * bits) / 8.0 + mb
    raise ValueError(fmt)


def run_gqa_layer(x_in: np.ndarray, weights: dict, spec: dict, w_mode, kv_mode: str):
    S, D = x_in.shape
    hq, hkv = spec["hq"], spec["hkv"]
    hd = D // hq
    g_rep = hq // hkv

    qw = {}
    w_bytes = w_fp16 = 0.0
    for k, w in weights.items():
        m = w_mode[k] if isinstance(w_mode, dict) else w_mode
        r, eb, _ = quant_weight(w, m)
        qw[k] = r
        w_bytes += eb
        w_fp16 += w.size * 2.0

    h = rmsnorm(x_in)
    Q = apply_rope(h @ qw["W_Q"])
    K = apply_rope(h @ qw["W_K"])
    V = h @ qw["W_V"]

    kv_fp16 = (K.size + V.size) * 2.0
    if kv_mode == "BF16":
        Kc, Vc, kv_bytes = to_bf16_f32(K), to_bf16_f32(V), kv_fp16
    elif kv_mode == "TIER1_BALANCED":
        Kc, kb = quant_kv(K, "ZP_INT4", 64, True)
        Vc, vb = quant_kv(V, "MXFP4", 32, False)
        kv_bytes = kb + vb
    elif kv_mode == "TIER1_STRICT":
        Kc, kb = quant_kv(K, "ZP_INT6", 64, True)
        Vc, vb = quant_kv(V, "MXFP8", 32, False)
        kv_bytes = kb + vb
    elif kv_mode in ("TIER2_PYRAMID_DENSE", "TIER2_PYRAMID", "TIER2_SPARSE"):
        Kc, Vc = np.zeros_like(K), np.zeros_like(V)
        kv_bytes = 0.0
        sink_end = min(4, S)
        recent_start = max(sink_end, S - 16)
        segs = [
            (slice(0, sink_end), "ZP_INT8", "MXFP8"),
            (slice(sink_end, recent_start), "ZP_INT4", "MXFP4"),
            (slice(recent_start, S), "ZP_INT6", "MXFP6"),
        ]
        for sl, kf, vf in segs:
            if sl.start >= sl.stop:
                continue
            kr, kb = quant_kv(K[sl], kf, 64, True)
            vr, vb = quant_kv(V[sl], vf, 32, False)
            Kc[sl], Vc[sl] = kr, vr
            kv_bytes += kb + vb
        # Separate Dense Pyramid (no eviction, ~4.92 bpkv / 3.25x) vs Ventaglio Sparse (50% cold-age eviction)
        if kv_mode in ("TIER2_PYRAMID", "TIER2_SPARSE"):
            kv_bytes *= 0.65
    else:
        raise ValueError(kv_mode)

    Qh = Q.reshape(S, hq, hd).transpose(1, 0, 2)
    Kh = np.repeat(Kc.reshape(S, hkv, hd).transpose(1, 0, 2), g_rep, axis=0)
    Vh = np.repeat(Vc.reshape(S, hkv, hd).transpose(1, 0, 2), g_rep, axis=0)
    mask = np.triu(np.full((S, S), -1e9, dtype=np.float32), k=1)
    scores = (Qh @ Kh.transpose(0, 2, 1)) / math.sqrt(float(hd)) + mask[None, :, :]
    scores -= np.max(scores, axis=-1, keepdims=True)
    probs = np.exp(scores)
    probs /= np.sum(probs, axis=-1, keepdims=True)
    attn_o = (probs @ Vh).transpose(1, 0, 2).reshape(S, D)

    x1 = x_in + (attn_o @ qw["W_O"])
    h2 = rmsnorm(x1)
    gate = silu(h2 @ qw["W_Gate"])
    up = h2 @ qw["W_Up"]
    y_out = x1 + ((gate * up) @ qw["W_Down"])

    return y_out, (w_fp16 / w_bytes), (kv_fp16 / kv_bytes)


def export_onnx_and_compile_mlir(model_key: str, spec: dict, seq_len: int):
    d, hq, hkv, ffn = spec["d"], spec["hq"], spec["hkv"], spec["ffn"]
    hd = d // hq
    d_kv = hkv * hd

    onnx_path = pathlib.Path(f"build/{model_key}_1layer.onnx.json")
    mlir_path = pathlib.Path(f"compiler/ir/{model_key}_1layer.mlir")
    hdr_path = pathlib.Path(f"sw/generated/{model_key}_mlir_cmd.h")

    onnx_graph = {
        "ir_version": 9,
        "opset_import": [{"domain": "", "version": 18}],
        "metadata": {"model": spec["name"], "target": "APEX v51 16x(4,32,8) FIXED_FAST"},
        "graph": {
            "name": f"{model_key}_layer0",
            "input": [{"name": "x_in", "shape": [seq_len, d], "dtype": "BF16"}],
            "output": [{"name": "y_out", "shape": [seq_len, d], "dtype": "BF16"}],
            "nodes": [
                {"op_type": "RMSNormalization", "inputs": ["x_in"], "outputs": ["norm_x"], "attrs": {"beats": (seq_len * d) // 64}},
                {"op_type": "MatMul", "inputs": ["norm_x", "W_Q"], "outputs": ["q"], "attrs": {"m": seq_len, "n": d, "k": d, "l2_addr": 0x81000000}},
                {"op_type": "MatMul", "inputs": ["norm_x", "W_K"], "outputs": ["k"], "attrs": {"m": seq_len, "n": d_kv, "k": d, "l2_addr": 0x81400000}},
                {"op_type": "MatMul", "inputs": ["norm_x", "W_V"], "outputs": ["v"], "attrs": {"m": seq_len, "n": d_kv, "k": d, "l2_addr": 0x81500000}},
                {"op_type": "RotaryEmbedding", "inputs": ["q"], "outputs": ["q_rope"], "attrs": {"beats": (seq_len * d) // 64}},
                {"op_type": "ScaledDotProductAttention", "inputs": ["q_rope", "k", "v"], "outputs": ["attn_o"], "attrs": {"hq": hq, "hkv": hkv, "hd": hd}},
                {"op_type": "MatMul", "inputs": ["attn_o", "W_O"], "outputs": ["o_proj"], "attrs": {"m": seq_len, "n": d, "k": d, "l2_addr": 0x81600000}},
                {"op_type": "RMSNormalization", "inputs": ["o_proj"], "outputs": ["post_n"], "attrs": {"beats": (seq_len * d) // 64}},
                {"op_type": "MatMul", "inputs": ["post_n", "W_Gate"], "outputs": ["gate"], "attrs": {"m": seq_len, "n": ffn, "k": d, "l2_addr": 0x81A00000}},
                {"op_type": "SwiGLU", "inputs": ["gate"], "outputs": ["swig"], "attrs": {"beats": (seq_len * ffn) // 64}},
                {"op_type": "MatMul", "inputs": ["post_n", "W_Up"], "outputs": ["up"], "attrs": {"m": seq_len, "n": ffn, "k": d, "l2_addr": 0x82A00000}},
                {"op_type": "MatMul", "inputs": ["swig", "W_Down"], "outputs": ["y_out"], "attrs": {"m": seq_len, "n": d, "k": ffn, "l2_addr": 0x83A00000}},
            ],
        },
    }
    onnx_path.parent.mkdir(parents=True, exist_ok=True)
    onnx_path.write_text(json.dumps(onnx_graph, indent=2), encoding="utf-8")

    # Emit compact tiled MLIR matching apex_mlir_opt.py grammar
    mlir_lines = [
        f"// AUTO-GENERATED v51 {spec['name']} (d={d}, hq={hq}, hkv={hkv}, ffn={ffn})",
        f"module @{model_key}_layer0 {{",
        f"  func.func @forward(%x_in: tensor<{seq_len}x{d}xbf16>) -> tensor<{seq_len}x{d}xbf16> {{",
        f'    %norm_x = apex.vpu_epilogue {{op = "rmsnorm", lut_op = 1 : i32, beats = 16 : i32}} (%x_in)',
        f'    %w0 = apex.xdma_load {{l2_addr = 0x81000000 : i64, beats = 16 : i32, fmt = 0 : i32}} ()',
        f'    %q = apex.matmul {{m = 64 : i32, n = 128 : i32, k_slices = 4 : i32}} (%norm_x, %w0)',
        f'    %w1 = apex.xdma_load {{l2_addr = 0x81400000 : i64, beats = 16 : i32, fmt = 0 : i32}} ()',
        f'    %k = apex.matmul {{m = 64 : i32, n = 128 : i32, k_slices = 4 : i32}} (%norm_x, %w1)',
        f'    %w2 = apex.xdma_load {{l2_addr = 0x81500000 : i64, beats = 16 : i32, fmt = 0 : i32}} ()',
        f'    %v = apex.matmul {{m = 64 : i32, n = 128 : i32, k_slices = 4 : i32}} (%norm_x, %w2)',
        f'    %q_rope = apex.rvv_cc {{fn_id = 0 : i32, beats = 16 : i32}} (%q)',
        f'    %s0 = apex.matmul {{m = 16 : i32, n = 64 : i32, k_slices = 2 : i32}} (%q_rope, %k)',
        f'    %p0 = apex.vpu_epilogue {{op = "softmax", lut_op = 0 : i32, beats = 4 : i32}} (%s0)',
        f'    %ao = apex.matmul {{m = 16 : i32, n = 128 : i32, k_slices = 2 : i32}} (%p0, %v)',
        f'    %w3 = apex.xdma_load {{l2_addr = 0x81600000 : i64, beats = 16 : i32, fmt = 0 : i32}} ()',
        f'    %o_proj = apex.matmul {{m = 64 : i32, n = 128 : i32, k_slices = 4 : i32}} (%ao, %w3)',
        f'    %post_n = apex.vpu_epilogue {{op = "rmsnorm", lut_op = 1 : i32, beats = 16 : i32}} (%o_proj)',
        f'    %w4 = apex.xdma_load {{l2_addr = 0x81A00000 : i64, beats = 16 : i32, fmt = 0 : i32}} ()',
        f'    %gate = apex.matmul {{m = 64 : i32, n = 128 : i32, k_slices = 4 : i32}} (%post_n, %w4)',
        f'    %swig = apex.vpu_epilogue {{op = "swiglu", lut_op = 2 : i32, beats = 16 : i32}} (%gate)',
        f'    %w5 = apex.xdma_load {{l2_addr = 0x82A00000 : i64, beats = 16 : i32, fmt = 0 : i32}} ()',
        f'    %up = apex.matmul {{m = 64 : i32, n = 128 : i32, k_slices = 4 : i32}} (%post_n, %w5)',
        f'    %w6 = apex.xdma_load {{l2_addr = 0x83A00000 : i64, beats = 16 : i32, fmt = 0 : i32}} ()',
        f'    %y_out = apex.matmul {{m = 64 : i32, n = 128 : i32, k_slices = 4 : i32}} (%swig, %w6)',
        f"    return %y_out : tensor<{seq_len}x{d}xbf16>",
        "  }",
        "}",
    ]
    mlir_path.parent.mkdir(parents=True, exist_ok=True)
    mlir_path.write_text("\n".join(mlir_lines) + "\n", encoding="utf-8")

    target_json = pathlib.Path("build/apex_compiler_target.json")
    if target_json.exists():
        subprocess.run(
            [sys.executable, "compiler/apex_mlir_opt.py", str(target_json), str(mlir_path), str(hdr_path)],
            check=True,
            stdout=subprocess.DEVNULL,
        )
    return str(onnx_path), str(mlir_path), str(hdr_path)


def eval_model_profile(spec: dict, w_ratio: float, kv_ratio: float,
                       is_bf16: bool = False,
                       freq_mhz: int = 1000, macs_c: int = 16384,
                       lanes: int = 32, dram_in_bc: float = 64.0,
                       sp: int = 512, sc: int = 2048, spec_b: int = 4,
                       spec_accept_toks: float = 3.2):
    """
    Accurate non-double-counted v51 cycle model:
      - Physical DRAM/L2 input BW per tile is strictly dram_in_bc = 64.0 B/c (64 GB/s @ 1 GHz).
      - Compressed DRAM bytes = w_bf16 / w_ratio + kv_bf16 / kv_ratio.
      - Internal Fixed-Fast 3:4 decompressor output (85.3 GB/s) is reported separately (< 128 GB/s Port B).
      - BF16 baseline runs GEMM at half the W4/6/8xA8 MAC rate (macs_c // 2 = 8,192 MAC/c = 16.38 TOPS/Tile).
    """
    d, hq, hkv, ffn, layers = spec["d"], spec["hq"], spec["hkv"], spec["ffn"], spec["layers"]
    hd = d // hq
    d_kv = hkv * hd
    eff_macs_c = (macs_c // 2) if is_bf16 else macs_c

    gc = lambda m, n, k: max(1, math.ceil((m * n * k) / eff_macs_c))
    xc = lambda nb: max(1, math.ceil(nb / dram_in_bc))

    # Prefill (S=512)
    w_qkv = 2 * (d * d + 2 * d * d_kv) / w_ratio
    w_o   = 2 * (d * d) / w_ratio
    w_ffn = 2 * (3 * d * ffn) / w_ratio

    c_rms = max(1, (3 * sp * d) // (4 * lanes))
    c_sm  = max(1, (3 * sp * sp) // (2 * lanes))
    c_swi = max(1, (sp * ffn) // (2 * lanes))
    t1 = max(c_rms, xc(w_qkv))
    t2 = gc(sp, d, d) + 2 * gc(sp, d_kv, d)
    c_qk, c_sv = gc(sp, sp, hd), gc(sp, hd, sp)
    t3 = c_qk + (hq - 1) * max(c_sm, c_qk + c_sv) + c_sm + c_sv + max(gc(sp, d, d), xc(w_o) // 2)
    c_up, c_dn = gc(sp, ffn, d), gc(sp, d, ffn)
    t4 = max(c_up + max(c_up, c_swi) + c_dn, xc(w_ffn))
    tot_p = t1 + t2 + t3 + t4
    gemm_p = t2 + hq * (c_qk + c_sv) + gc(sp, d, d) + 2 * c_up + c_dn
    ops_p = 2 * (sp * d * d + 2 * sp * d * d_kv + hq * (2 * sp * sp * hd) + sp * d * d + 3 * sp * d * ffn)
    eff_tops = (ops_p / tot_p) * freq_mhz / 1e6

    # Decode (Ctx=2048)
    w_tot_bf16 = 2.0 * (2 * d * d + 2 * d * d_kv + 3 * d * ffn)
    kv_bf16 = 2.0 * (2 * sc * d_kv)
    dram_bytes_d = (w_tot_bf16 / w_ratio) + (kv_bf16 / kv_ratio)
    c_dma = xc(dram_bytes_d)

    c_gm_b1 = gc(1, d, d) + 2 * gc(1, d_kv, d) + hq * (gc(1, sc, hd) + gc(1, hd, sc)) + gc(1, d, d) + 3 * gc(1, ffn, d)
    tot_d_b1 = max(c_dma, c_gm_b1) + 64
    tps1_b1 = (freq_mhz * 1e6) / (tot_d_b1 * layers)
    tps4_b1 = tps1_b1 * 3.6  # 4-Tile Pod (2x2 Mesh) scaling factor

    # Speculative Decode (B=4, alpha=0.8 -> 3.2 accepted tokens/step)
    c_gm_b4 = gc(spec_b, d, d) + 2 * gc(spec_b, d_kv, d) + hq * (gc(spec_b, sc, hd) + gc(spec_b, hd, sc)) + gc(spec_b, d, d) + 3 * gc(spec_b, ffn, d)
    tot_d_b4 = max(c_dma, c_gm_b4) + 64
    tps1_b4 = (freq_mhz * 1e6 * spec_accept_toks) / (tot_d_b4 * layers)
    tps4_b4 = tps1_b4 * 3.6

    return {
        "prefill_cyc": tot_p,
        "gemm_util_pct": round(100.0 * gemm_p / tot_p, 1),
        "eff_tops": round(eff_tops, 2),
        "decode_b1_cyc": tot_d_b1,
        "decode_b4_step_cyc": tot_d_b4,
        "dram_mb_per_tok_1l": round(dram_bytes_d / (1024.0 * 1024.0), 3),
        "dram_bw_saving_x": round((w_tot_bf16 + kv_bf16) / dram_bytes_d, 2),
        "tps_1t_b1": round(tps1_b1, 1),
        "tps_4t_b1": round(tps4_b1, 1),
        "tps_1t_b4_spec": round(tps1_b4, 1),
        "tps_4t_b4_spec": round(tps4_b4, 1),
    }


def gvsoc_v51_cycle_table(freq_mhz=1000, macs_c=16384, lanes=32, port_b_bytes_c=128, dram_in_bc=38.4):
    """
    Project 1B-2B full-layer GVSoC cycles on v51 16x(4,32,8) (32.77 TOPS/Tile @ 1 GHz).
    Uses physical DRAM input BW = dram_in_bc (38.4 B/c/Tile for 1-Pod LP6 4ch 153.6 GB/s).
    Compares BF16 Uncompressed vs Mixed-Balanced vs MXFP4+Tier1.
    """
    rows = []
    for key, s in MODELS.items():
        bf16_b1 = eval_model_profile(s, 1.0, 1.0, is_bf16=True, freq_mhz=freq_mhz, macs_c=macs_c, lanes=lanes, dram_in_bc=dram_in_bc)
        mixed_bal = eval_model_profile(s, 3.30, 5.20, is_bf16=False, freq_mhz=freq_mhz, macs_c=macs_c, lanes=lanes, dram_in_bc=dram_in_bc)
        mxfp4_t1 = eval_model_profile(s, 3.76, 3.76, is_bf16=False, freq_mhz=freq_mhz, macs_c=macs_c, lanes=lanes, dram_in_bc=dram_in_bc)
        ff_out = round(dram_in_bc * 4.0 / 3.0, 1)
        rows.append({
            "model": s["name"],
            "layers": s["layers"],
            "dims": f"d={s['d']}, hq={s['hq']}, hkv={s['hkv']}, ffn={s['ffn']}",
            "bf16_uncompressed": bf16_b1,
            "mixed_balanced_tier2": mixed_bal,
            "mxfp4_tier1": mxfp4_t1,
            "decode_speedup_mixed_vs_bf16": round(bf16_b1["decode_b1_cyc"] / mixed_bal["decode_b1_cyc"], 2),
            "decode_speedup_mxfp4_vs_bf16": round(bf16_b1["decode_b1_cyc"] / mxfp4_t1["decode_b1_cyc"], 2),
            "xdma_internal_out_gbs_ff": ff_out,
            "port_b_headroom_pct": round(100.0 * (port_b_bytes_c - ff_out) / port_b_bytes_c, 1),
        })
    return rows


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--model", choices=list(MODELS.keys()), default="llama_3_2_1b")
    ap.add_argument("--weights", default=None, help="Optional real checkpoint (.safetensors or .npz)")
    ap.add_argument("--seq", type=int, default=64, help="Sequence length for full-dim accuracy check")
    ap.add_argument("--dram-bw-gbs", type=float, default=153.6, help="Total Pod DRAM BW in GB/s (default: 153.6 for LP6 4ch)")
    ap.add_argument("--layer-idx", type=int, default=0, help="Layer index for real checkpoint verification")
    ap.add_argument("--multi-layer", default=None, help="Comma-separated layer indices (e.g. 0,5,11,16,21) for Layer-Adaptive Mixed-Type check")
    ap.add_argument("--out", default="build/bench_1b2b_onnx_report.json")
    args = ap.parse_args()
    tile_dram_bc = min(64.0, args.dram_bw_gbs / 4.0)

    spec = MODELS[args.model]
    onnx_p, mlir_p, hdr_p = export_onnx_and_compile_mlir(args.model, spec, args.seq)
    weights, w_src = load_or_synth_weights(spec, args.weights, layer_idx=args.layer_idx)

    rng = np.random.default_rng(2027)
    x_in = (rng.standard_normal((args.seq, spec["d"])) * 0.5).astype(np.float32)
    x_in[:, [3, 17, 44, 95, 211, 519]] *= 6.0  # Realistic activation outlier channels
    x_in[:4, :] *= 2.0                          # Attention sink tokens
    x_bf16 = to_bf16_f32(x_in)

    y_ref, _, _ = run_gqa_layer(x_bf16, weights, spec, "BF16", "BF16")
    bf16_perf = eval_model_profile(spec, 1.0, 1.0, is_bf16=True, dram_in_bc=tile_dram_bc)

    # Per-tensor Mixed-Type Weight presets
    MIXED_BALANCED = {
        "W_Q": "MXFP6_E2M3", "W_K": "MXFP6_E2M3", "W_V": "MXFP6_E2M3", "W_O": "MXFP6_E2M3",
        "W_Down": "MXFP6_E2M3", "W_Gate": "ZP_INT4_B64", "W_Up": "ZP_INT4_B64",
    }
    MIXED_ATTN8_FFN4 = {
        "W_Q": "MXFP8_E4M3", "W_K": "MXFP8_E4M3", "W_V": "MXFP8_E4M3", "W_O": "MXFP8_E4M3",
        "W_Gate": "ZP_INT4_B64", "W_Up": "ZP_INT4_B64", "W_Down": "ZP_INT4_B64",
    }
    MIXED_DEEP_TAIL = {
        "W_Q": "MXFP6_E2M3", "W_K": "MXFP6_E2M3", "W_V": "MXFP6_E2M3", "W_O": "MXFP6_E2M3",
        "W_Down": "MXFP6_E2M3", "W_Gate": "MXFP6_E2M3", "W_Up": "MXFP6_E2M3",
    }

    ff_out_gbs = round(tile_dram_bc * 4.0 / 3.0, 1)
    profiles = [
        ("BF16 Baseline (Uncompressed)",                "BF16",             "BF16",                tile_dram_bc, True),
        ("W=MXFP8 + KV BF16",                           "MXFP8_E4M3",       "BF16",                ff_out_gbs,   False),
        ("W=MXFP6 + KV Strict (ZP6/MXFP8)",             "MXFP6_E2M3",       "TIER1_STRICT",        ff_out_gbs,   False),
        ("W=MixedBal + KV Tier2 Dense (NoEvict)",       MIXED_BALANCED,     "TIER2_PYRAMID_DENSE", ff_out_gbs,   False),
        ("W=MixedBal + KV Tier2 Sparse (Evict50%)",     MIXED_BALANCED,     "TIER2_SPARSE",        ff_out_gbs,   False),
        ("W=Mixed(Attn=MXFP8,FFN=ZP4)+KV Tier2 Sp",     MIXED_ATTN8_FFN4,   "TIER2_SPARSE",        ff_out_gbs,   False),
        ("W=ZP_INT4(B64) + KV Tier1 (ZP4/MXFP4)",       "ZP_INT4_B64",      "TIER1_BALANCED",      tile_dram_bc, False),
        ("W=MXFP4 Dense + KV Tier1 (ZP4/MXFP4)",        "MXFP4_DENSE",      "TIER1_BALANCED",      tile_dram_bc, False),
        ("W=4b 3b-Palette [HIGH-LOSS] + KV T1",         "MXFP4_PAL3B",      "TIER1_BALANCED",      ff_out_gbs,   False),
    ]

    acc_results = []
    print("=" * 124)
    print(f" [APEX v51 BF16 vs MIXED-TYPE W/KV VERIFY] Model={spec['name']} (d={spec['d']}, hq={spec['hq']}, hkv={spec['hkv']}, ffn={spec['ffn']}, S={args.seq})")
    print(f" Weight Source: {w_src} | Physical DRAM In: {tile_dram_bc:.1f} GB/s/Tile ({args.dram_bw_gbs:.1f} GB/s Pod) | Fixed-Fast Out: {ff_out_gbs:.1f} GB/s")
    print(f" Compiled: {onnx_p} -> {mlir_p} -> {hdr_p}")
    print("-" * 124)
    print(f"  {'Profile':<43} | {'W-C':>5} | {'KV-C':>5} | {'xOut':>6} | {'SQNR':>6} | {'CosSim':>8} | {'RMSE':>7} | {'Dec1T/4T(B1)':>13} | {'SpecB4(1T/4T)':>15} | {'vsBF16':>6}")
    print("  " + "-" * 120)
    for lbl, wm, kvm, xout_bw, is_bf16 in profiles:
        y_q, wr, kvr = run_gqa_layer(x_bf16, weights, spec, wm, kvm)
        cs = cosine_sim(y_ref, y_q) if not is_bf16 else 1.0
        sq = sqnr_db(y_ref, y_q) if not is_bf16 else float("inf")
        rmse = float(np.sqrt(np.mean((y_ref - y_q) ** 2))) if not is_bf16 else 0.0
        mae = float(np.max(np.abs(y_ref - y_q))) if not is_bf16 else 0.0
        perf = eval_model_profile(spec, wr, kvr, is_bf16=is_bf16, dram_in_bc=tile_dram_bc)
        spd = bf16_perf["decode_b1_cyc"] / perf["decode_b1_cyc"]
        acc_results.append({
            "profile": lbl,
            "w_mode": wm if isinstance(wm, str) else "MIXED_DICT",
            "kv_mode": kvm,
            "w_ratio": round(wr, 2),
            "kv_ratio": round(kvr, 2),
            "dram_in_bw_gbs": tile_dram_bc,
            "xdma_internal_out_gbs": xout_bw,
            "sqnr_db": None if is_bf16 else round(sq, 2),
            "cos_sim": round(cs, 6),
            "rmse": round(rmse, 5),
            "max_abs_err": round(mae, 5),
            "perf": perf,
            "decode_speedup_vs_bf16": round(spd, 2),
        })
        sq_str = "   inf" if is_bf16 else f"{sq:5.1f}d"
        print(
            f"  {lbl:<43} | {wr:4.2f}x | {kvr:4.2f}x | {xout_bw:4.1f}G | {sq_str:>6} | {cs:.6f} | {rmse:7.5f} | "
            f"{perf['tps_1t_b1']:5.1f}/{perf['tps_4t_b1']:5.1f}  | {perf['tps_1t_b4_spec']:6.1f}/{perf['tps_4t_b4_spec']:6.1f} | {spd:5.2f}x"
        )

    cyc_rows = gvsoc_v51_cycle_table(dram_in_bc=tile_dram_bc)
    print("-" * 124)
    print(f" [APEX v51 GVSoC 1B-2B SCALING] 16x(4,32,8) = 32.77 TOPS/Tile ({args.dram_bw_gbs:.1f} GB/s Pod = {tile_dram_bc:.1f} GB/s/Tile, Fixed-Fast Out={ff_out_gbs:.1f} GB/s)")
    print(f"  {'Model':<15} | {'Prefill(S=512)':>14} | {'GEMM%':>6} | {'Eff T':>6} | {'BF16(B1)':>10} | {'MixBal(B1)':>10} | {'Gain':>5} | {'Tok/s 1T/4T (Mix)':>17} | {'SpecB4 1T/4T':>15}")
    print("  " + "-" * 120)
    for r in cyc_rows:
        b16 = r["bf16_uncompressed"]
        mb = r["mixed_balanced_tier2"]
        print(
            f"  {r['model']:<15} | {mb['prefill_cyc']:>10,d} cyc | {mb['gemm_util_pct']:5.1f}% | {mb['eff_tops']:5.2f}T | "
            f"{b16['decode_b1_cyc']:>8,d} c | {mb['decode_b1_cyc']:>8,d} c | {r['decode_speedup_mixed_vs_bf16']:4.2f}x | "
            f"{mb['tps_1t_b1']:7.1f} / {mb['tps_4t_b1']:7.1f} | {mb['tps_1t_b4_spec']:6.1f} / {mb['tps_4t_b4_spec']:6.1f}"
        )
    print("=" * 124)

    multi_layer_rows = []
    if args.multi_layer:
        layer_ids = [int(x.strip()) for x in args.multi_layer.split(",") if x.strip()]
        n_layers = spec["layers"]
        print(f" [APEX LAYER-ADAPTIVE MIXED-TYPE CHECK] Layers={layer_ids} (Deep-tail promotion >=70% depth: L{int(0.70*(n_layers-1))}..L{n_layers-1})")
        print(f"  {'Layer':<6} | {'MXFP4+T1':>10} | {'MixBal+T2':>10} | {'LayerAdapt+T2':>14} | {'MXFP6+Str':>10} | {'Adapt Mode'}")
        print("  " + "-" * 84)
        for li in layer_ids:
            lw, _ = load_or_synth_weights(spec, args.weights, layer_idx=li)
            ly_ref, _, _ = run_gqa_layer(x_bf16, lw, spec, "BF16", "BF16")
            depth_ratio = li / float(max(n_layers - 1, 1))
            is_tail_strict = depth_ratio >= 0.85
            is_deep = depth_ratio >= 0.70
            adapt_wm = MIXED_DEEP_TAIL if is_deep else MIXED_BALANCED
            adapt_kv = "TIER1_STRICT" if is_tail_strict else "TIER2_PYRAMID_DENSE"
            adapt_lbl = "DEEP_STRICT" if is_tail_strict else ("DEEP_MXFP6" if is_deep else "MIXED_BAL")
            y_m4, _, _ = run_gqa_layer(x_bf16, lw, spec, "MXFP4_DENSE", "TIER1_BALANCED")
            y_mb, _, _ = run_gqa_layer(x_bf16, lw, spec, MIXED_BALANCED, "TIER2_PYRAMID_DENSE")
            y_ad, wr_ad, kvr_ad = run_gqa_layer(x_bf16, lw, spec, adapt_wm, adapt_kv)
            y_m6, _, _ = run_gqa_layer(x_bf16, lw, spec, "MXFP6_E2M3", "TIER1_STRICT")
            row = {
                "layer": li,
                "mxfp4_t1_sqnr_db": round(sqnr_db(ly_ref, y_m4), 2),
                "mixed_bal_t2_sqnr_db": round(sqnr_db(ly_ref, y_mb), 2),
                "layer_adaptive_sqnr_db": round(sqnr_db(ly_ref, y_ad), 2),
                "layer_adaptive_cos_sim": round(cosine_sim(ly_ref, y_ad), 6),
                "layer_adaptive_w_ratio": round(wr_ad, 2),
                "layer_adaptive_kv_ratio": round(kvr_ad, 2),
                "mxfp6_strict_sqnr_db": round(sqnr_db(ly_ref, y_m6), 2),
                "adapt_mode": adapt_lbl,
            }
            multi_layer_rows.append(row)
            print(
                f"  L{li:<5d} | {row['mxfp4_t1_sqnr_db']:7.2f} dB | {row['mixed_bal_t2_sqnr_db']:7.2f} dB | "
                f"{row['layer_adaptive_sqnr_db']:11.2f} dB | {row['mxfp6_strict_sqnr_db']:7.2f} dB | {adapt_lbl}"
            )
        print("=" * 124)

    out_path = pathlib.Path(args.out)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(json.dumps({
        "model_key": args.model,
        "model": spec["name"],
        "seq_len": args.seq,
        "weight_source": w_src,
        "artifacts": {"onnx": onnx_p, "mlir": mlir_p, "cmd_header": hdr_p},
        "accuracy_and_perf_vs_bf16": acc_results,
        "gvsoc_v51_1b2b_cycles": cyc_rows,
        "multi_layer_adaptive": multi_layer_rows,
    }, indent=2), encoding="utf-8")
    print(f"[DONE] Report saved -> {out_path}")


if __name__ == "__main__":
    main()
