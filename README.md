# APEX-LLM v47 Unified Tile & Multi-Tile IDE (`apex_magia_snax_ide_v11`)

Config-driven **1 GHz** Dual-CV32E40X NPU Tile & 2D Mesh integrated development environment:
- **Tile Shared I-Cache (`rtl/ctrl/apex_shared_icache.sv`):** Owned by the Tile (`tile.shared_icache_kb: 16`, 2-Bank), shared between **Core 0 (Tile Main CV32E40X)** and **Core 1 (RVV-CC Dedicated CV32E40X L0 miss refill)**.
- **RVV-CC Core Complex (`rtl/ctrl/apex_rvv_cc_core.sv` + `apex_cvxif_spatz_adapter.sv`):** Dedicated 2nd `cv32e40x_core` (`X_EXT=1`) + **1 KB Local L0 I-Buffer** (`rvv_cc.l0_ibuf_bytes: 1024`) + **CV-X-IF → Spatz VPU Adapter** (16-entry Decoupled Issue Queue, 1-Cycle `vsetvl` Fast-Path, 1-Stage 1 GHz Reg-Slice, FP64 excluded).
- **APEX-CMD v39 4-Way Split-Queue OoO Controller:** 256-bit `Envelope + Payload` Macro-ISA, 4 independent Per-FU Split Queues (zero HoL Blocking), 8-Slot Named Hardware Barriers (`BAR[0..7]`), and 4-Way Parallel FU Socket Commit.
- **4 Standardized FU Socket Wrappers (`rtl/ctrl/apex_fu_socket_pkg.sv`):** `APEX_GEMM` (Block-DPE 16.38 TOPS + Port A/B Micro-Reshuffler), `APEX_XDMA` (11-Fmt MXFP + Macro 2D), `APEX_VPU_SSR` (Mode-B SSR + Micro-Reshuffler + 4-Bank LUT-SFU + Fused Epilogue), `APEX_RVV_CC` (Mode-A Standard RVV 1.0, No FP64).
- **SSOT Full-Tile RTL Template Generator (`scripts/gen_tile_rtl.py`):** Generates both `rtl/apex_hybrid_tile_top.sv` (Data Plane) and `rtl/apex_hybrid_tile_upstream_top.sv` (Control Plane Dual-CV32 + Shared I-Cache) plus `build/apex_compiler_target.json` directly from `arch_spec.yaml`.
- **Low-Power 1R1W RF/SRAM Circular FIFOs (`rtl/common/apex_fifo_rf_1r1w.sv`):** All data/command FIFOs are pointer-based circular queues; the 6 largest wide queues (Bypass #1 `64×1024b`, Bypass #2 `16×1024b`, FlooNoC Eject `4×16×512b`, `apex_cmd_fetcher` `4×8×264b`, xDMA `u_wb_fifo` `8×512b`, decompressor `u_out_fifo` `4×520b`) use unreset 1R1W RF/SRAM backing arrays with strict read-enable gating and 0-cycle FWFT prefetch (`decompressor_ways: 32` preserved for full 64 GB/s BW).
- **32-Way Decompressor Resource Sharing & Area Efficiency:** Zero-shift 4-bank unreset `axi_dma_rr_fetcher` (`6,060 → 2,399` RTL cells, **-60.4%**, `70.54 kGE`), cluster-shared `fmt_r`/`bypass_r`/`bypass_len_i` + 26b `raw16` mux + 6b `code_diff6` + unreset datapath FFs in `switchable_weight_canon_core` (**`6,779 → 6,196 GE/way`, -18.68 kGE/cluster**, async-reset FFs **`186 → 18`/way**), dead 512b shift reg removal in `decoder_cluster_top` (**-517 FFs**). Bit-exact PASS (`tb_axi_scalable_array.sv`, 64 blks, `0` errors).
- **Compressor Placement:** **FU1: xDMA** contains the 12-format **Decompressor** (`apex_mxfp11_decompressor`) only — **not a compressor**. Online 4/6/8-bit Mixed KV-Cache compression lives in `rtl/ctrl/apex_kv_compressor.sv` inside the Tile Control Plane (`MBOX+0xA0..0xAC`).
- **True Hardware Bypass CSR Wiring:** Non-conflicting GEMM Bypass Control CSR at `0x60` (`bit[6]=byp_c`, `bit[0]=byp_b`, resolving `0x4C`/`0x50` conflict) paired with xDMA `0x18[13]` (`byp_gemm_en`) latch and strict MoE/compiler Bypass #1 pairing.
- **Upstream IP Bindings (`scripts/verify_upstream_bindings.py` — 10/10 PASS):** Direct bindings to `cv32e40x_core`, `spatz`, `common_cells`, `cvfpu (fpnew)`, `obi_demux`, `4× floo_router`, `event_unit_top`, `fractal_sync_2x2`, plus protocol/reference-compatible AXI4 burst mover and SNAX Shadow-CSR.
- **Verified Key Metrics (16.38 TOPS / Tile @ 1 GHz):** `sw-full-layer` Prefill **518 cyc (93.2% GEMM)** / Decode **427 cyc (92.8% GEMM)**; `sw-onnx-mlir-e2e` Naive 533 → Opt **492 cyc (1.08×)** / Decode **392 cyc (1.36×, 87.2% GEMM)**; `sw-mlir-layer` Naive 448 → Opt **442 cyc** (**0/0/0** `A(K+1)/XCMD/Drain` across all 4 Prefill+Decode rings); `fw_4tile_llm_bcast` **1.18× cyc / 3.74× L2 beats (0 conflicts)**; GVSoC 1B–2B **90.5%–98.4% GEMM util** (`14.84–16.12 TOPS`); OCP MXFP **32.3–44.8 dB / CosSim 0.999702–0.999984**.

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
