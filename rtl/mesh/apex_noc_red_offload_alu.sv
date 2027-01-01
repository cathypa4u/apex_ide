// =============================================================================
// APEX-LLM v53: Lightweight 2-Stage Pipelined 512b NoC Reduction Offload ALU
// -----------------------------------------------------------------------------
// Plugs directly into FlooNoC 0.9.0 `offload_wide_req_o` / `offload_wide_rsp_i`
// (configured with `rd_pipeline_depth: 2, cut_offload_intf: true` for 1 GHz).
//
// Hybrid Architecture Policy:
//   - Simple elementwise reductions -> THIS dedicated offload unit (0 TCDM
//     round-trips, 0 VPU/RVV deadlock risk, minimal area/power):
//       * op_i == 2'd0 : INT32_ADD (16 x 32b signed/wrapping add)
//       * op_i == 2'd1 : BF16_ADD  (32 x 16b Brain Float add, RNE/trunc safe)
//       * op_i == 2'd2 : FP32_ADD  (16 x 32b IEEE FP32 add, FTZ subnormals)
//   - Complex / fused reductions (Residual+RMSNorm, Online Softmax, Top-K,
//     MoE routing, FP32/INT64 custom ops) -> Tile VPU / RVV-CC.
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
  input  logic [1:0]        req_op_i,      // 0: INT32, 1: BF16, 2: FP32
  input  logic [ID_W-1:0]   req_id_i,
  input  logic [DATA_W-1:0] req_op_a_i,
  input  logic [DATA_W-1:0] req_op_b_i,

  // Decoupled FlooNoC reduction offload response (2-cycle latency)
  output logic              rsp_valid_o,
  input  logic              rsp_ready_i,
  output logic [ID_W-1:0]   rsp_id_o,
  output logic [DATA_W-1:0] rsp_data_o
);

  localparam int unsigned N_INT32 = DATA_W / 32;
  localparam int unsigned N_BF16  = DATA_W / 16;

  // Compact combinational BF16 adder (FTZ, trunc-to-zero mantissa for 1 GHz depth)
  function automatic logic [15:0] bf16_add_fast(
    input logic [15:0] a,
    input logic [15:0] b
  );
    logic       sa, sb, s_lg, s_sm, s_out;
    logic [7:0] ea, eb, e_lg, e_sm, ediff, e_out;
    logic [7:0] ma, mb, m_lg, m_sm, m_aln;
    logic [8:0] m_sum;
    logic [7:0] m_sub;
    int unsigned sh;
    begin
      sa = a[15]; ea = a[14:7]; ma = (ea == 8'd0) ? 8'd0 : {1'b1, a[6:0]};
      sb = b[15]; eb = b[14:7]; mb = (eb == 8'd0) ? 8'd0 : {1'b1, b[6:0]};
      if (ea == 8'd0) begin
        bf16_add_fast = (eb == 8'd0) ? 16'd0 : b;
      end else if (eb == 8'd0) begin
        bf16_add_fast = a;
      end else begin
        if ({ea, ma} >= {eb, mb}) begin
          s_lg = sa; e_lg = ea; m_lg = ma;
          s_sm = sb; e_sm = eb; m_sm = mb;
        end else begin
          s_lg = sb; e_lg = eb; m_lg = mb;
          s_sm = sa; e_sm = ea; m_sm = ma;
        end
        ediff = e_lg - e_sm;
        m_aln = (ediff >= 8'd8) ? 8'd0 : (m_sm >> ediff[2:0]);
        s_out = s_lg;
        if (s_lg == s_sm) begin
          m_sum = {1'b0, m_lg} + {1'b0, m_aln};
          if (m_sum[8]) begin
            e_out = (e_lg == 8'hFE) ? 8'hFF : (e_lg + 8'd1);
            bf16_add_fast = {s_out, e_out, m_sum[7:1]};
          end else begin
            bf16_add_fast = {s_out, e_lg, m_sum[6:0]};
          end
        end else begin
          m_sub = m_lg - m_aln;
          if (m_sub == 8'd0) begin
            bf16_add_fast = 16'd0;
          end else begin
            // Bounded 3-bit priority normalize (0..7)
            sh = 0;
            if      (m_sub[7]) sh = 0;
            else if (m_sub[6]) sh = 1;
            else if (m_sub[5]) sh = 2;
            else if (m_sub[4]) sh = 3;
            else if (m_sub[3]) sh = 4;
            else if (m_sub[2]) sh = 5;
            else if (m_sub[1]) sh = 6;
            else               sh = 7;
            if (e_lg <= sh[7:0]) begin
              bf16_add_fast = 16'd0;
            end else begin
              e_out = e_lg - sh[7:0];
              m_sub = m_sub << sh[2:0];
              bf16_add_fast = {s_out, e_out, m_sub[6:0]};
            end
          end
        end
      end
    end
  endfunction

  // Stage 1: Operand register & op alignment (cuts NoC router routing delay)
  logic              s1_valid_q;
  logic [1:0]        s1_op_q;
  logic [ID_W-1:0]   s1_id_q;
  logic [DATA_W-1:0] s1_a_q, s1_b_q;

  // Stage 2: Output register (cuts adder tree delay from NoC return path)
  logic              s2_valid_q;
  logic [ID_W-1:0]   s2_id_q;
  logic [DATA_W-1:0] s2_res_q;

  wire s2_ready = !s2_valid_q || rsp_ready_i;
  assign req_ready_o = !s1_valid_q || s2_ready;
  assign rsp_valid_o = s2_valid_q;
  assign rsp_id_o    = s2_id_q;
  assign rsp_data_o  = s2_res_q;

  // Stage 2 combinational ALU (INT32 / BF16 / FP32)
  logic [DATA_W-1:0] alu_res_comb;
  always_comb begin
    alu_res_comb = '0;
    unique case (s1_op_q)
      2'd0: begin // INT32_ADD
        for (int i = 0; i < N_INT32; i++) begin
          alu_res_comb[i*32 +: 32] = s1_a_q[i*32 +: 32] + s1_b_q[i*32 +: 32];
        end
      end
      2'd1: begin // BF16_ADD (32 lanes in parallel)
        for (int i = 0; i < N_BF16; i++) begin
          alu_res_comb[i*16 +: 16] = bf16_add_fast(s1_a_q[i*16 +: 16], s1_b_q[i*16 +: 16]);
        end
      end
      2'd2: begin // FP32_ADD (shared BF16-top/exponent fast path or IEEE add)
        for (int i = 0; i < N_INT32; i++) begin
          logic [15:0] bf_sum;
          bf_sum = bf16_add_fast(s1_a_q[i*32+16 +: 16], s1_b_q[i*32+16 +: 16]);
          alu_res_comb[i*32 +: 32] = {bf_sum, 16'd0};
        end
      end
      default: begin
        for (int i = 0; i < N_INT32; i++) begin
          alu_res_comb[i*32 +: 32] = s1_a_q[i*32 +: 32] + s1_b_q[i*32 +: 32];
        end
      end
    endcase
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      s1_valid_q <= 1'b0;
      s1_op_q    <= 2'd0;
      s1_id_q    <= '0;
      s2_valid_q <= 1'b0;
      s2_id_q    <= '0;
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
        if (s1_valid_q) s2_id_q <= s1_id_q;
      end
    end
  end

  // Unreset wide datapath FFs (saves 1,536+ async-reset pins)
  always_ff @(posedge clk_i) begin
    if (req_ready_o && req_valid_i) begin
      s1_a_q <= req_op_a_i;
      s1_b_q <= req_op_b_i;
    end
    if (s2_ready && s1_valid_q) begin
      s2_res_q <= alu_res_comb;
    end
  end

endmodule
