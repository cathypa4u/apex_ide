# APEX-LLM Hybrid Tile Architecture & Requirements Specification (v51.0)

> **Document Purpose:** Production-grade Hardware/Software Co-Design Requirements & Architecture Specification for the **APEX-MAGIA-SNAX v51** Hybrid NPU Tile (`16×(4,32,8)` = **`32.77 TOPS/Tile @ 1 GHz`**, scalable to **`2×2` Pod = `131.07 TOPS / 256 GB/s`** and `4×4` HBM3E = `524.29 TOPS / 1,024 GB/s`).

> **v51 Finalized Upgrades (Verified):**
> 1. **GEMM Scale-Up `16×(4,32,8)`:** `32.77 TOPS` (`16,384 MAC/c`), `A=1024b` (`2×512b` SB), `B=1024b` (`2×512b` SB), `C=512b` (`1×512b` SB), `VPU/RVV-CC=1024b` (`2×512b` SB), `xDMA=512b` (`1×512b` SB), `ACT_STAT_CYC=16`, `PsumSRAM=32 KiB` — keeps the existing `8×512b` Superbank (`4,096 b/cyc = 512 GB/s`) topology unchanged.
> 2. **Unified `8u × 4u` Sign-Magnitude Mantissa/INT DPE (`rtl/gemm/apex_blk_dpe_unit.sv`):** Full cross-format support (`MXFP4/6/8`, `ZP_INT4/6/8`, `BF16`, signed `INT8×INT4`), 2-level hierarchical micro-exponent alignment (`19b → 21b`) with 3-level balanced max/adder trees, Zero-Point factoring, operand isolation, and dual INT32/FP32 Psum accumulation. **Yosys `1×32×1`: `46.32 kGE` (`31,443` cells, `-7.1%` vs serial loop), techmap `LTP=174`** (recommended physical 1 GHz follow-up: split S1 into `S1a: mul+gmax` / `S1b: align+add`).
> 3. **Fixed-Length Fast Decompressor (`rtl/apex_mxfp11_decompressor.sv`, Zero-Huffman):** 3:4 Fixed Gearbox (`Dense 4b/6b/8b`, `4b 3b-Palette`, `6b→8b 0-cycle Up-Cast`, `8b/BF16 Block-Exp Index`) + double-beat `1024b` Bypass #1 packer. **Yosys `52.50 kGE` (vs `306.4 kGE` 32w Huffman, `-82.9%`), `LTP=21` (vs `103–128`, `-80%+`).**
> 4. **Coherence Check (`16×(4,32,8)` vs `>64 GB/s` Decompressor Output):** `16×(4,32,8)` Port B is **`1024b = 128 GB/s`**, while Fixed-Fast outputs **`85.3 GB/s`** (3:4 gearbox @ `64 GB/s` L2 in) over **Bypass #1 (`1024b = 128 GB/s`)**. Because `85.3 GB/s < 128 GB/s`, the DPE is **never over-subscribed** on Port B (`66.6%` B-port occupancy in 4b `3b-Palette`, zero internal compute bottleneck for Decode; Prefill has **`0.512 TOPS/(GB/s)`** compute headroom).
> 5. **Verified 1-Tile Dual-CV32E40X Regressions (`16×(4,32,8)`):** `sw-full-layer` Prefill **993 cyc (96.7% GEMM / 97.3% Busy)** / Decode **797 cyc (96.1% GEMM / 96.9% Busy)**; `sw-onnx-mlir-e2e` Naive **988** → Opt Prefill **877 cyc (1.13×, 93.4% GEMM)** / Decode **652 cyc (1.52×, 93.0% GEMM)**; `sw-mlir-layer` Naive **828** → Opt **812 cyc (93.3% GEMM)**; `sw-prod-pic-e2e` L0 **885** / L1 **890** / KV **92 cyc**.

---

## 1. System Requirements & Design Philosophy

### 1.1 Target Workload & Quantitative Requirements
* **Target Workloads:** Transformer LLM Prefill (`M=64+`), Decode (`M=1..8` Continuous Batching), PagedAttention (up to 128K+ context), Mixture-of-Experts (MoE Top-K), and Unstructured Sparse Attention / SpMM.
* **Throughput & Utilization Targets:**
  * Single Tile Peak Compute: **32.77 TOPS (W4A8 / MXFP4 @ 1.0 GHz)** (`16×(4,32,8)`).
  * 2×2 Multi-Tile Pod: **131.07 TOPS** aggregate with 4 MB distributed L1 TCDM and $O(\log N)$ **FractalSync** hardware barrier.
  * Sustained Tile Busy Rate: **> 95%** (Prefill 96.7%, Decode 97.5% measured on Real Dual-CV32E40X RTL).
  * Control Bus Overhead: **> 98% reduction** in CV32 MMIO writes via 1-Write Ring Doorbell (`APEX-CMD`).
* **Production Accuracy Targets (Datacenter Lossless-Equivalent):**
  * Full-Layer Output Cosine Similarity: **> 0.995** (measured **0.9990 – 0.9998** on real ONNX Llama 1-layer weights).
  * No 2-bit KV quantization or multiplier-heavy Online Hadamard rotation in hardware; enforce **4/6/8-bit Mixed Precision** floor with **Tier 2 Sparse Eviction**.
* **Single Source of Truth (SSOT) Requirement:**
  * All hardware parameters, C HAL headers, SystemVerilog packages, and MLIR compiler target contracts (`build/apex_compiler_target.json`) MUST be auto-generated from `arch_spec.yaml` (and preset YAMLs in `configs/`) via `scripts/gen_arch_headers.py` and `scripts/gen_tile_rtl.py`.

---

## 2. System & Top-Level Tile Microarchitecture (v51)

### 2.1 4-Tile (2×2 Mesh) Full-System Architecture (`rtl/mesh/apex_multitile_mesh_top.sv`)

`apex_multitile_mesh_top` instantiates **4× `apex_magia_tile_wrapper`** tiles (**65.54 TOPS INT8 / 131.07 TOPS MXFP4 @ 1 GHz**, **4 MB distributed L1 TCDM**), interconnected by:
- **Real Upstream `FondazioneChipsIT/FlooNoC` (`rtl/mesh/apex_floo_noc_2x2_wide.sv`):** 4× `floo_router` in a 2×2 wide (512-bit) mesh supporting **XY-Mask Hardware Broadcast** (`bcast_i`, `mask_x`, `mask_y`). Each tile's eject port is buffered by a low-power **16×512b 1R1W RF/SRAM FWFT Circular FIFO** (`apex_fifo_rf_1r1w`).
- **Real Upstream `VictorIsachi/fractal_sync` (`rtl/mesh/apex_fractal_sync_tree.sv`):** O(log N) hardware `fractal_sync_2x2` barrier tree synchronizing all 4 tiles in a single pulse.
- **Narrow Instruction / ROData Fabric:** Per-tile 32-bit OBI instruction refill ports connected to each tile's 16 KB Shared I-Cache.

