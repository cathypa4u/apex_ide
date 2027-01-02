# APEX-LLM v51/v52 시스템 개발환경 인수인계서 (Session Handover)

> **작성 시점**: 2027-01-02 (`origin/main` HEAD 기준)  
> **대상 워크스페이스**: `/home/antigravity/cathypa4u/apex_ide` (branch: `main`)  
> **목적**: 다음 세션에서 현재 아키텍처, 개선 이력, 실측 기준선, 남아 있는 구조적 한계와 잔여 작업을 누락 없이 이어서 진행하기 위한 기술 인수인계서.

---

## 1. 현재 시스템 아키텍처 요약 (SSOT 기준)

기본 타겟 프리셋은 `configs/system_1pod_lp6_256g.yaml` (`apex_sys_1pod_lp6_256g`, v51.0.0)입니다.

| 계층 | 현재 구성 (Verified on `main`) | 비고 / 주요 파일 |
| :--- | :--- | :--- |
| **Compute (GEMM DPE)** | `16 × (4, 32, 8)` Unified MXFP4/6/8 + ZP_INT4/6/8 + BF16 (`32.77 TOPS/Tile @ 1 GHz`) | `ActStat=16cyc`, `Ports: A=1024b, B=1024b, C=512b`, `PsumSRAM=32KB` (`configs/system_1pod_lp6_256g.yaml`) |
| **Tile On-Chip Memory** | `1024 KB` TCDM (`64 banks × 64b`, `8 × 512b` Superbank, XOR-Swizzled) | `Dual-CV32E40X` + `16KB` 2-Bank Shared I-Cache + `RVV-CC 1024b` (`rtl/apex_hybrid_tile_top.sv`) |
| **xDMA & Bypass #1** | `512b` L2 입력 + `Fixed-Fast 3:4` 압축해제기 (`xOut = 51.2~85.3 GB/s`) + **`BYP1_FIFO_DEPTH = 128`** (`16 KiB` 2-Stream Ping-Pong) | `scripts/gen_tile_rtl.py`, `rtl/apex_xdma_reshuffler_shell.sv` |
| **Pod / System NoC** | `1-Pod (2×2 = 4 Tiles)`, **`Pod U:3 / C:1 × 512b`**, **`Sys U:3 / C:1 × 512b`** (`WgtMC=1, ActMC=1`) | `TeraNoC SYNC_XBAR` + Upstream `axi_xbar` (`NO_EXT_LOOPBACK`) + `FlooGen 0.9.0` (`floo_apex_u_noc.sv`, `floo_apex_c_noc.sv`) |
| **TeraNoC / RoB 확장** | `interpod_cdc_en=1` (`cdc_fifo_gray`), `remapper_en=1` (`STRIPE_1KB`), `N-to-M Bridge`, `UnifiedRoB (16 slots)` | `rtl/generated/apex_pod_top_gen.sv`, `rtl/generated/apex_system_top_gen.sv` |
| **DRAM Backend** | `LPDDR5X_LP6 4ch` (`153.6 GB/s` 실효 = `38.4 GB/s/ch`, `tCK=0.208ns`, `tCCD_S/L=16`, `MO=cmd32/tx128`) | `scripts/gen_dramsim3_cfg.py` -> `build/dramsim3_ssot.ini` |
| **Control & Sequencer** | `CVA6 / CV32E40X` Host Kick -> `apex_system_pod_sequencer` (6-state loop) + `FractalSync` + `apex_xdma_collective_unit` | `rtl/ctrl/apex_system_pod_sequencer.sv`, `rtl/mesh/apex_soc_coll_subsystem.sv` |

---

## 2. 최근 개선 작업 이력 (`main` 커밋 로그)

