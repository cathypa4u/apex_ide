import json
#!/usr/bin/env python3
"""
Config-Driven SSOT Generator (v26 — Configurable N x (R, K_blk, C) Block-DPE & Auto TCDM Port Width).
Reads arch_spec.yaml (or configs/*.yaml) and generates:
  - rtl/generated/apex_hybrid_cfg_pkg.sv
  - sw/hal/apex_hybrid_cfg.h
Validates power-of-2 alignment, L1 TCDM BW budget, GEMM RTL / Block-DPE geometry, and xDMA cluster fit.
"""
import os, sys

def _parse_scalar(v: str):
    v = v.strip().strip('"').strip("'")
    if v.lower() == "true": return True
    if v.lower() == "false": return False
    if v.lower().startswith("0x"): return int(v, 16)
    if v.isdigit(): return int(v)
    return v

def parse_simple_yaml(path):
    cfg = {}
    stack = [(-1, cfg)]  # list of (indent, dict)
    with open(path, "r", encoding="utf-8") as f:
        for raw in f:
            line = raw.split("#", 1)[0].rstrip()
            if not line.strip(): continue
            indent = len(line) - len(line.lstrip(" "))
            while len(stack) > 1 and indent <= stack[-1][0]:
                stack.pop()
            parent = stack[-1][1]
            stripped = line.strip()
            if stripped.endswith(":"):
                key = stripped[:-1].strip()
                sub = {}
                parent[key] = sub
                stack.append((indent, sub))
            elif ":" in stripped:
                k, v = stripped.split(":", 1)
                parent[k.strip()] = _parse_scalar(v)
    return cfg

def is_pow2(n: int) -> bool:
    return n > 0 and (n & (n - 1)) == 0

def next_pow2(n: int) -> int:
    p = 1
    while p < n:
        p <<= 1
    return p

