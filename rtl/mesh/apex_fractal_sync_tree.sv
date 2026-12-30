// =============================================================================
// APEX Multi-Tile Hardware FractalSync Barrier Tree (v21 — Zone A)
// -----------------------------------------------------------------------------
// Provides O(log N) hardware barrier synchronization across N_TILES
// (e.g., 2x2 = 4 tiles, 4x4 = 16 tiles) with MAGIA FractalSync semantics:
//   - Each tile asserts fsync_req_i[t] upon reaching barrier.
//   - Latches arrival bit per tile; once all active tiles arrive, pulses
//     fsync_ack_o[N_TILES-1:0] simultaneously for 1 cycle and increments
//     perf_barrier_cnt_o.
// =============================================================================
module apex_fractal_sync_tree #(
  parameter int unsigned N_TILES = 4
)(
  input  logic               clk_i,
  input  logic               rst_ni,
  input  logic [N_TILES-1:0] tile_mask_i,        // 1 = participating tile
  input  logic [N_TILES-1:0] fsync_req_i,
  output logic [N_TILES-1:0] fsync_ack_o,
  output logic               all_arrived_o,
  output logic [31:0]        perf_barrier_cnt_o
);

  logic [N_TILES-1:0] arrived_q;
  logic [N_TILES-1:0] arrived_next;
  logic [N_TILES-1:0] ack_q;
  logic [31:0]        barrier_cnt_q;

  assign arrived_next = (arrived_q | fsync_req_i) & tile_mask_i;
  wire barrier_hit    = (tile_mask_i != '0) && (arrived_next == tile_mask_i);

  assign fsync_ack_o        = ack_q;
  assign all_arrived_o      = barrier_hit;
  assign perf_barrier_cnt_o = barrier_cnt_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      arrived_q     <= '0;
      ack_q         <= '0;
      barrier_cnt_q <= 32'd0;
    end else begin
      if (barrier_hit) begin
        arrived_q     <= '0;
        ack_q         <= tile_mask_i;
        barrier_cnt_q <= barrier_cnt_q + 32'd1;
      end else begin
        arrived_q     <= arrived_next;
        ack_q         <= '0;
      end
    end
  end

endmodule
