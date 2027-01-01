# APEX-LLM Hybrid Tile / Pod / System Architecture (v51)

> **Config-Driven SSOT (Single Source of Truth)** 기반 **LLM 추론 가속기** — `arch_spec.yaml` 하나로 **Tile → Pod (`2×2`) → Multi-Pod System (`1/2/4 Pod`) → 비대칭 듀얼 플레인 FlooNoC → 컴파일러 JSON/C 헤더 → GVSoC/Verilator 검증**을 일괄 재생성합니다.

---

## 1. 핵심 아키텍처 요약 (v51 Active Baseline)

| 항목 | 사양 (1-Tile) | 4-Tile Pod (`2×2`) | 4-Pod System (`2×2` Pods) |
| :--- | :--- | :--- | :--- |
| **GEMM Block-DPE** | `16 × (4, 32, 8)` Unified `8u×4u` | 4 Tiles | 16 Tiles |
| **Peak Throughput (@ 1 GHz)** | **`32.77 TOPS`** (W4A8) | **`131.07 TOPS`** | **`524.29 TOPS`** |
| **L1 TCDM (`8 × 512b` SB)** | **`1,024 KiB`** (`512 GB/s` agg) | **`4.0 MB`** | **`16.0 MB`** |
| **DRAM / Pod BW** | `64 GB/s` (xDMA in) | `256 GB/s` (LPDDR5X/LP6) | `1,024 GB/s` (HBM3E) |
| **Decompressor** | **Fixed-Fast 3:4 Gearbox** (`64 → 85.3 GB/s`) | Per-Tile | Per-Tile |
| **NoC Topology** | — | **Asymmetric Dual-Plane FlooNoC** | Hierarchical Multi-Pod |
| **Control Cores** | Dual `CV32E40X` (Main + RVV-CC) | 8 Cores + `fractal_sync_2x2` | 32 Cores |
| **Vector / SFU** | `Spatz` RVV 1.0 (`1024b`, No FP64) + 4-Bank LUT | Per-Tile | Per-Tile |

### 주요 마이크로아키텍처 특징
1. **Unified `8u × 4u` Sign-Magnitude Mantissa/INT DPE** (`rtl/gemm/`):
   - 단일 데이터패스로 `MXFP4/6/8`, `ZP_INT4/6/8`, `BF16`, `INT8×INT4` 교차 연산 지원.
   - 2단계 계층적 micro-exponent 정렬(`19b → 21b`), 3단계 밸런스드 max/adder 트리, Zero-Point factoring, operand isolation, `32 KiB` Dual-Port INT32/FP32 Psum SRAM.
   - Yosys (`1×32×1`): **`46.32 kGE`** (`31,443` cells, `995 DFFR`, 기존 직렬 `49.84 kGE` 대비 **−7.1%**), Techmap **`LTP = 174`**.
2. **Fixed-Length Fast 3:4 Decompressor + `1024b` Bypass #1** (`rtl/apex_mxfp11_decompressor.sv`):
   - 레거시 32-way Huffman(`306.4 kGE`, `LTP 103–128`) 제거 → `Dense 4b/6b/8b`, `4b 3b-Palette`, `6b→8b 0-cycle Up-Cast`, `8b/BF16 Block-Exp Index` + double-beat `1024b` packer (`64 GB/s in → 85.3 GB/s out`).
   - Yosys: **`52.50 kGE`** (**−82.9%** 면적 절감), **`LTP = 21`**.
3. **TCDM `8 × 512b` Superbank (Dual-SB `1,024b` 본딩)**:
   - Port 0 (`GEMM A`): **1,024b** (`2 SB`, R) / Port 1 (`GEMM B`): **1,024b** (`2 SB`, R) / Port 2 (`C-Drain`): **512b** (`1 SB`, W) / Port 3 (`VPU / RVV-CC`): **1,024b** (`2 SB`, R/W) / Port 4 (`xDMA`): **512b** (`1 SB`, R/W).
   - Fixed-Fast 출력 **`85.3 GB/s`**는 Port B / Bypass #1 (`128 GB/s`)의 **`66.6%`**만 점유하며, Ridge Point가 $B^*_{64G}=128 \rightarrow B^*_{85.3G}=96$으로 내려와 **Decode/Speculative (`B=1..95`) 구간에서 100% BW 이득 흡수**.
