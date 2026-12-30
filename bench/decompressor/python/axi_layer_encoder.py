"""LLM Layer Quantization + Configurable 256b/512b AXI-Stream RR SW Encoder & RTL Generator (v3)."""
import argparse, json, math, os
import numpy as np
from formats import FORMAT_LIST, FORMAT_SPECS, raw_bpw_of, quantize_format, generate_llm_layer, load_llm_layer_file
from layer_encoder import build_canonical_huffman, get_codec_info, prepare_symbols, encode_lane_bits, pack_bits_to_words32, generate_rtl_pkg

REFILL_THRESH = 64  # Matches 96-bit bit_buf in switchable_weight_canon_core (bit_cnt <= 64)


def pack_cluster_axi_rr(syms_c, rvals_c, rlens_c, codes, cluster_ways=32, axi_data_w=512, bypass=False, elem_bits=16):
    """Pack a cluster's lanes into a 256b or 512b AXI-Stream matching `axi_dma_rr_fetcher` (v3)."""
    assert axi_data_w in (256, 512)
    words_per_beat = axi_data_w // 32
    lane_words, lane_lens = [], []
    payload_bits = 0

    for g in range(cluster_ways):
        sg = syms_c[:, g::cluster_ways].reshape(-1)
        if bypass:
            raw_b = []
            for v in sg.tolist():
                for k in range(elem_bits - 1, -1, -1):
                    raw_b.append((v >> k) & 1)
            payload_bits += len(raw_b)
            lane_words.append(pack_bits_to_words32(raw_b))
            lane_lens.append([elem_bits] * len(sg))
        else:
            rvg = rvals_c[:, g::cluster_ways].reshape(-1)
            rlg = rlens_c[:, g::cluster_ways].reshape(-1)
            bits = encode_lane_bits(sg, rvg, rlg, codes)
            payload_bits += len(bits)
            lane_words.append(pack_bits_to_words32(bits))
            lane_lens.append([codes[int(s)][1] + int(rl) for s, rl in zip(sg.tolist(), rlg.tolist())])

    total_elems = len(lane_lens[0])
    fifo_depth = 4
    bit_cnt = [0] * cluster_ways
    elem_idx = [0] * cluster_ways
    word_idx = [0] * cluster_ways
    active = [True] * cluster_ways
    s1_valid = [False] * cluster_ways
    out_valid = [False] * cluster_ways
    fifo_cnt = [0] * cluster_ways
    rr_ptr = 0
    axi_words32 = []

    while any(active) or any(s1_valid) or any(out_valid) or any(c > 0 for c in fifo_cnt):
        req = [active[g] and (bit_cnt[g] <= REFILL_THRESH) for g in range(cluster_ways)]
        n_req = sum(req)
        needed = min(words_per_beat, n_req)

        all_fifo_valid = all(fifo_cnt[g] > 0 for g in range(cluster_ways))
        fifo_in_ready = [fifo_cnt[g] < fifo_depth for g in range(cluster_ways)]
        s2_ready = [(not out_valid[g]) or fifo_in_ready[g] for g in range(cluster_ways)]
        s1_ready = [(not s1_valid[g]) or s2_ready[g] for g in range(cluster_ways)]

        granted = []
        if needed > 0:
            for offset in range(cluster_ways):
                g = (rr_ptr + offset) % cluster_ways
                if req[g]:
                    granted.append(g)
                    w = lane_words[g][word_idx[g]] if word_idx[g] < len(lane_words[g]) else 0
                    axi_words32.append(w)
                    word_idx[g] += 1
                    if len(granted) == needed:
                        break
            rr_ptr = (granted[-1] + 1) % cluster_ways

        for g in range(cluster_ways):
            do_push = out_valid[g] and fifo_in_ready[g]
            do_pop  = all_fifo_valid
            fifo_cnt[g] += (1 if do_push else 0) - (1 if do_pop else 0)

            if s2_ready[g]:
                out_valid[g] = s1_valid[g]

            can_dec = active[g] and (elem_idx[g] < total_elems) and s1_ready[g] and (bit_cnt[g] >= lane_lens[g][elem_idx[g]])
            if can_dec:
                bit_cnt[g] -= lane_lens[g][elem_idx[g]]
                s1_valid[g] = True
                elem_idx[g] += 1
                if elem_idx[g] == total_elems:
                    active[g] = False
            elif s2_ready[g]:
                s1_valid[g] = False

        for g in granted:
            bit_cnt[g] += 32

    pad = (-len(axi_words32)) % words_per_beat
    axi_words32.extend([0] * pad)
    hex_chars = axi_data_w // 4
    beats_hex = []
    for i in range(0, len(axi_words32), words_per_beat):
        beat_val = 0
        for w32 in axi_words32[i:i + words_per_beat]:
            beat_val = (beat_val << 32) | (w32 & 0xFFFFFFFF)
        beats_hex.append(f"{beat_val:0{hex_chars}x}")
    return beats_hex, payload_bits, len(beats_hex) * axi_data_w


