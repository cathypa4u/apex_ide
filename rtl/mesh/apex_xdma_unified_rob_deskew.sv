// =============================================================================
// APEX-LLM v66: Unified xDMA Ingress RoB + Multi-Plane Deskew (Zero-Duplication)
// -----------------------------------------------------------------------------
// Replaces duplicate (NI RRoB + Separate Chunk Deskew FIFO) with a SINGLE
// parameterized xDMA-edge buffer (keep upstream FlooNoC Chimney RRoB = NoRoB).
//
// Supports TWO runtime modes via `cfg_tcdm_wt_i`:
//   0 = BYPASS_1024B   (Method A: Unified RoB + Cross-Plane Deskew -> GEMM B)
//       * Absorbs BOTH intra-plane MC reordering AND cross-plane chunk skew
//         across N_PLANES external 512b planes in ONE shared slot pool.
//       * HoL-free ingress: arriving beats for any non-occupied (slot, chunk)
//         are accepted immediately even when head_ptr_q is waiting on a slow MC.
//       * Emits strictly in-order OUT_CHUNKS x DATA_W (default 1024b) stream.
//
//   1 = TCDM_WR_THROUGH (Method B: TCDM Ping-Pong as Shared RoB/Deskew, 0B buf)
//       * Completely bypasses the slot pool.
//       * Each arriving 512b beat streams straight to its target TCDM address
//         with zero cross-plane stalling.
//       * Asserts a single 1-cycle `desc_done_o` pulse once `cfg_desc_beats_i`
//         beats have arrived across all N_PLANES.
// =============================================================================
`timescale 1ns/1ps

module apex_xdma_unified_rob_deskew #(
  parameter int unsigned N_PLANES   = 2,    // External 512b planes (2, 3, 4, ...)
  parameter int unsigned DATA_W     = 512,
  parameter int unsigned ADDR_W     = 32,
  parameter int unsigned ROB_SLOTS  = 16,   // Shared reorder/deskew slots (power-of-2)
  parameter int unsigned OUT_CHUNKS = 2,    // 2 x 512b = 1024b for GEMM B Bypass #1
  parameter int unsigned SLOT_W     = (ROB_SLOTS <= 1) ? 1 : $clog2(ROB_SLOTS),
  parameter int unsigned CHUNK_W    = (OUT_CHUNKS <= 1) ? 1 : $clog2(OUT_CHUNKS)
)(
  input  logic                                    clk_i,
  input  logic                                    rst_ni,

  // Runtime Mode & Descriptor Control
  input  logic                                    cfg_tcdm_wt_i,    // 0=BYPASS_1024B, 1=TCDM_WR_THROUGH
  input  logic                                    desc_start_i,     // Start/reset descriptor tracking
  input  logic [31:0]                             cfg_desc_beats_i, // Total 512b beats expected in descriptor
  output logic                                    desc_done_o,      // 1-cyc pulse when descriptor completes

  // Multi-Plane Ingress (from N external/internal 512b planes; FlooNoC NI RRoB = NoRoB)
  input  logic [N_PLANES-1:0]                     in_valid_i,
  output logic [N_PLANES-1:0]                     in_ready_o,
  input  logic [N_PLANES-1:0][SLOT_W-1:0]         in_slot_i,
  input  logic [N_PLANES-1:0][CHUNK_W-1:0]        in_chunk_i,
  input  logic [N_PLANES-1:0][ADDR_W-1:0]         in_addr_i,
  input  logic [N_PLANES-1:0][DATA_W-1:0]         in_data_i,
  input  logic [N_PLANES-1:0]                     in_last_i,

  // Method A Egress: Unified In-Order Bypass #1 Stream (default 1024b -> GEMM B)
  output logic                                    byp_valid_o,
  input  logic                                    byp_ready_i,
  output logic [OUT_CHUNKS*DATA_W-1:0]            byp_data_o,
  output logic [SLOT_W-1:0]                       byp_slot_o,

  // Method B Egress: Direct TCDM Write-Through Ports (1 per plane, 0B extra buffer)
  output logic [N_PLANES-1:0]                     tcdm_wr_valid_o,
  input  logic [N_PLANES-1:0]                     tcdm_wr_ready_i,
  output logic [N_PLANES-1:0][ADDR_W-1:0]         tcdm_wr_addr_o,
  output logic [N_PLANES-1:0][DATA_W-1:0]         tcdm_wr_data_o,

  // Hardware Telemetry
  output logic [31:0]                             perf_byp_beats_o,
  output logic [31:0]                             perf_tcdm_wt_beats_o,
  output logic [31:0]                             perf_rob_ooo_hits_o,
  output logic [31:0]                             perf_desc_done_cnt_o
);

  // ---------------------------------------------------------------------------
  // Shared Reorder / Deskew Slot Pool (Single Pool for ALL N_PLANES)
  // ---------------------------------------------------------------------------
  logic [DATA_W-1:0]     slot_data_q    [ROB_SLOTS][OUT_CHUNKS];
  logic [OUT_CHUNKS-1:0] slot_arrived_q [ROB_SLOTS];
  logic [SLOT_W-1:0]     head_ptr_q;

  logic [31:0] desc_rx_cnt_q;
  logic        desc_active_q;
  logic [31:0] byp_beats_q, tcdm_wt_beats_q, ooo_hits_q, desc_done_cnt_q;

  assign perf_byp_beats_o     = byp_beats_q;
  assign perf_tcdm_wt_beats_o = tcdm_wt_beats_q;
  assign perf_rob_ooo_hits_o  = ooo_hits_q;
  assign perf_desc_done_cnt_o = desc_done_cnt_q;

  // Per-plane admission control (handles same-cycle collisions on identical (slot, chunk))
  logic [N_PLANES-1:0] byp_in_ready;
  logic [N_PLANES-1:0] plane_fire;
  logic [31:0]         wt_inc, ooo_inc;

  always_comb begin
    byp_in_ready = '0;
    wt_inc       = 32'd0;
    ooo_inc      = 32'd0;

    for (int p = 0; p < N_PLANES; p++) begin
      logic collision_prev;
      collision_prev = 1'b0;

      // Reject simultaneous duplicate write to the exact same (slot, chunk)
      for (int q = 0; q < p; q++) begin
        if (in_valid_i[q] && byp_in_ready[q] &&
            (in_slot_i[q] == in_slot_i[p]) && (in_chunk_i[q] == in_chunk_i[p])) begin
          collision_prev = 1'b1;
        end
      end

      // Accept immediately if target (slot, chunk) is free (HoL-free!)
      if (!slot_arrived_q[in_slot_i[p]][in_chunk_i[p]] && !collision_prev) begin
        byp_in_ready[p] = 1'b1;
      end

      if (!cfg_tcdm_wt_i && in_valid_i[p] && byp_in_ready[p] && (in_slot_i[p] != head_ptr_q)) begin
        ooo_inc = ooo_inc + 32'd1;
      end
      if (cfg_tcdm_wt_i && in_valid_i[p] && tcdm_wr_ready_i[p]) begin
        wt_inc = wt_inc + 32'd1;
      end
    end
  end

  // Route Ingress & Ready based on Runtime Mode
  assign in_ready_o      = cfg_tcdm_wt_i ? tcdm_wr_ready_i : byp_in_ready;
  assign plane_fire      = in_valid_i & in_ready_o;

  // Method B: Zero-buffer direct TCDM Write-Through
  assign tcdm_wr_valid_o = cfg_tcdm_wt_i ? in_valid_i : '0;
  assign tcdm_wr_addr_o  = in_addr_i;
  assign tcdm_wr_data_o  = in_data_i;

  // Method A: In-order 1024b Bypass #1 Drain (only when ALL chunks of head_ptr_q arrived)
  assign byp_valid_o = (!cfg_tcdm_wt_i) && (&slot_arrived_q[head_ptr_q]);
  assign byp_slot_o  = head_ptr_q;

  for (genvar c = 0; c < OUT_CHUNKS; c++) begin : gen_byp_pack
    assign byp_data_o[c*DATA_W +: DATA_W] = slot_data_q[head_ptr_q][c];
  end

  logic byp_pop;
  assign byp_pop = byp_valid_o && byp_ready_i;

  // Descriptor Completion Logic (Method B: TCDM_WR_THROUGH)
  logic [31:0] desc_rx_next;
  logic        desc_done_pulse;
  assign desc_rx_next    = desc_rx_cnt_q + wt_inc;
  assign desc_done_pulse = cfg_tcdm_wt_i && desc_active_q &&
                           (cfg_desc_beats_i != 32'd0) &&
                           (desc_rx_next >= cfg_desc_beats_i);
  assign desc_done_o     = desc_done_pulse;

  // Sequential Update
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      head_ptr_q      <= '0;
      desc_rx_cnt_q   <= 32'd0;
      desc_active_q   <= 1'b0;
      byp_beats_q     <= 32'd0;
      tcdm_wt_beats_q <= 32'd0;
      ooo_hits_q      <= 32'd0;
      desc_done_cnt_q <= 32'd0;
      for (int s = 0; s < ROB_SLOTS; s++) begin
        slot_arrived_q[s] <= '0;
        for (int c = 0; c < OUT_CHUNKS; c++) begin
          slot_data_q[s][c] <= '0;
        end
      end
    end else begin
      // Descriptor control
      if (desc_start_i) begin
        head_ptr_q    <= '0;
        desc_rx_cnt_q <= 32'd0;
        desc_active_q <= 1'b1;
        for (int s = 0; s < ROB_SLOTS; s++) begin
          slot_arrived_q[s] <= '0;
        end
      end else if (desc_done_pulse) begin
        desc_active_q   <= 1'b0;
        desc_rx_cnt_q   <= 32'd0;
        desc_done_cnt_q <= desc_done_cnt_q + 32'd1;
      end else if (cfg_tcdm_wt_i && desc_active_q) begin
        desc_rx_cnt_q <= desc_rx_next;
      end

      // Telemetry counters
      ooo_hits_q      <= ooo_hits_q + ooo_inc;
      tcdm_wt_beats_q <= tcdm_wt_beats_q + wt_inc;

      // Method A: Pop head slot
      if (byp_pop) begin
        slot_arrived_q[head_ptr_q] <= '0;
        head_ptr_q                 <= SLOT_W'((int'(head_ptr_q) + 1) % ROB_SLOTS);
        byp_beats_q                <= byp_beats_q + 32'd1;
      end

      // Method A: Write arriving beats from ALL N_PLANES into shared slot pool
      if (!cfg_tcdm_wt_i && !desc_start_i) begin
        for (int p = 0; p < N_PLANES; p++) begin
          if (plane_fire[p]) begin
            slot_data_q[in_slot_i[p]][in_chunk_i[p]]    <= in_data_i[p];
            slot_arrived_q[in_slot_i[p]][in_chunk_i[p]] <= 1'b1;
          end
        end
      end
    end
  end

  // Keep unused lint clean on in_last_i when used by upstream wrappers
  logic _unused_last;
  assign _unused_last = &{1'b0, in_last_i};

endmodule