4. **비대칭 듀얼 플레인 NoC (Asymmetric Dual-Plane FlooNoC)**:
   - **Weight Plane**: Unicast-only (`EnMulticast=0`)로 면적/전력 최적화.
   - **Act/Collective Plane**: XY-Mask Hardware Multicast (`EnMulticast=1`)로 Broadcast/Collective 가속.

---

## 2. 시스템 계층 다이어그램

```mermaid
flowchart TB
    subgraph SYS["APEX Multi-Pod System (cfg: system_1pod / 2pod / 4pod)"]
        direction TB
        subgraph POD0["Pod 0 (2x2 Tiles, 131.07 TOPS, 4 MB L1, 256 GB/s)"]
            direction LR
            T0["Tile (0,0)\n32.77T / 1MB"]
            T1["Tile (1,0)\n32.77T / 1MB"]
            T2["Tile (0,1)\n32.77T / 1MB"]
            T3["Tile (1,1)\n32.77T / 1MB"]
            NOC_W["Weight Plane\nFlooNoC (EnMC=0)"]
            NOC_A["Act/Coll Plane\nFlooNoC (EnMC=1)"]
            FS["fractal_sync_2x2"]
            T0 --- NOC_W --- T1
            T2 --- NOC_W --- T3
            T0 --- NOC_A --- T1
            T2 --- NOC_A --- T3
            FS --- T0 & T1 & T2 & T3
        end
        HBM["LPDDR5X / HBM3E\n256 / 512 / 1024 GB/s"]
        HBM <==> NOC_W & NOC_A
    end
```

---

## 3. SSOT 재생성 환경 (Tile / Pod / System / NoC / Upstream IP)

단일 YAML 설정 파일에서 모든 계층(Tile, Pod, System, NoC, Upstream IP 매니페스트, SW/컴파일러 헤더)을 재생성합니다.

| 프리셋 | 구성 | 연산 / L1 / DRAM BW | NoC |
| :--- | :--- | :--- | :--- |
| [arch_spec.yaml](arch_spec.yaml) | Default 1 Pod (`2×2`) | `131.07T` / `4 MB` / `256 GB/s` | `2D_MESH_HIER` / Dual-Plane |
| [configs/system_1pod_lp6_256g.yaml](configs/system_1pod_lp6_256g.yaml) | 1 Pod (`1×1` Pods = 4 Tiles) | `131.07T` / `4 MB` / `256 GB/s` (LP6) | `WgtMC=0, ActMC=1` |
| [configs/system_2pod_hbm_512g.yaml](configs/system_2pod_hbm_512g.yaml) | 2 Pods (`1×2` Pods = 8 Tiles) | `262.14T` / `8 MB` / `512 GB/s` (HBM) | `WgtMC=0, ActMC=1` |
| [configs/system_4pod_hbm_1024g.yaml](configs/system_4pod_hbm_1024g.yaml) | 4 Pods (`2×2` Pods = 16 Tiles) | `524.29T` / `16 MB` / `1024 GB/s` (HBM) | `WgtMC=0, ActMC=1` |

```bash
# 1) 선택 프리셋으로 Tile + Pod + System + NoC RTL, 헤더, 매니페스트 일괄 재생성
make gen-system CFG=arch_spec.yaml
make gen-system CFG=configs/system_4pod_hbm_1024g.yaml

# 2) 전체 프리셋(Tile/Pod/System) + 11/11 Upstream IP 바인딩 검증
make verify-ssot
```

**자동 생성 산출물**:
- `rtl/generated/apex_hybrid_cfg_pkg.sv` / `sw/hal/apex_hybrid_cfg.h` / `build/apex_compiler_target.json`
- `rtl/generated/apex_noc_pod_gen.sv` (cfg-driven 비대칭 듀얼 플레인 `FlooNoC` 래퍼)
- `rtl/generated/apex_pod_top_gen.sv` (`POD_ROWS×POD_COLS` Tiles + NoC + `fractal_sync_2x2`)
- `rtl/generated/apex_system_top_gen.sv` (`SYS_POD_ROWS×SYS_POD_COLS` Pods + 전역 집계)
- `build/apex_upstream_manifest.json` / `build/apex_system_summary.json` / `build/apex_system_rtl.flist`

