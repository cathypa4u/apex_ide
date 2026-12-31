// =============================================================================
// APEX-LLM v35 Full-System 4-Tile (2x2 Mesh) SoC Top (65.54 TOPS @ 1 GHz)
// -----------------------------------------------------------------------------
// Instantiates N_TILES = 4 (2x2) `apex_magia_tile_wrapper` tiles, each with:
//   - Real CV32E40X Core + v35 256-bit APEX-CMD Fetcher + Zero-Mul HW Sequencer
//   - 8x(4x32x8) Block-DPE (16.38 TOPS/tile -> 65.54 TOPS aggregate @ 1 GHz)
//   - 1024KB Shared L1 TCDM/tile (4 MB total L1) + 11-Fmt xDMA + APEX-VPU/Spatz
//   - O(log N) Hardware FractalSync Barrier Tree + Global PMU Aggregator
// =============================================================================
module apex_multitile_mesh_top
  import apex_hybrid_cfg_pkg::*;
#(
  parameter int unsigned MESH_ROWS = 2,
  parameter int unsigned MESH_COLS = 2,
  parameter int unsigned N_TILES   = MESH_ROWS * MESH_COLS
)(
  input  logic                                            clk_i,
  input  logic                                            rst_ni,
  input  logic [31:0]                                     boot_addr_i,

  // Narrow Instruction / ROData Fabric Ports (per tile)
  output logic [N_TILES-1:0]                              tile_instr_req_o,
  input  logic [N_TILES-1:0]                              tile_instr_gnt_i,
  input  logic [N_TILES-1:0]                              tile_instr_rvalid_i,
  output logic [N_TILES-1:0][31:0]                        tile_instr_addr_o,
  input  logic [N_TILES-1:0][31:0]                        tile_instr_rdata_i,
  output logic [N_TILES-1:0][31:0]                        tile_rodata_addr_o,
  input  logic [N_TILES-1:0][31:0]                        tile_rodata_rdata_i,

  // Wide Data Plane (Direct per-tile OR Real Upstream FlooNoC Shared L2 Port)
  input  logic [N_TILES-1:0]                              tile_wide_rx_valid_i,
  output logic [N_TILES-1:0]                              tile_wide_rx_ready_o,
  input  logic [N_TILES-1:0][APEX_XDMA_L2_BITS-1:0]       tile_wide_rx_data_i,

  // Real Upstream FlooNoC Shared L2 Wide Injection Port (active when l2_floo_en_i == 1)
  input  logic                                            l2_floo_en_i,
  input  logic                                            l2_inj_valid_i,
  output logic                                            l2_inj_ready_o,
  input  logic [APEX_XDMA_L2_BITS-1:0]                    l2_inj_data_i,
  input  logic                                            l2_inj_bcast_i,
  input  logic [1:0]                                      l2_inj_dst_x_i,
  input  logic [1:0]                                      l2_inj_dst_y_i,
  output logic [31:0]                                     perf_floo_l2_inj_beats_o,
  output logic [31:0]                                     perf_floo_bcast_flits_o,
  output logic [31:0]                                     perf_floo_ucast_flits_o,
  output logic [N_TILES-1:0][31:0]                        perf_floo_tile_rx_beats_o,

  // Global Mesh Status, FractalSync & Aggregated Telemetry
  output logic [N_TILES-1:0]                              tile_fw_done_o,
  output logic                                            mesh_all_done_o,
  output logic                                            mesh_fsync_pulse_o,
  output logic [31:0]                                     mesh_fsync_count_o,
  output logic [N_TILES-1:0]                              tile_busy_o,
  output logic [31:0]                                     mesh_total_tcdm_conflicts_o,
  output logic [N_TILES-1:0][31:0]                        tile_bench_res0_o,
  output logic [N_TILES-1:0][31:0]                        tile_bench_res1_o,
  output logic [N_TILES-1:0][31:0]                        tile_bench_res2_o,
  output logic [N_TILES-1:0][31:0]                        tile_bench_res3_o,
  output logic [N_TILES-1:0][3:0]                         tile_fu_busy_o
);

  logic [N_TILES-1:0]        fsync_req_vec, fsync_ack_vec;
  logic [N_TILES-1:0][31:0]  tile_fw_status;
  logic [N_TILES-1:0][3:0]   tile_evt_irq;
  logic [N_TILES-1:0][31:0]  tile_tcdm_conflicts;
  logic [N_TILES-1:0][3:0]   tile_prof_phase;
  logic [N_TILES-1:0]        tile_mmio_pulse;

  logic [N_TILES-1:0]                         floo_rx_valid, floo_rx_ready;
  logic [N_TILES-1:0][APEX_XDMA_L2_BITS-1:0]  floo_rx_data;
  logic [N_TILES-1:0]                         mux_rx_valid, mux_rx_ready;
  logic [N_TILES-1:0][APEX_XDMA_L2_BITS-1:0]  mux_rx_data;

  apex_floo_noc_2x2_wide #(
    .DATA_W ( APEX_XDMA_L2_BITS ),
    .MESH_X ( MESH_COLS         ),
    .MESH_Y ( MESH_ROWS         )
  ) u_floo_noc (
    .clk_i                ( clk_i                    ),
    .rst_ni               ( rst_ni                   ),
    .l2_inj_valid_i       ( l2_floo_en_i && l2_inj_valid_i ),
    .l2_inj_ready_o       ( l2_inj_ready_o           ),
    .l2_inj_data_i        ( l2_inj_data_i            ),
    .l2_inj_bcast_i       ( l2_inj_bcast_i           ),
    .l2_inj_dst_x_i       ( l2_inj_dst_x_i           ),
    .l2_inj_dst_y_i       ( l2_inj_dst_y_i           ),
    .l2_inj_mask_x_i      ( 2'b01                    ),
    .l2_inj_mask_y_i      ( 2'b01                    ),
    .tile_wide_rx_valid_o ( floo_rx_valid            ),
    .tile_wide_rx_ready_i ( floo_rx_ready            ),
    .tile_wide_rx_data_o  ( floo_rx_data             ),
    .perf_l2_inj_beats_o  ( perf_floo_l2_inj_beats_o ),
    .perf_bcast_flits_o   ( perf_floo_bcast_flits_o  ),
    .perf_ucast_flits_o   ( perf_floo_ucast_flits_o  ),
    .perf_tile_rx_beats_o ( perf_floo_tile_rx_beats_o )
  );

  assign mux_rx_valid         = l2_floo_en_i ? floo_rx_valid : tile_wide_rx_valid_i;
  assign mux_rx_data          = l2_floo_en_i ? floo_rx_data  : tile_wide_rx_data_i;
  assign floo_rx_ready        = l2_floo_en_i ? mux_rx_ready  : {N_TILES{1'b0}};
  assign tile_wide_rx_ready_o = l2_floo_en_i ? {N_TILES{1'b0}} : mux_rx_ready;

  apex_fractal_sync_tree #(
    .N_TILES ( N_TILES )
  ) u_fractal_sync (
    .clk_i              ( clk_i              ),
    .rst_ni             ( rst_ni             ),
    .tile_mask_i        ( {N_TILES{1'b1}}    ),
    .fsync_req_i        ( fsync_req_vec      ),
    .fsync_ack_o        ( fsync_ack_vec      ),
    .all_arrived_o      ( mesh_fsync_pulse_o ),
    .perf_barrier_cnt_o ( mesh_fsync_count_o )
  );

  genvar r, c;
  generate
    for (r = 0; r < MESH_ROWS; r++) begin : gen_row
      for (c = 0; c < MESH_COLS; c++) begin : gen_col
        localparam int unsigned TID = r * MESH_COLS + c;
        localparam logic [7:0]  TID_8 = TID[7:0];

        apex_magia_tile_wrapper u_apex_tile (
          .clk_i                      ( clk_i                     ),
          .rst_ni                     ( rst_ni                    ),
          .boot_addr_i                ( boot_addr_i               ),
          .tile_id_i                  ( TID_8                     ),
          .floo_narrow_instr_req_o    ( tile_instr_req_o[TID]     ),
          .floo_narrow_instr_gnt_i    ( tile_instr_gnt_i[TID]     ),
          .floo_narrow_instr_rvalid_i ( tile_instr_rvalid_i[TID]  ),
          .floo_narrow_instr_addr_o   ( tile_instr_addr_o[TID]    ),
          .floo_narrow_instr_rdata_i  ( tile_instr_rdata_i[TID]   ),
          .l2_rodata_addr_o           ( tile_rodata_addr_o[TID]   ),
          .l2_rodata_rdata_i          ( tile_rodata_rdata_i[TID]  ),
          .floo_wide_rx_valid_i       ( mux_rx_valid[TID]         ),
          .floo_wide_rx_ready_o       ( mux_rx_ready[TID]         ),
          .floo_wide_rx_data_i        ( mux_rx_data[TID]          ),
          .fsync_req_o                ( fsync_req_vec[TID]        ),
          .fsync_ack_i                ( fsync_ack_vec[TID]        ),
          .fw_done_o                  ( tile_fw_done_o[TID]       ),
          .fw_status_o                ( tile_fw_status[TID]       ),
          .evt_irq_vec_o              ( tile_evt_irq[TID]         ),
          .tile_busy_o                ( tile_busy_o[TID]          ),
          .perf_tcdm_conflicts_o      ( tile_tcdm_conflicts[TID]  ),
          .bench_res0_o               ( tile_bench_res0_o[TID]    ),
          .bench_res1_o               ( tile_bench_res1_o[TID]    ),
          .bench_res2_o               ( tile_bench_res2_o[TID]    ),
          .bench_res3_o               ( tile_bench_res3_o[TID]    ),
          .fu_busy_vec_o              ( tile_fu_busy_o[TID]       ),
          .prof_phase_o               ( tile_prof_phase[TID]      ),
          .cv32_mmio_wr_pulse_o       ( tile_mmio_pulse[TID]      )
        );
      end
    end
  endgenerate

  assign mesh_all_done_o = &tile_fw_done_o;

  always_comb begin
    mesh_total_tcdm_conflicts_o = 32'd0;
    for (int t = 0; t < N_TILES; t++) begin
      mesh_total_tcdm_conflicts_o = mesh_total_tcdm_conflicts_o + tile_tcdm_conflicts[t];
    end
  end

endmodule
