// =============================================================================
// APEX-LLM v51 Fixed-Length Fast Decompressor (Huffman Removed from Tile/xDMA)
// -----------------------------------------------------------------------------
// Zero variable barrel shifters, zero RR fetcher, 1 GHz 2-stage pipeline:
//   - Dense Bypass (bypass_codec_i=1 or !dec_en_i): 512b -> 512b (64 GB/s)
//   - Unified 3:4 Fixed Gearbox (3x512b in -> 4x512b out = 2x1024b Bypass #1):
//       * Input BW  : 64.0 GB/s (512b/c @ 1 GHz)
//       * Output BW : 85.3 GB/s (via 1024b Bypass #1 double-beat packer!)
//     Supported Fixed-Length Modes (fmt_sel_i):
//       * fmt=0,6       : 4-bit 3b-Palette (128x3b -> 128x4b = 512b, 8-entry LUT)
//       * fmt=1,2,11    : 6-bit Dense -> 8-bit 0-cycle Up-Cast (64x6b -> 64x8b)
//       * fmt=3,4,5,7   : 8-bit Block-Exp Index (64x6b -> 64x8b, 4-entry exp LUT)
//       * fmt=9,10      : BF16/FP16 Block-Exp Index (32x12b -> 32x16b, 8-entry LUT)
//       * other         : Dense 512b passthrough (64 GB/s)
//   - Programmable Palette / Block-Exp LUTs via cfg_we_i/cfg_waddr_i/cfg_wdata_i:
//       * 0..7   : pal3_lut[0..7]  (4b each, defaults to MXFP4 center levels)
//       * 8..11  : exp8_lut[0..3]  (4b each, defaults to E4M3 center exponents)
//       * 16..23 : exp16_lut[0..7] (8b each, defaults to BF16 center exponents)
// =============================================================================
module apex_mxfp11_decompressor #(
  parameter int unsigned IN_W             = 512,   // 256, 512, or 1024
  parameter int unsigned OUT_W            = 512,   // 256, 512, or 1024
  parameter int unsigned BYP_W            = 1024,  // Wide Bypass #1 output width
  parameter int unsigned NUM_WAYS         = 32,    // kept for port compatibility
  parameter int unsigned FIFO_ADDR_W      = 2,
  parameter bit          PIPE_STAGE_RECON = 1'b1
)(
  input  logic                clk_i,
  input  logic                rst_ni,
  input  logic                flush_i,

  input  logic                dec_en_i,
  input  logic [3:0]          fmt_sel_i,
  input  logic                split_scale_en_i,

  input  logic                in_valid_i,
  output logic                in_ready_o,
  input  logic [IN_W-1:0]     in_data_i,

  output logic                out_valid_o,
  input  logic                out_ready_i,
  output logic [OUT_W-1:0]    out_data_o,

  output logic                byp_out_valid_o,
  input  logic                byp_out_ready_i,
  output logic [BYP_W-1:0]    byp_out_data_o,

  output logic                scale_valid_o,
  output logic [31:0]         scale_word_o,

  output logic [31:0]         perf_in_beats_o,
  output logic [31:0]         perf_dec_beats_o,

  input  logic                cfg_we_i,
  input  logic [6:0]          cfg_waddr_i,
  input  logic [15:0]         cfg_wdata_i,
  input  logic                bypass_codec_i,
  input  logic                pack_mode_i,
  input  logic [7:0]          base_val_i,
  input  logic [7:0]          num_blocks_i,
  input  logic                meta_in_valid_i,
  output logic                meta_in_ready_o,
  input  logic [7:0]          meta_in_byte_i
);

  // ---------------------------------------------------------------------------
  // 1. Programmable Fixed-Length LUTs (FF-based, shared across all lanes)
  // ---------------------------------------------------------------------------
  logic [3:0] pal3_lut_q  [0:7];
  logic [3:0] exp8_lut_q  [0:3];
  logic [7:0] exp16_lut_q [0:7];

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      // Default MXFP4 E2M1 center levels: {0, 0.5, 1.0, 1.5, -0, -0.5, -1.0, -1.5}
      pal3_lut_q[0]  <= 4'h0; pal3_lut_q[1]  <= 4'h1;
      pal3_lut_q[2]  <= 4'h2; pal3_lut_q[3]  <= 4'h3;
      pal3_lut_q[4]  <= 4'h8; pal3_lut_q[5]  <= 4'h9;
      pal3_lut_q[6]  <= 4'hA; pal3_lut_q[7]  <= 4'hB;
      // Default FP8 E4M3 center exponents
      exp8_lut_q[0]  <= 4'd5; exp8_lut_q[1]  <= 4'd6;
      exp8_lut_q[2]  <= 4'd7; exp8_lut_q[3]  <= 4'd8;
      // Default BF16 center exponents (123..130)
      exp16_lut_q[0] <= 8'd123; exp16_lut_q[1] <= 8'd124;
      exp16_lut_q[2] <= 8'd125; exp16_lut_q[3] <= 8'd126;
      exp16_lut_q[4] <= 8'd127; exp16_lut_q[5] <= 8'd128;
      exp16_lut_q[6] <= 8'd129; exp16_lut_q[7] <= 8'd130;
    end else if (cfg_we_i) begin
      if (cfg_waddr_i < 7'd8)
        pal3_lut_q[cfg_waddr_i[2:0]] <= cfg_wdata_i[3:0];
      else if (cfg_waddr_i >= 7'd8 && cfg_waddr_i < 7'd12)
        exp8_lut_q[cfg_waddr_i[1:0]] <= cfg_wdata_i[3:0];
      else if (cfg_waddr_i >= 7'd16 && cfg_waddr_i < 7'd24)
        exp16_lut_q[cfg_waddr_i[2:0]] <= cfg_wdata_i[7:0];
    end
  end

  // ---------------------------------------------------------------------------
  // 2. Lossless 0-Cycle 6b -> 8b Up-Cast Functions
  // ---------------------------------------------------------------------------
  function automatic logic [7:0] mxfp6_e2m3_to_e4m3(input logic [5:0] v6);
    logic       s;
    logic [1:0] e2;
    logic [2:0] m3;
    logic [3:0] e4;
    begin
      s  = v6[5]; e2 = v6[4:3]; m3 = v6[2:0];
      if (e2 == 2'd0 && m3 == 3'd0) begin
        mxfp6_e2m3_to_e4m3 = {s, 7'd0};
      end else begin
        e4 = (e2 == 2'd0) ? 4'd6 : ({2'b00, e2} + 4'd6);
        mxfp6_e2m3_to_e4m3 = {s, e4, m3};
      end
    end
  endfunction

  function automatic logic [7:0] mxfp6_e3m2_to_e5m2(input logic [5:0] v6);
    logic       s;
    logic [2:0] e3;
    logic [1:0] m2;
    logic [4:0] e5;
    begin
      s  = v6[5]; e3 = v6[4:2]; m2 = v6[1:0];
      if (e3 == 3'd0 && m2 == 2'd0) begin
        mxfp6_e3m2_to_e5m2 = {s, 7'd0};
      end else begin
        e5 = (e3 == 3'd0) ? 5'd12 : ({2'b00, e3} + 5'd12);
        mxfp6_e3m2_to_e5m2 = {s, e5, m2};
      end
    end
  endfunction

  // Mode selection: 3:4 gearbox active for fixed-length compressed modes when dec_en && !bypass_codec
  wire mode_pal3_4b   = (fmt_sel_i == 4'd0) || (fmt_sel_i == 4'd6);
  wire mode_mxfp6_e32 = (fmt_sel_i == 4'd1);
  wire mode_mxfp6_e23 = (fmt_sel_i == 4'd2);
  wire mode_zpi6      = (fmt_sel_i == 4'd11);
  wire mode_exp8      = (fmt_sel_i == 4'd3) || (fmt_sel_i == 4'd4) || (fmt_sel_i == 4'd5) || (fmt_sel_i == 4'd7);
  wire mode_exp16     = (fmt_sel_i == 4'd9) || (fmt_sel_i == 4'd10);
  wire use_gearbox_34 = dec_en_i && !bypass_codec_i &&
                        (mode_pal3_4b || mode_mxfp6_e32 || mode_mxfp6_e23 || mode_zpi6 || mode_exp8 || mode_exp16);

  // Normalize input beat to 512b working slice (handles IN_W = 256, 512, 1024)
  logic [511:0] in512_w;
  localparam int unsigned MIN_IN_W = (IN_W < 512) ? IN_W : 512;
  always_comb begin
    in512_w = '0;
    in512_w[MIN_IN_W-1:0] = in_data_i[MIN_IN_W-1:0];
  end

  // ---------------------------------------------------------------------------
  // 3. Stage 1: Unified 3:4 Fixed Gearbox (3x512b -> 4x384b, zero barrel shift)
  // ---------------------------------------------------------------------------
  logic [1:0]   gb_ph_q;
  logic [383:0] gb_res_q;
  logic         s1_valid_q;
  logic [383:0] s1_chunk_q;
  logic [511:0] s1_raw512_q;
  logic         s1_was_34_q;
  logic [3:0]   s1_fmt_q;
  logic [7:0]   s1_meta_q;

  wire s2_ready_w;
  wire s1_can_accept = !s1_valid_q || s2_ready_w;

  // Phase 3 emits buffered residual without consuming a new input beat
  wire gb_drain_ph3  = use_gearbox_34 && (gb_ph_q == 2'd3);
  wire s1_fire_in    = in_valid_i && !gb_drain_ph3 && s1_can_accept;
  wire s1_fire_out   = (gb_drain_ph3 || s1_fire_in) && s1_can_accept;

  logic [383:0] gb_chunk_comb;
  always_comb begin
    unique case (gb_ph_q)
      2'd0:    gb_chunk_comb = in512_w[383:0];
      2'd1:    gb_chunk_comb = {in512_w[255:0], gb_res_q[127:0]};
      2'd2:    gb_chunk_comb = {in512_w[127:0], gb_res_q[255:0]};
      default: gb_chunk_comb = gb_res_q[383:0];
    endcase
  end

  // ---------------------------------------------------------------------------
  // 4. Stage 2: Fixed-Length 384b -> 512b Expander (pure small LUTs / wires)
  // ---------------------------------------------------------------------------
  logic [511:0] exp512_comb;
  always_comb begin
    logic [5:0]  c6;
    logic [11:0] c12;
    c6  = 6'd0;
    c12 = 12'd0;
    exp512_comb = s1_raw512_q;
    if (s1_was_34_q) begin
      exp512_comb = '0;
      if (s1_fmt_q == 4'd0 || s1_fmt_q == 4'd6) begin
        // 4b 3b-Palette: 128 x 3b -> 128 x 4b (512b)
        for (int e = 0; e < 128; e++) begin
          exp512_comb[e*4 +: 4] = pal3_lut_q[s1_chunk_q[e*3 +: 3]];
        end
      end else if (s1_fmt_q == 4'd1) begin
        // MXFP6 E3M2 -> MXFP8 E5M2: 64 x 6b -> 64 x 8b (512b)
        for (int e = 0; e < 64; e++) begin
          exp512_comb[e*8 +: 8] = mxfp6_e3m2_to_e5m2(s1_chunk_q[e*6 +: 6]);
        end
      end else if (s1_fmt_q == 4'd2) begin
        // MXFP6 E2M3 -> MXFP8 E4M3: 64 x 6b -> 64 x 8b (512b)
        for (int e = 0; e < 64; e++) begin
          exp512_comb[e*8 +: 8] = mxfp6_e2m3_to_e4m3(s1_chunk_q[e*6 +: 6]);
        end
      end else if (s1_fmt_q == 4'd11) begin
        // ZP-INT6 -> INT8: 64 x 6b -> 64 x 8b (512b)
        for (int e = 0; e < 64; e++) begin
          exp512_comb[e*8 +: 8] = {2'b00, s1_chunk_q[e*6 +: 6]};
        end
      end else if (s1_fmt_q == 4'd3 || s1_fmt_q == 4'd4 || s1_fmt_q == 4'd5 || s1_fmt_q == 4'd7) begin
        // 8b Block-Exp Index: 64 x 6b {s, eidx[1:0], m[2:0]} -> 64 x 8b {s, exp4, m[2:0]}
        for (int e = 0; e < 64; e++) begin
          c6 = s1_chunk_q[e*6 +: 6];
          exp512_comb[e*8 +: 8] = {c6[5], exp8_lut_q[c6[4:3]], c6[2:0]};
        end
      end else if (s1_fmt_q == 4'd9 || s1_fmt_q == 4'd10) begin
        // BF16 Block-Exp Index: 32 x 12b {s, eidx[2:0], m[6:0], rsvd} -> 32 x 16b {s, exp8, m[6:0]}
        for (int e = 0; e < 32; e++) begin
          c12 = s1_chunk_q[e*12 +: 12];
          exp512_comb[e*16 +: 16] = {c12[11], exp16_lut_q[c12[10:8]], c12[7:1]};
        end
      end else begin
        exp512_comb = s1_raw512_q;
      end
    end
  end

  // Optional output register stage (enabled by PIPE_STAGE_RECON for 1 GHz closure)
  logic         s2_valid_q;
  logic [511:0] s2_data_q;
  logic [7:0]   s2_meta_q;

  // Double-beat 1024b Bypass #1 packer (2 x 512b -> 1 x 1024b)
  logic         byp_half_q;
  logic [511:0] byp_lo_q;
  logic         byp_valid_q;
  logic [BYP_W-1:0] byp_data_q;

  wire s2_eff_valid = PIPE_STAGE_RECON ? s2_valid_q : s1_valid_q;
  wire [511:0]  s2_eff_data = PIPE_STAGE_RECON ? s2_data_q : exp512_comb;
  wire [7:0]    s2_eff_meta = PIPE_STAGE_RECON ? s2_meta_q : s1_meta_q;
  wire [1023:0] byp_pair_w  = {s2_eff_data, byp_lo_q};

  assign s2_ready_w = PIPE_STAGE_RECON ? (!s2_valid_q || out_ready_i) : out_ready_i;

  // Output sizing (handles OUT_W = 256, 512, 1024)
  localparam int unsigned MIN_OUT_W = (512 < OUT_W) ? 512 : OUT_W;
  localparam int unsigned MIN_BYP_W = (IN_W < OUT_W) ? IN_W : OUT_W;

  logic [OUT_W-1:0] dec_out_sized_w, bypass_out_sized_w;
  always_comb begin
    dec_out_sized_w = '0;
    dec_out_sized_w[MIN_OUT_W-1:0] = s2_eff_data[MIN_OUT_W-1:0];
    bypass_out_sized_w = '0;
    bypass_out_sized_w[MIN_BYP_W-1:0] = in_data_i[MIN_BYP_W-1:0];
  end

  // Top-level handshakes (100% backward compatible when dec_en_i == 0)
  assign meta_in_ready_o = dec_en_i && s1_fire_in;
  assign in_ready_o      = dec_en_i ? (!gb_drain_ph3 && s1_can_accept) : out_ready_i;
  assign out_valid_o     = dec_en_i ? s2_eff_valid : in_valid_i;
  assign out_data_o      = dec_en_i ? dec_out_sized_w : bypass_out_sized_w;

  assign byp_out_valid_o = dec_en_i ? byp_valid_q : 1'b0;
  assign byp_out_data_o  = byp_data_q;

  assign scale_valid_o   = dec_en_i && split_scale_en_i && s2_eff_valid;
  assign scale_word_o    = {4{s2_eff_meta}};

  logic [31:0] in_beats_q, dec_beats_q;
  assign perf_in_beats_o  = in_beats_q;
  assign perf_dec_beats_o = dec_beats_q;

  // ---------------------------------------------------------------------------
  // 5. Sequential Control & Double-Beat Bypass #1 Packer
  // ---------------------------------------------------------------------------
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      gb_ph_q     <= 2'd0;
      s1_valid_q  <= 1'b0;
      s1_was_34_q <= 1'b0;
      s1_fmt_q    <= 4'd0;
      s1_meta_q   <= 8'd0;
      s2_valid_q  <= 1'b0;
      s2_meta_q   <= 8'd0;
      byp_half_q  <= 1'b0;
      byp_valid_q <= 1'b0;
      in_beats_q  <= 32'd0;
      dec_beats_q <= 32'd0;
    end else if (flush_i) begin
      gb_ph_q     <= 2'd0;
      s1_valid_q  <= 1'b0;
      s2_valid_q  <= 1'b0;
      byp_half_q  <= 1'b0;
      byp_valid_q <= 1'b0;
    end else begin
      // Stage 1: Gearbox control
      if (s1_can_accept) begin
        if (dec_en_i && s1_fire_out) begin
          s1_valid_q  <= 1'b1;
          s1_was_34_q <= use_gearbox_34;
          s1_fmt_q    <= fmt_sel_i;
          s1_meta_q   <= meta_in_byte_i;
          if (use_gearbox_34) begin
            unique case (gb_ph_q)
              2'd0:    gb_ph_q <= 2'd1;
              2'd1:    gb_ph_q <= 2'd2;
              2'd2:    gb_ph_q <= 2'd3;
              default: gb_ph_q <= 2'd0;
            endcase
          end else begin
            gb_ph_q <= 2'd0;
          end
        end else if (s2_ready_w) begin
          s1_valid_q <= 1'b0;
        end
      end

      // Stage 2: Optional output pipeline control
      if (PIPE_STAGE_RECON && s2_ready_w) begin
        s2_valid_q <= s1_valid_q;
        if (s1_valid_q) s2_meta_q <= s1_meta_q;
      end

      // Double-Beat 1024b Bypass #1 Packer control
      if (byp_valid_q && byp_out_ready_i)
        byp_valid_q <= 1'b0;
      if (dec_en_i && s2_eff_valid && out_ready_i) begin
        if (!byp_half_q) begin
          byp_half_q <= 1'b1;
        end else begin
          byp_valid_q <= 1'b1;
          byp_half_q  <= 1'b0;
        end
      end

      // Perf counters
      if (dec_en_i && s1_fire_in)
        in_beats_q <= in_beats_q + 32'd1;
      if (dec_en_i && s2_eff_valid && out_ready_i)
        dec_beats_q <= dec_beats_q + 32'd1;
    end
  end

  // Unreset datapath registers (saves 3,300+ async-reset pins)
  always_ff @(posedge clk_i) begin
    if (s1_can_accept && dec_en_i && s1_fire_out) begin
      s1_chunk_q  <= gb_chunk_comb;
      s1_raw512_q <= in512_w;
      if (use_gearbox_34) begin
        unique case (gb_ph_q)
          2'd0:    gb_res_q[127:0] <= in512_w[511:384];
          2'd1:    gb_res_q[255:0] <= in512_w[511:256];
          2'd2:    gb_res_q[383:0] <= in512_w[511:128];
          default: ;
        endcase
      end
    end
    if (PIPE_STAGE_RECON && s2_ready_w && s1_valid_q) begin
      s2_data_q <= exp512_comb;
    end
    if (dec_en_i && s2_eff_valid && out_ready_i) begin
      if (!byp_half_q) byp_lo_q   <= s2_eff_data;
      else             byp_data_q <= byp_pair_w[BYP_W-1:0];
    end
  end

endmodule
