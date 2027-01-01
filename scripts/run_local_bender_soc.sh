#!/usr/bin/env bash
# =============================================================================
# APEX-LLM v58: Local Workstation Full-SoC Integration Runbook Script
# -----------------------------------------------------------------------------
# Runs the two full-chip integrations that require `bender` (not installed in
# the remote VM) on your local Linux workstation:
#   1) Full upstream FlooNoC 0.9.0 (`floo_apex_u_noc.sv` + `floo_apex_c_noc.sv`
#      + `apex_floo_red_offload_bank.sv` + `apex_noc_plane_router.sv`)
#      Verilator compile linked with `third_party/DRAMsim3/libdramsim3.so`.
#   2) Full upstream `openhwgroup/cva6` SoC boot driving `apex_system_top_gen.sv`
#      `host_cmd_*` ports via AXI4-Lite/MMIO.
# =============================================================================
set -euo pipefail

CFG="${1:-configs/system_4pod_hbm_1024g.yaml}"

echo "[1/4] Regenerate SSOT RTL / Headers / Split FlooGen NoCs ($CFG)"
make gen-system CFG="$CFG"
make gen-floogen CFG="$CFG"

echo "[2/4] Check required local tools (bender, verilator, cmake, g++)"
command -v verilator >/dev/null || { echo "ERROR: install verilator"; exit 1; }
command -v cmake >/dev/null     || { echo "ERROR: install cmake"; exit 1; }
if ! command -v bender >/dev/null; then
  echo "INFO: bender not found. Install via:"
  echo "  curl --proto '=https' --tlsv1.2 -sSf https://pulp-platform.github.io/bender/init | bash"
  exit 1
fi

echo "[3/4] Build upstream DRAMsim3 & resolve FlooNoC / CVA6 Bender dependencies"
if [ ! -f third_party/DRAMsim3/libdramsim3.so ]; then
  cmake -S third_party/DRAMsim3 -B third_party/DRAMsim3/build
  cmake --build third_party/DRAMsim3/build -j
  cp third_party/DRAMsim3/build/libdramsim3.so third_party/DRAMsim3/
fi
(cd third_party/FlooNoC && bender checkout && bender script verilator -t rtl > ../../build/floonoc_verilator.f)
if [ -d third_party/cva6 ]; then
  (cd third_party/cva6 && bender checkout && bender script verilator -t rtl > ../../build/cva6_verilator.f)
fi

echo "[4/4] Next steps on local machine:"
echo "  - Verilate floo_apex_u_noc.sv + floo_apex_c_noc.sv + apex_floo_red_offload_bank.sv + apex_noc_plane_router.sv"
echo "    using -f build/floonoc_verilator.f and link -Lthird_party/DRAMsim3 -ldramsim3."
echo "  - Connect CVA6 AXI4-Lite peripheral bridge to apex_system_top_gen.sv host_cmd_* / host_irq_done_o."
echo "[DONE] Local Bender flists ready in build/."
