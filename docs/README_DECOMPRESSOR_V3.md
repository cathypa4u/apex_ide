> **[LEGACY / SUPERSEDED BY v51 FIXED-FAST DECOMPRESSOR]**
> 이 문서는 레거시 **32-way Huffman v3 디컴프레서**(`rtl/decompressor/`, `306.4 kGE`, `LTP = 103–128`)의 참고 문서입니다.
> 현재 활성 **v51 APEX** 타일은 **Fixed-Length Fast 3:4 Gearbox + `1024b` Bypass #1 packer**([apex_mxfp11_decompressor.sv](file:///home/antigravity/cathypa4u/apex_ide/rtl/apex_mxfp11_decompressor.sv), **`52.50 kGE`, -82.9% 면적, `LTP = 21`**, `64 GB/s in → 85.3 GB/s out`)를 사용합니다.
> 최신 구조는 [README.md](../README.md) 및 [ARCHITECTURE_HYBRID_MAGIA_SNAX.md](ARCHITECTURE_HYBRID_MAGIA_SNAX.md)를 참조하세요.

# Scalable Multi-Cluster LLM Weight Inline Decoder IP (v3 — Legacy Reference)

11개 주요 LLM 가중치 포맷(`MXFP4/6/8/E2M5`, `BLK_ZP_INT4/8`, `FP10`, `FP16`, `BF16`)을 **런타임(`fmt_sel[3:0]`)에 동적 전환**하며 무손실 복원하는 확장형 멀티클러스터 인라인 디코더 IP입니다.

v3에서는 **`AXI_DATA_W` 파라미터(`256` 또는 `512`)**로 AXI-Stream 입력 폭을 자유롭게 설정할 수 있으며, **512-bit 입력 구성 시 최악 조건(Dense FP16 / 16-bit Bypass BF16)에서도 100.0% Steady-State Throughput(클러스터당 32 elems/cycle = 512 Gbps @ 1 GHz)**을 달성하도록 마이크로아키텍처를 개선했습니다.

---

## 1. v3 핵심 아키텍처 개선 (512-bit 100% Throughput 달성 구조)

```text
  [Cluster c : Configurable AXI-Stream (`AXI_DATA_W` = 256b or 512b)]
    s_axis_tvalid / s_axis_tready / s_axis_tdata[AXI_DATA_W-1:0]
                             |
                             v
  +----------------------------------------------------------------+
  |      axi_dma_rr_fetcher (`AXI_DATA_W` = 256 or 512)            |
  |  1. 3x-Beat Shift Buffer (256b: 24w / 512b: 48w)               |
  |     - Purely registered `s_axis_tready = (word_cnt <= 2*W)`    |
  |     - 백투백 100% 비트 수신 보장 (AXI-Stream 스펙 준수)          |
  |  2. Rotating Round-Robin Crossbar (256b: 8w/c / 512b: 16w/c)   |
  |  3. Unblocked Lockstep `decode_en`                             |
  |     - `have_enough_words && (&lane_can_dec)`                   |
  |     - n_req > W 구간에서도 디코딩 스톨 제거 + 100% 버블 내성     |
  +----------------------------------------------------------------+
        | lane_valid[31:0], lane_words[1023:0], decode_en
        v
  +----------------------------------------------------------------+
  |           decoder_cluster_top (CLUSTER_WAYS=32)                |
  |  - Local 728-bit Canonical Config Regs (Fanout 격리)            |
  |  - 32 x switchable_weight_canon_core (96-bit BitBuf, <=64b 리필)|
  |  - 32 x elastic_fifo (4-deep, Yosys proc_dff 호환)              |
  |  - Direct 32-way Packer (1 Block/Cycle) + Post-ZP Parallel Add |
  +----------------------------------------------------------------+
                             |
                             v
    blk_out_valid, blk_out_fmt[3:0], blk_out_meta[7:0], blk_out_elems[511:0]
```

### 512-bit 100% Throughput을 위한 3가지 핵심 설계
1. **3×Beat 내부 버퍼 (`BUF_WORDS = 3 * WORDS_PER_BEAT`) + Registered `s_axis_tready`:**
   - 512-bit 구성 시 48-word(1,536-bit) 버퍼를 두고 `word_cnt <= 32`일 때 `s_axis_tready = 1`을 유지합니다.
   - `n_grant`가 15~16 사이에서 변동하더라도 버퍼 잔량이 16워드 아래로 떨어지지 않아 **AXI 입력 대역폭 100%(512 bits/cycle)**를 스톨 없이 흡수합니다.
