#!/usr/bin/env bash
set -euo pipefail

echo "============================================================================="
echo " APEX-LLM v26 3-Zone, Multi-Tile & Configurable Block-DPE Verification Suite"
echo "============================================================================="

echo "[1/8] SSOT Config Validation (All 7 YAML Presets + Auto TCDM Port Width)..."
make validate-cfg-all

echo "[2/8] Host g++ Unit Test: GVSoC C++ MMIO Model (Zero-Hang bit12 + AXI4)..."
make test-mmio-unit

echo "[3/8] Zone C RTL Bench: Block-DPE 8x(4x32x8) [16.38 TOPS] + Dual-Mode..."
make sim-gemm-dpe-8blk

echo "[4/8] Zone C RTL Bench: Block-DPE 16x(4x32x8) [32.77 TOPS, head_dim=128]..."
make sim-gemm-dpe-16blk

echo "[5/8] Zone B RTL Bench: Spatz-CC Multi-Lane HCI <-> 1024-bit Wide Adapter..."
make sim-vpu-adapter

echo "[6/8] Zone B/C RTL Bench: APEX xDMA + iDMA-Grade AXI4 Burst Mover (4KB Split + WB)..."
make sim-xdma-axi4

echo "[7/8] Zone A/B/C 1-Tile Full-Load & APEX-VPU Mixed Co-Sim..."
make sw-sim
make sw-spatz-mixed

echo "[8/8] Zone A Multi-Tile 2x2 Mesh Verilator Co-Sim (4 Tiles + FractalSync)..."
make sim-mesh-2x2

echo "============================================================================="
echo " [ALL 8/8 PASS] APEX-LLM v26 Unified Baseline Verified!"
echo " Next: Run 'make bench-dpe-ppa', 'make synth-gemm-dpe', 'make sw-gvsoc-cpp'."
echo "============================================================================="
