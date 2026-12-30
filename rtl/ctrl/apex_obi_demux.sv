// =============================================================================
// APEX-LLM v49: OBI 1.2 Protocol-Compliant 1-to-N Demultiplexer
// -----------------------------------------------------------------------------
// When `USE_UPSTREAM_OBI` is defined, wraps the REAL upstream
// `pulp-platform/obi` (`obi_demux.sv`) module directly with zero functional
// duplication. Standalone unit builds without `obi` flist fall back to the
// compact in-order FIFO implementation.
// =============================================================================
`timescale 1ns/1ps

`ifdef USE_UPSTREAM_OBI
`include "obi/typedef.svh"
`endif

module apex_obi_demux #(
  parameter int unsigned NUM_SLAVES      = 4,
  parameter int unsigned MAX_OUTSTANDING = 4,
  parameter int unsigned ADDR_W          = 32,
  parameter int unsigned DATA_W          = 32
)(
  input  logic                                    clk_i,
  input  logic                                    rst_ni,

  // Master OBI Port (from CV32E40X Data LSU)
  input  logic                                    m_req_i,
  output logic                                    m_gnt_o,
  input  logic                                    m_we_i,
  input  logic [DATA_W/8-1:0]                     m_be_i,
  input  logic [ADDR_W-1:0]                       m_addr_i,
  input  logic [DATA_W-1:0]                       m_wdata_i,
  output logic                                    m_rvalid_o,
  output logic [DATA_W-1:0]                       m_rdata_o,
  output logic                                    m_err_o,

  // Address-Decoded Target Slave Select (combinational from address map)
  input  logic [$clog2(NUM_SLAVES)-1:0]           s_sel_i,

  // Downstream Slave OBI Ports
  output logic [NUM_SLAVES-1:0]                   s_req_o,
  input  logic [NUM_SLAVES-1:0]                   s_gnt_i,
  output logic [NUM_SLAVES-1:0]                   s_we_o,
  output logic [NUM_SLAVES-1:0][DATA_W/8-1:0]     s_be_o,
  output logic [NUM_SLAVES-1:0][ADDR_W-1:0]       s_addr_o,
  output logic [NUM_SLAVES-1:0][DATA_W-1:0]       s_wdata_o,
  input  logic [NUM_SLAVES-1:0]                   s_rvalid_i,
  input  logic [NUM_SLAVES-1:0][DATA_W-1:0]       s_rdata_i,
  input  logic [NUM_SLAVES-1:0]                   s_err_i
);