1. **`ccee251`**: Upstream `pulp-platform/axi` `axi_xbar` 재활용 및 Sparse Connectivity 모드(`NO_EXT_LOOPBACK`) 지원.
2. **`9870d4f`**: `LP6 4ch` 실효 대역폭 `153.6 GB/s` (`38.4 GB/s/Tile`)로 SSOT/GVSoC/DRAMsim3 정렬, 순수 NumPy BF16 `.safetensors` 로더 추가, 실제 `TinyLlama-1.1B` 가중치 기반 다중 레이어 정확도 검증.
3. **`e16bd5f`**: Native GVSoC (`third_party/gvsoc/`)에 `v42` APEX-CMD Ring (`0x3044`) 디코더 및 `apex_pod_soc` (4-Tile + `lp6_ch0..3`) 모델 추가, `ZP_INT6` 메타데이터 압축률 수정 (`2.46x / 6.500 bpw`).
4. **`c850cb2`**:
   - `compiler/passes/bw_opt_pass.py`: **Layer-Adaptive Mixed-Type 양자화**(`>=70%` 깊이 레이어 자동 SQNR 승격).
   - `compiler/bench_1b2b_onnx_bf16_verify.py`: `TIER2_PYRAMID_DENSE` (Eviction 없음, `3.20x`) vs `TIER2_SPARSE` (50% Cold Eviction, `4.92x`) 분리 및 `--multi-layer` 테이블 추가.
   - `compiler/apex_mlir_opt.py`: Bypass #1 경로의 불필요한 TCDM Superbank 제약 제거, `xdma_in_flight` 선인출 한도 `2 -> 4` 확장.
   - `compiler/analyze_mac_bottleneck.py`: Roofline Ridge Point(`853.4 FLOP/B`) 및 MAC 이용률 전수 분석기 추가.
5. **`d5958fd`**:
   - `configs/system_1pod_lp6_256g.yaml`: `U0/U1 (128 GB/s) < LP6 (153.6 GB/s)` NoC 입구 병목 해소를 위해 `u_planes: 2 -> 3` (`192 GB/s`), `wgt_plane_multicast: true` 반영 및 SSOT RTL 재생성(`Upstream 10/10 IPs PASS`).
   - `scripts/gen_tile_rtl.py` & `rtl/apex_hybrid_tile_top.sv`: `BYP1_FIFO_DEPTH`를 `64 -> 128` (`2× k_slices=4` Ping-Pong)로 확장.
   - `compiler/apex_mlir_opt.py`: `byp1_in_flight < 2` Ping-Pong 허용 및 `--macro-m` (`M=256` Weight-Stationary) 로워링 옵션 추가.
   - `compiler/bench_1b2b_onnx_bf16_verify.py`: 최후미(`>= 85%` 깊이) 레이어에 Weight(`MXFP6`) + KV(`TIER1_STRICT`) 동시 승격(`DEEP_STRICT`) 적용.

---

## 3. 현재 실측 기준선 및 재현 명령어

> **참고**: `third_party/`, `build/models/`, `build/gvsoc_w*` 등은 git에 커밋하지 않고 로컬 VM 디스크에만 유지합니다.

1. **SSOT 일괄 재생성**:
   ```bash
   make gen-system CFG=configs/system_1pod_lp6_256g.yaml
   ```
2. **ONNX 컴파일 + 1-Tile Dual-CV32E40X RTL 코시뮬레이션**:
   ```bash
   ./scripts/apex-cc compile build/samples/llama_gqa_block.onnx --target build/apex_compiler_target.json --policy balanced --build-fw --sim-rtl
   ```
   * **실측 결과**: `ONNX Naive = 453c` → `v42 Full-Opt Prefill = 412c (1.10x, Bubble 6.2%)` / `Decode M=4 = 422c (1.07x, Bubble 6.1%)` / `TCDM Superbank Conflicts = 242`.