---

## 4. 검증 결과 요약 (RTL / Yosys / 1B–2B ONNX BF16)

### 4.1 1-Tile RTL Co-Sim (`16×(4,32,8)`, Dual-CV32E40X)
| 테스트 / 펌웨어 | 결과 | 핵심 지표 |
| :--- | :---: | :--- |
| `tb_fixed_fast_decompressor` | **5/5 PASS** | `52.50 kGE`, `LTP = 21`, `64 → 85.3 GB/s` |
| `make sim-gemm-dpe` | **6/6 PASS** | `8,192` MAC BIT-EXACT, `ZP_INT8×4` 16/16 BIT-EXACT, ClockGate `93.8%` |
| `sw-full-layer` | **PASS** | Prefill **`993 cyc (96.7% GEMM)`** / Decode **`797 cyc (96.1% GEMM)`** |
| `fw_v47_prod_pic_e2e.hex` | **PASS** | L0 `885` / L1 `890` / KV `92 cyc` |
| `fw_onnx_mlir_e2e.hex` | **PASS** | Naive `988` → Opt Prefill **`877 cyc (1.13×)`** / Decode **`652 cyc (1.52×)`** |
| `fw_mlir_llm_layer.hex` | **PASS** | Naive `828` → Opt **`812 cyc (93.3% GEMM)`** |
| `fw_4tile_v38_cmd.hex` (4-Tile Mesh) | **PASS** | `1986 cyc`, **`3.94× L2 Inj Beats Saved`**, **`−98.6% MMIO`**, `FractalSync=1` |
| `verify_upstream_bindings.py` | **11/11 OK** | `cv32e40x`, `spatz`, `fpnew`, `obi`, `axi`, `FlooNoC`, `SSOT NoC`, `event_unit`, `fractal_sync`, `snax` |

### 4.2 BF16 vs Mixed-Type Weight/KV 정확도 및 실 동작성능 (`make bench-1b2b-onnx`)
> 기본 실행은 로컬 체크포인트 미존재 시 **실제 차원(`d=2048, hq=32, hkv=8, ffn=8192`)의 heavy-tailed BF16 합성 가중치**로 평가하며, `--weights <path.safetensors|.npz>` 옵션으로 실제 HuggingFace 가중치를 바로 검증할 수 있습니다.
> **DRAM 입력 BW는 물리 한계 `64.0 GB/s/Tile`로 정확히 계산**하며, Fixed-Fast 3:4 내부 출력(`85.3 GB/s`)은 Port B(`128 GB/s`) 한계 내에서 별도 표기합니다.

| Profile (`Llama-3.2-1B`, `S=64`, `Ctx=2K`) | W-Comp | KV-Comp | xDMA Out | SQNR | CosSim | Decode `B=1` (`1T/4T`) | Spec `B=4` (`1T/4T`) | vs BF16 |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **BF16 Baseline (Uncompressed)** | 1.00× | 1.00× | `64.0G` | ∞ | `1.000000` | `31.8 / 114.4` | `101.7 / 366.2` | **1.00×** |
| `W=MXFP8 + KV BF16` | 1.94× | 1.00× | `85.3G` | **26.8 dB** | **0.998963** | `59.8 / 215.2` | `191.3 / 688.6` | 1.88× |
| `W=MXFP6 + KV Strict (ZP6/MXFP8)` | 2.56× | 2.21× | `85.3G` | **25.3 dB** | **0.998517** | `80.9 / 291.4` | `259.0 / 932.4` | 2.55× |
| **`W=Mixed(Attn/Dn=MXFP6,G/U=ZP4)+KV Tier2`** | **3.11×** | **4.92×** | `85.3G` | **18.0 dB** | **0.992060** | **`100.0 / 360.2`** | **`320.2 / 1152.5`** | **3.15×** |
| `W=Mixed(Attn=MXFP8,FFN=ZP4)+KV Tier2` | 3.24× | 4.92× | `85.3G` | 17.0 dB | 0.990114 | `104.1 / 374.9` | `333.3 / 1199.7` | 3.28× |
| `W=Mixed(Attn=MXFP6,Dn=ZP4,G/U=Pal3)+KV T2` | 3.96× | 4.92× | `85.3G` | 12.7 dB | 0.973996 | `126.6 / 455.8` | `405.2 / 1458.6` | 3.98× |
| `W=ZP_INT4(B64) + KV Tier1 (ZP4/MXFP4)` | 3.76× | 3.76× | `64.0G` | 14.4 dB | 0.981937 | `119.7 / 430.8` | `382.9 / 1378.5` | 3.76× |
| `W=MXFP4 Dense + KV Tier1 (ZP4/MXFP4)` | 3.76× | 3.76× | `64.0G` | 12.9 dB | 0.974194 | `119.7 / 430.8` | `382.9 / 1378.5` | 3.76× |
| `W=4b 3b-Palette + KV Tier1 (ZP4/MXFP4)` | 4.92× | 3.76× | `85.3G` | 8.6 dB | 0.935149 | `154.9 / 557.6` | `495.6 / 1784.3` | 4.87× |

