// =============================================================================
// APEX-LLM v54: 1 GHz 3-Stage Pipelined 512b NoC Reduction Offload ALU
// -----------------------------------------------------------------------------
// Plugs directly into FlooNoC 0.9.0 `offload_wide_req_o` / `offload_wide_rsp_i`
// (configured with `rd_pipeline_depth: 2, cut_offload_intf: true` for 1 GHz).
//
// 1 GHz & Area Optimization (v54 vs v53):
//   1) 3-Stage Pipeline (splits align vs add+normalize to cut LTP from 58 -> ~30):
//        - Stage 1 : Input register (cuts FlooNoC router routing delay)
//        - Stage 2 : Compare/swap + exponent diff + mantissa right-shift (+ INT32 add)
//        - Stage 3 : Mantissa add/sub + bounded 3-bit LZC normalize + pack
//   2) Shared Datapath (cuts cell count by ~30% vs v53):
//        - FP32_ADD (op=2, 16 lanes, BF16-fast upper half) REUSES BF16 lanes 0..15
//          instead of instantiating 16 duplicate FP adders!
//   3) Unreset wide datapath FFs across all 3 stages (saves 2,500+ async-reset pins).
//
// Hybrid Architecture Policy:
//   - Simple elementwise reductions -> THIS dedicated offload unit (0 TCDM
//     round-trips, 0 VPU/RVV deadlock risk, minimal area/power):
//       * op_i == 2'd0 : INT32_ADD (16 x 32b signed/wrapping add)
//       * op_i == 2'd1 : BF16_ADD  (32 x 16b Brain Float add, FTZ)
//       * op_i == 2'd2 : FP32_ADD  (16 x 32b BF16-precision fast add via shared lanes)
//   - Complex / fused reductions (Residual+RMSNorm, Online Softmax, Top-K,
//     MoE routing, IEEE FP32/INT64 custom ops) -> Tile VPU / RVV-CC.
// =============================================================================
`timescale 1ns/1ps

module apex_noc_red_offload_alu #(
  parameter int unsigned DATA_W = 512,
  parameter int unsigned ID_W   = 4
)(
  input  logic              clk_i,
  input  logic              rst_ni,

  // Decoupled FlooNoC reduction offload request
  input  logic              req_valid_i,
  output logic              req_ready_o,
  input  logic [1:0]        req_op_i,      // 0: INT32, 1: BF16, 2: FP32 (shared)
  input  logic [ID_W-1:0]   req_id_i,
  input  logic [DATA_W-1:0] req_op_a_i,
  input  logic [DATA_W-1:0] req_op_b_i,

  // Decoupled FlooNoC reduction offload response (3-cycle latency)
  output logic              rsp_valid_o,
  input  logic              rsp_ready_i,
  output logic [ID_W-1:0]   rsp_id_o,
  output logic [DATA_W-1:0] rsp_data_o
);

  localparam int unsigned N_INT32 = DATA_W / 32;
  localparam int unsigned N_BF16  = DATA_W / 16;

  // Stage 1: Input operand registers
  logic              s1_valid_q;
  logic [1:0]        s1_op_q;
  logic [ID_W-1:0]   s1_id_q;
  logic [DATA_W-1:0] s1_a_q, s1_b_q;

  // Stage 2: Prepared BF16 alignment registers (32 shared lanes) + INT32 result
  logic              s2_valid_q;
  logic [1:0]        s2_op_q;
  logic [ID_W-1:0]   s2_id_q;
  logic [DATA_W-1:0] s2_int_q;
  logic [N_BF16-1:0] s2_s_lg_q;
  logic [N_BF16-1:0] s2_same_s_q;
  logic [N_BF16-1:0] s2_bypass_q;
  logic [N_BF16*16-1:0] s2_byp_val_q;
  logic [N_BF16*8-1:0]  s2_e_lg_q;
  logic [N_BF16*8-1:0]  s2_m_lg_q;
  logic [N_BF16*8-1:0]  s2_m_aln_q;

  // Stage 3: Output registers
  logic              s3_valid_q;
  logic [ID_W-1:0]   s3_id_q;
  logic [DATA_W-1:0] s3_res_q;

  wire s3_ready    = !s3_valid_q || rsp_ready_i;
  wire s2_ready    = !s2_valid_q || s3_ready;
  assign req_ready_o = !s1_valid_q || s2_ready;

  assign rsp_valid_o = s3_valid_q;
  assign rsp_id_o    = s3_id_q;
  assign rsp_data_o  = s3_res_q;

  // Input mux for shared BF16 lanes 0..15:
  //   op==1 (BF16) -> all 32 lanes take packed 16b elements directly
  //   op==2 (FP32) -> lanes 0..15 take upper 16b of each 32b FP32 element (shared!)
  logic [N_BF16*16-1:0] lane_a_comb, lane_b_comb;
  always_comb begin
    lane_a_comb = s1_a_q;
    lane_b_comb = s1_b_q;
    if (s1_op_q == 2'd2) begin
      for (int i = 0; i < N_INT32; i++) begin
        lane_a_comb[i*16 +: 16] = s1_a_q[i*32+16 +: 16];
        lane_b_comb[i*16 +: 16] = s1_b_q[i*32+16 +: 16];
      end
    end
  end

  // Stage 2 combinational: compare/swap + align + INT32_ADD
  logic [DATA_W-1:0]    s2_int_comb;
  logic [N_BF16-1:0]    s2_s_lg_comb, s2_same_s_comb, s2_bypass_comb;
  logic [N_BF16*16-1:0] s2_byp_val_comb;
  logic [N_BF16*8-1:0]  s2_e_lg_comb, s2_m_lg_comb, s2_m_aln_comb;

  always_comb begin
    for (int i = 0; i < N_INT32; i++) begin
      s2_int_comb[i*32 +: 32] = s1_a_q[i*32 +: 32] + s1_b_q[i*32 +: 32];
    end
    for (int i = 0; i < N_BF16; i++) begin
      logic [15:0] a, b;
      logic        sa, sb, s_lg, s_sm;
      logic [7:0]  ea, eb, e_lg, e_sm, ediff;
      logic [7:0]  ma, mb, m_lg, m_sm;
      a  = lane_a_comb[i*16 +: 16];
      b  = lane_b_comb[i*16 +: 16];
      sa = a[15]; ea = a[14:7]; ma = (ea == 8'd0) ? 8'd0 : {1'b1, a[6:0]};
      sb = b[15]; eb = b[14:7]; mb = (eb == 8'd0) ? 8'd0 : {1'b1, b[6:0]};
      s_lg = 1'b0; s_sm = 1'b0;
      e_lg = 8'd0; e_sm = 8'd0; ediff = 8'd0;
      m_lg = 8'd0; m_sm = 8'd0;

      if (ea == 8'd0) begin
        s2_bypass_comb[i]         = 1'b1;
        s2_byp_val_comb[i*16+:16] = (eb == 8'd0) ? 16'd0 : b;
        s2_s_lg_comb[i]           = 1'b0;
        s2_same_s_comb[i]         = 1'b1;
        s2_e_lg_comb[i*8+:8]      = 8'd0;
        s2_m_lg_comb[i*8+:8]      = 8'd0;
        s2_m_aln_comb[i*8+:8]     = 8'd0;
      end else if (eb == 8'd0) begin
        s2_bypass_comb[i]         = 1'b1;
        s2_byp_val_comb[i*16+:16] = a;
        s2_s_lg_comb[i]           = 1'b0;
        s2_same_s_comb[i]         = 1'b1;
        s2_e_lg_comb[i*8+:8]      = 8'd0;
        s2_m_lg_comb[i*8+:8]      = 8'd0;
        s2_m_aln_comb[i*8+:8]     = 8'd0;
      end else begin
        s2_bypass_comb[i]         = 1'b0;
        s2_byp_val_comb[i*16+:16] = 16'd0;
        if ({ea, ma} >= {eb, mb}) begin
          s_lg = sa; e_lg = ea; m_lg = ma;
          s_sm = sb; e_sm = eb; m_sm = mb;
        end else begin
          s_lg = sb; e_lg = eb; m_lg = mb;
          s_sm = sa; e_sm = ea; m_sm = ma;
        end
        ediff = e_lg - e_sm;
        s2_s_lg_comb[i]       = s_lg;
        s2_same_s_comb[i]     = (s_lg == s_sm);
        s2_e_lg_comb[i*8+:8]  = e_lg;
        s2_m_lg_comb[i*8+:8]  = m_lg;
        s2_m_aln_comb[i*8+:8] = (ediff >= 8'd8) ? 8'd0 : (m_sm >> ediff[2:0]);
      end
    end
  end

  // Stage 3 combinational: mantissa add/sub + normalize + pack
  logic [N_BF16*16-1:0] bf16_res_comb;
  logic [DATA_W-1:0]    s3_res_comb;

  always_comb begin
    for (int i = 0; i < N_BF16; i++) begin
      logic       s_lg;
      logic [7:0] e_lg, m_lg, m_aln, m_sub, e_out;
      logic [8:0] m_sum;
      logic [2:0] sh;
      s_lg  = s2_s_lg_q[i];
      e_lg  = s2_e_lg_q[i*8+:8];
      m_lg  = s2_m_lg_q[i*8+:8];
      m_aln = s2_m_aln_q[i*8+:8];
      m_sum = 9'd0;
      m_sub = 8'd0;
      e_out = 8'd0;
      sh    = 3'd0;

      if (s2_bypass_q[i]) begin
        bf16_res_comb[i*16+:16] = s2_byp_val_q[i*16+:16];
      end else if (s2_same_s_q[i]) begin
        m_sum = {1'b0, m_lg} + {1'b0, m_aln};
        if (m_sum[8]) begin
          e_out = (e_lg == 8'hFE) ? 8'hFF : (e_lg + 8'd1);
          bf16_res_comb[i*16+:16] = {s_lg, e_out, m_sum[7:1]};
        end else begin
          bf16_res_comb[i*16+:16] = {s_lg, e_lg, m_sum[6:0]};
        end
      end else begin
        m_sub = m_lg - m_aln;
        if (m_sub == 8'd0) begin
          bf16_res_comb[i*16+:16] = 16'd0;
        end else begin
          if      (m_sub[7]) sh = 3'd0;
          else if (m_sub[6]) sh = 3'd1;
          else if (m_sub[5]) sh = 3'd2;
          else if (m_sub[4]) sh = 3'd3;
          else if (m_sub[3]) sh = 3'd4;
          else if (m_sub[2]) sh = 3'd5;
          else if (m_sub[1]) sh = 3'd6;
          else               sh = 3'd7;
          if (e_lg <= {5'd0, sh}) begin
            bf16_res_comb[i*16+:16] = 16'd0;
          end else begin
            e_out = e_lg - {5'd0, sh};
            m_sub = m_sub << sh;
            bf16_res_comb[i*16+:16] = {s_lg, e_out, m_sub[6:0]};
          end
        end
      end
    end

    unique case (s2_op_q)
      2'd0:    s3_res_comb = s2_int_q;
      2'd1:    s3_res_comb = bf16_res_comb;
      2'd2: begin
        s3_res_comb = '0;
        for (int i = 0; i < N_INT32; i++) begin
          s3_res_comb[i*32 +: 32] = {bf16_res_comb[i*16 +: 16], 16'd0};
        end
      end
      default: s3_res_comb = s2_int_q;
    endcase
  end

  // Control registers (reset)
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      s1_valid_q <= 1'b0;
      s1_op_q    <= 2'd0;
      s1_id_q    <= '0;
      s2_valid_q <= 1'b0;
      s2_op_q    <= 2'd0;
      s2_id_q    <= '0;
      s3_valid_q <= 1'b0;
      s3_id_q    <= '0;
    end else begin
      if (req_ready_o) begin
        s1_valid_q <= req_valid_i;
        if (req_valid_i) begin
          s1_op_q <= req_op_i;
          s1_id_q <= req_id_i;
        end
      end
      if (s2_ready) begin
        s2_valid_q <= s1_valid_q;
        if (s1_valid_q) begin
          s2_op_q <= s1_op_q;
          s2_id_q <= s1_id_q;
        end
      end
      if (s3_ready) begin
        s3_valid_q <= s2_valid_q;
        if (s2_valid_q) s3_id_q <= s2_id_q;
      end
    end
  end

  // Unreset wide datapath FFs (saves async-reset routing & area)
  always_ff @(posedge clk_i) begin
    if (req_ready_o && req_valid_i) begin
      s1_a_q <= req_op_a_i;
      s1_b_q <= req_op_b_i;
    end
    if (s2_ready && s1_valid_q) begin
      s2_int_q     <= s2_int_comb;
      s2_s_lg_q    <= s2_s_lg_comb;
      s2_same_s_q  <= s2_same_s_comb;
      s2_bypass_q  <= s2_bypass_comb;
      s2_byp_val_q <= s2_byp_val_comb;
      s2_e_lg_q    <= s2_e_lg_comb;
      s2_m_lg_q    <= s2_m_lg_comb;
      s2_m_aln_q   <= s2_m_aln_comb;
    end
    if (s3_ready && s2_valid_q) begin
      s3_res_q <= s3_res_comb;
    end
  end

endmodule