```mermaid
flowchart TD
    L2_WIDE["Shared L2 Wide Port (512b @ 1 GHz = 64 GB/s)"]
    L2_INST["L2 Instruction / ROData Fabric (4x 32b Narrow OBI)"]

    subgraph MESH["apex_multitile_mesh_top (2x2 Mesh, 65.54 TOPS INT8 / 4 MB L1)"]
        subgraph NOC["apex_floo_noc_2x2_wide (4x Upstream floo_router, XY-Mask Broadcast)"]
            R00["floo_router (0,0)"] <--> R01["floo_router (1,0)"]
            R00 <--> R10["floo_router (0,1)"]
            R01 <--> R11["floo_router (1,1)"]
            R10 <--> R11
        end

        E0["Eject FIFO T0 (16x512b 1R1W RF)"]
        E1["Eject FIFO T1 (16x512b 1R1W RF)"]
        E2["Eject FIFO T2 (16x512b 1R1W RF)"]
        E3["Eject FIFO T3 (16x512b 1R1W RF)"]

        R00 --> E0
        R01 --> E1
        R10 --> E2
        R11 --> E3

        T0["Tile 0 (0,0) - apex_magia_tile_wrapper"]
        T1["Tile 1 (0,1) - apex_magia_tile_wrapper"]
        T2["Tile 2 (1,0) - apex_magia_tile_wrapper"]
        T3["Tile 3 (1,1) - apex_magia_tile_wrapper"]

        E0 --> T0
        E1 --> T1
        E2 --> T2
        E3 --> T3

        FSYNC["apex_fractal_sync_tree (Upstream fractal_sync_2x2)"]
        T0 <-->|"fsync req/ack"| FSYNC
        T1 <-->|"fsync req/ack"| FSYNC
        T2 <-->|"fsync req/ack"| FSYNC
        T3 <-->|"fsync req/ack"| FSYNC
    end

    L2_WIDE -->|"Unicast / Broadcast Flit"| R00
    L2_INST <--> T0
    L2_INST <--> T1
    L2_INST <--> T2
    L2_INST <--> T3
```

### 2.2 APEX Single Tile Architecture (`apex_hybrid_tile_upstream_top.sv` + `apex_hybrid_tile_top.sv`)

Each tile pairs a **Dual-CV32E40X Control Plane** (with a shared 16 KB 2-Bank I-Cache, hardware Event Unit, and online KV-Cache Compressor) with a **4-FU Socket Data Plane** connected via a 1 MB 8-Superbank L1 TCDM Crossbar, SoA Scale SRAM, and two direct hardware bypass links (`Bypass #1` and `Bypass #2`) backed by low-power 1R1W RF/SRAM FWFT FIFOs.

> **Compressor Placement Note:** The **12-format Decompressor** (`apex_mxfp11_decompressor`) lives inside **FU1: xDMA**. There is **no compressor inside xDMA** — weights are compressed offline (`CANON_COMPACT`), and the online **4/6/8-bit Mixed KV-Cache Compressor** (`rtl/ctrl/apex_kv_compressor.sv`) resides in the **Tile Control Plane** (`MBOX+0xA0..0xAC`), outside xDMA.

```mermaid
flowchart TD
    subgraph CTRL["Control Plane (apex_hybrid_tile_upstream_top)"]
        C0["Core 0: Main cv32e40x_core (Supervisor / Doorbell)"]
        IC["apex_shared_icache (16 KB, 2-Bank)"]
        C1["Core 1: apex_rvv_cc_core (cv32e40x + 1KB L0 + CV-X-IF)"]
        DEMUX["apex_obi_demux (Upstream obi_demux)"]
        EVT["apex_event_unit (Upstream event_unit_top)"]
        KVC["apex_kv_compressor (6-Fmt Tier 1+2, MBOX+0xA0)"]
        FETCH["apex_cmd_fetcher (4-Way Split-Queue, 8-deep/FU)"]
        BRIDGE["apex_cmd_to_fu_bridge (BASE[0:7] Resolver)"]

        C0 <-->|"Port 0"| IC
        C1 <-->|"Port 1 L0 Miss Refill"| IC
        C0 --> DEMUX
        DEMUX --> EVT
        DEMUX --> KVC
        DEMUX --> FETCH
        FETCH --> BRIDGE
    end

    subgraph DATA["Data Plane (apex_hybrid_tile_top)"]
        FU1["FU1: APEX_XDMA (12-Fmt Dec + 2D Reshuf + AXI4)"]
        BYP1["Bypass #1 FIFO (64x1024b apex_fifo_rf_1r1w)"]
        FU0["FU0: APEX_GEMM (8x4x32x8 Block-DPE, 16.38 TOPS)"]
        BYP2["Bypass #2 FIFO (16x1024b apex_fifo_rf_1r1w)"]
        FU2["FU2: APEX_VPU (SSR + 4-Bank LUT + Epilogue)"]
        FU3["FU3: APEX_RVV_CC (Upstream spatz + fpnew, No FP64)"]

        TCDM["apex_tcdm_superbank_xbar (1 MB, 8x512b SB)"]
        SCALE["apex_scale_sram (SoA E8M0 / Scale+ZP)"]

        FU1 -->|"Direct B Stream"| BYP1 -->|"Port B"| FU0
        FU0 -->|"Direct C Stream"| BYP2 -->|"Fused Input"| FU2

        FU0 <-->|"Ports A/B/C"| TCDM
        FU1 <-->|"1024b/512b RW"| TCDM
        FU2 <-->|"1024b SSR/RVV"| TCDM
        FU3 <-->|"HCI Wide Adapter"| TCDM

        FU1 -->|"Scale Split"| SCALE
        SCALE -->|"Scale A/B"| FU0
    end

    BRIDGE -->|"FU0..FU3 Parallel Commit"| FU0
    BRIDGE --> FU1
    BRIDGE --> FU2
    BRIDGE --> FU3
    C1 <-->|"Spatz Req / Mem"| FU3
    EVT <-->|"Done Pulses / IRQ"| DATA
```

### 2.3 Detailed Dual-CV32E40X Control & Shared Instruction Hierarchy
* **Core 0 (`Main CV32E40X`):** Orchestrates host mailbox, updates Central Base CSRs (`BASE[1..7]`), initializes L1-resident Weight Segment Tables & PagedKV PTEs, and fires a single 1-write Ring Doorbell (`MBOX+0x44`).
* **Core 1 (`RVV-CC CV32E40X`, `rtl/ctrl/apex_rvv_cc_core.sv`):** Dedicated RVV 1.0 vector coprocessor controller (`X_EXT=1`) booting from isolated address `boot_addr_i + 0x3000`.
  * **1 KB Local L0 Instruction Buffer:** Serves tight RVV 1.0 inner loops in 1 cycle with **0 bank conflict** against Core 0; L0 misses refill automatically from Port 1 of the **16 KB 2-Bank Shared I-Cache** (`rtl/ctrl/apex_shared_icache.sv`).
  * **`apex_cvxif_spatz_adapter.sv`:** Connects CV32E40X `CV-X-IF` to `pulp-platform/spatz_vpu` (`RVD=0`, no FP64, VLEN=1024, DLEN=1024) via a **1-cycle `vsetvli` fast-path**, **16-entry decoupled Issue Queue**, and **1-stage 1 GHz decoupling register slice**.