### 4.3 GVSoC 1B–2B Full-Layer 사이클 예측 (`32.77 TOPS/Tile`, DRAM In `64 GB/s`, Mixed-Balanced+Tier2)
| Model | Prefill (`S=512`) 1L | GEMM% | Eff TOPS | BF16 (`B=1`) | MixBal (`B=1`) | Gain | Tok/s `B=1` (`1T/4T`) | Spec `B=4` (`1T/4T`) |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **TinyLlama-1.1B** | 1,821,169 cyc | 79.2% | 25.94 T | 1,409,088 c | **423,413 c** | **3.33×** | **107.4 / 386.5** | **343.5 / 1236.7** |
| **Llama-3.2-1B** | 2,355,387 cyc | 83.5% | 27.35 T | 1,966,144 c | **588,590 c** | **3.34×** | **106.2 / 382.3** | **339.8 / 1223.3** |
| **Qwen2.5-1.5B** | 1,643,614 cyc | 92.0% | 30.13 T | 1,495,104 c | **449,479 c** | **3.33×** | **79.5 / 286.0** | **254.3 / 915.3** |
| **Gemma-2-2B** | 2,696,379 cyc | 95.0% | 31.14 T | 2,635,840 c | **782,458 c** | **3.37×** | **49.2 / 177.0** | **157.3 / 566.3** |

---