3. **Native GVSoC (`apex_pod_soc` 4-Tile + LP6 4ch) 실측**:
   ```bash
   # (선택) Macro-Tile M=256 적용 컴파일:
   python3 compiler/apex_mlir_opt.py build/apex_compiler_target.json build/compiled/llama_gqa_block/model.mlir build/compiled/llama_gqa_block/model_cmd.h 256
   make -C build/compiled/llama_gqa_block
   source third_party/gvsoc/sourceme.sh && APEX_USE_CPP_MMIO=1 APEX_ELF=$PWD/build/compiled/llama_gqa_block/firmware.elf gvsoc --target-dir=gvsoc --target=apex_pod_soc --work-dir=build/gvsoc_w4 run
   ```
   * **실측 결과**:
     * `M=64` 기준선: `v42 Full-Opt Prefill = 293c`, **`MAC % = 36.9%`**, `Bubble = 4.4%` / `Decode M=4 = 178c`, `MAC % = 20.2%`.
     * `M=256` Macro-Tile: `ONNX Naive = 523c (MAC 75.7%)` → `v42 Full-Opt Prefill = 453c (+15.7%)`, **`MAC % = 87.4%`**, `Bubble = 3.3%`.
4. **Full-SoC FlooNoC + DRAMsim3 (`Vapex_soc_full_top`) 실측**:
   ```bash
   ./build/obj_soc_full/Vapex_soc_full_top build/dramsim3_ssot_1ch.ini 4 256
   ./build/obj_soc_full/Vapex_soc_full_top build/dramsim3_ssot_1ch.ini 4 1024
   ```
   * **실측 결과**: `4×256` (`1,810c`, `144.83 GB/s`, `Bubble 6.1%`), `4×1024` (`7,353c`, `142.61 GB/s`, `Bubble 22.0%`).
5. **실제 `TinyLlama-1.1B` 다중 레이어(`L0, L5, L11, L16, L21`) 정확도 실측**:
   ```bash
   python3 compiler/bench_1b2b_onnx_bf16_verify.py --model tinyllama_1_1b --weights build/models/tinyllama_1_1b.safetensors --dram-bw-gbs 153.6 --multi-layer 0,5,11,16,21
   ```
   * **실측 결과 (Layer-Adaptive SQNR)**: `L0=22.19 dB`, `L5=19.25 dB`, `L11=19.50 dB`, `L16=20.18 dB (DEEP_MXFP6)`, `L21=22.32 dB (DEEP_STRICT)`.
6. **MAC 이용률 & 루프라인 병목 분석**:
   ```bash
   python3 compiler/analyze_mac_bottleneck.py --model tinyllama_1_1b
   ```

---

## 4. 남아 있는 구조적 한계점 및 잔여 작업 (우선순위순)

### [P0] `C`-Plane 타일 입구 HoB 및 Atomic Multicast Lock-step Bubble 해소
* **현상/원인**:
  1. `rtl/generated/apex_pod_top_gen.sv`의 `gen_plane_arb`에서 `U`-Plane과 `C`-Plane이 타일의 **단일 `512b` 포트(`floo_wide_rx -> xDMA`)**로 합류하여, 한 타일의 `U`-Plane 정체가 전체 Pod의 `C`-Plane을 막는 **Cross-Plane HoB**가 발생합니다.
  2. `rtl/mesh/apex_pod_sync_xbar.sv`가 **Atomic Multicast**(`&target_ready`)이므로 가장 느린 1개 타일에 맞춰 전 타일이 멈추는 **Lock-step Bubble**이 생깁니다.
  3. `apex_pod_top_gen.sv`의 `.act_inj_mask_x_i/y_i`가 `2'b01`로 하드코딩되어 있습니다.
* **할 일**:
  * 타일 경계에 `C`-Plane 전용 `512b` 수신 포트(`floo_coll_rx_*`) + **`128-deep` 탄성 FIFO**를 분리 배치(TCDM Write-Through 또는 2nd Bypass 슬롯 직결).
  * `act_inj_mask_x_i/y_i`를 `apex_system_pod_sequencer` CSR에 연결해 TP=2/4/GQA 그룹별 동적 `XY-Mask` 제어 구현.

