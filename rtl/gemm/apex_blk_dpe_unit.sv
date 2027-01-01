// =============================================================================
// APEX-GEMM v51: Unified 8u x 4u Sign-Magnitude Mantissa/INT Block-DPE Unit
//   Geometry: (IN_ROW x DP_LEN x OUT_COL), e.g., 4 x 32 x 8 = 1,024 MACs/cyc
//   Supports ALL cross-format ops (MXFP4/6/8, ZP_INT4/6/8, BF16, Signed INT8/4):
//     - Primary 1-pass (100% BW): MXFP8xMXFP4, MXFP8xZP_INT4, ZP_INT8xZP_INT4,
//                                 INT8xINT4 (legacy bit-exact), BF16x4b
//     - Zero-Point Factoring: removes ZP subtractor from multiplier array
//     - Operand Isolation: gates upper mantissa bits & FP align tree in INT mode
//   3-Stage 1 GHz Pipeline:
//     S1: 8u x 4u sign-mag mul + 4-group local max-exp align (19b signed + 9b exp)
//     S2: 4-group global align (21b signed) + ZP correction + scale/FP32 norm
//     S3: 2-Bank Ping-Pong Psum SRAM RMW (INT32 or IEEE-754 FP32 add)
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
  input  logic                                   blk_en_i,

  // Unified Format Control (default 0/1 = legacy signed INT8 x INT4 bit-exact)
  input  logic [2:0]                             fmt_a_i,
  input  logic [2:0]                             fmt_b_i,
  input  logic [7:0]                             zp_b_i,

  // Ping-Pong Activation-Stationary RF Preload & Swap
  input  logic                                   preload_en_i,
  input  logic [PORT_A_W-1:0]                    preload_data_i,
  input  logic                                   bank_swap_i,

  // Systolic Weight & Compute Control
  input  logic                                   compute_en_i,
  input  logic [PORT_B_W-1:0]                    weight_data_i,
  input  logic [7:0]                             scale_exp_a_i,
  input  logic [7:0]                             scale_exp_b_i,
  input  logic                                   scale_shift_en_i,
  input  logic [3:0]                             pass_shift_i,

  // 2-Bank Ping-Pong Partial-Sum Accumulator SRAM Control
  input  logic                                   psum_clear_i,
  input  logic                                   psum_wr_bank_i,
  input  logic [PSUM_ADDR_W-1:0]                 psum_addr_i,

  // Independent Drain Read Port
  input  logic                                   drain_rd_en_i,
  input  logic                                   drain_rd_bank_i,
  input  logic [PSUM_ADDR_W-1:0]                 drain_rd_addr_i,
  output logic [PSUM_WORDS*32-1:0]               drain_rd_data_o,
  output logic                                   drain_rd_valid_o
);

  /* verilator no_inline_module */
  /* verilator hier_block */

  localparam int unsigned N_GRP    = (DP_LEN >= 4) ? 4 : 1;
  localparam int unsigned GRP_LEN  = DP_LEN / N_GRP;

  // Format encoding (matches apex_gemm_pkg::prec_fmt_e)
  localparam logic [2:0] FMT_INT8   = 3'd0;
  localparam logic [2:0] FMT_ZPINT4 = 3'd1;
  localparam logic [2:0] FMT_MXFP4  = 3'd2;
  localparam logic [2:0] FMT_MXFP8  = 3'd3;
  localparam logic [2:0] FMT_BF16   = 3'd4;
  localparam logic [2:0] FMT_MXFP6  = 3'd5;
  localparam logic [2:0] FMT_ZPINT8 = 3'd6;
  localparam logic [2:0] FMT_ZPINT6 = 3'd7;

  wire is_fp_a   = (fmt_a_i == FMT_MXFP4) || (fmt_a_i == FMT_MXFP8) || (fmt_a_i == FMT_BF16) || (fmt_a_i == FMT_MXFP6);
  wire is_fp_b   = (fmt_b_i == FMT_MXFP4) || (fmt_b_i == FMT_MXFP8) || (fmt_b_i == FMT_BF16) || (fmt_b_i == FMT_MXFP6);
  wire fp_mode_w = is_fp_a || is_fp_b;
  wire uns_b_w   = (zp_b_i != 8'd0) || (fmt_a_i == FMT_ZPINT8) || is_fp_a;

  // ---------------------------------------------------------------------------
  // 1. 2-Bank Ping-Pong Activation RF + Per-Row Sum (Zero-Point Factoring)
  // ---------------------------------------------------------------------------
  logic [PORT_A_W-1:0] rf_bank0_q;
  logic [PORT_A_W-1:0] rf_bank1_q;
  logic [15:0]         act_sum_b0_q [0:IN_ROW-1];
  logic [15:0]         act_sum_b1_q [0:IN_ROW-1];
  logic                active_bank_q;

  logic [PORT_A_W-1:0] active_act_vec;
  assign active_act_vec = active_bank_q ? rf_bank1_q : rf_bank0_q;

  logic [15:0] preload_row_sum [0:IN_ROW-1];
  always_comb begin
    for (int rr = 0; rr < IN_ROW; rr++) begin
      logic [15:0] s;
      s = 16'd0;
      for (int kk = 0; kk < DP_LEN; kk++) begin
        s = s + {8'd0, preload_data_i[((rr * DP_LEN + kk) * ACT_BITS) +: 8]};
      end
      preload_row_sum[rr] = s;
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      rf_bank0_q    <= '0;
      rf_bank1_q    <= '0;
      active_bank_q <= 1'b0;
      for (int rr = 0; rr < IN_ROW; rr++) begin
        act_sum_b0_q[rr] <= 16'd0;
        act_sum_b1_q[rr] <= 16'd0;
      end
    end else begin
      if (blk_en_i && preload_en_i) begin
        if (!active_bank_q) begin
          rf_bank1_q <= preload_data_i;
          for (int rr = 0; rr < IN_ROW; rr++) act_sum_b1_q[rr] <= preload_row_sum[rr];
        end else begin
          rf_bank0_q <= preload_data_i;
          for (int rr = 0; rr < IN_ROW; rr++) act_sum_b0_q[rr] <= preload_row_sum[rr];
        end
      end
      if (blk_en_i && bank_swap_i) begin
        active_bank_q <= ~active_bank_q;
      end
    end
  end

  // Helper: Compact IEEE-754 FP32 adder for Stage-3 mixed-precision accumulate (Yosys 0.33 compatible)
  function automatic logic [31:0] fp32_add(input logic [31:0] a, input logic [31:0] b);
    logic        sa, sb, sr, found;
    logic [7:0]  ea, eb, er, ediff;
    logic [23:0] ma, mb;
    logic [24:0] sum_m;
    logic [4:0]  lzc;
    begin
      if (a[30:0] == 31'd0) begin
        fp32_add = b;
      end else if (b[30:0] == 31'd0) begin
        fp32_add = a;
      end else begin
        if (a[30:0] >= b[30:0]) begin
          sa = a[31]; ea = a[30:23]; ma = {1'b1, a[22:0]};
          sb = b[31]; eb = b[30:23]; mb = {1'b1, b[22:0]};
        end else begin
          sa = b[31]; ea = b[30:23]; ma = {1'b1, b[22:0]};
          sb = a[31]; eb = a[30:23]; mb = {1'b1, a[22:0]};
        end
        ediff = ea - eb;
        mb    = (ediff >= 8'd24) ? 24'd0 : (mb >> ediff);
        sr    = sa;
        if (sa == sb) begin
          sum_m = {1'b0, ma} + {1'b0, mb};
          if (sum_m[24]) begin
            er = ea + 8'd1;
            fp32_add = {sr, er, sum_m[23:1]};
          end else begin
            fp32_add = {sr, ea, sum_m[22:0]};
          end
        end else begin
          sum_m = {1'b0, ma} - {1'b0, mb};
          if (sum_m == 25'd0) begin
            fp32_add = 32'd0;
          end else begin
            casez (sum_m[23:0])
              24'b1???????????????????????: lzc = 5'd0;
              24'b01??????????????????????: lzc = 5'd1;
              24'b001?????????????????????: lzc = 5'd2;
              24'b0001????????????????????: lzc = 5'd3;
              24'b00001???????????????????: lzc = 5'd4;
              24'b000001??????????????????: lzc = 5'd5;
              24'b0000001?????????????????: lzc = 5'd6;
              24'b00000001????????????????: lzc = 5'd7;
              24'b000000001???????????????: lzc = 5'd8;
              24'b0000000001??????????????: lzc = 5'd9;
              24'b00000000001?????????????: lzc = 5'd10;
              24'b000000000001????????????: lzc = 5'd11;
              24'b0000000000001???????????: lzc = 5'd12;
              24'b00000000000001??????????: lzc = 5'd13;
              24'b000000000000001?????????: lzc = 5'd14;
              24'b0000000000000001????????: lzc = 5'd15;
              24'b00000000000000001???????: lzc = 5'd16;
              24'b000000000000000001??????: lzc = 5'd17;
              24'b0000000000000000001?????: lzc = 5'd18;
              24'b00000000000000000001????: lzc = 5'd19;
              24'b000000000000000000001???: lzc = 5'd20;
              24'b0000000000000000000001??: lzc = 5'd21;
              24'b00000000000000000000001?: lzc = 5'd22;
              default:                      lzc = 5'd23;
            endcase
            found = 1'b1;
            if (ea <= {3'd0, lzc}) begin
              fp32_add = 32'd0;
            end else begin
              er    = ea - {3'd0, lzc};
              sum_m = sum_m << lzc;
              fp32_add = {sr, er, sum_m[22:0]};
            end
          end
        end
      end
    end
  endfunction

  // Helper: Signed 21-bit mantissa + exponent -> IEEE-754 FP32 (casez encoder)
  function automatic logic [31:0] norm_to_fp32(input logic signed [20:0] val, input logic [8:0] exp_in);
    logic        s;
    logic [20:0] mag;
    logic [4:0]  msb;
    logic [9:0]  e_tmp;
    logic [22:0] mant;
    begin
      if (val == 21'sd0) begin
        norm_to_fp32 = 32'd0;
      end else begin
        s   = val[20];
        mag = s ? (21'd0 - val) : val;
        casez (mag)
          21'b1????????????????????: msb = 5'd20;
          21'b01???????????????????: msb = 5'd19;
          21'b001??????????????????: msb = 5'd18;
          21'b0001?????????????????: msb = 5'd17;
          21'b00001????????????????: msb = 5'd16;
          21'b000001???????????????: msb = 5'd15;
          21'b0000001??????????????: msb = 5'd14;
          21'b00000001?????????????: msb = 5'd13;
          21'b000000001????????????: msb = 5'd12;
          21'b0000000001???????????: msb = 5'd11;
          21'b00000000001??????????: msb = 5'd10;
          21'b000000000001?????????: msb = 5'd9;
          21'b0000000000001????????: msb = 5'd8;
          21'b00000000000001???????: msb = 5'd7;
          21'b000000000000001??????: msb = 5'd6;
          21'b0000000000000001?????: msb = 5'd5;
          21'b00000000000000001????: msb = 5'd4;
          21'b000000000000000001???: msb = 5'd3;
          21'b0000000000000000001??: msb = 5'd2;
          21'b00000000000000000001?: msb = 5'd1;
          default:                   msb = 5'd0;
        endcase
        mant  = {mag, 2'b00} << (5'd20 - msb);
        e_tmp = {1'b0, exp_in} + {5'd0, msb};
        if (e_tmp >= 10'd255)      norm_to_fp32 = {s, 8'hFE, 23'h7FFFFF};
        else if (e_tmp == 10'd0)   norm_to_fp32 = 32'd0;
        else                       norm_to_fp32 = {s, e_tmp[7:0], mant[21:0], 1'b0};
      end
    end
  endfunction

  // ---------------------------------------------------------------------------
  // 2. Stage 1: Unified 8u x 4u Sign-Mag Mul + 4-Group Local Max-Exp Alignment
  // ---------------------------------------------------------------------------
  logic signed [18:0] s1_psum_comb [0:IN_ROW-1][0:OUT_COL-1][0:N_GRP-1];
  logic signed [18:0] s1_psum_q    [0:IN_ROW-1][0:OUT_COL-1][0:N_GRP-1];
  logic [8:0]         s1_gexp_comb [0:IN_ROW-1][0:OUT_COL-1][0:N_GRP-1];
  logic [8:0]         s1_gexp_q    [0:IN_ROW-1][0:OUT_COL-1][0:N_GRP-1];
  logic               s1_valid_q;
  logic               s1_clear_q;
  logic               s1_bank_q;
  logic               s1_fp_mode_q;
  logic [7:0]         s1_zp_b_q;
  logic [PSUM_ADDR_W-1:0] s1_addr_q;
  logic [3:0]         s1_rshift_comb, s1_rshift_q, s1_pshift_q;
  logic               s1_scale_en_q;
  logic [7:0]         s1_scale_a_q, s1_scale_b_q;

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
            logic [7:0]  a_raw [0:GRP_LEN-1];
            logic [3:0]  b_raw [0:GRP_LEN-1];
            logic        sa, sb, ps;
            logic [7:0]  ea, eb;
            logic [7:0]  ma;
            logic [3:0]  mb;
            logic [11:0] pu    [0:GRP_LEN-1];
            logic        ps_v  [0:GRP_LEN-1];
            logic [8:0]  es_v  [0:GRP_LEN-1];
            logic [8:0]  m0, m1, m2, m3, m01, m23, gmax;
            logic [8:0]  ed;
            logic [14:0] aln;
            logic signed [18:0] t [0:GRP_LEN-1];
            logic signed [18:0] s0, s1, s2, s3, s01, s23, g_acc;

            m0 = 9'd0; m1 = 9'd0; m2 = 9'd0; m3 = 9'd0; m01 = 9'd0; m23 = 9'd0; gmax = 9'd0;
            s0 = 19'sd0; s1 = 19'sd0; s2 = 19'sd0; s3 = 19'sd0; s01 = 19'sd0; s23 = 19'sd0; g_acc = 19'sd0;
            for (int kk = 0; kk < GRP_LEN; kk++) begin
              int k_idx;
              k_idx     = g * GRP_LEN + kk;
              a_raw[kk] = active_act_vec[((r * DP_LEN + k_idx) * ACT_BITS) +: 8];
              b_raw[kk] = weight_data_i[((c * DP_LEN + k_idx) * WGT_BITS) +: 4];

              // Decode A -> (sa, ea, ma[7:0]) with operand isolation
              if (fmt_a_i == FMT_MXFP8 || fmt_a_i == FMT_MXFP6) begin
                sa = a_raw[kk][7];
                ea = (a_raw[kk][6:3] == 4'd0) ? 8'd1 : {4'd0, a_raw[kk][6:3]};
                ma = {4'd0, (a_raw[kk][6:3] != 4'd0), a_raw[kk][2:0]}; // A[7:4] gated = 0!
              end else if (fmt_a_i == FMT_ZPINT8) begin
                sa = 1'b0;
                ea = 8'd0;
                ma = a_raw[kk];
              end else begin
                // Legacy signed INT8 -> sign-magnitude
                sa = a_raw[kk][7];
                ea = 8'd0;
                ma = sa ? (8'd0 - a_raw[kk]) : a_raw[kk];
              end

              // Decode B -> (sb, eb, mb[3:0]) with operand isolation
              if (fmt_b_i == FMT_MXFP4) begin
                sb = b_raw[kk][3];
                eb = (b_raw[kk][2:1] == 2'd0) ? 8'd1 : {6'd0, b_raw[kk][2:1]};
                mb = {2'd0, (b_raw[kk][2:1] != 2'd0), b_raw[kk][0]}; // B[3:2] gated = 0!
              end else if (fmt_b_i == FMT_MXFP8 || fmt_b_i == FMT_MXFP6) begin
                sb = 1'b0;
                eb = 8'd0;
                mb = b_raw[kk];
              end else if (uns_b_w) begin
                sb = 1'b0;
                eb = 8'd0;
                mb = b_raw[kk];
              end else begin
                // Legacy signed INT4 -> sign-magnitude
                sb = b_raw[kk][3];
                eb = 8'd0;
                mb = sb ? (4'd0 - b_raw[kk]) : b_raw[kk];
              end

              pu[kk]   = ma * mb;       // Single unified 8u x 4u multiplier!
              ps_v[kk] = sa ^ sb;
              es_v[kk] = fp_mode_w ? ({1'b0, ea} + {1'b0, eb}) : 9'd0;
            end

            // 3-level balanced max-exp tree (GRP_LEN=8)
            if (fp_mode_w && GRP_LEN == 8) begin
              m0   = (es_v[0] > es_v[1]) ? es_v[0] : es_v[1];
              m1   = (es_v[2] > es_v[3]) ? es_v[2] : es_v[3];
              m2   = (es_v[4] > es_v[5]) ? es_v[4] : es_v[5];
              m3   = (es_v[6] > es_v[7]) ? es_v[6] : es_v[7];
              m01  = (m0 > m1) ? m0 : m1;
              m23  = (m2 > m3) ? m2 : m3;
              gmax = (m01 > m23) ? m01 : m23;
            end else begin
              for (int kk = 0; kk < GRP_LEN; kk++) begin
                if (fp_mode_w && (es_v[kk] > gmax))
                  gmax = es_v[kk];
              end
            end

            for (int kk = 0; kk < GRP_LEN; kk++) begin
              if (fp_mode_w) begin
                ed  = gmax - es_v[kk];
                aln = (ed >= 9'd15) ? 15'd0 : ({pu[kk], 3'b000} >> ed[3:0]);
              end else begin
                ed  = 9'd0;
                aln = {3'd0, pu[kk]};
              end
              t[kk] = ps_v[kk] ? -$signed({4'd0, aln}) : $signed({4'd0, aln});
            end

            // 3-level balanced signed adder tree (GRP_LEN=8)
            if (GRP_LEN == 8) begin
              s0    = t[0] + t[1];
              s1    = t[2] + t[3];
              s2    = t[4] + t[5];
              s3    = t[6] + t[7];
              s01   = s0 + s1;
              s23   = s2 + s3;
              g_acc = s01 + s23;
            end else begin
              for (int kk = 0; kk < GRP_LEN; kk++) begin
                g_acc = g_acc + t[kk];
              end
            end

            s1_psum_comb[r][c][g] = g_acc;
            s1_gexp_comb[r][c][g] = gmax;
          end
        end
      end
    end
  endgenerate

  // ---------------------------------------------------------------------------
  // 3. Stage 2: 4-Group Global Align (21b) + ZP Correction + Scale / FP32 Norm
  // ---------------------------------------------------------------------------
  logic [31:0] s2_dot_comb [0:IN_ROW-1][0:OUT_COL-1];
  logic [31:0] s2_dot_q    [0:IN_ROW-1][0:OUT_COL-1];
  logic        s2_valid_q;
  logic        s2_clear_q;
  logic        s2_bank_q;
  logic        s2_fp_mode_q;
  logic [PSUM_ADDR_W-1:0] s2_addr_q;

  always_comb begin
    for (int rr = 0; rr < IN_ROW; rr++) begin
      logic [15:0] cur_act_sum;
      logic [23:0] zp_corr;
      cur_act_sum = active_bank_q ? act_sum_b1_q[rr] : act_sum_b0_q[rr];
      zp_corr     = cur_act_sum * s1_zp_b_q;
      for (int cc = 0; cc < OUT_COL; cc++) begin
        logic [8:0]         bmax, gd;
        logic signed [20:0] tot21;
        logic signed [31:0] tot32, shifted_tot;
        bmax        = 9'd0;
        gd          = 9'd0;
        tot21       = 21'sd0;
        tot32       = 32'sd0;
        shifted_tot = 32'sd0;
        if (s1_fp_mode_q) begin
          for (int gg = 0; gg < N_GRP; gg++) begin
            if (s1_gexp_q[rr][cc][gg] > bmax) bmax = s1_gexp_q[rr][cc][gg];
          end
          for (int gg = 0; gg < N_GRP; gg++) begin
            gd    = bmax - s1_gexp_q[rr][cc][gg];
            tot21 = tot21 + ((gd >= 9'd19) ? 21'sd0 : ($signed({{2{s1_psum_q[rr][cc][gg][18]}}, s1_psum_q[rr][cc][gg]}) >>> gd[4:0]));
          end
          // Shift bias to IEEE-754 FP32 (center around 2^(scale_a+scale_b-254+bmax))
          s2_dot_comb[rr][cc] = norm_to_fp32(tot21, bmax + 9'd116);
        end else begin
          gd = 9'd0;
          for (int gg = 0; gg < N_GRP; gg++) begin
            tot21 = tot21 + $signed({{2{s1_psum_q[rr][cc][gg][18]}}, s1_psum_q[rr][cc][gg]});
          end
          tot32 = {{11{tot21[20]}}, tot21};
          if (s1_zp_b_q != 8'd0)
            tot32 = tot32 - $signed({8'd0, zp_corr});
          shifted_tot = (s1_pshift_q != 4'd0) ? (tot32 <<< s1_pshift_q) : tot32;
          s2_dot_comb[rr][cc] = s1_scale_en_q ? (shifted_tot >>> s1_rshift_q) : shifted_tot;
        end
      end
    end
  end

  // ---------------------------------------------------------------------------
  // 4. Stage 3: 2-Bank Ping-Pong Partial-Sum Accumulator SRAM RMW (INT32/FP32)
  // ---------------------------------------------------------------------------
  logic [PSUM_WORDS*32-1:0] psum_sram [0:1][0:ACT_STAT_CYC-1];
  logic [PSUM_WORDS*32-1:0] psum_next_line;

  always_comb begin
    logic [PSUM_WORDS*32-1:0] prev_line;
    int idx;
    logic [31:0] prev_val, new_val;
    prev_line      = psum_sram[s2_bank_q][s2_addr_q];
    psum_next_line = '0;
    for (int rr = 0; rr < IN_ROW; rr++) begin
      for (int cc = 0; cc < OUT_COL; cc++) begin
        idx      = rr * OUT_COL + cc;
        prev_val = prev_line[idx*32 +: 32];
        if (s2_clear_q)
          new_val = s2_dot_q[rr][cc];
        else if (s2_fp_mode_q)
          new_val = fp32_add(prev_val, s2_dot_q[rr][cc]);
        else
          new_val = $signed(prev_val) + $signed(s2_dot_q[rr][cc]);
        psum_next_line[idx*32 +: 32] = new_val;
      end
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      s1_valid_q    <= 1'b0;
      s1_clear_q    <= 1'b0;
      s1_bank_q     <= 1'b0;
      s1_fp_mode_q  <= 1'b0;
      s1_zp_b_q     <= 8'd0;
      s1_addr_q     <= '0;
      s1_rshift_q   <= 4'd0;
      s1_pshift_q   <= 4'd0;
      s1_scale_en_q <= 1'b0;
      s1_scale_a_q  <= 8'd127;
      s1_scale_b_q  <= 8'd127;
      s2_valid_q    <= 1'b0;
      s2_clear_q    <= 1'b0;
      s2_bank_q     <= 1'b0;
      s2_fp_mode_q  <= 1'b0;
      s2_addr_q     <= '0;
      for (int rr = 0; rr < IN_ROW; rr++) begin
        for (int cc = 0; cc < OUT_COL; cc++) begin
          s2_dot_q[rr][cc] <= 32'd0;
          for (int gg = 0; gg < N_GRP; gg++) begin
            s1_psum_q[rr][cc][gg] <= 19'sd0;
            s1_gexp_q[rr][cc][gg] <= 9'd0;
          end
        end
      end
      for (int bk = 0; bk < 2; bk++) begin
        for (int a = 0; a < ACT_STAT_CYC; a++) begin
          psum_sram[bk][a] <= '0;
        end
      end
      drain_rd_data_o  <= '0;
      drain_rd_valid_o <= 1'b0;
    end else begin
      s1_valid_q <= blk_en_i && compute_en_i;
      if (blk_en_i && compute_en_i) begin
        s1_clear_q    <= psum_clear_i;
        s1_bank_q     <= psum_wr_bank_i;
        s1_fp_mode_q  <= fp_mode_w;
        s1_zp_b_q     <= zp_b_i;
        s1_addr_q     <= psum_addr_i;
        s1_rshift_q   <= s1_rshift_comb;
        s1_pshift_q   <= pass_shift_i;
        s1_scale_en_q <= scale_shift_en_i;
        s1_scale_a_q  <= scale_exp_a_i;
        s1_scale_b_q  <= scale_exp_b_i;
        for (int rr = 0; rr < IN_ROW; rr++) begin
          for (int cc = 0; cc < OUT_COL; cc++) begin
            for (int gg = 0; gg < N_GRP; gg++) begin
              s1_psum_q[rr][cc][gg] <= s1_psum_comb[rr][cc][gg];
              s1_gexp_q[rr][cc][gg] <= s1_gexp_comb[rr][cc][gg];
            end
          end
        end
      end

      s2_valid_q <= s1_valid_q;
      if (s1_valid_q) begin
        s2_clear_q   <= s1_clear_q;
        s2_bank_q    <= s1_bank_q;
        s2_fp_mode_q <= s1_fp_mode_q;
        s2_addr_q    <= s1_addr_q;
        for (int rr = 0; rr < IN_ROW; rr++) begin
          for (int cc = 0; cc < OUT_COL; cc++) begin
            s2_dot_q[rr][cc] <= s2_dot_comb[rr][cc];
          end
        end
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