### 4.4 v52 시스템 통합 검증 (실제 Upstream FlooGen / Bypass #1 / CVA6 포트 / DRAMsim3)
| 테스트 / 툴 | 결과 | 핵심 지표 |
| :--- | :---: | :--- |
| `apex_soc_coll_subsystem` | **PASS** | Closed-loop **Host Kick → Pod Seq → 2-Plane Router → 3-stage Reduction ALU → D2D(12c) → IRQ**: 4-Pod × 4-Layer **`76 cyc`** (`Coll=4` INT32 bit-exact, `P0-Unicast=72` 동시 스트리밍, `P1-Coll=4`) |
| `make verify-ssot` | **PASS** | `11/11` Upstream IP + **전체 프리셋(`1Pod/2Pod/4Pod`)** + **실제 FlooGen 0.9.0 CLI** (`floo_apex_u_noc.sv` **0 `%Error`** + `floo_apex_c_noc.sv` **`dram_ch` 분리로 `floo_id_translation` 포함 0 `%Error`**) |
| `apex_noc_plane_router` | **PASS** | Verilator: Asymmetric Split / 64B Addr-Interleave / Load-Bal RR **PASS** (`P0=4, P1=4, Coll=1`)<br>Yosys 0.33: **`375 cells`**, `97 FFs`, **`LTP = 13`** (1 GHz 여유) |
| `apex_noc_red_offload_alu` | **PASS** | Verilator v55: `INT32(16L)` + `BF16(32L)` + `FP32-shared(16L)` + 3-cyc 파이프라인 + backpressure PASS<br>Yosys 0.33: **`LTP 58 → 32` (−44.8%, 1 GHz 확보)** · **`26,808 cells`** · **`2,931 FFs` (−512 FFs, `2,560 unreset`)** · [apex_floo_red_offload_bank.sv](rtl/mesh/apex_floo_red_offload_bank.sv) |
| `make apex-cc-demo` | **PASS** | **Bypass #1 (`byp1_in_flight` + `act_stat_cyc * 3 // 2 = 24` beat)** + **MXFP E8M0 + AWQ + SmoothQuant(`α=0.5`)**:<br>• `custom_mlp_3layer`: **Byp#1=3, Byp#2=2**, `238c → 147c` (**1.62×**, `83.0%` GEMM, Overlp `48.4%`, Conflicts `27`)<br>• `llama_gqa_block`: **Byp#1=7, Byp#2=3**, `453c → 422c` (**1.07×**, `84.1%` GEMM, Conflicts `309→217`), **`2.17×` · `SQNR 38.46 dB` · `min Cos 0.999463`** |
| `apex_system_top_gen.sv` | **PASS** | `.cmd_valid_i(1'b0)` tie-off 및 `coll_out_unused` 제거, **실제 Host/CVA6 및 Collective 포트 노출** (`third_party/cva6` 클론 완료) |
| `make sim-pod-seq` | **PASS** | HeMAiA+MAGIA 위 경량 Loop Dispatcher (레이어 수/Pod 마스크/Collective 트리거만 반복): **`28 cyc`** · Yosys 0.33: **`533 cells`**, `100 FFs`, **`LTP=18`** |
| `floo_apex_u_noc + DRAMsim3` | **PASS** | **실제 `floo_apex_u_noc` + `libdramsim3.so` Verilator PASS** + **SSOT `gen_dramsim3_cfg.py` (`LP6 4ch/8ch`, `HBM3E 4ch`)**:<br>• `LP6 4ch / 8ch` (`LPDDR4` proxy): `32×64B` **`295 cyc`** (`DRAM_Done=32`)<br>• `HBM2` native: **`99 cyc`** (`20.69 GB/s`) / `HBM3E 4ch` proxy: **`236 cyc`** (`DRAM_Done=32`) |
| `make sim-dramsim3` | **PASS** | standalone `libdramsim3.so`: `HBM2` Weight Seq **`61.23 GB/s (95.7%)`**, KV Stride **`62.62 GB/s (97.8%)`** |
| `apex_rt_sync_wfe()` | **PASS** | `APEX_RT_EVT_BASE` 버그 수정 (`0x00104000 → 0x001030D0`), **`-DAPEX_RT_USE_WFE=1` Dual-CV32E40X RTL 회귀 PASS** (`custom_mlp_3layer`: `243c → 151c`, **1.61×**, DecOpt `187c`, **1.30×**) |
| `run_gvsoc_mh_layer.py` | **PASS** | **v57 계층형 NoC/D2D 정합성**: 4-Pod `524.3 TOPS`, `Pod-NoC U:2/C:1 (192 GB/s/edge)`, `Sys-NoC U:2/C:1 (192 GB/s/edge)`, `D2D_UCIE AR=120c/L` |

---

## 5. 문서 & 실행 명령

- **아키텍처 상세**: [docs/ARCHITECTURE_HYBRID_MAGIA_SNAX.md](docs/ARCHITECTURE_HYBRID_MAGIA_SNAX.md)
- **ONNX 컴파일러 & SW SDK**: [docs/COMPILER_SW_SDK_GUIDE.md](docs/COMPILER_SW_SDK_GUIDE.md)
- **GEMM DPE PPA**: [docs/GEMM_DPE_PPA_REPORT.md](docs/GEMM_DPE_PPA_REPORT.md)
- **로컬 워크스테이션 풀 SoC 통합 스크립트 (`bender` 필요)**: [scripts/run_local_bender_soc.sh](scripts/run_local_bender_soc.sh)

