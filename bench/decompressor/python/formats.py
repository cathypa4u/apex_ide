"""Unified Quantizer / Dequantizer for 11 LLM Weight Formats (block_size=32)."""
import numpy as np

FORMAT_LIST = [
    "MXFP4_E2M1", "MXFP6_E3M2", "MXFP6_E2M3", "MXFP8_E4M3", "MXFP8_E5M2",
    "MXFP8_E2M5", "BLK_ZP_INT4", "BLK_ZP_INT8", "FP10_E5M4", "FP16_E5M10", "BF16_E8M7", "BLK_ZP_INT6",
]
FMT_TO_ID = {name: idx for idx, name in enumerate(FORMAT_LIST)}

FORMAT_SPECS = {
    "MXFP4_E2M1":  {"id": 0,  "kind": "mxfp",   "elem_bits": 4,  "exp_bits": 2, "mant_bits": 1,  "bias": 1,   "max_exp": 2,   "meta_bits_per_blk": 8},
    "MXFP6_E3M2":  {"id": 1,  "kind": "mxfp",   "elem_bits": 6,  "exp_bits": 3, "mant_bits": 2,  "bias": 3,   "max_exp": 4,   "meta_bits_per_blk": 8},
    "MXFP6_E2M3":  {"id": 2,  "kind": "mxfp",   "elem_bits": 6,  "exp_bits": 2, "mant_bits": 3,  "bias": 1,   "max_exp": 2,   "meta_bits_per_blk": 8},
    "MXFP8_E4M3":  {"id": 3,  "kind": "mxfp",   "elem_bits": 8,  "exp_bits": 4, "mant_bits": 3,  "bias": 7,   "max_exp": 8,   "meta_bits_per_blk": 8},
    "MXFP8_E5M2":  {"id": 4,  "kind": "mxfp",   "elem_bits": 8,  "exp_bits": 5, "mant_bits": 2,  "bias": 15,  "max_exp": 15,  "meta_bits_per_blk": 8},
    "MXFP8_E2M5":  {"id": 5,  "kind": "mxfp",   "elem_bits": 8,  "exp_bits": 2, "mant_bits": 5,  "bias": 1,   "max_exp": 2,   "meta_bits_per_blk": 8},
    "BLK_ZP_INT4": {"id": 6,  "kind": "zp_int", "elem_bits": 4,  "exp_bits": 0, "mant_bits": 0,  "bias": 0,   "max_exp": 0,   "meta_bits_per_blk": 20},
    "BLK_ZP_INT8": {"id": 7,  "kind": "zp_int", "elem_bits": 8,  "exp_bits": 4, "mant_bits": 3,  "bias": 0,   "max_exp": 0,   "meta_bits_per_blk": 24},
    "FP10_E5M4":   {"id": 8,  "kind": "fp",     "elem_bits": 10, "exp_bits": 5, "mant_bits": 4,  "bias": 15,  "max_exp": 15,  "meta_bits_per_blk": 0},
    "FP16_E5M10":  {"id": 9,  "kind": "fp",     "elem_bits": 16, "exp_bits": 5, "mant_bits": 10, "bias": 15,  "max_exp": 15,  "meta_bits_per_blk": 0},
    "BF16_E8M7":   {"id": 10, "kind": "fp",     "elem_bits": 16, "exp_bits": 8, "mant_bits": 7,  "bias": 127, "max_exp": 127, "meta_bits_per_blk": 0},
    "BLK_ZP_INT6": {"id": 11, "kind": "zp_int", "elem_bits": 6,  "exp_bits": 0, "mant_bits": 0,  "bias": 0,   "max_exp": 0,   "meta_bits_per_blk": 22},
}


def raw_bpw_of(fmt: str, block_size: int = 32) -> float:
    s = FORMAT_SPECS[fmt]
    return s["elem_bits"] + s["meta_bits_per_blk"] / float(block_size)


def _build_mxfp_table(fmt: str):
    spec = FORMAT_SPECS[fmt]
    eb, mb, bias = spec["exp_bits"], spec["mant_bits"], spec["bias"]
    n_codes = 1 << spec["elem_bits"]
    exp_mask, mant_mask = (1 << eb) - 1, (1 << mb) - 1
    vals = np.zeros(n_codes, dtype=np.float32)
    valid = np.ones(n_codes, dtype=bool)
    for code in range(n_codes):
        sign = (code >> (eb + mb)) & 1
        exp = (code >> mb) & exp_mask
        mant = code & mant_mask
        if exp == 0 and mant == 0 and sign == 1:
            valid[code] = False; continue
        if fmt == "MXFP8_E4M3" and exp == exp_mask and mant == mant_mask:
            valid[code] = False; vals[code] = np.nan; continue
        if fmt == "MXFP8_E5M2" and exp == exp_mask:
            valid[code] = False; vals[code] = np.nan; continue
        val = (mant / (1 << mb)) * (2.0 ** (1 - bias)) if exp == 0 else (1.0 + mant / (1 << mb)) * (2.0 ** (exp - bias))
        vals[code] = -val if sign else val
    return vals, np.where(valid)[0].astype(np.uint16)


_MXFP_CACHE = {k: _build_mxfp_table(k) for k, v in FORMAT_SPECS.items() if v["kind"] == "mxfp"}