2. **Unblocked `decode_en` (In-Phase 리필 스톨 제거):**
   - `n_req > WORDS_PER_BEAT`일 때도 `word_cnt >= WORDS_PER_BEAT`이고 전 레인에 디코딩할 비트가 충분(`&lane_can_dec`)하면 디코딩과 상위 `WORDS_PER_BEAT`개 레인 리필을 동시 수행합니다.
   - 16-bit Bypass(32개 레인이 동위상으로 매 사이클 16b 소비)에서도 33% 스톨 없이 **100.0% 연속 출력(32 elems/cycle)**을 유지합니다.
3. **96-bit 코어 비트 버퍼 (`bit_buf[95:0]`, 리필 임계치 `<= 64b`):**
   - Dense `FP16_E5M10` / `BF16_E8M7`처럼 최대 코드 길이가 21~26비트인 구간에서도 1사이클 RR 대기 후 비트 부족 스톨이 발생하지 않아 **11개 전 포맷에서 100.0% Steady-State Throughput**을 보장합니다.

---

## 2. 256-bit vs. 512-bit 구성 비교 (32-way 클러스터 기준)

| 항목 | `AXI_DATA_W = 256` | `AXI_DATA_W = 512` |
| :--- | :---: | :---: |
| **Beat당 32-bit 워드 수** | 8 words/beat (256 Gbps @ 1 GHz) | **16 words/beat (512 Gbps @ 1 GHz)** |
| **내부 Beat 버퍼 크기** | 24 words (768-bit) | 48 words (1,536-bit) |
| **권장 타깃 포맷** | MXFP4 / MXFP6 / MXFP8 / INT4 / INT8 | **전 포맷 (Dense FP16 / BF16 / 16b Bypass 100%)** |
| **128-블록 Steady-State 효율 (FP16 Dense)** | 49.4% (256b 입력 대역폭 포화) | **100.0% (32.00 elems/cycle)** |
| **128-블록 Steady-State 효율 (BF16 Bypass)** | 50.4% (256b 입력 대역폭 포화) | **100.0% (32.00 elems/cycle)** |
| **8×32w (256-way) @ 1 GHz 총 입력 BW** | 2,048 Gbps (256 GB/s) | **4,096 Gbps (512 GB/s)** |

---

## 3. 빠른 실행 매뉴얼 (WSL2 Ubuntu)

```bash
# 1. 512-bit AXI-Stream + 64-way (2x32) Dense FP16 Bit-Exact 시뮬레이션 (랜덤 버블 포함)
make sim_axi FMT=FP16_E5M10 MODE=dense CLUSTERS=2 WAYS=32 AXI_W=512 BLKS=64 BUBBLE=1

# 2. 512-bit AXI-Stream 최악 조건(16-bit Bypass BF16) 100.0% Throughput 검증
make sim_axi FMT=BF16_E8M7 CLUSTERS=2 WAYS=32 AXI_W=512 BLKS=64 BUBBLE=0 BYPASS=1

# 3. 256-bit AXI-Stream 구성으로 전환하여 시뮬레이션
make sim_axi FMT=MXFP4_E2M1 CLUSTERS=2 WAYS=32 AXI_W=256 BLKS=64 BUBBLE=1

# 4. 256b & 512b 멀티클러스터 일괄 회귀 검증 (MXFP4/MXFP8/FP16/BF16 + Bypass + Bubble)
make sim_axi_scale

# 5. 256b vs 512b Yosys 합성 면적 비교 (32w / 64w / 128w / 256w)
make synth
# (개별 실행: make synth_256 또는 make synth_512)
```

### 실제 LLM 레이어(`.safetensors` / `.npy`) 인코딩 및 RTL 패키지 생성
```bash
python3 python/axi_layer_encoder.py \
  --weights_file model.safetensors \
  --tensor_key model.layers.0.mlp.down_proj.weight \
  --fmt FP16_E5M10 \
  --num_clusters 4 \
  --cluster_ways 32 \
  --axi_width 512 \
  --blocks_per_cluster 64
```
* 실행 시 `rtl/generated_ip_pkg.sv`에 `AXI_DATA_W`, `NUM_CLUSTERS`, `CLUSTER_WAYS`, `DEFAULT_FMT_ID`가 자동 기록됩니다.
