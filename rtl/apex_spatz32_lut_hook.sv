// =============================================================================
// APEX Spatz-32 32-Lane 4-Bank Resident 128x16b Implicit-Slope LUT-SFU (v30)
// -----------------------------------------------------------------------------
// 1 GHz Timing-Closed 2-Stage Pipeline Architecture:
//   - Stage 1: 7-Fmt Input Upcast + Range Reduction + 4-Bank LUT Read (y0, y1)
//   - Stage 2: PWL Linear Interpolation (y0 + ((y1-y0)*frac)>>16) + FP32 Pack
//   - Tracks 1-bit owner tag (0=APEX-VPU Mode-B, 1=Spatz-CC Mode-A) through
//     both stages with full Valid/Ready backpressure!
// =============================================================================
module apex_spatz32_lut_hook
  import apex_hybrid_cfg_pkg::*;
#(
  parameter int unsigned NUM_LANES       = APEX_SPATZ_LANES,       // 32 lanes (1024b)
  parameter int unsigned LUT_BANKS       = APEX_SPATZ_LUT_BANKS,   // 4 resident banks
  parameter int unsigned LUT_ENTRIES     = APEX_SPATZ_LUT_ENTRIES, // 128 entries/bank
  parameter bit          RANGE_REDUCTION = APEX_SPATZ_LUT_RR
)(
  input  logic                       clk_i,
  input  logic                       rst_ni,

  // MMIO 0x0010_1800..0x0010_1BFF: [7:6]=bank_id(0..3), [5:0]=pair_idx(0..63)
  input  logic                       lut_cfg_we_i,
  input  logic [7:0]                 lut_cfg_addr_i,
  input  logic [31:0]                lut_cfg_wdata_i,

  input  logic                       in_valid_i,
  output logic                       in_ready_o,
  input  logic                       in_owner_i,      // v30: 1=Spatz-CC(ModeA), 0=APEX-VPU(ModeB)
  input  logic [1:0]                 sfu_op_i,        // Selects resident bank 0..3 in 0 cycles
  input  logic [2:0]                 in_fmt_i,        // 0:FP32..6:INT16
  input  logic [NUM_LANES-1:0][31:0] op_a_i,
  output logic                       out_valid_o,
  input  logic                       out_ready_i,
  output logic                       out_owner_o,
  output logic [NUM_LANES-1:0][31:0] res_o
);

  localparam int unsigned IDX_W = $clog2(LUT_ENTRIES); // 7 bits

  logic [LUT_BANKS-1:0][LUT_ENTRIES:0][15:0] lut_reg_q;

  logic                       s1_valid_q, s2_valid_q;
  logic                       s1_owner_q, s2_owner_q;
  logic [1:0]                 s1_op_q;
  logic [NUM_LANES-1:0]       s1_sign_q;
  logic [NUM_LANES-1:0][7:0]  s1_exp_q;
  logic [NUM_LANES-1:0][15:0] s1_y0_q, s1_y1_q, s1_frac_q;
  logic [NUM_LANES-1:0][31:0] s2_res_q;

  wire s2_ready = !s2_valid_q || out_ready_i;
  wire s1_ready = !s1_valid_q || s2_ready;

  assign in_ready_o  = s1_ready;
  assign out_valid_o = s2_valid_q;
  assign out_owner_o = s2_owner_q;
  assign res_o       = s2_res_q;

  function automatic logic [31:0] upcast_to_fp32(input logic [31:0] raw, input logic [2:0] fmt);
    logic        s;
    logic [7:0]  e;
    logic [22:0] m;
    unique case (fmt)
      3'd0: return raw;
      3'd1: begin
        s = raw[15];
        e = (raw[14:10] == 5'd0) ? 8'd0 : ({3'd0, raw[14:10]} + 8'd112);
        m = {raw[9:0], 13'd0};
        return {s, e, m};
      end
      3'd2: return {raw[15:0], 16'd0};
      3'd3: begin
        s = raw[7];
        e = (raw[6:3] == 4'd0) ? 8'd0 : ({4'd0, raw[6:3]} + 8'd120);
        m = {raw[2:0], 20'd0};
        return {s, e, m};
      end
      3'd4: begin
        s = raw[7];
        e = (raw[6:2] == 5'd0) ? 8'd0 : ({3'd0, raw[6:2]} + 8'd112);
        m = {raw[1:0], 21'd0};
        return {s, e, m};
      end
      3'd5: return {raw[7], 8'd127, raw[6:0], 16'd0};
      3'd6: return {raw[15], 8'd127, raw[14:0], 8'd0};
      default: return raw;
    endcase
  endfunction

  logic [LUT_ENTRIES:0][15:0] active_lut;
  assign active_lut = lut_reg_q[sfu_op_i];

  logic [NUM_LANES-1:0]       s1_sign_comb;
  logic [NUM_LANES-1:0][7:0]  s1_exp_comb;
  logic [NUM_LANES-1:0][15:0] s1_y0_comb, s1_y1_comb, s1_frac_comb;

  always_comb begin
    logic [31:0]      fp32_in;
    logic             sign_bit;
    logic [7:0]       exp_raw, exp_out;
    logic [22:0]      mant_raw;
    logic [IDX_W-1:0] idx;
    logic [15:0]      frac;
    logic             exp_odd, in_zone1;
    logic [8:0]       exp_unbiased_neg;

    fp32_in          = 32'd0;
    sign_bit         = 1'b0;
    exp_raw          = 8'd0;
    exp_out          = 8'd0;
    mant_raw         = 23'd0;
    idx              = '0;
    frac             = 16'd0;
    exp_odd          = 1'b0;
    in_zone1         = 1'b0;
    exp_unbiased_neg = 9'd0;

    for (int i = 0; i < NUM_LANES; i++) begin
      fp32_in  = upcast_to_fp32(op_a_i[i], in_fmt_i);
      sign_bit = fp32_in[31];
      exp_raw  = fp32_in[30:23];
      mant_raw = fp32_in[22:0];
      exp_out  = exp_raw;

      if (RANGE_REDUCTION) begin
        unique case (sfu_op_i)
          2'd3: begin
            exp_odd          = exp_raw[0];
            idx              = {exp_odd, mant_raw[22 -: (IDX_W-1)]};
            frac             = mant_raw[22-(IDX_W-1) -: 16];
            exp_unbiased_neg = 9'd381 - {1'b0, exp_raw};
            exp_out          = exp_unbiased_neg[8:1];
          end
          2'd2: begin
            idx     = mant_raw[22 -: IDX_W];
            frac    = mant_raw[15:0];
            exp_out = exp_raw;
          end
          default: begin
            in_zone1 = (exp_raw >= 8'd128);
            idx      = {in_zone1, exp_raw[1:0], mant_raw[22 -: (IDX_W-3)]};
            frac     = mant_raw[18:3];
            exp_out  = sign_bit ? (exp_raw - 8'd1) : exp_raw;
          end
        endcase
      end else begin
        idx     = fp32_in[23 -: IDX_W];
        frac    = fp32_in[15:0];
        exp_out = exp_raw;
      end

      s1_sign_comb[i] = sign_bit;
      s1_exp_comb[i]  = exp_out;
      s1_y0_comb[i]   = active_lut[{1'b0, idx}];
      s1_y1_comb[i]   = active_lut[{1'b0, idx} + 8'd1];
      s1_frac_comb[i] = frac;
    end
  end

  logic [NUM_LANES-1:0][31:0] s2_res_comb;

  always_comb begin
    logic signed [16:0] diff;
    logic signed [33:0] prod;
    logic [15:0]        pwl_y;
    diff  = 17'sd0;
    prod  = 34'sd0;
    pwl_y = 16'd0;
    for (int i = 0; i < NUM_LANES; i++) begin
      diff  = $signed({1'b0, s1_y1_q[i]}) - $signed({1'b0, s1_y0_q[i]});
      prod  = diff * $signed({1'b0, s1_frac_q[i]});
      pwl_y = s1_y0_q[i] + prod[31:16];
      s2_res_comb[i] = { (s1_op_q == 2'd2 || s1_op_q == 2'd3) ? 1'b0 : s1_sign_q[i],
                         s1_exp_q[i], pwl_y, 7'd0 };
    end
  end

  wire [1:0] cfg_bank = lut_cfg_addr_i[7:6];
  wire [5:0] cfg_pair = lut_cfg_addr_i[5:0];

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      for (int b = 0; b < LUT_BANKS; b++) begin
        for (int e = 0; e <= LUT_ENTRIES; e++) begin
          lut_reg_q[b][e] <= {e[6:0], 9'd0};
        end
      end
      s1_valid_q <= 1'b0;
      s1_owner_q <= 1'b0;
      s1_op_q    <= 2'd0;
      s1_sign_q  <= '0;
      s1_exp_q   <= '0;
      s1_y0_q    <= '0;
      s1_y1_q    <= '0;
      s1_frac_q  <= '0;
      s2_valid_q <= 1'b0;
      s2_owner_q <= 1'b0;
      s2_res_q   <= '0;
    end else begin
      if (lut_cfg_we_i) begin
        lut_reg_q[cfg_bank][{1'b0, cfg_pair, 1'b0}] <= lut_cfg_wdata_i[15:0];
        lut_reg_q[cfg_bank][{1'b0, cfg_pair, 1'b1}] <= lut_cfg_wdata_i[31:16];
        if (cfg_pair == 6'd63) lut_reg_q[cfg_bank][LUT_ENTRIES] <= lut_cfg_wdata_i[31:16];
      end

      if (s2_ready) begin
        s2_valid_q <= s1_valid_q;
        if (s1_valid_q) begin
          s2_owner_q <= s1_owner_q;
          s2_res_q   <= s2_res_comb;
        end
      end

      if (s1_ready) begin
        s1_valid_q <= in_valid_i;
        if (in_valid_i) begin
          s1_owner_q <= in_owner_i;
          s1_op_q    <= sfu_op_i;
          s1_sign_q  <= s1_sign_comb;
          s1_exp_q   <= s1_exp_comb;
          s1_y0_q    <= s1_y0_comb;
          s1_y1_q    <= s1_y1_comb;
          s1_frac_q  <= s1_frac_comb;
        end
      end
    end
  end

endmodule