def quantize_format(weights: np.ndarray, fmt: str, block_size: int = 32):
    spec = FORMAT_SPECS[fmt]
    w = weights.astype(np.float32).reshape(-1)
    pad = (-len(w)) % block_size
    if pad:
        w = np.pad(w, (0, pad), mode="constant")
    blocks = w.reshape(-1, block_size)

    if spec["kind"] == "mxfp":
        vals_table, valid_codes = _MXFP_CACHE[fmt]
        valid_vals = vals_table[valid_codes]
        max_abs = np.max(np.abs(blocks), axis=1)
        with np.errstate(divide="ignore"):
            exp_unbiased = np.floor(np.log2(np.maximum(max_abs, 2.0**-126))) - spec["max_exp"]
        exp_biased = np.clip(exp_unbiased + 127, 0, 254).astype(np.uint8)
        exp_biased = np.where(max_abs == 0.0, np.uint8(127), exp_biased)
        scales = np.ldexp(np.ones_like(exp_biased, dtype=np.float32), exp_biased.astype(np.int32) - 127)
        scaled = blocks / scales[:, None]
        order = np.argsort(valid_vals)
        sorted_vals, sorted_codes = valid_vals[order], valid_codes[order]
        idx = np.searchsorted(sorted_vals, scaled)
        idx_hi = np.clip(idx, 0, len(sorted_vals) - 1)
        idx_lo = np.clip(idx - 1, 0, len(sorted_vals) - 1)
        best = np.where(np.abs(scaled - sorted_vals[idx_lo]) <= np.abs(scaled - sorted_vals[idx_hi]), idx_lo, idx_hi)
        return sorted_codes[best].astype(np.uint16), {"e8m0": exp_biased}

    elif spec["kind"] == "zp_int":
        qmax = (1 << spec["elem_bits"]) - 1
        w_min = np.minimum(np.min(blocks, axis=1), 0.0)
        w_max = np.maximum(np.max(blocks, axis=1), 0.0)
        scale_f16 = (np.maximum(w_max - w_min, 1e-8) / qmax).astype(np.float16)
        scale_f32 = np.maximum(scale_f16.astype(np.float32), 1e-7)
        zp = np.clip(np.round(-w_min / scale_f32), 0, qmax).astype(np.uint8)
        q = np.clip(np.round(blocks / scale_f32[:, None]) + zp[:, None], 0, qmax).astype(np.uint16)
        q = np.where(blocks == 0.0, zp[:, None].astype(np.uint16), q)
        return q, {"scale_f16": scale_f16.view(np.uint16), "zp": zp}

    elif fmt == "FP16_E5M10":
        f16 = blocks.astype(np.float16).view(np.uint16)
        return np.where(f16 == 0x8000, np.uint16(0), f16), {}

    elif fmt == "BF16_E8M7":
        u32 = blocks.view(np.uint32)
        bf16 = ((u32 + 0x7FFF + ((u32 >> 16) & 1)) >> 16).astype(np.uint16)
        return np.where(bf16 == 0x8000, np.uint16(0), bf16), {}

    elif fmt == "FP10_E5M4":
        f16 = blocks.astype(np.float16).view(np.uint16).astype(np.uint32)
        fp10 = (((f16 + 0x20) >> 6).astype(np.uint16)) & 0x03FF
        return np.where(fp10 == 0x0200, np.uint16(0), fp10), {}

    raise ValueError(f"Unsupported format: {fmt}")


def generate_llm_layer(rows: int = 256, cols: int = 256, mode: str = "pruned_30", seed: int = 42) -> np.ndarray:
    rng = np.random.default_rng(seed)
    n = rows * cols
    if mode == "dense":
        w = rng.normal(0.0, 0.02, size=n).astype(np.float32)
    elif mode == "outlier":
        w = rng.normal(0.0, 0.02, size=n).astype(np.float32)
        mask = rng.random(n) < 0.015
        w[mask] *= rng.uniform(5.0, 12.0, size=mask.sum())
    elif mode == "pruned_30":
        w = rng.normal(0.0, 0.02, size=n).astype(np.float32)
        w[np.abs(w) < np.percentile(np.abs(w), 30)] = 0.0
    elif mode == "pruned_50_2to4":
        w = rng.normal(0.0, 0.02, size=n).astype(np.float32).reshape(-1, 4)
        idx = np.argsort(np.abs(w), axis=1)[:, :2]
        w[np.arange(w.shape[0])[:, None], idx] = 0.0
        w = w.reshape(-1)
    else:
        raise ValueError(f"Unknown mode: {mode}")
    return w.reshape(rows, cols)


def load_llm_layer_file(path: str, tensor_key: str = None, max_elements: int = None) -> np.ndarray:
    if path.endswith(".npy"):
        w = np.load(path).astype(np.float32)
    elif path.endswith(".safetensors"):
        from safetensors import safe_open
        with safe_open(path, framework="numpy") as f:
            key = tensor_key if tensor_key else list(f.keys())[0]
            w = f.get_tensor(key).astype(np.float32)
    else:
        raise ValueError("Supported formats: .npy, .safetensors")
    return w.reshape(-1)[:max_elements] if max_elements else w
