// =============================================================================
// AUTO-GENERATED from configs/system_1pod_lp6_256g.yaml (apex_sys_1pod_lp6_256g v51.0.0) — DO NOT EDIT
// APEX-LLM v51 Cfg-Driven Pod NoC (2x2 = 4 Tiles)
//   Topology       : 2D_MESH_HIER
//   Architecture   : ASYMMETRIC_DUAL_PLANE (DATA_W=512b, Narrow=32b, VCs=2)
//   Weight Plane   : EnMulticast=0 (UNICAST-ONLY — area/power optimal)
//   Act/Coll Plane : EnMulticast=1 (XY-MASK MULTICAST)
//   Upstream IP    : FondazioneChipsIT/FlooNoC (floo_router)
// =============================================================================
`include "floo_noc/typedef.svh"

module apex_noc_pod_gen
  import floo_pkg::*;
#(
  parameter int unsigned DATA_W   = 512,
  parameter int unsigned MESH_X   = 2,
  parameter int unsigned MESH_Y   = 2,
  parameter int unsigned N_TILES  = MESH_X * MESH_Y
)(
  input  logic                            clk_i,
  input  logic                            rst_ni,

  // Weight Plane Injection Port (Unicast-optimized, EnMulticast=0)
  input  logic                            wgt_inj_valid_i,
  output logic                            wgt_inj_ready_o,
  input  logic [DATA_W-1:0]               wgt_inj_data_i,
  input  logic                            wgt_inj_bcast_i,
  input  logic [1:0]                      wgt_inj_dst_x_i,
  input  logic [1:0]                      wgt_inj_dst_y_i,
  input  logic [1:0]                      wgt_inj_mask_x_i,
  input  logic [1:0]                      wgt_inj_mask_y_i,
  output logic [N_TILES-1:0]              wgt_tile_rx_valid_o,
  input  logic [N_TILES-1:0]              wgt_tile_rx_ready_i,
  output logic [N_TILES-1:0][DATA_W-1:0]  wgt_tile_rx_data_o,

  // Activation / Collective Plane Injection Port (EnMulticast=1)
  input  logic                            act_inj_valid_i,
  output logic                            act_inj_ready_o,
  input  logic [DATA_W-1:0]               act_inj_data_i,
  input  logic                            act_inj_bcast_i,
  input  logic [1:0]                      act_inj_dst_x_i,
  input  logic [1:0]                      act_inj_dst_y_i,
  input  logic [1:0]                      act_inj_mask_x_i,
  input  logic [1:0]                      act_inj_mask_y_i,
  output logic [N_TILES-1:0]              act_tile_rx_valid_o,
  input  logic [N_TILES-1:0]              act_tile_rx_ready_i,
  output logic [N_TILES-1:0][DATA_W-1:0]  act_tile_rx_data_o,

  // Hardware Telemetry
  output logic [31:0]                     perf_wgt_inj_beats_o,
  output logic [31:0]                     perf_act_bcast_flits_o,
  output logic [31:0]                     perf_wgt_ucast_flits_o,
  output logic [N_TILES-1:0][31:0]        perf_tile_rx_beats_o
);

  // Weight Plane — TeraNoC-style 1-cyc Sync Xbar (EnMulticast=0)
  apex_pod_sync_xbar #(
    .DATA_W ( DATA_W ),
    .MESH_X ( MESH_X ),
    .MESH_Y ( MESH_Y ),
    .EN_MULTICAST ( 1'b0 )
  ) u_plane_weight (
    .clk_i                ( clk_i                 ),
    .rst_ni               ( rst_ni                ),
    .l2_inj_valid_i       ( wgt_inj_valid_i       ),
    .l2_inj_ready_o       ( wgt_inj_ready_o       ),
    .l2_inj_data_i        ( wgt_inj_data_i        ),
    .l2_inj_bcast_i       ( 1'b0 & wgt_inj_bcast_i ),
    .l2_inj_dst_x_i       ( wgt_inj_dst_x_i       ),
    .l2_inj_dst_y_i       ( wgt_inj_dst_y_i       ),
    .l2_inj_mask_x_i      ( wgt_inj_mask_x_i      ),
    .l2_inj_mask_y_i      ( wgt_inj_mask_y_i      ),
    .tile_wide_rx_valid_o ( wgt_tile_rx_valid_o   ),
    .tile_wide_rx_ready_i ( wgt_tile_rx_ready_i   ),
    .tile_wide_rx_data_o  ( wgt_tile_rx_data_o    ),
    .perf_l2_inj_beats_o  ( perf_wgt_inj_beats_o  ),
    .perf_bcast_flits_o   (                       ),
    .perf_ucast_flits_o   ( perf_wgt_ucast_flits_o),
    .perf_tile_rx_beats_o ( perf_tile_rx_beats_o  )
  );

  // Activation / Collective Plane — TeraNoC-style 1-cyc Sync Xbar (EnMulticast=1)
  apex_pod_sync_xbar #(
    .DATA_W ( DATA_W ),
    .MESH_X ( MESH_X ),
    .MESH_Y ( MESH_Y ),
    .EN_MULTICAST ( 1'b1 )
  ) u_plane_act_collective (
    .clk_i                ( clk_i                 ),
    .rst_ni               ( rst_ni                ),
    .l2_inj_valid_i       ( act_inj_valid_i       ),
    .l2_inj_ready_o       ( act_inj_ready_o       ),
    .l2_inj_data_i        ( act_inj_data_i        ),
    .l2_inj_bcast_i       ( 1'b1 & act_inj_bcast_i ),
    .l2_inj_dst_x_i       ( act_inj_dst_x_i       ),
    .l2_inj_dst_y_i       ( act_inj_dst_y_i       ),
    .l2_inj_mask_x_i      ( act_inj_mask_x_i      ),
    .l2_inj_mask_y_i      ( act_inj_mask_y_i      ),
    .tile_wide_rx_valid_o ( act_tile_rx_valid_o   ),
    .tile_wide_rx_ready_i ( act_tile_rx_ready_i   ),
    .tile_wide_rx_data_o  ( act_tile_rx_data_o    ),
    .perf_l2_inj_beats_o  (                       ),
    .perf_bcast_flits_o   ( perf_act_bcast_flits_o),
    .perf_ucast_flits_o   (                       ),
    .perf_tile_rx_beats_o (                       )
  );

endmodule
