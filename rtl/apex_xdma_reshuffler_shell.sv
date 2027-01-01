// =============================================================================
// APEX-SNAX xDMA Shell v20 (4-Deep Shadow-FIFO + 11-Fmt Dec + iDMA AXI4 Mover)
// -----------------------------------------------------------------------------
// Retains 100% of APEX xDMA strengths (4-Deep FIFO, 11-Fmt Decompressor,
// 2D Transpose Macro Reshuffler, Scale SRAM split, Direct GEMM Port B Bypass)
// AND integrates an iDMA-grade AXI4 Burst Mover (4KB auto-split, 2D stride,
// bidirectional L2->L1 Read Burst and L1->L2 Writeback Burst).
//
// MMIO Map (Base 0x0010_2000):
//   0x00: SRC_L2_ADDR      0x04: DST_L1_ADDR       0x08: NUM_BEATS
//   0x0C: DST_STRIDE       0x10: DST_SCALE_ADDR    0x18: CTRL:
//         [1:0]=macro_mode, [4:2]=elem_w, [5]=mxfp_dec_en, [9:6]=dec_fmt_sel,
//         [10]=split_scale_en, [11]=axi_mode_en (0:Stream, 1:AXI4 Burst Mover),
//         [12]=axi_dir (0:L2->L1 Read+Dec+Reshuffle, 1:L1->L2 Writeback)
//   0x20: CMD_CTRL         (bit0=PUSH_CMD, bit1=SOFT_RESET, bit2=PUSH_AND_RESET_SHADOW)
//   0x24: STATUS           (bit0=sys_busy, [10:1]=active_cfg, bit12=can_push, [15:13]=qcnt)
//   0x28: PERF_DEC_BEATS   0x2C: PERF_IN_BEATS
//   0x30: DEC_CFG_PUSH     ([22:16]=cfg_waddr 0..95, [15:0]=cfg_wdata)
//   0x34: DEC_CTRL_EXT     ([17]=pack_mode, [16]=bypass_codec, [15:8]=base_val, [7:0]=num_blocks)
//   0x38: DEC_META_PUSH    ([7:0]=meta_in_byte -> Path B delta FIFO)
//   0x3C: AXI_SRC_STRIDE   (2D L2 stride in bytes for AXI4 Burst Mover)
//   0x40: AXI_NUM_REPS     (2D repetition count for AXI4 Burst Mover, default 1)
//   0x44: PERF_AXI_RD_BURSTS (RO)
//   0x48: PERF_AXI_WR_BURSTS (RO)
//   0x4C: PERF_4KB_SPLITS    (RO)
// =============================================================================
module apex_xdma_reshuffler_shell
  import apex_hybrid_cfg_pkg::*;
