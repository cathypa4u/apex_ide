// =============================================================================
// APEX RVV-CC Multi-Lane HCI <-> 1024-bit Wide VLSU Adapter (v22 — Zone B)
// -----------------------------------------------------------------------------
// Solves the width mismatch when physically binding upstream PULP `rvv_cc`:
//   - Upstream `spatz_vlsu` emits NUM_PORTS narrow HCI ports (e.g., 16x64b or
//     32x32b = 1024b aggregate).
//   - APEX `apex_spatz_vlsu_streamer` expects a single 1024-bit wide Mode-A
//     VLSU port (`vlsu_req_o`, `vlsu_addr_o`, `vlsu_wdata_o`, `vlsu_rdata_i`).
//
// Operation:
//   - Coalescing Fast Path: All active narrow ports targeting the SAME
//     1024-bit aligned line (`addr[31:LINE_SHIFT]`) and same R/W direction are
//     packed into a SINGLE 1024-bit beat in 1 cycle (100% peak BW!).
//   - Non-Aligned / Strided Path: Ports targeting a different 1024-bit line
//     wait and are granted in subsequent cycles via priority-base coalescing.
//   - Read Response Scattering: An 8-deep metadata FIFO records the lane mask
//     and lane-offset mapping so returning 1024-bit `vlsu_rdata_i` is routed
//     back to the exact requesting narrow HCI lanes.
// =============================================================================
module apex_rvv_cc_hci_wide_adapter #(
  parameter int unsigned NUM_PORTS   = 16,
  parameter int unsigned LANE_W      = 64,
  parameter int unsigned WIDE_W      = 1024,
  parameter int unsigned ADDR_W      = 32,
  parameter int unsigned RSP_FIFO_D  = 8
)(
  input  logic                                clk_i,
  input  logic                                rst_ni,

  // Upstream RVV-CC Multi-Lane Narrow HCI Ports
  input  logic [NUM_PORTS-1:0]                hci_req_i,
  output logic [NUM_PORTS-1:0]                hci_gnt_o,
  input  logic [NUM_PORTS-1:0]                hci_we_i,
  input  logic [NUM_PORTS-1:0][ADDR_W-1:0]    hci_addr_i,
  input  logic [NUM_PORTS-1:0][LANE_W-1:0]    hci_wdata_i,
  output logic [NUM_PORTS-1:0][LANE_W-1:0]    hci_rdata_o,
  output logic [NUM_PORTS-1:0]                hci_rvalid_o,

  // Downstream Single 1024-bit Wide Port -> apex_spatz_vlsu_streamer (Mode A)
  output logic                                vlsu_req_o,
  input  logic                                vlsu_gnt_i,
  output logic                                vlsu_we_o,
  output logic [ADDR_W-1:0]                   vlsu_addr_o,
  output logic [WIDE_W-1:0]                   vlsu_wdata_o,
  input  logic [WIDE_W-1:0]                   vlsu_rdata_i,
  input  logic                                vlsu_rvalid_i,

  // Telemetry
  output logic [31:0]                         perf_coalesced_beats_o,
  output logic [31:0]                         perf_split_beats_o
);

  localparam int unsigned WIDE_BYTES = WIDE_W / 8;
  localparam int unsigned LANE_BYTES = LANE_W / 8;
  localparam int unsigned LINE_SHIFT = $clog2(WIDE_BYTES);
  localparam int unsigned LANE_SHIFT = $clog2(LANE_BYTES);
  localparam int unsigned NUM_SLOTS  = WIDE_W / LANE_W;
  localparam int unsigned SLOT_W     = (NUM_SLOTS > 1) ? $clog2(NUM_SLOTS) : 1;
  localparam int unsigned PTR_W      = $clog2(RSP_FIFO_D);

  // 1. Pick anchor port (lowest-index active requesting port)
  logic                         any_req;
  logic                         anchor_we;
  logic [ADDR_W-1:LINE_SHIFT]   anchor_line;
  logic [NUM_PORTS-1:0]         match_mask;
  logic                         has_unmatched_req;

  always_comb begin
    any_req     = 1'b0;
    anchor_we   = 1'b0;
    anchor_line = '0;
    for (int p = NUM_PORTS - 1; p >= 0; p--) begin
      if (hci_req_i[p]) begin
        any_req     = 1'b1;
        anchor_we   = hci_we_i[p];
        anchor_line = hci_addr_i[p][ADDR_W-1:LINE_SHIFT];
      end
    end

    match_mask        = '0;
    has_unmatched_req = 1'b0;
    for (int p = 0; p < NUM_PORTS; p++) begin
      if (hci_req_i[p]) begin
        if ((hci_addr_i[p][ADDR_W-1:LINE_SHIFT] == anchor_line) && (hci_we_i[p] == anchor_we)) begin
          match_mask[p] = 1'b1;
        end else begin
          has_unmatched_req = 1'b1;
        end
      end
    end
  end

  // 2. Pack matched write lanes into 1024-bit wide bus
  logic [WIDE_W-1:0] packed_wdata;
  logic [NUM_PORTS-1:0][SLOT_W-1:0] req_slot_idx;

  always_comb begin
    packed_wdata = '0;
    for (int p = 0; p < NUM_PORTS; p++) begin
      req_slot_idx[p] = hci_addr_i[p][LANE_SHIFT +: SLOT_W];
      if (match_mask[p] && anchor_we) begin
        packed_wdata[req_slot_idx[p] * LANE_W +: LANE_W] = hci_wdata_i[p];
      end
    end
  end

  // 3. In-flight Read Response Metadata FIFO
  logic [NUM_PORTS-1:0]                fifo_mask_q [0:RSP_FIFO_D-1];
  logic [NUM_PORTS-1:0][SLOT_W-1:0]    fifo_slot_q [0:RSP_FIFO_D-1];
  logic [PTR_W-1:0]                    wptr_q, rptr_q;
  logic [PTR_W:0]                      cnt_q;
  logic [31:0]                         coalesced_cnt_q, split_cnt_q;

  wire fifo_full  = (cnt_q == (PTR_W+1)'(RSP_FIFO_D));
  wire fifo_empty = (cnt_q == '0);
  wire can_issue  = any_req && (anchor_we || !fifo_full);

  assign vlsu_req_o   = can_issue;
  assign vlsu_we_o    = anchor_we;
  assign vlsu_addr_o  = {anchor_line, {LINE_SHIFT{1'b0}}};
  assign vlsu_wdata_o = packed_wdata;

  wire issue_fire = vlsu_req_o && vlsu_gnt_i;
  wire rd_push    = issue_fire && !anchor_we;
  wire rd_pop     = vlsu_rvalid_i && !fifo_empty;

  assign hci_gnt_o = issue_fire ? match_mask : '0;

  // 4. Scatter returning 1024-bit read beat to original narrow HCI lanes
  always_comb begin
    hci_rvalid_o = '0;
    hci_rdata_o  = '0;
    if (rd_pop) begin
      for (int p = 0; p < NUM_PORTS; p++) begin
        if (fifo_mask_q[rptr_q][p]) begin
          hci_rvalid_o[p] = 1'b1;
          hci_rdata_o[p]  = vlsu_rdata_i[fifo_slot_q[rptr_q][p] * LANE_W +: LANE_W];
        end
      end
    end
  end

  assign perf_coalesced_beats_o = coalesced_cnt_q;
  assign perf_split_beats_o     = split_cnt_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      wptr_q          <= '0;
      rptr_q          <= '0;
      cnt_q           <= '0;
      coalesced_cnt_q <= 32'd0;
      split_cnt_q     <= 32'd0;
      for (int i = 0; i < RSP_FIFO_D; i++) begin
        fifo_mask_q[i] <= '0;
        fifo_slot_q[i] <= '0;
      end
    end else begin
      if (rd_push) begin
        fifo_mask_q[wptr_q] <= match_mask;
        fifo_slot_q[wptr_q] <= req_slot_idx;
        wptr_q              <= wptr_q + PTR_W'(1);
      end
      if (rd_pop) begin
        rptr_q <= rptr_q + PTR_W'(1);
      end
      unique case ({rd_push, rd_pop})
        2'b10:   cnt_q <= cnt_q + (PTR_W+1)'(1);
        2'b01:   cnt_q <= cnt_q - (PTR_W+1)'(1);
        default: cnt_q <= cnt_q;
      endcase

      if (issue_fire) begin
        if (has_unmatched_req) split_cnt_q     <= split_cnt_q + 32'd1;
        else                   coalesced_cnt_q <= coalesced_cnt_q + 32'd1;
      end
    end
  end

endmodule
