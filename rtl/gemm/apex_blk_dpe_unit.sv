// =============================================================================
// APEX-GEMM v31: 1 GHz 3-Stage Pipelined Block DPE + 2-Bank Ping-Pong Psum SRAM
//   Geometry: (IN_ROW x DP_LEN x OUT_COL), e.g., 4 x 32 x 8 = 1,024 MACs/cyc
//   - 3-Stage 1 GHz Pipeline:
//       S1: Signed ACT_BITS x WGT_BITS Mul + 4-Group Partial Tree
//       S2: 4-Way Final Adder + 1:1 MXFP32 Shared Exponent Scale Shift
//       S3: 2-Bank Ping-Pong Partial-Sum Accumulator SRAM RMW
//   - 2-Bank Ping-Pong Activation RF (Preload(K+1) || Compute(K))
//   - 2-Bank Ping-Pong Psum SRAM (Compute(Tile+1, Bank !B) || Drain(Tile, Bank B))
//   - Per-Block Clock-Gating (blk_en_i)
// =============================================================================
`timescale 1ns/1ps

module apex_blk_dpe_unit #(
  parameter int unsigned IN_ROW       = 4,
  parameter int unsigned DP_LEN       = 32,
  parameter int unsigned OUT_COL      = 8,
  parameter int unsigned ACT_BITS     = 8,
  parameter int unsigned WGT_BITS     = 4,
  parameter int unsigned ACT_STAT_CYC = 16,
  parameter int unsigned PORT_A_W     = IN_ROW  * DP_LEN * ACT_BITS,
  parameter int unsigned PORT_B_W     = OUT_COL * DP_LEN * WGT_BITS,
  parameter int unsigned PSUM_ADDR_W  = (ACT_STAT_CYC <= 1) ? 1 : $clog2(ACT_STAT_CYC),
  parameter int unsigned PSUM_WORDS   = IN_ROW * OUT_COL
)(
  input  logic                                   clk_i,
  input  logic                                   rst_ni,
  input  logic                                   blk_en_i,        // Per-block clock-gating enable

  // Ping-Pong Activation-Stationary RF Preload & Swap
  input  logic                                   preload_en_i,
  input  logic [PORT_A_W-1:0]                    preload_data_i,
  input  logic                                   bank_swap_i,

  // Systolic Weight & Compute Control (already time-aligned by array)
  input  logic                                   compute_en_i,
  input  logic [PORT_B_W-1:0]                    weight_data_i,
  input  logic [7:0]                             scale_exp_a_i,
  input  logic [7:0]                             scale_exp_b_i,
  input  logic                                   scale_shift_en_i,
  input  logic [3:0]                             pass_shift_i,    // v32 Bit-serial left shift (0/4/8/12)

  // 2-Bank Ping-Pong Partial-Sum Accumulator SRAM Control
  input  logic                                   psum_clear_i,
  input  logic                                   psum_wr_bank_i,  // v31: active accumulate bank (0/1)
  input  logic [PSUM_ADDR_W-1:0]                 psum_addr_i,

  // Independent Drain Read Port (reads opposite bank concurrently!)
  input  logic                                   drain_rd_en_i,
  input  logic                                   drain_rd_bank_i, // v31: background drain bank (0/1)
  input  logic [PSUM_ADDR_W-1:0]                 drain_rd_addr_i,
  output logic [PSUM_WORDS*32-1:0]               drain_rd_data_o,
  output logic                                   drain_rd_valid_o
);

  localparam int unsigned N_GRP    = (DP_LEN >= 4) ? 4 : 1;
  localparam int unsigned GRP_LEN  = DP_LEN / N_GRP;

  // ---------------------------------------------------------------------------
  // 1. 2-Bank Ping-Pong Activation-Stationary Register File
  // ---------------------------------------------------------------------------
  logic [PORT_A_W-1:0] rf_bank0_q;
  logic [PORT_A_W-1:0] rf_bank1_q;
  logic                active_bank_q;

  logic [PORT_A_W-1:0] active_act_vec;
  assign active_act_vec = active_bank_q ? rf_bank1_q : rf_bank0_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      rf_bank0_q    <= '0;
      rf_bank1_q    <= '0;
      active_bank_q <= 1'b0;
    end else begin
      if (blk_en_i && preload_en_i) begin
        if (!active_bank_q)
          rf_bank1_q <= preload_data_i;
        else
          rf_bank0_q <= preload_data_i;
      end
      if (blk_en_i && bank_swap_i) begin
        active_bank_q <= ~active_bank_q;
      end
    end
  end

  // ---------------------------------------------------------------------------
  // 2. Stage 1 (Comb -> Reg): Signed Mul + 4-Group Partial Sum Tree
  // ---------------------------------------------------------------------------
  logic signed [31:0] s1_psum_comb [0:IN_ROW-1][0:OUT_COL-1][0:N_GRP-1];
  logic signed [31:0] s1_psum_q    [0:IN_ROW-1][0:OUT_COL-1][0:N_GRP-1];
  logic               s1_valid_q;
  logic               s1_clear_q;
  logic               s1_bank_q;
  logic [PSUM_ADDR_W-1:0] s1_addr_q;
  logic [3:0]         s1_rshift_comb, s1_rshift_q, s1_pshift_q;
  logic               s1_scale_en_q;

  always_comb begin
    logic [8:0] exp_sum;
    exp_sum = {1'b0, scale_exp_a_i} + {1'b0, scale_exp_b_i};
    if (!scale_shift_en_i) begin
      s1_rshift_comb = 4'd0;
    end else if (exp_sum < 9'd254) begin
      s1_rshift_comb = (9'd254 - exp_sum > 9'd15) ? 4'd15 : (4'(9'd254 - exp_sum));
    end else begin
      s1_rshift_comb = 4'd0;
    end
  end

  genvar r, c, g;
  generate
    for (r = 0; r < IN_ROW; r++) begin : gen_row
      for (c = 0; c < OUT_COL; c++) begin : gen_col
        for (g = 0; g < N_GRP; g++) begin : gen_grp
          always_comb begin
            logic signed [31:0] g_acc;
            logic signed [ACT_BITS-1:0] a_elem;
            logic signed [WGT_BITS-1:0] b_elem;
            logic signed [ACT_BITS+WGT_BITS-1:0] prod;
            int k_idx;
            g_acc  = 32'sd0;
            a_elem = '0;
            b_elem = '0;
            prod   = '0;
            k_idx  = 0;
            for (int kk = 0; kk < GRP_LEN; kk++) begin
              k_idx  = g * GRP_LEN + kk;
              a_elem = $signed(active_act_vec[((r * DP_LEN + k_idx) * ACT_BITS) +: ACT_BITS]);
              b_elem = $signed(weight_data_i[((c * DP_LEN + k_idx) * WGT_BITS) +: WGT_BITS]);
              prod   = a_elem * b_elem;
              g_acc  = g_acc + {{(32-(ACT_BITS+WGT_BITS)){prod[ACT_BITS+WGT_BITS-1]}}, prod};
            end
            s1_psum_comb[r][c][g] = g_acc;
          end
        end
      end
    end
  endgenerate

  // ---------------------------------------------------------------------------
  // 3. Stage 2 (Comb -> Reg): 4-Way Final Sum + MXFP32 Shared Scale Shift
  // ---------------------------------------------------------------------------
  logic signed [31:0] s2_dot_comb [0:IN_ROW-1][0:OUT_COL-1];
  logic signed [31:0] s2_dot_q    [0:IN_ROW-1][0:OUT_COL-1];
  logic               s2_valid_q;
  logic               s2_clear_q;
  logic               s2_bank_q;
  logic [PSUM_ADDR_W-1:0] s2_addr_q;

  always_comb begin
    logic signed [31:0] tot;
    logic signed [31:0] shifted_tot;
    tot         = 32'sd0;
    shifted_tot = 32'sd0;
    for (int rr = 0; rr < IN_ROW; rr++) begin
      for (int cc = 0; cc < OUT_COL; cc++) begin
        tot = 32'sd0;
        for (int gg = 0; gg < N_GRP; gg++) begin
          tot = tot + s1_psum_q[rr][cc][gg];
        end
        shifted_tot = (s1_pshift_q != 4'd0) ? (tot <<< s1_pshift_q) : tot;
        s2_dot_comb[rr][cc] = s1_scale_en_q ? (shifted_tot >>> s1_rshift_q) : shifted_tot;
      end
    end
  end

  // ---------------------------------------------------------------------------
  // 4. Stage 3: 2-Bank Ping-Pong Partial-Sum Accumulator SRAM RMW
  // ---------------------------------------------------------------------------
  logic [PSUM_WORDS*32-1:0] psum_sram [0:1][0:ACT_STAT_CYC-1];
  logic [PSUM_WORDS*32-1:0] psum_next_line;

  always_comb begin
    logic [PSUM_WORDS*32-1:0] prev_line;
    int idx;
    logic signed [31:0] prev_val;
    logic signed [31:0] new_val;
    prev_line      = psum_sram[s2_bank_q][s2_addr_q];
    psum_next_line = '0;
    idx            = 0;
    prev_val       = 32'sd0;
    new_val        = 32'sd0;
    for (int rr = 0; rr < IN_ROW; rr++) begin
      for (int cc = 0; cc < OUT_COL; cc++) begin
        idx      = rr * OUT_COL + cc;
        prev_val = $signed(prev_line[idx*32 +: 32]);
        new_val  = s2_clear_q ? s2_dot_q[rr][cc] : (prev_val + s2_dot_q[rr][cc]);
        psum_next_line[idx*32 +: 32] = new_val;
      end
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      s1_valid_q    <= 1'b0;
      s1_clear_q    <= 1'b0;
      s1_bank_q     <= 1'b0;
      s1_addr_q     <= '0;
      s1_rshift_q   <= 4'd0;
      s1_pshift_q   <= 4'd0;
      s1_scale_en_q <= 1'b0;
      s2_valid_q    <= 1'b0;
      s2_clear_q    <= 1'b0;
      s2_bank_q     <= 1'b0;
      s2_addr_q     <= '0;
      for (int rr = 0; rr < IN_ROW; rr++) begin
        for (int cc = 0; cc < OUT_COL; cc++) begin
          s2_dot_q[rr][cc] <= 32'sd0;
          for (int gg = 0; gg < N_GRP; gg++) begin
            s1_psum_q[rr][cc][gg] <= 32'sd0;
          end
        end
      end
      for (int bk = 0; bk < 2; bk++) begin
        for (int e = 0; e < ACT_STAT_CYC; e++) begin
          psum_sram[bk][e] <= '0;
        end
      end
      drain_rd_data_o  <= '0;
      drain_rd_valid_o <= 1'b0;
    end else begin
      s1_valid_q <= blk_en_i && compute_en_i;
      if (blk_en_i && compute_en_i) begin
        s1_clear_q    <= psum_clear_i;
        s1_bank_q     <= psum_wr_bank_i;
        s1_addr_q     <= psum_addr_i;
        s1_rshift_q   <= s1_rshift_comb;
        s1_pshift_q   <= pass_shift_i;
        s1_scale_en_q <= scale_shift_en_i;
        for (int rr = 0; rr < IN_ROW; rr++)
          for (int cc = 0; cc < OUT_COL; cc++)
            for (int gg = 0; gg < N_GRP; gg++)
              s1_psum_q[rr][cc][gg] <= s1_psum_comb[rr][cc][gg];
      end

      s2_valid_q <= s1_valid_q;
      if (s1_valid_q) begin
        s2_clear_q <= s1_clear_q;
        s2_bank_q  <= s1_bank_q;
        s2_addr_q  <= s1_addr_q;
        for (int rr = 0; rr < IN_ROW; rr++)
          for (int cc = 0; cc < OUT_COL; cc++)
            s2_dot_q[rr][cc] <= s2_dot_comb[rr][cc];
      end

      if (s2_valid_q) begin
        psum_sram[s2_bank_q][s2_addr_q] <= psum_next_line;
      end

      drain_rd_valid_o <= drain_rd_en_i;
      if (drain_rd_en_i) begin
        drain_rd_data_o <= psum_sram[drain_rd_bank_i][drain_rd_addr_i];
      end
    end
  end

endmodule
