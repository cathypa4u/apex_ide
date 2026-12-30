#!/usr/bin/env bash
# =============================================================================
# APEX-LLM v39 Safe Workspace Update Script
#   Updates project sources from a release ZIP while preserving:
#     - third_party/gvsoc, third_party/tools, third_party/MAGIA, spatz, FlooNoC, snax_cluster
#     - .bender/ cache & env_apex.sh
# Usage:
#   bash scripts/safe_update.sh ../apex_magia_snax_ide_v11_unified-v39_fix2.zip
# =============================================================================
set -euo pipefail

if [ $# -lt 1 ]; then
  echo "Usage: bash scripts/safe_update.sh <path_to_release.zip>"
  exit 1
fi

ZIP_FILE="$(realpath "$1")"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PARENT_DIR="$(dirname "$ROOT_DIR")"

if [ ! -f "$ZIP_FILE" ]; then
  echo "[ERROR] ZIP file not found: $ZIP_FILE"
  exit 1
fi

echo "[SAFE-UPDATE] Preserving third_party/ (except bundled cv32e40x), .bender/, env_apex.sh..."
rm -rf "${ROOT_DIR}/rtl" "${ROOT_DIR}/sw" "${ROOT_DIR}/bench" "${ROOT_DIR}/tb" \
       "${ROOT_DIR}/configs" "${ROOT_DIR}/syn" "${ROOT_DIR}/gvsoc" \
       "${ROOT_DIR}/obj_dir_"* "${ROOT_DIR}/build/fw_"*

echo "[SAFE-UPDATE] Extracting $(basename "$ZIP_FILE") into ${PARENT_DIR}..."
unzip -oq "$ZIP_FILE" -d "$PARENT_DIR"

echo "[SAFE-UPDATE] Re-applying deterministic CV32E40X patch & regenerating SSOT RTL..."
cd "$ROOT_DIR"
bash scripts/apply_patches.sh
python3 scripts/gen_arch_headers.py arch_spec.yaml
python3 scripts/gen_tile_rtl.py arch_spec.yaml
echo "[SAFE-UPDATE] Done! Existing GVSoC & .bender upstream caches were preserved."
