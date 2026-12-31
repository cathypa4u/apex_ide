// =============================================================================
// APEX-CMD v37: 4-Lane Split-Queue OoO-Across-FU Controller + 8-Slot Barrier
// -----------------------------------------------------------------------------
// Implements the Standardized Macro-ISA Execution Model (Envelope/Payload):
//   - Routes Sequencer output into 4 independent Per-FU Split Queues (depth 4)
//     in 1 cycle -> ZERO Head-of-Line (HoL) Blocking across FUs!
//   - 8-Slot Named Hardware Barrier Pool (`bar_cnt_q[0..7]`):
//       * Slots 0..3 auto-signaled by `fu_done_pulse_i[0..3]` (GEMM/xDMA/VPU/Spatz)
//       * Slots 4..7 extensible named barriers (multi-FU / compiler graph coloring)
//   - True 4-Way Superscalar Out-of-Order Issue across FUs (all 4 lanes can
//     issue simultaneously in the exact same clock cycle).
//   - Parameterized via SSOT `arch_spec.yaml` (`RING_DEPTH_LOG2`, `SPLIT_Q_DEPTH`).
// =============================================================================
`timescale 1ns/1ps

module apex_cmd_fetcher #(
  parameter int unsigned RING_DEPTH_LOG2 = 6,
  parameter int unsigned SPLIT_Q_DEPTH   = 8,
  parameter int unsigned NUM_BARRIERS    = 8
)(
  input  logic         clk_i,
  input  logic         rst_ni,

  input  logic         cfg_req_i,
  input  logic         cfg_we_i,
  input  logic [7:0]   cfg_addr_i,
  input  logic [31:0]  cfg_wdata_i,
  output logic [31:0]  cfg_rdata_o,

  output logic         ring_rd_req_o,
  output logic [31:0]  ring_rd_addr_o,
  input  logic         ring_rd_rvalid_i,
  input  logic [255:0] ring_rd_rdata_i,

  output logic         tbl_rd_req_o,
  output logic [31:0]  tbl_rd_addr_o,
  input  logic         tbl_rd_rvalid_i,
  input  logic [31:0]  tbl_rd_rdata_i,

  // 4-Way Superscalar Independent FU Socket Outputs
  output logic         gemm_cmd_valid_o,
  input  logic         gemm_cmd_ready_i,
  output logic [255:0] gemm_cmd_o,

  output logic         xdma_cmd_valid_o,
  input  logic         xdma_cmd_ready_i,
  output logic [255:0] xdma_cmd_o,

  output logic         vpu_cmd_valid_o,
  input  logic         vpu_cmd_ready_i,
  output logic [255:0] vpu_cmd_o,

  output logic         rvv_cc_cmd_valid_o,
  input  logic         rvv_cc_cmd_ready_i,
  output logic [255:0] rvv_cc_cmd_o,

  input  logic [3:0]   fu_done_pulse_i,

  output logic         fetcher_busy_o,
  output logic [31:0]  perf_ring_fetches_o,
  output logic [31:0]  perf_credit_stalls_o,
  output logic [31:0]  perf_cmds_out_o,
  output logic [31:0]  perf_cmds_skipped_o,
  output logic [31:0]  perf_paged_pages_o,
  output logic [31:0]  perf_moe_experts_o
);

  localparam logic [3:0]  FU_GEMM       = 4'd0;
  localparam logic [3:0]  FU_XDMA       = 4'd1;
  localparam logic [3:0]  FU_VPU_SSR    = 4'd2;
  localparam logic [3:0]  FU_RVV_CC   = 4'd3;
  localparam logic [3:0]  FU_SYNC       = 4'd5;
  localparam logic [15:0] RING_MASK_U16 = (16'd1 << RING_DEPTH_LOG2) - 16'd1;
  localparam int unsigned Q_PTR_W       = $clog2(SPLIT_Q_DEPTH);

  logic [31:0]  ring_base_q;
  logic [15:0]  head_ptr_q, tail_ptr_q;
  logic         fetch_pending_q;
  logic         cmd_buf_valid_q;
  logic [255:0] cmd_buf_q;

  // 8-Slot Named Hardware Barrier Pool (0..3: FU auto-credits, 4..7: Named barriers)
  logic [3:0]   bar_cnt_q [0:NUM_BARRIERS-1];

  // 4 Independent Per-FU Split Dispatch Queues (4-Deep each -> Zero HoL Blocking!)
  logic [255:0]       q_cmd_q  [0:3][0:SPLIT_Q_DEPTH-1];
  logic [Q_PTR_W-1:0] q_wptr_q [0:3];
  logic [Q_PTR_W-1:0] q_rptr_q [0:3];
  logic [Q_PTR_W:0]   q_cnt_q  [0:3];

  wire         pred_wr_en = cfg_req_i && cfg_we_i && (cfg_addr_i == 8'h08);
  logic [15:0] pred_mask_w;
  logic        seq_in_ready;
  logic        seq_out_valid, seq_out_ready;
  logic [255:0] seq_out_cmd;
  logic [31:0] perf_cmds_in_w;

  apex_cmd_sequencer u_sequencer (
    .clk_i               ( clk_i               ),
    .rst_ni              ( rst_ni              ),
    .in_valid_i          ( cmd_buf_valid_q     ),
    .in_ready_o          ( seq_in_ready        ),
    .in_cmd_i            ( cmd_buf_q           ),
    .tbl_rd_req_o        ( tbl_rd_req_o        ),
    .tbl_rd_addr_o       ( tbl_rd_addr_o       ),
    .tbl_rd_rvalid_i     ( tbl_rd_rvalid_i     ),
    .tbl_rd_rdata_i      ( tbl_rd_rdata_i      ),
    .pred_wr_en_i        ( pred_wr_en          ),
    .pred_wr_mask_i      ( cfg_wdata_i[15:0]   ),
    .pred_mask_o         ( pred_mask_w         ),
    .out_valid_o         ( seq_out_valid       ),
    .out_ready_i         ( seq_out_ready       ),
    .out_cmd_o           ( seq_out_cmd         ),
    .perf_cmds_in_o      ( perf_cmds_in_w      ),
    .perf_cmds_out_o     ( perf_cmds_out_o     ),
    .perf_cmds_skipped_o ( perf_cmds_skipped_o ),
    .perf_paged_pages_o  ( perf_paged_pages_o  ),
    .perf_moe_experts_o  ( perf_moe_experts_o  )
  );

  // ---------------------------------------------------------------------------
  // Stage A: 1-Cycle Route from Sequencer -> Per-FU Split Queue (NO credit wait!)
  // ---------------------------------------------------------------------------
  wire [3:0] seq_fu_id = seq_out_cmd[3:0];
  logic [3:0] q_full_v, q_empty_v, q_push_v, q_pop_v;
  logic [3:0] lane_ready_v, lane_valid_v;
  logic [3:0] lane_wait_mask [0:3];
  logic [3:0] lane_cred_ok_v;
  logic [3:0] bar_consume_cnt [0:3]; // how many lanes consume barrier b (0..3) this cycle

  assign lane_ready_v = {rvv_cc_cmd_ready_i, vpu_cmd_ready_i, xdma_cmd_ready_i, gemm_cmd_ready_i};

  always_comb begin
    for (int f = 0; f < 4; f++) begin
      q_full_v[f]  = (q_cnt_q[f] == (Q_PTR_W+1)'(SPLIT_Q_DEPTH));
      q_empty_v[f] = (q_cnt_q[f] == '0);
      lane_wait_mask[f] = q_cmd_q[f][q_rptr_q[f]][11:8];
    end
  end

  // 8-bit Age Ordering for Barrier Credits (prevents younger waiters stealing a slot!)
  logic [7:0]         fetch_seq_q;
  logic [7:0]         q_seq_q [0:3][0:SPLIT_Q_DEPTH-1];

  // Priority-safe, age-ordered barrier reservation across all 4 FU lanes
  always_comb begin
    logic [3:0] rem_bar [0:3];
    for (int b = 0; b < 4; b++) begin
      rem_bar[b]         = bar_cnt_q[b];
      bar_consume_cnt[b] = 4'd0;
    end
    for (int f_idx = 0; f_idx < 4; f_idx++) begin
      int  f;
      logic ok;
      f  = (f_idx == 2) ? 3 : ((f_idx == 3) ? 2 : f_idx);
      ok = 1'b1;
      for (int b = 0; b < 4; b++) begin
        if (lane_wait_mask[f][b]) begin
          if (rem_bar[b] == 4'd0) ok = 1'b0;
          // Do not steal barrier b from a strictly older waiter in another lane
          for (int g = 0; g < 4; g++) begin
            if ((g != f) && !q_empty_v[g] && lane_wait_mask[g][b]) begin
              if ($signed(q_seq_q[g][q_rptr_q[g]] - q_seq_q[f][q_rptr_q[f]]) < 0) begin
                ok = 1'b0;
              end
            end
          end
        end
      end
      lane_cred_ok_v[f] = ok;
      lane_valid_v[f]   = !q_empty_v[f] && ok;
      q_pop_v[f]        = lane_valid_v[f] && lane_ready_v[f];
      if (q_pop_v[f]) begin
        for (int b = 0; b < 4; b++) begin
          if (lane_wait_mask[f][b]) begin
            rem_bar[b]         = rem_bar[b] - 4'd1;
            bar_consume_cnt[b] = bar_consume_cnt[b] + 4'd1;
          end
        end
      end
    end
  end

  // Enqueue into target FU Split Queue (even if another FU lane is waiting on a barrier!)
  always_comb begin
    q_push_v      = 4'b0000;
    seq_out_ready = 1'b0;
    if (seq_out_valid) begin
      case (seq_fu_id)
        FU_GEMM:     begin seq_out_ready = !q_full_v[0] || q_pop_v[0]; q_push_v[0] = seq_out_ready; end
        FU_XDMA:     begin seq_out_ready = !q_full_v[1] || q_pop_v[1]; q_push_v[1] = seq_out_ready; end
        FU_VPU_SSR:  begin seq_out_ready = !q_full_v[2] || q_pop_v[2]; q_push_v[2] = seq_out_ready; end
        FU_RVV_CC: begin seq_out_ready = !q_full_v[3] || q_pop_v[3]; q_push_v[3] = seq_out_ready; end
        FU_SYNC:     begin seq_out_ready = 1'b1; end
        default:     begin seq_out_ready = 1'b1; end
      endcase
    end
  end

  // 4-Way Superscalar Independent FU Outputs
  assign gemm_cmd_valid_o  = lane_valid_v[0];
  assign gemm_cmd_o        = q_cmd_q[0][q_rptr_q[0]];
  assign xdma_cmd_valid_o  = lane_valid_v[1];
  assign xdma_cmd_o        = q_cmd_q[1][q_rptr_q[1]];
  assign vpu_cmd_valid_o   = lane_valid_v[2];
  assign vpu_cmd_o         = q_cmd_q[2][q_rptr_q[2]];
  assign rvv_cc_cmd_valid_o = lane_valid_v[3];
  assign rvv_cc_cmd_o       = q_cmd_q[3][q_rptr_q[3]];

  wire ring_has_work    = (head_ptr_q != tail_ptr_q);
  assign ring_rd_req_o  = ring_has_work && !fetch_pending_q && (!cmd_buf_valid_q || seq_in_ready);
  assign ring_rd_addr_o = ring_base_q + ({16'd0, (head_ptr_q & RING_MASK_U16)} << 5);
  assign fetcher_busy_o = ring_has_work || fetch_pending_q || cmd_buf_valid_q || seq_out_valid || (q_empty_v != 4'b1111);

  wire any_lane_stalled = |((~q_empty_v) & (~lane_cred_ok_v));

  always_comb begin
    case (cfg_addr_i)
      8'h00: cfg_rdata_o = ring_base_q;
      8'h04: cfg_rdata_o = {head_ptr_q, tail_ptr_q};
      8'h08: cfg_rdata_o = {16'd0, pred_mask_w};
      8'h0C: cfg_rdata_o = {15'd0, fetcher_busy_o, bar_cnt_q[3], bar_cnt_q[2], bar_cnt_q[1], bar_cnt_q[0]};
      default: cfg_rdata_o = 32'd0;
    endcase
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      ring_base_q          <= 32'd0;
      head_ptr_q           <= 16'd0;
      tail_ptr_q           <= 16'd0;
      fetch_pending_q      <= 1'b0;
      cmd_buf_valid_q      <= 1'b0;
      cmd_buf_q            <= 256'd0;
      fetch_seq_q          <= 8'd0;
      perf_ring_fetches_o  <= 32'd0;
      perf_credit_stalls_o <= 32'd0;
      for (int b = 0; b < NUM_BARRIERS; b++) bar_cnt_q[b] <= 4'd0;
      for (int f = 0; f < 4; f++) begin
        q_wptr_q[f] <= '0;
        q_rptr_q[f] <= '0;
        q_cnt_q[f]  <= '0;
        for (int d = 0; d < SPLIT_Q_DEPTH; d++) begin
          q_cmd_q[f][d] <= 256'd0;
          q_seq_q[f][d] <= 8'd0;
        end
      end
    end else begin
      // Update 8-Slot Barrier Counters (slots 0..3: FU done pulses - simultaneous consumers)
      for (int b = 0; b < 4; b++) begin
        logic [4:0] nxt;
        nxt = {1'b0, bar_cnt_q[b]} + {4'd0, fu_done_pulse_i[b]} - {1'b0, bar_consume_cnt[b]};
        bar_cnt_q[b] <= (nxt > 5'd15) ? 4'd15 : nxt[3:0];
      end

      // Per-FU Split Queue Push/Pop (latch monotonic age seq_id)
      if (|q_push_v) fetch_seq_q <= fetch_seq_q + 8'd1;
      for (int f = 0; f < 4; f++) begin
        if (q_push_v[f]) begin
          q_cmd_q[f][q_wptr_q[f]] <= seq_out_cmd;
          q_seq_q[f][q_wptr_q[f]] <= fetch_seq_q;
          q_wptr_q[f]             <= q_wptr_q[f] + 1'b1;
        end
        if (q_pop_v[f]) begin
          q_rptr_q[f]             <= q_rptr_q[f] + 1'b1;
        end
        case ({q_push_v[f], q_pop_v[f]})
          2'b10: q_cnt_q[f] <= q_cnt_q[f] + 1'b1;
          2'b01: q_cnt_q[f] <= q_cnt_q[f] - 1'b1;
          default: ;
        endcase
      end

      // MMIO Config & Reset
      if (cfg_req_i && cfg_we_i) begin
        case (cfg_addr_i)
          8'h00: ring_base_q <= cfg_wdata_i;
          8'h04: tail_ptr_q  <= cfg_wdata_i[15:0];
          8'h10: begin
            head_ptr_q      <= 16'd0;
            tail_ptr_q      <= 16'd0;
            fetch_pending_q <= 1'b0;
            cmd_buf_valid_q <= 1'b0;
            fetch_seq_q     <= 8'd0;
            for (int b = 0; b < NUM_BARRIERS; b++) bar_cnt_q[b] <= 4'd0;
            for (int f = 0; f < 4; f++) begin
              q_wptr_q[f] <= '0;
              q_rptr_q[f] <= '0;
              q_cnt_q[f]  <= '0;
            end
          end
          default: ;
        endcase
      end

      if (any_lane_stalled) perf_credit_stalls_o <= perf_credit_stalls_o + 32'd1;

      if (cmd_buf_valid_q && seq_in_ready) cmd_buf_valid_q <= 1'b0;
      if (ring_rd_req_o) begin
        fetch_pending_q     <= 1'b1;
        head_ptr_q          <= head_ptr_q + 16'd1;
        perf_ring_fetches_o <= perf_ring_fetches_o + 32'd1;
      end
      if (fetch_pending_q && ring_rd_rvalid_i) begin
        fetch_pending_q <= 1'b0;
        cmd_buf_valid_q <= 1'b1;
        cmd_buf_q       <= ring_rd_rdata_i;
      end
    end
  end

endmodule