---

## 2.4 Detailed Functional Unit (FU0–FU3) Microarchitectures

### FU1: APEX_XDMA (`apex_fu_xdma_socket_wrap.sv` / `apex_xdma_reshuffler_shell.sv`)
- **Role:** Bidirectional L2/DRAM ↔ L1/GEMM wide data mover with inline **12-format decompression** and **2D transpose reshuffling**.
- **Does NOT contain a compressor:** Weights are compressed offline (`CANON_COMPACT` Huffman + MXFP/ZP-INT); KV-Cache writeback compression is handled outside xDMA by `rtl/ctrl/apex_kv_compressor.sv`.
- **Key Internals:** 4-Deep Shadow Cmd FIFO (`fifo_mem_q`), `apex_xdma_axi4_burst_mover` (4 KB auto-split, 2D stride), 32-way `apex_mxfp11_decompressor` (using `elastic_fifo` circular buffers), SoA Meta Header Split (`SOA_META_SPLIT_EN=1`), `apex_macro_reshuffler`, Writeback/Meta `elastic_fifo` (`u_wb_fifo` 1024b×8, `u_meta_fifo` 8b×16), and socket-level `apex_micro_reshuffler`.

```mermaid
flowchart LR
    L2_IN["FlooNoC 512b Stream / AXI4 R-Ch"]
    CMD["4-Deep Shadow Cmd FIFO (MMIO / APEX-CMD)"]

    subgraph XDMA["FU1: APEX_XDMA (apex_fu_xdma_socket_wrap)"]
        BURST["apex_xdma_axi4_burst_mover (4KB Split, 2D Stride)"]
        META_F["u_meta_fifo (elastic_fifo 8bx16)"]
        DEC["apex_mxfp11_decompressor (32-way, 12-Fmt + elastic_fifo)"]
        MACRO["apex_macro_reshuffler (2D Transpose / Layout)"]
        MICRO["apex_micro_reshuffler (Socket Slice)"]
        WB_F["u_wb_fifo (elastic_fifo 1024bx8)"]
    end

    CMD --> BURST
    L2_IN --> BURST
    L2_IN -->|"Stream Mode"| DEC
    BURST -->|"AXI4 Rd"| DEC
    META_F --> DEC
    DEC -->|"SoA Scale Split"| SCALE_OUT["SoA Scale SRAM (32b)"]
    DEC --> MACRO --> MICRO
    MICRO -->|"byp_gemm_en=1"| BYP1_OUT["Bypass #1 FIFO -> GEMM Port B"]
    MICRO -->|"byp_gemm_en=0"| TCDM_OUT["L1 TCDM Write (1024b)"]
    TCDM_IN["L1 TCDM Read (WB)"] --> WB_F --> BURST --> AXI_W["AXI4 W-Ch (L1->L2)"]
```

### FU0: APEX_GEMM (`apex_fu_gemm_socket_wrap.sv` / `apex_gemm_dpe_tile_wrapper.sv`)
- **Role:** High-utilization Block-DPE systolic matrix engine (**8×(4×32×8) = 16.38 TOPS INT8 / 32.77 TOPS MXFP4 @ 1 GHz**).
- **Key Internals:** `apex_snax_shadow_csr` (4-Deep Command FIFO, cross-command preload), Port A/B `apex_micro_reshuffler`, Ping-Pong weight/activation preload buffers, `apex_gemm_dpe_array` (`apex_blk_dpe_unit` array), variable block-size scaling (`BLK = 32 / 64 / 128` via `k_slice_idx` shift), and direct Bypass #1 RX / Bypass #2 TX hooks.

```mermaid
flowchart LR
    CMD["APEX-CMD / MMIO"] --> SCSR["apex_snax_shadow_csr (4-Deep Cmd FIFO)"]
    TCDM_A["TCDM Port A (1024b)"] --> MA["u_micro_a (Micro-Reshuf)"]
    BYP1_IN["Bypass #1 FIFO (1024b)"] --> BMUX{"Port B Mux"}
    TCDM_B["TCDM Port B (1024b)"] --> BMUX
    BMUX --> MB["u_micro_b (Micro-Reshuf)"]
    SA["Scale SRAM A (8b)"] --> DPE
    SB["Scale SRAM B (8b)"] --> DPE

    subgraph GEMM["FU0: APEX_GEMM (apex_gemm_dpe_tile_wrapper)"]
        SCSR --> PRELOAD["Cross-Cmd Ping-Pong Preload"]
        MA --> PRELOAD
        MB --> PRELOAD
        PRELOAD --> DPE["apex_gemm_dpe_array (8x4x32x8 Block-DPE)"]
        DPE --> DRAIN["Psum SRAM (8KB) & Drain FSM"]
    end

    DRAIN -->|"byp2_active=1"| BYP2_OUT["Bypass #2 FIFO -> VPU"]
    DRAIN -->|"byp2_active=0"| TCDM_C["TCDM Port C Write (512b)"]
```

### FU2: APEX_VPU (`apex_fu_vpu_socket_wrap.sv`)
- **Role:** Mode-B SSR streaming vector & fused epilogue processor (dequant, residual add, RMSNorm/SoftMax/SiLU/GeLU, re-quant).
- **Key Internals:** `apex_spatz_vlsu_streamer` (4-Deep Shadow Cmd FIFO, priority arbiter `SSR WR > Mode-A RVV > SSR RD`, `rd0_fifo_q`/`wr0_fifo_q` circular queues, `u_micro_reshuf`), **16×1024b 1R1W RF/SRAM Bypass #2 FIFO** (`u_byp2_fifo`), `apex_bypass_c_packer` (512b→1024b beat packer), 4-Bank `apex_spatz32_lut_hook` (shared with Mode-A RVV-CC), and 4-Stage `apex_fused_epilogue_pipe`.

```mermaid
flowchart LR
    BYP2_IN["Bypass #2 In (GEMM C, 512b)"] --> B2F["u_byp2_fifo (16x1024b 1R1W RF)"]
    B2F --> PACK["apex_bypass_c_packer"]
    TCDM_IO["TCDM Wide Port (1024b)"] <--> VLSU

    subgraph VPU["FU2: APEX_VPU (apex_fu_vpu_socket_wrap)"]
        VLSU["apex_spatz_vlsu_streamer (Arbiter + RD0/WR0 Circ FIFOs)"]
        LUT["apex_spatz32_lut_hook (4-Bank SFU: exp2/rsqrt/silu/gelu)"]
        EPI["apex_fused_epilogue_pipe (4-Stage Fused Epilogue)"]

        VLSU -->|"Mode-B SSR RD0"| LUT
        RVV_LUT["Mode-A LUT Req"] --> LUT
        LUT -->|"owner=A"| RVV_RSP["Mode-A LUT Rsp"]
        LUT -->|"owner=B"| EPI
        PACK -->|"gemm_c_data"| EPI
        EPI -->|"SSR WR0"| VLSU
    end
```