```bash
make verify-ssot                                    # 전체 Tile/Pod/System/NoC/FlooGen SSOT + 11/11 IP 검증
make gen-system CFG=configs/system_4pod_hbm_1024g.yaml # 계층형 Pod/Sys NoC (U:2/C:1) + FlooGen + SW/Compiler 일괄 생성
make gen-floogen CFG=configs/system_4pod_hbm_1024g.yaml # 실제 FlooGen 0.9.0 CLI -> floo_apex_{u,c,}_noc.sv
make gen-dramsim3 CFG=arch_spec.yaml DRAM_CH=8      # SSOT -> DRAMsim3 .ini 생성 (LP6 4ch/8ch, HBM3E 2ch/4ch)
make sim-pod-seq                                    # System Top Hardware Pod Sequencer 검증
make sim-dramsim3                                   # 실제 upstream DRAMsim3 (libdramsim3.so) 타이밍 평가
make apex-cc-demo                                   # 바이너리 .onnx 2종 컴파일(SmoothQuant+AWQ+Bypass #1) + RV32 FW + RTL 실행
make compile-onnx ONNX=my_model.onnx POLICY=balanced # 임의의 ONNX 모델 컴파일 & 실행
python3 gvsoc/run_gvsoc_mh_layer.py configs/system_4pod_hbm_1024g.yaml
./scripts/run_local_bender_soc.sh configs/system_4pod_hbm_1024g.yaml  # 로컬 PC: Bender + FlooNoC + DRAMsim3 + CVA6 통합
```

---

## 6. 1-Pod + LP6 4ch 상용 모델 실행 예제 및 Mixed-Type 양자화 비교 결과

### 6.1 실행 명령 (그대로 복사·실행 가능)
```bash
# 1) 1-Pod (4 Tiles, 131.07 TOPS) + LPDDR5X_LP6 4ch (256 GB/s) SSOT & DRAMsim3 생성
make gen-system CFG=configs/system_1pod_lp6_256g.yaml
make gen-dramsim3 CFG=configs/system_1pod_lp6_256g.yaml DRAM_CH=4

# 2) GVSoC 행동 모델 시뮬레이션 (1-Pod LP6 4ch + 1B~2B Full-Layer 스케일링)
python3 gvsoc/run_gvsoc_mh_layer.py configs/system_1pod_lp6_256g.yaml

# 3) 실제 FlooGen Unicast NoC (floo_apex_u_noc) + upstream libdramsim3.so (LP6 4ch proxy)
./build/obj_floo_u_dramsim3/Vfloo_apex_u_noc_tb_top build/dramsim3_ssot.ini

# 4) 양자화 정책별 ONNX 컴파일 + Dual-CV32E40X RTL Co-Sim
for pol in bf16 high_acc balanced max_bw; do
  ./scripts/apex-cc compile build/samples/llama_gqa_block.onnx \
    --target build/apex_compiler_target.json --policy "$pol" \
    --out "build/compiled_lp6_4ch/$pol" --build-fw --sim-rtl
done

# 5) 상용 규모(Llama-3.2-1B 실측 차원) BF16 vs Mixed-Type (W+KV 동시 양자화) 검증
python3 compiler/bench_1b2b_onnx_bf16_verify.py --model llama_3_2_1b --seq 512
```

### 6.2 1-Pod + LP6 4ch 시스템 시뮬레이션 실측 결과
| 검증 경로 | 대상 | 실측 결과 | 비고 |
| :--- | :--- | :--- | :--- |
| **`floo_apex_u_noc + libdramsim3.so`** | `32×64B (2KB)` | **`295 cyc` (`6.94 GB/s @1GHz`, `DRAM_Done=32`)** | `DRAMsim3`에 네이티브 LP6 없음 → `LPDDR4` 엔진 프록시 (`4ch×64b, tCK=0.25ns`) |
| **Dual-CV32E40X RTL Co-Sim** | `llama_gqa_block.onnx` | **Naive `453c` → Opt `422c` (`1.07×`)**, DecOpt `452c` | 4종 정책(`bf16`/`high_acc`/`balanced`/`max_bw`) 모두 **PASS** |
| **GVSoC 1B–2B Full-Layer (`S=512`)** | `Llama-3.2-1B` (1L) | Prefill **`2,348,098c`** (`83.7%`, `27.44T`) / Decode `522,958c` | `1T/4T`: **`119.5 / 430.2 tok/s`** (`FIXED_FAST out=85.3B/c`) |
| **GVSoC 1B–2B Full-Layer (`S=512`)** | `TinyLlama-1.1B` / `Qwen2.5-1.5B` / `Gemma-2-2B` | `1,815,095c` / `1,639,969c` / `2,684,079c` | `4T` Decode: **`436.6` / `323.3` / `197.5 tok/s`** |

