// =============================================================================
// APEX-LLM v65: 6x6 Intra-Pod Synchronous Crossbar (`U`-Plane Full-BW Match)
// -----------------------------------------------------------------------------
// Matches external `U:2` (2 x 512b = 128 GB/s/edge) directly into the single
// intra-Pod `U` plane WITHOUT merging/throttling to 1 port!
//
//   Ports [0 .. N_TILES-1]                 : Local Tiles (T0..T3)
//   Ports [N_TILES .. N_TILES+N_EXT_U-1]   : External U-Plane Ports (U0, U1, ...)
//   Default: 4 Tiles + 2 Ext U Ports       = 6x6 Crossbar (6M x 6S, 512b)
//   (`C1` Collective plane stays strictly separate to prevent HoL/deadlock.)
//
// Delivers simultaneous non-blocking transfers (e.g., Ext U0->T0 || Ext U1->T2
// || T1->T3 in the SAME clock cycle -> full 128 GB/s external ingress!).
// =============================================================================
`timescale 1ns/1ps

module apex_pod_sync_xbar_6x6 #(
  parameter int unsigned N_TILES = 4,
  parameter int unsigned N_EXT_U = 2,
  parameter int unsigned N_PORTS = N_TILES + N_EXT_U,  // default 6x6
  parameter int unsigned DATA_W  = 512,
  parameter int unsigned SEL_W   = $clog2(N_PORTS)
)(
  input  logic                          clk_i,
  input  logic                          rst_ni,

  // Master Side (Tiles + External U-Planes)
  input  logic [N_PORTS-1:0]            m_valid_i,
  output logic [N_PORTS-1:0]            m_ready_o,
  input  logic [N_PORTS-1:0][SEL_W-1:0] m_dst_i,
  input  logic [N_PORTS-1:0][DATA_W-1:0] m_data_i,

  // Slave Side (Tiles + External U-Planes)
  output logic [N_PORTS-1:0]            s_valid_o,
  input  logic [N_PORTS-1:0]            s_ready_i,
  output logic [N_PORTS-1:0][DATA_W-1:0] s_data_o,

  // Telemetry: total beats & per-cycle simultaneous grants
  output logic [31:0]                   perf_tx_beats_o,
  output logic [31:0]                   perf_conflict_cnt_o
);

  logic [N_PORTS-1:0][SEL_W-1:0] rr_ptr_q;
  logic [N_PORTS-1:0]            m_grant;
  logic [31:0]                   tx_inc, conf_inc;

  always_comb begin
    s_valid_o = '0;
    s_data_o  = '0;
    m_ready_o = '0;
    m_grant   = '0;
    tx_inc    = 32'd0;
    conf_inc  = 32'd0;

    // Independent per-slave round-robin arbitration (full 6x6 concurrency!)
    for (int s = 0; s < N_PORTS; s++) begin
      int unsigned req_cnt = 0;
      logic found = 1'b0;
      for (int off = 0; off < N_PORTS; off++) begin
        int unsigned m = (int'(rr_ptr_q[s]) + off) % N_PORTS;
        if (m_valid_i[m] && (int'(m_dst_i[m]) == s)) begin
          req_cnt = req_cnt + 1;
          if (!found) begin
            found        = 1'b1;
            s_valid_o[s] = 1'b1;
            s_data_o[s]  = m_data_i[m];
            m_ready_o[m] = s_ready_i[s];
            if (s_ready_i[s]) begin
              m_grant[m] = 1'b1;
              tx_inc     = tx_inc + 32'd1;
            end
          end
        end
      end
      if (req_cnt > 1) conf_inc = conf_inc + 32'(req_cnt - 1);
    end
  end

  logic [31:0] tx_cnt_q, conf_cnt_q;
  assign perf_tx_beats_o     = tx_cnt_q;
  assign perf_conflict_cnt_o = conf_cnt_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      rr_ptr_q   <= '0;
      tx_cnt_q   <= 32'd0;
      conf_cnt_q <= 32'd0;
    end else begin
      tx_cnt_q   <= tx_cnt_q + tx_inc;
      conf_cnt_q <= conf_cnt_q + conf_inc;
      for (int s = 0; s < N_PORTS; s++) begin
        if (s_valid_o[s] && s_ready_i[s]) begin
          rr_ptr_q[s] <= (rr_ptr_q[s] + SEL_W'(1)) % SEL_W'(N_PORTS);
        end
      end
    end
  end

endmodule
