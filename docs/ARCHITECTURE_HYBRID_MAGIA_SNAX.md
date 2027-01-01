# APEX-LLM Hybrid MAGIA–SNAX Architecture Specification (v51)

본 문서는 레거시 v11/v33/v47 및 구형 `8×(4,32,8)` / 32-way Huffman 기반 설명을 제거하고, **최신 v51 SSOT 구조(`16×(4,32,8)` Unified `8u×4u` DPE + Fixed-Fast 3:4 Decompressor + `8×512b` Dual-SB TCDM + Asymmetric Dual-Plane FlooNoC + Multi-Pod Scale-Out)** 기준으로 재작성된 공식 아키텍처 문서입니다.

---

## 1. Tile 내부 구조 (`apex_hybrid_tile_top.sv` / `apex_magia_tile_wrapper.sv`)

```mermaid
flowchart LR
    subgraph CTRL["Dual Control Complex (Shared 16KB I$)"]
        C0["CV32E40X #0\n(Main + APEX-CMD)"]
        C1["CV32E40X #1\n(RVV-CC, 1KB L0 I$)"]
        EU["event_unit_top\n(IRQ/WFE/Barrier)"]
    end

    subgraph TCDM["1,024 KiB L1 TCDM (8 x 512b Superbanks = 512 GB/s)"]
        P0["Port 0: 1024b (2 SB, R)"]
        P1["Port 1: 1024b (2 SB, R)"]
        P2["Port 2: 512b (1 SB, W)"]
        P3["Port 3: 1024b (2 SB, R/W)"]
        P4["Port 4: 512b (1 SB, R/W)"]
    end

    subgraph FUS["4 Standardized FU Sockets"]
        GEMM["FU0: GEMM DPE\n16x(4,32,8) = 32.77T\nUnified 8u x 4u"]
        XDMA["FU1: xDMA\nFixed-Fast 3:4 Dec\n64 -> 85.3 GB/s"]
        VPU["FU2: Spatz VPU\n1024b + 4-Bank LUT\nFused Epilogue"]
        RVV["FU3: RVV-CC\nSpatz (No FP64)"]
    end

    C0 --> EU
    C1 --> RVV
    XDMA -- "Bypass #1\n1024b (FWFT)" --> GEMM
    GEMM -- "Bypass #2\n512b" --> VPU
    P0 --> GEMM
    P1 --> GEMM
    GEMM --> P2
    P3 <--> VPU & RVV
    P4 <--> XDMA
```

### TCDM `8 × 512b` Superbank 포트 매핑
| 포트 | 연결 FU | 폭 | Superbank 할당 | 방향 | 대역폭 (@ 1 GHz) |
| :--- | :--- | ---: | :--- | :---: | ---: |
| **Port 0** | `GEMM A` | **1,024b** | 2 SB bonded | Read | `128 GB/s` |
| **Port 1** | `GEMM B` | **1,024b** | 2 SB bonded | Read | `128 GB/s` |
| **Port 2** | `GEMM C-Drain` | **512b** | 1 SB | Write | `64 GB/s` |
| **Port 3** | `Spatz VPU / RVV-CC` | **1,024b** | 2 SB bonded | R/W | `128 GB/s` |
| **Port 4** | `xDMA` | **512b** | 1 SB | R/W | `64 GB/s` |

---

## 2. Unified `8u × 4u` Sign-Magnitude Mantissa/INT DPE (`rtl/gemm/`)

```mermaid
flowchart LR
    A["Act Operand\n(8b: MXFP8 / INT8 / BF16)"] --> EXT_A["Sign-Mag Unpack\n& Operand Isolation"]
    B["Wgt Operand\n(4b: MXFP4/6 / ZP_INT4)"] --> EXT_B["Sign-Mag Unpack\n& ZP Factoring"]
    EXT_A & EXT_B --> MUL["Unified 8u x 4u\nArray (dp_len=32)"]
    MUL --> ALIGN["2-Level Micro-Exp Align\n(19b -> 21b, 3-lvl Max Tree)"]
    ALIGN --> ADD["Balanced Adder Tree"]
    ADD --> SRAM["32 KiB Dual-Port\nINT32 / FP32 Psum SRAM"]
```

- **지원 조합:** `MXFP4/6/8 × MXFP4/6/8/BF16`, `ZP_INT4/6/8 × ZP_INT4/6/8`, `ZP_INT4/6/8 × MXFP4/6/8/BF16`, `BF16 × BF16`.
- **합성 결과 (`1×32×1`):** **`46.32 kGE`** (`31,443` cells, `995 DFFR`, **−7.1%** vs 직렬 `49.84 kGE`), Techmap **`LTP = 174`**.
- **시뮬레이션 (`make sim-gemm-dpe`):** Prefill `8,192` MAC BIT-EXACT, `ZP_INT8×ZP_INT4 (zp=5)` 16/16 BIT-EXACT, `MXFP8×MXFP4`/`MXFP8×ZP_INT4` PASS, Clock-Gating **`93.8%`**.

