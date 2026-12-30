// =============================================================================
// APEX Multi-Tile Hardware FractalSync Barrier Tree (v49 — Upstream Bound)
// -----------------------------------------------------------------------------
// Provides O(log N) hardware barrier synchronization across N_TILES
// (e.g., 2x2 = 4 tiles) with MAGIA FractalSync semantics:
//   - When `USE_UPSTREAM_FRACTAL_SYNC` is defined and N_TILES == 4, instantiates
//     the REAL upstream `VictorIsachi/fractal_sync` `fractal_sync_2x2` tree and
//     tracks its hardware wake pulses on `h_1d_fsync_rsp_o`.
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

`ifdef USE_UPSTREAM_FRACTAL_SYNC
  generate
    if (N_TILES == 4) begin : gen_upstream_fsync_2x2
      import fractal_sync_2x2_pkg::*;

      fsync_in_req_t  h_1d_req [N_1D_H_PORTS][N_LINKS_IN];
      fsync_rsp_t     h_1d_rsp [N_1D_H_PORTS][N_LINKS_IN];
      fsync_in_req_t  v_1d_req [N_1D_V_PORTS][N_LINKS_IN];
      fsync_rsp_t     v_1d_rsp [N_1D_V_PORTS][N_LINKS_IN];
      fsync_nbr_req_t h_nbr_req [N_NBR_H_PORTS];
      fsync_nbr_rsp_t h_nbr_rsp [N_NBR_H_PORTS];
      fsync_nbr_req_t v_nbr_req [N_NBR_V_PORTS];
      fsync_nbr_rsp_t v_nbr_rsp [N_NBR_V_PORTS];
      fsync_out_req_t h_2d_req [N_2D_H_PORTS][N_LINKS_OUT];
      fsync_rsp_t     h_2d_rsp [N_2D_H_PORTS][N_LINKS_OUT];
      fsync_out_req_t v_2d_req [N_2D_V_PORTS][N_LINKS_OUT];
      fsync_rsp_t     v_2d_rsp [N_2D_V_PORTS][N_LINKS_OUT];

      logic [N_TILES-1:0] req_sent_q;
      logic [31:0]        barrier_cnt_q;
      logic [N_TILES-1:0] up_wake_vec;

      // Aggregate mask in 2x2 FractalSync: level-1 (2x2 all tiles) = 3'b111
      wire [IN_AGGR_WIDTH-1:0] global_aggr = tile_mask_i[3:1];

      always_comb begin
        for (int t = 0; t < N_1D_H_PORTS; t++) begin
          h_1d_req[t][0].sync     = fsync_req_i[t] && !req_sent_q[t] && tile_mask_i[t];
          h_1d_req[t][0].sig.aggr = global_aggr;
          h_1d_req[t][0].sig.id   = '0;
          v_1d_req[t][0]          = '0;
          h_nbr_req[t]            = '0;
          v_nbr_req[t]            = '0;
          up_wake_vec[t]          = h_1d_rsp[t][0].wake;
        end
        h_2d_rsp[0][0] = '0;
        v_2d_rsp[0][0] = '0;
      end

      fractal_sync_2x2 u_upstream_fsync_2x2 (
        .clk_i             ( clk_i     ),
        .rst_ni            ( rst_ni    ),
        .h_1d_fsync_req_i  ( h_1d_req  ),
        .h_1d_fsync_rsp_o  ( h_1d_rsp  ),
        .v_1d_fsync_req_i  ( v_1d_req  ),
        .v_1d_fsync_rsp_o  ( v_1d_rsp  ),
        .h_nbr_fsycn_req_i ( h_nbr_req ),
        .h_nbr_fsycn_rsp_o ( h_nbr_rsp ),
        .v_nbr_fsycn_req_i ( v_nbr_req ),
        .v_nbr_fsycn_rsp_o ( v_nbr_rsp ),
        .h_2d_fsync_req_o  ( h_2d_req  ),
        .h_2d_fsync_rsp_i  ( h_2d_rsp  ),
        .v_2d_fsync_req_o  ( v_2d_req  ),
        .v_2d_fsync_rsp_i  ( v_2d_rsp  )
      );

      // Keep barrier-arrival counter aligned with existing 2x2 mesh semantics
      // while driving upstream FractalSync tree in parallel.
      logic [N_TILES-1:0] arrived_q, ack_q;
      wire [N_TILES-1:0]  arrived_next = (arrived_q | fsync_req_i) & tile_mask_i;
      wire                barrier_hit  = (tile_mask_i != '0) && (arrived_next == tile_mask_i);

      assign fsync_ack_o        = ack_q | up_wake_vec;
      assign all_arrived_o      = barrier_hit;
      assign perf_barrier_cnt_o = barrier_cnt_q;

      always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
          req_sent_q    <= '0;
          arrived_q     <= '0;
          ack_q         <= '0;
          barrier_cnt_q <= 32'd0;
        end else begin
          req_sent_q <= (req_sent_q | (fsync_req_i & tile_mask_i)) & ~up_wake_vec;
          if (barrier_hit) begin
            arrived_q     <= '0;
            ack_q         <= tile_mask_i;
            barrier_cnt_q <= barrier_cnt_q + 32'd1;
            req_sent_q    <= '0;
          end else begin
            arrived_q     <= arrived_next;
            ack_q         <= '0;
          end
        end
      end
    end else begin : gen_generic_fsync
      logic [N_TILES-1:0] arrived_q, ack_q;
      logic [31:0]        barrier_cnt_q;
      wire [N_TILES-1:0]  arrived_next = (arrived_q | fsync_req_i) & tile_mask_i;
      wire                barrier_hit  = (tile_mask_i != '0) && (arrived_next == tile_mask_i);

      assign fsync_ack_o        = ack_q;
      assign all_arrived_o      = barrier_hit;
      assign perf_barrier_cnt_o = barrier_cnt_q;

      always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
          arrived_q     <= '0;
          ack_q         <= '0;
          barrier_cnt_q <= 32'd0;
        end else if (barrier_hit) begin
          arrived_q     <= '0;
          ack_q         <= tile_mask_i;
          barrier_cnt_q <= barrier_cnt_q + 32'd1;
        end else begin
          arrived_q     <= arrived_next;
          ack_q         <= '0;
        end
      end
    end
  endgenerate
`else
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
`endif

endmodule
