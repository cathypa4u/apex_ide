#!/usr/bin/env bash
# =============================================================================
# APEX-LLM v49: Strict Pre-Compile Upstream IP Gatekeeper
#   1. Checks all required Upstream IPs (Disk + Flist + RTL Binding).
#   2. If any IP/flist is missing, automatically runs `scripts/bootstrap_env.sh`.
#   3. Re-verifies ALL required IPs. If ANY IP is still missing or unbound,
#      aborts with exit 1 so Verilator compile & simulation CANNOT proceed.
# =============================================================================
set -euo pipefail

if ! python3 scripts/verify_upstream_bindings.py; then
  echo "[GATE] Missing/stale upstream IP detected -> running scripts/bootstrap_env.sh..."
  bash scripts/bootstrap_env.sh
  echo "[GATE] Re-verifying ALL upstream IP bindings after bootstrap..."
  python3 scripts/verify_upstream_bindings.py
fi