---

## 3. Fixed-Length Fast 3:4 Decompressor (`rtl/apex_mxfp11_decompressor.sv`)

```mermaid
flowchart LR
    IN["AXI4 Wide In\n512b @ 1GHz = 64 GB/s"] --> GB["Fixed-Length 3:4 Gearbox\nDense 4/6/8b | 3b-Palette\n6b->8b 0-cyc | Exp-Idx"]
    GB --> PK["Double-Beat Packer\n(Unreset Datapath DFF)"]
    PK --> FIFO["u_byp1_fifo\n64 x 1024b (SYNC_RD=1\n+ 2-entry FWFT Skid)"]
    FIFO --> GEMM["GEMM Port B / Bypass #1\n1024b (128 GB/s cap)"]
```

- **면적/타이밍:** **`52.50 kGE`** (`3,328 DFF + 203 DFFR`, **−82.9%** vs 레거시 32-way Huffman `306.4 kGE`), **`LTP = 21`**.
- **Roofline 정합성:**
  - 출력 **`85.3 GB/s`**는 Port B / Bypass #1 용량 **`128 GB/s`**의 **`66.6%`**.
  - 연산/대역폭 임계점(Ridge Point): $B^*_{64G} = 128$, $B^*_{85.3G} = 96$.
  - 따라서 `B = 1..95` (모든 Decode 및 Speculative Decode 구간)는 **100% BW-bound**로, `+33%` 대역폭 향상이 내부 compute 병목 없이 그대로 성능 이득으로 전환됩니다.

---

## 4. Pod / Multi-Pod System & 비대칭 듀얼 플레인 NoC (SSOT 생성)

`arch_spec.yaml` 및 `configs/system_*.yaml`의 `pod`, `system`, `noc`, `upstream_ips` 섹션으로부터 [gen_system_rtl.py](../scripts/gen_system_rtl.py)가 자동 생성합니다.

| 계층 | 생성 파일 | 연결되는 Upstream IP |
| :--- | :--- | :--- |
| **Config Pkg** | `rtl/generated/apex_hybrid_cfg_pkg.sv` | — |
| **Pod NoC** | `rtl/generated/apex_noc_pod_gen.sv` | `FondazioneChipsIT/FlooNoC` (`floo_router`) |
| **Pod Top** | `rtl/generated/apex_pod_top_gen.sv` | `apex_magia_tile_wrapper`, `fractal_sync_2x2` |
| **System Top** | `rtl/generated/apex_system_top_gen.sv` | `SYS_POD_ROWS × SYS_POD_COLS` Pods + 전역 집계 |

- **Asymmetric Dual-Plane NoC:**
  - `wgt_plane_multicast: false` → Weight Plane `EnMulticast = 0` (Unicast 최적화, 라우터 면적·동적전력 절감).
  - `act_plane_multicast: true` → Act/Collective Plane `EnMulticast = 1` (XY-Mask 하드웨어 Broadcast).
- **Scale-Out 프리셋:**
  - `1 Pod`: 4 Tiles, `131.07 TOPS`, `4 MB L1`, `256 GB/s` (`LPDDR5X_LP6`)
  - `2 Pods`: 8 Tiles, `262.14 TOPS`, `8 MB L1`, `512 GB/s` (`HBM3E_2CH`)
  - `4 Pods`: 16 Tiles, `524.29 TOPS`, `16 MB L1`, `1,024 GB/s` (`HBM3E_4CH`)

---

## 5. 1B–2B ONNX 컴파일 · BF16 vs Mixed-Type 정확도 · GVSoC 사이클

실행: `make bench-1b2b-onnx` ([bench_1b2b_onnx_bf16_verify.py](../compiler/bench_1b2b_onnx_bf16_verify.py))

> **DRAM 입력 BW는 물리 한계 `64.0 GB/s/Tile` 기준**이며, Fixed-Fast 3:4 내부 출력(`85.3 GB/s`)은 Port B(`128 GB/s`) 한계(`66.6%` 점유) 내에서 별도로 동작합니다.