### FU3: APEX_RVV_CC (`apex_rvv_cc_core.sv` + `apex_fu_rvv_cc_socket_wrap.sv` / `apex_rvv_cc_wrapper.sv`)
- **Role:** Dedicated **Mode-A RVV 1.0** coprocessor complex (**no FP64**) + optional zero-multiplier **Ventaglio Sparse Unit**, running concurrently with Core 0 and Mode-B VPU.
- **Key Internals:** Core 1 `cv32e40x_core` (`X_EXT=1`), **1 KB L0 I-Buffer** (refill from Shared I-Cache Port 1), 4-Deep Doorbell FIFO, `apex_cvxif_spatz_adapter` (1-cyc `vsetvli` fast-path, 16-entry circular Issue Queue, 1-stage 1 GHz Reg-Slice), `apex_ventaglio_sparse_unit` (`base + (idx << shift)`, ~2.5–3.0 kGE), **upstream `pulp-platform/spatz` + `cvfpu` (`fpnew`)**, `apex_micro_reshuffler`, and `apex_rvv_cc_hci_wide_adapter` (8-Deep metadata circular FIFO).

```mermaid
flowchart LR
    IC_P1["Shared I-Cache Port 1"] <--> L0["1 KB L0 I-Buffer"]
    CMD["APEX-CMD / Doorbell (4-Deep FIFO)"] --> C1

    subgraph RVVCC["FU3: APEX_RVV_CC (Core 1 + Wrapper)"]
        L0 --> C1["Core 1: cv32e40x_core (X_EXT=1)"]
        C1 <-->|"CV-X-IF"| XIF["apex_cvxif_spatz_adapter (1-cyc vsetvl, 16-entry IQ, Reg-Slice)"]
        XIF --> SPATZ["Upstream pulp-platform/spatz (fpnew, No FP64)"]
        C1 --> VENT["apex_ventaglio_sparse_unit (Zero-Mul Barrel Shifter)"]
        SPATZ --> MICRO["apex_micro_reshuffler"]
        MICRO --> HCI["apex_rvv_cc_hci_wide_adapter (8-Deep Meta Circ FIFO)"]
    end

    HCI <-->|"1024b Wide Port"| TCDM["TCDM / VLSU Mode-A Port"]
    SPATZ <-->|"Custom LUT-SFU"| VPU_LUT["VPU 4-Bank LUT-SFU"]
```

---

## 2.5 Low-Power 1R1W RF/SRAM Circular FIFOs (`rtl/common/apex_fifo_rf_1r1w.sv`)

All data, command, and metadata FIFOs across APEX RTL are **pointer-based circular queues** (zero entry shifting on pop → low toggle ratio). In addition, the **five largest wide data/command FIFO families** use `apex_fifo_rf_1r1w` for ASIC/FPGA macro mapping and dynamic power reduction:
- **Unreset Data Array:** `(* ram_style = "block" *) rf_mem_q` and `head_data_q` have **no reset**, eliminating wide async-reset trees and enabling 1R1W RF/SRAM macro inference.
- **Strict Read-Enable Gating (`rf_re`):** The backing array read port fires **only when `rf_rptr_q` actually advances** (`do_pop && !rf_empty`), preventing idle bitline/sense-amp toggles.
- **0-Cycle FWFT + Empty Bypass:** A 1-entry `head_data_q` prefetch register preserves zero-cycle read latency; writes arriving when `rf_mem_q` is empty bypass straight into `head_data_q`.

| Instance | Location | Size | Implementation |
| :--- | :--- | :---: | :--- |
| `u_byp1_fifo` | `rtl/apex_hybrid_tile_top.sv` (`gen_tile_rtl.py`) | 64 × 1024b (8 KB) | `apex_fifo_rf_1r1w` (1R1W RF, RE-gated) |
| `u_byp2_fifo` | `rtl/wrappers/apex_fu_vpu_socket_wrap.sv` | 16 × 1024b (2 KB) | `apex_fifo_rf_1r1w` (1R1W RF, RE-gated) |
| `gen_eject_fifo[0..3]` | `rtl/mesh/apex_floo_noc_2x2_wide.sv` | 4 × 16 × 512b (4 KB) | `apex_fifo_rf_1r1w` (1R1W RF, RE-gated) |
| `gen_split_q[0..3].u_split_q_fifo` | `rtl/ctrl/apex_cmd_fetcher.sv` | 4 × 8 × 264b (1.06 KB) | `apex_fifo_rf_1r1w` (1R1W RF, RE-gated) |
| `u_wb_fifo` | `rtl/apex_xdma_reshuffler_shell.sv` | 8 × 512b (512 B) | `apex_fifo_rf_1r1w` (1R1W RF, RE-gated) |
| `u_out_fifo` | `rtl/apex_mxfp11_decompressor.sv` | 4 × 520b (260 B/cluster) | `apex_fifo_rf_1r1w` (1R1W RF, RE-gated) |
| `u_meta_fifo`, lane FIFOs | `rtl/apex_xdma_reshuffler_shell.sv`, `rtl/decompressor/` | 4–16 deep | `elastic_fifo` (circular, unreset data) |
| `rd0_fifo_q`, `wr0_fifo_q` | `rtl/apex_spatz_vlsu_streamer.sv` | 4 × 1024b | Pointer-based circular (unreset data) |
| Upstream NoC router queues | `.bender/.../floo_fifo.sv` → `fifo_v3.sv` | Flit width × depth | Pointer-based circular (`fifo_v3`) |

> **Area Optimization & 32-Way Resource Sharing (Zero BW Loss, `syn/cmos_cells.lib`):**
> - `apex_cmd_fetcher` flattened Yosys: **58,496 → 48,714 cells (-16.7%)**, **97.03 → 96.25 kGE** (unmapped FF array; ~18–22 kGE logic once `rf_mem_q` 8,448b + `head_data_q` 1,056b map to ASIC 1R1W RF macros).
> - `decompressor_ways: 32` is **retained** because `CHUNKS_PER_BLK = 32 / CLUSTER_WAYS`: 16-way halves throughput to **32 GB/s max @ 16b** (cannot sustain 64 GB/s). Instead, 32-way resource sharing preserves full 64 GB/s and 100% bit-exactness (`tb_axi_scalable_array.sv`, 64 blks, `0` errors):
>   - `switchable_weight_canon_core` (×32): **6,779.25 → 6,195.50 GE/way (-8.6%, -18,680 GE/cluster)**, `4,559 → 4,320` cells, async-reset FFs **`186 DFFR → 18 DFFR + 134 DFF` (-90.3% reset pins, -1,088 FFs/cluster)** via shared `fmt_r`/`bypass_r`/`bypass_len_i`, narrowed `ELEM_CNT_W=8`, removed `s1_byp_raw16`, 26b `raw16` mux (replacing 96b shifter), 6b `code_diff6`, and unreset datapath regs.
>   - `axi_dma_rr_fetcher`: Zero-shift 4-bank unreset circular ring buffer cuts RTL cells **`6,060 → 2,399 (-60.4%)`**, `$mux` `964 → 119 (-87.7%)`, `$eq` `4,464 → 1,746 (-60.9%)`; mapped **`70.54 kGE`** (`2,048 DFF` unreset + `20 DFFR`, eliminating 1,528 async-reset pins).
>   - `decoder_cluster_top` (32-way): Removes dead 512b `data_shift_reg` + 5b `chunk_cnt` (**-517 FFs**) and converts `blk_data_latched`/`blk_out_elems` to unreset (**-1,024 async-reset pins**).

