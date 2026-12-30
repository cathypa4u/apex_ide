#!/usr/bin/env bash
# =============================================================================
# APEX-LLM v40: Ventaglio Area & Gate-Equivalent (GE) Overhead Comparison (Yosys)
#   Synthesizes:
#     1) apex_ventaglio_sparse_unit standalone (NUM_STREAMS=2, IDX_DEPTH=16)
#     2) apex_rvv_cc_core with VENTAGLIO_EN=0 (Baseline)
#     3) apex_rvv_cc_core with VENTAGLIO_EN=1 (Ventaglio Enabled)
# =============================================================================
set -euo pipefail
mkdir -p syn/work

echo "======================================================================="
echo " [YOSYS PPA] Ventaglio Sparse Extension Area Overhead Analysis (v40_final, flattened)"
echo "======================================================================="

python3 scripts/gen_arch_headers.py configs/tile_16tops_dpe_ventaglio.yaml >/dev/null

yosys -q -p "read_verilog -sv rtl/ctrl/apex_ventaglio_sparse_unit.sv; hierarchy -check -top apex_ventaglio_sparse_unit; flatten; proc; opt; fsm; opt; memory; opt; techmap; opt; abc -g NAND; opt; tee -o syn/work/stat_vent_unit.txt stat"

yosys -q -p "read_verilog -sv rtl/ctrl/apex_cvxif_spatz_adapter.sv rtl/ctrl/apex_ventaglio_sparse_unit.sv rtl/ctrl/apex_rvv_cc_core.sv; chparam -set L0_IBUF_BYTES 64 -set MAX_UKERNELS 8 -set VENTAGLIO_EN 0 apex_rvv_cc_core; hierarchy -check -top apex_rvv_cc_core; flatten; proc; opt; fsm; opt; memory; opt; techmap; opt; abc -g NAND; opt; tee -o syn/work/stat_rvv_vent0.txt stat"

yosys -q -p "read_verilog -sv rtl/ctrl/apex_cvxif_spatz_adapter.sv rtl/ctrl/apex_ventaglio_sparse_unit.sv rtl/ctrl/apex_rvv_cc_core.sv; chparam -set L0_IBUF_BYTES 64 -set MAX_UKERNELS 8 -set VENTAGLIO_EN 1 apex_rvv_cc_core; hierarchy -check -top apex_rvv_cc_core; flatten; proc; opt; fsm; opt; memory; opt; techmap; opt; abc -g NAND; opt; tee -o syn/work/stat_rvv_vent1.txt stat"

python3 - <<'PY'
import re, pathlib

def parse_stat(path):
    txt = pathlib.Path(path).read_text(encoding="utf-8")
    cells = int(re.search(r"Number of cells:\s+(\d+)", txt).group(1))
    ffs = sum(int(m.group(1)) for m in re.finditer(r"\$_DFF\w*\s+(\d+)", txt))
    nands = sum(int(m.group(1)) for m in re.finditer(r"\$_NAND_\s+(\d+)", txt))
    nots  = sum(int(m.group(1)) for m in re.finditer(r"\$_NOT_\s+(\d+)", txt))
    # Standard CMOS 2-input NAND Gate Equivalents: DFF ~ 6 GE, NAND ~ 1 GE, NOT ~ 0.5 GE
    ge = ffs * 6.0 + nands * 1.0 + nots * 0.5 + max(0, cells - ffs - nands - nots) * 1.5
    return cells, ffs, ge

u_c, u_ff, u_ge = parse_stat("syn/work/stat_vent_unit.txt")
b_c, b_ff, b_ge = parse_stat("syn/work/stat_rvv_vent0.txt")
v_c, v_ff, v_ge = parse_stat("syn/work/stat_rvv_vent1.txt")
d_ge = v_ge - b_ge
tile_ge = 2200000.0 # ~2.2 MGE reference 16.38 TOPS APEX Tile (GEMM+TCDM+VPU+xDMA+DualCV32)

print(f"  Module / Config                    |  Cells  |   FFs   |  Est. GE   | Delta GE")
print(f"  -----------------------------------+---------+---------+------------+----------")
print(f"  apex_ventaglio_sparse_unit (2-str) | {u_c:7d} | {u_ff:7d} | {u_ge:8.0f} GE | (standalone)")
print(f"  apex_rvv_cc_core (VENTAGLIO_EN=0)  | {b_c:7d} | {b_ff:7d} | {b_ge:8.0f} GE | baseline")
print(f"  apex_rvv_cc_core (VENTAGLIO_EN=1)  | {v_c:7d} | {v_ff:7d} | {v_ge:8.0f} GE | +{d_ge:.0f} GE (+{100.0*d_ge/max(b_ge,1):.1f}%)")
print(f"  -----------------------------------+---------+---------+------------+----------")
print(f"  Full 16.38 TOPS Tile Overhead      : +{d_ge/1000.0:.2f} kGE / 2,200 kGE = +{100.0*d_ge/tile_ge:.3f}% (negligible!)")
print("=======================================================================")
PY

# Restore default arch_spec.yaml headers
python3 scripts/gen_arch_headers.py arch_spec.yaml >/dev/null
