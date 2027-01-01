#!/usr/bin/env python3
"""
APEX-CC: Unified Commercial-Style Multi-Pass ONNX Compiler & SW Deployment Tool
-------------------------------------------------------------------------------
Subcommands:
  export-sample  --kind {mlp, transformer} --out <model.onnx>
  inspect        <model.onnx>
  compile        <model.onnx> [--target build/apex_compiler_target.json]
                              [--policy {bf16,high_acc,balanced,max_bw,auto}]
                              [--out build/compiled/<name>]
                              [--build-fw] [--sim-rtl]

Pass Pipeline:
  Pass 1: Graph Ingestion, Normalization & Fusion   (compiler/passes/graph_ir.py)
  Pass 2: Integrated Sensitivity-Aware BW Opt       (compiler/passes/bw_opt_pass.py)
  Pass 3: SSOT Tile/Pod/NoC Partition & MLIR Emit   (compiler/passes/tile_partition_pass.py)
  Pass 4: 4-Pass MLIR Scheduler & APEX-CMD Lowering (compiler/apex_mlir_opt.py)
  Pass 5: RV32IMC Firmware Gen / Build / RTL Co-Sim (sw/sdk/apex_runtime.h)
"""
from __future__ import annotations

import argparse
import json
import pathlib
import re
import shutil
import struct
import subprocess
import sys
import numpy as np

REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO_ROOT / "compiler"))

from apex_onnx_pb import load_onnx_model, write_onnx_model
from passes.graph_ir import build_apex_graph
from passes.bw_opt_pass import run_bw_opt_pass, _sensitivity_score
from passes.tile_partition_pass import run_tile_partition_pass


# ---------------------------------------------------------------------------
# Sample Real Binary `.onnx` Model Exporters
# ---------------------------------------------------------------------------
def cmd_export_sample(args: argparse.Namespace) -> None:
    rng = np.random.default_rng(2027)
    out_p = pathlib.Path(args.out)
    if args.kind == "mlp":
        def mk(r, c, scale=0.08):
            a = (rng.standard_normal((r, c)) * scale).astype(np.float32)
            a[:, 0] *= 5.0  # Outlier channel
            return a
        inits = {
            "fc1_weight": mk(128, 256),
            "fc1_bias":   np.zeros((256,), dtype=np.float32),
            "fc2_weight": mk(256, 256),
            "fc2_bias":   np.zeros((256,), dtype=np.float32),
            "classifier_weight": mk(256, 128),
            "classifier_bias":   np.zeros((128,), dtype=np.float32),
        }
        nodes = [
            {"name": "fc1_mm",  "op_type": "MatMul", "inputs": ["x_in", "fc1_weight"], "outputs": ["h1_mm"]},
            {"name": "fc1_add", "op_type": "Add",    "inputs": ["h1_mm", "fc1_bias"],  "outputs": ["h1_lin"]},
            {"name": "fc1_act", "op_type": "Gelu",   "inputs": ["h1_lin"],             "outputs": ["h1"]},
            {"name": "fc2_mm",  "op_type": "MatMul", "inputs": ["h1", "fc2_weight"],   "outputs": ["h2_mm"]},
            {"name": "fc2_add", "op_type": "Add",    "inputs": ["h2_mm", "fc2_bias"],  "outputs": ["h2_lin"]},
            {"name": "fc2_act", "op_type": "Gelu",   "inputs": ["h2_lin"],             "outputs": ["h2"]},
            {"name": "cls_mm",  "op_type": "MatMul", "inputs": ["h2", "classifier_weight"], "outputs": ["y_mm"]},
            {"name": "cls_add", "op_type": "Add",    "inputs": ["y_mm", "classifier_bias"], "outputs": ["y_out"]},
        ]
        write_onnx_model(out_p, "custom_mlp_3layer", nodes, inits, [("x_in", [64, 128])], [("y_out", [64, 128])])
    else:
        def mk(r, c, scale=0.05):
            a = (rng.standard_normal((r, c)) * scale).astype(np.float32)
            a[:, [2, 19]] *= 4.5
            return a
        inits = {
            "w_q_proj":    mk(128, 128),
            "w_k_proj":    mk(128, 64),
            "w_v_proj":    mk(128, 64),
            "w_o_proj":    mk(128, 128),
            "w_gate_proj": mk(128, 256),
            "w_up_proj":   mk(128, 256),
            "w_down_proj": mk(256, 128),
        }
        nodes = [
            {"name": "pre_norm", "op_type": "RMSNormalization", "inputs": ["x_in"], "outputs": ["nx"]},
            {"name": "q_proj",   "op_type": "MatMul", "inputs": ["nx", "w_q_proj"], "outputs": ["q"]},
            {"name": "k_proj",   "op_type": "MatMul", "inputs": ["nx", "w_k_proj"], "outputs": ["k"]},
            {"name": "v_proj",   "op_type": "MatMul", "inputs": ["nx", "w_v_proj"], "outputs": ["v"]},
            {"name": "rope_q",   "op_type": "RotaryEmbedding", "inputs": ["q"], "outputs": ["qr"]},
            {"name": "gqa_attn", "op_type": "ScaledDotProductAttention", "inputs": ["qr", "k", "v"], "outputs": ["ao"]},
            {"name": "o_proj",   "op_type": "MatMul", "inputs": ["ao", "w_o_proj"], "outputs": ["oo"]},
            {"name": "post_n",   "op_type": "RMSNormalization", "inputs": ["oo"], "outputs": ["pn"]},
            {"name": "gate_p",   "op_type": "MatMul", "inputs": ["pn", "w_gate_proj"], "outputs": ["g"]},
            {"name": "silu_g",   "op_type": "Silu",   "inputs": ["g"], "outputs": ["sg"]},
            {"name": "swig_m",   "op_type": "Mul",    "inputs": ["sg", "g"], "outputs": ["sw"]},
            {"name": "up_p",     "op_type": "MatMul", "inputs": ["pn", "w_up_proj"], "outputs": ["u"]},
            {"name": "down_p",   "op_type": "MatMul", "inputs": ["sw", "w_down_proj"], "outputs": ["y_out"]},
        ]
        write_onnx_model(out_p, "llama_gqa_block", nodes, inits, [("x_in", [64, 128])], [("y_out", [64, 128])])

    print(f"[APEX-CC] Exported real binary ONNX ({args.kind}) -> {out_p} ({out_p.stat().st_size:,} bytes)")


