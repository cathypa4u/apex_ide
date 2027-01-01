# APEX-CC ONNX Compiler & SW SDK Guide (v51)

임의의 바이너리 `.onnx` 모델을 **단일 명령어**로 **Graph Fusion → 민감도 기반 Mixed-Precision / BW 최적화 → SSOT Tile/Pod/NoC 분할 → MLIR/APEX-CMD 스케줄링 → RV32IMC 펌웨어 빌드 → Verilator Dual-CV32E40X RTL 실행**까지 일괄 처리하는 통합 컴파일러·SDK 환경입니다.

> **설계 원칙:** BW 최적화(Mixed-Precision Weight/KV 압축)는 별도의 분리된 스크립트가 아니라, 컴파일러 파이프라인 내부의 **Pass 2 (`bw_opt_pass.py`)**로 통합되어 SSOT 하드웨어 계약(`build/apex_compiler_target.json`)과 직접 연동됩니다.

---

## 1. 5-Pass 컴파일 파이프라인

```mermaid
flowchart LR
    ONNX["임의의 .onnx\n(Binary Protobuf)"] --> P1["Pass 1: graph_ir.py\nNormalization & Fusion"]
    P1 --> P2["Pass 2: bw_opt_pass.py\nSensitivity Mixed-Prec\n& weights_packed.bin"]
    P2 --> P3["Pass 3: tile_partition_pass.py\nSSOT L1 Tiling / Pod / NoC\n& MLIR Emit"]
    P3 --> P4["Pass 4: apex_mlir_opt.py\nBypass & Barrier Elision\n-> model_cmd.h"]
    P4 --> P5["Pass 5: sw/sdk/apex_runtime.h\nRV32IMC FW Build\n& RTL Co-Sim"]
```

| 단계 | 파일 | 주요 역할 |
| :--- | :--- | :--- |
| **ONNX I/O** | `compiler/apex_onnx_pb.py` | Zero-dependency 순수 Python Protobuf `.onnx` 리더/라이터 (`FLOAT/FP16/BF16/INT8/32/64`) |
| **Pass 1** | `compiler/passes/graph_ir.py` | 연산 정규화, Shape 추론, FLOPs 집계, 패턴 퓨전(`MatMul+Add→Linear`, `Silu+Mul→SwiGLU`) |
| **Pass 2 (BW Opt)** | `compiler/passes/bw_opt_pass.py` | **MXFP Group E8M0** + **AWQ Top-1% Salience 보호** + **SmoothQuant(`α=0.5`)** 자동 적용, 실측 **SQNR(dB)/Cosine vs BF16** 기록, 64B 정렬 `weights_packed.bin` & `weights_manifest.json` 생성 |
| **Pass 3** | `compiler/passes/tile_partition_pass.py` | SSOT `build/apex_compiler_target.json` 기반 L1 Ping-Pong 타일링, Pod/NoC(`U:C/W:N`) + **D2D_UCIE 비용 모델** 반영, `model.mlir` 출력 |
| **Pass 4** | `compiler/apex_mlir_opt.py` | 4-Pass MLIR 스케줄러, `byp1_in_flight` 직렬화 및 **`act_stat_cyc * 3 // 2` (`24` beat)** Bypass #1/#2 승격, Barrier 제거 → `model_cmd.h` |
| **Pass 5 (SDK)** | `sw/sdk/apex_runtime.h` | `apex_rt_init()`, `apex_rt_run_ring()`, **`apex_rt_sync_wfe()`** (`0x001030D0` 매핑 수정, `-DAPEX_RT_USE_WFE=1` 검증 완료), `apex_rt_finish()` 기반 RV32IMC `firmware.hex` 빌드 |

---

## 2. CLI 사용법 (`scripts/apex-cc` / `Makefile`)

