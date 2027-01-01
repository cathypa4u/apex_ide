// =============================================================================
// APEX-LLM v56: TeraNoC 2-Plane (2x512b) Traffic Steering & Load-Balancer
// -----------------------------------------------------------------------------
// Steers wide 512b requests from an apex_tile (or xDMA) across:
//   - Plane 0 (`p0_*`): floo_apex_u_noc (Unicast-only, lean Weight/KV plane)
//   - Plane 1 (`p1_*`): floo_apex_c_noc (Collective Multicast/Reduce/Barrier)
//
// Configurable Modes (`cfg_mode_i`):
//   - 2'd0 (ASYMMETRIC_SPLIT) : Collective -> P1, Unicast -> P0 (zero HoL)
//   - 2'd1 (ADDR_INTERLEAVE)  : Collective -> P1, Unicast striped by addr[ILV_BIT]
//   - 2'd2 (LOAD_BALANCE_RR)  : Collective -> P1, Unicast picks ready plane (RR tie-break)
//
// 1 GHz timing: pure 1-level steering mux + single 1-bit RR state FF.
// =============================================================================
`timescale 1ns/1ps

module apex_noc_plane_router #(
  parameter int unsigned DATA_W  = 512,
  parameter int unsigned ADDR_W  = 48,
  parameter int unsigned ILV_BIT = 6   // bit 6 = 64B (512b beat) stripe
)(
  input  logic              clk_i,
  input  logic              rst_ni,

  input  logic [1:0]        cfg_mode_i,

  // Upstream tile / xDMA wide request
  input  logic              req_valid_i,
  output logic              req_ready_o,
  input  logic              req_is_coll_i,   // 1 = Multicast / Reduce / Barrier
  input  logic [ADDR_W-1:0] req_addr_i,
  input  logic [DATA_W-1:0] req_data_i,

  // Plane 0: Unicast-only FlooNoC (`floo_apex_u_noc`)
  output logic              p0_valid_o,
  input  logic              p0_ready_i,
  output logic [ADDR_W-1:0] p0_addr_o,
  output logic [DATA_W-1:0] p0_data_o,

  // Plane 1: Collective FlooNoC (`floo_apex_c_noc`)
  output logic              p1_valid_o,
  input  logic              p1_ready_i,
  output logic [ADDR_W-1:0] p1_addr_o,
  output logic [DATA_W-1:0] p1_data_o,

  // Telemetry counters
  output logic [31:0]       perf_p0_tx_o,
  output logic [31:0]       perf_p1_tx_o,
  output logic [31:0]       perf_coll_tx_o
);

  logic rr_q;
  logic sel_p1;

  always_comb begin
    if (req_is_coll_i) begin
      // Collectives (Multicast / Reduction / Barrier) MUST go to Plane 1
      sel_p1 = 1'b1;
    end else begin
      unique case (cfg_mode_i)
        2'd0:    sel_p1 = 1'b0;                     // Asymmetric Split: Unicast -> P0
        2'd1:    sel_p1 = req_addr_i[ILV_BIT];      // TeraNoC Address-Interleaved 2x512b
        2'd2: begin                                 // Load-Balance: pick ready plane, RR tie-break
          if (p0_ready_i && !p1_ready_i)      sel_p1 = 1'b0;
          else if (!p0_ready_i && p1_ready_i) sel_p1 = 1'b1;
          else                                sel_p1 = rr_q;
        end
        default: sel_p1 = 1'b0;
      endcase
    end
  end

  assign p0_valid_o = req_valid_i && !sel_p1;
  assign p1_valid_o = req_valid_i &&  sel_p1;
  assign req_ready_o = sel_p1 ? p1_ready_i : p0_ready_i;

  assign p0_addr_o = req_addr_i;
  assign p0_data_o = req_data_i;
  assign p1_addr_o = req_addr_i;
  assign p1_data_o = req_data_i;

  wire p0_fire = p0_valid_o && p0_ready_i;
  wire p1_fire = p1_valid_o && p1_ready_i;

  logic [31:0] p0_cnt_q, p1_cnt_q, coll_cnt_q;
  assign perf_p0_tx_o   = p0_cnt_q;
  assign perf_p1_tx_o   = p1_cnt_q;
  assign perf_coll_tx_o = coll_cnt_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      rr_q       <= 1'b0;
      p0_cnt_q   <= 32'd0;
      p1_cnt_q   <= 32'd0;
      coll_cnt_q <= 32'd0;
    end else begin
      if (p0_fire) begin
        p0_cnt_q <= p0_cnt_q + 32'd1;
        if (!req_is_coll_i && cfg_mode_i == 2'd2) rr_q <= 1'b1;
      end
      if (p1_fire) begin
        p1_cnt_q <= p1_cnt_q + 32'd1;
        if (req_is_coll_i) coll_cnt_q <= coll_cnt_q + 32'd1;
        else if (cfg_mode_i == 2'd2) rr_q <= 1'b0;
      end
    end
  end

endmodule
