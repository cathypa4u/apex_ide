"""End-to-End LLM Layer Quantization + SW Compression Encoder & RTL Package Generator."""
import argparse
import heapq
import json
import math
import os
from collections import Counter
import numpy as np
from formats import FORMAT_LIST, FORMAT_SPECS, raw_bpw_of, quantize_format, generate_llm_layer, load_llm_layer_file

ESCAPE_SYM = 33


def build_canonical_huffman(symbols: np.ndarray, max_bits: int = 10):
    counts = Counter(symbols.tolist())
    active = sorted(counts.keys())
    if len(active) == 1:
        s0 = active[0]
        codes = {s0: (0, 1)}
        ordered = [(s0, 1)]
    else:
        heap = [[counts[s], [s, 0]] for s in active]
        heapq.heapify(heap)
        while len(heap) > 1:
            lo, hi = heapq.heappop(heap), heapq.heappop(heap)
            for p in lo[1:]: p[1] += 1
            for p in hi[1:]: p[1] += 1
            heapq.heappush(heap, [lo[0] + hi[0]] + lo[1:] + hi[1:])
        lengths = {sym: max(1, bl) for sym, bl in heap[0][1:]}
        if max(lengths.values()) > max_bits:
            for s in lengths: lengths[s] = min(lengths[s], max_bits)
            target = 1 << max_bits
            kraft = sum(1 << (max_bits - bl) for bl in lengths.values())
            while kraft > target:
                cands = sorted([s for s, bl in lengths.items() if bl < max_bits],
                               key=lambda s: (counts[s], -lengths[s]))
                s_inc = cands[0]
                kraft -= (1 << (max_bits - lengths[s_inc])) - (1 << (max_bits - lengths[s_inc] - 1))
                lengths[s_inc] += 1
        ordered = sorted(lengths.items(), key=lambda x: (x[1], x[0]))
        codes = {}
        cv, pl = 0, 0
        for sym, bl in ordered:
            cv <<= (bl - pl)
            codes[sym] = (cv, bl)
            cv += 1; pl = bl

    sym_lut = [sym for sym, _ in ordered]
    by_len = {L: [] for L in range(1, max_bits + 1)}
    for idx, (sym, bl) in enumerate(ordered):
        by_len[bl].append((idx, codes[sym][0]))
    limits, first_codes, first_syms = [], [], []
    running_limit = 0
    for L in range(1, max_bits + 1):
        items = by_len[L]
        if items:
            fc, fs = items[0][1], items[0][0]
            running_limit = (fc + len(items)) << (max_bits - L)
        else:
            fc, fs = 0, 0
        limits.append(running_limit)
        first_codes.append(fc)
        first_syms.append(fs)
    limits[-1] = 1 << max_bits
    return codes, {"limits": limits, "first_codes": first_codes, "first_syms": first_syms, "sym_lut": sym_lut}


def get_codec_info(fmt: str):
    spec = FORMAT_SPECS[fmt]
    eb, mb, tot = spec["exp_bits"], spec["mant_bits"], spec["elem_bits"]
    if fmt in ("MXFP4_E2M1", "BLK_ZP_INT4"):
        return {"fmt_id": spec["id"], "elem_bits": 4, "top_m": 0, "rem_m": 0, "raw_bits": 0}
    elif fmt == "BLK_ZP_INT8":
        return {"fmt_id": 7, "elem_bits": 8, "top_m": 0, "rem_m": 2, "raw_bits": 3}
    elif fmt == "BF16_E8M7":
        return {"fmt_id": 10, "elem_bits": 16, "top_m": 0, "rem_m": 7, "raw_bits": 8}
    top_m = min(mb, 5 - eb)
    rem_m = mb - top_m
    return {"fmt_id": spec["id"], "elem_bits": tot, "top_m": top_m, "rem_m": rem_m, "raw_bits": 1 + rem_m}


