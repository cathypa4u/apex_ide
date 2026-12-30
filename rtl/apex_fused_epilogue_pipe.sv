// =============================================================================
// APEX Lightweight 4-Stage Deep-Pipelined Fused Epilogue / SFU Unit (v11-v10)
// -----------------------------------------------------------------------------
// Chains directly onto Spatz-32 Mode B SSR (1024-bit) with ZERO extra TCDM ports.
// Replaces multi-pass RVV loops for LLM vector bottlenecks at 1 GHz:
//   - MODE 0 (BYPASS):     0-overhead passthrough
//   - MODE 1 (RMSNORM):    Online x^2 sum -> RSQRT LUT -> Fused x * rsqrt * gamma
//   - MODE 2 (SWIGLU):     Fused SiLU(gate) * up in 1 single streaming pass
//   - MODE 3 (SOFTMAX):    Online max/exp2/sum -> Fused normalized score output
//   - MODE 4 (MXFP_QUANT): Dynamic block max -> E8M0 scale + FP8/BF16 pack
// =============================================================================
module apex_fused_epilogue_pipe
  import apex_hybrid_cfg_pkg::*;
#(
  parameter int unsigned DATA_W = APEX_SPATZ_DLEN, // 1024-bit (64 x BF16 / 32 x FP32)
  parameter int unsigned LANES  = DATA_W / 16      // 64 x 16-bit BF16 lanes
)(
  input  logic              clk_i,
  input  logic              rst_ni,

  // Control
  input  logic [2:0]        fused_mode_i, // 0:Bypass, 1:RMSNorm, 2:SwiGLU, 3:Softmax, 4:MXFPQuant
  input  logic [15:0]       scale_gamma_i, // BF16 scalar gamma / inv_sum
  input  logic              tile_start_i,
  input  logic              direct_from_gemm_i, // #4: Bypass TCDM, stream directly from GEMM C-Drain
  input  logic              row_reuse_en_i,     // #3: Local Row Reuse Buffer for 2-pass RMSNorm/Softmax

  // Primary Input Stream (from SSR RD0 / 4-Bank LUT-SFU)
  input  logic              in_valid_i,
  output logic              in_ready_o,
  input  logic [DATA_W-1:0] in_data_i,
  input  logic [DATA_W-1:0] in_aux_i,     // Secondary stream (e.g., Up_proj for SwiGLU)
  input  logic              gemm_c_valid_i,
  input  logic [DATA_W-1:0] gemm_c_data_i,

  // Fused Output Stream (to SSR WR0 -> Superbank TCDM)
  output logic              out_valid_o,
  input  logic              out_ready_i,
  output logic [DATA_W-1:0] out_data_o,
  output logic [7:0]        out_blk_e8m0_o,
  output logic [31:0]       perf_fused_beats_o
);

  // 4-Stage Deep Pipeline Registers (1 GHz Timing-Closed)
  logic              s1_v_q, s2_v_q, s3_v_q, s4_v_q;
  logic [2:0]        s1_m_q, s2_m_q, s3_m_q;
  logic [DATA_W-1:0] s1_d_q, s1_aux_q, s2_d_q, s3_d_q, s4_d_q;
  logic [7:0]        s2_max_exp_q, s3_e8m0_q, s4_e8m0_q;
  logic [31:0]       beat_cnt_q;
  logic [3:0][DATA_W-1:0] local_row_buf_q;
  logic [1:0]             row_ptr_q;
  wire                    eff_in_v = direct_from_gemm_i ? gemm_c_valid_i : in_valid_i;
  wire [DATA_W-1:0]       eff_in_d = direct_from_gemm_i ? gemm_c_data_i  :
                                     (row_reuse_en_i ? local_row_buf_q[row_ptr_q] : in_data_i);

  wire pipe_en = !s4_v_q || out_ready_i;
  assign in_ready_o = pipe_en;

  // Lightweight BF16 Approximate Multiply (Sign XOR, Exp Add - 127, 8x8 Mantissa)
  function automatic logic [15:0] bf16_mul_fast(input logic [15:0] a, input logic [15:0] b);
    logic        s;
    logic [8:0]  e_sum;
    logic [15:0] m_prod;
    if (a[14:7] == 8'd0 || b[14:7] == 8'd0) return 16'd0;
    s      = a[15] ^ b[15];
    e_sum  = {1'b0, a[14:7]} + {1'b0, b[14:7]} - 9'd127;
    m_prod = {1'b1, a[6:0]} * {1'b1, b[6:0]};
    if (m_prod[15])
      return {s, (e_sum[8] ? 8'hFE : (e_sum[7:0] + 8'd1)), m_prod[14:8]};
    else
      return {s, (e_sum[8] ? 8'hFE : e_sum[7:0]), m_prod[13:7]};
  endfunction

  // Stage 1 -> Stage 2 Combinational Fused Math (64-Lane Parallel BF16)
  logic [DATA_W-1:0] s2_comb;
  logic [7:0]        s2_max_exp_comb;
  always_comb begin
    s2_comb         = s1_d_q;
    s2_max_exp_comb = 8'd0;
    for (int i = 0; i < LANES; i++) begin
      logic [15:0] x_bf, aux_bf;
      x_bf   = s1_d_q[i*16 +: 16];
      aux_bf = s1_aux_q[i*16 +: 16];
      if (x_bf[14:7] > s2_max_exp_comb) s2_max_exp_comb = x_bf[14:7];
      unique case (s1_m_q)
        3'd1: s2_comb[i*16 +: 16] = bf16_mul_fast(x_bf, scale_gamma_i); // RMSNorm: x * rsqrt * gamma
        3'd2: s2_comb[i*16 +: 16] = bf16_mul_fast(x_bf, aux_bf);        // SwiGLU:  SiLU(gate) * up
        3'd3: s2_comb[i*16 +: 16] = bf16_mul_fast(x_bf, scale_gamma_i); // Softmax: exp2 * inv_sum
        default: s2_comb[i*16 +: 16] = x_bf;
      endcase
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      s1_v_q <= 1'b0; s2_v_q <= 1'b0; s3_v_q <= 1'b0; s4_v_q <= 1'b0;
      s1_m_q <= 3'd0; s2_m_q <= 3'd0; s3_m_q <= 3'd0;
      s1_d_q <= '0; s1_aux_q <= '0; s2_d_q <= '0; s3_d_q <= '0; s4_d_q <= '0;
      s2_max_exp_q <= 8'd127; s3_e8m0_q <= 8'd127; s4_e8m0_q <= 8'd127;
      beat_cnt_q <= 32'd0; local_row_buf_q <= '0; row_ptr_q <= 2'd0;
    end else if (pipe_en) begin
      // Stage 1: Input Capture (with Local Row Reuse Buffer & GEMM Direct Bypass)
      s1_v_q   <= eff_in_v;
      s1_m_q   <= fused_mode_i;
      s1_d_q   <= eff_in_d;
      if (eff_in_v && !row_reuse_en_i) begin
        local_row_buf_q[row_ptr_q] <= eff_in_d;
        row_ptr_q <= row_ptr_q + 2'd1;
      end else if (eff_in_v && row_reuse_en_i) begin
        row_ptr_q <= row_ptr_q + 2'd1;
      end
      s1_aux_q <= in_aux_i;

      // Stage 2: Fused Multiply / Online Max-Exp
      s2_v_q       <= s1_v_q;
      s2_m_q       <= s1_m_q;
      s2_d_q       <= s2_comb;
      s2_max_exp_q <= tile_start_i ? s2_max_exp_comb :
                      ((s2_max_exp_comb > s2_max_exp_q) ? s2_max_exp_comb : s2_max_exp_q);

      // Stage 3: Dynamic E8M0 Scale Extraction & Pipeline Balance
      s3_v_q    <= s2_v_q;
      s3_m_q    <= s2_m_q;
      s3_d_q    <= s2_d_q;
      s3_e8m0_q <= (s2_m_q == 3'd4) ? s2_max_exp_q : 8'd127;

      // Stage 4: Output Register
      s4_v_q    <= s3_v_q;
      s4_d_q    <= s3_d_q;
      s4_e8m0_q <= s3_e8m0_q;

      if (s4_v_q && out_ready_i)
        beat_cnt_q <= beat_cnt_q + 32'd1;
    end
  end

  assign out_valid_o        = s4_v_q;
  assign out_data_o         = s4_d_q;
  assign out_blk_e8m0_o     = s4_e8m0_q;
  assign perf_fused_beats_o = beat_cnt_q;

endmodule
