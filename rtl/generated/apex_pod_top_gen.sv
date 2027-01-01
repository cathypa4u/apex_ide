// =============================================================================
// AUTO-GENERATED from configs/system_1pod_lp6_256g.yaml (apex_sys_1pod_lp6_256g v51.0.0) — DO NOT EDIT
// APEX-LLM v64 Pod Top: 2x2 = 4 Tiles
//   Intra-Pod NoC  : SYNC_XBAR (DATA_W=512b, Narrow=32b)
//   Ext-NoC Bridge : Unified TeraNoC Boundary (CDC=1 + DRAM_Remap=3, CH=4)
//   (Identical external NoC contract for both SYNC_XBAR and FLOONOC_MESH!)
// =============================================================================
module apex_pod_top_gen
  import apex_hybrid_cfg_pkg::*;
#(
  parameter int unsigned POD_ID          = 0,
  parameter int unsigned POD_ROWS        = 2,
  parameter int unsigned POD_COLS        = 2,
  parameter int unsigned N_TILES         = POD_ROWS * POD_COLS,
  parameter int unsigned DATA_W          = 512,
  parameter bit          INTERPOD_CDC_EN = 1'b1,
  parameter int unsigned DRAM_REMAP_MODE = 3,
  parameter int unsigned DRAM_NUM_CH     = 4
)(
  input  logic                                    clk_i,
  input  logic                                    rst_ni,
  input  logic [31:0]                             boot_addr_i,

  // Narrow Instruction / ROData Fabric Ports (per tile)
  output logic [N_TILES-1:0]                      tile_instr_req_o,
  input  logic [N_TILES-1:0]                      tile_instr_gnt_i,
  input  logic [N_TILES-1:0]                      tile_instr_rvalid_i,
  output logic [N_TILES-1:0][31:0]                tile_instr_addr_o,
  input  logic [N_TILES-1:0][31:0]                tile_instr_rdata_i,
  output logic [N_TILES-1:0][31:0]                tile_rodata_addr_o,
  input  logic [N_TILES-1:0][31:0]                tile_rodata_rdata_i,

  // Pod Asymmetric Dual-Plane NoC Injection Ports (from external System NoC)
  input  logic                                    wgt_inj_valid_i,
  output logic                                    wgt_inj_ready_o,
  input  logic [DATA_W-1:0]                       wgt_inj_data_i,
  input  logic                                    wgt_inj_bcast_i,
  input  logic [1:0]                              wgt_inj_dst_x_i,
  input  logic [1:0]                              wgt_inj_dst_y_i,

  input  logic                                    act_inj_valid_i,
  output logic                                    act_inj_ready_o,
  input  logic [DATA_W-1:0]                       act_inj_data_i,
  input  logic                                    act_inj_bcast_i,
  input  logic [1:0]                              act_inj_dst_x_i,
  input  logic [1:0]                              act_inj_dst_y_i,

  // Pod Status, FractalSync & Telemetry
  output logic [N_TILES-1:0]                      tile_fw_done_o,
  output logic                                    pod_all_done_o,
  output logic                                    pod_fsync_pulse_o,
  output logic [31:0]                             pod_fsync_count_o,
  output logic [31:0]                             perf_wgt_inj_beats_o,
  output logic [31:0]                             perf_act_bcast_flits_o,
  output logic [31:0]                             perf_wgt_ucast_flits_o,
  output logic [31:0]                             pod_total_tcdm_conflicts_o
);

  logic [N_TILES-1:0]                 wgt_rx_valid, wgt_rx_ready;
  logic [N_TILES-1:0][DATA_W-1:0]     wgt_rx_data;
  logic [N_TILES-1:0]                 act_rx_valid, act_rx_ready;
  logic [N_TILES-1:0][DATA_W-1:0]     act_rx_data;
  logic [N_TILES-1:0]                 tile_rx_valid, tile_rx_ready;
  logic [N_TILES-1:0][DATA_W-1:0]     tile_rx_data;
  logic [N_TILES-1:0]                 fsync_req_vec, fsync_ack_vec;
  logic [N_TILES-1:0][31:0]           tile_tcdm_conflicts;
  logic [N_TILES-1:0][31:0]           perf_tile_rx_beats;

  // ---------------------------------------------------------------------------
  // Unified TeraNoC External Boundary (common to BOTH SYNC_XBAR & FLOONOC_MESH)
  //   1) Sync-Async GALS CDC links (`common_cells` `cdc_fifo_gray`)
  //   2) TeraNoC-style DRAM Channel Address Remapper (`apex_dram_addr_remapper`)
  // ---------------------------------------------------------------------------
  logic              wgt_cdc_valid, wgt_cdc_ready;
  logic [DATA_W-1:0] wgt_cdc_data;
  logic              act_cdc_valid, act_cdc_ready;
  logic [DATA_W-1:0] act_cdc_data;

  apex_pod_cdc_link #(
    .DATA_W      ( DATA_W           ),
    .LOG_DEPTH   ( 3                ),
    .BYPASS_SYNC ( ~INTERPOD_CDC_EN )
  ) u_ext_wgt_cdc (
    .src_clk_i   ( clk_i           ),
    .src_rst_ni  ( rst_ni          ),
    .src_data_i  ( wgt_inj_data_i  ),
    .src_valid_i ( wgt_inj_valid_i ),
    .src_ready_o ( wgt_inj_ready_o ),
    .dst_clk_i   ( clk_i           ),
    .dst_rst_ni  ( rst_ni          ),
    .dst_data_o  ( wgt_cdc_data    ),
    .dst_valid_o ( wgt_cdc_valid   ),
    .dst_ready_i ( wgt_cdc_ready   )
  );

  apex_pod_cdc_link #(
    .DATA_W      ( DATA_W           ),
    .LOG_DEPTH   ( 3                ),
    .BYPASS_SYNC ( ~INTERPOD_CDC_EN )
  ) u_ext_act_cdc (
    .src_clk_i   ( clk_i           ),
    .src_rst_ni  ( rst_ni          ),
    .src_data_i  ( act_inj_data_i  ),
    .src_valid_i ( act_inj_valid_i ),
    .src_ready_o ( act_inj_ready_o ),
    .dst_clk_i   ( clk_i           ),
    .dst_rst_ni  ( rst_ni          ),
    .dst_data_o  ( act_cdc_data    ),
    .dst_valid_o ( act_cdc_valid   ),
    .dst_ready_i ( act_cdc_ready   )
  );

  logic [47:0] pod_ext_dram_addr_remapped;
  logic [$clog2(DRAM_NUM_CH > 1 ? DRAM_NUM_CH : 2)-1:0] pod_ext_dram_ch_sel;
  apex_dram_addr_remapper #(
    .ADDR_W     ( 48               ),
    .NUM_CH     ( DRAM_NUM_CH      ),
    .CH_MSB_OFF ( 28               ),
    .DRAM_BASE  ( 48'h0000_8000_0000 )
  ) u_ext_dram_remap (
    .cfg_mode_i ( DRAM_REMAP_MODE[2:0]       ),
    .addr_i     ( 48'h0000_8000_0000 | {16'd0, tile_instr_addr_o[0]} ),
    .addr_o     ( pod_ext_dram_addr_remapped ),
    .ch_sel_o   ( pod_ext_dram_ch_sel        )
  );

  // Cfg-Driven Intra-Pod Interconnect (SYNC_XBAR)
  apex_noc_pod_gen #(
    .DATA_W ( DATA_W   ),
    .MESH_X ( POD_COLS ),
    .MESH_Y ( POD_ROWS )
  ) u_pod_noc (
    .clk_i                  ( clk_i                  ),
    .rst_ni                 ( rst_ni                 ),
    .wgt_inj_valid_i        ( wgt_cdc_valid          ),
    .wgt_inj_ready_o        ( wgt_cdc_ready          ),
    .wgt_inj_data_i         ( wgt_cdc_data           ),
    .wgt_inj_bcast_i        ( wgt_inj_bcast_i        ),
    .wgt_inj_dst_x_i        ( wgt_inj_dst_x_i        ),
    .wgt_inj_dst_y_i        ( wgt_inj_dst_y_i        ),
    .wgt_inj_mask_x_i       ( 2'b01                  ),
    .wgt_inj_mask_y_i       ( 2'b01                  ),
    .wgt_tile_rx_valid_o    ( wgt_rx_valid           ),
    .wgt_tile_rx_ready_i    ( wgt_rx_ready           ),
    .wgt_tile_rx_data_o     ( wgt_rx_data            ),
    .act_inj_valid_i        ( act_cdc_valid          ),
    .act_inj_ready_o        ( act_cdc_ready          ),
    .act_inj_data_i         ( act_cdc_data           ),
    .act_inj_bcast_i        ( act_inj_bcast_i        ),
    .act_inj_dst_x_i        ( act_inj_dst_x_i        ),
    .act_inj_dst_y_i        ( act_inj_dst_y_i        ),
    .act_inj_mask_x_i       ( 2'b01                  ),
    .act_inj_mask_y_i       ( 2'b01                  ),
    .act_tile_rx_valid_o    ( act_rx_valid           ),
    .act_tile_rx_ready_i    ( act_rx_ready           ),
    .act_tile_rx_data_o     ( act_rx_data            ),
    .perf_wgt_inj_beats_o   ( perf_wgt_inj_beats_o   ),
    .perf_act_bcast_flits_o ( perf_act_bcast_flits_o ),
    .perf_wgt_ucast_flits_o ( perf_wgt_ucast_flits_o ),
    .perf_tile_rx_beats_o   ( perf_tile_rx_beats     )
  );

  // Merge Weight / Act planes per tile (priority: Act/Collective multicast plane)
  for (genvar t = 0; t < N_TILES; t++) begin : gen_plane_arb
    assign tile_rx_valid[t] = act_rx_valid[t] ? 1'b1 : wgt_rx_valid[t];
    assign tile_rx_data[t]  = act_rx_valid[t] ? act_rx_data[t] : wgt_rx_data[t];
    assign act_rx_ready[t]  = act_rx_valid[t] ? tile_rx_ready[t] : 1'b0;
    assign wgt_rx_ready[t]  = act_rx_valid[t] ? 1'b0 : tile_rx_ready[t];
  end

  // Real Upstream FractalSync 2x2 Hardware Barrier Tree
  apex_fractal_sync_tree #(
    .N_TILES ( N_TILES )
  ) u_pod_fsync (
    .clk_i              ( clk_i             ),
    .rst_ni             ( rst_ni            ),
    .tile_mask_i        ( {N_TILES{1'b1}} ),
    .fsync_req_i        ( fsync_req_vec     ),
    .fsync_ack_o        ( fsync_ack_vec     ),
    .all_arrived_o      ( pod_fsync_pulse_o ),
    .perf_barrier_cnt_o ( pod_fsync_count_o )
  );

  // Instantiate POD_ROWS x POD_COLS Real APEX Tiles
  for (genvar r = 0; r < POD_ROWS; r++) begin : gen_row
    for (genvar c = 0; c < POD_COLS; c++) begin : gen_col
      localparam int unsigned TID   = r * POD_COLS + c;
      localparam int unsigned GTID  = POD_ID * N_TILES + TID;
      localparam logic [7:0]  TID_8 = GTID[7:0];

      apex_magia_tile_wrapper u_apex_tile (
        .clk_i                      ( clk_i                    ),
        .rst_ni                     ( rst_ni                   ),
        .boot_addr_i                ( boot_addr_i              ),
        .tile_id_i                  ( TID_8                    ),
        .floo_narrow_instr_req_o    ( tile_instr_req_o[TID]    ),
        .floo_narrow_instr_gnt_i    ( tile_instr_gnt_i[TID]    ),
        .floo_narrow_instr_rvalid_i ( tile_instr_rvalid_i[TID] ),
        .floo_narrow_instr_addr_o   ( tile_instr_addr_o[TID]   ),
        .floo_narrow_instr_rdata_i  ( tile_instr_rdata_i[TID]  ),
        .l2_rodata_addr_o           ( tile_rodata_addr_o[TID]  ),
        .l2_rodata_rdata_i          ( tile_rodata_rdata_i[TID] ),
        .floo_wide_rx_valid_i       ( tile_rx_valid[TID]       ),
        .floo_wide_rx_ready_o       ( tile_rx_ready[TID]       ),
        .floo_wide_rx_data_i        ( tile_rx_data[TID]        ),
        .fsync_req_o                ( fsync_req_vec[TID]       ),
        .fsync_ack_i                ( fsync_ack_vec[TID]       ),
        .fw_done_o                  ( tile_fw_done_o[TID]      ),
        .fw_status_o                (                          ),
        .evt_irq_o                  (                          ),
        .tile_busy_o                (                          ),
        .perf_tcdm_conflicts_o      ( tile_tcdm_conflicts[TID] ),
        .prof_phase_o               (                          ),
        .mmio_wr_pulse_o            (                          ),
        .bench_res0_o               (                          ),
        .bench_res1_o               (                          ),
        .bench_res2_o               (                          ),
        .bench_res3_o               (                          ),
        .fu_busy_o                  (                          )
      );
    end
  end

  assign pod_all_done_o = &tile_fw_done_o;

  always_comb begin
    pod_total_tcdm_conflicts_o = 32'd0;
    for (int i = 0; i < N_TILES; i++) begin
      pod_total_tcdm_conflicts_o += tile_tcdm_conflicts[i];
    end
  end

endmodule
