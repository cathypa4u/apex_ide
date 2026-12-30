# APEX-LLM Hybrid Tile Architecture & Requirements Specification (v47.0)

> **Document Purpose:** Production-grade Hardware/Software Co-Design Requirements & Architecture Specification for the **APEX-MAGIA-SNAX** Hybrid NPU Tile (`16.38 TOPS/Tile @ 1 GHz`, scalable to `2×2` / `N×N` Mesh). Designed as a complete, self-contained blueprint enabling full reproduction of RTL, MLIR compiler, firmware, verification, and synthesis flows.

---

## 1. System Requirements & Design Philosophy

### 1.1 Target Workload & Quantitative Requirements
* **Target Workloads:** Transformer LLM Prefill (`M=64+`), Decode (`M=1..8` Continuous Batching), PagedAttention (up to 128K+ context), Mixture-of-Experts (MoE Top-K), and Unstructured Sparse Attention / SpMM.
* **Throughput & Utilization Targets:**
  * Single Tile Peak Compute: **16.38 TOPS (INT8/MXFP8)** / **32.77 TOPS (MXFP4/ZP-INT4)** @ **1.0 GHz** (3nm–5nm timing-closed).
  * 2×2 Multi-Tile Mesh: **65.54 TOPS** aggregate with 4 MB distributed L1 TCDM and $O(\log N)$ **FractalSync** hardware barrier.
  * Sustained Tile Busy Rate: **> 95%** (Prefill 96.7%, Decode 97.5% measured on Real Dual-CV32E40X RTL).
  * Control Bus Overhead: **> 98% reduction** in CV32 MMIO writes via 1-Write Ring Doorbell (`APEX-CMD`).
* **Production Accuracy Targets (Datacenter Lossless-Equivalent):**
  * Full-Layer Output Cosine Similarity: **> 0.995** (measured **0.9990 – 0.9998** on real ONNX Llama 1-layer weights).
  * No 2-bit KV quantization or multiplier-heavy Online Hadamard rotation in hardware; enforce **4/6/8-bit Mixed Precision** floor with **Tier 2 Sparse Eviction**.
* **Single Source of Truth (SSOT) Requirement:**
  * All hardware parameters, C HAL headers, SystemVerilog packages, and MLIR compiler target contracts (`build/apex_compiler_target.json`) MUST be auto-generated from `arch_spec.yaml` (and preset YAMLs in `configs/`) via `scripts/gen_arch_headers.py` and `scripts/gen_tile_rtl.py`.

---

## 2. Top-Level Tile Microarchitecture (Dual-CV32E40X + 4-FU Socket)

```text
+========================================================================================+
|                        APEX-Tile v47 (16.38 TOPS @ 1 GHz, 1 MB L1)                     |
|                                                                                        |
|  +-----------------------+     +----------------------------+    +------------------+  |
|  | Core 0: Main CV32E40X |<--->| 16 KB Shared 2-Bank I-Cache|<-->| Core 1: RVV-CC   |  |
|  | (Control / Doorbell)  |     | Port 0: Core0 / Port 1: C1 |    | CV32E40X + 1KB L0|  |
|  +-----------+-----------+     +----------------------------+    | + CV-X-IF->Spatz |  |
|              | 1-Write Doorbell                                  +--------+---------+  |
|              v                                                            |            |
|  +------------------------------------------------------------------------+---------+  |
|  | APEX-CMD Control Plane: Fetcher (64-deep) -> Sequencer (3D/4D, PTE, WeightSeg,   |  |
|  | MoE) -> 4-Way Split-Queue -> Parallel FU Bridge + Central Base Reg Bank BASE[0:7]|  |
|  +-----+--------------------+--------------------+--------------------+-------------+  |
|        | FU0                | FU1                | FU2                | FU3            |
|        v                    v                    v                    v                |
|  +-----------+        +-----------+        +-----------+        +-----------+          |
|  | APEX_GEMM |<--#1---| APEX_XDMA |        | APEX_VPU  |        | RVV-CC /  |          |
|  | 8x(4x32x8)| Bypass | Dual-Ch RW|        | Mode-B SSR|        | Ventaglio |          |
|  | Block-DPE |        | 12-Fmt Dec|        | 4-Stg Epi |        | Sparse    |          |
|  | Var BLK   |---#2-->| SoA Split |        | 4-Bank LUT|        | KV-Comp   |          |
|  +-----+-----+ Bypass +-----+-----+        +-----+-----+        +-----+-----+          |
|        |                    |                    |                    |                |
|  +=====v====================v====================v====================v=============+  |
|  |            1 MB Shared L1 TCDM (8 Superbanks x 512b) + SoA Scale SRAM            |  |
|  +==================================================================================+  |
+========================================================================================+
```

