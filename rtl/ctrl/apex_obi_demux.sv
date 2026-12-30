// =============================================================================
// APEX-LLM v48: OBI 1.2 Protocol-Compliant 1-to-N Demultiplexer
// -----------------------------------------------------------------------------
// Replaces ad-hoc combinational slave muxing with a proper OBI 1.2 demux:
//   - Tracks in-flight target port IDs in an ordered FIFO (`MAX_OUTSTANDING=4`)
//   - Guarantees strict OBI response routing (`rvalid`, `rdata`, `err`) even when
//     consecutive requests target different slaves with different latencies.
// =============================================================================
`timescale 1ns/1ps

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

endmodule