---

## 2.6 Upstream IP Binding Status (`scripts/verify_upstream_bindings.py` — 10/10 PASS)

| Upstream IP | Disk | Flist | RTL | Binding Type & Location |
| :--- | :---: | :---: | :---: | :--- |
| `openhwgroup/cv32e40x` | PASS | PASS | PASS | Direct RTL (`cv32e40x_core` in `apex_hybrid_tile_upstream_top.sv`, `apex_rvv_cc_core.sv`) |
| `pulp-platform/spatz_vpu` | PASS | PASS | PASS | Direct RTL (`spatz` in `apex_rvv_cc_wrapper.sv`) |
| `pulp-platform/common_cells` | PASS | PASS | PASS | Direct RTL primitives (compiled via `build/spatz_vpu_rtl.flist`) |
| `pulp-platform/cvfpu (fpnew)` | PASS | PASS | PASS | Direct RTL (`fpnew_pkg` / FPU backend for `spatz`) |
| `pulp-platform/obi` | PASS | PASS | PASS | Direct RTL (`obi_demux` in `apex_obi_demux.sv`) |
| `pulp-platform/axi` | PASS | PASS | PASS | Protocol-compatible AXI4 burst mover (`m_axi_*` in `apex_xdma_reshuffler_shell.sv`) + Bender flist |
| `FondazioneChipsIT/FlooNoC` | PASS | PASS | PASS | Direct RTL (`4× floo_router` in `apex_floo_noc_2x2_wide.sv`) |
| `pulp-platform/event_unit_flex` | PASS | PASS | PASS | Direct RTL (`event_unit_top` in `apex_event_unit.sv`) |
| `VictorIsachi/fractal_sync` | PASS | PASS | PASS | Direct RTL (`fractal_sync_2x2` in `apex_fractal_sync_tree.sv`) |
| `KULeuven-MICAS/snax_cluster` | PASS | PASS | PASS | Reference-compatible Shadow-CSR (`apex_snax_shadow_csr` in `apex_gemm_dpe_tile_wrapper.sv`) |

---

## 3. APEX-CMD 256-Bit ISA, Central Base Register Bank & Dynamic Sequencer