def encode_axi_layer(weights: np.ndarray, fmt: str, num_clusters: int = 2, cluster_ways: int = 32,
                     blocks_per_cluster: int = 64, axi_data_w: int = 512, bypass: bool = False,
                     sim_dir: str = "sim", rtl_dir: str = "rtl", out_dir: str = "out"):
    assert cluster_ways in (8, 16, 32)
    assert axi_data_w in (256, 512)
    os.makedirs(sim_dir, exist_ok=True)
    os.makedirs(out_dir, exist_ok=True)

    spec = FORMAT_SPECS[fmt]
    ci = get_codec_info(fmt)
    block_size = 32

    elem_codes, meta = quantize_format(weights, fmt, block_size=block_size)
    total_blocks = elem_codes.shape[0]
    syms_all, rvals_all, rlens_all, exp_map_32 = prepare_symbols(elem_codes, meta, fmt)
    codes, canon_cfg = build_canonical_huffman(syms_all, max_bits=10)

    syms_2d = syms_all.reshape(total_blocks, block_size)
    rvals_2d = rvals_all.reshape(total_blocks, block_size)
    rlens_2d = rlens_all.reshape(total_blocks, block_size)

    sim_blks_per_c = min(total_blocks // num_clusters, blocks_per_cluster)
    max_beats_per_cluster = 512
    hex_chars = axi_data_w // 4

    cluster_meta_lines, axi_beat_cnts, axi_beats_flat, blk_meta_all, golden_all = [], [], [], [], []
    tot_payload_b = tot_axi_b = tot_meta_b = 0

    for c in range(num_clusters):
        b0, b1 = c * sim_blks_per_c, (c + 1) * sim_blks_per_c
        c_elems = elem_codes[b0:b1]
        if spec["kind"] == "mxfp":
            c_m = meta["e8m0"][b0:b1]
            base_val = 0 if bypass else int(np.min(c_m))
            deltas = c_m if bypass else (c_m.astype(np.int32) - base_val).astype(np.uint8)
            golden_m = c_m
            tot_meta_b += (len(deltas) * 8) if bypass else (12 + len(deltas) * (0 if np.max(deltas) == 0 else int(math.ceil(math.log2(int(np.max(deltas)) + 1)))))
        elif spec["kind"] == "zp_int":
            c_zp = meta["zp"][b0:b1]
            base_val = 0; deltas = c_zp; golden_m = c_zp
            tot_meta_b += len(deltas) * 20
        else:
            base_val = 0; deltas = np.zeros(sim_blks_per_c, dtype=np.uint8); golden_m = deltas

        blk_meta_all.extend(deltas.tolist())
        c_meta_val = ((1 if bypass else 0) << 31) | ((ci["fmt_id"] & 0xF) << 27) | ((base_val & 0xFF) << 19) | ((sim_blks_per_c & 0xFF) << 11)
        cluster_meta_lines.append(f"{c_meta_val:08x}")

        s_in = c_elems if bypass else syms_2d[b0:b1]
        beats_hex, pb, ab = pack_cluster_axi_rr(
            s_in, rvals_2d[b0:b1], rlens_2d[b0:b1], codes,
            cluster_ways=cluster_ways, axi_data_w=axi_data_w, bypass=bypass, elem_bits=spec["elem_bits"]
        )
        tot_payload_b += pb
        tot_axi_b += ab
        assert len(beats_hex) <= max_beats_per_cluster, f"Cluster beats {len(beats_hex)} > {max_beats_per_cluster}"
        axi_beat_cnts.append(f"{len(beats_hex):08x}")
        axi_beats_flat.extend(beats_hex + ["0" * hex_chars] * (max_beats_per_cluster - len(beats_hex)))

        for bi in range(sim_blks_per_c):
            bv = int(golden_m[bi])
            for ei in range(block_size):
                bv = (bv << 16) | (int(c_elems[bi, ei]) & 0xFFFF)
            golden_all.append(f"{bv:0130x}")

    sym_lut_pad = canon_cfg["sym_lut"] + [0] * (34 - len(canon_cfg["sym_lut"]))
    with open(os.path.join(sim_dir, "canon_cfg.hex"), "w") as f:
        for v in canon_cfg["limits"]:      f.write(f"{v:04x}\n")
        for v in canon_cfg["first_codes"]: f.write(f"{v:04x}\n")
        for v in canon_cfg["first_syms"]:  f.write(f"{v:04x}\n")
        for v in sym_lut_pad:              f.write(f"{v:04x}\n")
        for v in exp_map_32:               f.write(f"{v:04x}\n")

    with open(os.path.join(sim_dir, "cluster_meta.hex"), "w") as f: f.write("\n".join(cluster_meta_lines) + "\n")
    with open(os.path.join(sim_dir, "axi_beat_cnt.hex"), "w") as f: f.write("\n".join(axi_beat_cnts) + "\n")
    with open(os.path.join(sim_dir, "axi_beats.hex"), "w") as f:    f.write("\n".join(axi_beats_flat) + "\n")
    with open(os.path.join(sim_dir, "blk_meta.hex"), "w") as f:
        for d in blk_meta_all: f.write(f"{d:02x}\n")
    with open(os.path.join(sim_dir, "golden_blk.hex"), "w") as f:   f.write("\n".join(golden_all) + "\n")

    generate_rtl_pkg(os.path.join(rtl_dir, "generated_ip_pkg.sv"), num_clusters, cluster_ways, 4, fmt, axi_data_w=axi_data_w)

    n_elems = sim_blks_per_c * num_clusters * block_size
    r_bpw = raw_bpw_of(fmt, block_size)
    bpw_pay = (tot_payload_b + tot_meta_b) / n_elems
    bpw_axi = (tot_axi_b + tot_meta_b) / n_elems
    report = {
        "format": fmt,
        "bypass": bypass,
        "axi_data_w": axi_data_w,
        "architecture": f"{num_clusters}x{cluster_ways}w ({num_clusters}x{axi_data_w}b AXI)",
        "blocks_per_cluster": sim_blks_per_c,
        "raw_bpw": round(r_bpw, 3),
        "payload_bpw": round(bpw_pay, 3),
        "axi_bpw": round(bpw_axi, 3),
        "savings_axi_pct": round((1 - bpw_axi / r_bpw) * 100.0, 2),
    }
    with open(os.path.join(out_dir, "encode_report.json"), "w") as f:
        json.dump(report, f, indent=2)
    b_tag = "(BYP)" if bypass else ""
    print(f"[axi_layer_encoder] {fmt+b_tag:<16} | {num_clusters}x{cluster_ways}w ({num_clusters}x{axi_data_w}b AXI) | {sim_blks_per_c:3d} blks/c | "
          f"Raw {r_bpw:6.3f}b -> Payload {bpw_pay:6.3f}b | AXI {bpw_axi:6.3f}b ({(1-bpw_axi/r_bpw)*100:5.1f}% save)")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--fmt", type=str, default="MXFP4_E2M1", choices=FORMAT_LIST)
    parser.add_argument("--mode", type=str, default="pruned_30")
    parser.add_argument("--rows", type=int, default=256)
    parser.add_argument("--cols", type=int, default=256)
    parser.add_argument("--weights_file", type=str, default=None)
    parser.add_argument("--tensor_key", type=str, default=None)
    parser.add_argument("--num_clusters", type=int, default=2)
    parser.add_argument("--cluster_ways", type=int, default=32, choices=[8, 16, 32])
    parser.add_argument("--blocks_per_cluster", type=int, default=64)
    parser.add_argument("--axi_width", type=int, default=512, choices=[256, 512])
    parser.add_argument("--bypass", type=int, default=0, choices=[0, 1])
    parser.add_argument("--rtl_dir", type=str, default="../../rtl/decompressor")
    args = parser.parse_args()

    w = load_llm_layer_file(args.weights_file, args.tensor_key) if args.weights_file else generate_llm_layer(args.rows, args.cols, mode=args.mode, seed=42)
    encode_axi_layer(w, args.fmt, args.num_clusters, args.cluster_ways, args.blocks_per_cluster,
                     axi_data_w=args.axi_width, bypass=bool(args.bypass), rtl_dir=args.rtl_dir)