### 6.3 Mixed-Type 양자화 개선 실측 (`llama_gqa_block.onnx`, 채널/블록 Outlier 혼합)
> `apex-cc`는 `MXFP4_CH_MIX`(상위 1% outlier 채널만 `MXFP8`), `MXFP4_CH_MIX5`(상위 5% → `MXFP8`), `MXFP4_6_HYB`(상위 20% 4b-MSE 블록만 무손실 `MXFP6_E2M3`)를 지원합니다. 현재 `apex-cc`의 KV 양자화는 `kv_policy` 메타 태그(`BF16`/`TIER1_STRICT`/`TIER2_PYRAMID`)를 생성하며, 실제 **W+KV 동시 수치 양자화 검증**은 `bench_1b2b_onnx_bf16_verify.py`에서 수행됩니다.

| 정책 (`apex-cc`) | KV 정책 태그 | W-Ratio | 평균 비트 | Packed Bytes | avg SQNR | min CosSim | 레이어 선택 요약 |
| :--- | :--- | ---: | ---: | ---: | ---: | ---: | :--- |
| `bf16` | `BF16` | `1.00×` | `16.00b` | `294,912 B` | `49.52 dB` | `0.999999` | 전 레이어 `BF16` |
| `high_acc` | `TIER1_STRICT` | `1.94×` | `8.25b` | `152,064 B` | `41.93 dB` | `0.999967` | 전 레이어 `MXFP8_E4M3` |
| **`balanced` (권장)** | **`TIER2_PYRAMID`** | **`2.88×`** | **`5.56b`** | **`102,400 B`** | **`26.88 dB`** | **`0.994385`** | Attn/Down `MXFP6_E2M3` (`cos 0.9995`), FFN Gate/Up **`MXFP4_6_HYB` (`3.41×`, `19.44–19.50 dB`)** |
| `max_bw` | `TIER2_PYRAMID` | `4.20×` | `3.81b` | `70,144 B` | `16.40 dB` | `0.979646` | Attn/Down `MXFP4_DENSE`, FFN Gate/Up `MXFP4_PAL3B` (`4.92×`) |

| 단일 텐서 코덱 비교 (`w_q_proj`) | 비트 | 압축률 | 코덱 손실 | xDMA Out | SQNR | CosSim |
| :--- | ---: | ---: | :---: | ---: | ---: | ---: |
| `MXFP4_DENSE` (기준 4b) | `4b` | `3.76×` | 무손실 | `64.0 GB/s` | `17.49 dB` | `0.991267` |
| **`MXFP4_CH_MIX` (Top-1% ch → MXFP8)** | `4.1b` | `3.68×` | 무손실 | `64.0 GB/s` | **`18.04 dB` (+0.55 dB)** | **`0.992240`** |
| **`MXFP4_CH_MIX5` (Top-5% ch → MXFP8)** | `4.4b` | `3.42×` | 무손실 | `64.0 GB/s` | **`18.27 dB` (+0.78 dB)** | **`0.992640`** |
| **`MXFP4_6_HYB` (Top-20% MSE blk → MXFP6)** | `4.65b` | `3.28×` | 무손실 | `68.3 GB/s` | **`19.97 dB` (+2.48 dB)** | **`0.995032`** |
| `MXFP6_E2M3` | `6b` | `2.56×` | 무손실 | `85.3 GB/s` | `29.86 dB` | `0.999485` |

### 6.4 `Llama-3.2-1B` (`S=512`, 실측 차원 합성 BF16) W+KV 동시 양자화 비교
| Profile | W-Comp | KV-Comp | SQNR | CosSim | RMSE | Decode `1T/4T` (`B=1`) | Spec `B=4` (`1T/4T`) | vs BF16 |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **BF16 Baseline** | `1.00×` | `1.00×` | `inf` | `1.000000` | `0.00000` | `31.8 / 114.4` | `101.7 / 366.2` | `1.00×` |
| `W=MXFP8 + KV BF16` | `1.94×` | `1.00×` | `27.9 dB` | `0.999185` | `0.03474` | `59.8 / 215.2` | `191.3 / 688.6` | `1.88×` |
| `W=MXFP6 + KV Strict` | `2.56×` | `2.21×` | `26.8 dB` | `0.998945` | `0.03952` | `80.9 / 291.4` | `259.0 / 932.4` | `2.55×` |
| **`W=Mixed(Attn/Dn=MXFP6,G/U=ZP4)+KV Tier2`** | **`3.11×`** | **`5.67×`** | **`18.4 dB`** | **`0.992909`** | `0.10286` | **`100.3 / 361.2`** | **`321.0 / 1155.8`** | **`3.16×`** |
| `W=Mixed(Attn=MXFP8,FFN=ZP4)+KV Tier2` | `3.24×` | `5.67×` | `17.2 dB` | `0.990553` | `0.11901` | `104.4 / 376.0` | `334.2 / 1203.2` | `3.29×` |
| `W=MXFP4 Dense + KV Tier1` | `3.76×` | `3.76×` | `14.3 dB` | `0.981247` | `0.16638` | `119.7 / 430.8` | `382.9 / 1378.5` | `3.76×` |