```bash
# 1) 임의의 ONNX 모델 구조 및 가중치 민감도 점검
./scripts/apex-cc inspect model.onnx

# 2) 임의의 ONNX 모델 전체 컴파일 + RV32IMC 펌웨어 빌드 + RTL 실행
make compile-onnx ONNX=path/to/model.onnx POLICY=balanced
# 지원 정책: bf16 | high_acc | balanced (기본) | max_bw | auto

# 3) 내장 샘플 2종 (MLP + Llama GQA Block) E2E 데모 실행
make apex-cc-demo
```

**생성 산출물 (`build/compiled/<model>/`):**
- `weights_packed.bin` / `weights_manifest.json` (64B 정렬 L2 오프셋 + SoA E8M0/ZP 헤더 + `awq_salience_top1pct` + `smoothquant_applied` + `sqnr_db` + `cosine_sim`)
- `model.mlir` / `model_cmd.h`
- `app_main.c` / `Makefile` / `firmware.elf` / `firmware.bin` / `firmware.hex`
- `compile_report.json`

---

## 3. 실측 검증 결과 (`make apex-cc-demo`, Dual-CV32E40X Verilator RTL)

| 모델 (`.onnx`) | Bypass #1/#2 | W-Ratio / SQNR (`balanced`) | Naive MLIR | Opt Prefill | Decode `M=4 + W2/W3` | Conflicts |
| :--- | :---: | :---: | ---: | ---: | ---: | ---: |
| `custom_mlp_3layer.onnx` | **3 / 2 ops** | `2.35×` (`85.3 GB/s`) | 238 cyc | **147 cyc (`1.62×`, 83.0% GEMM)** | **187 cyc (`1.27×`)** | `40 → 27` |
| `llama_gqa_block.onnx` | **7 / 3 ops** | **`2.17×` / `38.46 dB` (`cos≥0.999463`)** | 453 cyc | **422 cyc (`1.07×`, 84.1% GEMM)** | **452 cyc (`1.00×`, 87.6% GEMM)** | **`309 → 217`** |

- **`-DAPEX_RT_USE_WFE=1` 회귀 (`custom_mlp_3layer.onnx`):** **`243c → 151c` (1.61×)**, DecOpt **`187c` (1.30×)** (`WFE_RTL_EXIT=0`).

---

## 4. Joint Quantization + LUT 캘리브레이션 실측 (`llama_gqa_block.onnx`, `w_q_proj`)

| 포맷 | 비트 | 압축률 | 코덱 성격 | xDMA Out | SQNR (dB) | Cosine | SmoothQuant |
| :--- | ---: | ---: | :---: | ---: | ---: | ---: | :---: |
| `MXFP4_PAL3B` (`pal3_lut[8]`) | 3b | `4.92×` | **LOSSY** | `85.3 GB/s` | `13.91 dB` | `0.979479` | True |
| `ZP_INT4_B64` | 4b | `3.76×` | Lossless | `64.0 GB/s` | `16.23 dB` | `0.988403` | True |
| `MXFP4_DENSE` | 4b | `3.76×` | **Lossless** | `64.0 GB/s` | **`17.49 dB`** | **`0.991267`** | True |
| `MXFP8_EXPIDX` (`exp8_lut[4]`) | 6b | `2.56×` | **LOSSY** | `85.3 GB/s` | `23.92 dB` | `0.997981` | True |
| `MXFP6_E2M3` | 6b | `2.56×` | **Lossless** | **`85.3 GB/s`** | **`29.86 dB`** | **`0.999485`** | True |
| `ZP_INT6` | 6b | `2.56×` | **Lossless** | **`85.3 GB/s`** | **`29.86 dB`** | **`0.999485`** | True |
| `MXFP8_E4M3` | 8b | `1.94×` | **Lossless** | `64.0 GB/s` | **`42.06 dB`** | **`0.999969`** | True |
| `BF16_EXPIDX` (`exp16_lut[8]`) | 12b | `1.33×` | **LOSSY** | `85.3 GB/s` | `11.17 dB` | `0.962328` | False |
| `BF16` | 16b | `1.00×` | Lossless | `64.0 GB/s` | `49.56 dB` | `0.999999` | False |