# ---------------------------------------------------------------------------
# Inspect Command
# ---------------------------------------------------------------------------
def cmd_inspect(args: argparse.Namespace) -> None:
    model_dict, inits = load_onnx_model(args.model)
    graph = build_apex_graph(model_dict, inits)
    print("=" * 88)
    print(f" [APEX-CC INSPECT] {args.model} | Graph={graph.name}")
    print(f" Inputs={graph.inputs} | Outputs={graph.outputs}")
    print(f" Ops (after fusion)={len(graph.nodes)} | Params={graph.total_params:,} | FLOPs={graph.total_flops:,}")
    print("-" * 88)
    for nd in graph.nodes:
        f_tag = f" [fused:{'+'.join(nd.fused_from)}]" if nd.fused_from else ""
        print(f"  {nd.name:<18} | {nd.op_type:<26} | M={nd.m:<4} N={nd.n:<4} K={nd.k:<4}{f_tag}")
    print("-" * 88)
    print(f"  {'Weight Tensor':<22} | {'Shape':<14} | {'Role':<17} | {'Outlier':>7} | {'Score':>6}")
    print("  " + "-" * 78)
    for t in graph.tensors.values():
        if not t.is_weight:
            continue
        out_r, _, score = _sensitivity_score(t.data)
        print(f"  {t.name:<22} | {str(t.shape):<14} | {t.role:<17} | {out_r:7.2f} | {score:6.2f}")
    print("=" * 88)


# ---------------------------------------------------------------------------
# Firmware Codegen, Cross-Compile & RTL Co-Sim
# ---------------------------------------------------------------------------
def _emit_app_c_and_makefile(out_dir: pathlib.Path, model_name: str, policy: str) -> None:
    app_c = f"""// AUTO-GENERATED by APEX-CC Pass 5 (model={model_name}, policy={policy})
#include <stdint.h>
#include "apex_runtime.h"
#include "model_cmd.h"

static apex_cmd_256_t g_ring_naive[64];
static apex_cmd_256_t g_ring_opt[64];
static apex_cmd_256_t g_ring_dec[64];

int main(void) {{
    uint32_t n_naive = build_mlir_naive_ring(g_ring_naive);
    uint32_t n_opt   = build_mlir_opt_ring(g_ring_opt);
    uint32_t n_dec   = build_mlir_decode_opt_ring(g_ring_dec);

    uint32_t cyc_naive = apex_rt_run_ring(g_ring_naive, n_naive, 1U);
    uint32_t cyc_opt   = apex_rt_run_ring(g_ring_opt,   n_opt,   2U);
    uint32_t cyc_dec   = apex_rt_run_ring(g_ring_dec,   n_dec,   3U);

    apex_rt_finish(cyc_naive, cyc_opt, cyc_dec, n_opt);
    return 0;
}}
"""
    (out_dir / "app_main.c").write_text(app_c, encoding="utf-8")

    sw_dir = (REPO_ROOT / "sw").resolve()
    mk = f"""RISCV_PREFIX ?= riscv64-unknown-elf-
CC      := $(RISCV_PREFIX)gcc
OBJCOPY := $(RISCV_PREFIX)objcopy
CFLAGS  := -march=rv32imc_zicsr -mabi=ilp32 -O2 -ffreestanding -nostdlib -nostartfiles -Wall -I. -I{sw_dir}/sdk -I{sw_dir}/hal
LDFLAGS := -T {sw_dir}/link.ld -nostdlib -Wl,--gc-sections

all: firmware.hex

firmware.hex: app_main.c model_cmd.h {sw_dir}/crt0.S
\t$(CC) $(CFLAGS) {sw_dir}/crt0.S app_main.c $(LDFLAGS) -o firmware.elf
\t$(OBJCOPY) -O binary firmware.elf firmware.bin
\tpython3 -c 'import struct; b=open("firmware.bin","rb").read(); b+=b"\\x00"*((4-len(b)%4)%4); open("firmware.hex","w").write("\\n".join(f"{{w:08x}}" for (w,) in struct.iter_unpack("<I",b))+"\\n")'
"""
    (out_dir / "Makefile").write_text(mk, encoding="utf-8")


