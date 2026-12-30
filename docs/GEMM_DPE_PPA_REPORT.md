# APEX-GEMM v26: Block-DPE Cycle & PPA Comparison Report

All variants share the **exact same 8-Superbank TCDM BW (`1024b A / 1024b B / 512b C`)** @ 1 GHz (W4A8).

## 1. Architecture & Estimated PPA Summary

| Variant | Peak W4A8 (@1GHz) | MXFP32 Scale | Act-Stat RF | Psum SRAM | Est. Logic (kGE) | Peak TOPS / 100kGE |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| v24 Default (4x4xK16, ACC=1) | **4.10 TOPS** | 2x K16 | 0.25 KiB | 0.5 KiB | ~145 kGE | **2.82** |
| v25 RF-Fold (8x8xK16, ACC=2) | **8.19 TOPS** | 2x K16 | 1.00 KiB | 1.0 KiB | ~260 kGE | **3.15** |
| v26 DPE-8   8x(4x32x8)  [16.38T] | **16.38 TOPS** | 1:1 (K=32) | 2.00 KiB | 16.0 KiB | ~490 kGE | **3.34** |
| v26 DPE-16  16x(4x32x8) [32.77T] | **32.77 TOPS** | 1:1 (K=32) | 4.00 KiB | 32.0 KiB | ~920 kGE | **3.56** |

## 2. Workload Cycle & Effective TOPS Comparison

### Prefill M=128, N=128, K=1024 (BF16 out)
| Variant | Total Cycles | Effective TOPS | Peak Util (%) |
| :--- | :---: | :---: | :---: |
| v24 Default (4x4xK16, ACC=1) | 8197 cyc | **4.09 TOPS** | 99.9% |
| v25 RF-Fold (8x8xK16, ACC=2) | 8197 cyc | **4.09 TOPS** | 50.0% |
| v26 DPE-8   8x(4x32x8)  [16.38T] | 2114 cyc | **15.87 TOPS** | 96.9% |
| v26 DPE-16  16x(4x32x8) [32.77T] | 1284 cyc | **26.13 TOPS** | 79.8% |

### Prefill M=64,  N=128, K=1024 (BF16 out)
| Variant | Total Cycles | Effective TOPS | Peak Util (%) |
| :--- | :---: | :---: | :---: |
| v24 Default (4x4xK16, ACC=1) | 4101 cyc | **4.09 TOPS** | 99.9% |
| v25 RF-Fold (8x8xK16, ACC=2) | 4101 cyc | **4.09 TOPS** | 49.9% |
| v26 DPE-8   8x(4x32x8)  [16.38T] | 1090 cyc | **15.39 TOPS** | 93.9% |
| v26 DPE-16  16x(4x32x8) [32.77T] | 772 cyc | **21.73 TOPS** | 66.3% |

### Prefill M=32,  N=128, K=1024 (BF16 out)
| Variant | Total Cycles | Effective TOPS | Peak Util (%) |
| :--- | :---: | :---: | :---: |
| v24 Default (4x4xK16, ACC=1) | 2053 cyc | **4.09 TOPS** | 99.8% |
| v25 RF-Fold (8x8xK16, ACC=2) | 2053 cyc | **4.09 TOPS** | 49.9% |
| v26 DPE-8   8x(4x32x8)  [16.38T] | 578 cyc | **14.51 TOPS** | 88.6% |
| v26 DPE-16  16x(4x32x8) [32.77T] | 772 cyc | **10.87 TOPS** | 33.2% |

### Decode  M=16,  N=128, K=1024 (Batched)
| Variant | Total Cycles | Effective TOPS | Peak Util (%) |
| :--- | :---: | :---: | :---: |
| v24 Default (4x4xK16, ACC=1) | 1029 cyc | **4.08 TOPS** | 99.5% |
| v25 RF-Fold (8x8xK16, ACC=2) | 1029 cyc | **4.08 TOPS** | 49.8% |
| v26 DPE-8   8x(4x32x8)  [16.38T] | 578 cyc | **7.26 TOPS** | 44.3% |
| v26 DPE-16  16x(4x32x8) [32.77T] | 772 cyc | **5.43 TOPS** | 16.6% |

### Decode  M=1,   N=128, K=1024 (GEMV)
| Variant | Total Cycles | Effective TOPS | Peak Util (%) |
| :--- | :---: | :---: | :---: |
| v24 Default (4x4xK16, ACC=1) | 517 cyc | **0.51 TOPS** | 12.4% |
| v25 RF-Fold (8x8xK16, ACC=2) | 517 cyc | **0.51 TOPS** | 6.2% |
| v26 DPE-8   8x(4x32x8)  [16.38T] | 578 cyc | **0.45 TOPS** | 2.8% |
| v26 DPE-16  16x(4x32x8) [32.77T] | 772 cyc | **0.34 TOPS** | 1.0% |
