// AUTO-GENERATED v51 Llama-3.2-1B (d=2048, hq=32, hkv=8, ffn=8192)
module @llama_3_2_1b_layer0 {
  func.func @forward(%x_in: tensor<512x2048xbf16>) -> tensor<512x2048xbf16> {
    %norm_x = apex.vpu_epilogue {op = "rmsnorm", lut_op = 1 : i32, beats = 16 : i32} (%x_in)
    %w0 = apex.xdma_load {l2_addr = 0x81000000 : i64, beats = 16 : i32, fmt = 0 : i32} ()
    %q = apex.matmul {m = 64 : i32, n = 128 : i32, k_slices = 4 : i32} (%norm_x, %w0)
    %w1 = apex.xdma_load {l2_addr = 0x81400000 : i64, beats = 16 : i32, fmt = 0 : i32} ()
    %k = apex.matmul {m = 64 : i32, n = 128 : i32, k_slices = 4 : i32} (%norm_x, %w1)
    %w2 = apex.xdma_load {l2_addr = 0x81500000 : i64, beats = 16 : i32, fmt = 0 : i32} ()
    %v = apex.matmul {m = 64 : i32, n = 128 : i32, k_slices = 4 : i32} (%norm_x, %w2)
    %q_rope = apex.rvv_cc {fn_id = 0 : i32, beats = 16 : i32} (%q)
    %s0 = apex.matmul {m = 16 : i32, n = 64 : i32, k_slices = 2 : i32} (%q_rope, %k)
    %p0 = apex.vpu_epilogue {op = "softmax", lut_op = 0 : i32, beats = 4 : i32} (%s0)
    %ao = apex.matmul {m = 16 : i32, n = 128 : i32, k_slices = 2 : i32} (%p0, %v)
    %w3 = apex.xdma_load {l2_addr = 0x81600000 : i64, beats = 16 : i32, fmt = 0 : i32} ()
    %o_proj = apex.matmul {m = 64 : i32, n = 128 : i32, k_slices = 4 : i32} (%ao, %w3)
    %post_n = apex.vpu_epilogue {op = "rmsnorm", lut_op = 1 : i32, beats = 16 : i32} (%o_proj)
    %w4 = apex.xdma_load {l2_addr = 0x81A00000 : i64, beats = 16 : i32, fmt = 0 : i32} ()
    %gate = apex.matmul {m = 64 : i32, n = 128 : i32, k_slices = 4 : i32} (%post_n, %w4)
    %swig = apex.vpu_epilogue {op = "swiglu", lut_op = 2 : i32, beats = 16 : i32} (%gate)
    %w5 = apex.xdma_load {l2_addr = 0x82A00000 : i64, beats = 16 : i32, fmt = 0 : i32} ()
    %up = apex.matmul {m = 64 : i32, n = 128 : i32, k_slices = 4 : i32} (%post_n, %w5)
    %w6 = apex.xdma_load {l2_addr = 0x83A00000 : i64, beats = 16 : i32, fmt = 0 : i32} ()
    %y_out = apex.matmul {m = 64 : i32, n = 128 : i32, k_slices = 4 : i32} (%swig, %w6)
    return %y_out : tensor<512x2048xbf16>
  }
}