#(
  parameter int unsigned L2_W            = APEX_XDMA_L2_BITS,
  parameter int unsigned TCDM_W          = APEX_XDMA_TCDM_BITS,
  parameter int unsigned ADDR_W          = 32,
  parameter int unsigned CMD_QUEUE_DEPTH = 4,
  parameter int unsigned AXI_ID_W        = 4,
  parameter int unsigned AXI_MAX_BURST   = 16,
  parameter bit          DEC_EN          = APEX_XDMA_DEC_EN,
  parameter bit          MACRO_RESHUF_EN = APEX_XDMA_MACRO_EN,
  parameter bit          DUAL_CH_RW_EN     = APEX_XDMA_DUAL_CH_EN,
  parameter bit          SOA_META_SPLIT_EN = 1'b1 // v46 Single-Burst Co-located SoA Meta Header Split
)(
  input  logic                clk_i,
  input  logic                rst_ni,

  input  logic                reg_req_i,
  input  logic                reg_we_i,
  input  logic [7:0]          reg_addr_i,
  input  logic [31:0]         reg_wdata_i,
  output logic                reg_gnt_o,
  output logic                reg_rvalid_o,
  output logic [31:0]         reg_rdata_o,

  // Legacy Direct L2 Stream Port (active when axi_mode_en == 0)
  input  logic                l2_rx_valid_i,
  output logic                l2_rx_ready_o,
  input  logic [L2_W-1:0]     l2_rx_data_i,

  // L1 TCDM / Direct GEMM Port B Interface (Bidirectional in v20)
  output logic                tcdm_tx_valid_o,
  input  logic                tcdm_tx_ready_i,
  output logic                tcdm_tx_we_o,       // 1: L2->L1 Write, 0: L1->L2 Read
  output logic [ADDR_W-1:0]   tcdm_tx_addr_o,
  output logic [TCDM_W-1:0]   tcdm_tx_data_o,
  input  logic [TCDM_W-1:0]   tcdm_rx_rdata_i,
  input  logic                tcdm_rx_rvalid_i,

  output logic                scale_tx_valid_o,
  output logic [ADDR_W-1:0]   scale_tx_addr_o,
  output logic [31:0]         scale_tx_word_o,

  // iDMA-Grade AXI4 Wide Master Port (active when axi_mode_en == 1)
  output logic                m_axi_arvalid_o,
  input  logic                m_axi_arready_i,
  output logic [AXI_ID_W-1:0] m_axi_arid_o,
  output logic [ADDR_W-1:0]   m_axi_araddr_o,
  output logic [7:0]          m_axi_arlen_o,
  output logic [2:0]          m_axi_arsize_o,
  output logic [1:0]          m_axi_arburst_o,

  input  logic                m_axi_rvalid_i,
  output logic                m_axi_rready_o,
  input  logic [L2_W-1:0]     m_axi_rdata_i,
  input  logic                m_axi_rlast_i,

  output logic                m_axi_awvalid_o,
  input  logic                m_axi_awready_i,
  output logic [AXI_ID_W-1:0] m_axi_awid_o,
  output logic [ADDR_W-1:0]   m_axi_awaddr_o,
  output logic [7:0]          m_axi_awlen_o,
  output logic [2:0]          m_axi_awsize_o,
  output logic [1:0]          m_axi_awburst_o,

  output logic                m_axi_wvalid_o,
  input  logic                m_axi_wready_i,
  output logic [L2_W-1:0]     m_axi_wdata_o,
  output logic [L2_W/8-1:0]   m_axi_wstrb_o,
  output logic                m_axi_wlast_o,

  input  logic                m_axi_bvalid_i,
  output logic                m_axi_bready_o,

  output logic                busy_o,
  output logic                evt_done_irq_o,
  output logic                fifo_space_o,
  output logic                byp_gemm_en_o,
  output logic                byp_wide_valid_o,
  output logic [1023:0]       byp_wide_data_o,
  input  logic [3:0]          evt_irq_vec_i
);

  localparam int unsigned LINE_B    = TCDM_W / 8;
  localparam int unsigned EFF_DEPTH = (CMD_QUEUE_DEPTH < 1) ? 1 : CMD_QUEUE_DEPTH;
  localparam int unsigned PTR_W     = (EFF_DEPTH > 1) ? $clog2(EFF_DEPTH) : 1;
  localparam int unsigned CNT_W     = $clog2(EFF_DEPTH + 1);

  typedef struct packed {
    logic [ADDR_W-1:0] src_l2;
    logic [ADDR_W-1:0] dst_l1;
    logic [ADDR_W-1:0] dst_scale;
    logic [15:0]       num_beats;
    logic [15:0]       dst_stride;
    logic [15:0]       src_stride;
    logic [15:0]       num_reps;
    logic [1:0]        macro_mode;
    logic [2:0]        macro_elem_w;
    logic              mxfp_dec_en;
    logic [3:0]        dec_fmt_sel;
    logic              split_scale_en;
    logic              axi_mode_en;
    logic              axi_dir;
    logic              byp_gemm_en;
    logic              pack_mode;
    logic              bypass_codec;
    logic [7:0]        base_val;
    logic [7:0]        num_blocks;
  } apex_xdma_desc_t;

  function automatic apex_xdma_desc_t xdma_default_desc();
    apex_xdma_desc_t d;
    d = '0;
    d.dst_scale      = 32'h000E_0000;
    d.dst_stride     = LINE_B[15:0];
    d.src_stride     = 16'd0;
    d.num_reps       = 16'd1;
    d.macro_mode     = 2'd0;
    d.macro_elem_w   = 3'd2;
    d.mxfp_dec_en    = 1'b0;
    d.dec_fmt_sel    = 4'd0;
    d.split_scale_en = 1'b1;
    d.axi_mode_en    = 1'b0;
    d.axi_dir        = 1'b0;
    d.byp_gemm_en    = 1'b0;
    d.pack_mode      = 1'b0;
    d.bypass_codec   = 1'b0;
    d.base_val       = 8'd127;
    d.num_blocks     = 8'd255;
    return d;
  endfunction

  // Shadow staging descriptor + 4-deep Command FIFO + Active execution descriptor
  apex_xdma_desc_t   shadow_q, act_q;
  apex_xdma_desc_t   fifo_mem_q  [0:EFF_DEPTH-1];
  logic [3:0]        fifo_wait_q [0:EFF_DEPTH-1];
  logic [3:0]        evt_seen_q;
  logic [PTR_W-1:0]  wr_ptr_q, rd_ptr_q;
  logic [CNT_W-1:0]  cnt_q;

  logic [ADDR_W-1:0] cur_dst_q, cur_scale_q;
  logic [15:0]       rem_tx_beats_q;
  logic [15:0]       wb_rem_rd_reqs_q;
  logic              run_q, done_pulse_q, rvalid_q, start_pulse_q, chain_no_flush_q;
  logic [31:0]       rdata_q, perf_in_beats, perf_dec_beats;

  // Codebook & Path-B Metadata CSR registers
  logic              cfg_we_q;
  logic [6:0]        cfg_waddr_q;
  logic [15:0]       cfg_wdata_q;
  logic              meta_fifo_push_q, soft_rst_flush_q;
  logic [7:0]        meta_fifo_wdata_q;

  logic              meta_fifo_valid, meta_in_ready, meta_fifo_in_ready_unused;
  logic [7:0]        meta_fifo_rdata;

  // AXI4 Burst Mover signals
  logic              axi_cmd_ready, axi_busy, axi_done;
  logic              axi_rd_valid, axi_rd_ready;
  logic [L2_W-1:0]   axi_rd_data;
  logic              wb_fifo_in_ready, wb_fifo_out_valid, wb_fifo_out_ready;
  logic [TCDM_W-1:0] wb_fifo_out_data;
  logic [L2_W-1:0]   axi_wr_stream_data;
  logic [31:0]       perf_axi_rd_bursts, perf_axi_wr_bursts, perf_4kb_splits;

  wire is_axi_wb   = run_q && act_q.axi_mode_en && act_q.axi_dir;
  wire is_axi_rd   = run_q && act_q.axi_mode_en && !act_q.axi_dir;
  wire is_l2_to_l1 = run_q && (!act_q.axi_mode_en || !act_q.axi_dir);

  wire fifo_empty  = (cnt_q == CNT_W'(0));
  wire fifo_full   = (cnt_q == CNT_W'(EFF_DEPTH));
  wire do_soft_rst = reg_req_i && reg_we_i && (reg_addr_i == 8'h20) && reg_wdata_i[1];
  wire head_evt_met = ((fifo_wait_q[rd_ptr_q] & ~(evt_seen_q | evt_irq_vec_i)) == 4'b0000);
  wire last_beat_fin = is_l2_to_l1 && tcdm_tx_valid_o && tcdm_tx_ready_i && (rem_tx_beats_q == 16'd1);
  wire do_pop       = !do_soft_rst && (!run_q || last_beat_fin) && !axi_busy && !fifo_empty && head_evt_met;
  wire can_push    = !fifo_full || do_pop;
  wire do_push     = !do_soft_rst && reg_req_i && reg_we_i && (reg_addr_i == 8'h20) &&
                     (reg_wdata_i[0] || reg_wdata_i[2]) && can_push && (shadow_q.num_beats != 16'd0);
  wire do_push_rst = do_push && reg_wdata_i[2];
  wire sys_busy    = run_q || axi_busy || !fifo_empty;
  wire [2:0] qcnt3 = cnt_q[2:0];

  assign reg_gnt_o      = reg_req_i;
  assign reg_rvalid_o   = rvalid_q;
  assign reg_rdata_o    = rdata_q;
  assign busy_o         = sys_busy;
  assign fifo_space_o   = can_push;
  assign evt_done_irq_o = done_pulse_q;

  // Integrated iDMA-Grade AXI4 Burst Mover
  localparam int unsigned WB_MIN_W = (L2_W < TCDM_W) ? L2_W : TCDM_W;
  always_comb begin
    axi_wr_stream_data = '0;
    axi_wr_stream_data[WB_MIN_W-1:0] = wb_fifo_out_data[WB_MIN_W-1:0];
  end

  apex_xdma_axi4_burst_mover #(
    .DATA_W        ( L2_W          ),
    .ADDR_W        ( ADDR_W        ),
    .AXI_ID_W      ( AXI_ID_W      ),
    .MAX_BURST_LEN ( AXI_MAX_BURST )
  ) u_axi4_burst_mover (
    .clk_i                ( clk_i                                  ),
    .rst_ni               ( rst_ni                                 ),
    .flush_i              ( soft_rst_flush_q                       ),
    .cmd_valid_i          ( start_pulse_q && act_q.axi_mode_en     ),
    .cmd_ready_o          ( axi_cmd_ready                          ),
    .cmd_dir_i            ( act_q.axi_dir                          ),
    .cmd_l2_addr_i        ( act_q.src_l2                           ),
    .cmd_num_beats_i      ( act_q.num_beats                        ),
    .cmd_stride_b_i       ( act_q.src_stride                       ),
    .cmd_num_reps_i       ( act_q.num_reps                         ),
    .busy_o               ( axi_busy                               ),
    .done_o               ( axi_done                               ),
    .rd_stream_valid_o    ( axi_rd_valid                           ),
    .rd_stream_ready_i    ( axi_rd_ready                           ),
    .rd_stream_data_o     ( axi_rd_data                            ),
    .wr_stream_valid_i    ( wb_fifo_out_valid                      ),
    .wr_stream_ready_o    ( wb_fifo_out_ready                      ),
    .wr_stream_data_i     ( axi_wr_stream_data                     ),
    .m_axi_arvalid_o      ( m_axi_arvalid_o                        ),
    .m_axi_arready_i      ( m_axi_arready_i                        ),
    .m_axi_arid_o         ( m_axi_arid_o                           ),
    .m_axi_araddr_o       ( m_axi_araddr_o                         ),
    .m_axi_arlen_o        ( m_axi_arlen_o                          ),
    .m_axi_arsize_o       ( m_axi_arsize_o                         ),
    .m_axi_arburst_o      ( m_axi_arburst_o                        ),
    .m_axi_rvalid_i       ( m_axi_rvalid_i                         ),
    .m_axi_rready_o       ( m_axi_rready_o                         ),
    .m_axi_rdata_i        ( m_axi_rdata_i                          ),
    .m_axi_rlast_i        ( m_axi_rlast_i                          ),
    .m_axi_awvalid_o      ( m_axi_awvalid_o                        ),
    .m_axi_awready_i      ( m_axi_awready_i                        ),
    .m_axi_awid_o         ( m_axi_awid_o                           ),
    .m_axi_awaddr_o       ( m_axi_awaddr_o                         ),
    .m_axi_awlen_o        ( m_axi_awlen_o                          ),
    .m_axi_awsize_o       ( m_axi_awsize_o                         ),
    .m_axi_awburst_o      ( m_axi_awburst_o                        ),
    .m_axi_wvalid_o       ( m_axi_wvalid_o                         ),
    .m_axi_wready_i       ( m_axi_wready_i                         ),
    .m_axi_wdata_o        ( m_axi_wdata_o                          ),
    .m_axi_wstrb_o        ( m_axi_wstrb_o                          ),
    .m_axi_wlast_o        ( m_axi_wlast_o                          ),
    .m_axi_bvalid_i       ( m_axi_bvalid_i                         ),
    .m_axi_bready_o       ( m_axi_bready_o                         ),
    .perf_axi_rd_bursts_o ( perf_axi_rd_bursts                     ),
    .perf_axi_wr_bursts_o ( perf_axi_wr_bursts                     ),
    .perf_4kb_splits_o    ( perf_4kb_splits                        )
  );

  // Writeback FIFO (8-deep 1R1W RF/SRAM FWFT, read-enable gated)
  apex_fifo_rf_1r1w #(
    .DATA_W ( TCDM_W ),
    .DEPTH  ( 8      )
  ) u_wb_fifo (
    .clk_i      ( clk_i                         ),
    .rst_ni     ( rst_ni                        ),
    .flush_i    ( soft_rst_flush_q              ),
    .wr_valid_i ( is_axi_wb && tcdm_rx_rvalid_i ),
    .wr_ready_o ( wb_fifo_in_ready              ),
    .wr_data_i  ( tcdm_rx_rdata_i               ),
    .rd_valid_o ( wb_fifo_out_valid             ),
    .rd_ready_i ( wb_fifo_out_ready             ),
    .rd_data_o  ( wb_fifo_out_data              )
  );

  // Path-B Metadata Delta FIFO (16-deep)
  elastic_fifo #(.WIDTH(8), .ADDR_W(4)) u_meta_fifo (
    .clk       ( clk_i             ),
    .rst_n     ( rst_ni            ),
    .flush     ( soft_rst_flush_q  ),
    .in_valid  ( meta_fifo_push_q  ),
    .in_ready  ( meta_fifo_in_ready_unused ),
    .in_data   ( meta_fifo_wdata_q ),
    .out_valid ( meta_fifo_valid   ),
    .out_ready ( meta_in_ready     ),
    .out_data  ( meta_fifo_rdata   )
  );

  // Mux L2 input stream: Legacy direct stream vs AXI4 Burst Mover read stream
  logic            pipe_in_valid;
  logic [L2_W-1:0] pipe_in_data;
  assign pipe_in_valid = is_axi_rd ? axi_rd_valid : (is_l2_to_l1 && l2_rx_valid_i);
  assign pipe_in_data  = is_axi_rd ? axi_rd_data  : l2_rx_data_i;

  // Stage 1: Built-in 11-Format Inline MXFP Decompressor (v2.1 AXI Cluster)
  logic              dec_out_valid, dec_in_ready, macro_in_ready;
  logic [TCDM_W-1:0] dec_out_data;
  logic              dec_byp_out_valid;
  logic [1023:0]     dec_byp_out_data;
  logic              dec_scale_valid;
  logic [31:0]       dec_scale_word;

  generate
    if (DEC_EN) begin : gen_xdma_dec
      apex_mxfp11_decompressor #(
        .IN_W(L2_W), .OUT_W(TCDM_W), .BYP_W(1024), .NUM_WAYS(APEX_XDMA_DEC_WAYS)
      ) u_mxfp11_dec (
        .clk_i            ( clk_i                                           ),
        .rst_ni           ( rst_ni                                          ),
        .flush_i          ( (start_pulse_q && !chain_no_flush_q) || soft_rst_flush_q ),
        .dec_en_i         ( act_q.mxfp_dec_en                               ),
        .fmt_sel_i        ( act_q.dec_fmt_sel                               ),
        .split_scale_en_i ( act_q.split_scale_en && APEX_XDMA_SPLIT_SCALE_EN),
        .in_valid_i       ( pipe_in_valid                                   ),
        .in_ready_o       ( dec_in_ready                                    ),
        .in_data_i        ( pipe_in_data                                    ),
        .out_valid_o      ( dec_out_valid                                   ),
        .out_ready_i      ( macro_in_ready                                  ),
        .out_data_o       ( dec_out_data                                    ),
        .byp_out_valid_o  ( dec_byp_out_valid                               ),
        .byp_out_ready_i  ( 1'b1                                            ),
        .byp_out_data_o   ( dec_byp_out_data                                ),
        .scale_valid_o    ( dec_scale_valid                                 ),
        .scale_word_o     ( dec_scale_word                                  ),
        .perf_in_beats_o  ( perf_in_beats                                   ),
        .perf_dec_beats_o ( perf_dec_beats                                  ),
        .cfg_we_i         ( cfg_we_q                                        ),
        .cfg_waddr_i      ( cfg_waddr_q                                     ),
        .cfg_wdata_i      ( cfg_wdata_q                                     ),
        .bypass_codec_i   ( act_q.bypass_codec                              ),
        .pack_mode_i      ( act_q.pack_mode                                 ),
        .base_val_i       ( act_q.base_val                                  ),
        .num_blocks_i     ( act_q.num_blocks                                ),
        .meta_in_valid_i  ( 1'b1                                            ),
        .meta_in_ready_o  ( meta_in_ready                                   ),
        .meta_in_byte_i   ( meta_fifo_valid ? meta_fifo_rdata : 8'd0        )
      );
    end else begin : gen_xdma_dec_bypass
      localparam int unsigned MIN_W_X = (L2_W < TCDM_W) ? L2_W : TCDM_W;
      assign dec_in_ready    = macro_in_ready;
      assign dec_out_valid   = pipe_in_valid;
      always_comb begin
        dec_out_data = '0;
        dec_out_data[MIN_W_X-1:0] = pipe_in_data[MIN_W_X-1:0];
      end
      assign dec_scale_valid = 1'b0;
      assign dec_scale_word  = 32'd0;
      assign dec_byp_out_valid = 1'b0;
      assign dec_byp_out_data  = 1024'd0;
      assign perf_in_beats   = 32'd0;
      assign perf_dec_beats  = 32'd0;
      assign meta_in_ready   = 1'b0;
    end
  endgenerate

  assign byp_wide_valid_o = dec_byp_out_valid && is_l2_to_l1;
  assign byp_wide_data_o  = dec_byp_out_data;

  // Stage 2: Dedicated Macro Reshuffler (Config-Driven)
  logic              macro_out_valid;
  logic [TCDM_W-1:0] macro_out_data;

  generate
    if (MACRO_RESHUF_EN) begin : gen_xdma_macro
      apex_macro_reshuffler #(
        .DATA_W(TCDM_W), .TILE_BEATS(APEX_MACRO_TRANSPOSE_BEATS)
      ) u_macro_reshuffler (
        .clk_i(clk_i), .rst_ni(rst_ni),
        .elem_width_i(act_q.macro_elem_w),
        .mode_i(act_q.macro_mode),
        .in_valid_i(is_l2_to_l1 && dec_out_valid),
        .in_ready_o(macro_in_ready),
        .in_data_i(dec_out_data),
        .out_valid_o(macro_out_valid),
        .out_ready_i(tcdm_tx_ready_i),
        .out_data_o(macro_out_data)
      );
    end else begin : gen_xdma_macro_bypass
      assign macro_in_ready  = tcdm_tx_ready_i;
      assign macro_out_valid = is_l2_to_l1 && dec_out_valid;
      assign macro_out_data  = dec_out_data;
    end
  endgenerate

  // Backpressure routing
  assign l2_rx_ready_o    = is_l2_to_l1 && !act_q.axi_mode_en && dec_in_ready;
  assign axi_rd_ready     = is_axi_rd && dec_in_ready;

  // TCDM Port 4 Mux: L2->L1 Write vs L1->L2 Writeback Read
  wire wb_rd_req = is_axi_wb && (wb_rem_rd_reqs_q != 16'd0) && wb_fifo_in_ready;
  assign tcdm_tx_valid_o  = is_axi_wb ? wb_rd_req : (is_l2_to_l1 && macro_out_valid);
  assign tcdm_tx_we_o     = !is_axi_wb;
  assign tcdm_tx_addr_o   = cur_dst_q;
  assign tcdm_tx_data_o   = macro_out_data;
  assign scale_tx_valid_o = is_l2_to_l1 && dec_scale_valid;
  assign scale_tx_addr_o  = cur_scale_q;
  assign scale_tx_word_o  = dec_scale_word;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      shadow_q          <= xdma_default_desc();
      act_q             <= xdma_default_desc();
      for (int i = 0; i < EFF_DEPTH; i++) begin
        fifo_mem_q[i]  <= '0;
        fifo_wait_q[i] <= 4'b0000;
      end
      evt_seen_q <= 4'b0000;
      wr_ptr_q          <= '0;
      rd_ptr_q          <= '0;
      cnt_q             <= '0;
      cur_dst_q         <= '0;
      cur_scale_q       <= 32'h000E_0000;
      rem_tx_beats_q    <= 16'd0;
      wb_rem_rd_reqs_q  <= 16'd0;
      run_q             <= 1'b0;
      done_pulse_q      <= 1'b0;
      start_pulse_q     <= 1'b0;
      chain_no_flush_q  <= 1'b0;
      soft_rst_flush_q  <= 1'b0;
      rvalid_q          <= 1'b0;
      rdata_q           <= 32'd0;
      cfg_we_q          <= 1'b0;
      cfg_waddr_q       <= 7'd0;
      cfg_wdata_q       <= 16'd0;
      meta_fifo_push_q  <= 1'b0;
      meta_fifo_wdata_q <= 8'd0;
    end else begin
      rvalid_q          <= reg_req_i && reg_gnt_o;
      done_pulse_q      <= 1'b0;
      start_pulse_q     <= 1'b0;
      chain_no_flush_q  <= 1'b0;
      soft_rst_flush_q  <= 1'b0;
      cfg_we_q          <= 1'b0;
      meta_fifo_push_q  <= 1'b0;

      if (do_soft_rst) begin
        shadow_q         <= xdma_default_desc();
        act_q            <= xdma_default_desc();
        wr_ptr_q         <= '0;
        rd_ptr_q         <= '0;
        cnt_q            <= '0;
        run_q            <= 1'b0;
        rem_tx_beats_q   <= 16'd0;
        wb_rem_rd_reqs_q <= 16'd0;
        soft_rst_flush_q <= 1'b1;
        evt_seen_q       <= 4'b0000;
      end else begin
        // Active transfer progress
        if (is_axi_wb) begin
          if (wb_rd_req && tcdm_tx_ready_i) begin
            cur_dst_q        <= cur_dst_q + {16'd0, act_q.dst_stride};
            wb_rem_rd_reqs_q <= wb_rem_rd_reqs_q - 16'd1;
          end
          if (axi_done) begin
            run_q            <= 1'b0;
            wb_rem_rd_reqs_q <= 16'd0;
            done_pulse_q     <= 1'b1;
          end
        end else if (is_l2_to_l1) begin
          if (tcdm_tx_valid_o && tcdm_tx_ready_i) begin
            cur_dst_q <= cur_dst_q + {16'd0, act_q.dst_stride};
            if (rem_tx_beats_q == 16'd1) begin
              run_q          <= 1'b0;
              rem_tx_beats_q <= 16'd0;
              done_pulse_q   <= 1'b1;
            end else begin
              rem_tx_beats_q <= rem_tx_beats_q - 16'd1;
            end
          end
          if (dec_scale_valid) cur_scale_q <= cur_scale_q + 32'd4;
        end

        // Command FIFO Push / Pop
        if (do_push) begin
          fifo_mem_q[wr_ptr_q]  <= shadow_q;
          fifo_wait_q[wr_ptr_q] <= reg_wdata_i[11:8];
          if (EFF_DEPTH > 1) wr_ptr_q <= wr_ptr_q + PTR_W'(1);
          if (do_push_rst) shadow_q <= xdma_default_desc();
        end
        if (!do_pop) evt_seen_q <= evt_seen_q | evt_irq_vec_i;
        if (do_pop) begin
          automatic logic [15:0] pop_reps;
          automatic logic [15:0] total_beats;
          evt_seen_q <= 4'b0000;
          pop_reps         = (fifo_mem_q[rd_ptr_q].num_reps == 16'd0) ? 16'd1 : fifo_mem_q[rd_ptr_q].num_reps;
          total_beats      = fifo_mem_q[rd_ptr_q].axi_mode_en
                             ? (fifo_mem_q[rd_ptr_q].num_beats * pop_reps)
                             : fifo_mem_q[rd_ptr_q].num_beats;
          act_q            <= fifo_mem_q[rd_ptr_q];
          cur_dst_q        <= fifo_mem_q[rd_ptr_q].dst_l1;
          cur_scale_q      <= fifo_mem_q[rd_ptr_q].dst_scale;
          rem_tx_beats_q   <= total_beats;
          wb_rem_rd_reqs_q <= total_beats;
          run_q            <= 1'b1;
          start_pulse_q    <= 1'b1;
          chain_no_flush_q <= last_beat_fin && act_q.byp_gemm_en &&
                              fifo_mem_q[rd_ptr_q].byp_gemm_en &&
                              (act_q.dec_fmt_sel == fifo_mem_q[rd_ptr_q].dec_fmt_sel);
          if (EFF_DEPTH > 1) rd_ptr_q <= rd_ptr_q + PTR_W'(1);
        end
        unique case ({do_push, do_pop})
          2'b10:   cnt_q <= cnt_q + CNT_W'(1);
          2'b01:   cnt_q <= cnt_q - CNT_W'(1);
          default: cnt_q <= cnt_q;
        endcase

        // MMIO Writes -> Shadow Staging Registers
        if (reg_req_i && reg_we_i) begin
          unique case (reg_addr_i)
            8'h00: shadow_q.src_l2     <= reg_wdata_i;
            8'h04: shadow_q.dst_l1     <= reg_wdata_i;
            8'h08: shadow_q.num_beats  <= reg_wdata_i[15:0];
            8'h0C: shadow_q.dst_stride <= reg_wdata_i[15:0];
            8'h10: shadow_q.dst_scale  <= reg_wdata_i;
            8'h18: begin
              shadow_q.macro_mode     <= reg_wdata_i[1:0];
              shadow_q.macro_elem_w   <= reg_wdata_i[4:2];
              shadow_q.mxfp_dec_en    <= reg_wdata_i[5];
              shadow_q.dec_fmt_sel    <= reg_wdata_i[9:6];
              shadow_q.split_scale_en <= reg_wdata_i[10];
              shadow_q.axi_mode_en    <= reg_wdata_i[11];
              shadow_q.axi_dir        <= reg_wdata_i[12];
              shadow_q.byp_gemm_en    <= reg_wdata_i[13];
            end
            8'h20: ; // handled by do_push / do_soft_rst
            8'h30: begin
              cfg_we_q    <= 1'b1;
              cfg_waddr_q <= reg_wdata_i[22:16];
              cfg_wdata_q <= reg_wdata_i[15:0];
            end
            8'h34: begin
              shadow_q.pack_mode    <= reg_wdata_i[17];
              shadow_q.bypass_codec <= reg_wdata_i[16];
              shadow_q.base_val     <= reg_wdata_i[15:8];
              shadow_q.num_blocks   <= reg_wdata_i[7:0];
            end
            8'h38: begin
              meta_fifo_push_q  <= 1'b1;
              meta_fifo_wdata_q <= reg_wdata_i[7:0];
            end
            8'h3C: shadow_q.src_stride <= reg_wdata_i[15:0];
            8'h40: shadow_q.num_reps   <= reg_wdata_i[15:0];
            default: ;
          endcase
        end else if (reg_req_i && !reg_we_i) begin
          unique case (reg_addr_i)
            8'h24: rdata_q <= {16'd0, qcnt3, can_push,
                               act_q.split_scale_en, act_q.dec_fmt_sel, act_q.mxfp_dec_en,
                               act_q.macro_elem_w, act_q.macro_mode, sys_busy};
            8'h28: rdata_q <= perf_dec_beats;
            8'h2C: rdata_q <= perf_in_beats;
            8'h34: rdata_q <= {14'd0, shadow_q.pack_mode, shadow_q.bypass_codec,
                               shadow_q.base_val, shadow_q.num_blocks};
            8'h44: rdata_q <= perf_axi_rd_bursts;
            8'h48: rdata_q <= perf_axi_wr_bursts;
            8'h4C: rdata_q <= perf_4kb_splits;
            default: rdata_q <= 32'd0;
          endcase
        end
      end
    end
  end

  assign byp_gemm_en_o = run_q && act_q.byp_gemm_en;

endmodule
