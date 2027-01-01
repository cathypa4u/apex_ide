// =============================================================================
// AUTO-GENERATED from arch_spec.yaml (apex_tile_32tops_dpe_16x4x32x8 v51.0.0) — DO NOT EDIT
// APEX-LLM v51 Full System Top:
//   Pods        : 1x1 = 1 Pods (4 Total Tiles)
//   DRAM Target : LPDDR5X_LP6 @ 256 GB/s
//   NoC         : 2D_MESH_HIER / ASYMMETRIC_DUAL_PLANE (Pod-Link 512b x 2 planes)
// =============================================================================
module apex_system_top_gen
  import apex_hybrid_cfg_pkg::*;
#(
  parameter int unsigned SYS_POD_ROWS  = 1,
  parameter int unsigned SYS_POD_COLS  = 1,
  parameter int unsigned N_PODS        = SYS_POD_ROWS * SYS_POD_COLS,
  parameter int unsigned POD_ROWS      = 2,
  parameter int unsigned POD_COLS      = 2,
  parameter int unsigned TILES_PER_POD = POD_ROWS * POD_COLS,
  parameter int unsigned DATA_W        = 512
)(
  input  logic                                clk_i,
  input  logic                                rst_ni,
  input  logic [31:0]                         boot_addr_i,

  // Per-Pod External DRAM / HBM Injection Ports (Weight Plane + Act/Collective Plane)
  input  logic [N_PODS-1:0]                   pod_wgt_inj_valid_i,
  output logic [N_PODS-1:0]                   pod_wgt_inj_ready_o,
  input  logic [N_PODS-1:0][DATA_W-1:0]       pod_wgt_inj_data_i,
  input  logic [N_PODS-1:0]                   pod_wgt_inj_bcast_i,
  input  logic [N_PODS-1:0][1:0]              pod_wgt_inj_dst_x_i,
  input  logic [N_PODS-1:0][1:0]              pod_wgt_inj_dst_y_i,

  input  logic [N_PODS-1:0]                   pod_act_inj_valid_i,
  output logic [N_PODS-1:0]                   pod_act_inj_ready_o,
  input  logic [N_PODS-1:0][DATA_W-1:0]       pod_act_inj_data_i,
  input  logic [N_PODS-1:0]                   pod_act_inj_bcast_i,
  input  logic [N_PODS-1:0][1:0]              pod_act_inj_dst_x_i,
  input  logic [N_PODS-1:0][1:0]              pod_act_inj_dst_y_i,

  // System Narrow Instruction / ROData (per Pod x Tile)
  output logic [N_PODS-1:0][TILES_PER_POD-1:0]        sys_instr_req_o,
  input  logic [N_PODS-1:0][TILES_PER_POD-1:0]        sys_instr_gnt_i,
  input  logic [N_PODS-1:0][TILES_PER_POD-1:0]        sys_instr_rvalid_i,
  output logic [N_PODS-1:0][TILES_PER_POD-1:0][31:0]  sys_instr_addr_o,
  input  logic [N_PODS-1:0][TILES_PER_POD-1:0][31:0]  sys_instr_rdata_i,
  output logic [N_PODS-1:0][TILES_PER_POD-1:0][31:0]  sys_rodata_addr_o,
  input  logic [N_PODS-1:0][TILES_PER_POD-1:0][31:0]  sys_rodata_rdata_i,

  // Global System Status & Aggregated Telemetry
  output logic [N_PODS-1:0]                   pod_all_done_o,
  output logic                                sys_all_done_o,
  output logic                                sys_fsync_all_o,
  output logic [31:0]                         sys_total_tcdm_conflicts_o,
  output logic [31:0]                         sys_total_wgt_beats_o,
  output logic [31:0]                         sys_total_act_bcast_o
);

  logic [N_PODS-1:0]        pod_fsync_pulse;
  logic [N_PODS-1:0][31:0]  pod_conflicts;
  logic [N_PODS-1:0][31:0]  pod_wgt_beats;
  logic [N_PODS-1:0][31:0]  pod_act_bcast;

  for (genvar p = 0; p < N_PODS; p++) begin : gen_pod
    apex_pod_top_gen #(
      .POD_ID   ( p        ),
      .POD_ROWS ( POD_ROWS ),
      .POD_COLS ( POD_COLS ),
      .DATA_W   ( DATA_W   )
    ) u_pod (
      .clk_i                      ( clk_i                   ),
      .rst_ni                     ( rst_ni                  ),
      .boot_addr_i                ( boot_addr_i             ),
      .tile_instr_req_o           ( sys_instr_req_o[p]      ),
      .tile_instr_gnt_i           ( sys_instr_gnt_i[p]      ),
      .tile_instr_rvalid_i        ( sys_instr_rvalid_i[p]   ),
      .tile_instr_addr_o          ( sys_instr_addr_o[p]     ),
      .tile_instr_rdata_i         ( sys_instr_rdata_i[p]    ),
      .tile_rodata_addr_o         ( sys_rodata_addr_o[p]    ),
      .tile_rodata_rdata_i        ( sys_rodata_rdata_i[p]   ),
      .wgt_inj_valid_i            ( pod_wgt_inj_valid_i[p]  ),
      .wgt_inj_ready_o            ( pod_wgt_inj_ready_o[p]  ),
      .wgt_inj_data_i             ( pod_wgt_inj_data_i[p]   ),
      .wgt_inj_bcast_i            ( pod_wgt_inj_bcast_i[p]  ),
      .wgt_inj_dst_x_i            ( pod_wgt_inj_dst_x_i[p]  ),
      .wgt_inj_dst_y_i            ( pod_wgt_inj_dst_y_i[p]  ),
      .act_inj_valid_i            ( pod_act_inj_valid_i[p]  ),
      .act_inj_ready_o            ( pod_act_inj_ready_o[p]  ),
      .act_inj_data_i             ( pod_act_inj_data_i[p]   ),
      .act_inj_bcast_i            ( pod_act_inj_bcast_i[p]  ),
      .act_inj_dst_x_i            ( pod_act_inj_dst_x_i[p]  ),
      .act_inj_dst_y_i            ( pod_act_inj_dst_y_i[p]  ),
      .tile_fw_done_o             (                         ),
      .pod_all_done_o             ( pod_all_done_o[p]       ),
      .pod_fsync_pulse_o          ( pod_fsync_pulse[p]      ),
      .pod_fsync_count_o          (                         ),
      .perf_wgt_inj_beats_o       ( pod_wgt_beats[p]        ),
      .perf_act_bcast_flits_o     ( pod_act_bcast[p]        ),
      .perf_wgt_ucast_flits_o     (                         ),
      .pod_total_tcdm_conflicts_o ( pod_conflicts[p]        )
    );
  end

  assign sys_all_done_o  = &pod_all_done_o;
  assign sys_fsync_all_o = &pod_fsync_pulse;

  always_comb begin
    sys_total_tcdm_conflicts_o = 32'd0;
    sys_total_wgt_beats_o      = 32'd0;
    sys_total_act_bcast_o      = 32'd0;
    for (int p = 0; p < N_PODS; p++) begin
      sys_total_tcdm_conflicts_o += pod_conflicts[p];
      sys_total_wgt_beats_o      += pod_wgt_beats[p];
      sys_total_act_bcast_o      += pod_act_bcast[p];
    end
  end

endmodule
