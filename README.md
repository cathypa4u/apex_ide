# APEX-LLM v47 Unified Tile & Multi-Tile IDE (`apex_magia_snax_ide_v11`)

Config-driven **1 GHz** Dual-CV32E40X NPU Tile & 2D Mesh integrated development environment:
- **Tile Shared I-Cache (`rtl/ctrl/apex_shared_icache.sv`):** Owned by the Tile (`tile.shared_icache_kb: 16`, 2-Bank), shared between **Core 0 (Tile Main CV32E40X)** and **Core 1 (RVV-CC Dedicated CV32E40X L0 miss refill)**.
- **RVV-CC Core Complex (`rtl/ctrl/apex_rvv_cc_core.sv` + `apex_cvxif_spatz_adapter.sv`):** Dedicated 2nd `cv32e40x_core` (`X_EXT=1`) + **1 KB Local L0 I-Buffer** (`rvv_cc.l0_ibuf_bytes: 1024`) + **CV-X-IF → Spatz VPU Adapter** (16-entry Decoupled Issue Queue, 1-Cycle `vsetvl` Fast-Path, 1-Stage 1 GHz Reg-Slice, FP64 excluded).
- **APEX-CMD v39 4-Way Split-Queue OoO Controller:** 256-bit `Envelope + Payload` Macro-ISA, 4 independent Per-FU Split Queues (zero HoL Blocking), 8-Slot Named Hardware Barriers (`BAR[0..7]`), and 4-Way Parallel FU Socket Commit.
- **4 Standardized FU Socket Wrappers (`rtl/ctrl/apex_fu_socket_pkg.sv`):** `APEX_GEMM` (Block-DPE 16.38 TOPS + Port A/B Micro-Reshuffler), `APEX_XDMA` (11-Fmt MXFP + Macro 2D), `APEX_VPU_SSR` (Mode-B SSR + Micro-Reshuffler + 4-Bank LUT-SFU + Fused Epilogue), `APEX_RVV_CC` (Mode-A Standard RVV 1.0, No FP64).
- **SSOT Full-Tile RTL Template Generator (`scripts/gen_tile_rtl.py`):** Generates both `rtl/apex_hybrid_tile_top.sv` (Data Plane) and `rtl/apex_hybrid_tile_upstream_top.sv` (Control Plane Dual-CV32 + Shared I-Cache) plus `build/apex_compiler_target.json` directly from `arch_spec.yaml`.


## Initial Environment Setup (Fresh Workspace)
```bash
make setup-all             # Install EDA tools (Verilator, Yosys, Bender), RISC-V GCC, and build GVSoC
source env_apex.sh         # Load Bender / GVSoC PATH & PYTHONPATH
make bootstrap             # Clone upstream HW repos (MAGIA, Spatz, FlooNoC, etc.) & apply CV32E40X patch
make check-env             # Verify all tools are ready
```

## Safe Workspace Update (Preserves GVSoC & `.bender/` Cache)
```bash
bash scripts/safe_update.sh ../apex_magia_snax_ide_v11_unified-v47_arch_final.zip
```

## Quick Verification Commands (WSL2)
```bash
make validate-cfg-all      # Validate all 3 DPE presets & regenerate Data/Control Plane RTL + compiler JSON
make sim-cvxif-v39         # CV-X-IF -> Spatz Adapter unit test (1-cyc vsetvl, FP64 reject, 16-entry IQ)
make sim-rvv-cc-v39        # RVV-CC 1KB L0 I-Buffer + Shared I-Cache preload unit test
make sim-cmd-v38           # 4-Lane Split-Queue Fetcher + Dynamic Sequencer unit test
make sw-full-layer         # 1-Tile Real Dual-CV32 + Shared I-Cache Full-Layer Prefill/Decode + PagedKV/MoE
make sw-rvv-cc-mixed       # 1-Tile Real CV32E40X Mode-A RVV-CC || Mode-B VPU Concurrent
make sw-rvv-cc-e2e         # Real Dual-CV32E40X RVV 1.0 Binary E2E (SAXPY, RoPE+LUT, GEMM||xDMA||RVV)
make sw-ventaglio-bench    # Ventaglio ON vs OFF Sparse SpMM/Attn SW Benchmark (Real CV32 RTL)
make synth-ventaglio-compare # Yosys Area/GE Overhead Comparison (VENTAGLIO_EN=0 vs 1)
make onnx-e2e-verify       # Real ONNX Full-Layer Accuracy (CosSim > 0.999) & DRAM BW
make sim-base-bridge-v47   # Central Base Register Bank BASE[0..7] Race-Free Unit Test
make sw-prod-pic-e2e       # v47 PIC Multi-Layer Ring + WeightSeg + Dynamic PagedKV PTE
make sw-onnx-mlir-e2e      # ONNX->MLIR 4-Pass Opt vs Naive on Real Dual-CV32E40X RTL
make sim-mesh-4tile-sw     # 4-Tile (2x2 Mesh, 65.54 TOPS) Real CV32E40X + FractalSync
```
