// =============================================================================
// APEX 11-Format Runtime-Switchable Inline Lossless Decompressor (v11 Config-Driven)
// -----------------------------------------------------------------------------
// Automatically scales across IN_W = 256b (1x256b), 512b (1x512b), 1024b (2x512b)
// using NUM_CLUSTERS = max(1, IN_W / 512) parallel axi_decoder_cluster_top units.
// =============================================================================
module apex_mxfp11_decompressor
  import apex_hybrid_cfg_pkg::*;
#(
  parameter int unsigned IN_W        = APEX_XDMA_L2_BITS,   // 256, 512, or 1024
  parameter int unsigned OUT_W       = APEX_XDMA_TCDM_BITS, // 256, 512, or 1024
  parameter int unsigned NUM_WAYS    = APEX_XDMA_DEC_WAYS,  // 8, 16, or 32
  parameter int unsigned FIFO_ADDR_W      = 2,
  parameter bit          PIPE_STAGE_RECON = APEX_XDMA_PIPE_STAGE_RECON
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

  output logic                scale_valid_o,
  output logic [31:0]         scale_word_o,

  output logic [31:0]         perf_in_beats_o,
  output logic [31:0]         perf_dec_beats_o,

  input  logic                cfg_we_i,
  input  logic [6:0]          cfg_waddr_i,
  input  logic [15:0]         cfg_wdata_i,
  input  logic                bypass_codec_i,
  input  logic                pack_mode_i,      // 0: 16b slots, 1: dense 4b/8b pack
  input  logic [7:0]          base_val_i,
  input  logic [7:0]          num_blocks_i,
  input  logic                meta_in_valid_i,
  output logic                meta_in_ready_o,
  input  logic [7:0]          meta_in_byte_i
);

  localparam int unsigned NUM_CLUSTERS = (IN_W >= 512) ? (IN_W / 512) : 1;
  localparam int unsigned CL_IN_W      = IN_W / NUM_CLUSTERS;          // 256 or 512
  localparam int unsigned EFF_WAYS     = (NUM_WAYS < 8) ? 8 : NUM_WAYS;
  localparam int unsigned DEC_TOTAL_W  = NUM_CLUSTERS * 512;
  localparam int unsigned MIN_BYP_W    = (IN_W < OUT_W) ? IN_W : OUT_W;
  localparam int unsigned MIN_DEC_W    = (DEC_TOTAL_W < OUT_W) ? DEC_TOTAL_W : OUT_W;

  logic tile_armed_q;
  logic [NUM_CLUSTERS-1:0] cl_busy_w;
  logic [NUM_CLUSTERS-1:0] cl_s_axis_tready_w;
  logic [NUM_CLUSTERS-1:0] cl_meta_ready_w;
  logic [NUM_CLUSTERS-1:0] cl_ofifo_in_ready_w;
  logic [NUM_CLUSTERS-1:0] cl_ofifo_out_valid_w;
  logic [NUM_CLUSTERS-1:0][7:0]   cl_dec_meta_w;
  logic [NUM_CLUSTERS-1:0][511:0] cl_dec_elems_w;

  wire any_cl_busy_w    = |cl_busy_w;
  wire all_cl_tready_w  = &cl_s_axis_tready_w;
  wire all_cl_ofifo_rdy = &cl_ofifo_in_ready_w;
  wire all_cl_out_valid = &cl_ofifo_out_valid_w;

  wire auto_start_w    = dec_en_i && !tile_armed_q && !any_cl_busy_w && in_valid_i;
  wire tile_start_w    = dec_en_i && (flush_i || auto_start_w);
  wire s_axis_tvalid_w = dec_en_i && !tile_start_w && in_valid_i && all_cl_tready_w;

  genvar gc;
  generate
    for (gc = 0; gc < NUM_CLUSTERS; gc++) begin : gen_dec_cluster
      logic         blk_out_valid_w;
      logic [3:0]   blk_out_fmt_w;
      logic [7:0]   blk_out_meta_w;
      logic [511:0] blk_out_elems_w;
      logic [519:0] ofifo_out_data_w;

      axi_decoder_cluster_top #(
        .CLUSTER_WAYS ( EFF_WAYS    ),
        .AXI_DATA_W   ( CL_IN_W     ),
        .FIFO_ADDR_W      ( FIFO_ADDR_W      ),
        .PIPE_STAGE_RECON ( PIPE_STAGE_RECON )
      ) u_axi_dec_cluster (
        .clk           ( clk_i                              ),
        .rst_n         ( rst_ni                             ),
        .cfg_we        ( cfg_we_i                           ),
        .cfg_waddr     ( cfg_waddr_i                        ),
        .cfg_wdata     ( cfg_wdata_i                        ),
        .tile_start    ( tile_start_w                       ),
        .fmt_sel       ( fmt_sel_i                          ),
        .bypass_mode   ( bypass_codec_i                     ),
        .base_val      ( base_val_i                         ),
        .num_blocks    ( num_blocks_i                       ),
        .cluster_busy  ( cl_busy_w[gc]                      ),
        .s_axis_tvalid ( s_axis_tvalid_w                    ),
        .s_axis_tready ( cl_s_axis_tready_w[gc]             ),
        .s_axis_tdata  ( in_data_i[gc*CL_IN_W +: CL_IN_W]   ),
        .s_axis_tlast  ( 1'b0                               ),
        .meta_in_valid ( meta_in_valid_i                    ),
        .meta_in_ready ( cl_meta_ready_w[gc]                ),
        .meta_in_byte  ( meta_in_byte_i                     ),
        .blk_out_valid ( blk_out_valid_w                    ),
        .blk_out_fmt   ( blk_out_fmt_w                      ),
        .blk_out_meta  ( blk_out_meta_w                     ),
        .blk_out_elems ( blk_out_elems_w                    )
      );

      apex_fifo_rf_1r1w #(
        .DATA_W ( 520              ),
        .DEPTH  ( 1 << FIFO_ADDR_W )
      ) u_out_fifo (
        .clk_i      ( clk_i                             ),
        .rst_ni     ( rst_ni                            ),
        .flush_i    ( flush_i                           ),
        .wr_valid_i ( blk_out_valid_w                   ),
        .wr_ready_o ( cl_ofifo_in_ready_w[gc]           ),
        .wr_data_i  ( {blk_out_meta_w, blk_out_elems_w} ),
        .rd_valid_o ( cl_ofifo_out_valid_w[gc]          ),
        .rd_ready_i ( dec_en_i ? (all_cl_out_valid && out_ready_i) : 1'b1 ),
        .rd_data_o  ( ofifo_out_data_w                  )
      );

      assign cl_dec_meta_w[gc]  = ofifo_out_data_w[519:512];
      assign cl_dec_elems_w[gc] = ofifo_out_data_w[511:0];
    end
  endgenerate

  logic [DEC_TOTAL_W-1:0] dec_elems_flat_w;
  always_comb begin
    for (int c = 0; c < NUM_CLUSTERS; c++)
      dec_elems_flat_w[c*512 +: 512] = cl_dec_elems_w[c];
  end


  // v45 Lossless 0-Cycle 6-bit -> 8-bit Up-Cast Functions (TCDM 8b Aligned, Zero Extra MAC!)
  function automatic logic [7:0] mxfp6_e2m3_to_e4m3(input logic [5:0] v6);
    logic       s;
    logic [1:0] e2;
    logic [2:0] m3;
    logic [3:0] e4;
    s  = v6[5];
    e2 = v6[4:3];
    m3 = v6[2:0];
    if (e2 == 2'd0 && m3 == 3'd0) return {s, 7'd0};
    // E2M3 (bias=1) -> E4M3 (bias=7): normal exp +6; subnormal maps cleanly to e4=6
    e4 = (e2 == 2'd0) ? 4'd6 : ({2'b00, e2} + 4'd6);
    return {s, e4, m3};
  endfunction

  function automatic logic [7:0] mxfp6_e3m2_to_e5m2(input logic [5:0] v6);
    logic       s;
    logic [2:0] e3;
    logic [1:0] m2;
    logic [4:0] e5;
    s  = v6[5];
    e3 = v6[4:2];
    m2 = v6[1:0];
    if (e3 == 3'd0 && m2 == 2'd0) return {s, 7'd0};
    // E3M2 (bias=3) -> E5M2 (bias=15): normal exp +12; subnormal maps cleanly to e5=12
    e5 = (e3 == 3'd0) ? 5'd12 : ({2'b00, e3} + 5'd12);
    return {s, e5, m2};
  endfunction

  // Layer 3 Optional Dense Packer (pack_mode_i=1: 4b/8b dense pack + 6b->8b lossless up-cast)
  logic [DEC_TOTAL_W-1:0] dec_packed_w;
  always_comb begin
    dec_packed_w = dec_elems_flat_w;
    if (pack_mode_i) begin
      dec_packed_w = '0;
      for (int c = 0; c < NUM_CLUSTERS; c++) begin
        if (fmt_sel_i == 4'd0 || fmt_sel_i == 4'd6) begin
          // 4-bit dense pack (32 elems -> 128b per cluster)
          for (int e = 0; e < 32; e++)
            dec_packed_w[c*128 + e*4 +: 4] = cl_dec_elems_w[c][e*16 +: 4];
        end else if (fmt_sel_i == 4'd3 || fmt_sel_i == 4'd4 || fmt_sel_i == 4'd5 || fmt_sel_i == 4'd7) begin
          // 8-bit dense pack (32 elems -> 256b per cluster)
          for (int e = 0; e < 32; e++)
            dec_packed_w[c*256 + e*8 +: 8] = cl_dec_elems_w[c][e*16 +: 8];
        end else if (fmt_sel_i == 4'd1) begin
          // v45 Lossless 6b->8b Up-Cast: MXFP6_E3M2 -> MXFP8_E5M2 (256b/cluster)
          for (int e = 0; e < 32; e++)
            dec_packed_w[c*256 + e*8 +: 8] = mxfp6_e3m2_to_e5m2(cl_dec_elems_w[c][e*16 +: 6]);
        end else if (fmt_sel_i == 4'd2) begin
          // v45 Lossless 6b->8b Up-Cast: MXFP6_E2M3 -> MXFP8_E4M3 (256b/cluster)
          for (int e = 0; e < 32; e++)
            dec_packed_w[c*256 + e*8 +: 8] = mxfp6_e2m3_to_e4m3(cl_dec_elems_w[c][e*16 +: 6]);
        end else if (fmt_sel_i == 4'd11) begin
          // v45 Lossless 6b->8b Up-Cast: BLK_ZP_INT6 -> INT8 (256b/cluster)
          for (int e = 0; e < 32; e++)
            dec_packed_w[c*256 + e*8 +: 8] = {2'b00, cl_dec_elems_w[c][e*16 +: 6]};
        end else begin
          dec_packed_w[c*512 +: 512] = cl_dec_elems_w[c];
        end
      end
    end
  end

  logic [OUT_W-1:0] bypass_data_w;
  logic [OUT_W-1:0] dec_data_sized_w;
  always_comb begin
    bypass_data_w                   = '0;
    bypass_data_w[MIN_BYP_W-1:0]    = in_data_i[MIN_BYP_W-1:0];
    dec_data_sized_w                = '0;
    dec_data_sized_w[MIN_DEC_W-1:0] = dec_packed_w[MIN_DEC_W-1:0];
  end

  assign meta_in_ready_o = cl_meta_ready_w[0];
  assign in_ready_o      = dec_en_i ? (!tile_start_w && all_cl_tready_w && all_cl_ofifo_rdy) : out_ready_i;
  assign out_valid_o     = dec_en_i ? all_cl_out_valid : in_valid_i;
  assign out_data_o      = dec_en_i ? dec_data_sized_w : bypass_data_w;
  assign scale_valid_o   = dec_en_i && split_scale_en_i && all_cl_out_valid;
  assign scale_word_o    = {4{cl_dec_meta_w[0]}};

  logic [31:0] in_beats_q, dec_beats_q;
  assign perf_in_beats_o  = in_beats_q;
  assign perf_dec_beats_o = dec_beats_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      tile_armed_q <= 1'b0;
      in_beats_q   <= 32'd0;
      dec_beats_q  <= 32'd0;
    end else if (flush_i) begin
      tile_armed_q <= dec_en_i;
    end else begin
      if (tile_start_w)
        tile_armed_q <= 1'b1;
      else if (!dec_en_i || !any_cl_busy_w)
        tile_armed_q <= 1'b0;

      if (dec_en_i && s_axis_tvalid_w && all_cl_tready_w)
        in_beats_q <= in_beats_q + 32'd1;
      if (dec_en_i && all_cl_out_valid && out_ready_i)
        dec_beats_q <= dec_beats_q + 32'd1;
    end
  end

endmodule
