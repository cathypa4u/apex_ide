// =============================================================================
// APEX-LLM v64: TeraNoC-Style Synchronous Intra-Pod Crossbar (`SYNC_XBAR`)
// -----------------------------------------------------------------------------
// Drop-in replacement for `apex_floo_noc_2x2_wide` when SSOT sets:
//   noc.pod_intra_arch: "SYNC_XBAR"
//
// Delivers TeraNoC Group-local 1-cycle latency (vs multi-hop Mesh routing)
// with full configurability inherited from SSOT:
//   - DATA_W       : wide plane width (e.g., 256 / 512 / 1024b)
//   - MESH_X/Y     : Pod tile grid (default 2x2 = 4 Tiles)
//   - EN_MULTICAST : 0=Unicast-only (lean Weight plane), 1=XY-Mask Broadcast
//
// 1 GHz timing: 1-stage registered output slice per tile (zero combinational
// multi-hop chain, pure 1-cycle Group-local latency!).
// =============================================================================
`timescale 1ns/1ps

module apex_pod_sync_xbar #(
  parameter int unsigned DATA_W       = 512,
  parameter int unsigned MESH_X       = 2,
  parameter int unsigned MESH_Y       = 2,
  parameter int unsigned N_TILES      = MESH_X * MESH_Y,
  parameter bit          EN_MULTICAST = 1'b1
)(
  input  logic                            clk_i,
  input  logic                            rst_ni,

  // Injection Port (matches apex_floo_noc_2x2_wide drop-in interface)
  input  logic                            l2_inj_valid_i,
  output logic                            l2_inj_ready_o,
  input  logic [DATA_W-1:0]               l2_inj_data_i,
  input  logic                            l2_inj_bcast_i,
  input  logic [1:0]                      l2_inj_dst_x_i,
  input  logic [1:0]                      l2_inj_dst_y_i,
  input  logic [1:0]                      l2_inj_mask_x_i,
  input  logic [1:0]                      l2_inj_mask_y_i,

  // Per-Tile Wide Output Ports (1-cycle registered sync Xbar fanout)
  output logic [N_TILES-1:0]              tile_wide_rx_valid_o,
  input  logic [N_TILES-1:0]              tile_wide_rx_ready_i,
  output logic [N_TILES-1:0][DATA_W-1:0]  tile_wide_rx_data_o,

  // Hardware Telemetry
  output logic [31:0]                     perf_l2_inj_beats_o,
  output logic [31:0]                     perf_bcast_flits_o,
  output logic [31:0]                     perf_ucast_flits_o,
  output logic [N_TILES-1:0][31:0]        perf_tile_rx_beats_o
);

  logic [N_TILES-1:0] target_mask;
  logic               do_bcast;
  assign do_bcast = EN_MULTICAST && l2_inj_bcast_i;

  always_comb begin
    target_mask = '0;
    for (int y = 0; y < MESH_Y; y++) begin
      for (int x = 0; x < MESH_X; x++) begin
        int idx = y * MESH_X + x;
        if (do_bcast) begin
          target_mask[idx] = l2_inj_mask_x_i[x] & l2_inj_mask_y_i[y];
        end else begin
          target_mask[idx] = (l2_inj_dst_x_i == x[1:0]) && (l2_inj_dst_y_i == y[1:0]);
        end
      end
    end
  end

  // All selected destination slots must be able to accept (atomic multicast)
  logic [N_TILES-1:0] slot_can_accept;
  assign slot_can_accept = (~tile_wide_rx_valid_o) | tile_wide_rx_ready_i;
  assign l2_inj_ready_o  = ((slot_can_accept & target_mask) == target_mask) && (|target_mask);

  logic inj_fire;
  assign inj_fire = l2_inj_valid_i && l2_inj_ready_o;

  logic [31:0] inj_cnt_q, bcast_cnt_q, ucast_cnt_q;
  logic [N_TILES-1:0][31:0] tile_cnt_q;
  assign perf_l2_inj_beats_o  = inj_cnt_q;
  assign perf_bcast_flits_o   = bcast_cnt_q;
  assign perf_ucast_flits_o   = ucast_cnt_q;
  assign perf_tile_rx_beats_o = tile_cnt_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      tile_wide_rx_valid_o <= '0;
      tile_wide_rx_data_o  <= '0;
      inj_cnt_q            <= '0;
      bcast_cnt_q          <= '0;
      ucast_cnt_q          <= '0;
      tile_cnt_q           <= '0;
    end else begin
      if (inj_fire) begin
        inj_cnt_q <= inj_cnt_q + 32'd1;
        if (do_bcast) bcast_cnt_q <= bcast_cnt_q + 32'd1;
        else          ucast_cnt_q <= ucast_cnt_q + 32'd1;
      end

      for (int i = 0; i < N_TILES; i++) begin
        if (tile_wide_rx_valid_o[i] && tile_wide_rx_ready_i[i]) begin
          tile_cnt_q[i] <= tile_cnt_q[i] + 32'd1;
        end
        if (inj_fire && target_mask[i]) begin
          tile_wide_rx_valid_o[i] <= 1'b1;
          tile_wide_rx_data_o[i]  <= l2_inj_data_i;
        end else if (tile_wide_rx_valid_o[i] && tile_wide_rx_ready_i[i]) begin
          tile_wide_rx_valid_o[i] <= 1'b0;
        end
      end
    end
  end

endmodule
