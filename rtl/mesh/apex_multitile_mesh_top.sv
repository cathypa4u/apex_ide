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

  // Wide Data Plane (FlooNoC Wide Stream -> per-tile xDMA)
  input  logic [N_TILES-1:0]                              tile_wide_rx_valid_i,
  output logic [N_TILES-1:0]                              tile_wide_rx_ready_o,
  input  logic [N_TILES-1:0][APEX_XDMA_L2_BITS-1:0]       tile_wide_rx_data_i,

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
          .floo_wide_rx_valid_i       ( tile_wide_rx_valid_i[TID] ),
          .floo_wide_rx_ready_o       ( tile_wide_rx_ready_o[TID] ),
          .floo_wide_rx_data_i        ( tile_wide_rx_data_i[TID]  ),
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
