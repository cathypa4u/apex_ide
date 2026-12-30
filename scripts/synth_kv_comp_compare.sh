#!/usr/bin/env bash
# =============================================================================
# APEX-LLM v43: KV-Cache Mixed Compressor Yosys Flattened Area Overhead
#   Compares:
#     1) apex_kv_compressor (TIER1_EN=1, TIER2_EN=0) — Tier 1 Inline 7-Format
#     2) apex_kv_compressor (TIER1_EN=1, TIER2_EN=1) — Tier 1 + Tier 2 Adaptive
# =============================================================================
set -euo pipefail
mkdir -p syn/work

echo "======================================================================="
echo " [YOSYS PPA] Mixed-Format KV Compressor Area Overhead (v43, flattened)"
echo "======================================================================="

yosys -q -p "read_verilog -sv rtl/ctrl/apex_kv_compressor.sv; chparam -set TIER1_EN 1 -set TIER2_EN 0 apex_kv_compressor; hierarchy -check -top apex_kv_compressor; flatten; proc; opt; fsm; opt; memory; opt; techmap; opt; abc -g NAND; opt; tee -o syn/work/stat_kv_t1.txt stat"

yosys -q -p "read_verilog -sv rtl/ctrl/apex_kv_compressor.sv; chparam -set TIER1_EN 1 -set TIER2_EN 1 apex_kv_compressor; hierarchy -check -top apex_kv_compressor; flatten; proc; opt; fsm; opt; memory; opt; techmap; opt; abc -g NAND; opt; tee -o syn/work/stat_kv_t12.txt stat"

python3 - <<'PY'
import re, pathlib

def parse_stat(path):
    txt = pathlib.Path(path).read_text(encoding="utf-8")
    cells = int(re.search(r"Number of cells:\s+(\d+)", txt).group(1))
    ffs = sum(int(m.group(1)) for m in re.finditer(r"\$_DFF\w*\s+(\d+)", txt))
    nands = sum(int(m.group(1)) for m in re.finditer(r"\$_NAND_\s+(\d+)", txt))
    nots  = sum(int(m.group(1)) for m in re.finditer(r"\$_NOT_\s+(\d+)", txt))
    ge = ffs * 6.0 + nands * 1.0 + nots * 0.5 + max(0, cells - ffs - nands - nots) * 1.5
    return cells, ffs, ge

c1, f1, g1 = parse_stat("syn/work/stat_kv_t1.txt")
c2, f2, g2 = parse_stat("syn/work/stat_kv_t12.txt")
tile_ge = 2200000.0

print(f"  KV Compressor Config               |  Cells  |   FFs   |  Est. GE   | % of 2.2MGE Tile")
print(f"  -----------------------------------+---------+---------+------------+-----------------")
print(f"  Tier 1 Only (7-Fmt MXFP+KIVI)      | {c1:7d} | {f1:7d} | {g1:8.0f} GE | {100.0*g1/tile_ge:6.3f}%")
print(f"  Tier 1 + Tier 2 (Adaptive Policy)  | {c2:7d} | {f2:7d} | {g2:8.0f} GE | {100.0*g2/tile_ge:6.3f}%")
print(f"  Tier 2 Incremental Delta           | {c2-c1:+7d} | {f2-f1:+7d} | {g2-g1:+8.0f} GE | {100.0*(g2-g1)/tile_ge:+6.3f}%")
print("=======================================================================")
PY
