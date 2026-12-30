#!/usr/bin/env python3
import os, re, sys
def patch_blk(path, pats):
    if not os.path.exists(path): return
    with open(path, "r", encoding="utf-8") as f: t = f.read()
    m = re.search(r"always_ff\s*@\s*\([^)]+\)", t)
    if not m: return
    hdr = m.group(0)
    rm = re.search(r"negedge\s+(\w+)", hdr)
    rst = rm.group(1) if rm else None
    for pat in pats:
        t = re.sub(pat, lambda x: f"{hdr} if (!{rst}) {x.group(1)} <= {x.group(2)}; else {x.group(1)} <= {x.group(2)};" if rst else f"{hdr} {x.group(1)} <= {x.group(2)};", t)
    with open(path, "w", encoding="utf-8") as f: f.write(t)

def main():
    d = sys.argv[1] if len(sys.argv) > 1 else "third_party/cv32e40x"
    if not os.path.isdir(d): print(f"[SKIP] {d} not cloned yet."); return
    patch_blk(f"{d}/rtl/cv32e40x_csr.sv", [r"assign\s+(rdata_q\[[^\]]+\])\s*=\s*([^;]+);"])
    patch_blk(f"{d}/rtl/cv32e40x_cs_registers.sv", [
        r"assign\s+(mhpmcounter_q\[[^\]]+\])\s*=\s*([^;]+);",
        r"assign\s+(mhpmevent_q\[[^\]]+\](?:\[[^\]]+\])?)\s*=\s*([^;]+);",
        r"assign\s+(hpm_events\[[^\]]+\])\s*=\s*([^;]+);"
    ])
    os.makedirs("build", exist_ok=True)
    mf = f"{d}/cv32e40x_manifest.flist"
    if os.path.exists(mf):
        with open(mf, "r", encoding="utf-8") as fi, open("build/cv32e40x_rtl_only.flist", "w", encoding="utf-8") as fo:
            for l in fi:
                if "bhv/" not in l and "sva/" not in l: fo.write(l)
            fo.write(f"{d}/bhv/cv32e40x_sim_clock_gate.sv\n")
    print("[PATCH][cv32e40x] Verilator compatibility patch applied.")
if __name__ == "__main__": main()