def _build_firmware(out_dir: pathlib.Path) -> pathlib.Path:
    gcc = shutil.which("riscv32-unknown-elf-gcc") or shutil.which("riscv64-unknown-elf-gcc")
    if not gcc:
        raise RuntimeError("No RISC-V bare-metal GCC found in PATH")
    prefix = gcc[:-3]
    subprocess.run(["make", "-C", str(out_dir), f"RISCV_PREFIX={prefix}"], check=True)
    return out_dir / "firmware.hex"


def _sim_rtl(hex_path: pathlib.Path) -> dict[str, str | int | float]:
    sim_bin = REPO_ROOT / "obj_dir_upstream_v39" / "Vapex_magia_tile_wrapper"
    if not sim_bin.exists():
        raise FileNotFoundError(f"Verilator simulator not found: {sim_bin}")
    res = subprocess.run([str(sim_bin), "--hex", str(hex_path)], capture_output=True, text=True, check=True)
    out = res.stdout
    print(out.strip())
    m_n = re.search(r"ONNX Naive MLIR Lowering\s*:\s*(\d+)\s*cycles", out)
    m_o = re.search(r"v42 Full-Opt Prefill\s*:\s*(\d+)\s*cycles", out)
    m_d = re.search(r"v42 Decode M=4 \+ W2/W3\s*:\s*(\d+)\s*cycles", out)
    info: dict[str, str | int | float] = {"status": "PASS" if res.returncode == 0 else "FAIL"}
    if m_n:
        info["cyc_naive"] = int(m_n.group(1))
    if m_o:
        info["cyc_opt"] = int(m_o.group(1))
    if m_d:
        info["cyc_dec_opt"] = int(m_d.group(1))
    if "cyc_naive" in info and "cyc_opt" in info and info["cyc_opt"] > 0:
        info["opt_speedup_vs_naive"] = round(info["cyc_naive"] / info["cyc_opt"], 2)
    if "cyc_naive" in info and "cyc_dec_opt" in info and info["cyc_dec_opt"] > 0:
        info["dec_speedup_vs_naive"] = round(info["cyc_naive"] / info["cyc_dec_opt"], 2)
    return info


