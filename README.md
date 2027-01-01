# APEX-LLM v51 Unified Tile & Multi-Tile IDE (`apex_magia_snax_ide_v11`)

Config-driven **1 GHz** Dual-CV32E40X NPU Tile & 2D Mesh integrated development environment (**v51 Finalized Architecture**):
- **GEMM Scale-Up (`16×(4,32,8)` = `32.77 TOPS/Tile`, `131.07 TOPS` 4-Tile Pod @ 1 GHz):** Keeps existing TCDM topology (**8×512b SB = `4,096 b/cyc`**: `2 SB → 1,024b` for GEMM A, GEMM B, VPU/RVV-CC; `1 SB → 512b` for C-Drain, xDMA) and `512b` FlooNoC (`ACT_STAT_CYC=16`, `32 KiB` Ping-Pong Psum SRAM, `0.512 TOPS/(GB/s)`).
- **Unified `8u × 4u` Sign-Magnitude Mantissa/INT DPE (`rtl/gemm/apex_blk_dpe_unit.sv`):** Supports all cross-format combinations (`MXFP4/6/8`, `ZP_INT4/6/8`, `BF16`, legacy signed `INT8×INT4`) with 1-pass primary ops (`MXFP8×MXFP4`, `MXFP8×ZP_INT4`, `ZP_INT8×ZP_INT4`), 2-level hierarchical micro-exponent alignment (`19b → 21b`) with 3-level balanced max/adder trees, Zero-Point factoring, operand isolation, and dual INT32/FP32 Psum SRAM accumulation. **Yosys `1×32×1`: `46.32 kGE` (`31,443` cells, `-7.1%` vs serial loop), techmap `LTP=174`** (for physical 1 GHz closure, split S1 into `S1a: mul+gmax` / `S1b: align+add`).
- **Fixed-Length Fast Decompressor (`rtl/apex_mxfp11_decompressor.sv`, Zero-Huffman):** Replaces the 32-way Huffman cluster (`~306.4 kGE`, ABC NAND `LTP=103–128`) with a 2-stage **3:4 Fixed Gearbox** (`Dense 4b/6b/8b`, `4b 3b-Palette`, `6b→8b 0-cycle Up-Cast`, `8b/BF16 Block-Exp Index`) + **double-beat `1024b` Bypass #1 packer** (**`52.50 kGE`, `-82.9%` area, `LTP=21`, `64 GB/s in → 85.3 GB/s out`**).
- **Tile Shared I-Cache (`rtl/ctrl/apex_shared_icache.sv`):** Owned by the Tile (`tile.shared_icache_kb: 16`, 2-Bank), shared between **Core 0 (Tile Main CV32E40X)** and **Core 1 (RVV-CC Dedicated CV32E40X L0 miss refill)**.
- **RVV-CC Core Complex (`rtl/ctrl/apex_rvv_cc_core.sv` + `apex_cvxif_spatz_adapter.sv`):** Dedicated 2nd `cv32e40x_core` (`X_EXT=1`) + **1 KB Local L0 I-Buffer** (`rvv_cc.l0_ibuf_bytes: 1024`) + **CV-X-IF → Spatz VPU Adapter** (16-entry Decoupled Issue Queue, 1-Cycle `vsetvl` Fast-Path, 1-Stage 1 GHz Reg-Slice, FP64 excluded).
- **APEX-CMD v39 4-Way Split-Queue OoO Controller:** 256-bit `Envelope + Payload` Macro-ISA, 4 independent Per-FU Split Queues (zero HoL Blocking), 8-Slot Named Hardware Barriers (`BAR[0..7]`), and 4-Way Parallel FU Socket Commit.
- **Low-Power 1R1W RF/SRAM Circular FIFOs (`rtl/common/apex_fifo_rf_1r1w.sv`):** `SYNC_RD=1` true 1-cycle synchronous SRAM read + 2-entry unreset FWFT skid buffer on `u_byp1_fifo` (`64×1024b`).
- **Compressor Placement:** **FU1: xDMA** contains the **Fixed-Fast Decompressor** only. Online 4/6/8-bit Mixed KV-Cache compression lives in `rtl/ctrl/apex_kv_compressor.sv` inside the Tile Control Plane (`MBOX+0xA0..0xAC`).
- **Upstream IP Bindings (`scripts/verify_upstream_bindings.py` — 10/10 PASS):** Direct bindings to `cv32e40x_core`, `spatz`, `common_cells`, `cvfpu (fpnew)`, `obi_demux`, `4× floo_router`, `event_unit_top`, `fractal_sync_2x2`.
- **v51 Verified Results (`16×(4,32,8)` = 32.77 TOPS):** `tb_fixed_fast_decompressor.cpp` **5/5 PASS** (`85.3 GB/s` 3:4 + `1024b` Bypass #1); `make sim-gemm-dpe` Tests 1–6 **PASS** (8,192 Prefill BIT-EXACT, `ZP_INT8×ZP_INT4 (zp=5)` 16/16 BIT-EXACT, `MXFP8×MXFP4`/`MXFP8×ZP_INT4` FP32 PASS, ClockGate **93.8%**); `sw-full-layer` Prefill **993 cyc (96.7% GEMM / 97.3% Busy)** / Decode **797 cyc (96.1% GEMM / 96.9% Busy)**; `sw-onnx-mlir-e2e` Naive 988 → Opt Prefill **877 cyc (1.13×, 93.4% GEMM)** / Decode **652 cyc (1.52×, 93.0% GEMM)**; `sw-mlir-layer` Naive 828 → Opt **812 cyc (93.3% GEMM)**; `sw-prod-pic-e2e` L0 **885** / L1 **890** / KV **92 cyc**.

## Architecture Overview

See [docs/ARCHITECTURE_HYBRID_MAGIA_SNAX.md](docs/ARCHITECTURE_HYBRID_MAGIA_SNAX.md) for the complete specification and all **6 detailed Mermaid diagrams** (4-Tile Mesh, APEX Single Tile, xDMA, GEMM, VPU, RVV_CC).

```mermaid
flowchart TD
    L2["Shared L2 Wide Port (512b @ 1 GHz = 64 GB/s)"]
    subgraph MESH["apex_multitile_mesh_top (2x2 Mesh, 65.54 TOPS INT8 / 4 MB L1)"]
        NOC["apex_floo_noc_2x2_wide (4x Upstream floo_router, XY-Mask Broadcast)"]
        EF["4x Eject FIFO (16x512b apex_fifo_rf_1r1w)"]
        T0["Tile 0 (0,0)"]
        T1["Tile 1 (0,1)"]
        T2["Tile 2 (1,0)"]
        T3["Tile 3 (1,1)"]
        FS["apex_fractal_sync_tree (Upstream fractal_sync_2x2)"]
        NOC --> EF
        EF --> T0
        EF --> T1
        EF --> T2
        EF --> T3
        T0 <--> FS
        T1 <--> FS
        T2 <--> FS
        T3 <--> FS
    end
    L2 --> NOC
```

```mermaid
flowchart TD
    subgraph CTRL["Control Plane (apex_hybrid_tile_upstream_top)"]
        C0["Core 0: Main cv32e40x_core"] <--> IC["16 KB 2-Bank Shared I-Cache"]
        C1["Core 1: RVV-CC cv32e40x + 1KB L0"] <--> IC
        C0 --> FETCH["APEX-CMD 4-Way Split-Queue + BASE[0:7] Bridge"]
        C0 --> KVC["apex_kv_compressor (MBOX+0xA0)"]
        C0 --> EVT["apex_event_unit (event_unit_top)"]
    end
    subgraph DATA["Data Plane (apex_hybrid_tile_top)"]
        XDMA["FU1: xDMA (12-Fmt Dec + 2D Reshuf)"] -->|"Bypass #1 (64x1024b RF)"| GEMM["FU0: GEMM (8x4x32x8 Block-DPE)"]
        GEMM -->|"Bypass #2 (16x1024b RF)"| VPU["FU2: VPU (SSR + LUT + Epilogue)"]
        RVVCC["FU3: RVV_CC (spatz + fpnew, No FP64)"]
        TCDM["1 MB Shared L1 TCDM (8x512b SB) + SoA Scale SRAM"]
        XDMA <--> TCDM
        GEMM <--> TCDM
        VPU <--> TCDM
        RVVCC <--> TCDM
    end
    FETCH --> GEMM
    FETCH --> XDMA
    FETCH --> VPU
    FETCH --> RVVCC
    C1 <--> RVVCC
```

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
