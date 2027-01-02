// =============================================================================
// APEX-LLM v68: Upstream `pulp-platform/axi` `axi_xbar` Wrapper with Sparse Matrix
// -----------------------------------------------------------------------------
// Directly reuses upstream `.bender/.../axi/src/axi_xbar.sv` for Full AXI4
// (AW/W/B/AR/R) intra-Pod U-plane interconnect (`N_TILES + N_EXT_U` = 6x6).
//
// Sparse Connectivity Modes (`SPARSE_MODE`):
//   0 = FULL            : Dense (N_PORTS x N_PORTS) connectivity
//   1 = NO_EXT_LOOPBACK : Disables Ext<->Ext crosspoints (saves N_EXT_U^2 links)
//   2 = SPARSE_PAIRED   : Ext<->Ext=0 AND Tile_i <-> Ext_(i % N_EXT_U) only
//                         (cuts Tile<->Ext crosspoints by N_EXT_U x!)
//   3 = CUSTOM          : Uses explicit `CUSTOM_CONN` [N_PORTS][N_PORTS] bitmap
//
// Unmapped/blocked sparse paths return standard `axi_pkg::RESP_DECERR` safely.
// =============================================================================
`include "axi/typedef.svh"
`timescale 1ns/1ps

module apex_pod_axi_xbar #(
  parameter int unsigned N_TILES     = 4,
  parameter int unsigned N_EXT_U     = 2,
  parameter int unsigned N_PORTS     = N_TILES + N_EXT_U,  // default 6x6
  parameter int unsigned ADDR_W      = 48,
  parameter int unsigned DATA_W      = 512,
  parameter int unsigned SLV_ID_W    = 4,
  parameter int unsigned USER_W      = 1,
  parameter int unsigned MAX_TRANS   = 8,
  parameter int unsigned SPARSE_MODE = 1,                  // 0=FULL, 1=NO_EXT_LOOPBACK, 2=SPARSE_PAIRED, 3=CUSTOM
  parameter bit [N_PORTS-1:0][N_PORTS-1:0] CUSTOM_CONN = '1,
  parameter logic [ADDR_W-1:0] TILE_L1_BASE   = 48'h0000_1000_0000,
  parameter logic [ADDR_W-1:0] TILE_L1_STRIDE = 48'h0000_0020_0000, // 2 MB window per tile
  parameter logic [ADDR_W-1:0] EXT_BASE       = 48'h0000_8000_0000,
  parameter logic [ADDR_W-1:0] EXT_STRIDE     = 48'h0000_2000_0000, // 512 MB window per Ext U plane
  localparam int unsigned MST_ID_W   = SLV_ID_W + ((N_PORTS <= 1) ? 1 : $clog2(N_PORTS)),
  localparam int unsigned STRB_W     = DATA_W / 8
)(
  input  logic                                    clk_i,
  input  logic                                    rst_ni,
  input  logic                                    test_i,

  // ---------------------------------------------------------------------------
  // Slave Ports (from Local Tiles [0..N_TILES-1] + Ext U Planes [N_TILES..N_PORTS-1])
  // ---------------------------------------------------------------------------
  input  logic [N_PORTS-1:0]                      slv_aw_valid_i,
  output logic [N_PORTS-1:0]                      slv_aw_ready_o,
  input  logic [N_PORTS-1:0][ADDR_W-1:0]          slv_aw_addr_i,
  input  logic [N_PORTS-1:0][SLV_ID_W-1:0]        slv_aw_id_i,
  input  logic [N_PORTS-1:0][7:0]                 slv_aw_len_i,
  input  logic [N_PORTS-1:0][2:0]                 slv_aw_size_i,
  input  logic [N_PORTS-1:0][1:0]                 slv_aw_burst_i,

  input  logic [N_PORTS-1:0]                      slv_w_valid_i,
  output logic [N_PORTS-1:0]                      slv_w_ready_o,
  input  logic [N_PORTS-1:0][DATA_W-1:0]          slv_w_data_i,
  input  logic [N_PORTS-1:0][STRB_W-1:0]          slv_w_strb_i,
  input  logic [N_PORTS-1:0]                      slv_w_last_i,

  output logic [N_PORTS-1:0]                      slv_b_valid_o,
  input  logic [N_PORTS-1:0]                      slv_b_ready_i,
  output logic [N_PORTS-1:0][SLV_ID_W-1:0]        slv_b_id_o,
  output logic [N_PORTS-1:0][1:0]                 slv_b_resp_o,

  input  logic [N_PORTS-1:0]                      slv_ar_valid_i,
  output logic [N_PORTS-1:0]                      slv_ar_ready_o,
  input  logic [N_PORTS-1:0][ADDR_W-1:0]          slv_ar_addr_i,
  input  logic [N_PORTS-1:0][SLV_ID_W-1:0]        slv_ar_id_i,
  input  logic [N_PORTS-1:0][7:0]                 slv_ar_len_i,
  input  logic [N_PORTS-1:0][2:0]                 slv_ar_size_i,
  input  logic [N_PORTS-1:0][1:0]                 slv_ar_burst_i,

  output logic [N_PORTS-1:0]                      slv_r_valid_o,
  input  logic [N_PORTS-1:0]                      slv_r_ready_i,
  output logic [N_PORTS-1:0][DATA_W-1:0]          slv_r_data_o,
  output logic [N_PORTS-1:0][SLV_ID_W-1:0]        slv_r_id_o,
  output logic [N_PORTS-1:0][1:0]                 slv_r_resp_o,
  output logic [N_PORTS-1:0]                      slv_r_last_o,

  // ---------------------------------------------------------------------------
  // Master Ports (to Local Tiles [0..N_TILES-1] + Ext U Planes [N_TILES..N_PORTS-1])
  // ---------------------------------------------------------------------------
  output logic [N_PORTS-1:0]                      mst_aw_valid_o,
  input  logic [N_PORTS-1:0]                      mst_aw_ready_i,
  output logic [N_PORTS-1:0][ADDR_W-1:0]          mst_aw_addr_o,
  output logic [N_PORTS-1:0][MST_ID_W-1:0]        mst_aw_id_o,
  output logic [N_PORTS-1:0][7:0]                 mst_aw_len_o,
  output logic [N_PORTS-1:0][2:0]                 mst_aw_size_o,
  output logic [N_PORTS-1:0][1:0]                 mst_aw_burst_o,

  output logic [N_PORTS-1:0]                      mst_w_valid_o,
  input  logic [N_PORTS-1:0]                      mst_w_ready_i,
  output logic [N_PORTS-1:0][DATA_W-1:0]          mst_w_data_o,
  output logic [N_PORTS-1:0][STRB_W-1:0]          mst_w_strb_o,
  output logic [N_PORTS-1:0]                      mst_w_last_o,

  input  logic [N_PORTS-1:0]                      mst_b_valid_i,
  output logic [N_PORTS-1:0]                      mst_b_ready_o,
  input  logic [N_PORTS-1:0][MST_ID_W-1:0]        mst_b_id_i,
  input  logic [N_PORTS-1:0][1:0]                 mst_b_resp_i,

  output logic [N_PORTS-1:0]                      mst_ar_valid_o,
  input  logic [N_PORTS-1:0]                      mst_ar_ready_i,
  output logic [N_PORTS-1:0][ADDR_W-1:0]          mst_ar_addr_o,
  output logic [N_PORTS-1:0][MST_ID_W-1:0]        mst_ar_id_o,
  output logic [N_PORTS-1:0][7:0]                 mst_ar_len_o,
  output logic [N_PORTS-1:0][2:0]                 mst_ar_size_o,
  output logic [N_PORTS-1:0][1:0]                 mst_ar_burst_o,

  input  logic [N_PORTS-1:0]                      mst_r_valid_i,
  output logic [N_PORTS-1:0]                      mst_r_ready_o,
  input  logic [N_PORTS-1:0][DATA_W-1:0]          mst_r_data_i,
  input  logic [N_PORTS-1:0][MST_ID_W-1:0]        mst_r_id_i,
  input  logic [N_PORTS-1:0][1:0]                 mst_r_resp_i,
  input  logic [N_PORTS-1:0]                      mst_r_last_i,

  // Hardware Telemetry
  output logic [31:0]                             perf_aw_beats_o,
  output logic [31:0]                             perf_ar_beats_o,
  output logic [31:0]                             perf_r_beats_o,
  output logic [31:0]                             perf_active_links_o
);

  // ---------------------------------------------------------------------------
  // Compute Sparse Connectivity Matrix [NoSlvPorts][NoMstPorts]
  // ---------------------------------------------------------------------------
  function automatic bit [N_PORTS-1:0][N_PORTS-1:0] build_conn_matrix();
    bit [N_PORTS-1:0][N_PORTS-1:0] mat;
    mat = '0;
    for (int s = 0; s < N_PORTS; s++) begin
      for (int m = 0; m < N_PORTS; m++) begin
        if (SPARSE_MODE == 0) begin
          mat[s][m] = 1'b1;
        end else if (SPARSE_MODE == 1) begin
          // NO_EXT_LOOPBACK: drop Ext <-> Ext crosspoints
          if ((s >= N_TILES) && (m >= N_TILES)) mat[s][m] = 1'b0;
          else                                 mat[s][m] = 1'b1;
        end else if (SPARSE_MODE == 2) begin
          // SPARSE_PAIRED: Ext<->Ext=0, Tile_i <-> Ext_(i % N_EXT_U) only
          if ((s >= N_TILES) && (m >= N_TILES)) begin
            mat[s][m] = 1'b0;
          end else if ((s < N_TILES) && (m >= N_TILES)) begin
            mat[s][m] = ((s % N_EXT_U) == (m - N_TILES));
          end else if ((s >= N_TILES) && (m < N_TILES)) begin
            mat[s][m] = ((m % N_EXT_U) == (s - N_TILES));
          end else begin
            mat[s][m] = 1'b1; // Tile <-> Tile L1 sharing enabled
          end
        end else begin
          mat[s][m] = CUSTOM_CONN[s][m];
        end
      end
    end
    return mat;
  endfunction

  function automatic int unsigned count_active_links(input bit [N_PORTS-1:0][N_PORTS-1:0] mat);
    int unsigned cnt;
    cnt = 0;
    for (int s = 0; s < N_PORTS; s++) begin
      for (int m = 0; m < N_PORTS; m++) begin
        if (mat[s][m]) cnt++;
      end
    end
    return cnt;
  endfunction

  localparam bit [N_PORTS-1:0][N_PORTS-1:0] CONN_MATRIX  = build_conn_matrix();
  localparam int unsigned                   ACTIVE_LINKS = count_active_links(CONN_MATRIX);
  assign perf_active_links_o = 32'(ACTIVE_LINKS);

  // ---------------------------------------------------------------------------
  // Upstream `axi_xbar` Configuration (1 GHz Timing Closure via CUT_ALL_AX)
  // ---------------------------------------------------------------------------
  localparam axi_pkg::xbar_cfg_t XBAR_CFG = '{
    NoSlvPorts         : N_PORTS,
    NoMstPorts         : N_PORTS,
    MaxMstTrans        : MAX_TRANS,
    MaxSlvTrans        : MAX_TRANS,
    FallThrough        : 1'b0,
    LatencyMode        : axi_pkg::CUT_ALL_AX,
    PipelineStages     : 0,
    AxiIdWidthSlvPorts : SLV_ID_W,
    AxiIdUsedSlvPorts  : SLV_ID_W,
    UniqueIds          : 1'b0,
    AxiAddrWidth       : ADDR_W,
    AxiDataWidth       : DATA_W,
    NoAddrRules        : N_PORTS
  };

  typedef logic [MST_ID_W-1:0] id_mst_t;
  typedef logic [SLV_ID_W-1:0] id_slv_t;
  typedef logic [ADDR_W-1:0]   addr_t;
  typedef logic [DATA_W-1:0]   data_t;
  typedef logic [STRB_W-1:0]   strb_t;
  typedef logic [USER_W-1:0]   user_t;

  `AXI_TYPEDEF_AW_CHAN_T(mst_aw_chan_t, addr_t, id_mst_t, user_t)
  `AXI_TYPEDEF_AW_CHAN_T(slv_aw_chan_t, addr_t, id_slv_t, user_t)
  `AXI_TYPEDEF_W_CHAN_T(w_chan_t, data_t, strb_t, user_t)
  `AXI_TYPEDEF_B_CHAN_T(mst_b_chan_t, id_mst_t, user_t)
  `AXI_TYPEDEF_B_CHAN_T(slv_b_chan_t, id_slv_t, user_t)
  `AXI_TYPEDEF_AR_CHAN_T(mst_ar_chan_t, addr_t, id_mst_t, user_t)
  `AXI_TYPEDEF_AR_CHAN_T(slv_ar_chan_t, addr_t, id_slv_t, user_t)
  `AXI_TYPEDEF_R_CHAN_T(mst_r_chan_t, data_t, id_mst_t, user_t)
  `AXI_TYPEDEF_R_CHAN_T(slv_r_chan_t, data_t, id_slv_t, user_t)
  `AXI_TYPEDEF_REQ_T(mst_req_t, mst_aw_chan_t, w_chan_t, mst_ar_chan_t)
  `AXI_TYPEDEF_REQ_T(slv_req_t, slv_aw_chan_t, w_chan_t, slv_ar_chan_t)
  `AXI_TYPEDEF_RESP_T(mst_resp_t, mst_b_chan_t, mst_r_chan_t)
  `AXI_TYPEDEF_RESP_T(slv_resp_t, slv_b_chan_t, slv_r_chan_t)

  typedef struct packed {
    int unsigned idx;
    addr_t       start_addr;
    addr_t       end_addr;
  } rule_t;

  slv_req_t  [N_PORTS-1:0] slv_reqs;
  slv_resp_t [N_PORTS-1:0] slv_resps;
  mst_req_t  [N_PORTS-1:0] mst_reqs;
  mst_resp_t [N_PORTS-1:0] mst_resps;
  rule_t     [N_PORTS-1:0] addr_map;

  for (genvar p = 0; p < N_PORTS; p++) begin : gen_ports
    // Slave port pack
    always_comb begin
      slv_reqs[p]             = '0;
      slv_reqs[p].aw_valid    = slv_aw_valid_i[p];
      slv_reqs[p].aw.id       = slv_aw_id_i[p];
      slv_reqs[p].aw.addr     = slv_aw_addr_i[p];
      slv_reqs[p].aw.len      = slv_aw_len_i[p];
      slv_reqs[p].aw.size     = slv_aw_size_i[p];
      slv_reqs[p].aw.burst    = slv_aw_burst_i[p];
      slv_reqs[p].w_valid     = slv_w_valid_i[p];
      slv_reqs[p].w.data      = slv_w_data_i[p];
      slv_reqs[p].w.strb      = slv_w_strb_i[p];
      slv_reqs[p].w.last      = slv_w_last_i[p];
      slv_reqs[p].b_ready     = slv_b_ready_i[p];
      slv_reqs[p].ar_valid    = slv_ar_valid_i[p];
      slv_reqs[p].ar.id       = slv_ar_id_i[p];
      slv_reqs[p].ar.addr     = slv_ar_addr_i[p];
      slv_reqs[p].ar.len      = slv_ar_len_i[p];
      slv_reqs[p].ar.size     = slv_ar_size_i[p];
      slv_reqs[p].ar.burst    = slv_ar_burst_i[p];
      slv_reqs[p].r_ready     = slv_r_ready_i[p];
    end

    assign slv_aw_ready_o[p] = slv_resps[p].aw_ready;
    assign slv_w_ready_o[p]  = slv_resps[p].w_ready;
    assign slv_b_valid_o[p]  = slv_resps[p].b_valid;
    assign slv_b_id_o[p]     = slv_resps[p].b.id;
    assign slv_b_resp_o[p]   = slv_resps[p].b.resp;
    assign slv_ar_ready_o[p] = slv_resps[p].ar_ready;
    assign slv_r_valid_o[p]  = slv_resps[p].r_valid;
    assign slv_r_data_o[p]   = slv_resps[p].r.data;
    assign slv_r_id_o[p]     = slv_resps[p].r.id;
    assign slv_r_resp_o[p]   = slv_resps[p].r.resp;
    assign slv_r_last_o[p]   = slv_resps[p].r.last;

    // Master port unpack
    assign mst_aw_valid_o[p] = mst_reqs[p].aw_valid;
    assign mst_aw_addr_o[p]  = mst_reqs[p].aw.addr;
    assign mst_aw_id_o[p]    = mst_reqs[p].aw.id;
    assign mst_aw_len_o[p]   = mst_reqs[p].aw.len;
    assign mst_aw_size_o[p]  = mst_reqs[p].aw.size;
    assign mst_aw_burst_o[p] = mst_reqs[p].aw.burst;
    assign mst_w_valid_o[p]  = mst_reqs[p].w_valid;
    assign mst_w_data_o[p]   = mst_reqs[p].w.data;
    assign mst_w_strb_o[p]   = mst_reqs[p].w.strb;
    assign mst_w_last_o[p]   = mst_reqs[p].w.last;
    assign mst_b_ready_o[p]  = mst_reqs[p].b_ready;
    assign mst_ar_valid_o[p] = mst_reqs[p].ar_valid;
    assign mst_ar_addr_o[p]  = mst_reqs[p].ar.addr;
    assign mst_ar_id_o[p]    = mst_reqs[p].ar.id;
    assign mst_ar_len_o[p]   = mst_reqs[p].ar.len;
    assign mst_ar_size_o[p]  = mst_reqs[p].ar.size;
    assign mst_ar_burst_o[p] = mst_reqs[p].ar.burst;
    assign mst_r_ready_o[p]  = mst_reqs[p].r_ready;

    always_comb begin
      mst_resps[p]          = '0;
      mst_resps[p].aw_ready = mst_aw_ready_i[p];
      mst_resps[p].w_ready  = mst_w_ready_i[p];
      mst_resps[p].b_valid  = mst_b_valid_i[p];
      mst_resps[p].b.id     = mst_b_id_i[p];
      mst_resps[p].b.resp   = mst_b_resp_i[p];
      mst_resps[p].ar_ready = mst_ar_ready_i[p];
      mst_resps[p].r_valid  = mst_r_valid_i[p];
      mst_resps[p].r.data   = mst_r_data_i[p];
      mst_resps[p].r.id     = mst_r_id_i[p];
      mst_resps[p].r.resp   = mst_r_resp_i[p];
      mst_resps[p].r.last   = mst_r_last_i[p];
    end

    // Address Map Rules: [0..N_TILES-1] = Tile L1 windows, [N_TILES..N_PORTS-1] = Ext U planes
    if (p < N_TILES) begin : gen_tile_rule
      assign addr_map[p] = '{
        idx        : p,
        start_addr : TILE_L1_BASE + addr_t'(p) * TILE_L1_STRIDE,
        end_addr   : TILE_L1_BASE + addr_t'(p + 1) * TILE_L1_STRIDE
      };
    end else begin : gen_ext_rule
      localparam int unsigned EXT_IDX = p - N_TILES;
      assign addr_map[p] = '{
        idx        : p,
        start_addr : EXT_BASE + addr_t'(EXT_IDX) * EXT_STRIDE,
        end_addr   : EXT_BASE + addr_t'(EXT_IDX + 1) * EXT_STRIDE
      };
    end
  end

  // Instantiate REAL Upstream `pulp-platform/axi` `axi_xbar`
  axi_xbar #(
    .Cfg           ( XBAR_CFG      ),
    .ATOPs         ( 1'b0          ),
    .Connectivity  ( CONN_MATRIX   ),
    .slv_aw_chan_t ( slv_aw_chan_t ),
    .mst_aw_chan_t ( mst_aw_chan_t ),
    .w_chan_t      ( w_chan_t      ),
    .slv_b_chan_t  ( slv_b_chan_t  ),
    .mst_b_chan_t  ( mst_b_chan_t  ),
    .slv_ar_chan_t ( slv_ar_chan_t ),
    .mst_ar_chan_t ( mst_ar_chan_t ),
    .slv_r_chan_t  ( slv_r_chan_t  ),
    .mst_r_chan_t  ( mst_r_chan_t  ),
    .slv_req_t     ( slv_req_t     ),
    .slv_resp_t    ( slv_resp_t    ),
    .mst_req_t     ( mst_req_t     ),
    .mst_resp_t    ( mst_resp_t    ),
    .rule_t        ( rule_t        )
  ) i_axi_xbar (
    .clk_i                 ( clk_i      ),
    .rst_ni                ( rst_ni     ),
    .test_i                ( test_i     ),
    .slv_ports_req_i       ( slv_reqs   ),
    .slv_ports_resp_o      ( slv_resps  ),
    .mst_ports_req_o       ( mst_reqs   ),
    .mst_ports_resp_i      ( mst_resps  ),
    .addr_map_i            ( addr_map   ),
    .en_default_mst_port_i ( '0         ),
    .default_mst_port_i    ( '0         )
  );

  // Telemetry
  logic [31:0] aw_cnt_q, ar_cnt_q, r_cnt_q;
  logic [31:0] aw_inc, ar_inc, r_inc;
  assign perf_aw_beats_o = aw_cnt_q;
  assign perf_ar_beats_o = ar_cnt_q;
  assign perf_r_beats_o  = r_cnt_q;

  always_comb begin
    aw_inc = 32'd0;
    ar_inc = 32'd0;
    r_inc  = 32'd0;
    for (int p = 0; p < N_PORTS; p++) begin
      if (slv_aw_valid_i[p] && slv_aw_ready_o[p]) aw_inc += 32'd1;
      if (slv_ar_valid_i[p] && slv_ar_ready_o[p]) ar_inc += 32'd1;
      if (slv_r_valid_o[p]  && slv_r_ready_i[p])  r_inc  += 32'd1;
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      aw_cnt_q <= 32'd0;
      ar_cnt_q <= 32'd0;
      r_cnt_q  <= 32'd0;
    end else begin
      aw_cnt_q <= aw_cnt_q + aw_inc;
      ar_cnt_q <= ar_cnt_q + ar_inc;
      r_cnt_q  <= r_cnt_q  + r_inc;
    end
  end

endmodule