# ---------------------------------------------------------------------------
# Compile Command (5-Pass Pipeline)
# ---------------------------------------------------------------------------
def cmd_compile(args: argparse.Namespace) -> None:
    model_path = pathlib.Path(args.model)
    target_path = pathlib.Path(args.target)
    out_dir = pathlib.Path(args.out) if args.out else (REPO_ROOT / "build" / "compiled" / model_path.stem)
    out_dir.mkdir(parents=True, exist_ok=True)

    target = json.loads(target_path.read_text(encoding="utf-8"))

    # Pass 1: Ingest & Fuse
    model_dict, inits = load_onnx_model(model_path)
    graph = build_apex_graph(model_dict, inits)

    # Pass 2: Integrated Sensitivity-Aware BW Optimization (Weight + KV Sample Calibration)
    kv_calib_p = pathlib.Path(args.kv_calib) if args.kv_calib else None
    bw_report = run_bw_opt_pass(graph, target, out_dir, policy=args.policy, kv_calib_path=kv_calib_p)

    # Pass 3: SSOT Tile / Pod / NoC Partition & MLIR Emission
    mlir_path = out_dir / "model.mlir"
    part_report = run_tile_partition_pass(graph, target, mlir_path)

    # Pass 4: 4-Pass MLIR Scheduler & APEX-CMD Lowering
    cmd_hdr = out_dir / "model_cmd.h"
    subprocess.run(
        [sys.executable, str(REPO_ROOT / "compiler" / "apex_mlir_opt.py"), str(target_path), str(mlir_path), str(cmd_hdr)],
        check=True,
    )

    # Pass 5: Runtime App Codegen + Optional RV32 Build + RTL Co-Sim
    _emit_app_c_and_makefile(out_dir, graph.name, args.policy)
    fw_hex = None
    rtl_sim = None
    if args.build_fw or args.sim_rtl:
        fw_hex = str(_build_firmware(out_dir))
    if args.sim_rtl:
        rtl_sim = _sim_rtl(pathlib.Path(fw_hex))

    report = {
        "model": str(model_path),
        "graph_name": graph.name,
        "target_cfg": target.get("project"),
        "params": graph.total_params,
        "flops": graph.total_flops,
        "fused_ops": len(graph.nodes),
        "bw_opt": {k: v for k, v in bw_report.items() if k != "tensors"},
        "weight_formats": {t["name"]: f"{t['quant_fmt']} ({t['ratio']}x)" for t in bw_report["tensors"]},
        "partition": part_report,
        "cmd_header": str(cmd_hdr),
        "firmware_hex": fw_hex,
        "rtl_sim": rtl_sim,
    }
    (out_dir / "compile_report.json").write_text(json.dumps(report, indent=2), encoding="utf-8")

    print("=" * 92)
    print(f" [APEX-CC COMPILE DONE] {model_path.name} -> {out_dir}")
    print(f"   Target       : {target.get('project')} ({part_report['num_pods']} Pod / {part_report['total_tiles']} Tiles, NoC={part_report['noc_arch']})")
    print(f"   BW-Opt Pass  : policy={bw_report['policy']} | KV={bw_report['kv_policy']} | W-Ratio={bw_report['effective_weight_ratio']}x | xDMA Out={bw_report['xdma_max_internal_out_gbs']} GB/s ({bw_report['port_b_utilization_pct']}% of Port B)")
    kvc = bw_report.get("kv_calibration", {})
    if kvc:
        print(f"   KV Calib     : K={kvc['k_selected_fmt']} ({kvc['k_sqnr_db']}dB) | V={kvc['v_selected_fmt']} ({kvc['v_sqnr_db']}dB) | Pyramid={kvc['effective_kv_ratio']}x ({kvc['effective_kv_bits']}b) [{kvc['source']}]")
    print(f"   Weights Bin  : {bw_report['packed_bin']} ({bw_report['packed_total_bytes']:,} B / BF16 {bw_report['bf16_total_bytes']:,} B)")
    if rtl_sim:
        print(f"   RTL Co-Sim   : {rtl_sim.get('status')} | Naive={rtl_sim.get('cyc_naive')}c -> Opt={rtl_sim.get('cyc_opt')}c ({rtl_sim.get('opt_speedup_vs_naive')}x) | DecOpt={rtl_sim.get('cyc_dec_opt')}c ({rtl_sim.get('dec_speedup_vs_naive')}x)")
    print("=" * 92)


def main() -> None:
    ap = argparse.ArgumentParser(prog="apex-cc", description="APEX-LLM v51 Multi-Pass ONNX Compiler & SW SDK")
    sub = ap.add_subparsers(dest="cmd", required=True)

    p_exp = sub.add_parser("export-sample", help="Export real binary .onnx sample model")
    p_exp.add_argument("--kind", choices=["mlp", "transformer"], default="transformer")
    p_exp.add_argument("--out", required=True)
    p_exp.set_defaults(func=cmd_export_sample)

    p_ins = sub.add_parser("inspect", help="Inspect ONNX graph, shapes & weight sensitivity")
    p_ins.add_argument("model")
    p_ins.set_defaults(func=cmd_inspect)

    p_cmp = sub.add_parser("compile", help="Compile arbitrary ONNX model to APEX MLIR + Packed Weights + FW")
    p_cmp.add_argument("model")
    p_cmp.add_argument("--target", default=str(REPO_ROOT / "build" / "apex_compiler_target.json"))
    p_cmp.add_argument("--policy", choices=["bf16", "high_acc", "balanced", "max_bw", "auto"], default="balanced")
    p_cmp.add_argument("--kv-calib", default=None, help="Optional .npz containing real K and V calibration tensors")
    p_cmp.add_argument("--out", default=None)
    p_cmp.add_argument("--build-fw", action="store_true", help="Cross-compile RV32IMC bare-metal firmware")
    p_cmp.add_argument("--sim-rtl", action="store_true", help="Run compiled firmware on Verilator Dual-CV32E40X RTL")
    p_cmp.set_defaults(func=cmd_compile)

    args = ap.parse_args()
    args.func(args)


if __name__ == "__main__":
    main()
