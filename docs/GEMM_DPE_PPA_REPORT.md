# APEX-LLM v51 GEMM Block-DPE PPA Report (`16×(4,32,8)`)

> **Target:** `arch_spec.yaml` (`apex_tile_32tops_dpe_16x4x32x8` v51.0.0) @ **1 GHz**
> **Active Geometry:** `16 × (in_row=4, dp_len=32, out_col=8)` → **32.77 TOPS/Tile** (**131.07 TOPS** 4-Tile Pod)
> **Microarchitecture:** Unified `8u × 4u` Sign-Magnitude Mantissa/INT DPE + 2-level Hierarchical Micro-Exponent Alignment (`19b → 21b`) + 3-level Balanced Max/Adder Trees + Operand Isolation + `32 KiB` Dual-Port INT32/FP32 Psum SRAM

---

## 1. Yosys Synthesis Summary (`1 × 32 × 1` DPE Unit)

| Metric | Legacy Serial Multi-Path | **v51 Unified `8u × 4u` DPE** | Delta |
| :--- | ---: | ---: | ---: |
| **Gate Equivalent (GE)** | 49.84 kGE | **46.32 kGE** | **−7.1%** |
| **Total Cells** | — | **31,443** | — |
| **Reset Flip-Flops (`DFFR`)** | — | **995** | Unreset datapath DFFs |
| **Techmap Longest Topological Path (LTP)** | — | **174** (`s1_psum_q[0][18]`) | Balanced 3-level tree |

---

## 2. Format Coverage & RTL Verification (`make sim-gemm-dpe`)

| Test Case | Format Combination | Result | Notes |
| :--- | :--- | :--- | :--- |
| Test 1–3 | Prefill `8,192` MACs (W4A8 / INT) | **PASS** | **BIT-EXACT** |
| Test 4 | `ZP_INT8 × ZP_INT4` (`zp = 5`) | **PASS** | **16/16 BIT-EXACT** (Zero-Point factoring) |
| Test 5 | `MXFP8 × MXFP4`, `MXFP8 × ZP_INT4` | **PASS** | FP32 accumulation accurate |
| Test 6 | Clock-Gating Activity | **PASS** | **93.8%** idle-block gating efficiency |

---

## 3. TCDM & Decompressor Balance (`16×(4,32,8)`)

- **TCDM Organization:** `8 × 512b` Superbanks (`4,096 b/cyc = 512 GB/s` aggregate)
  - Port 0 (`GEMM A`): **1,024b** (`2 SB` bonded, Read)
  - Port 1 (`GEMM B`): **1,024b** (`2 SB` bonded, Read)
  - Port 2 (`GEMM C-Drain`): **512b** (`1 SB`, Write)
  - Port 3 (`Spatz VPU / RVV-CC`): **1,024b** (`2 SB` bonded, R/W)
  - Port 4 (`xDMA`): **512b** (`1 SB`, R/W)
- **Fixed-Fast 3:4 Decompressor Output:** **`85.3 GB/s`** → uses **`66.6%`** of Port B / Bypass #1 (`128 GB/s`).
- **Arithmetic Intensity Ridge Point:** $B^*_{64\text{ GB/s}} = 128$, $B^*_{85.3\text{ GB/s}} = 96$.
  - All Decode / Speculative Decode regimes ($B = 1 \dots 95$) remain **100% BW-bound** and absorb the full **+33%** BW uplift with zero internal compute stall.

---

## 4. Reproduce

```bash
make gen-system
make sim-gemm-dpe
bash scripts/synth_gemm_dpe_yosys.sh
```