`ifdef USE_UPSTREAM_OBI
  localparam obi_pkg::obi_cfg_t ApexObiCfg = '{
    UseRReady:   1'b0,
    CombGnt:     1'b0,
    AddrWidth:   ADDR_W,
    DataWidth:   DATA_W,
    IdWidth:     1,
    Integrity:   1'b0,
    BeFull:      1'b1,
    OptionalCfg: obi_pkg::ObiMinimalOptionalConfig
  };

  `OBI_TYPEDEF_MINIMAL_A_OPTIONAL(apex_obi_a_opt_t)
  `OBI_TYPEDEF_MINIMAL_R_OPTIONAL(apex_obi_r_opt_t)
  `OBI_TYPEDEF_A_CHAN_T(apex_obi_a_t, ADDR_W, DATA_W, 1, apex_obi_a_opt_t)
  `OBI_TYPEDEF_R_CHAN_T(apex_obi_r_t, DATA_W, 1, apex_obi_r_opt_t)
  `OBI_TYPEDEF_REQ_T(apex_obi_req_t, apex_obi_a_t)
  `OBI_TYPEDEF_RSP_T(apex_obi_rsp_t, apex_obi_r_t)

  apex_obi_req_t                  sbr_req;
  apex_obi_rsp_t                  sbr_rsp;
  apex_obi_req_t [NUM_SLAVES-1:0] mgr_req;
  apex_obi_rsp_t [NUM_SLAVES-1:0] mgr_rsp;

  always_comb begin
    sbr_req.req          = m_req_i;
    sbr_req.a            = '0;
    sbr_req.a.addr       = m_addr_i;
    sbr_req.a.we         = m_we_i;
    sbr_req.a.be         = m_be_i;
    sbr_req.a.wdata      = m_wdata_i;

    m_gnt_o    = sbr_rsp.gnt;
    m_rvalid_o = sbr_rsp.rvalid;
    m_rdata_o  = sbr_rsp.r.rdata;
    m_err_o    = sbr_rsp.r.err;

    for (int i = 0; i < NUM_SLAVES; i++) begin
      s_req_o[i]       = mgr_req[i].req;
      s_we_o[i]        = mgr_req[i].a.we;
      s_be_o[i]        = mgr_req[i].a.be;
      s_addr_o[i]      = mgr_req[i].a.addr;
      s_wdata_o[i]     = mgr_req[i].a.wdata;

      mgr_rsp[i].gnt         = s_gnt_i[i];
      mgr_rsp[i].rvalid      = s_rvalid_i[i];
      mgr_rsp[i].r           = '0;
      mgr_rsp[i].r.rdata     = s_rdata_i[i];
      mgr_rsp[i].r.err       = s_err_i[i];
    end
  end

  obi_demux #(
    .ObiCfg      ( ApexObiCfg      ),
    .obi_req_t   ( apex_obi_req_t  ),
    .obi_rsp_t   ( apex_obi_rsp_t  ),
    .NumMgrPorts ( NUM_SLAVES      ),
    .NumMaxTrans ( MAX_OUTSTANDING )
  ) u_upstream_obi_demux (
    .clk_i             ( clk_i   ),
    .rst_ni            ( rst_ni  ),
    .sbr_port_select_i ( s_sel_i ),
    .sbr_port_req_i    ( sbr_req ),
    .sbr_port_rsp_o    ( sbr_rsp ),
    .mgr_ports_req_o   ( mgr_req ),
    .mgr_ports_rsp_i   ( mgr_rsp )
  );
`else
  localparam int unsigned SEL_W = $clog2(NUM_SLAVES);
  localparam int unsigned PTR_W = $clog2(MAX_OUTSTANDING);

  logic [SEL_W-1:0] fifo_sel_q [0:MAX_OUTSTANDING-1];
  logic [PTR_W-1:0] wptr_q, rptr_q;
  logic [PTR_W:0]   cnt_q;

  wire fifo_full  = (cnt_q == MAX_OUTSTANDING[PTR_W:0]);
  wire fifo_empty = (cnt_q == '0);
  wire [SEL_W-1:0] rsp_sel = fifo_empty ? '0 : fifo_sel_q[rptr_q];

  // Prevent OOO response collision: only accept new req to same slave or when empty
  wire allow_req = !fifo_full && (fifo_empty || (fifo_sel_q[rptr_q] == s_sel_i));

  always_comb begin
    s_req_o   = '0;
    s_we_o    = '0;
    s_be_o    = '0;
    s_addr_o  = '0;
    s_wdata_o = '0;
    for (int i = 0; i < NUM_SLAVES; i++) begin
      s_we_o[i]    = m_we_i;
      s_be_o[i]    = m_be_i;
      s_addr_o[i]  = m_addr_i;
      s_wdata_o[i] = m_wdata_i;
    end
    if (m_req_i && allow_req) begin
      s_req_o[s_sel_i] = 1'b1;
    end
  end

  assign m_gnt_o    = m_req_i && allow_req && s_gnt_i[s_sel_i];
  assign m_rvalid_o = !fifo_empty && s_rvalid_i[rsp_sel];
  assign m_rdata_o  = s_rdata_i[rsp_sel];
  assign m_err_o    = !fifo_empty && s_err_i[rsp_sel];

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      wptr_q <= '0;
      rptr_q <= '0;
      cnt_q  <= '0;
      for (int i = 0; i < MAX_OUTSTANDING; i++) fifo_sel_q[i] <= '0;
    end else begin
      logic do_push, do_pop;
      do_push = m_gnt_o;
      do_pop  = m_rvalid_o;
      if (do_push) begin
        fifo_sel_q[wptr_q] <= s_sel_i;
        wptr_q             <= wptr_q + 1'b1;
      end
      if (do_pop) begin
        rptr_q <= rptr_q + 1'b1;
      end
      case ({do_push, do_pop})
        2'b10: cnt_q <= cnt_q + 1'b1;
        2'b01: cnt_q <= cnt_q - 1'b1;
        default: ;
      endcase
    end
  end
`endif

endmodule