def prepare_symbols(elem_codes: np.ndarray, meta: dict, fmt: str):
    spec = FORMAT_SPECS[fmt]
    ci = get_codec_info(fmt)
    eb, mb = spec["exp_bits"], spec["mant_bits"]
    exp_map_32 = [0] * 32

    if fmt == "MXFP4_E2M1":
        flat = elem_codes.reshape(-1).astype(np.uint16)
        return flat, np.zeros_like(flat), np.zeros_like(flat, dtype=np.uint8), exp_map_32
    elif fmt == "BLK_ZP_INT4":
        zp = meta["zp"][:, None].astype(np.int32)
        delta = ((elem_codes.astype(np.int32) - zp) & 0xF).reshape(-1).astype(np.uint16)
        return delta, np.zeros_like(delta), np.zeros_like(delta, dtype=np.uint8), exp_map_32
    elif fmt == "BLK_ZP_INT8":
        zp = meta["zp"][:, None].astype(np.int32)
        d = (((elem_codes.astype(np.int32) - zp + 128) % 256) - 128).reshape(-1)
        syms = np.zeros(len(d), dtype=np.uint16)
        rvals = np.zeros(len(d), dtype=np.uint16)
        rlens = np.zeros(len(d), dtype=np.uint8)
        is_esc = (d == -128)
        is_nz = (d != 0) & (~is_esc)
        sign = (d < 0).astype(np.uint16)
        mag = np.abs(d).astype(np.uint16)
        syms[is_nz] = (mag[is_nz] >> 2) + 1
        rvals[is_nz] = (sign[is_nz] << 2) | (mag[is_nz] & 0x3)
        rlens[is_nz] = 3
        syms[is_esc] = ESCAPE_SYM; rvals[is_esc] = 0x80; rlens[is_esc] = 8
        return syms, rvals, rlens, exp_map_32
    elif fmt == "BF16_E8M7":
        flat = elem_codes.reshape(-1).astype(np.uint16)
        is_zero = (flat == 0)
        sign, exp, mant = (flat >> 15) & 1, (flat >> 7) & 0xFF, flat & 0x7F
        top32 = [e for e, _ in Counter(exp[~is_zero].tolist()).most_common(32)]
        for i, e in enumerate(top32): exp_map_32[i] = e
        e2s = {e: i + 1 for i, e in enumerate(top32)}
        syms = np.zeros(len(flat), dtype=np.uint16)
        rvals = np.zeros(len(flat), dtype=np.uint16)
        rlens = np.zeros(len(flat), dtype=np.uint8)
        for i in range(len(flat)):
            if not is_zero[i]:
                e = int(exp[i])
                if e in e2s:
                    syms[i] = e2s[e]; rvals[i] = (int(sign[i]) << 7) | int(mant[i]); rlens[i] = 8
                else:
                    syms[i] = ESCAPE_SYM; rvals[i] = int(flat[i]); rlens[i] = 16
        return syms, rvals, rlens, exp_map_32
    else:
        flat = elem_codes.reshape(-1).astype(np.uint16)
        rem_m, top_m = ci["rem_m"], ci["top_m"]
        pref_mask, rem_mask = (1 << (eb + top_m)) - 1, (1 << rem_m) - 1
        sign = (flat >> (eb + mb)) & 1
        pref = (flat >> rem_m) & pref_mask
        rem = flat & rem_mask
        is_zero = (flat == 0)
        syms = np.where(is_zero, 0, pref + 1).astype(np.uint16)
        rvals = ((sign << rem_m) | rem).astype(np.uint16)
        rlens = np.where(is_zero, 0, 1 + rem_m).astype(np.uint8)
        return syms, rvals, rlens, exp_map_32


def pack_bits_to_words32(bits: list[int]) -> list[int]:
    pad = (-len(bits)) % 32
    bp = bits + [0] * pad
    words = []
    for i in range(0, len(bp), 32):
        w = 0
        for b in bp[i:i + 32]:
            w = (w << 1) | b
        words.append(w)
    return words


def encode_lane_bits(syms, rvals, rlens, codes):
    bits = []
    for s, rv, rl in zip(syms.tolist(), rvals.tolist(), rlens.tolist()):
        cval, bl = codes[s]
        for i in range(bl - 1, -1, -1): bits.append((cval >> i) & 1)
        for i in range(rl - 1, -1, -1): bits.append((rv >> i) & 1)
    return bits


def generate_rtl_pkg(out_path: str, num_clusters: int, cluster_ways: int, fifo_depth: int, fmt: str, axi_data_w: int = 512):
    total_ways = num_clusters * cluster_ways
    spec = FORMAT_SPECS[fmt]
    sv = f"""// Auto-Generated Ready-to-Apply Scalable Decoder IP Package
// Target Architecture: {num_clusters} Clusters x {cluster_ways} Ways = {total_ways}-Way Parallel Array
// Default Format     : {fmt} (fmt_sel = {spec['id']})
`timescale 1ns/1ps

package generated_ip_pkg;
    localparam int NUM_CLUSTERS   = {num_clusters};
    localparam int CLUSTER_WAYS   = {cluster_ways};
    localparam int TOTAL_WAYS     = {total_ways};
    localparam int AXI_DATA_W     = {axi_data_w};
    localparam int FIFO_DEPTH     = {fifo_depth};
    localparam int DEFAULT_FMT_ID = {spec['id']};
endpackage
"""
    with open(out_path, "w", encoding="utf-8") as f:
        f.write(sv)