### [P1] `U`-Plane / `C`-Plane 비동기 GALS 클럭 분리 & `floo_apex_c_noc.sv` Full-SoC 통합
* **현상/원인**:
  1. Pod 입구에 `u_ext_wgt_cdc`와 `u_ext_act_cdc`(`cdc_fifo_gray`)가 이미 분리되어 있으나, 현재는 모두 단일 `clk_i`에 묶여 있고 SSOT에 `u_freq_mhz` / `c_freq_mhz` 키가 없습니다.
  2. `bench/soc_full/apex_soc_full_top.sv`에는 현재 `floo_apex_u_noc.sv`만 연결되어 있고, `floo_apex_c_noc.sv` 및 Reduction Offload ALU는 통합되지 않았습니다.
* **할 일**:
  * `configs/system_*.yaml` 및 `scripts/gen_system_rtl.py`에 `u_freq_mhz` / `c_freq_mhz` 분리 클럭 포트(`u_noc_clk_i`, `c_noc_clk_i`) 지원 추가.
  * `bench/soc_full/apex_soc_full_top.sv`에 `floo_apex_c_noc.sv` + `apex_floo_red_offload_bank.sv` 통합 후 `U3/C1` 동시 트래픽·Multicast·AllReduce 실측 검증.

### [P2] Inter-Pod Multicast Master & `xDMA` Broadcast ISA 확장
* **현상/원인**: 현재 `xDMA`(`rtl/apex_xdma_reshuffler_shell.sv`)는 `L2->L1` / `L1->L2`만 지원하며, Tile이 `C`-Plane Master로 Multicast를 송출하는 커맨드가 `apex_cmd_256_t`에 정의되어 있지 않습니다.
* **할 일**:
  * Hybrid Master 구조 구현: DRAM/L2 Shared Weight는 MC/System Feeder가 `C`-Plane으로 직접 주입, Pod 간 Activation/AllReduce 재배포는 Leader-Tile `xDMA`가 수행(`MCAST_TX_EN`, `MCAST_MASK` 플래그 추가).

### [P3] 1-Tile RTL Co-Sim `M=256` 루프 반영 & TCDM 충돌(`242`건) 추가 절감
* **현상/원인**: `Vapex_magia_tile_wrapper` RTL 코시뮬레이션에서는 `apex_gemm_dpe_tile_wrapper.sv`가 `k_slices` 기반 4-row 루프로 동작해 `M=256` 스케일링이 사이클에 반영되지 않으며, TCDM Superbank 충돌이 `242`건 남아 있습니다.
* **할 일**:
  * `app_main.c` / `apex_mlir_opt.py`에서 `M=256` Weight-Stationary 다중 `M=4/64` 패스 루프를 `apex_cmd_sequencer.sv` 반복 디스패치와 연동하고, `VPU/RVV` TCDM 뱅크 할당을 세분화해 충돌을 `< 50`건 수준으로 축소.

### [P4] Multi-Pod (`4-Pod + HBM3E`) Full-SoC 검증 & End-to-End 22-Layer ONNX 컴파일
* **할 일**:
  * `configs/system_4pod_hbm_1024g.yaml` 기반 `2×2 Pods (16 Tiles)` + `D2D_UCIe` 칩렛 레이턴시 모델링 실측 검증.
  * 단일 레이어 블록(`llama_gqa_block`)이 아닌 `TinyLlama-1.1B` 전체 22-Layer ONNX 그래프 End-to-End 컴파일 및 `apex_pod_soc` GVSoC 실행 파이프라인 완성.

---

## 5. 다음 세션 시작용 Kickoff 프롬프트 (복사하여 사용)

```text
docs/HANDOVER_NEXT_SESSION.md를 먼저 읽고 현재 APEX-LLM 시스템의 구조, 실측 기준선, 잔여 과제를 파악해줘.
파악이 끝나면 [P0] C-Plane 타일 입구 HoB/Lock-step Bubble 해소(U/C 수신 경로 분리 + 128-deep 탄성 FIFO + 동적 XY-Mask)와 [P1] U/C 클럭 분리 SSOT 지원 및 floo_apex_c_noc Full-SoC 통합부터 순서대로 진행하자.
```