### 2.1 Dual-CV32E40X Control & Shared Instruction Hierarchy
* **Core 0 (`Main CV32E40X`):** Orchestrates host mailbox, updates Central Base CSRs (`BASE[1..7]`), initializes L1-resident Weight Segment Tables & PagedKV PTEs, and fires a single 1-write Ring Doorbell (`MBOX+0x44`).
* **Core 1 (`RVV-CC CV32E40X`, `rtl/ctrl/apex_rvv_cc_core.sv`):** Dedicated RVV 1.0 vector coprocessor controller (`X_EXT=1`) booting from isolated address `boot_addr_i + 0x3000`.
  * **1 KB Local L0 Instruction Buffer:** Serves tight RVV 1.0 inner loops in 1 cycle with **0 bank conflict** against Core 0; L0 misses refill automatically from Port 1 of the **16 KB 2-Bank Shared I-Cache** (`rtl/ctrl/apex_shared_icache.sv`).
  * **`apex_cvxif_spatz_adapter.sv`:** Connects CV32E40X `CV-X-IF` to `pulp-platform/spatz_vpu` (`RVD=0`, no FP64, VLEN=1024, DLEN=1024) via a **1-cycle `vsetvli` fast-path**, **16-entry decoupled Issue Queue**, and **1-stage 1 GHz decoupling register slice**.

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
| `0x0010_0000` | **FU0: `APEX_GEMM`** | `0x00..0x1C` Ptr A/B/C, Dims, Strides; `0x20` Cmd Push; `0x24` Status; `0x4C` Bypass #1/#2; DPE Mode (`[9:8]=blk_size_sel`) |
| `0x0010_1000` | **FU2: `APEX_VPU`** | `0x00..0x1C` SSR Src/Dst/Beats; `0x40` Start; `0x44` Status; 4-Bank LUT-SFU & 4-Stage Fused Epilogue |
| `0x0010_2000` | **FU1: `APEX_XDMA`** | `0x00..0x18` L2/L1/Beats/Ctrl (`dec_fmt_sel`, `axi_dir`); `0x30..0x38` 12-Fmt Huffman/Meta; `0x3C..0x4C` AXI4 2D Stride & Perf |
| `0x0010_3000` | **Tile Mailbox & Control** | `0x00` VPU Bypass Ctrl; `0x04` `FW_DONE`; `0x08` Tile Busy; `0x0C` Cycle Counter; `0x10..0x1C` Bench Res 0..3; `0x38` Prof Phase |
| `0x0010_3040` | **APEX-CMD Fetcher** | `0x40` Ring Base; `0x44` **1-Write Doorbell**; `0x50` Reset; `0x5C..0x60` HW MMIO Counters |
| `0x0010_3070` | **FU3: `RVV-CC` Core 1** | `0x70` I-Buf Addr; `0x74` I-Buf Data (maps to `0x8000_3000+`); `0x78` Reg Kernel Fn; `0x7C` Status (`bit31=sw_cv32_en`); `0x80..0x8C` I$/L0/XIF Perf |
| `0x0010_3090` | **Ventaglio Sparse Unit** | `0x90` Base; `0x94` Stride / Push Index; `0x98` Ctrl & Fire; `0x9C` `perf_vent_beats` |
| `0x0010_30A0` | **KV Mixed Compressor** | `0xA0` `KV_CTRL` (`k_fmt`, `v_fmt`, `tier2_auto`, `blk_size_sel`, `fire`); `0xA4` Tier 2 Policy; `0xA8` Meta Stat; `0xAC` Beats In/Out |
| `0x0010_30B0` | **Central Base Bank (v47)** | `0xB0` `BASE[0]` (RO=0); `0xB4..0xCC` `BASE[1..7]` (`Act_Ping`, `Act_Pong`, `W_Scratch`, `KV_Ring`, `DRAM_W`, `DRAM_KV`, `Custom`) |

