// =============================================================================
// APEX-MAGIA-SNAX Full-Load Transformer Benchmark Firmware (v18)
// -----------------------------------------------------------------------------
// Exercises ALL 4 concurrent engines in 1-Tile under FULL LOAD:
//   1. GEMM (4-Deep Shadow-FIFO, MXFP8/MXFP4/BF16, 4D Batch-Stride)
//   2. xDMA (4-Deep Shadow-FIFO, 11-Fmt Inline Decompressor -> Direct Port B)
//   3. RVV-CC Mode B (4-Deep SSR + Deep-Pipelined Fused Epilogue + 4-Bank LUT)
//   4. RVV-CC Mode A (Snitch FW RVV + 4-Bank LUT via Concurrent Doorbell IPC)
//
// Compares:
//   - Baseline (Serialized TCDM Round-Trip + Serialized Snitch RVV)
//   - Optimized (Dual-Bypass + 4-Deep FIFO + Concurrent Mode-A/Mode-B + WFE)
// =============================================================================
#include <stdint.h>
#include "../hal/apex_kernel_api.h"

static uint32_t run_prefill_full_load(uint8_t use_opt) {
    uint32_t t0 = apex_cycles();

    // Phase 1: Pre-RMSNorm (Mode B: BF16 -> Resident Bank 3 RSQRT, 16 beats)
    apex_spatz_cfg_t rms = APEX_SPATZ_CFG_INIT;
    rms.src_addr  = 0x0000U;
    rms.dst_addr  = 0x0400U;
    rms.beats     = 16U;
    rms.fused_op  = SPATZ_FUSED_RMSNORM;
    rms.fmt       = SPATZ_FMT_BF16;
    rms.row_reuse = use_opt;
    rms.lut_bank  = 3U;
    apex_spatz_submit(&rms);
    apex_tile_sync();

    // Phase 2: Q/K/V Projections (GEMM + xDMA) + Concurrent Snitch FW RoPE (Mode A RVV+LUT)
    // Full-load test: GEMM Port A/C + xDMA Port B + RVV-CC Mode-A RVV all hit TCDM!
    for (uint32_t p = 0; p < 3U; p++) {
        apex_xdma_cfg_t xdma = APEX_XDMA_CFG_INIT;
        xdma.dst_l1     = use_opt ? 0U : 0x0200U;
        xdma.beats      = 16U;
        xdma.macro_mode = use_opt ? MACRO_MODE_BYPASS : MACRO_MODE_2D_TRANSPOSE;

        apex_gemm_cfg_t gemm = APEX_GEMM_CFG_INIT;
        gemm.ptr_a        = 0x0400U;
        gemm.ptr_b        = use_opt ? APEX_PTR_BYPASS_XDMA_B : 0x0200U;
        gemm.ptr_c        = 0x0800U + p * 0x200U;
        gemm.m = 4U; gemm.n = 8U; gemm.k = 128U;
        gemm.loop_m = 2U; gemm.loop_n = 2U;
        gemm.out_fmt      = use_opt ? APEX_OUT_BF16 : APEX_OUT_FP32;
        gemm.reuse_b      = use_opt;
        gemm.reuse_factor = use_opt ? APEX_REUSE_2X : APEX_REUSE_1X;

        if (use_opt) {
            apex_gemm_submit(&gemm);
            apex_xdma_submit(&xdma);
            // Snitch FW (RVV-CC Mode A): RoPE on Q/K concurrently with GEMM+xDMA!
            // Offset 0x1000.. separates Superbanks from GEMM A(0x0400)/C(0x0800)
            if (p < 2U) {
                apex_rvv_cc_doorbell((uint16_t)(0x1000U + p * 0x400U), 16U, 0U);
            }
        } else {
            apex_xdma_submit(&xdma);
            apex_tile_sync();
            apex_gemm_submit(&gemm);
            apex_tile_sync();
            if (p < 2U) {
                apex_rvv_cc_doorbell((uint16_t)(0x1000U + p * 0x400U), 16U, 0U);
                apex_tile_sync();
            }
        }
    }
    apex_tile_sync();

    // Phase 3: 4-Head MHA (4D Batch-Stride + GEMM->Spatz Bypass vs Serialized)
    APEX_MBOX_REG32(0x00U) = (1U << 2) | 2U; // Resident Bank 2: EXP2
    if (use_opt) {
        apex_gemm_cfg_t mha = APEX_GEMM_CFG_INIT;
        mha.ptr_a      = 0x0800U;
        mha.ptr_b      = 0x0900U;
        mha.ptr_c      = APEX_PTR_BYPASS_SPATZ_C;
        mha.m = 4U; mha.n = 4U; mha.k = 64U;
        mha.fmt_a      = APEX_FMT_MXFP8;
        mha.fmt_b      = APEX_FMT_MXFP8;
        mha.out_fmt    = APEX_OUT_BF16;
        mha.loop_batch = 4U;
        mha.bstride_a  = 0x80U;
        mha.bstride_b  = 0x80U;
        mha.bstride_c  = 0x80U;
        apex_gemm_submit(&mha);
        // Concurrent Snitch FW (Mode A): Attention mask / residual prep during MHA
        apex_rvv_cc_doorbell(0x1800U, 16U, 2U);
        apex_tile_sync();
    } else {
        for (uint32_t h = 0; h < 4U; h++) {
            apex_gemm_cfg_t mha = APEX_GEMM_CFG_INIT;
            mha.ptr_a = 0x0800U + h * 0x80U;
            mha.ptr_b = 0x0900U + h * 0x80U;
            mha.ptr_c = 0x0B00U;
            mha.m = 4U; mha.n = 4U; mha.k = 64U;
            mha.fmt_a = APEX_FMT_MXFP8;
            mha.fmt_b = APEX_FMT_MXFP8;
            apex_gemm_submit(&mha);
            apex_tile_sync();

            apex_spatz_cfg_t sm = APEX_SPATZ_CFG_INIT;
            sm.src_addr = 0x0B00U; sm.dst_addr = 0x0C00U; sm.beats = 4U;
            sm.fused_op = SPATZ_FUSED_SOFTMAX; sm.fmt = SPATZ_FMT_FP16; sm.lut_bank = 2U;
            apex_spatz_submit(&sm);
            apex_tile_sync();
        }
        apex_rvv_cc_doorbell(0x1800U, 16U, 2U);
        apex_tile_sync();
    }

    // Phase 4: SwiGLU FFN (Dual-Bypass) + Concurrent Snitch FW Residual-Add (Mode A)
    APEX_MBOX_REG32(0x00U) = (1U << 2) | 0U; // Resident Bank 0: SiLU
    apex_xdma_cfg_t ffn_x = APEX_XDMA_CFG_INIT;
    ffn_x.dst_l1     = use_opt ? 0U : 0x0200U;
    ffn_x.beats      = 4U;
    ffn_x.macro_mode = use_opt ? MACRO_MODE_BYPASS : MACRO_MODE_2D_TRANSPOSE;

    apex_gemm_cfg_t ffn_g = APEX_GEMM_CFG_INIT;
    ffn_g.ptr_a        = 0x0C00U;
    ffn_g.ptr_b        = use_opt ? APEX_PTR_BYPASS_XDMA_B  : 0x0200U;
    ffn_g.ptr_c        = use_opt ? APEX_PTR_BYPASS_SPATZ_C : 0x0D00U;
    ffn_g.m = 4U; ffn_g.n = 8U; ffn_g.k = 128U;
    ffn_g.out_fmt      = use_opt ? APEX_OUT_BF16 : APEX_OUT_FP32;
    ffn_g.reuse_b      = use_opt;
    ffn_g.reuse_factor = use_opt ? APEX_REUSE_2X : APEX_REUSE_1X;

    if (use_opt) {
        apex_gemm_submit(&ffn_g);
        apex_xdma_submit(&ffn_x);
        apex_rvv_cc_doorbell(0x1C00U, 8U, 0U);
        apex_tile_sync();
    } else {
        apex_xdma_submit(&ffn_x);
        apex_tile_sync();
        apex_gemm_submit(&ffn_g);
        apex_tile_sync();

        apex_spatz_cfg_t silu = APEX_SPATZ_CFG_INIT;
        silu.src_addr = 0x0D00U; silu.dst_addr = 0x0E00U; silu.beats = 8U;
        silu.fused_op = SPATZ_FUSED_SWIGLU; silu.fmt = SPATZ_FMT_BF16; silu.lut_bank = 0U;
        apex_spatz_submit(&silu);
        apex_tile_sync();

        apex_rvv_cc_doorbell(0x1C00U, 8U, 0U);
        apex_tile_sync();
    }

    return apex_cycles() - t0;
}

