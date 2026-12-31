// =============================================================================
// APEX 1R1W RF/SRAM FWFT Circular FIFO with Read-Enable Gating
// -----------------------------------------------------------------------------
// Low-power drop-in FIFO for large wide data queues (e.g., Bypass #1 64x1024b,
// Bypass #2 16x1024b, FlooNoC Eject 16x512b):
//   1. Maps backing storage to a 1R1W RF/SRAM macro (no async reset on data).
//   2. 1-entry FWFT output prefetch register (`head_data_q`, no reset) keeps
//      0-cycle read latency compatible with valid/ready consumers.
//   3. Strict Read-Enable Gating (`rf_re`): SRAM/RF read port fires ONLY when
//      `rf_rptr_q` actually advances, eliminating idle toggle power.
//   4. Direct bypass into `head_data_q` when `rf_mem_q` is empty avoids an
//      unnecessary write+read roundtrip through the backing array.
// =============================================================================
`timescale 1ns/1ps

module apex_fifo_rf_1r1w #(
  parameter int unsigned DATA_W = 1024,
  parameter int unsigned DEPTH  = 64
)(
  input  logic              clk_i,
  input  logic              rst_ni,
  input  logic              flush_i,

  input  logic              wr_valid_i,
  output logic              wr_ready_o,
  input  logic [DATA_W-1:0] wr_data_i,

  output logic              rd_valid_o,
  input  logic              rd_ready_i,
  output logic [DATA_W-1:0] rd_data_o
);

  localparam int unsigned PTR_W = (DEPTH > 1) ? $clog2(DEPTH) : 1;
  localparam int unsigned CNT_W = $clog2(DEPTH + 1);

  // Backing 1R1W RF/SRAM array (intentionally unreset to cut reset tree & allow macro mapping)
  (* ram_style = "block" *) logic [DATA_W-1:0] rf_mem_q [0:DEPTH-1];

  // 1-entry FWFT prefetch register (intentionally unreset; holds value when empty)
  logic [DATA_W-1:0] head_data_q;
  logic              head_valid_q;

  logic [PTR_W-1:0]  rf_wptr_q, rf_rptr_q;
  logic [CNT_W-1:0]  rf_cnt_q;

  wire [CNT_W-1:0] total_cnt = rf_cnt_q + {{(CNT_W-1){1'b0}}, head_valid_q};

  assign wr_ready_o = (total_cnt < DEPTH[CNT_W-1:0]);
  assign rd_valid_o = head_valid_q;
  assign rd_data_o  = head_data_q;

  wire do_push        = wr_valid_i && wr_ready_o;
  wire do_pop         = rd_valid_o && rd_ready_i;
  wire rf_empty       = (rf_cnt_q == '0);
  wire bypass_to_head = do_push && rf_empty && (!head_valid_q || do_pop);

  // 1R1W write/read enables (guaranteed no same-address collision when rf_we && rf_re)
  wire rf_we = do_push && !bypass_to_head;
  wire rf_re = do_pop && !rf_empty;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      rf_wptr_q    <= '0;
      rf_rptr_q    <= '0;
      rf_cnt_q     <= '0;
      head_valid_q <= 1'b0;
    end else if (flush_i) begin
      rf_wptr_q    <= '0;
      rf_rptr_q    <= '0;
      rf_cnt_q     <= '0;
      head_valid_q <= 1'b0;
    end else begin
      if (rf_we) begin
        rf_mem_q[rf_wptr_q] <= wr_data_i;
        rf_wptr_q           <= rf_wptr_q + PTR_W'(1);
      end

      if (rf_re) begin
        head_data_q  <= rf_mem_q[rf_rptr_q];
        rf_rptr_q    <= rf_rptr_q + PTR_W'(1);
        head_valid_q <= 1'b1;
      end else if (bypass_to_head) begin
        head_data_q  <= wr_data_i;
        head_valid_q <= 1'b1;
      end else if (do_pop) begin
        head_valid_q <= 1'b0;
      end

      unique case ({rf_we, rf_re})
        2'b10:   rf_cnt_q <= rf_cnt_q + CNT_W'(1);
        2'b01:   rf_cnt_q <= rf_cnt_q - CNT_W'(1);
        default: rf_cnt_q <= rf_cnt_q;
      endcase
    end
  end

endmodule
