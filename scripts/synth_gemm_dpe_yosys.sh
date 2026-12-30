#!/usr/bin/env bash
set -euo pipefail
mkdir -p syn/work
if ! command -v yosys >/dev/null 2>&1; then
  echo "[WARN] yosys not found in PATH. Install via: sudo apt-get install yosys"
  exit 0
fi
echo "[YOSYS] Synthesizing Single Block DPE Unit: apex_blk_dpe_unit (4x32x8)..."
yosys -q -p "read_verilog -sv rtl/gemm/apex_blk_dpe_unit.sv; hierarchy -check -top apex_blk_dpe_unit; proc; opt; tee -o syn/work/stat_blk_dpe_unit.txt stat"
cat syn/work/stat_blk_dpe_unit.txt

echo "[YOSYS] Synthesizing 8-Block Array: apex_gemm_dpe_array (N=8, 16.38 TOPS)..."
yosys -q -p "read_verilog -sv rtl/gemm/apex_blk_dpe_unit.sv rtl/gemm/apex_gemm_dpe_array.sv; chparam -set N_BLK 8 -set ACT_STAT_CYC 8 apex_gemm_dpe_array; hierarchy -check -top apex_gemm_dpe_array; proc; opt; tee -o syn/work/stat_dpe_array_8blk.txt stat"
cat syn/work/stat_dpe_array_8blk.txt
echo "[YOSYS] Done. Reports saved in syn/work/stat_*.txt"