static uint32_t run_decode_full_load(uint8_t use_opt) {
    uint32_t t0 = apex_cycles();

    // 4-Deep Fire-and-Forget Decode GEMV (M=1, K=128) + Concurrent Snitch FW KV-RoPE
    for (uint32_t p = 0; p < 4U; p++) {
        apex_xdma_cfg_t xdma = APEX_XDMA_CFG_INIT;
        xdma.dst_l1 = use_opt ? 0U : 0x0200U;
        xdma.beats  = 8U;

        apex_gemm_cfg_t gemm = APEX_GEMM_CFG_INIT;
        gemm.ptr_a        = 0x0400U;
        gemm.ptr_b        = use_opt ? APEX_PTR_BYPASS_XDMA_B : 0x0200U;
        gemm.ptr_c        = 0x0800U + p * 0x40U;
        gemm.m = 1U; gemm.n = 8U; gemm.k = 128U;
        gemm.fmt_a        = APEX_FMT_BF16;
        gemm.fmt_b        = APEX_FMT_MXFP4;
        gemm.out_fmt      = use_opt ? APEX_OUT_BF16 : APEX_OUT_FP32;
        gemm.reuse_a      = use_opt;
        gemm.reuse_factor = use_opt ? APEX_REUSE_8X : APEX_REUSE_1X;

        if (use_opt) {
            apex_gemm_submit(&gemm);
            apex_xdma_submit(&xdma);
        } else {
            apex_xdma_submit(&xdma);
            apex_tile_sync();
            apex_gemm_submit(&gemm);
            apex_tile_sync();
        }
    }
    // Snitch FW (Mode A): Decode KV-Cache RoPE & Vector Scale (16 beats)
    apex_rvv_cc_doorbell(0x1400U, 16U, 0U);
    apex_tile_sync();
    return apex_cycles() - t0;
}

int main(void) {
    apex_tile_init();

    uint32_t cyc_prefill_base = run_prefill_full_load(0U);
    uint32_t cyc_prefill_opt  = run_prefill_full_load(1U);
    uint32_t cyc_decode_base  = run_decode_full_load(0U);
    uint32_t cyc_decode_opt   = run_decode_full_load(1U);

    APEX_MBOX_REG32(0x10U) = cyc_prefill_base;
    APEX_MBOX_REG32(0x14U) = cyc_prefill_opt;
    APEX_MBOX_REG32(0x18U) = cyc_decode_base;
    APEX_MBOX_REG32(0x1CU) = cyc_decode_opt;

    uint32_t gemm_cyc = APEX_GEMM_REG32(0x30U);
    return (int)(gemm_cyc ? gemm_cyc : 1U);
}