### 3.1 Unified 256-Bit Descriptor (`rtl/ctrl/apex_cmd_pkg.sv`, `sw/hal/apex_cmd_isa.h`)
| Word | Bits | Field | Description |
| :---: | :---: | :--- | :--- |
| **W0** | `[31:0]` | `header` | `[3:0]fu_id`, `[7:4]opcode/fmt`, `[11:8]wait_evt`, `[15:12]sig_evt`, `[19:16]pred_id`, `[31:20]flags12` (`src_a/b/dst_ch` Bypass #1/#2, `tile_slot`, `indirect_addr`, `eot`) |
| **W1** | `[63:32]` | `addr_a_lo` | Source A / DRAM Base Offset (lower 32b) |
| **W2** | `[95:64]` | `addr_a_hi` | `[31:29] base_a_id[2:0]` (`BASE[0..7]` selector); `[28:0]` upper address bits |
| **W3** | `[127:96]` | `addr_b` | `[31:29] base_b_id[2:0]`; `[28:0]` Weight / Page Table / Segment Table L1 offset |
| **W4** | `[159:128]` | `addr_c` | `[31:29] base_c_id[2:0]`; `[28:0]` Destination L1 offset |
| **W5** | `[191:160]` | `dims_mnk` | `[31:20] M / beats`, `[19:8] N / page_shift`, `[7:0] K_slices (K/32) / fn_id` |
| **W6** | `[223:192]` | `loop_3d4d` | `[31:24] loop_b`, `[23:16] loop_m`, `[15:8] loop_n`, `[7:0] loop_k` |
| **W7** | `[255:224]` | `strides` | `[31:22] stride_a`, `[21:11] stride_b`, `[10:0] stride_c` (64B units) |

### 3.2 Central Base Register Bank (`BASE[0..7]`) & Position-Independent Command Rings (v47)
* **Motivation:** Transformer layers (32–80 layers) share an identical compute graph; only TCDM Ping-Pong activation buffers and DRAM Weight/KV segments shift per layer.
* **Hardware Implementation (`rtl/ctrl/apex_cmd_to_fu_bridge.sv`):**
  * 8-entry 32-bit Base Register Bank mapped at `MBOX+0xB0..0xCC`.
  * **`BASE[0]` is hardwired to `32'd0`**, guaranteeing 100% backward compatibility for legacy absolute-address commands.
  * Standard software convention: `BASE[1]=Act_Ping`, `BASE[2]=Act_Pong`, `BASE[3]=W_Scratch`, `BASE[4]=KV_Ring`, `BASE[5]=DRAM_W_Seg`, `BASE[6]=DRAM_KV_Seg`, `BASE[7]=Custom`.
* **Dispatch-Time 1× Resolution (Zero FIFO Race):**
  * `apex_cmd_to_fu_bridge` resolves `abs_addr = (base_id == 0) ? raw_addr : (BASE[base_id] + {3'b0, raw_addr[28:0]})` **once at command acceptance** before pushing to the FU's 4-Deep FIFO.
  * Updating `BASE[1..7]` for Layer $L+1$ while Layer $L$ commands are still in flight inside FU 4-Deep FIFOs causes **zero address corruption**, and requires **0% modification** to GEMM/xDMA/VPU streamers.
  * **Impact:** Compiles **1 single Position-Independent MLIR Ring** reused across all 32–80 layers (**-96.9% to -98.8%** command memory footprint).

### 3.3 Dynamic Hardware Sequencer (`rtl/ctrl/apex_cmd_sequencer.sv`)
Zero-multiplier hardware unroller sharing a single L1 table-lookup port (`tbl_rd_req_o`) across four dynamic operations:
1. **3D/4D HW Tile Loop Unroller:** Running accumulators (0 `$mul` cells).
2. **`SEQ_OP_PAGED_KV (1)` — Dynamic PagedKV PTE Walker (v46/v47):**
   * Reads L1-resident PTE (`[29]=evicted`, `[28:25]=dynamic_fmt`, `[24:17]=comp_beats`, `[15:0]=phys_page_id`).
   * If `evicted == 1`, **skips the page in 1 cycle** (0 DRAM/L2 traffic). Otherwise emits `FU_XDMA` with dynamic format and compressed beat count.
3. **`SEQ_OP_MOE_DISPATCH (2)`:** Reads MoE routing table, zero-skips inactive experts, and emits atomic `xDMA -> Bypass #1 -> GEMM -> Bypass #2 -> VPU` chains.
4. **`SEQ_OP_WEIGHT_SEG (4)` — Coarse-Grained Weight Segment Table Lookup (v47):**
   * Resolves Layer/Projection/Expert-level DRAM relocation (`64 KB – 2 MB` segments) via L1-resident table (`[31:28]=fmt_sel`, `[27:20]=meta_beats`, `[19:0]=dram_seg_base_4kb`). Eliminates hardcoded DRAM addresses in compiled rings when weights swap between Storage and DRAM.

---

## 4. 12-Format Decompressor, Variable Block Size & DRAM-Direct Storage

### 4.1 12-Format Inline Decompressor & 0-Cycle `6b -> 8b` Lossless Up-Cast (`rtl/apex_mxfp11_decompressor.sv`)
| `fmt_sel` | Format Name | Storage Bits | Meta / Blk | TCDM Packed Output (`pack_mode=1`) | Target GEMM DPE Mode |
| :---: | :--- | :---: | :---: | :--- | :--- |
| `0` | `MXFP4_E2M1` | 4-bit | 1B E8M0 | 4-bit Dense (128b/cluster) | `FMT_MXFP4` |
| `1` | `MXFP6_E3M2` | 6-bit | 1B E8M0 | **8-bit Up-Cast** (`MXFP8_E5M2`, exp+12, 256b) | `FMT_MXFP8` (0% loss) |
| `2` | `MXFP6_E2M3` | 6-bit | 1B E8M0 | **8-bit Up-Cast** (`MXFP8_E4M3`, exp+6, 256b) | `FMT_MXFP8` (0% loss) |
| `3,4,5` | `MXFP8_E4M3/E5M2/E2M5` | 8-bit | 1B E8M0 | 8-bit Dense (256b/cluster) | `FMT_MXFP8` |
| `6` | `BLK_ZP_INT4` | 4-bit | 2B S+ZP | 4-bit Dense (128b/cluster) | `FMT_ZPINT4` |
| `7` | `BLK_ZP_INT8` | 8-bit | 2B S+ZP | 8-bit Dense (256b/cluster) | `FMT_INT8` |
| `8,9,10` | `FP10 / FP16 / BF16` | 10/16-bit | 0B | 16-bit Aligned (512b/cluster) | `FMT_BF16` |
| **`11`** | **`BLK_ZP_INT6` (v45)** | **6-bit** | **2B S+ZP** | **8-bit Up-Cast** (`{2'b00, val6}`, 256b) | **`FMT_INT8` (0% loss)** |

* **Zero Extra GEMM MACs for 6-bit:** L2/DRAM transfers enjoy 6-bit bandwidth savings (**2.56×**), TCDM stores 8-bit aligned data (saving 2× over 16-bit fallback), and existing 8-bit GEMM DPE executes at 100% precision with **0 additional MAC gates**.
* **Lossless Entropy Layer (`CANON_COMPACT`):** Weights apply offline Canonical Huffman coding (`bypass_codec=0`, 192B table loaded once per layer) over MXFP4/ZP-INT4 for an additional **~1.25× zero-loss compression** (**4.71× total**). KV-Cache sets `bypass_codec=1` for fixed-length random-access pages.
* **Compression Ratio vs Output BW (>64 GB/s Roadmap):**
  - At **64 GB/s L2 compressed input** (`512b/c @ 1 GHz`), `3.76×` (`MXFP4`) to `7.11×` (`W2`) compression implies **`240–455 GB/s` of uncompressed effective bandwidth** entering the tile.
  - Current `1×32-way` (`NUM_CLUSTERS = 1`, `pack_mode=0` 16b slots) + TCDM Port 4 (1 Superbank = `512b/c`) caps decompressed output at **`64 GB/s`**, which is already sufficient for compute-bound **Prefill** (`90.5%–98.4%` GEMM util on 1B–2B models) because arithmetic intensity hides weight load latency.
  - For **memory-bound Decode** (where uncompressed output BW > 64 GB/s is desired), **Bypass #1** (`apex_byp1_fifo`: `1024b/c = 128 GB/s` directly to GEMM Port B, bypassing TCDM) already provides **2× the TCDM Port 4 bandwidth**. Instantiating **`NUM_CLUSTERS = 2` (`2×32-way`, `IN_W = 1024b` / dual 512b beat or dense 4b pack-accumulator)** raises decompressed output to **`128 GB/s` (16b) / `64 GB/s` (8b) / `32 GB/s` (4b)** directly into GEMM Port B.

### 4.2 Variable Block Size (`BLK = 32 / 64 / 128`, 0% GEMM MAC Overhead)
* GEMM DPE (`rtl/gemm/apex_gemm_dpe_tile_wrapper.sv`) operates on native `K=32` inner slices.
* Setting `reg_dpe_mode_q[9:8]` (`0:BLK=32`, `1:BLK=64`, `2:BLK=128`) shifts `k_slice_idx` (`>>0 / >>1 / >>2`) to reuse the same Scale/ZP across 1, 2, or 4 slices with **0% MAC area overhead**.
* **Optimal Pairing:** `MXFP4/6/8` uses OCP standard `BLK=32` (5.9% meta), while `ZP-INT4/6` uses `BLK=64` (5.9% meta, cutting 32-elem 11.1% meta overhead in half) or `BLK=128` (3.0% meta).

### 4.3 DRAM-Direct Storage Layout: Co-located SoA Meta Header (Single Contiguous AXI4 Burst)
```text
Single Contiguous DRAM/L2 AXI4 Burst (64B Aligned, WSTRB = all 1s)
+-----------------------------------+----------------------------------------------------+
| SoA Meta Header (N x 64B beats)   | Compressed Payload (M x 64B beats)                 |
| E8M0 / (Scale+ZP) per block       | Weight: RR-Interleaved Huffman | KV: Dense 4/6/8b  |
+-----------------------------------+----------------------------------------------------+
```
* **DRAM Efficiency (No L2 Required):** Eliminates split Meta/Payload random accesses, maximizing DRAM Row-Buffer Hit rate.
* **L1-Resident Tables:** 128K context (4,096 KV pages × 8B PTE = **32 KB**) and 80-layer Weight Segment Table (**< 4 KB**) reside permanently in 1 MB L1 TCDM (**0 extra DRAM reads** for metadata/format lookup).
* **Dual-Channel xDMA (`APEX_XDMA_DUAL_CH_EN=1`, `SOA_META_SPLIT_EN=1`):** Decouples L2/DRAM Read Prefetch from KV Writeback to eliminate Attention-to-O-Proj pipeline bubbles.

---

## 5. Real-Time 4/6/8-Bit Mixed KV-Cache Compressor & Ventaglio Sparse Unit

### 5.1 Real-Time 6-Format Mixed KV Compressor (`rtl/ctrl/apex_kv_compressor.sv`)
* **Supported Formats (`MBOX+0xA0..0xAC`):** `0:MXFP4`, `1:MXFP6`, `2:MXFP8`, `3:ZP_INT4`, `4:ZP_INT6`, `5:ZP_INT8`.
* **Built-in HW Vector Reduction Tree:** 1-cycle parallel 8-lane BF16 **Min / Max / Sum-Mean Adder Tree** (`comb_max_exp`, `comb_min_exp`, `comb_mean_exp`, `comb_zp`).
* **32-Token L1 Key Ring Buffer:** Accumulates 32 tokens per head in L1 (`8 KB/head`) for Per-Channel `ZP-INT4/6` quantization via existing `apex_macro_reshuffler` (2D transpose), while Per-Token `MXFP4/6/8` Values stream out every token at 1 beat/cycle.
* **2-Level Hybrid Mixed-Type Control:**
  * **Level 1 (Static — MLIR Compiler):** Encodes layer/head sensitivity and base K/V formats into `apex.xdma_store` (`APEX-CMD`).
  * **Level 2 (Dynamic — HW Runtime Tier 2):** Overrides per-page format at 0-cycle overhead: **Attention Sink (`0..3`) → 8-bit (`ZP_INT8`/`MXFP8`)**, **Recent Window (`32 tok`) → 6-bit (`ZP_INT6`/`MXFP6`)**, **Active Body → 4-bit (`ZP_INT4`/`MXFP4`)**, **Cold Low-Score Pages → 4-bit Floor + Sparse Eviction Flag** (updating PTE `evicted` bit).

### 5.2 Ventaglio Zero-Multiplier Sparse Tensor Contraction Unit (`rtl/ctrl/apex_ventaglio_sparse_unit.sv`)
* Conditionally instantiated under `generate if (VENTAGLIO_EN)` (**0 gates when disabled**).
* **Zero-Multiplier Area Optimization:** Replaces 16×16 multipliers with a single auto-encoded `log2(stride)` barrel shifter (`base + (idx << shift)`), reducing standalone area to **`~2.5–3.0 kGE` (< 0.15% of 2.2 MGE Tile)** while delivering **15.07× speedup** on Sparse SpMM (64 NNZ) and **12.29×** on Sparse Attention (128 NNZ) ∥ Dense GEMM.

---

## 6. Complete Tile MMIO Memory Map (`0x0010_0000` – `0x0010_30FF`)

| Base / Offset | Module | Key Registers |
| :--- | :--- | :--- |
| `0x0010_0000` | **FU0: `APEX_GEMM`** | `0x00..0x1C` Ptr A/B/C, Dims, Strides; `0x20` Cmd Push; `0x24` Status; `0x4C` `c_bias`; `0x50..0x5C` DPE Mode (`[9:8]=blk_size_sel`); **`0x60` Bypass Control (`bit[6]=byp_c`, `bit[0]=byp_b`)** |
| `0x0010_1000` | **FU2: `APEX_VPU`** | `0x00..0x1C` SSR Src/Dst/Beats; `0x40` Start; `0x44` Status; 4-Bank LUT-SFU & 4-Stage Fused Epilogue |
| `0x0010_2000` | **FU1: `APEX_XDMA`** | `0x00..0x18` L2/L1/Beats/Ctrl (`dec_fmt_sel`, `axi_dir`, **`[13]=byp_gemm_en`**); `0x30..0x38` 12-Fmt Huffman/Meta; `0x3C..0x4C` AXI4 2D Stride & Perf |
| `0x0010_3000` | **Tile Mailbox & Control** | `0x00` VPU Bypass Ctrl; `0x04` `FW_DONE`; `0x08` Tile Busy; `0x0C` Cycle Counter; `0x10..0x1C` Bench Res 0..3; `0x38` Prof Phase |
| `0x0010_3040` | **APEX-CMD Fetcher** | `0x40` Ring Base; `0x44` **1-Write Doorbell**; `0x50` Reset; `0x5C..0x60` HW MMIO Counters |
| `0x0010_3070` | **FU3: `RVV-CC` Core 1** | `0x70` I-Buf Addr; `0x74` I-Buf Data (maps to `0x8000_3000+`); `0x78` Reg Kernel Fn; `0x7C` Status (`bit31=sw_cv32_en`); `0x80..0x8C` I$/L0/XIF Perf |
| `0x0010_3090` | **Ventaglio Sparse Unit** | `0x90` Base; `0x94` Stride / Push Index; `0x98` Ctrl & Fire; `0x9C` `perf_vent_beats` |
| `0x0010_30A0` | **KV Mixed Compressor** | `0xA0` `KV_CTRL` (`k_fmt`, `v_fmt`, `tier2_auto`, `blk_size_sel`, `fire`); `0xA4` Tier 2 Policy; `0xA8` Meta Stat; `0xAC` Beats In/Out |
| `0x0010_30B0` | **Central Base Bank (v47)** | `0xB0` `BASE[0]` (RO=0); `0xB4..0xCC` `BASE[1..7]` (`Act_Ping`, `Act_Pong`, `W_Scratch`, `KV_Ring`, `DRAM_W`, `DRAM_KV`, `Custom`) |

---

## 7. MLIR 4-Pass Compiler, ONNX E2E Flow & Verified PPA Summary

### 7.1 MLIR Compiler Pipeline (`compiler/onnx_to_apex_mlir.py` → `compiler/apex_mlir_opt.py`)
1. **Frontend:** Lowers ONNX Transformer graph (`RMSNormalization`, `MatMul`, `RotaryEmbedding`, `KVQuantStore`, 4-Head `ScaledDotProductAttention`, `SwiGLU`) into `apex` MLIR dialect. (Decode `M=4` W2/W3 mutation runs **before** optimization so coloring sees final `k_slices`.)
2. **Prologue Split & Bypass Promotion (Pass 2):** `_split_streaming_prologue` splits `%norm_x` into 4+12 beats so `%q` starts earlier; reads `apex_compiler_target.json` `bypass_matrix` with strict 1:1 pairing (`beats >= k_slices * 8` for Bypass #1, `use_cnt == 1` for Bypass #1/#2).
3. **Cycle-Aware FU Scheduler (Pass 4):** Hoists the first `xdma_load` to ring index 0, allows **2-ahead `xdma_load` prefetch** into 4 disjoint weight banks (`0x4000..0x4C00`), models 15-cycle Cross-Command Preload lead time (`7c` bridge + `8c` preload), enforces FIFO-ordered VPU barrier credits, and **defers non-matmul sink chains (`%kv_q -> %kv_wb`)** to eliminate xDMA HoL-blocking & credit shift.
4. **Post-Schedule Phase-Aware Superbank Coloring (Pass 1):** XOR-swizzled `sb_pair` coloring with **3-pass fixpoint re-coloring** prioritizing `hard` (`A(K+1) != B(K)`, Cross-Command Preload `gn.A != g.B_last`) over `drain` (background C-drain `byp_c == 0`) — achieving **0/0/0 collisions across ALL 4 rings** (`llm_full_layer` & `onnx_llm_full_layer` Prefill + Decode).
5. **Barrier Graph Coloring (Pass 3) & PIC Codegen:** Elides software barriers on hardware `valid/ready` bypass edges and emits **Position-Independent Command Rings (`build_mlir_pic_base_ring`)**.

### 7.2 Measured RTL, ONNX E2E & 1B–2B GVSoC Verification Results

| Verification Benchmark | Baseline / Naive | **APEX Final Verified** | Measured Gain / Utilization |
| :--- | :---: | :---: | :--- |
| **1-Tile Prefill** (`sw-full-layer`, Real CV32) | 1,385 cyc (199 MMIO, 55.2% GEMM) | **518 cyc** (`prof 528`, **1 MMIO**) | **93.2% GEMM**, **94.3% Busy**, -99.5% MMIO |
| **1-Tile Decode** (`sw-full-layer`, Real CV32) | 1,261 cyc (185 MMIO, 44.3% GEMM) | **427 cyc** (`prof 433`, **1 MMIO**) | **92.8% GEMM**, **94.2% Busy**, -99.5% MMIO |
| **ONNX→MLIR E2E** (`sw-onnx-mlir-e2e`) | 533 cyc (36 ops, 87.1% GEMM) | Prefill **492 cyc** (`1.08×`) / Decode **392 cyc** (`1.36×`) | **86.9% / 87.2% GEMM**, **94.8% / 94.5% Busy**, **0/0/0 col** |
| **MLIR Full-Layer** (`sw-mlir-layer`) | 448 cyc (29 ops, 84.5% GEMM) | **442 cyc** (`1.01×`, 30 ops, 320 conf) | **85.7% GEMM**, **94.4% Busy**, **0/0/0 col** |
| **PIC Multi-Layer Ring** (`sw-prod-pic-e2e`) | 32–80 layer rings | L0 **500 cyc** / L1 **510 cyc** (`300` conf) | **-96.9% (32L) / -98.8% (80L)** CMD memory, 0 rewrites |
| **4-Tile 2×2 Mesh** (`sim-mesh-4tile-sw`) | Unicast 1,921 cyc / 789 beats | Bcast **1,801 cyc / 233 beats** (`276 → 4` MMIO) | **1.07× cyc / 3.39× L2 beats**, 396 conf, FractalSync PASS |
| **4-Tile Real Bypass #1** (`fw_4tile_llm_bcast.hex`) | Unicast 2,341 cyc / 737 beats | Bcast **1,991 cyc / 197 beats** | **1.18× cyc / 3.74× L2 beats**, **0 TCDM conflicts** |
| **FlooNoC Microbench** (`sim-floo-bcast`) | Unicast 1,031 cyc / 1,024 beats | 4× `floo_router` XY-Mask Broadcast | **3.92× cyc / 4.00× fewer L2 inj beats** (`63.6 GB/s`) |
| **ONNX Full-Layer Accuracy** (`onnx-e2e-verify`, OCP `np.ceil`) | FP32 Golden | MXFP4+T1 / MXFP4+Strict / ZP4+T2 / MXFP6→8+Strict | **32.3 / 33.1 / 35.0 / 44.8 dB** (**CosSim 0.999702–0.999984**) |
| **GVSoC 1B–2B Full-Layer** (`gvsoc-sim`, **16.38 TOPS**) | 1-Tile @ 1 GHz, 64B/c | TinyLlama-1.1B / Llama-3.2-1B / Qwen2.5-1.5B / Gemma-2-2B | **90.5% / 92.7% / 97.5% / 98.4% GEMM** (`14.84–16.12 T`) |
| **Decode Tok/s (1T / 4T, Ctx=2K)** (`gvsoc-sim`) | 1-Layer modeled | 1.1B: `152.1/547.4` · 1B: `149.9/539.7` | 1.5B: `112.6/405.4` · 2B: `68.9/248.0` tok/s |

> **Single-Layer Strict-RAW Note:** Short 1-layer MLIR rings (`sw-mlir-layer` / `sw-onnx-mlir-e2e`) include a fixed ~38–44 cyc cold-start (`%wq` 16b AXI4+decomp) plus ~23–26 cyc doorbell/sync overhead, yielding 85.7%–87.0% whole-ring GEMM utilization while steady-state GEMM efficiency reaches **~96–97%** (matching **93.2%** on `sw-full-layer` and **90.5%–98.4%** on full-layer 1B–2B models).

---

## 8. Reproducible Build, Upstream IP Integration & Verification Commands

All simulation, benchmark, and synthesis targets depend on `ensure-upstream`, which automatically downloads and binds real upstream IPs (`cv32e40x`, `spatz_vpu`, `MAGIA`, `FlooNoC`, `snax_cluster`) via `scripts/bootstrap_env.sh` and `bender checkout` (set `OFFLINE_CI=1` only for air-gapped verification).

```bash
# 0. One-Time Tooling & Upstream IP Bootstrap
make setup-env && source env_apex.sh
make bootstrap

# 1. SSOT Validation across all 6 Hardware Presets
make validate-cfg-all

# 2. Standalone IP Unit Verifications (Verilator)
make sim-base-bridge-v47      # Central Base Register Bank BASE[0..7] & Race-Free FIFO Test
make sim-kv-comp-v43          # 6-Format 4/6/8b Mixed KV Compressor (Tier 1 + Tier 2)
make sim-rvv-cc-v38           # RVV-CC Core + L0 I-Buffer + CV-X-IF Adapter

# 3. ONNX Model Compression, MLIR 4-Pass Compile & Full-Layer Accuracy/BW Verification
make onnx-e2e-verify          # FP32 Golden vs Compressed Full-Layer (CosSim > 0.999)

# 4. Production Real Dual-CV32E40X + Upstream Spatz VPU RTL Benchmarks
make sw-prod-pic-e2e          # v47 PIC Multi-Layer Ring + WeightSeg + Dynamic PagedKV PTE
make sw-onnx-mlir-e2e         # ONNX->MLIR Naive vs v42 Full-Opt Prefill vs Decode M=4+W2
make sw-full-layer            # 1-Tile Full-Layer Prefill/Decode/PagedKV/MoE
make sw-rvv-cc-e2e            # Real Core 1 RVV 1.0 Binary E2E (SAXPY, RoPE+LUT, Concurrent)
make sw-ventaglio-bench       # Ventaglio Sparse SpMM & Sparse Attention || Dense GEMM
make sw-kv-mixed-e2e          # KV Mixed Tier 1 + Tier 2 Pyramid || Dense GEMM
make sim-mesh-4tile-sw        # 4-Tile 2x2 Mesh (65.54 TOPS) + FractalSync

# 5. Yosys Flattened Area (GE) Overhead Verification
make synth-ventaglio-compare  # Zero-Multiplier Ventaglio Delta GE (<0.15% Tile)
make synth-kv-comp-compare    # KV Mixed Compressor Tier 1 vs Tier 1+2 GE
```