---

## 7. 초기 환경 셋업 → SSOT 생성 → GVSoC → 실제 SW + RTL 시뮬레이션 통합 가이드

### 7.1 초기 환경 셋업 (Bender / FlooGen / DRAMsim3 / GVSoC / RV32 GCC / Python)
```bash
# 전체 툴체인 + Python 패키지 + FlooGen + DRAMsim3 + Bender checkout(FlooNoC/CVA6) + GVSoC 빌드
bash scripts/setup_dev_env.sh --all
source env_apex.sh

# 설치 상태 점검만 수행할 때
bash scripts/setup_dev_env.sh --check
```

### 7.2 SSOT 생성 및 일괄 검증
```bash
# 1-Pod (4-Tile) + LPDDR5X_LP6 4ch (256 GB/s)
make gen-system CFG=configs/system_1pod_lp6_256g.yaml
make gen-floogen CFG=configs/system_1pod_lp6_256g.yaml
make gen-dramsim3 CFG=configs/system_1pod_lp6_256g.yaml DRAM_CH=4

# 4-Pod (16-Tile) + HBM3E 4ch (1024 GB/s)
make gen-system CFG=configs/system_4pod_hbm_1024g.yaml
make verify-ssot
```

### 7.3 실제 SW 컴파일 & System GVSoC 시뮬레이션
```bash
# ONNX 컴파일 (Weight Mixed-Type + KV 샘플 캘리브레이션 + RV32IMC FW 빌드)
./scripts/apex-cc compile build/samples/llama_gqa_block.onnx \
  --target build/apex_compiler_target.json \
  --policy balanced \
  --out build/compiled_lp6_4ch/balanced \
  --build-fw
# 실제 K/V 활성화 샘플(.npz: keys='K','V')이 있으면 아래 옵션 추가:
#   --kv-calib my_kv_samples.npz

# System GVSoC 시뮬레이션 (Perfetto trace -> build/gvsoc_mh_layer_trace.json)
python3 gvsoc/run_gvsoc_mh_layer.py configs/system_1pod_lp6_256g.yaml
python3 gvsoc/run_gvsoc_mh_layer.py configs/system_4pod_hbm_1024g.yaml
```

### 7.4 실제 SW + 실제 RTL 시뮬레이션 (단계별 통합 실행)
```bash
# A) 실제 RV32IMC 펌웨어 + Dual-CV32E40X 단일 타일 RTL Co-Sim
./scripts/apex-cc compile build/samples/llama_gqa_block.onnx \
  --target build/apex_compiler_target.json --policy balanced \
  --out build/compiled_lp6_4ch/balanced --build-fw --sim-rtl

# B) 폐루프 4-Pod × 4-Layer 서브시스템 RTL (Host Kick -> Pod Seq -> 2-Plane Router -> Reduction ALU -> IRQ)
./build/obj_soc_coll_subsys/Vapex_soc_coll_subsystem

# C) 실제 FlooGen Unicast NoC (floo_apex_u_noc) + upstream libdramsim3.so (SSOT LP6 4ch proxy)
./build/obj_floo_u_dramsim3/Vfloo_apex_u_noc_tb_top build/dramsim3_ssot.ini

# D) 로컬 워크스테이션 풀 SoC 통합 (CVA6 + 1/4-Pod + FlooNoC + DRAMsim3)
./scripts/run_local_bender_soc.sh configs/system_1pod_lp6_256g.yaml
```