| Model | Prefill (`S=512`) 1L | GEMM% | Eff T | BF16 (`B=1`) | MixBal (`B=1`) | Gain | Tok/s `B=1` (`1T/4T`) | Spec `B=4` (`1T/4T`) |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `TinyLlama-1.1B` | 1,821,169 cyc | 79.2% | 25.94 T | 1,409,088 c | 423,413 c | **3.33×** | 107.4 / 386.5 | 343.5 / 1236.7 |
| `Llama-3.2-1B` | 2,355,387 cyc | 83.5% | 27.35 T | 1,966,144 c | 588,590 c | **3.34×** | 106.2 / 382.3 | 339.8 / 1223.3 |
| `Qwen2.5-1.5B` | 1,643,614 cyc | 92.0% | 30.13 T | 1,495,104 c | 449,479 c | **3.33×** | 79.5 / 286.0 | 254.3 / 915.3 |
| `Gemma-2-2B` | 2,696,379 cyc | 95.0% | 31.14 T | 2,635,840 c | 782,458 c | **3.37×** | 49.2 / 177.0 | 157.3 / 566.3 |

- **4-Tile Mesh (`fw_4tile_v38_cmd.hex`) 검증 결과:** `1986 cyc`, **`3.94× L2 Inj Beats Saved`**, **`−98.6% MMIO`** (`276 → 4`), `FractalSync Barrier = 1` **PASS**.

---

## 6. v52/v53 시스템 확장 (실제 Upstream FlooGen / Hybrid Reduce / DRAMsim3 / CVA6 / Yosys)

1. **실제 `FlooNoC` (`FlooGen 0.9.0`) + TeraNoC 정책 연동:**
   - Stage 1: [gen_floogen_cfg.py](../scripts/gen_floogen_cfg.py) — Fallback 에미터 제거, **`en_barrier: true`**, **`en_wide_multicast: true`**, **`en_wide_reduction: {num_ops: 3, rd_pipeline_depth: 2, cut_offload_intf: true}`** 활성으로 실제 [floo_apex_noc.sv](../rtl/generated/floogen/floo_apex_noc.sv) 생성 (`offload_wide_req_o/rsp_i[15:0]` 노출).
   - **Unicast / Collective 물리 분리 생성 (`ASYMMETRIC_DUAL_PLANE` + `planes_per_pod_edge >= 2`):**
     - **Plane 0 (Unicast 전용):** [floo_apex_u_noc.sv](../rtl/generated/floogen/floo_apex_u_noc.sv) (93 KB) / `floo_apex_u_noc_pkg.sv` (7.3 KB, collective/reduction 미포함 경량화).
     - **Plane 1 (Collective 전용):** [floo_apex_c_noc.sv](../rtl/generated/floogen/floo_apex_c_noc.sv) (100 KB) / `floo_apex_c_noc_pkg.sv` (16 KB, Multicast + Barrier + Reduction Offload).
   - **TeraNoC 2-Plane 분산 로직:** [apex_noc_plane_router.sv](../rtl/mesh/apex_noc_plane_router.sv) (`0=Asymmetric Split`, `1=64B Addr-Interleave`, `2=Load-Balance RR`) — Verilator **PASS** / Yosys 0.33 **`375 cells`, `97 FFs`, `LTP = 13`**.
   - Stage 2: [apex_floo_axi4_chimney_wrap.sv](../rtl/mesh/apex_floo_axi4_chimney_wrap.sv) — Weight Unicast (`EnMulticast=0`) / Act·Collective Multicast (`EnMulticast=1`) 표준 AXI4 Chimney 브리지.
   - Stage 3: [tb_dramsim3_eval.cpp](../bench/mesh/tb_dramsim3_eval.cpp) (`make sim-dramsim3`) — 실제 upstream `third_party/DRAMsim3/libdramsim3.so` 링크 검증:
     - `HBM2_8Gb_x128 (1 ch)`: Weight Seq **`61.23 GB/s (95.7%)`**, KV Stride **`62.62 GB/s (97.8%)`**.
     - `LPDDR4_8Gb_x16_2400`: Weight Seq `9.14 GB/s (47.4%)`, KV Stride `9.43 GB/s (48.9%)`.
2. **Hybrid Reduction Offload 아키텍처 (NoC 전용 Adder vs Tile VPU/RVV):**
   - **단순 `INT32 / BF16 / FP32 Add` (`AllReduce`):** [apex_noc_red_offload_alu.sv](../rtl/mesh/apex_noc_red_offload_alu.sv) (**v54 3단 파이프라인 + BF16/FP32 공유 레인**, TCDM 왕복 0, VPU/RVV 데드락 위험 0) — Verilator [tb_noc_red_offload_alu.cpp](../bench/mesh/tb_noc_red_offload_alu.cpp) **PASS**, [apex_floo_red_offload_bank.sv](../rtl/mesh/apex_floo_red_offload_bank.sv)로 FlooGen `offload_wide_req_o/rsp_i[15:0]` 규격에 직결.
   - **복합 / 후처리 / 예외 Reduction:** Tile **VPU** (`+ Residual`, `RMSNorm`, `Online Softmax` 퓨전) 및 **RVV-CC** (Custom Op, FP32/INT64 누적, Top-K, MoE 라우팅).
