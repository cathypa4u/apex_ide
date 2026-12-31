// =============================================================================
// APEX-LLM v50: Real Upstream FondazioneChipsIT/FlooNoC 2x2 Wide Mesh Wrapper
// -----------------------------------------------------------------------------
// Instantiates 4 REAL upstream `floo_router` instances in a 2x2 XY mesh:
//   - (0,0) Tile 0   <--East/West-->   (1,0) Tile 1
//      ^                                  ^
//      | North/South                      | North/South
//      v                                  v
//   - (0,1) Tile 2   <--East/West-->   (1,1) Tile 3
//
// Features:
//   - Hardware XY-Mask Collective Multicast/Broadcast (`EnMulticast: 1'b1`)
//   - Single shared L2 Wide Injection Port at (0,0) West:
//       * Unicast  (`l2_inj_bcast_i == 0`): routes to (l2_inj_dst_x_i, l2_inj_dst_y_i)
//       * Broadcast (`l2_inj_bcast_i == 1`): hardware `floo_route_xymask` replicates
//         each flit across East & North links and ejects to all masked tiles in 1 pass
//   - Per-tile Eject outputs & hardware performance counters
// =============================================================================
`include "floo_noc/typedef.svh"

module apex_floo_noc_2x2_wide
  import floo_pkg::*;
#(
  parameter int unsigned DATA_W = 512,
  parameter int unsigned MESH_X = 2,
  parameter int unsigned MESH_Y = 2,
  parameter int unsigned N_TILES = MESH_X * MESH_Y
)(
  input  logic                                clk_i,
  input  logic                                rst_ni,

  // Shared L2 Wide Injection Port (connects to Router (0,0) West input)
  input  logic                                l2_inj_valid_i,
  output logic                                l2_inj_ready_o,
  input  logic [DATA_W-1:0]                   l2_inj_data_i,
  input  logic                                l2_inj_bcast_i,
  input  logic [1:0]                          l2_inj_dst_x_i,
  input  logic [1:0]                          l2_inj_dst_y_i,
  input  logic [1:0]                          l2_inj_mask_x_i,
  input  logic [1:0]                          l2_inj_mask_y_i,

  // 4 Tile Eject Ports (order: TID = y * MESH_X + x)
  output logic [N_TILES-1:0]                  tile_wide_rx_valid_o,
  input  logic [N_TILES-1:0]                  tile_wide_rx_ready_i,
  output logic [N_TILES-1:0][DATA_W-1:0]      tile_wide_rx_data_o,

  // Hardware Telemetry Counters
  output logic [31:0]                         perf_l2_inj_beats_o,
  output logic [31:0]                         perf_bcast_flits_o,
  output logic [31:0]                         perf_ucast_flits_o,
  output logic [N_TILES-1:0][31:0]            perf_tile_rx_beats_o
);

  localparam int unsigned NUM_ROUTES = 5; // North=0, East=1, South=2, West=3, Eject=4

  // XY Node ID & Header/Flit types using upstream FlooNoC macros
  `FLOO_TYPEDEF_XY_NODE_ID_T(apex_floo_id_t, logic [1:0], logic [1:0], logic [0:0])
  `FLOO_TYPEDEF_HDR_T(apex_floo_hdr_t, apex_floo_id_t, apex_floo_id_t, floo_pkg::axi_ch_e, logic, apex_floo_id_t, floo_pkg::collect_op_e)
  `FLOO_TYPEDEF_GENERIC_FLIT_T(apex_wide, apex_floo_hdr_t, logic [DATA_W-1:0])

  localparam collect_op_be_cfg_t COLL_CFG = '{
    EnMulticast : 1'b1,
    default     : 1'b0
  };

  // Router port arrays indexed by [y][x][dir]
  logic [NUM_ROUTES-1:0]              r_valid_i [0:MESH_Y-1][0:MESH_X-1];
  logic [NUM_ROUTES-1:0]              r_ready_o [0:MESH_Y-1][0:MESH_X-1];
  floo_apex_wide_generic_flit_t       r_data_i  [0:MESH_Y-1][0:MESH_X-1][0:NUM_ROUTES-1];

  logic [NUM_ROUTES-1:0]              r_valid_o [0:MESH_Y-1][0:MESH_X-1];
  logic [NUM_ROUTES-1:0]              r_ready_i [0:MESH_Y-1][0:MESH_X-1];
  floo_apex_wide_generic_flit_t       r_data_o  [0:MESH_Y-1][0:MESH_X-1][0:NUM_ROUTES-1];

  // Construct injected L2 flit (Unicast or XY-Mask Hardware Multicast/Broadcast)
  floo_apex_wide_generic_flit_t l2_flit;
  always_comb begin
    l2_flit = '0;
    l2_flit.hdr.rob_req       = 1'b0;
    l2_flit.hdr.rob_idx       = 1'b0;
    l2_flit.hdr.src_id        = '{x: 2'd0, y: 2'd0, port_id: 1'b0};
    l2_flit.hdr.last          = 1'b1;
    l2_flit.hdr.atop          = 1'b0;
    l2_flit.hdr.axi_ch        = floo_pkg::AxiW;
    if (l2_inj_bcast_i) begin
      l2_flit.hdr.collective_op   = floo_pkg::Multicast;
      l2_flit.hdr.dst_id          = '{x: 2'd0, y: 2'd0, port_id: 1'b0};
      l2_flit.hdr.collective_mask = '{x: l2_inj_mask_x_i, y: l2_inj_mask_y_i, port_id: 1'b0};
    end else begin
      l2_flit.hdr.collective_op   = floo_pkg::Unicast;
      l2_flit.hdr.dst_id          = '{x: l2_inj_dst_x_i, y: l2_inj_dst_y_i, port_id: 1'b0};
      l2_flit.hdr.collective_mask = '0;
    end
    l2_flit.payload = l2_inj_data_i;
  end

  assign l2_inj_ready_o = r_ready_o[0][0][West];

  // Wire mesh topology links & boundary tie-offs
  always_comb begin
    for (int y = 0; y < MESH_Y; y++) begin
      for (int x = 0; x < MESH_X; x++) begin
        for (int d = 0; d < NUM_ROUTES; d++) begin
          r_valid_i[y][x][d] = 1'b0;
          r_data_i[y][x][d]  = '0;
          r_ready_i[y][x][d] = 1'b1;
        end
      end
    end

    // Shared L2 Wide Injection into Router (0,0) West
    r_valid_i[0][0][West] = l2_inj_valid_i;
    r_data_i[0][0][West]  = l2_flit;

    // Horizontal East <-> West links
    for (int y = 0; y < MESH_Y; y++) begin
      // (0,y) East -> (1,y) West
      r_valid_i[y][1][West] = r_valid_o[y][0][East];
      r_data_i[y][1][West]  = r_data_o[y][0][East];
      r_ready_i[y][0][East] = r_ready_o[y][1][West];
      // (1,y) West -> (0,y) East
      r_valid_i[y][0][East] = r_valid_o[y][1][West];
      r_data_i[y][0][East]  = r_data_o[y][1][West];
      r_ready_i[y][1][West] = r_ready_o[y][0][East];
    end

    // Vertical North <-> South links
    for (int x = 0; x < MESH_X; x++) begin
      // (x,0) North -> (x,1) South
      r_valid_i[1][x][South] = r_valid_o[0][x][North];
      r_data_i[1][x][South]  = r_data_o[0][x][North];
      r_ready_i[0][x][North] = r_ready_o[1][x][South];
      // (x,1) South -> (x,0) North
      r_valid_i[0][x][North] = r_valid_o[1][x][South];
      r_data_i[0][x][North]  = r_data_o[1][x][South];
      r_ready_i[1][x][South] = r_ready_o[0][x][North];
    end

    // Tile Eject Ports (fed through 16-deep per-tile decoupling FIFOs below)
    for (int y = 0; y < MESH_Y; y++) begin
      for (int x = 0; x < MESH_X; x++) begin
        int unsigned tid;
        tid = y * MESH_X + x;
        ej_in_valid[tid]      = r_valid_o[y][x][Eject];
        ej_in_data[tid]       = r_data_o[y][x][Eject].payload;
        r_ready_i[y][x][Eject] = ej_in_ready[tid];
      end
    end
  end

  // Per-Tile 16-Deep Eject Decoupling FIFOs (isolates multicast tree from 1-tile stalls)
  localparam int unsigned EJECT_FIFO_DEPTH = 16;
  localparam int unsigned EJECT_PTR_W      = $clog2(EJECT_FIFO_DEPTH);
  logic [N_TILES-1:0]             ej_in_valid, ej_in_ready;
  logic [N_TILES-1:0][DATA_W-1:0] ej_in_data;

  genvar gt;
  generate
    for (gt = 0; gt < N_TILES; gt++) begin : gen_eject_fifo
      logic [DATA_W-1:0]      mem_q [0:EJECT_FIFO_DEPTH-1];
      logic [EJECT_PTR_W-1:0] wptr_q, rptr_q;
      logic [EJECT_PTR_W:0]   cnt_q;
      wire full  = (cnt_q == EJECT_FIFO_DEPTH[EJECT_PTR_W:0]);
      wire empty = (cnt_q == '0);
      wire push  = ej_in_valid[gt] && !full;
      wire pop   = !empty && tile_wide_rx_ready_i[gt];
      assign ej_in_ready[gt]          = !full;
      assign tile_wide_rx_valid_o[gt] = !empty;
      assign tile_wide_rx_data_o[gt]  = mem_q[rptr_q];
      always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
          wptr_q <= '0;
          rptr_q <= '0;
          cnt_q  <= '0;
        end else begin
          if (push) begin
            mem_q[wptr_q] <= ej_in_data[gt];
            wptr_q        <= wptr_q + EJECT_PTR_W'(1);
          end
          if (pop) begin
            rptr_q <= rptr_q + EJECT_PTR_W'(1);
          end
          unique case ({push, pop})
            2'b10:   cnt_q <= cnt_q + (EJECT_PTR_W+1)'(1);
            2'b01:   cnt_q <= cnt_q - (EJECT_PTR_W+1)'(1);
            default: cnt_q <= cnt_q;
          endcase
        end
      end
    end
  endgenerate

  // Instantiate 4 REAL upstream FondazioneChipsIT/FlooNoC routers
  genvar gy, gx;
  generate
    for (gy = 0; gy < MESH_Y; gy++) begin : gen_floo_y
      for (gx = 0; gx < MESH_X; gx++) begin : gen_floo_x
        logic [NUM_ROUTES-1:0][0:0] valid_in_v, ready_out_v, credit_out_v;
        logic [NUM_ROUTES-1:0][0:0] valid_out_v, ready_in_v, credit_in_v;
        floo_apex_wide_generic_flit_t [NUM_ROUTES-1:0][0:0] data_in_v, data_out_v;
        apex_floo_id_t my_xy_id;

        assign my_xy_id = '{x: gx[1:0], y: gy[1:0], port_id: 1'b0};

        for (genvar d = 0; d < NUM_ROUTES; d++) begin : gen_pack
          assign valid_in_v[d][0]   = r_valid_i[gy][gx][d];
          assign data_in_v[d][0]    = r_data_i[gy][gx][d];
          assign r_ready_o[gy][gx][d] = ready_out_v[d][0];
          assign r_valid_o[gy][gx][d] = valid_out_v[d][0];
          assign r_data_o[gy][gx][d]  = data_out_v[d][0];
          assign ready_in_v[d][0]   = r_ready_i[gy][gx][d];
          assign credit_in_v[d][0]  = 1'b0;
        end

        floo_router #(
          .NumRoutes       ( NUM_ROUTES                  ),
          .NumInput        ( NUM_ROUTES                  ),
          .NumOutput       ( NUM_ROUTES                  ),
          .NumVirtChannels ( 1                           ),
          .NumPhysChannels ( 1                           ),
          .InFifoDepth     ( 2                           ),
          .OutFifoDepth    ( 2                           ),
          .RouteAlgo       ( floo_pkg::XYRouting         ),
          .IdWidth         ( $bits(apex_floo_id_t)       ),
          .id_t            ( apex_floo_id_t              ),
          .XYRouteOpt      ( 1'b1                        ),
          .NoLoopback      ( 1'b1                        ),
          .VcImpl          ( floo_pkg::VcNaive           ),
          .CollectiveCfg   ( COLL_CFG                    ),
          .flit_t          ( floo_apex_wide_generic_flit_t ),
          .hdr_t           ( apex_floo_hdr_t             )
        ) u_floo_router (
          .clk_i          ( clk_i        ),
          .rst_ni         ( rst_ni       ),
          .test_enable_i  ( 1'b0         ),
          .xy_id_i        ( my_xy_id     ),
          .id_route_map_i ( '0           ),
          .valid_i        ( valid_in_v   ),
          .ready_o        ( ready_out_v  ),
          .data_i         ( data_in_v    ),
          .credit_o       ( credit_out_v ),
          .valid_o        ( valid_out_v  ),
          .ready_i        ( ready_in_v   ),
          .data_o         ( data_out_v   ),
          .credit_i       ( credit_in_v  ),
          .offload_req_o  (              ),
          .offload_rsp_i  ( '0           )
        );
      end
    end
  endgenerate

  // Hardware Performance Counters
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      perf_l2_inj_beats_o <= 32'd0;
      perf_bcast_flits_o  <= 32'd0;
      perf_ucast_flits_o  <= 32'd0;
      for (int t = 0; t < N_TILES; t++) perf_tile_rx_beats_o[t] <= 32'd0;
    end else begin
      if (l2_inj_valid_i && l2_inj_ready_o) begin
        perf_l2_inj_beats_o <= perf_l2_inj_beats_o + 32'd1;
        if (l2_inj_bcast_i) perf_bcast_flits_o <= perf_bcast_flits_o + 32'd1;
        else                perf_ucast_flits_o <= perf_ucast_flits_o + 32'd1;
      end
      for (int t = 0; t < N_TILES; t++) begin
        if (tile_wide_rx_valid_o[t] && tile_wide_rx_ready_i[t]) begin
          perf_tile_rx_beats_o[t] <= perf_tile_rx_beats_o[t] + 32'd1;
        end
      end
    end
  end

endmodule
