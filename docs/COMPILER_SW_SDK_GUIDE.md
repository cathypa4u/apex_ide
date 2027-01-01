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
| **Pass 2 (BW Opt)** | `compiler/passes/bw_opt_pass.py` | Outlier ratio + Kurtosis + Role 기반 Mixed-Precision 선택, SoA 스케일 헤더 + 64B 정렬 `weights_packed.bin` & `weights_manifest.json` 생성, Port B(`128 GB/s`) 한계 자동 검증 |
| **Pass 3** | `compiler/passes/tile_partition_pass.py` | SSOT `build/apex_compiler_target.json` 기반 L1 Ping-Pong 타일링, Pod/NoC 플레인 매핑, `model.mlir` 출력 |
| **Pass 4** | `compiler/apex_mlir_opt.py` | 4-Pass MLIR 스케줄러, Bypass #1/#2 승격, Barrier 제거 → `model_cmd.h` |
| **Pass 5 (SDK)** | `sw/sdk/apex_runtime.h` | `apex_rt_init()`, `apex_rt_run_ring()`, `apex_rt_finish()` 기반 RV32IMC `firmware.hex` 빌드 & RTL 시뮬레이션 |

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
- `weights_packed.bin` / `weights_manifest.json` (64B 정렬 L2 오프셋 + SoA E8M0/ZP 헤더 + HW format ID)
- `model.mlir` / `model_cmd.h`
- `app_main.c` / `Makefile` / `firmware.elf` / `firmware.bin` / `firmware.hex`
- `compile_report.json`

---

## 3. 실측 검증 결과 (`make apex-cc-demo`, Dual-CV32E40X Verilator RTL)

| 모델 (`.onnx`) | Fused Ops | W-Ratio (`balanced`) | xDMA Out | Naive MLIR | Opt Prefill | Decode `M=4 + W2/W3` |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: |
| `custom_mlp_3layer.onnx` | 8 (`Linear` fused) | `2.35×` | `85.3 GB/s` (66.6% Port B) | 358 cyc | **287 cyc (`1.25×`, 80.2% GEMM)** | **182 cyc (`1.97×`)** |
| `llama_gqa_block.onnx` | 12 (`SwiGLU` fused) | `2.17×` | `85.3 GB/s` (66.6% Port B) | 643 cyc | **627 cyc (`1.03×`, 89.3% GEMM)** | **452 cyc (`1.42×`)** |
