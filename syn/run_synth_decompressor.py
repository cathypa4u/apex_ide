"""Unified Yosys Synthesis Area Sweep for v3 11-Format AXI-Stream Decompressor (256b vs 512b)."""
import argparse, os, re, shutil, subprocess

def run_ys(tag: str, srcs: str, top: str, chparam_line: str, lib_path: str, out_dir: str):
    ys_path = os.path.join(out_dir, f"synth_{tag}.ys")
    log_path = os.path.join(out_dir, f"synth_{tag}.log")
    ys_script = f"""
read_verilog -sv {srcs}
{chparam_line}
hierarchy -check -top {top}
flatten; proc; opt; fsm; opt; memory; opt
techmap; opt
dfflibmap -liberty {lib_path}
abc -liberty {lib_path}
clean -purge
stat -liberty {lib_path}
"""
    with open(ys_path, "w") as f: f.write(ys_script.strip() + "\n")
    proc = subprocess.run(["yosys", "-s", ys_path], capture_output=True, text=True)
    with open(log_path, "w") as f: f.write(proc.stdout + "\n" + proc.stderr)
    if proc.returncode != 0: raise RuntimeError(f"Yosys failed for {tag}. Check {log_path}")
    out = proc.stdout
    m_area = re.search(r"Chip area for module.*:\s+([0-9.]+)", out)
    dff_cnt = sum(int(m.group(2)) for line in out.splitlines() if (m := re.match(r"\s+(DFF\w*|sky130_fd_sc_hd__df\w*)\s+(\d+)", line)))
    return {"dffs": dff_cnt, "area_ge": float(m_area.group(1)) if m_area else 0.0}

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--lib", type=str, default="syn/cmos_cells.lib")
    parser.add_argument("--axi_widths", type=int, nargs="+", default=[256, 512])
    args = parser.parse_args()
    if not shutil.which("yosys"):
        print("[ERROR] 'yosys' not found. Install via: sudo apt install -y yosys"); return
    out_dir = "syn/reports/decompressor"; os.makedirs(out_dir, exist_ok=True)

    d = "rtl/decompressor"
    cluster_srcs = f"{d}/axi_dma_rr_fetcher.sv {d}/elastic_fifo.sv {d}/switchable_weight_canon_core.sv {d}/blk_meta_delta_dec.sv {d}/decoder_cluster_top.sv {d}/axi_decoder_cluster_top.sv"

    print("=" * 116)
    print(f"{'Module / Scalable Array':<30} | {'AXI_W':>5} | {'Ways':>4} | {'DFFs':>7} | {'Area (kGE)':>10} | {'Est.7nm(mm2)':>12} | {'1GHz AXI In BW':>16}")
    print("-" * 116)
    for aw in args.axi_widths:
        dma = run_ys(f"axi_dma_rr_fetcher_32w_{aw}b", f"{d}/axi_dma_rr_fetcher.sv",
                     "axi_dma_rr_fetcher", f"chparam -set CLUSTER_WAYS 32 -set AXI_DATA_W {aw} axi_dma_rr_fetcher", args.lib, out_dir)
        c32 = run_ys(f"axi_decoder_cluster_32w_{aw}b", cluster_srcs,
                     "axi_decoder_cluster_top", f"chparam -set CLUSTER_WAYS 32 -set AXI_DATA_W {aw} -set FIFO_ADDR_W 2 axi_decoder_cluster_top", args.lib, out_dir)
        rows = [
            (f"axi_dma_rr_fetcher ({aw}b)", aw,  32, dma["area_ge"],     dma["dffs"]),
            (f"1x32w AXI Cluster ({aw}b)",  aw,  32, c32["area_ge"],     c32["dffs"]),
            (f"2x32w AXI Array (64w)",      aw,  64, c32["area_ge"] * 2, c32["dffs"] * 2),
            (f"4x32w AXI Array (128w)",     aw, 128, c32["area_ge"] * 4, c32["dffs"] * 4),
            (f"8x32w AXI Array (256w)",     aw, 256, c32["area_ge"] * 8, c32["dffs"] * 8),
        ]
        for name, a_w, w, ge, dff in rows:
            axi_bw = (w // 32) * a_w
            print(f"{name:<30} | {a_w:4d}b | {w:4d} | {dff:7d} | {ge/1000.0:10.2f} | {(ge*0.075)/1e6:12.5f} | {axi_bw:10d} Gbps")
        print("-" * 116)

if __name__ == "__main__":
    main()