---

## 7. MLIR 4-Pass Compiler, ONNX E2E Flow & Verified PPA Summary

### 7.1 MLIR Compiler Pipeline (`compiler/onnx_to_apex_mlir.py` → `compiler/apex_mlir_opt.py`)
1. **Frontend:** Lowers ONNX Transformer graph (`RMSNormalization`, `MatMul`, `RotaryEmbedding`, `KVQuantStore`, 4-Head `ScaledDotProductAttention`, `SwiGLU`) into `apex` MLIR dialect.
2. **Pass 1 (TCDM Ping-Pong Allocation):** Liveness-based 4 KB slot allocation.
3. **Pass 2 (Stream Bypass Promotion):** Reads `apex_compiler_target.json` `bypass_matrix` to promote 1:1 `xDMA->GEMM B` (Bypass #1) and `GEMM C->VPU` (Bypass #2).
4. **Pass 3 (Barrier Graph Coloring):** Elides software barriers on hardware `valid/ready` bypass edges (deadlock-free).
5. **Pass 4 (Modulo Prefetch Hoisting & PIC Codegen):** Hoists independent `xDMA` loads across 4-Head Attention and emits **Position-Independent Command Rings (`build_mlir_pic_base_ring`)** + Decode `M=4` Batched W2/W3 rings.

### 7.2 Measured RTL & ONNX E2E Verification Results

| Verification Benchmark | Baseline | **APEX v47 Production** | Measured Gain / Accuracy |
| :--- | :---: | :---: | :--- |
| **1-Tile Prefill** (`sw-full-layer`, Real CV32) | 1,385 cyc (199 MMIO, 18.2% Bubble) | **888 cyc** (**1 MMIO**, **3.3% Bubble**) | **-35.9% cycles**, **-99.5% MMIO**, **96.7% Busy** |
| **1-Tile Decode** (`sw-full-layer`, Real CV32) | 1,261 cyc (185 MMIO, 18.6% Bubble) | **928 cyc** (**1 MMIO**, **2.5% Bubble**) | **-26.4% cycles**, **-99.5% MMIO**, **97.5% Busy** |
| **4-Tile 2×2 Mesh** (`sim-mesh-4tile-sw`) | 502–526 cyc/tile (276 MMIO) | **340–345 cyc/tile** (**4 MMIO**) | **-31.3–35.4% cycles**, **-98.6% MMIO**, FractalSync PASS |
| **Dual-CV32 RVV 1.0 Binary** (`sw-rvv-cc-e2e`) | — | 96 CV-X-IF ops, 393 L0 Hits, 764 I$ Hits | SAXPY **91.4% Busy**, `GEMM∥xDMA∥RVV` **88.7% Busy** |
| **Ventaglio Sparse** (`sw-ventaglio-bench`) | SpMM 1,115c / Attn 2,187c | **74c** / **178c** (`~2.5 kGE`, <0.15% Tile) | **15.07×** / **12.29× speedup** |
| **ONNX Full-Layer E2E** (`onnx-e2e-verify`) | FP32 Golden | `W=MXFP4(B32)+KV(ZP4_B64/MXFP4_B32)`<br>`W=ZP4(B64)+KV Tier2(8/6/4b+Ventaglio)` | **4.71× W / 3.76× KV**, Meta **5.9%**, **CosSim 0.999126**<br>**4.71× W / 4.92× KV**, Meta **6.0%**, **CosSim 0.999785** |
| **PIC Multi-Layer Ring** (`sw-prod-pic-e2e`) | 32–80 layer rings | **1× Shared Ring** + Base CSR Swap | **-96.9% (32L) / -98.8% (80L)** CMD memory, 0 rewrites |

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
