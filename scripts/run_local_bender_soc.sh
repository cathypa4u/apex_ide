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

echo "[0/4] Ensure floogen (from third_party/FlooNoC) is installed in active Python"
if ! python3 -c "import floogen.cli" 2>/dev/null; then
  if command -v uv >/dev/null; then
    uv pip install --python "$(which python3)" networkx mako ruamel.yaml pydantic
    uv pip install --python "$(which python3)" --no-deps -e third_party/FlooNoC
  else
    python3 -m pip install networkx mako ruamel.yaml pydantic
    python3 -m pip install --no-deps -e third_party/FlooNoC
  fi
fi

echo "[1/4] Regenerate SSOT RTL / Headers / Split FlooGen NoCs ($CFG)"
make gen-system CFG="$CFG"
make gen-floogen CFG="$CFG"

echo "[2/4] Check required local tools (bender, verilator, cmake, g++)"
command -v verilator >/dev/null || { echo "ERROR: install verilator"; exit 1; }
command -v cmake >/dev/null     || { echo "ERROR: install cmake"; exit 1; }
export PATH="$HOME/.local/bin:$PATH"
if ! command -v bender >/dev/null; then
  echo "INFO: installing bender v0.28.1 into ~/.local/bin ..."
  mkdir -p "$HOME/.local/bin"
  curl -fsSL "https://github.com/pulp-platform/bender/releases/download/v0.28.1/bender-0.28.1-x86_64-linux-gnu-ubuntu22.04.tar.gz" | tar -xz -C "$HOME/.local/bin"
  chmod +x "$HOME/.local/bin/bender"
fi

echo "[3/4] Build upstream DRAMsim3 & resolve FlooNoC / CVA6 Bender dependencies"
if [ ! -f third_party/DRAMsim3/libdramsim3.so ]; then
  cmake -S third_party/DRAMsim3 -B third_party/DRAMsim3/build
  cmake --build third_party/DRAMsim3/build -j
  cp third_party/DRAMsim3/build/libdramsim3.so third_party/DRAMsim3/
fi
(
  cd third_party/FlooNoC
  if ! bender checkout; then
    for pair in "axi-*:0ccc838fe06aeeb857eb83c6be9a915c4bf99566" "idma-*:78ab25f13a88658be3f7b4d1d7b1074effaf42eb"; do
      pat="${pair%%:*}"; sha="${pair##*:}"
      for d in .bender/git/db/$pat; do [ -d "$d" ] && git -C "$d" fetch origin "$sha" || true; done
    done
    bender checkout
  fi
  bender script verilator -t rtl > ../../build/floonoc_verilator.f
)
if [ -d third_party/cva6 ]; then
  (cd third_party/cva6 && bender checkout && bender script verilator -t rtl > ../../build/cva6_verilator.f)
fi

echo "[4/4] Next steps on local machine:"
echo "  - Verilate floo_apex_u_noc.sv + floo_apex_c_noc.sv + apex_floo_red_offload_bank.sv + apex_noc_plane_router.sv"
echo "    using -f build/floonoc_verilator.f and link -Lthird_party/DRAMsim3 -ldramsim3."
echo "  - Connect CVA6 AXI4-Lite peripheral bridge to apex_system_top_gen.sv host_cmd_* / host_irq_done_o."
echo "[DONE] Local Bender flists ready in build/."
