#!/usr/bin/env bash
# =============================================================================
# APEX-LLM v48_fix3: STRICT Production Upstream IP Bootstrap (Zero Silent Fallback)
#   Downloads & checks out ALL required upstream IPs and generates flists:
#     - openhwgroup/cv32e40x  -> build/cv32e40x_rtl_only.flist
#     - pulp-platform/spatz_vpu + common_cells + fpnew -> build/spatz_vpu_rtl.flist
#     - pulp-platform/MAGIA, magia-sdk, FlooNoC, snax_cluster
#   HARD-FAILS (exit 1) if bender or any required upstream RTL/flist is missing!
# =============================================================================
set -euo pipefail
mkdir -p third_party build

clone_if_missing() {
  local name="$1" url="$2" branch="$3"
  if [ -d "third_party/$name/.git" ] || [ -f "third_party/$name/cv32e40x_manifest.flist" ]; then
    echo "[UPSTREAM OK] third_party/$name present."
  else
    echo "[CLONE] $name ($branch) from $url..."
    git clone --depth 1 -b "$branch" "$url" "third_party/$name"
  fi
}

echo "============================================================================="
echo " [APEX v48] STRICT Upstream IP Bootstrap (CV32E40X + Spatz VPU + Bender)"
echo "============================================================================="

clone_if_missing "cv32e40x"     "https://github.com/openhwgroup/cv32e40x.git"         "master"
clone_if_missing "spatz_vpu"    "https://github.com/pulp-platform/spatz_vpu.git"      "main"
clone_if_missing "MAGIA"        "https://github.com/pulp-platform/MAGIA.git"          "main"
clone_if_missing "magia-sdk"    "https://github.com/pulp-platform/magia-sdk.git"      "main"
clone_if_missing "FlooNoC"      "https://github.com/pulp-platform/FlooNoC.git"        "main"
clone_if_missing "snax_cluster" "https://github.com/KULeuven-MICAS/snax_cluster.git"  "main"

# Verify required upstream entry points exist
for req in "third_party/cv32e40x/rtl/cv32e40x_core.sv" "third_party/spatz_vpu/hw/src/spatz.sv"; do
  if [ ! -f "$req" ]; then
    echo "[FATAL] Required upstream RTL missing: $req"
    exit 1
  fi
done

# Deterministic Verilator/Yosys non-invasive patches (generates build/cv32e40x_rtl_only.flist)
bash scripts/apply_patches.sh
if [ ! -s "build/cv32e40x_rtl_only.flist" ]; then
  echo "[FATAL] build/cv32e40x_rtl_only.flist was not generated or is empty!"
  exit 1
fi

# Regenerate SSOT headers & tile RTL
python3 scripts/gen_arch_headers.py arch_spec.yaml
python3 scripts/gen_tile_rtl.py arch_spec.yaml

# STRICT Bender checkout & flist generation (NO silent fallback!)
if ! command -v bender >/dev/null 2>&1; then
  echo "[FATAL] 'bender' not found in PATH! Run 'make setup-env && source env_apex.sh' first."
  exit 1
fi

bender update
bender checkout
python3 patches/fractal_sync/patch_fractal_sync_verilator.py
bender script flist-plus -t rtl -t verilator -t spatz > build/apex_full_upstream_bender.flist
if [ ! -s "build/apex_full_upstream_bender.flist" ]; then
  echo "[FATAL] build/apex_full_upstream_bender.flist is empty!"
  exit 1
fi

python3 scripts/extract_spatz_flist.py build/apex_full_upstream_bender.flist build/spatz_vpu_rtl.flist
if [ ! -s "build/spatz_vpu_rtl.flist" ]; then
  echo "[FATAL] build/spatz_vpu_rtl.flist is empty! Check Bender.yml dependencies."
  exit 1
fi

echo "[UPSTREAM OK] Verified cv32e40x_rtl_only.flist + spatz_vpu_rtl.flist (ZERO fallback)."
