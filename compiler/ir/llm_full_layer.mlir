// =============================================================================
// APEX-LLM v41 MLIR Input IR: 1 Transformer Full Layer (Prefill M=64, D=128)
//   Dialect: `apex` (lowered from `linalg.matmul` / `linalg.generic` + `tosa`)
//   Target : `build/apex_compiler_target.json` (4-Way Split-Queue + Bypass)
// =============================================================================
module @llm_full_layer_prefill {
  func.func @transformer_layer(%x_in: tensor<64x128xbf16>) -> tensor<64x128xbf16> {
    // Stage 1: Input RMSNorm (VPU Mode-B)
    %norm_x = apex.vpu_epilogue {op = "rmsnorm", lut_op = 1 : i32, beats = 16 : i32} (%x_in)

    // Stage 2: Q, K, V Projections (xDMA MXFP4 Weight + GEMM Block-DPE)
    %wq = apex.xdma_load {l2_addr = 0x81000000 : i64, beats = 16 : i32, fmt = 0 : i32} ()
    %q  = apex.matmul {m = 64 : i32, n = 128 : i32, k_slices = 4 : i32} (%norm_x, %wq)

    %wk = apex.xdma_load {l2_addr = 0x81002000 : i64, beats = 16 : i32, fmt = 0 : i32} ()
    %k  = apex.matmul {m = 64 : i32, n = 128 : i32, k_slices = 4 : i32} (%norm_x, %wk)

    %wv = apex.xdma_load {l2_addr = 0x81004000 : i64, beats = 16 : i32, fmt = 0 : i32} ()
    %v  = apex.matmul {m = 64 : i32, n = 128 : i32, k_slices = 4 : i32} (%norm_x, %wv)

    // Stage 3: RoPE (RVV-CC Mode-A) + KV-Quant (VPU) + KV Writeback (xDMA)
    %q_rope  = apex.rvv_cc {fn_id = 0 : i32, beats = 16 : i32} (%q)
    %kv_q    = apex.vpu_epilogue {op = "kv_quant", lut_op = 0 : i32, beats = 8 : i32} (%k)
    %kv_wb   = apex.xdma_store {l2_addr = 0x82000000 : i64, beats = 8 : i32, fmt = 15 : i32} (%kv_q)

    // Stage 4: Attention Micro-Tiled (2x M=32 tiles: QK^T -> Softmax -> PV)
    %s0 = apex.matmul {m = 32 : i32, n = 64 : i32, k_slices = 4 : i32} (%q_rope, %k)
    %p0 = apex.vpu_epilogue {op = "softmax", lut_op = 0 : i32, beats = 4 : i32} (%s0)
    %s1 = apex.matmul {m = 32 : i32, n = 64 : i32, k_slices = 4 : i32} (%q_rope, %k)
    %p1 = apex.vpu_epilogue {op = "softmax", lut_op = 0 : i32, beats = 4 : i32} (%s1)

    %o0 = apex.matmul {m = 32 : i32, n = 128 : i32, k_slices = 2 : i32} (%p0, %v)
    %o1 = apex.matmul {m = 32 : i32, n = 128 : i32, k_slices = 2 : i32} (%p1, %v)

    // Stage 5: O-Projection + Post-Attn RMSNorm
    %wo = apex.xdma_load {l2_addr = 0x81006000 : i64, beats = 16 : i32, fmt = 0 : i32} ()
    %o_proj = apex.matmul {m = 64 : i32, n = 128 : i32, k_slices = 4 : i32} (%o0, %wo)
    %post_n = apex.vpu_epilogue {op = "rmsnorm", lut_op = 1 : i32, beats = 8 : i32} (%o_proj)

    // Stage 6: FFN Gate + Up (SwiGLU) + Down-Proj (2-way N-split)
    %w_gate = apex.xdma_load {l2_addr = 0x81008000 : i64, beats = 16 : i32, fmt = 0 : i32} ()
    %gate   = apex.matmul {m = 64 : i32, n = 128 : i32, k_slices = 4 : i32} (%post_n, %w_gate)
    %swig0  = apex.vpu_epilogue {op = "swiglu", lut_op = 2 : i32, beats = 8 : i32} (%gate)

    %w_up   = apex.xdma_load {l2_addr = 0x8100A000 : i64, beats = 16 : i32, fmt = 0 : i32} ()
    %up     = apex.matmul {m = 64 : i32, n = 128 : i32, k_slices = 4 : i32} (%post_n, %w_up)
    %swig1  = apex.vpu_epilogue {op = "swiglu", lut_op = 2 : i32, beats = 8 : i32} (%up)

    %w_dn0  = apex.xdma_load {l2_addr = 0x81010000 : i64, beats = 16 : i32, fmt = 0 : i32} ()
    %dn0    = apex.matmul {m = 64 : i32, n = 128 : i32, k_slices = 4 : i32} (%swig0, %w_dn0)

    %w_dn1  = apex.xdma_load {l2_addr = 0x81012000 : i64, beats = 16 : i32, fmt = 0 : i32} ()
    %dn1    = apex.matmul {m = 64 : i32, n = 128 : i32, k_slices = 4 : i32} (%swig1, %w_dn1)

    return %dn1 : tensor<64x128xbf16>
  }
}
