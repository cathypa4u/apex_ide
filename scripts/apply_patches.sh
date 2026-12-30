#!/usr/bin/env bash
set -euo pipefail
# Wrapper-First Policy (v11-v8):
#   - spatz_vpu (NO-FP64, VLEN/DLEN) & MAGIA (RedMulE replacement, FlooNoC/FractalSync)
#     are integrated via non-invasive wrappers in rtl/wrappers/ (ZERO fragile regex patches).
#   - Only minimal deterministic Verilator lint patch is applied to cv32e40x.
python3 patches/cv32e40x/patch_cv32e40x_verilator.py third_party/cv32e40x
python3 patches/fractal_sync/patch_fractal_sync_verilator.py
echo "[OK] Wrapper-First policy active: deterministic Verilator patches applied (cv32e40x, fractal_sync)."
