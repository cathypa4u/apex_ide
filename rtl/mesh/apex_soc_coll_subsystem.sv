// =============================================================================
// APEX-LLM v58: Integrated Pod Sequencer + 2-Plane NoC Router + Offload ALU
// -----------------------------------------------------------------------------
// Verifies the real closed-loop System Control & Collective Dataflow in VM:
//   Host Kick (CVA6 MMIO contract)
//     -> apex_system_pod_sequencer (lightweight loop dispatcher, 6 states)
//     -> Pod execution handshake (pod_start_o / pod_done_i)
//     -> apex_noc_plane_router (U:2/C:1 steering -> P0 Unicast / P1 Collective)
//     -> apex_noc_red_offload_alu (3-stage shared BF16/FP32/INT32, LTP=32)
//     -> Sequencer coll_done_i -> optional D2D_UCIE latency -> irq_done_o
// =============================================================================
`timescale 1ns/1ps

module apex_soc_coll_subsystem #(
  parameter int unsigned N_PODS      = 4,
  parameter int unsigned D2D_UCIE_EN = 1,
  parameter int unsigned D2D_LAT_CYC = 12,
  parameter int unsigned DATA_W      = 512,
  parameter int unsigned ADDR_W      = 48
)(
  input  logic                clk_i,
  input  logic                rst_ni,

  // Host Control CPU (CVA6) Kick Interface
  input  logic                host_cmd_valid_i,
  output logic                host_cmd_ready_o,
  input  logic [N_PODS-1:0]   host_cmd_pod_mask_i,
  input  logic [15:0]         host_cmd_layer_cnt_i,
  input  logic                host_cmd_coll_en_i,
  output logic                host_irq_done_o,
  output logic                host_busy_o,

  // NoC Plane Steering Mode (0=Split, 1=AddrInterleave, 2=LoadBalRR)
  input  logic [1:0]          noc_steer_mode_i,

  // Pod Execution Handshake
  output logic [N_PODS-1:0]   pod_start_o,
  input  logic [N_PODS-1:0]   pod_done_i,

  // Collective Payload Injection (AllReduce operands)
  input  logic [1:0]          coll_op_i,
  input  logic [ADDR_W-1:0]   coll_addr_i,
  input  logic [DATA_W-1:0]   coll_op_a_i,
  input  logic [DATA_W-1:0]   coll_op_b_i,

  // Plane 0 Unicast Traffic Injection (Weight/KV streaming)
  input  logic                ucast_valid_i,
  output logic                ucast_ready_o,
  input  logic [ADDR_W-1:0]   ucast_addr_i,
  input  logic [DATA_W-1:0]   ucast_data_i,
  output logic                p0_unicast_valid_o,
  input  logic                p0_unicast_ready_i,
  output logic [DATA_W-1:0]   p0_unicast_data_o,

  // Collective Result Output & Telemetry
  output logic                coll_res_valid_o,
  output logic [DATA_W-1:0]   coll_res_data_o,
  output logic [15:0]         perf_layers_done_o,
  output logic [31:0]         perf_total_cyc_o,
  output logic [15:0]         perf_coll_sync_cnt_o,
  output logic [31:0]         perf_p0_tx_o,
  output logic [31:0]         perf_p1_tx_o,
  output logic [31:0]         perf_coll_tx_o
);

  logic              coll_start_w;
  logic              coll_done_w;
  logic              coll_sent_q;

  logic              mux_req_valid, mux_req_ready, mux_req_is_coll;
  logic [ADDR_W-1:0] mux_req_addr;
  logic [DATA_W-1:0] mux_req_data;

  logic              p1_coll_valid, p1_coll_ready;
  logic [ADDR_W-1:0] p0_addr_unused, p1_addr_unused;
  logic [DATA_W-1:0] p1_coll_data;
  logic [0:0]        alu_id_unused;

  // Priority: collective trigger takes Plane 1 immediately without waiting on unicast
  assign mux_req_valid   = (coll_start_w && !coll_sent_q) ? 1'b1 : ucast_valid_i;
  assign mux_req_is_coll = (coll_start_w && !coll_sent_q);
  assign mux_req_addr    = mux_req_is_coll ? coll_addr_i : ucast_addr_i;
  assign mux_req_data    = mux_req_is_coll ? coll_op_a_i : ucast_data_i;
  assign ucast_ready_o   = mux_req_is_coll ? 1'b0 : mux_req_ready;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      coll_sent_q <= 1'b0;
    end else if (!coll_start_w || coll_done_w) begin
      coll_sent_q <= 1'b0;
    end else if (mux_req_is_coll && mux_req_ready) begin
      coll_sent_q <= 1'b1;
    end
  end

  apex_system_pod_sequencer #(
    .N_PODS      ( N_PODS      ),
    .D2D_UCIE_EN ( D2D_UCIE_EN ),
    .D2D_LAT_CYC ( D2D_LAT_CYC )
  ) u_pod_seq (
    .clk_i                ( clk_i                ),
    .rst_ni               ( rst_ni               ),
    .cmd_valid_i          ( host_cmd_valid_i     ),
    .cmd_ready_o          ( host_cmd_ready_o     ),
    .cmd_pod_mask_i       ( host_cmd_pod_mask_i  ),
    .cmd_layer_cnt_i      ( host_cmd_layer_cnt_i ),
    .cmd_coll_en_i        ( host_cmd_coll_en_i   ),
    .pod_start_o          ( pod_start_o          ),
    .pod_done_i           ( pod_done_i           ),
    .coll_start_o         ( coll_start_w         ),
    .coll_done_i          ( coll_done_w          ),
    .irq_done_o           ( host_irq_done_o      ),
    .busy_o               ( host_busy_o          ),
    .perf_layers_done_o   ( perf_layers_done_o   ),
    .perf_total_cyc_o     ( perf_total_cyc_o     ),
    .perf_coll_sync_cnt_o ( perf_coll_sync_cnt_o ),
    .dbg_state_o          (                      )
  );

  apex_noc_plane_router #(
    .DATA_W  ( DATA_W ),
    .ADDR_W  ( ADDR_W ),
    .ILV_BIT ( 6      )
  ) u_plane_router (
    .clk_i          ( clk_i              ),
    .rst_ni         ( rst_ni             ),
    .cfg_mode_i     ( noc_steer_mode_i   ),
    .req_valid_i    ( mux_req_valid      ),
    .req_ready_o    ( mux_req_ready      ),
    .req_is_coll_i  ( mux_req_is_coll    ),
    .req_addr_i     ( mux_req_addr       ),
    .req_data_i     ( mux_req_data       ),
    .p0_valid_o     ( p0_unicast_valid_o ),
    .p0_ready_i     ( p0_unicast_ready_i ),
    .p0_addr_o      ( p0_addr_unused     ),
    .p0_data_o      ( p0_unicast_data_o  ),
    .p1_valid_o     ( p1_coll_valid      ),
    .p1_ready_i     ( p1_coll_ready      ),
    .p1_addr_o      ( p1_addr_unused     ),
    .p1_data_o      ( p1_coll_data       ),
    .perf_p0_tx_o   ( perf_p0_tx_o       ),
    .perf_p1_tx_o   ( perf_p1_tx_o       ),
    .perf_coll_tx_o ( perf_coll_tx_o     )
  );

  apex_noc_red_offload_alu #(
    .DATA_W ( DATA_W ),
    .ID_W   ( 1      )
  ) u_red_alu (
    .clk_i       ( clk_i            ),
    .rst_ni      ( rst_ni           ),
    .req_valid_i ( p1_coll_valid    ),
    .req_ready_o ( p1_coll_ready    ),
    .req_op_i    ( coll_op_i        ),
    .req_id_i    ( 1'b0             ),
    .req_op_a_i  ( p1_coll_data     ),
    .req_op_b_i  ( coll_op_b_i      ),
    .rsp_valid_o ( coll_done_w      ),
    .rsp_ready_i ( 1'b1             ),
    .rsp_id_o    ( alu_id_unused    ),
    .rsp_data_o  ( coll_res_data_o  )
  );

  assign coll_res_valid_o = coll_done_w;

endmodule