def resolve_dpe_and_ports(tcdm: dict, gemm: dict, spatz: dict, xdma: dict, tile: dict):
    """Resolve configurable N x (in_row, dp_len, out_col) Block-DPE and auto-derive TCDM port widths."""
    dpe_blocks = int(gemm.get("dpe_blocks", 0))
    dpe_in_row = int(gemm.get("dpe_in_row", 4))
    dpe_dp_len = int(gemm.get("dpe_dp_len", 32))
    dpe_out_col = int(gemm.get("dpe_out_col", 8))
    dpe_act_bits = int(gemm.get("dpe_act_bits", 8))
    dpe_wgt_bits = int(gemm.get("dpe_wgt_bits", 4))
    systolic_grp = int(gemm.get("systolic_group_size", 4))
    decode_bcast_en = 1 if gemm.get("decode_bcast_en", True) else 0

    act_stat_raw = gemm.get("act_stationary_cycles", "auto")
    if str(act_stat_raw).lower() == "auto":
        act_stat_cyc = dpe_blocks if dpe_blocks > 0 else 1
    else:
        act_stat_cyc = int(act_stat_raw)

    # Resolve GEMM HCI A/B/C port widths (supports "auto" when dpe_blocks > 0)
    raw_a = gemm.get("hci_a_bits", "auto")
    raw_b = gemm.get("hci_b_bits", "auto")
    raw_c = gemm.get("hci_c_bits", "auto")

    if dpe_blocks > 0:
        assert dpe_in_row >= 1 and dpe_dp_len >= 4 and dpe_out_col >= 1, "Invalid DPE dimensions"
        assert is_pow2(dpe_dp_len), f"gemm.dpe_dp_len must be power of 2 (got {dpe_dp_len})"
        req_a_bits = next_pow2(dpe_in_row * dpe_dp_len * dpe_act_bits)
        req_b_bits = next_pow2(dpe_out_col * dpe_dp_len * dpe_wgt_bits)
        hci_a = req_a_bits if str(raw_a).lower() == "auto" else int(raw_a)
        hci_b = req_b_bits if str(raw_b).lower() == "auto" else int(raw_b)
        assert hci_a >= dpe_in_row * dpe_dp_len * dpe_act_bits, (
            f"Port A ({hci_a}b) < R*K_blk*act_bits ({dpe_in_row*dpe_dp_len*dpe_act_bits}b)"
        )
        assert hci_b >= dpe_out_col * dpe_dp_len * dpe_wgt_bits, (
            f"Port B ({hci_b}b) < C*K_blk*wgt_bits ({dpe_out_col*dpe_dp_len*dpe_wgt_bits}b)"
        )
    else:
        hci_a = int(raw_a)
        hci_b = int(raw_b)

    # Auto-scale TCDM Superbank width if requested so Port A/B fit 1x or 2x SB_W cleanly
    num_banks = int(tcdm["num_banks"])
    sb_banks = int(tcdm["superbank_banks"])
    bank_w = int(tcdm["bank_width_bits"])
    sb_width = sb_banks * bank_w

    if tcdm.get("auto_scale_sb_width", False):
        max_ab = max(hci_a, hci_b)
        target_sb_w = max(256, max_ab // 2)
        if sb_width != target_sb_w:
            sb_width = target_sb_w
            bank_w = sb_width // sb_banks
            tcdm["bank_width_bits"] = bank_w

    hci_c = sb_width if str(raw_c).lower() == "auto" else int(raw_c)

    # Auto-scale Spatz/xDMA TCDM ports if set to "auto"
    if str(spatz.get("dlen_bits", "")).lower() == "auto":
        spatz["dlen_bits"] = sb_width * 2
    if str(xdma.get("tcdm_width_bits", "")).lower() == "auto":
        xdma["tcdm_width_bits"] = sb_width
    if str(xdma.get("l2_width_bits", "")).lower() == "auto":
        xdma["l2_width_bits"] = sb_width

    gemm["hci_a_bits"] = hci_a
    gemm["hci_b_bits"] = hci_b
    gemm["hci_c_bits"] = hci_c

    dpe_info = {
        "blocks": dpe_blocks,
        "in_row": dpe_in_row,
        "dp_len": dpe_dp_len,
        "out_col": dpe_out_col,
        "act_bits": dpe_act_bits,
        "wgt_bits": dpe_wgt_bits,
        "act_stat_cyc": act_stat_cyc,
        "systolic_grp": systolic_grp,
        "decode_bcast_en": decode_bcast_en,
        "psum_sram_bytes_per_blk": act_stat_cyc * dpe_in_row * dpe_out_col * 4 if dpe_blocks > 0 else 0,
        "psum_sram_total_kb": (dpe_blocks * act_stat_cyc * dpe_in_row * dpe_out_col * 4) // 1024 if dpe_blocks > 0 else 0,
    }
    return dpe_info, sb_width, bank_w

def derive_gemm_rtl_geom(hci_a: int, hci_b: int, hci_c: int, gemm: dict):
    """Derive exact RTL apex_gemm_top geometry (R, C, K, ACC_SCALE, DRAIN_ROWS) matching HCI_A/B/C widths."""
    def get_opt(key):
        v = gemm.get(key, "auto")
        return None if (v is None or str(v).lower() == "auto") else int(v)

    r_ov, c_ov, k_ov, a_ov, d_ov = (
        get_opt("rtl_mesh_row"), get_opt("rtl_mesh_col"),
        get_opt("rtl_base_k"), get_opt("rtl_acc_scale"), get_opt("rtl_drain_rows")
    )

    if all(x is not None for x in (r_ov, c_ov, k_ov, a_ov)):
        r, c, k, acc = r_ov, c_ov, k_ov, a_ov
    else:
        c_words = hci_c // 32
        if c_words == 8 and hci_a == hci_b and hci_a >= 512:
            r, c, acc = 2, 2, 2
            k = min(hci_a // (r * 16), hci_b // (c * 16))
        else:
            c = c_ov if c_ov is not None else min(4, max(2, c_words // 2))
            acc = a_ov if a_ov is not None else 1
            r = r_ov if r_ov is not None else max(2, c_words // (c * acc))
            k = k_ov if k_ov is not None else min(hci_a // (r * 16), hci_b // (c * 16))

    d_rows = d_ov if d_ov is not None else r
    rf_fold = int(gemm.get("rf_fold_factor", 1))
    assert rf_fold in (1, 2, 4), f"gemm.rf_fold_factor must be 1, 2, or 4 (got {rf_fold})"

    assert r >= 2 and c >= 2 and k >= 4 and acc in (1, 2), f"Invalid GEMM RTL geom: R={r}, C={c}, K={k}, ACC={acc}"
    assert r * k * 16 <= hci_a * rf_fold, f"GEMM A width overflow: {r}*{k}*16={r*k*16} > hci_a*rf_fold={hci_a*rf_fold}"
    assert c * k * 16 <= hci_b * rf_fold, f"GEMM B width overflow: {c}*{k}*16={c*k*16} > hci_b*rf_fold={hci_b*rf_fold}"
    assert d_rows * c * acc * 32 <= hci_c, f"GEMM C width overflow: {d_rows}*{c}*{acc}*32={d_rows*c*acc*32} > hci_c_bits={hci_c}"
    return r, c, k, acc, d_rows, rf_fold

def main():
    cfg_path = sys.argv[1] if len(sys.argv) > 1 else "arch_spec.yaml"
    try:
        import yaml
        with open(cfg_path, "r", encoding="utf-8") as f: cfg = yaml.safe_load(f)
    except ImportError:
        cfg = parse_simple_yaml(cfg_path)

    os.makedirs("rtl/generated", exist_ok=True)
    os.makedirs("sw/hal", exist_ok=True)

    proj, mesh, tile, tcdm, gemm, spatz, reshuf, xdma = (
        cfg["project"], cfg["mesh"], cfg["tile"], cfg["tcdm"], cfg["gemm"],
        cfg["spatz_vpu"], cfg["reshuffler"], cfg["xdma"]
    )

    dpe, sb_width, bank_w = resolve_dpe_and_ports(tcdm, gemm, spatz, xdma, tile)
    num_sb       = tcdm["num_banks"] // tcdm["superbank_banks"]
    agg_bw_bits  = tcdm["num_banks"] * bank_w
    lines_per_sb = int(tcdm.get("lines_per_sb", 64))
    scale_words  = int(tcdm.get("scale_sram_words", 256))

    assert is_pow2(sb_width) and is_pow2(num_sb), f"Superbank config must be power of 2 (SB_W={sb_width}, NUM_SB={num_sb})"
    for pname, pw in [
        ("gemm.hci_a_bits", gemm["hci_a_bits"]),
        ("gemm.hci_b_bits", gemm["hci_b_bits"]),
        ("gemm.hci_c_bits", gemm["hci_c_bits"]),
        ("spatz_vpu.dlen_bits", spatz["dlen_bits"]),
        ("xdma.tcdm_width_bits", xdma["tcdm_width_bits"]),
    ]:
        assert pw in (sb_width, sb_width * 2), f"{pname} ({pw}b) must be 1x or 2x TCDM SB_W ({sb_width}b)"

    spatz_bw = spatz["dlen_bits"] if tile.get("spatz_complex_enable", True) else 0
    peak_req_bw = gemm["hci_a_bits"] + gemm["hci_b_bits"] + gemm["hci_c_bits"] + spatz_bw + xdma["tcdm_width_bits"]
    assert peak_req_bw <= agg_bw_bits, f"L1 TCDM BW exceeded: peak_req={peak_req_bw}b > agg_bw={agg_bw_bits}b"

    rtl_r, rtl_c, rtl_k, rtl_acc, rtl_drows, rf_fold = derive_gemm_rtl_geom(
        gemm["hci_a_bits"], gemm["hci_b_bits"], gemm["hci_c_bits"], gemm
    )
    pe_a_bits = gemm["hci_a_bits"] * rf_fold
    pe_b_bits = gemm["hci_b_bits"] * rf_fold
    w4a8_mult = 4 if rtl_acc == 2 else 2
    w4a8_tops = (rtl_r * rtl_c * rtl_k * w4a8_mult * 2 * proj["target_freq_mhz"]) / 1e6
    pipe_mul  = 1 if gemm.get("pipe_stage_mul", True) else 0
    cmd_q_dep = int(gemm.get("cmd_queue_depth", 4))
    assert cmd_q_dep in (1, 2, 4, 8), f"gemm.cmd_queue_depth must be 1, 2, 4, or 8 (got {cmd_q_dep})"

    # Block-DPE TOPS calculation
    dpe_en = 1 if dpe["blocks"] > 0 else 0
    dpe_macs_per_cyc = dpe["blocks"] * dpe["in_row"] * dpe["dp_len"] * dpe["out_col"]
    dpe_tops = (dpe_macs_per_cyc * 2 * proj["target_freq_mhz"]) / 1e6

    l2_w = int(xdma["l2_width_bits"])
    dec_clusters = max(1, l2_w // 512)
    dec_cl_w = l2_w // dec_clusters
    assert dec_cl_w in (256, 512), f"Per-cluster AXI width must be 256 or 512 (got {dec_cl_w} from l2_width_bits={l2_w})"
    dec_ways = max(8, int(xdma["decompressor_ways"]))
    assert dec_ways in (8, 16, 32), f"xdma.decompressor_ways must be 8, 16, or 32 (got {dec_ways})"

    rvv_cc_en = 1 if tile.get("spatz_complex_enable", True) else 0
    dec_en   = 1 if xdma.get("inline_mxfp11_decode_enable", True) else 0
    macro_en = 1 if xdma.get("inline_transpose_enable", True) else 0
    split_en = 1 if xdma.get("split_scale_stream_enable", True) else 0
    dec_pipe = 1 if xdma.get("pipe_stage_recon", True) else 0

    macs_per_cyc = gemm["mesh_row"] * gemm["mesh_col"] * gemm["base_k"]
    tops         = (macs_per_cyc * 2 * proj["target_freq_mhz"]) / 1e6
    ext_bw_gbs   = (l2_w / 8.0) * proj["target_freq_mhz"] / 1000.0


    # v37 Standardized Tile Control, FU Socket Topology & Bypass Matrix
    xdma_dual_ch = 1 if xdma.get("dual_channel_rw_enable", True) else 0
    cmd_ctrl = cfg.get("cmd_ctrl", {})
    rvv_cc   = cfg.get("rvv_cc", {})
    kv_comp  = cfg.get("kv_compressor", {})
    fu_cfg   = cfg.get("fu_topology", {})
    byp_cfg  = cfg.get("bypass_matrix", {})

    num_fus = int(fu_cfg.get("num_fus", 4))
    default_fus = [
        ("APEX_GEMM",     "GEMM_DPE",        "APEX_FU_SOCKET_PARALLEL", "TCDM_A1024_B1024_C512",   4, 32),
        ("APEX_XDMA",     "XDMA_MXFP11",     "APEX_FU_SOCKET_PARALLEL", "AXI512_TCDM512_SCALE",    4, 16),
        ("APEX_VPU_SSR",  "VPU_SSR_LUT",     "APEX_FU_SOCKET_PARALLEL", "TCDM_PORT3_1024B",        4, 12),
        ("APEX_RVV_CC", "RVV10_CV32_SPATZ_NO_FP64","APEX_FU_SOCKET_1CYC_WFE", "TCDM_PORT3_1024B_SHARED", 4, 16),
    ]
    fu_topo = []
    for i in range(num_fus):
        dn, dt, dc, dd, dq, dl = default_fus[i] if i < len(default_fus) else (f"CUSTOM_FU_{i}", "CUSTOM", "APEX_FU_SOCKET_PARALLEL", "TCDM_512B", 4, 16)
        fu_topo.append({
            "id": i,
            "name": fu_cfg.get(f"fu{i}_name", dn),
            "type": fu_cfg.get(f"fu{i}_type", dt),
            "ctrl_if": fu_cfg.get(f"fu{i}_ctrl_if", dc),
            "data_if": fu_cfg.get(f"fu{i}_data_if", dd),
            "queue_depth": int(fu_cfg.get(f"fu{i}_queue_depth", dq)),
            "base_latency_cyc": int(fu_cfg.get(f"fu{i}_base_latency_cyc", dl)),
            "features": {
                "micro_reshuffler": bool(fu_cfg.get(f"fu{i}_micro_reshuf_en", i in (0, 2))),
                "macro_reshuffler": bool(macro_en) if i == 1 else False,
                "mxfp11_decompressor": bool(dec_en) if i == 1 else False,
                "dual_channel_rw": bool(xdma_dual_ch) if i == 1 else False,
                "lut_sfu_4bank": bool(fu_cfg.get("fu2_lut_sfu_en", True)) if i in (2, 3) else False,
                "fused_epilogue": bool(fu_cfg.get("fu2_fused_epilogue_en", True)) if i == 2 else False,
                "ventaglio_sparse": bool(rvv_cc.get("ventaglio_enable", False)) if i == 3 else False,
                "fp64_supported": False,
            }
        })

    num_links = int(byp_cfg.get("num_links", 2))
    default_byps = [
        ("BYP_XDMA_TO_GEMM_B", True, 1, 1, 0, 1024, 4, "HW_VALID_READY"),
        ("BYP_GEMM_C_TO_VPU",  True, 2, 0, 2, 512,  4, "HW_VALID_READY"),
    ]
    byp_mat = []
    for i in range(num_links):
        bn, be, bc, bs, bd, bw, bk, bsm = default_byps[i] if i < len(default_byps) else (f"BYP_{i}", False, i+1, 0, 0, 512, 4, "HW_VALID_READY")
        byp_mat.append({
            "name": byp_cfg.get(f"byp{i}_name", bn),
            "enable": bool(byp_cfg.get(f"byp{i}_enable", be)),
            "channel_id": int(byp_cfg.get(f"byp{i}_channel_id", bc)),
            "src_fu": int(byp_cfg.get(f"byp{i}_src_fu", bs)),
            "dst_fu": int(byp_cfg.get(f"byp{i}_dst_fu", bd)),
            "width_bits": int(byp_cfg.get(f"byp{i}_width_bits", bw)),
            "skid_fifo_depth": int(byp_cfg.get(f"byp{i}_skid_depth", bk)),
            "sync_mode": byp_cfg.get(f"byp{i}_sync_mode", bsm),
        })

    cmd_ring_log2    = int(cmd_ctrl.get("ring_depth_log2", 6))
    split_q_depth    = int(cmd_ctrl.get("split_queue_depth", 4))
    num_barriers     = int(cmd_ctrl.get("num_barriers", 8))
    ooo_issue_en     = 1 if cmd_ctrl.get("ooo_issue_across_fu", True) else 0
    par_commit_en    = 1 if cmd_ctrl.get("parallel_fu_commit", True) else 0
    shared_icache_en    = 1 if tile.get("shared_icache_enable", True) else 0
    shared_icache_kb    = int(tile.get("shared_icache_kb", 16))
    shared_icache_banks = int(tile.get("shared_icache_banks", 2))
    rvv_l0_ibuf_bytes   = int(rvv_cc.get("l0_ibuf_bytes", 1024))
    rvv_issue_q_depth   = int(rvv_cc.get("issue_queue_depth", 16))
    rvv_fast_vsetvl_en  = 1 if rvv_cc.get("fast_vsetvl_en", True) else 0
    rvv_acc_reg_slice   = 1 if rvv_cc.get("acc_reg_slice_en", True) else 0
    rvv_max_ukernels    = int(rvv_cc.get("max_ukernels", 32))
    rvv_ventaglio_en    = 1 if rvv_cc.get("ventaglio_enable", False) else 0
    rvv_ventaglio_strm  = int(rvv_cc.get("ventaglio_streams", 2))
    kv_comp_en          = 1 if kv_comp.get("enable", True) else 0
    kv_tier1_en         = 1 if (kv_comp_en and kv_comp.get("tier1_inline_enable", True)) else 0
    kv_tier2_en         = 1 if (kv_comp_en and kv_comp.get("tier2_sparse_evict_enable", False)) else 0
    kv_mixed_en         = 1 if (kv_comp_en and kv_comp.get("mixed_format_enable", True)) else 0
    byp_xdma_gemm_en = 1 if any(b["channel_id"] == 1 and b["enable"] for b in byp_mat) else 0
    byp_gemm_vpu_en  = 1 if any(b["channel_id"] == 2 and b["enable"] for b in byp_mat) else 0
    byp_skid_depth   = int(byp_mat[0]["skid_fifo_depth"]) if byp_mat else 4
    fu0_micro_en     = 1 if fu_cfg.get("fu0_micro_reshuf_en", True) else 0
    fu1_micro_en     = 1 if fu_cfg.get("fu1_micro_reshuf_en", False) else 0
    fu2_micro_en     = 1 if fu_cfg.get("fu2_micro_reshuf_en", True) else 0
    fu3_micro_en     = 1 if fu_cfg.get("fu3_micro_reshuf_en", False) else 0
    vpu_lut_sfu_en   = 1 if fu_cfg.get("fu2_lut_sfu_en", spatz.get("lut_sfu_enable", True)) else 0
    vpu_epilogue_en  = 1 if fu_cfg.get("fu2_fused_epilogue_en", True) else 0
    dec_arch_str     = str(xdma.get("decompressor_arch", "FIXED_FAST")).upper()
    dec_fixed_fast   = 1 if dec_arch_str == "FIXED_FAST" else 0
    unified_mxfp_dpe = 1 if gemm.get("unified_mxfp_dpe", True) else 0

    pod_cfg      = cfg.get("pod", {})
    sys_cfg      = cfg.get("system", {})
    noc_cfg      = cfg.get("noc", {})
    up_cfg       = cfg.get("upstream_ips", {})

    pod_rows     = int(pod_cfg.get("rows", mesh["rows"]))
    pod_cols     = int(pod_cfg.get("cols", mesh["cols"]))
    pod_tiles    = pod_rows * pod_cols
    pod_dram_ch  = int(pod_cfg.get("dram_channels", 1))
    pod_bw_gbs   = int(pod_cfg.get("pod_bw_gbs", 256))
    pod_sync_str = str(pod_cfg.get("sync_tree", "fractal_sync_2x2"))
    pod_sched    = str(pod_cfg.get("scheduler", "HW_POD_SEQUENCER")).upper()
    pod_seq_en   = 1 if pod_sched == "HW_POD_SEQUENCER" else 0
    pod_coll_en  = 1 if pod_cfg.get("collective_offload_enable", True) else 0
    pod_xdma_mc  = 1 if pod_cfg.get("xdma_mcast_enable", True) else 0

    sys_pod_rows = int(sys_cfg.get("pod_rows", 1))
    sys_pod_cols = int(sys_cfg.get("pod_cols", 1))
    sys_pods     = sys_pod_rows * sys_pod_cols
    sys_tiles    = sys_pods * pod_tiles
    sys_dram_typ = str(sys_cfg.get("dram_type", "LPDDR5X_LP6"))
    sys_dram_bw  = int(sys_cfg.get("dram_bw_gbs", pod_bw_gbs * sys_pods))
    sys_host_cpu = str(sys_cfg.get("host_cpu", "CV64A6")).upper()
    sys_link_typ = str(sys_cfg.get("pod_link_type", "ON_DIE_FLOONOC")).upper()
    sys_d2d_en   = 1 if sys_link_typ == "D2D_UCIE" else 0
    sys_d2d_lat  = int(sys_cfg.get("d2d_latency_cyc", 12))
    sys_d2d_bw   = int(sys_cfg.get("d2d_bw_gbs", 256))

    noc_topo_str = str(noc_cfg.get("topology", "2D_MESH_HIER")).upper()
    noc_arch_str = str(noc_cfg.get("arch", "ASYMMETRIC_DUAL_PLANE")).upper()
    noc_wide_w   = int(noc_cfg.get("wide_bits", mesh["floonoc_wide_bits"]))
    noc_narrow_w = int(noc_cfg.get("narrow_bits", mesh.get("floonoc_narrow_bits", 32)))
    noc_dual_pl  = 1 if noc_arch_str == "ASYMMETRIC_DUAL_PLANE" else 0
    noc_wgt_mc   = 1 if noc_cfg.get("wgt_plane_multicast", False) else 0
    noc_act_mc   = 1 if noc_cfg.get("act_plane_multicast", True) else 0
    noc_pod_lw   = int(noc_cfg.get("pod_link_bits", noc_wide_w))
    noc_edge_pls = int(noc_cfg.get("planes_per_pod_edge", 2 if noc_dual_pl else 1))
    noc_vcs      = int(noc_cfg.get("virtual_channels", 2))

    # Hierarchical TeraNoC-style Pod NoC & System NoC (independent W/N bits, U/C planes, topology, steering)
    pod_noc_cfg  = noc_cfg.get("pod_noc", {}) if isinstance(noc_cfg.get("pod_noc"), dict) else {}
    sys_noc_cfg  = noc_cfg.get("system_noc", {}) if isinstance(noc_cfg.get("system_noc"), dict) else {}
    _steer_id    = {"ASYMMETRIC_SPLIT": 0, "ADDR_INTERLEAVE": 1, "LOAD_BALANCE_RR": 2}
    pn_topo      = str(pod_noc_cfg.get("topology", "2D_MESH")).upper()
    pn_wide_w    = int(pod_noc_cfg.get("wide_bits", noc_wide_w))
    pn_narrow_w  = int(pod_noc_cfg.get("narrow_bits", noc_narrow_w))
    pn_u_planes  = max(1, int(pod_noc_cfg.get("u_planes", 1)))
    pn_c_planes  = max(0, int(pod_noc_cfg.get("c_planes", 1 if noc_act_mc else 0)))
    pn_vcs       = int(pod_noc_cfg.get("virtual_channels", noc_vcs))
    pn_steer_str = str(pod_noc_cfg.get("steering_mode", "ASYMMETRIC_SPLIT")).upper()
    pn_steer_id  = _steer_id.get(pn_steer_str, 0)
    pn_agg_bw    = (pn_wide_w // 8) * (pn_u_planes + pn_c_planes)

    sn_topo      = str(sys_noc_cfg.get("topology", noc_topo_str)).upper()
    sn_wide_w    = int(sys_noc_cfg.get("wide_bits", noc_pod_lw))
    sn_narrow_w  = int(sys_noc_cfg.get("narrow_bits", max(noc_narrow_w, 64)))
    sn_u_planes  = max(1, int(sys_noc_cfg.get("u_planes", pn_u_planes)))
    sn_c_planes  = max(0, int(sys_noc_cfg.get("c_planes", pn_c_planes)))
    sn_vcs       = int(sys_noc_cfg.get("virtual_channels", noc_vcs))
    sn_steer_str = str(sys_noc_cfg.get("steering_mode", "ADDR_INTERLEAVE")).upper()
    sn_steer_id  = _steer_id.get(sn_steer_str, 1)
    sn_agg_bw    = (sn_wide_w // 8) * (sn_u_planes + sn_c_planes)

    sv_pkg = f"""// AUTO-GENERATED from {cfg_path} ({proj['name']} v{proj['version']}) — DO NOT EDIT
package apex_hybrid_cfg_pkg;

  // System, Pod & Asymmetric Multi-Plane NoC
  localparam int unsigned APEX_TARGET_FREQ_MHZ       = {proj['target_freq_mhz']};
  localparam int unsigned APEX_MESH_ROWS             = {mesh['rows']};
  localparam int unsigned APEX_MESH_COLS             = {mesh['cols']};
  localparam int unsigned APEX_FLOONOC_WIDE_BITS     = {noc_wide_w};
  localparam int unsigned APEX_POD_ROWS              = {pod_rows};
  localparam int unsigned APEX_POD_COLS              = {pod_cols};
  localparam int unsigned APEX_POD_TILES             = {pod_tiles};
  localparam int unsigned APEX_POD_DRAM_CHANNELS     = {pod_dram_ch};
  localparam int unsigned APEX_POD_BW_GBS            = {pod_bw_gbs};
  localparam bit          APEX_POD_HW_SEQ_EN         = 1'b{pod_seq_en};
  localparam bit          APEX_POD_COLL_OFFLOAD_EN   = 1'b{pod_coll_en};
  localparam bit          APEX_POD_XDMA_MCAST_EN     = 1'b{pod_xdma_mc};
  localparam int unsigned APEX_SYS_POD_ROWS          = {sys_pod_rows};
  localparam int unsigned APEX_SYS_POD_COLS          = {sys_pod_cols};
  localparam int unsigned APEX_SYS_PODS              = {sys_pods};
  localparam int unsigned APEX_SYS_TOTAL_TILES       = {sys_tiles};
  localparam int unsigned APEX_SYS_DRAM_BW_GBS       = {sys_dram_bw};
  localparam bit          APEX_SYS_D2D_UCIE_EN       = 1'b{sys_d2d_en};
  localparam int unsigned APEX_SYS_D2D_LAT_CYC       = {sys_d2d_lat};
  localparam int unsigned APEX_SYS_D2D_BW_GBS        = {sys_d2d_bw};
  localparam int unsigned APEX_NOC_WIDE_BITS         = {noc_wide_w};
  localparam int unsigned APEX_NOC_NARROW_BITS       = {noc_narrow_w};
  localparam bit          APEX_NOC_DUAL_PLANE_EN     = 1'b{noc_dual_pl};
  localparam bit          APEX_NOC_WGT_MCAST_EN      = 1'b{noc_wgt_mc};
  localparam bit          APEX_NOC_ACT_MCAST_EN      = 1'b{noc_act_mc};
  localparam int unsigned APEX_NOC_POD_LINK_BITS     = {noc_pod_lw};
  localparam int unsigned APEX_NOC_PLANES_PER_EDGE   = {noc_edge_pls};
  localparam int unsigned APEX_NOC_VCS               = {noc_vcs};
  // Hierarchical TeraNoC-style Pod NoC & System NoC
  localparam int unsigned APEX_POD_NOC_WIDE_BITS     = {pn_wide_w};
  localparam int unsigned APEX_POD_NOC_NARROW_BITS   = {pn_narrow_w};
  localparam int unsigned APEX_POD_NOC_U_PLANES      = {pn_u_planes};
  localparam int unsigned APEX_POD_NOC_C_PLANES      = {pn_c_planes};
  localparam int unsigned APEX_POD_NOC_VCS           = {pn_vcs};
  localparam int unsigned APEX_POD_NOC_STEER_MODE    = {pn_steer_id};
  localparam int unsigned APEX_POD_NOC_AGG_BW_GBS    = {pn_agg_bw};
  localparam int unsigned APEX_SYS_NOC_WIDE_BITS     = {sn_wide_w};
  localparam int unsigned APEX_SYS_NOC_NARROW_BITS   = {sn_narrow_w};
  localparam int unsigned APEX_SYS_NOC_U_PLANES      = {sn_u_planes};
  localparam int unsigned APEX_SYS_NOC_C_PLANES      = {sn_c_planes};
  localparam int unsigned APEX_SYS_NOC_VCS           = {sn_vcs};
  localparam int unsigned APEX_SYS_NOC_STEER_MODE    = {sn_steer_id};
  localparam int unsigned APEX_SYS_NOC_AGG_BW_GBS    = {sn_agg_bw};
  localparam bit          APEX_PULP_CLUSTER_EN       = 1'b{1 if tile['pulp_cluster_enable'] else 0};
  localparam bit          APEX_RVV_CC_EN      = 1'b{rvv_cc_en};

  // L1 Superbank TCDM & Sideband Scale SRAM
  localparam int unsigned APEX_TCDM_KB               = {tcdm['total_kb']};
  localparam int unsigned APEX_TCDM_BANKS            = {tcdm['num_banks']};
  localparam int unsigned APEX_TCDM_BANK_W           = {bank_w};
  localparam int unsigned APEX_TCDM_SB_BANKS         = {tcdm['superbank_banks']};
  localparam int unsigned APEX_TCDM_SB_W             = {sb_width};
  localparam int unsigned APEX_TCDM_PIPE_STAGES      = {tcdm['pipeline_stages']};
  localparam int unsigned APEX_TCDM_LINES_PER_SB     = {lines_per_sb};
  localparam int unsigned APEX_SCALE_SRAM_WORDS      = {scale_words};
  localparam bit          APEX_TCDM_XOR_SWIZZLE      = 1'b{1 if tcdm['xor_swizzle_enable'] else 0};
  localparam int unsigned APEX_MXFP_BLK_SIZE         = {tcdm['mxfp_blk_size']};

  // APEX-GEMM (Architectural Target + Auto-Derived RTL Geometry)
  localparam int unsigned APEX_GEMM_MMIO_BASE        = 32'h{gemm['mmio_base']:08X};
  localparam int unsigned APEX_GEMM_HCI_A_BITS       = {gemm['hci_a_bits']};
  localparam int unsigned APEX_GEMM_HCI_B_BITS       = {gemm['hci_b_bits']};
  localparam int unsigned APEX_GEMM_HCI_C_BITS       = {gemm['hci_c_bits']};
  localparam int unsigned APEX_GEMM_MESH_ROW         = {gemm['mesh_row']};
  localparam int unsigned APEX_GEMM_MESH_COL         = {gemm['mesh_col']};
  localparam int unsigned APEX_GEMM_BASE_K           = {gemm['base_k']};
  localparam int unsigned APEX_GEMM_ACC_SCALE        = {gemm['acc_scale']};
  localparam int unsigned APEX_GEMM_RTL_ROW          = {rtl_r};
  localparam int unsigned APEX_GEMM_RTL_COL          = {rtl_c};
  localparam int unsigned APEX_GEMM_RTL_BASE_K       = {rtl_k};
  localparam int unsigned APEX_GEMM_RTL_ACC_SCALE    = {rtl_acc};
  localparam int unsigned APEX_GEMM_RTL_DRAIN_ROWS   = {rtl_drows};
  localparam int unsigned APEX_GEMM_RF_FOLD_FACTOR   = {rf_fold};
  localparam int unsigned APEX_GEMM_PE_A_BITS        = {pe_a_bits};
  localparam int unsigned APEX_GEMM_PE_B_BITS        = {pe_b_bits};
  localparam bit          APEX_GEMM_PIPE_STAGE_MUL   = 1'b{pipe_mul};
  localparam int unsigned APEX_GEMM_CMD_QUEUE_DEPTH  = {cmd_q_dep};

  // v26 Configurable N x (R, K_blk, C) Activation-Stationary Systolic Block-DPE
  localparam bit          APEX_GEMM_DPE_EN           = 1'b{dpe_en};
  localparam int unsigned APEX_GEMM_DPE_BLOCKS       = {dpe['blocks']};
  localparam int unsigned APEX_GEMM_DPE_IN_ROW       = {dpe['in_row']};
  localparam int unsigned APEX_GEMM_DPE_DP_LEN       = {dpe['dp_len']};
  localparam int unsigned APEX_GEMM_DPE_OUT_COL      = {dpe['out_col']};
  localparam int unsigned APEX_GEMM_DPE_ACT_BITS     = {dpe['act_bits']};
  localparam int unsigned APEX_GEMM_DPE_WGT_BITS     = {dpe['wgt_bits']};
  localparam int unsigned APEX_GEMM_ACT_STAT_CYC     = {dpe['act_stat_cyc']};
  localparam int unsigned APEX_GEMM_SYSTOLIC_GRP     = {dpe['systolic_grp']};
  localparam bit          APEX_GEMM_DECODE_BCAST_EN  = 1'b{dpe['decode_bcast_en']};
  localparam int unsigned APEX_GEMM_PSUM_SRAM_KB     = {dpe['psum_sram_total_kb']};
  localparam bit          APEX_GEMM_UNIFIED_MXFP_DPE = 1'b{unified_mxfp_dpe};

  // Spatz-32 VPU + APEX-VPU + 4-Bank Resident LUT-SFU
  localparam int unsigned APEX_SPATZ_VLEN            = {spatz['vlen_bits']};
  localparam int unsigned APEX_SPATZ_DLEN            = {spatz['dlen_bits']};
  localparam int unsigned APEX_SPATZ_LANES           = {spatz['num_lanes']};
  localparam bit          APEX_SPATZ_LUT_EN          = 1'b{1 if spatz['lut_sfu_enable'] else 0};
  localparam int unsigned APEX_SPATZ_LUT_BANKS       = {spatz['lut_banks']};
  localparam int unsigned APEX_SPATZ_LUT_ENTRIES     = {spatz['lut_entries']};
  localparam int unsigned APEX_SPATZ_LUT_BITS        = {spatz['lut_entry_bits']};
  localparam bit          APEX_SPATZ_LUT_RR          = 1'b{1 if spatz['lut_range_reduction'] else 0};
  localparam int unsigned APEX_SSR_MMIO_BASE         = 32'h{spatz['ssr_mmio_base']:08X};
  localparam int unsigned APEX_LUT_MMIO_BASE         = 32'h{spatz['lut_mmio_base']:08X};
  localparam int unsigned APEX_SPATZ_SSR_FIFO        = {spatz['ssr_fifo_depth']};

  // Bifurcated Macro/Micro Reshuffler
  localparam int unsigned APEX_MACRO_TRANSPOSE_BEATS = {reshuf['macro_transpose_beats']};
  localparam int unsigned APEX_MICRO_SLICE_BITS      = {reshuf['micro_slice_bits']};

  // SNAX xDMA + v51 Fixed-Length Fast Decompressor (3:4 Gearbox + Bypass #1 1024b)
  localparam int unsigned APEX_XDMA_MMIO_BASE        = 32'h{xdma['mmio_base']:08X};
  localparam int unsigned APEX_XDMA_L2_BITS          = {l2_w};
  localparam int unsigned APEX_XDMA_TCDM_BITS        = {xdma['tcdm_width_bits']};
  localparam int unsigned APEX_XDMA_DEC_CLUSTERS     = {dec_clusters};
  localparam int unsigned APEX_XDMA_DEC_WAYS         = {dec_ways};
  localparam bit          APEX_XDMA_DEC_EN           = 1'b{dec_en};
  localparam bit          APEX_XDMA_DEC_FIXED_FAST   = 1'b{dec_fixed_fast};
  localparam bit          APEX_XDMA_MACRO_EN         = 1'b{macro_en};
  localparam bit          APEX_XDMA_SPLIT_SCALE_EN   = 1'b{split_en};
  localparam bit          APEX_XDMA_PIPE_STAGE_RECON = 1'b{dec_pipe};
  localparam bit          APEX_XDMA_DUAL_CH_EN       = 1'b{xdma_dual_ch};

  typedef struct packed {{
    logic [31:0] ptr_a;
    logic [31:0] ptr_b;
    logic [31:0] ptr_c;
    logic [31:0] ptr_scale_a;
    logic [31:0] ptr_scale_b;
    logic [15:0] dim_m;
    logic [15:0] dim_n;
    logic [15:0] dim_k;
    logic [2:0]  fmt_a;
    logic [2:0]  fmt_b;
    logic [15:0] stride_a;
    logic [15:0] stride_b;
    logic [15:0] stride_c;
    logic [7:0]  scale_exp_a;
    logic [7:0]  scale_exp_b;
    logic [7:0]  loop_m;
    logic [7:0]  loop_n;
    logic [7:0]  loop_k;
    logic        loop_order;
    logic [2:0]  reshuf_mode_a;
    logic [2:0]  reshuf_mode_b;
    logic signed [7:0] zp_a;
    logic signed [7:0] zp_b;
    logic        soa_scale_en;
    logic [1:0]  out_fmt;
    logic        c_preload_en;
    logic [31:0] c_bias;
    logic [7:0]  loop_batch;
    logic [15:0] batch_stride_a;
    logic [15:0] batch_stride_b;
    logic [15:0] batch_stride_c;
    logic        direct_xdma_b_en;
    logic        reuse_b_en;
    logic        reuse_a_en;
    logic [1:0]  reuse_factor;
    logic        temporal_fold_en;
    logic        direct_spatz_c_en;
  }} apex_gemm_desc_t;

  // v37 Standardized Macro-ISA, FU Socket Topology & Bypass Matrix Parameters
  localparam int unsigned APEX_NUM_FUS              = {num_fus};
  localparam int unsigned APEX_CMD_RING_LOG2        = {cmd_ring_log2};
  localparam int unsigned APEX_SPLIT_Q_DEPTH        = {split_q_depth};
  localparam int unsigned APEX_NUM_BARRIERS         = {num_barriers};
  localparam bit          APEX_OOO_ISSUE_EN         = 1'b{ooo_issue_en};
  localparam bit          APEX_PARALLEL_COMMIT_EN   = 1'b{par_commit_en};
  // v39 Dual-CV32 Shared I-Cache (Tile) & RVV-CC L0 I-Buffer + CV-X-IF Adapter
  localparam bit          APEX_SHARED_ICACHE_EN     = 1'b{shared_icache_en};
  localparam int unsigned APEX_SHARED_ICACHE_KB     = {shared_icache_kb};
  localparam int unsigned APEX_SHARED_ICACHE_BANKS  = {shared_icache_banks};
  localparam int unsigned APEX_RVV_CC_L0_IBUF_BYTES = {rvv_l0_ibuf_bytes};
  localparam int unsigned APEX_RVV_CC_ISSUE_Q_DEPTH = {rvv_issue_q_depth};
  localparam bit          APEX_RVV_CC_FAST_VSETVL   = 1'b{rvv_fast_vsetvl_en};
  localparam bit          APEX_RVV_CC_ACC_REG_SLICE = 1'b{rvv_acc_reg_slice};
  localparam int unsigned APEX_RVV_CC_MAX_UKERNELS  = {rvv_max_ukernels};
  localparam bit          APEX_RVV_CC_VENTAGLIO_EN  = 1'b{rvv_ventaglio_en};
  localparam int unsigned APEX_RVV_CC_VENTAGLIO_STRM= {rvv_ventaglio_strm};
  // v43 Configurable Mixed-Format KV-Cache Compressor (MXFP4/6/8 + KIVI2/4/6/8)
  localparam bit          APEX_KV_COMP_EN           = 1'b{kv_comp_en};
  localparam bit          APEX_KV_TIER1_EN          = 1'b{kv_tier1_en};
  localparam bit          APEX_KV_TIER2_EN          = 1'b{kv_tier2_en};
  localparam bit          APEX_KV_MIXED_FMT_EN      = 1'b{kv_mixed_en};
  localparam bit          APEX_BYPASS_XDMA_GEMM_EN  = 1'b{byp_xdma_gemm_en};
  localparam bit          APEX_BYPASS_GEMM_VPU_EN   = 1'b{byp_gemm_vpu_en};
  localparam int unsigned APEX_BYPASS_SKID_DEPTH    = {byp_skid_depth};
  localparam bit          APEX_FU0_MICRO_RESHUF_EN  = 1'b{fu0_micro_en};
  localparam bit          APEX_FU1_MICRO_RESHUF_EN  = 1'b{fu1_micro_en};
  localparam bit          APEX_FU2_MICRO_RESHUF_EN  = 1'b{fu2_micro_en};
  localparam bit          APEX_FU3_MICRO_RESHUF_EN  = 1'b{fu3_micro_en};
  localparam bit          APEX_VPU_LUT_SFU_EN       = 1'b{vpu_lut_sfu_en};
  localparam bit          APEX_VPU_FUSED_EPILOGUE_EN= 1'b{vpu_epilogue_en};

endpackage
"""
    with open("rtl/generated/apex_hybrid_cfg_pkg.sv", "w", encoding="utf-8") as f: f.write(sv_pkg)

    c_hdr = f"""// AUTO-GENERATED from {cfg_path} ({proj['name']} v{proj['version']}) — DO NOT EDIT
#ifndef APEX_HYBRID_CFG_H
#define APEX_HYBRID_CFG_H

#define APEX_TARGET_FREQ_MHZ       ({proj['target_freq_mhz']}U)
#define APEX_RVV_CC_EN      ({rvv_cc_en}U)
#define APEX_TCDM_KB               ({tcdm['total_kb']}U)
#define APEX_TCDM_BANKS            ({tcdm['num_banks']}U)
#define APEX_TCDM_BANK_W           ({bank_w}U)
#define APEX_TCDM_SB_W             ({sb_width}U)
#define APEX_TCDM_SB_BYTES         ({sb_width // 8}U)
#define APEX_TCDM_PIPE_STAGES      ({tcdm['pipeline_stages']}U)
#define APEX_MXFP_BLK_SIZE         ({tcdm['mxfp_blk_size']}U)
#define APEX_MACRO_TRANSPOSE_BEATS ({reshuf['macro_transpose_beats']}U)
#define APEX_MICRO_SLICE_BITS      ({reshuf['micro_slice_bits']}U)

#define APEX_GEMM_MMIO_BASE        (0x{gemm['mmio_base']:08X}UL)
#define APEX_GEMM_HCI_A_BITS       ({gemm['hci_a_bits']}U)
#define APEX_GEMM_HCI_B_BITS       ({gemm['hci_b_bits']}U)
#define APEX_GEMM_HCI_C_BITS       ({gemm['hci_c_bits']}U)
#define APEX_GEMM_RTL_ROW          ({rtl_r}U)
#define APEX_GEMM_RTL_COL          ({rtl_c}U)
#define APEX_GEMM_RTL_BASE_K       ({rtl_k}U)
#define APEX_GEMM_RTL_ACC_SCALE    ({rtl_acc}U)
#define APEX_GEMM_RTL_DRAIN_ROWS   ({rtl_drows}U)
#define APEX_GEMM_RF_FOLD_FACTOR   ({rf_fold}U)
#define APEX_GEMM_PE_A_BITS        ({pe_a_bits}U)
#define APEX_GEMM_PE_B_BITS        ({pe_b_bits}U)
#define APEX_GEMM_CMD_QUEUE_DEPTH  ({cmd_q_dep}U)

// v26 Configurable Block-DPE Geometry: N x (IN_ROW, DP_LEN, OUT_COL)
#define APEX_GEMM_DPE_EN           ({dpe_en}U)
#define APEX_GEMM_DPE_BLOCKS       ({dpe['blocks']}U)
#define APEX_GEMM_DPE_IN_ROW       ({dpe['in_row']}U)
#define APEX_GEMM_DPE_DP_LEN       ({dpe['dp_len']}U)
#define APEX_GEMM_DPE_OUT_COL      ({dpe['out_col']}U)
#define APEX_GEMM_DPE_ACT_BITS     ({dpe['act_bits']}U)
#define APEX_GEMM_DPE_WGT_BITS     ({dpe['wgt_bits']}U)
#define APEX_GEMM_ACT_STAT_CYC     ({dpe['act_stat_cyc']}U)
#define APEX_GEMM_SYSTOLIC_GRP     ({dpe['systolic_grp']}U)
#define APEX_GEMM_DECODE_BCAST_EN  ({dpe['decode_bcast_en']}U)
#define APEX_GEMM_PSUM_SRAM_KB     ({dpe['psum_sram_total_kb']}U)
#define APEX_GEMM_UNIFIED_MXFP_DPE ({unified_mxfp_dpe}U)

#define APEX_SPATZ_DLEN            ({spatz['dlen_bits']}U)
#define APEX_SPATZ_LANES           ({spatz['num_lanes']}U)
#define APEX_SPATZ_LUT_BANKS       ({spatz['lut_banks']}U)
#define APEX_SPATZ_LUT_ENTRIES     ({spatz['lut_entries']}U)
#define APEX_SPATZ_LUT_WORDS32     ({spatz['lut_entries'] // 2}U)
#define APEX_SSR_MMIO_BASE         (0x{spatz['ssr_mmio_base']:08X}UL)
#define APEX_LUT_MMIO_BASE         (0x{spatz['lut_mmio_base']:08X}UL)

#define APEX_XDMA_MMIO_BASE        (0x{xdma['mmio_base']:08X}UL)
#define APEX_XDMA_L2_BITS          ({l2_w}U)
#define APEX_XDMA_TCDM_BITS        ({xdma['tcdm_width_bits']}U)
#define APEX_XDMA_DEC_CLUSTERS     ({dec_clusters}U)
#define APEX_XDMA_DEC_WAYS         ({dec_ways}U)
#define APEX_XDMA_DEC_EN           ({dec_en}U)
#define APEX_XDMA_DEC_FIXED_FAST   ({dec_fixed_fast}U)
#define APEX_XDMA_MACRO_EN         ({macro_en}U)
#define APEX_XDMA_PIPE_STAGE_RECON ({dec_pipe}U)
#define APEX_XDMA_DUAL_CH_EN       ({xdma_dual_ch}U)


// v37 Standardized Macro-ISA, FU Socket Topology & Bypass Matrix Macros
#define APEX_NUM_FUS               ({num_fus}U)
#define APEX_CMD_RING_LOG2         ({cmd_ring_log2}U)
#define APEX_SPLIT_Q_DEPTH         ({split_q_depth}U)
#define APEX_NUM_BARRIERS          ({num_barriers}U)
#define APEX_OOO_ISSUE_EN          ({ooo_issue_en}U)
#define APEX_PARALLEL_COMMIT_EN    ({par_commit_en}U)
#define APEX_SHARED_ICACHE_EN      ({shared_icache_en}U)
#define APEX_SHARED_ICACHE_KB      ({shared_icache_kb}U)
#define APEX_SHARED_ICACHE_BANKS   ({shared_icache_banks}U)
#define APEX_RVV_CC_L0_IBUF_BYTES  ({rvv_l0_ibuf_bytes}U)
#define APEX_RVV_CC_ISSUE_Q_DEPTH  ({rvv_issue_q_depth}U)
#define APEX_RVV_CC_FAST_VSETVL    ({rvv_fast_vsetvl_en}U)
#define APEX_RVV_CC_ACC_REG_SLICE  ({rvv_acc_reg_slice}U)
#define APEX_RVV_CC_MAX_UKERNELS   ({rvv_max_ukernels}U)
#define APEX_RVV_CC_VENTAGLIO_EN   ({rvv_ventaglio_en}U)
#define APEX_RVV_CC_VENTAGLIO_STRM ({rvv_ventaglio_strm}U)
#define APEX_KV_COMP_EN            ({kv_comp_en}U)
#define APEX_KV_TIER1_EN           ({kv_tier1_en}U)
#define APEX_KV_TIER2_EN           ({kv_tier2_en}U)
#define APEX_KV_MIXED_FMT_EN       ({kv_mixed_en}U)
#define APEX_BYPASS_XDMA_GEMM_EN   ({byp_xdma_gemm_en}U)
#define APEX_BYPASS_GEMM_VPU_EN    ({byp_gemm_vpu_en}U)
#define APEX_BYPASS_SKID_DEPTH     ({byp_skid_depth}U)
#define APEX_FU0_MICRO_RESHUF_EN   ({fu0_micro_en}U)
#define APEX_FU1_MICRO_RESHUF_EN   ({fu1_micro_en}U)
#define APEX_FU2_MICRO_RESHUF_EN   ({fu2_micro_en}U)
#define APEX_FU3_MICRO_RESHUF_EN   ({fu3_micro_en}U)
#define APEX_VPU_LUT_SFU_EN        ({vpu_lut_sfu_en}U)
#define APEX_VPU_FUSED_EPILOGUE_EN ({vpu_epilogue_en}U)

// v51 Pod, System & Asymmetric Multi-Plane NoC Macros
#define APEX_POD_ROWS              ({pod_rows}U)
#define APEX_POD_COLS              ({pod_cols}U)
#define APEX_POD_TILES             ({pod_tiles}U)
#define APEX_POD_DRAM_CHANNELS     ({pod_dram_ch}U)
#define APEX_POD_BW_GBS            ({pod_bw_gbs}U)
#define APEX_POD_HW_SEQ_EN         ({pod_seq_en}U)
#define APEX_POD_COLL_OFFLOAD_EN   ({pod_coll_en}U)
#define APEX_POD_XDMA_MCAST_EN     ({pod_xdma_mc}U)
#define APEX_SYS_POD_ROWS          ({sys_pod_rows}U)
#define APEX_SYS_POD_COLS          ({sys_pod_cols}U)
#define APEX_SYS_PODS              ({sys_pods}U)
#define APEX_SYS_TOTAL_TILES       ({sys_tiles}U)
#define APEX_SYS_DRAM_BW_GBS       ({sys_dram_bw}U)
#define APEX_SYS_D2D_UCIE_EN       ({sys_d2d_en}U)
#define APEX_SYS_D2D_LAT_CYC       ({sys_d2d_lat}U)
#define APEX_SYS_D2D_BW_GBS        ({sys_d2d_bw}U)
#define APEX_NOC_WIDE_BITS         ({noc_wide_w}U)
#define APEX_NOC_NARROW_BITS       ({noc_narrow_w}U)
#define APEX_NOC_DUAL_PLANE_EN     ({noc_dual_pl}U)
#define APEX_NOC_WGT_MCAST_EN      ({noc_wgt_mc}U)
#define APEX_NOC_ACT_MCAST_EN      ({noc_act_mc}U)
#define APEX_NOC_POD_LINK_BITS     ({noc_pod_lw}U)
#define APEX_NOC_PLANES_PER_EDGE   ({noc_edge_pls}U)
#define APEX_NOC_VCS               ({noc_vcs}U)
// v57 Hierarchical TeraNoC-style Pod NoC & System NoC
#define APEX_POD_NOC_WIDE_BITS     ({pn_wide_w}U)
#define APEX_POD_NOC_NARROW_BITS   ({pn_narrow_w}U)
#define APEX_POD_NOC_U_PLANES      ({pn_u_planes}U)
#define APEX_POD_NOC_C_PLANES      ({pn_c_planes}U)
#define APEX_POD_NOC_VCS           ({pn_vcs}U)
#define APEX_POD_NOC_STEER_MODE    ({pn_steer_id}U)
#define APEX_POD_NOC_AGG_BW_GBS    ({pn_agg_bw}U)
#define APEX_SYS_NOC_WIDE_BITS     ({sn_wide_w}U)
#define APEX_SYS_NOC_NARROW_BITS   ({sn_narrow_w}U)
#define APEX_SYS_NOC_U_PLANES      ({sn_u_planes}U)
#define APEX_SYS_NOC_C_PLANES      ({sn_c_planes}U)
#define APEX_SYS_NOC_VCS           ({sn_vcs}U)
#define APEX_SYS_NOC_STEER_MODE    ({sn_steer_id}U)
#define APEX_SYS_NOC_AGG_BW_GBS    ({sn_agg_bw}U)

#endif // APEX_HYBRID_CFG_H
"""
    with open("sw/hal/apex_hybrid_cfg.h", "w", encoding="utf-8") as f: f.write(c_hdr)

    os.makedirs("build", exist_ok=True)
    compiler_target = {
        "schema": "apex_compiler_target_v57",
        "project": proj["name"],
        "target_freq_mhz": proj["target_freq_mhz"],
        "pod": {
            "rows": pod_rows, "cols": pod_cols, "tiles": pod_tiles, "sync_tree": pod_sync_str,
            "dram_channels": pod_dram_ch, "pod_bw_gbs": pod_bw_gbs,
            "scheduler": pod_sched, "collective_offload_enable": bool(pod_coll_en), "xdma_mcast_enable": bool(pod_xdma_mc),
        },
        "system": {
            "pod_rows": sys_pod_rows, "pod_cols": sys_pod_cols, "num_pods": sys_pods,
            "total_tiles": sys_tiles, "dram_type": sys_dram_typ, "dram_bw_gbs": sys_dram_bw,
            "host_cpu": sys_host_cpu, "pod_link_type": sys_link_typ,
            "d2d_latency_cyc": sys_d2d_lat, "d2d_bw_gbs": sys_d2d_bw,
        },
        "noc": {
            "topology": noc_topo_str, "arch": noc_arch_str, "wide_bits": noc_wide_w, "narrow_bits": noc_narrow_w,
            "dual_plane": bool(noc_dual_pl), "wgt_plane_multicast": bool(noc_wgt_mc), "act_plane_multicast": bool(noc_act_mc),
            "pod_link_bits": noc_pod_lw, "planes_per_pod_edge": noc_edge_pls, "virtual_channels": noc_vcs,
            "pod_noc": {
                "topology": pn_topo, "wide_bits": pn_wide_w, "narrow_bits": pn_narrow_w,
                "u_planes": pn_u_planes, "c_planes": pn_c_planes, "virtual_channels": pn_vcs,
                "steering_mode": pn_steer_str, "agg_bw_gbs": pn_agg_bw,
            },
            "system_noc": {
                "topology": sn_topo, "wide_bits": sn_wide_w, "narrow_bits": sn_narrow_w,
                "u_planes": sn_u_planes, "c_planes": sn_c_planes, "virtual_channels": sn_vcs,
                "steering_mode": sn_steer_str, "agg_bw_gbs": sn_agg_bw,
            },
        },
        "upstream_ips": {k: bool(v) for k, v in up_cfg.items()} if up_cfg else {
            "cv32e40x": True, "spatz_vpu": True, "cvfpu": True, "common_cells": True,
            "obi": True, "axi": True, "floo_noc": True, "event_unit_flex": True,
            "fractal_sync": True, "snax_cluster": True,
        },
        "tcdm": {"total_kb": tcdm["total_kb"], "superbanks": num_sb, "sb_width_bits": sb_width},
        "cmd_ctrl": {
            "isa_version": cmd_ctrl.get("isa_version", "APEX-CMD-v39"),
            "cmd_width_bits": 256,
            "ring_depth": 1 << cmd_ring_log2,
            "split_queue_depth": split_q_depth,
            "num_barriers": num_barriers,
            "ooo_issue_across_fu": bool(ooo_issue_en),
            "parallel_fu_commit": bool(par_commit_en),
            "shared_icache": {"enable": bool(shared_icache_en), "size_kb": shared_icache_kb, "banks": shared_icache_banks},
            "rvv_cc": {"ctrl_core": rvv_cc.get("ctrl_core", "cv32e40x"), "l0_ibuf_bytes": rvv_l0_ibuf_bytes, "issue_queue_depth": rvv_issue_q_depth, "fast_vsetvl_en": bool(rvv_fast_vsetvl_en), "acc_reg_slice_en": bool(rvv_acc_reg_slice), "ventaglio_enable": bool(rvv_ventaglio_en), "ventaglio_streams": rvv_ventaglio_strm},
            "kv_compressor": {"enable": bool(kv_comp_en), "tier1_inline": bool(kv_tier1_en), "tier2_sparse": bool(kv_tier2_en), "mixed_formats": ["MXFP4", "MXFP6", "MXFP8", "ZP_INT4", "ZP_INT6", "ZP_INT8"], "default_k_fmt": kv_comp.get("default_k_fmt", "ZP_INT4"), "default_v_fmt": kv_comp.get("default_v_fmt", "MXFP4")}
        },
        "fu_topology": fu_topo,
        "bypass_matrix": byp_mat,
        "compiler_policy": {
            "tcdm_slot_allocation": "PING_PONG_DOUBLE_BUFFER",
            "bypass_sync_rule": "OMIT_COMPLETION_BARRIER_USE_HW_VALID_READY",
            "barrier_coloring": f"GRAPH_COLORING_0_TO_{num_barriers - 1}",
            "scheduling": "MODULO_INTERLEAVE_4WAY_SPLIT_QUEUE"
        }
    }
    with open("build/apex_compiler_target.json", "w", encoding="utf-8") as jf:
        json.dump(compiler_target, jf, indent=2)
    print(f"[SSOT v51] {cfg_path} ({proj['name']})")
    if dpe_en:
        print(f"           GEMM (DPE): {dpe['blocks']}x({dpe['in_row']}x{dpe['dp_len']}x{dpe['out_col']}) W{dpe['wgt_bits']}A{dpe['act_bits']} = {dpe_tops:.2f} TOPS | Ports A={gemm['hci_a_bits']}b B={gemm['hci_b_bits']}b C={gemm['hci_c_bits']}b | ActStat={dpe['act_stat_cyc']}cyc | PsumSRAM={dpe['psum_sram_total_kb']}KB")
    else:
        print(f"           GEMM (Legacy): {tops:.2f} TOPS (W4A8 RTL={w4a8_tops:.2f} TOPS) | Ports A={gemm['hci_a_bits']}b B={gemm['hci_b_bits']}b C={gemm['hci_c_bits']}b | RTL={rtl_r}x{rtl_c}xK{rtl_k} (ACC={rtl_acc}, RFFold={rf_fold}x, DrainR={rtl_drows})")
    print(f"           TCDM: {tcdm['total_kb']}KB ({num_sb}x{sb_width}b SB, Peak {peak_req_bw}/{agg_bw_bits}b) | RVV-CC={spatz['dlen_bits']}b (en={rvv_cc_en}, FP64=OFF) | xDMA={l2_w}b ({dec_arch_str}, {ext_bw_gbs:.1f} GB/s)")
    print(f"           System: {sys_pod_rows}x{sys_pod_cols} Pods ({sys_tiles} Tiles, {sys_dram_typ} {sys_dram_bw} GB/s) | NoC: {noc_topo_str}/{noc_arch_str} (WgtMC={noc_wgt_mc}, ActMC={noc_act_mc})")

if __name__ == "__main__":
    main()