3. **HeMAiA / SNAX / MAGIA 개선 및 Bypass #1 완료:**
   - **칩렛 D2D 추상화:** `system.pod_link_type: ON_DIE_FLOONOC | D2D_UCIE` (`configs/system_4pod_hbm_1024g.yaml`: `D2D_UCIE`, `12 cyc`, `256 GB/s`) — [tile_partition_pass.py](../compiler/passes/tile_partition_pass.py)에 `est_allreduce_cyc_per_op` / `est_total_interpod_cyc` 비용 모델 반영.
   - **MAGIA `WFE` 동기화:** [apex_runtime.h](../sw/sdk/apex_runtime.h) 내 `APEX_RT_EVT_BASE`를 실제 매핑 주소(`0x001030D0`, `evtu_cfg_req`)로 수정 후 **`-DAPEX_RT_USE_WFE=1` Dual-CV32E40X RTL 회귀 PASS** (`custom_mlp_3layer`: `243c → 151c`, **1.61×**, DecOpt `187c`, **1.30×**).
   - **Bypass #1 (`xDMA → GEMM B`) 수정 및 실측 PASS:**
     - [apex_mlir_opt.py](../compiler/apex_mlir_opt.py)에 `byp1_in_flight` 직렬화 추가 및 [tile_partition_pass.py](../compiler/passes/tile_partition_pass.py)와 함께 SSOT `act_stat_cyc * 3 // 2` (`24` input beats → `32` `512b` → `16` `1024b` wide beats = `ACT_STAT_CYC=16`) 계약 반영.
     - `custom_mlp_3layer.onnx`: **Byp#1=3, Byp#2=2**, `238c → 147c` (**1.62×**, `83.0%` GEMM, Overlp `48.4%`, Conflicts `27`).
     - `llama_gqa_block.onnx`: **Byp#1=7, Byp#2=3**, `453c → 422c` (**1.07×**, `84.1%` GEMM, Overlp `69.6%`, Conflicts `309 → 217`).
4. **System Top Host CPU (`CVA6`) & 경량 Hardware Pod Sequencer (HeMAiA + MAGIA 하이브리드):**
   - `CVA6`가 상위 정책/그래프/예외 처리 담당(HeMAiA), `magia_event_unit` + `fsync`가 타일 간 비동기 배리어/WFE 담당(MAGIA), [apex_system_pod_sequencer.sv](../rtl/ctrl/apex_system_pod_sequencer.sv)는 레이어 수/Pod 마스크/Collective 트리거만 반복하는 경량 **Command-List/Loop Dispatcher**로 유지 (`make sim-pod-seq`: `28 cyc` **PASS**).
   - [apex_system_top_gen.sv](../rtl/generated/apex_system_top_gen.sv)에서 `.cmd_valid_i(1'b0)` tie-off와 `coll_out_unused` 제거 및 실제 Host/Collective 포트 노출 (`third_party/cva6` 클론 완료).
   - [floo_apex_noc.sv](../rtl/generated/floogen/floo_apex_noc.sv)는 실제 upstream 표준 AXI NI(`floo_nw_chimney` × 20 + `floo_nw_router` × 16)로 생성됨.
5. **Yosys 0.33 면적 / 로직 뎁스(LTP) 실측:**
   - `apex_system_pod_sequencer`: **`533 cells`**, `100 FFs`, **`LTP = 18`** (1 GHz 여유 충족).
   - `apex_noc_plane_router`: **`375 cells`**, `97 FFs`, **`LTP = 13`** (1 GHz 여유 충족).
   - `apex_noc_red_offload_alu`: v53(`LTP=58`, `25,089 cells`) → v54(`LTP=33`, `27,582 cells`, `3,443 FFs`) → **v55(`LTP=32`, `26,808 cells`, `2,931 FFs`, `−512 FFs` 및 `LTP −44.8%`)**.
6. **Closed-Loop SoC 통합 검증 (`v58`) & 로컬 풀 칩 런북:**
   - [apex_soc_coll_subsystem.sv](../rtl/mesh/apex_soc_coll_subsystem.sv) (`tb_soc_coll_subsystem.cpp`): Host Kick → `apex_system_pod_sequencer` → `apex_noc_plane_router` → 3단 `apex_noc_red_offload_alu` → `D2D_UCIE(12c)` → `IRQ` closed-loop Verilator **PASS** (`4-Pod × 4-Layer`, **`76 cyc`**, `Coll=4` INT32 bit-exact, `P0-Unicast=72`, `P1-Coll=4`).
   - **로컬 워크스테이션 실행 (`bender` 필요):** [run_local_bender_soc.sh](../scripts/run_local_bender_soc.sh) — 전체 `FlooNoC` + `DRAMsim3` + `CVA6` SoC 의존성 체크아웃 및 Verilator 빌드 가이드.
