#!/usr/bin/env python3
"""
APEX-LLM v53 REAL Upstream FlooGen CLI Driver (NO fallback emitter)
------------------------------------------------------------------
Translates SSOT `arch_spec.yaml` / `configs/system_*.yaml` into an upstream
`floogen 0.9.0` compliant YAML (`build/apex_noc_floogen.yml`), then invokes
`python3 -m floogen.cli rtl` and `python3 -m floogen.cli rdl` to emit REAL:
  - rtl/generated/floogen/floo_apex_noc_pkg.sv
  - rtl/generated/floogen/floo_apex_noc.sv
  - rtl/generated/floogen/floo_addrmap.rdl
"""
from __future__ import annotations

import json
import os
import pathlib
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from gen_arch_headers import parse_simple_yaml, resolve_dpe_and_ports


def build_floogen_yaml(
    cfg: dict,
    name_override: str = "apex",
    force_collective: bool | None = None,
    wide_bits_override: int | None = None,
    narrow_bits_override: int | None = None,
    include_dram: bool | None = None,
) -> tuple[str, dict]:
    proj = cfg["project"]
    pod_cfg = cfg.get("pod", {})
    sys_cfg = cfg.get("system", {})
    noc_cfg = cfg.get("noc", {})
    pod_noc_cfg = noc_cfg.get("pod_noc", {}) if isinstance(noc_cfg.get("pod_noc"), dict) else {}
    sys_noc_cfg = noc_cfg.get("system_noc", {}) if isinstance(noc_cfg.get("system_noc"), dict) else {}

    pod_rows = int(pod_cfg.get("rows", cfg["mesh"]["rows"]))
    pod_cols = int(pod_cfg.get("cols", cfg["mesh"]["cols"]))
    sys_pr = int(sys_cfg.get("pod_rows", 1))
    sys_pc = int(sys_cfg.get("pod_cols", 1))
    n_pods = sys_pr * sys_pc
    total_x = pod_cols * sys_pc
    total_y = pod_rows * sys_pr

    wide_w = int(wide_bits_override or pod_noc_cfg.get("wide_bits", noc_cfg.get("wide_bits", 512)))
    narrow_w = int(narrow_bits_override or pod_noc_cfg.get("narrow_bits", noc_cfg.get("narrow_bits", 32)))
    noc_arch = str(noc_cfg.get("arch", "ASYMMETRIC_DUAL_PLANE")).upper()
    u_planes = max(1, int(pod_noc_cfg.get("u_planes", 1)))
    c_planes = max(0, int(pod_noc_cfg.get("c_planes", 1 if noc_cfg.get("act_plane_multicast", True) else 0)))
    n_wide_planes = u_planes + c_planes
    agg_edge_bw_gbs = (wide_w // 8) * n_wide_planes
    steer_mode = str(pod_noc_cfg.get("steering_mode", "ASYMMETRIC_SPLIT")).upper()
    sys_wide_w = int(sys_noc_cfg.get("wide_bits", noc_cfg.get("pod_link_bits", wide_w)))
    sys_narrow_w = int(sys_noc_cfg.get("narrow_bits", max(narrow_w, 64)))
    sys_u_planes = max(1, int(sys_noc_cfg.get("u_planes", u_planes)))
    sys_c_planes = max(0, int(sys_noc_cfg.get("c_planes", c_planes)))
    sys_agg_bw_gbs = (sys_wide_w // 8) * (sys_u_planes + sys_c_planes)
    act_mc = bool(noc_cfg.get("act_plane_multicast", True)) if force_collective is None else bool(force_collective)
    en_red = act_mc
    en_bar = act_mc
    dram_ch = max(1, int(sys_cfg.get("dram_channels", int(pod_cfg.get("dram_channels", 1)) * n_pods)))
    dram_type = str(sys_cfg.get("dram_type", "LPDDR5X_LP6"))
    link_type = str(sys_cfg.get("pod_link_type", "ON_DIE_FLOONOC"))
    host_cpu = str(sys_cfg.get("host_cpu", "CV64A6")).upper()

    tile_base = 0x2000_0000
    tile_size = 0x0010_0000  # 1 MiB L1 TCDM per tile
    dram_base = 0x8000_0000
    dram_size = 0x1000_0000  # 256 MiB window per channel
    assert tile_base + (total_x * total_y) * tile_size <= dram_base, "Address map overlap: tiles vs DRAM!"

    # Match upstream floogen 0.9.0 narrow-wide multicast schema (cf. third_party/FlooNoC/floogen/examples/mcast.yml)
    max_x_idx = total_x - 1
    max_y_idx = total_y - 1
    mask_w = max(8, total_x * total_y * 2)

    if act_mc:
        coll_block = f"""  collective:
    en_narrow_multicast: false
    en_wide_multicast: true
    en_barrier: {str(en_bar).lower()}
    en_wide_reduction:
      num_ops: 3
      rd_pipeline_depth: 2
      cut_offload_intf: true"""
        user_w_block = f"""    user_width:
      collective_mask: {mask_w}
      collective_op: 4"""
        narrow_user_w_block = f"""    user_width:
      collective_mask: {mask_w}
      collective_op: 4
      user: 5"""
        tile_en_coll = "      en_collective: true\n"
    else:
        coll_block = """  collective:
    en_narrow_multicast: false
    en_wide_multicast: false
    en_barrier: false"""
        user_w_block = ""
        narrow_user_w_block = "    user_width: 5"
        tile_en_coll = ""

    # FlooGen narrow AXI4 data width must be >= 64 for FlooNoC 0.9.0 ID table compatibility
    fg_narrow_w = max(64, narrow_w)

    use_dram = (not act_mc) if include_dram is None else bool(include_dram)
    if use_dram:
        dram_ep_block = f"""  - name: "dram_ch"
    array: [{dram_ch}]
    addr_range:
      base: 0x{dram_base:08X}
      size: 0x{dram_size:08X}
    sbr_port_protocol:
      - "wide_out"
"""
        if dram_ch <= total_y:
            dram_conn_block = f"""  - src: "dram_ch"
    dst: "router"
    src_range:
      - [0, {dram_ch - 1}]
    dst_range:
      - [0, 0]
      - [0, {dram_ch - 1}]
    dst_dir: "West"
"""
        elif dram_ch % 2 == 0 and (dram_ch // 2) <= total_y:
            half = dram_ch // 2
            dram_conn_block = f"""  - src: "dram_ch"
    dst: "router"
    src_range:
      - [0, {half - 1}]
    dst_range:
      - [0, 0]
      - [0, {half - 1}]
    dst_dir: "West"
  - src: "dram_ch"
    dst: "router"
    src_range:
      - [{half}, {dram_ch - 1}]
    dst_range:
      - [{max_x_idx}, {max_x_idx}]
      - [0, {half - 1}]
    dst_dir: "East"
"""
        else:
            dram_conn_block = f"""  - src: "dram_ch"
    dst: "router"
    allow_multi: true
    src_range:
      - [0, {dram_ch - 1}]
    dst_range:
      - [0, 0]
      - [0, {max_y_idx}]
    dst_dir: "West"
"""
    else:
        dram_ep_block = ""
        dram_conn_block = ""

    yml = f"""# AUTO-GENERATED by scripts/gen_floogen_cfg.py from SSOT ({proj['name']})
# Real Upstream FlooGen 0.9.0 narrow-wide spec (Plane={name_override}, Coll={act_mc}, Dram={use_dram}, U:{u_planes}/C:{c_planes}, W={wide_w}b/N={narrow_w}b, Steer={steer_mode})
name: {name_override}
description: "APEX v60 {sys_pr}x{sys_pc} Pods ({total_x}x{total_y} Tiles), {dram_type} x{dram_ch}, U:{u_planes}+C:{c_planes}x{wide_w}b={agg_edge_bw_gbs}GB/s, Coll={act_mc}, {link_type}"
network_type: "narrow-wide"

routing:
  route_algo: "XY"
  use_id_table: true
{coll_block}

protocols:
  - name: "narrow_in"
    type: "narrow"
    protocol: "AXI4"
    data_width: {fg_narrow_w}
    addr_width: 48
    id_width: 5
{narrow_user_w_block}
  - name: "narrow_out"
    type: "narrow"
    protocol: "AXI4"
    data_width: {fg_narrow_w}
    addr_width: 48
    id_width: 2
{narrow_user_w_block}
  - name: "wide_in"
    type: "wide"
    protocol: "AXI4"
    data_width: {wide_w}
    addr_width: 48
    id_width: 5
{user_w_block}
  - name: "wide_out"
    type: "wide"
    protocol: "AXI4"
    data_width: {wide_w}
    addr_width: 48
    id_width: 4
{user_w_block}

endpoints:
  - name: "apex_tile"
    array: [{total_x}, {total_y}]
    addr_range:
      base: 0x{tile_base:08X}
      size: 0x{tile_size:08X}
{tile_en_coll}    mgr_port_protocol:
      - "narrow_in"
      - "wide_in"
    sbr_port_protocol:
      - "narrow_out"
      - "wide_out"
{dram_ep_block}
routers:
  - name: "router"
    array: [{total_x}, {total_y}]
    degree: 5

connections:
  - src: "apex_tile"
    dst: "router"
    src_range:
      - [0, {max_x_idx}]
      - [0, {max_y_idx}]
    dst_range:
      - [0, {max_x_idx}]
      - [0, {max_y_idx}]
    dst_dir: "Eject"
{dram_conn_block}"""
    meta = {
        "name": name_override,
        "project": proj["name"],
        "noc_arch": noc_arch,
        "total_x": total_x,
        "total_y": total_y,
        "n_pods": n_pods,
        "dram_ch": dram_ch,
        "dram_type": dram_type,
        "link_type": link_type,
        "host_cpu": host_cpu,
        "wide_w": wide_w,
        "narrow_w": narrow_w,
        "pod_u_planes": u_planes,
        "pod_c_planes": c_planes,
        "pod_steering_mode": steer_mode,
        "pod_agg_bw_gbs": agg_edge_bw_gbs,
        "sys_wide_w": sys_wide_w,
        "sys_narrow_w": sys_narrow_w,
        "sys_u_planes": sys_u_planes,
        "sys_c_planes": sys_c_planes,
        "sys_agg_bw_gbs": sys_agg_bw_gbs,
        "act_mc": act_mc,
        "en_reduction": en_red,
        "en_barrier": en_bar,
    }
    return yml, meta


def _run_floogen(yml_path: pathlib.Path, out_dir: pathlib.Path, emit_rdl: bool = True) -> None:
    subprocess.run(
        [sys.executable, "-m", "floogen.cli", "rtl", "-c", str(yml_path), "-o", str(out_dir), "--no-format"],
        check=True,
    )
    if emit_rdl:
        subprocess.run(
            [sys.executable, "-m", "floogen.cli", "rdl", "-c", str(yml_path), "-o", str(out_dir)],
            check=True,
        )


def main() -> None:
    cfg_path = sys.argv[1] if len(sys.argv) > 1 else "arch_spec.yaml"
    cfg = parse_simple_yaml(cfg_path)
    resolve_dpe_and_ports(cfg["tcdm"], cfg["gemm"], cfg["spatz_vpu"], cfg["xdma"], cfg["tile"])

    out_dir = pathlib.Path("rtl/generated/floogen")
    out_dir.mkdir(parents=True, exist_ok=True)
    pathlib.Path("build").mkdir(parents=True, exist_ok=True)

    # 1) Primary unified/collective NoC (backward-compatible floo_apex_noc.sv)
    yml_text, meta = build_floogen_yaml(cfg, name_override="apex", force_collective=None)
    yml_path = pathlib.Path("build/apex_noc_floogen.yml")
    yml_path.write_text(yml_text, encoding="utf-8")
    _run_floogen(yml_path, out_dir, emit_rdl=True)

    # 2) Split Unicast (U planes) + Collective (C planes) NoCs from SSOT pod_noc config
    split_planes: dict[str, str] = {}
    if meta["noc_arch"] == "ASYMMETRIC_DUAL_PLANE" and (meta["pod_u_planes"] + meta["pod_c_planes"]) >= 2:
        yml_u, _ = build_floogen_yaml(cfg, name_override="apex_u", force_collective=False)
        yml_u_path = pathlib.Path("build/apex_u_noc_floogen.yml")
        yml_u_path.write_text(yml_u, encoding="utf-8")
        _run_floogen(yml_u_path, out_dir, emit_rdl=False)
        split_planes["unicast_template"] = f"floo_apex_u_noc.sv (x{meta['pod_u_planes']} planes)"

        if meta["pod_c_planes"] >= 1:
            yml_c, _ = build_floogen_yaml(cfg, name_override="apex_c", force_collective=True)
            yml_c_path = pathlib.Path("build/apex_c_noc_floogen.yml")
            yml_c_path.write_text(yml_c, encoding="utf-8")
            _run_floogen(yml_c_path, out_dir, emit_rdl=False)
            split_planes["collective_template"] = f"floo_apex_c_noc.sv (x{meta['pod_c_planes']} planes)"

    gen_files = sorted(p.name for p in out_dir.iterdir() if p.is_file())
    assert len(gen_files) >= 3, f"FlooGen did not emit expected RTL+RDL files (got {gen_files})!"
    meta["upstream_floogen_invoked"] = True
    meta["split_planes"] = split_planes
    meta["generated_files"] = gen_files
    pathlib.Path("build/apex_floogen_meta.json").write_text(json.dumps(meta, indent=2), encoding="utf-8")
    print(f"[FLOOGEN-UPSTREAM OK] {cfg_path} (Pod U:{meta['pod_u_planes']}/C:{meta['pod_c_planes']} x {meta['wide_w']}b={meta['pod_agg_bw_gbs']}GB/s, Sys U:{meta['sys_u_planes']}/C:{meta['sys_c_planes']} x {meta['sys_wide_w']}b={meta['sys_agg_bw_gbs']}GB/s) -> {out_dir}/")


if __name__ == "__main__":
    main()
