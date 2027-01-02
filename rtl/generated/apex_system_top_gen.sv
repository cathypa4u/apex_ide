// =============================================================================
// AUTO-GENERATED from configs/system_1pod_lp6_256g.yaml (apex_sys_1pod_lp6_256g v51.0.0) — DO NOT EDIT
// APEX-LLM v51 Full System Top:
//   Pods        : 1x1 = 1 Pods (4 Total Tiles)
//   DRAM Target : LPDDR5X_LP6 @ 154 GB/s
//   NoC         : 2D_MESH_HIER / ASYMMETRIC_DUAL_PLANE (Pod-Link 512b x 3 planes)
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
// TeraNoC Config Freedom, N-to-M Planes & Unified xDMA RoB/Deskew (Method A/B):
//   pod_intra_arch=SYNC_XBAR | interpod_cdc_en=1 | remapper_en=1 (GroupSize=4, Interleaved=0)
//   dram_remap=STRIPE_1KB (mode=3) | ILV_BIT=6 (64B) | NarrowOff=2 | DRAM_CH=4 (CH_BITS=2)
//   N-to-M Planes : Ext U=3 <-> Int U=3 | xDMA UnifiedRoB=1(slots=16, mode=AUTO, NI_RRoB=0)
  parameter int unsigned APEX_POD_INTRA_SYNC_XBAR = 1,
  parameter int unsigned APEX_INTERPOD_CDC_EN     = 1,
  parameter int unsigned APEX_REMAPPER_EN         = 1,
  parameter int unsigned APEX_REMAPPER_GROUP_SIZE = 4,
  parameter int unsigned APEX_REMAPPER_INTLV      = 0,
  parameter int unsigned APEX_DRAM_REMAP_MODE     = 3,
  parameter int unsigned APEX_ILV_BIT             = 6,
  parameter int unsigned APEX_NARROW_BYTE_OFF     = 2,
  parameter int unsigned APEX_DRAM_CH_BITS        = 2,
  parameter int unsigned APEX_NOC_EXT_U_PLANES    = 3,
  parameter int unsigned APEX_NOC_INT_U_PLANES    = 3,
  parameter int unsigned APEX_XDMA_UNIFIED_ROB_EN = 1,
  parameter int unsigned APEX_XDMA_NI_RROB_EN     = 0,
  parameter int unsigned APEX_XDMA_ROB_SLOTS      = 16,
  parameter int unsigned APEX_XDMA_DESKEW_MODE    = 2,
  parameter int unsigned APEX_USE_UPSTREAM_AXI_XBAR = 1,
  parameter int unsigned APEX_XBAR_SPARSE_MODE    = 1,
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

  // Host Control CPU (CVA6 / CV32E40X) Pod Sequencer & Collective Interface
  input  logic                                host_cmd_valid_i,
  output logic                                host_cmd_ready_o,
  input  logic [N_PODS-1:0]                   host_cmd_pod_mask_i,
  input  logic [15:0]                         host_cmd_layer_cnt_i,
  input  logic                                host_cmd_coll_en_i,
  input  logic                                host_coll_mode_allreduce_i,
  output logic [N_PODS-1:0]                   host_pod_start_o,
  output logic [N_PODS-1:0][DATA_W-1:0]       host_coll_out_data_o,
  output logic [31:0]                         host_coll_ops_o,
  output logic                                host_irq_done_o,
  output logic                                host_seq_busy_o,
  output logic [15:0]                         host_perf_layers_done_o,
  output logic [31:0]                         host_perf_total_cyc_o,
  output logic [15:0]                         host_perf_coll_sync_cnt_o,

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

  // System Top Hardware Pod Sequencer (directly driven by Host Control CPU — NO tie-offs)
  logic seq_coll_start, seq_coll_done;

  apex_system_pod_sequencer #(
    .N_PODS      ( N_PODS               ),
    .D2D_UCIE_EN ( APEX_SYS_D2D_UCIE_EN ),
    .D2D_LAT_CYC ( APEX_SYS_D2D_LAT_CYC )
  ) u_sys_pod_seq (
    .clk_i               ( clk_i                     ),
    .rst_ni              ( rst_ni                    ),
    .cmd_valid_i         ( host_cmd_valid_i          ),
    .cmd_ready_o         ( host_cmd_ready_o          ),
    .cmd_pod_mask_i      ( host_cmd_pod_mask_i       ),
    .cmd_layer_cnt_i     ( host_cmd_layer_cnt_i      ),
    .cmd_coll_en_i       ( host_cmd_coll_en_i        ),
    .pod_start_o         ( host_pod_start_o          ),
    .pod_done_i          ( pod_all_done_o            ),
    .coll_start_o        ( seq_coll_start            ),
    .coll_done_i         ( seq_coll_done             ),
    .irq_done_o          ( host_irq_done_o           ),
    .busy_o              ( host_seq_busy_o           ),
    .perf_layers_done_o  ( host_perf_layers_done_o   ),
    .perf_total_cyc_o    ( host_perf_total_cyc_o     ),
    .perf_coll_sync_cnt_o( host_perf_coll_sync_cnt_o ),
    .dbg_state_o         (                           )
  );

  // HeMAiA-style xDMA Inline Multicast / AllReduce Collective Offload Unit (NO unused output)
  apex_xdma_collective_unit #(
    .N_PODS ( N_PODS ),
    .DATA_W ( DATA_W )
  ) u_sys_xdma_coll (
    .clk_i            ( clk_i                      ),
    .rst_ni           ( rst_ni                     ),
    .start_i          ( seq_coll_start             ),
    .mode_allreduce_i ( host_coll_mode_allreduce_i ),
    .pod_in_data_i    ( pod_act_inj_data_i         ),
    .pod_out_data_o   ( host_coll_out_data_o       ),
    .done_o           ( seq_coll_done              ),
    .perf_coll_ops_o  ( host_coll_ops_o            )
  );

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
